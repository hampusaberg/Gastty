#!/usr/bin/env bash
# Builds libghostty as an xcframework that our Swift app can link against.
#
# Output: Frameworks/GhosttyKit.xcframework/
#
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
GHOSTTY="$ROOT/vendor/ghostty"
OUT="$ROOT/Frameworks"

if ! command -v zig >/dev/null || [[ "$(zig version)" != 0.17.0 ]]; then
  echo "error: Ghostty 1.4 requires Zig 0.17.0 on PATH. See scripts/install-zig.sh." >&2
  exit 1
fi

if [ ! -f "$GHOSTTY/build.zig" ]; then
  echo "error: $GHOSTTY missing — run: git submodule update --init --recursive" >&2
  exit 1
fi

mkdir -p "$OUT"

cd "$GHOSTTY"

# Gastty supports Apple Silicon only, so development and release both use
# the native arm64 slice.
XCFRAMEWORK_TARGET="${XCFRAMEWORK_TARGET:-native}"

echo "==> Building libghostty xcframework (target=$XCFRAMEWORK_TARGET, takes a few minutes)…"
zig build \
  -Doptimize=fast \
  -Demit-xcframework=true \
  -Demit-macos-app=false \
  "-Dxcframework-target=$XCFRAMEWORK_TARGET"

# Ghostty installs the xcframework under macos/GhosttyKit.xcframework by default.
SRC_XCF="$GHOSTTY/macos/GhosttyKit.xcframework"
if [ ! -d "$SRC_XCF" ]; then
  # Fallback path in newer builds
  SRC_XCF="$GHOSTTY/zig-out/GhosttyKit.xcframework"
fi
if [ ! -d "$SRC_XCF" ]; then
  echo "error: xcframework not found after build. Searched:" >&2
  echo "  $GHOSTTY/macos/GhosttyKit.xcframework" >&2
  echo "  $GHOSTTY/zig-out/GhosttyKit.xcframework" >&2
  exit 2
fi

# Sync the framework into our Frameworks/ dir
rm -rf "$OUT/GhosttyKit.xcframework"
cp -R "$SRC_XCF" "$OUT/GhosttyKit.xcframework"

echo "==> xcframework ready at $OUT/GhosttyKit.xcframework"

# --- Copy resources (terminfo + shell-integration) -----------------
# Ghostty auto-discovers these by walking from the executable upward looking
# for a `terminfo/78/xterm-ghostty` sentinel. We put them into Resources/ so
# XcodeGen picks them up into the bundle.
RES_OUT="$ROOT/Resources"
SRC_RES="$GHOSTTY/zig-out/share"

rm -rf "$RES_OUT/terminfo" "$RES_OUT/ghostty"
mkdir -p "$RES_OUT/terminfo/78" "$RES_OUT/ghostty"

cp "$SRC_RES/terminfo/78/xterm-ghostty" "$RES_OUT/terminfo/78/"
cp -R "$SRC_RES/ghostty/shell-integration" "$RES_OUT/ghostty/"
python3 "$ROOT/scripts/adapt-ssh.py" "$RES_OUT/ghostty/shell-integration"
if [ -d "$SRC_RES/ghostty/themes" ]; then
  cp -R "$SRC_RES/ghostty/themes" "$RES_OUT/ghostty/"
fi

echo "==> Resources copied to $RES_OUT"
