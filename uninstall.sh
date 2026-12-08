#!/bin/bash
# Removes EmlToSpark.app (macOS). .eml files go back to the app macOS picks for them, normally Mail.
set -euo pipefail

app="$HOME/Applications/EmlToSpark.app"
lsregister="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

pkill -x EmlToSpark 2>/dev/null || true
if [ -d "$app" ]; then
  "$lsregister" -u "$app" || true
  rm -rf "$app"
  echo "Removed $app"
else
  echo "EmlToSpark is not installed."
fi
