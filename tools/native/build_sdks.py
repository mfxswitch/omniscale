# SPDX-License-Identifier: MIT
"""Package standalone MFXSwitch v2 SDKs from the public runtime build products."""
import argparse
from pathlib import Path
import shutil
import subprocess
import tempfile

from build_bundled import build_runtime, mfxsdk
from build_ios import build as build_ios, package_resources
from model_notices import write_notices

ROOT = Path(__file__).resolve().parents[2]


def fsr4(stage, out, runtime):
    bundle = stage / "MFXSwitchRuntimeBundled"
    mfxsdk.copy(ROOT / "sdk/FSR4.md", bundle / "README.md")
    write_notices(bundle / "Notices")
    # Each platform framework can be copied independently of the launcher.
    package_resources(runtime, bundle / "Launcher/Resources")
    macos, ios = stage / "fsr-mac", stage / "fsr-ios"
    build_runtime(macos)
    build_runtime(bundle / "Launcher", launcher=True)
    build_ios(ios, runtime)
    shutil.copytree(ios / "MFXSwitchRuntime.framework/MFXSwitch.bundle",
                    macos / "MFXSwitchRuntime.framework/Resources/MFXSwitch.bundle")
    generator = stage / "launcher-models"
    subprocess.run(["xcrun", "clang++", "-std=c++17", ROOT / "sdk/SwiftPM/LauncherModels.cpp",
                    "-o", generator], check=True)
    models = subprocess.check_output([generator], text=True)
    mfxsdk.swift_package(bundle, macos=macos, ios=ios, bundled=True, models=models)
    mfxsdk.pack(bundle, out)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, default=ROOT / "build/MFXSwitchSDKs")
    parser.add_argument("--runtime", type=Path, help="Also package FSR 4 using this NativeRuntime")
    args = parser.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=args.out.resolve()) as tmp:
        mfxsdk.core(Path(tmp), args.out, ROOT / "build")
        if args.runtime:
            fsr4(Path(tmp), args.out, args.runtime)
