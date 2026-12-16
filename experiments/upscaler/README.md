# Live upscaler switching experiment

Use an Apple Silicon Mac with Xcode and a regular FSR4Mac Local build.
Install the regular Local package and launch it once to publish both
models' initializers. Keep the original build as the reference renderer.

```sh
bash experiments/upscaler/test.sh "dist/local/FSR4Mac Local.app"
```

The script prints a fresh directory under `build/`. Each plugin exposes
one model and one entry point, `get_upscaler_v1`. The provider reads both
manifests at startup and uses handle-local symbol lookup. Both libraries
stay loaded. Each scaler owns state for its current model only. A change
of model index makes the Runtime release that state through the previous
plugin and reset history on the next encode.

The test compares Full RG and Lite RG against the built-in models in a
separate process. It checks first-frame output and temporal history,
explicit selections, MetalFX fallback, manager preference changes and
Metal 4 switching where available. The plugin bundles include packed
parameters, RG tables and shaders. Initializers come from the shared store.

## Machine-wide plugin test

Set `spike` to the printed directory. From the repository root run

```sh
bash experiments/upscaler/installer/install.sh "$spike"
bash experiments/upscaler/installer/external.sh "$spike" "dist/local/FSR4Mac Local.app"
```

The first command adds missing plugins under
`/Library/Application Support/FSR4Mac/Plugins/` and preserves existing
copies. The second runs a sandboxed renderer against those installed copies
and builds a test installer under `dist/plugin-spike/`.

Quit the game and Local manager, install the switching package and launch
FSR4Mac Local. Start the game with the Local provider as default. While
rendering, alternate between **Full RG** and **Lite RG** in the manager.
While frames are active the game row shows the plugin that encoded the
frame, plus GPU time when classic Metal counter sampling is available.
The regular Full and Lite choices are aliases for their RG variants in this
experiment. System and other MetalFX choices use the game's system scaler.
An explicit game selection takes precedence over manager changes.

This trusted local experiment has two fixed plugin paths. It leaves
frame generation, third-party trust and automatic updates for later.
Install the regular Local package again to restore all models and ANR.
