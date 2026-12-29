# Build and benchmark OmniScale

For the prebuilt manager, see [game setup](PLAY.md). For a launcher, game
engine or IPA builder, see the [integration guide](INTEGRATION.md).

See [Upscalers and weights](UPSCALER_PLUGINS.md) for plugin installation, weight import and the in-app GPU benchmark.

## Manager build

Use Apple Silicon, macOS 26 or later, Xcode with the macOS and iPhoneOS
SDKs, and Homebrew Python 3.14+ on the default Apple Silicon prefix.
The app build embeds a private Python runtime, Zstd and SPIRV-Cross for
offline ANR imports. Ensure Homebrew’s python3 and spirv-cross are on PATH.
Prepare the Lite inputs for the embedded iOS framework
once per checkout. The importer reads the DLL without executing it.

```sh
brew install python spirv-cross zstd
xcodebuild -downloadComponent MetalToolchain
python3 tools/fsr412/import_model.py --dll /path/to/amdvkffx64.dll --with-shaders
make installer
```

The default target builds the Local app and installer in `dist/local`.
See [CrossOver setup](../tools/crossover/INSTALL.md) for bottle installation.

Direct launches and the native Steam helper inject the model-free
[injected runtime](https://github.com/mfxswitch/mfxswitch/blob/main/docs/MFXSWITCH_LAUNCHER.md) from `Contents/Frameworks/libMFXSwitchRuntime.dylib`.
The loader resolves the default provider inside the game using the machine-wide
MFXSwitch registry. The provider installs the hooks. A game with a
static runtime takes priority and controls provider loading itself.
Without a compatible provider the launcher leaves rendering to system MetalFX.
OmniScale packages a [provider](https://github.com/mfxswitch/mfxswitch/blob/main/docs/MFXSWITCH_PROVIDER.md) and its model data.

Run `python3 tools/installer/build_app.py v5.3 --out build/launcher --plugins build/ReleasePlugins` in a prepared checkout. Without `--plugins`, the build includes plugins from `build/ReleasePlugins` if that directory exists. Frame generators work the same way with `--generators` and `build/ReleaseFrameGenerators`.

Local builds use `org.fsr4mac.installer.local` for app preferences and
`fsr4-native-macos-local` under Application Support and Caches for provider
settings, ANR, activity and capture. Release builds retain `fsr4-native-macos`.
The machine-wide MFXSwitch default and shared weights still apply to both.
Restart games after switching providers. Each game keeps the provider loaded
at launch. To build only the Local provider, run `make mfxswitch-provider OMNISCALE_LOCAL=1`.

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

## Sparkle plugin updates

The manager embeds the official [Sparkle 2.11.0 SwiftPM artifact](https://github.com/sparkle-project/Sparkle/blob/2.11.0/Package.swift).
The [build script](../tools/installer/build_sparkle.py) verifies the SHA-256
from Sparkle’s package manifest and checks the framework signature. For an
offline build, put the unmodified archive at `build/Sparkle-2.11.0.zip`.
Update the version and checksum together when upgrading.

Each updater targets a private copy of the plugin for both the host and
relaunch bundle. Sparkle schedules checks, downloads and verifies the ZIP
and replaces that copy. The manager’s user driver accepts eligible releases
and acknowledges installation without quitting. On completion the manager
inspects the bundle on disk before activating it. A pending version recorded
before download lets the manager recover an installed update on startup.

The provider reads an atomic `active.json` index of immutable bundles.
The installer requests copy-on-write clones where supported. Existing games
retain their original paths until they exit. Inactive versions are eligible
for cleanup after reboot.

Run `make test-upscaler-plugins` for signed local feed tests with a disposable
publisher key. Only the test controller accepts HTTP on 127.0.0.1.
To also exercise the four signed FSR 4 appcasts and ZIPs before publishing,
run `MFXSWITCH_PLUGIN_RELEASE=../fsr4-mfxplugin/dist/plugins-7 make test-upscaler-plugins`
with the staged release path for the build under test. This uses a private store.

## Plugin publisher domains

The app and plugin tests bundle the [Public Suffix List](https://publicsuffix.org/list/public_suffix_list.dat) from `tools/installer/Resources/public_suffix_list.dat`. Keep the original MPL 2.0 header, revision and private domains when refreshing this snapshot. Run `make test-upscaler-plugins` after updates.

## App update permissions

The graphical installer gives the signed-in administrator ownership of the app directories so Sparkle can replace the bundle and clean up the old copy. This account can replace the provider used by games across the Mac. The installer leaves individual files, symlinks, the registry and its helper root-owned. With no eligible console administrator, the app stays root-owned.

For existing root-owned installations, the first explicit **Install Update** choice in a migration-capable version requests ownership before replying to Sparkle. The update that delivers this feature still uses the previous updater. Cancellation dismisses the update. Background checks never initiate the ownership change. The command checks the console user, path and directory identity across the authorization prompt. It never takes ownership from another user. Other accounts may still need authorization.

## Release build

Use a clean Git checkout on Apple Silicon, macOS 26 or later, Xcode with
the macOS and iPhoneOS SDKs, and the Homebrew dependencies listed under
[Manager build](#manager-build). Import the verified Lite inputs
once per checkout. Keep generated data under the ignored `build/` folder.

Stage the four [FSR plugins](https://github.com/pikandchute/fsr4-mfxplugin) with the same Sparkle feed URLs, keys and versions as the published release. The staging tool verifies the signatures of all four bundles. Use an empty output directory. Keep DLLs, private weights and signing keys outside the staging area. No active plugins are copied from the manager registry.

Copy the published [FSR 3 frame generator](https://github.com/mfxswitch/fsr3-mfxframegen) release bundle into `build/ReleaseFrameGenerators`. The release build requires exactly this generator, with its update settings.

```sh
python3 tools/fsr412/import_model.py --dll /path/to/amdvkffx64.dll --with-shaders
make -C ../fsr4-mfxplugin plugins-all
python3 tools/installer/stage_plugins.py --fsr ../fsr4-mfxplugin/build/plugins
GH_REPO=OWNER/REPO make release INSTALLER_VERSION=v5.5.1
python3 tools/installer/release.py v5.5.1 --check-repo OWNER/REPO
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

- `OmniScale-Installer-v5.5.1.pkg`
- `Runtime-SDK-v5.5.1.zip` with the `MFXSwitchRuntime` and `MFXSwitchRuntimeBundled` SDKs
- `SHA256SUMS`

The package contains all four FSR 4 upscalers, the common and Ultra Performance weights for Full and Lite, and the iOS framework. The release checks compare each plugin’s requirements with the FSR 4 initializer list and verify all four weight files. An isolated first-launch test starts with an empty registry and checks that only the four FSR models become available after weight installation. ANR assets are imported separately. Signing is ad hoc. The command does not notarize, tag or publish.

### App updates

Official stable builds for `mfxswitch/omniscale` also produce
`appcast-payload-<tag>.zip` and `appcast.xml`. Both are covered by `SHA256SUMS`.
The ZIP holds the app for Sparkle. Its name keeps people from downloading it instead of the installer.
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

### Updating the embedded runtime

The [MFXSwitch repository](https://github.com/mfxswitch/mfxswitch) maintains
the specification and runtime. Update the pinned sources under
`third_party/mfxswitch` from a reviewed revision. Keep the build files,
headers, runtime, SDK packaging inputs, tools and runtime tests. Leave the
standalone guides and their documentation checks upstream.

Preserve the optional `observeSystemEncode` callback at offset 48 in
`MFXSwitchInterpolationAPI` when updating the embedded runtime. OmniScale
uses it for native MetalFX frame generation timing. Older runtimes use
`observeSystem` and report activity without a duration.

## Release checks

Use an isolated Python environment for tests. NumPy exercises the numeric
reference checks. Python 3.14+ includes Zstd for the ANR archive tests.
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
```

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
