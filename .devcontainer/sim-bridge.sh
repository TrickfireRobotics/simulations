#!/usr/bin/env bash
# Bridges this simulator's ROS 2 graph to the trickfire-urc container.
#
# ROS 2 finds its peers over DDS multicast, and multicast cannot cross a Docker
# boundary, so a zenoh bridge runs on each side and forwards topics, services and
# actions over TCP 7447. trickfire-urc runs the router (its own
# simulation/start-sim-bridge.sh, started with its devcontainer); this runs the client
# next to the sim, in whatever place the sim itself runs.
#
#   sim-bridge.sh           start the bridge unless it is already up, then report
#   sim-bridge.sh status    report, without starting anything
#   sim-bridge.sh stop      stop the bridge
#   sim-bridge.sh logs      follow the bridge log
#
# Extra arguments go straight to zenoh-bridge-ros2dds, e.g.
#   sim-bridge.sh start --pub-max-frequency '.*/point_cloud/.*=2'
#
# Nothing here is fatal. The sim runs fine with no bridge at all, so a missing or
# unreachable trickfire-urc only ever downgrades to a warning. Callers read the state
# out of the exit code rather than the text, so start, status and stop all report:
#   0   up, and the urc side answers
#   10  up, but nothing answers on the urc side (it keeps retrying on its own)
#   11  not running
#   12  unavailable here, or switched off
#
# Env: SIM_BRIDGE=0 switches it off, ROS_DOMAIN_ID must match trickfire-urc's,
#      ZENOH_ENDPOINT overrides where to connect, URC_HOST and URC_BRIDGE_PORT say
#      where to look for the urc side, SIM_BRIDGE_LOG moves the log.

set -uo pipefail

# Must match ZENOH_BRIDGE_VERSION in docker/.env.defaults and in trickfire-urc's
# .devcontainer/Dockerfile. Both sides have to speak the same version.
readonly version=1.10.1

# Anchored to argv[0], so this only ever matches the bridge itself. An unanchored
# "pkill -f zenoh-bridge-ros2dds" also matches anything that merely mentions the name
# in its arguments - an editor, a tail on the log, this script - and kills that too.
readonly pattern='^([^[:space:]]*/)?zenoh-bridge-ros2dds([[:space:]]|$)'

# exit codes, see the header
readonly up=0 no_peer=10 down=11 unavailable=12

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
readonly config="$script_dir/sim-bridge.json5"

export ROS_DISTRO="${ROS_DISTRO:-jazzy}"
export ROS_DOMAIN_ID="${ROS_DOMAIN_ID:-0}"

log_file="${SIM_BRIDGE_LOG:-/tmp/sim-bridge.log}"
allow_fetch=""
ep="" ep_host="" ep_port=""

usage() {
    sed -n '2,/^[^#]/p' "${BASH_SOURCE[0]:-$0}" | sed -n 's/^# \{0,1\}//p'
}

in_container() { [ -f /.dockerenv ] || [ -f /run/.containerenv ]; }

disabled() { [ "${SIM_BRIDGE:-1}" = "0" ] || [ "${SIM_BRIDGE:-1}" = "false" ]; }

bridge_pid() {
    local pid
    pid="$(pgrep -f "$pattern" 2>/dev/null | head -n 1)"
    if [ -n "$pid" ]; then
        echo "$pid"
        return 0
    fi
    return 1
}

# The log is only ever a diagnostic, so fall back rather than fail if it is not ours.
usable_log() {
    local candidate
    for candidate in "$log_file" "/tmp/sim-bridge.$(id -u).log"; do
        if [ -e "$candidate" ]; then
            [ -w "$candidate" ] && {
                echo "$candidate"
                return 0
            }
        elif [ -w "$(dirname "$candidate")" ]; then
            echo "$candidate"
            return 0
        fi
    done
    echo /dev/null
}

# ---------------------------------------------------------------------------- #
#                                   endpoint                                   #
# ---------------------------------------------------------------------------- #

# dotted quad of the default route, read straight out of procfs so this needs no
# iproute2 and no dns
default_gateway() {
    local dest gw rest
    while read -r _ dest gw rest; do
        [ "$dest" = "00000000" ] || continue
        [ "$gw" = "00000000" ] && continue
        [ "${#gw}" -eq 8 ] || continue
        printf '%d.%d.%d.%d\n' "0x${gw:6:2}" "0x${gw:4:2}" "0x${gw:2:2}" "0x${gw:0:2}"
        return 0
    done < <(tail -n +2 /proc/net/route 2>/dev/null)
    return 1
}

