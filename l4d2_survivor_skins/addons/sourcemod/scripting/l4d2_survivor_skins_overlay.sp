#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>
#include <clientprefs>
#include <sdkhooks>

#define CONFIG "configs/survivor_skins.cfg"

// The player keeps the stock model (invisible) and the skin is a prop bonemerged on it, like
// Lux's Model Changer. Weapons stay attached to the stock model, so they don't float.
// Don't load together with l4d2_survivor_skins.smx: both register the same commands.

#define EF_BONEMERGE          (1 << 0)
#define EF_NODRAW             (1 << 5)
#define EF_BONEMERGE_FASTCULL (1 << 7)
#define EF_PARENT_ANIMATES    (1 << 9)

enum struct Skin
{
	char model[PLATFORM_MAX_PATH];
	char name[64];
}

StringMap g_mModel;
ArrayList g_aOriginal;
ArrayList g_aSkins;

Cookie g_cSkin;
#define PREVIEW_TIME 5.0
float g_fPreviewUntil[MAXPLAYERS + 1];
ConVar g_cvNoDl;
bool g_bNoDl[MAXPLAYERS + 1];
char g_sForced[MAXPLAYERS + 1][PLATFORM_MAX_PATH];
int g_iOverlay[MAXPLAYERS + 1] = {INVALID_ENT_REFERENCE, ...};
int g_iStock[MAXPLAYERS + 1] = {INVALID_ENT_REFERENCE, ...};
int g_iOwner[2049];

// The faint plugin uses the same names on its ragdoll props, so the filter covers both.
#define NAME_SKIN  "survivor_skin_overlay"
#define NAME_STOCK "survivor_skin_stock"
#define KIND_SKIN  1
#define KIND_STOCK 2
int g_iKind[2049];

public Plugin myinfo =
{
	name = "[L4D2] Survivor Skins (overlay)",
	author = "Ferks-FK",
	description = "Alternative survivor outfits drawn over the stock model",
	version = "1.0.0",
	url = ""
};

public APLRes AskPluginLoad2(Handle myself, bool late, char[] error, int err_max)
{
	if (GetEngineVersion() != Engine_Left4Dead2)
	{
		strcopy(error, err_max, "This plugin only runs on Left 4 Dead 2.");
		return APLRes_SilentFailure;
	}
	return APLRes_Success;
}

public void OnPluginStart()
{
	LoadTranslations("common.phrases");
	LoadTranslations("l4d2_survivor_skins.phrases");
	g_mModel = new StringMap();
	g_aOriginal = new ArrayList(ByteCountToCells(PLATFORM_MAX_PATH));
	g_aSkins = new ArrayList();
	g_cSkin = new Cookie("l4d2_survivor_skin_model", "Chosen skin model", CookieAccess_Private);
	g_cvNoDl = CreateConVar("sm_skin_nodownload_action", "1", "Clients that block server downloads: 0 = nothing, 1 = can't use a skin, 2 = kicked on join", _, true, 0.0, true, 2.0);
	AutoExecConfig(true, "l4d2_survivor_skins");

	RegConsoleCmd("sm_skin", Cmd_Skin, "Opens the survivor skin menu");
	RegAdminCmd("sm_skin_reload", Cmd_Reload, ADMFLAG_CONFIG, "Reloads configs/survivor_skins.cfg");
	RegAdminCmd("sm_setskin", Cmd_SetSkin, ADMFLAG_GENERIC, "sm_setskin <target> <number> - forces a skin on a player/bot (0 = remove)");

	HookEvent("player_spawn", Event_Player);
	HookEvent("bot_player_replace", Event_Player);
	HookEvent("player_bot_replace", Event_Player);
	HookEvent("player_death", Event_Remove);
	HookEvent("player_team", Event_Remove);
	CreateTimer(0.1, Timer_Check, _, TIMER_REPEAT);
	HookEvent("defibrillator_used", Event_Player);
	HookEvent("survivor_rescued", Event_Player);
}

