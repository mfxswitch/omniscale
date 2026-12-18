# Integrate FSR 4 into a launcher or game

[MFXSwitch](../third_party/mfxswitch/docs/MFXSWITCH.md) lets games and launchers use the Mac’s default MetalFX provider.
On macOS, a separately installed provider lets developers support models whose weights they
can’t redistribute. The OmniScale installer registers the provider and selects it if no default exists.

## Mac launchers

For direct injection, look for `/Library/Application Support/MFXSwitch/default/lib/libMFXSwitchProvider.dylib`
at each launch. The standalone provider installs the MetalFX hooks. For a fixed path,
ship the modeless `Launcher/lib/libMFXSwitchRuntime.dylib` from the Runtime SDK instead.

To include FSR 4, add the extracted `MFXSwitchRuntimeBundled` folder as a local Swift package.
Select only the `MFXSwitchLauncher` product. SwiftPM packages the dylib and its model
resources together. Use `import MFXSwitchLauncher` and pass `MFXSwitchLauncher.runtimeURL`
as the runtime argument below. For manual packaging, keep `Launcher/lib` and
`Launcher/Resources` together.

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

The modeless loader resolves the Mac's default provider inside the game. See [launcher integration](../third_party/mfxswitch/docs/MFXSWITCH_LAUNCHER.md) for launch options.
For a shared loader such as CrossOver’s D3DMetal framework, install the runtime as
`libMFXSwitchRuntimeOptIn.dylib` and set `MFXSWITCH_ENABLED=1` only in participating bottles.
Review [provider trust](../third_party/mfxswitch/docs/MFXSWITCH_REGISTRY.md#provider-approval) before enabling external code.

## Mac renderers

For a personal build, install and open OmniScale, then link
`macOS/MFXSwitchRuntime.framework` from its registered provider directory directly
into the game executable with **Do Not Embed**. If OmniScale is the default,
the framework search path is `/Library/Application Support/MFXSwitch/default/macOS`.
This static runtime loads the selected provider at launch and requires no model resources.

For a standalone SDK build, choose the game product from the local Swift package or link
`MFXSwitchRuntime.xcframework` directly into the game executable with **Do Not Embed**.
For manual integration with bundled models, copy the Mac framework’s
`Resources/MFXSwitch.bundle` into the game’s resources. SwiftPM handles this automatically.

Initialize the [Runtime SDK](../third_party/mfxswitch/docs/MFXSWITCH_RUNTIME.md) with `MFXSwitchInitialize()`
before creating MetalFX objects. The same call works with a model-free runtime
or a runtime with bundled models. Continue using the usual MetalFX descriptors
and encode methods. For an optional picker see [model selection](../third_party/mfxswitch/docs/MFXSWITCH_RUNTIME.md#offer-a-model-picker).

## iOS IPA builders

1. Resolve the default provider on the build Mac. Check the [iOS manifest fields](../third_party/mfxswitch/docs/MFXSWITCH_REGISTRY.md#ios-manifest-fields)
   for `ios.runtimeABI: 4`. If necessary, choose another registered provider with an iOS SDK.
2. Link `iOS/MFXSwitchRuntime.framework` into the game executable with **Do Not Embed**.
   Copy the framework’s `MFXSwitch.bundle` into the app’s root before signing.
   See [build instructions](NATIVE_RUNTIME.md#ios-static-framework).
3. Include `<MFXSwitchRuntime/MFXSwitchRuntime.h>` or use `import MFXSwitchRuntime`
   in Swift. Call `MFXSwitchInitialize()` before creating temporal scalers.
   Continue using the ordinary MetalFX API.
4. Optionally [offer a model picker](../third_party/mfxswitch/docs/MFXSWITCH_RUNTIME.md#offer-a-model-picker). The installed app
   uses its bundled models independently of the Mac registry.
