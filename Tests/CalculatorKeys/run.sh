#!/bin/bash
# Only VoiceCore and a synthetic keypad. No AppKit or desktop executor.
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp="$(mktemp -d)"
trap 'rm -r -- "$tmp"' EXIT
swiftc -module-cache-path "$tmp/cache" -parse-as-library -emit-library -static \
  -emit-module -module-name VoiceCore -emit-module-path "$tmp/VoiceCore.swiftmodule" \
  Sources/VoiceCore/*.swift -o "$tmp/libVoiceCore.a"
swiftc -module-cache-path "$tmp/cache" -parse-as-library -I "$tmp" "$tmp/libVoiceCore.a" \
  Tests/CalculatorKeys/Replay.swift -o "$tmp/replay"
"$tmp/replay"
