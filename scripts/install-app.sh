#!/bin/bash
# Copies build/app.noindex/OpenPatchbay.app into /Applications (so it shows up in the Mac's
# app list) and starts it from there. No sudo. Run again after every build.
set -euo pipefail
cd "$(dirname "$0")/.."

[ -d build/app.noindex/OpenPatchbay.app ] || { echo "build/app.noindex/OpenPatchbay.app is missing; run scripts/build.sh first"; exit 1; }

pkill -x Patchbay 2>/dev/null || true
sleep 1
# The app was installed as Patchbay.app up to v0.6.0.
if [ -d /Applications/Patchbay.app ]; then rm -R /Applications/Patchbay.app; fi
rsync -a --delete build/app.noindex/OpenPatchbay.app/ /Applications/OpenPatchbay.app/
codesign --verify /Applications/OpenPatchbay.app
open /Applications/OpenPatchbay.app
echo "installed and started: /Applications/OpenPatchbay.app"
