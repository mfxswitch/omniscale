#!/bin/bash
# SPDX-License-Identifier: MIT
# Switch between external FSR plugins.
# No writes to the real plugin store or registry.
set -euo pipefail
cd "$(dirname "$0")/../.."
app="$(cd "${1:-dist/local/OmniScale Local.app}" && pwd -P)"
make mfxswitch-runtime
sdk=build/MFXSwitchRuntime
out=$(mktemp -d "$PWD/build/plugin-gpu.XXXXXX")
echo "GPU fixture: $out"
fixture="$out/PluginFixture.app"
resources="$fixture/Contents/Resources"
provider="$resources/MFXSwitch"
mkdir -p "$fixture/Contents/MacOS"
mkdir -p "$provider/lib" "$resources/store" "$out/home/Library/Application Support/fsr4-native-macos"
cp "$app/Contents/Resources/MFXSwitch/"{manifest.json,anr_helpers.metal} "$provider/"
for source in "$app/Contents/Resources/SharedWeights/"*.bin; do
    model=mfx.amd.fsr.4.1.1
    if [[ "$source" == *initializers-lite* ]]; then model=mfx.amd.fsr.4.1.2; fi
    weights="$resources/weights/sha256/$model"
    mkdir -p "$weights"
    cp "$source" "$weights/$(python3 third_party/mfxswitch/tools/weight_name.py "$source")"
done
flags=(-std=c++17 -fobjc-arc -O2 -mmacosx-version-min=26.0 -framework Metal -framework Foundation
       -framework MetalFX -framework Security -I"$sdk/include")
root="-DFSR4_PLUGIN_TEST_ROOT=\"$resources/store\""
clang++ "${flags[@]}" "$root" "-DFSR4_PLUGIN_TEST_REGISTRY=\"$resources\"" tools/installer/UpscalerTool.mm -larchive src/provider/PluginCatalog.mm -o "$out/tool"
make mfxswitch-provider MFX_PROVIDER="$provider/lib" CXX="clang++ -DFSR4_PLUGIN_TEST_ROOT=\\\"$resources/store\\\" -DFSR4_PLUGIN_TEST_REGISTRY=\\\"$resources\\\""
clang++ "${flags[@]}" tests/plugins/Game.mm "$sdk/lib/libMFXSwitchRuntime.a" -o "$out/game"
plugins=${FSR4_PLUGIN_DIR:-../fsr4-mfxplugin/build/plugins}
for name in Full FullRG Lite LiteRG; do
    cp -R "$plugins/$name.mfxplugin" "$out/"
done
mode=packaged
if [[ $(plutil -extract CFBundleIdentifier raw "$out/Full.mfxplugin/Contents/Info.plist") == org.fsr4mac.test.full ]]; then
    mode=production
fi
for arch in x86_64 arm64; do
    for name in Full FullRG Lite LiteRG; do
        test "$(nm -arch "$arch" -gjU "$out/$name.mfxplugin/Contents/MacOS/$name")" = _mfxswitch_get_upscaler
    done
done
game() {
    env -i HOME="$out/home" CFFIXED_USER_HOME="$out/home" FSR4_TEST_HOME="$out/home" "$out/game" "$provider" "$1"
}
game empty
for bundle in "$out/"*.mfxplugin; do
    digest=$("$out/tool" inspect "$bundle" | plutil -extract sha256 raw -)
    "$out/tool" install "$provider" "$bundle" "$digest"
done
"$out/tool" list "$provider" | python3 -c 'import json,sys; rows=json.load(sys.stdin); assert len(rows)==4 and all("issue" not in r for r in rows), rows'
game "$mode" > "$out/plugin.sha256"
cp "$out/game" "$fixture/Contents/MacOS/Game"
echo '<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>org.fsr4mac.pluginfixture</string><key>CFBundleExecutable</key><string>Game</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>' > "$fixture/Contents/Info.plist"
echo '<plist version="1.0"><dict><key>com.apple.security.app-sandbox</key><true/></dict></plist>' > "$out/sandbox.plist"
codesign -fs - --entitlements "$out/sandbox.plist" "$fixture"
"$fixture/Contents/MacOS/Game" "$provider" "$mode" > "$out/sandbox.sha256"
diff -u "$out/plugin.sha256" "$out/sandbox.sha256"
echo "App Sandbox fixture matched unsandboxed output and history"

if [[ -n "${ANR_RUNTIME:-}" ]]; then
    bash tests/plugins/framegen.sh "$out" "$ANR_RUNTIME"
fi
