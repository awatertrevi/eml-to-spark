#!/bin/bash
# Builds EmlToSpark.app and registers it as the .eml handler for the current user (macOS).
# No admin rights needed. Usage:  ./install.sh
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
app="$HOME/Applications/EmlToSpark.app"
lsregister="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

command -v swiftc >/dev/null || { echo "swiftc not found. Install the Xcode Command Line Tools first: xcode-select --install" >&2; exit 1; }
[ -d "/Applications/Spark Desktop.app" ] || echo "Warning: Spark Desktop not found in /Applications. Install Spark first, or the helper will not work." >&2

build="$(mktemp -d)"
trap 'rm -rf "$build"' EXIT

# Universal binary, so the same app runs on Apple silicon and Intel Macs.
for arch in arm64 x86_64; do
  swiftc -swift-version 5 -O -target "$arch-apple-macos12.0" -o "$build/EmlToSpark-$arch" "$here/mac/EmlToSpark.swift"
done
lipo -create -output "$build/EmlToSpark" "$build/EmlToSpark-arm64" "$build/EmlToSpark-x86_64"

pkill -x EmlToSpark 2>/dev/null || true
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp "$here/mac/Info.plist" "$app/Contents/Info.plist"
cp "$build/EmlToSpark" "$app/Contents/MacOS/EmlToSpark"
codesign --force --sign - "$app" 2>/dev/null

"$lsregister" -f "$app"
if "$app/Contents/MacOS/EmlToSpark" --register; then
  echo "Installed to $app and set as the default app for .eml files."
else
  echo "Installed to $app."
  echo "To make it the default: select an .eml file in Finder, choose File > Get Info, pick EmlToSpark under 'Open with' and click 'Change All'."
fi
