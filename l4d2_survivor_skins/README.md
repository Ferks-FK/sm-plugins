Alternative outfits (skins) for the survivors, chosen by each player with `!skin`.

The skin is drawn over the stock model (same technique as [Lux's Model Changer](https://github.com/LuxLuma/Luxs-Model-Changer)), so held weapons never float. Skins are set in `configs/survivor_skins.cfg` and need FastDL.

Convars
------
- `sm_skin_nodownload_action` - Clients that block server downloads: 0 = nothing, 1 = can't use a skin, 2 = kicked on join. Default: `"1"`

Commands
------
- `sm_skin` - Opens the skin menu.
- `sm_setskin <target> <number>` - Admin: forces a skin on a player or bot (0 = remove).
- `sm_skin_reload` - Admin: reloads `survivor_skins.cfg`.

Changelog
------

### V3.0 (15-Dec-2026)

- Initial release.
