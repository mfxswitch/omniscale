# Build and benchmark OmniScale

For the prebuilt manager, see [game setup](PLAY.md). For a launcher, game
engine or IPA builder, see the [integration guide](INTEGRATION.md).

See [Upscalers and weights](UPSCALER_PLUGINS.md) for plugin installation, weight import and the in-app GPU benchmark.

## Build from source

Follow the [manager build instructions](NATIVE_RUNTIME.md#manager-build)
for the Mac app or the [CrossOver source guide](../tools/crossover/INSTALL.md#install-from-source)
for a bottle. To build the standalone tools from a fresh checkout, install
Xcode and run these commands from the repository root.

```sh
xcodebuild -downloadComponent MetalToolchain
make -B
python3 tools/fsr412/import_model.py --dll /path/to/amdvkffx64.dll --with-shaders
```

The importer checks the Lite weights and shaders without executing the
Windows DLL. See the [Metal parity tests](FSR412_DLL_PARITY.md).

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
run `MFXSWITCH_PLUGIN_RELEASE=../fsr4-mfxplugin/dist/plugins-4 make test-upscaler-plugins`
with the staged release path for the build under test. This uses a private store.

## Standalone benchmark

```sh
tools/bin/gen_testcase testcases/quality411 quality 1280 720 1920 1080 8
tools/bin/fsr4mac testcases/quality411 out/lite --fsr-version 4.1.2 --profile int8-lite
tools/bin/fsr4mac testcases/quality411 out/bench --fsr-version 4.1.2 --profile int8-lite --bench 10
```

The benchmark writes PNG previews, RGBA16F `.bin` files and `run.json`.

| Profile | Version | Notes |
| --- | --- | --- |
| `int8-lite` | 4.1.2 | Default |
| `int8-lite-lossy` | 4.1.2 | [Lite Lossy](FSR412_LOSSY.md) uses `make lite-lossy-weights` for full grid. `--reduced-grid` uses base weights. |
| `int8-lite-lossy-tiled` | 4.1.2 | Experimental, CLI-only |
| `lossy2` | 4.1.1 | [Full Lossy](FSR411_LOSSY2.md) uses `make lossy2-weights` for full grid. `--reduced-grid` uses base weights. |
| `exact-fast` / `exact` | 4.1.1 | `exact` is the bit-exact reference |

- Optional weights are fetched from pinned upstream releases into `build/`. GPL-trained data is not part of this MIT repository.
- `--temporal-quality 1` enables fine motion and persistent-change repairs for `lossy2`. Mode `2` adds fast Wave32 notes.

---

## Tests

```sh
make test                   # includes installer tests, requires NumPy
make test-fsr4-panel-ui     # native AppKit clicks/layout, needs a GUI session
make build-fsr411-tests
make test-fsr411-gpu
make test-fsr412-optimization
make test-fsr412-lossy      # normal/partial, native/scalar/SIMD, Metal 3/4
make test-fsr41x-rg-gpu     # reduced-grid MPP/SIMD/Scalar parity, skip, fallback, Metal 3/4
make test-fsr411-mpp-fast   # GPU-probed M5 kernels and forced fallback
make test-fsr-pre-m5        # forced SIMD and exact Winograd
```

See the [test environment and release checks](NATIVE_RUNTIME.md#release-checks).
Follow the [release build instructions](NATIVE_RUNTIME.md#release-build) to prepare the model inputs and stage the four FSR 4 plugins. Build a local package with `python3 tools/installer/build_app.py v5.1 --plugins build/ReleasePlugins --pkg`. The Local provider has its own ID. Omitting `--plugins` produces a manager for testing manual plugin installation.

From a clean, prepared checkout run `GH_REPO=OWNER/REPO make release INSTALLER_VERSION=v5.1` for the verified installer, both MFXSwitch SDK archives and checksums in `dist/release/`.

---

## Repository map

| Path | Contents |
| --- | --- |
| `src/common/` | Shared device, backend and input helpers |
| `src/live/` | Live-game hook layer and panel |
| `src/fsr41x/` | FSR 4.1.1 / 4.1.2 runtimes and Metal kernels ([runtime](../src/fsr41x/fsr411_runtime.h), [session](../src/fsr41x/fsr412_session.inc)) |
| `src/fsr402/` | Legacy FSR 4.0.2 runtime |
| `src/anr/` | Experimental ANR frame generation |
| `src/netal/` · `src/cli/` | Netal input layer · standalone CLI binaries |
| `hook/` | MetalFX interception ([fsr4_metalfx.m](../hook/fsr4_metalfx.m)) |
| `tools/` | Per-model importers and weight pipelines, CrossOver, manager, bench, diagnostics |
| `tests/` | Mirrors the `src/` split |
| `build/` · `dist/` | Generated: binaries, shader caches, weights · live hook, releases |

---

## Performance and model references

![FSR 4 and ANR optimization timeline on Apple M5](images/optimization-timeline.jpg)

The chart shows GPU time on a fanless M5. For individual measurements,
see the [benchmark method](../BENCHMARK.md) and [release history](../CHANGELOG.md).

| Performance | |
| --- | --- |
| Heat-aware 1080p/1440p model timings | [FSR_V3_BENCHMARKS.md](FSR_V3_BENCHMARKS.md) |
| M5 INT8 register chains | [FSR_M5_INT8_OPTIMIZATION.md](FSR_M5_INT8_OPTIMIZATION.md) |
| Pre-M5 SIMD and exact Winograd | [FSR_PRE_M5_OPTIMIZATION.md](FSR_PRE_M5_OPTIMIZATION.md) |
| Memory optimization and timing limits | [FSR411_MEMORY_OPTIMIZATION.md](FSR411_MEMORY_OPTIMIZATION.md) |
| Performance and validation | [FSR411_PERFORMANCE.md](FSR411_PERFORMANCE.md) |
| Benchmark method · GPU profiling | [BENCHMARK.md](../BENCHMARK.md) · [FSR411_PROFILING.md](FSR411_PROFILING.md) |

| Models and internals | |
| --- | --- |
| Lite image quality update | [FSR411_QUALITY_UPDATE.md](FSR411_QUALITY_UPDATE.md) |
| FSR 4.1.2 Lossy (formerly Lite 2) | [FSR411_LOSSY2.md](FSR411_LOSSY2.md) |
| Lite Lossy, tiled inference, temporal repairs | [FSR412_LOSSY.md](FSR412_LOSSY.md) |
| Experimental new-look | [FSR412_NEW_LOOK.md](FSR412_NEW_LOOK.md) |
| Original-shader oracle, geometry, POST CNB | [FSR412_UPSTREAM_ORACLE.md](FSR412_UPSTREAM_ORACLE.md) |
| ANR FG / MetalFX replacement | [ANR_RESEARCH.md](ANR_RESEARCH.md) |
| Input format · status and limits | [FSR411_INPUT_CONTRACT.md](FSR411_INPUT_CONTRACT.md) · [STATE.md](STATE.md) |
| Model sources | [third_party/fsr411/README.md](../third_party/fsr411/README.md) |
| Old FSR 4.0.2 model | [architecture](FSR402_ARCHITECTURE.md) · [guide](GUIDE_FSR402.md) |
