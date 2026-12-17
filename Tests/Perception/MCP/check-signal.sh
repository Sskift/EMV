#!/bin/bash
# Type-check the actual bridge, run only the isolated Foundation variant.
set -euo pipefail
cd "$(dirname "$0")"
tmp="$(mktemp -d)"
trap 'rm -r -- "$tmp"' EXIT
source=../../../Sources/EMV/AXWindowSignal.swift
{
  echo 'enum WindowOwner {'
  awk '/^  static func canTarget\(/ {copy=1} copy {print} copy && /^  }/ {exit}' \
    ../../../Sources/EMV/WindowActions.swift
  echo '}'
} > "$tmp/WindowOwner.swift"
swiftc -warnings-as-errors -typecheck "$tmp/WindowOwner.swift" "$source"

# The executable imports Foundation only. Use the same notification names.
# Permissions, process identity and observer lifetime come from local stubs.
sed '/^import AppKit$/d; s/^import ApplicationServices$/import Foundation/' \
  "$source" > "$tmp/Signal.swift"
grep -Eo 'kAX[A-Za-z]+' "$tmp/Signal.swift" | sort -u | awk '{
  value=substr($1, 2)
  sub(/(Role|Attribute|Notification)$/, "", value)
  print "let " $1 " = \"" value "\""
}' > "$tmp/Names.swift"
if grep -h '^import ' "$tmp"/*.swift SignalChecks.swift SignalMocks.swift | grep -v '^import Foundation$'; then
  echo "Unexpected import in isolated AX signal test" >&2
  exit 1
fi
swiftc -warnings-as-errors -parse-as-library "$tmp"/*.swift SignalMocks.swift SignalChecks.swift -o "$tmp/test"
"$tmp/test"
