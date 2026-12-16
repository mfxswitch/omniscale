# SPDX-License-Identifier: MIT
"""Model attribution shared by the manager and the bundled SDK."""
import json
from pathlib import Path
import shutil

ROOT = Path(__file__).resolve().parents[2]


def write_notices(dest, *, include_lite=False):
    dest.mkdir(parents=True)
    for name in ("LICENSE", "LICENSE.AMD.md", "NOTICE.upstream.md"):
        shutil.copyfile(ROOT / "third_party/fsr411" / name, dest / name)
    catalog = json.loads((ROOT / "third_party/mfxswitch/docs/mfxswitch_weights.json").read_text())
    # The public catalog also describes weights that players import separately.
    models = ["mfx.amd.fsr.4.1.1"]
    if include_lite:
        models.append("mfx.amd.fsr.4.1.2")
    catalog = {model: catalog[model] for model in models}
    words = (ROOT / "third_party/mfxswitch/src/common/bip39_english.inc").read_text()
    (dest / "BIP39-LICENSE.txt").write_text(words[2:words.index("*/")].strip() + "\n")
    (dest / "mfxswitch_weights.json").write_text(json.dumps(catalog, indent=2) + "\n")
    text = (
        "FSR 4 Full and Full RG use AMD FSR 4.1.1 INT8. See LICENSE, LICENSE.AMD.md "
        "and NOTICE.upstream.md for the 4.1.1 sources.\n\n"
    )
    if include_lite:
        source = json.loads((ROOT / "tools/fsr412/shader_catalog.json").read_text())["source_sha256"]
        text += (
            "FSR 4 Lite and Lite RG use AMD FSR 4.1.2 INT8 Lite. The Lite shaders "
            "were translated from the Vulkan provider with SPIRV-Cross.\n"
            f"Source amdvkffx64.dll SHA-256 {source}\n"
            "The Windows DLL is not included. The 4.1.1 notices do not establish "
            "redistribution rights for Lite.\n\n"
        )
    text += (
        "Reduced-grid variants use their base model's parameters. "
        "See mfxswitch_weights.json for the common and Ultra Performance initializer hashes.\n"
    )
    (dest / "Models.txt").write_text(text)
