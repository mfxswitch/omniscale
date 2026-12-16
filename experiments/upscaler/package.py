# SPDX-License-Identifier: MIT
import json
import plistlib
from pathlib import Path
import shutil
import sys

from build_ios import package_resources

app, out = map(Path, sys.argv[1:])
catalog = json.loads(Path("third_party/mfxswitch/docs/mfxswitch_weights.json").read_text())
catalog = {model: {w["name"]: {"sha256": w["sha256"], "bytes": w["bytes"]} for w in files.values()}
           for model, files in catalog.items() if model.startswith("mfx.amd.fsr.")}
models = []
for name, version in [("Full", "4.1.1"), ("Lite", "4.1.2")]:
    binary = name + "RG"
    contents = out / f"Plugins/{binary}.mfxplugin/Contents"
    resources = contents / "Resources"
    package_resources(app / "Contents/Resources/NativeRuntime", resources, include_lite=name == "Lite")
    if name == "Lite":
        for folder in ("Graphs", "Models"):
            for full in (resources / folder).glob("fsr411_*"):
                shutil.rmtree(full)
        for full in (resources / "Models").glob("rg_heads_full_*"):
            full.unlink()
        for initializer in (resources / "Graphs").glob("*/initializer.bin"):
            initializer.unlink()
    for initializer in catalog["mfx.amd.fsr.4.1.1"]:
        (resources / "Models" / initializer).unlink()
    model = dict(id=f"fsr.{version}.rg", name=f"FSR 4 {name} RG", derivedFrom=f"mfx.amd.fsr.{version}")
    models.append(model)
    manifest = dict(model, abi=1, type="upscaler", weights=catalog[model["derivedFrom"]])
    (resources / "manifest.json").write_text(json.dumps(manifest, indent=2))
    (contents / "Info.plist").write_bytes(plistlib.dumps(dict(
        CFBundleIdentifier="org.fsr4mac.spike." + binary.lower(), CFBundlePackageType="BNDL",
        CFBundleExecutable=binary, CFBundleVersion="1")))
provider = dict(schemaVersion=2, id="org.fsr4mac.spike", name="Plugin Spike",
                version="1", overrides=["temporal-upscaling"], upscalerModels=models)
(out / "Provider/manifest.json").write_text(json.dumps(provider, indent=2))
