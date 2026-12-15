# MFXSwitch for CrossOver

Use CrossOver 24 or later with D3DMetal. The installer enables the model-free
MFXSwitch launcher for the bottles you select. It ships no models. Install a
compatible x86_64 or universal provider and select it as the MFXSwitch default
for your account. In FSR4Mac, choose **MFXSwitch → Make Default**.

## Install or upgrade

1. Quit the games and close all bottles sharing the CrossOver app.
2. In FSR4Mac, choose **Install** or **Reinstall** for each bottle you want to
   enable. When upgrading a shared framework, older FSR-only bottles need to
   be reinstalled individually. Other bottles remain on system MetalFX.
3. Start the game in CrossOver and enable **DLSS Super Resolution**. Change
   models and frame generation in the provider’s manager. Restart the game
   after changing the default provider or importing ANR.

Without a compatible default provider, the game uses system MetalFX. Switching
providers does not require reinstalling the bottle. Reinstall after a CrossOver
update replaces its framework. To disable integration, choose **Remove…**.

## Standalone ZIP

Run these commands from the extracted folder. Replace Steam with your bottle’s
name or supply the full path to its cxbottle.conf.

```sh
bottle="$HOME/Library/Application Support/CrossOver/Bottles/Steam/cxbottle.conf"
./CrossOver/fsr4-bottle install --bottle "$bottle" --crossover "/Applications/CrossOver.app"
```

To remove the integration, close all affected bottles and run

```sh
./CrossOver/fsr4-bottle restore --bottle "$bottle"
```

## How it works

The installer sets `MFXSWITCH_ENABLED=1` and `D3DM_ENABLE_METALFX=1` in the
chosen bottle. D3DMetal loads `libMFXSwitchRuntimeOptIn.dylib`. The runtime stays
inactive unless explicitly enabled. It follows the account’s
`~/Library/Application Support/MFXSwitch/default` symlink inside the game.

- CrossOver 24/25 normally supports `D3DMETAL_FRAMEWORK_PATH`. The installer
  redirects the bottle to a patched copy and leaves the app untouched.
- CrossOver 26 normally needs the shared framework in CrossOver.app. The
  installer keeps `D3DMetal.fsr4-original` next to the binary. Removing the
  last configured bottle restores that backup. If macOS denies write access,
  check **System Settings → Privacy & Security → App Management** for the app
  running the installer.

The installer keeps bottle configuration backups and installation records
under `~/Library/Application Support/fsr4-native-macos/dist/crossover/`.
It leaves existing model files and personal settings in place on upgrade.
