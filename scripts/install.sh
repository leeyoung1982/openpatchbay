#!/bin/bash
# Installs the driver and restarts the system audio service.
# All audio on the Mac drops out for a second or two. Run with sudo.
set -euo pipefail
cd "$(dirname "$0")/.."

if [ "${EUID}" -ne 0 ]; then
    echo "Run with sudo: sudo scripts/install.sh"
    exit 1
fi
if [ ! -d build/driver/Patchbay.driver ]; then
    echo "Not built yet. Run scripts/build.sh first (without sudo)."
    exit 1
fi

codesign --verify build/driver/Patchbay.driver \
    || { echo "The built driver's signature is invalid; run scripts/build.sh again. Nothing was changed."; exit 1; }

dest="/Library/Audio/Plug-Ins/HAL/Patchbay.driver"
rm -rf "${dest}"
cp -R build/driver/Patchbay.driver "${dest}"
chown -R root:wheel "${dest}"
# A quarantined bundle is refused by Gatekeeper when the audio service loads it.
xattr -dr com.apple.quarantine "${dest}"
launchctl kickstart -k system/com.apple.audio.coreaudiod || killall -9 coreaudiod
echo "installed: ${dest}"
