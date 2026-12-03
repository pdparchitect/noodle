# syntax=docker/dockerfile:1.7
# The tested Noodle Computer Desktop is based on Ubuntu 24.04.
ARG DESKTOP_IMAGE=ghcr.io/pdparchitect/noodle-computer-desktop-image@sha256:ed3c009ddc146e52677945058605047a02768e53211ac3b9ea58462aa35cec2b
FROM ${DESKTOP_IMAGE}
LABEL org.opencontainers.image.title="Pion Desktop"
COPY --chmod=0644 brand/desktop-wallpaper.png /usr/share/backgrounds/desktop-wallpaper.png
