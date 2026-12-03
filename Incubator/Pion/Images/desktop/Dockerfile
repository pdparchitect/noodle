# syntax=docker/dockerfile:1.7
# The tested Noodle Computer Desktop is based on Ubuntu 24.04.
ARG DESKTOP_IMAGE=ghcr.io/pdparchitect/noodle-computer-desktop-image@sha256:fa18f61fb7d117dfcd7291031d21a0b4a8d301f2fa49ea7692db54e12d608044
FROM ${DESKTOP_IMAGE}
LABEL org.opencontainers.image.title="Pion Desktop"
COPY --chmod=0644 brand/desktop-wallpaper.png /usr/share/backgrounds/desktop-wallpaper.png
