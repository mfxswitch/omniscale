#!/bin/bash
set -eu
app="$(cd "$1" && pwd -P)"
cd "$(dirname "$0")/../../.."
source tests/installer/mfxswitch/channels.sh
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
home="$(cd "$scratch" && pwd -P)"
source third_party/mfxswitch/tests/runtime/isolated.sh
isolated_registry "$home/Library/Application Support/MFXSwitch" "$home"
ditto "$app" "$home/$(basename "$app")"
app="$home/$(basename "$app")"
cp "$home/libMFXSwitchRuntime.dylib" "$app/Contents/Frameworks/"
codesign -fs - "$app"
game="$home/Fixture Game.app"
mkdir -p "$game/Contents/MacOS"
cat >"$game/Contents/Info.plist" <<'PLIST'
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>org.fsr4mac.LaunchFixture</string>
<key>CFBundleExecutable</key><string>Game</string>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
PLIST
xcrun clang++ -std=c++17 -fobjc-arc -O2 -DLAUNCH_FIXTURE tests/provider/launcher.mm \
    -framework Foundation -framework Metal -framework MetalFX -o "$game/Contents/MacOS/Game"
xcrun swiftc $channel_flag -swift-version 6 tools/installer/Sources/{NativeLaunch,NotProton,MFXSwitch,HookActivity}.swift \
    tests/installer/mfxswitch/launch.swift -o "$home/check"
runner="$home/Library/Application Support/Steam/compatibilitytools.d/np-native"
mkdir -p "$runner"
if [ -n "${2:-}" ]; then
    cp "$2" "$runner/run"
else
    cat >"$runner/run" <<'RUN'
#!/bin/sh
set -eu
test "$1" = waitforexitandrun
test "$2" = "$HOME/Fixture Game.app"
if [ -n "${MFXSWITCH_NOTPROTON:-}" ]; then
    test "$NOTPROTON_PLUGIN_LIBS" = "/other plugin.dylib:/another.dylib"
fi
export DYLD_INSERT_LIBRARIES="$STEAM_DYLD_INSERT_LIBRARIES"
game="$2/Contents/MacOS/Game"
shift 2
exec "$game" "$@"
RUN
fi
chmod +x "$runner/run"
models=$(python3 tests/provider/available_models.py "$app")
env -i HOME="$home" CFFIXED_USER_HOME="$home" "$home/check" "$app" "$game" "$models"
