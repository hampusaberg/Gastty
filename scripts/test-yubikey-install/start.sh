#!/bin/sh
set -eu
shell=$(command -v "$1")
sed -i "/^tester:/s|:[^:]*$|:$shell|" /etc/passwd
# Bootstrap separately so we can exercise the missing ~/.ssh case.
printf '%s\n' "$PUBLIC_KEY" > /etc/ssh/bootstrap
ssh-keygen -A
exec /usr/sbin/sshd -D -e -f /dev/null -o PasswordAuthentication=no -o KbdInteractiveAuthentication=no \
    -o 'AuthorizedKeysFile .ssh/authorized_keys /etc/ssh/bootstrap'
