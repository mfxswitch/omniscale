#!/usr/bin/env python3
"""Build OmniScale with a prebuilt CrossOver installer and shared Mac runtime."""

from __future__ import annotations
import argparse
import hashlib
import json
import plistlib
import os
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import uuid
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
sys.path.insert(0, str(ROOT / "tools" / "crossover"))
sys.path.insert(0, str(ROOT / "tools" / "native"))
sys.path.insert(0, str(ROOT / "third_party/mfxswitch/tools"))
if __package__:
    from . import build_anr, build_sparkle
else:
    import build_anr
    import build_sparkle
import mfxsdk  # noqa: E402
from model_notices import write_notices  # noqa: E402
import package_release  # noqa: E402

APP_NAME = "OmniScale"
BUNDLE_ID = "org.fsr4mac.installer"
MIN_MACOS = "26.0"
REGISTERED_LIBRARIES = {
    "libMFXSwitchRuntime.dylib": "MFXSwitchLauncher/lib",
    "libMFXSwitchProvider.dylib": "MFXSwitchProvider",
}
SOURCES = sorted((HERE / "Sources").glob("*.swift"))


def run(cmd, **kw):
    print("+", " ".join(str(c) for c in cmd))
    subprocess.check_call([str(c) for c in cmd], **kw)


def build_crossover(resources: Path, scratch: Path):
    tools = resources / "CrossOver"
    tools.mkdir()
    icon = scratch / "AppIcon"
    run(["xcrun", "clang++", "-std=c++17", "-fobjc-arc", HERE / "AppIcon.mm",
         "-framework", "AppKit", "-o", icon])
    iconset = scratch / "AppIcon.iconset"
    iconset.mkdir()
    run([icon, iconset, resources])
    write_icon(iconset, resources / "AppIcon.icns")
    probe = tools / "dlopen_test"
    run(["xcrun", "clang", "-arch", "x86_64", ROOT / "tools/crossover/dlopen_test.c", "-o", probe])
    run(["codesign", "--force", "--sign", "-", "--timestamp=none", probe])


def write_icon(iconset: Path, output: Path):
    # PNG-backed ICNS chunks also work on headless builders where iconutil
    # rejects the iconset despite every expected PNG being present.
    def chunk(tag, data):
        return struct.pack(">4sI", tag, len(data) + 8) + data

    images = []
    for size, normal, retina in [(16, b"icp4", b"ic11"), (32, b"icp5", b"ic12"),
                                 (128, b"ic07", b"ic13"), (256, b"ic08", b"ic14"),
                                 (512, b"ic09", b"ic10")]:
        for suffix, code in [("", normal), ("@2x", retina)]:
            images.append(chunk(code, (iconset / f"icon_{size}x{size}{suffix}.png").read_bytes()))
    output.write_bytes(chunk(b"icns", b"".join(images)))


def info_plist(version: str, name: str = APP_NAME) -> str:
    release = version.lstrip("v")
    short = release.partition("-beta.")[0]
    return f"""<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>{name}</string>
  <key>CFBundleDisplayName</key><string>{name}</string>
  <key>CFBundleExecutable</key><string>{APP_NAME}</string>
  <key>CFBundleIdentifier</key><string>{BUNDLE_ID if name == APP_NAME else BUNDLE_ID + '.local'}</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>UTImportedTypeDeclarations</key><array><dict>
    <key>UTTypeIdentifier</key><string>org.mfxswitch.upscaler-plugin</string>
    <key>UTTypeDescription</key><string>MFXSwitch Upscaler Plugin</string>
    <key>UTTypeConformsTo</key><array><string>com.apple.bundle</string></array>
    <key>UTTypeTagSpecification</key><dict>
      <key>public.filename-extension</key><array><string>mfxplugin</string></array>
    </dict>
  </dict><dict>
    <key>UTTypeIdentifier</key><string>org.mfxswitch.frame-generator-plugin</string>
    <key>UTTypeDescription</key><string>MFXSwitch Frame Generator Plugin</string>
    <key>UTTypeConformsTo</key><array><string>com.apple.bundle</string></array>
    <key>UTTypeTagSpecification</key><dict>
      <key>public.filename-extension</key><array><string>mfxframegen</string></array>
    </dict>
  </dict></array>
  <key>FSR4Runtime</key><dict>
    <key>SchemaVersion</key><integer>2</integer>
    <key>iOS</key><dict>
      <key>Framework</key><string>Contents/Resources/MFXSwitch/iOS/MFXSwitchRuntime.framework</string>
      <key>MinimumOSVersion</key><string>26.0</string>
      <key>Architecture</key><string>arm64</string>
      <key>Resources</key><string>Contents/Resources/MFXSwitch/iOS/MFXSwitchRuntime.framework/MFXSwitch.bundle</string>
    </dict>
    <key>Profiles</key><array><string>exact-fast</string><string>int8-lite</string></array>
  </dict>
  <key>CFBundleShortVersionString</key><string>{short}</string>
  <key>CFBundleVersion</key><string>{short}</string>
  <key>FSR4ReleaseVersion</key><string>{release}</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleLocalizations</key><array><string>en</string><string>ru</string></array>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>LSMinimumSystemVersion</key><string>{MIN_MACOS}</string>
  <key>LSArchitecturePriority</key><array><string>arm64</string></array>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>See MFXSwitch/Notices in the app resources for licenses and credits.</string>
</dict></plist>
"""


