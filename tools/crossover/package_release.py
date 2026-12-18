#!/usr/bin/env python3
"""Package the model-free CrossOver installer from a checkout or built manager."""
import argparse
import hashlib
import json
import subprocess
import shutil
import tempfile
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
RUNTIME = "libMFXSwitchRuntimeOptIn.dylib"


def optional_profile_metadata():
    # Reference paths only. Do not distribute the external initializer or
    # turn an ordinary Lite release into an implicit GPL-weight install.
    required = ["build/fsr412_lossy/initializers-lite-lossy.bin", "build/fsr412_lossy/import.json"]
    return {profile: {"required_inputs": list(required), "weights_included": False,
                      "fetch_command": "make lite-lossy-weights", "experimental": tiled}
            for profile, tiled in (("int8-lite-lossy", False), ("int8-lite-lossy-tiled", True))}


def model_payload(root=ROOT):
    """Portable build inputs only, pinned to the source catalog and receipts."""
    base=root/"build/fsr412_model"
    expected={"initializers-lite.bin":"4b9898da719dc2dca5dc45fd71dec5f80bdb9886a580fe3038af59efe637d55e",
              "initializers-lite-ultraperformance.bin":"4c57292d9963e82dec86134060eef0c2b66214cd1a31a9e9bc73739b5fe2d1d7"}
    files=[]
    for name,digest in expected.items():
        data=(base/name).read_bytes()
        if len(data)!=27392 or hashlib.sha256(data).hexdigest()!=digest:
            raise ValueError("FSR 4.1.2 initializer identity mismatch: "+name)
        files.append(("build/fsr412_model/"+name,data,0o644))
    catalog=(root/"tools/fsr412/shader_catalog.json").read_bytes()
    receipt_path=base/"lite-shaders/receipt.json"
    receipt=json.loads(receipt_path.read_bytes())
    if receipt["catalog_sha256"]!=hashlib.sha256(catalog).hexdigest():
        raise ValueError("Lite shader receipt does not match this source catalog")
    catalog_data=json.loads(catalog)
    if receipt["source_sha256"]!=catalog_data["source_sha256"] or {s["sha256"] for s in receipt["shaders"]}!={s["sha256"] for s in catalog_data["shaders"]}:
        raise ValueError("Lite shader receipt is incomplete or from another provider")
    for item in receipt["shaders"]:
        name=item["sha256"]+".metal"
        data=(base/"lite-shaders"/name).read_bytes()
        if hashlib.sha256(data).hexdigest()!=item["metal_sha256"]:
            raise ValueError("Lite shader identity mismatch: "+name)
        files.append(("build/fsr412_model/lite-shaders/"+name,data,0o644))
    files.append(("build/fsr412_model/lite-shaders/receipt.json",receipt_path.read_bytes(),0o644))
    # The local import receipt has machine-specific paths; archive metadata
    # contains only paths relative to the portable payload.
    portable={"schema":"fsr412_lite_release_v1","model":"FSR 4.1.2 INT8 Lite",
              "provider_sha256":receipt["source_sha256"],"initializers":expected,
              "shader_count":len(receipt["shaders"]),"provenance":"Static import; the Windows provider is not bundled or executed.",
              "optional_profiles":optional_profile_metadata()}
    files.append(("build/fsr412_model/import.json",(json.dumps(portable,indent=2)+"\n").encode(),0o644))
    return files


def build_bottle_cli(output):
    """Only the standalone ZIP needs a command-line entry point."""
    installer = ROOT / "tools/installer"
    shared = [installer / "Sources" / (name + ".swift")
              for name in ("Shell", "SystemCheck", "Bottles", "Payload", "BottleInstaller")]
    subprocess.run(["xcrun", "swiftc", "-O", "-swift-version", "6", "-parse-as-library",
                    "-target", "arm64-apple-macos26.0", *shared,
                    installer / "BottleTool/Install.swift", "-o", output], check=True)
    subprocess.run(["codesign", "--force", "--sign", "-", "--timestamp=none", output], check=True)
    subprocess.run(["codesign", "--verify", "--strict", output], check=True)


def prebuilt_files(resources):
    return {"dlopen_test": resources / "CrossOver/dlopen_test",
            RUNTIME: resources.parent / "Frameworks/libMFXSwitchRuntime.dylib"}


def build_tools(output, resources=None):
    output.mkdir(parents=True, exist_ok=True)
    build_bottle_cli(output / "fsr4-bottle")
    if resources:
        for name, source in prebuilt_files(resources).items():
            shutil.copy2(source, output / name)
    else:
        subprocess.run(["make", "mfxswitch-launcher"], cwd=ROOT, check=True)
        shutil.copy2(ROOT / "build/MFXSwitchLauncher/lib/libMFXSwitchRuntime.dylib", output / RUNTIME)
        probe = output / "dlopen_test"
        subprocess.run(["xcrun", "clang", "-arch", "x86_64", ROOT / "tools/crossover/dlopen_test.c",
                        "-o", probe], check=True)
        subprocess.run(["codesign", "-fs", "-", "--timestamp=none", probe], check=True)
    for name in (RUNTIME, "dlopen_test"):
        subprocess.run(["codesign", "--verify", "--strict", "--all-architectures", output / name], check=True)


def main():
    p = argparse.ArgumentParser()
    p.add_argument("version")
    p.add_argument("--out", default=str(ROOT / "dist" / "release"))
    p.add_argument("--prebuilt", type=Path, help="OmniScale.app/Contents/Resources")
    args = p.parse_args()
    name = f"fsr4-mac-{args.version}-crossover"
    out = Path(args.out) / f"{name}.zip"
    out.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as tmp:
        tools = Path(tmp) / "CrossOver"
        build_tools(tools, args.prebuilt)
        with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as dst:
            dst.write(ROOT / "tools/crossover/INSTALL.md", f"{name}/INSTALL.md")
            for file in sorted(tools.iterdir()):
                dst.write(file, f"{name}/CrossOver/{file.name}")
    print(f"{out}: {out.stat().st_size / 1e6:.1f} MB")


if __name__ == "__main__":
    main()
