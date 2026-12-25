"""Exercise the Swift importer in isolation. No ANR data is checked in."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
RUNTIME = Path(os.getenv("ANR_RUNTIME", ROOT / "out/anr_runtime_v20"))


@unittest.skipUnless(sys.platform == "darwin", "macOS launcher")
class LauncherImport(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        scratch = tempfile.TemporaryDirectory()
        cls.addClassCleanup(scratch.cleanup)
        cls.root = Path(scratch.name)
        cls.binary = cls.root / "import"
        main = cls.root / "main.swift"
        main.write_text("""
import Foundation
do {
    let urls = CommandLine.arguments.dropFirst().map { URL(fileURLWithPath: $0) }
    if urls.count == 3 {
        try ANRRuntime.install(from: urls[0], into: urls[1], converter: urls[2])
    } else {
        try ANRRuntime.install(from: urls[0], into: urls[1])
    }
} catch { print(error); exit(1) }
""")
        subprocess.run(["xcrun", "swiftc", "-swift-version", "6", "-module-cache-path",
                        cls.root / "cache", ROOT / "tools/installer/Sources/ANRRuntime.swift",
                        main, "-o", cls.binary], check=True)

    def run_import(self, source, destination, expected, *extra):
        result = subprocess.run([self.binary, source, destination, *extra], env={"PATH": ""},
                                capture_output=True, text=True)
        self.assertEqual(result.returncode, expected, result.stdout + result.stderr)

    @unittest.skipUnless(os.getenv("ANR_ADDON") and os.getenv("ANR_CONVERTER"),
                         "requires V.B20 add-on, bundled helper and Metal device")
    def test_direct_import(self):
        destination = self.root / "converted"
        converter = Path(os.environ["ANR_CONVERTER"]).resolve()
        self.run_import(os.environ["ANR_ADDON"], destination, 0, converter)
        current = (destination / "current").resolve(strict=True)
        manifest = json.loads((current / "manifest.json").read_text())
        self.assertEqual(manifest["metallib"], "kernels.msl.json")
        self.assertEqual(set(manifest["encodings"]), {"pq10", "srgb8", "scrgb16"})
        self.assertTrue(manifest["requires_no_matrix"])
        shaders = json.loads((current / manifest["metallib"]).read_text())
        for entry in ("k2", "k7"):
            source = shaders[entry]["source"]
            self.assertIn("projected_tap", source)
            self.assertIn("!overflow", source)
            self.assertIn("atomic_exchange_explicit", source)  # mixed motion fallback
        # A mismatched stride silently reads neighboring pixels. Check the
        # compact writers and every consumer, including sparse repair.
        for entry in ("k19", "k20"):
            self.assertIn("float2(stored)", shaders[entry]["source"])
        inputs = shaders["k20"]["source"]
        self.assertIn("size - 1u", inputs)
        self.assertLess(inputs.index("depth[i] ="), inputs.index("const float3 _431 = rgb[_377]"))
        self.assertIn("if (_406 >= size.x || _410 >= size.y) continue;", inputs)
        self.assertIn("as_type<uint>(half2(flow))", shaders["k7"]["source"])
        self.assertIn("as_type<half2>(fine.x)", shaders["k26"]["source"])
        self.assertIn("m_17->_m0[_231] = precise::exp", shaders["k26"]["source"])
        self.assertNotIn("m_18->_m0", shaders["k26"]["source"])
        self.assertIn("return {motion, depth, weight}", shaders["k2"]["source"])
        for entry in ("k2", "k9", "k10", "k11"):
            self.assertIn("inline float log_depth", shaders[entry]["source"])
        for entry in ("k13", "k14"):
            self.assertIn("mix(shifts[column], shifts[column + 1u], g.x)", shaders[entry]["source"])
        self.assertIn("warpedGain", shaders["k18"]["source"])
        self.assertIn("half4(storedFlow, storedFlow)", shaders["k26"]["source"])
        self.assertEqual(shaders["k2"]["source"].count("const device half2*"), 4)
        self.assertIn("half2(firstConfidence, secondConfidence)", shaders["k2"]["source"])
        for entry in ("k9", "k10", "k11"):
            self.assertEqual(shaders[entry]["source"].count("const device half2*"), 4)
        for entry in ("k12", "k13", "k14"):
            self.assertIn("uint3(lane, subgroup, 0u) : localId", shaders[entry]["source"])
            self.assertIn("threadgroup uchar holes[256]", shaders[entry]["source"])
            self.assertIn("threadgroup half2 trustTile", shaders[entry]["source"])
            self.assertIn("threadgroup float4 flowTile", shaders[entry]["source"])

        def binding(stage, slot):
            name = manifest["kernels"][stage["kernel"]]["bindings"][slot]["name"]
            return stage["buffers"][name]

        for encoding in manifest["encodings"].values():
            program = json.loads((current / encoding["program"]).read_text())
            for variant in program["variants"]:
                pair = variant["stages"]["pair"]
                entries = {manifest["kernels"][stage["kernel"]]["entry"]: stage for stage in pair}
                self.assertNotIn("k5", entries)
                self.assertNotIn("k22", entries)
                self.assertIn("fine", entries["k26"]["buffers"])
                self.assertIn("coarse", entries["k26"]["buffers"])
                self.assertIn("depthPeak", pair[1]["buffers"])
                if "k20" in entries:
                    samples = entries["k20"]["buffers"]["cutSamples"]
                    self.assertEqual(variant["buffers"][samples]["size"], 320 * 180 * 16)
                    self.assertEqual(variant["buffers"][samples]["kind"], "persistent")
                    history = manifest["kernels"][pair[1]["kernel"]]["bindings"][3]
                    self.assertFalse(history["r32uint"])
                    for name in ("tex.color0", "tex.color1"):
                        self.assertNotIn("storage_format", variant["textures"][name])
                for name, phase in variant["stages"].items():
                    if name == "pair":
                        continue
                    phase_entries = {manifest["kernels"][s["kernel"]]["entry"]: s for s in phase}
                    features = phase_entries["k18"]
                    tiles = next(v for off, _, v in features["uniforms"] if off == 12)
                    self.assertEqual(features["groups"], [tiles, 1, 1])
                    self.assertEqual(binding(entries["k26"], 7), binding(phase_entries["k2"], 2))
                    self.assertNotIn("k8", phase_entries)
                    self.assertTrue({"holes", "colors", "warps", "missing"} <= phase_entries["k2"]["buffers"].keys())
        invalid = self.root / "damaged.zip"
        invalid.write_bytes(b"invalid")
        self.run_import(invalid, destination, 1, converter)
        self.assertEqual((destination / "current").resolve(strict=True), current)

    def test_reject_unprepared(self):
        source = self.root / "raw"
        source.mkdir()
        destination = self.root / "absent"
        self.run_import(source, destination, 1)
        (source / "manifest.json").write_text('{"schema":"fsr4_anr_runtime_v2"}')
        self.run_import(source, destination, 1)
        self.assertFalse(destination.exists())

    @unittest.skipUnless((RUNTIME / "manifest.json").is_file(), "requires locally built ANR runtime")
    def test_import_and_replacement(self):
        source = self.root / "prepared"
        shutil.copytree(RUNTIME, source)
        dest = self.root / "managed"
        self.run_import(source, dest, 0)
        first = (dest / "current").resolve(strict=True)
        self.run_import(source, dest, 0)
        second = (dest / "current").resolve(strict=True)
        self.assertNotEqual(first, second)
        self.assertTrue(first.is_dir())
        asset = source / "kernels.metallib"
        data = asset.read_bytes()
        asset.write_bytes(bytes(len(data)))
        self.run_import(source, dest, 1)
        self.assertEqual((dest / "current").resolve(strict=True), second)
        self.assertEqual((second / asset.name).read_bytes(), data)
        asset.unlink()
        asset.symlink_to(second / asset.name)
        self.run_import(source, dest, 1)
        self.assertEqual((dest / "current").resolve(strict=True), second)
