# SPDX-License-Identifier: MIT
"""Embed the official Sparkle SwiftPM artifact, preserving its nested signatures."""
import hashlib
from pathlib import Path
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
VERSION = "2.11.0"
# https://github.com/sparkle-project/Sparkle/blob/2.11.0/Package.swift
SHA256 = "f5328479d1cc4474e22ee872b4bba05f1db736490aedf9edfa50cf07f98a6c15"
URL = f"https://github.com/sparkle-project/Sparkle/releases/download/{VERSION}/Sparkle-for-Swift-Package-Manager.zip"


APP_REPO = "mfxswitch/omniscale"
APP_ACCOUNT = "io.github.mfxswitch.omniscale.app"
APP_KEY = "/UsfH0U51tr/lvnoPpHAiPp6PjCCnj8NLowemB6ckYg="
RELEASES = f"https://github.com/{APP_REPO}/releases"
FEED = f"{RELEASES}/latest/download/appcast.xml"


def app_settings():
    return dict(SUFeedURL=FEED, SUPublicEDKey=APP_KEY, SUEnableAutomaticChecks=True,
                SUScheduledCheckInterval=86400, SUScheduledImpatientCheckInterval=7 * 86400,
                SUAutomaticallyUpdate=False, SUAllowsAutomaticUpdates=True,
                SUVerifyUpdateBeforeExtraction=True, SUAllowsPackageUpdates=False,
                SUAllowsKeyRotationBeforeExtraction=False, SURequireSignedFeed=True,
                SURequireFeedBundleIdentifier=True, SUSignedFeedFailureExpirationInterval=0)


def embed(contents: Path, *, tests=False, tools=None):
    archive = ROOT / f"build/Sparkle-{VERSION}.zip"
    archive.parent.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=archive.parent) as tmp:
        source = Path(tmp)
        download = source / "package.zip"
        if archive.is_file():
            shutil.copyfile(archive, download)
        else:
            subprocess.run(["curl", "--fail", "--show-error", "--silent", "--location",
                            "--proto", "=https", "--proto-redir", "=https", URL, "-o", download], check=True)
        if hashlib.sha256(download.read_bytes()).hexdigest() != SHA256:
            raise ValueError(f"Sparkle {VERSION} checksum mismatch: {archive}")
        subprocess.run(["ditto", "-xk", download, source], check=True)
        if not archive.exists():
            download.replace(archive)
        framework = Path("Sparkle.framework")
        destination = contents / "Frameworks" / framework
        destination.parent.mkdir(exist_ok=True)
        subprocess.run(["ditto", source / "Sparkle.xcframework/macos-arm64_x86_64" / framework, destination], check=True)
        subprocess.run(["codesign", "--verify", "--deep", "--strict", destination], check=True)
        shutil.copyfile(source / "LICENSE", contents / "Resources/Sparkle-LICENSE.txt")
        if tools:
            tools.mkdir(parents=True, exist_ok=True)
            for tool in ("sign_update", "generate_keys"):
                shutil.copy2(source / "bin" / tool, tools / tool)
        if tests:
            shutil.copy2(source / "bin/sign_update", contents.parent.parent / "sign_update")


if __name__ == "__main__":
    # The command-line installer tests compile the same Swift sources.
    contents = ROOT / "build/tests"
    (contents / "Resources").mkdir(parents=True, exist_ok=True)
    embed(contents)
