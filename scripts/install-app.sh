#!/bin/bash
# Copies build/Patchbay.app into /Applications (so it shows up in the Mac's
# app list) and starts it from there. No sudo. Run again after every build.
set -euo pipefail
cd "$(dirname "$0")/.."

[ -d build/Patchbay.app ] || { echo "build/Patchbay.app is missing; run scripts/build.sh first"; exit 1; }

pkill -x Patchbay 2>/dev/null || true
sleep 1
rsync -a --delete build/Patchbay.app/ /Applications/Patchbay.app/
codesign --verify /Applications/Patchbay.app
open /Applications/Patchbay.app
echo "installed and started: /Applications/Patchbay.app"
