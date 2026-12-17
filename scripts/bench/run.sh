#!/bin/zsh
set -eu
exec /usr/bin/python3 -B "${0:A:h}/bench.py" "$@"
