#define PLUGIN_VERSION "2.8.3"

#pragma semicolon 1
#pragma newdecls required
/*
|--------------------------------------------------------------------------
| INCLUDES
|--------------------------------------------------------------------------
*/
#include <sourcemod>
#include <sdktools>
#include <left4dhooks>
#include <colors>
#undef REQUIRE_PLUGIN
#include <adminmenu>
/*
|--------------------------------------------------------------------------
| MACROS
|--------------------------------------------------------------------------
*/
#define IGNITE_TIME 3600.0
#define DISPLAY_TIME 10
#define FORWARD_ARGS "TP_OnTankPass", ET_Ignore, Param_Cell, Param_Cell
#define SOURCEMOD_V_COMPAT (SOURCEMOD_V_MAJOR >= 1 && SOURCEMOD_V_MINOR >= 10 || SOURCEMOD_V_MAJOR > 2)

/*
|--------------------------------------------------------------------------
| VARIABLES
|--------------------------------------------------------------------------
*/
enum
{
	Validate_Default,
	Validate_NotiyfyTarget,
	Validate_SkipTarget
}

enum
{
	Menu_Pass,
	Menu_ForcePass,
	Menu_ForceAdmPass,
	Menu_Take
}

#if SOURCEMOD_V_COMPAT
GlobalForward g_fwdOnTankPass;
#else
Handle g_fwdOnTankPass;
#endif
int g_iCvarTankHealth, g_iCvarPassedCount, g_iTakeOverPassedCount, g_iTankId[MAXPLAYERS+1], g_iPassedCount[MAXPLAYERS+1];
char g_sCvarCmd[32];
TopMenu g_hTopMenu;
bool g_bCvarDamage, g_bCvarFire, g_bCvarReplace, g_bCvarExtinguish, g_bCvarNotify, g_bCvarQuickPass, g_bCvarMenu, g_bCvarConfirm, g_bIsFinale, g_bIsBlocked[MAXPLAYERS+1];
ConVar g_hCvarTankHealth, g_hCvarTankBonusHealth;
float g_fBurnEnd[MAXPLAYERS+1]; // game time the passed Tank's fire must end (0 = not burning)

// debug cvar + anti-double-count guard
bool g_bCvarDebug;
bool g_bForcingPass;   // reentrancy guard: true while WE are executing a frustration pass, so nested forwards/replace events don't loop or double-count
bool g_bFrustrationPass; // true while a frustration pass is in progress (native "X gets Tank" window); tells TransferPass to skip its increment
int g_iFrustPassCount;   // pass count the new holder will receive when the frustration pass completes
int g_iFrustPassSerial;  // identifies the current frustration pass for its safety timeout

bool g_bCvarUnique;
bool g_bHadTank[MAXPLAYERS+1]; // player already controlled the current Tank (cleared when no Tank is alive)

int ZC_TANK;
public APLRes AskPluginLoad2(Handle myself, bool late, char[] error, int err_max)
{
	EngineVersion test = GetEngineVersion();

	if( test == Engine_Left4Dead )
	{
		ZC_TANK = 5;
	}
	else if( test == Engine_Left4Dead2 )
	{
		ZC_TANK = 8;
	}
	else
	{
		strcopy(error, err_max, "Plugin only supports Left 4 Dead 1 & 2.");
		return APLRes_SilentFailure;
	}

	return APLRes_Success;
}

public Plugin myinfo =
{
	name = "[L4D & L4D2] Tank Pass",
	author = "Scratchy [Laika] & raziEiL [disawar1], harry, Ferks-FK",
	description = "Allows the Tank to pass control to another player.",
	version = PLUGIN_VERSION,
	url = "https://steamcommunity.com/id/raziEiL/"
}

