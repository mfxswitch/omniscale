#!/bin/bash
# Exercise the standalone installer on a disposable CrossOver 26 framework.
set -eu
app="$(cd "$1" && pwd -P)"
archive="$(cd "$(dirname "$2")" && pwd -P)/$(basename "$2")"
external=Contents/SharedSupport/CrossOver/lib64/apple_gptk/external
source="${3:-/Applications/CrossOver.app}/$external"
cd "$(dirname "$0")/../../.."
source tests/installer/mfxswitch/channels.sh
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
home=$(cd "$scratch" && pwd -P)
ditto -x -k "$archive" "$home"
tool="$home/$(basename "$archive" .zip)/CrossOver/fsr4-bottle"
cx="$home/Test.app"
ditto "$source" "$cx/$external"
rel=D3DMetal.framework/Versions/A
binary="$cx/$external/$rel/D3DMetal"
runtime="$cx/$external/$rel/libMFXSwitchRuntimeOptIn.dylib"
original="$source/$rel/D3DMetal"
if [[ -f "$original.fsr4-original" ]]; then original="$original.fsr4-original"; fi
support="$home/Library/Application Support"
registry="$support/MFXSwitch"
prefs="$support/$channel_root"
bottles="$home/Bottles"
mkdir -p "$registry/providers" "$prefs" "$bottles/A" "$bottles/B"
a="$bottles/A/cxbottle.conf"
b="$bottles/B/cxbottle.conf"
printf '[EnvironmentVariables]\n"WINEDEBUG" = "-all"\n' >"$a"
printf '"FSR4_FRAMEWORK" = "%s"\n"FSR4_ROOT" = "/old"\n"FSR4_PANEL" = "1"\n' "$binary" >>"$a"
printf '[EnvironmentVariables]\n"MFXSWITCH_ENABLED" = "0"\n"D3DM_ENABLE_METALFX" = "0"\n' >"$b"
cp "$b" "$home/before"
bottle() {
    FSR4_INSTALLER_ROOT="$prefs" FSR4_INSTALLER_BOTTLES="$bottles" \
      "$tool" "$1" --bottle "$2" --crossover "$cx"
}
bottle install "$a"
grep -q '"MFXSWITCH_ENABLED" = "1"' "$a"
grep -q '"WINEDEBUG" = "-all"' "$a"
if grep -q '"FSR4_' "$a"; then exit 1; fi
cmp "$runtime" "$app/Contents/Frameworks/libMFXSwitchRuntime.dylib"
cmp "$original" "$binary.fsr4-original"
test ! -e "$cx/$external/$rel/libfsr4hook.dylib"
test ! -e "$prefs/BottleRuntime"
test ! -e "$prefs/dist/crossover/FSR4 Panel.app"
bottle install "$b"
bottle restore "$a"
test -f "$runtime"

xcrun clang++ -arch x86_64 -std=c++17 -fobjc-arc -O2 -DCROSSOVER_FIXTURE tests/provider/launcher.mm \
    -framework Foundation -framework Metal -framework MetalFX -o "$home/game"
draw() {
    env -i HOME="$home" CFFIXED_USER_HOME="$home" ${3+MFXSWITCH_ENABLED="$3"} "$home/game" "$2" > "$home/$1"
}
draw baseline ""
draw missing "$binary" 1
cmp "$home/baseline" "$home/missing"
ln -s "$app/Contents/Resources/MFXSwitch" "$registry/providers/test"
ln -s providers/test "$registry/default"
printf lite > "$prefs/override-mode"
draw inactive "$binary"
cmp "$home/baseline" "$home/inactive"
draw lite "$binary" 1
models=$(python3 tests/provider/available_models.py "$app")
if grep -Fxq mfx.amd.fsr.4.1.2 <<<"$models"; then
    if cmp -s "$home/lite" "$home/baseline"; then echo "Lite plugin did not render"; exit 1; fi
else
    cmp "$home/lite" "$home/baseline"
fi
printf system > "$prefs/override-mode"
draw system "$binary" 1
cmp "$home/baseline" "$home/system"
bottle restore "$b"
cmp "$b" "$home/before"
cmp "$original" "$binary"
test ! -e "$runtime"
echo "CrossOver shared framework, opt-in, provider output, fallback and restore passed"

# Simulate the redirect capability of older CrossOver versions on this copy.
printf D3DMETAL_FRAMEWORK_PATH > "$home/redirect-marker"
mv "$home/redirect-marker" "$cx/$external/libd3dshared.dylib"
bottle install "$b"
grep -q '"D3DMETAL_FRAMEWORK_PATH"' "$b"
cmp "$original" "$binary"
test ! -e "$runtime"
cmp "$prefs/dist/crossover/$rel/libMFXSwitchRuntimeOptIn.dylib" "$app/Contents/Frameworks/libMFXSwitchRuntime.dylib"
bottle restore "$b"
cmp "$b" "$home/before"
echo "Redirect install and restore passed"
