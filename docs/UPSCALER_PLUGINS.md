# Testing upscaler plugins in FSR4Mac Local

The Local preview supports the [draft MFXSwitch upscaler plugin interface](../third_party/mfxswitch/docs/MFXSWITCH_PLUGINS.md). One macOS bundle supplies one model. The macOS provider loads upscalers from the app and from the manager’s plugin store. Bundled plugins ship with the app. There is no background update check. With no plugins, games without bundled models use system MetalFX. ANR frame generation works independently. The iOS framework still includes all four FSR models.

## Try the reference plugins

1. Install the Local package in Applications, launch FSR4Mac Local and make it the default provider for testing. A previous spike’s loose bundles are ignored.
2. Open **Upscaler Plugins…** from the app menu or **Manage Upscaler Plugins…** in the model picker. Look for **Bundled** beside plugins included in the app. To add another, choose **Install Plugin…**, select a `.mfxplugin` bundle and review its identity.
3. Expand **Required weights** to see each file’s model, size, digest and availability. The manager normally installs these models’ shared initializers on first launch.
4. Launch a game. Select **FSR 4 Full RG** and look for **Full RG (plugin)** in the live activity row. Switch to **FSR 4 Full** to see **Full (plugin)**, then try **Lite RG** if installed. The game must be following the provider for manager changes to affect it. An explicit game selection takes precedence.

The picker lists all plugins together above the MetalFX options. It shows IDs when names collide and explains why an unavailable model is disabled. Saved FSR preferences still work when the corresponding plugin is installed. If the selected model is missing or rejected, games following this provider use system MetalFX. A game with its own bundled models can use its bundled default when this provider has no upscalers.

The manager checks metadata, signatures and declared requirements without running plugin code. Actual loading and encoding still depend on the game’s architecture, library validation, GPU and inputs. A failed encode falls back to system MetalFX.

## Import weights

Use **Import Weights…** under a plugin’s required weights to select a single file with any ordinary filename, or a ZIP ending in `.zip` or `.weightset` (including `.zip.weightset`). Place each file at the archive root using its [BIP39-SHA filename](../third_party/mfxswitch/docs/MFXSWITCH_WEIGHTS.md#bip39-sha-filenames). The manager shows the three words first and lets you copy the complete filename. ZIPs with older bare SHA-256 names also work.

To derive the filename offline, run `python3 third_party/mfxswitch/tools/weight_name.py FILE`. For example, the Preset E files start with `clock-drop-myth` and `camp-focus-again`.

The importer reads only missing digests declared by that plugin. It verifies the uncompressed size and SHA-256 before publishing each file to the [shared weight store](../third_party/mfxswitch/docs/MFXSWITCH_WEIGHTS.md). Unrelated members are ignored. Conflicts leave existing files and links intact. Check the refreshed list after import. Each successful file remains available even if another entry conflicts.

## Updates, removal and trust

A manual installation with matching plugin and model IDs overrides the copy in the app, even after an app upgrade. Remove the override to return to the bundled version. Bundled copies live in `Contents/Resources/MFXSwitch/Upscalers` and cannot be removed individually. Each manual installation requires explicit approval. The manager rejects two plugin IDs competing for the same model. **Remove** takes an entry out of the active catalog. Older builds stay on disk so games can open their resources later. Shared weights are never removed automatically.

A game snapshots the catalog when its provider loads. It can switch among those models while running. Restart it to see a new installation, replacement or removal. A request for a new, unfamiliar model in an older session uses system MetalFX. Frame generation remains independent.

FSR4Mac stores each provider’s manual installations and active index under the following directory.

```text
/Library/Application Support/FSR4Mac/Plugins/<provider-id>/
  active.json
  <signed-executable-sha256>.mfxplugin/
```

Local and release provider IDs have separate indexes. The store is machine-wide. Every account using this provider can run code installed here. The installer creates the parent directory for administrator accounts. The manager stages the approved build and checks its seal and executable digest before publishing it. The provider checks them again on load. An ad hoc signature checks integrity without verifying a publisher. Only approve trusted sources. The preview rejects unsigned or broken bundles. It does not check notarization or pin publisher certificates.

## Build and test

The [FSR4 plugin repository](https://github.com/pikandchute/fsr4-mfxplugin) builds Full, Full RG, Lite and Lite RG. With both repositories checked out side by side, run the following from the manager directory after building the [Local app](NATIVE_RUNTIME.md#manager-build).

```sh
make -C ../fsr4-mfxplugin plugins
make test-upscaler-plugins
make test-upscaler-plugins-gpu
```

Set `FSR4_PLUGIN_DIR` to use prebuilt bundles from a different directory. The GPU test starts with an empty store and verifies the system fallback. It then installs all four FSR plugins into that isolated store and compares output and history across sandboxed and unsandboxed processes.

Use the printed fixture directory for these optional checks.

```sh
app='dist/local/FSR4Mac Local.app'
bash tests/plugins/framegen.sh "$fixture" "$HOME/Library/Application Support/fsr4-native-macos/ANR/current"
python3 tests/plugins/external.py "$fixture" "$app"
```

The first check passes plugin output into ANR and requires an existing ANR import. The second uses the app’s production provider and manager helper. It requires the installed machine-wide plugin directory, write access and all four shared FSR weights. It creates a temporary provider-specific directory, removes it on exit and leaves the provider registry unchanged. Pass a third argument to test bundles from a different directory.
