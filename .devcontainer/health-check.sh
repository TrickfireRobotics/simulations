#!/usr/bin/env bash
# Display/GPU health check. Run it on the host or inside the container; it reports what
# is forwarded, where it comes from, what is inside it, and whether it actually works.
#
#   .devcontainer/health-check.sh             # check wherever you run it
#   .devcontainer/health-check.sh --both      # host and container side by side
#   .devcontainer/health-check.sh --both --stacked   # one after the other instead
#   .devcontainer/health-check.sh --width 200 # force the side-by-side width
#   .devcontainer/health-check.sh --cookies   # also print raw xauth cookies

set -uo pipefail

CONTAINER=${SIM_CONTAINER:-simulations}
CONTAINER_SCRIPT=/home/trickfire/simulations/.devcontainer/health-check.sh
SHOW_COOKIES=false
BOTH=false
BARE=false
STACKED=false
WIDTH=0

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
repo_dir="$(cd "$script_dir/.." && pwd)"

ok_count=0
warn_count=0
fail_count=0

ok() {
    printf 'ok    %s\n' "$*"
    ok_count=$((ok_count + 1))
}
warn() {
    printf 'WARN  %s\n' "$*"
    warn_count=$((warn_count + 1))
}
fail() {
    printf 'FAIL  %s\n' "$*"
    fail_count=$((fail_count + 1))
}
note() { printf '      %s\n' "$*"; }
skip() { printf 'skip  %s\n' "$*"; }
section() { printf '\n== %s ==\n' "$*"; }

have() { command -v "$1" >/dev/null 2>&1; }

parse_args() {
    while [ $# -gt 0 ]; do
        local arg="$1"
        shift
        case "$arg" in
        --cookies) SHOW_COOKIES=true ;;
        --both) BOTH=true ;;
        --stacked) STACKED=true ;;
        --bare) BARE=true ;; # internal, used for the container half of --both
        --width)
            WIDTH="${1:-0}"
            shift
            ;;
        --width=*) WIDTH="${arg#*=}" ;;
        -h | --help)
            sed -n '2,/^[^#]/p' "${BASH_SOURCE[0]:-$0}" | sed -n 's/^# \{0,1\}//p'
            exit 0
            ;;
        *)
            echo "unknown argument: $arg" >&2
            exit 2
            ;;
        esac
    done
}

# ---------------------------------------------------------------------------- #
#                                   helpers                                    #
# ---------------------------------------------------------------------------- #

in_container() { [ -f /.dockerenv ]; }

# "ownership perms path" for a file, or nothing if it is missing
describe_path() { stat -c '%A %U:%G %n' "$1" 2>/dev/null; }

# screen number out of DISPLAY (":0.1" -> 0, "host:0" -> 0)
display_number() {
    local d="${1#*:}"
    echo "${d%%.*}"
}

display_host() {
    case "$1" in
    :*) echo "" ;;
    *:*) echo "${1%%:*}" ;;
    *) echo "" ;;
    esac
}

# mount line for a path, so we can tell a forwarded bind mount from a local dir
mount_of() {
    awk -v target="$1" '$5 == target { print $0 }' /proc/self/mountinfo 2>/dev/null | tail -1
}

mount_summary() {
    local line opts fstype
    line="$(mount_of "$1")"
    [ -z "$line" ] && return 1
    opts="$(echo "$line" | awk '{print $6}')"
    fstype="$(echo "$line" | awk '{for (i=7;i<=NF;i++) if ($i == "-") {print $(i+1); exit}}')"
    case ",$opts," in
    *,ro,*) echo "$fstype read-only" ;;
    *) echo "$fstype read-write" ;;
    esac
}

# connect() to a unix socket and hang up, which is the only honest "does it work" test
unix_connect() {
    have python3 || return 2
    python3 -I - "$1" <<'PY' 2>&1
import socket, sys
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.settimeout(3)
try:
    s.connect(sys.argv[1])
except OSError as e:
    print(e.strerror or str(e))
    sys.exit(1)
finally:
    s.close()
PY
}

