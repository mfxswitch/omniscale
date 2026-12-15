#!/usr/bin/env python3
"""Package the static MetalFX runtime for arm64 iOS games alongside NativeRuntime."""
import argparse
import json
from pathlib import Path
import shutil


def package_resources(runtime, dest):
    """Export only assets read by the Full and Full RG encoders."""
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
        name = f"rg_heads_full_{preset}.bin"
        shutil.copyfile(generated / name, models / name)

    bindings = sorted(generated.glob("fsr411_[0-9]*/bindings.json"))
    if not bindings:
        raise ValueError("Missing fsr411 shader graphs")
    for path in bindings:
        graph = json.loads(path.read_text())
        target = graphs / path.parent.name
        target.mkdir()
        files = {"bindings.json"}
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
            folder = f"fsr411_native_{tier}{suffix}"
            (models / folder).mkdir()
            for name in ("fsr411_native_manifest.json", "fsr411_native_params.bin", "fsr411_native_weights.bin"):
                shutil.copyfile(generated / folder / name, models / folder / name)
    shutil.copyfile(generated / "runtime-msl-v1", graphs / "runtime-msl-v1")


def build(out, runtime=None):
    from build_bundled import build_runtime
    out.mkdir()
    build_runtime(out, ios=True)
    if runtime:
        package_resources(runtime, out / "Resources")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    parser.add_argument("--runtime", type=Path, help="Include iOS resources from a prepared installer runtime")
    args = parser.parse_args()
    build(args.output.resolve(), args.runtime)
