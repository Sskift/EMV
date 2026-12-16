#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
config="${CONFIG:-release}"
swift build -c "$config" --product EMV
# Keep developer bundles out of Spotlight. Never write through a symlink
# into the authorized install, including a link inside an earlier bundle.
root=dist/Builds.noindex
bundle="$root/EMV.app"
for p in dist "$root" "$bundle"; do
  if [[ -L "$p" ]]; then
    echo "Refusing to build through a symlink ($p)." >&2
    exit 2
  fi
done
if [[ -e "$bundle" && -n "$(find "$bundle" -type l -print -quit)" ]]; then
  echo "Linked files in the previous bundle. Build stopped." >&2
  exit 2
fi
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
cp Info.plist "$bundle/Contents/"
cp ".build/$config/EMV" "$bundle/Contents/MacOS/"
# The linker includes absolute developer paths in the Mach-O debug map.
# Strip only this staged release copy, then sign the finished bundle below.
if [[ "$config" == release ]]; then
  exe="$bundle/Contents/MacOS/EMV"
  if codesign -d "$exe" >/dev/null 2>&1; then
    codesign --remove-signature "$exe"
  fi
  xcrun strip -S "$exe"
fi
if [[ -e scripts/icon.swift ]]; then
  swift scripts/icon.swift
  iconutil -c icns dist/EMV.iconset -o "$bundle/Contents/Resources/EMV.icns"
fi
codesign --force --sign "${EMV_SIGN_ID:--}" --timestamp=none "$bundle"
codesign --verify --strict "$bundle"
plutil -lint "$bundle/Contents/Info.plist"
