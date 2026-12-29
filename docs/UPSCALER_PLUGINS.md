# Upscalers and weights

The macOS provider uses the [MFXSwitch upscaler plugin interface](https://github.com/mfxswitch/mfxswitch/blob/main/docs/MFXSWITCH_PLUGINS.md). Each plugin supplies one model. The app includes FSR 4 Full, Lite, both Reduced Grid variants and their weights. ANR frame generation works independently. The registered iOS framework includes all four FSR variants.

OmniScale accepts plugin manifest schemas 1 and 2. Both use plugin ABI 1. Existing schema 1 plugins keep working. If you use OmniScale v5.1.4 or earlier, update OmniScale before installing a schema 2 plugin.

## Get started

1. Run the package installer and open OmniScale from Applications. Choose **Make Default** if prompted and you want games to use this provider.
2. Open **Plugins → Manage Upscalers…**. On first launch OmniScale installs the four included FSR 4 plugins into the shared plugin store. This works offline. To add another, choose **Install Plugin… → Install from File…** for a local `.mfxplugin` bundle or a ZIP such as `Example.mfxplugin.zip`. The ZIP must contain a single `.mfxplugin` bundle at the top level. For a repository or appcast, choose **Install from URL…**.
3. Click **Missing weights** to open the [weight manager](#manage-weights) for the relevant files.
4. [Launch a game](PLAY.md) and check the activity row. Switch models in the picker while playing. An explicit selection made by the game takes precedence over the manager.

Set `"experimental": true` at the top level of a plugin manifest to show an **Experimental** badge in the picker and plugin manager. The flag defaults to false. Experimental plugins remain selectable, including through saved preferences. If the default Lite plugin is experimental and no preference is saved, OmniScale uses system MetalFX.

The picker groups recommended upscalers, reduced-grid models, other upscalers and MetalFX variants. It recommends FSR 4 Lite and Full only on GPUs with tensor acceleration. On other GPUs, Lite and Full appear under **Other Upscalers**. Supported MetalFX variants remain selectable even if no plugin has its required weights. It shows IDs when names collide and explains why an unavailable model is disabled. Saved FSR preferences still work when the corresponding plugin is installed. If a successful inventory check finds the selected plugin missing or unavailable, the manager switches to **Use system default**. Select the plugin again after restoring it or its weights. A game with its own bundled models can use its bundled default when this provider has no upscalers.

The manager checks metadata, signatures and declared requirements without running plugin code. Actual loading and encoding still depend on the game’s architecture, library validation, GPU and inputs. A failed encode falls back to system MetalFX.

## Install from URL

Paste a base GitHub repository URL such as `https://github.com/pikandchute/fsr4-mfxplugin` or a direct HTTPS link to an XML appcast. Repository discovery offers only `.mfxplugin.xml` assets from GitHub’s latest stable release. Choose **Continue**. OmniScale downloads and verifies each plugin to show its details before you select it. A single result is preselected. Check the plugins you want and choose **Install**.

The discovery feed, embedded update feed and ZIP must come from the same publisher. For example, only releases from `owner/repo` can distribute `io.github.owner.repo.full`. Forks need their own IDs. Other publishers must use their reverse domain, such as `org.example.renderer` for `example.org` or its subdomains. A local file can still be installed and used when its feed does not match, but that feed cannot supply updates.

Review each plugin’s ID and signing identity before installing. For URL imports, **Verified publisher** means the bundle passed Apple Developer ID validation or the archive signature matched the FSR 4 release key built into OmniScale. **Self signed** includes ad hoc signatures. A key supplied by the download alone cannot verify the publisher. Plugins run inside games for all accounts. Approve only sources you trust. After installation OmniScale uses the feed embedded in each plugin. See the [publishing convention](https://github.com/mfxswitch/mfxswitch/blob/main/docs/MFXSWITCH_PLUGINS.md#optional-github-plugin-discovery).

## Update plugins

In **Plugins → Manage Upscalers…**, plugins with a [Sparkle update feed](https://github.com/mfxswitch/mfxswitch/blob/main/docs/MFXSWITCH_PLUGINS.md#optional-sparkle-update-feeds) have two update controls.

- **Update Now** checks for and installs the newest compatible signed build.
- Enable **Automatically Update Plugins** in the OmniScale menu or the plugin manager to check for updates about once a day while OmniScale is running. The global switch starts off. The four included FSR 4 plugins are preselected. For other plugins, turn on **Automatic updates** individually. Turning off the global switch preserves those choices. The preference is per Mac account. An installed update applies to all accounts using this provider.

When automatic updates are enabled, open the plugin’s **…** menu to choose **Update Now**. The same menu contains **Remove…**. OmniScale remembers that choice across restarts and app updates. Plugins without feeds can be replaced using **Install Plugin…**.

OmniScale supports stable Sparkle RSS items with full ZIP enclosures, HTTPS URLs and Ed25519 signatures. OmniScale accepts ZIPs with a declared size up to 256 MiB. Sparkle verifies the ZIP against the public key in the installed plugin before extraction. OmniScale checks the bundle signature, signing team and ad hoc status, plugin and model IDs, build number, feed URL, public key, hardware, OS and required weights. A stable plugin cannot silently switch to an experimental build. If verification fails or weights are missing, the previous plugin stays active.

Restart games to use the update. Removing an included plugin keeps it disabled across launches. Choose **Restore Bundled Plugins** in the plugin manager to reinstall missing copies from the app. Approve feed or signing key changes by installing the new bundle manually.

## Benchmark upscalers

Choose **Plugins → Benchmark Upscalers…** and click **Run Benchmark**. Every run includes the system MetalFX default and the available FSR 4 Full, Lite, and reduced-grid variants. Your selected upscaler is included if it isn’t already on the list. Changing the selection during a run affects the next run. Close games and other GPU-heavy apps before comparing runs.

| Mac | Output resolutions |
| --- | --- |
| MacBook Neo and base M1, M2 or M3 | 900p, 1080p |
| M5 or later Pro, Max or Ultra | 1080p, 1440p, 4K |
| Other Macs | 1080p, 1440p |

The in-game monitor samples elapsed GPU time from the first upscaling pass through the last, including blits and waits for other queues. It averages recent samples. The benchmark uses a dedicated command buffer and reports a median, so the two readings can differ even at the same resolution.

Each cell runs the selected implementation in a separate helper process with deterministic color, motion and depth inputs at half the output width and height. The helper varies jitter, warms up for 10 frames, then reports the median Metal GPU time for 60 frames. Lower times mean less GPU time spent upscaling. Game rendering, frame generation, loading and output validation are outside the measurement. A plugin that declines a frame fails that test without a system MetalFX fallback.

Use the slider to set the system MetalFX baseline to **30, 40 or 60 FPS**. The bars compare estimated frame rates using the 1080p measurements as a reference. OmniScale subtracts the MetalFX time from the baseline frame time and adds each upscaler’s time. For example, at 40 FPS a frame takes 25 ms. An upscaler that costs 5 ms more would bring that to 30 ms, or about 33.3 FPS. This assumes a GPU-limited game with all other rendering costs unchanged. A dash means the measurements are missing or the baseline is infeasible.

## Manage weights

Choose **Plugins → Manage Weights…**. A missing-weight notice above the game list opens the relevant set. Missing files required only by experimental models appear in the Weight Manager without a main-window notice. The manager groups weights by model and shows which plugins use them. Full and Full RG share one set, as do Lite and Lite RG.

Select a model to see which files you need. Drag one or more DLLs, weight files or weight sets anywhere in the main window or the Weight Manager to import them across models. Dropping files on the main window opens the Weight Manager with the import results. You can also choose **Import DLL…** or **Import Files…** for individual files, or **Import Weight Set…** for a backup. All three actions accept the same files. Expand **Details** for hashes and compatible versions. DLL import reads the file as data without loading it. It requires no Wine, Python, shader compiler or GPU capture.

| Model | DLL | Files produced |
| --- | --- | --- |
| FSR 4.1.1 Full | `amd_fidelityfx_upscaler_dx12.dll` from AMD FSR SDK 2.3.0 | `initializers.bin` and `initializers-ultraperformance.bin` |
| FSR 4.1.2 Lite | `amdxcffx64.dll` or `amdvkffx64.dll` with the matching Lite initializers | `initializers-lite.bin` and `initializers-lite-ultraperformance.bin` |

The manager lists the files declared by installed plugins. Plugins can share a file by declaring the same weight model ID and SHA-256. Uninstalling the last plugin that needs a file removes it from the list and leaves the file on disk.

Installed plugins can supply filenames, source links and known build details through [optional manifest metadata](https://github.com/mfxswitch/mfxswitch/blob/main/docs/MFXSWITCH_PLUGINS.md#optional-dll-sources). Identical hints appear once per weight set.

### Scan other files for embedded weights

Use **Import Files…** or drop a file onto OmniScale. The manager scans only the file you choose. DLLs remain eligible regardless of their filename. Other files can contain embedded weights when their name matches a pattern supplied by an installed plugin.

Plugin authors can add exact names or patterns to the existing `dllSources` entry for a declared weight model ID. For example, this manifest fragment accepts an extensionless file named `Engine` and files such as `models-full-v2.bin`.

```json
{
  "dllSources": {
    "org.example.model": {
      "builds": [
        { "filename": "Engine" },
        { "filename": "models-*-v?.bin" }
      ]
    }
  }
}
```

OmniScale matches the entire filename without regard to case. `*` matches zero or more characters and `?` matches one. Directory paths are unsupported. ZIP and `.weightset` files use the backup importer. Individual weight files still work even if their names match a pattern.

For a matching non-DLL file, OmniScale scans only the corresponding weight sets. Each weight needs a rolling fingerprint, byte count and SHA-256. The manager reads up to a 600 MiB file as data and verifies a complete set before importing any of its extracted weights. The bytes must be present verbatim. OmniScale does not execute the file or decompress embedded data.

### Weight sets

Choose **Export Weights…**, then select **All Weights** for every verified weight in the shared store on this Mac, or **Used by Installed Plugins** for files required by any installed OmniScale plugin. Both options include verified files from incomplete sets.

The `.zip.weightset` archive contains one folder per weight model ID. Each folder contains the [BIP39-SHA filenames](https://github.com/mfxswitch/mfxswitch/blob/main/docs/MFXSWITCH_WEIGHTS.md#bip39-sha-filenames) used in the shared store. Plugins that share a directory share a single copy of each file. If two directories require the same bytes, both get a copy. The archive excludes plugins and DLLs.

Choose **Import Weight Set…** or drop a `.zip`, `.weightset` or `.zip.weightset` onto OmniScale. You can restore a structured backup before installing any plugins. The manager verifies each filename against the file contents and saves valid entries under the corresponding model ID. Restored files are immediately included in **All Weights**. They appear in the manager’s list when an installed plugin requires them.

Older flat archives and individual files still require an installed plugin to identify the destination. The importer checks the expected size and SHA-256 before publishing each file. It reuses valid files and links and replaces invalid entries without modifying symlink targets. An error on one entry does not roll back files already restored.

To derive a filename offline, run `python3 third_party/mfxswitch/tools/weight_name.py FILE`.

## Updates, removal and trust

Games load plugins only from the shared plugin store. The copies in `Contents/Resources/MFXSwitch/Upscalers` are installation media. A newer app can upgrade an unchanged default. Manual replacements and independently updated versions take precedence. Each manual installation requires explicit approval. The manager rejects two plugin IDs competing for the same model. **Remove** takes an entry out of the active catalog. Older builds stay on disk for running games until the Mac restarts. OmniScale cleans up verified inactive copies on the next launch. A store from an older manager without a boot record needs one launch to establish a baseline before the next restart. Shared weights are never removed automatically.

A game snapshots the catalog when its provider loads. It can switch among those models while running. Restart it to see a new installation, replacement or removal. A request for a new, unfamiliar model in an older session uses system MetalFX. Frame generation remains independent.

OmniScale stores each provider’s manual installations and active index under the following directory.

```text
/Library/Application Support/FSR4Mac/Plugins/<provider-id>/
  active.json
  <signed-executable-sha256>.mfxplugin/
```

Local and release provider IDs have separate indexes. The store is machine-wide. Every account using this provider can run code installed here. The installer creates the parent directory for administrator accounts. The manager stages the approved build and checks its seal and executable digest before publishing it. The provider checks them again on load. An ad hoc signature checks integrity without verifying a publisher. Only approve trusted sources. The manager rejects unsigned or broken bundles. It does not check notarization or pin publisher certificates.

## Build and test

The [FSR4 plugin repository](https://github.com/pikandchute/fsr4-mfxplugin) builds Full, Full RG, Lite and Lite RG. With both repositories checked out side by side, run the following from the manager directory after building the [Local app](DEVELOPMENT.md#manager-build).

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
bash tests/plugins/framegen.sh "$fixture" "$HOME/Library/Application Support/fsr4-native-macos/FrameGenerators/anr/Contents/Resources/runtime"
python3 tests/plugins/external.py "$fixture" "$app"
```

The first check passes plugin output into ANR and requires an existing ANR import. The second uses the app’s production provider and manager helper. It requires the installed machine-wide plugin directory, write access and all four shared FSR weights. It creates a temporary provider-specific directory, removes it on exit and leaves the provider registry unchanged. Pass a third argument to test bundles from a different directory.
