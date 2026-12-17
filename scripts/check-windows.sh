#!/bin/bash
# Offline. Simulated identifiers and never-shown AppKit test windows only.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
swift build --scratch-path "$tmp/build" --target VoiceCore
build="$(swift build --scratch-path "$tmp/build" --show-bin-path)"
swiftc -parse-as-library -I "$build/Modules" "$build"/VoiceCore.build/*.swift.o \
  Sources/EMV/{WindowActions,SpokenWindow}.swift Tests/Windows/*.swift -o "$tmp/windows"
"$tmp/windows"

bash Tests/DesktopObservation/check.sh
