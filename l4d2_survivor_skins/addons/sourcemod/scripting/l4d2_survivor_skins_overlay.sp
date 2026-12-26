#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>
#include <clientprefs>
#include <sdkhooks>

#define CONFIG "configs/survivor_skins.cfg"

// The skin is a bonemerged overlay; the hidden stock model keeps weapon attachments.
// Do not load alongside l4d2_survivor_skins.smx; both plugins register the same commands.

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
ArrayList g_aCookies; // one saved choice per character

Cookie g_cOldSkin; // 1.2.0 and older kept a single choice for all survivors
#define PREVIEW_TIME 5.0
float g_fPreviewUntil[MAXPLAYERS + 1];
ConVar g_cvNoDl;
ConVar g_cvFaceAutoLook;
Handle g_hViewTargetTimer = null;
bool g_bNoDl[MAXPLAYERS + 1];
bool g_bReplayingOwnerVoice;
char g_sForced[MAXPLAYERS + 1][PLATFORM_MAX_PATH];
int g_iOverlay[MAXPLAYERS + 1] = {INVALID_ENT_REFERENCE, ...};
int g_iStock[MAXPLAYERS + 1] = {INVALID_ENT_REFERENCE, ...};
int g_iOwner[2049];
bool g_bStockCopy[2049];

// Entity wearing the skin in place of the player (faint ragdoll, emote prop).
int g_iBody[MAXPLAYERS + 1] = {INVALID_ENT_REFERENCE, ...};
bool g_bEmoteBody[MAXPLAYERS + 1];

public Plugin myinfo =
{
	name = "[L4D2] Survivor Skins (overlay)",
	author = "Ferks-FK",
	description = "Alternative survivor and infected outfits drawn over the stock model",
	version = "1.3.0",
	url = ""
};

public APLRes AskPluginLoad2(Handle myself, bool late, char[] error, int err_max)
{
	if (GetEngineVersion() != Engine_Left4Dead2)
	{
		strcopy(error, err_max, "This plugin only runs on Left 4 Dead 2.");
		return APLRes_SilentFailure;
	}
	CreateNative("SurvivorSkins_SetBody", Native_SetBody);
	return APLRes_Success;
}

public void OnPluginStart()
{
	LoadTranslations("common.phrases");
	LoadTranslations("l4d2_survivor_skins.phrases");
	g_mModel = new StringMap();
	g_aOriginal = new ArrayList(ByteCountToCells(PLATFORM_MAX_PATH));
	g_aSkins = new ArrayList();
	g_aCookies = new ArrayList();
	g_cOldSkin = new Cookie("l4d2_survivor_skin_model", "Chosen skin model", CookieAccess_Private);
	g_cvNoDl = CreateConVar("sm_skin_nodownload_action", "1", "Clients that block server downloads: 0 = nothing, 1 = can't use a skin, 2 = kicked on join", _, true, 0.0, true, 2.0);
	g_cvFaceAutoLook = CreateConVar("sm_skin_face_auto_look", "1", "Enable continuous eye tracking for survivor skin overlays", _, true, 0.0, true, 1.0);
	g_cvFaceAutoLook.AddChangeHook(OnFaceAutoLookChanged);

	AutoExecConfig(true, "l4d2_survivor_skins");

	AddNormalSoundHook(Hook_NormalSound);
	RegConsoleCmd("sm_skin", Cmd_Skin, "Opens the skin menu");
	RegAdminCmd("sm_skin_reload", Cmd_Reload, ADMFLAG_CONFIG, "Reloads configs/survivor_skins.cfg");
	RegAdminCmd("sm_setskin", Cmd_SetSkin, ADMFLAG_GENERIC, "sm_setskin <target> <number> - forces a skin on a player/bot (0 = remove)");

	HookEvent("player_spawn", Event_Player);
	HookEvent("bot_player_replace", Event_Player);
	HookEvent("player_bot_replace", Event_Player);
	HookEvent("player_death", Event_Remove);
	HookEvent("player_team", Event_Remove);
	HookEvent("defibrillator_used", Event_Player);
	HookEvent("survivor_rescued", Event_Player);
	
	CreateTimer(0.1, Timer_Check, _, TIMER_REPEAT);
}

