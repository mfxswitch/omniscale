#!/bin/bash
# SPDX-License-Identifier: MIT
# Switch between two real plugins and the built-in Lite RG renderer.
# No writes to the real plugin store or registry.
set -euo pipefail
cd "$(dirname "$0")/../.."
app="$(cd "${1:-dist/local/FSR4Mac Local.app}" && pwd -P)"
make mfxswitch-runtime
sdk=build/MFXSwitchRuntime
out=$(mktemp -d "$PWD/build/plugin-gpu.XXXXXX")
echo "GPU fixture: $out"
fixture="$out/PluginFixture.app"
resources="$fixture/Contents/Resources"
provider="$resources/MFXSwitch"
mkdir -p "$fixture/Contents/MacOS"
mkdir -p "$provider/lib" "$resources/store" "$out/home/Library/Application Support/fsr4-native-macos"
cp -R "$app/Contents/Resources/NativeRuntime" "$resources/NativeRuntime"
weights="$resources/weights/sha256/mfx.amd.fsr.4.1.1"
mkdir -p "$weights"
for name in initializers.bin initializers-ultraperformance.bin; do
    source="$resources/NativeRuntime/third_party/fsr411/$name"
    cp "$source" "$weights/$(shasum -a 256 "$source" | cut -d' ' -f1)"
done
cp "$app/Contents/Resources/MFXSwitch/manifest.json" "$provider/"
flags=(-std=c++17 -fobjc-arc -O2 -mmacosx-version-min=26.0 -framework Metal -framework Foundation
       -framework MetalFX -framework Security -I"$sdk/include")
root="-DFSR4_PLUGIN_TEST_ROOT=\"$resources/store\""
clang++ "${flags[@]}" "$root" "-DFSR4_PLUGIN_TEST_REGISTRY=\"$resources\"" tools/installer/UpscalerTool.mm src/provider/PluginCatalog.mm -o "$out/tool"
make mfxswitch-provider MFX_PROVIDER="$provider/lib" CXX="clang++ -DFSR4_PLUGIN_TEST_ROOT=\\\"$resources/store\\\" -DFSR4_PLUGIN_TEST_REGISTRY=\\\"$resources\\\""
clang++ "${flags[@]}" tests/plugins/Game.mm "$sdk/lib/libMFXSwitchRuntime.a" -o "$out/game"
python3 tools/native/build_upscaler_plugin.py "$resources/NativeRuntime" "$out/FullRG.mfxplugin"
PYTHONPATH=tools/native python3 - "$resources/NativeRuntime" "$out/Full.mfxplugin" <<'PYTEST'
from pathlib import Path
import sys
from build_upscaler_plugin import build
build(Path(sys.argv[1]), Path(sys.argv[2]), reduced=False, fixture=True)
PYTEST
for arch in x86_64 arm64; do
    test "$(nm -arch "$arch" -gjU "$out/Full.mfxplugin/Contents/MacOS/Full")" = _mfxswitch_get_upscaler
    test "$(nm -arch "$arch" -gjU "$out/FullRG.mfxplugin/Contents/MacOS/FullRG")" = _mfxswitch_get_upscaler
done
game() {
    env -i HOME="$out/home" CFFIXED_USER_HOME="$out/home" "$out/game" "$provider" "$1"
}
game reference > "$out/builtin.sha256"
for bundle in "$out/FullRG.mfxplugin" "$out/Full.mfxplugin"; do
    digest=$("$out/tool" inspect "$bundle" | plutil -extract sha256 raw -)
    "$out/tool" install "$provider" "$bundle" "$digest"
done
"$out/tool" list "$provider" | python3 -c 'import json,sys; rows=json.load(sys.stdin); assert len(rows)==2 and all("issue" not in r for r in rows), rows'
game production > "$out/plugin.sha256"
diff -u "$out/builtin.sha256" "$out/plugin.sha256"
echo "Full and Full RG plugins matched built-in output and history"
cp "$out/game" "$fixture/Contents/MacOS/Game"
echo '<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>org.fsr4mac.pluginfixture</string><key>CFBundleExecutable</key><string>Game</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>' > "$fixture/Contents/Info.plist"
echo '<plist version="1.0"><dict><key>com.apple.security.app-sandbox</key><true/></dict></plist>' > "$out/sandbox.plist"
codesign -fs - --entitlements "$out/sandbox.plist" "$fixture"
"$fixture/Contents/MacOS/Game" "$provider" production > "$out/sandbox.sha256"
diff -u "$out/builtin.sha256" "$out/sandbox.sha256"
echo "App Sandbox fixture matched built-in output and history"

if [[ -n "${ANR_RUNTIME:-}" ]]; then
    bash tests/plugins/framegen.sh "$out" "$ANR_RUNTIME"
fi
