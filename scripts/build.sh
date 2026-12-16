#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
config="${CONFIG:-release}"
swift build -c "$config" --product EMV
bundle="dist/EMV.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
cp Info.plist "$bundle/Contents/"
cp ".build/$config/EMV" "$bundle/Contents/MacOS/"
if [[ -e scripts/icon.swift ]]; then
  swift scripts/icon.swift
  iconutil -c icns dist/EMV.iconset -o "$bundle/Contents/Resources/EMV.icns"
fi
codesign --force --sign "${EMV_SIGN_ID:--}" --timestamp=none "$bundle"
codesign --verify --strict "$bundle"
plutil -lint "$bundle/Contents/Info.plist"