public void OnPluginEnd()
{
	SetEyeTrackingTimer(false);
	for (int i = 1; i <= MaxClients; i++)
		if (IsClientInGame(i))
		{
			EndPreview(i); // the infected camera does not end by itself
			RemoveOverlay(i);
		}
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
			MoveOldChoice(i);
			Apply(i);
		}
	SetEyeTrackingTimer(g_cvFaceAutoLook.BoolValue);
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

// Post: other plugins may still return the skin to the player in OnClientDisconnect.
public void OnClientDisconnect_Post(int client)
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
		Cookie cookie = g_aCookies.Get(i);
		delete cookie; // only the handle; saved values stay
	}
	g_aSkins.Clear();
	g_aCookies.Clear();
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
					// Precache without loading so FastDL can finish before clients request the model.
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
			g_aCookies.Push(CharacterCookie(original));
			g_mModel.SetValue(original, idx);
		}
		while (kv.GotoNextKey());
	}
	kv.Rewind();

	// Custom downloads require FastDL (sv_downloadurl).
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

// "models/survivors/survivor_gambler.mdl" -> "skin_survivor_gambler"
Cookie CharacterCookie(const char[] original)
{
	char name[31]; // clientprefs limit
	FormatEx(name, sizeof(name), "skin_%s", original[FindCharInString(original, '/', true) + 1]);
	ReplaceString(name, sizeof(name), ".mdl", "");
	return new Cookie(name, "Chosen skin for this character", CookieAccess_Private);
}

void SaveSkin(int client, int idx, const char[] model)
{
	Cookie cookie = g_aCookies.Get(idx);
	cookie.Set(client, model);
}

void MoveOldChoice(int client)
{
	if (IsFakeClient(client) || !AreClientCookiesCached(client))
		return;
	char model[PLATFORM_MAX_PATH];
	g_cOldSkin.Get(client, model, sizeof(model));
	int idx;
	if (!model[0] || !g_mModel.GetValue(model, idx))
		return;
	SaveSkin(client, idx, model);
	g_cOldSkin.Set(client, "");
}

