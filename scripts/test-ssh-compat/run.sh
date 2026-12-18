#!/bin/bash
# Run after building Gastty. Requires Docker and macOS /usr/bin/expect.
set -euo pipefail
cd "$(dirname "$0")"
export RESOURCES="${RESOURCES:-$PWD/../../build/Build/Products/Debug/Gastty.app/Contents/Resources}"
test -f "$RESOURCES/gastty-ssh" || { echo "Build Gastty first" >&2; exit 1; }
/bin/bash config.sh
export TEST_HOME
TEST_HOME=$(mktemp -d /tmp/gastty-test.XXXXXXXX)
network=${TEST_HOME##*/}
cleanup() {
    docker ps -aq --filter "label=gastty-test=$network" | while read -r id; do
        docker rm -f "$id" >/dev/null || true
    done || true
    docker network rm "$network" >/dev/null || true
    for image in alpine debian ubuntu; do
        docker image rm "gastty-compat-$image:$network" >/dev/null 2>&1 || true
    done
    rm -rf "$TEST_HOME"
}
trap cleanup EXIT
trap 'exit 1' INT TERM HUP
docker network create "$network" >/dev/null
mkdir "$TEST_HOME/.ssh"
ln -s "$RESOURCES/terminfo" "$TEST_HOME/terminfo"
ssh-keygen -q -t ed25519 -N '' -f "$TEST_HOME/test user's key"
cp "$RESOURCES/gastty-ssh" "$TEST_HOME/"
swiftc ../../Sources/TerminalApp/SSHModels/{DropPaths,PortForward,SFTPUpload,SSHService}.swift ../../Sources/TerminalApp/SavedConnections/SavedConnection.swift \
    ../../Sources/TerminalApp/Persistence/PrivateStorage.swift \
    ../../Sources/TerminalApp/SecurityKeys/{SSHKey,KeyInstaller,KeyCommandRunner}.swift main.swift -o "$TEST_HOME/saved"
# Isolate the user's SSH config and log setup attempts separately from logins.
cat > "$TEST_HOME/ssh" <<'SH'
#!/bin/bash
# Keep the fixture provider away from OpenSSH. Check that the launcher
# forwards it to both the setup probe and final multiplexed session.
args=()
while (( $# )); do
    if [[ $1 == -I && $2 == fake-provider ]]; then
        echo provider >> "$HOME/providers"
        shift 2
    else
        args+=("$1")
        shift
    fi
done
set -- "${args[@]}"
if [ "$1" != -G ]; then
    printf '%s\n' "$*" >> "$HOME/calls"
fi
case "$*" in
    *"gastty-terminfo- ok"*)
        echo setup >> "$HOME/probes"
        case "${INTERRUPT-}" in
            signal)
                for arg do
                    case $arg in ControlPath=*) echo "${arg#ControlPath=}" > "$HOME/socket" ;; esac
                done
                echo SETUP-STARTED >&2
                exec sleep 30 ;;
            status) exit 130 ;;
            failure) exit 255 ;;
        esac ;;
esac
exec /usr/bin/ssh -F "$HOME/.ssh/config" "$@"
SH
chmod +x "$TEST_HOME/ssh"
# Inspect the actual forwarding invocation without opening a connection.
cat > "$TEST_HOME/jump-ssh" <<'SH'
#!/bin/bash
if [[ $1 == -G ]]; then
    exec /usr/bin/ssh -F /dev/null -o "StrictHostKeyChecking=$POLICY" "$@"
fi
printf '%s\n' "$*"
SH
chmod +x "$TEST_HOME/jump-ssh"
for policy in no accept-new yes; do
    expected=ask
    if [[ $policy == yes ]]; then expected=yes; fi
    forwarded=$(POLICY="$policy" GASTTY_PROMPT_PORT=fixture GASTTY_PROMPT_KEY=fixture SSH_ASKPASS=/usr/bin/false \
        /bin/bash "$RESOURCES/gastty-ssh" jump "$TEST_HOME/jump-ssh" -W '[target]:22' -- tester@gate)
    [[ $forwarded == "-o StrictHostKeyChecking=$expected -W [target]:22 -- tester@gate" ]]
