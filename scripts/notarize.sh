#!/bin/bash
# Submit a ZIP for an app or submit a DMG directly. Staple the original product.
set -euo pipefail
submission=$1
product=$2
result=$(mktemp)
trap 'rm -f "$result"' EXIT
status=0
xcrun notarytool submit "$submission" \
    --apple-id "$MACOS_NOTARIZATION_USER" \
    --password "$MACOS_NOTARIZATION_PWD" \
    --team-id "$MACOS_NOTARIZATION_TEAM" \
    --wait --output-format json > "$result" || status=$?
cat "$result"
if ((status != 0)); then
    echo "::error::notarytool submit failed with exit status $status"
    exit "$status"
fi
if [[ $(plutil -extract status raw "$result" 2>/dev/null || true) != Accepted ]]; then
    echo "::error::Apple did not accept $submission for notarization"
    if id=$(plutil -extract id raw "$result" 2>/dev/null) && [[ -n "$id" ]]; then
        xcrun notarytool log "$id" \
            --apple-id "$MACOS_NOTARIZATION_USER" \
            --password "$MACOS_NOTARIZATION_PWD" \
            --team-id "$MACOS_NOTARIZATION_TEAM" || true
    fi
    exit 1
fi
xcrun stapler staple "$product"
xcrun stapler validate "$product"
codesign --verify --deep --strict --verbose=2 "$product"
