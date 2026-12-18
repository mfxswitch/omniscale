# MFXSwitch Weights

A player can import a file once and use it with multiple plugins, providers or forks. MFXSwitch defines how to name, find and verify that file. Each implementation declares which files it needs.

## Sharing files

Use the [plugin manifest](MFXSWITCH_PLUGINS.md) to declare each required file in `weights`. The combination of the weight entry’s `modelID` and `sha256` identifies a shared file. The plugin ID, selectable model ID and display name can all differ between consumers.

For example, two plugins can implement standard and reduced-grid variants. Both use `com.example.upscaler` for shared files. If only one variant needs another file, only its manifest lists that file. A new version can replace a file by changing its digest while older versions continue to use the previous bytes.

* Agree on a stable directory ID using the [model ID rules](MFXSWITCH_REGISTRY.md#upscaler-models). No central registration or shared manifest is needed.
* Declare the exact byte count, SHA-256 and rolling fingerprint of each original file. The optional name helps people identify a file. Never use it as a path.
* Managers collect requirements from validated installed plugins. Deduplicate identical entries within a directory. Reject conflicting lengths or fingerprints for the same digest. A plugin update or removal changes the requirements without deleting shared files.
* A standalone implementation can carry its own requirements and use the same paths and verification rules.

## Verbatim weights

Share the original bytes. For a container such as a DLL, identify each required contiguous file or tensor range before conversion. Keep packing, transposition and GPU-specific layouts inside the implementation. Import and export the verified original bytes unchanged.

## macOS storage

Store files under `/Library/Application Support/MFXSwitch/weights/sha256/<modelID>/`. Use a real directory for each model and name each file or final symlink `word1-word2-word3-<fingerprint>-<sha256>` without an extension.

## BIP39-SHA filenames

1. Compute SHA-256 over the file bytes once. Encode all 32 bytes as 64 lowercase hexadecimal characters.
2. Read the first 33 digest bits from left to right, most significant bit first. Split them into three consecutive 11-bit unsigned integers.
3. Use each as a zero-based index into the [BIP39 English list](https://github.com/bitcoin/bips/blob/master/bip-0039/english.txt). Keep the three lowercase words in order.
4. Compute the rolling fingerprint described below over the first 64 bytes of the installed file, or all bytes if shorter.
5. Join the three words, the 16-digit fingerprint and the entire 64-digit SHA-256 with ASCII hyphens.

The prefix uses only the BIP39 word list and bit ordering. No mnemonic checksum or seed derivation is needed. For example, 32 zero bits followed by a one bit give indices 0, 0, 1 and the prefix `abandon-abandon-ability-`.

### Rolling fingerprint

Read unsigned bytes in file order. Start with `h = 0`. For each byte `b`, compute
`h = (h * 1000003 + b) mod 2^64`. Format the result as exactly 16 lowercase
hexadecimal digits, most significant digit first, including leading zeros.
Do not pad short files. For example, the four ASCII bytes `test` produce
`49d6dac7d53cbed6`. The bytes 0 through 63 in ascending order produce
`cd7e5e8b9f108f20`. Appending bytes to that 64-byte sequence changes
the digest but leaves the fingerprint unchanged.

A scanner looking for a verbatim file of known length can roll a window of
`n = min(64, bytes)` bytes through a larger container. Precompute
`factor = 1000003^n mod 2^64`. For each one-byte advance, compute
`h = (h * 1000003 + incoming - outgoing * factor) mod 2^64`.
On a match, check that the entire candidate fits and verify its full SHA-256.
Continue scanning after a false match. Identical headers and fingerprint
collisions are allowed. Neither the fingerprint nor the three words establish identity.

### Offline tools

Run `python3 tools/weight_name.py FILE` or `python3 tools/weight_name.py --sha256 DIGEST --fingerprint HEX`. The fingerprint cannot be computed from the digest alone.

For the four ASCII bytes `test`, the example plugins share this path.

```text
/Library/Application Support/MFXSwitch/weights/sha256/com.example.upscaler/panel-custom-call-49d6dac7d53cbed6-9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08
```

## Reading weights

Use the model ID, byte count and digest your implementation expects. Use the fingerprint supplied in the plugin manifest when available. Try a local resource first if you have one. For a shared resource, open the complete path to the BIP39–SHA filename in one operation, following the final symlink. Do not require directory enumeration, a successful parent directory open or a separate readability check. The [reference reader](../src/common/mfxswitch_weights.h) accepts both regular files and links.

Check the open descriptor for a regular file and the expected size. Read at most that size and verify the SHA-256 of the bytes you will use. Keep those verified bytes rather than reopening the path. Treat missing, inaccessible, broken or mismatched entries as unavailable. Readers leave the store unchanged. On ENOENT, try `word1-word2-word3-<sha256>` and then the bare SHA-256 in the same directory. If no fingerprint is known, start with the first legacy name. If both legacy names are absent, readers with directory access may look for a fingerprinted filename with the same words and digest. Apply the same checks at each step and stop on any error other than ENOENT. Never substitute a legacy file for an opened file that failed verification.

## Installing shared weights

Use the [machine-wide registry directory](MFXSWITCH_REGISTRY.md#machine-wide-access). All accounts share this store. Regular files remain available when the supplying app moves or is removed.

Use the new names for new files. Importers should also accept both legacy names. Preserve existing files for older readers. Publish complete entries atomically. Reuse matching files and valid links. Verify the incoming bytes against the expected size and SHA-256 before repairing an incorrect entry. Atomically replace the directory entry itself, never write through a symlink.

On macOS, create `weights/` and `weights/sha256/` with ownership `root:wheel` and mode `01777` so any account can create a model directory or stage a file. Use mode `0777` for the individual model directories and `0644` for weight files. Any account can replace or delete a weight regardless of who imported it. Treat the store as untrusted and verify the bytes on every load.

On macOS 27, a sandboxed test game could read regular files under `/Library/Application Support/`. Access to a provider does not guarantee access to every weight or symlink target. Treat inaccessible weights as unavailable. iOS games use packaged resources and never consult this store.

## ZIP weight sets

A weight set is a ZIP archive with one directory per weight model ID at the archive root. Each file has the same relative path as in the shared store under `weights/sha256/`. No plugin or manifest is needed to restore it.

```text
com.example.upscaler/
    panel-custom-call-49d6dac7d53cbed6-9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08
```

Include one entry per directory and digest. When separate directories need identical bytes, include the file in each directory. Validate the directory ID and recompute the filename from the bytes before publishing a file. A filename confirms content identity only. Plugins must still verify their own requirements before using the file.

Legacy flat archives lack directory IDs. Restore those entries only when an installed implementation supplies the destination and expected size and digest.