tcp_connect() {
    have python3 || return 2
    python3 -I - "$1" "$2" <<'PY' 2>&1
import socket, sys
try:
    socket.create_connection((sys.argv[1], int(sys.argv[2])), timeout=3).close()
except OSError as e:
    print(e.strerror or str(e))
    sys.exit(1)
PY
}

# LISTEN sockets straight out of procfs, so this needs no ss/netstat/lsof
port_listening() {
    local port_hex
    port_hex="$(printf '%04X' "$1")"
    awk -v p=":$port_hex" '$4 == "0A" && index($2, p) == length($2) - length(p) + 1 { found = 1 }
        END { exit !found }' /proc/net/tcp /proc/net/tcp6 2>/dev/null
}

# ---------------------------------------------------------------------------- #
#                                   context                                    #
# ---------------------------------------------------------------------------- #

check_context() {
    section "where this is running"
    if in_container; then
        note "location    container ($(hostname))"
    else
        note "location    host ($(hostname))"
    fi
    note "kernel      $(uname -sr)"
    note "user        $(id -un) uid=$(id -u) gid=$(id -g)"
    note "groups      $(id -Gn)"
}

# ---------------------------------------------------------------------------- #
#                                 environment                                  #
# ---------------------------------------------------------------------------- #

check_env() {
    section "display environment"
    local var
    for var in DISPLAY WAYLAND_DISPLAY XAUTHORITY XDG_RUNTIME_DIR XDG_SESSION_TYPE \
        FORCE_VNC VGL_DISPLAY VGL_COMPRESS QT_QPA_PLATFORM GDK_BACKEND \
        LIBGL_ALWAYS_SOFTWARE LIBGL_ALWAYS_INDIRECT MESA_LOADER_DRIVER_OVERRIDE \
        NVIDIA_VISIBLE_DEVICES NVIDIA_DRIVER_CAPABILITIES __EGL_VENDOR_LIBRARY_FILENAMES; do
        printf '      %-32s %s\n' "$var" "${!var:-(unset)}"
    done

    if [ -z "${DISPLAY:-}" ] && [ -z "${WAYLAND_DISPLAY:-}" ]; then
        fail "neither DISPLAY nor WAYLAND_DISPLAY is set, no GUI is possible"
    fi
    if [ -n "${DISPLAY:-}" ] && [[ $DISPLAY != *:* ]]; then
        warn "DISPLAY='$DISPLAY' has no colon, X clients will reject it (expected ':0')"
    fi
    if [ -n "${FORCE_VNC:-}" ]; then
        note "FORCE_VNC is set, passthrough is bypassed in favour of the VNC stack"
    fi
}

check_generated_env() {
    local env_file="$repo_dir/docker/.env"
    section "generated env (docker/.env)"
    if [ ! -f "$env_file" ]; then
        warn "$env_file missing, run .devcontainer/host-env.sh"
        return
    fi

    local line
    while IFS= read -r line; do
        case "$line" in
        '' | '#'*) continue ;;
        DISPLAY=* | XAUTHORITY=* | WAYLAND_DISPLAY=* | SIM_GPU_RUNTIME=* | INPUT_GID=* | \
            VGL_* | NVIDIA_* | __EGL_* | VNC_PORT=* | NOVNC_PORT=*) note "$line" ;;
        esac
    done <"$env_file"

    local env_xauth env_display
    env_xauth="$(sed -n 's/^XAUTHORITY=//p' "$env_file" | tail -1)"
    env_display="$(sed -n 's/^DISPLAY=//p' "$env_file" | tail -1)"

    case "$env_xauth" in
    '') warn "XAUTHORITY is empty in docker/.env, nothing to forward" ;;
    */) fail "XAUTHORITY='$env_xauth' is a directory, host-env.sh ran with XAUTHORITY unset on the host" ;;
    *) ok "XAUTHORITY points at a file path ($env_xauth)" ;;
    esac

    if ! grep -q '^WAYLAND_DISPLAY=' "$env_file"; then
        warn "WAYLAND_DISPLAY is not in docker/.env, compose takes it from the calling shell only"
    fi

    if ! in_container && [ -n "${DISPLAY:-}" ] && [ "$env_display" != "$DISPLAY" ]; then
        warn "docker/.env has DISPLAY='$env_display' but this shell has '$DISPLAY', regenerate it"
    fi
}

