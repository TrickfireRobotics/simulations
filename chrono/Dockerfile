ARG VSG_CHRONO_TAG=latest
FROM ghcr.io/trickfirerobotics/simulations-vsg-chrono:${VSG_CHRONO_TAG}

ARG DEBIAN_FRONTEND=noninteractive
ARG TZ=America/Los_Angeles

RUN if [ -d /home/trickfire/chrono ] && [ ! -d /opt/chrono ]; then \
        mv /home/trickfire/chrono /opt/chrono; \
    fi

RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    --mount=type=cache,target=/var/lib/apt,sharing=locked \
    apt-get update && apt-get install -y --no-install-recommends \
    clang-format clangd gdb locales sudo zsh zsh-autosuggestions zsh-syntax-highlighting && \
    locale-gen en_US.UTF-8

RUN userdel ubuntu 2>/dev/null || true; \
    useradd trickfire --uid 1000 --home-dir /home/trickfire --shell /usr/bin/zsh --no-log-init && \
    mkdir -p /home/trickfire && \
    echo "trickfire ALL=(ALL) NOPASSWD: ALL" > /etc/sudoers.d/trickfire && \
    chown -R trickfire:trickfire /home/trickfire

ENV LANG=en_US.UTF-8
ENV VSG_INSTALL_DIR=/opt/vsg
ENV CMAKE_PREFIX_PATH=/opt/vsg
ENV LD_LIBRARY_PATH=/opt/vsg/lib:/opt/chrono/build/lib

WORKDIR /workspace/chrono
USER trickfire
