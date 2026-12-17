#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
tmp=$(mktemp -d /tmp/gastty-key-test.XXXXXXXX)
network=${tmp##*/}
cleanup() {
    docker ps -aq --filter "label=gastty-key-test=$network" | while read -r id; do
        docker rm -f "$id" >/dev/null || true
    done || true
    docker network rm "$network" >/dev/null || true
    for image in alpine debian; do
        docker image rm "gastty-key-test-$image:$network" >/dev/null 2>&1 || true
    done
    rm -rf "$tmp"
}
trap cleanup EXIT
trap 'exit 1' INT TERM HUP
docker network create "$network" >/dev/null
swiftc ../../Sources/TerminalApp/Persistence/PrivateStorage.swift \
    ../../Sources/TerminalApp/SecurityKeys/{SSHKey,KeyInstaller,KeyCommandRunner}.swift main.swift -o "$tmp/install"
for base in alpine:3.21 debian:bookworm-slim; do
    docker build -q --build-arg BASE="$base" -t "gastty-key-test-${base%%:*}:$network" .
done
cd "$tmp"
for file in bootstrap primary backup; do
    ssh-keygen -q -t ed25519 -N '' -f "$file" -C "quoted ' test !"
done
for shell in ash bash dash tcsh fish; do
    base=debian
    if [ "$shell" = ash ]; then base=alpine; fi
    container=$(docker run -d --rm --network "$network" --label "gastty-key-test=$network" \
        -p 127.0.0.1::22 -e PUBLIC_KEY="$(cat bootstrap.pub)" "gastty-key-test-$base:$network" "$shell")
    port=$(docker port "$container" 22/tcp | cut -d: -f2)
    for ((i=0;i<80;i++)); do
        if docker logs "$container" 2>&1 | grep 'Server listening' >/dev/null; then break; fi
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
        test "$(grep -c ssh-ed25519 .ssh/authorized_keys)" -eq 2
        grep -q "different comment" .ssh/authorized_keys'
    docker exec "$container" sh -ec 'cd /home/tester/.ssh
        sed -i "s/^ssh-ed25519/restrict ssh-ed25519/" authorized_keys'
    ./install "$port" bootstrap primary | grep 'Already present' >/dev/null
    docker exec "$container" sh -ec 'cd /home/tester/.ssh
        test "$(grep -c ssh-ed25519 authorized_keys)" -eq 2
        mv authorized_keys original; ln -s original authorized_keys'
    if ./install "$port" bootstrap primary > result; then exit 1; fi
    grep -q 'symlink' result
    docker exec "$container" sh -ec 'cd /home/tester
        mv .ssh old; chmod 555 .'
    if ./install "$port" bootstrap primary > result; then exit 1; fi
    grep -q 'not writable' result
    docker rm -f "$container" >/dev/null
    echo "PASS $base/$shell • 700/600 • two keys • deduplication • independent logins"
done
