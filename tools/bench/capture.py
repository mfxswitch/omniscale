#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Read an OmniScale temporal input capture one frame at a time."""
import argparse
import json
import os
import struct

HEADER = struct.Struct("<8sIIQQ")
PLANES = {"color", "depth", "motion", "reactiveMask", "exposure"}


def frames(path):
    """Yield (metadata, named texture byte views) in encode order."""
    with open(path, "rb") as source:
        def read(length):
            data = source.read(length)
            if len(data) != length:
                raise ValueError("Incomplete capture")
            return data

        magic, status, count, size, _ = HEADER.unpack(read(HEADER.size))
        if (magic != b"OMNICAP1" or status > 4 or not 1 <= count <= 150
                or size != os.fstat(source.fileno()).st_size or size > 2_000_000_000):
            raise ValueError("Invalid capture header or size")
        for _ in range(count):
            length, = struct.unpack("<I", read(4))
            if length > 65536:
                raise ValueError("Invalid metadata length")
            meta = json.loads(read(length))
            planes = meta["textures"]
            if not {"color", "depth", "motion"} <= planes.keys() <= PLANES:
                raise ValueError("Unexpected texture set")
            n = meta["payloadBytes"]
            if not 0 < n <= min(512 << 20, size - source.tell()):
                raise ValueError("Invalid frame size")
            payload = memoryview(read(n))
            textures = {}
            for name, info in planes.items():
                start = info["offset"]
                end = start + info["height"] * info["bytesPerRow"]
                if not 0 <= start < end <= n:
                    raise ValueError("Invalid texture extent")
                textures[name] = payload[start:end]
            yield meta, textures
        if source.tell() != size:
            raise ValueError("Unexpected trailing data")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("capture")
    for index, (meta, textures) in enumerate(frames(parser.parse_args().capture)):
        print(index, meta["timeNs"], "reset" if meta["reset"] else "-", *textures)
