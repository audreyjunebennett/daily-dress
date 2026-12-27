# Daily Dress client and Styler setup

Use the `codex/daily-dress-studio` branch for this handoff. The skin files arrive separately from Ruby.

1. Extract the starter folder next to `tools` in the checkout. The path should be `starter-wardrobe/skins`. On a fresh launch, the Styler picks up that folder automatically. An existing Styler installation keeps its saved folder choice.
2. On Windows, open `tools/Open Daily Dress Skin Styler.bat` to launch the Styler. Run `npm --prefix tools/viewport ci` and `npm --prefix tools/viewport run build` first if you want the interactive 3D preview.
3. Use a Minecraft 26.4 Fabric client with Java 25, Fabric API, and the Daily Dress JAR from the same branch as the server. Place the mod in that profile's `mods` folder.
4. With Minecraft closed, copy the included `starter-wardrobe/sync-outbox` to the client profile's `config/daily-dress/sync-outbox`. If an outbox already exists, back it up before replacing it. Keep `daily-dress-wardrobe.json` beside the PNGs and preserve any subfolders.
5. Join the compatible server, run `/dailydress on`, and try `/dailydress wear ` with Tab completion. The client sends the starter outfits to the joining player's personal roster. The Pajamas tag is included in the manifest.

The browsing folder contains the source PNGs and a small metadata file that preselects the included shading bases. The outbox contains the finished approved looks with Ruby's edits baked in. For the first game test, leave the Styler's **Minecraft profile…** link unset so a fresh local approval list does not replace the copied outbox.
