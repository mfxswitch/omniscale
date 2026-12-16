# SPDX-License-Identifier: MIT
"""Check the offline naming tool, reference provider and published catalog together."""
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / "tools"))
from weight_name import WORDS, weight_name

assert len(WORDS) == 2048
assert hashlib.sha256(("\n".join(WORDS) + "\n").encode()).hexdigest() == "2f5eed53a4727b4bf8880d8f3f199efc90e58503646d9ff8eff3a2ed3b24dbda"
vectors = {
    "0" * 64: "abandon-abandon-abandon",
    "0" * 8 + "8" + "0" * 55: "abandon-abandon-ability",
    "0" * 8 + "7" + "f" * 55: "abandon-abandon-abandon",
    "f" * 64: "zoo-zoo-zoo",
    hashlib.sha256(b"test").hexdigest(): "panel-custom-call",
}
docs = (root / "docs/MFXSWITCH_WEIGHTS.md").read_text()
for model, files in json.loads((root / "docs/mfxswitch_weights.json").read_text()).items():
    for name, file in files.items():
        digest = file["sha256"]
        assert name == weight_name(digest) and file["bytes"] > 0
        assert name in docs.split(model + "/", 1)[1].split("mfx.", 1)[0]
        vectors[digest] = name.rsplit("-", 1)[0]

with tempfile.TemporaryDirectory() as tmp:
    binary = Path(tmp) / "names"
    subprocess.run(["clang++", "-std=c++17", "-Wall", "-Wextra", "-Werror", "-fobjc-arc",
                    "-framework", "Foundation", "-I", root / "src/common", "-x", "objective-c++",
                    "-", "-o", binary], input="""
#include "mfxswitch_weights.h"
int main(int argc, char **argv) {
    for (int i = 1; i < argc; ++i) puts(mfxswitch_weights::weightName(argv[i]).c_str());
}
""", text=True, check=True)
    expected = [prefix + "-" + digest for digest, prefix in vectors.items()]
    assert [weight_name(d) for d in vectors] == expected
    assert subprocess.check_output([binary, *vectors, "bad", "F"*64], text=True).splitlines() == expected + ["", ""]
print("BIP39–SHA filenames, catalog and word list passed")
