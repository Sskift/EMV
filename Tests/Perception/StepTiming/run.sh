#!/bin/bash
# Print CSV to stdout. Generated Swift files and the executable live in /tmp.
set -euo pipefail
export LC_ALL=C
cd "$(dirname "$0")"
tmp="$(mktemp -d /tmp/emv-step-timing.XXXXXXXX)"
trap 'rm -r -- "$tmp"' EXIT
source=../../../Sources/EMV/AXWindowSignal.swift
mock=../MCP/SignalMocks.swift
shasum -a 256 "$source" "$mock" >&2

# As in MCP/check-signal.sh, compile the complete production signal and
# scheduler. Replace the two framework imports, not the timer or callback.
sed '/^import AppKit$/d; s/^import ApplicationServices$/import Foundation/' \
  "$source" > "$tmp/Signal.swift"
grep -Eo 'kAX[A-Za-z]+' "$tmp/Signal.swift" | sort -u | awk '{
  value=substr($1, 2)
  sub(/(Role|Attribute|Notification)$/, "", value)
  print "let " $1 " = \"" value "\""
}' > "$tmp/Names.swift"
if grep -h 'import ' "$tmp"/*.swift "$mock" Timing.swift | grep -v '^import Foundation$'; then
  echo "Unexpected import in the isolated timing executable" >&2
  exit 1
fi
swiftc -swift-version 5 -warnings-as-errors -O -parse-as-library \
  "$tmp"/*.swift "$mock" Timing.swift -o "$tmp/timing"
"$tmp/timing"
