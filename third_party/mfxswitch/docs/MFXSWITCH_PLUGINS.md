# Upscaler plugins for macOS

**Draft, plugin ABI 1.** An upscaler plugin supplies one temporal upscaling model to a [provider](MFXSWITCH_PROVIDER.md). Support is optional. The manager installs and updates the plugin for its own provider. Games use the ordinary Runtime SDK model list and selection calls. A game can use a plugin upscaler alongside the provider’s frame generator.

There is no shared plugin directory or plugin registration in MFXSwitch. Two managers can install different versions independently. A plugin never installs MetalFX hooks or selects the default provider.

## Package a model

Build a macOS loadable bundle with hidden symbols. Include an executable slice for every game architecture you support. A game running under Rosetta needs an x86_64 slice. Put private resources under `Contents/Resources` and sign the finished bundle, including the manifest.

```text
Example.mfxplugin/
  Contents/
    Info.plist
    MacOS/Example
    Resources/manifest.json
    _CodeSignature/CodeResources
```

Set `CFBundlePackageType` to `BNDL`, `CFBundleExecutable` to the executable filename, `CFBundleVersion` to a build version string and `CFBundleIdentifier` to a stable reverse-DNS plugin ID. Keep that ID across updates. The model ID identifies the renderer in the game’s catalog and may differ from the plugin ID.

For GitHub projects, use `io.github.<owner>.<repo>` as the plugin bundle ID.
For example, `mfxswitch/xess-x4r-mfxplugin` produces
`io.github.mfxswitch.xess-x4r-mfxplugin`. When one repository produces
multiple plugins, append a stable suffix for each plugin, such as
`io.github.owner.repo.full` and `io.github.owner.repo.lite`.
Keep published IDs stable across updates and repository transfers.
Return the same ID in the plugin ABI. Choose the model ID separately
using the [model ID rules](MFXSWITCH_REGISTRY.md#upscaler-models).

This example declares a model that uses one shared initializer. List every required weight, including ones needed only for certain quality modes.

```json
{
  "schemaVersion": 1,
  "type": "upscaler",
  "abi": 1,
  "experimental": true,
  "model": {
    "id": "com.example.upscaler.rg",
    "name": "Example RG",
    "derivedFrom": "mfx.amd.fsr.4.1.1"
  },
  "minimumOSVersion": "26.0",
  "minimumAppleGPUFamily": 7,
  "weights": [
    {
      "modelID": "mfx.amd.fsr.4.1.1",
      "fingerprint": "056009e9906edc52",
      "sha256": "a54e552ff69a3f7199861417f7ae461d1f67f636ab532c6ec9d8ea5d2963735a",
      "bytes": 131072,
      "name": "initializers.bin"
    }
  ]
}
```

* Require the exact schema version, type and ABI above. Ignore unknown optional fields.
* Use a case-sensitive `model.id` and a nonempty display `model.name`. Follow the [model ID rules](MFXSWITCH_REGISTRY.md#upscaler-models). Use letters, digits, underscores or hyphens in nonempty dot-separated components. Reserve `system` for MetalFX. Optional `derivedFrom` names a different model and never causes an automatic substitution.
* Optional top-level `experimental` is a JSON Boolean. Omission means `false`. When true, managers should label the plugin as experimental and exclude it from automatic recommendations and default selection. Honor explicit choices, including saved selections, subject to the usual compatibility and weight checks. This flag does not change the plugin ABI or model identity.
* Optional `minimumOSVersion` is a string of one to three decimal components. Optional `minimumAppleGPUFamily` is a positive integer. Check the corresponding Metal family with `supportsFamily:`. A plugin can still decline an unsupported device or input at encode time.
* Omitting `weights` means the plugin requires no shared files. Each entry identifies a [weight directory](MFXSWITCH_WEIGHTS.md), a unique lowercase SHA-256 digest and an exact positive byte count. The optional `fingerprint` is the [rolling fingerprint](MFXSWITCH_WEIGHTS.md#rolling-fingerprint) of the installed file. Include it for uncataloged weights so providers can open the current filename directly. Providers can obtain omitted fingerprints from the weight catalog by digest. If neither source provides one, use the legacy lookup order described in [Reading weights](MFXSWITCH_WEIGHTS.md#reading-weights). Both the manifest and the weight callback use the bare digest. The optional `name` is a display hint. Never interpret it as a path. Managers import shared weights separately. Installing a plugin must leave the shared weight store unchanged.

## Implement the entry point

Include [MFXSwitchPlugin.h](../src/runtime/MFXSwitchPlugin.h). Export only `mfxswitch_get_upscaler` with C linkage. Keep Objective-C class names unique across the entire process, including other plugins. Resolve the entry against each bundle’s own handle using `RTLD_LOCAL | RTLD_FIRST | RTLD_NOW` and `dlsym`.

1. The provider checks the installed build, compatibility and required weight bytes before loading native code. Missing or corrupt weights should leave the plugin visible in the manager with activation disabled.
2. The provider calls the entry with `MFXSWITCH_UPSCALER_ABI` and a read-only context. Check `structSize` through the last field you read with `MFXSWITCH_FIELD_END`. Return null to decline. Otherwise return an immutable table with its size, ABI, plugin ID, model ID and both callbacks. The provider checks these fields against the manifest and bundle.
3. Resolve private files relative to `resourceDirectory`. Call `weight(context, sha256, &bytes)` for verified shared bytes. Undeclared digests return null and zero bytes. The provider owns these pointers and keeps them valid for the accepted plugin’s lifetime.
4. Each scaler starts with null state. Encode on the supplied command buffer and respect `metal4` and `reset`. Borrow frame fields only during the call. Never commit the buffer or invoke the provider’s system fallback. Return false **before** encoding work if fallback is necessary. Separate scalers can encode concurrently.
5. The provider calls `releaseState` once for each non-null state on failure, route change or scaler destruction. Keep any resources needed by in-flight GPU work alive independently.

## Installation and updates

Inspect metadata without executing plugin code. Native plugins run with the game’s access. A valid code seal alone does not authenticate a publisher. Managers choose their approval and signing policies.

Publish only verified builds and expose each model ID at most once per provider. Snapshot the available catalog when the provider loads. Existing games can switch among those implementations. Installing, replacing or removing a bundle affects future launches. Keep loaded code, its original resources and verified weights available to running games. Never replace an active bundle in place.
