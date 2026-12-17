#!/usr/bin/env bash
# Print the private toolchain directory for PATH. Checksums come from
# https://ziglang.org/download/index.json for this exact release.
set -euo pipefail

version=0.17.0
case "$(uname -m)" in
  arm64)
    arch=aarch64
    sha=b607e9b9234790a008116ae5bdb71c6243b84b9fb42a53a9e70fde41c06c536a ;;
  x86_64)
    arch=x86_64
    sha=4f9a1c5269aa17ebda5e6d3c2b89d6cbf36f7d2b22a0306e9ab98f25f95529c6 ;;
  *) echo "Unsupported macOS architecture" >&2; exit 1 ;;
esac

name="zig-$arch-macos-$version"
root="${RUNNER_TEMP:-$HOME/.cache/gastty-tools}"
mkdir -p "$root"
tmp=$(mktemp -d "$root/$name.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
curl -fsSL --retry 3 "https://ziglang.org/download/$version/$name.tar.xz" -o "$tmp/zig.tar.xz"
(cd "$tmp" && echo "$sha  zig.tar.xz" | shasum -a 256 -c - >&2)
tar -xf "$tmp/zig.tar.xz" -C "$tmp"
rm "$tmp/zig.tar.xz"
trap - EXIT
echo "$tmp/$name"
