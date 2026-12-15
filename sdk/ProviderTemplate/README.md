# MFXSwitch provider starter

Run `make test` on macOS 26 or newer with Xcode 27. This builds a universal, ad hoc signed provider under `build/Provider/` and checks the manifest and model catalog through the static runtime. The test loads only the local build and leaves your registry unchanged.

1. Change the provider ID and display name in `manifest.json`. Keep the model IDs and names identical in the manifest and `Provider.m`.
2. Replace the bilinear kernel in `encode`. The sample demonstrates a spatial filter on the temporal path for classic command buffers and full RGBA16Float textures. It ignores motion and jitter. Unsupported frames go to system MetalFX.
3. Keep per-scaler resources in `*state` and release them in `releaseState`. A temporal model should honor `frame->reset`. Return false only before submitting any work.
4. Run `make test` again. To test rendering, pass the absolute path of `build/Provider` to a game using the initialization sequence in `Check.m`.

Ship the provider directory with its manifest, dylib and any required assets. Use your own signing identity for distribution. Only the test executable links the runtime. The dylib exports one entry point and never installs hooks.
