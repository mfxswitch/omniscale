"""Check the expanded package against an empty registry without modifying the Mac."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
provider = Path(sys.argv[1]).resolve() / "Contents/Resources/MFXSwitch"
fsr = {"mfx.amd.fsr.4.1.1", "mfx.amd.fsr.4.1.2", "fsr.4.1.1.rg", "fsr.4.1.2.rg"}
with tempfile.TemporaryDirectory() as directory:
    temp = Path(directory).resolve()
    registry = temp / "MFXSwitch"
    helper = temp / "UpscalerTool"
    subprocess.run(["xcrun", "clang++", "-std=c++17", "-fobjc-arc", "-arch", "arm64",
                    "-mmacosx-version-min=26.0", "-framework", "Foundation", "-framework", "Metal",
                    "-framework", "Security", f'-DFSR4_PLUGIN_TEST_ROOT="{temp}/plugins"',
                    f'-DFSR4_PLUGIN_TEST_REGISTRY="{registry}"', "src/provider/PluginCatalog.mm",
                    "tools/installer/UpscalerTool.mm", "-larchive", "-o", helper], cwd=ROOT, check=True)

    def issues():
        rows = json.loads(subprocess.check_output([helper, "list", provider]))
        return {row["modelID"]: row.get("issue") for row in rows}

    assert not issues()
    (temp / "plugins").mkdir()
    defaults = json.loads(subprocess.check_output([helper, "seed", provider]))
    assert {item["modelID"] for item in defaults} == fsr
    assert all(item["feedURL"].startswith("https://") and item["publicKey"] for item in defaults)
    assert all(Path(item["path"]).is_relative_to(temp / "plugins")
               for item in json.loads(subprocess.check_output([helper, "list", provider])))
    before = issues()
    assert before == dict.fromkeys(fsr, "weights"), before
    # Mirror the empty model directories created by the package's registry tool.
    for model in json.loads((provider / "Notices/fsr4_weights.json").read_bytes()):
        assert Path(model).name == model and model not in ("", ".", "..")
        (registry / "weights/sha256" / model).mkdir(parents=True)
    (temp / "main.swift").write_text("""
import Foundation
let support = URL(fileURLWithPath: CommandLine.arguments[1])
let provider = URL(fileURLWithPath: CommandLine.arguments[2])
let manager = MFXSwitch(support: support, runtime: provider, directory: support.appendingPathComponent("MFXSwitch"))
try manager.installSharedWeights()
""")
    sources = ROOT / "tools/installer/Sources"
    subprocess.run(["xcrun", "swiftc", "-swift-version", "6",
                    *(sources / f"{name}.swift" for name in ("NativeLaunch", "MFXSwitch", "HookActivity")),
                    temp / "main.swift", "-o", temp / "install"], check=True)
    subprocess.run([temp / "install", temp, provider], check=True)
    actual = issues()
    assert actual == dict.fromkeys(fsr), actual
    print("Fresh registry enabled all four FSR plugins")