public void OnPluginStart()
{
	// forward void TP_OnTankPass(int old_tank, int new_tank);
#if SOURCEMOD_V_COMPAT
	g_fwdOnTankPass = new GlobalForward(FORWARD_ARGS);
#else
	g_fwdOnTankPass = CreateGlobalForward(FORWARD_ARGS);
#endif
	LoadTranslations("l4d_tank_pass.phrases");
	LoadTranslations("common.phrases");

	g_hCvarTankHealth = FindConVar("z_tank_health");
	g_hCvarTankBonusHealth = FindConVar("versus_tank_bonus_health");
	g_iCvarTankHealth = CalcTankHealth();

	if (g_hCvarTankBonusHealth)
		g_hCvarTankBonusHealth.AddChangeHook(OnCvarChange_TankHealth);
	g_hCvarTankHealth.AddChangeHook(OnCvarChange_TankHealth);

	CreateConVar("l4d_tank_pass_version", PLUGIN_VERSION, "Tank Pass plugin version.", FCVAR_NOTIFY|FCVAR_DONTRECORD);

	ConVar cVar = CreateConVar("l4d_tank_pass_command", "sm_tankhud", "Execute command according convar value on old_tank and new_tank to close 3d party HUD.", FCVAR_NOTIFY);
	cVar.GetString(g_sCvarCmd, sizeof(g_sCvarCmd));
	cVar.AddChangeHook(OnCvarChange_Exec);

	cVar = CreateConVar("l4d_tank_pass_replace", "1", "0=Kill the alive player before the Tank pass, 1=Replace the alive player with an infected bot before the Tank pass.", FCVAR_NOTIFY, true, 0.0, true, 1.0);
	g_bCvarReplace = cVar.BoolValue;
	cVar.AddChangeHook(OnCvarChange_Replace);

	cVar = CreateConVar("l4d_tank_pass_damage", "0", "0=Allow to pass the Tank when taking any damage, 1=Prevent to pass the Tank when taking any damage.", FCVAR_NOTIFY, true, 0.0, true, 1.0);
	g_bCvarDamage = cVar.BoolValue;
	cVar.AddChangeHook(OnCvarChange_Damage);

	cVar = CreateConVar("l4d_tank_pass_fire", "1", "0=Allow to pass the Tank when on fire, 1=Prevent to pass the Tank when on fire.", FCVAR_NOTIFY, true, 0.0, true, 1.0);
	g_bCvarFire = cVar.BoolValue;
	cVar.AddChangeHook(OnCvarChange_Fire);

	cVar = CreateConVar("l4d_tank_pass_extinguish", "0", "If \"l4d_tank_pass_fire\" convar set to 0: 0=Ignite the new Tank when passed, 1=Extinguish the new Tank when passed.", FCVAR_NOTIFY, true, 0.0, true, 1.0);
	g_bCvarExtinguish = cVar.BoolValue;
	cVar.AddChangeHook(OnCvarChange_Extinguish);

	cVar = CreateConVar("l4d_tank_pass_takeover", "1", "Sets the Tank passed count according convar value when taking control of the Tank AI. If >1 the tank will be replaced with a bot when the his frustration reaches 0.", FCVAR_NOTIFY, true, 1.0, true, 2.0);
	g_iTakeOverPassedCount = cVar.IntValue;
	cVar.AddChangeHook(OnCvarChange_TakeOver);

	cVar = CreateConVar("l4d_tank_pass_notify", "1", "0=Off, 1=Display pass command info to the Tank through chat messages.", FCVAR_NOTIFY, true, 0.0, true, 1.0);
	g_bCvarNotify = cVar.BoolValue;
	cVar.AddChangeHook(OnCvarChange_Notify);

	cVar = CreateConVar("l4d_tank_pass_logic", "1", "0=\"X gets Tank\" window, 1=Quick pass except finales", FCVAR_NOTIFY, true, 0.0, true, 1.0);
	g_bCvarQuickPass = cVar.BoolValue;
	cVar.AddChangeHook(OnCvarChange_QuickPass);

	cVar = CreateConVar("l4d_tank_pass_menu", "1", "0=Off, 1=Display the menu when the Tank is spawned", FCVAR_NOTIFY, true, 0.0, true, 1.0);
	g_bCvarMenu = cVar.BoolValue;
	cVar.AddChangeHook(OnCvarChange_Menu);

	cVar = CreateConVar("l4d_tank_pass_count", "1", "0=Off, >0=The number of times the Tank can be passed by plugin (Frustration counts as pass).", FCVAR_NOTIFY, true, 0.0);
	g_iCvarPassedCount = cVar.IntValue;
	cVar.AddChangeHook(OnCvarChange_PassCount);

	cVar = CreateConVar("l4d_tank_pass_confirm", "1", "0=Off, 1=Ask the player if he wants to get the Tank.", FCVAR_NOTIFY, true, 0.0, true, 1.0);
	g_bCvarConfirm = cVar.BoolValue;
	cVar.AddChangeHook(OnCvarChange_Confirm);

	cVar = CreateConVar("l4d_tank_pass_unique", "1", "0=Off, 1=Frustration prefers players who haven't controlled the current Tank yet (repeats only when everyone already had it).", FCVAR_NOTIFY, true, 0.0, true, 1.0);
	g_bCvarUnique = cVar.BoolValue;
	cVar.AddChangeHook(OnCvarChange_Unique);

	cVar = CreateConVar("l4d_tank_pass_debug", "0", "0=Off, 1=Print debug messages to server console/chat for pass logic.", FCVAR_NOTIFY, true, 0.0, true, 1.0);
	g_bCvarDebug = cVar.BoolValue;
	cVar.AddChangeHook(OnCvarChange_Debug);

	HookEvent("tank_spawn", Event_TankSpawn);
	HookEvent("finale_start", Event_FinalStart, EventHookMode_PostNoCopy);
	HookEvent("round_start", Event_RoundStart, EventHookMode_PostNoCopy);
	HookEvent("entity_killed", Event_EntityKilled);
	HookEvent("player_bot_replace", Event_PlayerBotReplace);
	HookEvent("bot_player_replace", Event_BotPlayerReplace);

	RegConsoleCmd("sm_pass", Command_TankPass, "Pass the Tank control to another player.");
	RegConsoleCmd("sm_passtank", Command_TankPass, "Pass the Tank control to another player.");
	RegConsoleCmd("sm_tankpass", Command_TankPass, "Pass the Tank control to another player.");
	RegAdminCmd("sm_forcepass", Command_ForcePass, ADMFLAG_KICK, "sm_forcepass <#userid|name> - Force to pass the Tank to target player.");
	RegAdminCmd("sm_taketank", Command_TakeTank, ADMFLAG_KICK, "sm_taketank <#userid|name> - Take control of the Tank AI.");

	TopMenu topmenu;
	if (LibraryExists("adminmenu") && ((topmenu = GetAdminTopMenu()) != null))
		OnAdminMenuReady(topmenu);

	AutoExecConfig(true, "l4d_tank_pass");
}
/*
|--------------------------------------------------------------------------
| DEBUG
|--------------------------------------------------------------------------
*/
void PrintDebug(const char[] format, any ...)
{
	if (!g_bCvarDebug)
		return;

	char sBuffer[256];
	VFormat(sBuffer, sizeof(sBuffer), format, 2);
	LogMessage("[TankPass-DBG] %s", sBuffer);
	PrintToServer("[TankPass-DBG] %s", sBuffer);
	// also to infected humans, so you can watch live in-game
	for (int i = 1; i <= MaxClients; i++)
		if (IsClientInGame(i) && !IsFakeClient(i) && GetClientTeam(i) == 3)
			PrintToConsole(i, "[TankPass-DBG] %s", sBuffer);
}

public void OnCvarChange_Debug(ConVar convar, const char[] oldValue, const char[] newValue)
{
	if (!StrEqual(oldValue, newValue))
		g_bCvarDebug = convar.BoolValue;
}

