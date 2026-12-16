# MFXSwitch Weights

MFXSwitch Weights defines a standard for sharing model weights across implementations of well-known upscalers. Players can add weights once and reuse them across compatible versions and forks, including those maintained by other developers.

## macOS storage

On macOS, store each model’s weights in a folder named after its well-known model ID. No registry entry or local manifest is required.

Name each file using its SHA-256 digest in lowercase hexadecimal, without a prefix or extension.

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

## Sandboxed apps

Here, `~` is the player’s account home directory. In a sandboxed game, `NSHomeDirectory()` can point to the app’s container. Use `getpwuid_r(getuid(), …)` and read `pw_dir` to locate the account home. The sandbox may still prevent access. If the game can’t read a shared file, treat it as unavailable.

## Installing shared weights

At launch, FSR4Mac copies the common and Ultra Performance weights for Full and Lite into the shared folder. When a player imports weights, the provider typically verifies the file and saves it in the model’s folder. Stage the complete file there, then rename it atomically to its digest without replacing an existing entry.

If an identical file already exists, reuse it. Report a mismatch instead of overwriting the file. Leave shared weights in place when updating or removing a provider because other implementations may still use them.
