#!/bin/bash
# Removes the driver and restarts the system audio service. Run with sudo.
set -euo pipefail

if [ "${EUID}" -ne 0 ]; then
    echo "Run with sudo: sudo scripts/uninstall.sh"
    exit 1
fi

rm -rf "/Library/Audio/Plug-Ins/HAL/Patchbay.driver"
launchctl kickstart -k system/com.apple.audio.coreaudiod || killall -9 coreaudiod
echo "uninstalled"
