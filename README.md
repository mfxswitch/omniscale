# OmniScale for Mac

**AI upscaling and frame generation for Mac**

Choose an upscaler for Apple Silicon games that use MetalFX Temporal, including Windows games that translate DLSS to MetalFX. Compare GPU time, switch models during play and check which upscaler is active.

**Apple Silicon · macOS 26 or later**

OmniScale (formerly FSR4Mac) is a fork of [fsr4-mac](https://github.com/UzenUPoZiTiV4ik/fsr4-native-macos). Thanks to UzenUPoZiTiV4ik and the upstream contributors for bringing FSR 4 to Apple Silicon with Metal.

**[Download OmniScale](https://github.com/mfxswitch/omniscale/releases/latest)** · [Set up a game](docs/PLAY.md) · [Release history](CHANGELOG.md)

<p align="center">
  <img src="docs/images/omniscale.png" width="660" alt="OmniScale showing FSR 4 Lite active in Resident Evil 4 above the games and CrossOver bottles list">
</p>

Run the **`.pkg` installer**, then open **OmniScale** from Applications. If you used FSR4Mac with a native Mac game on Steam, quit Steam and choose **Update Launch Options…** above the game list in OmniScale. See the [Steam upgrade guide](docs/PLAY.md#steam-games) for custom commands and backup restoration.

If you’re upgrading from v5.0.2 or earlier, run the installer once. Starting with v5.1, choose **Check for Updates…** in the OmniScale menu or enable **Automatically Install App Updates** to install updates when you quit.

## Choosing an upscaler

**FSR 4 Full and Lite** include their weights and are ready to use after setup. Both have Reduced Grid variants.

OmniScale ships with four FSR 4 plugins. Windows games can still use the in-game DLSS setting to send frames to MetalFX. [Learn more about plugins and weights](docs/UPSCALER_PLUGINS.md)

## Which games work?

| Where you play | What to look for in the game |
| --- | --- |
| Native Mac games, including Steam | **MetalFX Temporal** upscaling |
| Windows games through NotProton or CrossOver | **DLSS Super Resolution** |
| iOS games and recompilations (iOS 26 or later) | **FSR 4** support built into the game’s [IPA](docs/INTEGRATION.md#ios-ipa-builders) |

## What you can do

- **Set up and launch games.** Launch native Mac games directly from OmniScale or configure games you play through Steam or CrossOver.

- **Install and update plugins.** Open **Manage Upscaler Plugins… → Install Plugin… → Install from URL…** and paste a GitHub repository URL or a direct plugin feed link. Review the plugins and check the ones you want. [Plugin updates](docs/UPSCALER_PLUGINS.md#update-plugins) can run independently of app updates.

- **Compare upscalers.** Choose [Benchmark Upscalers…](docs/UPSCALER_PLUGINS.md#benchmark-upscalers) to measure GPU time without launching a game. Switch between available models in a running game that follows the provider.

- **Monitor upscaling.** See whether OmniScale has loaded into the game and whether upscaling is active. Compare input and output resolution, FPS and the GPU time spent upscaling each frame.

- **Try experimental frame generation.** [ANR](tools/anr/README.md) offers 2× and 3× modes in games that use MetalFX frame interpolation. It requires a separate build.

## For developers

OmniScale is built on [MFXSwitch](https://github.com/mfxswitch/mfxswitch), a standard that promotes interoperability between upscalers, frame generators, games, recompilations, launchers and system-wide managers like OmniScale. See the [architecture diagrams](https://github.com/mfxswitch/mfxswitch/blob/main/docs/MFXSWITCH_ARCHITECTURE.md) to compare integration options.

- **Games and recompilations** — Link the [Runtime SDK](https://github.com/mfxswitch/mfxswitch/blob/main/docs/MFXSWITCH_RUNTIME.md) and call `MFXSwitchInitialize()` before creating MetalFX objects. On macOS, the runtime can load the player’s default provider. On iOS, the app uses its bundled models.

- **Mac launchers** — [Inject the runtime](https://github.com/mfxswitch/mfxswitch/blob/main/docs/MFXSWITCH_LAUNCHER.md) at launch. The runtime loads the provider inside the game process.

- **Providers** — Use the [Provider SDK](https://github.com/mfxswitch/mfxswitch/blob/main/docs/MFXSWITCH_PROVIDER.md) to implement upscaling, denoising or frame generation.

[Hardware and performance](docs/HARDWARE.md) · [Build and benchmark](docs/DEVELOPMENT.md) · [MFXSwitch specification](https://github.com/mfxswitch/mfxswitch/blob/main/docs/MFXSWITCH.md) · [Release history](CHANGELOG.md)

## Credits

The macOS app bundles four [FSR 4 plugins](https://github.com/pikandchute/fsr4-mfxplugin). See `Contents/Resources/MFXSwitch/Notices` in the app for model provenance and licenses.

The Lossy network follows the numerical policy of the [FSR 4 performance project](https://github.com/zgauthier2000/fsr4-shader-performance-overrides) (`dll-2026-10-07`), implemented independently from MIT sources. [Model sources](third_party/fsr411/README.md) · [Quality improvements](docs/FSR411_QUALITY_UPDATE.md)
