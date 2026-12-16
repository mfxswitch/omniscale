# MFXSwitch Runtime SDK v2

The static `MFXSwitchRuntime.xcframework` contains a universal macOS framework (arm64 and x86_64) and an arm64 iOS device framework. Target macOS 26 or iOS 26 and later. This package has no model weights.

SDK version 2.0.0 uses provider ABI 3 and static runtime ABI 4. Use matching headers and libraries. Rebuild games using earlier preview headers. The modeless macOS SDK requires a provider built with activation support (`mfxswitch_start_provider_v1`). The SDK forwards the game’s selections to the provider, which installs the MetalFX hooks.

## Before building

To test with a provider on macOS, install and run [FSR4Mac](https://github.com/pikandchute/fsr4-native-macos) (v5 or later) or another compatible MFXSwitch provider before building your game or launcher.

For FSR4Mac, run the macOS installer and open the app from **Applications** once as an administrator to register the provider. Choose **MFXSwitch → Make Default** if prompted. You can then quit FSR4Mac.

Without a provider, macOS uses system MetalFX. Skip this step for iOS.

## Swift Package Manager

Add the extracted `MFXSwitchRuntime` folder as a local package in Xcode. Choose one SDK package per project. Both packages define the same modules and launcher product.
Link the static SDK directly into the game executable, once per process. For a game, select the `MFXSwitchRuntime` product.
Use `import MFXSwitchRuntime` in Swift or `#include <MFXSwitchRuntime.h>` in C.
Call `MFXSwitchInitialize()` before creating MetalFX objects. SwiftPM handles linking and resources.

For a macOS launcher, select only the `MFXSwitchLauncher` product. Use `import MFXSwitchLauncher`
and pass `MFXSwitchLauncher.runtimeURL` to your launch code. The URL points to the injectable
dylib inside the package resource bundle. Keep the bundle intact.
`MFXSwitchLauncher.bundledModels` returns an empty array in this package.

## Manual linking

Add `MFXSwitchRuntime.xcframework` to the game executable and choose **Do Not Embed**. Import `MFXSwitchRuntime` in Swift or include `<MFXSwitchRuntime/MFXSwitchRuntime.h>` in C. Call `MFXSwitchInitialize()` once before creating MetalFX objects.

For command-line builds, pass `-F <slice> -framework MFXSwitchRuntime -framework Foundation -framework Metal -framework MetalFX -lc++`. Use the `macos-arm64_x86_64` directory inside the XCFramework on macOS and also link Security. For iOS devices use `ios-arm64`.

On macOS the runtime follows the user's default provider and falls back to system MetalFX. To offer a picker, enumerate `MFXSwitchGetModelCount()` and `MFXSwitchGetModel(i)`. Pass a model identifier to `MFXSwitchSelectModel`, NULL to follow the default, or "system" for MetalFX.

On iOS the runtime supports temporal upscaling only. Register your own implementation with `MFXSwitchRegisterBundledModels` from `<MFXSwitchRuntime/MFXSwitchProvider.h>` before initialization. Without a bundled implementation the game uses MetalFX. For built-in FSR 4 use the Runtime Bundled SDK.

## Mac launchers

To use the runtime supplied by the Mac's default provider, check `/Library/Application Support/MFXSwitch/default/lib/libMFXSwitchRuntime.dylib` at each launch. This file is optional. Only load code you trust. If it is absent, use the runtime shipped with your launcher or launch normally.

For games without a static runtime, the launcher can use `Launcher/lib/libMFXSwitchRuntime.dylib` at process launch where permitted. An existing static runtime takes priority. This modeless loader opens the registered provider, which installs its own hooks. You can also inject a standalone provider directly. Set `MFXSWITCH_ENABLED=0` to disable it for a launch.
