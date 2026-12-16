# MFXSwitch Runtime SDK v2

Choose the directory for your platform. The static libraries contain no model weights. Target macOS 26 or iOS 26 and later.

SDK version 2.0.0 uses provider ABI 3 and static runtime ABI 4. Use matching headers and libraries. Rebuild games using earlier preview headers. The modeless macOS SDK requires a provider built with activation support (`mfxswitch_start_provider_v1`). The SDK forwards the game’s selections to the provider, which installs the MetalFX hooks.

## Swift Package Manager on macOS

Add the extracted `MFXSwitchRuntime` folder as a local package in Xcode. Choose one SDK package per project. Both packages define the same modules and launcher product.
Link the static SDK directly into the game executable, once per process. For a game on Apple silicon running macOS 26 or later, select the `MFXSwitchRuntime` product.
Use `import MFXSwitchRuntime` in Swift or `#include <MFXSwitchRuntime.h>` in C.
Call `MFXSwitchInitialize()` before creating MetalFX objects. SwiftPM handles linking and resources.

For a launcher, select only the `MFXSwitchLauncher` product. Use `import MFXSwitchLauncher`
and pass `MFXSwitchLauncher.runtimeURL` to your launch code. The URL points to the injectable
dylib inside the package resource bundle. Keep the bundle intact.
`MFXSwitchLauncher.bundledModels` returns an empty array in this package.

## Manual linking on macOS

1. Add the platform's `include` directory to the header search path and link `lib/libMFXSwitchRuntime.a` into the game executable.
2. Link libc++, Foundation, Metal and MetalFX. On macOS also link Security.
3. Call the initializer once before creating any MetalFX scaler or interpolator.

```c
#include <MFXSwitchRuntime.h>

void startRenderer(void) {
    MFXSwitchInitialize();
}
```

On macOS the runtime follows the user's default provider and falls back to system MetalFX. To offer a picker, enumerate `MFXSwitchGetModelCount()` and `MFXSwitchGetModel(i)`. Pass a model identifier to `MFXSwitchSelectModel`, NULL to follow the default, or "system" for MetalFX.

## iOS 26 and later

Link `iOS/MFXSwitchRuntime.framework` directly into the arm64 device executable. Choose **Do Not Embed**. The modeless framework contains no model resources. Import `MFXSwitchRuntime` in Swift or include `<MFXSwitchRuntime/MFXSwitchRuntime.h>` in C. For manual builds use `-F iOS -framework MFXSwitchRuntime -framework Foundation -framework Metal -framework MetalFX -lc++`.

On iOS the runtime supports temporal upscaling only. Register your own implementation with `MFXSwitchRegisterBundledModels` from `<MFXSwitchRuntime/MFXSwitchProvider.h>` before initialization. Without a bundled implementation the game uses MetalFX. For built-in FSR 4 use the Runtime Bundled SDK.

## Mac launchers

To use the runtime supplied by the player's selected provider, check `~/Library/Application Support/MFXSwitch/default/lib/libMFXSwitchRuntime.dylib` at each launch. This file is optional. Only load code you trust. If it is absent, use the runtime shipped with your launcher or launch normally.

For games without a static runtime, the launcher can use `Launcher/lib/libMFXSwitchRuntime.dylib` at process launch where permitted. An existing static runtime takes priority. This modeless loader opens the registered provider, which installs its own hooks. You can also inject a standalone provider directly. Set `MFXSWITCH_ENABLED=0` to disable it for a launch.
