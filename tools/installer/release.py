#!/usr/bin/env python3
"""Build and verify a local manager release from a clean Git checkout."""
import argparse
import hashlib
import json
import plistlib
from pathlib import Path
import re
import xml.etree.ElementTree as ET
import subprocess
import sys
import tempfile
import zipfile

import build_app as installer
import build_sparkle as sparkle

ROOT = installer.ROOT


def run(*args):
    print("+", *args, flush=True)
    subprocess.run(args, cwd=ROOT, check=True)


def revision():
    if subprocess.check_output(["git", "status", "--porcelain"], cwd=ROOT):
        raise SystemExit("Release builds require a clean checkout. Use build_app.py for development.")
    return subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip()


def check_weights(resources, catalog):
    expected = {model: catalog[model] for model in (installer.FSR_FULL, installer.FSR_LITE)}
    provider = resources / "MFXSwitch"
    if json.loads((provider / "Notices/fsr4_weights.json").read_text()) != expected:
        raise ValueError("Incorrect bundled weight catalog")
    directory = resources / "SharedWeights"
    files = {w["name"]: w for group in expected.values() for w in group.values()}
    if len(files) != 4 or {p.name for p in directory.iterdir()} != files.keys():
        raise ValueError("Expected exactly the four Full and Lite weight files")
    for name, weight in files.items():
        path = directory / name
        if (path.is_symlink() or path.stat().st_size != weight["bytes"] or
                hashlib.sha256(path.read_bytes()).hexdigest() != weight["sha256"]):
            raise ValueError(f"Invalid FSR weights: {name}")


def check_payload(app, crossover, version):
    resources = app / "Contents/Resources"
    frameworks = app / "Contents/Frameworks"
    provider = resources / "MFXSwitch"
    expected = installer.mfxswitch_manifest(version, release=True)
    if json.loads((provider / "manifest.json").read_text()) != expected:
        raise ValueError(f"Unexpected provider metadata in {provider}")
    if {p.name for p in (provider / "lib").iterdir()} != set(installer.REGISTERED_LIBRARIES):
        raise ValueError("Unexpected registered libraries")
    plugin_dir = provider / "Upscalers"
    rows = json.loads((plugin_dir / "active.json").read_text())["plugins"]
    installer.validate_release_models(rows)
    catalog = json.loads((ROOT / "src/fsr41x/fsr4_weights.json").read_text())
    check_weights(resources, catalog)
    run("codesign", "--verify", "--strict", app / "Contents/Helpers/UpscalerBenchmark")
    run("codesign", "--verify", "--strict", "--deep", frameworks / "Sparkle.framework")
    if not (resources / "Sparkle-LICENSE.txt").is_file():
        raise ValueError("Missing Sparkle license")
    if set(plugin_dir.iterdir()) != {plugin_dir / "active.json", *(plugin_dir / (r["sha256"] + ".mfxplugin") for r in rows)}:
        raise ValueError("Unexpected bundled plugin files")
    for row in rows:
        path = plugin_dir / (row["sha256"] + ".mfxplugin")
        info = json.loads(subprocess.check_output([app / "Contents/Helpers/UpscalerTool", "inspect", path]))
        if info["experimental"]:
            raise ValueError(f"Incorrect experimental flag at {path}")
        weight_id = installer.RELEASE_MODELS[row["modelID"]]
        expected_weights = {(weight_id, w["sha256"], w["bytes"], w["fingerprint"]) for w in catalog[weight_id].values()}
        if {(w["modelID"], w["sha256"], w["bytes"], w.get("fingerprint")) for w in info["weights"]} != expected_weights:
            raise ValueError(f"Plugin weight requirements do not match FSR 4 initializer metadata at {path}")
        if any(info[key] != value for key, value in row.items()):
            raise ValueError(f"Incorrect bundled plugin at {path}")
    installer.check_generators(sorted((resources / "FrameGenerators").iterdir()), release=True)
    for obsolete in (frameworks / "libMFXSwitch.dylib", resources / "NativeRuntime",
                     provider / "include/mfxswitch.h", provider / "iOS/include/mfxswitch.h",
                     provider / "iOS/lib/libMFXSwitch.a", resources / "MFXSwitchANR"):
        if obsolete.exists() or obsolete.is_symlink():
            raise ValueError(f"Unexpected v1 payload at {obsolete}")
    for name in installer.REGISTERED_LIBRARIES:
        lib = frameworks / name
        if lib.is_symlink() or (provider / "lib" / name).resolve(strict=True) != lib.resolve(strict=True):
            raise ValueError(f"Unexpected library target for {name}")
        archs = subprocess.check_output(["lipo", "-archs", lib], text=True).split()
        if not {"arm64", "x86_64"}.issubset(archs):
            raise ValueError(f"Missing Mac architecture in {lib} ({archs})")
        run("codesign", "--verify", "--strict", "--all-architectures", lib)
    if (resources / "CrossOver/fsr4-bottle").exists():
        raise ValueError("Standalone installer included in the app")
    if (resources / "CrossOver/FSR4 Panel.app").exists():
        raise ValueError("Unexpected legacy panel")
    run("codesign", "--verify", "--strict", resources / "CrossOver/dlopen_test")
    with zipfile.ZipFile(crossover) as archive:
        files = installer.package_release.prebuilt_files(resources)
        prefix = f"{crossover.stem}/CrossOver/"
        expected = {prefix + name for name in files} | {prefix + "fsr4-bottle", f"{crossover.stem}/INSTALL.md"}
        if set(archive.namelist()) != expected:
            raise ValueError("Unexpected standalone CrossOver payload")
        if not (archive.getinfo(prefix + "fsr4-bottle").external_attr >> 16) & 0o111:
            raise ValueError("Standalone installer is not executable")
        for name, source in files.items():
            info = archive.getinfo(prefix + name)
            if archive.read(info) != source.read_bytes() or (info.external_attr >> 16 ^ source.stat().st_mode) & 0o111:
                raise ValueError(f"CrossOver file differs at {name}")


