# MFXSwitch launcher integration

Your launcher can give players access to upscalers such as FSR and compatible DLSS ports in games that use MetalFX. In native Mac games, MFXSwitch intercepts MetalFX calls and routes them to the selected upscaler. This also works for Windows games running through CrossOver or Wine when the compatibility layer translates DLSS calls to MetalFX.

To enable MFXSwitch, inject `libMFXSwitchRuntime.dylib` into the game at launch. This dynamic build of the runtime initializes itself.

## Choose a runtime to inject

| Runtime source | Launcher integration |
| --- | --- |
| Player’s registered provider | Check `~/Library/Application Support/MFXSwitch/default/lib/libMFXSwitchRuntime.dylib` at each launch. If present, inject this library so the runtime can route MetalFX calls to the player’s default provider. |
| Bundled FSR 4 | Use the `MFXSwitchFSR4` package so players can use FSR 4 even without a provider. |

### Bundle FSR 4 with Swift Package Manager

Extract the `MFXSwitchFSR4` SDK archive and add the folder containing `Package.swift` as a local package in Xcode. Select only the `MFXSwitchLauncher` product for your launcher target. SwiftPM copies the dylib and model files into a resource bundle.

```swift
import MFXSwitchLauncher

let runtime = MFXSwitchLauncher.runtimeURL
```

Pass `runtime` to the launch function below. For manual packaging, ship `Launcher/lib` and `Launcher/Resources` together and use the URL of `Launcher/lib/libMFXSwitchRuntime.dylib`.

## Inject the runtime

Before launching the game, add the full path to `libMFXSwitchRuntime.dylib` to the game’s `DYLD_INSERT_LIBRARIES` environment variable. If the game already links the runtime, the injected copy stays inactive.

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

Set these optional environment variables on the game process before launch.

**`MFXSWITCH_ENABLED`** controls the injected runtime. It’s enabled by default. Set `0` to disable it or `1` to enable it.

**`MFXSWITCH_BUNDLED_DEFAULT`** sets the upscaler to use when no compatible upscaling provider is available. The default is FSR 4 Lite. If you bundle FSR 4, consider adding a model picker to your launcher, since players won’t have a way to choose a bundled model in the game. Pass their selection using one of the values below.

| Launcher choice | `MFXSWITCH_BUNDLED_DEFAULT` |
| --- | --- |
| FSR 4 Lite | `mfx.amd.fsr.4.1.2` |
| FSR 4 Full | `mfx.amd.fsr.4.1.1` |
| FSR 4 Lite RG | `int8-lite-lossy` |
| FSR 4 Full RG | `lossy2` |
| System MetalFX | `system` |
