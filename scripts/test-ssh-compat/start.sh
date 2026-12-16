#!/bin/sh
set -eu
shell=$(command -v "$1")
sed -i "/^tester:/s|:[^:]*$|:$shell|" /etc/passwd
case "${2-}" in
    no-tic) rm "$(command -v tic)" ;;
    broken-tic) ln -sf /bin/false "$(command -v tic)" ;;
esac
touch /home/tester/.zshrc
mkdir -p /home/tester/.ssh
printf '%s\n' "$PUBLIC_KEY" > /home/tester/.ssh/authorized_keys
chown -R tester /home/tester/.ssh
echo GASTTY-READY > /etc/motd
ssh-keygen -A
exec /usr/sbin/sshd -D -e -f /dev/null -o PasswordAuthentication=no \
    -o KbdInteractiveAuthentication=no -o 'AcceptEnv COLORTERM TERM_PROGRAM TERM_PROGRAM_VERSION'
