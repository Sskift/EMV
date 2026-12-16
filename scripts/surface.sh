#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
app="dist/EMVSurface.app"
mkdir -p "$app/Contents/MacOS"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>io.github.sskift.EMVSurface</string>
<key>CFBundleName</key><string>EMVSurface</string>
<key>CFBundleExecutable</key><string>EMVSurface</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
</dict></plist>
PLIST
swiftc -parse-as-library -O Tests/Surface/Surface.swift -o "$app/Contents/MacOS/EMVSurface"
codesign --force --sign "${EMV_SIGN_ID:--}" --timestamp=none "$app"
codesign --verify --strict "$app"
if [[ "${1:-}" == "--open" ]]; then open "$app"; fi
