# Set up ANR frame generation in OmniScale

1. Download **anr-fg-V.B20-addon.zip** from the
   [ANR FG-V.B20 release](https://github.com/apex-compute/ANR/releases/tag/FG-V.B20).
   Leave it zipped or use the folder your browser extracted.
2. Choose **Frame Generation → ANR → Import ANR…** and select the ZIP or
   folder. Wait for the ready message. You can also select a previously
   built **anr_runtime_v20** folder containing manifest.json.
3. Choose ANR 2× or experimental ANR 3× under Frame Generation. Enable
   frame generation in the game. The game or compatibility layer must
   request MetalFX frame interpolation. Choose **Use system default** to
   return to Apple's implementation.

OmniScale includes the converter and uses the Mac’s built-in Metal compiler.
You don’t need Xcode, Homebrew, Python or the add-on’s installer scripts.
Only FG-V.B20 is supported. OmniScale checks the original packs, converts
them locally and stores the runtime under Application Support. Keep the
generated model files and shaders local. A failed import leaves the
previous runtime in place.

## Optional developer build

For a precompiled runtime with .metallib files, use the following steps
from the repository root. These tools are only needed for this manual build.

Use Python 3.9 or later and full Xcode 26 or later. Open Xcode once to finish
setup. Install missing command-line dependencies with Homebrew (https://brew.sh).

```sh
brew install spirv-cross zstd
xcodebuild -showComponent MetalToolchain
```

If the Metal Toolchain is missing, run the following command.

```sh
xcodebuild -downloadComponent MetalToolchain
```

If the status is already installed, try the build first. The script checks
for a working compiler and linker even when Xcode has cached an old tool path.

### Build the folder

Run this command from the repository root.

```sh
python3 tools/anr/prepare.py --addon "$HOME/Downloads/anr-fg-V.B20-addon.zip" --output out/anr_runtime_v20
```

If your browser extracted the ZIP, pass the path of the extracted add-on
folder after `--addon`. The output directory must be new. To rebuild without
overwriting an earlier result, choose a different output name.

A successful build prints the output path and a kernel count. The folder
contains manifest.json, kernels.metallib, program files and weights for
three color formats. The additional kernels_mpp.metallib is optional.

```sh
open -R out/anr_runtime_v20
```