public void OnPluginEnd()
{
	for (int i = 1; i <= MaxClients; i++)
		if (IsClientInGame(i))
			RemoveOverlay(i);
}

public void OnMapStart()
{
	LoadConfig();
}

// Late load: apply to everyone already in game.
public void OnConfigsExecuted()
{
	for (int i = 1; i <= MaxClients; i++)
		if (IsClientInGame(i))
		{
			QueryDownloads(i);
			Apply(i);
		}
}

public void OnEntityCreated(int entity, const char[] classname)
{
	if (entity > 0 && entity < sizeof(g_iKind) && StrEqual(classname, "commentary_dummy"))
		SDKHook(entity, SDKHook_SpawnPost, OnDummySpawned);
}

public void OnEntityDestroyed(int entity)
{
	if (entity > 0 && entity < sizeof(g_iKind))
	{
		g_iKind[entity] = 0;
		g_iOwner[entity] = 0;
	}
}

// The name is already set here (DispatchKeyValue runs before DispatchSpawn).
public void OnDummySpawned(int entity)
{
	char name[32];
	GetEntPropString(entity, Prop_Data, "m_iName", name, sizeof(name));
	int kind = StrEqual(name, NAME_SKIN) ? KIND_SKIN : StrEqual(name, NAME_STOCK) ? KIND_STOCK : 0;
	g_iKind[entity] = kind;
	if (kind)
		SDKHook(entity, SDKHook_SetTransmit, OnOverlayTransmit);
}

public void OnClientPutInServer(int client)
{
	g_bNoDl[client] = false;
	QueryDownloads(client);
}

// Without the files the client draws ERROR instead of the skin.
void QueryDownloads(int client)
{
	if (IsFakeClient(client))
		return;
	QueryClientConVar(client, "cl_allowdownload", OnDownloadQuery);
	QueryClientConVar(client, "cl_downloadfilter", OnDownloadQuery);
}

public void OnDownloadQuery(QueryCookie cookie, int client, ConVarQueryResult result, const char[] cvarName, const char[] cvarValue)
{
	if (result != ConVarQuery_Okay || !IsClientInGame(client))
		return;
	// "nosounds" still downloads models; only "none" and "mapsonly" block them.
	bool blocked = StrEqual(cvarName, "cl_allowdownload") ? StringToInt(cvarValue) == 0
		: (StrEqual(cvarValue, "none", false) || StrEqual(cvarValue, "mapsonly", false));
	if (!blocked || g_bNoDl[client])
		return;
	g_bNoDl[client] = true;

	switch (g_cvNoDl.IntValue)
	{
		case 2: KickClient(client, "%T", "Kick No Download", client);
		case 1: Apply(client);
	}
}

bool SkinBlocked(int client)
{
	return g_bNoDl[client] && g_cvNoDl.IntValue >= 1;
}

public Action Cmd_Reload(int client, int args)
{
	LoadConfig();
	ReplyToCommand(client, "[Skins] %t", "Config Reloaded", g_aOriginal.Length);
	return Plugin_Handled;
}

public Action Cmd_SetSkin(int client, int args)
{
	if (args < 2)
	{
		ReplyToCommand(client, "[Skins] %t", "SetSkin Usage");
		return Plugin_Handled;
	}

	char pattern[64], arg[8], targetName[MAX_TARGET_LENGTH];
	GetCmdArg(1, pattern, sizeof(pattern));
	GetCmdArg(2, arg, sizeof(arg));
	int num = StringToInt(arg);

	int targets[MAXPLAYERS];
	bool tnIsMl;
	int count = ProcessTargetString(pattern, client, targets, sizeof(targets), COMMAND_FILTER_ALIVE, targetName, sizeof(targetName), tnIsMl);
	if (count <= 0)
	{
		ReplyToTargetError(client, count);
		return Plugin_Handled;
	}

	Skin s;
	for (int i = 0; i < count; i++)
	{
		int t = targets[i];
		int idx = ModelIndex(t);
		if (idx == -1)
		{
			ReplyToCommand(client, "[Skins] %t", "Target No Skins", t);
			continue;
		}
		if (num <= 0)
		{
			g_sForced[t][0] = '\0';
			Apply(t);
			ReplyToCommand(client, "[Skins] %t", "Admin Skin Removed", t);
			continue;
		}
		ArrayList skins = g_aSkins.Get(idx);
		if (num > skins.Length)
		{
			ReplyToCommand(client, "[Skins] %t", "Only N Skins", t, skins.Length);
			continue;
		}
		skins.GetArray(num - 1, s);
		strcopy(g_sForced[t], sizeof(g_sForced[]), s.model);
		Apply(t);
		ReplyToCommand(client, "[Skins] %t", "Skin Applied", t, s.name);
	}
	return Plugin_Handled;
}