# ---------------------------------------------------------------------------- #
#                                 x11 sockets                                  #
# ---------------------------------------------------------------------------- #

check_x11_sockets() {
    section "x11 sockets"
    if [ ! -d /tmp/.X11-unix ]; then
        warn "/tmp/.X11-unix does not exist, no local X server is reachable"
    else
        local src
        src="$(mount_summary /tmp/.X11-unix)" &&
            note "/tmp/.X11-unix is a mount ($src)" ||
            note "/tmp/.X11-unix is a plain directory on this filesystem"

        local sock found=false
        for sock in /tmp/.X11-unix/X*; do
            [ -e "$sock" ] || continue
            found=true
            note "$(describe_path "$sock")"
        done
        $found || warn "/tmp/.X11-unix is empty, nothing is listening locally"
    fi

    [ -z "${DISPLAY:-}" ] && return

    local dhost dnum
    dhost="$(display_host "$DISPLAY")"
    dnum="$(display_number "$DISPLAY")"

    if [ -n "$dhost" ]; then
        local port=$((6000 + dnum))
        local err
        if err="$(tcp_connect "$dhost" "$port")"; then
            ok "tcp X server $dhost:$port accepts connections"
        elif [ $? -eq 2 ]; then
            skip "no python3, cannot test tcp $dhost:$port"
        else
            fail "cannot reach tcp X server $dhost:$port ($err)"
        fi
        return
    fi

    local sock="/tmp/.X11-unix/X$dnum"
    if [ ! -S "$sock" ]; then
        fail "DISPLAY=$DISPLAY but $sock is not a socket"
        return
    fi
    ok "DISPLAY=$DISPLAY maps to $sock"
    [ -w "$sock" ] || fail "$sock is not writable by $(id -un), connect() will be denied"

    local err
    if err="$(unix_connect "$sock")"; then
        ok "$sock accepts connections"
    elif [ $? -eq 2 ]; then
        skip "no python3, cannot connect-test $sock"
    else
        fail "$sock refused the connection ($err)"
    fi
}

# ---------------------------------------------------------------------------- #
#                               wayland sockets                                #
# ---------------------------------------------------------------------------- #

check_wayland_socket() {
    local sock="$1" label="$2"
    if [ ! -e "$sock" ]; then
        note "$label: $sock missing"
        return 1
    fi
    if [ ! -S "$sock" ]; then
        warn "$label: $sock exists but is not a socket"
        return 1
    fi
    note "$label: $(describe_path "$sock")"
    local err
    if err="$(unix_connect "$sock")"; then
        ok "$label: compositor accepts connections"
        return 0
    elif [ $? -eq 2 ]; then
        skip "$label: no python3, cannot connect-test"
        return 0
    else
        fail "$label: connect refused ($err)"
        return 1
    fi
}

