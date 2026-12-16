"""Validate the registered iOS runtime, resource layout and device linkage."""
import json
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile


def query_models(scratch, *, bundled=False):
    flags = ["-DMFXSWITCH_BUNDLED_FSR4=1", "-DMFXSWITCH_IOS_LITE=1"] if bundled else []
    src = Path(__file__).resolve().parents[3] / "src"
    exe = scratch / "catalog"
    subprocess.run(["xcrun", "clang++", "-std=c++17", *flags, "-I", src, "-x", "c++", "-", "-o", exe],
                   check=True, text=True, input=r"""
#include "live/mfxswitch_models.h"
#include <cstdio>
int main() {
    for (const auto &entry : models) {
        const auto &m = entry.model;
        printf("%s\t%s\t%s\n", m.identifier, m.name, m.derivedFrom ? m.derivedFrom : "");
    }
}
""")
    rows = subprocess.check_output([exe], text=True).splitlines()
    return [{"id": key, "name": name, **({"derivedFrom": base} if base else {})}
            for key, name, base in (row.split("\t") for row in rows)]


def check(app, scratch):
    models = query_models(scratch)
    provider = app / "Contents/Resources" / "MFXSwitch"
    manifest = json.loads((provider / "manifest.json").read_text())
    sdk = manifest["ios"]
    assert "api" not in sdk
    assert sdk["runtimeABI"] == 4
    assert not {"architecture", "headers", "resources", "staticLibrary"}.intersection(sdk)
    assert manifest["schemaVersion"] == 2 and "api" not in manifest
    assert sdk["overrides"] == ["temporal-upscaling"]
    assert "frame-generation" in manifest["overrides"]
    ios = provider / "iOS"
    framework = ios / "MFXSwitchRuntime.framework"
    assert list(ios.iterdir()) == [framework]
    assert not any(p.is_symlink() for p in framework.rglob("*"))
    meta = plistlib.loads((framework / "Info.plist").read_bytes())
    assert meta["CFBundlePackageType"] == "FMWK"
    assert meta["MinimumOSVersion"] == sdk["minimumOSVersion"]
    assert meta["CFBundleExecutable"] == "MFXSwitchRuntime"
    assert (framework / "Modules/module.modulemap").is_file()
    resources = framework / "MFXSwitch.bundle"
    resources.resolve(strict=True).relative_to(app.resolve())
    root = shutil.copytree(resources, scratch / "Game.app/MFXSwitch.bundle")
    assert {p.name for p in root.iterdir()} == {"Graphs", "Models", "Shaders", "Info.plist"}
    assert plistlib.loads((root / "Info.plist").read_bytes())["CFBundlePackageType"] == "BNDL"
    assert (root / "Graphs/runtime-msl-v1").is_file()
    assert (root / "Shaders/fsr411_model.h").is_file()
    assert (root / "Models/initializers.bin").is_file()
    assert not any(p.suffix in (".a", ".dylib") or "anr" in p.name for p in root.rglob("*"))
    assert manifest["upscalerModels"] == models
    assert sdk["upscalerModels"] == query_models(scratch, bundled=True)
    assert [m["id"] for m in models] == ["mfx.amd.fsr.4.1.2", "mfx.amd.fsr.4.1.1", "fsr.4.1.2.rg", "fsr.4.1.1.rg"]
    assert sdk["upscalerModels"] == models
    assert [m.get("derivedFrom") for m in models] == [None, None, "mfx.amd.fsr.4.1.2", "mfx.amd.fsr.4.1.1"]
    for preset in ("normal", "ultraperformance"):
        assert (root / f"Models/rg_heads_lite_{preset}.bin").stat().st_size
    for tier in (1080, 2160):
        for suffix in ("", "_ultraperformance"):
            native = root / f"Models/fsr412_native_{tier}{suffix}"
            assert (native / "fsr411_native_weights.bin").stat().st_size
        graphs = list((root / "Graphs").glob(f"fsr412_{tier}_*"))
        assert graphs and all((g / "initializer.bin").stat().st_size for g in graphs)
        assert not any(g.name.endswith("_px2") for g in graphs)
    runtime = framework / "MFXSwitchRuntime"
    headers = framework / "Headers"
    assert subprocess.check_output(["xcrun", "lipo", "-archs", runtime], text=True).strip() == "arm64"
    assert list(headers.iterdir()) == [headers / "MFXSwitchRuntime.h"]
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())["FSR4Runtime"]["iOS"]
    for key, path in (("Framework", framework), ("Resources", resources)):
        assert app / info[key] == path
        path.resolve(strict=True).relative_to(app.resolve())
    exports = subprocess.check_output(["xcrun", "nm", "-gUj", runtime], text=True).splitlines()
    assert "_MFXSwitchInitialize" in exports
    assert "_mfxswitch_get_api" not in exports and not any(s.startswith("_fsr4_ios_") for s in exports)
    probe = root.parent / "Game"
    subprocess.run(["xcrun", "--sdk", "iphoneos", "clang", "-target",
                    "arm64-apple-ios" + sdk["minimumOSVersion"], "-F", ios,
                    "-x", "c", "-", "-framework", "MFXSwitchRuntime", "-lc++", "-Wl,-dead_strip",
                    "-framework", "Foundation", "-framework", "Metal", "-framework", "MetalFX",
                    "-o", probe], text=True, check=True, input="""
#include <MFXSwitchRuntime/MFXSwitchRuntime.h>
_Static_assert(MFXSWITCH_RUNTIME_ABI == 4, "iOS SDK ABI mismatch");
_Static_assert(sizeof(MFXSwitchModel) == 3 * sizeof(const char *), "Game model ABI mismatch");
int main(void) {
    MFXSwitchInitialize();
    if (MFXSwitchGetSelectedModel() || MFXSwitchGetSelectedModelSource() != MFXSwitchSourceAutomatic) return 1;
    if (!MFXSwitchGetModelCount()) return 1;
    return !MFXSwitchSelectModel(MFXSwitchGetModel(0)->identifier);
}
""")
    assert "MFXSwitchRuntime.framework" not in subprocess.check_output(["xcrun", "otool", "-L", probe], text=True)
    symbols = subprocess.check_output(["xcrun", "nm", probe], text=True)
    assert "_fsr411_encode_live_frame" in symbols and "_fsr412_encode_live_frame" in symbols
    assert not any(name in symbols for name in ("_dlopen", "_MFXSwitchLoadProvider",
                                                 "_SecStaticCode", "_mfxswitch_get_provider"))


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as tmp:
        check(Path(sys.argv[1]), Path(tmp))
