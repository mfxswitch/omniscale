# Frame generator plugins in OmniScale (experimental)

OmniScale loads 2× frame generators as plugins. The bundle format and the callbacks are in the MFXSwitch specification under
[Frame generator plugins](https://github.com/mfxswitch/mfxswitch/blob/main/docs/MFXSWITCH_FRAME_GENERATORS.md).
Build against the [header](../third_party/mfxswitch/src/runtime/MFXSwitchFrameGenerator.h) in this checkout.
This page covers what is specific to OmniScale.

## Install and select a plugin

Open **Plugins → Manage Frame Generators…** and choose **Install from File…**. Select a local `.mfxframegen` bundle,
review its name, version, ID and digest, and install only code you trust. A build with the ID of an installed
generator replaces it, and stays selected if the old one was. Remove a generator from its **⋮** menu.

Select a generator under **Frame Generation** in the main window, or choose **Use system default** to turn it off.
Keep frame generation enabled inside the game. Running games switch once the new plugin is ready.

The manager checks the signature for integrity, including ad hoc signatures. It does not authenticate a publisher.
Installation is per user. ZIP files and installation from a URL are not supported for generators yet.

## Updates

A generator with the optional [update settings](https://github.com/mfxswitch/mfxswitch/blob/main/docs/MFXSWITCH_FRAME_GENERATORS.md#publish-updates)
in its `Info.plist` can update from its own appcast. Turn on **Automatic updates** for the plugin, or choose
**Update Now**. **Automatically Update Plugins** is shared with upscalers. The archive must be signed with the
installed plugin's key and come from the publisher its ID names. An updated generator stays selected, and
running games switch to the new version.

## Bundled generators

The app can include generators in `Contents/Resources/FrameGenerators`. OmniScale installs them on first launch
without selecting them, and they update from their own feeds like any other plugin. An app update replaces a
bundled generator only if the installed copy is the one the app put there and the new build is higher. Builds
installed by the user or from the feed are kept. A removed generator stays removed until the user chooses
**Restore Bundled Plugins**. `FrameGenerators/bundled.json` records what was offered.

Pass `--generators DIR` to `build_app.py`, or stage the bundles in `build/ReleaseFrameGenerators`.

## Storage and loading

Approved builds are stored under `FrameGenerators/<digest>` in OmniScale's Application Support folder. The digest is
the lowercase SHA-256 of one `<relative path>\0<SHA-256 of contents>\n` entry per file, sorted by path bytes and
skipping `.DS_Store`. It covers resources because they can select shaders and models. The selection is
`mode=plugin:<digest>` in `dist/crossover/fg-settings.conf`.

Only the provider loads plugin code. It checks the digest before each load. When the selection changes, it loads the
new build and calls `prepare` for the game's current setup on a background queue, then swaps generators between
frames. If the build is missing, damaged or incompatible, or `prepare` returns false, MetalFX draws instead.

## Test

`make test-frame-generator FG_PLUGIN=/path/to/FSR3.mfxframegen` switches between stub plugins in the middle of a
stream, then runs an isolated install and GPU test of the reference implementation. It checks both depth
conventions, history reset, fallback, quitting and a modified bundle.

## ANR

ANR is also a generator plugin, but OmniScale builds it on the user's Mac. The app ships ANR's code in
`Contents/Resources/ANRPlugin` without a model. After the user imports the FG-V.B20 release, the manager adds
the converted runtime, installs the bundle and points `FrameGenerators/anr` at it. When an app update brings
new ANR code, the manager rebuilds the bundle at launch with the model already inside it. Imports from v5.3
are not used, so those users import the release once more. The saved modes stay `anr` and `anr3x`.

ANR 3× uses a private interface between OmniScale and this build. It is not part of the plugin ABI.