public void OnClientDisconnect(int client)
{
	g_sForced[client][0] = '\0';
	g_bNoDl[client] = false;
	g_fPreviewUntil[client] = 0.0;
	RemoveOverlay(client);
}

void LoadConfig()
{
	for (int i = 0; i < g_aSkins.Length; i++)
	{
		ArrayList old = g_aSkins.Get(i);
		delete old;
	}
	g_aSkins.Clear();
	g_aOriginal.Clear();
	g_mModel.Clear();

	char path[PLATFORM_MAX_PATH];
	BuildPath(Path_SM, path, sizeof(path), CONFIG);
	KeyValues kv = new KeyValues("SurvivorSkins");
	if (!kv.ImportFromFile(path))
	{
		LogError("Could not read %s", path);
		delete kv;
		return;
	}

	char original[PLATFORM_MAX_PATH];
	if (kv.JumpToKey("models") && kv.GotoFirstSubKey())
	{
		do
		{
			kv.GetSectionName(original, sizeof(original));
			StrLower(original);
			int idx = g_aOriginal.Length;

			ArrayList skins = new ArrayList(sizeof(Skin));
			Skin s;
			if (kv.JumpToKey("skins"))
			{
				if (kv.GotoFirstSubKey(false))
				{
				do
				{
					kv.GetSectionName(s.model, sizeof(s.model));
					kv.GetString(NULL_STRING, s.name, sizeof(s.name));
					StrLower(s.model);
					if (!FileExists(s.model, true))
					{
						LogError("Skin model not found on the server: %s", s.model);
						continue;
					}
					// preload=false: with true the client loads the model before FastDL finishes and keeps ERROR until restart.
					PrecacheModel(s.model, false);
					skins.PushArray(s);
					g_mModel.SetValue(s.model, idx);
				}
				while (kv.GotoNextKey(false));
				kv.GoBack();
				}
				kv.GoBack();
			}

			g_aOriginal.PushString(original);
			g_aSkins.Push(skins);
			g_mModel.SetValue(original, idx);
		}
		while (kv.GotoNextKey());
	}
	kv.Rewind();

	// Needs sv_downloadurl (FastDL).
	if (kv.JumpToKey("downloads") && kv.GotoFirstSubKey(false))
	{
		do
		{
			kv.GetString(NULL_STRING, path, sizeof(path));
			if (FileExists(path))
				AddFileToDownloadsTable(path);
			else
				LogError("Download file not found on the server: %s", path);
		}
		while (kv.GotoNextKey(false));
	}
	delete kv;
}

public void Event_Player(Event event, const char[] name, bool dontBroadcast)
{
	int userid;
	if (StrEqual(name, "bot_player_replace") || StrEqual(name, "player_bot_replace"))
	{
		// The bot's skin stayed on the body and showed in the new player's camera, since its owner
		// was the bot. Remove from both and apply again to each.
		int player = GetClientOfUserId(event.GetInt("player"));
		int bot = GetClientOfUserId(event.GetInt("bot"));
		if (player)
			RemoveOverlay(player);
		if (bot)
			RemoveOverlay(bot);
		CreateTimer(0.1, Timer_Apply, event.GetInt("player"), TIMER_FLAG_NO_MAPCHANGE);
		CreateTimer(0.1, Timer_Apply, event.GetInt("bot"), TIMER_FLAG_NO_MAPCHANGE);
		return;
	}
	else if (StrEqual(name, "defibrillator_used"))
		userid = event.GetInt("subject");
	else if (StrEqual(name, "survivor_rescued"))
		userid = event.GetInt("victim");
	else
		userid = event.GetInt("userid");
	// The game sets the model right after spawn; waiting avoids being overwritten.
	CreateTimer(0.1, Timer_Apply, userid, TIMER_FLAG_NO_MAPCHANGE);
}

