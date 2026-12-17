#!/bin/bash
# Build the offline replay only. Do not launch EMV or a screen capture session.
set -euo pipefail
if [[ $# -gt 1 ]]; then echo "Usage: $0 [new_output.csv]" >&2; exit 2; fi
output=
if [[ $# == 1 ]]; then
  output="$(cd "$(dirname "$1")" && pwd -P)/$(basename "$1")"
  if [[ -e "$output" || -L "$output" ]]; then echo "Output exists" >&2; exit 2; fi
fi
cd "$(dirname "$0")"/../../..
dir=Tests/Perception/Hybrid
temp="$(mktemp -d)"
trap 'rm -r -- "$temp"' EXIT
swift build --target VoiceCore -c release
swiftc -parse-as-library -O -warnings-as-errors -I .build/release/Modules \
  .build/release/VoiceCore.build/*.swift.o Sources/EMV/WindowActions.swift "$dir"/*.swift \
  -o "$temp/replay"
"$temp/replay" > "$temp/observations.csv"
python3 -B "$dir/report.py" "$temp/observations.csv"
if [[ -n "$output" ]]; then
  python3 -B - "$temp/observations.csv" "$output" <<'PY'
import shutil
import sys
with open(sys.argv[1], "rb") as source, open(sys.argv[2], "xb") as target:
    shutil.copyfileobj(source, target)
PY
fi
