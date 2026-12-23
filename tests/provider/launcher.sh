#!/bin/bash
set -eu
app="$(cd "${1:?Pass the built OmniScale.app}" && pwd -P)"
cd "$(dirname "$0")/../.."
source tests/installer/mfxswitch/channels.sh
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
home=$(cd "$scratch" && pwd -P)
plain="$home/libMFXSwitchRuntime.dylib"
bundle="${2:-$PWD/build/MFXSwitchLauncherBundled/lib/libMFXSwitchRuntime.dylib}"
registry="$home/Library/Application Support/MFXSwitch"
source third_party/mfxswitch/tests/runtime/isolated.sh
isolated_registry "$registry" "$home"
support="$home/Library/Application Support/$channel_root"
python3 tools/native/build_bundled.py "$home/bundled" --launcher --test-registry "$registry"
ln -s "$(cd "$(dirname "$bundle")/../Resources" && pwd -P)" "$home/bundled/Resources"
bundle="$home/bundled/lib/libMFXSwitchRuntime.dylib"
mkdir -p "$support" "$registry"
clang++ -std=c++17 -O2 -fobjc-arc tests/provider/launcher.mm -framework Foundation \
    -framework Metal -framework MetalFX -o "$home/game"
draw() {
    env -i HOME="$home" CFFIXED_USER_HOME="$home" DYLD_INSERT_LIBRARIES="$2" \
        MFXSWITCH_BUNDLED_DEFAULT="$3" "$home/game" >"$home/$1"
}
draw system "" ""
draw default "$bundle" ""
draw rg "$bundle" fsr.4.1.1.rg
draw full "$bundle" "mfx.amd.fsr.4.1.1"
cmp "$home/default" "$home/rg"
for pair in 'rg full' 'rg system' 'full system'; do
    set -- $pair
    if cmp -s "$home/$1" "$home/$2"; then echo "Unexpected match: $pair"; exit 1; fi
done
draw invalid "$bundle" unknown
cmp "$home/invalid" "$home/rg"
draw unavailable "$bundle" mfx.amd.fsr.4.1.2
cmp "$home/unavailable" "$home/rg"
draw fallback "$bundle" system
cmp "$home/fallback" "$home/system"
draw first "$plain:$bundle" "mfx.amd.fsr.4.1.1"
cmp "$home/first" "$home/system"
draw second "$bundle:$plain" "mfx.amd.fsr.4.1.1"
cmp "$home/second" "$home/full"
# No default registration. A directly injected provider must leave the
# bundled Runtime's explicit fallback in control, in either image order.
provider="$app/Contents/Frameworks/libMFXSwitchProvider.dylib"
draw providerFirst "$provider:$bundle" "mfx.amd.fsr.4.1.1"
draw bundleFirst "$bundle:$provider" "mfx.amd.fsr.4.1.1"
cmp "$home/providerFirst" "$home/full"
cmp "$home/bundleFirst" "$home/full"
echo 'Launcher GPU precedence and bundled preference passed'
ln -s "$app/Contents/Resources/MFXSwitch" "$registry/default"
printf lite >"$support/override-mode"
draw lite "$plain" ""
models=$(python3 tests/provider/available_models.py "$app")
if grep -Fxq mfx.amd.fsr.4.1.2 <<<"$models"; then
    if cmp -s "$home/lite" "$home/full" || cmp -s "$home/lite" "$home/system"; then exit 1; fi
else
    cmp "$home/lite" "$home/system"
fi
draw preferredProvider "$bundle" system
cmp "$home/preferredProvider" "$home/lite"
echo 'System fallback preserved provider loading'
draw managed "$bundle" "mfx.amd.fsr.4.1.1"
if [[ -z "$models" ]]; then
    cmp "$home/managed" "$home/full"
    echo 'Bundled launcher retained its default with an empty provider catalog'
    exit 0
fi
cmp "$home/managed" "$home/lite"
printf system >"$support/override-mode"
draw native "$bundle" "mfx.amd.fsr.4.1.1"
cmp "$home/native" "$home/system"
echo 'Launcher followed provider Lite and system selections'
