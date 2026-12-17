#!/bin/bash
# The build-only path consumes neither a credential nor a model request.
set -euo pipefail
if [[ $# != 2 || ( "$2" != --build-only && "$2" != --allow-38-requests ) ]]; then
  echo "usage: $0 MINIWOB_CHECKOUT --build-only|--allow-38-requests" >&2
  exit 2
fi
if [[ "$2" == --allow-38-requests && -t 0 ]]; then
  echo "Pipe JSON credentials through standard input from a trusted local credential provider." >&2
  exit 2
fi
umask 077
here=$(cd "$(dirname "$0")" && pwd)
project=$(cd "$here/../.." && pwd)
scratch=$(mktemp -d -t emv-verify)
trap 'rm -rf "$scratch"' EXIT
mkdir "$scratch/rules"
revision=63ef788082fc5f51bd8f134ff8135831f6621457
# Don't run any working-tree content from the upstream repository.
GIT_NO_REPLACE_OBJECTS=1 git -C "$1" archive --format=tar "$revision" miniwob/html </dev/null   | tar -xf - -C "$scratch"
swift build --package-path "$project" --scratch-path "$scratch/build" -c release --target VoiceCore </dev/null >&2
bin="$scratch/build/release"
swiftc -parse-as-library -O -I "$bin/Modules" "$bin/VoiceCore.build/"*.swift.o   "$project/Tests/MiniWoB/Surface.swift" "$project/Tests/MiniWoB/Policy.swift" "$here/Cloud.swift"   -o "$scratch/cloud" </dev/null
if [[ "$2" == --build-only ]]; then
  echo "Compiled live harness, no model requests."
  exit 0
fi
"$scratch/cloud" "$scratch" --allow-38-requests
