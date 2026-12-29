#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Exercise the manager helper and production discovery in a private store."""
import http.server
import threading
import sys
import functools
import hashlib
import json
from pathlib import Path
import os
import plistlib
import shutil
import subprocess
import tempfile
import zipfile
import uuid

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools/installer"))
import build_sparkle

SHA = hashlib.sha256(b"test").hexdigest()
WEIGHT = dict(modelID="org.test.source", sha256=SHA, bytes=4, fingerprint="49d6dac7d53cbed6")
SDK = ROOT / "third_party/mfxswitch/src/runtime"


def check(tmp):
    def build(out, *files):
        subprocess.run(["clang++", "-fobjc-arc", "-std=c++17", "-Wall", "-Wextra", "-Werror",
                        f'-DFSR4_PLUGIN_TEST_ROOT="{tmp}/store"', f'-DFSR4_PLUGIN_TEST_REGISTRY="{tmp}"',
                        "src/provider/PluginCatalog.mm", *files, "-framework", "Foundation", "-framework", "Metal",
                        "-framework", "Security", "-o", tmp / out], cwd=ROOT, check=True)

    build("manager", "tools/installer/UpscalerTool.mm", "-larchive")
    build("catalog", "tests/plugins/Catalog.mm", "src/provider/FSR4Plugins.mm", "src/provider/FSR4Provider.cpp")

    def plugin(key, version="1", *, model=None, api=None, short=False, update=None, **extra):
        bundle = tmp / f"{key}-{version}.mfxplugin"
        contents = bundle / "Contents"
        (contents / "MacOS").mkdir(parents=True)
        (contents / "Resources").mkdir()
        identifier = "org.example." + key
        model = model or "model." + key
        (contents / "Info.plist").write_bytes(plistlib.dumps(dict(CFBundleIdentifier=identifier,
            CFBundlePackageType="BNDL", CFBundleVersion=version, CFBundleExecutable="Test", **(update or {}))))
        metadata = dict(schemaVersion=1, abi=1, type="upscaler", model=dict(id=model, name=version))
        metadata.update(extra)
        (contents / "Resources/manifest.json").write_text(json.dumps(metadata))
        subprocess.run(["clang", "-std=c11", "-fvisibility=hidden", "-bundle", "-I", SDK,
                        f'-DPLUGIN_ID="{identifier}"', f'-DMODEL_ID="{api or model}"',
                        *(["-DSHORT_API"] if short else []), *([f'-DWEIGHT_SHA="{SHA}"'] if "weights" in extra else []),
                        ROOT / "tests/plugins/Fixture.c", "-o", contents / "MacOS/Test"], check=True)
        subprocess.run(["codesign", "-fs", "-", bundle], check=True, capture_output=True)
        return bundle

    def generator(identifier, version, folder, feed):
        bundle = folder / "Example.mfxframegen"
        contents = bundle / "Contents"
        (contents / "MacOS").mkdir(parents=True)
        (contents / "Resources").mkdir()
        (contents / "Resources/manifest.json").write_text(json.dumps(dict(schemaVersion=1, type="frame-generator",
            abi=1, id=identifier, name="Example", version=version, multiplier=2, experimental=True)))
        (contents / "Info.plist").write_bytes(plistlib.dumps(dict(CFBundleIdentifier=identifier, CFBundleName="Example",
            CFBundlePackageType="BNDL", CFBundleVersion=version, CFBundleExecutable="Generator", **feed)))
        subprocess.run(["clang++", "-std=c++17", "-dynamiclib", "-arch", "arm64", "-arch", "x86_64",
                        f'-DSTUB_NAME="{identifier}"', ROOT / "tests/provider/stub_generator.cpp",
                        "-o", contents / "MacOS/Generator"], check=True)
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
        assert info["verifiedPublisher"] is False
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
    hint = dict(source="Example SDK", url="https://example.org/sdk", path="bin/test.dll",
                builds=[dict(filename="test.dll", version="1.2", sha256="a"*64), dict(filename="alt.dll")])
    a = plugin("a", weights=[WEIGHT], experimental=True,
               dllSources={"org.test.source": hint, "unused": hint})
    b = plugin("b", schemaVersion=2)
    # Nested signed code triggers requirement parsing on a validation worker
    # unless the catalog requests serial verification. Use a fresh process
    # so Security hasn't loaded its requirement parser before dlopen.
    nested = plugin("nested")
    frameworks = nested / "Contents/Frameworks"
    frameworks.mkdir()
    subprocess.run(["clang", "-dynamiclib", "-x", "c", "-", "-o", frameworks / "Nested.dylib"],
                   input=b"int nested(void) { return 1; }", check=True)
    subprocess.run(["codesign", "-fs", "-", frameworks / "Nested.dylib"], check=True)
    subprocess.run(["codesign", "-fs", "-", nested], check=True)
    build("startup.dylib", "-dynamiclib", "tests/plugins/Startup.mm")
    subprocess.run([sys.executable, "-c", "import ctypes, sys; ctypes.CDLL(sys.argv[1])", tmp / "startup.dylib"],
                   env={**os.environ, "TEST_PLUGIN_PATH": str(nested)}, timeout=10, check=True)
    contents = tmp / "Contents"
    (contents / "Helpers").mkdir(parents=True)
    (contents / "Resources").mkdir()
    (contents / "Helpers/UpscalerTool").symlink_to(tmp / "manager")
    (contents / "Resources/MFXSwitch").symlink_to(provider)
    raw = tmp / "unnamed.bin"
    raw.write_bytes(b"test")
    tool("cleanup", provider)
    assert not store.exists()
    # The provider never reads installation media directly.
    included = provider / "Upscalers"
    included.mkdir()
    review = tool("inspect", a)
    assert review["dllSources"] == {"org.test.source": hint}
    assert "dllSources" not in tool("inspect", b)
    assert review["experimental"] is True and tool("inspect", b)["experimental"] is False
    row = {key: review[key] for key in ("id", "modelID", "sha256")}
    shutil.copytree(a, included / (row["sha256"] + ".mfxplugin"))
    (included / "active.json").write_text(json.dumps(dict(version=1, plugins=[row])))
    assert not tool("list", provider)
    tool("seed", provider)
    bundled, = tool("list", provider)
    assert bundled["experimental"] is True
    assert bundled["weights"][0]["filename"] == filename
    assert bundled["issue"] == "weights" and Path(bundled["path"]).parent == store
    assert not Path(bundled["path"]).samefile(included / (row["sha256"] + ".mfxplugin"))
    game("", ["a"])
    tool("weights", provider, row["sha256"], raw)
    game("model.a=1 ")
    source = plugin("a", "10", weights=[WEIGHT])
    override = install(source)
    # A publisher can change its managed copy without changing the runtime snapshot.
    installed = store / (override["sha256"] + ".mfxplugin")
    resource = "Contents/Resources/manifest.json"
    assert not (source / resource).samefile(installed / resource)
    (source / resource).write_text("{}")
    active, = tool("list", provider)
    tool("seed", provider)
    assert active == tool("list", provider)[0] and active["version"] == "10"
    game("model.a=10 ")
    install(plugin("conflict", model="model.a"), error="duplicate")
    tool("remove", provider, override["id"], override["sha256"])
    tool("seed", provider)
    assert not tool("list", provider)
    game("", ["a"])
    tool("restore", provider)
    game("model.a=1 ")
    assert tool("list", provider)[0]["sha256"] == row["sha256"]
    install(plugin("other", model="model.a"), error="duplicate")
    shutil.rmtree(included)
    game("model.a=1 ")
    tool("remove", provider, review["id"], review["sha256"])
    target.unlink()
    for experimental in (False, True):
        lite = install(plugin("lite", str(int(experimental) + 1), model="mfx.amd.fsr.4.1.2",
                              experimental=experimental))
        assert lite["experimental"] is experimental
        subprocess.run([tmp / "catalog", provider, "experimental" if experimental else "stable"], check=True)
        tool("remove", provider, lite["id"], lite["sha256"])
    print("First launch, independent storage, weight import, manual override, removal and restore passed")

    developer = Path(subprocess.check_output(["xcode-select", "-p"], text=True).strip())
    macros = developer / "Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins"
    app = tmp / "UpdaterTest.app"
    binary = app / "Contents/MacOS/controller"
    binary.parent.mkdir(parents=True)
    (app / "Contents/Resources").mkdir()
    (app / "Contents/Info.plist").write_bytes(plistlib.dumps(dict(CFBundleIdentifier="org.example.test.p" + uuid.uuid4().hex,
        CFBundleName="UpdaterTest", CFBundleExecutable="controller", CFBundleVersion="1", CFBundlePackageType="APPL", LSUIElement=True)))
    build_sparkle.embed(app / "Contents", tests=True)
    shutil.copy2(ROOT / "tools/installer/Resources/public_suffix_list.dat", app / "Contents/Resources")
    subprocess.run(["xcrun", "swiftc", "-DPLUGIN_UPDATE_TEST", "-F", app / "Contents/Frameworks",
                    "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks", "-swift-version", "6", "-parse-as-library",
                    *(["-plugin-path", macros] if macros.is_dir() else []),
                    "tools/installer/Sources/Shell.swift", "tools/installer/Sources/NativeLaunch.swift",
                    "tools/installer/Sources/UpscalerPlugins.swift", "tools/installer/Sources/PluginUpdates.swift", "tools/installer/Sources/PluginDiscovery.swift",
                    "tools/installer/Sources/PluginOrigin.swift",
                    *(f"tools/installer/Sources/{name}.swift" for name in
                      ("FrameGenerators", "FrameGeneratorPlugin", "ANRPlugin", "ANRRuntime", "Payload")),
                    "tests/plugins/Manager.swift", "tests/plugins/Updates.swift", "tests/plugins/Discovery.swift",
                    "-o", binary], cwd=ROOT, check=True,
                   env=dict(os.environ, CLANG_MODULE_CACHE_PATH=str(ROOT / "build/swift-module-cache")))
    subprocess.run(["codesign", "-s", "-", app], check=True)
    local_zip = tmp / "Example.mfxplugin.zip"
    subprocess.run(["ditto", "-c", "-k", "--sequesterRsrc", "--keepParent", a, local_zip], check=True)
    multiple = tmp / "multiple.zip"
    with zipfile.ZipFile(multiple, "w") as z:
        for bundle in (a, b):
            for path in bundle.rglob("*"):
                if path.is_file():
                    z.write(path, path.relative_to(tmp))
    subprocess.run([binary, contents, a, raw, local_zip, multiple], check=True)
    target.unlink()
    if release := os.environ.get("MFXSWITCH_PLUGIN_RELEASE"):
        subprocess.run([binary, "--release", contents, Path(release).resolve()], check=True, timeout=120)
    # Exercise a real signed bundle override with an ephemeral publisher key.
    private, public = subprocess.check_output([binary, "--key"], text=True).split()
    web = tmp / "web"
    web.mkdir()
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0),
        functools.partial(http.server.SimpleHTTPRequestHandler, directory=str(web)))
    threading.Thread(target=server.serve_forever, daemon=True).start()
    base = f"http://127.0.0.1:{server.server_port}"
    feed = dict(SUFeedURL=base + "/feed.xml", SUPublicEDKey=public, SUVerifyUpdateBeforeExtraction=True,
                SUAllowsKeyRotationBeforeExtraction=False, SUAllowsPackageUpdates=False)
    assert "feedURL" not in tool("inspect", plugin("unsafe", update=dict(feed, SUVerifyUpdateBeforeExtraction=False)))
    update_id = "update" + uuid.uuid4().hex
    bundled_update = plugin(update_id, "2.9", update=feed)
    new_update = plugin(update_id, "2.10", update=feed, schemaVersion=2)
    old = tool("inspect", bundled_update)
    new = tool("inspect", new_update)
    included.mkdir()
    shutil.copytree(bundled_update, included / (old["sha256"] + ".mfxplugin"))
    receipt = {key: old[key] for key in ("id", "modelID", "sha256")}
    (included / "active.json").write_text(json.dumps(dict(version=1, plugins=[receipt])))
    archive = web / "new.zip"
    subprocess.run(["zip", "-qr", archive, new_update.name], cwd=tmp, check=True)
    signature = subprocess.check_output([tmp / "sign_update", "--ed-key-file", "-", archive],
                                        input=private + "\n", text=True).strip()
    def serve(sig, origin=base, name="new.zip"):
        (web / "feed.xml").write_text(f"""<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
        <channel><title>Plugin</title><item><title>2.10</title><sparkle:version>2.10</sparkle:version>
        <enclosure url="{origin}/{name}" {sig} type="application/octet-stream"/></item></channel></rss>""")
    # Untrusted network archives must stay inside private staging.
    for i, path in enumerate(["../escaped", "a.mfxplugin/Contents/../../escaped", "/absolute", "other.txt"]):
        bad = tmp / f"unsafe-{i}.zip"
        with zipfile.ZipFile(bad, "w") as z:
            z.writestr(path, "test")
        tool("unpack", bad, tmp / f"out-{i}", error="invalid")
        assert not (tmp / "escaped").exists()
    link = zipfile.ZipInfo("a.mfxplugin/Contents/link")
    link.external_attr = 0o120777 << 16
    with zipfile.ZipFile(tmp / "link.zip", "w") as z:
        z.writestr(link, "../../escaped")
    tool("unpack", tmp / "link.zip", tmp / "out-link", error="invalid")
    try:
        serve(signature)
        subprocess.run([binary, "--discover", contents, base + "/feed.xml", new["sha256"], archive], check=True, timeout=40)
        tool("remove", provider, new["id"], new["sha256"])
        tool("restore", provider)
        for mode in ("invalid", "origin", "manual", "scheduled", "cancel", "recovery"):
            serve(signature.replace('edSignature="', 'edSignature="AA') if mode == "invalid" else signature,
                  "https://fork.invalid" if mode == "origin" else base)
            subprocess.run([binary, "--updates", contents, new_update, mode], check=True, timeout=40)
            if mode in ("manual", "scheduled"):
                tool("seed", provider)
                assert tool("list", provider)[0]["sha256"] == new["sha256"]
                tool("remove", provider, new["id"], new["sha256"])
                tool("restore", provider)
        # The same updater installs frame generators.
        generator_id = "org.example.generator" + uuid.uuid4().hex
        media = tmp / "generators"
        shipped, newer = (generator(generator_id, version, folder, feed) for version, folder in
                          (("2.9", media), ("2.10", tmp / "newer")))
        archive = web / "generator.zip"
        subprocess.run(["zip", "-qr", archive, newer.name], cwd=newer.parent, check=True)
        signature = subprocess.check_output([tmp / "sign_update", "--ed-key-file", "-", archive],
                                            input=private + "\n", text=True).strip()
        for mode in ("invalid", "origin", "manual", "scheduled"):
            serve(signature.replace('edSignature="', 'edSignature="AA') if mode == "invalid" else signature,
                  "https://fork.invalid" if mode == "origin" else base, archive.name)
            subprocess.run([binary, "--generator-updates", media, mode, tmp], check=True, timeout=40)
    finally:
        server.shutdown()
        server.server_close()
    tool("update", provider, new_update, new["sha256"], old["sha256"], error="changed")
    tool("remove", provider, new["id"], new["sha256"])
    tool("seed", provider)
    assert not tool("list", provider)
    shutil.rmtree(included)
    tool("update", provider, new_update, new["sha256"], old["sha256"], error="changed")
    assert tool("list", provider) == []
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
        newer = plugin("a", "2", weights=[WEIGHT], schemaVersion=2)
        def attributes(path):
            return subprocess.check_output(["xattr", path], text=True).splitlines()

        quarantine = "com.apple.quarantine"
        paths = [Path("."), Path("Contents/MacOS/Test")]
        for path in paths:
            subprocess.check_call(["xattr", "-w", quarantine, "0083;67890123;AirDrop;", newer / path])
        subprocess.check_call(["xattr", "-w", "org.example.metadata", "keep", newer])
        tool("install", provider, newer, first["sha256"], error="changed")
        update = tool("inspect", newer)
        tool("install-file", provider, newer, update["sha256"], "", error="changed")
        tool("install-file", provider, newer, update["sha256"], first["sha256"])
        installed = store / (update["sha256"] + ".mfxplugin")
        assert subprocess.check_output(["xattr", "-p", "org.example.metadata", installed]).strip() == b"keep"
        for path in paths:
            assert quarantine in attributes(newer / path)
            assert quarantine not in attributes(installed / path)
            subprocess.check_call(["xattr", "-w", quarantine, "0083;67890123;AirDrop;", installed / path])
        tool("install-file", provider, newer, update["sha256"], first["sha256"], error="changed")
        assert quarantine in attributes(installed)
        tool("install-file", provider, newer, update["sha256"], update["sha256"])
        assert all(quarantine not in attributes(installed / path) for path in paths)
        old_bundle = store / (first["sha256"] + ".mfxplugin")
        tool("cleanup", provider)
        assert old_bundle.is_dir()
        tool("remove", provider, first["id"], first["sha256"], error="changed")
        game("model.b=1 model.a=2 ")
        target.unlink()
        game("model.b=1 ", ["a"])
        live.stdin.write("\n")
        live.stdin.flush()
        assert live.stdout.readline() == before and live.wait(timeout=10) == 0
    print("Update retained the running catalog, code, resources and weight snapshot")

    # Simulate a reboot by editing only this private fixture's publication ID.
    index = store / "active.json"
    def prior_boot():
        data = json.loads(index.read_text())
        data["bootSession"] = str(uuid.uuid4())
        index.write_text(json.dumps(data))

    baseline = json.loads(index.read_text())
    uuid.UUID(baseline.pop("bootSession"))
    index.write_text(json.dumps(baseline))
    tool("cleanup", provider)
    assert old_bundle.is_dir() and json.loads(index.read_text())["bootSession"]
    active_bundle = store / (update["sha256"] + ".mfxplugin")
    unknown = store / ("a" * 64 + ".mfxplugin")
    unknown.mkdir()
    linked_bundle = store / ("b" * 64 + ".mfxplugin")
    linked_bundle.symlink_to(active_bundle, target_is_directory=True)
    prior_boot()
    tool("cleanup", provider)
    assert not old_bundle.exists() and active_bundle.is_dir()
    assert linked_bundle.is_symlink() and unknown.is_dir()
    linked_bundle.unlink()
    unknown.rmdir()
    # A replacement made before the first cleanup after reboot must not
    # make the just-retired version eligible for collection this boot.
    prior_boot()
    install(a)
    tool("cleanup", provider)
    assert active_bundle.is_dir() and old_bundle.is_dir()
    install(newer)
    prior_boot()
    tool("cleanup", provider)
    assert not old_bundle.exists() and active_bundle.is_dir()
    print("Reboot cleanup preserved active, reactivated, same-boot and unknown files")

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
        assert len(z.namelist()) == 4
        assert {"org.test.source/" + filename, model + "/" + filename,
                "org.test.source/blur-seven-vicious-e8b1abaa3394c9e1-" + other} <= set(z.namelist())
        assert z.read(next(n for n in z.namelist() if n.endswith(digest))) == extra
        assert z.read(model + "/" + filename) == b"test"
    target.unlink()
    (target.parent / ("blur-seven-vicious-" + other)).unlink()
    for path in partial_dir.iterdir():
        path.unlink()
    tool("remove", provider, partial["id"], partial["sha256"])
    partial_dir.rmdir()
    # A restore only needs the archive. Even a provider with zero plugins works.
    empty = tmp / "empty"
    empty.mkdir()
    (empty / "manifest.json").write_text('{"id":"org.example.empty"}')
    assert tool("weight-list", empty)["weights"] == []
    tool("weight-import", empty, staging / "set.zip")
    assert sorted(p.read_bytes() for p in partial_dir.iterdir()) == [extra, b"test"]
    assert tool("weight-list", empty)["weights"] == []
    # A full backup works before any plugin is installed. Skip invalid files,
    # duplicate aliases and links masquerading as model directories.
    unused = tmp / "empty-export"
    unused.mkdir()
    tool("weight-export", empty, unused, error="empty")
    alias = target.with_name(SHA)
    alias.write_bytes(b"test")
    bogus = target.parent / hashlib.sha256(b"absent").hexdigest()
    bogus.write_bytes(b"corrupt")
    linked = target.parent.parent / "org.example.link"
    linked.symlink_to(target.parent, target_is_directory=True)
    backup = tmp / "complete-export"
    backup.mkdir()
    tool("weight-export-all", empty, backup)
    with zipfile.ZipFile(staging / "set.zip") as original, zipfile.ZipFile(backup / "set.zip") as copy:
        assert sorted(original.namelist()) == sorted(copy.namelist())
        for path in original.namelist():
            assert original.read(path) == copy.read(path)
    linked.unlink()
    bogus.unlink()
    alias.unlink()
    later = install(plugin("later", weights=[dict(WEIGHT, modelID=model)]))
    assert not later["missing"]
    tool("remove", provider, later["id"], later["sha256"])
    invalid = tmp / "invalid.weightset"
    with zipfile.ZipFile(invalid, "w") as z:
        for path in ["../", "/abs/", "system/", "bad/sub/", "strange name/"]:
            z.writestr(path + filename, b"test")
        z.writestr("wrong/" + filename, b"nope")
        z.writestr("badmarker/" + filename.replace("49d6", "49d7"), b"test")
        z.writestr("wrongwords/" + filename.replace("panel", "pencil"), b"test")
        z.writestr("unrelated/" + filename, b"test")
    tool("weights", provider, second["sha256"], invalid, error="weight")
    assert not (target.parent.parent / "unrelated").exists()
    tool("weight-import", empty, invalid)
    assert (target.parent.parent / "unrelated" / filename).read_bytes() == b"test"
    assert not (target.parent.parent.parent / filename).exists()
    for path in ["abs", "system", "bad", "strange name", "wrong", "badmarker", "wrongwords"]:
        assert not (target.parent.parent / path).exists()
    assert target.read_bytes() == b"test"
    assert len(list(target.parent.iterdir())) == 2 and not (tmp / "escape").exists()
    game("model.b=1 model.a=2 model.set=1 ")
    tool("remove", provider, second["id"], second["sha256"])
    assert target.exists() and (target.parent / ("blur-seven-vicious-e8b1abaa3394c9e1-" + other)).exists()
    target.unlink()
    # An unrelated catalog must never populate the manager or authorize an import.
    (provider / "WeightCatalog.json").write_text('{"unused": {"key": {}}}')
    before = tool("weight-list", provider)["weights"]
    model = "org.example.external"
    blobs = [bytes(range(128)), bytes(reversed(range(100)))]
    def requirement(data):
        marker = 0
        for byte in data[:64]:
            marker = (marker * 1000003 + byte) % (1 << 64)
        return dict(modelID=model, bytes=len(data), sha256=hashlib.sha256(data).hexdigest(),
                    fingerprint=f"{marker:016x}")

    sample = tmp / "relocated.dll"
    prefix = b"MZ" + blobs[0][:64] + bytes(64)
    sample.write_bytes(prefix + blobs[1] + b"gap" + blobs[0])
    tool("weight-import", provider, sample, error="dll" if any(f.get("fingerprint") for f in before) else "dllPlugins")
    required = [requirement(data) for data in blobs]
    hints = {model: dict(builds=[dict(filename="Engine"), dict(filename="models-*-v?.bin")])}
    first = install(plugin("custom", weights=required, dllSources=hints))
    shared = install(plugin("shared", weights=required))
    def external():
        return [f for f in tool("weight-list", provider)["weights"] if f["modelID"] == model]
    assert len(external()) == 2 and not any(f["available"] for f in external())
    folder = target.parent.parent / model
    partial_dll = tmp / "partial.dll"
    partial_dll.write_bytes(prefix + blobs[1] + blobs[0][:-1])
    tool("weight-import", provider, partial_dll, error="dll")
    assert not folder.exists()
    # A non-PE container needs a matching basename. Its contents still have to verify.
    payload = b"header" + blobs[1] + b"gap" + blobs[0]
    for name in ("other.bin", "models-test-v12.bin", "MyEngine", "Engine.bak"):
        candidate = tmp / name
        candidate.write_bytes(payload)
        tool("weight-import", provider, candidate, error="weight")
    candidate = tmp / "Models-test-V2.BIN"
    candidate.write_bytes(payload[:-1] + b"!")
    tool("weight-import", provider, candidate, error="weight")
    assert not folder.exists()
    candidate.write_bytes(payload)
    with candidate.open("rb") as selected:
        candidate.unlink()
        subprocess.run([tmp / "manager", "weight-import-file", provider, candidate.name], stdin=selected, check=True)
    assert all(f["available"] for f in external())
    for file in external():
        (folder / file["filename"]).unlink()
    candidate.write_bytes(blobs[0])
    tool("weight-import", provider, candidate)
    assert sum(f["available"] for f in external()) == 1
    engine = tmp / "ENGINE"
    engine.write_bytes(payload)
    tool("weights", provider, first["sha256"], engine)
    assert all(f["available"] for f in external())
    for file in external():
        (folder / file["filename"]).unlink()
    # The app can hand the helper an open file even if its path disappears.
    with sample.open("rb") as selected:
        sample.unlink()
        subprocess.run([tmp / "manager", "weight-import-dll", provider], stdin=selected, check=True)
    sample.write_bytes(prefix + blobs[1] + b"gap" + blobs[0])
    tool("weight-import", provider, sample)
    assert all(f["available"] for f in external())
    assert {(folder / f["filename"]).read_bytes() for f in external()} == set(blobs)
    tool("remove", provider, first["id"], first["sha256"])
    assert len(external()) == 2
    tool("remove", provider, shared["id"], shared["sha256"])
    assert tool("weight-list", provider)["weights"] == before and len(list(folder.iterdir())) == 2

    malformed = plugin("hints", weights=[WEIGHT], dllSources={"org.test.source": dict(
        source=42, builds=[None, dict(filename="../bad.dll"), dict(filename="valid.dll", sha256="bad")])})
    assert tool("inspect", malformed)["dllSources"] == {"org.test.source": {"builds": [{"filename": "valid.dll"}]}}
    assert "dllSources" not in tool("inspect", plugin("legacy", weights=[WEIGHT], dllSources=42))
    full = "mfx.amd.fsr.4.1.1"
    if dll := os.environ.get("TEST_FSR_FULL_DLL"):
        files = [ROOT / "third_party/fsr411" / f"initializers{suffix}.bin" for suffix in ("", "-ultraperformance")]
        row = install(plugin("full", weights=[dict(requirement(f.read_bytes()), modelID=full) for f in files]))
        tool("weight-import", provider, dll)
        assert {p.read_bytes() for p in (target.parent.parent / full).iterdir()} == {p.read_bytes() for p in files}
        tool("remove", provider, row["id"], row["sha256"])
    bad = tmp / "truncated.dll"
    bad.write_bytes(b"MZ" + bytes(14) + bytes.fromhex("00000800") + bytes(12) + bytes.fromhex("85e8eabc") + bytes(30000))
    tool("weight-import", provider, bad, error="dll")

    (provider / "WeightCatalog.json").unlink()
    print("Verified single files and ZIP weight sets, conflicts, link safety and removal")

    manual = install(plugin("manual"))
    moved = plugin("manual", "2", model="model.revised")
    digest = tool("inspect", moved)["sha256"]
    tool("install-file", provider, moved, digest, manual["sha256"])
    assert any(row["id"] == manual["id"] and row["modelID"] == "model.revised"
               for row in tool("list", provider))
    conflict = plugin("manual", "3", model="model.b")
    tool("install-file", provider, conflict, tool("inspect", conflict)["sha256"], digest, error="duplicate")
    tool("remove", provider, manual["id"], digest)
    tool("install-file", provider, moved, digest, digest, error="changed")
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
    for key, invalid in [("schema0", dict(schemaVersion=0)), ("schema3", dict(schemaVersion=3)),
                         ("schemaBool", dict(schemaVersion=True)), ("schemaFloat", dict(schemaVersion=2.0)),
                         ("schemaString", dict(schemaVersion="2")), ("abi2", dict(schemaVersion=2, abi=2)),
                         ("flag", dict(experimental=1)), ("stringflag", dict(experimental="false")),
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
    tool("cleanup", provider, error="catalog")
    game("")
    print("Rejected malformed bundles, bad signatures, incompatible models and invalid plugin tables")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="fsr4-plugins-") as scratch:
        check(Path(scratch).resolve())
