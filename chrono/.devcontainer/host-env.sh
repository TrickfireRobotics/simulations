#!/usr/bin/env bash
set -eu

project_dir="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")/.." && pwd)"
defaults="$project_dir/.env.defaults"
overrides="$project_dir/.env.local"
env_out="$project_dir/.env"
host_os="$(uname -s 2>/dev/null || echo unknown)"

gpu_runtime=""
if [ "$host_os" = "Linux" ] && command -v nvidia-smi >/dev/null 2>&1 && \
    nvidia-smi -L >/dev/null 2>&1 && \
    docker info --format '{{json .Runtimes}}' 2>/dev/null | grep -q '"nvidia"'; then
    gpu_runtime="nvidia"
fi

write_display_env() {
    case "$host_os" in
    Darwin | MINGW* | MSYS* | CYGWIN*)
        echo "DISPLAY=host.docker.internal:0"
        echo "XAUTHORITY="
        ;;
    Linux)
        echo "DISPLAY=${DISPLAY:-:0}"
        if [ -n "${XAUTHORITY:-}" ]; then
            echo "XAUTHORITY=/run/user/1000/${XAUTHORITY##*/}"
        else
            echo "XAUTHORITY="
        fi
        ;;
    *)
        echo "DISPLAY=${DISPLAY:-:0}"
        echo "XAUTHORITY="
        ;;
    esac
}

{
    cat "$defaults"
    if [ -f "$overrides" ]; then
        printf '\n'
        cat "$overrides"
    fi
    printf '\n'
    write_display_env
    echo "WAYLAND_DISPLAY=${WAYLAND_DISPLAY:-}"
    echo "HOST_RUNTIME_DIR=${XDG_RUNTIME_DIR:-/tmp}"
    echo "SIM_GPU_RUNTIME=$gpu_runtime"
    if [ -n "$gpu_runtime" ]; then
        echo "NVIDIA_VISIBLE_DEVICES=all"
        echo "NVIDIA_DRIVER_CAPABILITIES=graphics,display,compute,utility"
    fi
} > "$env_out"

echo "[INFO] Chrono host=$host_os gpu=${gpu_runtime:-none}"
