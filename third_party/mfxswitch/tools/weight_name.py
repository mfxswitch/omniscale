#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Print MFXSwitch weight filenames from files or digest/fingerprint pairs."""
import argparse
import hashlib
from pathlib import Path
import re

WORDS = re.findall(r'"([a-z]+)"', (Path(__file__).resolve().parents[1] /
                   "src/common/bip39_english.inc").read_text(encoding="utf-8"))


def fingerprint(data):
    value = 0
    for byte in data[:64]:
        value = (value * 1000003 + byte) & ((1 << 64) - 1)
    return f"{value:016x}"


def weight_name(digest, marker):
    if not re.fullmatch("[0-9a-f]{16}", marker):
        raise ValueError("Expected a 16-digit lowercase hexadecimal fingerprint")
    if not re.fullmatch("[0-9a-f]{64}", digest):
        raise ValueError("Expected a lowercase SHA-256 digest")
    first33 = int(digest[:9], 16) >> 3
    words = [WORDS[(first33 >> shift) & 2047] for shift in (22, 11, 0)]
    return "-".join([*words, marker, digest])


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sha256", action="store_true", help="inputs are digests instead of paths")
    parser.add_argument("--fingerprint", help="rolling fingerprint for a single --sha256 digest")
    parser.add_argument("inputs", nargs="+")
    args = parser.parse_args()
    if args.sha256 != (args.fingerprint is not None) or (args.sha256 and len(args.inputs) != 1):
        parser.error("Supply a file path or one --sha256 digest with --fingerprint HEX")
    for item in args.inputs:
        if args.sha256:
            digest, marker = item, args.fingerprint
        else:
            sha = hashlib.sha256()
            with open(item, "rb") as source:
                prefix = source.read(64)
                marker = fingerprint(prefix)
                sha.update(prefix)
                for block in iter(lambda: source.read(1024 * 1024), b""):
                    sha.update(block)
            digest = sha.hexdigest()
        try:
            print(weight_name(digest, marker))
        except ValueError as error:
            parser.error(str(error))