def check_pkg_layout(volume, expected):
    app = volume / f"{installer.APP_NAME}.app"
    if app.is_symlink() or not app.is_dir():
        raise ValueError("Expected an app bundle in the package")
    for path in app.rglob("*"):
        if path.is_symlink():
            continue
        required = 0o005 if path.is_dir() else 0o004
        if path.stat().st_mode & required != required:
            raise ValueError(f"Package resource inaccessible after root installation: {path}")
    contents = app / "Contents"
    provider = contents / "Resources/MFXSwitch"
    manifest = json.loads((provider / "manifest.json").read_text())
    actual = manifest.get("id")
    if actual != expected:
        raise ValueError(f"MFXSwitch has provider ID {actual!r}, expected {expected!r}. "
                         f"{installer.provider_help(expected)} Rebuild before publishing.")
    if manifest.get("schemaVersion") != 2 or "api" in manifest:
        raise ValueError("Expected MFXSwitch v2 manifest")
    for name in installer.REGISTERED_LIBRARIES:
        link = provider / "lib" / name
        binary = contents / "Frameworks" / name
        if (not link.is_symlink() or link.readlink() != Path("../../../Frameworks") / name or
                binary.is_symlink() or not binary.is_file() or not binary.stat().st_size):
            raise ValueError(f"Incorrect MFXSwitch link or binary for {name}")
    check_mac_framework(provider / "macOS/MFXSwitchRuntime.framework")
    return app


def check_mac_framework(framework):
    links = {"Versions/Current": "A"}
    links.update({name: f"Versions/Current/{name}"
                  for name in ("Headers", "Modules", "Resources", "MFXSwitchRuntime")})
    for name, target in links.items():
        link = framework / name
        if not link.is_symlink() or link.readlink() != Path(target):
            raise ValueError(f"Incorrect macOS framework link: {name}")
    for name in ("Headers/MFXSwitchRuntime.h", "Modules/module.modulemap",
                 "Resources/Info.plist", "MFXSwitchRuntime"):
        path = framework / "Versions/A" / name
        if not path.is_file() or not path.stat().st_size:
            raise ValueError(f"Missing macOS framework file: {name}")
    if (framework / "Resources/MFXSwitch.bundle").exists():
        raise ValueError("Expected a modeless macOS framework")