public void OnCvarChange_Unique(ConVar convar, const char[] oldValue, const char[] newValue)
{
	if (!StrEqual(oldValue, newValue))
		g_bCvarUnique = convar.BoolValue;
}
/*
|--------------------------------------------------------------------------
| OVERRIDE NATIVE 2-PASS LIMIT
|--------------------------------------------------------------------------
| The game decides "offer to a human" vs "replace with AI" from the native
| TankPassedCount (>1 = AI) at the moment frustration reaches 0, BEFORE this
| forward fires. So the native counter must already hold the right value when
| frustration runs out: 0 while the plugin still has passes, 2 once the limit
| is reached (see FinishFrustrationPass / SetPassCount).
|
| While passes remain, we let the engine run its own "X gets Tank" window and
| only steer the lottery (tickets) to a random human. The pass is counted and
| announced when the new player actually receives the Tank (TransferPass).
*/
public Action L4D_OnTryOfferingTankBot(int tank_index, bool &enterStatis)
{
	PrintDebug("OnTryOfferingTankBot: tank=%d enterStatis=%d forcing=%d passCount=%d limit=%d nativePassed=%d",
		tank_index, (enterStatis ? 1 : 0), (g_bForcingPass ? 1 : 0),
		IsClient(tank_index) ? g_iPassedCount[tank_index] : -1, g_iCvarPassedCount, L4D2Direct_GetTankPassedCount());

	// Feature off -> vanilla behaviour
	if (g_iCvarPassedCount == 0)
	{
		PrintDebug("  -> feature OFF. Continue.");
		return Plugin_Continue;
	}

	// If we're the ones executing a pass right now, let it flow (avoid recursion)
	if (g_bForcingPass)
	{
		PrintDebug("  -> reentrancy guard active, Continue (our own pass in progress).");
		return Plugin_Continue;
	}

	// Only intervene for a live HUMAN tank
	if (!IsValidTank(tank_index) || IsFakeClient(tank_index))
	{
		PrintDebug("  -> not a valid human tank. Continue.");
		return Plugin_Continue;
	}

	// Safety: L4D2Direct_SetTankPassedCount is GLOBAL on the director. The native docs warn
	// that manipulating it with more than one tank alive can cause weird behaviour, so we
	// only override the limit when exactly one tank is in play (matches ValidateOffer's check).
	if (GetTankCount() > 1)
	{
		PrintDebug("  -> more than one tank alive (%d). Not intervening (global counter safety). Continue.", GetTankCount());
		return Plugin_Continue;
	}

	// Passes still available?
	if (g_iPassedCount[tank_index] < g_iCvarPassedCount)
	{
		if (g_bFrustrationPass)
		{
			// the frustrated holder is still offered again while our window is open; letting it
			// through opens a 2nd window that steals the Tank right after the 1st one delivers it
			PrintDebug("  -> a frustration pass is already in progress. Plugin_Handled (block 2nd window).");
			return Plugin_Handled;
		}

		int target = FindRandomInfectedHuman(tank_index);
		PrintDebug("  -> passes left (%d < %d). Random human target=%d", g_iPassedCount[tank_index], g_iCvarPassedCount, target);

		if (target == -1)
		{
			PrintDebug("  -> no other infected human available. Continue (engine decides, usually AI).");
			return Plugin_Continue;
		}

		// Do NOT execute the pass here: this forward fires from *inside* the engine's
		// TryOfferingTankBot routine, and calling ReplaceTank / TryOfferingTankBot from here
		// crashes the server. We only write lottery tickets (plain memory writes) and let
		// the engine show its own "X gets Tank" window and hand over the Tank itself.
		for (int i = 1; i <= MaxClients; i++)
			if (i != target && IsInfected(i) && !IsFakeClient(i))
				L4D2Direct_SetTankTickets(i, 0);
		L4D2Direct_SetTankTickets(target, 10000);

		if (IsMustIgnite(IsOnFire(tank_index)))
			g_fBurnEnd[tank_index] = GetGameTime() + GetBurnTimeLeft(tank_index);

		g_iFrustPassCount = g_iPassedCount[tank_index] + 1;
		if (g_iFrustPassCount > g_iCvarPassedCount)
			g_iFrustPassCount = g_iCvarPassedCount;
		g_bFrustrationPass = true;
		L4D2Direct_SetTankPassedCount(0);
		CreateTimer(20.0, Timer_FrustPassTimeout, ++g_iFrustPassSerial, TIMER_FLAG_NO_MAPCHANGE);

		PrintDebug("  -> native window: tickets steered to target=%d, pending count %d/%d. Continue.", target, g_iFrustPassCount, g_iCvarPassedCount);
		return Plugin_Continue;
	}

	// Passes exhausted. The native counter should already be 2 at this point (set when the
	// last pass completed), so the engine would have sent the Tank to AI without calling
	// this forward. Reaching here means something reset the counter; fix it for next time.
	L4D2Direct_SetTankPassedCount(2);
	PrintDebug("  -> WARNING: passes exhausted (%d >= %d) but engine is still offering to a human. nativePassed set to 2. Continue.", g_iPassedCount[tank_index], g_iCvarPassedCount);
	return Plugin_Continue;
}

// Called when the new player receives the Tank after a frustration pass (from TransferPass).
void FinishFrustrationPass(int newtank)
{
	g_bFrustrationPass = false;
	g_iPassedCount[newtank] = g_iFrustPassCount;

	PrintToTeam(3, 0, "%t", "phrase15", newtank, g_iFrustPassCount, g_iCvarPassedCount);
	PrintDebug("FinishFrustrationPass: newtank=%d count=%d/%d", newtank, g_iFrustPassCount, g_iCvarPassedCount);
}

// Arm the native counter for the holder's NEXT frustration: 2 = send to AI (limit reached),
// 0 = offer to a human again. Must be set before frustration runs out.
void ArmNativeCounter(int holder)
{
	bool toAI = g_iPassedCount[holder] >= g_iCvarPassedCount;
	L4D2Direct_SetTankPassedCount(toAI ? 2 : 0);
	PrintDebug("ArmNativeCounter: holder=%d count=%d/%d -> nativePassed=%d (%s)", holder, g_iPassedCount[holder], g_iCvarPassedCount, toAI ? 2 : 0, toAI ? "next frustration -> AI" : "next frustration -> human");
}

void MarkHadTank(int client)
{
	if (!g_bHadTank[client])
		PrintDebug("MarkHadTank: client=%d now marked as having controlled this Tank.", client);
	g_bHadTank[client] = true;
}

void ClearHadTank()
{
	for (int i = 1; i <= MaxClients; i++)
		g_bHadTank[i] = false;
}

bool HasAliveTank()
{
	for (int i = 1; i <= MaxClients; i++)
		if (IsAliveTank(i))
			return true;
	return false;
}

// Safety net: the window was cancelled or the Tank went to AI, so no transfer arrived.
Action Timer_FrustPassTimeout(Handle timer, int serial)
{
	if (g_bFrustrationPass && serial == g_iFrustPassSerial)
	{
		g_bFrustrationPass = false;
		PrintDebug("Frustration pass timed out without a transfer to a human. Pending state cleared.");
	}
	return Plugin_Stop;
}

