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
WEIGHT = dict(modelID="org.test.source", sha256=SHA, bytes=4, fingerprint="49d6dac7d53cbed6")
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
    filename = "panel-custom-call-49d6dac7d53cbed6-" + SHA
    target = tmp / "weights/sha256/org.test.source" / filename
    target.parent.mkdir(parents=True)
    a = plugin("a", weights=[WEIGHT], experimental=True)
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
    assert review["experimental"] is True and tool("inspect", b)["experimental"] is False
    row = {key: review[key] for key in ("id", "modelID", "sha256")}
    shutil.copytree(a, included / (row["sha256"] + ".mfxplugin"))
    (included / "active.json").write_text(json.dumps(dict(version=1, plugins=[row])))
    bundled, = tool("list", provider)
    assert bundled["experimental"] is True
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
    for experimental in (False, True):
        lite = install(plugin("lite", str(int(experimental) + 1), model="mfx.amd.fsr.4.1.2",
                              experimental=experimental))
        assert lite["experimental"] is experimental
        subprocess.run([tmp / "catalog", provider, "experimental" if experimental else "stable"], check=True)
        tool("remove", provider, lite["id"], lite["sha256"])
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
    raw.write_bytes(b"nope")
    tool("weights", provider, first["sha256"], raw, error="weight")
    assert target.read_bytes() == b"oops"
    raw.write_bytes(b"test")
    tool("weights", provider, first["sha256"], raw)
    assert target.read_bytes() == b"test"
    target.unlink()
    target.symlink_to(tmp / "missing")
    tool("weights", provider, first["sha256"], raw)
    assert not target.is_symlink() and target.read_bytes() == b"test" and not (tmp / "missing").exists()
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
    second = install(plugin("set", weights=[WEIGHT, dict(modelID=WEIGHT["modelID"], sha256=other, bytes=4)]))
    with zipfile.ZipFile(archive, "w", zipfile.ZIP_DEFLATED) as z:
        z.writestr(SHA, b"test")
        z.writestr("blur-seven-vicious-" + other, b"more")
        z.writestr("../../escape", b"never write me")
        z.writestr("unrelated", b"ignore")
    tool("weights", provider, second["sha256"], archive)
    assert target.read_bytes() == b"test" and (target.parent / ("blur-seven-vicious-" + other)).read_bytes() == b"more"
    inventory = tool("weight-list", provider)
    assert len(inventory["weights"]) == 2 and all(f["available"] for f in inventory["weights"])
    staging = tmp / "export"
    staging.mkdir()
    # A partially installed model shares one file and supplies a distinct weight.
    extra = b"also"
    digest = hashlib.sha256(extra).hexdigest()
    model = "org.test.partial"
    partial = install(plugin("partial", weights=[dict(WEIGHT, modelID=model),
        dict(modelID=model, sha256=digest, bytes=4),
        dict(modelID=model, sha256=hashlib.sha256(b"none").hexdigest(), bytes=4)]))
    raw.write_bytes(extra)
    tool("weight-import", provider, raw)
    raw.write_bytes(b"test")
    tool("weight-import", provider, raw)
    partial_dir = target.parent.parent / model
    assert partial_dir.stat().st_mode & 0o1777 == 0o777
    assert len(list(partial_dir.iterdir())) == 2
    tool("weight-export", provider, staging)
    with zipfile.ZipFile(staging / "set.zip") as z:
        assert len(z.namelist()) == 3
        assert {filename, "blur-seven-vicious-e8b1abaa3394c9e1-" + other} <= set(z.namelist())
        assert z.read(next(n for n in z.namelist() if n.endswith(digest))) == extra
        assert z.read(filename) == b"test"
    target.unlink()
    (target.parent / ("blur-seven-vicious-" + other)).unlink()
    for path in partial_dir.iterdir():
        path.unlink()
    tool("weight-import", provider, staging / "set.zip")
    assert sorted(p.read_bytes() for p in partial_dir.iterdir()) == [extra, b"test"]
    tool("remove", provider, partial["id"], partial["sha256"])
    assert target.read_bytes() == b"test"
    assert len(list(target.parent.iterdir())) == 2 and not (tmp / "escape").exists()
    game("model.b=1 model.a=2 model.set=1 ")
    tool("remove", provider, second["id"], second["sha256"])
    assert target.exists() and (target.parent / ("blur-seven-vicious-" + other)).exists()
    target.unlink()
    shutil.copyfile(ROOT / "third_party/mfxswitch/docs/mfxswitch_weights.json", provider / "WeightCatalog.json")
    known = [f for f in tool("weight-list", provider)["weights"] if f["known"]]
    sources = json.loads((ROOT / "tools/installer/Resources/DLLCatalog.json").read_text())
    assert set(sources) == {f["modelID"] for f in known}
    for model, source in sources.items():
        assert source["url"].startswith("https://") and source["builds"]
        for build_info in source["builds"]:
            assert build_info["filename"].endswith(".dll")
            assert len(bytes.fromhex(build_info["sha256"])) == 32
    preset_k, = [f for f in known if f["modelID"].endswith("preset-k")]
    assert preset_k["bytes"] == 4325996
    assert preset_k["sha256"] == "f90c3ed97e346be6700fb2dde9e8342e285d6f87846bd24921d0c24ab0073491"
    assert len(known) == 40 and not any(f["available"] for f in known)
    lite = [ROOT / "build/fsr412_model" / f["name"] for f in known if f["modelID"] == "mfx.amd.fsr.4.1.2"]
    if all(f.exists() for f in lite):
        sample = tmp / "relocated.dll"
        # Same first window, different remaining bytes. Neither a false
        # match nor a truncated second file should install a partial set.
        first_bytes, last_bytes = [f.read_bytes() for f in lite]
        prefix = b"MZ" + bytes(31) + first_bytes[:64] + bytes(len(first_bytes) - 64)
        sample.write_bytes(prefix + last_bytes)
        tool("weight-import", provider, sample, error="dll")
        assert not (target.parent.parent / "mfx.amd.fsr.4.1.2").exists()
        sample.write_bytes(prefix + first_bytes + bytes(129) + last_bytes[:-1])
        tool("weight-import", provider, sample, error="dll")
        sample.write_bytes(prefix + first_bytes + bytes(129) + last_bytes)
        tool("weight-import", provider, sample)
        assert sum(f["available"] for f in tool("weight-list", provider)["weights"] if f["known"]) == 2
    full = "mfx.amd.fsr.4.1.1"
    provenance = json.loads((ROOT / "third_party/fsr411/import_manifest.json").read_text())
    assert sources[full]["builds"][0]["sha256"] == provenance["source"]["sha256"]
    if dll := os.environ.get("TEST_FSR_FULL_DLL"):
        tool("weight-import", provider, dll)
        for f in known:
            if f["modelID"] == full:
                assert (target.parent.parent / full / f["filename"]).read_bytes() == (ROOT / "third_party/fsr411" / f["name"]).read_bytes()
    model = "mfx.intel.xess.2.0.2.68"
    bank_info, = [f for f in known if f["modelID"] == model]
    assert bank_info["bytes"] == 291744 and bank_info["fingerprint"] == "fe9c7433d1c6f744"
    if dll := os.environ.get("TEST_XESS_DLL"):
        # Catalog import works before a plugin is installed.
        tool("weight-import", provider, dll)
        xess, = [f for f in tool("weight-list", provider)["weights"] if f["modelID"] == model]
        assert xess["available"] and xess["known"]
        bank = (target.parent.parent / model / xess["filename"]).read_bytes()
        assert bank == Path(dll).read_bytes()[0x355730:0x39cad0]
        row = install(plugin("xess", model=model, weights=[{k: xess[k] for k in
                              ("modelID", "sha256", "bytes", "fingerprint")}]))
        assert not next(p for p in tool("list", provider) if p["id"] == row["id"])["missing"]
        tool("remove", provider, row["id"], row["sha256"])
    if dll := os.environ.get("TEST_PRESET_E_DLL"):
        tool("weight-import", provider, dll)
        preset = [f for f in tool("weight-list", provider)["weights"] if f["modelID"].endswith("preset-e")]
        assert len(preset) == 34 and all(f["available"] for f in preset)
        source = Path(dll).read_bytes()
        tensors = [(target.parent.parent / f["modelID"] / f["filename"]).read_bytes() for f in preset]
        assert all(t in source for t in tensors)
        # Move and reorder the tensors, with a false first window and no DLL headers.
        relocated = tmp / "unknown.dll"
        prefix = b"MZ" + tensors[0][:64] + bytes(len(tensors[0]))
        relocated.write_bytes(prefix + b"gap".join(reversed(tensors)))
        for f in preset:
            (target.parent.parent / f["modelID"] / f["filename"]).unlink()
        partial = tmp / "partial.dll"
        partial.write_bytes(prefix + b"gap".join(tensors[1:]))
        tool("weight-import", provider, partial, error="dll")
        assert not any((target.parent.parent / f["modelID"] / f["filename"]).exists() for f in preset)
        tool("weight-import", provider, relocated)
        assert all((target.parent.parent / f["modelID"] / f["filename"]).exists() for f in preset)
    bad = tmp / "truncated.dll"
    bad.write_bytes(b"MZ" + bytes(14) + bytes.fromhex("00000800") + bytes(12) + bytes.fromhex("85e8eabc") + bytes(30000))
    tool("weight-import", provider, bad, error="dll")

    (provider / "WeightCatalog.json").unlink()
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
    for key, invalid in [("flag", dict(experimental=1)), ("stringflag", dict(experimental="false")),
                         ("nullflag", dict(experimental=None)), ("boolean", dict(abi=True)), ("type", dict(type="framegen")),
                         ("path", dict(model="../bad")), ("reserved", dict(model="system")),
                         ("dup", dict(weights=[WEIGHT, WEIGHT])), ("negative", dict(weights=[dict(WEIGHT, bytes=-1)])),
                         ("badmarker", dict(weights=[dict(WEIGHT, fingerprint="123")]))]:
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
