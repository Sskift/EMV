#!/bin/bash
# Run the fixed, local Chinese prompt and UI change suite.
set -euo pipefail
if [[ $# != 2 ]]; then
  echo "usage: $0 PATH_TO_MINIWOB_PLUSPLUS NEW_RESULTS.csv" >&2
  exit 2
fi
checkout=$1
output=$2
[[ ! -e "$output" && ! -L "$output" ]] || { echo 'Output already exists.' >&2; exit 2; }
root=$(cd "$(dirname "$0")/../../.." && pwd)
tests="$root/Tests/MiniWoB"
revision=63ef788082fc5f51bd8f134ff8135831f6621457
scratch=$(mktemp -d -t emv-zh-web)
trap 'rm -rf "$scratch"' EXIT
mkdir "$scratch/rules"
GIT_NO_REPLACE_OBJECTS=1 git -C "$checkout" archive --format=tar "$revision" miniwob/html \
  | tar -xf - -C "$scratch"
swift build --package-path "$root" --scratch-path "$scratch/build" -c release --target VoiceCore
bin="$scratch/build/release"
swiftc -parse-as-library -O -I "$bin/Modules" "$bin/VoiceCore.build/"*.swift.o \
  "$tests/Policy.swift" "$tests/Surface.swift" "$tests/Robustness/"*.swift -o "$scratch/runner"
"$scratch/runner" "$scratch" "$scratch/episodes.jsonl"
python3 "$tests/Robustness/report.py" "$output" --from-run "$scratch/episodes.jsonl"
