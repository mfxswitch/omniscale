#!/bin/bash
set -eu
app="$(cd "${1:?Pass a built OmniScale.app}" && pwd -P)"
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
home=$(cd "$scratch" && pwd -P)
sdk="${2:-build/MFXSwitchBundled}"
provider="$app/Contents/Resources/MFXSwitch"
mkdir -p "$home/Library/Application Support/fsr4-native-macos"
clang++ -std=c++17 -O2 -F"$sdk" tests/runtime/bundled.cpp \
    -framework MFXSwitchRuntime -framework Foundation -framework MetalFX -framework Metal \
    -framework Security -lz -Wl,-dead_strip -o "$home/check"
env -i HOME="$home" CFFIXED_USER_HOME="$home" "$home/check"
ln -s "$provider/iOS/MFXSwitchRuntime.framework/MFXSwitch.bundle" "$home/MFXSwitch.bundle"
env -i HOME="$home" CFFIXED_USER_HOME="$home" "$home/check" resources
clang++ -std=c++17 -fobjc-arc -O2 -F"$sdk" -Ithird_party/mfxswitch/src/runtime tests/provider/game.mm \
    -framework MFXSwitchRuntime -framework Foundation -framework MetalFX -framework Metal \
    -framework Security -lz -Wl,-dead_strip -o "$home/game"
env -i HOME="$home" CFFIXED_USER_HOME="$home" "$home/game" "$home" "$provider" bundled