check_wayland() {
    section "wayland sockets"
    local name="${WAYLAND_DISPLAY:-wayland-0}"
    if [ -n "${WAYLAND_DISPLAY:-}" ]; then
        note "socket name $name (from WAYLAND_DISPLAY)"
    else
        note "socket name $name (WAYLAND_DISPLAY unset, using the default)"
    fi

    local runtime="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
    local src
    if src="$(mount_summary "$runtime")"; then
        note "$runtime is a mount ($src)"
    fi

    WAYLAND_OK=false
    check_wayland_socket "$runtime/$name" "XDG_RUNTIME_DIR" && WAYLAND_OK=true

    if in_container; then
        # x_server.sh looks here first, docker-compose mounts the host runtime dir read-only
        if src="$(mount_summary /run/host-runtime)"; then
            note "/run/host-runtime is a mount ($src)"
        fi
        check_wayland_socket "/run/host-runtime/$name" "host-runtime" && WAYLAND_OK=true
    fi

    if ! $WAYLAND_OK; then
        note "no usable wayland socket, GUI apps must fall back to X11"
    fi
}

# ---------------------------------------------------------------------------- #
#                                 xauthority                                   #
# ---------------------------------------------------------------------------- #

check_xauthority() {
    section "xauthority"
    local xauth="${XAUTHORITY:-$HOME/.Xauthority}"
    if [ -n "${XAUTHORITY:-}" ]; then
        note "path        $xauth (from XAUTHORITY)"
    else
        note "path        $xauth (XAUTHORITY unset, using the default)"
    fi

    if [ ! -e "$xauth" ]; then
        warn "$xauth does not exist"
        note "fine if the X server allows unauthenticated local connections, fatal otherwise"
    elif [ -d "$xauth" ]; then
        fail "$xauth is a directory, not an auth file"
    else
        note "$(describe_path "$xauth"), $(stat -c %s "$xauth") bytes"
        [ -r "$xauth" ] || fail "$xauth is not readable by $(id -un)"
        [ -s "$xauth" ] || warn "$xauth is empty, it carries no cookies"
    fi

    if ! have xauth; then
        skip "xauth binary not installed, cannot list cookie entries"
    elif [ -s "$xauth" ] && [ ! -d "$xauth" ]; then
        local entries
        entries="$(xauth -f "$xauth" nlist 2>/dev/null)"
        if [ -z "$entries" ]; then
            warn "no entries in $xauth"
        else
            local family addr num proto cookie
            while read -r family addr num proto cookie; do
                [ -z "${proto:-}" ] && continue
                if $SHOW_COOKIES; then
                    note "entry       family=$family addr=$addr display=$num $proto $cookie"
                else
                    note "entry       family=$family addr=$addr display=$num $proto cookie=${#cookie} hex chars"
                fi
            done <<<"$entries"
            $SHOW_COOKIES || note "pass --cookies to print the cookie values"

            local dnum
            dnum="$(display_number "${DISPLAY:-:0}")"
            if echo "$entries" | awk -v n="$dnum" '$3 == n { found = 1 } END { exit !found }'; then
                ok "an entry exists for display $dnum"
            else
                warn "no entry for display $dnum, X auth will fall back to whatever the server allows"
            fi

            # entries are keyed by hostname, and the container hostname is not the host's
            local hn
            hn="$(hostname)"
            if echo "$entries" | awk '$1 == "ffff"' | grep -q .; then
                note "a FamilyWild (ffff) entry is present, it matches any hostname"
            elif echo "$entries" | grep -qiw "$hn"; then
                ok "an entry matches this hostname ($hn)"
            else
                warn "no entry matches this hostname ($hn); hostnames differ between host and container"
                note 'if auth is enforced, re-key with: xauth -f $XAUTHORITY add $DISPLAY . <cookie>'
            fi
        fi
    fi

    # does the server even want a cookie
    if have xdpyinfo && [ -n "${DISPLAY:-}" ]; then
        if env -u XAUTHORITY XAUTHORITY=/nonexistent xdpyinfo -display "$DISPLAY" >/dev/null 2>&1; then
            note "server on $DISPLAY accepts connections with no cookie, xauth is not load-bearing here"
        else
            note "server on $DISPLAY enforces authentication, a valid cookie is required"
        fi
    fi
}

# ---------------------------------------------------------------------------- #
#                                   mounts                                     #
# ---------------------------------------------------------------------------- #

