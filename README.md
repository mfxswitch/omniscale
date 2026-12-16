# MFXSwitch

MFXSwitch connects MetalFX games to upscalers and frame generation providers on macOS. Games can also link models directly on macOS and iOS.

Start with the [v2 overview](docs/MFXSWITCH.md) and [architecture diagrams](docs/MFXSWITCH_ARCHITECTURE.md). Integration guides cover the [Runtime SDK](docs/MFXSWITCH_RUNTIME.md), [launchers](docs/MFXSWITCH_LAUNCHER.md) and [providers](docs/MFXSWITCH_PROVIDER.md). See the [registry](docs/MFXSWITCH_REGISTRY.md) and [shared weights](docs/MFXSWITCH_WEIGHTS.md) for the file formats.

## Build and test

Use a Mac with Xcode 27 and the macOS and iOS SDKs. Run the GPU tests on Apple silicon with Metal access.

```sh
make
make mfxswitch-sdks
make test
```

The first command builds the static runtime, provider support archive and modeless launcher. The second creates two archives in `build/MFXSwitchSDKs`. Extract `MFXSwitchRuntime.zip` for the static macOS and iOS XCFramework and the macOS launcher dylib or `MFXSwitchProvider.zip` for the provider template. The tests cover ABI layouts, startup order, selection, MetalFX rendering, the template, SwiftPM consumers and iOS device linkage.

## Bundled models

This checkout builds independently of any model implementation. [FSR4Mac](https://github.com/pikandchute/fsr4-native-macos) pins this source and builds the Runtime Bundled SDK, its provider and the iOS library it registers for IPA builders. Model sources, resources and redistribution choices live there.

For source integrations, include `runtime.mk` for the modeless libraries. The build helper in `tools/mfxsdk.py` accepts additional model sources and compiler flags. The model adapter defines `const MFXSwitchProviderAPI *mfxswitchBundledProvider()` and returns the bundled catalog or `nullptr` if resources are missing. This is a build-time interface. Games use the public runtime header.

Extracted from [FSR4Mac v5.0 Beta 1](https://github.com/pikandchute/fsr4-native-macos/tree/669969064ae077645799088449487193f3d76fa2).
