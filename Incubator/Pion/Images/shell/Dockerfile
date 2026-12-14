# syntax=docker/dockerfile:1.7
# The guest shell follows Noodle Computer's UID, workspace, prompt and network contracts.
ARG BASE_IMAGE=docker.io/library/ubuntu:24.04@sha256:224a1869083a311ef3f13648a154ba79832fbef6364d31493642ca03082da254
FROM ${BASE_IMAGE}
LABEL org.opencontainers.image.title="Pion Shell" \
      org.opencontainers.image.description="Ubuntu shell workspace for Pion"

RUN apt-get update \
    && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        ca-certificates iproute2 sudo udhcpc \
    && rm -rf /var/lib/apt/lists/* \
    && if id ubuntu >/dev/null 2>&1; then \
         usermod -l agent -d /home/agent -m ubuntu && groupmod -n agent ubuntu; \
       else \
         groupadd --gid 1000 agent \
         && useradd --uid 1000 --gid agent --create-home --home-dir /home/agent --shell /bin/bash agent; \
       fi \
    && usermod -s /bin/bash agent \
    && mkdir -p /workspace /etc/sudoers.d \
    && chown agent:agent /workspace \
    && printf 'agent ALL=(ALL) NOPASSWD:ALL\n' > /etc/sudoers.d/agent \
    && chmod 0440 /etc/sudoers.d/agent \
    && visudo -cf /etc/sudoers

WORKDIR /workspace
ENV HOME=/home/agent TERM=xterm-256color LANG=C.UTF-8
ENV ENV=/etc/noodle/interactive-shell.sh
COPY --from=shared --chmod=0755 noodle-welcome /usr/local/bin/noodle-welcome
COPY --chmod=0644 brand/welcome.txt /usr/local/bin/noodle-welcome.txt
COPY --from=shared interactive-shell.sh /etc/noodle/interactive-shell.sh
COPY --from=shared verify.sh /usr/local/lib/noodle-image-check
RUN ln -s /etc/noodle/interactive-shell.sh /etc/profile.d/noodle-welcome.sh \
    && printf '\n. /etc/noodle/interactive-shell.sh\n' >> /etc/bash.bashrc \
    && sh /usr/local/lib/noodle-image-check shell

USER agent
CMD ["/bin/bash", "-i"]
