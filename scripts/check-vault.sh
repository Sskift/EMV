#!/bin/bash
# Opt-in, macOS only. Uses a random service for one non-secret fixture.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release --target VoiceCore
build="$(swift build -c release --show-bin-path)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
sed "s/io.github.sskift.EMV/io.github.sskift.EMV.Test.$(uuidgen)/g" \
  Sources/EMV/Settings.swift > "$tmp/Fixture.swift"
swiftc -parse-as-library -O -I "$build/Modules" "$build"/VoiceCore.build/*.swift.o \
  "$tmp/Fixture.swift" Tests/Vault/SilentCheck.swift -o "$tmp/owner"
cp "$tmp/owner" "$tmp/other"
codesign --force --sign - --identifier io.github.sskift.EMV.Test.Other "$tmp/other"
"$tmp/owner"
echo "PASS Isolated test entry removed"