public Action Timer_Apply(Handle timer, int userid)
{
	int client = GetClientOfUserId(userid);
	if (client)
		Apply(client);
	return Plugin_Stop;
}

public void OnClientCookiesCached(int client)
{
	if (IsClientInGame(client))
		Apply(client); // cookies usually arrive after the first spawn
}

void GetSkin(int client, char[] buffer, int maxlen)
{
	buffer[0] = '\0';
	if (SkinBlocked(client))
		return;
	if (g_sForced[client][0])
	{
		strcopy(buffer, maxlen, g_sForced[client]);
		return;
	}
	if (!IsFakeClient(client) && AreClientCookiesCached(client))
		g_cSkin.Get(client, buffer, maxlen);
}

int ModelIndex(int client)
{
	if (GetClientTeam(client) != 2)
		return -1;
	char model[PLATFORM_MAX_PATH];
	GetClientModel(client, model, sizeof(model));
	StrLower(model);
	int idx;
	return g_mModel.GetValue(model, idx) ? idx : -1;
}

bool HasSkin(int idx, const char[] model)
{
	ArrayList skins = g_aSkins.Get(idx);
	Skin s;
	for (int i = 0; i < skins.Length; i++)
	{
		skins.GetArray(i, s);
		if (StrEqual(s.model, model))
			return true;
	}
	return false;
}

public void Event_Remove(Event event, const char[] name, bool dontBroadcast)
{
	int client = GetClientOfUserId(event.GetInt("userid"));
	if (!client)
		return;
	int ent = EntRefToEntIndex(g_iOverlay[client]);
	if (ent != -1 && StrEqual(name, "player_death") && GetClientTeam(client) == 2)
	{
		// The death model is an animated prop with no attached weapons, so its model can be swapped directly.
		DataPack pack = new DataPack();
		pack.WriteCell(GetClientUserId(client));
		char model[PLATFORM_MAX_PATH];
		GetEntPropString(ent, Prop_Data, "m_ModelName", model, sizeof(model));
		pack.WriteString(model);
		CreateTimer(0.1, Timer_DeathModel, pack, TIMER_FLAG_NO_MAPCHANGE | TIMER_DATA_HNDL_CLOSE);
	}
	RemoveOverlay(client);
}

public Action Timer_DeathModel(Handle timer, DataPack pack)
{
	pack.Reset();
	int client = GetClientOfUserId(pack.ReadCell());
	char model[PLATFORM_MAX_PATH];
	pack.ReadString(model, sizeof(model));
	if (!client)
		return Plugin_Stop;

	// The death model doesn't store its owner; take the closest one to where the player died.
	float pos[3], bodyPos[3];
	GetClientAbsOrigin(client, pos);
	int best = -1, ent = -1;
	float bestDist = 100.0 * 100.0;
	char own[PLATFORM_MAX_PATH], body[PLATFORM_MAX_PATH];
	GetClientModel(client, own, sizeof(own));
	while ((ent = FindEntityByClassname(ent, "survivor_death_model")) != -1)
	{
		// Only this character's body still on the stock model (not another survivor who died nearby).
		GetEntPropString(ent, Prop_Data, "m_ModelName", body, sizeof(body));
		if (!StrEqual(body, own, false))
			continue;
		GetEntPropVector(ent, Prop_Send, "m_vecOrigin", bodyPos);
		float d = GetVectorDistance(pos, bodyPos, true);
		if (d < bestDist)
		{
			bestDist = d;
			best = ent;
		}
	}
	if (best != -1)
	{
		// SetEntityModel resets the animation (A-pose); restore the death pose. Skins share the stock
		// animations, so the sequence index is the same.
		int seq = GetEntProp(best, Prop_Send, "m_nSequence");
		float cycle = GetEntPropFloat(best, Prop_Send, "m_flCycle");
		float rate = GetEntPropFloat(best, Prop_Send, "m_flPlaybackRate");
		SetEntityModel(best, model);
		SetEntProp(best, Prop_Send, "m_nSequence", seq);
		SetEntPropFloat(best, Prop_Send, "m_flCycle", cycle);
		SetEntPropFloat(best, Prop_Send, "m_flPlaybackRate", rate);
	}
	return Plugin_Stop;
}

