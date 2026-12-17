#!/usr/bin/env bash
# Run after the README Debug build from a logged-in macOS desktop.
# Link the Debug objects with a small test entry point in a temporary app.
# Opens real terminal surfaces and windows, then exits without saving them.
set -euo pipefail
cd "$(dirname "$0")/.."
arch=$(uname -m)
products="$PWD/build/Build/Products/Debug"
objects="build/Build/Intermediates.noindex/Gastty.build/Debug/Gastty.build/Objects-normal/$arch"
if [[ ! -f "$objects/Gastty.LinkFileList" ]]; then
  echo "Build Gastty in Debug with -derivedDataPath build/ first." >&2
  exit 1
fi

tmp=$(mktemp -d "$PWD/build/smoke.XXXXXXXX")
cleanup() {
  # A shell may still be writing history when its PTY closes.
  for delay in 0.1 0.2 0.4; do
    rm -rf "$tmp" 2>/dev/null && return
    sleep "$delay"
  done
  rm -rf "$tmp"
}
trap cleanup EXIT
cp -R "$products/Gastty.app" "$tmp/Smoke.app"
app="$tmp/Smoke.app/Contents"
rm "$app/MacOS/Gastty"
/usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier com.hampusaberg.Gastty.audit' "$app/Info.plist"
inputs=()
while IFS= read -r file; do
  [[ "$file" == */TerminalApp.o ]] || inputs+=("$file")
done < "$objects/Gastty.LinkFileList"

# GhosttyKit has one macOS slice. The native and universal archives have different names.
archive=$(plutil -extract AvailableLibraries.0.LibraryPath raw -o - Frameworks/GhosttyKit.xcframework/Info.plist)
swiftc -parse-as-library -module-name Smoke -target "$arch-apple-macosx13.0" \
  -I "$products" -I "$products/include" -F "$products" \
  -framework Sparkle -framework Carbon -framework Metal -framework MetalKit \
  -framework MetalPerformanceShaders -framework QuartzCore -framework AppKit \
  -framework CoreText -framework UniformTypeIdentifiers -framework UserNotifications \
  -lc++ -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
  scripts/AppKitSmoke.swift "${inputs[@]}" "$products/$archive" \
  -o "$app/MacOS/Gastty"
# Permit the Kitty paste event's follow-up read on the private smoke pasteboard.
printf '\nclipboard-read = ask\n' >> "$app/Resources/default.conf"
cp scripts/smoke-clipboard.py "$tmp/gastty.py"
# Leave a TERM-resistant proxy in the SSH group to exercise escalation.
cat > "$tmp/tunnel" <<'SH'
#!/bin/bash
if [[ $1 == -G ]]; then exit 0; fi
trap '' TERM
/bin/sleep 15 &
echo "$$ $!" >> "$HOME/tunnel-pids"
wait
SH
chmod +x "$tmp/tunnel"
# Isolated destinations exercise Ghostty's real exit notifications.
cat > "$tmp/fixture" <<'SH'
case "${!#}" in
    fixture@lost.invalid) echo disconnected; exit 255 ;;
    fixture@clean.invalid) exit 0 ;;
    fixture@tunnel.invalid) set -- service "$HOME/tunnel" "${@:3}" ;;
esac
SH
sed -i '' '/^unset GASTTY_SSH_BIN/r '"$tmp/fixture" "$app/Resources/gastty-ssh"
codesign --force --sign - "$tmp/Smoke.app"
env HISTFILE=/dev/null CFFIXED_USER_HOME="$tmp" HOME="$tmp" ZDOTDIR="$tmp" XDG_CONFIG_HOME="$tmp/config" \
  "$app/MacOS/Gastty"