check_mounts() {
    section "forwarded mounts"
    if ! in_container; then
        note "not applicable, this is the host side that does the forwarding"
        return 0
    fi
    local path src
    for path in /run/user/1000 /run/host-runtime /tmp/.X11-unix /dev/input /lib/modules \
        /home/trickfire/simulations; do
        if src="$(mount_summary "$path")"; then
            printf '      %-30s %s\n' "$path" "$src"
        else
            printf '      %-30s not a mount\n' "$path"
        fi
    done
}

# ---------------------------------------------------------------------------- #
#                               video devices                                  #
# ---------------------------------------------------------------------------- #

check_dri() {
    section "drm / render nodes"
    if [ ! -d /dev/dri ]; then
        fail "/dev/dri missing, no GPU access at all (software rendering only)"
        return
    fi

    local node base driver usable=false
    for node in /dev/dri/card* /dev/dri/renderD*; do
        [ -e "$node" ] || continue
        base="$(basename "$node")"
        driver="$(basename "$(readlink -f "/sys/class/drm/$base/device/driver" 2>/dev/null)" 2>/dev/null)"
        [ -z "$driver" ] || [ "$driver" = "." ] && driver="unknown"
        local access="no access"
        if [ -r "$node" ] && [ -w "$node" ]; then
            access="readable+writable"
            case "$base" in
            renderD*) usable=true ;;
            esac
        elif [ -r "$node" ]; then
            access="read-only"
        fi
        printf '      %-14s driver=%-12s %s  %s\n' "$base" "$driver" \
            "$(stat -c '%A %U:%G' "$node")" "$access"
        [ "$driver" = "vkms" ] && note "$base is vkms (virtual KMS, DRI3 without a real GPU)"
    done

    if $usable; then
        ok "at least one render node is open to $(id -un)"
    else
        fail "no render node is readable+writable by $(id -un), expect llvmpipe software rendering"
        note "owning groups above must be in: $(id -Gn)"
    fi

    local v4l=false node
    for node in /dev/video*; do
        [ -e "$node" ] || continue
        $v4l || {
            note "v4l devices:"
            v4l=true
        }
        note "  $(describe_path "$node")"
    done
}

# ---------------------------------------------------------------------------- #
#                                  rendering                                   #
# ---------------------------------------------------------------------------- #

