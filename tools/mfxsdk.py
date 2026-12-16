# SPDX-License-Identifier: MIT
"""Build the modeless SDK or link a runtime with a caller-supplied model implementation."""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]


def ios_framework(out, *, provider_header):
    framework = out / "MFXSwitchRuntime.framework"
    headers = framework / "Headers"
    modules = framework / "Modules"
    modules.mkdir(parents=True)
    copy(ROOT / "src/runtime/MFXSwitchRuntime.h", headers / "MFXSwitchRuntime.h")
    module = """framework module MFXSwitchRuntime {
    header "MFXSwitchRuntime.h"
    link framework "MFXSwitchRuntime"
    link "c++"
    link framework "Foundation"
    link framework "Metal"
    link framework "MetalFX"
    export *
"""
    if provider_header:
        copy(ROOT / "src/runtime/MFXSwitchProvider.h", headers / "MFXSwitchProvider.h")
        module += '    explicit module Provider { header "MFXSwitchProvider.h" export * }\n'
    (modules / "module.modulemap").write_text(module + "}\n")
    (framework / "Info.plist").write_bytes(plistlib.dumps({
        "CFBundleIdentifier": "io.github.pikandchute.MFXSwitchRuntime",
        "CFBundleName": "MFXSwitchRuntime",
        "CFBundleExecutable": "MFXSwitchRuntime",
        "CFBundlePackageType": "FMWK",
        "CFBundleInfoDictionaryVersion": "6.0",
        "CFBundleShortVersionString": "2.0.0",
        "CFBundleVersion": "2.0.0",
        "CFBundleSupportedPlatforms": ["iPhoneOS"],
        "MinimumOSVersion": "26.0",
    }))
    return framework / "MFXSwitchRuntime"


def build_runtime(out, ios=False, *, launcher=False, swiftpm=False,
                  model_sources=(), extra_flags=(), check_symbols=()):
    sources = ["runtime/Runtime.cpp", "runtime/Ownership.mm", "runtime/Temporal.mm"]
    if ios:
        compiler = ["xcrun", "--sdk", "iphoneos", "clang++", "-target", "arm64-apple-ios26.0"]
    else:
        sources.extend(["runtime/Discovery.mm", "runtime/Interpolation.mm"])
        compiler = ["xcrun", "--sdk", "macosx", "clang++", "-arch", "arm64", "-arch", "x86_64",
                    "-mmacosx-version-min=26.0"]
    flags = ["-std=c++17", "-fobjc-arc", "-O2", "-fvisibility=hidden", "-fvisibility-inlines-hidden",
             *extra_flags]
    if model_sources:
        flags.append("-DMFXSWITCH_BUNDLED=1")
    if swiftpm:
        flags.append("-DMFXSWITCH_SWIFTPM=1")
    if launcher:
        if ios:
            raise ValueError("Launcher builds require macOS")
        sources.append("runtime/Launcher.mm")
        flags.append("-DMFXSWITCH_LAUNCHER=1")
    sources = [ROOT / "src" / name for name in sources] + [Path(p).resolve() for p in model_sources]
    if len({p.stem for p in sources}) != len(sources):
        raise ValueError("Runtime and model source files must have distinct object names")
    if ios:
        archive = ios_framework(out, provider_header=not model_sources)
    else:
        archive = out / "lib/libMFXSwitchRuntime.a"
        archive.parent.mkdir(parents=True, exist_ok=True)
        if not launcher:
            copy(ROOT / "src/runtime/MFXSwitchRuntime.h", out / "include/MFXSwitchRuntime.h")
    with tempfile.TemporaryDirectory() as tmp:
        def compile_source(source):
            obj = Path(tmp) / Path(source).with_suffix(".o").name
            subprocess.run([*compiler, *flags, "-c", source, "-o", obj], cwd=ROOT, check=True)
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
        header = "MFXSwitchRuntime/MFXSwitchRuntime.h" if ios else "MFXSwitchRuntime.h"
        link = (["-F", out, "-framework", "MFXSwitchRuntime"] if ios else
                ["-I", out / "include", archive, "-framework", "Security"])
        source = probe.with_suffix(".cpp")
        source.write_text('#include <' + header + '>\nint main() { MFXSwitchInitialize(); return MFXSwitchGetModelCount(); }')
        subprocess.run([*compiler, source, *link,
                        "-framework", "Foundation", "-framework", "Metal", "-framework", "MetalFX",
                        "-Wl,-dead_strip", "-o", probe], check=True)
        symbols = subprocess.check_output(["xcrun", "nm", "-arch", "arm64", probe], text=True)
        for symbol, expected in check_symbols:
            if (symbol in symbols) != expected:
                raise RuntimeError(f"Unexpected linkage for {symbol}")
        if ios and any(s in symbols for s in ("_dlopen", "_MFXSwitchLoadProvider", "_SecStaticCode")):
            raise RuntimeError("External provider loading linked into iOS game")


