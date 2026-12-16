# MFXSwitch Weights

MFXSwitch Weights defines a standard for sharing model weights across implementations of well-known upscalers. Players can add weights once and reuse them across compatible versions and forks, including those maintained by other developers.

## macOS storage

On macOS, store each model’s weights in a folder named after its well-known model ID. No registry entry or local manifest is required.

Use a real directory for each model. Name each weight file or final symlink
`word1-word2-word3-<sha256>` without an extension. The three words help people
recognize files in Finder. Always compare the full digest to establish identity.

## BIP39-SHA filenames

1. Compute SHA-256 over the file bytes once. Encode all 32 bytes as 64 lowercase hexadecimal characters.
2. Read the first 33 digest bits from left to right, most significant bit first. Split them into three consecutive 11-bit unsigned integers.
3. Use each as a zero-based index into the [BIP39 English list](https://github.com/bitcoin/bips/blob/master/bip-0039/english.txt). Join the three lowercase words and the entire hex digest with ASCII hyphens.

The prefix uses only the BIP39 word list and bit ordering. No mnemonic checksum or seed derivation is needed. For example, 32 zero bits followed by a one bit give indices 0, 0, 1 and the prefix `abandon-abandon-ability-`.

Run `python3 tools/weight_name.py FILE` or `python3 tools/weight_name.py --sha256 DIGEST` offline to print the filename. The [JSON catalog](mfxswitch_weights.json) maps each model ID to these filenames. Each record gives `bytes`, `sha256` and an optional descriptive `name`. Never use the descriptive name to locate shared weights.

```text
/Library/Application Support/MFXSwitch/weights/sha256/
├── mfx.amd.fsr.4.1.1/
│   ├── pipe-increase-episode-a54e552ff69a3f7199861417f7ae461d1f67f636ab532c6ec9d8ea5d2963735a  # initializers.bin
│   └── detail-blood-brick-3c42fc6eabfa9b5b1e489df0e9b2f58e3f9fa22048c584f6839bb27d32a0640e  # initializers-ultraperformance.bin
├── mfx.amd.fsr.4.1.2/
│   ├── entire-shadow-custom-4b9898da719dc2dca5dc45fd71dec5f80bdb9886a580fe3038af59efe637d55e  # initializers-lite.bin
│   └── era-rich-enter-4c57292d9963e82dec86134060eef0c2b66214cd1a31a9e9bc73739b5fe2d1d7  # initializers-lite-ultraperformance.bin
└── mfx.nvidia.dlss-sr.310.7.0.preset-e/
    ├── clock-drop-myth-2b686e4a342f811c1a7b1f91f33616411c9800ea5b932b25bbe331f8fa1b0626  # body.bin
    └── camp-focus-again-20cb44128c9aebdd8cdf3ef05f9b9aee70806fae291435276c19f1f67398b99f  # head.bin
```

### NVIDIA DLSS Super Resolution Preset E

The `mfx.nvidia.dlss-sr.310.7.0.preset-e` entries identify the packed FP16 files used by
[DLSS3-MFXSwitch](https://github.com/mfxswitch/dlss3-mfxplugin).
They were prepared from NGX 310.7.0. The digests cover the converted CNN
layers and biases (`body.bin`) and reconstruction head (`head.bin`).
They do not identify a DLL or imply compatibility with other DLSS revisions.
Import both files locally using their catalog digests.

## Reading weights

Use the model ID, byte count and digest your implementation expects. Try a local resource first if you have one. For a shared resource, open the complete path to the BIP39–SHA filename in one operation, following the final symlink. Do not require directory enumeration, a successful parent directory open or a separate readability check. The [reference reader](../src/common/mfxswitch_weights.h) accepts both regular files and links.

Check the open descriptor for a regular file and the expected size. Read at most that size and verify the SHA-256 of the bytes you will use. Keep those verified bytes rather than reopening the path. Treat missing, inaccessible, broken or mismatched entries as unavailable. Readers leave the store unchanged. If opening the new path returns ENOENT, try the legacy bare SHA-256 filename in the same model directory with the same validation. Never substitute a legacy file for an opened file that failed verification.

## Installing shared weights

Use the [machine-wide registry directory](MFXSWITCH_REGISTRY.md#machine-wide-access). All accounts share this store. FSR4Mac verifies and copies the Full and Lite common and Ultra Performance initializers on first launch by an administrator. Regular files remain available when the supplying app moves or is removed.

Use the new names for new files, including root entries in ZIP weight sets. Importers should also accept legacy bare digest members. Keep existing plain SHA-256 files for older readers. Publish complete entries atomically. Reuse matching files and valid links. Report conflicts without overwriting them. Never write through a symlink. Keep the files readable by all accounts and restrict changes to administrators.

On macOS 27, a sandboxed test game could read regular files under `/Library/Application Support/`. Access to a provider does not guarantee access to every weight or symlink target. Treat inaccessible weights as unavailable. iOS games use packaged resources and never consult this store.
