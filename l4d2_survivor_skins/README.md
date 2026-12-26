Alternative outfits (skins) for the survivors and the Hunter, chosen by each player with `!skin`.

The skin is drawn over the stock model (same technique as [Lux's Model Changer](https://github.com/LuxLuma/Luxs-Model-Changer)), so held weapons never float. Skins are set in `configs/survivor_skins.cfg` and need FastDL.

Installation
------
1. Copy `addons/sourcemod/` into the server's `left4dead2/` directory.
2. Copy this plugin's `models/` and `materials/` folders into `left4dead2/`, preserving their directory structure.
3. If the server uses FastDL, copy the same model and material files to the FastDL mirror at matching paths.
4. The included config lists eight skins: Coach (Petista), Rochelle (Doña Pepa), Ellis (Brasil and Bolsonaro), Nick (Messi, Maradona and Dr. Livesey), and Hunter (L4D1, a model that comes with the game).
5. Infected skins need [left4dhooks](https://forums.alliedmods.net/showthread.php?t=321696), so ghosts never show a skin.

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

### V1.3.0 (26-Dec-2026)

- Added skins for the Hunter, starting with his Left 4 Dead 1 look. The skin stays on during emotes and on the dead body.
- Ghosts never show a skin. Hunters see their own skin only in third person: in the menu preview (while standing still), pouncing on someone, staggering or doing an emote.
- While a client that blocks downloads is on the server, dead bodies keep the stock look. Before, that client could see ERROR on dead survivors.
- Each character now keeps its own saved skin. Choosing one for Ellis no longer erases the one chosen for Nick.
- Skins that were already saved are kept.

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
