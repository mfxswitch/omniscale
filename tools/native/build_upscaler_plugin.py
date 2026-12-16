#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Build one local FSR 4.1.1 upscaler from a prepared FSR4Mac runtime."""
import argparse
import json
from pathlib import Path
import plistlib
import subprocess
import tempfile

from build_ios import package_resources

ROOT = Path(__file__).resolve().parents[2]


def build(runtime, output, *, reduced=True, fixture=False):
    binary_name = "FullRG" if reduced else "Full"
    plugin_id = "io.github.pikandchute." + binary_name.lower()
    model = "mfx.amd.fsr.4.1.1"
    model_id = "fsr.4.1.1.rg" if reduced else model
    if fixture:
        # Exercise a previously unknown model in a real game catalog.
        model_id = plugin_id = "org.fsr4mac.test.full"
    descriptor = dict(id=model_id, name="FSR 4 Full RG" if reduced else "FSR 4 Full")
    if model_id != model:
        descriptor["derivedFrom"] = model
    if output.suffix != ".mfxplugin" or output.exists():
        raise ValueError("Choose a new .mfxplugin output path")
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=output.parent) as scratch:
        plugin = Path(scratch) / output.name
        contents = plugin / "Contents"
        resources = contents / "Resources"
        package_resources(runtime, resources)
        catalog = json.loads((ROOT / "third_party/mfxswitch/docs/mfxswitch_weights.json").read_text())
        weights = []
        for name, resource in catalog[model].items():
            (resources / "Models" / name).unlink()
            weights.append(dict(modelID=model, name=name, **resource))
        manifest = dict(schemaVersion=1, abi=1, type="upscaler", minimumOSVersion="26.0",
                        minimumAppleGPUFamily=7, weights=weights,
                        model=descriptor)
        (resources / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
        (contents / "Info.plist").write_bytes(plistlib.dumps(dict(
            CFBundleIdentifier=plugin_id, CFBundlePackageType="BNDL",
            CFBundleExecutable=binary_name, CFBundleVersion="1")))
        binary = contents / "MacOS" / binary_name
        binary.parent.mkdir()
        subprocess.run([
            "xcrun", "clang++", "-std=c++17", "-O2", "-mmacosx-version-min=26.0", "-fobjc-arc",
            "-arch", "arm64", "-arch", "x86_64", "-bundle", "-fvisibility=hidden",
            "-fvisibility-inlines-hidden", "-Wl,-dead_strip", "-Wl,-exported_symbol,_mfxswitch_get_upscaler",
            "-Isrc", "-Isrc/common", "-Isrc/live", "-Isrc/fsr402", "-Isrc/fsr41x",
            "-DMFXSWITCH_BUNDLED_FSR4=1", "-DFSR4_MFXSWITCH_PROVIDER=1", "-DFSR4_UPSCALER_PLUGIN=1",
            f'-DFSR4_PLUGIN_ID="{plugin_id}"', f'-DFSR4_PLUGIN_MODEL="{model_id}"',
            f"-DFSR4_PLUGIN_PROFILE={4 if reduced else 2}",
            "src/plugins/FSR411Plugin.mm", "src/live/fsr4_live.mm", "src/fsr41x/fsr411_live.mm",
            "-framework", "MetalFX", "-framework", "Metal", "-framework", "Foundation",
            "-o", binary], check=True, cwd=ROOT)
        subprocess.run(["codesign", "--force", "--sign", "-", "--timestamp=none", plugin], check=True)
        subprocess.run(["codesign", "--verify", "--strict", "--all-architectures", plugin], check=True)
        plugin.rename(output)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("runtime", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--model", choices=["full-rg", "full"], default="full-rg")
    args = parser.parse_args()
    build(args.runtime.resolve(), args.output.absolute(), reduced=args.model == "full-rg")
