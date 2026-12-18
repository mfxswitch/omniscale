#!/usr/bin/env python3
"""Stage FSR, Preset K and XeSS plugins and build Preset E from the source shipped with it."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[2]


def stage(fsr, preset, netal, x4r, version, build, out):
    if not re.fullmatch(r"\d+\.\d+\.\d+", version) or build < 1:
        raise ValueError("Expected a plugin version and positive build number")
    if out.exists() and any(out.iterdir()):
        raise ValueError(f"Choose an empty staging directory: {out}")
    out.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=out.parent) as tmp:
        root = Path(tmp)
        dest = root / "plugins"
        dest.mkdir()
        sources = [fsr / f"{name}.mfxplugin" for name in ("Full", "FullRG", "Lite", "LiteRG")]
        sources += [netal / "build/PresetK.mfxplugin", x4r / "build/metal/plugins/X4R.mfxplugin"]
        for source in sources:
            subprocess.run(["codesign", "--verify", "--strict", "--all-architectures", source], check=True)
            shutil.copytree(source, dest / source.name, symlinks=True)
        for project, prefix, files in ((netal, "PresetK", ("LICENSE", "THIRD_PARTY_NOTICES.md")),
                                       (x4r, "X4R", ("LICENSE", "THIRD_PARTY.md"))):
            for file in files:
                shutil.copyfile(project / file, dest / f"{prefix}-{file}")
        # Include the macOS implementation, SDK headers and build scripts only.
        files = [preset / "LICENSE", preset / "NOTICE"]
        for directory in (preset / "macos", preset / "macos/sdk"):
            files += sorted(p for p in directory.iterdir() if p.suffix in
                            {".h", ".mm", ".metal", ".sh", ".py", ".md"} and p.is_file())
        files += [preset / "macos/manifest.json", preset / "macos/sparkle-public-key.txt"]
        archive = dest / "PresetE-source.zip"
        with zipfile.ZipFile(archive, "w", zipfile.ZIP_DEFLATED) as z:
            for path in files:
                if path.is_symlink():
                    raise ValueError(f"Unexpected source symlink: {path}")
                z.write(path, path.relative_to(preset))
            z.writestr("BUILD.txt", f"macOS port of d4r for MFXSwitch. Build on macOS with Xcode and Metal.\n"
                       f"python3 macos/release.py {version} {build}\n")
        with zipfile.ZipFile(archive) as z:
            z.extractall(root)
        subprocess.run([sys.executable, root / "macos/release.py", version, str(build)], cwd=root, check=True)
        bundle = root / f"dist/local/v{version}-{build}/PresetE.mfxplugin"
        shutil.copytree(bundle, dest / bundle.name)
        hashes = {str(p.relative_to(dest)): hashlib.sha256(p.read_bytes()).hexdigest()
                  for p in [archive, dest / bundle.name / "Contents/MacOS/PresetE"]}
        (dest / "PresetE.json").write_text(json.dumps(hashes, indent=2) + "\n")
        dest.replace(out)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--fsr", type=Path, required=True)
    parser.add_argument("--preset", type=Path, required=True)
    parser.add_argument("--netal", type=Path, required=True)
    parser.add_argument("--x4r", type=Path, required=True)
    parser.add_argument("--version", required=True)
    parser.add_argument("--build", type=int, required=True)
    parser.add_argument("--out", type=Path, default=ROOT / "build/ReleasePlugins")
    args = parser.parse_args()
    stage(args.fsr.resolve(), args.preset.resolve(), args.netal.resolve(), args.x4r.resolve(),
          args.version, args.build, args.out.resolve())
