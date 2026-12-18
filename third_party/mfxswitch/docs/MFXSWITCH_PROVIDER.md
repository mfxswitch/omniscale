# MFXSwitch Provider SDK for macOS

Build a provider to make your upscaler or frame generator available to macOS games that use MFXSwitch. You implement the model once and ship a dylib with a manifest. The provider installs the MetalFX hooks unless the game or launcher uses a [Runtime with bundled models](MFXSWITCH_RUNTIME.md).

You can also load [upscaler plugins](MFXSWITCH_PLUGINS.md) and expose their models through the same provider table. The game needs no extra API.

## Build the example provider

On macOS 26 or later with Xcode 27, run `make mfxswitch-sdks` from the MFXSwitch source checkout. Extract `build/MFXSwitchSDKs/MFXSwitchProvider.zip` and run `make test` in the folder containing `Provider.m`. The test loads your local build without changing the player’s registry.

```text
Loaded com.example.bilinear
Selected com.example.bilinear.scale
```

The example uses a bilinear filter to demonstrate the temporal upscaling API. It supports classic Metal command buffers and full `RGBA16Float` textures. It ignores motion and jitter. The test checks loading and model selection. To verify image output, run the provider in a MetalFX renderer.

### Template files

| File | Purpose |
| --- | --- |
| `Provider.m` | Model catalog, sample kernel and provider entry point |
| `manifest.json` | Provider identity, supported features and model names |
| `include/MFXSwitchProvider.h` | Callback signatures, frame structures and ownership rules |
| `Check.m` | Example of loading a provider by directory and selecting its models |
| `Makefile` | Builds and signs the dylib and builds the test executable |

Implement `mfxswitch_get_provider` and keep the template’s `-force_load` link to `libMFXSwitchProviderRuntime.a`. The archive supplies standalone startup and the second export, `mfxswitch_start_provider_v1`. Keep both exports in the dylib.

A game’s static SDK controls when the provider starts, even if a launcher injected it earlier. The modeless SDK validates the ABI 3 table and calls `mfxswitch_start_provider_v1` with the table and the initial selection. The provider installs hooks and returns a function that accepts subsequent model selections. A bundled runtime uses only the ABI 3 table and installs its own hooks.

With direct injection or the modeless launcher, the provider starts itself when it loads. Use `MFXSwitchInspectProvider()` to read metadata without executing the provider.

## Implement your provider

Start by changing the provider ID and name in `manifest.json`. For temporal upscaling, keep the model IDs, display names and order in sync with the `models` array in `Provider.m`. The example manifest looks like this.

```json
{
  "schemaVersion": 2,
  "id": "com.example.bilinear",
  "name": "Example Bilinear Provider",
  "version": "1.0",
  "overrides": ["temporal-upscaling"],
  "upscalerModels": [
    {"id": "com.example.bilinear.scale", "name": "Bilinear"}
  ]
}
```

List each supported feature in `overrides`, even when it requires weights that the player installs separately. Check resource availability when the feature runs. For [shared weights](MFXSWITCH_WEIGHTS.md), open the known digest path directly and verify the bytes even when the entry is a symlink. The [registry reference](MFXSWITCH_REGISTRY.md) covers provider IDs, well-known model IDs and manifest fields.

### Entry point

Include `MFXSwitchProvider.h`. The runtime passes the requested ABI version and the absolute path to the directory containing `manifest.json`. Use that directory to locate assets. For standalone loading, place the dylib in the provider directory’s `lib/` folder. For a Mac app, you can symlink it to `Contents/Frameworks/` and keep the provider directory in `Contents/Resources/MFXSwitch/`. Standalone startup derives the directory from the actual binary location. Copy the path if you need it after the call.

```objc
const MFXSwitchProviderAPI *mfxswitch_get_provider(uint32_t abi, const char *directory) {
    if (abi != MFXSWITCH_PROVIDER_ABI || !directory || directory[0] != '/') return NULL;
    static const MFXSwitchProviderAPI api = {
        .structSize = sizeof(api), .abiVersion = MFXSWITCH_PROVIDER_ABI,
        .getModel = getModel, .modelCount = sizeof(models) / sizeof(models[0]),
        .defaultModel = defaultModel, .encode = encode, .releaseState = releaseState
    };
    return &api;
}
```

MFXSwitch SDK 2.0.0 requests provider ABI 3. Return `NULL` for unsupported versions. Set `structSize` to `sizeof` the record on each API table, presentation table and model. Keep tables, models and strings immutable for the lifetime of the process. The runtime can load one external provider per process.

You can keep a private array. Return a pointer to a sized `MFXSwitchProviderModel` from `getModel(index)` and `NULL` outside the catalog. The runtime reads each record separately and exposes its strings to games as an `MFXSwitchModel`. Missing optional fields default to zero. When reading a frame, check that `structSize` covers the last field you need, for example `MFXSWITCH_FIELD_END(MFXSwitchTemporalFrame, context)` before using `encodeSystem` with `context`.

Keep existing fields at their published offsets with the same types and meanings. Write reserved bytes as zero and ignore them when reading. Each new field must start at or beyond the previous record’s full `sizeof`, including padding. For example, both the ABI 3 interpolation and denoising frame records occupy 40 bytes. Their next field must start at offset 40 or later. Missing optional fields must have a safe zero value. Incompatible changes require a new ABI version.

