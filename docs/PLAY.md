# Set up a game in OmniScale

Run the `.pkg` installer and authorize installation. It registers OmniScale and makes it the default only if no default exists. Open **OmniScale** from **Applications** to install its shared weights. Changing the default or unregistering OmniScale requires administrator authorization. The default applies to all users on this Mac. Each user can choose their own upscaling mode.

OmniScale checks for app updates daily. Choose **Yes** to download updates in the background and install them when you quit OmniScale. You can also enable [plugin updates](UPSCALER_PLUGINS.md#update-plugins) separately. Choose **No** to be prompted once per release. You can change either setting in the OmniScale menu or choose **OmniScale → Check for Updates…** at any time. Use the installer package for the first installation.

When upgrading from an earlier beta, update the NotProton plugin and reinstall the integration in existing CrossOver bottles to refresh their launcher libraries. Older clients still look in the previous per-user registry.

Choose **FSR 4 Full** or **FSR 4 Lite** to get started. Both include their weights. The Reduced Grid variants trade detail for speed.

The DLSS setting in a Windows game only selects the input path. You can still use FSR 4 without importing any NVIDIA files.

Choose **Upscalers → Benchmark Upscalers…** to [compare GPU times](UPSCALER_PLUGINS.md#benchmark-upscalers).

When frame generation is active, the activity panel shows the recent average GPU time for MetalFX or ANR in milliseconds. This measures frame interpolation separately from upscaling and total frame time. The time appears after about half a second of continuous rendering and stays hidden if GPU timestamps are unavailable.

OmniScale isn’t notarized. If macOS says Apple can’t verify the app on
first launch, proceed only if you trust the download and are sure it hasn’t
been altered. Open **System Settings → Privacy & Security**.
Scroll down to OmniScale, click **Open Anyway**, then confirm with **Open**.
[Apple’s instructions](https://support.apple.com/en-us/102445)

Find your game or CrossOver bottle in the list. If it’s missing, check **All**,
then use **Add** to select a Mac game, a folder of Mac games, or a CrossOver
bottle folder containing `cxbottle.conf`.

Direct launches, the native Steam helper, CrossOver and the shared NotProton plugin
use the Mac’s default upscaling app. Choose **Integrations → Make Default**
to use this copy of OmniScale. If the game cannot load the app’s upscaler,
it keeps using system MetalFX.

## Steam games

**Upgrading from FSR4Mac?** Quit Steam and choose **Update Launch Options…**
above the game list in OmniScale. Click **Update**. OmniScale backs up `localconfig.vdf` before replacing the old
commands. If you customized a launch command, update the helper path manually
before removing FSR4Mac.

To undo an update, quit Steam and choose **Integrations → Restore Steam Launch Options**
from the menu bar. Select the account and backup date. OmniScale warns you if
Steam’s configuration file has changed since the update. Only games still using the
OmniScale command are restored. Those games need FSR4Mac installed again at its
original location.

### Setting up a game manually

1. For the Mac version, click **Setup** next to the game in OmniScale, then
   **Copy Launch Option**. If you play the Windows version, follow the **NotProton** or
   **CrossOver** steps below instead.
2. In Steam, right-click the game and open **Properties → General**. Save any
   existing launch options, then paste the command into **Launch Options**.
3. Click **Play** in Steam and select **MetalFX Temporal** in the game.

You can keep this launch option when using NotProton **Native (with plugins)**.
The launch option handles OmniScale, so you can leave its plugin off for that game.

## nxnative games on Mac

Follow the [nxnative setup guide](NXNATIVE.md) to enable OmniScale in a game you already have or include it when building a new Mac app.

## Native games (App Store, recomps, etc.)

1. Click **Launch** in OmniScale each time you play.
2. Select **MetalFX Temporal** in the game's graphics settings.

If **Hardened Runtime** or **Library Validation** blocks launch, click **Setup**
to see what the game requires.

## NotProton

1. In OmniScale, choose **Integrations → Make Default** if you want to use this copy.
2. Click **Install Plugin** in the main window. You can do this before adding any games.
   If prompted, click **Update Plugin** instead.
   OmniScale removes the original **FSR 4** plugin once the shared plugin is installed.
   Customized files are left alone.
3. In Steam, open **Properties → Compatibility** for the game and select NotProton.
   This also works for Windows games added with **Add a Non-Steam Game**.
   Under **OmniScale MFXSwitch Plugin**, turn on **Use default provider**. Check this
   switch again after updating because Steam may have saved the old library path.
4. Launch from Steam and select **DLSS Super Resolution** in the game.

## CrossOver

Use CrossOver 24 or later with **D3DMetal**. These steps also apply to Steam games
installed inside the bottle.

1. Close all games and bottles using that copy of CrossOver.
2. In OmniScale, click **Setup** next to the bottle, then **Install**. If OmniScale detects an older installation, choose
   **Update Integration** or **Upgrade to OmniScale** instead.
3. Launch the game through CrossOver and select **DLSS Super Resolution**.

On CrossOver 26, installation changes the shared D3DMetal framework. To restore
it, click **Remove…** for each configured bottle. See the
[CrossOver guide](../tools/crossover/INSTALL.md) for command-line setup and removal.
