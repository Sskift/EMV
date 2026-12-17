#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
sources=(WindowPair.swift)
if [[ $# == 0 ]]; then
  dir="$(mktemp -d "${TMPDIR:-/tmp}/EMVPair.XXXXXXXX")"
elif [[ $# == 1 && "$1" == --receipts ]]; then
  umask 077
  dir="$(mktemp -d "$(cd /tmp && pwd -P)/EMVPair.XXXXXXXX")"
  # Fixed private sibling. The executable accepts no path or supplied labels.
  printf 'let pairJournalPath = "%s.receipts"\n' "$dir" > "$dir/JournalPath.swift"
  sources+=(-D PAIR_RECEIPTS PairJournal.swift "$dir/JournalPath.swift")
else
  echo "usage: build-window-pair.sh [--receipts]" >&2
  exit 2
fi
app="$dir/EMVPair.app"
mkdir -p "$app/Contents/MacOS"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
 <key>CFBundleIdentifier</key><string>io.github.sskift.EMVPair</string>
 <key>CFBundleName</key><string>EMVPair</string>
 <key>CFBundleExecutable</key><string>EMVPair</string>
 <key>CFBundlePackageType</key><string>APPL</string>
 <key>CFBundleVersion</key><string>1</string>
 <key>LSMinimumSystemVersion</key><string>14.0</string>
</dict></plist>
PLIST
swiftc -parse-as-library -O "${sources[@]}" -o "$app/Contents/MacOS/EMVPair"
codesign --sign - --timestamp=none "$app"
codesign --verify --strict "$app"
printf '%s\n' "$app"
