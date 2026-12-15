#!/bin/bash
# Like live_modes.sh, but with the actual Mac App Sandbox and launch helper.
set -eu
app="$(cd "$1" && pwd -P)"
cd "$(dirname "$0")/../../.."
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
home="$(cd "$scratch" && pwd -P)"
game="$home/Fixture.app"
mkdir -p "$game/Contents/MacOS" "$game/Contents/Resources"
# Use a unique sibling of the real user registry. Never change its default.
registry=$(mktemp -d "$HOME/Library/Application Support/MFXSwitchTest.XXXXXX")
trap 'rm -rf "$registry" "$scratch"' EXIT
ditto "$app" "$game/Contents/Resources/FSR4Mac.app"
app="$game/Contents/Resources/FSR4Mac.app"
provider="$app/Contents/Resources/MFXSwitch"
id=$(plutil -extract id raw "$provider/manifest.json")
mkdir "$registry/providers"
ln -s "$provider" "$registry/providers/$id"
ln -s "providers/$id" "$registry/default"

# Compile only the fixture launcher with a different registry name. It still
# has to discover the account home and follow both links from the sandbox.
runtime="$app/Contents/Frameworks/libMFXSwitchRuntime.dylib"
xcrun clang++ -std=c++17 -O2 -fobjc-arc -mmacosx-version-min=26.0 -dynamiclib \
    -DMFXSWITCH_LAUNCHER=1 -DMFXSWITCH_TEST_REGISTRY=\""${registry##*/}"\" \
    src/runtime/{Runtime.cpp,Discovery.mm,Temporal.mm,Interpolation.mm,Launcher.mm} \
    -framework Foundation -framework Metal -framework MetalFX -framework Security -framework QuartzCore \
    -Wl,-dead_strip,-no_exported_symbols -install_name @rpath/libMFXSwitchRuntime.dylib -o "$runtime"
codesign -fs - "$runtime"
codesign -fs - "$app"
cat > "$game/Contents/Info.plist" <<'EOF'
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>org.fsr4mac.SandboxFixture</string>
<key>CFBundleExecutable</key><string>Fixture</string>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
EOF
echo '<plist version="1.0"><dict><key>com.apple.security.app-sandbox</key><true/></dict></plist>' > "$home/sandbox.plist"
xcrun clang++ -std=c++17 -O2 -fobjc-arc -mmacosx-version-min=26.0 -DSANDBOX_HOST \
    -Itools/bench -Isrc/fsr41x -Isrc/common \
    -framework Foundation -framework Metal -framework MetalFX \
    tests/installer/mfxswitch/live_modes.mm -o "$game/Contents/MacOS/Fixture"
codesign -fs - --entitlements "$home/sandbox.plist" "$game"
xcrun swiftc -swift-version 6 tools/installer/Sources/{NativeLaunch,MFXSwitch,HookActivity}.swift \
    tests/installer/mfxswitch/sandbox.swift -o "$home/check"
env -i HOME="$home" CFFIXED_USER_HOME="$home" "$home/check" "$app" "$home" "$game/Contents/MacOS/Fixture"
