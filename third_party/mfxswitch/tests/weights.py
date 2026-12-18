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
from weight_name import WORDS, fingerprint, weight_name

assert len(WORDS) == 2048
assert hashlib.sha256(("\n".join(WORDS) + "\n").encode()).hexdigest() == "2f5eed53a4727b4bf8880d8f3f199efc90e58503646d9ff8eff3a2ed3b24dbda"
vectors = {
    "0" * 64: "abandon-abandon-abandon",
    "0" * 8 + "8" + "0" * 55: "abandon-abandon-ability",
    "0" * 8 + "7" + "f" * 55: "abandon-abandon-abandon",
    "f" * 64: "zoo-zoo-zoo",
    hashlib.sha256(b"test").hexdigest(): "panel-custom-call",
}
assert fingerprint(b"test") == "49d6dac7d53cbed6"
assert fingerprint(bytes(range(64))) == fingerprint(bytes(range(90))) == "cd7e5e8b9f108f20"
for n in [1, 4, 64]:
    stream = bytes(range(256))
    h = int(fingerprint(stream[:n]), 16)
    factor = pow(1000003, n, 1 << 64)
    for i in range(n, len(stream)):
        h = (1000003 * h + stream[i] - stream[i-n] * factor) % (1 << 64)
        assert h == int(fingerprint(stream[i-n+1:i+1]), 16)
docs = (root / "docs/MFXSWITCH_WEIGHTS.md").read_text()
example = (root / "docs/MFXSWITCH_PLUGINS.md").read_text().split("```json", 1)[1].split("```", 1)[0]
entry, = json.loads(example)["weights"]
assert entry["sha256"] == hashlib.sha256(b"test").hexdigest()
assert entry["bytes"] == 4 and entry["fingerprint"] == fingerprint(b"test")
assert entry["modelID"] + "/" + weight_name(entry["sha256"], entry["fingerprint"]) in docs

with tempfile.TemporaryDirectory() as tmp:
    binary = Path(tmp) / "names"
    subprocess.run(["clang++", "-std=c++17", "-Wall", "-Wextra", "-Werror", "-fobjc-arc",
                    "-framework", "Foundation", "-I", root / "src/common", "-x", "objective-c++",
                    "-", "-o", binary], input="""
#include "mfxswitch_weights.h"
int main(int argc, char **argv) {
    if (argc == 3) {
        @autoreleasepool {
            NSData *data = mfxswitch_weights::resolve(nil, "model", 4, argv[2], @(argv[1]), "49d6dac7d53cbed6");
            return data ? 0 : 1;
        }
    }
    for (int i = 1; i < argc; ++i) puts(mfxswitch_weights::weightName(argv[i]).c_str());
}
""", text=True, check=True)
    expected = [prefix + "-" + digest for digest, prefix in vectors.items()]
    for digest, prefix in vectors.items():
        assert weight_name(digest, "0" * 16).split("-")[:3] == prefix.split("-")[:3]
    sample = Path(tmp) / "sample"
    sample.write_bytes(b"test")
    sha = hashlib.sha256(b"test").hexdigest()
    name = "panel-custom-call-49d6dac7d53cbed6-" + sha
    for args in [[sample], ["--sha256", sha, "--fingerprint", fingerprint(b"test")]]:
        assert subprocess.check_output([sys.executable, root / "tools/weight_name.py", *args], text=True).strip() == name
    folder = Path(tmp) / "weights/sha256/model"
    folder.mkdir(parents=True)
    for filename in [sha, "panel-custom-call-" + sha, name]:
        (folder / filename).write_bytes(b"test")
        subprocess.run([binary, tmp, sha], check=True)
    (folder / name).write_bytes(b"nope")
    assert subprocess.run([binary, tmp, sha]).returncode == 1
    assert subprocess.check_output([binary, *vectors, "bad", "F"*64], text=True).splitlines() == expected + ["", ""]
print("BIP39–SHA filenames, shared manifest example and word list passed")
