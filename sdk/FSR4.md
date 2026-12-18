# MFXSwitch Runtime Bundled SDK

The static and injected runtimes include FSR 4 Full and Full RG. Lite and Lite RG are available through the installed OmniScale provider on macOS. Each static framework contains a copy of `MFXSwitch.bundle`. The macOS launcher uses `Launcher/Resources`. Preserve all subdirectories and shader sources.

SDK version 2.0.0 uses provider ABI 3 and static runtime ABI 4. Use matching headers and libraries. Rebuild games using earlier preview headers. Provider ABI 3 binaries remain compatible.

## Before building

To test with a provider on macOS, install and run [OmniScale](https://github.com/mfxswitch/omniscale) (v5 or later) or another compatible MFXSwitch provider before building your game or launcher.

For OmniScale, run the macOS installer and open the app from **Applications** once as an administrator to register the provider. Choose **Game Integration → Make Default** if prompted. You can then quit OmniScale.

You can skip this step for bundled-only builds and iOS.

## Swift Package Manager

Add the extracted `MFXSwitchRuntimeBundled` folder as a local package in Xcode. Choose one SDK package per project. Both packages define the same modules and launcher product.
Link the static SDK directly into the game executable, once per process. For a game on macOS 26 or an iOS 26 device or later, select the `MFXSwitchRuntimeBundled` product.
Use `import MFXSwitchRuntime` in Swift or `#include <MFXSwitchRuntime.h>` in C.
Call `MFXSwitchInitialize()` before creating MetalFX objects. SwiftPM handles linking and resources.

For a macOS launcher, select only the `MFXSwitchLauncher` product. Use `import MFXSwitchLauncher`
and pass `MFXSwitchLauncher.runtimeURL` to your launch code. The URL points to the injectable
dylib inside the package resource bundle. Keep the bundle intact.
Use `MFXSwitchLauncher.bundledModels` for a fallback picker. Display each model’s `name` and pass its `id` as `MFXSWITCH_BUNDLED_DEFAULT`. Reading the list loads no dylibs.

## Manual integration

1. Add `MFXSwitchRuntime.xcframework` to the game executable. Select **Do Not Embed**. Xcode selects the static framework for the target.
2. Add **one** copy of `MFXSwitch.bundle` to **Copy Bundle Resources**. Both slices contain the same files. Verify that the app resources contain `MFXSwitch.bundle/Graphs/runtime-msl-v1`.
3. Use `import MFXSwitchRuntime` in Swift or `#include <MFXSwitchRuntime/MFXSwitchRuntime.h>` in C. Call `MFXSwitchInitialize()` before creating MetalFX objects.

| Target | Framework directory inside the XCFramework | Resource path inside the framework |
| --- | --- | --- |
| macOS 26+, arm64 and x86_64 | `macos-arm64_x86_64` | `Resources/MFXSwitch.bundle` |
| iOS 26+, arm64 device | `ios-arm64` | `MFXSwitch.bundle` |

For command-line builds, pass `-F <framework-directory> -framework MFXSwitchRuntime -framework Foundation -framework Metal -framework MetalFX -lc++`. Also link Security on macOS.

macOS follows the registered provider when available and defaults to Full RG otherwise. Use `MFXSwitchInitializeWithoutProvider()` for bundled-only testing on macOS. iOS defaults to Full RG and never loads external providers.

## Mac launchers

Keep `Launcher/lib` and `Launcher/Resources` together. The injected runtime resolves its own resources. Set `MFXSWITCH_BUNDLED_DEFAULT=system` to use MetalFX when no upscaling provider is available.

Review the included notices before distributing assets.
