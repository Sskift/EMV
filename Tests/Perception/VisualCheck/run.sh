#!/bin/bash
# Pure in-memory frames. Never launch EMV or an SCStream.
set -euo pipefail
if [[ $# -gt 1 ]]; then echo "Usage: $0 [new.csv]" >&2; exit 2; fi
dir="$(cd "$(dirname "$0")" && pwd -P)"
tmp="$(mktemp -d)"
trap 'rm -r -- "$tmp"' EXIT
swiftc -parse-as-library -O -warnings-as-errors -module-cache-path "$tmp/cache" \
  "$dir/../Hybrid/DisplayChanges.swift" "$dir"/{Guard,Fixture,Replay}.swift -o "$tmp/replay"
"$tmp/replay" > "$tmp/results.csv"
python3 -B "$dir/report.py" "$tmp/results.csv"
if [[ $# == 1 ]]; then
  python3 -B - "$tmp/results.csv" "$1" <<'PY'
import shutil
import sys
with open(sys.argv[1], "rb") as source, open(sys.argv[2], "xb") as target:
    shutil.copyfileobj(source, target)
PY
fi