void Apply(int client)
{
	if (!IsClientInGame(client) || !IsPlayerAlive(client))
	{
		RemoveOverlay(client);
		return;
	}
	int idx = ModelIndex(client);
	if (idx == -1)
	{
		RemoveOverlay(client);
		return;
	}

	// A skin model left by the old model-swap version: back to stock.
	char model[PLATFORM_MAX_PATH], original[PLATFORM_MAX_PATH], target[PLATFORM_MAX_PATH];
	g_aOriginal.GetString(idx, original, sizeof(original));
	GetClientModel(client, model, sizeof(model));
	StrLower(model);
	if (!StrEqual(model, original))
		SetEntityModel(client, original);

	GetSkin(client, target, sizeof(target));
	if (!target[0] || !HasSkin(idx, target))
	{
		RemoveOverlay(client);
		return;
	}

	int ent = EntRefToEntIndex(g_iOverlay[client]);
	if (ent != -1)
	{
		GetEntPropString(ent, Prop_Data, "m_ModelName", model, sizeof(model));
		StrLower(model);
		if (StrEqual(model, target))
			return;
		RemoveOverlay(client);
	}

	ent = CreateOverlay(client, target, NAME_SKIN);
	if (ent == -1)
		return;
	g_iOverlay[client] = EntIndexToEntRef(ent);
	ent = CreateOverlay(client, original, NAME_STOCK);
	if (ent != -1)
		g_iStock[client] = EntIndexToEntRef(ent);
	HidePlayer(client);
}

// Same attach as Lux's Model Changer (LMCCore.sp): commentary_dummy with SetParent,
// bonemerge and zero local origin. prop_dynamic stayed in the reference pose.
int CreateOverlay(int client, const char[] model, const char[] name)
{
	int ent = CreateEntityByName("commentary_dummy");
	if (ent == -1)
		return -1;
	DispatchKeyValue(ent, "model", model);
	DispatchKeyValue(ent, "targetname", name);
	DispatchSpawn(ent);
	SetVariantString("!activator");
	AcceptEntityInput(ent, "SetParent", client);
	SetEntityMoveType(ent, MOVETYPE_NONE);
	SetEntProp(ent, Prop_Send, "m_fEffects", EF_BONEMERGE | EF_BONEMERGE_FASTCULL | EF_PARENT_ANIMATES);
	SetEntProp(ent, Prop_Send, "m_usSolidFlags", GetEntProp(ent, Prop_Send, "m_usSolidFlags") | 0x0004); // FSOLID_NOT_SOLID
	TeleportEntity(ent, view_as<float>({0.0, 0.0, 0.0}), view_as<float>({0.0, 0.0, 0.0}), NULL_VECTOR);
	g_iOwner[ent] = client;
	return ent;
}

// fnemotes parents the player to an animated prop_dynamic. The player's EF_BONEMERGE bit can't
// be used: survivors always have it set.
bool Emoting(int client)
{
	int parent = GetEntPropEnt(client, Prop_Send, "moveparent");
	if (parent <= MaxClients || !IsValidEntity(parent))
		return false;
	char cls[32];
	GetEntityClassname(parent, cls, sizeof(cls));
	return StrEqual(cls, "prop_dynamic");
}

// Alpha 0 instead of RENDER_NONE keeps the native outline (health color, seen by infected).
// Red 254 marks that we hid the player; the faint plugin uses 255.
#define MARK_R 254