// Random infected human other than 'exclude'. With l4d_tank_pass_unique, players who haven't
// controlled the current Tank yet take priority; only if all of them already had it can one repeat.
int FindRandomInfectedHuman(int exclude)
{
	int fresh[MAXPLAYERS + 1], others[MAXPLAYERS + 1];
	int freshCount, othersCount;
	for (int i = 1; i <= MaxClients; i++)
	{
		if (i == exclude)
			continue;
		if (!IsInfected(i) || IsFakeClient(i) || IsPlayerTank(i))
			continue;

		if (g_bCvarUnique && g_bHadTank[i])
			others[othersCount++] = i;
		else
			fresh[freshCount++] = i;
	}
	if (freshCount)
		return fresh[GetRandomInt(0, freshCount - 1)];
	if (othersCount){
		PrintDebug("FindRandomInfectedHuman: everyone already controlled this Tank, allowing a repeat.");
		return others[GetRandomInt(0, othersCount - 1)];
	}
	return -1;
}
/*
|--------------------------------------------------------------------------
| ADM MENU
|--------------------------------------------------------------------------
*/
public void OnAdminMenuReady(Handle aTopMenu)
{
	TopMenu topmenu = TopMenu.FromHandle(aTopMenu);

	if (topmenu == g_hTopMenu)
		return;

	g_hTopMenu = topmenu;

	TopMenuObject player_commands = g_hTopMenu.FindCategory(ADMINMENU_PLAYERCOMMANDS);

	if (player_commands != INVALID_TOPMENUOBJECT){
		g_hTopMenu.AddItem("sm_forcepass", AdminMenu_ForcePass, player_commands, "sm_forcepass", ADMFLAG_KICK);
		g_hTopMenu.AddItem("sm_taketank", AdminMenu_TakeTank, player_commands, "sm_taketank", ADMFLAG_KICK);
	}
}

public void AdminMenu_ForcePass(TopMenu topmenu, TopMenuAction action, TopMenuObject object_id, int param, char[] buffer, int maxlength)
{
	switch (action)
	{
		case TopMenuAction_DisplayOption:
		{
			Format(buffer, maxlength, "%T", "phrase10", param);
		}
		case TopMenuAction_SelectOption:
		{
			if (GetTank())
				TankPassMenu(param, Menu_ForceAdmPass);
			else {
				CPrintToChat(param, "%t", "phrase7");
				if (g_hTopMenu != null)
					g_hTopMenu.Display(param, TopMenuPosition_LastCategory);
			}
		}
	}
}

public int MenuForceAdmHandler(Menu menu, MenuAction action, int admin, int param2)
{
	switch (action)
	{
		case MenuAction_Select:
		{
			char sId[12];
			menu.GetItem(param2, sId, sizeof(sId));
			int target = GetClientOfUserId(StringToInt(sId));
			int tank = GetTank();

			if (ValidateOffer(Validate_Default, tank, target, admin))
				TankPass(tank, target, admin);

			if (g_hTopMenu != null)
				g_hTopMenu.Display(admin, TopMenuPosition_LastCategory);

			return 0;
		}
		case MenuAction_Cancel:
		{
			if (param2 == MenuCancel_ExitBack && g_hTopMenu != null)
				g_hTopMenu.Display(admin, TopMenuPosition_LastCategory);

			return 0;
		}
		case MenuAction_End:
		{
			delete menu;

			return 0;
		}
	}

	return 0;
}

public void AdminMenu_TakeTank(TopMenu topmenu, TopMenuAction action, TopMenuObject object_id, int param, char[] buffer, int maxlength)
{
	switch (action)
	{
		case TopMenuAction_DisplayOption:
		{
			Format(buffer, maxlength, "%T", "phrase12", param);
		}
		case TopMenuAction_SelectOption:
		{
			if (GetTankBot())
				TankPassMenu(param, Menu_Take);
			else {
				CPrintToChat(param, "%t", "phrase7");
				if (g_hTopMenu != null)
					g_hTopMenu.Display(param, TopMenuPosition_LastCategory);
			}
		}
	}
}

public int MenuTakeAdmHandler(Menu menu, MenuAction action, int admin, int param2)
{
	switch (action)
	{
		case MenuAction_Select:
		{
			char sId[12];
			menu.GetItem(param2, sId, sizeof(sId));
			TakeOverTank(GetClientOfUserId(StringToInt(sId)), admin);

			if (g_hTopMenu != null)
				g_hTopMenu.Display(admin, TopMenuPosition_LastCategory);

			return 0;
		}
		case MenuAction_Cancel:
		{
			if (param2 == MenuCancel_ExitBack && g_hTopMenu != null)
				g_hTopMenu.Display(admin, TopMenuPosition_LastCategory);

			return 0;
		}
		case MenuAction_End:
		{
			delete menu;

			return 0;
		}
	}

	return 0;
}
/*
|--------------------------------------------------------------------------
| MENU
|--------------------------------------------------------------------------
*/
void PreTankPassMenu(int client)
{
	if (client && ValidateOffer(Validate_SkipTarget, client))
		TankPassMenu(client, g_bCvarConfirm ? Menu_Pass : Menu_ForcePass);
}

void TankPassMenu(int client, int menuType = Menu_Pass)
{
	bool hasTarget;
	Menu menu;

	switch (menuType)
	{
		case Menu_Pass:
			menu = new Menu(MenuPassHandler);
		case Menu_ForcePass:
			menu = new Menu(MenuForceHandler);
		case Menu_ForceAdmPass:
			menu = new Menu(MenuForceAdmHandler);
		case Menu_Take:
			menu = new Menu(MenuTakeAdmHandler);
	}

	menu.SetTitle("%T", "phrase4", client);

	int players[MAXPLAYERS + 1];
	int count = 0;

	for (int i = 1; i <= MaxClients; i++)
	{
		if (IsValidTarget(i))
		{
			players[count++] = i;
			hasTarget = true;
		}
	}

	// Sort by name
	SortCustom1D(players, count, SortPlayersByName);

	// Add to menu, marking who already controlled the current Tank: [V] = yes, [X] = no
	char name[MAX_NAME_LENGTH];
	char display[MAX_NAME_LENGTH + 8];
	char sId[12];

	for (int i = 0; i < count; i++)
	{
		int userid = GetClientUserId(players[i]);
		IntToString(userid, sId, sizeof(sId));
		GetClientName(players[i], name, sizeof(name));
		FormatEx(display, sizeof(display), "%s %s", name, g_bHadTank[players[i]] ? "[V]" : "[X]");

		menu.AddItem(sId, display);
	}

	if (!hasTarget){
		CPrintToChat(client, "%t", "phrase7");
		delete menu;
		return;
	}
	if (menuType == Menu_Pass || menuType == Menu_ForcePass){
		ExecCmd(client);
		menu.ExitButton = true;
		menu.Display(client, MENU_TIME_FOREVER);
	}
	else {
		menu.ExitBackButton = true;
		menu.Display(client, MENU_TIME_FOREVER);
	}
}

