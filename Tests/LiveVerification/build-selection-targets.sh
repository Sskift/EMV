#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
umask 077
root="$(mktemp -d /tmp/EMVSelection.XXXXXXXX)"
swiftc -parse-as-library -O SelectionTarget.swift -o "$root/target"
for name in EMVEditBare EMVEditMenu; do
  app="$root/$name.app"
  mkdir -p "$app/Contents/MacOS"
  cp "$root/target" "$app/Contents/MacOS/target"
  cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
 <key>CFBundleIdentifier</key><string>io.github.sskift.$name</string>
 <key>CFBundleName</key><string>$name</string>
 <key>CFBundleExecutable</key><string>target</string>
 <key>CFBundlePackageType</key><string>APPL</string>
 <key>CFBundleVersion</key><string>1</string>
 <key>LSMinimumSystemVersion</key><string>14.0</string>
</dict></plist>
PLIST
  codesign --sign - --timestamp=none "$app"
  codesign --verify --strict "$app"
  printf '%s\n' "$app"
done