done
echo "PASS jump host confirmation kept strict policies and upgraded automatic acceptance"
touch "$TEST_HOME/probes"
for base in alpine:3.21 debian:bookworm-slim ubuntu:16.04; do
    docker build -q --build-arg BASE="$base" -t "gastty-compat-${base%:*}:$network" .
done

openssl rand -hex 16 > "$TEST_HOME/password"
cat > "$TEST_HOME/askpass" <<'SH'
#!/bin/sh
if [ "$1" = --gastty ] && [ "$2" = authenticated ]; then
    echo authenticated >> "$HOME/completions"
    exit 0
fi
case "$1" in
    *"yes/no"*)
        printf '%s\n' "$1" | grep -Fq "$(cat "$HOME/expected-fingerprint")" || exit 1
        echo confirmed >> "$HOME/host-confirmations"
        echo yes
        exit 0 ;;
esac
echo prompt >> "$HOME/prompts"
cat "$HOME/password"
SH
chmod +x "$TEST_HOME/askpass"
# A persistent master requests confirmation via askpass, outside Expect's PTY.
cat > "$TEST_HOME/confirm" <<'SH'
#!/bin/sh
test "$SSH_ASKPASS_PROMPT" = confirm || exit 1
echo confirmed >> "$HOME/confirmations"
SH
chmod +x "$TEST_HOME/confirm"