public int SortPlayersByName(int elem1, int elem2, const int[] array, Handle hndl)
{
	char name1[64], name2[64];

	GetClientName(elem1, name1, sizeof(name1));
	GetClientName(elem2, name2, sizeof(name2));

	return strcmp(name1, name2, false);
}

public int MenuForceHandler(Menu menu, MenuAction action, int tank, int param2)
{
	switch (action)
	{
		case MenuAction_Select:
		{
			char sId[12];
			menu.GetItem(param2, sId, sizeof(sId));
			int target = GetClientOfUserId(StringToInt(sId));

			if (ValidateOffer(Validate_Default, tank, target))
				TankPass(tank, target);

			return 0;
		}
		case MenuAction_End:
		{
			delete menu;

			return 0;
		}
	}

	return 0;
}

public int MenuPassHandler(Menu menu, MenuAction action, int tank, int param2)
{
	switch (action)
	{
		case MenuAction_Select:
		{
			char sId[12];
			menu.GetItem(param2, sId, sizeof(sId));
			int target = GetClientOfUserId(StringToInt(sId));

			if (ValidateOffer(Validate_Default, tank, target))
				OfferMenu(tank, target);

			return 0;
		}
		case MenuAction_End:
		{
			delete menu;

			return 0;
		}
	}

	return 0;
}

void OfferMenu(int tank, int target)
{
	g_iTankId[target] = GetClientUserId(tank);
	ExecCmd(target);
	char sTemp[64];
	Menu menu = new Menu(OfferMenuHandler);
	FormatEx(sTemp, sizeof(sTemp), "%T", "phrase5", target);
	menu.SetTitle(sTemp);
	FormatEx(sTemp, sizeof(sTemp), "%T", "Yes", target);
	menu.AddItem("", sTemp);
	FormatEx(sTemp, sizeof(sTemp), "%T", "No", target);
	menu.AddItem("", sTemp);
	menu.ExitButton = true;
	menu.Display(target, MENU_TIME_FOREVER);
}

public int OfferMenuHandler(Menu menu, MenuAction action, int target, int param2)
{
	switch (action)
	{
		case MenuAction_Select:
		{
			int tank = GetClientOfUserId(g_iTankId[target]);

			if (param2 == 0){
				if (ValidateOffer(Validate_NotiyfyTarget, tank, target))
					TankPass(tank, target);
			}
			else if (IsValidTank(tank) && IsClientAndInGame(target))
				CPrintToChat(tank, "%t", "phrase6", target);

			return 0;
		}
		case MenuAction_Cancel:
		{
			int tank = GetClientOfUserId(g_iTankId[target]);
			if (IsValidTank(tank) && IsClientAndInGame(target))
				CPrintToChat(tank, "%t", "phrase6", target);

			return 0;
		}
		case MenuAction_End:
		{
			delete menu;

			return 0;
		}
	}

	return 0;
}
/*
|--------------------------------------------------------------------------
| COMMANDS
|--------------------------------------------------------------------------
*/
public Action Command_TankPass(int client, int args)
{
	if (!g_bIsBlocked[client])
		PreTankPassMenu(client);
	return Plugin_Handled;
}

public Action Command_ForcePass(int client, int args)
{
	if (client && args){

		char sArg[32], sName[MAX_TARGET_LENGTH];
		int iTargetList[MAXPLAYERS+1], iCount;
		bool bIsML;
		GetCmdArg(1, sArg, sizeof(sArg));

		if ((iCount = ProcessTargetString(
			sArg,
			client,
			iTargetList,
			MAXPLAYERS+1,
			COMMAND_FILTER_NO_MULTI|COMMAND_FILTER_NO_BOTS,
			sName, sizeof(sName),
			bIsML)) <= 0){
			ReplyToTargetError(client, iCount);
			return Plugin_Handled;
		}

		int tank = GetTank();

		if (ValidateOffer(Validate_Default, tank, iTargetList[0], client))
			TankPass(tank, iTargetList[0], client);
	}
	else
		ReplyToCommand(client, "sm_forcepass <#userid|name>");

	return Plugin_Handled;
}

public Action Command_TakeTank(int client, int args)
{
	if (client && args){

		char sArg[32], sName[MAX_TARGET_LENGTH];
		int iTargetList[MAXPLAYERS+1], iCount;
		bool bIsML;
		GetCmdArg(1, sArg, sizeof(sArg));

		if ((iCount = ProcessTargetString(
			sArg,
			client,
			iTargetList,
			MAXPLAYERS+1,
			COMMAND_FILTER_NO_MULTI|COMMAND_FILTER_NO_BOTS,
			sName, sizeof(sName),
			bIsML)) <= 0){
			ReplyToTargetError(client, iCount);
			return Plugin_Handled;
		}

		TakeOverTank(client, iTargetList[0]);
	}
	else
		ReplyToCommand(client, "sm_taketank <#userid|name>");

	return Plugin_Handled;
}
/*
|--------------------------------------------------------------------------
| EVENTS
|--------------------------------------------------------------------------
*/
public void OnClientPutInServer(int client)
{
	if (client){
		ResetPassData(client);
		g_bHadTank[client] = false;
	}
}

public void Event_RoundStart(Event h_Event, char[] s_Name, bool b_DontBroadcast)
{
    for (int i = 1; i <= MaxClients; i++)
        ResetPassData(i);
    ClearHadTank();

    g_bFrustrationPass = false;
    g_bForcingPass = false;
    g_bIsFinale = false;
    PrintDebug("round_start: pass data reset for all clients.");
}

public void Event_FinalStart(Event h_Event, char[] s_Name, bool b_DontBroadcast)
{
	g_bIsFinale = true;
}

