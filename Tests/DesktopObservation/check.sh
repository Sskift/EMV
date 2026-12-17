#!/bin/bash
# Run the actual observer, stop and target-filter code with Foundation only.
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp="$(mktemp -d)"
trap 'rm -r -- "$tmp"' EXIT
{
  echo 'import Foundation'
  echo 'enum WindowOwner {'
  awk '/^  static func canTarget\(/ {copy=1} copy {print} copy && /^  }/ {exit}' \
    Sources/EMV/WindowActions.swift
  echo '}'
  echo '@MainActor final class Control: CommandFixture {'
  sed -n -e '/^  private var lastApplication:/,/^  private var desktopObservation:/p' \
    -e '/^  private func rememberDesktopApplication(/,/^  }$/p' \
    -e '/^  func observeDesktop(/,/^  }$/p' \
    -e '/^  func stopObservingDesktop(/,/^  }$/p' \
    -e '/^  func stop(silent:/,/^  }$/p' Sources/EMV/Controller.swift
  echo '}'
} > "$tmp/Control.swift"
swiftc -parse-as-library -warnings-as-errors "$tmp/Control.swift" \
  Tests/DesktopObservation/Check.swift -o "$tmp/check"
"$tmp/check"