def check_pkg(pkg, expected, extract_to=None):
    with tempfile.TemporaryDirectory() as tmp:
        expanded = Path(tmp) / "expanded"
        run("pkgutil", "--expand-full", pkg, expanded)
        metadata = ET.parse(expanded / "PackageInfo").getroot()
        if (metadata.get("install-location") != "/Applications" or
                metadata.get("identifier") != "org.fsr4mac.installer.pkg" or
                metadata.find("scripts/preinstall") is None or
                metadata.find("scripts/postinstall") is None or
                not (expanded / "Scripts/registry-tool").is_file() or
                (expanded / "Scripts/postinstall").read_bytes() != (installer.HERE / "postinstall").read_bytes() or
                (expanded / "Scripts/preinstall").read_bytes() != (installer.HERE / "preinstall").read_bytes()):
            raise ValueError("Invalid installer location, identifier or registry setup script")
        app = check_pkg_layout(expanded / "Payload", expected)
        if extract_to is not None:
            run("ditto", app, extract_to)


def check_sdk_payloads(stage, resources):
    # The SDK shares the launcher and Full assets with the app but excludes Lite.
    for filename in ("MFXSwitchRuntime.zip", "MFXSwitchRuntimeBundled.zip"):
        with zipfile.ZipFile(stage / filename) as archive:
            for path in archive.namelist():
                if "fsr412" in path.lower() or "rg_heads_lite" in path.lower():
                    raise ValueError(f"Unexpected Lite resource in {filename}: {path}")
    with zipfile.ZipFile(stage / "MFXSwitchRuntime.zip") as archive:
        runtime = "libMFXSwitchRuntime.dylib"
        if archive.read(f"MFXSwitchRuntime/Launcher/lib/{runtime}") != (resources / "MFXSwitch/lib" / runtime).read_bytes():
            raise ValueError("SDK and registered launcher differ")
        mac = "MFXSwitchRuntime.xcframework/macos-arm64_x86_64/MFXSwitchRuntime.framework"
        framework = resources / "MFXSwitch/macOS/MFXSwitchRuntime.framework"
        if archive.read(f"MFXSwitchRuntime/{mac}/Versions/A/MFXSwitchRuntime") != (framework / "MFXSwitchRuntime").read_bytes():
            raise ValueError("SDK and registered macOS static runtime differ")
    with tempfile.TemporaryDirectory() as tmp, zipfile.ZipFile(stage / "MFXSwitchRuntimeBundled.zip") as archive:
        notices = Path(tmp) / "Notices"
        installer.write_notices(notices)
        models = resources / "MFXSwitch/iOS/MFXSwitchRuntime.framework/MFXSwitch.bundle"
        xc = "MFXSwitchRuntime.xcframework"
        ios = f"{xc}/ios-arm64/MFXSwitchRuntime.framework/MFXSwitch.bundle"
        mac = f"{xc}/macos-arm64_x86_64/MFXSwitchRuntime.framework/Versions/A/Resources/MFXSwitch.bundle"
        for root, folder in ((models, "Launcher/Resources"), (models, ios), (models, mac), (notices, "Notices")):
            prefix = f"MFXSwitchRuntimeBundled/{folder}/"
            files = {}
            for p in root.rglob("*"):
                relative = str(p.relative_to(root))
                if folder == "Launcher/Resources" and relative == "Info.plist":
                    continue
                if not p.is_file() or relative.startswith(("Graphs/fsr412_", "Models/fsr412_", "Models/rg_heads_lite_")):
                    continue
                files[prefix + relative] = p
            packaged = {n for n in archive.namelist() if n.startswith(prefix) and not n.endswith("/")}
            if not files or packaged != files.keys():
                raise ValueError(f"Unexpected SDK files in {folder}")
            for name, path in files.items():
                if archive.read(name) != path.read_bytes():
                    raise ValueError(f"Unexpected SDK content at {name}")


