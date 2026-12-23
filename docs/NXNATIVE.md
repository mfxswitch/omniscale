# Use OmniScale with nxnative on Mac

OmniScale works with nxnative Mac apps. nxnative builds for iPhone and iPad are currently unsupported.

If you already have a game in nxnative, you can enable OmniScale in the game’s settings without rebuilding it. OmniScale can replace the upscaler when the game uses **MetalFX Temporal**. A game that only uses MetalFX Spatial won’t see a change.

Run the OmniScale `.pkg` installer, open **OmniScale** from Applications and choose **Make Default** if prompted. Select **FSR 4 Lite** or **FSR 4 Full** to get started.

## Games you already have

1. Quit the game. In [NxNative](https://github.com/seedds/nxnative), select the game under **Your Games** and open **Settings**.
2. Scroll to **Player Environment Overrides (env.txt)**. Keep any settings you already have and paste this on a new line.

   ```ini
   DYLD_INSERT_LIBRARIES=/Library/Application Support/MFXSwitch/default/lib/libMFXSwitchRuntime.dylib
   ```

3. Click **Save env.txt** and launch the game as usual.

**Using another launcher?** If it has a per-game `env.txt` editor, paste the same line there. You can also open Finder, press **Shift–Command–G** and go to `~/Library/Application Support/nxnative/`. Open the folder named after your game’s title ID and add the line to `env.txt`. If the file is missing, create it as plain text.

To undo this change, remove the line you added, save and relaunch the game.

## Building a new Mac app

If your launcher lets you choose an environment file for the build, open its file picker, press **Shift–Command–G** and paste this path.

```text
/Library/Application Support/MFXSwitch/nxnative/env.txt
```

Select the file and build the Mac app as usual. If you build in Terminal, add this option to your nxnative Mac build command.

```sh
--env-file "/Library/Application Support/MFXSwitch/nxnative/env.txt"
```

If you already use a custom environment file, add the [line above](#games-you-already-have) to your own file and keep using it. nxnative copies your settings into the app when you build. To remove them later, rebuild without the OmniScale entry.

## Check that it’s working

Start playing, then open OmniScale to see which upscaler is active. If OmniScale has loaded but upscaling is inactive, check whether the game is using MetalFX Temporal. You can change the default MFXSwitch provider without rebuilding. The game uses the current default at its next launch.

- **Can’t find the shared file?** Run the latest OmniScale `.pkg` installer. You can also use the per-game steps above.
- **Already have a `DYLD_INSERT_LIBRARIES` line?** Keep it and append the following text to the end of its value, including the leading colon. Leave the spaces unquoted.

  ```text
  :/Library/Application Support/MFXSwitch/default/lib/libMFXSwitchRuntime.dylib
  ```

  If the setting appears in multiple places, edit the one that takes priority. Launch settings come first, then the game’s own `env.txt`, then the copy bundled at build time.