public void Event_TankSpawn(Event h_Event, char[] s_Name, bool b_DontBroadcast)
{
	int client = GetClientOfUserId(h_Event.GetInt("userid"));

	if (IsClientAndInGame(client) && !IsFakeClient(client)){
		ResetPassData(client);
		MarkHadTank(client);
		if (!g_bCvarNotify) return;

		g_bIsBlocked[client] = true;
		DataPack pack;
		CreateDataTimer(0.2, Timer_Notify, pack); // waiting for bot_player_replace fired
		pack.WriteCell(GetClientUserId(client));
		pack.WriteCell(client);
	}
}

Action Timer_Notify(Handle timer, DataPack pack)
{
	pack.Reset();
	int userId = pack.ReadCell();
	int client = pack.ReadCell();

	g_bIsBlocked[client] = false;
	client = GetClientOfUserId(userId);

	if (IsAllowToPass(client) && IsValidTank(client)){

		if (g_bCvarMenu)
			PreTankPassMenu(client);

		CPrintToChat(client, "%t", "phrase1");
	}

	return Plugin_Stop;
}

public void Event_EntityKilled(Event h_Event, char[] s_Name, bool b_DontBroadcast)
{
	int entity = h_Event.GetInt("entindex_killed");
	if (IsClient(entity) && IsPlayerTank(entity))
		RequestFrame(OnEntKilled, entity);
}

public void OnEntKilled(int client)
{
	if (!IsAliveTank(client))
		ResetPassData(client);

	// Tank is gone: the next Tank starts with everyone eligible again
	if (!HasAliveTank()){
		ClearHadTank();
		PrintDebug("No Tank alive anymore: 'already controlled' list cleared.");
	}
}

public void Event_PlayerBotReplace(Event h_Event, char[] s_Name, bool b_DontBroadcast)
{
	int client = GetClientOfUserId(h_Event.GetInt("player"));
	if (!g_iPassedCount[client]) return;
	int bot = GetClientOfUserId(h_Event.GetInt("bot"));

	PrintDebug("player_bot_replace: player=%d bot=%d passCount=%d", client, bot, g_iPassedCount[client]);
	if (IsReplaceableTank(bot, client))
		TransferPass(client, bot);
}

// fired after tank_spawn
public void Event_BotPlayerReplace(Event h_Event, char[] s_Name, bool b_DontBroadcast)
{
	int bot = GetClientOfUserId(h_Event.GetInt("bot"));
	int client = GetClientOfUserId(h_Event.GetInt("player"));

	// a human took over a Tank bot (initial spawn handover, replacement after a disconnect, admin take, etc.)
	bool humanTank = IsClientAndInGame(client) && !IsFakeClient(client) && IsAliveTank(client);
	if (humanTank)
		MarkHadTank(client);

	// during a frustration pass the count is pending, so even a 0 count must go through TransferPass
	if ((g_iPassedCount[bot] || g_bFrustrationPass) && IsReplaceableTank(bot, client))
		TransferPass(bot, client, false);

	// every bot -> human handover consumes a native pass (TankPassedCount goes up), which can make
	// the game send the NEXT frustration straight to AI. Re-arm it from the plugin's own count.
	if (humanTank && g_iCvarPassedCount)
		ArmNativeCounter(client);
}

public void L4D_OnReplaceTank(int tank, int newtank)
{
	OnReplaceTank(tank, newtank);
}

// support nyx extension
public Action L4D2_OnReplaceTank(int tank, int newtank)
{
	OnReplaceTank(tank, newtank);
	return Plugin_Continue;
}

void OnReplaceTank(int tank, int newtank)
{
	if (tank == newtank) return;

	if (g_fBurnEnd[tank] > GetGameTime()){
		g_fBurnEnd[newtank] = g_fBurnEnd[tank];
		RequestFrame(OnFrameIgnite, GetClientUserId(newtank));
	}

	TransferPass(tank, newtank);
}

public void OnFrameIgnite(int client)
{
	client = GetClientOfUserId(client);
	if (!client)
		return;

	float left = g_fBurnEnd[client] - GetGameTime();
	g_fBurnEnd[client] = 0.0;
	if (left > 0.0 && IsValidTank(client))
		IgniteEntity(client, left);
}
/*
|--------------------------------------------------------------------------
| FUNCTIONS
|--------------------------------------------------------------------------
*/
void TankPass(int tank, int target, int admin = 0)
{
	// guard the whole routine. The window path calls L4D2Direct_TryOfferingTankBot() below,
	// which re-fires our L4D_OnTryOfferingTankBot; without this guard that forward would
	// start a SECOND (frustration) pass, duplicating the chat message and fighting this
	// pass for the tank (intermittent "message twice / control not passed" bug).
	bool bWasForcing = g_bForcingPass;
	g_bForcingPass = true;

	if (admin){
		PrintToTeam(3, 0, "%t", "phrase9", target);
		LogAction(admin, target, "\"%L\" has passed the Tank from \"%L\" to \"%L\"", admin, tank, target);
	}
	else if (g_iCvarPassedCount == 1)
		PrintToTeam(3, 0, "%t", "phrase3", tank, target);
	else
		PrintToTeam(3, 0, "%t", "phrase14", tank, target, g_iPassedCount[tank] + 1, g_iCvarPassedCount);

	bool isOnFire = IsOnFire(tank);
	float burnLeft = isOnFire ? GetBurnTimeLeft(tank) : 0.0; // read before the swap moves the Tank

	if (g_bIsFinale || !g_bCvarQuickPass){
		if (IsMustIgnite(isOnFire))
			g_fBurnEnd[tank] = GetGameTime() + GetBurnTimeLeft(tank);

		if (!g_bCvarReplace && IsReplaceableSI(target))
			ForcePlayerSuicide(target);

		for (int i = 1; i <= MaxClients; i++)
			if (i != target && IsInfected(i) && !IsFakeClient(i))
				L4D2Direct_SetTankTickets(i, 0);

		L4D2Direct_SetTankTickets(target, 10000);
		SetPassCount(tank, true);
		L4D2Direct_TryOfferingTankBot(tank, false);
	}
	else {
		if (IsReplaceableSI(target)){

			if (g_bCvarReplace)
				L4D_ReplaceWithBot(target);

			ForcePlayerSuicide(target);
		}
		// left4dhooks bugfix
		float vPos[3], vAng[3];
		GetClientAbsOrigin(tank, vPos);
		GetClientAbsAngles(tank, vAng);
		TeleportEntity(target, vPos, vAng, NULL_VECTOR);

		SetPassCount(tank);
		L4D_ReplaceTank(tank, target);

		if (IsMustIgnite(isOnFire) && burnLeft > 0.0)
			IgniteEntity(target, burnLeft);
	}

	PrintDebug("TankPass(menu/admin): tank=%d target=%d admin=%d passCount now=%d/%d", tank, target, admin, g_iPassedCount[tank], g_iCvarPassedCount);

	Call_StartForward(g_fwdOnTankPass);
	Call_PushCell(tank);
	Call_PushCell(target);
	Call_Finish();

	// restore guard to whatever it was before
	g_bForcingPass = bWasForcing;
}