void HidePlayer(int client)
{
	SetEntityRenderMode(client, RENDER_TRANSALPHA);
	SetEntityRenderColor(client, MARK_R, 255, 255, 0);
}

bool HiddenByUs(int client)
{
	int r, g, b, a;
	GetEntityRenderColor(client, r, g, b, a);
	return r == MARK_R && a == 0 && GetEntityRenderMode(client) == RENDER_TRANSALPHA;
}

void ShowPlayer(int client)
{
	SetEntityRenderMode(client, RENDER_NORMAL);
	SetEntityRenderColor(client, 255, 255, 255, 255);
}

void RemoveOverlay(int client)
{
	int ent = EntRefToEntIndex(g_iOverlay[client]);
	if (ent != -1)
		RemoveEntity(ent);
	ent = EntRefToEntIndex(g_iStock[client]);
	if (ent != -1)
		RemoveEntity(ent);
	g_iOverlay[client] = INVALID_ENT_REFERENCE;
	g_iStock[client] = INVALID_ENT_REFERENCE;
	if (client > 0 && IsClientInGame(client) && HiddenByUs(client))
		ShowPlayer(client);
}

// Other plugins also hide the player (faint uses alpha 0) and show it again. Without our mark:
// alpha 0 = hidden by someone else, hide the props too; visible = restored, hide the stock model again.
// Faces can't be copied: survivor flexes are computed client-side and m_flexWeight copies do nothing.

public Action Timer_Check(Handle timer)
{
	for (int i = 1; i <= MaxClients; i++)
	{
		if (g_iOverlay[i] == INVALID_ENT_REFERENCE || !IsClientInGame(i))
			continue;
		int ent = EntRefToEntIndex(g_iOverlay[i]);
		if (ent == -1) // removed by round end or another plugin: recreate if still needed
		{
			RemoveOverlay(i);
			Apply(i);
			continue;
		}
		// During an emote the game draws the parented player even with alpha 0 or RENDER_NONE and the
		// two outfits flicker, so hide the props and show the stock model until it ends.
		bool hide;
		if (Emoting(i))
		{
			hide = true;
			if (HiddenByUs(i))
				ShowPlayer(i);
		}
		else if (!HiddenByUs(i))
		{
			int r, g, b, a;
			GetEntityRenderColor(i, r, g, b, a);
			hide = a == 0;
			if (!hide)
				HidePlayer(i);
		}
		SetNoDraw(ent, hide);
		SetNoDraw(EntRefToEntIndex(g_iStock[i]), hide);
	}
	return Plugin_Continue;
}

void SetNoDraw(int ent, bool hide)
{
	if (ent == -1)
		return;
	int effects = GetEntProp(ent, Prop_Send, "m_fEffects");
	if (hide != ((effects & EF_NODRAW) != 0))
		SetEntProp(ent, Prop_Send, "m_fEffects", hide ? effects | EF_NODRAW : effects & ~EF_NODRAW);
}

public Action OnOverlayTransmit(int entity, int viewer)
{
	// Clients that block downloads get the stock copy instead of the skin.
	if (g_bNoDl[viewer] != (g_iKind[entity] == KIND_STOCK))
		return Plugin_Handled;
	int owner = g_iOwner[entity];
	if (!owner) // faint ragdoll
		return Plugin_Continue;
	// Always sending it to the owner doesn't work: it renders in front of the first person camera.
	// The server can't follow the camera transition, so the body disappears briefly when it returns.
	if (viewer == owner)
		return ThirdPerson(owner) ? Plugin_Continue : Plugin_Handled;
	if (!IsPlayerAlive(viewer) && GetEntProp(viewer, Prop_Send, "m_iObserverMode") == 4
		&& GetEntPropEnt(viewer, Prop_Send, "m_hObserverTarget") == owner)
		return Plugin_Handled;
	return Plugin_Continue;
}

