# MFXSwitch Weights

MFXSwitch Weights defines a standard for sharing model weights across implementations of well-known upscalers. Players can add weights once and reuse them across compatible versions and forks, including those maintained by other developers.

## macOS storage

On macOS, store each model’s weights in a folder named after its well-known model ID. No registry entry or local manifest is required.

Use a real directory for each model. Name each entry with the SHA-256 digest of the weight bytes in lowercase hexadecimal, without a prefix or extension. An entry can be a regular file or a symbolic link to a regular file. The original filename appears here only as a comment.

```text
/Library/Application Support/MFXSwitch/weights/sha256/
├── mfx.amd.fsr.4.1.1/  # FSR 4 Full
│   ├── a54e552ff69a3f7199861417f7ae461d1f67f636ab532c6ec9d8ea5d2963735a  # initializers.bin
│   └── 3c42fc6eabfa9b5b1e489df0e9b2f58e3f9fa22048c584f6839bb27d32a0640e  # initializers-ultraperformance.bin
└── mfx.amd.fsr.4.1.2/  # FSR 4 Lite
    ├── 4b9898da719dc2dca5dc45fd71dec5f80bdb9886a580fe3038af59efe637d55e  # initializers-lite.bin
    └── 4c57292d9963e82dec86134060eef0c2b66214cd1a31a9e9bc73739b5fe2d1d7  # initializers-lite-ultraperformance.bin
```

The [full JSON weight catalog](mfxswitch_weights.json) maps each model’s original filenames to file sizes and SHA-256 digests.

## Reading weights

Use the model ID, byte count and digest your implementation expects. Try a local resource first if you have one. For a shared resource, open the complete path to the digest in one operation, following the final symlink. Do not require directory enumeration, a successful parent directory open or a separate readability check. The [reference reader](../src/common/mfxswitch_weights.h) accepts both regular files and links.

Check the open descriptor for a regular file and the expected size. Read at most that size and verify the SHA-256 of the bytes you will use. Keep those verified bytes rather than reopening the path. Treat missing, inaccessible, broken or mismatched entries as unavailable. Readers leave the store unchanged.

## Installing shared weights

Use the [machine-wide registry directory](MFXSWITCH_REGISTRY.md#machine-wide-access). All accounts share this store. FSR4Mac verifies and copies the Full and Lite common and Ultra Performance initializers on first launch by an administrator. Regular files remain available when the supplying app moves or is removed.

Publish complete entries atomically. Reuse matching files and valid links. Report conflicts without overwriting them. Never write through a symlink. Keep the files readable by all accounts and restrict changes to administrators.

On macOS 27, a sandboxed test game could read regular files under `/Library/Application Support/`. Access to a provider does not guarantee access to every weight or symlink target. Treat inaccessible weights as unavailable. iOS games use packaged resources and never consult this store.
