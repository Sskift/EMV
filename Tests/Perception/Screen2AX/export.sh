#!/bin/bash
# The private intermediate includes candidate text. Keep it outside the repository.
set -euo pipefail
if [[ $# != 3 ]]; then echo "Usage: $0 PREPARED NEW.jsonl labels|geometry" >&2; exit 2; fi
case "$3" in
  labels) mode=EXPORT_LABELS ;;
  geometry) mode=EXPORT_GEOMETRY ;;
  *) exit 2 ;;
esac
root="$(cd "$1" && pwd -P)"
output="$(cd "$(dirname "$2")" && pwd -P)/$(basename "$2")"
if [[ -e "$output" || -L "$output" ]]; then echo 'Output already exists' >&2; exit 2; fi
umask 077
cd "$(dirname "$0")"/../../..
dir=Tests/Perception/Screen2AX
work="$(mktemp -d)"
trap 'rm -r -- "$work"' EXIT
swift build --target VoiceCore -c release
swiftc -O -parse-as-library -warnings-as-errors -D SCREEN2AX -D "$mode" -I .build/release/Modules \
  .build/release/VoiceCore.build/*.swift.o Sources/EMV/Desktop.swift Sources/EMV/WindowText.swift \
  Tests/Perception/ScreenSpot/Ground.swift "$dir/Compare.swift" "$dir/Export.swift" -o "$work/labels"
set -C
"$work/labels" "$root/paired" >"$output"
