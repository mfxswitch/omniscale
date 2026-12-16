# MFXSwitch launcher integration

Your launcher can give players access to upscalers such as FSR and compatible DLSS ports in games that use MetalFX. In native Mac games, MFXSwitch intercepts MetalFX calls and routes them to the selected upscaler. This also works for Windows games running through CrossOver or Wine when the compatibility layer translates DLSS calls to MetalFX.

Inject one library at launch. If the game already links the Runtime SDK, the game controls provider loading and model selection.

## Choose a library to inject

| Library | Launcher integration |
| --- | --- |
| Default provider | At each launch, check `~/Library/Application Support/MFXSwitch/default/lib/libMFXSwitchProvider.dylib`. Inject it if present. The provider installs its own MetalFX hooks. |
| Modeless launcher | Ship `Launcher/lib/libMFXSwitchRuntime.dylib` from the Runtime SDK for a stable injection path. It finds and loads the default provider inside the game. The provider handles all MetalFX calls. |
| Bundled FSR 4 | Use the `MFXSwitchRuntimeBundled` package to offer Full and Full RG without a provider. |

The modeless launcher and direct injection require a provider with standalone support. With no such provider, games keep using system MetalFX. Earlier ABI 3 providers without activation support still work with the Runtime Bundled SDK and bundled launcher.

### Bundle FSR 4 with Swift Package Manager

Extract the `MFXSwitchRuntimeBundled` SDK archive and add the folder containing `Package.swift` as a local package in Xcode. Select only the `MFXSwitchLauncher` product for your launcher target. SwiftPM copies the dylib and model files into a resource bundle.

```swift
import MFXSwitchLauncher

let runtime = MFXSwitchLauncher.runtimeURL
let models = MFXSwitchLauncher.bundledModels
```

`MFXSwitchLauncher.runtimeURL` gives your launcher app the file URL of the packaged dylib, or `nil` if the file is missing. Pass `runtime` to the launch function below. For a fallback picker, display each model’s `name` and use its `id` for `MFXSWITCH_BUNDLED_DEFAULT`. The list comes from the package without loading the runtime or a provider. It’s empty in the model-free SDK. For manual packaging, ship `Launcher/lib` and `Launcher/Resources` together and use the URL of `Launcher/lib/libMFXSwitchRuntime.dylib`.

## Inject the library

Before launching the game, add the full path to the chosen dylib to the game’s `DYLD_INSERT_LIBRARIES` environment variable. The injected library stays inactive if it detects the game’s static runtime at startup, even before the game calls `MFXSwitchInitialize()`. A later copy leaves existing hooks in place.

```swift
func launch(_ game: Process, runtime: URL?) throws {
    if let path = runtime?.path, !path.contains(":") {
        var env = game.environment ?? ProcessInfo.processInfo.environment
        let key = "DYLD_INSERT_LIBRARIES"
        env[key] = ([path] + (env[key] ?? "").split(separator: ":").map(String.init))
            .joined(separator: ":")
        game.environment = env
    }
    try game.run()
}
```

**Compatibility note.** Some games block library injection. If a game blocks it, launch the game without MFXSwitch.

## Launch options

Set these optional environment variables on the game process before launch. They affect only injected libraries. A game’s static runtime ignores them. If multiple libraries are injected, the first eligible copy in the loader’s image list takes precedence.

**`MFXSWITCH_ENABLED`** controls whether an injected library can initialize. `0` disables all injected copies, including provider discovery. `1` enables both the standard library and the opt-in variant used by CrossOver. If unset or set to any other value, the standard library is enabled and the opt-in variant stays inactive.

**`MFXSWITCH_BUNDLED_DEFAULT`** chooses the fallback when no provider supplies temporal upscaling. Set `system` to use MetalFX as the fallback while still allowing provider loading. A provider’s choice always takes precedence, even when it selects MetalFX. The bundled runtime reads this value once, when it first needs the fallback. IDs are case-sensitive. An unset, empty or unknown value selects FSR 4 Full RG. Libraries without bundled models ignore this variable.

| Launcher choice | `MFXSWITCH_BUNDLED_DEFAULT` |
| --- | --- |
| FSR 4 Full | `mfx.amd.fsr.4.1.1` |
| FSR 4 Full RG | `fsr.4.1.1.rg` |
| System MetalFX | `system` |
