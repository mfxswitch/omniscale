#!/bin/bash
set -eu
app="$(cd "${1:?Pass the built installer app path}" && pwd -P)"
cd "$(dirname "$0")/../../.."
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
xcrun clang++ $channel_flag -std=c++17 -O2 -fobjc-arc -mmacosx-version-min=26.0 \
    -Itools/bench -Isrc/fsr41x -Isrc/common -framework Foundation -framework Metal -framework MetalFX \
    tests/installer/mfxswitch/live_modes.mm -o "$home/check"
registry="$home/Library/Application Support/MFXSwitch"
mkdir -p "$registry"
ln -s "$app/Contents/Resources/MFXSwitch" "$registry/default"
env -i HOME="$home" CFFIXED_USER_HOME="$home" "$home/check" \
    "$app/Contents/Frameworks/libMFXSwitchRuntime.dylib" "$home"
