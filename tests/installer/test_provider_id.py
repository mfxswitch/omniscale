import hashlib
import json
import os
import plistlib
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
import xml.etree.ElementTree as ET
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "tools/installer"))
import build_app
import release


class FrameGeneratorTests(unittest.TestCase):
    def bundle(self, folder, **changes):
        identifier, = build_app.RELEASE_GENERATORS
        contents = Path(folder) / "FSR3.mfxframegen/Contents"
        (contents / "MacOS").mkdir(parents=True, exist_ok=True)
        (contents / "Resources").mkdir(exist_ok=True)
        info = dict(CFBundleIdentifier=identifier, CFBundleExecutable="Generator", CFBundlePackageType="BNDL",
                    CFBundleVersion="1", SUFeedURL="https://example.org/feed.xml", SUPublicEDKey="key",
                    SUVerifyUpdateBeforeExtraction=True, SUAllowsKeyRotationBeforeExtraction=False,
                    SUAllowsPackageUpdates=False) | changes
        (contents / "Info.plist").write_bytes(plistlib.dumps(info))
        (contents / "Resources/manifest.json").write_text(json.dumps(dict(type="frame-generator", id=identifier)))
        subprocess.run(["lipo", "/usr/bin/true", "-thin", "arm64e", "-output", contents / "MacOS/Generator"], check=True)
        subprocess.run(["codesign", "-fs", "-", contents.parent], check=True, capture_output=True)
        return contents.parent

    def test_release_generators(self):
        with tempfile.TemporaryDirectory() as folder:
            good = self.bundle(folder)
            build_app.check_generators([good], release=True)
            for bundles in ([], [good, good]):
                with self.assertRaises(ValueError):
                    build_app.check_generators(bundles, release=True)
            for change in (dict(CFBundleIdentifier="org.other"), dict(SUFeedURL="http://example.org/feed.xml"),
                           dict(SUAllowsPackageUpdates=True)):
                with self.assertRaises(ValueError):
                    build_app.check_generators([self.bundle(folder, **change)], release=True)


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

    def test_local_identity_after_rename(self):
        self.git("config", "--local", "omniscale.localProviderBase", "io.github.original.project")
        self.git("remote", "rename", "origin", "upstream")
        self.git("remote", "add", "origin", "https://github.com/Fork/Renamed.git")
        self.assertEqual(self.identifier(False), "io.github.original.project.local")
        self.assertEqual(self.identifier(), "io.github.fork.renamed")
        os.environ["GITHUB_REPOSITORY"] = "CI/Project"
        self.assertEqual(self.identifier(False), "io.github.ci.project.local")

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

    def test_bundled_model_ids(self):
        manifest = build_app.mfxswitch_manifest("v5.1")
        self.assertEqual(manifest["upscalerModels"], [])
        models = manifest["ios"]["upscalerModels"]
        self.assertEqual(len(models), 4)
        self.assertEqual({m["id"]: m.get("derivedFrom") for m in models}, {
            "mfx.amd.fsr.4.1.1": None,
            "mfx.amd.fsr.4.1.2": None,
            "fsr.4.1.1.rg": "mfx.amd.fsr.4.1.1",
            "fsr.4.1.2.rg": "mfx.amd.fsr.4.1.2",
        })

    def test_build_names(self):
        os.environ["GH_REPO"] = "Original/Project"
        for release_build, name in [(True, "OmniScale"), (False, "OmniScale Local")]:
            manifest = build_app.mfxswitch_manifest("v5.0-beta.1", release=release_build)
            self.assertEqual(manifest["name"], name)
            info = plistlib.loads(build_app.info_plist("v5.0-beta.1", manifest["name"]).encode())
            self.assertEqual(info["CFBundleName"], name)
            self.assertEqual(info["CFBundleDisplayName"], name)
            self.assertEqual(info["CFBundleExecutable"], "OmniScale")
            self.assertEqual(info["CFBundleIdentifier"], "org.fsr4mac.installer" + ("" if release_build else ".local"))

    def test_beta_version(self):
        info = plistlib.loads(build_app.info_plist("v5.0-beta.1").encode())
        self.assertEqual(info["CFBundleShortVersionString"], "5.0")
        self.assertEqual(info["CFBundleVersion"], "5.0")
        self.assertEqual(info["FSR4ReleaseVersion"], "5.0-beta.1")
        self.assertEqual(build_app.mfxswitch_manifest("v5.0-beta.1")["version"], "5.0-beta.1")

    def test_sparkle_app_feed_scope(self):
        for repo, stable in [("mfxswitch/omniscale", True), ("mfxswitch/omniscale", False), ("example/fork", True)]:
            os.environ["GH_REPO"] = repo
            for release_build in (True, False):
                version = "v5.0.3" if stable else "v5.0-beta.2"
                manifest = build_app.mfxswitch_manifest(version, release=release_build)
                info = build_app.app_plist(version, manifest, release_build)
                if repo != "mfxswitch/omniscale" or not stable or not release_build:
                    self.assertNotIn("SUFeedURL", info)
                    self.assertNotIn("SUPublicEDKey", info)
                    continue
                self.assertEqual(info["SUFeedURL"], "https://github.com/mfxswitch/omniscale/releases/latest/download/appcast.xml")
                for key in ("SUVerifyUpdateBeforeExtraction", "SURequireSignedFeed", "SURequireFeedBundleIdentifier"):
                    self.assertIs(info[key], True)
                self.assertIs(info["SUEnableAutomaticChecks"], True)
                self.assertIs(info["SUAllowsAutomaticUpdates"], True)
                self.assertEqual(info["SUScheduledImpatientCheckInterval"], 7 * 86400)
                self.assertFalse(info["SUAllowsPackageUpdates"])
                self.assertFalse(info["SUAllowsKeyRotationBeforeExtraction"])
                self.assertFalse(info["SUAutomaticallyUpdate"])
                ns = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
                channel = ET.fromstring(release.appcast(version, 1234, "signature")).find("channel")
                self.assertEqual(channel.findtext(ns + "bundleIdentifier"), info["CFBundleIdentifier"])
                self.assertEqual(channel.findtext("item/" + ns + "version"), info["CFBundleVersion"])
                self.assertEqual(channel.findtext("item/" + ns + "minimumSystemVersion"), info["LSMinimumSystemVersion"])
                enclosure = channel.find("item/enclosure")
                self.assertEqual(enclosure.get("length"), "1234")
                self.assertEqual(enclosure.get(ns + "edSignature"), "signature")
                self.assertEqual(enclosure.get("url"),
                                 "https://github.com/mfxswitch/omniscale/releases/download/v5.0.3/appcast-payload-v5.0.3.zip")

    def test_release_plugin_set(self):
        rows = [{"modelID": key} for key in ("mfx.amd.fsr.4.1.1", "mfx.amd.fsr.4.1.2",
                                             "fsr.4.1.1.rg", "fsr.4.1.2.rg")]
        build_app.validate_release_models(rows)
        for extra in ("mfx.nvidia.dlss-sr.310.7.0.preset-e", "mfx.nvidia.dlss-sr.310.8.0.preset-k",
                      "mfx.intel.xess.2.0.2.68"):
            with self.assertRaises(ValueError):
                build_app.validate_release_models(rows + [{"modelID": extra}])
        for invalid in (rows[:-1], rows + rows[:1], rows[:-1] + [{"modelID": "x4r.xess.simd"}]):
            with self.assertRaises(ValueError):
                build_app.validate_release_models(invalid)

    def test_release_shared_weights(self):
        directory = self.root / "SharedWeights"
        notices = self.root / "MFXSwitch/Notices"
        directory.mkdir()
        notices.mkdir(parents=True)
        catalog = {}
        for model in (build_app.FSR_FULL, build_app.FSR_LITE):
            catalog[model] = {}
            for preset in ("common", "ultra"):
                name = f"{model}-{preset}.bin"
                data = name.encode()
                (directory / name).write_bytes(data)
                catalog[model][preset] = dict(name=name, bytes=len(data), sha256=hashlib.sha256(data).hexdigest())
        (notices / "fsr4_weights.json").write_text(json.dumps(catalog))
        release.check_weights(self.root, catalog)
        extra = directory / "body.bin"
        extra.write_bytes(b"unexpected")
        with self.assertRaisesRegex(ValueError, "exactly"):
            release.check_weights(self.root, catalog)
        extra.unlink()
        path = next(directory.iterdir())
        path.write_bytes(bytes(path.stat().st_size))
        with self.assertRaisesRegex(ValueError, "Invalid FSR weights"):
            release.check_weights(self.root, catalog)
        path.unlink()
        with self.assertRaisesRegex(ValueError, "exactly"):
            release.check_weights(self.root, catalog)

    def test_release_checksums_include_only_runtime_sdks(self):
        pkg = self.root / "test.pkg"
        sdks = ("MFXSwitchRuntime", "MFXSwitchProvider", "MFXSwitchRuntimeBundled")
        pkg.write_bytes(b"package")
        for name in sdks:
            folder = self.root / name
            folder.mkdir()
            (folder / "tool").write_text(name)
            (folder / "tool").chmod(0o755)
            (folder / "link").symlink_to("tool")
            build_app.mfxsdk.pack(folder, self.root)
        files = release.stage_artifacts("v1.2", self.root, pkg)
        self.assertEqual([p.name for p in files], [
            "test.pkg", "Runtime-SDK-v1.2.zip", "SHA256SUMS"])
        subprocess.run(["unzip", "-q", files[1], "-d", self.root / "out"], check=True)
        combined = self.root / "out/Runtime-SDK-v1.2"
        self.assertEqual({p.name for p in combined.iterdir()},
                         {"README.md", "MFXSwitchRuntime", "MFXSwitchRuntimeBundled"})
        for name in ("MFXSwitchRuntime", "MFXSwitchRuntimeBundled"):
            self.assertEqual((combined / name / "link").readlink(), Path("tool"))
            self.assertEqual((combined / name / "link").read_text(), name)
            self.assertTrue(os.access(combined / name / "tool", os.X_OK))
        self.assertEqual(files[-1].read_text().splitlines(), [
            f"{hashlib.sha256(p.read_bytes()).hexdigest()}  {p.name}" for p in files[:-1]])

    def make_volume(self, identifier, *, omit=None, redirect=None):
        volume = Path(tempfile.mkdtemp(dir=self.root))
        contents = volume / "OmniScale.app/Contents"
        provider = contents / "Resources/MFXSwitch"
        (provider / "lib").mkdir(parents=True)
        archive = build_app.mfxsdk.static_framework(provider / "macOS", ios=False, provider_header=True)
        archive.write_bytes(b"static runtime")
        (contents / "Frameworks").mkdir()
        (provider / "manifest.json").write_text(json.dumps({"id": identifier, "schemaVersion": 2}))
        for name in ("libMFXSwitchRuntime.dylib", "libMFXSwitchProvider.dylib"):
            if name == omit:
                continue
            target = "wrong.dylib" if name == redirect else name
            (provider / "lib" / name).symlink_to(f"../../../Frameworks/{target}")
            (contents / "Frameworks" / name).write_bytes(b"binary")
        return volume

    def test_pkg_requires_modeless_mac_framework(self):
        expected = "io.github.fork.project"
        volume = self.make_volume(expected)
        framework = volume / "OmniScale.app/Contents/Resources/MFXSwitch/macOS/MFXSwitchRuntime.framework"
        (framework / "Resources/MFXSwitch.bundle").mkdir()
        with self.assertRaisesRegex(ValueError, "modeless"):
            release.check_pkg_layout(volume, expected)
        (framework / "Versions/Current").unlink()
        with self.assertRaisesRegex(ValueError, "framework link"):
            release.check_pkg_layout(volume, expected)

    def test_pkg_rejects_owner_only_resources(self):
        expected = "io.github.fork.project"
        volume = self.make_volume(expected)
        model = volume / "OmniScale.app/Contents/Resources/weights.bin"
        model.write_bytes(b"test")
        model.chmod(0o600)
        with self.assertRaisesRegex(ValueError, "inaccessible"):
            release.check_pkg_layout(volume, expected)

    def test_pkg_requires_both_registered_libraries(self):
        expected = "io.github.fork.project"
        for name in ("libMFXSwitchRuntime.dylib", "libMFXSwitchProvider.dylib"):
            for change in ({"omit": name}, {"redirect": name}):
                with self.assertRaisesRegex(ValueError, "Incorrect MFXSwitch link"):
                    release.check_pkg_layout(self.make_volume(expected, **change), expected)

    def test_pkg_checks_provider(self):
        expected = "io.github.fork.project"
        for identifier in (expected, expected + ".local", "io.github.original.project"):
            volume = self.make_volume(identifier)
            if identifier == expected:
                release.check_pkg_layout(volume, expected)
            else:
                with self.assertRaisesRegex(ValueError, r"MFXSwitch.*git remote rename.*\.env\.local"):
                    release.check_pkg_layout(volume, expected)


if __name__ == "__main__":
    unittest.main()
