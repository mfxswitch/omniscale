#!/usr/bin/env python3
"""Build the static or launcher MFXSwitch runtime with built-in FSR 4 models."""
import argparse
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]


def build_runtime(out, ios=False, *, launcher=False, bundled=True, swiftpm=False, include_lite=False):
    if include_lite and (not ios or not bundled or launcher or swiftpm):
        raise ValueError("Lite is only supported in FSR4Mac's embedded iOS runtime")
    sources = ["runtime/Runtime.cpp", "runtime/Ownership.mm", "runtime/Temporal.mm"]
    if bundled:
        sources.extend(["bundled/FSR4.mm", "live/fsr4_live.mm",
                        "fsr41x/fsr411_live.mm"])
    if include_lite:
        sources.append("fsr41x/fsr412_live.mm")
    if ios:
        compiler = ["xcrun", "--sdk", "iphoneos", "clang++", "-target", "arm64-apple-ios26.0"]
    else:
        sources.extend(["runtime/Discovery.mm", "runtime/Interpolation.mm"])
        compiler = ["xcrun", "--sdk", "macosx", "clang++", "-arch", "arm64", "-arch", "x86_64",
                    "-mmacosx-version-min=26.0"]
    flags = ["-std=c++17", "-fobjc-arc", "-O2", "-fvisibility=hidden", "-fvisibility-inlines-hidden",
             "-Isrc", "-Isrc/common", "-Isrc/live", "-Isrc/fsr402", "-Isrc/fsr41x"]
    if bundled:
        flags.extend(["-DMFXSWITCH_BUNDLED_FSR4=1", "-DFSR4_MFXSWITCH_PROVIDER=1"])
    if include_lite:
        flags.append("-DMFXSWITCH_IOS_LITE=1")
    if swiftpm:
        flags.append("-DMFXSWITCH_SWIFTPM=1")
    if launcher:
        if ios:
            raise ValueError("Launcher builds require macOS")
        sources.append("runtime/Launcher.mm")
        flags.append("-DMFXSWITCH_LAUNCHER=1")
    include = out / "include"
    if not launcher:
        include.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(ROOT / "src/runtime/MFXSwitchRuntime.h", include / "MFXSwitchRuntime.h")
    archive = out / "lib/libMFXSwitchRuntime.a"
    archive.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as tmp:
        def compile_source(source):
            obj = Path(tmp) / Path(source).with_suffix(".o").name
            subprocess.run([*compiler, *flags, "-c", "src/" + source, "-o", obj], cwd=ROOT, check=True)
            return obj
        with ThreadPoolExecutor(max_workers=4) as pool:
            objects = list(pool.map(compile_source, sources))
        if launcher:
            dylib = out / "lib/libMFXSwitchRuntime.dylib"
            subprocess.run([*compiler, "-dynamiclib", *objects, "-framework", "Foundation", "-framework", "Metal",
                            "-framework", "MetalFX", "-framework", "Security",
                            "-Wl,-dead_strip,-no_exported_symbols", "-install_name", "@rpath/" + dylib.name,
                            "-o", dylib], check=True)
            subprocess.run(["codesign", "--force", "--sign", "-", "--timestamp=none", dylib], check=True)
            subprocess.run(["codesign", "--verify", "--strict", "--all-architectures", dylib], check=True)
            return
        subprocess.run(["xcrun", "libtool", "-static", "-o", archive, *objects], check=True)
        # The package target supplies its resource accessor at final link time.
        if swiftpm:
            return
        probe = Path(tmp) / "game"
        extra = [] if ios else ["-framework", "Security"]
        source = probe.with_suffix(".cpp")
        source.write_text('#include "MFXSwitchRuntime.h"\nint main() { MFXSwitchInitialize(); return MFXSwitchGetModelCount(); }')
        subprocess.run([*compiler, "-I", include, source, archive,
                        "-framework", "Foundation", "-framework", "Metal", "-framework", "MetalFX",
                        *extra, "-Wl,-dead_strip", "-o", probe], check=True)
        symbols = subprocess.check_output(["xcrun", "nm", "-arch", "arm64", probe], text=True)
        for model in ("fsr411", "fsr412"):
            if (f"_{model}_encode_live_frame" in symbols) != (bundled and (model == "fsr411" or include_lite)):
                raise RuntimeError(f"Unexpected {model} linkage (bundled={bundled})")
        if ios and any(s in symbols for s in ("_dlopen", "_MFXSwitchLoadProvider", "_SecStaticCode")):
            raise RuntimeError("External provider loading linked into iOS game")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    parser.add_argument("--runtime", type=Path, help="Prepared NativeRuntime to export alongside the library")
    parser.add_argument("--launcher", action="store_true", help="Build a launcher dylib instead of a static runtime")
    args = parser.parse_args()
    build_runtime(args.output.resolve(), launcher=args.launcher)
    if args.runtime:
        from build_ios import package_resources
        package_resources(args.runtime, args.output / ("Resources" if args.launcher else "MFXSwitch"))