def macro_plugin_args() -> list:
    """Xcode's Swift 6.4 driver may omit the platform macro plugins (@State)."""
    xcode = Path(subprocess.check_output(["xcode-select", "-p"], text=True).strip())
    plugins = xcode / "Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins"
    return ["-plugin-path", str(plugins)] if plugins.is_dir() else []


# Assigned by the MFXSwitch registry specification. A prefix alone does not establish an assignment.
FSR_FULL = "mfx.amd.fsr.4.1.1"
FSR_LITE = "mfx.amd.fsr.4.1.2"
WELL_KNOWN_UPSCALERS = frozenset({FSR_FULL, FSR_LITE})


def validate_upscaler_models(models):
    for model in models:
        identifier = model["id"]
        if identifier.startswith("mfx.") and identifier not in WELL_KNOWN_UPSCALERS:
            raise ValueError(f"Unassigned well-known upscaler ID: {identifier}")
        if "derivedFrom" in model:
            base = model["derivedFrom"]
            if not isinstance(base, str) or base not in WELL_KNOWN_UPSCALERS or base == identifier:
                raise ValueError(f"Invalid derivedFrom for {identifier}: {base!r}")


def git_value(*args):
    result = subprocess.run(["git", *args], cwd=ROOT, text=True, capture_output=True)
    return result.stdout.strip() if result.returncode == 0 else None


def github_repository(url):
    match = re.fullmatch(
        r"(?:(?:https?|ssh|git)://(?:[^/]+@)?github[.]com(?::[0-9]+)?/|git@github[.]com:)"
        r"([^/]+/[^/]+?)(?:[.]git)?/?", url or "", re.IGNORECASE)
    return match.group(1) if match else None


def repository_id(repo):
    if not re.fullmatch(r"[A-Za-z0-9-]+/[A-Za-z0-9_.-]+", repo):
        raise ValueError("Expected a GitHub repository in OWNER/REPO format.")
    return "io.github." + repo.lower().replace("/", ".")


def local_release_repository():
    # Git falls back to the fetch URL when no separate push URL is configured.
    urls = git_value("remote", "get-url", "--push", "--all", "origin")
    if not urls or len(urls.splitlines()) != 1:
        return None
    target = github_repository(urls)
    upstream = github_repository(git_value("remote", "get-url", "upstream"))
    if upstream:
        return target if target and target.lower() != upstream.lower() else None
    if git_value("config", "--get", "remote.origin.pushurl"):
        return target
    return None


def local_provider_id():
    # Read only the literal ID. Never source the file or export unrelated values.
    try:
        lines = (ROOT / ".env.local").read_text(encoding="utf-8").splitlines()
    except FileNotFoundError:
        return None
    value = None
    for line in lines:
        key, sep, raw = line.strip().removeprefix("export ").partition("=")
        if key.strip() != "MFXSWITCH_PROVIDER_ID":
            continue
        if not sep or value is not None:
            raise ValueError("Use one MFXSWITCH_PROVIDER_ID=... assignment in .env.local.")
        value = raw.strip()
        if len(value) >= 2 and value[0] in ("'", '"') and value[-1] == value[0]:
            value = value[1:-1]
    return value


def provider_help(expected="io.github.owner.repo"):
    return ("Check git remote -v. Point origin at the fork and upstream at the original repository. "
            "If origin is the only remote and points to the original, run "
            "'git remote rename origin upstream' then "
            "'git remote add origin https://github.com/OWNER/REPO.git'. "
            f"Alternatively, set MFXSWITCH_PROVIDER_ID={expected} in .env.local at the checkout root.")


