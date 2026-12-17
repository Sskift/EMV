#!/bin/bash
# The offline predictor never receives the answer key or HF dataset metadata.
set -euo pipefail
if [[ $# != 2 ]]; then echo "Usage: $0 PREPARED NEW.csv" >&2; exit 2; fi
root="$(cd "$1" && pwd -P)"
output="$(cd "$(dirname "$2")" && pwd -P)/$(basename "$2")"
if [[ -e "$output" || -L "$output" ]]; then echo 'Output already exists' >&2; exit 2; fi
umask 077
cd "$(dirname "$0")"/../../..
dir=Tests/Perception/Screen2AX
work="$(mktemp -d)"
trap 'rm -r -- "$work"' EXIT
swift build --target VoiceCore -c release
swiftc -O -parse-as-library -warnings-as-errors -D SCREEN2AX -I .build/release/Modules \
  .build/release/VoiceCore.build/*.swift.o Sources/EMV/Desktop.swift Sources/EMV/WindowText.swift \
  Tests/Perception/ScreenSpot/Ground.swift "$dir/Compare.swift" -o "$work/paired"
"$work/paired" "$root/paired" > "$work/points.jsonl"
python3 -B "$dir/evaluate.py" "$output" --join "$root/key.json" "$work/points.jsonl"
