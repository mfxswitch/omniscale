# Engine frame generator plugins (experimental ABI 1)

Build an engine-integrated 2× generator with [MFXSwitchFrameGenerator.h](../third_party/mfxswitch/src/runtime/MFXSwitchFrameGenerator.h).
OmniScale's provider receives MetalFX interpolation calls from games and translation layers.
The game schedules the additional presentation. A game using only upscaling will never call this plugin.
Capture of final presents for games without frame generation is outside ABI 1.

## Local installation

Build the provider and manager from the same checkout. In **Frame Generation → Install Frame Generator…** select a local
`.mfxplugin` directory, review the name, version and bundle digest, and install only trusted code. The picker
lists installed versions. Select one to activate it, choose **Use system default** to turn it off, or use the trash
icon to remove it. A loaded image stays mapped until game exit. Restart the game after replacing a build.
Keep frame generation enabled inside the game.

The manager checks the signature for integrity, including ad hoc signatures. It does not authenticate a publisher.
These plugins execute with the game's privileges. Local installation is per user. There is no URL feed or automatic
update support for generators yet. Upscaler plugins use their existing store.

## Bundle layout

- `Contents/MacOS/Generator` is a signed, self-contained Mach-O dylib. Include arm64 and x86_64 for native and Rosetta games.
- `Contents/Resources/manifest.json` is UTF-8 JSON. Example follows below.
- `Contents/Resources/Notices.txt` is an optional plain-text file for license notices.
- Other regular files are installed too, up to 4096 files and 256 MB in total. Symbolic links are rejected.
  Find resources relative to the executable, for example with `dladdr`.

```json
{
  "schemaVersion": 1, "type": "frame-generator", "abi": 1,
  "id": "org.example.generator", "name": "Example", "version": "0.1.0", "multiplier": 2
}
```

The installer stores approved builds under `FrameGenerators/<digest>` in OmniScale's Application Support folder.
The digest is the lowercase SHA-256 of one `<relative path>\0<SHA-256 of contents>\n` entry per file, sorted by path
bytes and skipping `.DS_Store`. The selector is `mode=plugin:<digest>` in `dist/crossover/fg-settings.conf`.
Only the provider loads code. It resolves the fixed executable path, verifies the digest and calls
`mfxswitch_get_frame_generator(1)`. Return an immutable process-lifetime table, or NULL for an unknown ABI.
Use the manifest ID for the table identifier. No provider ABI changes are needed.

## Encoding

The provider serializes calls and supplies a per-interpolator state pointer, initially NULL. Borrow the MetalFX
interpolator, device and command buffer for the call. Respect reset, changes in dimensions and depth convention.
Never commit the host command buffer, retain the interpolator or present drawables.

- Return `MFXSwitchGenerated` after encoding a complete output.
- Return `MFXSwitchPriming` after capturing history. The runtime invokes MetalFX with reset for that frame.
- Return `MFXSwitchUseSystem` before encoding any work when inputs or command buffers are unsupported.
  The host releases non-null state after fallback, on a plugin change or when the stream ends.

Run `make test-frame-generator FG_PLUGIN=/path/to/FSR31.mfxplugin` for an isolated install and GPU test of
the reference implementation. The test checks both depth conventions, history reset, fallback and a modified binary.

## ANR

ANR is also a generator plugin, but OmniScale builds it on the user's Mac. The app ships ANR's code in
`Contents/Resources/ANRPlugin` without a model. After the user imports the FG-V.B20 release, the manager adds
the converted runtime, installs the bundle and points `FrameGenerators/anr` at it. At launch the manager
repeats this step when the import or its own ANR code changed. The saved modes stay `anr` and `anr3x`.

ANR 3× uses a private interface between OmniScale and this build. It is not part of the plugin ABI.