def provider_id(*, release: bool):
    base = os.environ.get("MFXSWITCH_PROVIDER_ID")
    if base is None and "GITHUB_REPOSITORY" not in os.environ:
        base = local_provider_id()
        if base is None and not release:
            # Keep an existing developer installation across repository renames.
            base = git_value("config", "--local", "--get", "omniscale.localProviderBase")
    # GH_REPO is an explicit publication target, including when cross-publishing in CI.
    destination = os.environ.get("GH_REPO") if release else None
    if destination is not None:
        expected = repository_id(destination)
        if base is not None and base != expected:
            raise ValueError(f"MFXSWITCH_PROVIDER_ID conflicts with GH_REPO={destination}. "
                             f"Remove the conflicting override from the environment or .env.local. {provider_help(expected)}")
        base = expected
    if base is None:
        repo = os.environ.get("GITHUB_REPOSITORY")
        if repo is None and release:
            repo = local_release_repository()
        if repo is None and not release:
            repo = github_repository(git_value("remote", "get-url", "origin"))
        if repo is not None:
            base = repository_id(repo)
        elif release:
            raise ValueError("Cannot confirm the MFXSwitch release destination. " + provider_help())
        else:
            # Stable per checkout, including source trees without a GitHub remote.
            base = "local." + str(uuid.uuid5(uuid.NAMESPACE_URL, ROOT.resolve().as_uri()))
    identifier = base if release else base + ".local"
    if len(identifier) > 255 or not re.fullmatch(r"[A-Za-z0-9_-]+(?:[.][A-Za-z0-9_-]+)+", base):
        raise ValueError("Invalid MFXSwitch provider ID. Set MFXSWITCH_PROVIDER_ID to a reverse-domain ID.")
    return identifier


def mfxswitch_manifest(version: str, *, release: bool = False):
    # macOS discovers installed plugins at load time. Only iOS has a fixed model list.
    models = [
        {"id": FSR_LITE, "name": "FSR 4 Lite"},
        {"id": FSR_FULL, "name": "FSR 4 Full"},
        {"id": "fsr.4.1.2.rg", "name": "FSR 4 Lite RG", "derivedFrom": FSR_LITE},
        {"id": "fsr.4.1.1.rg", "name": "FSR 4 Full RG", "derivedFrom": FSR_FULL},
    ]
    validate_upscaler_models(models)
    return {
        "schemaVersion": 2,
        "id": provider_id(release=release),
        "name": APP_NAME if release else f"{APP_NAME} Local",
        "version": version.lstrip("v"),
        "kind": "manager",
        "overrides": ["temporal-upscaling", "frame-generation"],
        "upscalerModels": [],
        "ios": {
            "minimumOSVersion": "26.0",
            "runtimeABI": 4,
            "overrides": ["temporal-upscaling"],
            "upscalerModels": [model.copy() for model in models],
        },
    }


