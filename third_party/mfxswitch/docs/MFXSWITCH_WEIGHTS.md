# MFXSwitch Weights

MFXSwitch Weights defines a standard for sharing model weights across implementations of well-known upscalers. Players can add weights once and reuse them across compatible versions and forks, including those maintained by other developers.

## macOS storage

On macOS, store each model’s weights in a folder named after its well-known model ID. No registry entry or local manifest is required.

Use a real directory for each model. Name each entry with the SHA-256 digest of the weight bytes in lowercase hexadecimal, without a prefix or extension. An entry can be a regular file or a symbolic link to a regular file. The original filename appears here only as a comment.

```text
~/Library/Application Support/MFXSwitch/weights/sha256/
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

## Sandboxed apps

Here, `~` is the player’s account home directory. In a sandboxed game, `NSHomeDirectory()` can point to the app’s container. Use `getpwuid_r(getuid(), …)` and read `pw_dir` to find the account home.

On macOS 27, a sandboxed test app could open a known weight link into `/Applications/FSR4Mac.app` even though it could neither enumerate the shared folder nor read a regular file stored there. The symlink grants no additional permission. The game must be allowed to read the target. A link to an inaccessible file still fails. Provider discovery and weight access are independent.

## Installing shared weights

For weights shipped with a manager, link each digest to a verified resource in the installed app. For example, the Full common entry in the layout above can point to `/Applications/FSR4Mac.app/Contents/Resources/SharedWeights/initializers.bin`. For user imports, a verified regular file is also valid. Regular files in this store may only be usable by unsandboxed clients.

Publish entries atomically. Reuse valid links and leave unrelated entries alone. A manager can replace an identical regular file with a link to its bundled copy, or repair a dangling link with a verified target. Report conflicting contents and preserve them. Never write through a weight symlink. Recheck all bytes when changing a target.

FSR4Mac installs the Full and Lite common and Ultra Performance links on launch. The first launch after upgrading from the copy-based beta migrates matching files. Moving or removing the app can break links. Open the app again from Applications to repair them. A different manager with the same verified weights can also repair a missing target. Older readers that reject symlinks need to update to use linked entries. iOS games use their own packaged resources and never consult this store.
