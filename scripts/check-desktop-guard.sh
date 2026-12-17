#!/bin/bash
# Type-check against the real SDK, then exercise the same implementation
# with framework imports replaced by in-memory AX and event fixtures.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
trap 'rm -r -- "$tmp"' EXIT
swiftc -parse-as-library -emit-library -static -emit-module -module-name VoiceCore \
  -emit-module-path "$tmp/VoiceCore.swiftmodule" Sources/VoiceCore/*.swift -o "$tmp/libVoiceCore.a"
swiftc -typecheck -I "$tmp" Sources/EMV/Desktop.swift
sed 's/^import AppKit$/import Foundation/; /^import ApplicationServices$/d; /^import Carbon.HIToolbox$/d' \
  Sources/EMV/Desktop.swift > "$tmp/Desktop.swift"
if grep -h '^import ' "$tmp/Desktop.swift" Tests/DesktopGuard/*.swift | grep -Ev '^import (Foundation|VoiceCore)$'; then
  echo "Unexpected framework in the isolated test" >&2
  exit 1
fi
swiftc -parse-as-library -I "$tmp" "$tmp/libVoiceCore.a" "$tmp/Desktop.swift" \
  Tests/DesktopGuard/*.swift -o "$tmp/check"
"$tmp/check"

# The number overlay shares the fixture only. Its tests must not dispatch.
swiftc -typecheck -I "$tmp" Sources/EMV/{Desktop,NumberSelection}.swift
sed '/^import ApplicationServices$/d' Sources/EMV/NumberSelection.swift > "$tmp/NumberSelection.swift"
swiftc -parse-as-library -I "$tmp" "$tmp/libVoiceCore.a" "$tmp"/{Desktop,NumberSelection}.swift \
  Tests/DesktopGuard/FakePlatform.swift Tests/NumberSelection/Check.swift -o "$tmp/numbers"
"$tmp/numbers"

swiftc -parse-as-library -I "$tmp" "$tmp/libVoiceCore.a" "$tmp/Desktop.swift" \
  Tests/DesktopGuard/FakePlatform.swift Tests/LiveVerification/SelectionRefresh.swift \
  -o "$tmp/refresh"
if [[ "$#" -eq 1 && "$1" == "--compare-refresh" ]]; then
  "$tmp/refresh" --compare
else
  "$tmp/refresh"
fi

# The AX transport is still simulated. Only this last executable links
# AppKit for two local, never-shown text editors.
swiftc -parse-as-library -I "$tmp" "$tmp/libVoiceCore.a" "$tmp/Desktop.swift" \
  Tests/DesktopGuard/FakePlatform.swift Tests/LiveVerification/HiddenSelection.swift \
  -o "$tmp/selection"
"$tmp/selection"
