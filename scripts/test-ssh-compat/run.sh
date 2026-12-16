#!/bin/bash
# Run after building Gastty. Requires Docker and macOS /usr/bin/expect.
set -euo pipefail
cd "$(dirname "$0")"
export RESOURCES="${RESOURCES:-$PWD/../../build/Build/Products/Debug/Gastty.app/Contents/Resources}"
test -f "$RESOURCES/gastty-ssh" || { echo "Build Gastty first" >&2; exit 1; }
export TEST_HOME
TEST_HOME=$(mktemp -d /tmp/gastty-test.XXXXXXXX)
network=${TEST_HOME##*/}
cleanup() {
    docker ps -aq --filter "label=gastty-test=$network" | while read -r id; do
        docker rm -f "$id" >/dev/null
    done
    docker network rm "$network" >/dev/null
    rm -rf "$TEST_HOME"
}
docker network create "$network" >/dev/null
trap cleanup EXIT
trap 'exit 1' INT TERM
ssh-keygen -q -t ed25519 -N '' -f "$TEST_HOME/test user's key"
cp "$RESOURCES/gastty-ssh" "$TEST_HOME/"
swiftc ../../Sources/TerminalApp/SavedConnections/SavedConnection.swift main.swift -o "$TEST_HOME/saved"
# Isolate the user's SSH config and log setup attempts separately from logins.
cat > "$TEST_HOME/ssh" <<'SH'
#!/bin/sh
case "$*" in *gastty-terminfo-ok*) echo setup >> "$HOME/probes" ;; esac
exec /usr/bin/ssh -F "$HOME/config" "$@"
SH
chmod +x "$TEST_HOME/ssh"
touch "$TEST_HOME/probes"
for base in alpine:3.21 debian:bookworm-slim ubuntu:16.04; do
    docker build -q --build-arg BASE="$base" -t "gastty-compat-${base%:*}" .
done

start() {
    local id port
    id=$(docker run -d --rm --network "$network" --network-alias "$1" \
        --label "gastty-test=$network" -p 127.0.0.1::22 \
        -e PUBLIC_KEY="$(cat "$TEST_HOME/test user's key.pub")" \
        "gastty-compat-$2" "$3" "${4-}")
    echo "$id" > "$TEST_HOME/$1.id"
    port=$(docker port "$id" 22/tcp | cut -d: -f2)
    printf 'Host %s\n  HostName 127.0.0.1\n  Port %s\n' "$1" "$port" >> "$TEST_HOME/config"
}
start alpine alpine ash
start debian debian bash
start bash3 alpine bash3
start old ubuntu bash
start oldzsh ubuntu zsh
start dash debian dash
start fish debian fish
start tcsh debian tcsh
start minimal alpine ash no-tic
start broken debian bash broken-tic
cat >> "$TEST_HOME/config" <<CONFIG
Host via-jump
  HostName alpine
Host *
  User tester
  IdentityFile "$TEST_HOME/test user's key"
  IdentitiesOnly yes
  StrictHostKeyChecking accept-new
  UserKnownHostsFile $TEST_HOME/known_hosts
  ConnectTimeout 5
CONFIG
for id in $(docker ps -q --filter "label=gastty-test=$network"); do
    for attempt in {1..50}; do
        if docker logs "$id" 2>&1 | grep -q 'Server listening'; then break; fi
        sleep 0.1
    done
done

login() {
    local before
    before=$(wc -l < "$TEST_HOME/probes")
    if ! /usr/bin/expect login.exp "$1" "$2" "$3" "${@:5}" > "$TEST_HOME/log" 2>&1 ||
        [[ $(wc -l < "$TEST_HOME/probes") -ne $((before + $4)) ]]; then
        cat "$TEST_HOME/log" >&2
        echo "FAIL $1 $2 ($4 probes expected)" >&2
        exit 1
    fi
    echo "PASS $1 $2 TERM=$3 probes=$4"
}
# An explicit remote command must run exactly once and keep its stdin.
result=$(printf 'input\n' | HOME="$TEST_HOME" PATH="$TEST_HOME:$PATH" \
    GHOSTTY_SHELL_FEATURES=ssh-env,ssh-terminfo /bin/bash "$RESOURCES/gastty-ssh" \
    shell debian 'cat; echo once >> count; wc -l < count')
[[ $result == $'input\n1' && ! -s $TEST_HOME/probes ]]
echo "PASS remote command and stdin"
login alpine xterm xterm-256color 0
for host in alpine debian bash3 old oldzsh dash tcsh; do
    login "$host" auto xterm-ghostty 1
    login "$host" shell xterm-ghostty 0
done
login fish shell xterm-ghostty 1
login fish auto xterm-ghostty 0
login broken auto xterm-256color 1
login minimal shell xterm-256color 1
login minimal auto xterm-256color 0
# Two logins, including the first setup, must require only two authentications.
for host in fish minimal; do
    count=$(docker logs "$(cat "$TEST_HOME/$host.id")" 2>&1 | grep -c 'Accepted publickey')
    [[ $count == 2 ]] || { echo "FAIL $host had $count authentications" >&2; exit 1; }
    echo "PASS $host reused setup connection"
done
login alpine install xterm-ghostty 1
login via-jump auto xterm-ghostty 1 debian
