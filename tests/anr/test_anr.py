import hashlib
from contextlib import ExitStack
import importlib.util
import json
import math
from pathlib import Path
import struct
import sys
import tempfile
import unittest
import zipfile
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]


def module(name, path):
    spec = importlib.util.spec_from_file_location(name, ROOT / path)
    result = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(result)
    return result


nrx = module("anr_nrx_test", "tools/anr/anr_nrx.py")
prepare = module("anr_prepare_test", "tools/anr/prepare.py")
manifest = module("anr_manifest_test", "tools/anr/manifest.py")
with patch.object(sys, "path", [str(ROOT), *sys.path]):
    from tools.anr import verify_oracle


class AnrTest(unittest.TestCase):
    def test_cut_grid_inverts_every_supported_input_extent(self):
        # Each 2x2 input thread must find the same sample as anr_cut_luma,
        # including odd image boundaries and exact integer sample centers.
        def fp32(value):
            return struct.unpack("<f", struct.pack("<f", value))[0]

        for grid, maximum in ((320, 7680), (180, 4320)):
            for size in range(2 * grid, maximum + 1):
                scale = fp32(grid / size)
                for cell in range(grid):
                    pixel = ((2 * cell + 1) * size) // (2 * grid)
                    start = pixel & ~1
                    if int(fp32((start + 1) * scale)) != cell:
                        self.fail(f"Missing sample {cell} on {grid}-cell grid at size {size}")

    def test_native_image_specialization_rejects_other_grids_and_endpoint_phases(self):
        compatible = prepare.opt_fusion._compatible_images
        kernels = {k: {"entry": k} for k in ("k20", "k13")}
        grid = [[4 * n, 0, {"x": n}] for n in range(20, 26)]
        src = {"kernel": "k20", "uniforms": grid + [[128, 0, 0], [196, 0, 1]]}
        dst = {"kernel": "k13", "threads": [32, 8, 1], "uniforms": grid + [[112, 2, 0.5], [192, 0, 0]]}
        variant = {"stages": {"pair": [None, src], "phase:image": [dst]}}
        self.assertTrue(compatible(variant, kernels))
        with patch.dict(dst, {"threads": [16, 16, 1]}):
            self.assertFalse(compatible(variant, kernels))
        for stage, override in ((src, [128, 0, 2]), (src, [196, 0, 0]), (dst, [88, 0, {"x": 99}]),
                                (dst, [112, 2, 0]), (dst, [112, 2, 1]), (dst, [192, 0, 1])):
            with patch.dict(stage, {"uniforms": stage["uniforms"] + [override]}):
                self.assertFalse(compatible(variant, kernels))

    def test_pair_weights_require_matching_phase_inputs(self):
        compatible = prepare.opt_fusion._compatible_motion
        kernels = {}

        def stage(key, params, buffers):
            kernels[key] = {"entry": key, "bindings": [{"name": str(i)} for i in range(17)]}
            return {"kernel": key, "uniforms": [[4*i, 0, v] for i, v in params.items()],
                    "buffers": {str(i): v for i, v in buffers.items()}}

        inputs = stage("k26", {25: 10, 28: 0, 40: 1}, {11: 35, 15: 47, 16: 48})
        pair = [stage("k7", {10: 0}, {}), stage("k23", {}, {1: 67}), inputs]
        gather = stage("k2", {21: 10}, {1: 35, 2: 67, 12: 47, 14: 48})
        features = stage("k18", {1: 64, 3: {"x": 296}, 27: 16}, {})
        features.update(threads=[64, 1, 1], groups=[{"x": 300}, 1, 1])
        repair = stage("k10", {}, {12: 47, 14: 48})
        variant = {"stages": {"pair": pair, "phase": [gather, features, repair]}}
        self.assertTrue(compatible(variant, kernels))
        for reader, slots in ((gather, ("1", "2", "12", "14")), (repair, ("12", "14"))):
            for slot in slots:
                with patch.dict(reader["buffers"], {slot: 99}):
                    self.assertFalse(compatible(variant, kernels))
        with patch.dict(features, threads=[32, 1, 1]):
            self.assertFalse(compatible(variant, kernels))
        for key, value in ((1, 32), (27, 8)):
            with patch.dict(features, uniforms=features["uniforms"] + [[key * 4, 0, value]]):
                self.assertFalse(compatible(variant, kernels))
        with patch.dict(gather, uniforms=[[84, 0, 11]]):
            self.assertFalse(compatible(variant, kernels))

    def test_landing_fusion_requires_matching_motion_grids_and_buffers(self):
        bindings = [{"name": str(i)} for i in range(27)]
        kernels = {k: {"entry": k, "bindings": bindings} for k in ("k2", "k8")}
        def stage(key, fields, buffers):
            return {"kernel": key, "uniforms": [[4 * i, 0, v] for i, v in fields.items()],
                    "buffers": {str(i): v for i, v in buffers.items()}}

        gather = stage("k2", {0: 540, 1: 960, 8: 0.5, 10: 0, 11: 0, 15: 0, 16: 135, 17: 240, 22: 1},
                       {8: 36, 11: 33, 21: 25, 22: 26, 23: 27})
        landing = stage("k8", {18: 540, 19: 960, 20: 135, 21: 240, 24: 0.5, 28: 0, 29: 0, 44: 0},
                        {6: 36, 9: 33, 2: 25, 11: 26, 12: 27})
        stages = [None, None, gather, landing]
        compatible = prepare.opt_fusion._compatible_phase
        self.assertTrue(compatible(stages, kernels))
        with patch.dict(landing["buffers"], {"6": 40}):
            self.assertFalse(compatible(stages, kernels))
        for field in landing["uniforms"]:
            field[2] += 1
            self.assertFalse(compatible(stages, kernels))
            field[2] -= 1

    def test_unrecognized_fusion_layout_leaves_graph_untouched(self):
        fusion = prepare.opt_fusion
        sources = {entry: {"source": "unrecognized"} for entry in fusion._ENTRIES}
        programs = {"pq10": {"variants": []}}
        self.assertFalse(fusion.specialize({}, sources, programs))
        self.assertEqual(programs, {"pq10": {"variants": []}})
        self.assertTrue(all(unit == {"source": "unrecognized"} for unit in sources.values()))

    def test_final_trust_specialization_uses_fast_math(self):
        opt = prepare.opt_final_trust
        key = opt._PREFIX + "tex_pq10_low_r32"
        fields = "\n".join(f"    device Buffer* m_{i} [[id({i})]];" for i in range(12))
        body = "\n".join((
            ") {", "    threadgroup spvUnsafeArray<uint, 8> _7;", "    if (_184)", "    int _300;",
            "    threadgroup spvUnsafeArray<float4, 36> _9;",
            "        spvUnsafeArray<uint, 4> _164 = _245;",
            "        _10[_183] = mask;",
            *(f"        float4 v{i} = _9[{i}] * weight;" for i in range(8)),
            "        float2 _399;", "        float2 _672 = 0;", "        float _949;",
            "        float _951 = 0;", "        float _1038;", "        float2 _1043 = 0;",
            "_1205 = false;", opt._BARRIER, opt._BARRIER,
            "    float value = precise::max(precise::tanh(v), 1.0f);", "}",
        ))
        source = fields + "\nkernel void k(" + body
        with patch.dict(opt._KERNEL_HASHES, {key: hashlib.sha256(body.encode()).hexdigest()}):
            result = opt.optimize_final_trust_msl(key, source)
        self.assertIn("MotionTap taps[4]", result)
        self.assertIn("threadgroup spvUnsafeArray<half4, 36> _9;", result)
        self.assertIn("as_type<half4>(uint2(_245[2], _245[3]))", result)
        self.assertEqual(result.count("= float4(_9["), 8)
        self.assertIn("fast::max(2.0f * bound, 64.0f)", result)
        self.assertIn("fast::max(fast::tanh(v), 1.0f)", result)

    def test_pair_inputs_specialization_uses_fast_math(self):
        opt = prepare.opt_msl
        body = "\n".join((
            "float _470 = 0;", "float3 _540 = 0;", "float _547 = 0;", "float3 _625 = 0;",
            "        uint _890;", "        if (_204 < 4u)", "            float4 _959;",
            "            bool _1004;", "        uint _1039 = 0;", "        uint _1046 = 0;",
            "            uint _1223;", "            _1174 = 0;", "        float2 _1188 = 0;",
            "        break;", "    precise::tanh(value);", "}",
        ))
        reflection = {"entryPoints": [{"threadGroupSize": [16, 16, 1]}]}
        with patch.object(opt, "PAIR_INPUTS", hashlib.sha256(body.encode()).hexdigest()):
            result = opt.optimize("kernel void k() {" + body, reflection)
        self.assertIn("float means[21]", result)
        self.assertIn("fast::tanh(value)", result)

    def test_shader_compiler_flags_and_oracle_rewrites(self):
        source = """struct spvDescriptorSetBuffer0 {};
kernel void k(constant spvDescriptorSetBuffer0& spvDescriptorSet0 [[buffer(0)]]) {
    threadgroup spvUnsafeArray<float2, 2752> _3;
    threadgroup spvUnsafeArray<float, 2752> _5;
    atomic_store_explicit((threadgroup atomic_float*)&slot, 0.0f, memory_order_relaxed);
}
"""
        def run(command, **kwargs):
            if command[0] == "spirv-cross":
                Path(command[-1]).write_text(source)

        cases = (
            (False, "conv_mf.slang:conv_packed_m1", False),
            (False, "fg.slang:phase_gather_sil_pd", True),
            (True, "conv_mf.slang:conv_packed_m1", True),
        )
        for oracle, kernel_key, expect_strict in cases:
            with self.subTest(oracle=oracle, kernel_key=kernel_key), tempfile.TemporaryDirectory() as directory, ExitStack() as stack:
                root = Path(directory)
                stack.enter_context(patch.object(prepare.subprocess, "check_output", return_value="{}"))
                runner = stack.enter_context(patch.object(prepare.subprocess, "run", side_effect=run))
                passes = []
                for owner, name in ((prepare, "strip_optnone_msl"), (prepare.opt_final_trust, "optimize_final_trust_msl"),
                                    (prepare.opt_gather, "optimize_gather_msl"), (prepare.opt_msl, "optimize")):
                    passes.append(stack.enter_context(patch.object(owner, name, wraps=getattr(owner, name))))
                reflection = {"parameters": [], "entryPoints": [{"threadGroupSize": [1, 1, 1]}]}
                prepare.translate_spv_kernel(b"fixture", reflection, "k", root, kernel_key=kernel_key, unoptimized=oracle, compiler="metal")
                cross, metal = [call.args[0] for call in runner.call_args_list]
                self.assertEqual("--msl-no-readwrite-texture-fences" in cross, not oracle)
                self.assertEqual("-fno-fast-math" in metal, expect_strict)
                self.assertIn("-O2" if oracle else "-O3", metal)
                compiled = (root / "k.metal").read_text()
                self.assertIn("PushPullTailVec2 _3_acc", compiled)
                self.assertIn("(slot = 0.0f)", compiled)
                self.assertTrue(all(transform.called == (not oracle) for transform in passes))

    def test_oracle_flag_selects_v20_reference(self):
        with patch("sys.argv", ["prepare.py", "--addon", "addon.zip", "--output", "oracle", "--oracle"]), \
             patch.object(prepare, "prepare_v20", return_value={}) as prepare_v20, patch("builtins.print"):
            prepare.main()
        prepare_v20.assert_called_once_with(Path("addon.zip"), Path("oracle"), "packed", unoptimized=True)

    def test_prepare_v20_oracle_has_no_mpp_library(self):
        key = "conv_mf.slang:conv_packed_m1"
        variant = {
            "guards": [], "exprs": [], "buffers": {}, "inputs": {}, "output": "output", "swaps": [],
            "stages": {"pair": [{"op": "dispatch", "kernel": key, "label": "conv", "groups": [1, 1, 1],
                                 "threads": [64, 2, 1], "uniforms": {}, "buffers": {}}]},
        }
        program = {"version": 3, "checkpoint_id": prepare.V20_CHECKPOINTS["packed"], "family": "test", "path": "packed",
                   "phases": [], "sizes": {}, "variants": [variant]}
        prefix = "conv_mf/conv_mf.slang.conv_packed_m1"

        def read_pack(path, expected):
            if path.parent.name == "kernels":
                return {prefix + ".json": "{}", prefix + ".spv": b"fixture"}
            if path.parent.name == "kernels-portable":
                return {}
            return {"program.json": json.dumps(program), "weights.bin": b"weights"}

        def compile_shader(command, **kwargs):
            Path(command[-1]).write_bytes(b"compiled fixture")
            return prepare.subprocess.CompletedProcess(command, 0)

        for oracle, source_only in ((False, False), (True, False), (False, True)):
            with self.subTest(oracle=oracle, source_only=source_only), tempfile.TemporaryDirectory() as directory, ExitStack() as stack:
                root = Path(directory)
                stack.enter_context(patch.object(prepare.shutil, "which", return_value="spirv-cross"))
                stack.enter_context(patch.object(prepare, "resolve_v20_dlssg_root", return_value=root))
                stack.enter_context(patch.object(prepare, "read_pack", side_effect=read_pack))
                offline = stack.enter_context(patch.object(prepare, "metal_tools", return_value=("metal", "metallib")))
                (root / "k0.air").write_text("fixture")
                translation = stack.enter_context(patch.object(prepare, "translate_spv_kernel",
                                                               return_value=(root / "k0.air", {"entry": "k0"}, {})))
                run = stack.enter_context(patch.object(prepare.subprocess, "run", side_effect=compile_shader))
                output = root / "runtime"
                prepare.prepare_v20(root, output, unoptimized=oracle, source_only=source_only)
                result = json.loads((output / "manifest.json").read_text())
                self.assertEqual(result["oracle"], oracle)
                self.assertEqual(translation.call_args.kwargs["unoptimized"], oracle)
                self.assertEqual("metallib_mpp" in result, not oracle)
                if source_only:
                    offline.assert_not_called()
                    run.assert_not_called()
                    self.assertEqual(result["metallib_mpp"], "kernels_mpp.msl.json")
                    self.assertEqual(json.loads((output / "kernels.msl.json").read_text()),
                                     {"k0": {"source": "fixture", "strict": False}})
                    continue
                commands = [call.args[0] for call in run.call_args_list if call.args[0][0] == "metal"]
                if oracle:
                    self.assertFalse(commands)
                else:
                    self.assertEqual(commands[0][:3], ["metal", "-std=metal4.0", "-O3"])
                    self.assertNotIn("-fno-fast-math", commands[0])

    def test_oracle_metrics_ignore_alpha_and_gate_both_tails_and_psnr(self):
        with tempfile.TemporaryDirectory() as directory:
            reference = Path(directory) / "reference"
            candidate = Path(directory) / "candidate"
            reference.write_bytes(struct.pack("<II", 3 << 30, 0))
            candidate.write_bytes(struct.pack("<II", 0, 3 << 30))
            exact = verify_oracle.rgb10_metrics(reference, candidate, 2)
            self.assertEqual(exact["psnr_rgb10_db"], "infinity")
            self.assertTrue(verify_oracle.passes_gate(exact))
            candidate.write_bytes(struct.pack("<II", 1 | (2 << 10) | (4 << 20), 5))
            metrics = verify_oracle.rgb10_metrics(reference, candidate, 2)
            self.assertAlmostEqual(metrics["psnr_rgb10_db"], 10 * math.log10(1023**2 * 6 / 46))
            self.assertEqual(metrics["max_abs_q10"], 5)
            self.assertEqual(metrics["pct_gt_1q"], 50)
            self.assertAlmostEqual(metrics["pct_gt_4q"], 100 / 6)
            self.assertFalse(verify_oracle.passes_gate(metrics))
        self.assertTrue(verify_oracle.passes_gate({"psnr_rgb10_db": 82.0, "max_abs_q10": 8}))
        self.assertFalse(verify_oracle.passes_gate({"psnr_rgb10_db": 99.0, "max_abs_q10": 9}))

    def test_unstable_oracle_cannot_certify_identical_candidate(self):
        with tempfile.TemporaryDirectory() as directory, ExitStack() as stack:
            root = Path(directory)
            oracle = root / "oracle"
            candidate = root / "candidate"
            calls = []

            def replay(runtime, inputs, output, phase, width, height, mpp):
                calls.append((runtime, phase, mpp))
                output.mkdir()
                code = 40 if output.name == "repeat-0" else 0
                (output / "out.bin").write_bytes(struct.pack("<I", code))
                return {"device": "fixture", "mpp_active": mpp, "gpu_median_ms": 1.25}

            data = {"backend": "packed", "sizes": {"min": [1, 1], "max": [1, 1]}}
            stack.enter_context(patch.object(verify_oracle, "REPLAY", Path(__file__)))
            stack.enter_context(patch.object(verify_oracle, "load_manifest", return_value=data))
            stack.enter_context(patch.object(verify_oracle, "get_oracle", return_value=oracle))
            stack.enter_context(patch.object(verify_oracle, "generate_inputs"))
            stack.enter_context(patch.object(verify_oracle, "mpp_runtime", return_value=(candidate, None)))
            stack.enter_context(patch.object(verify_oracle, "replay", side_effect=replay))
            result = verify_oracle.verify(root / "addon.zip", candidate, width=1, height=1)
            self.assertFalse(result["passed"])
            self.assertFalse(result["oracle_repeatability"][0]["passed"])
            self.assertTrue(all(test["passed"] for test in result["tests"]))
            self.assertEqual(len(result["tests"]), 2 * len(verify_oracle.DEFAULT_PHASES))
            self.assertEqual(sum(mpp for _, _, mpp in calls), len(verify_oracle.DEFAULT_PHASES))

    def test_metal_tools_skip_stale_xcode_stub(self):
        from subprocess import CompletedProcess
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            for name in ("stub", "actual"):
                (root / name).mkdir()
                for tool in ("metal", "metallib"):
                    (root / name / tool).touch()

            def run(command, **kwargs):
                if command[0] == "/usr/bin/xcrun":
                    folder = "actual" if "--no-cache" in command else "stub"
                    return CompletedProcess(command, 0, str(root / folder / command[-1]), "")
                if command[0] == str(root / "stub/metal"):
                    return CompletedProcess(command, 1, "", "missing Metal Toolchain")
                return CompletedProcess(command, 0, "Apple metal version 32023", "")

            with patch.object(prepare.subprocess, "run", side_effect=run):
                self.assertEqual(prepare.metal_tools(), (str(root / "actual/metal"), str(root / "actual/metallib")))

    def test_fuse_mpp_rejects_unsupported_dispatches(self):
        values = {16: 32, 20: 16, 24: 1, 28: 1, 40: 4, 44: 1, 96: 16}
        fields = {str(offset): (offset, 0) for offset in values}
        stage = {
            "kernel": prepare.CONV_FUSE_KEY,
            "threads": [64, 4, 1],
            "groups": [3, 5, 2],
            "uniforms": {str(offset): value for offset, value in values.items()},
        }
        programs = {"pq10": {"variants": [{"stages": {"pair": [stage]}}]}}
        self.assertTrue(prepare.supports_fuse_mpp(programs, fields))
        for offset in values:
            with self.subTest(offset=offset), patch.dict(stage["uniforms"], {str(offset): {"x": 1}}):
                self.assertFalse(prepare.supports_fuse_mpp(programs, fields))
        with patch.dict(stage, threads=[64, 2, 1]):
            self.assertFalse(prepare.supports_fuse_mpp(programs, fields))
        with patch.dict(stage, groups=[3, 5, 3]):
            self.assertFalse(prepare.supports_fuse_mpp(programs, fields))

    def test_addon_reads_only_expected_packs(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            source = root / "addon.zip"
            with zipfile.ZipFile(source, "w") as archive:
                archive.writestr("Apex Neural Rendering FG/dlssg/kernels/pack.nrx", b"fixture")
                archive.writestr("../ignored.exe", b"discard")
                archive.writestr("Apex Neural Rendering FG/dlssg/script.py", b"discard")
            dlssg = prepare.resolve_v20_dlssg_root(source, root)
            self.assertEqual([p.relative_to(dlssg).as_posix() for p in dlssg.rglob("*") if p.is_file()],
                             ["kernels/pack.nrx"])

    def pack(self, members):
        try:
            from compression.zstd import compress
        except ImportError:
            try:
                from zstandard import compress
            except ImportError:
                self.skipTest("optional zstandard not installed")
        payload = b"".join(data for _, data in members)
        directory = struct.pack("<I", len(members))
        offset = 0
        for name, data in members:
            directory += struct.pack("<I", len(name)) + name + struct.pack("<QQ", offset, len(data))
            offset += len(data)
        compressed = compress(directory + payload)
        wrapper = b"NRX1" + struct.pack("<IQ", 2, 17) + compressed
        # XOR stream is symmetric; re-use only the independently reconstructed
        # public mask primitive, not the archive parser under test.
        _, masked = nrx.unmask(wrapper)
        return wrapper[:16] + masked

    def test_nrx_parse_and_export_never_overwrites(self):
        data = self.pack([(b"program.json", b'{"family":"fixture"}'), (b"weights.bin", b"weights")])
        kind, files = nrx.decode(data)
        self.assertEqual(kind, 2)
        self.assertEqual(files, {"program.json": b'{"family":"fixture"}', "weights.bin": b"weights"})
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            source = root / "pack.nrx"
            source.write_bytes(data)
            output = root / "output"
            report = nrx.inspect(source, output)
            self.assertFalse(report["runtime_executed"])
            self.assertEqual((output / "weights.bin").read_bytes(), b"weights")
            with self.assertRaises(FileExistsError):
                nrx.inspect(source, output)
            self.assertEqual(source.read_bytes(), data)

    def test_nrx_names_and_duplicate_rejected(self):
        for name in (b"../escape", b"/absolute", b"a\\b", b"a//b", b"nrx-inspection.json"):
            with self.subTest(name=name), self.assertRaisesRegex(ValueError, "unsafe"):
                nrx.decode(self.pack([(name, b"fixture")]))
        with self.assertRaisesRegex(ValueError, "duplicate"):
            nrx.decode(self.pack([(b"A", b"a"), (b"a", b"b")]))

    def test_nrx_truncated_invalid_magic_and_budget(self):
        for data in (b"", b"NRX1", b"not an asset"):
            with self.assertRaises(ValueError):
                nrx.decode(data)
        data = self.pack([(b"a", b"payload")])
        with patch.object(nrx, "MAX_BYTES", 16), self.assertRaisesRegex(ValueError, "large"):
            nrx.decode(data)

    def test_uniform_abi_typed_offsets_and_unused_names(self):
        reflection = {"parameters": [
            {"name": "w", "binding": {"kind": "uniform", "offset": 4, "size": 4}, "type": {"scalarType": "uint32"}},
            {"name": "scale", "binding": {"kind": "uniform", "offset": 12, "size": 4}, "type": {"scalarType": "float32"}},
        ]}
        data = prepare.uniform_bytes(reflection, {"w": 4, "scale": .5, "shared_unused": 13})
        self.assertEqual(struct.unpack_from("<I", data, 4)[0], 4)
        self.assertEqual(struct.unpack_from("<f", data, 12)[0], .5)
        for invalid in (-1, .1, 1 << 32, float("inf")):
            with self.subTest(value=invalid), self.assertRaises(ValueError):
                prepare.uniform_bytes(reflection, {"w": invalid})

    def test_preparation_refuses_unknown_release_before_gpu_execution(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "pack.nrx"
            path.write_bytes(b"fake runtime")
            with self.assertRaisesRegex(ValueError, "identity"):
                prepare.read_pack(path, "0" * 64)

    def test_missing_runtime_and_unsafe_asset_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            with self.assertRaisesRegex(ValueError, "prepared ANR"):
                manifest.validate_runtime(root)
            for name in ("../escape", "/absolute", "a//b", "a\\b"):
                with self.subTest(name=name), self.assertRaisesRegex(ValueError, "unsafe"):
                    manifest.regular(root, name)

    def test_packed_source_identities_are_separate_but_model_is_same(self):
        self.assertEqual(set(prepare.PACKED_PROGRAMS), set(prepare.PROGRAM_PACKS))
        for size in prepare.PROGRAM_PACKS:
            self.assertNotEqual(prepare.PACKED_PROGRAMS[size], prepare.PROGRAM_PACKS[size])

    def test_release_packages_leave_out_proprietary_anr_data(self):
        package = module("anr_package_test", "tools/crossover/package_release.py")
        with patch.object(sys, "path", sys.path.copy()):
            from tools.installer import build_app as manager
        with tempfile.TemporaryDirectory() as tmp:
            resources = Path(tmp) / "Resources"
            resources.mkdir()
            with patch.object(manager.build_anr, "package") as converter:
                manager.package_anr(resources)
                converter.assert_called_once_with(resources.parent)
            # The plugin template is our own code. The model arrives with the user's import.
            files = {str(p.relative_to(resources)) for p in resources.rglob("*") if p.is_file()}
            self.assertEqual(files, {"ANR-README.txt", "ANRPlugin/Contents/MacOS/Generator",
                                     "ANRPlugin/Contents/Resources/anr_helpers.metal",
                                     "ANRPlugin/Contents/Resources/manifest.json"})
            self.assertEqual(package.prebuilt_files(resources), {
                "dlopen_test": resources / "CrossOver/dlopen_test",
                "libMFXSwitchRuntimeOptIn.dylib": resources.parent / "Frameworks/libMFXSwitchRuntime.dylib",
            })


if __name__ == "__main__":
    unittest.main()
