#!/bin/bash
set -euo pipefail
if [[ $# -lt 2 || $# -gt 4 ]]; then echo 'Use: run.sh CHECKOUT NEW.ndjson [1..192] [original|later|paint|replaced|stuck]' >&2; exit 2; fi
origin="$1"
output="$(cd "$(dirname "$2")" && pwd -P)/$(basename "$2")"
[[ ! -e "$output" && ! -L "$output" ]] || exit 2
umask 077
w="$(mktemp -d)"
trap 'rm -r -- "$w"' EXIT
mkdir "$w/rules"
GIT_NO_REPLACE_OBJECTS=1 git -C "$origin" archive --format=tar 63ef788082fc5f51bd8f134ff8135831f6621457 miniwob/html |tar -xf - -C "$w"
cd "$(dirname "$0")"/../../..
t=Tests/MiniWoB
swift build -c release --target VoiceCore
swiftc -O -parse-as-library -I .build/release/Modules .build/release/VoiceCore.build/*.swift.o \
  "$t/Policy.swift" "$t/Surface.swift" "$t/Tabs/Changes.swift" "$t/Tabs/Search.swift" -o "$w/tabs"
set -C
"$w/tabs" "$w" "${3:-192}" "${4:-original}" >"$output"
