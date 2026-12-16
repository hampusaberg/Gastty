ARG BASE
FROM ${BASE}
RUN if [ -f /etc/alpine-release ]; then \
        apk add --no-cache openssh-server openssh-keygen && adduser -D tester; \
    else \
        apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
            openssh-server tcsh fish && useradd -m tester; \
    fi && passwd -d tester && mkdir -p /run/sshd && rm -f /etc/ssh/ssh_host_*
COPY start.sh /start.sh
ENTRYPOINT ["/bin/sh", "/start.sh"]
