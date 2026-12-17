#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
swiftc ../../Sources/TerminalApp/Persistence/PrivateStorage.swift \
    ../../Sources/TerminalApp/SecurityKeys/{SSHKey,KeyInstaller,KeyCommandRunner}.swift unit/main.swift -o "$tmp/unit"
"$tmp/unit"
