ARG VSG_CHRONO_TAG=latest
ARG BASE_TAG=latest

FROM ghcr.io/trickfirerobotics/simulations-vsg-chrono:${VSG_CHRONO_TAG} AS vsg-chrono

FROM ghcr.io/trickfirerobotics/simulations-base:${BASE_TAG} AS sim

ARG DEBIAN_FRONTEND=noninteractive

ARG VNC_PORT
ARG NOVNC_PORT
ARG ROSBRIDGE_PORT

# ---------------------------------------------------------------------------- #
#                                 VSG + CHRONO                                 #
# ---------------------------------------------------------------------------- #

RUN echo "----------------- VSG + CHRONO --------------"

# Prebuilt in the vsg-chrono image (see top of file) instead of compiled here.
ENV VSG_INSTALL_DIR=/opt/vsg
ENV LD_LIBRARY_PATH=/opt/vsg/lib

COPY --from=vsg-chrono /opt/vsg /opt/vsg
COPY --from=vsg-chrono /home/trickfire/chrono /home/trickfire/chrono

RUN chown -R trickfire:trickfire /home/trickfire/chrono

# ---------------------------------------------------------------------------- #
#                                  DEV TOOLING                                 #
# ---------------------------------------------------------------------------- #

RUN echo "--------------- DEV TOOLING ----------------"

RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    --mount=type=cache,target=/var/lib/apt,sharing=locked \
    apt-get update && apt-get install -y --no-install-recommends \
    clangd libomp-18-dev openssh-server python3.12-venv wget zstd \
    build-essential cmake ninja-build git-lfs \
    libeigen3-dev libvulkan-dev libxcb1-dev pkg-config python3-evdev

RUN --mount=type=cache,target=/root/.cache/pip \
    pip3 install ruff pre-commit --break-system-packages --ignore-installed

RUN curl -sSL "https://github.com/mvdan/sh/releases/latest/download/shfmt_$(curl -sSL https://api.github.com/repos/mvdan/sh/releases/latest | grep -oP '(?<="tag_name": ")v[^"]+')_linux_$(dpkg --print-architecture)" \
    -o /usr/local/bin/shfmt && \
    chmod +x /usr/local/bin/shfmt

RUN rosdep fix-permissions && \
    chown -R trickfire:trickfire /usr/local/lib/python3.12/dist-packages /usr/local/bin && \
    chmod -R a+rX /usr/local/lib/python3.12/dist-packages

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