urc_host() {
    if [ -n "${URC_HOST:-}" ]; then
        echo "$URC_HOST"
        return 0
    fi

    if ! in_container; then
        # the sim runs natively, so does the urc router (its container is on host networking)
        echo 127.0.0.1
        return 0
    fi

    # trickfire-urc's devcontainer uses host networking, so its router is on the host
    # side of our bridge network, not on a container name we could resolve
    if getent hosts host.docker.internal >/dev/null 2>&1; then
        echo host.docker.internal
        return 0
    fi
    default_gateway
}

resolve_endpoint() {
    if [ -n "${ZENOH_ENDPOINT:-}" ]; then
        ep="$ZENOH_ENDPOINT"
        local rest="${ep#*/}"
        if [ "$rest" != "$ep" ] && [ "${rest%:*}" != "$rest" ]; then
            ep_host="${rest%:*}" ep_port="${rest##*:}"
        fi
        return 0
    fi
    ep_port="${URC_BRIDGE_PORT:-7447}"
    ep_host="$(urc_host)" || return 1
    [ -n "$ep_host" ] || return 1
    ep="tcp/$ep_host:$ep_port"
}

# a tcp connect is the only honest answer to "is the urc side there"
peer_reachable() {
    [ -n "$ep_host" ] && [ -n "$ep_port" ] || return 2
    command -v timeout >/dev/null 2>&1 || return 2
    timeout 2 bash -c 'exec 3<>/dev/tcp/"$1"/"$2"' _ "$ep_host" "$ep_port" 2>/dev/null
}

# ---------------------------------------------------------------------------- #
#                                    binary                                    #
# ---------------------------------------------------------------------------- #

native_target() {
    case "$(uname -s)/$(uname -m)" in
    Darwin/arm64) echo aarch64-apple-darwin ;;
    Darwin/x86_64) echo x86_64-apple-darwin ;;
    Linux/x86_64) echo x86_64-unknown-linux-gnu ;;
    Linux/aarch64 | Linux/arm64) echo aarch64-unknown-linux-gnu ;;
    *) return 1 ;;
    esac
}

cached_bin() {
    echo "${XDG_CACHE_HOME:-$HOME/.cache}/trickfire/zenoh-bridge-ros2dds/$version/zenoh-bridge-ros2dds"
}

fetch_bin() {
    local target out dir zip url
    target="$(native_target)" || return 4
    command -v curl >/dev/null 2>&1 || return 4
    command -v unzip >/dev/null 2>&1 || return 4

    out="$(cached_bin)"
    dir="$(dirname "$out")"
    zip="zenoh-plugin-ros2dds-${version}-${target}-standalone.zip"
    url="https://github.com/eclipse-zenoh/zenoh-plugin-ros2dds/releases/download/${version}/${zip}"

    echo "downloading $zip (~20 MB)" >&2
    mkdir -p "$dir" || return 4
    curl -fsSL "$url" -o "$dir/$zip" || return 4
    unzip -oq "$dir/$zip" zenoh-bridge-ros2dds -d "$dir" || return 4
    rm -f "$dir/$zip"
    chmod +x "$out" || return 4
    if [ "$(uname -s)" = Darwin ]; then
        xattr -dr com.apple.quarantine "$dir" 2>/dev/null || true
    fi
    echo "$out"
}

# Pass "fetch" to allow a download. 0 found, 1 missing from the image, 2 downloadable
# but not downloaded, 3 no build for this machine, 4 the download itself failed.
bridge_bin() {
    local bin
    bin="$(command -v zenoh-bridge-ros2dds 2>/dev/null)"
    if [ -n "$bin" ]; then
        echo "$bin"
        return 0
    fi

    bin="$(cached_bin)"
    if [ -x "$bin" ]; then
        echo "$bin"
        return 0
    fi

    in_container && return 1
    native_target >/dev/null || return 3
    [ "${1:-}" = fetch ] || return 2
    fetch_bin
}

no_bin_reason() {
    case "$1" in
    1) echo "zenoh-bridge-ros2dds is not in this image, rebuild the container" ;;
    2) echo "zenoh-bridge-ros2dds is not downloaded yet, run 'make bridge' in a terminal to fetch it" ;;
    3) echo "no zenoh-bridge-ros2dds build for $(uname -sm)" ;;
    4) echo "could not download zenoh-bridge-ros2dds, check the network and curl/unzip" ;;
    *) echo "could not get hold of zenoh-bridge-ros2dds" ;;
    esac
}

# ---------------------------------------------------------------------------- #
#                                   commands                                   #
# ---------------------------------------------------------------------------- #

