# MFXSwitch registry reference

The MFXSwitch registry records which providers a player has installed and which one they’ve chosen as the default. Managers maintain the registry. Games that use the [Runtime SDK](MFXSWITCH_RUNTIME.md) can follow that choice with a single call to `MFXSwitchInitialize()`.

## Registry layout

All accounts on the Mac share the registry at `/Library/Application Support/MFXSwitch/`. A registration is a symbolic link to the provider directory. The `default` link points to one of those registrations.

```text
MFXSwitch/
├── default -> providers/com.example.upscaler
└── providers/
    └── com.example.upscaler -> /Applications/Example.app/Contents/Resources/MFXSwitch
```

The example above makes `com.example.upscaler` the default. If the app moves, the manager can update `providers/com.example.upscaler` without changing the player’s selection.

### Provider files

| Path relative to the provider directory | Purpose |
| --- | --- |
| `manifest.json` | Provider identity, capabilities and model catalog |
| `lib/libMFXSwitchProvider.dylib` | macOS provider for Runtime SDK use or direct injection |
| `lib/libMFXSwitchRuntime.dylib` | Optional modeless loader for [game launchers](MFXSWITCH_LAUNCHER.md) |
| `iOS/MFXSwitchRuntime.framework` | Optional static iOS framework for IPA builders, including headers and model resources |

## Provider discovery

**Default provider.** Read `default/manifest.json` and resolve `default/lib/libMFXSwitchProvider.dylib` directly. A sandboxed game may be able to follow `default` even when it can’t list `providers/`.

`MFXSwitchInitialize()` tries only the default provider. If it’s missing, inaccessible or incompatible, the runtime uses bundled models if available and otherwise falls back to system MetalFX. Once loaded, a provider stays active for the life of the process. Changing the default affects future launches.

**Other providers.** Use `providers/<id>` for a known provider. For a picker, `MFXSwitchListProviders()` returns the default first, followed by other visible providers in ID order. It skips duplicate IDs and library paths. Entries remain valid until you release the list with `MFXSwitchReleaseProviderList()`.

### Machine-wide access

Use the absolute path on macOS, including in sandboxed games. Earlier previews looked under the player’s home folder. Rebuild clients and refresh installed launcher copies when upgrading from those previews.

```swift
let registry = URL(fileURLWithPath: "/Library/Application Support/MFXSwitch", isDirectory: true)
```

The installer creates the registry and `providers/` as root-owned directories with mode `0755`. All accounts can read registrations. Register the provider during installation and select it only if `default` is absent. Preserve other registrations, shared weights and any existing default, including a dangling link. Upgrades from an admin-writable registry should remove group write access from both directories.

