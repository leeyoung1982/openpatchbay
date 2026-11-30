#!/bin/bash
# Builds build/driver/Patchbay.driver (ad-hoc signed), the driver unit tests,
# the engine command-line tool, and build/Patchbay.app (the engine as an app).
set -euo pipefail
cd "$(dirname "$0")/.."

if [ ! -d build/libASPL ]; then
    git clone -q --depth 1 --branch v3.1.2 https://github.com/gavv/libASPL.git build/libASPL
fi

cmake -S driver -B build/driver -DCMAKE_BUILD_TYPE=Release \
    -DLIBASPL_SOURCE_DIR="$(pwd)/build/libASPL" -Wno-author > build/cmake.log
cmake --build build/driver -j "$(sysctl -n hw.logicalcpu)" >> build/cmake.log 2>&1 \
    || { tail -40 build/cmake.log; exit 1; }

build/driver/ring-buffer-test
build/driver/device-list-test

swift build --package-path engine -c release 2>&1 | tail -3

# The engine as an app: macOS only grants app-audio capture to something with
# its own identity and usage descriptions, not to a bare command-line tool.
app=build/Patchbay.app
mkdir -p "${app}/Contents/MacOS"
cp engine/Info.plist "${app}/Contents/Info.plist"
cp engine/.build/release/patchbay "${app}/Contents/MacOS/Patchbay"
xattr -dr com.apple.quarantine "${app}" 2>/dev/null || true
codesign --force --sign - "${app}" 2>/dev/null

echo "built: build/driver/Patchbay.driver, ${app}"
