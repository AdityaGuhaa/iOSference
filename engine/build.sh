#!/bin/bash
# Builds the engine: `build.sh ios` -> build/libengine-ios.a, `build.sh mac` -> build/mac/engine-cli
set -euo pipefail
cd "$(dirname "$0")/.."
jobs=${JOBS:-6}
case "${1:-ios}" in
ios)
    cmake -S engine -B build/ios -DCMAKE_BUILD_TYPE=Release -DCMAKE_SYSTEM_NAME=iOS -DIOS=ON \
        -DCMAKE_OSX_SYSROOT=iphoneos -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=17.0
    cmake --build build/ios --target engine -j "$jobs"
    find build/ios -name '*.a' -print0 | xargs -0 xcrun libtool -static -o build/libengine-ios.a
    ;;
mac)
    cmake -S engine -B build/mac -DCMAKE_BUILD_TYPE=Release
    cmake --build build/mac --target engine-cli engine-test -j "$jobs"
    ;;
esac