| Manifest feature | Required implementation |
| --- | --- |
| `temporal-upscaling` | `getModel`, `modelCount`, `defaultModel`, `encode` and `releaseState` |
| `denoised-upscaling` | `denoising` pointing to an `MFXSwitchDenoisingAPI` table |
| `frame-generation` | `interpolation` pointing to an `MFXSwitchInterpolationAPI` table |

Implement any combination of these features. Leave unused fields zero. If you implement only denoising or frame generation, replace the model-selection checks in `Check.m` with tests for your callbacks. The supplied test expects at least one temporal model.

### Frame ownership and history

The game owns the command buffer. Encode into the supplied buffer and let the game commit it. Check `frame->metal4` before casting to `id<MTL4CommandBuffer>` or `id<MTLCommandBuffer>`. Treat the frame’s objects as borrowed. Never retain the scaler or interpolator.

Each scaler or interpolator starts with `*state == NULL`. Store its history and reusable resources in `*state`. Honor `frame->reset` by discarding previous history. Implement `releaseState` to clean up when the runtime switches implementations, discards state or destroys the object. Keep resources needed by in-flight GPU work alive until that work finishes.

### Temporal upscaling

Replace the bilinear kernel in `encode` with your model. Validate the model index, input textures and supported command buffer type before encoding. Return `true` once you’ve encoded the full output. Return `false` before encoding any work to let MetalFX handle the frame. The runtime then releases the scaler’s state.

While following the provider’s default, the runtime calls `defaultModel()` on the rendering thread. Return a zero-based catalog index or `UINT32_MAX` for system MetalFX. Keep the callback fast. An explicit model selection bypasses this callback.

For a manager mode outside the public catalog, return `MFXSWITCH_MANAGED_MODEL` and handle that value in `encode`. When the combined catalog is empty, the runtime still follows a provider that supplies `defaultModel`, `encode` and `releaseState`. A bundled model remains the default when only the bundled runtime lists models. If you need the original scaler, check that `frame->structSize` covers `context` and that `encodeSystem` is available. Call it once synchronously with the supplied context, command buffer and reset flag, then return `true`.

### Denoised upscaling

Provide `encode` and `releaseState` in `MFXSwitchDenoisingAPI`. The descriptor is a snapshot. Read the current textures and transforms from the live scaler and check which optional inputs are present.

```objc
id<MTLFXTemporalDenoisedScalerBase> scaler = (__bridge id)frame->scaler;
id<MTLTexture> normals = scaler.normalTexture;
id<MTLTexture> roughness = scaler.roughnessTexture;
id<MTLTexture> specularDistance = scaler.specularHitDistanceTexture;
```

Write the complete denoised, upscaled image to `scaler.outputTexture` and return `true`. If you can’t handle a frame, return `false` before encoding. The runtime calls the original MetalFX denoised scaler. The provider chooses its denoising model independently of the ordinary upscaler selection.

### Frame generation

Provide `multiplier`, `encode` and `releaseState` in `MFXSwitchInterpolationAPI`. The runtime queries `multiplier()` at encode time. Return `1` for system MetalFX, `2` for one interpolated frame or `3` for two. Keep this query fast and thread-safe.

| Result from `encode` | Runtime behavior |
| --- | --- |
| `MFXSwitchGenerated` | Uses the output you encoded. |
| `MFXSwitchPriming` | Keeps your history and runs MetalFX with a reset for this frame. |
| `MFXSwitchUseSystem` | Discards your state and falls back to MetalFX. |

For 3×, provide `onPresent`, `releaseTicket` and `reportStall` in `MFXSwitchPresentation`. On the first presentation, return `1` with a retained texture, an interval in seconds and a ticket. Return `2` with the interval for the real frame and `0` for unrelated presentations. Keep the texture contents stable until the runtime releases the ticket.

## Test and distribute

Run `make test` again. To test rendering, follow the initialization sequence in `Check.m` before creating MetalFX objects. Pass the absolute path to `build/Provider` to `MFXSwitchInspectProvider()`, then load the inspected provider with `MFXSwitchLoadProvider()`. Verify supported frames, fallback and the first frame after switching back.

```text
build/Provider/
├── manifest.json
└── lib/
    └── libMFXSwitchProvider.dylib
```

Ship this directory with any required assets. The template uses an ad hoc signature for local testing. Sign the library with your distribution identity and have your manager [register the provider directory](MFXSWITCH_REGISTRY.md#registration-and-removal). Launch a fresh game process to test discovery through the player’s default registration.

### Reference implementation

The OmniScale checkout includes a complete provider. Start with `src/provider/FSR4Provider.cpp` for model selection, `src/provider/FSR4Temporal.m` for temporal encoding and `src/provider/FSR4Interpolation.mm` for frame generation.

To test the reference implementation on a Mac with Metal access, build the app using the [manager build instructions](https://github.com/mfxswitch/omniscale/blob/main/docs/NATIVE_RUNTIME.md#manager-build) and run this command from the OmniScale repository root.

```sh
bash tests/provider/test.sh /path/to/OmniScale.app
```

The script uses a temporary registry to check all four FSR 4 models, selection changes and fallback. To exercise 2× and 3× frame generation, pass a prepared ANR V.B20 runtime directory as the second argument.
