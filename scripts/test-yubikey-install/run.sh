#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
tmp=$(mktemp -d)
container=
cleanup() {
    if [ -n "$container" ]; then docker rm -f "$container" >/dev/null; fi
    rm -rf "$tmp"
}
trap cleanup EXIT
swiftc ../../Sources/TerminalApp/SecurityKeys/{SSHKey,KeyInstaller}.swift main.swift -o "$tmp/install"
for base in alpine:3.21 debian:bookworm-slim; do
    docker build -q --build-arg BASE="$base" -t "gastty-key-test:${base%%:*}" .
done
cd "$tmp"
for file in bootstrap primary backup; do
    ssh-keygen -q -t ed25519 -N '' -f "$file" -C "quoted ' test !"
done
for shell in ash bash dash tcsh fish; do
    base=debian
    if [ "$shell" = ash ]; then base=alpine; fi
    container=$(docker run -d -p 127.0.0.1::22 -e PUBLIC_KEY="$(cat bootstrap.pub)" "gastty-key-test:$base" "$shell")
    port=$(docker port "$container" 22/tcp | cut -d: -f2)
    for ((i=0;i<80;i++)); do
        if docker logs "$container" 2>&1 | grep -q 'Server listening'; then break; fi
        sleep 0.1
    done
    echo "[127.0.0.1]:$port $(docker exec "$container" cat /etc/ssh/ssh_host_ed25519_key.pub)" > known_hosts
    ./install "$port" bootstrap primary
    # Change the comment and remove the final newline before installing both.
    docker exec "$container" sh -ec 'cd /home/tester/.ssh
        key=$(cat authorized_keys); printf "%s different comment" "$key" > authorized_keys'
    ./install "$port" bootstrap primary backup
    ./install "$port" bootstrap primary backup
    docker exec "$container" sh -ec 'cd /home/tester
        test "$(stat -c %a .ssh)" = 700
        test "$(stat -c %a .ssh/authorized_keys)" = 600
        test "$(wc -l < .ssh/authorized_keys)" -eq 2
        grep -q "different comment" .ssh/authorized_keys'
    docker rm -f "$container" >/dev/null
    container=
    echo "PASS $base/$shell • 700/600 • two keys • deduplication • independent logins"
done
