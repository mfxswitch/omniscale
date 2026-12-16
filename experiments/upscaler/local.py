# SPDX-License-Identifier: MIT
"""Package the tested spike in a separate copy of FSR4Mac Local."""
import json
from pathlib import Path
import shutil
import subprocess
import sys

sys.path.insert(0, str(Path("tools/installer").resolve()))
from build_app import APP_NAME, MIN_MACOS, SOURCES, build_pkg, macro_plugin_args

source, spike = (Path(p).resolve() for p in sys.argv[1:])
app = spike / "FSR4Mac Local.app"
resources = app / "Contents/Resources"
provider = resources / "MFXSwitch"
shutil.copytree(source, app, symlinks=True)
subprocess.run(["xcrun", "swiftc", "-O", "-parse-as-library", "-swift-version", "6",
                *macro_plugin_args(), "-target", f"arm64-apple-macos{MIN_MACOS}", *SOURCES,
                "-o", app / "Contents/MacOS" / APP_NAME], check=True)
manifest = json.loads((provider / "manifest.json").read_text())
assert manifest["id"].endswith(".local") and source.name == app.name
test = json.loads((spike / "Provider/manifest.json").read_text())
for key in ("overrides", "upscalerModels"):
    manifest[key] = test[key]
(provider / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
binary = "libMFXSwitchProvider.dylib"
shutil.copy2(spike / "Provider/lib" / binary, app / "Contents/Frameworks" / binary)
external = not (spike / "Plugins").exists()
if not external:
    shutil.copytree(spike / "Plugins", resources / "Plugins")
else:
    assert not (resources / "Plugins").exists()
subprocess.run(["codesign", "-fs", "-", app], check=True)
subprocess.run(["codesign", "--verify", "--strict", "--deep", app], check=True)
home = spike / "home"
result = subprocess.run([spike / "game", provider, "plugin"], check=True,
                        env={"HOME": str(home), "CFFIXED_USER_HOME": str(home)}, stdout=subprocess.PIPE)
assert result.stdout == (spike / "reference.sha256").read_bytes()
out = Path("dist/plugin-spike").resolve()
out.mkdir(parents=True, exist_ok=True)
suffix = "-External-Metrics" if external else "-Switching"
build_pkg(app, "v" + manifest["version"] + suffix, out)