def copy(source, target):
    target.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(source, target)


def pack(folder, out):
    archive = Path(shutil.make_archive(str(folder), "zip", folder.parent, folder.name))
    print(archive.replace(out / archive.name))


def swift_package(folder, *, bundled_archive=None, models=""):
    bundled = bundled_archive is not None
    templates = ROOT / "sdk/SwiftPM"
    copy(templates / "Runtime.m", folder / "Runtime.m")
    launcher = (templates / "Launcher.swift").read_text()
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
        source = bundled_archive or folder / "macOS/lib/libMFXSwitchRuntime.a"
        archive = Path(tmp) / "libMFXSwitchCore.a"
        subprocess.run(["xcrun", "lipo", source,
                        "-thin", "arm64", "-output", archive], check=True)
        subprocess.run(["xcodebuild", "-create-xcframework", "-library", archive,
                        "-output", folder / "MFXSwitchCore.xcframework"], check=True)


def core(stage, out, build=ROOT / "build"):
    sdk = build / "MFXSwitchRuntime"
    runtime = stage / "MFXSwitchRuntime"
    copy(ROOT / "sdk/Runtime.md", runtime / "README.md")
    copy(sdk / "lib/libMFXSwitchRuntime.a", runtime / "macOS/lib/libMFXSwitchRuntime.a")
    copy(build / "MFXSwitchLauncher/lib/libMFXSwitchRuntime.dylib",
         runtime / "Launcher/lib/libMFXSwitchRuntime.dylib")
    build_runtime(runtime / "iOS", ios=True)
    for header in ("MFXSwitchRuntime.h", "MFXSwitchProvider.h", "MFXSwitchMarker.h"):
        copy(sdk / "include" / header, runtime / "macOS/include" / header)
    swift_package(runtime)
    pack(runtime, out)

    provider = stage / "MFXSwitchProvider"
    for name in ("Makefile", "Provider.m", "Check.m", "manifest.json", "README.md"):
        copy(ROOT / "sdk/ProviderTemplate" / name, provider / name)
    for header in ("MFXSwitchRuntime.h", "MFXSwitchProvider.h"):
        copy(sdk / "include" / header, provider / "include" / header)
    for header in ("mfxswitch_resources.h", "mfxswitch_weights.h", "mfxswitch_home.h"):
        copy(ROOT / "src/common" / header, provider / "include" / header)
    copy(ROOT / "docs/mfxswitch_weights.json", provider / "mfxswitch_weights.json")
    copy(sdk / "lib/libMFXSwitchRuntime.a", provider / "lib/libMFXSwitchRuntime.a")
    copy(sdk / "lib/libMFXSwitchProviderRuntime.a", provider / "lib/libMFXSwitchProviderRuntime.a")
    pack(provider, out)


if __name__ == "__main__":
    out = ROOT / "build/MFXSwitchSDKs"
    out.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=out) as tmp:
        core(Path(tmp), out)
