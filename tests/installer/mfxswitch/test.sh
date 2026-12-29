#!/bin/bash
set -eu
app="$(cd "${1:?Pass the built installer app path}" && pwd -P)"
cd "$(dirname "$0")/../../.."
python3 tests/installer/mfxswitch/ios.py "$app"
source tests/installer/mfxswitch/channels.sh
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
home="$(cd "$scratch" && pwd -P)"
source third_party/mfxswitch/tests/runtime/isolated.sh
isolated_registry "$home/Library/Application Support/MFXSwitch" "$home"
ditto "$app" "$home/$(basename "$app")"
app="$home/$(basename "$app")"
cp "$home/libMFXSwitchRuntime.dylib" "$app/Contents/Frameworks/"
codesign -fs - "$app"
xcrun swiftc $channel_flag -swift-version 6 tools/installer/Sources/{NativeLaunch,MFXSwitch,HookActivity,ANRRuntime,ANRPlugin,FrameGeneratorPlugin}.swift \
    tests/installer/mfxswitch/main.swift -o "$home/check"
for route in plugin builtin native; do
    env -i HOME="$home" CFFIXED_USER_HOME="$home" TEST_STEAM_ROUTE="$route" "$home/check" "$home" \
        "$app/Contents/Resources/MFXSwitch" full
done
env -i HOME="$home" CFFIXED_USER_HOME="$home" "$home/check" "$home" \
    "$app/Contents/Resources/MFXSwitch" lite --default
for mode in full lite fullRG liteRG system V3 V4 BBR; do
    env -i HOME="$home" CFFIXED_USER_HOME="$home" "$home/check" "$home" \
        "$app/Contents/Resources/MFXSwitch" "$mode"
done
env -i HOME="$home" CFFIXED_USER_HOME="$home" "$home/check" "$home" \
    "$app/Contents/Resources/MFXSwitch" system --fg
