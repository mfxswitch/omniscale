# Set up a game in FSR4Mac

[Download the v5.0 Beta 2 DMG](https://github.com/pikandchute/fsr4-native-macos/releases/tag/v5.0-beta.2).
Open the disk image and drag **FSR4Mac** onto the **Applications** shortcut.
If Finder asks for authorization, enter an administrator’s credentials.
Eject the disk image and open **FSR4Mac** from **Applications**.

If you open FSR4Mac elsewhere, choose **Move to Applications** or **Move and Replace**
when prompted. Some sandboxed games may use system MetalFX if you choose **Continue Here**.

Keep FSR4Mac in Applications. The first v5 beta copied model weights into
the [shared folder](../third_party/mfxswitch/docs/MFXSWITCH_WEIGHTS.md). Newer builds link to the files
inside the app so sandboxed games can use them. If you move or reinstall
FSR4Mac, open it once from Applications to repair broken links.

Choose **FSR 4 Full** or **FSR 4 Lite** in FSR4Mac.

FSR4Mac isn’t notarized. If macOS says Apple can’t verify the app on
first launch, proceed only if you trust the download and are sure it hasn’t
been altered. Open **System Settings → Privacy & Security**.
Scroll down to FSR4Mac, click **Open Anyway**, then confirm with **Open**.
[Apple’s instructions](https://support.apple.com/en-us/102445)

Find your game or CrossOver bottle in the list. If it’s missing, check **All**,
then use **Add** to select a Mac game, a folder of Mac games, or a CrossOver
bottle folder containing `cxbottle.conf`.

Direct launches, the native Steam helper, CrossOver and the shared NotProton plugin
follow the default MFXSwitch provider. Choose **MFXSwitch → Make Default**
to use this copy of FSR4Mac. If the game cannot access a compatible provider,
it keeps using system MetalFX.

## Steam games

1. For the Mac version, click **Setup** next to the game in FSR4Mac, then
   **Copy Launch Option**. If you play the Windows version, follow the **NotProton** or
   **CrossOver** steps below instead.
2. In Steam, right-click the game and open **Properties → General**. Save any
   existing launch options, then paste the command into **Launch Options**.
3. Click **Play** in Steam and select **MetalFX Temporal** in the game.

## Native games (App Store, recomps, etc.)

1. Click **Launch** in FSR4Mac each time you play.
2. Select **MetalFX Temporal** in the game's graphics settings.

If **Hardened Runtime** or **Library Validation** blocks launch, click **Setup**
to see what the game requires.

## NotProton

1. In FSR4Mac, choose **MFXSwitch → Make Default** if you want to use this copy.
   NotProton follows the selected provider when you launch the game.
2. Click **Setup** next to the game. If prompted, install, update or remove the
   plugin, then **restart Steam** for the changes to take effect.
   You can enable the plugin without a default provider. Games use system
   MetalFX until a compatible provider is available at launch.
3. In Steam, open **Properties → Compatibility** for the game.
   On runners with built-in MFXSwitch v2 support, leave **Use the default MFXSwitch provider**
   enabled and disable separate provider plugins. On older [NotProton 1.3 or later](https://github.com/NotProtonNot/NotProton/releases)
   runners, enable **MFXSwitch (FSR4) → Use default provider**. Check this
   switch again after updating because Steam may have saved the old library path.
4. Launch from Steam and select **DLSS Super Resolution** in the game.

## CrossOver

Use CrossOver 24 or later with **D3DMetal**. These steps also apply to Steam games
installed inside the bottle.

1. Close all games and bottles using that copy of CrossOver.
2. In FSR4Mac, click **Install** next to the bottle. When upgrading, click
   **Reinstall** for each old FSR bottle to enable MFXSwitch.
3. Launch the game through CrossOver and select **DLSS Super Resolution**.

On CrossOver 26, installation changes the shared D3DMetal framework. To restore
it, click **Remove…** for each configured bottle. See the
[CrossOver guide](../tools/crossover/INSTALL.md) for command-line setup and removal.
