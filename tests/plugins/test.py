#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Exercise the manager helper and production discovery in a private store."""
import hashlib
import json
from pathlib import Path
import os
import plistlib
import shutil
import subprocess
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[2]
SHA = hashlib.sha256(b"test").hexdigest()
WEIGHT = dict(modelID="org.test.source", sha256=SHA, bytes=4)
SDK = ROOT / "third_party/mfxswitch/src/runtime"


def check(tmp):
    def build(out, *files):
        subprocess.run(["clang++", "-fobjc-arc", "-std=c++17", "-Wall", "-Wextra", "-Werror",
                        f'-DFSR4_PLUGIN_TEST_ROOT="{tmp}/store"', f'-DFSR4_PLUGIN_TEST_REGISTRY="{tmp}"',
                        "src/provider/PluginCatalog.mm", *files, "-framework", "Foundation", "-framework", "Metal",
                        "-framework", "Security", "-o", tmp / out], cwd=ROOT, check=True)

    build("manager", "tools/installer/UpscalerTool.mm")
    build("catalog", "tests/plugins/Catalog.mm", "src/provider/FSR4Plugins.mm", "src/provider/FSR4Provider.cpp")

    def plugin(key, version="1", *, model=None, api=None, short=False, **extra):
        bundle = tmp / f"{key}-{version}.mfxplugin"
        contents = bundle / "Contents"
        (contents / "MacOS").mkdir(parents=True)
        (contents / "Resources").mkdir()
        identifier = "org.example." + key
        model = model or "model." + key
        (contents / "Info.plist").write_bytes(plistlib.dumps(dict(CFBundleIdentifier=identifier,
            CFBundlePackageType="BNDL", CFBundleVersion=version, CFBundleExecutable="Test")))
        metadata = dict(schemaVersion=1, abi=1, type="upscaler", model=dict(id=model, name=version))
        metadata.update(extra)
        (contents / "Resources/manifest.json").write_text(json.dumps(metadata))
        subprocess.run(["clang", "-std=c11", "-fvisibility=hidden", "-bundle", "-I", SDK,
                        f'-DPLUGIN_ID="{identifier}"', f'-DMODEL_ID="{api or model}"',
                        *(["-DSHORT_API"] if short else []), *([f'-DWEIGHT_SHA="{SHA}"'] if "weights" in extra else []),
                        ROOT / "tests/plugins/Fixture.c", "-o", contents / "MacOS/Test"], check=True)
        subprocess.run(["codesign", "-fs", "-", bundle], check=True, capture_output=True)
        return bundle

    def tool(*args, error=None):
        p = subprocess.run([tmp / "manager", *args], capture_output=True, text=True)
        assert "executed " not in p.stderr, "Manager ran plugin code"
        if error:
            assert p.returncode and p.stderr.strip() == error, p
        else:
            assert p.returncode == 0, p
            if p.stdout:
                return json.loads(p.stdout)

    def game(expected, excluded=()):
        p = subprocess.run([tmp / "catalog", provider], input="", text=True, capture_output=True)
        assert p.returncode == 0 and p.stdout.strip() == expected + "done", p
        for name in excluded:
            assert "executed org.example." + name not in p.stderr, p

    def install(bundle, error=None):
        info = tool("inspect", bundle)
        assert info["adHoc"]
        tool("install", provider, bundle, info["sha256"], error=error)
        return info

    provider = tmp / "Provider"
    provider.mkdir()
    (provider / "manifest.json").write_text('{"id":"org.example.local"}')
    store = tmp / "store/org.example.local"
    store.parent.mkdir()
    filename = "panel-custom-call-" + SHA
    target = tmp / "weights/sha256/org.test.source" / filename
    target.parent.mkdir(parents=True)
    a = plugin("a", weights=[WEIGHT])
    b = plugin("b")
    contents = tmp / "Contents"
    (contents / "Helpers").mkdir(parents=True)
    (contents / "Resources").mkdir()
    (contents / "Helpers/UpscalerTool").symlink_to(tmp / "manager")
    (contents / "Resources/MFXSwitch").symlink_to(provider)
    raw = tmp / "unnamed.bin"
    raw.write_bytes(b"test")
    # A fresh app supplies models without writing to the shared plugin store.
    included = provider / "Upscalers"
    included.mkdir()
    review = tool("inspect", a)
    row = {key: review[key] for key in ("id", "modelID", "sha256")}
    shutil.copytree(a, included / (row["sha256"] + ".mfxplugin"))
    (included / "active.json").write_text(json.dumps(dict(version=1, plugins=[row])))
    bundled, = tool("list", provider)
    assert bundled["weights"][0]["filename"] == filename
    assert bundled["bundled"] and bundled["issue"] == "weights" and not store.exists()
    game("", ["a"])
    tool("weights", provider, row["sha256"], raw)
    game("model.a=1 ")
    override = install(plugin("a", "10", weights=[WEIGHT]))
    active, = tool("list", provider)
    assert active["overridesBundle"] and not active["bundled"]
    game("model.a=10 ")
    install(plugin("conflict", model="model.a"), error="duplicate")
    tool("remove", provider, override["id"], override["sha256"])
    game("model.a=1 ")
    assert tool("list", provider)[0]["bundled"]
    install(plugin("other", model="model.a"), error="duplicate")
    shutil.rmtree(included)
    target.unlink()
    print("Bundled discovery, weight import, manual override and restoration passed")

    developer = Path(subprocess.check_output(["xcode-select", "-p"], text=True).strip())
    macros = developer / "Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins"
    subprocess.run(["xcrun", "swiftc", "-swift-version", "6", "-parse-as-library",
                    *(["-plugin-path", macros] if macros.is_dir() else []),
                    "tools/installer/Sources/Shell.swift", "tools/installer/Sources/NativeLaunch.swift",
                    "tools/installer/Sources/UpscalerPlugins.swift", "tests/plugins/Manager.swift",
                    "-o", tmp / "controller"], cwd=ROOT, check=True,
                   env=dict(os.environ, CLANG_MODULE_CACHE_PATH=str(ROOT / "build/swift-module-cache")))
    subprocess.run([tmp / "controller", contents, a, raw], check=True)
    target.unlink()
    first = install(a)
    assert first["issue"] == "weights" and first["missing"] == [SHA]
    game("", ["a"])
    target.write_bytes(b"oops")
    game("", ["a"])
    tool("weights", provider, first["sha256"], raw, error="weightStore")
    assert target.read_bytes() == b"oops"
    target.unlink()
    target.symlink_to(tmp / "missing")
    tool("weights", provider, first["sha256"], raw, error="weightStore")
    assert target.is_symlink() and not (tmp / "missing").exists()
    target.unlink()
    raw.write_bytes(b"nope")
    tool("weights", provider, first["sha256"], raw, error="weight")
    assert not target.exists()
    raw.write_bytes(b"test")
    tool("weights", provider, first["sha256"], raw)
    assert target.read_bytes() == b"test"
    assert target.stat().st_mode & 0o777 == 0o644
    game("model.a=1 ")
    assert "issue" not in tool("list", provider)[0]
    install(b)
    game("model.a=1 model.b=1 ")
    print("Independent symbols, manager mode routing and verified weight access passed")

    with subprocess.Popen([tmp / "catalog", provider], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE, text=True) as live:
        before = live.stdout.readline()
        assert before == "model.a=1 model.b=1 done\n"
        newer = plugin("a", "2", weights=[WEIGHT])
        tool("install", provider, newer, first["sha256"], error="changed")
        update = install(newer)
        assert (store / (first["sha256"] + ".mfxplugin")).is_dir()
        tool("remove", provider, first["id"], first["sha256"], error="changed")
        game("model.b=1 model.a=2 ")
        target.unlink()
        game("model.b=1 ", ["a"])
        live.stdin.write("\n")
        live.stdin.flush()
        assert live.stdout.readline() == before and live.wait(timeout=10) == 0
    print("Update retained the running catalog, code, resources and weight snapshot")

    archive = tmp / "all.zip.weightset"
    with zipfile.ZipFile(archive, "w", zipfile.ZIP_DEFLATED) as z:
        z.writestr("../" + SHA, b"test")
        z.writestr(SHA, b"test" * 100000)
    tool("weights", provider, update["sha256"], archive, error="weight")
    assert not target.exists() and not (tmp / SHA).exists()
    other = hashlib.sha256(b"more").hexdigest()
    second = install(plugin("set", weights=[WEIGHT, dict(WEIGHT, sha256=other)]))
    with zipfile.ZipFile(archive, "w", zipfile.ZIP_DEFLATED) as z:
        z.writestr(SHA, b"test")
        z.writestr("blur-seven-vicious-" + other, b"more")
        z.writestr("../../escape", b"never write me")
        z.writestr("unrelated", b"ignore")
    tool("weights", provider, second["sha256"], archive)
    assert target.read_bytes() == b"test" and (target.parent / ("blur-seven-vicious-" + other)).read_bytes() == b"more"
    assert len(list(target.parent.iterdir())) == 2 and not (tmp / "escape").exists()
    game("model.b=1 model.a=2 model.set=1 ")
    tool("remove", provider, second["id"], second["sha256"])
    assert target.exists() and (target.parent / ("blur-seven-vicious-" + other)).exists()
    target.unlink()
    print("Verified single files and ZIP weight sets, conflicts, link safety and removal")

    install(plugin("alt", model="model.b"), error="duplicate")
    install(plugin("b", "2", model="model.moved"), error="identity")
    unsigned = plugin("unsigned")
    subprocess.run(["codesign", "--remove-signature", unsigned], check=True)
    tool("inspect", unsigned, error="invalid")
    # The approved executable must still match if another build appears
    # at the same path while the user is reviewing the confirmation.
    source = plugin("changing")
    reviewed = tool("inspect", source)
    source.rename(tmp / "original.mfxplugin")
    plugin("changing", "2").rename(source)
    tool("install", provider, source, reviewed["sha256"], error="changed")
    game("model.b=1 ", ["changing", "unsigned", "alt"])
    install(plugin("future", minimumOSVersion="990.0"))
    install(plugin("gpu", minimumAppleGPUFamily=99))
    install(plugin("short", short=True))
    install(plugin("mismatch", api="model.wrong"))
    game("model.b=1 ", ["future", "gpu", "a"])
    for key, invalid in [("boolean", dict(abi=True)), ("type", dict(type="framegen")),
                         ("path", dict(model="../bad")), ("reserved", dict(model="system")),
                         ("dup", dict(weights=[WEIGHT, WEIGHT])), ("negative", dict(weights=[dict(WEIGHT, bytes=-1)]))]:
        tool("inspect", plugin(key, **invalid), error="invalid")
    (a / "Contents/Resources/manifest.json").write_text("{}")
    tool("inspect", a, error="invalid")
    (b / "Contents/Resources/link").symlink_to(tmp)
    tool("inspect", b, error="invalid")
    (provider / "manifest.json").write_text('{"id":"org.example.release"}')
    assert tool("list", provider) == []
    game("")
    (provider / "manifest.json").write_text('{"id":"org.example.local"}')
    tool("remove", provider, update["id"], update["sha256"])
    rows = tool("list", provider)
    assert all(r["id"] != update["id"] for r in rows)
    bundle = store / (rows[0]["sha256"] + ".mfxplugin")
    with (bundle / "Contents/Resources/manifest.json").open("a") as f:
        f.write(" ")
    assert tool("list", provider)[0]["issue"] == "invalid"
    game("", ["b"])
    (store / "active.json").write_text("[]")
    tool("list", provider, error="catalog")
    game("")
    print("Rejected malformed bundles, bad signatures, incompatible models and invalid plugin tables")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="fsr4-plugins-") as scratch:
        check(Path(scratch).resolve())
