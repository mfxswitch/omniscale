#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Print MFXSwitch weight filenames from files or lowercase SHA-256 values."""
import argparse
import hashlib
from pathlib import Path
import re

WORDS = re.findall(r'"([a-z]+)"', (Path(__file__).resolve().parents[1] /
                   "src/common/bip39_english.inc").read_text(encoding="utf-8"))


def weight_name(digest):
    if not re.fullmatch("[0-9a-f]{64}", digest):
        raise ValueError("Expected a lowercase SHA-256 digest")
    first33 = int(digest[:9], 16) >> 3
    words = [WORDS[(first33 >> shift) & 2047] for shift in (22, 11, 0)]
    return "-".join([*words, digest])


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sha256", action="store_true", help="inputs are digests instead of paths")
    parser.add_argument("inputs", nargs="+")
    args = parser.parse_args()
    for item in args.inputs:
        if args.sha256:
            digest = item
        else:
            sha = hashlib.sha256()
            with open(item, "rb") as source:
                for block in iter(lambda: source.read(1024 * 1024), b""):
                    sha.update(block)
            digest = sha.hexdigest()
        try:
            print(weight_name(digest))
        except ValueError as error:
            parser.error(str(error))
