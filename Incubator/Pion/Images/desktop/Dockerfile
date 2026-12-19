# syntax=docker/dockerfile:1.7
# The tested Noodle Computer Desktop is based on Ubuntu 24.04.
ARG DESKTOP_IMAGE=ghcr.io/pdparchitect/noodle-computer-desktop-image@sha256:3c929cbeb7ef368b3690adc93adc545583f514fe5e37bb687c1d5829a5bff75d
FROM ${DESKTOP_IMAGE}
LABEL org.opencontainers.image.title="Pion Desktop"
# The name on the desktop's top bar and terminal window; the base image's own is Noodle Computer.
ENV DESKTOP_DEFAULT_TITLE="Pion"
COPY --from=shared --chmod=0755 noodle-welcome /usr/local/bin/noodle-welcome
COPY --chmod=0644 brand/welcome.txt /usr/local/bin/noodle-welcome.txt
COPY --chmod=0644 brand/desktop-wallpaper.png /usr/share/backgrounds/desktop-wallpaper.png
