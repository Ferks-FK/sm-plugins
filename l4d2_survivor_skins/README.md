Alternative outfits (skins) for the survivors, chosen by each player with `!skin`.

The skin is drawn over the stock model (same technique as [Lux's Model Changer](https://github.com/LuxLuma/Luxs-Model-Changer)), so held weapons never float. Skins are set in `configs/survivor_skins.cfg` and need FastDL.

Installation
------
1. Copy `addons/sourcemod/` into the server's `left4dead2/` directory.
2. Copy this plugin's `models/` and `materials/` folders into `left4dead2/`, preserving their directory structure.
3. If the server uses FastDL, copy the same model and material files to the FastDL mirror at matching paths.
4. The included config lists seven skins: Coach (Petista), Rochelle (Doña Pepa), Ellis (Brasil and Bolsonaro), and Nick (Messi, Maradona and Dr. Livesey).

Convars
------
- `sm_skin_nodownload_action` - Clients that block server downloads: 0 = nothing, 1 = can't use a skin, 2 = kicked on join. Default: `"1"`
- `sm_skin_face_auto_look` - Enables automatic eye tracking on skin overlays. Default: `1`

Commands
------
- `sm_skin` - Opens the skin menu.
- `sm_setskin <target> <number>` - Admin: forces a skin on a player or bot (0 = remove).
- `sm_skin_reload` - Admin: reloads `survivor_skins.cfg`.

Changelog
------

### V1.2.0 (25-Dec-2026)

- Added the native `SurvivorSkins_SetBody(client, body)`, which other plugins can use to show the player's skin on another entity.
- The skin now stays visible during [emotes](https://github.com/Ferks-FK/Fortnite-Emotes-Extended).
- Showing the skin on the faint ragdoll now requires `l4d2_survivor_faint` 1.4.2 or newer.
- Added three skins for Nick: Messi, Maradona and Dr. Livesey.

### V1.1.0 (18-Dec-2026)

- Added automatic eye tracking for skin overlays, controlled by `sm_skin_face_auto_look`.
- Added voice routing so skin overlays animate their mouths while survivors speak.
- Included the model and material files for the four skins listed in the config.
- Fixed voice playback for the player controlling a survivor with a skin.

### V1.0 (15-Dec-2026)

- Initial release.
