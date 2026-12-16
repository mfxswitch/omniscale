#!/bin/bash
# SPDX-License-Identifier: MIT
set -euo pipefail
cd "$(dirname "$0")/../../.."
spike="${1:?Pass a tested spike build directory}"
source="${2:?Pass an unmodified Local app}"
out=$(mktemp -d "$PWD/build/external.XXXXXX")
echo "$out"
sdk=build/MFXSwitchRuntime
cp -R "$spike/Provider" "$spike/reference.sha256" "$out"
mkdir -p "$out/home/Library/Application Support/fsr4-native-macos"
flags=(-std=c++17 -O2 -mmacosx-version-min=26.0 -fobjc-arc -I"$sdk/include"
       -framework MetalFX -framework Foundation -framework Metal -framework Security)
binary="$out/Provider/lib/libMFXSwitchProvider.dylib"
clang -arch arm64 -arch x86_64 -O2 -mmacosx-version-min=26.0 -fobjc-arc -fvisibility=hidden \
    -I"$sdk/include" -c experiments/upscaler/Activity.m -o "$out/activity.o"
clang++ "${flags[@]}" -arch arm64 -arch x86_64 -dynamiclib -fvisibility=hidden -fvisibility-inlines-hidden \
    -DSPIKE_EXTERNAL_PLUGIN -Wl,-dead_strip experiments/upscaler/Provider.mm "$out/activity.o" \
    -Wl,-force_load,"$sdk/lib/libMFXSwitchProviderRuntime.a" \
    -Wl,-exported_symbol,_mfxswitch_get_provider,-exported_symbol,_mfxswitch_start_provider_v1 \
    -install_name @rpath/libMFXSwitchProvider.dylib -o "$binary"
codesign -fs - "$binary"
clang++ "${flags[@]}" experiments/upscaler/Game.mm "$sdk/lib/libMFXSwitchRuntime.a" -o "$out/game"
app="$out/ExternalTest.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$out/game" "$app/Contents/MacOS/Game"
cp -R "$out/Provider" "$app/Contents/Resources/"
echo '<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>org.fsr4mac.externaltest</string><key>CFBundleExecutable</key><string>Game</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>' > "$app/Contents/Info.plist"
echo '<plist version="1.0"><dict><key>com.apple.security.app-sandbox</key><true/></dict></plist>' > "$out/sandbox.plist"
codesign -fs - --entitlements "$out/sandbox.plist" "$app"
folder="/Library/Application Support/FSR4Mac/Plugins"
codesign --verify --strict "$folder/FullRG.mfxplugin" "$folder/LiteRG.mfxplugin"
"$app/Contents/MacOS/Game" "$app/Contents/Resources/Provider" plugin > "$out/sandbox.sha256"
diff -u "$out/reference.sha256" "$out/sandbox.sha256"
python3 experiments/upscaler/local.py "$source" "$out"