// shortcut: thirdpersonshoulder isn't detected (the owner sees an invisible body); query the client cvar if needed
bool ThirdPerson(int client)
{
	if (GetEntPropFloat(client, Prop_Send, "m_TimeForceExternalView") > GetGameTime())
		return true;
	// No m_iObserverMode check: fnemotes only uses m_TimeForceExternalView, and a player who just took
	// over a bot still has an observer mode for a moment.
	if (GetEntProp(client, Prop_Send, "m_isHangingFromLedge"))
		return true;
	static const char attackers[][] = {"m_pummelAttacker", "m_carryAttacker", "m_pounceAttacker", "m_tongueOwner", "m_jockeyAttacker"};
	for (int i = 0; i < sizeof(attackers); i++)
		if (GetEntPropEnt(client, Prop_Send, attackers[i]) > 0)
			return true;
	return false;
}

public Action Cmd_Skin(int client, int args)
{
	if (client)
		ShowSkinMenu(client);
	return Plugin_Handled;
}

// first: first item of the page to show, so the menu reopens on the same page.
void ShowSkinMenu(int client, int first = 0)
{
	int idx = ModelIndex(client);
	if (idx == -1)
	{
		PrintToChat(client, "[Skins] %t", "No Skins");
		return;
	}
	if (SkinBlocked(client))
	{
		PrintToChat(client, "[Skins] %t", "No Download");
		return;
	}
	if (!AreClientCookiesCached(client))
	{
		PrintToChat(client, "[Skins] %t", "Cookies Loading");
		return;
	}

	Menu menu = new Menu(Menu_Skin);
	char def[64];
	FormatEx(def, sizeof(def), "%T", "Default", client);
	menu.SetTitle("%T", "Menu Title", client);
	menu.AddItem("", def);

	ArrayList skins = g_aSkins.Get(idx);
	Skin s;
	for (int i = 0; i < skins.Length; i++)
	{
		skins.GetArray(i, s);
		menu.AddItem(s.model, s.name);
	}
	menu.DisplayAt(client, first, MENU_TIME_FOREVER);
}

// Never shortens a third person view set by another plugin (emote, faint).
void Preview(int client)
{
	if (!IsPlayerAlive(client))
		return;
	float until = GetGameTime() + PREVIEW_TIME;
	if (GetEntPropFloat(client, Prop_Send, "m_TimeForceExternalView") < until)
	{
		SetEntPropFloat(client, Prop_Send, "m_TimeForceExternalView", until);
		g_fPreviewUntil[client] = until;
	}
}

// Shooting, mouse 2 or jumping cancels the preview, so binding the skin menu to a key
// can't be used to play in third person.
public void OnPlayerRunCmdPost(int client, int buttons, int impulse, const float vel[3], const float angles[3], int weapon, int subtype, int cmdnum, int tickcount, int seed, const int mouse[2])
{
	if (g_fPreviewUntil[client] == 0.0 || !(buttons & (IN_ATTACK | IN_ATTACK2 | IN_JUMP)))
		return;
	// Only undo our own preview.
	if (GetEntPropFloat(client, Prop_Send, "m_TimeForceExternalView") == g_fPreviewUntil[client])
		SetEntPropFloat(client, Prop_Send, "m_TimeForceExternalView", 0.0);
	g_fPreviewUntil[client] = 0.0;
}

public int Menu_Skin(Menu menu, MenuAction action, int client, int item)
{
	if (action == MenuAction_Select)
	{
		char info[PLATFORM_MAX_PATH], name[64];
		menu.GetItem(item, info, sizeof(info), _, name, sizeof(name));
		g_cSkin.Set(client, info);
		g_sForced[client][0] = '\0'; // the player's own choice beats the admin's
		Apply(client);
		Preview(client);
		PrintToChat(client, "[Skins] %t", "Skin Chosen", name);
		ShowSkinMenu(client, menu.Selection);
	}
	else if (action == MenuAction_End)
	{
		delete menu;
	}
	return 0;
}

void StrLower(char[] s)
{
	for (int i = 0; s[i]; i++)
		s[i] = CharToLower(s[i]);
}
