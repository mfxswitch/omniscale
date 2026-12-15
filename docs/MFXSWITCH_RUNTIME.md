# MFXSwitch Runtime SDK

Include the MFXSwitch Runtime SDK in your game or recompilation to let players use third-party upscalers and frame generators through MetalFX. Your renderer keeps making the same MetalFX calls. The runtime intercepts those calls and routes them to an implementation included with your game or supplied by a provider on the player’s Mac.

Players can install a provider to use new models without waiting for a game update. For example, a provider can supply an FSR or DLSS port that relies on model weights you can’t redistribute with your game.

**Contents**

1. [Set up the Runtime SDK on macOS](#set-up-the-runtime-sdk-on-macos)
2. [Initialize the renderer](#initialize-the-renderer)
3. [iOS integration and model selection](#ios-integration-and-model-selection)

## Set up the Runtime SDK on macOS

The Runtime SDK supports Apple silicon Macs running macOS 26 or later. Individual models may have additional hardware requirements. Extract one of the following SDK archives. In Xcode, add the folder containing `Package.swift` as a local package and select the product with the same name as the package for your game target.

| Package | Bundled upscalers |
| --- | --- |
| Runtime SDK (`MFXSwitchRuntime`) | None |
| Runtime Bundled SDK (`MFXSwitchRuntimeBundled`) | FSR 4 Full and Full RG |

On macOS, both packages follow the player’s default provider when available. Without one, `MFXSwitchRuntimeBundled` defaults to Full RG. FSR4Mac’s installed macOS provider also offers Lite and Lite RG. Neither Lite variant ships in the SDKs.

In Swift, use `import MFXSwitchRuntime` with either package. For manual linking, follow the README included in the [SDK download](https://github.com/pikandchute/fsr4-native-macos/releases).

## Initialize the renderer

Call `MFXSwitchInitialize()` once before creating any MetalFX scalers or frame interpolators. For a game that follows the player’s settings, this is the only MFXSwitch call you need.

```c
#include <MFXSwitchRuntime.h>

void startRenderer(void) {
    MFXSwitchInitialize();
}
```

If your game uses MetalFX denoising or frame interpolation, keep supplying the same inputs and presenting frames in the usual order. Neither feature requires another MFXSwitch call. For 3× frame generation, continue presenting the interpolated frame followed by the real frame. The runtime inserts the extra frame.

### Provider loading

`MFXSwitchInitialize()` loads the player’s default provider if it’s compatible. Otherwise, the runtime uses a bundled model when available or falls back to system MetalFX.

Without a bundled implementation, the runtime leaves MetalFX untouched until a provider loads successfully. If you defer loading, create or recreate the scalers and interpolators that should use the provider after `MFXSwitchLoadProvider()` returns `true`.

If your game needs to choose a provider or ask for approval before loading one, see the [registry reference](MFXSWITCH_REGISTRY.md) for discovery and trust checks. For games that don’t link the runtime, see [Launcher integration](MFXSWITCH_LAUNCHER.md).

## iOS integration and model selection

On arm64 devices running iOS 26 or later, the runtime intercepts MetalFX temporal upscaling. For a recompilation, your IPA builder can get the runtime and models from a provider registered on the Mac that builds the app. The finished app runs independently and doesn’t load a provider on the device. The iOS SDK supplied by FSR4Mac includes Full and Full RG and defaults to Full RG.

### Build with a registered provider

Start with `~/Library/Application Support/MFXSwitch/default/` on the build Mac. Check the [iOS manifest fields](MFXSWITCH_REGISTRY.md#ios-manifest-fields) for `ios.runtimeABI: 2`. If the default provider lacks the iOS runtime, choose another registered provider that includes it. Use the same provider directory throughout the build.

Add `iOS/include` to the header search path, link `iOS/lib/libMFXSwitchRuntime.a` and copy `iOS/Resources` into the app’s main bundle as `MFXSwitch`. Call `MFXSwitchInitialize()` before creating your first MetalFX temporal scaler. Keep using the normal MetalFX API.

To vendor the SDK instead, download `MFXSwitchRuntimeBundled` from [FSR4Mac Releases](https://github.com/pikandchute/fsr4-native-macos/releases). Follow the included README for the archive’s resource layout.

### Offer a model picker

Start with **MFXSwitch Default**. Enumerate the models with `MFXSwitchGetModelCount()` and `MFXSwitchGetModel(i)`. The combined list shows each exact, case-sensitive ID once. If the provider and the game both supply that ID, the provider takes precedence. Display each model’s `name` and save its `identifier` so the choice survives changes to catalog order.

| Choice | Call |
| --- | --- |
| MFXSwitch Default | `MFXSwitchSelectModel(NULL)` |
| System MetalFX | `MFXSwitchSelectModel("system")` |
| Specific model | `MFXSwitchSelectModel(model->identifier)` |

If `MFXSwitchSelectModel` returns false, the previous selection stays active. The same picker API works on macOS, where the default follows the provider and an explicit choice stays selected across manager changes.
