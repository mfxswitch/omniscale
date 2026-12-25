# Experimental ANR frame generation on Metal

## Current result

The ANR `FG-V.B20` addon (as well as legacy `FG-V.B14` kits) is supported via
an **independent native Metal runtime**. It does not load or launch `bin/check`
in a game. Model inference runs on the game's own Metal command buffer.

`hook/anr_metalfx.mm` intercepts the **frame interpolator** D3DMetal creates
for DLSS FG. It is separate from the temporal-upscaling hook:

```text
Game DLSS FG -> D3DMetal -> MetalFX FG encode -> our ANR runtime -> game output
```

- **2x FG (`anr`)**: one intermediate frame (`t=0.5`) per real-frame pair. D3DMetal
  continues to submit commands and present frames with zero presentation hook overhead.
- **3x FG (`anr3x`, V.B20 only)**: two intermediate frames (`t=1/3` and `t=2/3`)
  generated from a single shared pair-encoder pass. `t=1/3` writes to MetalFX's
  output texture; `t=2/3` writes to a per-slot texture and is inserted right after
  `t=1/3` via a lazy `CAMetalDrawable` / `MTL4CommandQueue` (Metal 4) or
  `MTLCommandBuffer` (Metal 3) presentation hook with EMA-smoothed 1/3 pacing.
- **Dynamic resolution & native encodings (V.B20 `fsr4_anr_runtime_v2`)**: serves
  any resolution from `640x360` to `7680x4320` (e.g., `1710x1073`, `1920x1080`,
  `2560x1440`, `3840x2160`) directly in native `srgb8`, `pq10`, or `scrgb16`
  without SDR/PQ10 round-trip conversion.

**Verified here:** V.B20 dynamic replay, reference quality gates (`t=0.5` and `t=0.75`),
real MetalFX objects on Metal 3 and Metal 4 (PQ10, linear HDR, and `1710x1073` native
`srgb8`), x86_64/Rosetta, live `MetalFX <-> ANR 2x <-> ANR 3x` switching, `CAMetalLayer`
3x frame insertion, motion-position checks (`t=0.5`, `t=1/3`, `t=2/3`), UI recomposition,
and interleaved M5 A/B benchmarks.

**Not yet verified:** long gameplay sessions across arbitrary CrossOver titles,
game-specific camera/color conventions, or live 3x frame-pacing smoothness in every
display/VSync configuration. This remains an experimental integration.

## Source of the model and shaders

Release: https://github.com/apex-compute/ANR/releases/tag/FG-V.B14

The downloaded macOS archive matches GitHub's asset SHA-256:

```text
0e2abcadf32bf3588199908dff23765fb7693cf74e6e2f8d5562867a3512dc50
```

Its `NRX1` containers contain:

- `program.json`, including dispatch order, buffer shapes, bindings and uniforms;
- `weights.bin`: 43,520 bytes in the selected Metal program;
- seven native Metal libraries and 21 DXIL shaders used by the full selected
  graph, plus reflection metadata;
- test input pairs and reference images.

The NRX loader was reconstructed from the arm64 `bin/check`, SHA-256
`64aa5480521e6bdfff499b759c6f2732eed4a12a3f88953244a25272fce0285d`,
transform at `0x100040954` and container parser at `0x10003f6b8`.
Packing is a SplitMix64-derived XOR stream over a Zstd frame, not missing
remote model data. REA/Ghidra static evidence for the transform was retained
as `ev_ca098a0ffdb44ce9bdf2ff1bc16a3bd31ea444f0631eac67618d96129a382b15`.
Addresses/evidence are build-specific, and recovered code is not original
source. The diagnostic extractor never executes the kit.

Native shader reflection reveals `_nr_root` at Metal buffer index 2,
pointing to a table of 24-byte resource entries. The `nativeMetal.index`
JSON field is **not** a direct Metal buffer binding. Treating it as one
produced a wrong image; the independent runtime now follows the actual
compiled ABI and verifies output images, not just dispatch counters.

The DXIL shaders are converted locally using the Apple-signed
`libmetalirconverter.dylib` included in the kit. No modified Apple library,
Windows DLL execution, kernel source reconstruction or NVIDIA model is
required for ANR.

## Prepare local runtimes

### Preparing `FG-V.B20` (recommended: dynamic resolution + 3x + M5 MPP)

Download the official `anr-fg-V.B20-addon.zip` from
https://github.com/apex-compute/ANR/releases/tag/FG-V.B20 (requires `spirv-cross`
and Xcode's `metal` compiler; no Windows DLL or Metal Shader Converter SDK required):