report() {
    if disabled; then
        echo "switched off (SIM_BRIDGE=0)"
        return $unavailable
    fi
    local pid bin rc
    pid="$(bridge_pid)"
    if [ -z "$pid" ]; then
        # being told to start something that cannot start here is worse than useless,
        # so say why instead (never downloading on a plain status)
        bin="$(bridge_bin)"
        rc=$?
        if [ $rc -ne 0 ] || [ -z "$bin" ]; then
            no_bin_reason "$rc"
            return $unavailable
        fi
        echo "not running (start it with 'make bridge')"
        return $down
    fi

    if ! resolve_endpoint; then
        echo "up (pid $pid) but cannot work out where trickfire-urc is, set URC_HOST or ZENOH_ENDPOINT"
        return $no_peer
    fi

    peer_reachable
    case $? in
    0)
        echo "connected to $ep (pid $pid, log $log_file)"
        return $up
        ;;
    2)
        echo "up on $ep (pid $pid, log $log_file), urc side not probed"
        return $up
        ;;
    esac
    echo "up on $ep (pid $pid) but the urc side is not answering, is the trickfire-urc container running?"
    return $no_peer
}

spawn() {
    if command -v setsid >/dev/null 2>&1; then
        setsid -f "$@" >>"$log_file" 2>&1 </dev/null
    else
        nohup "$@" >>"$log_file" 2>&1 </dev/null &
        disown 2>/dev/null || true
    fi
}

cmd_start() {
    if disabled; then
        echo "switched off (SIM_BRIDGE=0)"
        return $unavailable
    fi
    if [ -n "$(bridge_pid)" ]; then
        report
        return $?
    fi

    local bin rc
    if $allow_fetch; then
        bin="$(bridge_bin fetch)"
    else
        bin="$(bridge_bin)"
    fi
    rc=$?
    if [ $rc -ne 0 ] || [ -z "$bin" ]; then
        no_bin_reason "$rc"
        return $unavailable
    fi

    if ! resolve_endpoint; then
        echo "cannot work out where trickfire-urc is, set URC_HOST or ZENOH_ENDPOINT"
        return $unavailable
    fi

    local -a cmd=("$bin" client)
    [ -f "$config" ] && cmd+=(-c "$config")
    cmd+=(-e "$ep" --no-multicast-scouting "$@")

    : >"$log_file" 2>/dev/null || true
    spawn "${cmd[@]}"

    # it can start and then die on a bad flag or a busy port, so give it a moment
    sleep 1
    if [ -z "$(bridge_pid)" ]; then
        local tail_out
        tail_out="$(tail -n 3 "$log_file" 2>/dev/null | tr '\n' ' ' | tr -s ' ')"
        echo "failed to start: ${tail_out:-see $log_file}"
        return $down
    fi

    report
}

cmd_stop() {
    local pid
    pid="$(bridge_pid)"
    if [ -z "$pid" ]; then
        echo "not running"
        return $down
    fi

    kill "$pid" 2>/dev/null
    local i
    for i in 1 2 3 4 5 6; do
        sleep 0.5
        kill -0 "$pid" 2>/dev/null || break
    done
    if [ -n "$(bridge_pid)" ]; then
        echo "pid $pid ignored SIGTERM, kill it by hand"
        return $up
    fi
    echo "stopped (was pid $pid)"
    return $down
}

cmd_logs() {
    [ -e "$log_file" ] || {
        echo "no log at $log_file yet"
        return $down
    }
    exec tail -n +1 -f "$log_file"
}

main() {
    local cmd=start
    case "${1:-}" in
    start | status | stop | logs)
        cmd="$1"
        shift
        ;;
    -h | --help)
        usage
        exit 0
        ;;
    '' | -*) ;;
    *)
        echo "unknown command: $1 (try --help)" >&2
        exit 2
        ;;
    esac

    while [ $# -gt 0 ]; do
        case "$1" in
        --fetch)
            allow_fetch=true
            shift
            ;;
        --no-fetch)
            allow_fetch=false
            shift
            ;;
        *) break ;;
        esac
    done

    # downloading 20 MB behind someone's back during a launch is rude, so only do it
    # when a person is watching
    if [ -z "$allow_fetch" ]; then
        if [ -t 1 ]; then allow_fetch=true; else allow_fetch=false; fi
    fi

    log_file="$(usable_log)"

    case "$cmd" in
    start) cmd_start "$@" ;;
    status) report ;;
    stop) cmd_stop ;;
    logs) cmd_logs ;;
    esac
}

main "$@"