check_rendering() {
    section "rendering"

    if ! have xdpyinfo; then
        skip "xdpyinfo not installed"
    elif [ -z "${DISPLAY:-}" ]; then
        skip "DISPLAY unset, skipping X server query"
    elif out="$(timeout 10 xdpyinfo 2>&1)"; then
        ok "X server on $DISPLAY responds"
        note "vendor      $(echo "$out" | sed -n 's/^vendor string:[[:space:]]*//p')"
        note "version     $(echo "$out" | sed -n 's/^X.Org version:[[:space:]]*//p')"
        note "screen      $(echo "$out" | sed -n 's/^[[:space:]]*dimensions:[[:space:]]*//p' | head -1)"
    else
        fail "xdpyinfo cannot talk to $DISPLAY: $(echo "$out" | head -1)"
    fi

    if ! have glxinfo; then
        skip "glxinfo not installed (mesa-utils)"
    elif [ -z "${DISPLAY:-}" ]; then
        skip "DISPLAY unset, skipping glxinfo"
    elif out="$(timeout 20 glxinfo -B 2>&1)"; then
        local direct device accel vendor
        direct="$(echo "$out" | sed -n 's/^direct rendering:[[:space:]]*//p')"
        device="$(echo "$out" | sed -n 's/^[[:space:]]*Device:[[:space:]]*//p' | head -1)"
        accel="$(echo "$out" | sed -n 's/^[[:space:]]*Accelerated:[[:space:]]*//p' | head -1)"
        vendor="$(echo "$out" | sed -n 's/^OpenGL renderer string:[[:space:]]*//p')"
        note "gl device   ${device:-unknown}"
        note "gl renderer ${vendor:-unknown}"
        note "direct      ${direct:-unknown}"
        case "${accel:-}${vendor:-}" in
        *llvmpipe* | *softpipe* | *no*) warn "OpenGL is software rendered (accelerated=${accel:-?})" ;;
        *) ok "OpenGL is hardware accelerated (accelerated=${accel:-?})" ;;
        esac
    else
        fail "glxinfo failed: $(echo "$out" | head -1)"
    fi

    if ! have eglinfo; then
        skip "eglinfo not installed (mesa-utils-extra)"
    else
        out="$(timeout 20 eglinfo 2>&1)"
        local platforms vendor
        platforms="$(echo "$out" | sed -n 's/ platform:$//p' | paste -sd', ')"
        note "egl         platforms probed: ${platforms:-none}"
        vendor="$(echo "$out" | sed -n 's/^EGL vendor string:[[:space:]]*//p' | head -1)"
        if [ -n "$vendor" ]; then
            ok "EGL initialises (vendor: $vendor)"
        else
            warn "EGL does not initialise: $(echo "$out" | grep -i 'fail' | head -1)"
            note "GLX rendering can still work, headless EGL rendering will not"
        fi
    fi

    if ! have vulkaninfo; then
        skip "vulkaninfo not installed (vulkan-tools)"
    elif out="$(timeout 30 vulkaninfo --summary 2>&1)"; then
        local names drivers
        names="$(echo "$out" | sed -n 's/^[[:space:]]*deviceName[[:space:]]*=[[:space:]]*//p')"
        drivers="$(echo "$out" | sed -n 's/^[[:space:]]*driverName[[:space:]]*=[[:space:]]*//p')"
        if [ -z "$names" ]; then
            fail "vulkan reports no devices"
        else
            paste -d' ' <(echo "$drivers") <(echo "$names") 2>/dev/null |
                while read -r line; do note "vulkan gpu  $line"; done
            if echo "$names" | grep -qv 'llvmpipe'; then
                ok "a hardware vulkan device is present"
            else
                warn "only llvmpipe (software) vulkan devices are present"
            fi
        fi
        echo "$out" | grep -qi 'VK_KHR_wayland_surface' && note "vulkan      wayland surface extension present"
        echo "$out" | grep -qi 'VK_KHR_xlib_surface' && note "vulkan      xlib surface extension present"
    else
        fail "vulkaninfo failed: $(echo "$out" | head -1)"
    fi
}

check_virtualgl() {
    section "virtualgl"
    if ! have vglrun; then
        skip "vglrun not installed"
        return
    fi
    note "vglrun      $(command -v vglrun)"
    local vgl_display="${VGL_DISPLAY:-}"
    if [ -z "$vgl_display" ]; then
        note "VGL_DISPLAY unset, VirtualGL is not in use (only needed for tcp X servers)"
        return
    fi
    if have xdpyinfo && timeout 10 xdpyinfo -display "$vgl_display" >/dev/null 2>&1; then
        ok "3D X server on VGL_DISPLAY=$vgl_display is up"
    else
        fail "VGL_DISPLAY=$vgl_display is set but no X server answers there"
    fi
}

# ---------------------------------------------------------------------------- #
#                                  vnc stack                                   #
# ---------------------------------------------------------------------------- #

check_vnc() {
    section "vnc / novnc"
    local proc found=false
    for proc in Xvfb Xorg openbox x11vnc websockify novnc_proxy; do
        if pgrep -af "$proc" >/dev/null 2>&1; then
            found=true
            note "running     $(pgrep -af "$proc" | head -1 | cut -c1-110)"
        fi
    done
    $found || note "no local X/VNC processes running (expected when passthrough is in use)"

    local port label
    for port in "${VNC_PORT:-}" "${NOVNC_PORT:-}"; do
        [ -z "$port" ] && continue
        [ "$port" = "${VNC_PORT:-}" ] && label=VNC_PORT || label=NOVNC_PORT
        if port_listening "$port"; then
            ok "$label $port is listening"
        else
            note "$label $port is not listening"
        fi
    done
}

