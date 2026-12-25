#!/bin/bash
set -eu
app="$(cd "${1:?Pass a freshly built OmniScale.app}" && pwd -P)"
cd "$(dirname "$0")/../.."
source tests/installer/mfxswitch/channels.sh
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
home=$(cd "$scratch" && pwd -P)
sdk=build/MFXSwitchRuntime
make mfxswitch-runtime
registry="$home/Library/Application Support/MFXSwitch"
source third_party/mfxswitch/tests/runtime/isolated.sh
isolated_registry "$registry" "$home"
clang++ $channel_flag -std=c++17 -fobjc-arc -O2 -I"$sdk/include" tests/provider/game.mm "$home/discovery.o" \
    "$sdk/lib/libMFXSwitchRuntime.a" -framework Foundation -framework MetalFX -framework Metal \
    -framework Security -o "$home/game"
mkdir -p "$registry/providers" "$home/Library/Application Support/$channel_root"
# Conflicting settings from the other manager must not affect this provider.
other=fsr4-native-macos-local
if [[ $channel_root == "$other" ]]; then other=fsr4-native-macos; fi
foreign="$home/Library/Application Support/$other"
mkdir -p "$foreign/dist/crossover" "$foreign/FrameGenerators/anr"
printf 'system' > "$foreign/override-mode"
printf 'mode=anr3x\n' > "$foreign/dist/crossover/fg-settings.conf"
printf '{}' > "$foreign/FrameGenerators/anr/manifest.json"
frameworks="$app/Contents/Frameworks"
for choice in default full; do
    provider="$app/Contents/Resources/MFXSwitch"
    id=$(plutil -extract id raw "$provider/manifest.json")
    ln -s "$provider" "$registry/providers/$id"
    ln -s "providers/$id" "$registry/default"
    injection=""
    if [[ "$choice" = full ]]; then
        injection="$frameworks/libMFXSwitchRuntime.dylib"
    fi
    env -i HOME="$home" CFFIXED_USER_HOME="$home" DYLD_INSERT_LIBRARIES="$injection" \
        "$home/game" "$home" "$frameworks/libMFXSwitchProvider.dylib" "$choice"
    unlink "$registry/default"
    unlink "$registry/providers/$id"
done

support="$home/Library/Application Support/$channel_root"
mkdir -p "$support/dist/crossover"
clang++ $channel_flag -std=c++17 -fobjc-arc -O2 -I"$sdk/include" tests/provider/interpolation.mm "$home/discovery.o" \
    "$sdk/lib/libMFXSwitchRuntime.a" -framework Foundation -framework MetalFX -framework Metal \
    -framework Security -framework QuartzCore -o "$home/interpolation"
check_fg() {
    printf 'mode=anr\n' > "$support/dist/crossover/fg-settings.conf"
    env -i HOME="$home" CFFIXED_USER_HOME="$home" DYLD_INSERT_LIBRARIES="$injection" \
        "$home/interpolation" "$app/Contents/Resources/MFXSwitch" "$frameworks/libMFXSwitchProvider.dylib" "$@"
}
check_fg last-frame
check_fg disabled
check_fg metal4-options
if [[ -n "${2:-}" ]]; then
    runtime="$(cd "$2" && pwd -P)"
    store="$support/FrameGenerators"
    xcrun swiftc -swift-version 6 tools/installer/Sources/{ANRRuntime,ANRPlugin,FrameGeneratorPlugin}.swift \
        tests/provider/anr_plugin.swift -o "$home/assemble"
    key=$("$home/assemble" "$runtime" "$app/Contents/Resources/ANRPlugin" "$store")
    unlink "$store/anr"
    check_fg classic "$key"
    check_fg metal4 "$key"
fi
test ! -e "$home/Library/Caches/$other/activity-v1"
test "$(cat "$foreign/override-mode")" = system
