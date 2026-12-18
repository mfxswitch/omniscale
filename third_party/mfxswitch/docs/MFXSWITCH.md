# MFXSwitch

MFXSwitch lets you bring upscalers like DLSS and FSR 4 to your macOS game, recompilation or launcher through MetalFX.

If you’re building a game, integrate MFXSwitch once and keep your existing MetalFX calls. If you maintain a Mac launcher, you can bring the same features to existing MetalFX games without changing their code. This includes Windows games running through CrossOver or Wine when the compatibility layer translates DLSS calls to MetalFX.

Players can install a **provider** once on their Mac and use new models across compatible games without waiting for game updates. A provider can also supply an FSR or DLSS port that relies on model weights you can’t redistribute with your game or launcher.

## How it works

A **manager** such as OmniScale registers a **provider** for all accounts on this Mac. A provider can handle temporal upscaling, frame generation or both.

The **MFXSwitch Runtime** connects a game to the player’s chosen provider. The provider installs the MetalFX hooks unless the runtime bundles models. Developers can link the runtime into a game or recompilation using the **Runtime SDK**. For an existing MetalFX game, a **launcher** can inject the provider directly, use a small loader to find the default provider, or supply a runtime with bundled models. The game’s security settings must allow injection.

On macOS, games and launchers can bundle models so players can use them without installing a provider. By default, the runtime follows the provider’s upscaling selection when available, then falls back to a bundled model or system MetalFX. On iOS, games ship with their models and run without an external provider.

## Guides

| Guide | Integration |
| --- | --- |
| [Runtime SDK](MFXSWITCH_RUNTIME.md) | Your game or recompilation can use third-party upscalers through its existing MetalFX calls. |
| [MFXSwitch integration for game launchers](MFXSWITCH_LAUNCHER.md) | Your launcher can inject the runtime to give players access to FSR 4 and DLSS in MetalFX games, including Windows games that route DLSS calls through MetalFX. |
| [Provider SDK](MFXSWITCH_PROVIDER.md) | Your provider can supply upscaling or frame generation across compatible games. |

## Reference

| Specification | Coverage |
| --- | --- |
| [Architecture](MFXSWITCH_ARCHITECTURE.md) | Diagrams showing how games and launchers use the runtime, bundled models and providers |
| [Registry](MFXSWITCH_REGISTRY.md) | Provider registration, manifest fields and well-known model IDs |
| [Weights](MFXSWITCH_WEIGHTS.md) | Shared weight storage and file verification |
| [Upscaler plugins (draft)](MFXSWITCH_PLUGINS.md) | Optional macOS bundle format and provider interface for individual models |
