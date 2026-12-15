# SPDX-License-Identifier: MIT
"""Model attribution shared by the manager and the bundled SDK."""
import json
from pathlib import Path
import shutil

ROOT = Path(__file__).resolve().parents[2]


def write_notices(dest):
    dest.mkdir(parents=True)
    for name in ("LICENSE", "LICENSE.AMD.md", "NOTICE.upstream.md"):
        shutil.copyfile(ROOT / "third_party/fsr411" / name, dest / name)
    shutil.copyfile(ROOT / "docs/mfxswitch_weights.json", dest / "mfxswitch_weights.json")
    source = json.loads((ROOT / "tools/fsr412/shader_catalog.json").read_text())["source_sha256"]
    (dest / "Models.txt").write_text(
        "FSR 4 Full and Full RG use AMD FSR 4.1.1 INT8. See LICENSE, LICENSE.AMD.md "
        "and NOTICE.upstream.md for the 4.1.1 sources.\n\n"
        "FSR 4 Lite and Lite RG use AMD FSR 4.1.2 INT8 Lite. The Lite shaders "
        "were translated from the Vulkan provider with SPIRV-Cross.\n"
        f"Source amdvkffx64.dll SHA-256 {source}\n"
        "The Windows DLL is not included. The 4.1.1 notices do not establish "
        "redistribution rights for Lite.\n\n"
        "Both reduced-grid variants use the corresponding model's parameters. "
        "See mfxswitch_weights.json for the common and Ultra Performance initializer hashes.\n"
    )