# ---------------------------------------------------------------------------- #
#                                  urc bridge                                  #
# ---------------------------------------------------------------------------- #

check_bridge() {
    section "trickfire-urc bridge"
    local bridge="$script_dir/sim-bridge.sh"
    if [ ! -x "$bridge" ]; then
        skip "$bridge not found"
        return
    fi

    # exit codes are documented in sim-bridge.sh; never let it start anything from here
    local detail code=0
    detail="$("$bridge" status 2>&1 </dev/null)" || code=$?
    case "$code" in
    0) ok "$detail" ;;
    10 | 11) warn "$detail" ;;
    12) skip "$detail" ;;
    *) warn "sim-bridge.sh status exited $code: $detail" ;;
    esac
    note "log         ${SIM_BRIDGE_LOG:-/tmp/sim-bridge.log}"
}

# ---------------------------------------------------------------------------- #
#                                   summary                                    #
# ---------------------------------------------------------------------------- #

check_summary() {
    section "summary"
    local path="none, GUI apps will fail"
    if [ -n "${FORCE_VNC:-}" ]; then
        path="forced VNC fallback on ${DISPLAY:-?}"
    elif [ "${WAYLAND_OK:-false}" = true ]; then
        path="wayland passthrough via ${WAYLAND_DISPLAY:-wayland-0}"
    elif [ -n "${DISPLAY:-}" ] && have xdpyinfo && timeout 10 xdpyinfo >/dev/null 2>&1; then
        if [ -n "$(display_host "$DISPLAY")" ]; then
            path="X11 over tcp to $DISPLAY (VirtualGL territory)"
        else
            path="X11 socket passthrough on $DISPLAY"
        fi
    elif pgrep -x Xvfb >/dev/null 2>&1 || pgrep -x Xorg >/dev/null 2>&1; then
        path="local Xvfb/Xorg + VNC on ${DISPLAY:-?}"
    fi
    note "display path   $path"
    note "checks         $ok_count ok, $warn_count warn, $fail_count fail"
}

# ---------------------------------------------------------------------------- #
#                                    main                                      #
# ---------------------------------------------------------------------------- #

run_all() {
    check_context
    check_env
    check_generated_env
    check_mounts
    check_x11_sockets
    check_wayland
    check_xauthority
    check_dri
    check_rendering
    check_virtualgl
    check_vnc
    check_bridge
    check_summary
}

# ---------------------------------------------------------------------------- #
#                            two-column rendering                              #
# ---------------------------------------------------------------------------- #

# Pairs two reports up by section, so each "== ... ==" block lines up even when the two
# sides report a different number of lines inside it.
render_columns() {
    local left_file="$1" right_file="$2" left_title="$3" right_title="$4" width="$5"
    awk -v w="$width" -v lt="$left_title" -v rt="$right_title" '
        function pad(s, n,    r) {
            r = s
            while (length(r) < n) r = r " "
            return r
        }
        function rtrim(s) {
            sub(/[ \t]+$/, "", s)
            return s
        }
        function row(l, r) {
            if (r == "") print rtrim(l)
            else print pad(l, w) " | " r
        }
        # one report line can be wider than a column, so fold it and indent the remainder
        function fold(f, sec, out, n,    i, k, s, p, rest) {
            n = 0
            for (i = 1; i <= cnt[f, sec]; i++) {
                s = L[f, sec, i]
                while (length(s) > w) {
                    p = w + 1
                    while (p > 1 && substr(s, p, 1) != " ") p--
                    if (p <= 1) p = w + 1
                    out[++n] = rtrim(substr(s, 1, p - 1))
                    rest = substr(s, p + 1)
                    s = "        " rest
                }
                out[++n] = s
            }
            for (k = n + 1; k in out; k++) delete out[k]
            return n
        }
        FNR == 1 { f++; sec = "" }
        {
            if ($0 ~ /^== /) {
                sec = $0
                if (!(sec in seen)) { seen[sec] = 1; order[++nsec] = sec }
                next
            }
            if ($0 ~ /^[ \t]*$/) next
            if (sec == "") {
                sec = "== (before any section) =="
                if (!(sec in seen)) { seen[sec] = 1; order[++nsec] = sec }
            }
            L[f, sec, ++cnt[f, sec]] = $0
        }
        END {
            row(lt, rt)
            sep = ""
            while (length(sep) < w) sep = sep "-"
            print sep "-+-" sep
            for (i = 1; i <= nsec; i++) {
                sec = order[i]
                print ""
                print sec
                nl = fold(1, sec, LW)
                nr = fold(2, sec, RW)
                rows = nl > nr ? nl : nr
                for (r = 1; r <= rows; r++)
                    row((r <= nl) ? LW[r] : "", (r <= nr) ? RW[r] : "")
            }
        }
    ' "$left_file" "$right_file"
}

