#!/bin/bash
set -euo pipefail
export HOME
HOME=$(mktemp -d)
trap 'rm -rf "$HOME"' EXIT
export GASTTY_SSH_BIN="$HOME/client" GASTTY_PROMPT_PORT=fixture GASTTY_PROMPT_KEY=fixture SSH_ASKPASS=/usr/bin/false
cat > "$GASTTY_SSH_BIN" <<'SH'
#!/bin/bash
if [[ $1 == -G ]]; then
    echo config >> "$HOME/log"
    [[ $POLICY != error ]] || exit 1
    printf 'user tester\nhostname fixture\nport 22\n'
    [[ $POLICY != true ]] || echo 'localcommand true'
    echo "stricthostkeychecking $POLICY"
else
    echo "$TERM $*" >> "$HOME/log"
fi
SH
chmod +x "$GASTTY_SSH_BIN"
cache="$HOME/Library/Caches/com.hampusaberg.Gastty/ssh"
mkdir -p "$cache"
key=$(printf 'user tester\nhostname fixture\nport 22\n' | /usr/bin/openssl dgst -sha256)
echo "xterm-ghostty 9999999999" > "$cache/${key##* }"
for policy in yes accept-new true error; do
    : > "$HOME/log"
    POLICY=$policy /usr/bin/script -q /dev/null /bin/bash "$RESOURCES/gastty-ssh" auto -- fixture </dev/null >/dev/null
    expected=ask
    term=xterm-ghostty
    case $policy in yes|true) expected=yes ;; esac
    case $policy in true|error) term=xterm-256color ;; esac
    [[ $(cat "$HOME/log") == "config
$term -o StrictHostKeyChecking=$expected -o SendEnv COLORTERM TERM_PROGRAM TERM_PROGRAM_VERSION -- fixture" ]]
done
echo "PASS one configuration pass, strict policy, cache reuse and fallback"
