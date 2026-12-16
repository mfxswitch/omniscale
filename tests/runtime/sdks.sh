#!/bin/bash
# SPDX-License-Identifier: MIT
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
sdk="$scratch/SDK test"
mkdir "$sdk"
archives="${2:-build/MFXSwitchSDKs}"
unpack() {
    unzip -q "$archives/$1.zip" -d "$sdk"
}
unpack MFXSwitchRuntime
unpack MFXSwitchProvider
ios_link() {
    local ios="$1/iOS"
    test ! -e "$ios/lib/libMFXSwitch.a"
    test ! -e "$ios/include/mfxswitch.h"
    xcrun --sdk iphoneos clang++ -target arm64-apple-ios26.0 -I"$ios/include" \
        -x c++ - -x none "$ios/lib/libMFXSwitchRuntime.a" -framework Foundation \
        -framework Metal -framework MetalFX -o "$scratch/ios" <<'EOF'
#include <MFXSwitchRuntime.h>
int main() { MFXSwitchInitialize(); return MFXSwitchGetModelCount(); }
EOF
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
if [[ ${1:-} == --bundled ]]; then
    unpack MFXSwitchRuntimeBundled
    bundle="$sdk/MFXSwitchRuntimeBundled"
    while IFS= read -r binary; do
        nm "$binary" > "$scratch/symbols"
        if grep -q '_fsr412_encode_live_frame' "$scratch/symbols"; then
            echo "Unexpected Lite encoder in $binary" >&2
            exit 1
        fi
    done < <(find "$bundle" -type f \( -name '*.a' -o -name '*.dylib' \))
    ios_link "$bundle"
    bash tests/runtime/swiftpm.sh "$bundle"
    clang++ "${flags[@]}" -I"$bundle/macOS/include" tests/runtime/bundled.cpp \
        "$bundle/macOS/lib/libMFXSwitchRuntime.a" -o "$scratch/check"
    "$scratch/check"
    ln -s "$bundle/Launcher/Resources" "$scratch/MFXSwitch"
    "$scratch/check" bundled
    codesign --verify --strict --all-architectures "$bundle/Launcher/lib/libMFXSwitchRuntime.dylib"
    echo "Bundled catalog and launcher signature passed"
    clang++ "${flags[@]}" tests/provider/launcher.mm -o "$scratch/renderer"
    env -i HOME="$scratch" CFFIXED_USER_HOME="$scratch" "$scratch/renderer" >"$scratch/system"
    env -i HOME="$scratch" CFFIXED_USER_HOME="$scratch" \
        DYLD_INSERT_LIBRARIES="$bundle/Launcher/lib/libMFXSwitchRuntime.dylib" \
        "$scratch/renderer" >"$scratch/bundled"
    if cmp -s "$scratch/system" "$scratch/bundled"; then
        echo "Bundled launcher produced system output" >&2
        exit 1
    fi
    echo "Bundled launcher GPU output passed"
    if [[ -n ${3:-} ]]; then
        bash tests/provider/bundled.sh "$3" "$bundle/macOS"
        bash tests/provider/launcher.sh "$3" "$bundle/Launcher/lib/libMFXSwitchRuntime.dylib"
    fi
fi
