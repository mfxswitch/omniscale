# Native MetalFX runtime

The universal arm64/x86_64 hook can run FSR 4.1.1 Full and FSR 4.1.2 Lite from a
relocatable folder. It requires Apple Silicon and macOS 26 or later.
The game must allow loading the hook. Upscaling requires MetalFX Temporal. Frame generation independently requires MetalFX interpolation.
The [CrossOver installer](../tools/crossover/INSTALL.md) installs the model-free
launcher as `libMFXSwitchRuntimeOptIn.dylib`. Only enabled bottles load the
Mac’s default provider. The provider supplies models and shaders.
Metal compiles device-specific pipelines at runtime without external developer tools.

## Manager build

Direct launches and the native Steam helper inject the model-free
[injected runtime](../third_party/mfxswitch/docs/MFXSWITCH_LAUNCHER.md) from `Contents/Frameworks/libMFXSwitchRuntime.dylib`.
The loader resolves the default provider inside the game using the machine-wide
MFXSwitch registry. The provider installs the hooks. A game with a
static runtime takes priority and controls provider loading itself.
Without a compatible provider the launcher leaves rendering to system MetalFX.
OmniScale packages a [v2 provider](../third_party/mfxswitch/docs/MFXSWITCH_PROVIDER.md) and its model data.

