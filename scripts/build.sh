#!/bin/bash
# Builds build/driver/Patchbay.driver (ad-hoc signed), the driver unit tests,
# the engine command-line tool, and build/app.noindex/OpenPatchbay.app (the app with the engine inside).
set -euo pipefail
cd "$(dirname "$0")/.."

if [ ! -d build/libASPL ]; then
    git clone -q --depth 1 --branch v3.1.2 https://github.com/gavv/libASPL.git build/libASPL
fi

cmake -S driver -B build/driver -DCMAKE_BUILD_TYPE=Release \
    -DLIBASPL_SOURCE_DIR="$(pwd)/build/libASPL" -Wno-author > build/cmake.log
cmake --build build/driver -j "$(sysctl -n hw.logicalcpu)" >> build/cmake.log 2>&1 \
    || { tail -40 build/cmake.log; exit 1; }
# cmake signs only when it relinks; a change to Info.plist alone (a version
# bump) would leave a stale signature, and the audio service refuses the driver.
codesign --force -s - build/driver/Patchbay.driver
codesign --verify build/driver/Patchbay.driver

build/driver/ring-buffer-test
build/driver/device-list-test

# Linked afresh every time: a build has reported success while leaving a
# binary from before the last change in place.
rm -f engine/.build/out/Products/Release/PatchbayApp
swift build --package-path engine -c release 2>&1 | tail -3
[ -x engine/.build/release/PatchbayApp ] || { echo "the build left no engine/.build/release/PatchbayApp"; exit 1; }

# macOS only grants app-audio capture to something with its own identity and
# usage descriptions, not to a bare command-line tool.
# In a .noindex folder so Spotlight lists only the installed copy.
app=build/app.noindex/OpenPatchbay.app
mkdir -p "${app}/Contents/MacOS"
cp engine/Info.plist "${app}/Contents/Info.plist"
cp engine/.build/release/PatchbayApp "${app}/Contents/MacOS/Patchbay"
mkdir -p "${app}/Contents/Resources"
cp -R engine/Resources/ "${app}/Contents/Resources/"
xattr -cr "${app}"
# A fixed identity (scripts/signing-setup.sh) keeps the permissions macOS
# granted across rebuilds; without it the app is ad-hoc signed and macOS asks
# again after every build.
signing="${HOME}/Library/Application Support/Patchbay/signing"
if [ -f "${signing}/patchbay-signing.keychain-db" ]; then
    security unlock-keychain -p "$(cat "${signing}/password")" "${signing}/patchbay-signing.keychain-db"
    codesign --force --sign "Patchbay Local Signing" "${app}" 2>/dev/null
else
    codesign --force --sign - "${app}" 2>/dev/null
fi

echo "built: build/driver/Patchbay.driver, ${app}"
