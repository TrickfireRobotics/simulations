ARG BASE_TAG=latest

FROM ghcr.io/trickfirerobotics/simulations-base:${BASE_TAG} AS sim

ARG DEBIAN_FRONTEND=noninteractive

ARG VNC_PORT
ARG NOVNC_PORT
ARG ROSBRIDGE_PORT

# ---------------------------------------------------------------------------- #
#                                  DEV TOOLING                                 #
# ---------------------------------------------------------------------------- #

RUN echo "--------------- DEV TOOLING ----------------"

RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    --mount=type=cache,target=/var/lib/apt,sharing=locked \
    apt-get update && apt-get install -y --no-install-recommends \
    clangd openssh-server python3.12-venv wget zstd unzip \
    build-essential cmake ninja-build git-lfs \
    python3-evdev

RUN --mount=type=cache,target=/root/.cache/pip \
    pip3 install ruff pre-commit --break-system-packages --ignore-installed

RUN curl -sSL "https://github.com/mvdan/sh/releases/latest/download/shfmt_$(curl -sSL https://api.github.com/repos/mvdan/sh/releases/latest | grep -oP '(?<="tag_name": ")v[^"]+')_linux_$(dpkg --print-architecture)" \
    -o /usr/local/bin/shfmt && \
    chmod +x /usr/local/bin/shfmt

RUN rosdep fix-permissions && \
    chown -R trickfire:trickfire /usr/local/lib/python3.12/dist-packages /usr/local/bin && \
    chmod -R a+rX /usr/local/lib/python3.12/dist-packages

# ---------------------------------------------------------------------------- #
#                                 ZENOH BRIDGE                                 #
# ---------------------------------------------------------------------------- #

RUN echo "--------------- ZENOH BRIDGE ---------------"

# Forwards ROS 2 topics to the trickfire-urc container, see .devcontainer/sim-bridge.sh.
# Both sides have to speak the same version: keep this in step with
# ZENOH_BRIDGE_VERSION in trickfire-urc's .devcontainer/Dockerfile.
ARG ZENOH_BRIDGE_VERSION=1.10.1
RUN ARCH="$(dpkg --print-architecture)" && \
    case "${ARCH}" in \
    amd64) ZENOH_TARGET=x86_64-unknown-linux-gnu ;; \
    arm64) ZENOH_TARGET=aarch64-unknown-linux-gnu ;; \
    *) echo "No zenoh bridge build for architecture '${ARCH}'" >&2; exit 1 ;; \
    esac && \
    curl -L -s -f -o /tmp/zenoh-bridge.zip \
    "https://github.com/eclipse-zenoh/zenoh-plugin-ros2dds/releases/download/${ZENOH_BRIDGE_VERSION}/zenoh-plugin-ros2dds-${ZENOH_BRIDGE_VERSION}-${ZENOH_TARGET}-standalone.zip" && \
    unzip -oq /tmp/zenoh-bridge.zip zenoh-bridge-ros2dds -d /usr/local/bin && \
    chmod +x /usr/local/bin/zenoh-bridge-ros2dds && \
    rm -f /tmp/zenoh-bridge.zip

COPY docker/xorg.nvidia.conf /etc/X11/xorg.nvidia.conf
COPY docker/xorg.dummy.conf /etc/X11/xorg.dummy.conf
COPY docker/xorg.vkms.conf /etc/X11/xorg.vkms.conf


RUN rm -f /home/trickfire/.zshrc && ln -s /home/trickfire/simulations/shell/zshrc.zsh /home/trickfire/.zshrc
RUN rm -f /home/trickfire/.bashrc && ln -s /home/trickfire/simulations/shell/bashrc.bash /home/trickfire/.bashrc

EXPOSE ${NOVNC_PORT}
EXPOSE ${VNC_PORT}
EXPOSE ${ROSBRIDGE_PORT}

ENV VNC_PORT=${VNC_PORT}
ENV NOVNC_PORT=${NOVNC_PORT}
ENV ROSBRIDGE_PORT=${ROSBRIDGE_PORT}


USER trickfire
