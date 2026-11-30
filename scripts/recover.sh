#!/bin/bash
# For when audio hangs: records where the audio service and the Patchbay driver
# are stuck (into build/diag/), then restarts the audio service. Run with sudo.
set -uo pipefail
cd "$(dirname "$0")/.."

if [ "${EUID}" -ne 0 ]; then
    echo "Run with sudo: sudo scripts/recover.sh"
    exit 1
fi

mkdir -p build/diag
stamp="$(date +%Y%m%d-%H%M%S)"
driver_pid="$(ps -axo pid=,command= | awk '/Core Audio Driver \(Patchbay.driver\)/ {print $1; exit}')"
if [ -n "${driver_pid}" ]; then
    sample "${driver_pid}" 1 -file "build/diag/${stamp}-driver.txt" >/dev/null 2>&1
fi
sample coreaudiod 1 -file "build/diag/${stamp}-coreaudiod.txt" >/dev/null 2>&1
chown -R "${SUDO_UID:-0}:${SUDO_GID:-0}" build/diag

launchctl kickstart -k system/com.apple.audio.coreaudiod
echo "audio service restarted; diagnostics in build/diag/"