start() {
    local id port
    id=$(docker run -d --rm --network "$network" --network-alias "$1" \
        --label "gastty-test=$network" -p 127.0.0.1::22 \
        -e TEST_PASSWORD="$(cat "$TEST_HOME/password")" \
        -e PUBLIC_KEY="$(cat "$TEST_HOME/test user's key.pub")" \
        "gastty-compat-$2:$network" "$3" "${4-}")
    echo "$id" > "$TEST_HOME/$1.id"
    port=$(docker port "$id" 22/tcp | cut -d: -f2)
    printf 'Host %s\n  HostName 127.0.0.1\n  Port %s\n' "$1" "$port" >> "$TEST_HOME/.ssh/config"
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
start readonly debian bash readonly
start master alpine ash
start shared alpine ash
start separate alpine ash
start final alpine ash
stale_hosts=(stale-auto stale-yes stale-ask stale-autoask)
for host in "${stale_hosts[@]}"; do
    start "$host" alpine ash
    printf '  ControlMaster %s\n' "${host#stale-}" >> "$TEST_HOME/.ssh/config"
done
start password debian bash password
start password-separate debian bash password
start local-command alpine ash
start private alpine ash
start forwarded alpine ash
cat >> "$TEST_HOME/.ssh/config" <<CONFIG
Host debian
  ClearAllForwardings yes
Host master
  ControlMaster yes
Host shared
  ControlMaster yes
  ControlPath $TEST_HOME/shared.socket
  ControlPersist 30s
Host stale-*
  ControlPath $TEST_HOME/%n.socket
  ControlPersist 30s
Host separate password-separate
  ControlPath none
Host local-command
  PermitLocalCommand yes
  LocalCommand echo ran >> $TEST_HOME/local-command
Host password password-separate
  PubkeyAuthentication no
  PreferredAuthentications password
Host via-jump
  HostName alpine
  # The final pass also matches Host alpine. Use its Docker-internal port.
  Port 22
Host *
  User tester
  IdentityFile "$TEST_HOME/test user's key"
  IdentitiesOnly yes
  StrictHostKeyChecking accept-new
  UserKnownHostsFile $TEST_HOME/known_hosts
  ConnectTimeout 5
Match final originalhost final
  ControlPath none
CONFIG
for file in "$TEST_HOME"/*.id; do
    id=$(cat "$file")
    for _ in {1..50}; do
        logs=$(docker logs "$id" 2>&1) || break
        if [[ $logs == *"Server listening"* ]]; then break; fi
        sleep 0.1
    done
    if [[ $logs != *"Server listening"* ]]; then
        echo "FAIL sshd did not start for $file" >&2
        echo "$logs" >&2
        exit 1
    fi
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
# Fish runs the registration hook on the first prompt.
docker exec -i -e TERM=xterm -e GHOSTTY_SHELL_FEATURES=ssh-env,ssh-terminfo \
    "$(cat "$TEST_HOME/fish.id")" fish -ic '
        function ssh; echo preserved; end
        source -; and __ghostty_setup; and ssh
    ' < "$RESOURCES/ghostty/shell-integration/fish/vendor_conf.d/ghostty-shell-integration.fish" |
    grep preserved >/dev/null
echo "PASS fish kept user ssh function"
docker exec -i -e TERM=xterm -e GHOSTTY_SHELL_FEATURES=ssh-env,ssh-terminfo \
    -e GHOSTTY_RESOURCES_DIR=/missing "$(cat "$TEST_HOME/fish.id")" fish -ic '
        source -; and __ghostty_setup; and functions -q ssh; and ssh -V
    ' < "$RESOURCES/ghostty/shell-integration/fish/vendor_conf.d/ghostty-shell-integration.fish" >/dev/null 2>&1
echo "PASS fish used system ssh without launcher"
result=$(docker exec -i -e TERM=xterm -e GHOSTTY_SHELL_FEATURES=ssh-env,ssh-terminfo \
    -e GHOSTTY_RESOURCES_DIR=/tmp/fixture/ghostty "$(cat "$TEST_HOME/fish.id")" fish -ic '
        mkdir -p /tmp/fixture/ghostty
        echo "echo \$*; exit \$2" > /tmp/fixture/gastty-ssh
        source -; and __ghostty_setup; and for code in 0 7 255; ssh $code; echo status $status; end
    ' < "$RESOURCES/ghostty/shell-integration/fish/vendor_conf.d/ghostty-shell-integration.fish" 2>/dev/null)
[[ $result == *$'shell 0\nstatus 0\nshell 7\nended 7\nstatus 7\nshell 255\nended 255\nstatus 255'* ]]
echo "PASS fish reported failed logins to the launcher and kept their status"
"$TEST_HOME/saved" fish drop "$TEST_HOME/expected" |
    docker exec -i "$(cat "$TEST_HOME/fish.id")" fish --no-config > "$TEST_HOME/actual"
cmp "$TEST_HOME/expected" "$TEST_HOME/actual"
echo "PASS quoted paths in fish"

# An explicit remote command must run exactly once and keep its stdin.
result=$(printf 'input\n' | HOME="$TEST_HOME" PATH="$TEST_HOME:$PATH" \
    GHOSTTY_SHELL_FEATURES=ssh-env,ssh-terminfo /bin/bash "$RESOURCES/gastty-ssh" \
    shell debian 'cat; echo once >> count; wc -l < count')
[[ $result == $'input\n1' && ! -s $TEST_HOME/probes ]]
echo "PASS remote command and stdin"
/usr/bin/python3 tunnel.py "$TEST_HOME/saved"
"$TEST_HOME/saved" debian exercise
docker exec "$(cat "$TEST_HOME/debian.id")" sh -c 'test "$(cat "/home/tester/quote '\'' [*] 雪")" = replacement'
echo "PASS SFTP literal name, refused overwrite and atomic replacement"
/usr/bin/expect regressions.exp "${stale_hosts[@]}"
login alpine xterm xterm-256color 0
for host in alpine debian bash3 old oldzsh dash tcsh; do
    login "$host" auto xterm-ghostty 1
    login "$host" shell xterm-ghostty 0
done
login fish shell xterm-ghostty 1 -L 127.0.0.1:10211:localhost:22 -o ClearAllForwardings=no
grep -q 'ClearAllForwardings=yes .*ClearAllForwardings=no .*fish .*gastty-terminfo-' "$TEST_HOME/calls"
echo "PASS terminfo probe disables forwarding before login options"
login fish auto xterm-ghostty 0
login debian shell xterm-ghostty 0 -D 1080 -R 10210:localhost:22 -o ClearAllForwardings=yes -t
login debian command xterm-ghostty 0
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

login readonly auto xterm-256color 1
login master auto xterm-ghostty 1
login separate auto xterm-ghostty 1
login final auto xterm-ghostty 1
# regressions.exp left a dead socket at each configured path.
for host in "${stale_hosts[@]}"; do
    [[ -S $TEST_HOME/$host.socket ]]
    : > "$TEST_HOME/confirmations"
    login "$host" auto xterm-ghostty 1
    /usr/bin/ssh -F "$TEST_HOME/.ssh/config" -o ControlMaster=no -O check "$host"
    : > "$TEST_HOME/calls"
    login "$host" auto xterm-ghostty 0
    if [[ $host == stale-*ask ]]; then
        [[ $(wc -l < "$TEST_HOME/confirmations") -ge 2 ]]
        echo "PASS $host requested master confirmations"
    fi
    if [[ $host == stale-auto || $host == stale-autoask ]]; then
        [[ $(wc -l < "$TEST_HOME/calls") -eq 1 ]]
        echo "PASS cached ControlMaster ${host#stale-} skipped socket check"
    fi
    /usr/bin/ssh -F "$TEST_HOME/.ssh/config" -o ControlMaster=no -O exit "$host"
done
login shared auto xterm-ghostty 1
[[ -S $TEST_HOME/shared.socket ]]
login shared install xterm-ghostty 1
login shared auto xterm-ghostty 0
/usr/bin/ssh -F "$TEST_HOME/.ssh/config" -o ControlMaster=no -O exit shared
native_login() {
    docker exec "$(cat "$TEST_HOME/$1.id")" cat /etc/ssh/ssh_host_ed25519_key.pub |
        ssh-keygen -lf - | awk '{print $2}' > "$TEST_HOME/expected-fingerprint"
    : > "$TEST_HOME/prompts"
    : > "$TEST_HOME/completions"
    GASTTY_PROMPT_PORT=fixture GASTTY_PROMPT_KEY=fixture SSH_ASKPASS_REQUIRE=force SSH_ASKPASS="$TEST_HOME/askpass" \
        login "$1" provider "$2" "$3"
}
native_login password xterm-ghostty 1
[[ $(wc -l < "$TEST_HOME/host-confirmations") -eq 1 ]]
echo "PASS first contact asked for the full expected fingerprint"
[[ -s $TEST_HOME/completions ]]
echo "PASS saved session signalled successful authentication"
[[ $(wc -l < "$TEST_HOME/prompts") -eq 1 ]]
[[ $(wc -l < "$TEST_HOME/providers") -ge 4 ]]
echo "PASS fake -I provider reached probe and session, SSH_ASKPASS prompted once"
native_login password-separate xterm-ghostty 1
[[ $(wc -l < "$TEST_HOME/prompts") -eq 2 && ! -s $TEST_HOME/completions ]]
echo "PASS ControlPath none kept native askpass available for both authentications"
native_login local-command xterm-256color 0
[[ $(cat "$TEST_HOME/local-command") == ran && ! -s $TEST_HOME/completions ]]
echo "PASS user LocalCommand ran once"
unshared=(-o ControlMaster=no -o ControlPath=none -o ControlPersist=no)
GASTTY_SSH_PRIVATE=1 login private provider xterm-ghostty 1 "${unshared[@]}"
: > "$TEST_HOME/calls"
login forwarded provider xterm-ghostty 1 -L 127.0.0.1:10212:localhost:22 "${unshared[@]}"
if grep -q 'ControlPath=/tmp/gastty-ssh' "$TEST_HOME/calls"; then exit 1; fi
echo "PASS saved forwards stay on their own connection"
for host in master separate final shared "${stale_hosts[@]}" password password-separate local-command private forwarded; do
    expected=1
    if [[ $host == separate || $host == password-separate || $host == final || $host == forwarded ]]; then expected=2; fi
    count=$(docker logs "$(cat "$TEST_HOME/$host.id")" 2>&1 | grep -c 'Accepted ')
    [[ $count == "$expected" ]] || { echo "FAIL $host had $count authentications" >&2; exit 1; }
    echo "PASS $host authentications=$count"
done

cache="$TEST_HOME/Library/Caches/com.hampusaberg.Gastty/ssh"
[[ $(stat -f '%Lp' "$cache") == 700 ]]
for entry in "$cache"/*; do
    [[ -f $entry && $(stat -f '%Lp' "$entry") == 600 ]]
    grep -Eq '^xterm-(ghostty|256color) [0-9]+$' "$entry"
done
[[ -z $(find "$cache" -name '.entry.*' -print -quit) ]]
echo "PASS private SSH cache and temporary file cleanup"
