#!/bin/bash
# SPDX-License-Identifier: MIT
set -euo pipefail
cd "$(dirname "$0")/../.."
app="$(cd "${1:-/Applications/FSR4Mac.app}" && pwd -P)"
make mfxswitch-runtime
src=experiments/upscaler
sdk=build/MFXSwitchRuntime
out=$(mktemp -d "$PWD/build/upscaler.XXXXXX")
echo "Spike directory: $out"
provider="$out/Provider"
mkdir -p "$provider/lib"
flags=(-std=c++17 -O2 -mmacosx-version-min=26.0 -fobjc-arc -I"$sdk/include"
       -framework MetalFX -framework Foundation -framework Metal -framework Security)
lib=(-arch arm64 -arch x86_64 -dynamiclib -fvisibility=hidden -fvisibility-inlines-hidden -Wl,-dead_strip)
PYTHONPATH=tools/native python3 "$src/package.py" "$app" "$out"
for name in FullRG LiteRG; do
    plugin="$out/Plugins/$name.mfxplugin"
    mkdir -p "$plugin/Contents/MacOS"
    exe="$plugin/Contents/MacOS/$name"
    model=(src/fsr41x/fsr411_live.mm)
    if [[ $name == LiteRG ]]; then
        model=(-DSPIKE_LITE -DMFXSWITCH_IOS_LITE=1 src/fsr41x/fsr411_live.mm src/fsr41x/fsr412_live.mm)
    fi
    clang++ "${flags[@]}" "${lib[@]}" -Isrc -Isrc/common -Isrc/live -Isrc/fsr402 -Isrc/fsr41x \
        -DMFXSWITCH_BUNDLED_FSR4=1 -DFSR4_MFXSWITCH_PROVIDER=1 \
        "$src/Upscaler.mm" src/live/fsr4_live.mm "${model[@]}" \
        -Wl,-exported_symbol,_get_upscaler_v1 -install_name "@rpath/$name" -o "$exe"
    codesign -fs - "$plugin"
    codesign --verify --strict "$plugin"
    test "$(nm -arch arm64 -gjU "$exe")" = _get_upscaler_v1
done
binary="$provider/lib/libMFXSwitchProvider.dylib"
clang -arch arm64 -arch x86_64 -O2 -mmacosx-version-min=26.0 -fobjc-arc -fvisibility=hidden \
    -I"$sdk/include" -c "$src/Activity.m" -o "$out/activity.o"
clang++ "${flags[@]}" "${lib[@]}" "$src/Provider.mm" "$out/activity.o" \
    -Wl,-force_load,"$sdk/lib/libMFXSwitchProviderRuntime.a" \
    -Wl,-exported_symbol,_mfxswitch_get_provider,-exported_symbol,_mfxswitch_start_provider_v1 \
    -install_name @rpath/libMFXSwitchProvider.dylib -o "$binary"
codesign -fs - "$binary"
clang++ "${flags[@]}" "$src/Game.mm" "$sdk/lib/libMFXSwitchRuntime.a" -o "$out/game"
home="$out/home"
mkdir -p "$home/Library/Application Support/fsr4-native-macos" "$out/empty"
run_game() {
    env -i HOME="$home" CFFIXED_USER_HOME="$home" "$out/game" "$@"
}
cp -R "$provider" "$out/empty/Provider"
run_game "$out/empty/Provider" missing
run_game "$app/Contents/Resources/MFXSwitch" reference > "$out/reference.sha256"
run_game "$provider" plugin > "$out/plugin.sha256"
diff -u "$out/reference.sha256" "$out/plugin.sha256"
echo "Full RG and Lite RG matched built-in output, temporal history, system switch and reset"
