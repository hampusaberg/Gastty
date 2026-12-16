#!/bin/bash
# Submit a ZIP for an app or submit a DMG directly. Staple the original product.
set -euo pipefail
submission=$1
product=$2
result=$(mktemp)
trap 'rm -f "$result"' EXIT
xcrun notarytool submit "$submission" \
    --apple-id "$MACOS_NOTARIZATION_USER" \
    --password "$MACOS_NOTARIZATION_PWD" \
    --team-id "$MACOS_NOTARIZATION_TEAM" \
    --wait --output-format json > "$result"
cat "$result"
if [[ $(plutil -extract status raw "$result") != Accepted ]]; then
    echo "::error::Apple did not accept $submission for notarization"
    exit 1
fi
xcrun stapler staple "$product"
xcrun stapler validate "$product"
codesign --verify --deep --strict --verbose=2 "$product"