void TakeOverTank(int admin, int target)
{
	int tank = GetTankBot();

	if (tank && IsValidTarget(target)){
		int currentHealth = GetEntProp(tank, Prop_Data, "m_iHealth");
		// read before the takeover: the bot inherited the count when the last holder lost the Tank
		int passCount = g_iPassedCount[tank];

		L4D_TakeOverZombieBot(target, tank);

		if (g_iCvarPassedCount && passCount >= g_iCvarPassedCount){
			// pass limit already reached for this Tank: keep it, so the next frustration goes to AI
			// (l4d_tank_pass_takeover would otherwise re-enable a pass to another player)
			g_iPassedCount[target] = passCount;
			L4D2Direct_SetTankPassedCount(2);
			PrintDebug("TakeOverTank: target=%d took Tank bot=%d with passes exhausted (%d/%d). nativePassed=2 -> next frustration goes to AI.", target, tank, passCount, g_iCvarPassedCount);
		}
		else {
			L4D2Direct_SetTankPassedCount(g_iTakeOverPassedCount);
			PrintDebug("TakeOverTank: target=%d took Tank bot=%d (count %d/%d). nativePassed=%d (l4d_tank_pass_takeover).", target, tank, passCount, g_iCvarPassedCount, g_iTakeOverPassedCount);
		}

		SetEntProp(target, Prop_Data, "m_iHealth", currentHealth);
		SetEntProp(target, Prop_Send, "m_iHealth", currentHealth);
	}
	else
		PrintToChat(admin, "%t", "Player no longer available");
}

void SetPassCount(int tank, bool offer = false)
{
	int count = (g_iPassedCount[tank] + 1) >= g_iCvarPassedCount ? 2 : 1;
	if (offer) count--;
	L4D2Direct_SetTankPassedCount(count);
}

void TransferPass(int tank, int newtank, bool count = true)
{
	// during a frustration pass the count is applied once by FinishFrustrationPass;
	// skip the native-event increment to avoid double counting.
	if (count && g_bFrustrationPass)
	{
		PrintDebug("TransferPass: guard active, skip increment tank=%d newtank=%d", tank, newtank);
		count = false;
	}

	if (count)
		g_iPassedCount[tank]++;

	if (g_iPassedCount[tank] > g_iCvarPassedCount)
		g_iPassedCount[tank] = g_iCvarPassedCount;

	g_iPassedCount[newtank] = g_iPassedCount[tank];

	PrintDebug("TransferPass: tank=%d -> newtank=%d counted=%d finalCount=%d/%d", tank, newtank, count, g_iPassedCount[newtank], g_iCvarPassedCount);

	if (IsClientAndInGame(newtank) && !IsFakeClient(newtank)){
		MarkHadTank(newtank);

		// the frustration window ended and a human now holds the Tank
		if (g_bFrustrationPass)
			FinishFrustrationPass(newtank);

		if (g_iCvarPassedCount)
			ArmNativeCounter(newtank);
	}

	ResetPassData(tank);
}

void ResetPassData(int client)
{
	g_iPassedCount[client] = 0;
	g_fBurnEnd[client] = 0.0;
}

void ExecCmd(int client)
{
	if (g_sCvarCmd[0] && GetClientMenu(client) == MenuSource_Normal)
		FakeClientCommand(client, g_sCvarCmd);
}

int GetTank()
{
	for (int i = 1; i <= MaxClients; i++){
		if (IsValidTank(i))
			return i;
	}
	return 0;
}

int GetTankCount()
{
	int count;
	for (int i = 1; i <= MaxClients; i++){
		if (IsValidTank(i))
			count++;
	}
	return count;
}

int GetTankBot()
{
	for (int i = 1; i <= MaxClients; i++){
		if (IsValidTankBot(i))
			return i;
	}
	return 0;
}

bool ValidateOffer(int validate = Validate_Default, int tank, int target = 0, int admin = 0)
{
	bool hasTarget = validate == Validate_SkipTarget ? true : IsValidTarget(target);
	bool hasTank = IsValidTank(tank);
	int client = admin ? admin : tank;

	if (!hasTank){
		if (IsClientAndInGame(client))
			CPrintToChat(client, "%t", "phrase7");
		if (validate == Validate_NotiyfyTarget && hasTarget)
			CPrintToChat(target, "%t", "phrase7");
		return false;
	}
	if (GetTankCount() > 1)
	{
		CPrintToChat(client, "%t", "phrase7");
		return false;
	}
	if (!IsAllowToPass(tank)){
		if (hasTank){
			if (g_iCvarPassedCount == 1)
				CPrintToChat(client, "%t", "phrase2");
			else
				CPrintToChat(client, "%t", "phrase13", g_iPassedCount[tank], g_iCvarPassedCount);
		}
		if (validate == Validate_NotiyfyTarget && hasTarget){
			if (g_iCvarPassedCount == 1)
				CPrintToChat(client, "%t", "phrase2");
			else
				CPrintToChat(client, "%t", "phrase13", g_iPassedCount[tank], g_iCvarPassedCount);
		}
		return false;
	}
	if (!hasTarget){
		CPrintToChat(client, "%t", "Player no longer available");
		return false;
	}
	if (g_bCvarFire && IsOnFire(tank)){
		CPrintToChat(client, "%t", "phrase8");
		if (validate == Validate_NotiyfyTarget)
			CPrintToChat(target, "%t", "phrase8");
		return false;
	}
	if (g_bCvarDamage && GetClientHealth(tank) != g_iCvarTankHealth){
		CPrintToChat(client, "%t", "phrase11");
		if (validate == Validate_NotiyfyTarget)
			CPrintToChat(target, "%t", "phrase11");
		return false;
	}
	return true;
}
/*
|--------------------------------------------------------------------------
| CONDITION
|--------------------------------------------------------------------------
*/
bool IsMustIgnite(bool ignited)
{
	return ignited && !g_bCvarFire && !g_bCvarExtinguish;
}

