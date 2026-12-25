"""Bundle the offline converter from a Homebrew CPython and SPIRV-Cross."""
from pathlib import Path
import shutil
import subprocess
import sys
import sysconfig
import zipfile

HERE = Path(__file__).resolve().parent


def package(contents):
    if sys.version_info < (3, 14):
        raise RuntimeError("Build OmniScale with Homebrew Python 3.14+ (compression.zstd)")
    resources = contents / "Resources/ANR"
    helpers = contents / "Helpers"
    frameworks = contents / "Frameworks"
    resources.mkdir()
    stdlib = Path(sysconfig.get_path("stdlib"))
    python = stdlib.parents[1] / "Python"
    cross = Path(shutil.which("spirv-cross") or "/opt/homebrew/bin/spirv-cross").resolve()
    zstd = Path("/opt/homebrew/opt/zstd")
    for name in ("prepare", "anr_nrx", "opt_msl", "opt_gather", "opt_final_trust", "opt_fusion"):
        shutil.copyfile(HERE.parent / "anr" / (name + ".py"), resources / (name + ".py"))
    for name, license_path in (("Python", stdlib / "LICENSE.txt"), ("Zstd", zstd / "LICENSE"),
                               ("SPIRV-Cross", cross.parents[1] / "LICENSE")):
        shutil.copyfile(license_path, resources / (name + "-LICENSE.txt"))

    with zipfile.ZipFile(resources / "stdlib.zip", "w", zipfile.ZIP_DEFLATED) as archive:
        for path in sorted(stdlib.rglob("*.py")):
            relative = path.relative_to(stdlib)
            if len(relative.parts) == 1 or relative.parts[0] in {
                "encodings", "importlib", "collections", "concurrent", "compression",
                "json", "logging", "re", "string", "zipfile", "pathlib", "urllib", "zipimport"
            }:
                archive.write(path, str(relative))

    def seal(path):
        for line in subprocess.check_output(["otool", "-L", path], text=True).splitlines()[1:]:
            if not line.strip().startswith(("/System/", "/usr/lib/", "@loader_path/", "@executable_path/")):
                raise RuntimeError(f"External dependency in {path}: {line}")
        subprocess.check_call(["codesign", "-f", "-s", "-", path])

    shutil.copy2(cross, helpers / "spirv-cross")
    seal(helpers / "spirv-cross")
    for source, name in ((python, "libANRPython.dylib"), (zstd / "lib/libzstd.1.dylib", "libzstd.1.dylib")):
        target = frameworks / name
        shutil.copy2(source, target)
        target.chmod(0o755)
        subprocess.check_call(["install_name_tool", "-id", "@executable_path/../Frameworks/" + name, target])
        seal(target)

    # hashlib falls back to CPython's built-in hash implementations without OpenSSL.
    modules = set("""_bisect _blake2 _heapq _interpreters _json _math_integer _md5 _posixsubprocess
                     _queue _random _sha1 _sha2 _sha3 _struct _zstd binascii fcntl grp math select zlib""".split())
    for source in sorted((stdlib / "lib-dynload").glob("*.so")):
        if source.name.split(".")[0] not in modules:
            continue
        target = frameworks / source.name
        shutil.copy2(source, target)
        target.chmod(0o755)
        if source.name.startswith("_zstd."):
            subprocess.check_call(["install_name_tool", "-change", str(zstd / "lib/libzstd.1.dylib"),
                                   "@loader_path/libzstd.1.dylib", target])
        seal(target)
    helper = helpers / "ANRConvert"
    subprocess.check_call(["xcrun", "clang", "-arch", "arm64", "-O2", "-fobjc-arc", "-framework", "Foundation",
                           "-I", sysconfig.get_path("include"), HERE / "ANRConvert.m", frameworks / "libANRPython.dylib",
                           "-o", helper])
    seal(helper)
