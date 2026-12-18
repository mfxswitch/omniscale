# Upscalers and weights

The macOS provider uses the [MFXSwitch upscaler plugin interface](../third_party/mfxswitch/docs/MFXSWITCH_PLUGINS.md). Each plugin supplies one model. The app includes FSR 4 Full, Lite, both Reduced Grid variants and their weights. ANR frame generation works independently. The registered iOS framework includes all four FSR variants.

## Get started

1. Run the package installer and open OmniScale from Applications. Choose **Make Default** if prompted and you want games to use this provider.
2. Open **Manage Upscaler Plugins…** in the app menu. **Bundled** identifies plugins included with the app. To add another, choose **Install Plugin…**, select a trusted `.mfxplugin` bundle and review its identity.
3. Expand **Required weights** to see each file’s model, size, digest and availability. Use [Manage Weights…](#manage-weights) to supply missing files.
4. [Launch a game](PLAY.md) and check the activity row. Switch models in the picker while playing. An explicit selection made by the game takes precedence over the manager.

Set `"experimental": true` at the top level of a plugin manifest to show an **Experimental** badge in the picker and plugin manager. The flag defaults to false. Experimental plugins remain selectable, including through saved preferences. If the default Lite plugin is experimental and no preference is saved, OmniScale uses system MetalFX.

The picker groups recommended upscalers, reduced-grid models, other upscalers and MetalFX variants. It recommends FSR 4 Lite and Full only on GPUs with tensor acceleration. On other GPUs, Lite and Full appear under **Other Upscalers**. Supported MetalFX variants remain selectable even if no plugin has its required weights. It shows IDs when names collide and explains why an unavailable model is disabled. Saved FSR preferences still work when the corresponding plugin is installed. If a successful inventory check finds the selected plugin missing or unavailable, the manager switches to **Use system default**. Select the plugin again after restoring it or its weights. A game with its own bundled models can use its bundled default when this provider has no upscalers.

Bundled models update with the app. There is no background plugin updater. The manager checks metadata, signatures and declared requirements without running plugin code. Actual loading and encoding still depend on the game’s architecture, library validation, GPU and inputs. A failed encode falls back to system MetalFX.

## Benchmark upscalers

Choose **Benchmark Upscalers…** in the app menu and click **Run Benchmark**. The benchmark tests available FSR 4 Full, Lite, and both reduced-grid variants. It leaves the selected upscaler unchanged. Close games and other GPU-heavy apps before comparing runs.

| Mac | Output resolutions |
| --- | --- |
| MacBook Neo and base M1, M2 or M3 | 900p, 1080p |
| M5 or later Pro, Max or Ultra | 1080p, 1440p, 4K |
| Other Macs | 1080p, 1440p |

Each cell runs the approved plugin in a separate helper process with deterministic color, motion and depth inputs at half the output width and height. The helper varies jitter, warms up for 10 frames, then reports the median Metal GPU time for 60 frames. Lower times mean less GPU time spent upscaling. Game rendering, frame generation, loading and output validation are outside the measurement. A plugin that declines a frame fails that test without a system MetalFX fallback.

## Manage weights

Choose **Manage Weights…** in the app menu. A missing-weight notice above the game list opens the relevant set. Missing files required only by experimental models appear in the Weight Manager without a main-window notice. The manager groups weights by model and shows which plugins use them. Full and Full RG share one set, as do Lite and Lite RG.

Select a model to see which files you need. Drag one or more DLLs, weight files or weight sets anywhere in the main window or the Weight Manager to import them across models. Dropping files on the main window opens the Weight Manager with the import results. You can also choose **Import DLL…** or **Import Files…** for individual files, or **Import Weight Set…** for a backup. All three actions accept the same files. Expand **Details** for hashes and compatible versions. DLL import reads the file as data without loading it. It requires no Wine, Python, shader compiler or GPU capture.

| Model | DLL | Files produced |
| --- | --- | --- |
| FSR 4.1.1 Full | `amd_fidelityfx_upscaler_dx12.dll` from AMD FSR SDK 2.3.0 | `initializers.bin` and `initializers-ultraperformance.bin` |
| FSR 4.1.2 Lite | `amdxcffx64.dll` or `amdvkffx64.dll` with the matching Lite initializers | `initializers-lite.bin` and `initializers-lite-ultraperformance.bin` |

The manager lists the files declared by installed plugins. Plugins can share a file by declaring the same weight model ID and SHA-256. Uninstalling the last plugin that needs a file removes it from the list and leaves the file on disk.

The [DLL reference](../tools/installer/Resources/DLLCatalog.json) supplies FSR download hints. For any installed plugin that declares rolling fingerprints, the manager can locate matching bytes in a DLL without knowing the DLL version. It checks the size and SHA-256 of every file before importing a complete model set. Plugins prepare their runtime layouts in memory.

### Weight sets

Choose **Export Weights…**, then select **All Weights** for every verified weight in the shared store on this Mac, or **Used by Installed Plugins** for files required by any installed OmniScale plugin. Both options include verified files from incomplete sets.

The `.zip.weightset` archive contains one folder per weight model ID. Each folder contains the [BIP39-SHA filenames](../third_party/mfxswitch/docs/MFXSWITCH_WEIGHTS.md#bip39-sha-filenames) used in the shared store. Plugins that share a directory share a single copy of each file. If two directories require the same bytes, both get a copy. The archive excludes plugins and DLLs.

Choose **Import Weight Set…** or drop a `.zip`, `.weightset` or `.zip.weightset` onto OmniScale. You can restore a structured backup before installing any plugins. The manager verifies each filename against the file contents and saves valid entries under the corresponding model ID. Restored files are immediately included in **All Weights**. They appear in the manager’s list when an installed plugin requires them.

Older flat archives and individual files still require an installed plugin to identify the destination. The importer checks the expected size and SHA-256 before publishing each file. It reuses valid files and links and replaces invalid entries without modifying symlink targets. An error on one entry does not roll back files already restored.

To derive a filename offline, run `python3 third_party/mfxswitch/tools/weight_name.py FILE`.

## Updates, removal and trust

A manual installation with matching plugin and model IDs overrides the copy in the app, even after an app upgrade. Remove the override to return to the bundled version. Bundled copies live in `Contents/Resources/MFXSwitch/Upscalers` and cannot be removed individually. Each manual installation requires explicit approval. The manager rejects two plugin IDs competing for the same model. **Remove** takes an entry out of the active catalog. Older builds stay on disk so games can open their resources later. Shared weights are never removed automatically.

A game snapshots the catalog when its provider loads. It can switch among those models while running. Restart it to see a new installation, replacement or removal. A request for a new, unfamiliar model in an older session uses system MetalFX. Frame generation remains independent.

OmniScale stores each provider’s manual installations and active index under the following directory.

```text
/Library/Application Support/FSR4Mac/Plugins/<provider-id>/
  active.json
  <signed-executable-sha256>.mfxplugin/
```

Local and release provider IDs have separate indexes. The store is machine-wide. Every account using this provider can run code installed here. The installer creates the parent directory for administrator accounts. The manager stages the approved build and checks its seal and executable digest before publishing it. The provider checks them again on load. An ad hoc signature checks integrity without verifying a publisher. Only approve trusted sources. The manager rejects unsigned or broken bundles. It does not check notarization or pin publisher certificates.

## Build and test

The [FSR4 plugin repository](https://github.com/pikandchute/fsr4-mfxplugin) builds Full, Full RG, Lite and Lite RG. With both repositories checked out side by side, run the following from the manager directory after building the [Local app](NATIVE_RUNTIME.md#manager-build).

```sh
make -C ../fsr4-mfxplugin plugins
make test-upscaler-plugins
make test-upscaler-plugins-gpu
```

Set `TEST_FSR_FULL_DLL` to the path of a compatible DLL when running `make test-upscaler-plugins` to check extraction in a temporary registry. The default test uses synthetic weights declared by two plugins sharing the same files.

Set `FSR4_PLUGIN_DIR` to use prebuilt bundles from a different directory. The GPU test starts with an empty store and verifies the system fallback. It then installs all four FSR plugins into that isolated store and compares output and history across sandboxed and unsandboxed processes.

Use the printed fixture directory for these optional checks.

```sh
app='dist/local/OmniScale Local.app'
bash tests/plugins/framegen.sh "$fixture" "$HOME/Library/Application Support/fsr4-native-macos/ANR/current"
python3 tests/plugins/external.py "$fixture" "$app"
```

The first check passes plugin output into ANR and requires an existing ANR import. The second uses the app’s production provider and manager helper. It requires the installed machine-wide plugin directory, write access and all four shared FSR weights. It creates a temporary provider-specific directory, removes it on exit and leaves the provider registry unchanged. Pass a third argument to test bundles from a different directory.
