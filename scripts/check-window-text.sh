#!/bin/bash
# Only synthetic CoreText images are recognized. No screenshots or event posting.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
trap 'rm -r -- "$tmp"' EXIT
swift build --scratch-path "$tmp/build" --target VoiceCore
build="$(swift build --scratch-path "$tmp/build" --show-bin-path)"
swiftc -parse-as-library -I "$build/Modules" "$build"/VoiceCore.build/*.swift.o \
  Sources/EMV/Desktop.swift Sources/EMV/WindowText.swift Tests/WindowText/*.swift -o "$tmp/test"
"$tmp/test"