Run `python3 tools/installer/build_app.py v5.1 --out build/launcher --plugins build/ReleasePlugins` in a prepared checkout. Omit `--plugins` to test a local provider with only manually installed plugins.
The development app is named `OmniScale Local.app` and packages the current working tree. Its iOS framework includes Full and Lite for the 1080 and 2160 tiers, both normal
and Ultra Performance networks and all 16 combinations of the four binary
input flags for linear color. The unified game and bottle list launches Mac games directly and
offers a per-game Steam helper under `Contents/Helpers/FSR4Steam`. The helper
replaces its process with the game and passes through Steam’s arguments.
With NotProton **Native (with plugins)**, the helper validates the Mac game
and runs the original Steam command through `np-native/run`. It passes the
runtime alongside the Steam overlay and skips the duplicate OmniScale plugin
for that launch. Other plugins stay enabled.
OmniScale can be closed
once setup is complete. See [Steam setup](PLAY.md#steam-games).

For the complete set of four FSR 4 upscalers, follow the [release staging instructions](#release-build) and pass `--plugins build/ReleasePlugins` to the local build.

Development builds derive the MFXSwitch ID from `GITHUB_REPOSITORY` or the
GitHub fetch URL of `origin` and append `.local`. Without either, the ID is
derived from the checkout path. Set `MFXSWITCH_PROVIDER_ID` to override the
base ID before the suffix is added.

To retain an existing Local identity after a repository rename, run `git config --local omniscale.localProviderBase io.github.owner.previous-name` with the previous base ID, omitting the `.local` suffix. This checkout setting only affects local builds without an explicit provider ID.

## Release build

Use a clean Git checkout on Apple Silicon, macOS 26 or later, Xcode with
the macOS and iPhoneOS SDKs, and Python 3. Import the verified Lite inputs
once per checkout. Keep generated data under the ignored `build/` folder.

Stage the four [FSR plugins](https://github.com/pikandchute/fsr4-mfxplugin) with the same Sparkle feed URLs, keys and versions as the published release. The staging tool verifies the signatures of all four bundles. Use an empty output directory. Keep DLLs, private weights and signing keys outside the staging area. No active plugins are copied from the manager registry.

```sh
python3 tools/fsr412/import_model.py --dll /path/to/amdvkffx64.dll --with-shaders
make -C ../fsr4-mfxplugin plugins-all
python3 tools/installer/stage_plugins.py --fsr ../fsr4-mfxplugin/build/plugins
GH_REPO=OWNER/REPO make release INSTALLER_VERSION=v5.1
python3 tools/installer/release.py v5.1 --check-repo OWNER/REPO
(cd dist/release && shasum -a 256 -c SHA256SUMS)
```

Replace `OWNER/REPO` with the GitHub destination. The release ID is
`io.github.owner.repo` in lowercase. The package check compares the provider ID in the
bundled manifest with the destination before upload.

For a fork, point `origin` at the fork and `upstream` at the original project.
With this layout, omit `GH_REPO` to derive the release ID from the fork.
If the only remote is `origin` and it points to the original project, run

```sh
git remote rename origin upstream
git remote add origin https://github.com/OWNER/REPO.git
```

A single explicit push URL on `origin` also works. To keep the existing
remotes, put the base ID in the gitignored `.env.local` at the checkout root.
Replace `owner.repo` with the lowercase GitHub owner and repository name.

```dotenv
MFXSWITCH_PROVIDER_ID=io.github.owner.repo
```

Development builds append `.local` automatically. An exported
`MFXSWITCH_PROVIDER_ID` takes precedence over the file. GitHub Actions builds
with `GITHUB_REPOSITORY` ignore the file. An explicit `GH_REPO` rejects
conflicting IDs. The package check always uses the destination passed to
`--check-repo`.

The version is an example. The release target runs the installer tests and
builds from the current commit. It expands the package without installing it and checks the
destination, setup script, provider manifest and library links. It copies the app
from the payload to verify its signature, universal libraries, Mac override modes,
iOS linking and resources. It also compares the embedded CrossOver files with
a temporary test package and tests the SDKs.

The release writes the following files under `dist/release/` for the example version.

- `OmniScale-Installer-v5.1.pkg`
- `MFXSwitchRuntime-v5.1.zip`
- `MFXSwitchRuntimeBundled-v5.1.zip`
- `SHA256SUMS`

The package contains all four FSR 4 upscalers, the common and Ultra Performance weights for Full and Lite, and the iOS framework. The release checks compare each plugin’s requirements with the FSR 4 initializer list and verify all four weight files. An isolated first-launch test starts with an empty registry and checks that only the four FSR models become available after weight installation. ANR assets are imported separately. Signing is ad hoc. The command does not notarize, tag or publish.

### App updates

Official stable builds for `mfxswitch/omniscale` also produce
`OmniScale-<tag>.zip` and `appcast.xml`. Both are covered by `SHA256SUMS`.
Attach both files unchanged to the matching GitHub release before making
it latest. The feed points to that tag’s ZIP. Keep betas marked as prereleases.
Local builds, betas and other repositories omit the official updater settings.

The initial installation uses the package. Subsequent updates use Sparkle’s
standard app updater and replace only `OmniScale.app`. The release tool
extracts the package, archives the verified app, checks its signature again
after unpacking the ZIP, then signs and verifies both the ZIP and the feed.
The provider registry helper and external plugin store remain in place.

Signing uses the Sparkle Keychain account `io.github.mfxswitch.omniscale.app`.
Keep a secure backup of that key outside the repository. The public key in
`tools/installer/build_sparkle.py` must match. An absent or mismatched key
stops an official stable release. App and plugin feeds use separate keys.
After publishing, verify that
[the latest feed](https://github.com/mfxswitch/omniscale/releases/latest/download/appcast.xml)
matches the signed file from the build.

### Updating MFXSwitch

The runtime, launcher, provider support library, template, tests and specification
come from [MFXSwitch](https://github.com/mfxswitch/mfxswitch). This repository
pins a complete source snapshot under [third_party/mfxswitch](../third_party/mfxswitch).
A normal clone includes it. Building OmniScale requires no second checkout or GitHub access.

Make shared changes in MFXSwitch and run `make test` there. After committing,
import the reviewed revision from a local clone or a remote branch. For example,
with the MFXSwitch checkout next to OmniScale, run these commands in OmniScale.

```sh
git subtree pull --prefix=third_party/mfxswitch --squash ../mfxswitch main
make test-mfxswitch-runtime test-mfxswitch-launcher test-installer
```

Review the imported files before publishing them in this public repository.
The subtree squash commit records the source commit in `git-subtree-split`.

OmniScale builds the modeless launcher and provider support archive from
`runtime.mk`. It supplies the FSR 4 adapter in `src/bundled/FSR4.mm`,
encoder sources, resources and notices to the runtime builder. The app enables
Lite for its registered iOS framework. The Runtime Bundled SDK includes only
Full and Full RG. Run the release checks below to test both configurations.

### Swift package builds

`make test-mfxswitch-sdks` creates the model-free package and provider template.
Set `MFX_RUNTIME` to a prepared runtime resource directory such as the release staging folder’s `SDKRuntime` to
also build the Runtime Bundled SDK. The SDK ZIPs in `build/MFXSwitchSDKs` include
a Swift package manifest, a static `MFXSwitchRuntime.xcframework` and a separate
macOS launcher dylib. Each XCFramework contains a universal macOS slice
(arm64 and x86_64) and an arm64 iOS device slice. The tests build Swift and C
game clients and a Swift launcher against each extracted package.

For versioned SwiftPM distribution, the extracted package directory is the repository
root. Keep the two packages separate. A local ZIP installation does not receive
automatic package updates. Review model redistribution permissions before publishing.

## Release checks

Use an isolated Python environment for tests. NumPy exercises the numeric
reference checks. The optional zstandard package enables ANR archive tests.
These dependencies stay on the development Mac.

```sh
python3 -m venv build/test-env
source build/test-env/bin/activate
python3 -m pip install numpy zstandard
make test
```

For GPU checks on Apple Silicon, run
the following from the repository root. Set `app` to the extracted candidate.
The live test changes modes on a single scaler in an isolated home directory.

```sh
app="$PWD/build/launcher/OmniScale Local.app"
bash tests/installer/mfxswitch/test.sh "$app"
bash tests/installer/mfxswitch/launch.sh "$app"
bash tests/installer/mfxswitch/live_modes.sh "$app"
bash tests/installer/mfxswitch/sandbox.sh "$app"
make test-fsr41x-rg-gpu test-fsr411-reset test-fsr411-cache-gpu
```

- `make test-fsr412-optimization` needs the optional Lite Lossy fixtures
  from `make lite-lossy-weights`. For additional source-only tests, run
  `make lossy2-weights` and `make test-fsr412-new-look`. Keep the optional
  weights out of release archives.
- For ANR, set `ANR_RUNTIME` to the [built runtime](../tools/anr/README.md)
  and export it before running `make test` and
  `make test-anr-ui test-anr-live test-anr-motion`. The live test covers SDR and HDR.
- To test installation and removal safely, use the temporary framework copy below.
  This exercises the Swift installer and simulates missing Rosetta. The override
  restricts discovery to the test copy. The example
  uses the CrossOver 26 framework layout. Change `external` for other versions.

```sh
(
  set -eu
  tmp=$(mktemp -d)
  external=Contents/SharedSupport/CrossOver/lib64/apple_gptk/external
  original="/Applications/CrossOver.app/$external"
  copy="$tmp/Test.app/$external"
  ditto "$original" "$copy"
  FSR4_INSTALLER_CROSSOVER="$tmp/Test.app" FSR4_INSTALLER_ROOT="$tmp/support" \
    FSR4_INSTALLER_BOTTLES="$tmp/Bottles" FSR4_E2E="$app/Contents/Resources/CrossOver" \
    build/tests/installer_test
  binary=D3DMetal.framework/Versions/A/D3DMetal
  expected="$original/$binary"
  if test -f "$expected.fsr4-original"; then expected="$expected.fsr4-original"; fi
  cmp "$expected" "$copy/$binary"
  echo "Test files are in $tmp"
)
```

To exercise the standalone ZIP with Rosetta, run
`bash tests/installer/mfxswitch/crossover.sh "$app" "$zip"` with the matching
manager and CrossOver ZIP. It copies the CrossOver 26 framework, tests two
temporary bottles and compares rendered frames with an isolated registry.
It also simulates the older redirect capability.

Before publishing, check a real native Steam game, a NotProton game and a
standalone CrossOver bottle. Confirm that OmniScale shows active upscaling
and that switching models works during play. Verify ANR
selection and removal on the bottle. The iOS packaging test links a device
binary and checks resources. Rendering still needs a physical device.

## Live activity

OmniScale shows processes that loaded the hook above the game library.
The dot reflects the latest activity from **either** upscaling or frame
generation. A solid green dot means activity within the last second. A green
ring covers the next nine seconds. Yellow means the library is loaded and
neither feature has produced a frame in the past ten seconds.

**Upscaling active** covers FSR 4 and MetalFX. A separate frame generation
line identifies MetalFX, ANR 2×, ANR 3× or system fallback and reports GPU
time when available. A paused game can retain its last measurements for
one minute. For Steam games, the manager remembers setup when the library
loads, even before the first upscale.

The menu bar icon shows the most active process’s indicator. Solid green
takes priority over a green ring, then yellow. The indicator disappears when
all processes exit.
Hover over the icon for per-process details.

The active row and menu bar tooltip show the logical input and output resolutions
and the rate of successful upscales for the most recently used scaler. FPS is
measured over the trailing second after a half-second warmup. It excludes
generated frames and counts encodes, so it can differ from presentation FPS.
A gap longer than 100 ms and five normal frame intervals starts a new window.
A brief transition retains the last stable reading while the window fills.

The provider samples classic Metal upscaling GPU time at most 20 times per
second using compute pass counters. On Metal 4 it reports resolution and FPS
without GPU timing because it leaves the game's queue commits untouched.

The readout averages completed samples in the same trailing window. It can
include GPU stalls during the upscale. If timestamps are unavailable, the
manager still shows resolution and FPS.

Each managed hook locks a private per-process record in
`~/Library/Caches/fsr4-native-macos/activity-v1`. The shared record starts with
a 64-bit monotonic timestamp. Updated hooks append the two resolutions, FPS,
a fallback flag, mean upscale time in nanoseconds, Steam metadata and
frame generation activity. Publication is limited
to 10 Hz per scaler. OmniScale checks once a second and drops
unlocked records after exit. Restart games after updating the hook.

For sandboxed Mac games, the hook creates its activity record under
`fsr4-native-macos/activity-v1` in the game’s Darwin cache
(`_CS_DARWIN_USER_CACHE_DIR`). It announces the record’s PID and UUID
through a distributed notification. When the manager starts, it posts
a Darwin notification so loaded hooks can announce themselves again,
even while the game’s main thread is blocked.

The manager derives the cache location from the running game’s bundle ID,
verifies the locked record and writes the selected mode beside it. The hook
watches that session’s mode file. The manager checks only announced sessions
and the normal activity folder. Keep OmniScale in Applications so sandboxed
games can read its shaders.

## Frame generation

The universal hook includes the ANR frame interpolator. OmniScale imports
a [locally built FG-V.B20 runtime folder](../tools/anr/README.md) into `ANR/current` under
`~/Library/Application Support/fsr4-native-macos`. OmniScale stores frame generation settings in `dist/crossover/fg-settings.conf` under the same root.

The provider checks the settings every 500 ms. When ANR is selected, it also
checks for a readable runtime manifest. Until the first import is available,
the game uses system MetalFX and OmniScale reports native frame generation.
A running game can switch to ANR after import. Restart the game to ensure
it uses a replacement version of an already loaded ANR runtime.
Legacy V.B14 preparation remains
available through the [command-line workflow](ANR_RESEARCH.md).

## Mode selection

The global preference is `~/Library/Application Support/fsr4-native-macos/override-mode`.
The OmniScale provider reads it at startup, including in CrossOver.
Launchers leave the model choice to the provider. A background directory watcher
picks up atomic replacements of the preference file. At the next encode the
hook consumes the in-memory mode, resets temporal history for each scaler
that switches and starts a fresh FPS sample. No per-frame file polling is
needed for this selection.

The launcher follows the registry’s `default` symlink directly. This can work even when
the game cannot enumerate providers. The resolved provider and its resources
still need to be accessible to the game.
Once loaded, the OmniScale provider defaults to Lite until the manager connects
or the game selects a model.
No launcher needs to pass open files. If the manager quits, the game keeps
its last selection until the manager reconnects.

OmniScale runs the Swift bottle installer in process. The standalone CrossOver
ZIP exposes the same installer through the `fsr4-bottle` command. Both stage and sign
a copy of the local framework and verify the binary and hook signatures.
When Rosetta is present, a separate Intel process also verifies that the hook loads.
A failed load test blocks installation. Without Rosetta the installer skips this test.
The shared framework loads the opt-in runtime for every bottle. Only bottles
with `MFXSWITCH_ENABLED=1` participate in hook ownership or provider lookup.
The manager and standalone tool share the same install and restore logic.

Passthrough uses the original scaler and keeps the hook ready for later switches. An isolated helper requests a
1280×720 → 1920×1080 temporal scaler and reports the class returned by macOS.
A game with a different descriptor may get another implementation. Experimental
V3, V4 and BBR depend on private implementation details. The helper checks the
initializer and encode signatures and attempts creation. BBR also requires a
successful Metal tensor allocation. The game repeats those checks on its own
device. A failed initialization uses the system factory. Metal 4 compiler-based
creation always stays with the system for these variants. Successful probing
cannot guarantee rendering on every game or OS version.

The performance rating uses Apple M5 patterned-motion GPU medians at 1080p. The FSR figures
come from the earlier combined optimization build (four-mode test), and the
MetalFX figures from the version comparison. These are reference measurements
from separate runs. The final integrated FSR stack was measured on gradient
and mixed motion only.

| Mode | GPU ms |
| --- | ---: |
| FSR 4 Lite | 1.702 |
| FSR 4 Full | 2.724 |
| FSR 4 Lite RG | 1.842 |
| FSR 4 Full RG | 2.060 |
| MetalFX V3 | 0.659 |
| MetalFX V4 | 0.663 |
| MetalFX BBR | 2.712 |

Performance is High below 1 ms, Medium from 1 to under 2.5 ms and Low
from 2.5 ms upward. Hover over the ratings for the reference time. Actual
performance depends on the GPU and game. Quality is a qualitative guide.
Full is High, V3 and V4 are Low, and the remaining measured modes are Medium.
Passthrough inherits both ratings from the detected variant when known.

## Standalone runtime build

Use a checkout with the project's shader translation tools, imported shader
inputs and model data. Python 3, Clang and the macOS SDK are build tools.
The source package build does not invoke the offline Metal compiler.

```sh
python3 tools/native/build_runtime.py build/native-runtime
```

Choose a new output directory for each build. The default creates four
configurations for the settings observed in Resident Evil 4. It pairs
Full (`exact-fast`) and Lite (`int8-lite`) with the 1080 and 2160 tiers.
The latter includes 1440p. The default uses reversed depth, low-resolution
unjittered motion, linear color and no auto exposure.

To include more configurations, pass space-separated lists. The builder
generates the product of the lists. Each variant has five comma-separated
integers in this order.

| Field | Values |
| --- | --- |
| Reversed depth | 0 or 1 |
| Low-resolution motion vectors | 0 or 1 |
| Jittered motion vectors | 0 or 1 |
| Color space | 0 linear, 1 nonlinear, 2 sRGB, 3 PQ |
| Auto exposure | 0 or 1 |

```sh
python3 tools/native/build_runtime.py build/native-extended \
  --profiles exact-fast int8-lite int8-lite-pixfix \
  --tiers 1080 2160 --presets normal ultraperformance \
  --variants 1,1,0,0,0 0,1,1,2,0
```

Use `--help` for all profile choices. Legacy Lossy profiles require their
own imported data. Live Reduced Grid uses the underlying `exact-fast` or
`int8-lite` network, so include that profile and the presets it needs.
Tiled Lossy, experimental new-look and diagnostic reference kernels requiring
offline compiler flags are outside this builder's scope.

## Game integration

The runtime builder exports resources. Use them with the [bundled runtime](../third_party/mfxswitch/docs/MFXSWITCH_RUNTIME.md)
or the registered iOS framework. The macOS provider loads [upscaler plugins](UPSCALER_PLUGINS.md) separately.

The package includes generated MSL, bindings, tables, initializers and native
model data. The marker `build/runtime-msl-v1` disables external generation
in the 4.1.x runtime. Metal compiles the selected source on the device when
the runtime first creates a session and retains the pipelines for that session.
This can add first-use latency. An absent configuration causes the live hook
to fall back to the original MetalFX encode. The hook cannot translate a new
HLSL or SPIR-V variant on the player's machine.

## Shared model weights

On launch, OmniScale verifies the common and Ultra Performance initializer files for
Full and Lite against the [FSR 4 initializer list](../src/fsr41x/fsr4_weights.json).
The manager publishes four regular files in the [machine-wide weight store](../third_party/mfxswitch/docs/MFXSWITCH_WEIGHTS.md). Each filename starts with three English BIP39 words followed by a 16-digit rolling fingerprint and the full lowercase SHA-256 digest. The provider can still read older digest-only files. Existing valid entries are reused and conflicts are reported. The iOS framework includes its own resources.

The installer protects `/Library/Application Support/MFXSwitch/` and its `providers/` directory with root ownership and mode `0755`. Registry changes require administrator authorization. All accounts can import and repair weights. The plugin store at `/Library/Application Support/FSR4Mac/Plugins/` remains writable by administrator accounts. The registry, weights and plugin directory are shared. Model preferences, game settings and ANR imports remain per user. Installation leaves the old home registry untouched. Rebuild static clients and replace old launcher copies to use the new location.

Run `bash tests/installer/mfxswitch/launch.sh "$app"` for weight and registration tests. The signed fixture in `tests/installer/mfxswitch/sandbox.sh` checks all four files in an isolated test store.

## Discovery for other launchers

Use the [injected runtime](../third_party/mfxswitch/docs/MFXSWITCH_LAUNCHER.md). OmniScale registers
`Contents/Resources/MFXSwitch` in the machine-wide
`/Library/Application Support/MFXSwitch/` registry. One manifest advertises
both temporal upscaling and frame generation. Importing ANR changes runtime
availability without changing the registration or the selected default.
Unregistering follows the [MFXSwitch replacement rules](../third_party/mfxswitch/docs/MFXSWITCH_REGISTRY.md#removing-a-registration).

The provider loads assets relative to its registration. Outside the sandbox it reads `~/Library/Application Support/fsr4-native-macos/override-mode`
at startup, follows changes during play and defaults to Lite. The standalone builder omits the registration
manifest. Test a packaged app with
`tests/installer/mfxswitch/test.sh "/path/to/OmniScale.app"`.
Run `tests/installer/mfxswitch/live_modes.sh "/path/to/OmniScale.app"` on
a Metal-capable Mac to check live transitions on a single classic scaler.

### Third-party integrations

- **NotProton** providers can share
  `~/Library/Application Support/notproton/plugins/60-mfxswitch.conf`
  and the Steam switch `NOTPROTON_MFXSWITCH_DEFAULT`. The v8 plugin installs
  the modeless launcher at
  `~/Library/Application Support/notproton/libMFXSwitchRuntime.dylib`.
  Steam can enable the switch even without a registered provider. The
  launcher resolves the default provider each time the game starts and
  leaves system MetalFX in place if no compatible provider is available.
  **Update Plugin** upgrades v1 through v5 descriptors and only replaces
  a managed launcher when its SHA-256 matches the descriptor.
  It also retires the recognized `60-fsr4-mac.conf` and its marked
  private runtime. Steam preferences
  remain unchanged. The launch test runs a MetalFX client with the
  descriptor's settings. It does not run the external NotProton runner.
  The installer lists explicit NotProton AppID mappings only.
- **Recompiles and emulators** such as NxNative can keep their existing
  MetalFX Temporal renderer. Follow the [static runtime instructions](INTEGRATION.md#mac-renderers).

### iOS static framework

On the build Mac, resolve the provider and check `ios.runtimeABI: 4` and the
presence of `iOS/MFXSwitchRuntime.framework`. Earlier builds shipped loose
archives under the same ABI. The [Runtime SDK](../third_party/mfxswitch/docs/MFXSWITCH_RUNTIME.md#ios-integration-and-model-selection)
targets arm64 devices on iOS 26 and later.

Link the framework into the game executable with **Do Not Embed**. Include
`<MFXSwitchRuntime/MFXSwitchRuntime.h>` in C or import `MFXSwitchRuntime` in Swift.
Add `MFXSwitchRuntime.framework/MFXSwitch.bundle` to **Copy Bundle Resources**.
For a custom IPA builder, link with `-F "$provider/iOS" -framework MFXSwitchRuntime -framework Foundation -framework Metal -framework MetalFX -lc++` and copy the bundle before signing.

```sh
ditto "$provider/iOS/MFXSwitchRuntime.framework/MFXSwitch.bundle" "$app/MFXSwitch.bundle"
```

Call `MFXSwitchInitialize()` before creating temporal scalers. Keep using MetalFX normally.
The IPA contains the linked executable and resource bundle. Leave out the framework itself.

#### Model selection

Use the [runtime model picker](../third_party/mfxswitch/docs/MFXSWITCH_RUNTIME.md#offer-a-model-picker) to choose
a bundled model or system MetalFX. OmniScale’s registered iOS framework includes Full, Full RG, Lite and Lite RG. The separate Runtime Bundled SDK download includes only Full and Full RG. Both default to Full RG.

Use the [MFXSwitch model ID](../third_party/mfxswitch/docs/MFXSWITCH_REGISTRY.md#well-known-ids)
for both the macOS and iOS C APIs. OmniScale maps each ID to an internal
profile. CLI arguments and `FSR4_PROFILE` still use the profile column.

| MFXSwitch ID | Display name | Runtime profile |
| --- | --- | --- |
| `mfx.amd.fsr.4.1.2` | FSR 4 Lite | `int8-lite` |
| `mfx.amd.fsr.4.1.1` | FSR 4 Full | `exact-fast` |
| `fsr.4.1.2.rg` | FSR 4 Lite RG | `int8-lite-lossy` |
| `fsr.4.1.1.rg` | FSR 4 Full RG | `lossy2` |

The two RG entries report their corresponding base ID in `derivedFrom`.
Pass the RG entry's own identifier to select that variant.

To build only the archive and headers, run `python3 tools/native/build_ios.py build/ios-sdk`
with a new output directory and the iPhoneOS SDK installed. The standalone SDK build checks that the linked device executable includes only the Full encoder. The app build adds `--include-lite` to include both encoders. To package resources add `--runtime <NativeRuntime>`
pointing to a prepared installer runtime from the same revision.

## GPU parity check

On an M5 with matching offline Full and Lite caches in the checkout's
`build` directory, compare output, history and recurrent state against the
native package. Use both resolution tiers.

```sh
make build/tests/fsr411_mpp_ab
for height in 1080 1440; do
  width=$((height * 16 / 9))
  build/tests/fsr411_mpp_ab "$PWD/build/native-runtime" \
    --before-root "$PWD" --before-build "$PWD/build" --current-baseline \
    --size "$((width / 2))" "$((height / 2))" "$width" "$height" \
    --models lite,exact-fast --rounds 2 --verify-every-frame \
    --report "build/native-parity-$height.json" || exit 1
done
```
