# Testing upscaler plugins in FSR4Mac Local

The Local preview supports the [draft MFXSwitch upscaler plugin interface](../third_party/mfxswitch/docs/MFXSWITCH_PLUGINS.md). One macOS bundle supplies one model. FSR4Mac keeps its built-in models and frame generator available. This preview uses manual installation and updates.

## Try the reference plugins

1. Install the Local package in Applications, launch FSR4Mac Local and make it the default provider for testing. A previous spike’s loose bundles are ignored.
2. Open **Upscaler Plugins…** from the app menu or **Manage Upscaler Plugins…** in the model picker. Choose **Install Plugin…**, select a `.mfxplugin` bundle and review its identity. Install Full, Full RG or both.
3. Expand **Required weights** to see each file’s model, size, digest and availability. The manager normally installs these models’ shared initializers on first launch.
4. Launch a game. Select **FSR 4 Full RG** and look for **Full RG (plugin)** in the live activity row. Switch to **FSR 4 Full** to see **Full (plugin)**, then try built-in **Lite RG**. The game must be following the provider for manager changes to affect it. An explicit game selection takes precedence.

An installed plugin for a built-in ID takes that model’s place in the current process when it loads successfully. A missing or rejected plugin leaves the built-in available. Distinct IDs appear in the picker’s plugin section. The manager checks metadata, signatures and declared requirements without running plugin code. Actual loading and encoding still depend on the game’s architecture, library validation, GPU and inputs. A failed encode falls back to system MetalFX.

## Import weights

Use **Import Weights…** under a plugin’s required weights to select a single file with any ordinary filename, or a ZIP ending in `.zip` or `.weightset` (including `.zip.weightset`). Place each file at the archive root under its lowercase SHA-256 digest without a filename extension.

The importer reads only missing digests declared by that plugin. It verifies the uncompressed size and SHA-256 before publishing each file to the [shared weight store](../third_party/mfxswitch/docs/MFXSWITCH_WEIGHTS.md). Unrelated members are ignored. Conflicts leave existing files and links intact. Check the refreshed list after import. Each successful file remains available even if another entry conflicts.

## Updates, removal and trust

Install another build with the same plugin and model IDs to update it. Each update requires explicit approval. The manager rejects two plugin IDs competing for the same model. **Remove** takes an entry out of the active catalog. Older builds stay on disk so games can open their resources later. Shared weights are never removed automatically.

A game snapshots the catalog when its provider loads. It can switch among those models while running. Restart it to see a new installation, replacement or removal. A request for a new, unfamiliar model in an older session uses system MetalFX. Frame generation remains independent.

FSR4Mac stores each provider’s active index and immutable builds under the following directory.

```text
/Library/Application Support/FSR4Mac/Plugins/<provider-id>/
  active.json
  <signed-executable-sha256>.mfxplugin/
```

Local and release provider IDs have separate indexes. The store is machine-wide. Every account using this provider can run code installed here. The installer creates the parent directory for administrator accounts. The manager stages the approved build and checks its seal and executable digest before publishing it. The provider checks them again on load. An ad hoc signature checks integrity without verifying a publisher. Only approve trusted sources. The preview rejects unsigned or broken bundles. It does not check notarization or pin publisher certificates.

## Build and test

Build the [manager](NATIVE_RUNTIME.md#manager-build) first. From the repository root, choose fresh output paths for the reference bundles.

```sh
app='dist/local/FSR4Mac Local.app'
runtime="$app/Contents/Resources/NativeRuntime"
python3 tools/native/build_upscaler_plugin.py "$runtime" build/FullRG.mfxplugin --model full-rg
python3 tools/native/build_upscaler_plugin.py "$runtime" build/Full.mfxplugin --model full
make test-upscaler-plugins
make test-upscaler-plugins-gpu PLUGIN_TEST_APP="$app"
```

The two reference builds use the same [FSR 4.1.1 implementation](../src/plugins/FSR411Plugin.mm). Both contain shader graphs and packed model resources. They obtain the two original initializer files from the provider. These local test bundles are separate from release artifacts.

The GPU suite prints its fixture directory. It compares both plugins against built-in output, checks resets and live switching, and repeats the comparison in App Sandbox. It assigns Full a test-only ID to exercise adding an unfamiliar model. Use these optional checks with the fixture directory printed by the test.

```sh
bash tests/plugins/framegen.sh "$fixture" "$HOME/Library/Application Support/fsr4-native-macos/ANR/current"
python3 tests/plugins/external.py "$fixture" "$app"
```

The first check passes plugin output into ANR and requires an existing ANR import. The second uses the app’s production provider and manager helper. It requires the installed machine-wide plugin directory, write access and the two shared Full weights. It creates a temporary provider-specific directory, removes it on exit and leaves the provider registry unchanged.

To exercise the actual two reference bundles instead of the test-only model ID, pass a third argument to the external check. Use the directory containing `Full.mfxplugin` and `FullRG.mfxplugin`. This also verifies the activity labels and that both existing model IDs remain unique.
