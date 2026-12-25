# Releases

## v5.3 (2026-12-24)

- Import the ANR FG-V.B20 ZIP or extracted folder from **Frame Generation → ANR**. OmniScale handles conversion locally.
- See GPU time for native MetalFX frame generation alongside the existing ANR timing.
- Import embedded weights from more file types when an installed plugin declares a matching filename or pattern.
- [Setup and upgrade instructions](docs/releases/v5.3.md)

## v5.2.2 (2026-12-23)

- **Weight Manager improvements** — See how many files are missing and reach the import buttons without scrolling through filenames. Expand **Details** for individual files. Hover over a source link to see its URL.
- [Setup and upgrade instructions](docs/releases/v5.2.2.md)

## v5.2.1 (2026-12-23)

- Fix a game discovery issue that could leave newly installed Mac games missing from the list until OmniScale restarted. Choose **Refresh List** after installation finishes.
- [Setup and upgrade instructions](docs/releases/v5.2.1.md)

## v5.2 (2026-12-23)

- Install and update plugins using manifest schema 2. Existing schema 1 plugins continue to work with plugin ABI 1.
- Keep the four bundled FSR 4 plugins at build 7.
- [Setup and upgrade instructions](docs/releases/v5.2.md)

## v5.1.4 (2026-12-22)

- Fix a startup hang during plugin signature checks.
- Add a shared nxnative environment file for Mac builds and [per-game setup instructions](docs/NXNATIVE.md).
- Record temporal upscaler inputs for replay and include blits and queue waits in GPU timing.
- Show plugin sources with icons and simplify local model IDs in the plugin manager.
- Separate OmniScale Local settings, activity and notifications from the release app.
- [Setup and upgrade instructions](docs/releases/v5.1.4.md)

## v5.1.3 (2026-12-20)

- Require plugin IDs to match their GitHub repository or publisher domain for URL installs and updates.
- Set up app update permissions for eligible administrators during installation or a subsequent Sparkle update.
- Dismiss the update when permission is declined so Sparkle does not prompt again during the same attempt.
- [Setup and upgrade instructions](docs/releases/v5.1.3.md)

## v5.1.2 (2026-12-19)

- Compare relative FPS against the system upscaler and include the selected upscaler in benchmarks.
- Support plugin ZIP imports and confirmed replacements. Fix loading for quarantined manual imports.
- Bundle FSR 4 build 7 and read DLL sources from plugin manifests.
- Update CrossOver Preview support, menus and Lite performance warnings.
- [Setup and upgrade instructions](docs/releases/v5.1.2.md)

## v5.1.1 (2026-12-19)

- Bundle FSR 4 build 5 for Full, Full RG, Lite and Lite RG with GPU optimizations for Apple M5.
- Use FP16 history by default in both Reduced Grid variants.
- [Setup and upgrade instructions](docs/releases/v5.1.1.md)

## v5.1 (2026-12-18)

- Check for app updates in OmniScale and optionally install them on quit.
- Install plugins from GitHub or an HTTPS feed. Control automatic updates for each plugin.
- Install the four included FSR 4 build 4 plugins in the shared store so they can update independently.
- [Setup and upgrade instructions](docs/releases/v5.1.md)

## v5.0.2 (2026-12-18)

- Discover and launch non-Steam shortcuts assigned to NotProton and track activity outside Steam libraries. Thanks to @ANKITRA-J for [PR #3](https://github.com/mfxswitch/omniscale/pull/3).
- Read weight requirements from installed plugins. Export all verified weights or only those used by installed plugins. Restore new backups before installing plugins.
- [Setup and upgrade instructions](docs/releases/v5.0.2.md)

## v5.0.1 (2026-12-17)

- Remove the bundled DLSS 3 Preset E, DLSS 4 Preset K and XeSS XMX plugins. All four FSR 4 variants and their weights remain included.
- [Upgrade instructions](docs/releases/v5.0.1.md)

## v5.0 (2026-12-17)

- Rename FSR4Mac to OmniScale and update the app and menu bar icons. Offer to migrate native Steam launch options with a backup and a restore command in the app menu.
- Bundle four FSR 4 plugins with Full and Lite weights, plus DLSS 3 Preset E, experimental DLSS 4 Preset K and experimental XeSS XMX with user-imported weights.
- Add plugin management, DLL and weight-set import, and backups of all verified weights.
- Benchmark installed upscalers without running a game.
- Show game activity and setup notices above the game list. Switch unavailable selections to system MetalFX.
- Use a package installer and machine-wide MFXSwitch registry. Refresh NotProton and CrossOver integrations.
- [Upgrade instructions and compatibility](docs/releases/v5.0.md)

[Earlier releases](https://github.com/mfxswitch/omniscale/releases)
