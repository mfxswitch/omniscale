# MFXSwitch Runtime SDK

Include the MFXSwitch Runtime SDK in your game or recompilation to let players use third-party upscalers and frame generators through MetalFX. Your renderer keeps making the same MetalFX calls. The modeless Runtime SDK loads a provider and forwards model selections to it. The provider installs the MetalFX hooks. When the game bundles models, the Runtime SDK installs the hooks itself and routes calls to the selected implementation.

Players can install a provider to use new models without waiting for a game update. For example, a provider can supply an FSR or DLSS port that relies on model weights you can’t redistribute with your game.

**Contents**

1. [Set up the Runtime SDK on macOS](#set-up-the-runtime-sdk-on-macos)
2. [Initialize the renderer](#initialize-the-renderer)
3. [iOS integration and model selection](#ios-integration-and-model-selection)

## Set up the Runtime SDK on macOS

The Runtime SDK supports Apple silicon Macs running macOS 26 or later. Individual models may have additional hardware requirements. Choose exactly one package per project. Both packages define the same modules and launcher product. Extract the SDK archive. In Xcode, add the folder containing `Package.swift` as a local package and select the product with the same name as the package for your game target. Link the static SDK directly into the game executable, once per process.

| Package | Bundled upscalers |
| --- | --- |
| Runtime SDK (`MFXSwitchRuntime`) | None |
| Runtime Bundled SDK (`MFXSwitchRuntimeBundled`) | FSR 4 Full and Full RG |

On macOS, both packages follow the player’s default provider when available. Without one, `MFXSwitchRuntimeBundled` defaults to Full RG. FSR4Mac’s installed macOS provider also offers Lite and Lite RG. Neither Lite variant ships in the SDKs.

Both packages use a static `MFXSwitchRuntime.xcframework` with a universal macOS slice and an arm64 iOS device slice. In Swift, use `import MFXSwitchRuntime` with either package. For manual linking, add the XCFramework to the game executable, select **Do Not Embed** and follow the README included in the [SDK download](https://github.com/pikandchute/fsr4-native-macos/releases). For bundled models, copy the selected framework’s `MFXSwitch.bundle` into the app resources. SwiftPM handles resources automatically.

## Initialize the renderer

Call `MFXSwitchInitialize()` once before creating any MetalFX scalers or frame interpolators. For a game that follows the player’s settings, this is the only MFXSwitch call you need. Initialization is synchronous. Only the first initializer takes effect.

```c
#include <MFXSwitchRuntime/MFXSwitchRuntime.h>

void startRenderer(void) {
    MFXSwitchInitialize();
}
```

If your game uses MetalFX denoising or frame interpolation, keep supplying the same inputs and presenting frames in the usual order. Neither feature requires another MFXSwitch call. For 3× frame generation, continue presenting the interpolated frame followed by the real frame. The runtime inserts the extra frame.

### Provider loading

`MFXSwitchInitialize()` loads the player’s default provider if it’s compatible. Otherwise, the runtime uses a bundled model when available or falls back to system MetalFX. After any initializer returns on macOS, `MFXSwitchGetLoadedProvider()` returns a borrowed handle or `NULL` if no provider loaded. Use `MFXSwitchProviderID()` to identify it. The handle remains valid for the lifetime of the process. Don’t release it.

Without a bundled implementation, the runtime leaves MetalFX untouched until a provider loads successfully. If you defer loading, create or recreate the scalers and interpolators that should use the provider after `MFXSwitchLoadProvider()` returns `true`.

If your game needs to choose a provider or ask for approval before loading one, see the [registry reference](MFXSWITCH_REGISTRY.md) for discovery and trust checks. For games that don’t link the runtime, see [Launcher integration](MFXSWITCH_LAUNCHER.md).

## iOS integration and model selection

On arm64 devices running iOS 26 or later, the runtime intercepts MetalFX temporal upscaling. For a recompilation, your IPA builder can get the runtime and models from a provider registered on the Mac that builds the app. The finished app runs independently and doesn’t load a provider on the device. FSR4Mac’s registered iOS framework includes Full, Full RG, Lite and Lite RG. The separate Runtime Bundled SDK download includes only Full and Full RG. Both default to Full RG.

### Build with a registered provider

Start with `~/Library/Application Support/MFXSwitch/default/` on the build Mac. Check the [iOS manifest fields](MFXSWITCH_REGISTRY.md#ios-manifest-fields) for `ios.runtimeABI: 4`. If the default provider lacks the iOS runtime, choose another registered provider that includes it. Use the same provider directory throughout the build.

Use `iOS/MFXSwitchRuntime.framework` from that registration. Alternatively, the [Runtime Bundled SDK download](https://github.com/pikandchute/fsr4-native-macos/releases) includes the device framework under `MFXSwitchRuntime.xcframework/ios-arm64/`. For SwiftPM, select the game product and skip the manual linking and resource steps below.

1. Link the static framework into the game executable. Select **Do Not Embed** in Xcode. For command-line builds, pass `-F <framework-parent-directory> -framework MFXSwitchRuntime -framework Foundation -framework Metal -framework MetalFX -lc++`.
2. Add the framework’s `MFXSwitch.bundle` to **Copy Bundle Resources**. For a custom IPA builder, copy it intact to `Payload/Game.app/MFXSwitch.bundle` before signing. Leave the static framework itself out of the IPA.
3. Use `import MFXSwitchRuntime` in Swift or `#include <MFXSwitchRuntime/MFXSwitchRuntime.h>` in C. Call `MFXSwitchInitialize()` before creating your first temporal scaler, then use MetalFX normally.

The modeless Runtime SDK has no resource bundle. It can register an implementation supplied by the game.

### Offer a model picker

Start with **MFXSwitch Default**. Enumerate the models with `MFXSwitchGetModelCount()` and `MFXSwitchGetModel(i)`. The combined list shows each exact, case-sensitive ID once. If the provider and the game both supply that ID, the provider takes precedence. Each `MFXSwitchModel` contains an `identifier`, a display `name` and an optional `derivedFrom` ID. Display each model’s `name`. Save its `identifier` instead of its index. For a provider-specific model, also save the provider ID and check it before restoring the choice.

| Choice | Call |
| --- | --- |
| MFXSwitch Default | `MFXSwitchSelectModel(MFXSWITCH_MODEL_DEFAULT)` |
| System MetalFX | `MFXSwitchSelectModel(MFXSWITCH_MODEL_SYSTEM)` |
| Specific model | `MFXSwitchSelectModel(model->identifier)` |

If `MFXSwitchSelectModel` returns false, the previous selection stays active. On macOS, Default follows a provider loaded later. An explicit choice keeps its original implementation. Refresh the list after loading a provider. Selecting an ID again uses the refreshed list. System MetalFX applies only to ordinary temporal upscaling. Denoising and frame generation are independent.

`MFXSwitchGetSelectedModel()` returns the requested ID, `NULL` for Default or `"system"` for System MetalFX. In Swift, pass `nil` to select Default. `MFXSwitchGetSelectedModelSource()` returns Bundled or Provider for a specific model and Automatic otherwise. These values describe the player’s choice. A particular frame can still fall back to MetalFX.
