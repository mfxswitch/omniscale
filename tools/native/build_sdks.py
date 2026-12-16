# SPDX-License-Identifier: MIT
"""Package standalone MFXSwitch v2 SDKs from the public runtime build products."""
import argparse
from pathlib import Path
import shutil
import subprocess
import tempfile

from build_bundled import build_runtime
from build_ios import build as build_ios, package_resources
from model_notices import write_notices

ROOT = Path(__file__).resolve().parents[2]
RUNTIME = ROOT / "build/MFXSwitchRuntime"


def copy(source, target):
    target.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(source, target)


def pack(folder, out):
    archive = Path(shutil.make_archive(str(folder), "zip", folder.parent, folder.name))
    print(archive.replace(out / archive.name))


def swift_package(folder, *, bundled):
    """Make the macOS download usable as a standalone Swift package."""
    templates = ROOT / "sdk/SwiftPM"
    copy(templates / "Runtime.m", folder / "Runtime.m")
    launcher = (templates / "Launcher.swift").read_text()
    models = ""
    if bundled:
        with tempfile.TemporaryDirectory() as tmp:
            generator = Path(tmp) / "launcher-models"
            subprocess.run(["xcrun", "clang++", "-std=c++17", templates / "LauncherModels.cpp",
                            "-o", generator], check=True)
            models = subprocess.check_output([generator], text=True)
    (folder / "Launcher.swift").write_text(launcher.replace("        // @BUNDLED_MODELS@\n", models))
    # Explicitly expose the game API. The manual SDK also contains provider headers.
    (folder / "macOS/include/module.modulemap").write_text(
        'module MFXSwitchRuntime {\n  header "MFXSwitchRuntime.h"\n  export *\n}\n')
    manifest = (templates / "Package.swift.in").read_text()
    assets = ["Launcher/Resources/Graphs", "Launcher/Resources/Models",
              "Launcher/Resources/Shaders", "Notices"] if bundled else []
    manifest = (manifest.replace("@PACKAGE@", folder.name)
                .replace("@EXCLUDE@", '"Launcher/lib"' if bundled else '"Launcher"')
                .replace("@RESOURCES@", ", ".join(f'.copy("{path}")' for path in assets))
                .replace("@NOTICES@", ', .copy("Notices")' if bundled else ""))
    (folder / "Package.swift").write_text(manifest)
    with tempfile.TemporaryDirectory() as tmp:
        # The macOS package uses SwiftPM's resource bundle instead of the app root.
        source = folder / "macOS"
        if bundled:
            source = Path(tmp) / "bundled"
            build_runtime(source, swiftpm=True)
        archive = Path(tmp) / "libMFXSwitchCore.a"
        subprocess.run(["xcrun", "lipo", source / "lib/libMFXSwitchRuntime.a",
                        "-thin", "arm64", "-output", archive], check=True)
        subprocess.run(["xcodebuild", "-create-xcframework", "-library", archive,
                        "-output", folder / "MFXSwitchCore.xcframework"], check=True)


def core(stage, out):
    runtime = stage / "MFXSwitchRuntime"
    copy(ROOT / "sdk/Runtime.md", runtime / "README.md")
    copy(RUNTIME / "lib/libMFXSwitchRuntime.a", runtime / "macOS/lib/libMFXSwitchRuntime.a")
    copy(ROOT / "build/MFXSwitchLauncher/lib/libMFXSwitchRuntime.dylib",
         runtime / "Launcher/lib/libMFXSwitchRuntime.dylib")
    build_runtime(runtime / "iOS", ios=True, bundled=False)
    for header in ("MFXSwitchRuntime.h", "MFXSwitchProvider.h", "MFXSwitchMarker.h"):
        copy(RUNTIME / "include" / header, runtime / "macOS/include" / header)
    copy(RUNTIME / "include/MFXSwitchProvider.h", runtime / "iOS/include/MFXSwitchProvider.h")
    swift_package(runtime, bundled=False)
    pack(runtime, out)

    provider = stage / "MFXSwitchProvider"
    for name in ("Makefile", "Provider.m", "Check.m", "manifest.json", "README.md"):
        copy(ROOT / "sdk/ProviderTemplate" / name, provider / name)
    for header in ("MFXSwitchRuntime.h", "MFXSwitchProvider.h"):
        copy(RUNTIME / "include" / header, provider / "include" / header)
    for header in ("mfxswitch_resources.h", "mfxswitch_weights.h", "mfxswitch_home.h"):
        copy(ROOT / "src/common" / header, provider / "include" / header)
    copy(ROOT / "docs/mfxswitch_weights.json", provider / "mfxswitch_weights.json")
    copy(RUNTIME / "lib/libMFXSwitchRuntime.a", provider / "lib/libMFXSwitchRuntime.a")
    copy(RUNTIME / "lib/libMFXSwitchProviderRuntime.a", provider / "lib/libMFXSwitchProviderRuntime.a")
    pack(provider, out)


def fsr4(stage, out, runtime):
    bundle = stage / "MFXSwitchRuntimeBundled"
    copy(ROOT / "sdk/FSR4.md", bundle / "README.md")
    write_notices(bundle / "Notices")
    # All three integrations use identical assets. Ship just one copy.
    package_resources(runtime, bundle / "Launcher/Resources")
    build_runtime(bundle / "macOS")
    build_runtime(bundle / "Launcher", launcher=True)
    build_ios(bundle / "iOS")
    swift_package(bundle, bundled=True)
    pack(bundle, out)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, default=ROOT / "build/MFXSwitchSDKs")
    parser.add_argument("--runtime", type=Path, help="Also package FSR 4 using this NativeRuntime")
    args = parser.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=args.out.resolve()) as tmp:
        core(Path(tmp), args.out)
        if args.runtime:
            fsr4(Path(tmp), args.out, args.runtime)
