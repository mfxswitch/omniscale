import hashlib
import json
import os
import plistlib
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "tools/installer"))
import build_app
import release


class ProviderIDTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        for change in (patch.object(build_app, "ROOT", self.root),
                       patch.dict(os.environ, {"PATH": os.environ["PATH"], "HOME": temp.name}, clear=True)):
            change.start()
            self.addCleanup(change.stop)
        self.git("init", "-q")
        self.git("remote", "add", "origin", "https://github.com/Original/Project.git")

    def git(self, *args):
        subprocess.run(["git", *args], cwd=self.root, check=True)

    def identifier(self, release=True):
        return build_app.mfxswitch_manifest("4.8", release=release)["id"]

    def test_fetch_only(self):
        self.assertEqual(self.identifier(False), "io.github.original.project.local")
        with self.assertRaisesRegex(ValueError, "git remote rename origin upstream"):
            self.identifier()

    def test_fork_remotes(self):
        self.git("remote", "rename", "origin", "upstream")
        self.git("remote", "add", "origin", "git@github.com:Fork/Project.git")
        self.assertEqual(self.identifier(), "io.github.fork.project")
        self.assertEqual(self.identifier(False), "io.github.fork.project.local")
        self.git("remote", "set-url", "--push", "origin", "git@github.com:original/project.git")
        with self.assertRaises(ValueError):
            self.identifier()

    def test_explicit_push_destination(self):
        self.git("remote", "set-url", "--push", "origin", "git@github.com:Fork/Project.git")
        self.assertEqual(self.identifier(), "io.github.fork.project")
        self.assertEqual(self.identifier(False), "io.github.original.project.local")
        self.git("remote", "set-url", "--add", "--push", "origin", "git@github.com:Other/Project.git")
        with self.assertRaises(ValueError):
            self.identifier()

    def test_environment(self):
        os.environ["GITHUB_REPOSITORY"] = "NewOwner/Fork"
        self.assertEqual(self.identifier(), "io.github.newowner.fork")
        os.environ["MFXSWITCH_PROVIDER_ID"] = "org.example.original"
        self.assertEqual(self.identifier(), "org.example.original")
        self.assertEqual(self.identifier(False), "org.example.original.local")
        os.environ["GH_REPO"] = "Fork/Project"
        with self.assertRaisesRegex(ValueError, "conflicts"):
            self.identifier()
        del os.environ["MFXSWITCH_PROVIDER_ID"]
        self.assertEqual(self.identifier(), "io.github.fork.project")

    def test_checkout_override(self):
        (self.root / ".env.local").write_text(
            '# local settings\nOTHER=value\nMFXSWITCH_PROVIDER_ID="io.github.fork.project"\n')
        self.assertEqual(self.identifier(), "io.github.fork.project")
        self.assertEqual(self.identifier(False), "io.github.fork.project.local")
        self.assertNotIn("OTHER", os.environ)
        os.environ["GH_REPO"] = "Other/Project"
        with self.assertRaisesRegex(ValueError, r"MFXSWITCH_PROVIDER_ID=io.github.other.project in .env.local"):
            self.identifier()
        os.environ["MFXSWITCH_PROVIDER_ID"] = "io.github.other.project"
        self.assertEqual(self.identifier(), "io.github.other.project")

    def test_ci_ignores_checkout_override(self):
        (self.root / ".env.local").write_text("MFXSWITCH_PROVIDER_ID=io.github.stale.project")
        os.environ["GITHUB_REPOSITORY"] = "CI/Project"
        self.assertEqual(self.identifier(), "io.github.ci.project")

    def test_bad_checkout_override(self):
        for value in ("", "../unsafe", "a.b\nMFXSWITCH_PROVIDER_ID=c.d", "$(touch marker)"):
            (self.root / ".env.local").write_text("MFXSWITCH_PROVIDER_ID=" + value)
            with self.assertRaises(ValueError):
                self.identifier()

    def test_no_remote(self):
        self.git("remote", "remove", "origin")
        first = self.identifier(False)
        self.assertRegex(first, r"^local\.[a-f0-9-]+\.local$")
        self.assertEqual(first, self.identifier(False))
        with self.assertRaises(ValueError):
            self.identifier()

    def test_invalid_override(self):
        for value in ("", "no-domain", "../other", "a..b", "a.b\n", "a." + "x" * 254):
            os.environ["MFXSWITCH_PROVIDER_ID"] = value
            with self.assertRaises(ValueError):
                self.identifier()

    def test_documented_model_ids(self):
        docs = Path(__file__).resolve().parents[2] / "third_party/mfxswitch/docs"
        registry = (docs / "MFXSWITCH_REGISTRY.md").read_text()
        private = registry.split("### Bundled model IDs\n", 1)[1].split("\n### ", 1)[0]
        launcher = (docs / "MFXSWITCH_LAUNCHER.md").read_text()
        manifest = build_app.mfxswitch_manifest("v5.0-beta.1")
        for model in manifest["upscalerModels"]:
            identifier = model["id"]
            if identifier not in build_app.WELL_KNOWN_UPSCALERS:
                self.assertIn(f'| {model["name"]} | `{identifier}` |', private)
        self.assertEqual(manifest["ios"]["upscalerModels"], manifest["upscalerModels"])
        for model in manifest["upscalerModels"]:
            if model.get("derivedFrom", model["id"]) == build_app.FSR_LITE:
                self.assertNotIn(f'| {model["name"]} | `{model["id"]}` |', launcher)
                continue
            self.assertIn(f'| {model["name"]} | `{model["id"]}` |', launcher)

    def test_build_names(self):
        os.environ["GH_REPO"] = "Original/Project"
        for release_build, name in [(True, "FSR4Mac"), (False, "FSR4Mac Local")]:
            manifest = build_app.mfxswitch_manifest("v5.0-beta.1", release=release_build)
            self.assertEqual(manifest["name"], name)
            info = plistlib.loads(build_app.info_plist("v5.0-beta.1", manifest["name"]).encode())
            self.assertEqual(info["CFBundleName"], name)
            self.assertEqual(info["CFBundleDisplayName"], name)

    def test_beta_version(self):
        info = plistlib.loads(build_app.info_plist("v5.0-beta.1").encode())
        self.assertEqual(info["CFBundleShortVersionString"], "5.0")
        self.assertEqual(info["CFBundleVersion"], "5.0")
        self.assertEqual(info["FSR4ReleaseVersion"], "5.0-beta.1")
        self.assertEqual(build_app.mfxswitch_manifest("v5.0-beta.1")["version"], "5.0-beta.1")

    def test_release_checksums_include_only_runtime_sdks(self):
        dmg = self.root / "test.dmg"
        sdks = ("MFXSwitchRuntime", "MFXSwitchProvider", "MFXSwitchRuntimeBundled")
        for path in [dmg, *(self.root / f"{name}.zip" for name in sdks)]:
            path.write_bytes(path.name.encode())
        files = release.stage_artifacts("v1.2", self.root, dmg)
        self.assertEqual([p.name for p in files], [
            "test.dmg", "MFXSwitchRuntime-v1.2.zip",
            "MFXSwitchRuntimeBundled-v1.2.zip", "SHA256SUMS"])
        self.assertEqual(files[-1].read_text().splitlines(), [
            f"{hashlib.sha256(p.read_bytes()).hexdigest()}  {p.name}" for p in files[:-1]])

    def make_volume(self, identifier, *, omit=None, redirect=None):
        volume = Path(tempfile.mkdtemp(dir=self.root))
        (volume / "Applications").symlink_to("/Applications")
        contents = volume / "FSR4Mac.app/Contents"
        provider = contents / "Resources/MFXSwitch"
        (provider / "lib").mkdir(parents=True)
        (contents / "Frameworks").mkdir()
        (provider / "manifest.json").write_text(json.dumps({"id": identifier, "schemaVersion": 2}))
        for name in ("libMFXSwitchRuntime.dylib", "libMFXSwitchProvider.dylib"):
            if name == omit:
                continue
            target = "wrong.dylib" if name == redirect else name
            (provider / "lib" / name).symlink_to(f"../../../Frameworks/{target}")
            (contents / "Frameworks" / name).write_bytes(b"binary")
        return volume

    def test_dmg_requires_applications_link(self):
        volume = self.make_volume("io.github.fork.project")
        link = volume / "Applications"
        link.unlink()
        with self.assertRaisesRegex(ValueError, "Applications link"):
            release.check_dmg_layout(volume, "io.github.fork.project")
        link.symlink_to("/Users/Shared")
        with self.assertRaisesRegex(ValueError, "Applications link"):
            release.check_dmg_layout(volume, "io.github.fork.project")

    def test_dmg_requires_both_registered_libraries(self):
        expected = "io.github.fork.project"
        for name in ("libMFXSwitchRuntime.dylib", "libMFXSwitchProvider.dylib"):
            for change in ({"omit": name}, {"redirect": name}):
                with self.assertRaisesRegex(ValueError, "Incorrect MFXSwitch link"):
                    release.check_dmg_layout(self.make_volume(expected, **change), expected)

    def test_dmg_checks_provider(self):
        expected = "io.github.fork.project"
        for identifier in (expected, expected + ".local", "io.github.original.project"):
            volume = self.make_volume(identifier)
            if identifier == expected:
                release.check_dmg_layout(volume, expected)
            else:
                with self.assertRaisesRegex(ValueError, r"MFXSwitch.*git remote rename.*\.env\.local"):
                    release.check_dmg_layout(volume, expected)


if __name__ == "__main__":
    unittest.main()