Changing the default or removing a registration after installation requires administrator authorization. A manager can request authorization for a single operation. Checking the registry at launch needs no prompt. The [shared weight store](MFXSWITCH_WEIGHTS.md#installing-shared-weights) has separate permissions.

Changing the default affects every account. Publish providers from locations that standard accounts cannot modify. A game still needs permission to read the resources and load the selected library.

### Provider approval

The provider runs with the game’s permissions. Most games can follow the player’s default without another prompt. Apps with sensitive permissions, such as Full Disk Access or Input Monitoring, can ask for approval or restrict loading to trusted publishers.

Use `MFXSwitchInitializeWithSelector()` to review candidates before loading. The selector receives the default first and stops at the first candidate it accepts. For a separate approval screen, call `MFXSwitchInitializeWithoutProvider()` and load the approved candidate later with `MFXSwitchLoadProvider()`.

`MFXSwitchInspectProvider()` accepts an absolute provider directory or provider library path. Inspection reads metadata without executing the library. Release the result with `MFXSwitchReleaseProviderInfo()`.

`MFXSwitchProviderPath()` returns the absolute `lib/libMFXSwitchProvider.dylib` path under the resolved provider directory. You can pass it back to `MFXSwitchInspectProvider()`. If the library is a symlink, the runtime follows it for signature checks and loading. For a publisher restriction, check the signature on every launch against a [signing requirement](https://developer.apple.com/library/archive/technotes/tn2206/_index.html). `MFXSwitchProviderTeamID()` returns `NULL` when no signing team could be verified. The manifest ID and display name come from the provider.

If the player declines or a required check fails, keep using bundled models or system MetalFX. See the [Provider SDK](MFXSWITCH_PROVIDER.md) for the library entry point and ABI requirements.

## Registration and removal

### Provider IDs

Use a stable reverse-domain ID such as `com.example.upscaler`. The registration name must match `id` in `manifest.json`. An ID contains at least two dot-separated components, each made up of ASCII letters, digits, `_` or `-`. The full ID must fit in 255 bytes.

For projects with forks, derive the ID from the repository, for example `io.github.owner.project`. Append `.local` for development builds. Keep the same ID across releases and repository transfers. If a transfer requires an override, set it outside source control so forks get their own IDs.

Create `providers/<id>` as a symlink to the directory containing `manifest.json`. When a provider moves, replace only its own link. Leave unrelated registrations alone unless the player explicitly asks to change them.

### Default selection

If `default` is absent, create a relative symlink to `providers/<id>`. Use a create operation that fails if another manager has already created the link.

Replacing an existing default requires the player’s approval. A dangling symlink still counts as an existing default. If the link changes while the player is deciding, leave it untouched.

### Removing a registration

Remove only the registration symlink. Leave the installed files intact. If the outgoing provider is the default, update `default` before removing its registration.

A replacement must have a readable schema 2 manifest, a matching ID, a nonempty name, at least one recognized override and a valid provider library. Skip broken registrations.

Rank eligible registrations by publisher signature first, then by age. A valid publisher signature takes priority. Within each group, choose the oldest registration by the symlink’s creation time. Break ties by ascending provider ID.

If no eligible registration remains, remove the outgoing `default` link.

## Provider manifest

Each provider supplies a UTF-8 `manifest.json`. This example advertises two upscalers and frame generation on macOS. It also includes an iOS runtime with one upscaler.

```json
{
  "schemaVersion": 2,
  "id": "com.example.upscaler",
  "name": "Example Upscaler",
  "version": "1.0",
  "kind": "manager",
  "overrides": ["temporal-upscaling", "frame-generation"],
  "upscalerModels": [
    {"id": "mfx.amd.fsr.4.1.2", "name": "FSR 4 Lite"},
    {"id": "mfx.amd.fsr.4.1.1", "name": "FSR 4 Full"}
  ],
  "ios": {
    "minimumOSVersion": "26.0",
    "runtimeABI": 4,
    "overrides": ["temporal-upscaling"],
    "upscalerModels": [
      {"id": "mfx.amd.fsr.4.1.1", "name": "FSR 4 Full"}
    ]
  }
}
```

| Field | Required | Meaning |
| --- | --- | --- |
| `schemaVersion` | Yes | Integer `2`. Skip providers with an unsupported schema. |
| `id` | Yes | Stable provider ID matching the registration name. |
| `name` | Yes | Nonempty display name for the provider picker. |
| `overrides` | Yes | Include at least one supported feature. Readers ignore unknown values. |
| `version` | No | Provider version string for diagnostics. |
| `kind` | No | `model` for a single model or mode, `manager` for a provider with its own selection UI. Treat missing or unknown values as unspecified. |
| `upscalerModels` | No | Array of upscaler models the provider offers on macOS. |
| `ios` | No | Describes the static runtime and models available to iOS builds. |

### MetalFX features

`overrides` lists the features the provider supports, including features that are turned off or require additional resources. For example, a provider can advertise frame generation before the player imports its weights. Importing them doesn’t require a new registration.

| Override | MetalFX feature |
| --- | --- |
| `temporal-upscaling` | Temporal upscaling |
| `denoised-upscaling` | Combined ray-tracing denoising and temporal upscaling |
| `frame-generation` | Frame interpolation |

`denoised-upscaling` and `temporal-upscaling` are independent. A provider that implements both lists both.

### iOS manifest fields

IPA builders read the `ios` object at build time. Use its capabilities and model list independently of the macOS fields. If `ios` is absent, the registration offers no iOS SDK.

| Field | Meaning |
| --- | --- |
| `ios.minimumOSVersion` | Minimum supported iOS version, for example `"26.0"`. |
| `ios.overrides` | Features the static framework can replace. |
| `ios.runtimeABI` | Required for an iOS SDK. Set to `4` for the static runtime with bundled models. |
| `ios.upscalerModels` | Optional catalog of upscaler models available on iOS. |

Check for `iOS/MFXSwitchRuntime.framework` as well as the ABI. Earlier packages used the same ABI with a loose archive. The framework contains the static binary, public headers, module map and, for bundled models, `MFXSwitch.bundle`. Copy that resource bundle to the root of the game app when building the IPA. See the [Runtime SDK](MFXSWITCH_RUNTIME.md#ios-integration-and-model-selection) for linking and model selection.

## Upscaler models

Each `upscalerModels` entry needs a stable, case-sensitive `id` and a display `name`. IDs must be unique within the catalog. Store the provider ID and model ID together when saving a provider-specific choice. Display names may change or be translated.

A provider that supports [upscaler plugins](MFXSWITCH_PLUGINS.md) can advertise its built-in models in the manifest. Use the loaded provider’s model table for the models available in this process.

### Well-known IDs

The `mfx.` prefix is reserved for models that applications can recognize across providers.

| Well-known ID | Original model |
| --- | --- |
| `mfx.amd.fsr.4.1.1` | AMD FSR 4.1.1 |
| `mfx.amd.fsr.4.1.2` | AMD FSR 4.1.2 |
| `mfx.intel.xess.2.0.2.68` | Intel XeSS Super Resolution, XMX network from `libxess.dll` 2.0.2.68 (SDK 3.0.2) |
| `mfx.nvidia.dlss-sr.310.7.0.preset-e` | NVIDIA DLSS Super Resolution, Preset E (CNN), NGX 310.7.0 |

The [weight catalog](mfxswitch_weights.json) uses filenames containing three BIP39 words, a rolling fingerprint and the full SHA-256 as keys under each model ID. See [MFXSwitch Weights](MFXSWITCH_WEIGHTS.md) for the shared directory layout.

### Choosing a model ID

Keep the assigned ID when porting a model to a new backend. Never reassign an ID or use a moving alias such as `latest`.

For a custom model or a modified version of a known model, choose a stable ID outside `mfx.`. The ID `system` selects system MetalFX.

Proposals for new well-known IDs should identify the original model and revision. Use `mfx.<origin>.<family>.<revision>` with lowercase ASCII letters, digits and hyphens. A revision may span multiple dot-separated components.

### Derived models

A variant can identify its base model with `derivedFrom`. Select the variant by its own `id`, in this case `reduced-grid`.

```json
{
  "id": "reduced-grid",
  "name": "Reduced Grid",
  "derivedFrom": "mfx.amd.fsr.4.1.1"
}
```

`derivedFrom` must exactly match an assigned well-known ID. The provider need not offer the base model. Omit the field if no well-known base applies. Provider-specific IDs, unassigned IDs, self-references and JSON `null` are invalid.

### Bundled model IDs

Document each model shipped in the Runtime Bundled SDK here unless it already has a well-known ID. Use a stable ID outside `mfx.` that identifies the model family, base revision and variant. Keep the ID independent of the app name and internal profile.

The reduced-grid (RG) variants trade image quality for performance. Both use private IDs. Full RG ships in the Runtime Bundled SDK. OmniScale supplies both variants through its macOS provider and registered iOS library.

| Model | ID | `derivedFrom` | Available in |
| --- | --- | --- | --- |
| FSR 4 Full RG | `fsr.4.1.1.rg` | `mfx.amd.fsr.4.1.1` | Runtime Bundled SDK and OmniScale (macOS and iOS) |
| FSR 4 Lite RG | `fsr.4.1.2.rg` | `mfx.amd.fsr.4.1.2` | OmniScale (macOS and iOS) |

### Matching models across providers

Match models across providers only when their complete, well-known IDs match. Keep unfamiliar models selectable by their supplied names and IDs. Ignore `derivedFrom` if you don’t recognize its value.

Apps can group variants by base model. If a variant is unavailable, never substitute its base automatically. Don’t infer a variant’s weight hashes from `derivedFrom`. A shared ID doesn’t guarantee identical output or performance.
