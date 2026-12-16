# SPDX-License-Identifier: MIT
"""Build the modeless SDK or link a runtime with a caller-supplied model implementation."""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]


def static_framework(out, *, ios, provider_header):
    framework = out / "MFXSwitchRuntime.framework"
    base = framework if ios else framework / "Versions/A"
    headers = base / "Headers"
    modules = base / "Modules"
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
    if not ios:
        module += '    link framework "Security"\n'
        (base / "Resources").mkdir()
        (framework / "Versions/Current").symlink_to("A")
        for name in ("Headers", "Modules", "Resources", "MFXSwitchRuntime"):
            (framework / name).symlink_to("Versions/Current/" + name)
        if provider_header:
            copy(ROOT / "src/runtime/MFXSwitchMarker.h", headers / "MFXSwitchMarker.h")
            module += '    explicit module Marker { header "MFXSwitchMarker.h" export * }\n'
    if provider_header:
        copy(ROOT / "src/runtime/MFXSwitchProvider.h", headers / "MFXSwitchProvider.h")
        module += '    explicit module Provider { header "MFXSwitchProvider.h" export * }\n'
    (modules / "module.modulemap").write_text(module + "}\n")
    info = base if ios else base / "Resources"
    (info / "Info.plist").write_bytes(plistlib.dumps({
        "CFBundleIdentifier": "io.github.pikandchute.MFXSwitchRuntime",
        "CFBundleName": "MFXSwitchRuntime",
        "CFBundleExecutable": "MFXSwitchRuntime",
        "CFBundlePackageType": "FMWK",
        "CFBundleInfoDictionaryVersion": "6.0",
        "CFBundleShortVersionString": "2.0.0",
        "CFBundleVersion": "2.0.0",
        "CFBundleSupportedPlatforms": ["iPhoneOS" if ios else "MacOSX"],
        ("MinimumOSVersion" if ios else "LSMinimumSystemVersion"): "26.0",
    }))
    return base / "MFXSwitchRuntime"


def build_runtime(out, ios=False, *, launcher=False,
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
    if launcher:
        if ios:
            raise ValueError("Launcher builds require macOS")
        sources.append("runtime/Launcher.mm")
        flags.append("-DMFXSWITCH_LAUNCHER=1")
    sources = [ROOT / "src" / name for name in sources] + [Path(p).resolve() for p in model_sources]
    if len({p.stem for p in sources}) != len(sources):
        raise ValueError("Runtime and model source files must have distinct object names")
    if launcher:
        (out / "lib").mkdir(parents=True, exist_ok=True)
    else:
        archive = static_framework(out, ios=ios, provider_header=not model_sources)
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
        probe = Path(tmp) / "game"
        source = probe.with_suffix(".cpp")
        source.write_text('#include <MFXSwitchRuntime/MFXSwitchRuntime.h>\n'
                          'int main() { MFXSwitchInitialize(); return MFXSwitchGetModelCount(); }')
        extra = [] if ios else ["-framework", "Security"]
        subprocess.run([*compiler, source, "-F", out, "-framework", "MFXSwitchRuntime",
                        "-framework", "Foundation", "-framework", "Metal", "-framework", "MetalFX",
                        *extra, "-Wl,-dead_strip", "-o", probe], check=True)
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
    # Preserve the versioned macOS framework's relative symlinks.
    archive = folder.with_suffix(".zip").resolve()
    subprocess.run(["/usr/bin/zip", "-qry", archive, folder.name], cwd=folder.parent, check=True)
    print(archive.replace(out / archive.name))


def swift_package(folder, *, macos, ios, bundled=False, models=""):
    subprocess.run(["xcodebuild", "-create-xcframework",
                    "-framework", macos.resolve() / "MFXSwitchRuntime.framework",
                    "-framework", ios.resolve() / "MFXSwitchRuntime.framework",
                    "-output", folder.resolve() / "MFXSwitchRuntime.xcframework"], check=True)
    templates = ROOT / "sdk/SwiftPM"
    copy(templates / "Runtime.m", folder / "Runtime.m")
    launcher = (templates / "Launcher.swift").read_text()
    (folder / "Launcher.swift").write_text(launcher.replace("        // @BUNDLED_MODELS@\n", models))
    # Preserve the original SwiftPM C include alongside the framework-qualified header.
    (folder / "include").mkdir()
    (folder / "include/MFXSwitchRuntime.h").write_text('#include <MFXSwitchRuntime/MFXSwitchRuntime.h>\n')
    manifest = (templates / "Package.swift.in").read_text()
    assets = ["Launcher/Resources/Graphs", "Launcher/Resources/Models",
              "Launcher/Resources/Shaders", "Notices"] if bundled else []
    manifest = (manifest.replace("@PACKAGE@", folder.name)
                .replace("@EXCLUDE@", '"Launcher/lib"' if bundled else '"Launcher"')
                .replace("@RESOURCES@", ", ".join(f'.copy("{path}")' for path in assets))
                .replace("@NOTICES@", ', .copy("Notices")' if bundled else ""))
    (folder / "Package.swift").write_text(manifest)


def core(stage, out, build=ROOT / "build"):
    sdk = build / "MFXSwitchRuntime"
    runtime = stage / "MFXSwitchRuntime"
    copy(ROOT / "sdk/Runtime.md", runtime / "README.md")
    macos, ios = stage / "core-mac", stage / "core-ios"
    archive = static_framework(macos, ios=False, provider_header=True)
    copy(sdk / "lib/libMFXSwitchRuntime.a", archive)
    copy(build / "MFXSwitchLauncher/lib/libMFXSwitchRuntime.dylib",
         runtime / "Launcher/lib/libMFXSwitchRuntime.dylib")
    build_runtime(ios, ios=True)
    swift_package(runtime, macos=macos, ios=ios)
    pack(runtime, out)

    provider = stage / "MFXSwitchProvider"
    for name in ("Makefile", "Provider.m", "Check.m", "manifest.json", "README.md"):
        copy(ROOT / "sdk/ProviderTemplate" / name, provider / name)
    for header in ("MFXSwitchRuntime.h", "MFXSwitchProvider.h", "MFXSwitchPlugin.h"):
        copy(sdk / "include" / header, provider / "include" / header)
    for header in ("mfxswitch_resources.h", "mfxswitch_weights.h", "mfxswitch_registry.h"):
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
