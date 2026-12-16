#!/bin/bash
# SPDX-License-Identifier: MIT
set -euo pipefail
cd "$(dirname "$0")/../.."
archives="$(cd "${2:-build/MFXSwitchSDKs}" && pwd -P)"
bash third_party/mfxswitch/tests/runtime/sdks.sh "$archives" "${1:-}"
[[ ${1:-} == --bundled ]] || exit 0
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
sdk="$scratch/SDK test"
mkdir "$sdk"
flags=(-std=c++17 -fobjc-arc -framework Foundation -framework Metal -framework MetalFX -framework Security)
unzip -q "$archives/MFXSwitchRuntimeBundled.zip" -d "$sdk"
bundle="$sdk/MFXSwitchRuntimeBundled"
mac="$bundle/MFXSwitchRuntime.xcframework/macos-arm64_x86_64"
ios="$bundle/MFXSwitchRuntime.xcframework/ios-arm64"
for binary in "$mac/MFXSwitchRuntime.framework/MFXSwitchRuntime" \
              "$ios/MFXSwitchRuntime.framework/MFXSwitchRuntime" \
              "$bundle/Launcher/lib/libMFXSwitchRuntime.dylib"; do
    nm "$binary" > "$scratch/symbols"
    if grep -q '_fsr412_encode_live_frame' "$scratch/symbols"; then
        echo "Unexpected Lite encoder in $binary" >&2
        exit 1
    fi
done
clang++ "${flags[@]}" -F"$mac" tests/runtime/bundled.cpp -framework MFXSwitchRuntime -o "$scratch/check"
"$scratch/check"
ditto "$mac/MFXSwitchRuntime.framework/Resources/MFXSwitch.bundle" "$scratch/MFXSwitch.bundle"
"$scratch/check" bundled
codesign --verify --strict --all-architectures "$bundle/Launcher/lib/libMFXSwitchRuntime.dylib"
echo "Bundled catalog and launcher signature passed"
# Only exercise the archive's no-provider fallback when the machine really
# has no default. The launcher suite below always uses a private registry.
if [[ ! -e "/Library/Application Support/MFXSwitch/default" ]]; then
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
fi
if [[ -n ${3:-} ]]; then
    bash tests/provider/bundled.sh "$3" "$mac"
    bash tests/provider/launcher.sh "$3" "$bundle/Launcher/lib/libMFXSwitchRuntime.dylib"
fi
