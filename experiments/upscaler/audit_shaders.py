"""Inventory known FSR 4.1.1/4.1.2 coefficient layouts in packaged shader resources.

Read-only diagnostic for the spike, not a proof that arbitrary shaders are weight-free.
Run with the Plugins directory and optionally the MFXSwitch weights/sha256 directory.
"""
# SPDX-License-Identifier: MIT
import argparse
from collections import Counter
import hashlib
import json
from pathlib import Path
import re
import struct


def full_tables(data):
    # Source order groups four output channels together for each tap or input block.
    tables = {}
    for stage, start, width in [(1, 1152, 16), (2, 4864, 16), (4, 10752, 32),
                                (5, 17664, 32), (10, 107008, 32), (12, 123008, 16)]:
        conv = b''.join(data[p:p+64] for group in range(4) for tap in range(9)
                        for p in [start + group*64 + tap*256])
        point = bytearray()
        for offset, inputs, outputs in [(start+2432, width, 2*width),
                                         (start+2432+2*width*width+8*width, 2*width, width)]:
            for group in range(0, outputs, 4):
                for block in range(0, inputs, 16):
                    for channel in range(group, group+4):
                        pos = offset + channel*inputs + block
                        point.extend(data[pos:pos+16])
        tables[f'pass{stage}'] = conv + point
    # CT2D swaps recurrent and filter groups. MPP transposes the resulting matrix.
    w = bytes(data[130432 + (i ^ 64)] for i in range(512))
    b = (data[130960:130976] + data[130944:130960]) * 4
    for stage in ('post', 'post_direct', 'post_dense', 'post_rcas_history'):
        tables[stage] = w + b
    tables['post_mpp'] = b + b''.join(w[i::16] for i in range(16))
    return tables


def lite_matches(source, data):
    # Check packed uint arrays, unrolled dot products, widened float4s and biases.
    for body in re.findall(r'^constant spvUnsafeArray<uint, .*?\{ (.*?) \}', source, re.M):
        words = b''.join(struct.pack('<I', int(x)) for x in re.findall(r'(\d+)u', body))
        if words and words in data:
            yield 'uint array'
    literals = re.findall(r'as_type<char4>\((\d+)u\)', source)
    if literals:
        row = b''.join(struct.pack('<I', int(x)) for x in literals)
        # Dot terms appear right to left within each 16- or 32-byte row.
        expected = b''.join(data[i:i+4] for start, stride in [(3584, 16), (4224, 32)]
                            for pos in range(start, start+512, stride)
                            for i in reversed(range(pos, pos+stride, 4)))
        if row == expected:
            yield 'dot products'
    for body in re.findall(r'^constant spvUnsafeArray<float4, .*?\{ (.*?) \}', source, re.M):
        values = re.findall(r'-?\d+', body.replace('float4', ''))
        if bytes(int(x) & 255 for x in values) == data[26752:27264]:
            yield 'float4 weights'
    for i in (27264, 27280):
        bias = ', '.join(map(str, struct.unpack_from('<4i', data, i)))
        if f'int4({bias})' in source:
            yield 'int4 bias'


def audit(plugin, store):
    resources = plugin / 'Contents/Resources'
    manifest = json.loads((resources / 'manifest.json').read_text())
    weights = {}
    for name, entry in manifest['weights'].items():
        digest = entry['sha256']
        data = (store / manifest['derivedFrom'] / digest).read_bytes()
        if hashlib.sha256(data).hexdigest() != digest:
            raise ValueError(f'Invalid initializer {digest}')
        weights['ultraperformance' in name] = data
    counts = Counter()
    # Look for unexpected literal vectors and packed words outside known stages.
    # Exclude short patterns that also occur in geometry and bit masks.
    for path in resources.rglob('*.metal'):
        source = path.read_text()
        if (manifest['derivedFrom'] == 'mfx.amd.fsr.4.1.2' and path.stem in
                          ('pass1', 'pass2', 'post', 'post_tile', 'post_tile_inline')):
            continue
        for literal in re.findall(r'(?<![.\w])(-?\d{7,})u?\b', source):
            word = struct.pack('<I', int(literal) & 0xffffffff)
            if len(set(word)) == 4 and any(word in init for init in weights.values()):
                print('Review possible packed word in', path)
                break
        if re.search(r'^constant .*?=.{300,}', source, re.M):
            print('Review large constant in', path)
    configs = list((resources / 'Graphs').glob('*/bindings.json'))
    if not configs:
        raise ValueError(f'No graph configurations in {plugin}')
    for path in configs:
        spec = json.loads(path.read_text())
        lite = spec['version'] == '4.1.2'
        data = weights['_up1_' in path.parent.name if lite else bool(spec['ultra_performance'])]
        if lite and spec['initializer_sha256'] != hashlib.sha256(data).hexdigest():
            raise ValueError(f'Unexpected preset in {path}')
        tables = {} if lite else full_tables(data)
        for f in path.parent.glob('*.bin'):
            stage = f.name.removesuffix('.tables.bin')
            if f.read_bytes() != tables.get(stage):
                raise ValueError(f'Unclassified binary {f}')
            counts[(f.name, 'binary table')] += 1
        for f in path.parent.glob('*.metal'):
            if lite:
                matches = Counter(lite_matches(f.read_text(), data))
                if matches:
                    counts[(f.name, ', '.join(f'{n} {k}' for k, n in matches.items()))] += 1
    print(plugin.name, len(configs), 'graphs,', sum(counts.values()), 'files with known coefficients')
    for (name, kind), count in sorted(counts.items()):
        print(f'{count:3} {name} ({kind})')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('plugins', type=Path)
    parser.add_argument('--store', type=Path, default=Path('/Library/Application Support/MFXSwitch/weights/sha256'))
    args = parser.parse_args()
    for model in ('FullRG', 'LiteRG'):
        audit(args.plugins / (model + '.mfxplugin'), args.store)
