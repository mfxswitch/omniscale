# MFXSwitch Runtime Bundled SDK

The static and injected runtimes include FSR 4 Full and Full RG. Lite and Lite RG are available through the installed FSR4Mac provider on macOS. The macOS builds share `Launcher/Resources`. The iOS framework contains its own resource bundle. Preserve all subdirectories and shader sources.

SDK version 2.0.0 uses provider ABI 3 and static runtime ABI 4. Use matching headers and libraries. Rebuild games using earlier preview headers. Provider ABI 3 binaries remain compatible.

## Swift Package Manager on macOS

Add the extracted `MFXSwitchRuntimeBundled` folder as a local package in Xcode. Choose one SDK package per project. Both packages define the same modules and launcher product.
Link the static SDK directly into the game executable, once per process. For a game on Apple silicon running macOS 26 or later, select the `MFXSwitchRuntimeBundled` product.
Use `import MFXSwitchRuntime` in Swift or `#include <MFXSwitchRuntime.h>` in C.
Call `MFXSwitchInitialize()` before creating MetalFX objects. SwiftPM handles linking and resources.

For a launcher, select only the `MFXSwitchLauncher` product. Use `import MFXSwitchLauncher`
and pass `MFXSwitchLauncher.runtimeURL` to your launch code. The URL points to the injectable
dylib inside the package resource bundle. Keep the bundle intact.
Use `MFXSwitchLauncher.bundledModels` for a fallback picker. Display each model’s `name` and pass its `id` as `MFXSWITCH_BUNDLED_DEFAULT`. Reading the list loads no dylibs.

## Games on macOS 26 or later

1. Use `macOS` (arm64 and x86_64). Add its `include` directory and link its `lib/libMFXSwitchRuntime.a` into the game executable along with libc++, Foundation, Metal and MetalFX. Also link Security on macOS.
2. Copy `Launcher/Resources` into the main bundle's resources as `MFXSwitch`. Verify that `MFXSwitch/Graphs/runtime-msl-v1` exists.
3. Include `MFXSwitchRuntime.h` and call `MFXSwitchInitialize()` once before creating MetalFX objects. Continue using ordinary MetalFX calls.

macOS follows the registered provider when available and defaults to bundled Full RG otherwise. Use `MFXSwitchInitializeWithoutProvider()` instead for bundled-only testing.

## Games on iOS 26 or later

1. Link `iOS/MFXSwitchRuntime.framework` into the arm64 device executable. Select **Do Not Embed**. For manual builds use `-F iOS -framework MFXSwitchRuntime -framework Foundation -framework Metal -framework MetalFX -lc++`.
2. Add `MFXSwitchRuntime.framework/MFXSwitch.bundle` to **Copy Bundle Resources**. Check that `Game.app/MFXSwitch.bundle/Graphs/runtime-msl-v1` exists before signing.
3. Use `import MFXSwitchRuntime` in Swift or `#include <MFXSwitchRuntime/MFXSwitchRuntime.h>` in C. Call `MFXSwitchInitialize()` before creating temporal scalers.

iOS defaults to Full RG and never loads external providers.

## Mac launchers

Keep `Launcher/lib` and `Launcher/Resources` together. The injected runtime resolves its own resources. Set `MFXSWITCH_BUNDLED_DEFAULT=system` to use MetalFX when no upscaling provider is available.

Review the included notices before distributing assets.
