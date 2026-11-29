#!/bin/bash
# Builds build/driver/Patchbay.driver (ad-hoc signed), the driver unit tests,
# and the engine command-line tool.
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

if [ -f engine/Package.swift ]; then
    swift build --package-path engine -c release 2>&1 | tail -3
fi

echo "built: build/driver/Patchbay.driver"