public void Event_Player(Event event, const char[] name, bool dontBroadcast)
{
	int userid;
	if (StrEqual(name, "bot_player_replace") || StrEqual(name, "player_bot_replace"))
	{
		// Reapply overlays after bot/player swaps so each overlay has the correct owner.
		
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
	MoveOldChoice(client);
	if (IsClientInGame(client))
		Apply(client); // cookies usually arrive after the first spawn
}

void GetSkin(int client, int idx, char[] buffer, int maxlen)
{
	buffer[0] = '\0';
	if (SkinBlocked(client) || GetEntProp(client, Prop_Send, "m_isGhost")) // survivors must not see ghosts
		return;
	if (HasSkin(idx, g_sForced[client]))
	{
		strcopy(buffer, maxlen, g_sForced[client]);
		return;
	}
	if (!IsFakeClient(client) && AreClientCookiesCached(client))
	{
		Cookie cookie = g_aCookies.Get(idx);
		cookie.Get(client, buffer, maxlen);
	}
}

int ModelIndex(int client)
{
	int team = GetClientTeam(client);
	if (team != 2 && team != 3)
		return -1;
	char model[PLATFORM_MAX_PATH];
	GetClientModel(client, model, sizeof(model));
	StrLower(model);
	if (team == 3 && StrContains(model, "/infected/") == -1) // still has the survivor model from before the team change
		return -1;
	ReplaceString(model, sizeof(model), "_l4d1.mdl", ".mdl"); // infected of the L4D1 campaigns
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
	EndPreview(client);
	int ent = EntRefToEntIndex(g_iOverlay[client]);
	bool skinBody = ent != -1 && StrEqual(name, "player_death") && !AnyoneBlocksDownloads();
	if (skinBody && GetClientTeam(client) == 3)
		SkinInfectedBody(client, GetEntProp(ent, Prop_Send, "m_nModelIndex"));
	else if (skinBody && GetClientTeam(client) == 2)
	{
		// Death models have no attached weapons, so their model can be replaced directly.
		DataPack pack = new DataPack();
		pack.WriteCell(GetClientUserId(client));
		char model[PLATFORM_MAX_PATH];
		GetEntPropString(ent, Prop_Data, "m_ModelName", model, sizeof(model));
		pack.WriteString(model);
		CreateTimer(0.1, Timer_DeathModel, pack, TIMER_FLAG_NO_MAPCHANGE | TIMER_DATA_HNDL_CLOSE);
	}
	RemoveOverlay(client);
}

// Everyone gets the same dead body, and these players would see ERROR instead of the skin.
bool AnyoneBlocksDownloads()
{
	for (int i = 1; i <= MaxClients; i++)
		if (g_bNoDl[i])
			return true;
	return false;
}

// The game made the body just before player_death. Changing its model keeps the game's own physics.
void SkinInfectedBody(int client, int skin)
{
	int body = GetEntPropEnt(client, Prop_Send, "m_hRagdoll");
	if (body == -1)
		return;

	DataPack pack;
	CreateDataTimer(0.5, Timer_RestoreModelIndex, pack, TIMER_FLAG_NO_MAPCHANGE);
	pack.WriteCell(GetClientUserId(client));
	pack.WriteCell(skin);
	pack.WriteCell(GetEntProp(client, Prop_Send, "m_nModelIndex"));
	SetEntProp(body, Prop_Send, "m_nModelIndex", skin);
	SetEntProp(client, Prop_Send, "m_nModelIndex", skin); // game clients may read it from the dead player
}

public Action Timer_RestoreModelIndex(Handle timer, DataPack pack)
{
	pack.Reset();
	int client = GetClientOfUserId(pack.ReadCell());
	if (client && GetEntProp(client, Prop_Send, "m_nModelIndex") == pack.ReadCell()) // not changed by a respawn yet
		SetEntProp(client, Prop_Send, "m_nModelIndex", pack.ReadCell());
	return Plugin_Stop;
}

public Action Timer_DeathModel(Handle timer, DataPack pack)
{
	pack.Reset();
	int client = GetClientOfUserId(pack.ReadCell());
	char model[PLATFORM_MAX_PATH];
	pack.ReadString(model, sizeof(model));
	if (!client)
		return Plugin_Stop;

	// Match the death model by proximity because it does not store its owner.
	float pos[3], bodyPos[3];
	GetClientAbsOrigin(client, pos);
	int best = -1, ent = -1;
	float bestDist = 100.0 * 100.0;
	char own[PLATFORM_MAX_PATH], body[PLATFORM_MAX_PATH];
	GetClientModel(client, own, sizeof(own));
	while ((ent = FindEntityByClassname(ent, "survivor_death_model")) != -1)
	{
		// Ignore nearby death models belonging to other survivor models.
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
		// Restore the death animation after SetEntityModel resets it; skin models share stock sequences.
		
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

/**
 * Draws the player's skin on another entity, e.g. a ragdoll that replaces the player.
 * Skin changes made meanwhile are applied when the skin returns to the player.
 *
 * native int SurvivorSkins_SetBody(int client, int body);
 *
 * @param client    Client index
 * @param body      Entity that uses the player's stock model or skeleton; the client index returns the skin to the player
 * @return          Skin entity, or 0 if the player has no skin
 */
public int Native_SetBody(Handle plugin, int numParams)
{
	int client = GetNativeCell(1);
	int body = GetNativeCell(2);
	if (client < 1 || client > MaxClients || !IsClientInGame(client))
		return ThrowNativeError(SP_ERROR_NATIVE, "Client %d is not in game", client);
	if (!IsValidEntity(body))
		return ThrowNativeError(SP_ERROR_NATIVE, "Entity %d is invalid", body);
	return SetBody(client, body);
}

int SetBody(int client, int body)
{
	g_iBody[client] = INVALID_ENT_REFERENCE;
	g_bEmoteBody[client] = false;
	if (!IsPlayerAlive(client)) // player_death still reads the skin from the overlay
		return 0;
	RemoveOverlay(client);
	if (body != client)
		g_iBody[client] = EntIndexToEntRef(body);
	Apply(client, true);
	int ent = EntRefToEntIndex(g_iOverlay[client]);
	return ent == -1 ? 0 : ent;
}

// Forward from fnemotes_near: the player is parented to the prop that dances.
public void fnemotes_OnEmote(int client)
{
	if (client < 1 || client > MaxClients || !IsClientInGame(client))
		return;
	int prop = GetEntPropEnt(client, Prop_Send, "moveparent");
	if (prop <= MaxClients || prop == EntRefToEntIndex(g_iBody[client]))
		return;
	int skin = SetBody(client, prop);
	g_bEmoteBody[client] = true;
	if (GetClientTeam(client) != 3)
		return;
	EndPreview(client, false); // the emote uses the same camera and resets it
	if (!skin)
		return;

	// Infected can't see their own model, so the emotes plugin gives the dancer a stock copy.
	int copy = -1;
	char name[16];
	while ((copy = FindEntityByClassname(copy, "commentary_dummy")) != -1)
	{
		GetEntPropString(copy, Prop_Data, "m_iName", name, sizeof(name));
		if (StrEqual(name, "emote_skin") && GetEntPropEnt(copy, Prop_Send, "m_hOwnerEntity") == client)
			Hide(copy);
	}
}

// Forwards from left4dhooks: skins come off with ghost mode and return at the spawn.
public void L4D_OnEnterGhostState(int client)
{
	Apply(client);
}

public void L4D_OnMaterializeFromGhost(int client)
{
	Apply(client);
}

bool BodyGone(int client)
{
	int body = EntRefToEntIndex(g_iBody[client]);
	return body == -1 || (g_bEmoteBody[client] && GetEntPropEnt(client, Prop_Send, "moveparent") != body);
}

void Apply(int client, bool moving = false)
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

	if (!moving && g_iBody[client] != INVALID_ENT_REFERENCE)
		return;

	char model[PLATFORM_MAX_PATH], original[PLATFORM_MAX_PATH], target[PLATFORM_MAX_PATH];
	GetClientModel(client, original, sizeof(original));
	GetSkin(client, idx, target, sizeof(target));
	if (!target[0] || !HasSkin(idx, target))
	{
		if (!moving) // keep the body, so a skin chosen meanwhile waits for the player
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

	ent = CreateOverlay(client, target, false);
	if (ent == -1)
		return;
	g_iOverlay[client] = EntIndexToEntRef(ent);
	// Start eye flexes at neutral before viewtarget tracking.
	if (HasEntProp(ent, Prop_Send, "m_flexWeight"))
	{
		int flexSize = GetEntPropArraySize(ent, Prop_Send, "m_flexWeight");
		if (flexSize > 51)
		{
			SetEntPropFloat(ent, Prop_Send, "m_flexWeight", 0.5, 50);
			SetEntPropFloat(ent, Prop_Send, "m_flexWeight", 0.5, 51);
		}
	}
	ent = CreateOverlay(client, original, true);
	if (ent != -1)
		g_iStock[client] = EntIndexToEntRef(ent);
	Hide(client);
	int body = EntRefToEntIndex(g_iBody[client]);
	if (body != -1 && GetEntityRenderMode(body) != RENDER_NONE)
		Hide(body);
}

// Create a bonemerged commentary_dummy overlay parented to the player or to its current body.

int CreateOverlay(int client, const char[] model, bool stockCopy)
{
	int ent = CreateEntityByName("commentary_dummy");
	if (ent == -1)
		return -1;
	DispatchKeyValue(ent, "model", model);
	DispatchSpawn(ent);
	SetVariantString("!activator");
	int body = EntRefToEntIndex(g_iBody[client]);
	AcceptEntityInput(ent, "SetParent", body == -1 ? client : body);
	SetEntityMoveType(ent, MOVETYPE_NONE);
	SetEntProp(ent, Prop_Send, "m_fEffects", EF_BONEMERGE | EF_BONEMERGE_FASTCULL | EF_PARENT_ANIMATES);
	SetEntProp(ent, Prop_Send, "m_usSolidFlags", GetEntProp(ent, Prop_Send, "m_usSolidFlags") | 0x0004); // FSOLID_NOT_SOLID
	TeleportEntity(ent, view_as<float>({0.0, 0.0, 0.0}), view_as<float>({0.0, 0.0, 0.0}), NULL_VECTOR);
	g_iOwner[ent] = client;
	g_bStockCopy[ent] = stockCopy;
	SDKHook(ent, SDKHook_SetTransmit, OnOverlayTransmit);
	return ent;
}

// Alpha 0 preserves the native health outline for infected players.
// Red 254 marks entities hidden by this plugin; the faint plugin uses 255.
#define MARK_R 254

void Hide(int entity)
{
	SetEntityRenderMode(entity, RENDER_TRANSALPHA);
	SetEntityRenderColor(entity, MARK_R, 255, 255, 0);
}

bool HiddenByUs(int entity)
{
	int r, g, b, a;
	GetEntityRenderColor(entity, r, g, b, a);
	return r == MARK_R && a == 0 && GetEntityRenderMode(entity) == RENDER_TRANSALPHA;
}

void Show(int entity)
{
	SetEntityRenderMode(entity, RENDER_NORMAL);
	SetEntityRenderColor(entity, 255, 255, 255, 255);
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
	ent = EntRefToEntIndex(g_iBody[client]);
	if (ent != -1 && HiddenByUs(ent))
		Show(ent);
	g_iBody[client] = INVALID_ENT_REFERENCE;
	if (client > 0 && IsClientInGame(client) && HiddenByUs(client))
		Show(client);
}

void UpdateOverlayViewTarget(int owner, int target)
{
	int overlay = EntRefToEntIndex(g_iOverlay[owner]);
	if (overlay == -1 || !IsClientInGame(target))
		return;
	float targetPos[3];
	GetClientEyePosition(target, targetPos);
	SetEntPropVector(overlay, Prop_Send, "m_viewtarget", targetPos);
}

int FindNearestHumanSurvivor(int owner)
{
	float ownerPos[3], candidatePos[3];
	GetClientAbsOrigin(owner, ownerPos);
	int best = 0;
	float bestDistance = 999999999.0;

	// Prefer a human survivor so survivor overlays look toward an actual player.
	for (int candidate = 1; candidate <= MaxClients; candidate++)
	{
		if (candidate == owner || !IsClientInGame(candidate) || !IsPlayerAlive(candidate)
			|| GetClientTeam(candidate) != 2 || IsFakeClient(candidate))
			continue;
		GetClientAbsOrigin(candidate, candidatePos);
		float distance = GetVectorDistance(ownerPos, candidatePos, true);
		if (distance < bestDistance)
		{
			best = candidate;
			bestDistance = distance;
		}
	}
	if (best > 0)
		return best;

	// In bot-only games, use the nearest other living survivor.
	bestDistance = 999999999.0;
	for (int candidate = 1; candidate <= MaxClients; candidate++)
	{
		if (candidate == owner || !IsClientInGame(candidate) || !IsPlayerAlive(candidate)
			|| GetClientTeam(candidate) != 2)
			continue;
		GetClientAbsOrigin(candidate, candidatePos);
		float distance = GetVectorDistance(ownerPos, candidatePos, true);
		if (distance < bestDistance)
		{
			best = candidate;
			bestDistance = distance;
		}
	}
	return best;
}

public void OnFaceAutoLookChanged(ConVar convar, const char[] oldValue, const char[] newValue)
{
	SetEyeTrackingTimer(convar.BoolValue);
}

void SetEyeTrackingTimer(bool enabled)
{
	if (enabled)
	{
		if (g_hViewTargetTimer == null)
			g_hViewTargetTimer = CreateTimer(0.05, Timer_UpdateViewTargets, _, TIMER_REPEAT);
		return;
	}

	if (g_hViewTargetTimer != null)
	{
		delete g_hViewTargetTimer;
		g_hViewTargetTimer = null;
	}

	// Clear each overlay once when tracking is disabled; no periodic timer remains active.
	for (int owner = 1; owner <= MaxClients; owner++)
	{
		int overlay = EntRefToEntIndex(g_iOverlay[owner]);
		if (overlay != -1 && HasEntProp(overlay, Prop_Send, "m_viewtarget"))
			SetEntPropVector(overlay, Prop_Send, "m_viewtarget", view_as<float>({0.0, 0.0, 0.0}));
	}
}

public Action Timer_UpdateViewTargets(Handle timer)
{
	for (int owner = 1; owner <= MaxClients; owner++)
	{
		if (!IsClientInGame(owner) || GetClientTeam(owner) != 2) // nobody notices the eyes of infected
			continue;
		int overlay = EntRefToEntIndex(g_iOverlay[owner]);
		if (overlay == -1 || !HasEntProp(overlay, Prop_Send, "m_viewtarget"))
			continue;



		int target = FindNearestHumanSurvivor(owner);
		if (target > 0)
			UpdateOverlayViewTarget(owner, target);
		else
			SetEntPropVector(overlay, Prop_Send, "m_viewtarget", view_as<float>({0.0, 0.0, 0.0}));
	}
	return Plugin_Continue;
}

public Action Timer_Check(Handle timer)
{
	for (int i = 1; i <= MaxClients; i++)
	{
		if (!IsClientInGame(i))
			continue;
		if (g_iBody[i] != INVALID_ENT_REFERENCE && BodyGone(i))
			SetBody(i, i);
		if (g_iOverlay[i] == INVALID_ENT_REFERENCE)
			continue;
		int ent = EntRefToEntIndex(g_iOverlay[i]);
		if (ent == -1) // removed by round end or another plugin: recreate if still needed
		{
			int body = EntRefToEntIndex(g_iBody[i]);
			RemoveOverlay(i);
			SetBody(i, body == -1 ? i : body);
			continue;
		}
		if (g_iBody[i] != INVALID_ENT_REFERENCE)
			continue;

		bool hide;
		if (!HiddenByUs(i))
		{
			int r, g, b, a;
			GetEntityRenderColor(i, r, g, b, a);
			hide = a == 0;
			if (!hide)
				Hide(i);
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

public Action Hook_NormalSound(int clients[MAXPLAYERS], int &numClients, char sample[PLATFORM_MAX_PATH], int &entity, int &channel, float &volume, int &level, int &pitch, int &flags, char soundEntry[PLATFORM_MAX_PATH], int &seed)
{
	// Allow the targeted replay below through without recursively rerouting it.
	if (g_bReplayingOwnerVoice)
		return Plugin_Continue;

	if (entity < 1 || entity > MaxClients || channel != SNDCHAN_VOICE || !IsClientInGame(entity) || GetClientTeam(entity) != 2)
		return Plugin_Continue;

	int overlay = EntRefToEntIndex(g_iOverlay[entity]);
	if (overlay == -1)
		return Plugin_Continue;

	// The owner hears the sound from the player; other clients hear it from the overlay for lip sync.
	
	int write = 0;
	bool replayToOwner = false;
	for (int i = 0; i < numClients; i++)
	{
		if (clients[i] == entity)
			replayToOwner = true;
		else
			clients[write++] = clients[i];
	}
	if (replayToOwner)
	{
		numClients = write;
		g_bReplayingOwnerVoice = true;
		EmitSoundToClient(entity, sample, entity, channel, level, flags, volume, pitch);
		g_bReplayingOwnerVoice = false;
	}

	entity = overlay;
	return Plugin_Changed;
}
public Action OnOverlayTransmit(int entity, int viewer)
{
	// Clients that block downloads get the stock copy instead of the skin.
	if (g_bNoDl[viewer] != g_bStockCopy[entity])
		return Plugin_Handled;
	int owner = g_iOwner[entity];
	// Hide the overlay from its owner in first person to prevent it appearing in the camera.
	
	if (viewer == owner)
		return ThirdPerson(owner) ? Plugin_Continue : Plugin_Handled;
	if (!IsPlayerAlive(viewer) && GetEntProp(viewer, Prop_Send, "m_iObserverMode") == 4
		&& GetEntPropEnt(viewer, Prop_Send, "m_hObserverTarget") == owner)
		return ThirdPerson(owner) ? Plugin_Continue : Plugin_Handled;
	return Plugin_Continue;
}

// Detect third-person states from player properties and survivor animation sequences.

bool ThirdPerson(int client)
{
	if (g_bEmoteBody[client] && g_iBody[client] != INVALID_ENT_REFERENCE)
		return true;
	// Infected ignore m_TimeForceExternalView.
	if (GetClientTeam(client) == 3 ? g_fPreviewUntil[client] != 0.0 : GetEntPropFloat(client, Prop_Send, "m_TimeForceExternalView") > GetGameTime())
		return true;
	// Avoid m_iObserverMode here; it can remain set briefly after a player takes
	// over a bot.
	if (GetEntPropEnt(client, Prop_Send, "m_hViewEntity") > 0)
		return true;
	if (GetEntProp(client, Prop_Send, "m_isHangingFromLedge"))
		return true;
	static const char props[][] = {"m_pummelAttacker", "m_carryAttacker", "m_pounceAttacker", "m_jockeyAttacker", "m_reviveTarget", "m_pounceVictim"};
	for (int i = 0; i < sizeof(props); i++)
		if (GetEntPropEnt(client, Prop_Send, props[i]) > 0)
			return true;
	if (GetEntPropFloat(client, Prop_Send, "m_staggerTimer", 1) > -1.0)
		return true;

	switch (GetEntProp(client, Prop_Send, "m_iCurrentUseAction"))
	{
		// Healing: only being healed by someone else stays in first person.
		case 1:
		{
			int target = GetEntPropEnt(client, Prop_Send, "m_useActionTarget");
			if (target != client || target == GetEntPropEnt(client, Prop_Send, "m_useActionOwner"))
				return true;
		}
		case 4, 5, 6, 7, 8, 9, 10:
			return true;
	}
	return ThirdPersonSequence(client);
}

// Third-person sequence indexes for each stock survivor model.
bool ThirdPersonSequence(int client)
{
	static const int nick[]     = {626, 625, 624, 623, 622, 621, 661, 662, 664, 665, 666, 667, 668, 670, 671, 672, 673, 674, 620, 680, 616};
	static const int rochelle[] = {674, 678, 679, 630, 631, 632, 633, 634, 668, 677, 681, 680, 676, 675, 673, 672, 671, 670, 687, 629, 625, 616};
	static const int coach[]    = {656, 622, 623, 624, 625, 626, 663, 662, 661, 660, 659, 658, 657, 654, 653, 652, 651, 621, 620, 669, 615};
	static const int ellis[]    = {625, 675, 626, 627, 628, 629, 630, 631, 678, 677, 676, 575, 674, 673, 672, 671, 670, 669, 668, 667, 666, 665, 684, 621};
	static const int bill[]     = {528, 759, 763, 764, 529, 530, 531, 532, 533, 534, 753, 676, 675, 761, 758, 757, 756, 755, 754, 527, 772, 762, 522};
	static const int zoey[]     = {537, 819, 823, 824, 538, 539, 540, 541, 542, 543, 813, 828, 825, 822, 821, 820, 818, 817, 816, 815, 814, 536, 809, 572};
	static const int francis[]  = {532, 533, 534, 535, 536, 537, 769, 768, 767, 766, 765, 764, 763, 762, 761, 760, 759, 758, 757, 756, 531, 530, 775, 525};
	static const int louis[]    = {529, 530, 531, 532, 533, 534, 766, 765, 764, 763, 762, 761, 760, 759, 758, 757, 756, 755, 754, 753, 527, 772, 528, 522};

	char model[PLATFORM_MAX_PATH];
	GetClientModel(client, model, sizeof(model));
	int seq = GetEntProp(client, Prop_Send, "m_nSequence");
	if (StrContains(model, "gambler", false) != -1)   return InList(seq, nick, sizeof(nick));
	if (StrContains(model, "producer", false) != -1)  return InList(seq, rochelle, sizeof(rochelle));
	if (StrContains(model, "coach", false) != -1)     return InList(seq, coach, sizeof(coach));
	if (StrContains(model, "mechanic", false) != -1)  return InList(seq, ellis, sizeof(ellis));
	if (StrContains(model, "namvet", false) != -1)    return InList(seq, bill, sizeof(bill));
	if (StrContains(model, "teenangst", false) != -1) return InList(seq, zoey, sizeof(zoey));
	if (StrContains(model, "biker", false) != -1)     return InList(seq, francis, sizeof(francis));
	if (StrContains(model, "manager", false) != -1)   return InList(seq, louis, sizeof(louis));
	return false;
}

bool InList(int value, const int[] list, int size)
{
	for (int i = 0; i < size; i++)
		if (list[i] == value)
			return true;
	return false;
}

public Action Cmd_Skin(int client, int args)
{
	if (client)
		ShowSkinMenu(client);
	return Plugin_Handled;
}

// Start at this item so the menu reopens on the same page.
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
	char original[PLATFORM_MAX_PATH];
	g_aOriginal.GetString(idx, original, sizeof(original));
	menu.AddItem(original, def);

	ArrayList skins = g_aSkins.Get(idx);
	Skin s;
	for (int i = 0; i < skins.Length; i++)
	{
		skins.GetArray(i, s);
		menu.AddItem(s.model, s.name);
	}
	menu.DisplayAt(client, first, MENU_TIME_FOREVER);
}

// Do not shorten a third-person view started by another plugin.
void Preview(int client)
{
	if (!IsPlayerAlive(client))
		return;
	float until = GetGameTime() + PREVIEW_TIME;
	if (GetClientTeam(client) == 3)
	{
		// Without a skin (also as a ghost) there is nothing to see: infected don't draw their own model.
		if (EntRefToEntIndex(g_iOverlay[client]) == -1)
		{
			EndPreview(client);
			return;
		}
		// Same camera as the emotes plugin. Leave it alone if something else already moved it.
		if (g_fPreviewUntil[client] == 0.0 && (ThirdPerson(client) || GetEntProp(client, Prop_Send, "m_iObserverMode") != 0))
			return;
		SetEntPropEnt(client, Prop_Send, "m_hObserverTarget", client);
		SetEntProp(client, Prop_Send, "m_iObserverMode", 1);
		SetEntProp(client, Prop_Send, "m_bDrawViewmodel", 0); // this camera keeps drawing the hands
		g_fPreviewUntil[client] = until;
		return;
	}
	if (GetEntPropFloat(client, Prop_Send, "m_TimeForceExternalView") < until)
	{
		SetEntPropFloat(client, Prop_Send, "m_TimeForceExternalView", until);
		g_fPreviewUntil[client] = until;
	}
}

void EndPreview(int client, bool resetCamera = true)
{
	float until = g_fPreviewUntil[client];
	g_fPreviewUntil[client] = 0.0;
	if (until == 0.0)
		return;
	if (GetClientTeam(client) != 3)
	{
		// Only undo our own preview.
		if (GetEntPropFloat(client, Prop_Send, "m_TimeForceExternalView") == until)
			SetEntPropFloat(client, Prop_Send, "m_TimeForceExternalView", 0.0);
		return;
	}
	SetEntProp(client, Prop_Send, "m_bDrawViewmodel", 1);
	// The camera of a dead player belongs to the game.
	if (resetCamera && IsPlayerAlive(client) && GetEntProp(client, Prop_Send, "m_iObserverMode") == 1)
	{
		SetEntPropEnt(client, Prop_Send, "m_hObserverTarget", -1);
		SetEntProp(client, Prop_Send, "m_iObserverMode", 0);
	}
}

// Cancel the preview when the player attacks or jumps. Infected must also stand still, as in emotes.

public void OnPlayerRunCmdPost(int client, int buttons, int impulse, const float vel[3], const float angles[3], int weapon, int subtype, int cmdnum, int tickcount, int seed, const int mouse[2])
{
	if (g_fPreviewUntil[client] == 0.0)
		return;
	int cancel = IN_ATTACK | IN_ATTACK2 | IN_JUMP;
	if (GetClientTeam(client) == 3)
		cancel |= IN_FORWARD | IN_BACK | IN_MOVELEFT | IN_MOVERIGHT;
	if (buttons & cancel || GetGameTime() >= g_fPreviewUntil[client])
		EndPreview(client);
}

public int Menu_Skin(Menu menu, MenuAction action, int client, int item)
{
	if (action == MenuAction_Select)
	{
		char info[PLATFORM_MAX_PATH], name[64];
		menu.GetItem(item, info, sizeof(info), _, name, sizeof(name));
		int idx;
		if (!g_mModel.GetValue(info, idx)) // config reloaded while the menu was open
			return 0;
		SaveSkin(client, idx, info);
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
