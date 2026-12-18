# MFXSwitch Weights

MFXSwitch Weights defines a standard for sharing model weights across implementations of well-known upscalers. Players can add weights once and reuse them across compatible versions and forks, including those maintained by other developers.

## macOS storage

On macOS, store each model’s weights in a folder named after its well-known model ID. No registry entry or local manifest is required.

Use a real directory for each model. Name each weight file or final symlink
`word1-word2-word3-<fingerprint>-<sha256>` without an extension. The three words help people
recognize files in Finder. Always compare the full digest to establish identity.

## BIP39-SHA filenames

1. Compute SHA-256 over the file bytes once. Encode all 32 bytes as 64 lowercase hexadecimal characters.
2. Read the first 33 digest bits from left to right, most significant bit first. Split them into three consecutive 11-bit unsigned integers.
3. Use each as a zero-based index into the [BIP39 English list](https://github.com/bitcoin/bips/blob/master/bip-0039/english.txt). Keep the three lowercase words in order.
4. Compute the rolling fingerprint described below over the first 64 bytes of the installed file, or all bytes if shorter.
5. Join the three words, the 16-digit fingerprint and the entire 64-digit SHA-256 with ASCII hyphens.

The prefix uses only the BIP39 word list and bit ordering. No mnemonic checksum or seed derivation is needed. For example, 32 zero bits followed by a one bit give indices 0, 0, 1 and the prefix `abandon-abandon-ability-`.

### Rolling fingerprint

Read unsigned bytes in file order. Start with `h = 0`. For each byte `b`, compute
`h = (h * 1000003 + b) mod 2^64`. Format the result as exactly 16 lowercase
hexadecimal digits, most significant digit first, including leading zeros.
Do not pad short files. For example, the four ASCII bytes `test` produce
`49d6dac7d53cbed6`. The bytes 0 through 63 in ascending order produce
`cd7e5e8b9f108f20`. Appending bytes to that 64-byte sequence changes
the digest but leaves the fingerprint unchanged.

A scanner looking for a verbatim file of known length can roll a window of
`n = min(64, bytes)` bytes through a larger container. Precompute
`factor = 1000003^n mod 2^64`. For each one-byte advance, compute
`h = (h * 1000003 + incoming - outgoing * factor) mod 2^64`.
On a match, check that the entire candidate fits and verify its full SHA-256.
Continue scanning after a false match. Identical headers and fingerprint
collisions are allowed. Neither the fingerprint nor the three words establish identity.

For DLL-backed models, catalog each original tensor or weight file verbatim.
Compute its fingerprint and SHA-256 before conversion or reordering. Plugins
prepare their own runtime layouts in memory.

### Catalog and offline tools

Run `python3 tools/weight_name.py FILE` or, with both values already known,
`python3 tools/weight_name.py --sha256 DIGEST --fingerprint HEX`.
The [JSON catalog](mfxswitch_weights.json) maps each model ID to these filenames.
Each record gives `bytes`, `sha256`, `fingerprint` and an optional descriptive
`name`. Never use the descriptive name to locate shared weights. A digest alone
cannot supply a fingerprint without a catalog lookup.

```text
/Library/Application Support/MFXSwitch/weights/sha256/
├── mfx.amd.fsr.4.1.1/
│   ├── pipe-increase-episode-056009e9906edc52-a54e552ff69a3f7199861417f7ae461d1f67f636ab532c6ec9d8ea5d2963735a  # initializers.bin
│   └── detail-blood-brick-c50c122c9bc211ff-3c42fc6eabfa9b5b1e489df0e9b2f58e3f9fa22048c584f6839bb27d32a0640e  # initializers-ultraperformance.bin
├── mfx.amd.fsr.4.1.2/
│   ├── entire-shadow-custom-3ab7b680cac025fd-4b9898da719dc2dca5dc45fd71dec5f80bdb9886a580fe3038af59efe637d55e  # initializers-lite.bin
│   └── era-rich-enter-e2079488e6468028-4c57292d9963e82dec86134060eef0c2b66214cd1a31a9e9bc73739b5fe2d1d7  # initializers-lite-ultraperformance.bin
├── mfx.intel.xess.2.0.2.68/
│   └── snake-around-congress-fe9c7433d1c6f744-cd2184bc24e866b9fec40cfcde65ccaf73928d9a39ebd1efdbfffa6d528aec5f  # xess-xmx.bin
├── mfx.nvidia.dlss-sr.310.7.0.preset-e/
│   ├── oxygen-enrich-welcome-e33159e34bc40763-9e4963e5140807c4f32876b8d2f93bb58480a861d361e27472c25c245ba11df5  # layer00.weight.fp32
│   ├── destroy-divide-cluster-a7a4257ec445edb0-3c27fcb1c007ff794f53232e49743831fec8bc16dad6d47263e9870f2194b90d  # layer00.bias.fp32
│   ├── job-illegal-child-78f195f67679a964-780e209fd305dbce487e84281d17334dc07013052969b17a64c1cab95130448f  # layer01.weight.fp32
│   ├── neglect-clarify-window-64e062483b0cc602-94053fedcdfa5188d254ce8ba0c148003bb26a803aed0ff1c6fc3541359181c7  # layer01.bias.fp32
│   ├── cushion-cabbage-unfair-fa40d93ae5d734b4-3663f7b44b9d1ad37a0f91b0bd0df94a81dfcb1269ad68673a0b1e7e3bff4b54  # layer02.weight.fp32
│   ├── balance-opera-mimic-0fd76f75ef813bbb-11b36a3359707947921fe00d327e80704fda35033fa8a0a3fe765cf775703963  # layer02.bias.fp32
│   ├── mercy-brain-business-2d158e5262adf1e0-8b435c7c4e9774836d5fcc7ffe3b668888d2d29ca89e484bbc70af5b4473068f  # layer03.weight.fp32
│   ├── verb-supreme-essence-7858915d5076492c-f29b3d35798ec2f2b6469717dc7725ac02695dded9275d65ad0417647544c327  # layer03.bias.fp32
│   ├── galaxy-acoustic-host-107ba5e59a1c7397-5ee041b8291bd85d71ed79c519ba7dc0c965e19370d330b9b041c82e0134b86a  # layer04.weight.fp32
│   ├── admit-quote-run-55d39d9c65581c30-03b602f5496ad2a7000d82f1fb5c8c1b523e8c0a35106e91ff8ae737e4a45b74  # layer04.bias.fp32
│   ├── jar-faint-carry-dec19a8f688b49d8-774a3c8bf51eee0621e794eed8cc44d1f719b2c9814276abbeb49767065c7717  # layer05.weight.fp32
│   ├── ecology-diesel-napkin-12d607d2763d6b40-4607b24ba51a6a2aa680a8a862cc65d27e4fb15c7c5c75a719b24eaaf3508460  # layer05.bias.fp32
│   ├── garment-also-divorce-f0fbb1fa546038d8-5fe0e9000e640e6ca85905f3989f1d7602605c53aebb02b94d67c25c87641ba0  # layer06.weight.fp32
│   ├── flee-evil-banana-6e6f3f3bb836f9c6-58c9bc48907f0528248237ae9daad5e2fc4ba67691fd4ed2253bc276f1c84058  # layer06.bias.fp32
│   ├── table-sell-plug-271b3a9cca10e3d2-dcf86e9b44bf64458772ce20808ad69249a452d717297c1339d0451c870ef261  # layer07.weight.fp32
│   ├── parrot-twist-lend-4b31d296c1ef7dbd-a07d71ffec1cfcc58d8e3593cc6ffc60afb3c9e982df1de1820111e9468f9f42  # layer07.bias.fp32
│   ├── melody-wreck-nature-2237fc71e208d8de-8a9fc64dda961e36b0ac056e9ff986892b51cf9423a123b1da41d1ddc22c4e88  # layer08.weight.fp32
│   ├── monkey-balcony-since-a3cdc39ebf367fa9-8f223b24b103ade60cb7b2729ca3134be408d36ff4d6ab2db3f791cdbb78e004  # layer08.bias.fp32
│   ├── fossil-slogan-leg-1b437c817fc0e3d4-5bf97dfd0298893cc5c3e8bfc05b8b90634ae2dcf481fdb60ae7a39252f3f95f  # layer09.weight.fp32
│   ├── horse-stem-account-89bc6f24eeb7123d-6ddaa8060f741fc6587bc48ef92a1c0e5b0963ce9b6795187f1359d1d5429b6c  # layer09.bias.fp32
│   ├── invest-tired-conduct-61590e67c90c4002-75fc54bb78baa5b6366d94697258c88b675174e0c412a292fe8595b71ee08c1d  # layer10.weight.fp32
│   ├── utility-twice-soap-22a51d13a51a3b1a-f05d6b36fd1827034e0b0b69adc7c3cdef7d7dbc37cc2de8a022c884924fb027  # layer10.bias.fp32
│   ├── patch-network-whip-5eb7610184c8cdf2-a0d29be9a6edfb021ada0f7b22d440402f3761ed2f2a34232b3e89d882767a0e  # layer11.weight.fp32
│   ├── antenna-oxygen-vessel-60c653c04cc9ecc6-09d3cbcc0369fec353c3ffd84bc4c76a5aa67d34dfd3d0c9ac9b7d5f40378d8e  # layer11.bias.fp32
│   ├── reveal-case-skin-0b96a14fcd02ad68-b864672a3445724e20fc0ecd1d7b197f3633842154c57303c11d5558f9fa9429  # layer12.weight.fp32
│   ├── heavy-express-cabbage-887882532fc1db75-6a6a187e99f527b0040d49ade86092c0ad703cc0b6979d92cd6207ab7bbe6bff  # layer12.bias.fp32
│   ├── daughter-street-visa-fce0125e59313cfa-37dadfd2e4c41d493eadd73afb9673b8dd61cd237dc797b1f8cb4e1984dcc434  # layer13.weight.fp32
│   ├── ensure-illegal-silver-611cf2dd4cf9d018-4b4e23232ca8b758904c2432a7f33752b8d46576856472c097ff592ade1efd5b  # layer13.bias.fp32
│   ├── funny-dawn-magnet-6854b6d9d48a6cdd-5e26fe17bb50bc9ed7e17f14a0a5fc0bb32884494782e9436c7a5997a2e0a209  # layer14.weight.fp32
│   ├── venue-fortune-boring-0a90568b22b0cef5-f26b7067e65e8f14b8fd4626970aacb0867990c22cc4290c1adfc2b3017a469c  # layer14.bias.fp32
│   ├── lava-knife-excess-b072039def8c42bb-7dcf753a497521b21c019e0e94c24b04cc98c5d7e0d3f68d0a32ece54008bdfa  # layer15.weight.fp32
│   ├── defense-bulb-meat-b02568cf5a0414e6-3963be28128afd4604289b1df237ef897fdc983ec1db852c5578ab1360041765  # layer15.bias.fp32
│   ├── region-fire-shrimp-4932ec27d1623bb4-b48ae71cfeade0f711fa7f391065fe67ae9c7982d44cef88adf029abe4c0244f  # layer16.weight.fp32
│   └── carpet-blush-teach-dba16356d88718e7-22c3137a3844cfb719f67e4b2bef6e326e1aee056eac9491b4756b13eba709bf  # layer16.bias.fp32
└── mfx.nvidia.dlss-sr.310.8.0.preset-k/
    └── weekend-giggle-rent-5c09d1e158411663-f90c3ed97e346be6700fb2dde9e8342e285d6f87846bd24921d0c24ab0073491  # preset-k.tensors.base64
```

### Intel XeSS Super Resolution XMX

`mfx.intel.xess.2.0.2.68` identifies the XMX network in Intel XeSS SDK 3.0.2.
The reference `bin/libxess.dll` has version 2.0.2.68 and SHA-256
`251659dd84a3e84de67c886a4186e01f3eca49b00641906fe38bb6b807e5d5b7`.
Preserve the 291,744 bytes starting at file offset `0x355730` in this build.
This contiguous bank contains INT8 filters, FP32 biases and FP32 scales.
Verify the complete bank against the catalog before use. A plugin can
repack it for its compute backend at runtime. This entry excludes the
separate DP4a path.

### NVIDIA DLSS Super Resolution Preset E

The `mfx.nvidia.dlss-sr.310.7.0.preset-e` set contains 17 matrix and bias pairs
from `nvngx_dlss.dll` (3,805,472 bytes total). Each file is one contiguous
little-endian FP32 tensor without its container header. Layers 00–16 follow
inference order. Matrices use output, input, then spatial tap order.
The DLL can store tensors in a different order or at different offsets.
Check each full digest before importing the complete set.
The Metal plugin converts to FP16 and rearranges channels once at load time.

### NVIDIA DLSS Super Resolution Preset K
For `mfx.nvidia.dlss-sr.310.8.0.preset-k`, preserve the contiguous
4,325,996-byte tensor block from the 310.8.0.0 `nvngx_dlss.dll`
(SHA-256 `c85f971ce023c9f3492fc7455f0b01a24ba18ea39636407a846902c4360b0b7e`).
In this build it spans file offsets [`0x5612d0`, `0x98153c`).
Include all 134 Base64 strings with their original intervening zero
padding. Stop after the final encoded character. Verify the complete
block by digest. The plugin decodes and packs the tensors at activation.
The earlier GPU upload dumps are incompatible with this source format.

## Reading weights

Use the model ID, byte count and digest your implementation expects. Take the fingerprint from the catalog or plugin manifest. Try a local resource first if you have one. For a shared resource, open the complete path to the BIP39–SHA filename in one operation, following the final symlink. Do not require directory enumeration, a successful parent directory open or a separate readability check. The [reference reader](../src/common/mfxswitch_weights.h) accepts both regular files and links.

Check the open descriptor for a regular file and the expected size. Read at most that size and verify the SHA-256 of the bytes you will use. Keep those verified bytes rather than reopening the path. Treat missing, inaccessible, broken or mismatched entries as unavailable. Readers leave the store unchanged. On ENOENT, try `word1-word2-word3-<sha256>` and then the bare SHA-256 in the same directory. If no fingerprint is known, start with the first legacy name. Apply the same checks at each step and stop on any error other than ENOENT. Never substitute a legacy file for an opened file that failed verification.

## Installing shared weights

Use the [machine-wide registry directory](MFXSWITCH_REGISTRY.md#machine-wide-access). All accounts share this store. OmniScale verifies and copies the Full and Lite common and Ultra Performance initializers on first launch. Regular files remain available when the supplying app moves or is removed.

Use the new names for new files, including root entries in ZIP weight sets. Importers should also accept both legacy names. Preserve existing files for older readers. Publish complete entries atomically. Reuse matching files and valid links. Verify the incoming bytes against the expected size and SHA-256 before repairing an incorrect entry. Atomically replace the directory entry itself, never write through a symlink.

On macOS, create `weights/` and `weights/sha256/` with ownership `root:wheel` and mode `01777` so any account can create a model directory or stage a file. Use mode `0777` for the individual model directories and `0644` for weight files. Any account can replace or delete a weight regardless of who imported it. Treat the store as untrusted and verify the bytes on every load.

On macOS 27, a sandboxed test game could read regular files under `/Library/Application Support/`. Access to a provider does not guarantee access to every weight or symlink target. Treat inaccessible weights as unavailable. iOS games use packaged resources and never consult this store.
