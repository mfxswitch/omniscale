# FSR4Mac

Use AMD FSR 4 on your Mac even when the game only offers MetalFX or DLSS. Choose **Full** for
image quality or **Lite** for speed. Set up each game once, then just launch it from Steam or
CrossOver.

FSR4Mac is a fork of [fsr4-mac](https://github.com/UzenUPoZiTiV4ik/fsr4-native-macos).
Thanks to UzenUPoZiTiV4ik and the upstream contributors for bringing FSR 4 to Apple Silicon with Metal.

**[Download v5.0 Beta 2](https://github.com/pikandchute/fsr4-native-macos/releases/tag/v5.0-beta.2)** · [Upgrade to the beta](docs/releases/v5.0-beta.2.md#upgrading) · [Set up a game](docs/PLAY.md)

For the stable release, see [FSR4Mac v4.8.3](https://github.com/pikandchute/fsr4-native-macos/releases/tag/crossover-v4.8.3).

**Apple Silicon · macOS 26 or later.** The published beta includes FSR 4. This branch supports [bundled and manually installed upscaler plugins](docs/UPSCALER_PLUGINS.md).

<p align="center">
  <img src="docs/images/fsr4mac.png" width="520" alt="FSR4Mac showing active FSR 4 Full upscaling and ANR 2× frame generation in Clair Obscur: Expedition 33"><br>
  <em>Simulated game activity and performance data.</em>
</p>

## Which games work?

| Where you play | What to look for in the game |
| --- | --- |
| Native Mac games, including Steam | **MetalFX Temporal** upscaling |
| Windows games through NotProton or CrossOver | **DLSS Super Resolution** |
| iOS games and recompilations (iOS 26 or later) | **FSR 4** support built into the game’s [IPA](docs/INTEGRATION.md#ios-ipa-builders) |

## What you can do

- **Set up and launch games with FSR 4 enabled.** Launch native Mac games directly from
  FSR4Mac or configure games you play through Steam or CrossOver.
- **Compare upscalers in the same scene.** Switch between FSR 4 Full, Lite, their Reduced Grid
  variants and the system default without restarting the game.
- **Monitor upscaling.** See whether FSR4Mac has loaded into the game and whether upscaling is
  active. Compare input and output resolution, FPS and the GPU time spent upscaling each
  frame.
- **Try experimental frame generation.** [ANR](tools/anr/README.md) offers 2× and 3× modes in
  games that use MetalFX frame interpolation. It requires a separate build.

## For developers

[MFXSwitch v2](third_party/mfxswitch/docs/MFXSWITCH.md) lets games and launchers use FSR4Mac or another
provider through MetalFX. See the [architecture diagrams](third_party/mfxswitch/docs/MFXSWITCH_ARCHITECTURE.md)
to compare integration options. The Runtime Bundled SDK includes Full and Full RG
for games and launchers. It defaults to Full RG without a provider. Lite and Lite RG are available through FSR4Mac’s macOS provider and the iOS library included in the app.

- **Games and recompilations** — Link the [Runtime SDK](third_party/mfxswitch/docs/MFXSWITCH_RUNTIME.md) and
  call `MFXSwitchInitialize()` before creating MetalFX objects. On macOS, the runtime
  can load the player’s default provider. On iOS, the app uses its bundled models.
- **Mac launchers** — [Inject the runtime](third_party/mfxswitch/docs/MFXSWITCH_LAUNCHER.md) at launch.
  The runtime loads the provider inside the game process.
- **Providers** — Use the [Provider SDK](third_party/mfxswitch/docs/MFXSWITCH_PROVIDER.md) to implement
  upscaling, denoising or frame generation.

[Hardware and performance](docs/HARDWARE.md) · [Build and benchmark](docs/DEVELOPMENT.md) · [MFXSwitch specification](third_party/mfxswitch/docs/MFXSWITCH.md) · [Release history](CHANGELOG.md)

## Credits

The Lossy network follows the numerical policy of the [FSR 4 performance project](https://github.com/zgauthier2000/fsr4-shader-performance-overrides) (`dll-2026-10-07`), implemented independently from MIT sources. [Model sources](third_party/fsr411/README.md) · [Quality improvements](docs/FSR411_QUALITY_UPDATE.md)
