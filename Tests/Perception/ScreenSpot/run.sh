#!/bin/bash
# Pass a prepared directory and a new output path. No download or desktop access.
set -euo pipefail
if [[ $# != 2 ]]; then echo "Usage: $0 PREPARED NEW.csv" >&2; exit 2; fi
root="$(cd "$1" && pwd -P)"
output="$(cd "$(dirname "$2")" && pwd -P)/$(basename "$2")"
if [[ -e "$output" || -L "$output" ]]; then echo 'Output already exists' >&2; exit 2; fi
umask 077
cd "$(dirname "$0")"/../../..
dir=Tests/Perception/ScreenSpot
work="$(mktemp -d)"
trap 'rm -r -- "$work"' EXIT
swift build --target VoiceCore -c release
swiftc -parse-as-library -O -warnings-as-errors -I .build/release/Modules \
  .build/release/VoiceCore.build/*.swift.o Sources/EMV/Desktop.swift \
  Sources/EMV/WindowText.swift "$dir/Ground.swift" -o "$work/ground"
"$work/ground" "$root/images" > "$work/positions.jsonl"
python3 -B "$dir/score.py" "$output" --join "$root/desktop.json" "$work/positions.jsonl"