term_width() {
    local cols=0
    [ "$WIDTH" -gt 0 ] 2>/dev/null && {
        echo "$WIDTH"
        return
    }
    cols="$(tput cols 2>/dev/null || echo 0)"
    [ "$cols" -lt 20 ] && cols="${COLUMNS:-0}"
    [ "$cols" -lt 20 ] && cols=160
    echo "$cols"
}

container_report() {
    local args="--bare"
    $SHOW_COOKIES && args="$args --cookies"
    docker exec -i "$CONTAINER" bash -lc "$CONTAINER_SCRIPT $args"
}

container_available() {
    if ! have docker; then
        echo "docker is not installed, cannot check the container side" >&2
        return 1
    fi
    if ! docker ps --format '{{.Names}}' 2>/dev/null | grep -qx "$CONTAINER"; then
        echo "container '$CONTAINER' is not running, start it before checking inside" >&2
        return 1
    fi
    return 0
}

run_both() {
    local tmp_host tmp_cont
    tmp_host="$(mktemp)"
    tmp_cont="$(mktemp)"
    # shellcheck disable=SC2064
    trap "rm -f '$tmp_host' '$tmp_cont'" EXIT

    run_all >"$tmp_host"
    if ! container_report >"$tmp_cont" 2>&1; then
        : # the container's own FAIL lines are counted below
    fi

    local cont_host
    cont_host="$(sed -n 's/^ *location *container (\(.*\))$/\1/p' "$tmp_cont" | head -1)"

    local cols col
    cols="$(term_width)"
    col=$(((cols - 3) / 2))

    if $STACKED || [ "$col" -lt 45 ]; then
        $STACKED || echo "terminal is ${cols} columns, too narrow for side by side, stacking instead"
        echo "######## host ($(hostname)) ########"
        cat "$tmp_host"
        echo
        echo "######## container (${cont_host:-$CONTAINER}) ########"
        cat "$tmp_cont"
    else
        render_columns "$tmp_host" "$tmp_cont" \
            "HOST  $(hostname)" "CONTAINER  ${cont_host:-$CONTAINER}" "$col"
    fi

    local fails
    fails="$(cat "$tmp_host" "$tmp_cont" | grep -c '^FAIL')"
    [ "$fails" -gt 0 ] && return 1
    return 0
}

main() {
    parse_args "$@"

    if $BARE; then
        run_all
        [ "$fail_count" -gt 0 ] && return 1
        return 0
    fi

    if $BOTH && ! in_container; then
        if container_available; then
            run_both
            return $?
        fi
        echo "checking the host only"
    fi

    echo "######## $(in_container && echo container || echo host) ########"
    run_all

    [ "$fail_count" -gt 0 ] && return 1
    return 0
}

main "$@"
