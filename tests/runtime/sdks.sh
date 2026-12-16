#!/bin/bash
# SPDX-License-Identifier: MIT
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
sdk="$scratch/SDK test"
mkdir "$sdk"
archives="${1:-build/MFXSwitchSDKs}"
unpack() {
    unzip -q "$archives/$1.zip" -d "$sdk"
}
unpack MFXSwitchRuntime
unpack MFXSwitchProvider
ios_link() {
    local ios="$1/iOS"
    local fw="$ios/MFXSwitchRuntime.framework"
    test ! -e "$ios/lib"
    test ! -e "$ios/include"
    test -f "$fw/Modules/module.modulemap"
    test "$(xcrun lipo -archs "$fw/MFXSwitchRuntime")" = arm64
    if [[ "$1" == */MFXSwitchRuntime ]]; then
        test ! -e "$fw/MFXSwitch.bundle"
        xcrun --sdk iphoneos clang -target arm64-apple-ios26.0 -F"$ios" -fsyntax-only -x c - <<'EOF'
#include <MFXSwitchRuntime/MFXSwitchProvider.h>
bool add(const MFXSwitchProviderAPI *api) { return MFXSwitchRegisterBundledModels(api); }
EOF
    else
        test -f "$fw/MFXSwitch.bundle/Graphs/runtime-msl-v1"
    fi
    xcrun --sdk iphoneos clang -target arm64-apple-ios26.0 -F"$ios" \
        -x c - -framework MFXSwitchRuntime -framework Foundation -framework Metal \
        -framework MetalFX -lc++ -o "$scratch/ios" <<'EOF'
#include <MFXSwitchRuntime/MFXSwitchRuntime.h>
int main(void) { MFXSwitchInitialize(); return MFXSwitchGetModelCount(); }
EOF
    if xcrun otool -L "$scratch/ios" | grep -q MFXSwitchRuntime.framework; then
        echo "Unexpected dynamic runtime dependency" >&2
        exit 1
    fi
    printf 'import MFXSwitchRuntime\nMFXSwitchInitialize()\n' > "$scratch/Game.swift"
    xcrun --sdk iphoneos swiftc -target arm64-apple-ios26.0 -F "$ios" \
        "$scratch/Game.swift" -o "$scratch/SwiftGame"
    echo "iOS static framework linked from C and Swift"
}
ios_link "$sdk/MFXSwitchRuntime"
bash tests/runtime/swiftpm.sh "$sdk/MFXSwitchRuntime"
runtime="$sdk/MFXSwitchRuntime/macOS"
provider="$sdk/MFXSwitchProvider"
make -C "$provider" test
lib="$provider/build/Provider/lib/libMFXSwitchProvider.dylib"
clang tests/runtime/abi3.c -o "$scratch/abi3"
"$scratch/abi3" "$lib" "$provider/build/Provider"
for arch in x86_64 arm64; do
    test "$(nm -arch "$arch" -gUj "$lib")" = $'_mfxswitch_get_provider\n_mfxswitch_start_provider_v1'
done
flags=(-std=c++17 -fobjc-arc -framework Foundation -framework Metal -framework MetalFX -framework Security)
clang++ "${flags[@]}" -I"$runtime/include" tests/runtime/template.mm "$runtime/lib/libMFXSwitchRuntime.a" \
    -framework MetalPerformanceShaders -o "$scratch/game"
"$scratch/game" "$provider/build/Provider"
MFX_PROVIDER_RUNTIME="$provider/lib/libMFXSwitchProviderRuntime.a" bash tests/runtime/injection.sh "$sdk/MFXSwitchRuntime/Launcher/lib/libMFXSwitchRuntime.dylib" "$runtime"
if [[ ${2:-} == --bundled ]]; then
    unpack MFXSwitchRuntimeBundled
    ios_link "$sdk/MFXSwitchRuntimeBundled"
    bash tests/runtime/swiftpm.sh "$sdk/MFXSwitchRuntimeBundled"
fi
