# Capture upscaler inputs

Keep OmniScale open and start a game with temporal upscaling enabled. While the game is rendering, press **Control–Option–Command–C**. Press it again to stop early. You can also use **Upscalers → Capture Upscaler Inputs** when one game is rendering.

Open **Upscalers → Show Captures in Finder** to find the recordings in `~/Movies/OmniScale`. Each file holds up to 150 complete frames or 2,000,000,000 bytes including metadata, whichever comes first. At high resolutions the size limit can be reached in a fraction of a second. Captures include the game's rendered scene. Check what you record before sharing.

OmniScale records the first temporal scaler to encode after the request and follows that instance. Recording ends after three seconds of inactivity. If GPU readback or storage falls behind, OmniScale saves the complete prefix instead of skipping frames. Capture adds GPU and disk work, so measure performance with recording off.

This requires the OmniScale macOS provider and a classic Metal command buffer. Metal 4 command buffers, denoising, frame generation and upscaled images are excluded.

## Reading a recording

Run `python3 tools/bench/capture.py recording.omnicapture` to check the file. For replay tools, `frames(path)` yields each frame's metadata and a dictionary of raw byte views keyed by texture role.

The little-endian file starts with a 32-byte header using the Python struct format `<8sIIQQ`. Fields are the ASCII magic `OMNICAP1`, status, complete frame count, total byte length and a stop-request flag. Status 1 indicates normal completion. Status 0 indicates an interrupted recording, 2 an unsupported input, 3 a GPU or write failure, and 4 the staging memory limit. Only complete frames are included.

Each frame starts with a 32-bit unsigned UTF-8 JSON length, the JSON, then exactly `payloadBytes` bytes. Each entry in `textures` gives the offset within that payload, width, height, row stride, Metal pixel format and swizzle. Color, depth and motion are required. Exposure and reactive mask are present when supplied. Rows use the original Metal storage representation. Combined depth/stencil formats store the depth plane alone. Ignore alignment gaps.

For replay, recreate the temporal scaler from `descriptor`, bind the supplied textures and restore the per-frame `scaler` values. Allocate a fresh output texture with the recorded output dimensions and descriptor format. Use the top-level `reset` for effective history resets. Start the sequence with empty history, since earlier frames and the original upscaler’s internal state are unavailable. Use consecutive `timeNs` differences for timing.
