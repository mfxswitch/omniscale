# SPDX-License-Identifier: MIT
import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

from tools.fsr412 import import_model

ROOT = Path(__file__).resolve().parents[1]


class WeightStoreTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        tmp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(tmp.cleanup)
        cls.reader = Path(tmp.name) / "reader"
        subprocess.run(["clang++", "-std=c++17", "-fobjc-arc", "-Wall", "-Wextra", "-Werror",
                        ROOT / "tests/core/mfxswitch_weights_test.mm", "-framework", "Foundation",
                        "-o", cls.reader], check=True)

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.model = "mfx.amd.fsr.4.1.1"
        self.store = self.root / "Library/Application Support/MFXSwitch/weights/sha256"
        self.user = self.store / self.model
        self.local = self.root / "initializer.bin"
        self.source = ROOT / "third_party/fsr411/initializers.bin"
        self.data = self.source.read_bytes()
        self.digest = hashlib.sha256(self.data).hexdigest()

    def resolve(self, expected, digest=None, model=None):
        result = subprocess.run([self.reader, self.local, str(len(self.data)),
                                 digest or self.digest, model or self.model], capture_output=True,
                                env=dict(os.environ, HOME=str(self.root), CFFIXED_USER_HOME=str(self.root)))
        self.assertEqual(result.returncode, 1 if expected is None else 0, result.stderr)
        self.assertEqual(result.stdout, expected or b"")

    def test_machine_registry_ignores_redirected_home(self):
        home = subprocess.check_output([self.reader, "--registry"], text=True,
                                       env=dict(os.environ, HOME=str(self.root), CFFIXED_USER_HOME=str(self.root)))
        self.assertEqual(home.strip(), "/Library/Application Support/MFXSwitch")

    def test_local_and_missing(self):
        self.resolve(None)
        self.local.write_bytes(self.data)
        self.resolve(self.data)
        self.resolve(None, self.digest.upper())
        self.resolve(None, "../" + self.digest)
        self.assertFalse(self.user.exists())

    def test_known_model_resources(self):
        def full_digest(name):
            data = (self.source.parent / name).read_bytes()
            self.assertEqual(len(data), 131072)
            return hashlib.sha256(data).hexdigest()

        expected = {
            "mfx.amd.fsr.4.1.1": (131072, full_digest("initializers.bin"),
                                 full_digest("initializers-ultraperformance.bin")),
            "mfx.amd.fsr.4.1.2": (import_model.LITE_INIT_SIZE, import_model.LITE_COMMON_SHA,
                                 import_model.LITE_UP_SHA),
        }
        catalog = json.loads((ROOT / "third_party/mfxswitch/docs/mfxswitch_weights.json").read_text())
        self.assertEqual(catalog.keys(), set(expected) | {"mfx.nvidia.dlss-sr.310.7.0.preset-e",
                                                         "mfx.nvidia.dlss-sr.310.8.0.preset-k"})
        rows = subprocess.check_output([self.reader], text=True).splitlines()
        self.assertEqual(len(rows), len(expected))
        for row in rows:
            model, size, common, ultra = row.split()
            self.assertEqual((int(size), common, ultra), expected.pop(model))
            stem = "initializers" if model == "mfx.amd.fsr.4.1.1" else "initializers-lite"
            self.assertEqual({w["name"]: {"bytes": w["bytes"], "sha256": w["sha256"]}
                              for w in catalog[model].values()}, {
                stem + ".bin": {"bytes": int(size), "sha256": common},
                stem + "-ultraperformance.bin": {"bytes": int(size), "sha256": ultra},
            })
        self.assertFalse(expected)

    def test_layout_matches_catalog(self):
        catalog = json.loads((ROOT / "third_party/mfxswitch/docs/mfxswitch_weights.json").read_text())
        layout = (ROOT / "third_party/mfxswitch/docs/MFXSWITCH_WEIGHTS.md").read_text()
        for model, entries in catalog.items():
            folder = layout.split(model + "/", 1)[1].split("mfx.", 1)[0].split("```", 1)[0]
            for filename, entry in entries.items():
                self.assertIn(f"{filename}  # {entry['name']}", folder)
                self.assertTrue(filename.endswith("-" + entry["sha256"]))

    def test_word_prefix_and_legacy_fallback(self):
        self.user.mkdir(parents=True)
        named = self.user / ("pipe-increase-episode-" + self.digest)
        named.write_bytes(self.data)
        self.resolve(self.data)
        legacy = self.user / self.digest
        legacy.write_bytes(self.data)
        named.write_bytes(bytes(len(self.data)))
        self.resolve(None)
        named.unlink()
        self.resolve(self.data)

    def test_user_store(self):
        self.user.mkdir(parents=True)
        (self.user / self.digest).write_bytes(self.data)
        self.resolve(self.data)

    def test_corrupt_shared_file_is_unavailable(self):
        self.local.write_bytes(b"short")
        self.user.mkdir(parents=True)
        target = self.user / self.digest
        wrong = bytes(len(self.data))
        target.write_bytes(wrong)
        self.resolve(None)
        self.assertEqual(target.read_bytes(), wrong)
        target.write_bytes(self.data)
        self.resolve(self.data)

    def test_only_requested_model_folder(self):
        self.user.mkdir(parents=True)
        (self.store / self.digest).write_bytes(self.data)
        (self.user / self.digest).write_bytes(self.data)
        self.resolve(None, model="mfx.amd.fsr.4.1.2")
        self.resolve(None, model=".")
        self.resolve(None, model="../sha256/" + self.model)
        self.resolve(self.data)

    def test_no_symlinked_model_folder(self):
        self.store.mkdir(parents=True)
        (self.root / self.digest).write_bytes(self.data)
        self.user.symlink_to(self.root, target_is_directory=True)
        self.resolve(None)

    def test_verified_weight_symlink(self):
        self.user.mkdir(parents=True)
        target = self.user / self.digest
        target.symlink_to(self.source)
        self.resolve(self.data)
        self.assertTrue(target.is_symlink())

    def test_link_target_must_be_regular_and_match_digest(self):
        self.user.mkdir(parents=True)
        target = self.user / self.digest
        source = self.root / "foreign"
        target.symlink_to(source)
        self.resolve(None)  # dangling
        source.write_bytes(bytes(len(self.data)))
        self.resolve(None)  # right length, wrong digest
        source.write_bytes(self.data[:-1])
        self.resolve(None)
        source.write_bytes(self.data)
        self.resolve(self.data)
        source.unlink()
        source.mkdir()
        self.resolve(None)
        source.rmdir()
        source.symlink_to(target)
        self.resolve(None)  # loop
        self.assertTrue(target.is_symlink())