```sh
python3 tools/anr/prepare.py --addon /path/to/anr-fg-V.B20-addon.zip \
  --output out/anr_runtime_v20
```

This emits a single ~1.5 MB `fsr4_anr_runtime_v2` directory containing:
- `manifest.json`, `program_{pq10,srgb8,scrgb16}.json`, and `weights_{pq10,srgb8,scrgb16}.bin`;
- `kernels.metallib` (portable Metal 3.1/Apple7+ shaders with `optnone` stripped and
  plain threadgroup loads/stores in gather kernels);
- `kernels_mpp.metallib` (Metal 4.0 MPP NAX `conv_packed_m1` kernel automatically
  used on `MTLGPUFamilyApple10` / Apple M5+, falling back cleanly on M1-M4).

### Preparing legacy `FG-V.B14`

Supply an extracted kit and an Apple Metal Shader Converter header directory.
The headers can come from an existing SDK installation. This project does not
install the SDK or silently download it. The conversion tool uses the C API
in `metal_irconverter/metal_irconverter.h`; the locally tested headers were
Apple's 1.1 declarations, also retained in
[MethanePowered/MetalShaderConverterBinary](https://github.com/MethanePowered/MetalShaderConverterBinary/tree/cfed9ebffb64e1d784853edb8cdeea32456a75a0/include).
Headers were used externally and are not vendored here.

```sh
python3 tools/anr/prepare.py --kit /path/to/anr-fg-V.B14-kit-macos \
  --converter-headers /path/to/include --size 1080p \
  --output build/anr_runtime/1920x1080
```

Repeat with `--size 1440p` / `--output build/anr_runtime/2560x1440`, or
`2160p` / `build/anr_runtime/3840x2160`. `--backend packed` prepares an
alternative packed-FP16 graph from the same pinned weights. It uses three
native and 25 converted kernels. Keep it in a separate runtime directory;
run the same verification before choosing it for a game. Existing outputs are refused and a
failed preparation does not expose a half-built runtime. Original kit
files are not modified. The selected packs, weights and converter have
pinned identities, and each generated runtime has an asset hash inventory.

All prepared/proprietary assets stay under ignored `build/`.

## Standalone model verification

```sh
python3 tools/anr/verify.py --runtime build/anr_runtime/1920x1080 \
  --kit /path/to/anr-fg-V.B14-kit-macos --size 1080p \
  --frames 64 --out build/anr-verification-new
```

By default this runs only our native executable. `--compare-testkit`
explicitly also invokes the supplied upstream `bin/check` for a comparison.
The suite checks `t=0.5` and `t=0.75` against the release's reference-quality
thresholds. A second phase alone is not a full multi-frame presentation test.

Observed reference PSNR on M5:

| Resolution | `t=0.5` | `t=0.75` | Both kit gates passed |
| --- | ---: | ---: | --- |
| 1920x1080 | 87.87 dB | 89.18 dB | yes |
| 2560x1440 | 88.37 dB | 89.26 dB | yes |
| 3840x2160 | 88.53 dB | 90.12 dB | yes |

Outputs are **not byte-identical**. Even repeated kit runs have small
variations. These checks establish scoped inference/format regression,
not perceptual quality in arbitrary games. ANR itself labels the checkpoint
as trained, with quality not validated.

### Pure V.B20 SPIR-V GPU oracle (`tools/anr/verify_oracle.py`)

For `FG-V.B20`, `tools/anr/verify_oracle.py` builds an unoptimized reference
runtime from the same V.B20 SPIR-V graph and compares it directly against the
optimized `build/anr_runtime_v20` on the same GPU across all three phases
(`0.5`, `1/3`, `2/3`) in both Portable and MPP NAX modes (gate: `>= 82.0 dB`
RGB10 PSNR and `max_abs_q10 <= 8`):

```sh
python3 tools/anr/verify_oracle.py --addon /path/to/anr-fg-V.B20-addon.zip \
  --runtime build/anr_runtime_v20
```

Verified on Apple M5 (`v4.5`): **6/6 PASS** - Portable **87.90 / 89.81 / 89.69 dB**
(max `2/1023`), MPP NAX **85.86 / 87.20 / 87.27 dB** (max `2/1023`).

## Optimizations and timings

- Grouped compute encoders reduce encoder creation and global barrier cost;
  memory barriers preserve pass ordering. Set `FSR4_ANR_COALESCED=0` for
  the separate-encoder A/B route.
- Only 2x phase pipelines and tables are loaded in the game bridge.
- Identical pipelines are cached by shader hash, entry point and GPU device.
  Model/history state is never shared between scalers.
- Four independent CPU-write slots retain constants, resource tables,
  textures and fences until their GPU completion. The shared neural state
  is ordered on the caller's queue; no CPU wait is added to the game.
- Previous/current buffers and recurrent histories switch via CPU bindings,
  without full-frame copies.
- GPU-ordered history clearing makes resets safe with queued work.
- Native PQ10/full-resolution input takes a zero-conversion path directly
  into the model and directly back to the game's output texture.
- Failure initialization is briefly cached to avoid recompiling or hashing
  a broken runtime on every encode.

- **V.B20 shader & Metal 4 MPP optimizations (M5+, v4.1-v4.5)**:
  - `strip_optnone_msl()` in `tools/anr/prepare.py` strips SPIR-V Cross
    `[[clang::optnone]]` barriers while keeping depth-tie/scatter kernels
    (`phase_gather_sil_pd`, `bin_blocks`, `logdepth_final`) in strict IEEE math
    (`STRICT_MATH_KERNELS`), and `opt_gather.py` fixes `phase_gather_sil_pd` tap
    ordering, padding masking, and scoped `#pragma clang fp contract(off)` to
    match SPIR-V rounding.
  - Gather kernels (`*gather*`) use plain threadgroup loads/stores outside atomic
    phases (separated by `threadgroup_barrier`), single-atomic cell binning, and
    shared middle-row traversal; `opt_msl.py` replaces emulated ULP division loops
    with `precise::divide`, collapses `TRUST_TAIL` global atomics via `simd_max`,
    hoists loop-invariant math in `trust_half`, and shrinks `occl_flags` /
    `reverse_gather` / `pair_inputs` threadgroup work.
  - On Apple M5+ (`MTLGPUFamilyApple10`), `conv_packed_m1` and `conv_fuse_packed_m1`
    automatically dispatch native Metal 4 `mpp::tensor_ops::matmul2d` NAX kernels
    (`kernels_mpp.metallib`, toggleable via `FSR4_ANR_MPP=0`).
  - Live runtime fuses the frame (`import + decision + pair + phase + export + retire`)
    into **1 compute encoder** with DAG barrier elision (`FSR4_ANR_DAG_BARRIER=0`),
    cached per-slot `MTLResidencySet`s, lazy depth/motion scratch allocation,
    render-sized `anr_import_dm` on exact 1:1/2:1 axes (`FSR4_ANR_NATIVE_DM=1` opt-in),
    and zero-conversion native `srgb8`/`pq10`/`scrgb16` bridge fast paths.
- **V.B20 measured M5 interleaved A/B results**:
  - **1080p 2x (v4.4 cool ABBA)**: **2.82 ms** (**-31%** vs first V.B14 native at
    4.07 ms); **1080p 3x**: **4.22 ms** (**-16.8%** vs v4.1 at 5.07 ms).
  - **1440p 2x (v4.3 ABBA)**: **4.931 ms** (**-29.4%** after `TRUST_TAIL` atomic collapse).
  - **V.B20 pure SPIR-V oracle (`verify_oracle.py`, v4.5)**: **6/6 PASS**,
    Portable **87.90 / 89.81 / 89.69 dB** and MPP NAX **85.86 / 87.20 / 87.27 dB**
    (max **2/1023** across all three phases).
- **V.B14 baseline timings (M5)**:
  - Grouped encoders measured ~4.07 ms (native) / ~3.83 ms (packed) at 1080p,
    6.91 ms at 1440p, and 14.78 ms at 4K.
- Raw GPU counter ticks are calibrated with `sampleTimestamps` and the CPU's
  Mach timebase (~41.667 ns on M5). Standalone GPU durations are **not game FPS
  or a guaranteed ceiling**; thermal state and GPU clocks vary under load.

### Full-resolution V.B20 follow-up on Apple M5

The converter packs the three nonwinning depths together in raster order
and stages the final pass's eight binary16 features without expanding them
until FP32 interpolation. The feature tile shrinks from 576 to 288 bytes.
The output dimensions, tap counts and model weights stay unchanged.

The table reports the median of ten run medians per build and size, using
the v5.3 imported source runtime as baseline. The tests interleaved both
builds for four runs each at 96 frames and six each at 128 frames.
They used the tilted PQ10 scene, MPP, 2x, `ANR_FRAME=1` and phase 0.5.

| Replay size | Baseline GPU time | Updated GPU time |
| --- | ---: | ---: |
| 1920 × 1080 | 2.832 ms | 2.832 ms |
| 2560 × 1440 | 4.986 ms | 4.954 ms |

The 1080p result varied in direction between runs. At 1440p the savings
were about 0.6%. The 720p SPIR-V comparison passed all six portable and
MPP checks with a maximum RGB10 error of 2 and minimum PSNR of 85.89 dB.
The 1080p Metal 3 and Metal 4 hook tests passed for PQ, scRGB and SDR.

The four largest 1080p passes accounted for about 62% of profiled time.
They were input preparation (`trust_half`), final interpolation, phase
gather and pair feature generation. Saving 25% overall from these passes
alone would require cutting their combined time by about 40%. Larger
gather batches, loop unrolling and higher threadgroup limits showed no
consistent end-to-end benefit.

### MetalFX pair-pass fusion on Apple M5

The bundled converter requests `prepare_v20(..., source_only=True, metalfx=True)`.
For the pinned packed graph, `opt_fusion.py` reduces the pair from 23 to 21
dispatches. MetalFX sets flag 128 on every frame, so camera-matrix occlusion
corrections are zero. The input pass reduces the depth minimum using its
existing barrier, reverse gather reads current depth directly, and phase
gather and silhouette repair use zero corrections. The pair-input pass
also reconstructs motion from the push pyramid and computes its bounds.
The two changes save work once per real frame pair, including in 3× mode.

The fused runtime requires flag 128 and rejects matrix inputs. Generic
conversion, the reference graph and unknown translator layouts retain the
original passes. Existing imports are unchanged until reconverted.

These are separate interleaved measurements against the immediately preceding
unfused build with identical input and feature precision. The tilted PQ10
replays used MPP and `ANR_FRAME=1`. Values are medians of six 96-frame runs
per build for 2× and four 80-frame runs per build for 3×.

| Resolution and mode | Unfused | Fused | GPU time saved |
| --- | ---: | ---: | ---: |
| 1920 × 1080, 2× | 2.728 ms | 2.539 ms | 6.9% |
| 2560 × 1440, 2× | 4.866 ms | 4.487 ms | 7.8% |
| 1920 × 1080, 3× | 4.031 ms | 3.890 ms | 3.5% |

All twelve reference comparisons passed across 720p and 1080p, three
phases and both backends. Worst RGB10 error was 2/1023 and minimum PSNR
was 85.89 dB. A 1365 × 767 replay matched the unfused output exactly.
Both MetalFX hook tests passed for SDR, PQ and scRGB. These synthetic
measurements do not establish the speedup in a particular game.

### Phase gather and landing fusion on Apple M5

The MetalFX converter now also folds `trust_phase_neither` into
`phase_gather_sil_pd` for each generated frame. Gather already has the two
motion vectors and coverage values in registers. Its 4×4 reduction now
includes the two motion errors and the missing-coverage statistic. Each
coarse cell can sample the color grid immediately using its own reduced
motion. This removes one dispatch per generated frame. The converter checks
the grids, phase, packing modes, mip count and buffer bindings across all
variants before enabling fusion.

The following interleaved MPP measurements compare the original v5.3
import, pair fusion alone and both fusions in the same session. The
tilted PQ10 scene used six 96-frame runs per runtime at 2× and four
80-frame runs per runtime at 3×. Values are medians of GPU run medians
with `ANR_FRAME=1`. The 3× times include both generated frames.

| Replay | Original | Pair only | Both | Additional saving | Total saving |
| --- | ---: | ---: | ---: | ---: | ---: |
| 1080p 2× | 2.773 ms | 2.546 ms | 2.392 ms | 6.0% | 13.7% |
| 1440p 2× | 5.056 ms | 4.595 ms | 4.298 ms | 6.5% | 15.0% |
| 1080p 3× | 4.142 ms | 3.922 ms | 3.586 ms | 8.6% | 13.4% |

All 12 reference checks at 720p and 1080p passed with minimum PSNR
85.89 dB and maximum error 2/1023. The changed reduction order can
affect rounding. At 1365 × 767 the largest difference from pair fusion
alone was 1/1023. SDR, PQ and scRGB passed both MetalFX hook tests.
Reaching a 25% total reduction at 1080p 2× would require saving another
0.31 ms per pair under the same conditions.

### Native color history and final interpolation

The MetalFX converter writes the quantized PQ10 and SDR input directly
to the native color history texture. This avoids an R32Uint view and
manual channel packing. The final pass derives the four motion and
feature taps from the pixel position within each 32×8 group for all
three encodings. It keeps the original grids and FP32 interpolation.
The PQ10 and SDR outputs use the target's UNORM conversion on store.
Sampling the color textures at half precision failed the quality gate
and was excluded.

Interleaved Apple M5 PQ10 replay with MPP enabled gave the following
GPU medians. Each 2× series used six 96-frame runs per build. The 3×
series used four 80-frame runs. The 1440p series was repeated because
of timing variation. Both series are shown separately.

| Replay | v5.3 | After fusion | Latest | Total saving |
| --- | ---: | ---: | ---: | ---: |
| 1080p 2× | 2.776 ms | 2.389 ms | 2.290 ms | 17.5% |
| 1440p 2× | 5.336 ms | 4.540 ms | 4.094 ms | 23.3% |
| 1440p 2× repeat | 4.922 ms | 4.250 ms | 4.035 ms | 18.0% |
| 1080p 3× | 4.174 ms | 3.566 ms | 3.439 ms | 17.6% |

At 1080p 2×, a 25% reduction would require 2.082 ms, another 0.208 ms
below the new median. The 12 portable and MPP reference tests passed
at 720p and 1080p with minimum PSNR 85.89 dB and maximum error 2/1023.
At 1365 × 767 the largest difference from the previous fused runtime
was 1/1023. Both MetalFX integration paths passed for PQ, SDR and scRGB.

### Direct motion gathering

For V.B20 MetalFX imports, reverse and phase gathering check the motion
bounds of up to 32 source blocks per tile. When all projected samples
share one integer displacement, each bin has at most one source. The
shader looks up that source directly, checks its projected position and
uses its original fractional motion, confidence and bilinear weights.
Adjacent lanes share samples and a 33-element column supplies the left
edge. Mixed displacements, ambiguous rounding, longer lists and global
overflow retain the original binning and overflow paths.

Interleaved M5 PQ10 replay on the tilted synthetic scene, using the same
run counts as above, yielded these median GPU times at full resolution.

| Replay | v5.3 | Before direct gather | Direct gather | Gather change alone | Total time saved |
| --- | ---: | ---: | ---: | ---: | ---: |
| 1080p 2× | 2.755 ms | 2.271 ms | 2.048 ms | 9.8% | 25.7% |
| 1440p 2× | 4.873 ms | 4.010 ms | 3.626 ms | 9.6% | 25.6% |
| 1080p 3× | 4.056 ms | 3.406 ms | 3.015 ms | 11.5% | 25.7% |

All 12 portable and MPP reference checks at 720p and 1080p passed
(minimum 85.89 dB, maximum error 2/1023). The 1365 × 767 replay differed
by at most 1/1023 from the previous build. Metal 3 and Metal 4 integration
tests passed for PQ, SDR and scRGB.

The gain depends on motion coherence. With only the input vectors
replaced in the 1080p replay, stationary and panning fields saved 9.2%
and 9.8% over the previous build. Swirling and discontinuous block
fields cost 1.8% and 1.4% more. These synthetic stress inputs also
showed isolated differences up to 60 and 138 codes against the first
previous-build run. Repeating the previous build alone varied by up to
117 codes on the block field. Parity on these fields remains unresolved.

### Reusing scene-cut samples

On direct full-resolution PQ10 and SDR inputs, the input kernel saves
the 320 × 180 scene detector's luma and motion samples while processing
each 2 × 2 footprint. A dedicated 900 KiB buffer holds these samples.
The histogram and cut decision run immediately afterward, before temporal
state is consumed. The detector retains its motion compensation, cut
thresholds and history reset. Older runtimes and helper libraries, scRGB,
precomposited UI and converted or scaled inputs use the original detector.

These measurements include the live Metal 3 integration and scene
detection. A temporary harness alternated the two tilted PQ10 images
and reversed the motion vectors on the return frame. Each entry is the
median of six interleaved 96-frame medians on M5 at 1080p 2×.

| Helper build | Before | Cached samples | GPU time saved |
| --- | ---: | ---: | ---: |
| Compiled from source at launch | 2.407 ms | 2.258 ms | 6.2% |
| Offline metallib | 2.325 ms | 2.213 ms | 4.8% |

The 2 ms live target remains open. The replay timings above exclude
live scene detection. The live tests force consecutive full-resolution
scene cuts and a subsequent change in depth and motion resolution.

### Compact motion and interpolation buffers

The MetalFX converter stores each direction of intermediate motion as
two FP16 values, reverse flow and weight as FP16×2 plus FP32, and the
two phase coverages as FP16×2. Bounds use the stored vectors so that
binning and gathering agree at integer boundaries. Depth, reverse weight,
final displacement vectors and interpolation arithmetic remain FP32.
Compressing final displacement raised the subpixel stress case to a
13-code difference and was excluded.

The four stores together fall from 36 to 20 bytes per motion pixel.
At 960 × 540 this saves 8,294,400 bytes of writes per 1080p 2× frame,
plus narrower reads. This counts shader payloads. The allocations are
reused and GPU cache behavior determines the actual DRAM traffic.
The final pass stages flow, coverage and validity in separate arrays.
Silhouette detection reads both depths together in the original tap order.

Scene detection packs four histogram bins per word. Each cell contains
at most 110 samples. The detector only reads regional histograms when
coverage and edge changes leave the cut undecided. Each cut-copy thread
handles a 4×4 block. Older helper libraries retain their original dispatch
geometry and buffer size.

On the same M5 live 1080p 2× PQ10 harness with source-compiled helpers,
six interleaved 96-frame runs per build gave median GPU times of **2.212 ms
before and 1.993 ms after** (9.9% lower). Optimized run medians ranged
from 1.988 to 2.0004 ms. This is a synthetic scene with coherent motion.
Reimport the add-on using the updated converter to get the new shaders.

All 12 reference checks at 720p and 1080p passed (minimum 85.88 dB,
maximum error 2/1023). Both Metal integration paths passed for all three
encodings. The discontinuous block-motion stress input remains unstable.
Relative to the first previous-build run, compact output differed by up
to 50 codes, and repeats of the previous build varied by up to 137.

### Staged inputs and SIMD row masks

PQ10 and SDR input preparation now issues the four color, motion and
depth reads together before processing each 2×2 footprint. Reads at
odd edges clamp to the active rectangle. Only in-bounds pixels contribute
to history, scene detection and feature reductions. For all three formats,
the final shader maps each SIMD32 group to one logical row of the 32×8
tile. A ballot produces the hole mask without checking the physical
lane layout. Other SIMD widths retain the shared-memory fallback.

The M5 live Metal 3 test at 1920×1080 2× used the same tilted PQ10 pair
and source-compiled helpers. Across six interleaved 96-frame runs per
build, the median fell from **2.008 to 1.987 ms** (1.1%). Run medians
ranged from 2.001 to 2.019 ms before and 1.973 to 1.993 ms after.
The 1.82 ms target remains 0.167 ms away. The midpoint replay matched
the preceding build exactly. All 12 reference comparisons passed
(minimum 85.88 dB, maximum error 2/1023), along with the 1365×767
Metal 3 test and all six 1080p format and Metal version combinations.

### Motion weights and network input assembly

For the pinned V.B20 no-matrix graph, the phase weight depends on the
frame pair alone. Pair preparation computes it once per source pixel
and direction. Each phase reads the resulting FP32 weight and log depth.
The converter checks the motion encoding, scale and shared depth buffers
before changing the graph. Silhouette repair still reads the log depth.

An 8×8 group now assembles all 64 network input channels. Both banks
of 16 warped features reuse the sampling coordinates for the warped
colors. The second warp also supplies the gain sample. Only the color
statistics need a one-pixel halo for the 3×3 neighborhood. This removes
the separate feature warp groups and the shared-memory output transpose.
The network weights, channel counts and image grids are unchanged.

Two series of six interleaved 96-frame runs per build used the M5
Metal 3 live hook at 1920×1080 2× with the tilted PQ10 pair and
source-compiled helpers. Values are medians of run medians.

| Series | Previous | Restructured |
| --- | ---: | ---: |
| First | 1.953 ms | 1.936 ms |
| Repeat | 1.985 ms | 1.969 ms |
| Combined | 1.973 ms | 1.955 ms |

The combined saving is 0.9%. The synthetic live test remains 0.135 ms
above 1.82 ms. All 12 portable and MPP comparisons passed with minimum
PSNR 85.88 dB and maximum RGB10 errors of 4 codes at 720p and 2 at
1080p. The odd-size Metal 3 check and both Metal paths for PQ10, SDR
and scRGB passed. Reimport the add-on with the updated converter to
use these shaders.

### Concurrent passes and smaller pair outputs

The runtime now groups dispatches into waves from the buffers and textures
they read and write, and places a barrier only between waves. Metal 3 uses
a concurrent compute encoder, so independent passes overlap as they
already could on Metal 4. The two scene-cut helpers take part in the same
schedule instead of running at a fixed position. This changes no output
pixels. `FSR4_ANR_WAVE_SCHEDULE=0` restores the previous order.

For V.B20 MetalFX imports, three shader changes accompany it:

- The pair pass stored a splat weight and a log depth for each direction,
  16 bytes per motion pixel. The readers now rebuild log depth from the
  existing depth buffers, leaving two FP32 weights in 8 bytes. Packing the
  weights into 16 bits each saved a further 0.015 ms but lowered the
  depth-tie scene by up to 6 dB, so it was excluded.
- Input preparation validates motion and linearizes four depths as vectors.
  PQ10 input skips the transfer function away from odd edges.
- PQ10 and SDR interpolation blend the network features vertically once
  per row and column instead of once per pixel.

Interleaved Apple M5 PQ10 medians on the live Metal 3 harness, full
resolution, including scene detection:

| Scene | Before | After | GPU time saved |
| --- | ---: | ---: | ---: |
| 1080p 2×, tilted (15 runs each) | 1.928 ms | 1.812 ms | 6.0% |
| 1440p 2×, tilted (5 runs each) | 3.382 ms | 3.215 ms | 4.9% |
| 1080p 2×, discontinuous blocks (3 runs each) | 2.378 ms | 2.259 ms | 5.0% |
| 1080p 2×, swirl (3 runs each) | 2.217 ms | 2.093 ms | 5.6% |

The tilted reference checks passed at 1280 × 720, 1366 × 768, 1920 × 1080
and 2560 × 1440 for three phases, portable and MPP (minimum 85.9 dB,
maximum error 8/1023). Metal 3 and Metal 4 integration tests passed for
PQ, SDR and scRGB, and at 1365 × 767 for PQ and SDR. Metal 4 live time and
3× time were not measured.

The flat depth-tie scene still fails the reference gate, as it does with
v5.3, and the reference differs from itself between runs there (down to
76.7 dB). At 1080p the lowest phase scores 65.5 dB, equal to the previous
build but below v5.3 (70.6 dB), so that loss predates this change. On the
block field 10 to 12 pixels differ from the reference by more than 8 codes,
against 12 to 14 for the previous build and 7 to 10 for v5.3.

## Test the real MetalFX seam

```sh
make test-anr-live ANR_RUNTIME="$PWD/build/anr_runtime/1920x1080"
make test-anr-input
python3 -m unittest discover -s tests -p 'test_anr.py'
```

The live test creates real MetalFX interpolators, not fake Objective-C classes.
It verifies first-frame priming, replacement, disable/resume, three queued
frames and a stationary generated image. Classic Metal and Metal 4 both gave
about 0.022 RGB10 code steps of average stationary-image error. The HDR
conversion route also passed, at about 1.22 normalized RGB10 steps average
error on the synthetic linear float scene. That quantization/conversion
error is not an HDR visual-quality guarantee for games. A source frame
is still needed for a proper camera-motion/game quality evaluation.

## Install in OmniScale

[Import the V.B20 ZIP](../tools/anr/README.md) directly in OmniScale.
The bundled converter emits per-kernel Metal source and math settings.
OmniScale checks the portable shaders at import. The provider loads them
through Metal and caches each library per device, with optional Metal 4
overrides. Precompiled runtimes remain supported. Run `make test-anr-startup` to check startup behavior.

## UI recomposition

MetalFX `uiTextureComposited` describes the optional **UI texture**, not
whether `colorTexture` already includes a HUD. With the flag set, UI is the
current clean scene plus the HUD; without it, UI is a premultiplied RGBA
overlay. A flag without a UI resource is ignored.

ANR receives only the clean color/depth/motion data. UI is applied once in
the export pass, at the current screen coordinates, without adding it to
temporal history. Separate UI uses premultiplied alpha. For a precomposited
resource, the current clean RGB is removed algebraically and the overlay
residual is applied to the neural result, using a bounded-RGB minimum-opacity
estimate and a smooth contrast gate. Small differences have zero opacity,
so full-screen rounding, dither or grain does not switch world geometry
from the midpoint to the current real frame. High-contrast UI is boosted
continuously; there is no binary changed-pixel phase switch. Alpha of a
precomposited texture is not an opacity mask and is ignored.

The noise floor is `2.5 / 255` for 8-bit, `2.5 / 1023` for PQ10, and
`2.5 / 1024` for `RGBA16Float` HDR (matching FP16 1-ULP precision around `1.0`
so FP32->FP16 rounding does not mark clean backgrounds as HUD). Precomposited
float hudless inputs with sRGB/PQ10 backbuffers are matched via `anr_hudless_match`,
and `_sRGB` hardware texture views are decoded/encoded consistently. A 1/32-grid
opacity sample is collected at most twice per second. `ui_raw_changed`, `ui_soft`,
`ui_opaque` and `ui_opacity_mean` distinguish the old mask footprint from the
new estimated opacity without a heavy video capture. Only completed GPU slots
are read.

Two opaque RGB images cannot uniquely determine the original UI opacity.
This is approximate recomposition, not a claim to match internal MetalFX
decomposition or every translucent/low-contrast UI case.

Unsupported formats, extents, devices, unreadable UI or UI/output aliasing still
use MetalFX. The direct PQ10 fast path is used only without UI; recomposition
has its own generated input texture and retains UI in each of the four in-flight
frame slots. The helper binary uses a versioned name (`anr_helpers_ui_v2.metallib`)
so an old running hook cannot load the new ABI.

`make test-anr-ui` validates Metal 3/4 export over PQ10, linear HDR (`RGBA16Float`),
hardware `_sRGB` and 8-bit SDR (**25 scenarios** per backend, including 50% HUD,
exposure shift, transfer mismatch, clean/noisy composites, near-black one-bit
dither, alpha/NaN controls, immutable inputs, sampled statistics and out-of-range
dispatch canaries). The real MetalFX seam test also checks exact HUD pixels,
flag-only input, both UI modes, three queued changing modes, DRS, scene cuts,
infinite far planes, and rejection of unsafe UI resources.
These are synthetic checks, not Spider-Man gameplay/visual acceptance.

## Camera-shake investigation, 2026-11-12

The real game reached 1920x1080 and recorded 5,197 ANR encodes with no
fallbacks. The user reported shake before pressing diagnostics. Eight
SR-only captures contain 64 frames; seven moving sequences favor the
declared signed MV mapping. A stationary sequence retains a stable SR
output despite varying render jitter. No generated ANR image or presentation
timeline exists in those original captures.

A concrete UI fault was reproduced: one code step of full-screen noise
made the old binary mask copy the current real frame, e.g. 0.130987 instead
of the generated-world value 0.430978. UI v2 removes that phase switch.
This is a verified shader defect and a suspected contributor to the reported
game shake, not proof that every in-game artifact has been resolved.

`make test-anr-motion ANR_RUNTIME=/path/to/1920x1080` adds a real MetalFX
seam regression: constant 24-pixel motion, five consecutive midpoints,
full-size/1280x720 motion inputs, and varying jitter. ANR matches the
12/36/60/84/108-pixel positions on Metal3 and Metal4. The jitter-correction
fields are gated by ANR flag 16, which this bridge does not set. D3DMetal
passes NGX motion scale through its wrapper/replayer; no preliminary scale
operation was observed there. Neither hypothesis justified changing game
motion settings. Native static evidence is retained locally in
`build/anr_diagnostics/d3dmetal-native-evidence.json`.

## Remaining game limitations

- Legacy `FG-V.B14` runtimes only support their prepared fixed output sizes;
  `FG-V.B20` (`fsr4_anr_runtime_v2`) supports any dynamic size from `640x360`
  to `7680x4320` as well as color/depth/motion/output subrect offsets (ABI v2).
- Distortion textures are unsupported and fall back to original MetalFX.
  UI recomposition is supported as documented above; unsupported UI resource
  layouts still fall back rather than dropping the HUD.
- Mismatched input/output formats are accepted for 8-bit BGRA/RGBA/`_sRGB` twins
  and precomposited `RGBA16Float` hudless + 8-bit/PQ10 backbuffers; other
  ambiguous mixtures fall back to MetalFX.
- Raw RGB10A2 defaults to PQ10; 8-bit unorm and `_sRGB` views use SDR code
  values; linear float textures use the scRGB route. Metal does not report
  transfer functions, so verify the game's colorspace. Override with
  `FSR4_ANR_COLOR=linear|srgb|pq10` when known. Linear HDR is normalized using
  `FSR4_ANR_WHITE_NITS` (203 by default). This is not game-specific HDR proof.
- Valid positive near plane and `farPlane > nearPlane` (including infinite far
  planes, tracked across previous/current frames), known motion scaling, and
  subpixel jitter are required. Motion follows MetalFX's previous-minus-current
  convention. GPU scene-cut detection (`fsr4_anr_scene_cuts()`) and >500 ms frame
  gaps re-prime history cleanly rather than blending across cuts/menus. Camera
  matrices are not fabricated: the model's explicit no-matrix path is selected.
- Four slots are bounded. If the game queues more uncompleted frames, it falls
  back and primes the next accepted history instead of overwriting GPU input.
- Submission order must be one ordered queue per interpolator. This is the
  MetalFX contract used by the tested seam; arbitrary cross-queue use is not
  supported by this bridge.

## Rights and reproducibility

No ANR weights, kernel binaries, original kit executable, Apple converter or
NVIDIA DLL is committed or packaged. Extraction and execution use explicit
local inputs. ANR's release source for the model/runtime is still unavailable;
extractability does not automatically grant redistribution rights. Preserve
upstream and Apple terms and review them before publishing a binary bundle.
The code here is an independently implemented host/format bridge, not a
claim that ANR's model or compiled shaders are MIT-licensed.
