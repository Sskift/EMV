#!/bin/bash
# Build the pinned Foundation-only stdio path in isolation, with no skfiy
# executable, ComputerUse implementation, AX checks or registered MCP tool.
set -euo pipefail
checkout="$(cd "${1:?Pass the path to an existing skfiy-next checkout}" && pwd -P)"
shift
cd "$(dirname "$0")"
ref=e2918e79da7e3e0a0bc2cbd4341940f28e7fe7df
tmp="$(mktemp -d)"
trap 'rm -r -- "$tmp"' EXIT
export GIT_NO_LAZY_FETCH=1 GIT_NO_REPLACE_OBJECTS=1
read_skfiy_source() {
  git -C "$checkout" cat-file blob "$ref:Sources/SkfiyKit/$1.swift"
}
git -C "$checkout" cat-file blob "$ref:LICENSE" > "$tmp/LICENSE"
cmp "$tmp/LICENSE" SKFIY-LICENSE.txt
read_skfiy_source Approval > "$tmp/Approval.swift"
read_skfiy_source ToolSchemas > "$tmp/ToolSchemas.swift"
# Keep the exact ToolResult shape and JSON-RPC reader, FIFO, handler and writer.
# Strip the real executor conformance. Initialize must never probe the host.
read_skfiy_source ComputerUse > "$tmp/business-source"
{
  echo 'import Foundation'
  awk '/^public struct ToolResult / { copy=1 } copy { print } copy && /^}/ { exit }' \
    "$tmp/business-source"
} > "$tmp/ToolResult.swift"
read_skfiy_source MCPServer | sed \
  -e '/^import ApplicationServices$/d' \
  -e '/^extension ComputerUse: ToolExecutor {}$/d' \
  -e 's/BrowserBridge.isRegistered/false/g' \
  -e 's/AXIsProcessTrusted()/true/g' \
  -e 's/CGPreflightScreenCaptureAccess()/true/g' \
  -e 's/hostApplicationName()/"Fixture"/g' > "$tmp/MCPServer.swift"
if grep -h '^import ' "$tmp"/*.swift TransportFixture.swift | grep -v '^import Foundation$'; then
  echo "Unexpected framework in the transport test" >&2
  exit 1
fi
if [[ "${1:-}" == "--queue" ]]; then
  shift
  swiftc -D QUEUE_TEST -O -parse-as-library -warnings-as-errors "$tmp"/*.swift TransportFixture.swift -o "$tmp/fixture"
  python3 -I queue_delay.py --fixture "$tmp/fixture" "$@"
else
  swiftc -O -parse-as-library -warnings-as-errors "$tmp"/*.swift TransportFixture.swift -o "$tmp/fixture"
  python3 -I transport.py --fixture "$tmp/fixture" "$@"
fi