bool IsAllowToPass(int tank)
{
	return g_iPassedCount[tank] < g_iCvarPassedCount;
}

bool IsReplaceableTank(int client, int bot)
{
	return IsClient(client) && IsClient(bot) && IsTank(client) && IsTank(bot);
}

bool IsReplaceableSI(int client)
{
	return IsPlayerAlive(client) && !L4D_IsPlayerGhost(client);
}

bool IsValidTarget(int target)
{
	return IsValid(target) && (!IsPlayerTank(target) || !IsPlayerAlive(target));
}

bool IsValidTank(int tank)
{
	return IsValid(tank) && IsAliveTank(tank);
}

bool IsValidTankBot(int tank)
{
	return IsInfected(tank) && IsFakeClient(tank) && IsAliveTank(tank);
}

bool IsAliveTank(int tank)
{
	return IsClientAndInGame(tank) && IsTank(tank) && IsPlayerAlive(tank);
}

bool IsTank(int tank)
{
	return IsPlayerTank(tank) && !L4D_IsPlayerIncapacitated(tank);
}

bool IsValid(int client)
{
	return IsInfectedAndInGame(client) && !IsFakeClient(client);
}
/*
|--------------------------------------------------------------------------
| CVARS
|--------------------------------------------------------------------------
*/
public void OnCvarChange_Exec(ConVar convar, const char[] oldValue, const char[] newValue)
{
	if (!StrEqual(oldValue, newValue))
		convar.GetString(g_sCvarCmd, sizeof(g_sCvarCmd));
}

public void OnCvarChange_Replace(ConVar convar, const char[] oldValue, const char[] newValue)
{
	if (!StrEqual(oldValue, newValue))
		g_bCvarReplace = convar.BoolValue;
}

public void OnCvarChange_Damage(ConVar convar, const char[] oldValue, const char[] newValue)
{
	if (!StrEqual(oldValue, newValue))
		g_bCvarDamage = convar.BoolValue;
}

public void OnCvarChange_Fire(ConVar convar, const char[] oldValue, const char[] newValue)
{
	if (!StrEqual(oldValue, newValue))
		g_bCvarFire = convar.BoolValue;
}

public void OnCvarChange_Extinguish(ConVar convar, const char[] oldValue, const char[] newValue)
{
	if (!StrEqual(oldValue, newValue))
		g_bCvarExtinguish = convar.BoolValue;
}

public void OnCvarChange_TakeOver(ConVar convar, const char[] oldValue, const char[] newValue)
{
	if (!StrEqual(oldValue, newValue))
		g_iTakeOverPassedCount = convar.IntValue;
}

public void OnCvarChange_TankHealth(ConVar convar, const char[] oldValue, const char[] newValue)
{
	if (!StrEqual(oldValue, newValue))
		g_iCvarTankHealth = CalcTankHealth();
}

int CalcTankHealth()
{
	return RoundToNearest(g_hCvarTankHealth.FloatValue * (g_hCvarTankBonusHealth ? g_hCvarTankBonusHealth.FloatValue : 1.5));
}

public void OnCvarChange_Notify(ConVar convar, const char[] oldValue, const char[] newValue)
{
	if (!StrEqual(oldValue, newValue))
		g_bCvarNotify = convar.BoolValue;
}

public void OnCvarChange_QuickPass(ConVar convar, const char[] oldValue, const char[] newValue)
{
	if (!StrEqual(oldValue, newValue))
		g_bCvarQuickPass = convar.BoolValue;
}

public void OnCvarChange_Menu(ConVar convar, const char[] oldValue, const char[] newValue)
{
	if (!StrEqual(oldValue, newValue))
		g_bCvarMenu = convar.BoolValue;
}

public void OnCvarChange_PassCount(ConVar convar, const char[] oldValue, const char[] newValue)
{
	if (!StrEqual(oldValue, newValue))
		g_iCvarPassedCount = convar.IntValue;
}

public void OnCvarChange_Confirm(ConVar convar, const char[] oldValue, const char[] newValue)
{
	if (!StrEqual(oldValue, newValue))
		g_bCvarConfirm = convar.BoolValue;
}

bool IsInfectedAndInGame(int client)
{
	return IsClient(client) && IsInfected(client);
}


bool IsClient(int client)
{
	return client > 0 && client <= MaxClients;
}

bool IsInfected(int client)
{
	return IsClientInGame(client) && GetClientTeam(client) == 3;
}

bool IsClientAndInGame(int client)
{
	return IsClient(client) && IsClientInGame(client);
}

bool IsPlayerTank(int client)
{
	return GetEntProp(client, Prop_Send, "m_zombieClass") == ZC_TANK;
}

void PrintToTeam(int team, int msgType, const char[] text, any ...)
{
	bool bTrans = StrContains(text, "%t") != -1;

	char sTemp[256];
	for (int i = 1; i <= MaxClients; i++){

		if (IsClientInGame(i) && GetClientTeam(i) == team && !IsFakeClient(i)){

			if (bTrans)
				SetGlobalTransTarget(i);

			VFormat(sTemp, sizeof(sTemp), text, 4);

			switch (msgType){

				case 0:
					CPrintToChat(i, sTemp);
				case 1:
					PrintHintText(i, sTemp);
				case 2:
					PrintCenterText(i, sTemp);
			}
		}
	}
}

bool IsOnFire(int entity)
{
	return (GetEntityFlags(entity) & FL_ONFIRE) == FL_ONFIRE;
}

// Seconds left on the Tank's current fire, so the new Tank burns only as long as the old one would
// (incendiary ammo burns a few seconds, a molotov much longer).
float GetBurnTimeLeft(int client)
{
	int flame = GetEntPropEnt(client, Prop_Send, "m_hEffectEntity");
	if (flame > MaxClients && IsValidEntity(flame) && HasEntProp(flame, Prop_Data, "m_flLifetime"))
	{
		char sClass[16];
		GetEntityClassname(flame, sClass, sizeof(sClass));
		if (StrEqual(sClass, "entityflame"))
			return GetEntPropFloat(flame, Prop_Data, "m_flLifetime") - GetGameTime();
	}
	// shortcut: flame lifetime not readable, keep the old fixed duration; revisit if a fire source turns up with no entityflame
	return IGNITE_TIME;
}
