#!/bin/bash
# SPDX-License-Identifier: MIT
# Optional end-to-end pass using an existing local ANR import.
set -euo pipefail
cd "$(dirname "$0")/../.."
out=$(cd "$1" && pwd -P)
anr=$(cd "$2" && pwd -P)
provider="$out/PluginFixture.app/Contents/Resources/MFXSwitch"
sdk=build/MFXSwitchRuntime
clang++ -std=c++17 -fobjc-arc -O2 -I"$sdk/include" tests/provider/interpolation.mm \
    "$sdk/lib/libMFXSwitchRuntime.a" -framework Foundation -framework MetalFX -framework Metal \
    -framework Security -framework QuartzCore -o "$out/interpolation"
make anr-plugin
xcrun swiftc -swift-version 6 tools/installer/Sources/{ANRRuntime,ANRPlugin,FrameGeneratorPlugin}.swift \
    tests/provider/anr_plugin.swift -o "$out/assemble"
for mode in classic metal4; do
    home=$(mktemp -d "$out/framegen.XXXXXX")
    support="$home/Library/Application Support/fsr4-native-macos"
    mkdir -p "$support/dist/crossover"
    key=$("$out/assemble" "$anr" build/ANRPlugin "$support/FrameGenerators")
    unlink "$support/FrameGenerators/anr"
    printf 'mode=anr\n' > "$support/dist/crossover/fg-settings.conf"
    env -i HOME="$home" CFFIXED_USER_HOME="$home" "$out/interpolation" "$provider" \
        "$provider/lib/libMFXSwitchProvider.dylib" "$mode" "$key" "$(plutil -extract model.id raw "$out/Full.mfxplugin/Contents/Resources/manifest.json")"
done