def build_sdks(stage, resources):
    run("make", "test-mfxswitch-runtime", "mfxswitch-launcher")
    run(sys.executable, ROOT / "tools/native/build_sdks.py", "--out", stage,
        "--runtime", stage / "SDKRuntime")
    check_sdk_payloads(stage, resources)
    run("bash", "tests/runtime/sdks.sh", "--bundled", stage, resources.parent.parent)


def update_name(version):
    """The app for Sparkle. The name keeps people on the installer package."""
    return f"appcast-payload-{version}.zip"


def appcast(version, size, signature):
    ns = "http://www.andymatuschak.org/xml-namespaces/sparkle"
    ET.register_namespace("sparkle", ns)
    rss = ET.Element("rss", version="2.0")
    channel = ET.SubElement(rss, "channel")
    ET.SubElement(channel, "title").text = installer.APP_NAME
    ET.SubElement(channel, f"{{{ns}}}bundleIdentifier").text = installer.BUNDLE_ID
    item = ET.SubElement(channel, "item")
    ET.SubElement(item, "title").text = f"OmniScale {version}"
    for key, value in (("version", version.removeprefix("v")), ("shortVersionString", version.removeprefix("v")),
                       ("minimumSystemVersion", installer.MIN_MACOS)):
        ET.SubElement(item, f"{{{ns}}}{key}").text = value
    enclosure = ET.SubElement(item, "enclosure", type="application/octet-stream", length=str(size),
                              url=f"{sparkle.RELEASES}/download/{version}/{update_name(version)}")
    enclosure.set(f"{{{ns}}}edSignature", signature)
    ET.indent(rss)
    return ET.tostring(rss, encoding="utf-8", xml_declaration=True)


def signing_output(*command):
    result = subprocess.run(command, text=True, stdout=subprocess.PIPE)
    if result.returncode:
        raise ValueError(f"Sparkle {command[0].name} failed. {result.stdout.strip()}")
    return result.stdout.strip()


def app_update(version, stage, app, provider):
    # Publish the very same bundle that passed package installation checks.
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    if info != installer.app_plist(version, {"name": installer.APP_NAME, "id": provider}, True):
        raise ValueError("The packaged app metadata differs from the release configuration")
    if "SUFeedURL" not in info:
        return []
    tools = stage / "SparkleTools"
    key = signing_output(tools / "generate_keys", "--account", sparkle.APP_ACCOUNT, "-p")
    if key != info["SUPublicEDKey"]:
        raise ValueError("The OmniScale Keychain signing key does not match SUPublicEDKey")
    archive = stage / update_name(version)
    feed = stage / "appcast.xml"
    # Extended attributes would become ._ files, which break the signature in unzip.
    run("ditto", "-c", "-k", "--keepParent", "--norsrc", app, archive)
    with zipfile.ZipFile(archive) as contents:
        if any(Path(name).name.startswith("._") for name in contents.namelist()):
            raise ValueError("Unexpected AppleDouble files in the update archive")
    with tempfile.TemporaryDirectory(dir=stage) as tmp:
        run("ditto", "-xk", archive, tmp)
        run("codesign", "--verify", "--deep", "--strict", Path(tmp) / app.name)
    sign = [tools / "sign_update", "--account", sparkle.APP_ACCOUNT]
    signature = signing_output(*sign, "-p", archive)
    run(*sign, "--verify", archive, signature)
    feed.write_bytes(appcast(version, archive.stat().st_size, signature))
    run(*sign, feed)
    run(*sign, "--verify", feed)
    return [archive, feed]


def combine_sdks(version, stage):
    """Put both tested SDKs in one download, each in its own folder."""
    root = f"Runtime-SDK-{version}"
    output = stage / f"{root}.zip"
    with zipfile.ZipFile(output, "w", zipfile.ZIP_DEFLATED) as combined:
        combined.write(ROOT / "sdk/Combined.md", f"{root}/README.md")
        for name in ("MFXSwitchRuntime", "MFXSwitchRuntimeBundled"):
            with zipfile.ZipFile(stage / f"{name}.zip") as archive:
                for entry in archive.infolist():
                    data = archive.read(entry)
                    # The mode bits also mark the framework's symbolic links.
                    copy = zipfile.ZipInfo(f"{root}/{entry.filename}", entry.date_time)
                    copy.create_system = entry.create_system
                    copy.external_attr = entry.external_attr
                    copy.compress_type = entry.compress_type
                    combined.writestr(copy, data)
    return output


