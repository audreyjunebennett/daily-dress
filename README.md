# Daily Dress

Daily Dress targets Fabric 26.4 and uses [Skin Restorer](https://modrinth.com/mod/skinrestorer) to apply outfits on the server.
After an enabled player sleeps through the night, it chooses another outfit from that player's private
wardrobe, avoids the previous outfit, and applies it as a server-visible skin.

Assign approved looks to **Pajamas** to make them eligible after a missed night.
Daily Dress keeps the chosen pajamas through later missed nights and reconnects.
After a successful sleep, the regular batch resumes. Pajamas stay outside the
regular batch, including Favorites. An empty pajama pool leaves the current
outfit in place.

## Setup handoffs

- [Client and Styler setup](docs/STARTER-WARDROBE.md) for the separately shared starter folder.
- [Mac server setup](docs/MAC-SERVER-SETUP.md) for an existing Fabric server.

## In-game commands

- `/dailydress help` — explain the commands in chat
- `/dailydress rotation [category]` — see or change the pool used after sleep. Press Tab for available categories, use `+` to combine them, or choose `all` to reset. `batch` is an alias.
- `/dailydress on` and `/dailydress off` — opt in or out
- `/dailydress next` — move forward after using `previous`, or choose a new outfit
- `/dailydress previous` — return to the previous available outfit
- `/dailydress wear <skin name>` — press Tab for approved, synced outfits and wear one directly; the sleep rotation stays the same.
- `/dailydress status` — show whether Daily Dress is enabled, the current rotation, and outfit counts
- `/dailydress flag [optional note]` — quarantine the current PNG version and change outfits
- `/dailydress flags` — count quarantined versions
- `/dailydress reload` — reload `config/daily-dress/config.json`

Personal server wardrobes live in `config/daily-dress/wardrobe/players/<player UUID>`. The joining
player's authenticated UUID chooses the destination, so one client cannot replace another player's
wardrobe. Generated MineSkin texture properties and each player's outfit history are persisted in
`config/daily-dress/state.json`.

The Styler writes a complete personal set to the client's `config/daily-dress/sync-outbox`. While
connected to a compatible server, the client sends changed PNGs and their favorite/category/model
metadata through Fabric's authenticated play connection. The server validates paths, sizes, counts,
hashes, metadata JSON, and every 64×64 PNG, then backs up and atomically replaces that player's set.

Each approved look carries the arm model reviewed in the Styler.
With Daily Dress updated on both client and server, `/dailydress on` asks the
client to send its roster immediately. Outfit changes refresh the player's skin
without the local respawn transition used for older clients.

## In-game UV wraps

With [Female Gender Mod 5.1.1](https://modrinth.com/mod/female-gender/version/5.1.1%2Bmc26.4-fabric),
press **H** to open its wardrobe and choose **Daily Dress UV Editor**. The
**/daily-dress-uv** command also opens the editor. Daily Dress imports your saved wrap as Default the first
time you open the editor. Choose the skin layer, side, and face above the texture. Scroll to
zoom, right-drag to pan, and drag the rectangle or its corners to edit the UVs. The live
preview shows the draft while you edit.

**Save for This Skin** sets an override for the texture and arm model you're wearing.
**Save as Default** changes the wrap inherited by skins without an override. **Use Default**
removes the current skin's override. Profiles are saved locally for your player account in
`config/daily-dress/uv-profiles` and applied to your character on this client.

## Bright Styling Studio prototype

Run `tools/Open Daily Dress Skin Styler.bat` for the new PySide6/QML shell.
It uses real skins and the existing Python renderer: large rotatable/zoomable
preview, collapsible Inspector, full-width downward-U carousel with native
drag/inertia/snap, a scrollbar and browsing history, filters, favorites,
categories, and undo/redo. Metadata autosaves to `dev-workspace/styler`.

The Styler opens in **Style**, which combines per-look colors, recolor areas, eye
designs, and skin shading. Saved Palettes and Favorite Eyes copy their settings
into the current look. Existing shared references migrate to independent
colors and eye designs. **Paint Skin** edits the texture and can save over
a skin or create a separate PNG.

Use **Approve for game** beside the Styled preview to save its finished pixels
and arm model. The last approved version remains in rotation while you edit.
Choose **Update game look** to replace it or **Remove approval** to take it
out of the rotation. **Game approved** shows looks with a saved game version.
Right-click a skin card to check or uncheck its categories. Drag across the
checklist to change several categories in one pass. Favorites and categories
can narrow the in-game rotation.

Use **Minecraft profile…** once to link this wardrobe to a client profile.
The Styler keeps the profile’s outbox current as you approve, update, categorize,
or revoke looks. A connected client sends the latest roster automatically.
When the approved roster becomes empty, rotation pauses and the worn outfit
stays in place.

### Existing full-feature Tkinter workbench

The older workbench remains available with `python tools/skin_styler_gui.py`.
It can generate/sync wardrobes, so keep its output away from the live profile
while experimenting. Its established behavior is:

1. Choose the source wardrobe. The app confirms how many PNG skins it found.
2. Use the full searchable, filterable wardrobe library directly below the live preview. There are no
   quick picks or separate gallery windows. Favorite/Maybe/Remove/Unsorted and outfit categories save
   as lightweight metadata; originals are not moved, copied, renamed, or edited.
3. Choose **one reference skin**. That one click sets the preview skin, starting hair color, and reference
   eyes together. Hair color and the Eyes editor remain available only when you want to refine the result.
4. Switch the embedded workbench between **Wardrobe**, **Reference**, **Eyes**, and **Re-designate**.
   Hair/material detection is automatic; there is no normal detection slider to manage.
5. If automatic detection gets a material wrong, Re-designate enters a large focused texture view. Paint
   only the incorrect Hair/Skin/Outfit/Accessory/Eyes/Ignore pixels; corrections save automatically.
6. Hooded or helmeted skins can be marked as having no visible hair with one click. An exact source-pixel
   hair-color sampler remains available from Reference for unusual palettes.
7. Optionally recolor outfit and hair-accessory palettes. Hue rotation preserves each material's
   relative color and shading relationships instead of flattening multicolor designs.
8. Inspect every skin through the embedded library and live 3D view, generate one flat output folder,
   and prepare sync once the whole round looks right.

Dark and black hair is colorized explicitly rather than being skipped as a neutral palette. Textured
hair uses adaptive tolerance, long hair is traced across safe torso/shoulder seams, and skin/outfit
classification remains constrained to Minecraft UV regions. All manual corrections are sparse metadata;
the original PNG collection remains untouched.

## Development

Python tests:

```powershell
python -m unittest discover -s tools -p 'test_*.py'
```

Fabric build (Java 25):

```powershell
./gradlew.bat build
```

Use Fabric API on both ends and Skin Restorer 2.11.1 for 26.4 on the logical
server. Configure MineSkin credentials in Skin Restorer when needed for uncached
skins.

## Isolated 26.4 playtesting

Run `tools/Run Daily Dress Test Server.bat`, then `tools/Run Daily Dress Test Client.bat`.
Join `localhost:25566` from the test client. The game state is under
`dev-workspace/26.4/server` and `dev-workspace/26.4/client`. The server can start
with a fresh world, and test clients use offline identities.

For automated client checks, run the client on an Offstage desktop. In its local
`options.txt`, set `soundCategory_master:0.0`, `narrator:0`,
`narratorHotkey:false` and `onboardAccessibility:false` before launching.

The older `dev-workspace/server` (26.2) is independent of the new version. Once
stopped, it can be deleted in Explorer. Keep the code project and `dev-workspace/26.3`.
