#!/bin/bash
# Compile a test-only extension in the same file as the production view. No
# window is ordered on screen. The binary includes no controller or Keychain.
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp="$(mktemp -d)"
trap 'rm -r -- "$tmp"' EXIT
{
  sed -n '/^enum ReplyPhase:/,/^}/p' Sources/EMV/Controller.swift
  sed -n '/^extension CGPoint {/,/^}/p' Sources/EMV/Overlay.swift
  cat Sources/EMV/ReplyPanel.swift
  printf '\n'
  cat Tests/LiveVerification/HiddenPanel.swift
} > "$tmp/Panel.swift"
swiftc -parse-as-library -O "$tmp/Panel.swift" -o "$tmp/Panel"
for block in 1 2 3 4 5; do
  for group in direct pre pre direct; do
    "$tmp/Panel" "$group"
  done
done