def stage_artifacts(version, stage, pkg, updates=()):
    artifacts = [pkg, *updates, combine_sdks(version, stage)]
    sums = stage / "SHA256SUMS"
    sums.write_text("".join(f"{hashlib.sha256(p.read_bytes()).hexdigest()}  {p.name}\n"
                            for p in artifacts))
    return [*artifacts, sums]


def release(version, out, plugins, generators):
    if not any(plugins.glob("*.mfxplugin")):
        raise ValueError(f"Stage the release .mfxplugin bundles in {plugins} or pass --plugins")
    try:
        installer.check_generators(sorted(generators.glob("*.mfxframegen")), release=True)
    except ValueError as error:
        raise ValueError(f"{error}. Stage them in {generators} or pass --generators") from error
    expected = installer.provider_id(release=True)
    print("Release provider:", expected, flush=True)
    commit = revision()
    # Fail before compiling if the local Lite import is missing or stale.
    try:
        installer.package_release.model_payload()
    except FileNotFoundError as error:
        raise SystemExit("Import the Lite model and shaders first. See docs/DEVELOPMENT.md. "
                         f"Missing {error.filename}") from error
    run("xcrun", "--sdk", "iphoneos", "--show-sdk-path")
    run("make", "test-installer", "test-upscaler-plugins")
    out.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=out) as tmp:
        stage = Path(tmp)
        app = installer.build_app(version, commit, stage, release=True, plugins=plugins, generators=generators)
        pkg = installer.build_pkg(app, version, stage)
        extracted = stage / "extracted" / app.name
        check_pkg(pkg, expected, extracted)
        run("codesign", "--verify", "--deep", "--strict", extracted)
        run(sys.executable, ROOT / "tools/crossover/package_release.py", version,
            "--out", stage, "--prebuilt", extracted / "Contents/Resources")
        crossover = stage / f"fsr4-mac-{version}-crossover.zip"
        check_payload(extracted, crossover, version)
        run(sys.executable, "tests/installer/mfxswitch/fresh_plugins.py", extracted)
        run("bash", "tests/installer/mfxswitch/test.sh", extracted)
        run("bash", "tests/installer/mfxswitch/launch.sh", extracted)
        run("bash", "tests/provider/test.sh", extracted)
        build_sdks(stage, extracted / "Contents/Resources")
        if revision() != commit:
            raise SystemExit("Git revision changed during the build")
        updates = app_update(version, stage, extracted, expected)
        for path in stage_artifacts(version, stage, pkg, updates):
            path.replace(out / path.name)
    print(f"Verified {version} from {commit} in {out}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("version", help="Release version such as v5.0 or v5.0-beta.1")
    parser.add_argument("--out", type=Path, default=ROOT / "dist/release")
    parser.add_argument("--plugins", type=Path, default=ROOT / "build/ReleasePlugins")
    parser.add_argument("--generators", type=Path, default=ROOT / "build/ReleaseFrameGenerators")
    parser.add_argument("--check-repo", metavar="OWNER/REPO",
                        help="verify the existing package against the intended GitHub destination")
    args = parser.parse_args()
    if not re.fullmatch(r"v?\d+\.\d+(?:\.\d+)?(?:-beta\.[1-9]\d*)?", args.version):
        parser.error("Use a version such as v5.0, v5.0.1 or v5.0-beta.1")
    try:
        if args.check_repo:
            pkg = args.out / f"OmniScale-Installer-{args.version}.pkg"
            expected = installer.repository_id(args.check_repo)
            check_pkg(pkg, expected)
            print(f"{pkg}: verified {expected}")
        else:
            release(args.version, args.out.resolve(), args.plugins.resolve(), args.generators.resolve())
    except (ValueError, KeyError, zipfile.BadZipFile) as error:
        parser.error(str(error))
