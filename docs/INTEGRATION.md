# Build a game with OmniScale installed

Install OmniScale and open it once on the build Mac. If prompted, choose
**Make Default**. The paths below assume OmniScale is the default provider.
The installer puts the frameworks under
`/Library/Application Support/MFXSwitch/default`.

## Mac games

Link `macOS/MFXSwitchRuntime.framework` directly into the game executable
with **Do Not Embed**. This static framework loads the selected provider at
launch. The game needs no copies of the models.

## iOS IPA builders

Link `iOS/MFXSwitchRuntime.framework` directly into the game executable
with **Do Not Embed**. Copy the framework’s `MFXSwitch.bundle` into the
app’s root before signing. It includes Full, Lite and both Reduced Grid
variants. The installed game runs independently of the Mac.

These steps apply to games and recompilation projects that integrate the
framework directly. [nxnative](NXNATIVE.md) currently supports OmniScale
only in Mac builds.

## Integration guides

Follow the [Runtime SDK guide](https://github.com/mfxswitch/mfxswitch/blob/main/docs/MFXSWITCH_RUNTIME.md)
for initialization and model selection. For games launched through another
app, see the [launcher guide](https://github.com/mfxswitch/mfxswitch/blob/main/docs/MFXSWITCH_LAUNCHER.md).
