#!/bin/bash
# Pure in-memory check of an existing skfiy-next checkout. Do not build or run its app.
set -euo pipefail
checkout="$(cd "${1:?Pass the path to an existing skfiy-next checkout}" && pwd -P)"
cd "$(dirname "$0")"
ref=e2918e79da7e3e0a0bc2cbd4341940f28e7fe7df
tmp="$(mktemp -d)"
trap 'rm -r -- "$tmp"' EXIT
# Only the generic class is required. Never read the working tree or fetch refs.
export GIT_NO_LAZY_FETCH=1 GIT_NO_REPLACE_OBJECTS=1
git -C "$checkout" cat-file blob "$ref:LICENSE" > "$tmp/LICENSE"
cmp "$tmp/LICENSE" SKFIY-LICENSE.txt
git -C "$checkout" cat-file blob "$ref:Sources/SkfiyKit/StateReadCache.swift" \
  > "$tmp/source"
{
  echo 'import Foundation'
  awk '/^final class StateReadCache</ { copy=1 } copy { print } copy && /^}/ { exit }' \
    "$tmp/source"
} > "$tmp/Cache.swift"
swiftc -O -warnings-as-errors -parse-as-library "$tmp/Cache.swift" CacheFixture.swift -o "$tmp/test"
"$tmp/test"