def package_mfxswitch(resources: Path, runtime: Path, manifest: dict, *, release: bool):
    frameworks = resources.parent / "Frameworks"
    frameworks.mkdir(exist_ok=True)
    run(["make", "mfxswitch-runtime", "mfxswitch-launcher", "mfxswitch-provider",
         f"OMNISCALE_LOCAL={int(not release)}"], cwd=ROOT)
    provider = resources / "MFXSwitch"
    provider.mkdir()
    # Use the same modeless static archive and versioned layout as the Runtime SDK.
    archive = mfxsdk.static_framework(provider / "macOS", ios=False, provider_header=True)
    mfxsdk.copy(ROOT / "build/MFXSwitchRuntime/lib/libMFXSwitchRuntime.a", archive)
    (runtime / "iOS").rename(provider / "iOS")
    (provider / "lib").mkdir()
    for name, source in REGISTERED_LIBRARIES.items():
        if not release and source == "MFXSwitchProvider":
            source += "Local"
        shutil.copy2(ROOT / "build" / source / name, frameworks / name)
        (provider / "lib" / name).symlink_to(Path("../../../Frameworks") / name)
    write_notices(provider / "Notices", include_lite=True)
    # Keep the original initializer files available to the manager independently
    # of the generated GPU graph layout and the iOS package.
    weights = resources / "SharedWeights"
    weights.mkdir()
    catalog = json.loads((provider / "Notices/fsr4_weights.json").read_text())
    for model, source in ((FSR_FULL, ROOT / "third_party/fsr411"), (FSR_LITE, ROOT / "build/fsr412_model")):
        for weight in catalog[model].values():
            name = weight["name"]
            if not name or Path(name).name != name:
                raise ValueError(f"Expected a local FSR resource name for {model}")
            shutil.copyfile(source / name, weights / name)
    (provider / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")


def package_anr(resources: Path):
    build_anr.package(resources.parent)
    # Code only. The manager adds the model from the user's own ANR download.
    run(["make", "anr-plugin"], cwd=ROOT)
    shutil.copytree(ROOT / "build/ANRPlugin", resources / "ANRPlugin")
    shutil.copyfile(ROOT / "tools/anr/README.md", resources / "ANR-README.txt")


def build_benchmark(output: Path):
    run(["xcrun", "clang++", "-std=c++17", "-O2", "-fobjc-arc", "-arch", "arm64",
         f"-mmacosx-version-min={MIN_MACOS}", "-framework", "Foundation", "-framework", "Metal",
         "-framework", "MetalFX", "-framework", "Security", ROOT / "src/provider/PluginCatalog.mm",
         ROOT / "src/provider/FSR4Plugins.mm", HERE / "Benchmark.mm", "-o", output])


def build_helpers(contents: Path):
    helper = contents / "Helpers" / "FSR4Steam"
    helper.parent.mkdir()
    build_benchmark(helper.parent / "UpscalerBenchmark")
    run(["xcrun", "clang++", "-std=c++17", "-O2", "-fobjc-arc", "-arch", "arm64",
         f"-mmacosx-version-min={MIN_MACOS}", "-framework", "Foundation", "-framework", "Metal",
         "-framework", "Security", ROOT / "src/provider/PluginCatalog.mm", HERE / "UpscalerTool.mm", "-larchive",
         "-o", helper.parent / "UpscalerTool"])
    run(["xcrun", "clang", "-O2", "-fobjc-arc", "-arch", "arm64", f"-mmacosx-version-min={MIN_MACOS}",
         "-framework", "Foundation", "-framework", "Metal", "-framework", "MetalFX",
         HERE / "TemporalProbe.m", "-o", helper.parent / "TemporalProbe"])
    run(["xcrun", "swiftc", "-O", "-swift-version", "6", "-target", f"arm64-apple-macos{MIN_MACOS}",
         HERE / "Sources/NativeLaunch.swift", HERE / "Sources/GameSigning.swift", HERE / "Steam/main.swift", "-o", helper])


def build_sdk_resources(runtime: Path):
    from itertools import product
    # The native MetalFX bridge defaults to linear colour. Cover every
    # depth, motion resolution, jitter and auto-exposure combination.
    variants = [f"{d},{m},{j},0,{e}" for d, m, j, e in product(range(2), repeat=4)]
    run([sys.executable, ROOT / "tools/native/build_runtime.py", runtime,
         "--profiles", "exact-fast", "int8-lite",
         "--presets", "normal", "ultraperformance", "--variants", *variants])


RELEASE_MODELS = {FSR_FULL: FSR_FULL, FSR_LITE: FSR_LITE, "fsr.4.1.1.rg": FSR_FULL,
                  "fsr.4.1.2.rg": FSR_LITE}


def validate_release_models(rows):
    if len(rows) != len(RELEASE_MODELS) or {r["modelID"] for r in rows} != RELEASE_MODELS.keys():
        raise ValueError("Expected only FSR 4 Full, Lite and their Reduced Grid variants")


def bundle_plugins(contents: Path, directory: Path, *, release: bool):
    """Seal the selected builds into the app, independently of the machine's plugin store."""
    helper = contents / "Helpers/UpscalerTool"
    destination = contents / "Resources/MFXSwitch/Upscalers"
    bundles = sorted(directory.glob("*.mfxplugin"))
    if not 1 <= len(bundles) <= 128:
        raise ValueError(f"Expected 1 to 128 .mfxplugin bundles in {directory}")
    destination.mkdir()
    rows = []
    for source in bundles:
        if source.is_symlink():
            raise ValueError(f"Expected a plugin bundle at {source}")
        info = json.loads(subprocess.check_output([helper, "inspect", source.resolve()]))
        if release and (not info.get("feedURL", "").startswith("https://") or not info.get("publicKey")):
            raise ValueError(f"Expected a Sparkle-enabled FSR 4 release plugin at {source}")
        if release and info["experimental"]:
            raise ValueError(f"Unexpected experimental flag in {source}")
        row = {key: info[key] for key in ("id", "modelID", "sha256")}
        if any(row[key] == prior[key] for prior in rows for key in row):
            raise ValueError(f"Duplicate plugin, model or binary in {source}")
        target = destination / (row["sha256"] + ".mfxplugin")
        shutil.copytree(source, target, symlinks=True)
        run(["codesign", "--verify", "--strict", "--all-architectures", target])
        rows.append(row)
    if release:
        validate_release_models(rows)
    (destination / "active.json").write_text(json.dumps({"version": 1, "plugins": rows}, indent=2) + "\n")


RELEASE_GENERATORS = {"io.github.mfxswitch.fsr3-mfxframegen"}


def check_generators(bundles, *, release: bool):
    """Check bundled frame generators. The manager validates them again before installing."""
    found = set()
    for source in bundles:
        run(["codesign", "--verify", "--strict", "--all-architectures", source])
        manifest = json.loads((source / "Contents/Resources/manifest.json").read_text())
        info = plistlib.loads((source / "Contents/Info.plist").read_bytes())
        identifier = manifest["id"]
        if manifest["type"] != "frame-generator" or info["CFBundleIdentifier"] != identifier or identifier in found:
            raise ValueError(f"Unexpected or duplicate frame generator ID in {source}")
        if release and (not info.get("SUFeedURL", "").startswith("https://") or not info.get("SUPublicEDKey") or
                        info.get("SUVerifyUpdateBeforeExtraction") is not True or
                        info.get("SUAllowsKeyRotationBeforeExtraction") is not False or
                        info.get("SUAllowsPackageUpdates") is not False):
            raise ValueError(f"Expected a Sparkle-enabled frame generator at {source}")
        found.add(identifier)
    if release and found != RELEASE_GENERATORS:
        raise ValueError(f"Expected the frame generators {sorted(RELEASE_GENERATORS)}, found {sorted(found)}")


def bundle_generators(contents: Path, directory: Path, *, release: bool):
    bundles = sorted(directory.glob("*.mfxframegen"))
    check_generators(bundles, release=release)
    destination = contents / "Resources/FrameGenerators"
    destination.mkdir()
    for source in bundles:
        shutil.copytree(source, destination / source.name, symlinks=True)


def app_plist(version, manifest, release):
    info = plistlib.loads(info_plist(version, manifest["name"]).encode())
    if release and "-beta." not in version and manifest["id"] == repository_id(build_sparkle.APP_REPO):
        info.update(build_sparkle.app_settings())
    return info


def build_app(version: str, rev: str, out: Path, *, release: bool = False, plugins: Path | None = None,
              generators: Path | None = None) -> Path:
    if rev != "HEAD" and subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip() != rev:
        raise ValueError("Check out the requested revision before building the manager")
    manifest = mfxswitch_manifest(version, release=release)
    print("MFXSwitch provider:", manifest["id"])
    app = out / (manifest["name"] + ".app")
    if app.exists():
        shutil.rmtree(app)
    macos = app / "Contents" / "MacOS"
    resources = app / "Contents" / "Resources"
    macos.mkdir(parents=True)
    resources.mkdir(parents=True)
    info = app_plist(version, manifest, release)
    build_sparkle.embed(app / "Contents", tools=out / "SparkleTools" if "SUFeedURL" in info else None)
    run(["xcrun", "swiftc", "-O", "-F", app / "Contents/Frameworks",
         "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks", "-parse-as-library", "-swift-version", "6",
         *([] if release else ["-D", "OMNISCALE_LOCAL"]), *macro_plugin_args(), "-target", f"arm64-apple-macos{MIN_MACOS}", *SOURCES, "-o", macos / APP_NAME])
    (app / "Contents" / "Info.plist").write_bytes(plistlib.dumps(info))
    for lproj in sorted(HERE.glob("Resources/*.lproj")):
        shutil.copytree(lproj, resources / lproj.name)
    for name in ("GitHubMark.svg", "Octicons-LICENSE.txt", "public_suffix_list.dat"):
        shutil.copyfile(HERE / "Resources" / name, resources / name)
    build_helpers(app / "Contents")
    with tempfile.TemporaryDirectory() as scratch:
        build_crossover(resources, Path(scratch))
        # Only the iOS framework and the standalone bundled SDK use these graphs.
        runtime = (out if release else Path(scratch)) / "SDKRuntime"
        build_sdk_resources(runtime)
        run([sys.executable, ROOT / "tools/native/build_ios.py", runtime / "iOS",
             "--runtime", runtime, "--include-lite"])
        package_mfxswitch(resources, runtime, manifest, release=release)
    if release and plugins is None:
        raise ValueError("Release plugins are required")
    if plugins is not None:
        bundle_plugins(app / "Contents", plugins, release=release)
    if release and generators is None:
        raise ValueError("Release frame generators are required")
    if generators is not None:
        bundle_generators(app / "Contents", generators, release=release)
    package_anr(resources)
    # Ad-hoc signature: required to run on Apple Silicon. Not notarized.
    run(["codesign", "--force", "--sign", "-", "--timestamp=none", app])
    run(["codesign", "--verify", "--strict", app])
    return app


def build_registry_tool(app: Path, scripts: Path):
    if app.name not in ("OmniScale.app", "OmniScale Local.app"):
        raise ValueError("Unexpected registry installation destination")
    provider = app / "Contents/Resources/MFXSwitch"
    identifier = json.loads((provider / "manifest.json").read_text())["id"]
    if len(identifier) > 255 or not re.fullmatch(r"[A-Za-z0-9_-]+(?:[.][A-Za-z0-9_-]+)+", identifier):
        raise ValueError("Invalid registry provider ID")
    config = scripts.parent / "InstalledProvider.swift"
    config.write_text(f'''import Foundation
let installedID = "{identifier}"
let installedRuntime = URL(fileURLWithPath: "/Applications/{app.name}/Contents/Resources/MFXSwitch")
let installedTool = MFXSwitch.registryTool(for: "{app.stem}")
''')
    run(["xcrun", "swiftc", "-O", "-swift-version", "6", "-target", f"arm64-apple-macos{MIN_MACOS}",
         HERE / "Sources/MFXSwitch.swift", HERE / "Sources/NativeLaunch.swift", HERE / "Sources/UpdateOwnership.swift", config,
         HERE / "Registry/main.swift", "-o", scripts / "registry-tool"])


def build_pkg(app: Path, version: str, out: Path) -> Path:
    suffix = "" if app.stem == APP_NAME else "-Local"
    package = out / f"OmniScale-Installer-{version}{suffix}.pkg"
    identifier = "org.fsr4mac.installer.pkg" + (".local" if suffix else "")
    with tempfile.TemporaryDirectory() as tmp:
        stage = Path(tmp)
        payload = stage / "payload"
        scripts = stage / "scripts"
        payload.mkdir()
        scripts.mkdir()
        shutil.copy2(HERE / "preinstall", scripts / "preinstall")
        shutil.copy2(HERE / "postinstall", scripts / "postinstall")
        build_registry_tool(app, scripts)
        run(["ditto", app, payload / app.name])
        # pkgbuild maps payload ownership to root. Generated model files can
        # arrive as 0600, so set read/traverse access on the staged copy only.
        run(["chmod", "-R", "-P", "a+rX,go-w", payload / app.name])
        run(["codesign", "--verify", "--deep", "--strict", payload / app.name])
        # Both editions have the same app bundle ID. Pin the destination by
        # name so Installer never relocates Local onto the release app.
        components = stage / "components.plist"
        components.write_bytes(plistlib.dumps([{
            "RootRelativeBundlePath": app.name,
            "BundleIsRelocatable": False,
            "BundleIsVersionChecked": False,
            "BundleHasStrictIdentifier": True,
            "BundleOverwriteAction": "upgrade",
        }]))
        run(["pkgbuild", "--root", payload, "--install-location", "/Applications",
             "--identifier", identifier, "--version", version.lstrip("v"),
             "--component-plist", components, "--scripts", scripts, package])
    return package


def main():
    p = argparse.ArgumentParser()
    p.add_argument("version")
    p.add_argument("--rev", default="HEAD")
    p.add_argument("--out", default=str(ROOT / "dist" / "local"))
    p.add_argument("--plugins", type=Path, help="Directory of .mfxplugin bundles to include")
    p.add_argument("--generators", type=Path, help="Directory of .mfxframegen bundles to include")
    p.add_argument("--pkg", action="store_true", help="also build OmniScale-Installer-<version>-Local.pkg")
    args = p.parse_args()
    out = Path(args.out).resolve()
    out.mkdir(parents=True, exist_ok=True)
    staged = ROOT / "build/ReleasePlugins"
    plugins = args.plugins or (staged if staged.is_dir() else None)
    staged = ROOT / "build/ReleaseFrameGenerators"
    generators = args.generators or (staged if staged.is_dir() else None)
    app = build_app(args.version, args.rev, out, plugins=plugins, generators=generators)
    print(app)
    if args.pkg:
        build_pkg(app, args.version, out)


if __name__ == "__main__":
    main()
