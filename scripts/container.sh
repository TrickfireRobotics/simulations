#!/usr/bin/env bash
# Build, start and attach to the simulations dev container.
#
#   ./scripts/container.sh           # build, start, set up display + bridge, attach
#   ./scripts/container.sh -a        # attach to the already running container
#   ./scripts/container.sh -n        # rebuild the image without the build cache
#   ./scripts/container.sh -c        # force recreate the container
#   ./scripts/container.sh -s bash   # attach with a specific shell
#   ./scripts/container.sh -h        # show this help

set -euo pipefail

readonly log_prefix="TRICKFIRE DOCKER"
readonly service="sim"
readonly container="${SIM_CONTAINER:-simulations}"
readonly compose_file="docker/docker-compose.yml"
readonly env_file="docker/.env"
readonly env_defaults="docker/.env.defaults"
readonly host_env=".devcontainer/host-env.sh"
readonly x_server="/home/trickfire/simulations/.devcontainer/x_server.sh"
readonly sim_bridge="/home/trickfire/simulations/.devcontainer/sim-bridge.sh"

attach_only=false
no_cache=false
force_recreate=false
shell_override=""

if [ -t 1 ]; then
    blue=$'\033[1;34m' green=$'\033[1;32m' yellow=$'\033[1;33m' red=$'\033[1;31m' reset=$'\033[0m'
else
    blue="" green="" yellow="" red="" reset=""
fi

log() { printf '%s[%s]%s %s\n' "$blue" "$log_prefix" "$reset" "$1"; }
ok() { printf '%s[%s]%s %s\n' "$green" "$log_prefix" "$reset" "$1"; }
warn() { printf '%s[%s]%s %s\n' "$yellow" "$log_prefix" "$reset" "$1" >&2; }
err() { printf '%s[%s]%s %s\n' "$red" "$log_prefix" "$reset" "$1" >&2; }
die() {
    err "$1"
    exit 1
}

usage() {
    sed -n '2,/^[^#]/p' "${BASH_SOURCE[0]:-$0}" | sed -n 's/^# \{0,1\}//p'
}

compose() { docker compose -f "$compose_file" "$@"; }

container_running() {
    [ "$(docker inspect -f '{{.State.Running}}' "$container" 2>/dev/null)" = "true" ]
}

container_has() { docker exec "$container" sh -c "command -v $1" >/dev/null 2>&1; }

parse_args() {
    while getopts ':ancs:h' flag; do
        case "$flag" in
        a) attach_only=true ;;
        n) no_cache=true ;;
        c) force_recreate=true ;;
        s) shell_override="$OPTARG" ;;
        h)
            usage
            exit 0
            ;;
        :) die "option -$OPTARG needs an argument" ;;
        *) die "unknown option -$OPTARG (run with -h for usage)" ;;
        esac
    done
    shift $((OPTIND - 1))
    [ $# -eq 0 ] || die "unexpected argument: $1 (run with -h for usage)"
}

# everything we need before touching docker, so failures name the missing piece
check_prerequisites() {
    command -v docker >/dev/null 2>&1 ||
        die "docker is not installed, see https://docs.docker.com/get-docker/"

    docker compose version >/dev/null 2>&1 ||
        die "the docker compose v2 plugin is missing, install docker-compose-plugin (standalone docker-compose will not work)"

    docker info >/dev/null 2>&1 ||
        die "cannot reach the docker daemon, check that it is running and that $(id -un) is in the 'docker' group"

    [ -f "$compose_file" ] || die "$compose_file not found, run this from a clone of the repo"

    if [ "$attach_only" = false ]; then
        [ -f "$env_defaults" ] || die "$env_defaults not found, the repo is incomplete"
        [ -r "$host_env" ] || die "$host_env not found, the repo is incomplete"
    fi
}

# writes docker/.env, which docker-compose.yml needs for ports, GPU runtime and display
generate_host_env() {
    log "Detecting host display and GPU config"
    bash "$host_env" || die "$host_env failed, see the output above"
    [ -s "$env_file" ] || die "$host_env did not write $env_file"
}

build_image() {
    if [ "$no_cache" = true ]; then
        log "Building '$service' image (no cache)"
        if ! compose build --no-cache "$service"; then die "image build failed"; fi
    else
        log "Building '$service' image"
        if ! compose build "$service"; then die "image build failed"; fi
    fi
}

start_container() {
    if [ "$force_recreate" = true ]; then
        log "Starting '$service' container (force recreate)"
        if ! compose up -d --force-recreate "$service"; then die "container failed to start"; fi
    else
        log "Starting '$service' container"
        if ! compose up -d "$service"; then die "container failed to start"; fi
    fi
    container_running || die "'$container' exited right after starting, check 'docker logs $container'"
    ok "Container '$container' is up"
}

# non-fatal: a shell is still useful without a display, GUI apps are not
setup_display() {
    log "Setting up the container display"
    if ! docker exec "$container" "$x_server"; then
        warn "display setup failed, GUI apps (Gazebo and RViz) will not run"
        warn "check /tmp/start_x_server.log in the container, or run 'make health'"
    fi
}

# non-fatal: the sim is useful on its own, the bridge only matters when trickfire-urc
# is running too. exit codes are documented in .devcontainer/sim-bridge.sh
start_bridge() {
    log "Starting the trickfire-urc bridge"
    local detail code=0
    detail="$(docker exec "$container" "$sim_bridge" start 2>&1)" || code=$?
    case "$code" in
    0) ok "Bridge: $detail" ;;
    12) log "Bridge: $detail" ;;
    10 | 11) warn "Bridge: $detail" ;;
    *) warn "Bridge: ${detail:-could not be started, see /tmp/sim-bridge.log in the container}" ;;
    esac
}

attach() {
    local shell="$shell_override"
    if [ -n "$shell" ]; then
        container_has "$shell" || die "'$shell' is not installed in '$container'"
    else
        for shell in zsh bash sh; do
            container_has "$shell" && break
            shell=""
        done
        [ -n "$shell" ] || die "no usable shell (zsh, bash, sh) found in '$container'"
    fi

    if [ ! -t 0 ] || [ ! -t 1 ]; then
        ok "Not a terminal, skipping attach. Use: docker exec -it $container $shell"
        return 0
    fi

    log "Attaching to '$container' ($shell)"
    exec docker exec -it -e TERM=xterm-256color -e COLORTERM=truecolor "$container" "$shell"
}

main() {
    cd "$(dirname "${BASH_SOURCE[0]:-$0}")/.."
    parse_args "$@"
    check_prerequisites

    if [ "$attach_only" = true ]; then
        container_running ||
            die "container '$container' is not running, drop -a to build and start it"
    else
        generate_host_env
        build_image
        start_container
        setup_display
        start_bridge
    fi

    attach
}

main "$@"
