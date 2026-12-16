#!/bin/bash
set -eu
app="$(cd "$1" && pwd -P)"
cd "$(dirname "$0")/../../.."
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
xcrun swiftc -swift-version 6 tools/installer/Sources/{NativeLaunch,NotProton,MFXSwitch,HookActivity}.swift \
    tests/installer/mfxswitch/launch.swift -o "$home/check"
models=$(python3 tests/provider/available_models.py "$app")
env -i HOME="$home" CFFIXED_USER_HOME="$home" "$home/check" "$app" "$game" "$models"
