#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
bundle=${1:?Provide a local FSR31.mfxplugin}
tmp=$(mktemp -d /private/tmp/fg-integration.XXXXXXXX)
trap 'rm -rf "$tmp"' EXIT
root="$tmp/Library/Application Support/fsr4-native-macos"
echo '{"id":"test.fg","overrides":["frame-generation"]}' > "$tmp/manifest.json"
xcrun swiftc -swift-version 6 tools/installer/Sources/{ANRRuntime,ANRPlugin,FrameGeneratorPlugin}.swift tests/provider/frame_generator.swift -o "$tmp/install"
"$tmp/install" "$bundle" "$root"
clang++ -std=c++17 -fobjc-arc -mmacosx-version-min=26.0 tests/provider/frame_generator.mm -framework Metal -framework MetalFX -framework Foundation -o "$tmp/run"
mkdir "$tmp/lib"
cp build/MFXSwitchProvider/libMFXSwitchProvider.dylib "$tmp/lib/"
env -i HOME="$tmp" CFFIXED_USER_HOME="$tmp" MTL_DEBUG_LAYER=1 "$tmp/run" "$tmp/lib/libMFXSwitchProvider.dylib" "$tmp" "$root"
