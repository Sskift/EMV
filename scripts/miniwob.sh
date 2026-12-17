#!/bin/bash
# Usage: scripts/miniwob.sh /path/to/miniwob-plusplus /tmp/results.csv [seeds-per-task [first-seed]]
set -euo pipefail
if [[ $# -lt 2 || $# -gt 4 ]]; then
  echo "usage: $0 PATH_TO_MINIWOB_PLUSPLUS NEW_RESULTS.csv [seeds-per-task [first-seed]]" >&2
  exit 2
fi
checkout=$1
output=$2
seeds=64
first=1000
if [[ $# -ge 3 ]]; then seeds=$3; fi
if [[ $# == 4 ]]; then first=$4; fi
[[ $first =~ ^(0|[1-9][0-9]{0,5})$ ]] || { echo 'Expected first seed in 0 to 999999.' >&2; exit 2; }
[[ $seeds =~ ^([1-9][0-9]{0,2}|1000)$ ]] || { echo 'Expected 1 to 1000 seeds.' >&2; exit 2; }
[[ ! -e "$output" && ! -L "$output" ]] || { echo 'Output already exists.' >&2; exit 2; }
project=$(cd "$(dirname "$0")/.." && pwd)
revision=63ef788082fc5f51bd8f134ff8135831f6621457
scratch=$(mktemp -d -t emv-miniwob)
trap 'rm -rf "$scratch"' EXIT
mkdir "$scratch/rules"
# Only serve the pinned tree. Never use edited or untracked task files.
GIT_NO_REPLACE_OBJECTS=1 git -C "$checkout" archive --format=tar "$revision" miniwob/html \
  | tar -xf - -C "$scratch"

swift build --package-path "$project" --scratch-path "$scratch/build" -c release --target VoiceCore
bin="$scratch/build/release"
swiftc -parse-as-library -O -I "$bin/Modules" "$bin/VoiceCore.build/"*.swift.o \
  "$project/Tests/MiniWoB/"*.swift -o "$scratch/runner"
"$scratch/runner" "$scratch" "$scratch/episodes.jsonl" "$seeds" "$first"
python3 "$project/scripts/miniwob_report.py" "$output" --from-run "$scratch/episodes.jsonl" --seeds "$seeds" --first-seed "$first"
