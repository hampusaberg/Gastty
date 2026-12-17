#!/bin/sh
set -eu
shell=$(command -v "$1")
sed -i "/^tester:/s|:[^:]*$|:$shell|" /etc/passwd
password=no
case "${2-}" in
    readonly) chown root:root /home/tester; chmod 555 /home/tester ;;
    password) echo "tester:$TEST_PASSWORD" | chpasswd; password=yes ;;
    no-tic) rm "$(command -v tic)" ;;
    broken-tic) ln -sf /bin/false "$(command -v tic)" ;;
esac
touch /home/tester/.zshrc
mkdir -p /home/tester/.ssh
printf '%s\n' "$PUBLIC_KEY" > /home/tester/.ssh/authorized_keys
chown -R tester /home/tester/.ssh
echo GASTTY-READY > /etc/motd
ssh-keygen -A
exec /usr/sbin/sshd -D -e -f /dev/null -o PasswordAuthentication="$password" \
    -o 'Subsystem sftp internal-sftp' -o KbdInteractiveAuthentication=no -o 'AcceptEnv COLORTERM TERM_PROGRAM TERM_PROGRAM_VERSION'
