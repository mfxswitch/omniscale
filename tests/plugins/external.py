#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Opt-in App Sandbox test using the machine-wide plugin store and existing shared weights."""
import json
import plistlib
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

STORE = Path("/Library/Application Support/FSR4Mac/Plugins")


def verify(fixture, contents, packaged=None):
    helper = contents / "Helpers/UpscalerTool"
    # Create a unique provider ID without registering a provider, changing the
    # default, or touching any installed plugin. No test macros in these binaries.
    if STORE.is_symlink() or STORE.resolve() != STORE:
        raise RuntimeError("Expected a real plugin store")
    with tempfile.TemporaryDirectory(dir=STORE, prefix="org.fsr4mac.fixture.") as slot, \
            tempfile.TemporaryDirectory(dir=fixture) as scratch:
        app = Path(scratch) / "External.app"
        game = app / "Contents/MacOS/Game"
        resources = app / "Contents/Resources"
        provider = resources / "MFXSwitch"
        game.parent.mkdir(parents=True)
        (provider / "lib").mkdir(parents=True)
        shutil.copy2(fixture / "game", game)
        shutil.copy2(fixture / "PluginFixture.app/Contents/Info.plist", app / "Contents")
        shutil.copy2(contents / "Resources/MFXSwitch/anr_helpers.metal", provider)
        shutil.copy2(contents / "Frameworks/libMFXSwitchProvider.dylib", provider / "lib")
        manifest = json.loads((contents / "Resources/MFXSwitch/manifest.json").read_text())
        manifest["id"] = Path(slot).name
        (provider / "manifest.json").write_text(json.dumps(manifest))
        subprocess.run(["codesign", "-fs", "-", "--entitlements", fixture / "sandbox.plist", app], check=True)

        def invoke(*args):
            return subprocess.check_output([helper, *args])

        assert json.loads(invoke("list", provider)) == []
        source = packaged or fixture
        for name in ("Full", "FullRG", "Lite", "LiteRG"):
            bundle = source / f"{name}.mfxplugin"
            review = json.loads(invoke("inspect", bundle))
            assert "issue" not in review, review
            invoke("install", provider, bundle, review["sha256"])
        assert len(json.loads(invoke("list", provider))) == 4
        info = plistlib.loads((source / "Full.mfxplugin/Contents/Info.plist").read_bytes())
        mode = "production" if info["CFBundleIdentifier"] == "org.fsr4mac.test.full" else "packaged"
        result = subprocess.check_output([game, provider, mode])
        assert result == (fixture / "plugin.sha256").read_bytes()
    print("Sandboxed game loaded external plugins with machine-wide weights and matched fixture output")


if __name__ == "__main__":
    verify(Path(sys.argv[1]).resolve(), Path(sys.argv[2]).resolve() / "Contents",
           Path(sys.argv[3]).resolve() if len(sys.argv) == 4 else None)
