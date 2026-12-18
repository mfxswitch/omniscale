#!/usr/bin/env python3
"""Verify and stage the four FSR 4 plugins for OmniScale."""
import argparse
from pathlib import Path
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]


def stage(fsr, out):
    if out.exists() and any(out.iterdir()):
        raise ValueError(f"Choose an empty staging directory: {out}")
    out.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=out.parent) as tmp:
        root = Path(tmp)
        dest = root / "plugins"
        dest.mkdir()
        sources = [fsr / f"{name}.mfxplugin" for name in ("Full", "FullRG", "Lite", "LiteRG")]
        for source in sources:
            subprocess.run(["codesign", "--verify", "--strict", "--all-architectures", source], check=True)
            shutil.copytree(source, dest / source.name, symlinks=True)
        dest.replace(out)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--fsr", type=Path, required=True)
    parser.add_argument("--out", type=Path, default=ROOT / "build/ReleasePlugins")
    args = parser.parse_args()
    stage(args.fsr.resolve(), args.out.resolve())
