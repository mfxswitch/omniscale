# MFXSwitch launcher integration

Your launcher can give players access to upscalers such as FSR and compatible DLSS ports in games that use MetalFX. In native Mac games, MFXSwitch intercepts MetalFX calls and routes them to the selected upscaler. This also works for Windows games running through CrossOver or Wine when the compatibility layer translates DLSS calls to MetalFX.

To enable MFXSwitch, inject `libMFXSwitchRuntime.dylib` into the game at launch. This dynamic build of the runtime initializes itself.

## Choose a runtime to inject

| Runtime source | Launcher integration |
| --- | --- |
| Player’s registered provider | Check `~/Library/Application Support/MFXSwitch/default/lib/libMFXSwitchRuntime.dylib` at each launch. If present, inject this library so the runtime can route MetalFX calls to the player’s default provider. |
| Bundled FSR 4 | Use the `MFXSwitchRuntimeBundled` package to offer Full and Full RG without a provider. |

### Bundle FSR 4 with Swift Package Manager

Extract the `MFXSwitchRuntimeBundled` SDK archive and add the folder containing `Package.swift` as a local package in Xcode. Select only the `MFXSwitchLauncher` product for your launcher target. SwiftPM copies the dylib and model files into a resource bundle.

```swift
import MFXSwitchLauncher

let runtime = MFXSwitchLauncher.runtimeURL
let models = MFXSwitchLauncher.bundledModels
```

`MFXSwitchLauncher.runtimeURL` gives your launcher app the file URL of the packaged dylib, or `nil` if the file is missing. Pass `runtime` to the launch function below. For a fallback picker, display each model’s `name` and use its `id` for `MFXSWITCH_BUNDLED_DEFAULT`. The list comes from the package without loading the runtime or a provider. It’s empty in the model-free SDK. For manual packaging, ship `Launcher/lib` and `Launcher/Resources` together and use the URL of `Launcher/lib/libMFXSwitchRuntime.dylib`.

## Inject the runtime

Before launching the game, add the full path to `libMFXSwitchRuntime.dylib` to the game’s `DYLD_INSERT_LIBRARIES` environment variable. The injected library stays inactive if it detects the game’s static runtime at startup, even before the game calls `MFXSwitchInitialize()`. Once a runtime owns the MetalFX hooks, a later copy logs a diagnostic and stays inactive.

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
