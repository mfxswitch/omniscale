#!/usr/bin/env python3
"""Package the static MetalFX runtime for arm64 iOS games alongside NativeRuntime."""
import argparse
import json
from pathlib import Path
import plistlib
import shutil


def package_resources(runtime, dest, *, include_lite=False):
    """Only the iOS package embedded in OmniScale opts into Lite assets."""
    graphs, models, shaders = (dest / name for name in ("Graphs", "Models", "Shaders"))
    for folder in (graphs, models, shaders):
        folder.mkdir(parents=True)
    source = runtime / "src/fsr41x"
    shutil.copyfile(source / "fsr411_model.h", shaders / "fsr411_model.h")
    for kernel in ("fsr411_helpers", "fsr411_reference", "fsr411_simd", "fsr411_mpp", "fsr41x_reduced_grid",
                   "fsr41x_rg_heads_mpp"):
        name = kernel + ".metal"
        shutil.copyfile(source / "shaders" / name, shaders / name)

    generated = runtime / "build"
    for suffix, preset in (("", "normal"), ("-ultraperformance", "ultraperformance")):
        name = f"initializers{suffix}.bin"
        shutil.copyfile(runtime / "third_party/fsr411" / name, models / name)
        for model in (("full", "lite") if include_lite else ("full",)):
            name = f"rg_heads_{model}_{preset}.bin"
            shutil.copyfile(generated / name, models / name)

    for family in (("fsr411", "fsr412") if include_lite else ("fsr411",)):
        bindings = sorted(generated.glob(f"{family}_[0-9]*/bindings.json"))
        if not bindings:
            raise ValueError(f"Missing {family} shader graphs")
        for path in bindings:
            if path.parent.name.endswith("_px2"):  # Desktop pixel fix variant
                continue
            graph = json.loads(path.read_text())
            target = graphs / path.parent.name
            target.mkdir()
            files = {"bindings.json"}
            if family == "fsr412":
                files.add("initializer.bin")
            for kernel in graph["kernels"].values():
                files.add(kernel["library"])
                if kernel.get("literal_tables"):
                    files.add(kernel["literal_tables"])
            for name in files:
                if Path(name).name != name or Path(name).suffix not in (".metal", ".json", ".bin"):
                    raise ValueError(f"Unexpected iOS shader asset {name}")
                shutil.copyfile(path.parent / name, target / name)
        for tier in (1080, 2160):
            for suffix in ("", "_ultraperformance"):
                folder = f"{family}_native_{tier}{suffix}"
                (models / folder).mkdir()
                for name in ("fsr411_native_manifest.json", "fsr411_native_params.bin", "fsr411_native_weights.bin"):
                    shutil.copyfile(generated / folder / name, models / folder / name)
    shutil.copyfile(generated / "runtime-msl-v1", graphs / "runtime-msl-v1")


def build(out, runtime=None, *, include_lite=False):
    from build_bundled import build_runtime
    out.mkdir()
    build_runtime(out, ios=True, include_lite=include_lite)
    if runtime:
        package_bundle(runtime, out / "MFXSwitchRuntime.framework", include_lite=include_lite)


def package_bundle(runtime, dest, *, include_lite=False):
    bundle = dest / "MFXSwitch.bundle"
    package_resources(runtime, bundle, include_lite=include_lite)
    (bundle / "Info.plist").write_bytes(plistlib.dumps({
        "CFBundleIdentifier": "io.github.pikandchute.MFXSwitchResources",
        "CFBundleName": "MFXSwitch",
        "CFBundlePackageType": "BNDL",
        "CFBundleInfoDictionaryVersion": "6.0",
        "CFBundleVersion": "1",
    }))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    parser.add_argument("--runtime", type=Path, help="Include iOS resources from a prepared installer runtime")
    parser.add_argument("--include-lite", action="store_true", help="Include Lite for the OmniScale app only")
    args = parser.parse_args()
    build(args.output.resolve(), args.runtime, include_lite=args.include_lite)
