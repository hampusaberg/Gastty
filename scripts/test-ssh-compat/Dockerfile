ARG BASE=debian:bookworm-slim
FROM bash:3.2 AS legacy
FROM ${BASE}
RUN if [ -f /etc/alpine-release ]; then \
        apk add --no-cache openssh-server openssh-keygen ncurses ncurses-terminfo-base less && \
        adduser -D tester; \
    else \
        apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
            openssh-server ncurses-bin less vim-tiny fish tcsh zsh && \
        useradd -m tester; \
    fi && passwd -d tester && mkdir -p /run/sshd && \
    rm -f /etc/ssh/ssh_host_* && ! infocmp xterm-ghostty 2>/dev/null
COPY --from=legacy /usr/local/bin/bash /usr/local/bin/bash3
COPY start.sh /start.sh
COPY check /check
ENTRYPOINT ["/bin/sh", "/start.sh"]
