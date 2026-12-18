#!/usr/bin/env python3
"""Supply FSR 4 encoders to the pinned MFXSwitch runtime builder."""
import argparse
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "third_party/mfxswitch/tools"))
import mfxsdk


def build_runtime(out, ios=False, *, launcher=False, include_lite=False, test_registry=None):
    if include_lite and (not ios or launcher):
        raise ValueError("Lite is only supported in OmniScale's embedded iOS runtime")
    src = ROOT / "src"
    sources = [src / "bundled/FSR4.mm", src / "live/fsr4_live.mm", src / "fsr41x/fsr411_live.mm"]
    flags = [f"-I{src / folder}" for folder in ("", "common", "live", "fsr402", "fsr41x")]
    flags.extend(["-DMFXSWITCH_BUNDLED_FSR4=1", "-DFSR4_MFXSWITCH_PROVIDER=1"])
    if test_registry:
        flags.append(f'-DMFXSWITCH_TEST_REGISTRY="{test_registry}"')
    if include_lite:
        sources.append(src / "fsr41x/fsr412_live.mm")
        flags.append("-DMFXSWITCH_IOS_LITE=1")
    mfxsdk.build_runtime(out, ios, launcher=launcher,
                         model_sources=sources, extra_flags=flags,
                         check_symbols=[("_fsr411_encode_live_frame", True),
                                        ("_fsr412_encode_live_frame", include_lite)])


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    parser.add_argument("--runtime", type=Path, help="Prepared NativeRuntime to export alongside the library")
    parser.add_argument("--launcher", action="store_true", help="Build a launcher dylib instead of a static runtime")
    parser.add_argument("--test-registry", type=Path, help=argparse.SUPPRESS)
    args = parser.parse_args()
    build_runtime(args.output.resolve(), launcher=args.launcher, test_registry=args.test_registry)
    if args.runtime:
        from build_ios import package_bundle, package_resources
        if args.launcher:
            package_resources(args.runtime, args.output / "Resources")
        else:
            package_bundle(args.runtime, args.output / "MFXSwitchRuntime.framework/Resources")
