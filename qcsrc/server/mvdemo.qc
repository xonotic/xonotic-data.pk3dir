#include "mvdemo.qh"

#include <common/mapobjects/defs.qh>
#include <common/mapobjects/subs.qh>
#include <common/minigames/sv_minigames.qh>
#include <common/mutators/mutator/buffs/sv_buffs.qh>
#include <common/mutators/mutator/itemstime/itemstime.qh>
#include <common/mutators/mutator/status_effects/status_effects.qh>
#include <common/mutators/mutator/waypoints/waypointsprites.qh>
#include <common/physics/movetypes/movetypes.qh>
#include <common/physics/player.qh>
#include <server/client.qh>
#include <server/command/common.qh>
#include <server/intermission.qh>
#include <server/teamplay.qh>
#include <server/utils.qh>
#include <server/world.qh>

void MVDemo_WorldInit()
{
	// calling an unimplemented builtin is a VM error: every #644/#645 call is guarded by this
	mvdemo_have_ext = checkextension("DP_SV_MVDEMO");
	mvdemo_have_tee = (mvdemo_have_ext && checkextension("DP_SV_MVDEMO_TEE"));
	if (mvdemo_have_ext)
		mvdemo_command("setmatchid", matchid);
}

bool MVDemo_SafePath(string f);
string MVDemo_URL(string f);
void MVDemo_AnnounceTo(entity cl);

void Inventory_MVStoreFor(entity player); // common/items/inventory.qh
entity Inventory_OwnedBy(entity player);
bool mvdemo_warned_recorder;
int mvdemo_warned_mvwrites;

// deferred stop: the engine closes the file at the end of this frame
void MVDemo_StopNow()
{
	mvdemo_stop_at = 0;
	if (MVDEMO_RECORDING && mvdemo_have_ext)
	{
		string closing = mvdemo_command("stop", "");
		if (closing != "")
			strcpy(mvdemo_closing, closing);
	}
}

// The match ended and every human left (or there never was one): the bots are about to be dropped
// and the map changes right away, before the MatchEnd tail elapsed. Close the file first, so it ends
// on the final scoreboard instead of a level emptied by disconnects. True: drop the bots next frame.
bool MVDemo_StopBeforeBotsLeave()
{
	if (!MVDEMO_RECORDING || !mvdemo_have_ext || !mvdemo_stop_at)
		return false;
	MVDemo_StopNow();
	return true;
}

void MVDemo_Frame()
{
	// MatchEnd tail elapsed
	if (mvdemo_stop_at && time >= mvdemo_stop_at)
		MVDemo_StopNow();
	// the engine resets the recorder global once the file is closed; a recording started right
	// after the stop (operator mvdemo_start) has another path
	if (mvdemo_closing != "" && (!MVDEMO_RECORDING || !mvdemo_have_ext || mvdemo_command("status", "") != mvdemo_closing))
	{
		// with a download URL (the server operator hosts sv_mvdemo_dir), tell the players where it is
		if (autocvar_sv_mvdemo_announce && mvdemo_have_ext && autocvar_sv_mvdemo_url != "")
		{
			// the name the closed file really got: another process may have taken the reserved name
			// (then it is <name>_rN.dem), and a failed move leaves it in sv_mvdemo_partdir (not announced)
			string url = MVDemo_URL(mvdemo_command("lastfile", ""));
			if (url != "")
			{
				strcpy(mvdemo_last_url, url);
				FOREACH_CLIENT(IS_REAL_CLIENT(it), MVDemo_AnnounceTo(it));
			}
		}
		strfree(mvdemo_closing);
	}

	// recorder delta bases of the inventories, created here and in Inventory_new rather than inside
	// the recorder's SendEntity pass (spawn() there can grow the edict array mid-pass)
	if (MVDEMO_RECORDING)
	{
		FOREACH_CLIENT(true, {
			Inventory_MVStoreFor(it);
			if (it.statuseffects && it.statuseffects.owner == it && it.statuseffects_store)
				StatusEffects_MVStore(it.statuseffects);
		});
	}

	// R is a non-client edict above maxclients; anything else breaks every IS_RECORDER() branch
	if (MVDEMO_RECORDING && !mvdemo_warned_recorder)
	if (IS_CLIENT(sv_mvdemo_recorder) || wasfreed(sv_mvdemo_recorder) || etof(sv_mvdemo_recorder) <= maxclients)
	{
		mvdemo_warned_recorder = true;
		LOG_SEVEREF("multiview demo recorder entity %d is not a valid recorder (client or freed edict)", etof(sv_mvdemo_recorder));
	}
	// inertness: MV writes while nothing is recorded can only come from a bug
	if (mvdemo_mvwrites_live > mvdemo_warned_mvwrites)
	{
		mvdemo_warned_mvwrites = mvdemo_mvwrites_live;
		LOG_SEVEREF("multiview demo: %d MV writes while not recording (mvdemo_mvwrites_live)", mvdemo_mvwrites_live);
	}
}

bool MVDemo_NotRecorder_Customize(entity this, entity client)
{
	return !IS_RECORDER(client);
}

// ---------------------------------------------------------------------------------------------
// Join state of the recorder

// first view of stock playback clients: plain field assignment, R is never linked into the world
void MVDemo_PlaceRecorder(entity r)
{
	entity spot = NULL;
	IL_EACH(g_observepoints, !spot, { spot = it; }); // no random(): that would change live play
	vector ofs = '0 0 0';
	if (!spot)
	{
		IL_EACH(g_spawnpoints, !spot, { spot = it; });
		ofs = autocvar_sv_player_viewoffset;
	}
	if (!spot)
		return;
	r.origin = spot.origin + ofs;
	r.angles = vec2(spot.angles);
}

void MVDemo_RecorderJoin(entity recorder, float iskeyframe)
{
	if (!recorder || recorder != sv_mvdemo_recorder)
		return;
	if (!iskeyframe)
	{
		++mvdemo_session; // new file: the recorder-only delta bases start empty
		MVDemo_PlaceRecorder(recorder);
		// first-person legacy entities created before the recording started (vehicle HUD models of
		// vehicles that were spawned or left before): hide them from R like new ones
		FOREACH_ENTITY(it.viewmodelforclient && !getcefc(it), {
			setcefc(it, MVDemo_NotRecorder_Customize);
		});
	}
	// global HUD stats (timelimit, game start time, movevars ticrate, ...); the engine reads R's stats right after
	GlobalStats_update(recorder);
	// ambient looping sounds, as ClientConnect sends them to a connecting client
	IL_EACH(g_initforplayer, it.init_for_player,
	{
		it.init_for_player(it, recorder);
	});
	// item respawn timers
	if (autocvar_sv_itemstime)
		Item_ItemsTime_SetTimesForPlayer(recorder);
	// gore setting, as FixClientCvars does; executed by every playback client, so nothing else is stuffed
	if (autocvar_sv_gentle)
	{
		MVDEMO_TO_RECORDER({
			WriteByte(MSG_ONE, SVC_STUFFTEXT);
			WriteString(MSG_ONE, "cl_cmd settemp cl_gentle 1\n");
		});
	}
}

// ---------------------------------------------------------------------------------------------
// MatchEnd: stop after a tail, announce the closed file

void MVDemo_MatchEnd()
{
	if (!MVDEMO_RECORDING || !mvdemo_have_ext)
		return;
	mvdemo_stop_at = time + bound(0, autocvar_sv_mvdemo_tail, max(0, autocvar_sv_mapchange_delay - 1));
}

// true if every character of s is in allowed
bool MVDemo_Charset(string s, string allowed)
{
	for (int i = 0, n = strlen(s); i < n; ++i)
		if (strstrofs(allowed, substring(s, i, 1), 0) < 0)
			return false;
	return true;
}

const string MVDEMO_ALNUM = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789";

// the demo directory with exactly one trailing slash
string MVDemo_DirPrefix()
{
	string dir = cvar_string("sv_mvdemo_dir");
	while (dir != "" && substring(dir, -1, 1) == "/")
		dir = substring(dir, 0, strlen(dir) - 1);
	return strcat(dir, "/");
}

// The path is spliced into a stuffcmd (and into an alias on the client): only a plain file
// directly in sv_mvdemo_dir with [A-Za-z0-9._-] characters, as the client checks too.
bool MVDemo_SafePathIn(string f, string prefix)
{
	int len = strlen(f), plen = strlen(prefix);
	if (len > 200 || plen <= 1 || len <= plen + 4)
		return false;
	if (substring(f, 0, plen) != prefix || substring(f, -4, 4) != ".dem")
		return false;
	if (strstrofs(f, "..", 0) >= 0)
		return false;
	string base = substring(f, plen, -1);
	return MVDemo_Charset(prefix, strcat(MVDEMO_ALNUM, "._-/")) && MVDemo_Charset(base, strcat(MVDEMO_ALNUM, "._-"));
}
bool MVDemo_SafePath(string f)
{
	return MVDemo_SafePathIn(f, MVDemo_DirPrefix());
}

bool MVDemo_SafeURL(string url)
{
	if (strlen(url) > 300)
		return false;
	if (substring(url, 0, 7) != "http://" && substring(url, 0, 8) != "https://")
		return false;
	return MVDemo_Charset(url, strcat(MVDEMO_ALNUM, "_.~:/?=&%-"));
}

// the download URL of a closed demo file; "" if the path or the URL is not safe to print
string MVDemo_URL(string f)
{
	if (!MVDemo_SafePath(f))
	{
		LOG_INFOF("multiview demo: not announcing \"%s\" (path outside sv_mvdemo_dir or with unsafe characters)", f);
		return "";
	}
	string url = strcat(autocvar_sv_mvdemo_url, substring(f, strlen(MVDemo_DirPrefix()), -1));
	if (!MVDemo_SafeURL(url))
	{
		LOG_INFOF("multiview demo: sv_mvdemo_url gives an unsafe URL \"%s\", not announcing it", url);
		return "";
	}
	return url;
}

void MVDemo_AnnounceTo(entity cl)
{
	MVDEMO_NOTEE({
		sprint(cl, sprintf("^2Match demo: ^7%s\n", mvdemo_last_url));
	});
}

void MVDemo_ClientConnect(entity this)
{
	if (intermission_running && mvdemo_last_url != "" && IS_REAL_CLIENT(this))
		MVDemo_AnnounceTo(this);
}

// ---------------------------------------------------------------------------------------------
// sv_cmd mvdemo_selftest (developer only): calls the viewer-dependent customize functions with a
// fake recorder and checks the recorder rules. On a stock engine the global is a plain QC global.
// A QC fault aborts the command (and the server), so reaching the summary line means "no fault".

// customize functions and SendEntity functions that return before writing for R
bool CL_Weaponentity_CustomizeEntityForClient(entity this, entity client);
bool Portal_Customize(entity this, entity client);
bool spawnpoint_customize(entity this, entity client);
bool minigame_CheckSend(entity this, entity client);
bool ons_CaptureShield_Customize(entity this, entity client);
bool ctf_CaptureShield_Customize(entity this, entity client);
bool ctf_Stalemate_Customize(entity this, entity client);
bool ctf_Return_Customize(entity this, entity client);
bool ctf_FlagBase_Customize(entity this, entity client);
bool AuxiliaryXhair_customize(entity this, entity client);
bool nb_Goal_Customize(entity this, entity client);
bool ball_customize(entity this, entity client);
bool buffs_BuffModel_Customize(entity this, entity client);
bool buff_Customize(entity this, entity client);
bool nade_customize(entity this, entity client);
bool WaypointSprite_Customize(entity this, entity client);
bool LOD_customize(entity this, entity client);
bool minigame_SendEntity(entity this, entity to, int sf);
bool wepent_customize(entity this, entity client);
bool Inventory_customize(entity this, entity client);
bool StatusEffects_customize(entity this, entity client);
bool WarpZone_Teleported_Send(entity this, entity to, int sf);
// waypointsprite_visible_for_player overrides
bool WaypointSprite_visible_for_player(entity this, entity player, entity view);
bool race_waypointsprite_visible_for_player(entity this, entity player, entity view);
bool assault_decreaser_sprite_visible(entity this, entity player, entity view);
bool tka_ballcarrier_waypointsprite_visible_for_player(entity this, entity player, entity view);
bool ka_ballcarrier_waypointsprite_visible_for_player(entity this, entity player, entity view);
bool kh_KeyCarrier_waypointsprite_visible_for_player(entity this, entity player, entity view);
bool kh_Key_waypointsprite_visible_for_player(entity this, entity player, entity view);
bool buff_Waypoint_visible_for_player(entity this, entity player, entity view);
bool lms_waypointsprite_visible_for_player(entity this, entity player, entity view);

int mvdemo_selftest_ok, mvdemo_selftest_fail;
void MVDemo_SelfTest_Check(string name, bool pass)
{
	if (pass)
		++mvdemo_selftest_ok;
	else
	{
		++mvdemo_selftest_fail;
		LOG_INFOF("MVSELFTEST FAIL %s", name);
	}
}

// fresh dummy entities; removed again at the end of the test
entity mvdemo_selftest_list[16];
int mvdemo_selftest_count;
entity MVDemo_SelfTest_Dummy()
{
	entity e = new_pure(mvdemo_selftest_dummy);
	if (mvdemo_selftest_count < 16)
		mvdemo_selftest_list[mvdemo_selftest_count++] = e;
	return e;
}

// fields that are declared in a .qc file are accessed by name
float MVDemo_SelfTest_FieldNum(string fld)
{
	for (int i = 0, n = numentityfields(); i < n; ++i)
		if (entityfieldname(i) == fld)
			return i;
	return -1;
}
void MVDemo_SelfTest_SetField(entity e, string fld, string val)
{
	float i = MVDemo_SelfTest_FieldNum(fld);
	if (i >= 0)
		putentityfieldstring(i, e, val);
}
float MVDemo_SelfTest_GetField(entity e, string fld)
{
	float i = MVDemo_SelfTest_FieldNum(fld);
	return (i >= 0) ? stof(getentityfieldstring(i, e)) : -1;
}

void MVDemo_SelfTest_Visible(string name, bool(entity this, entity player, entity view) f, entity wp, entity t)
{
	f(wp, t, t); // superset rule is applied by the caller (waypoint masks); only "no fault" here
	MVDemo_SelfTest_Check(name, true);
}

// waypoint customize function f called for R: superset, and the mask agrees with f for every player
void MVDemo_SelfTest_Waypoint(string name, bool(entity this, entity client) f, entity wp, entity t)
{
	setcefc(wp, f);
	bool pass = f(wp, t);
	FOREACH_CLIENT(true, {
		bool bit = boolean(wp.mvd_wp_vis[floor((etof(it) - 1) / 24)] & BIT((etof(it) - 1) % 24));
		if (bit != boolean(f(wp, it)))
			pass = false;
	});
	setcefc(wp, func_null);
	MVDemo_SelfTest_Check(name, pass);
}

bool MVDemo_SafePathIn(string f, string prefix);
bool MVDemo_SafeURL(string url);

void MVDemo_SelfTest()
{
	if (MVDEMO_RECORDING)
	{
		LOG_INFO("mvdemo_selftest: refused while a multiview demo is being recorded");
		return;
	}
	mvdemo_selftest_ok = mvdemo_selftest_fail = 0;
	mvdemo_selftest_count = 0;
	int live_before = mvdemo_mvwrites_live;

	entity t = MVDemo_SelfTest_Dummy();   // the fake recorder
	entity o = MVDemo_SelfTest_Dummy();   // some owner (not a client)
	entity e = MVDemo_SelfTest_Dummy();   // the entity under test, fields reset per case
	sv_mvdemo_recorder = t;

	MVDemo_SelfTest_Check("IS_RECORDER", IS_RECORDER(t) && !IS_RECORDER(o) && !IS_RECORDER(NULL) && MVDEMO_RECORDING);

	// hide from R
	MVDemo_SelfTest_Check("MVDemo_NotRecorder_Customize", !MVDemo_NotRecorder_Customize(e, t) && MVDemo_NotRecorder_Customize(e, o));
	e.owner = o;
	MVDemo_SelfTest_Check("CL_Weaponentity_CustomizeEntityForClient", !CL_Weaponentity_CustomizeEntityForClient(e, t));
	e.owner = o; o.minigame_players = NULL;
	MVDemo_SelfTest_Check("minigame_CheckSend", !minigame_CheckSend(e, t));
	MVDemo_SelfTest_Check("ons_CaptureShield_Customize", !ons_CaptureShield_Customize(e, t));
	MVDemo_SelfTest_Check("ctf_CaptureShield_Customize", !ctf_CaptureShield_Customize(e, t));
	MVDemo_SelfTest_Check("AuxiliaryXhair_customize", !AuxiliaryXhair_customize(e, t));
	MVDemo_SelfTest_Check("minigame_SendEntity", !minigame_SendEntity(e, t, 0));
	MVDemo_SelfTest_Check("WarpZone_Teleported_Send", !WarpZone_Teleported_Send(e, t, 0));

	// superset / neutral third-person variant
	e.aiment = o; MVDemo_SelfTest_SetField(e, "savemodelindex", "7"); e.modelindex = 0;
	MVDemo_SelfTest_Check("Portal_Customize", Portal_Customize(e, t) && e.modelindex == MVDemo_SelfTest_GetField(e, "savemodelindex") && e.modelindex == 7);
	e.modelindex = 0; e.aiment = NULL;
	MVDemo_SelfTest_Check("wepent_customize", wepent_customize(e, t));
	// per-player objects: only those a connected client owns (else the recorder must get a remove)
	e.owner = o;
	entity pc = NULL, sc = NULL;
	FOREACH_CLIENT(!pc && Inventory_OwnedBy(it), { pc = it; });
	FOREACH_CLIENT(!sc && it.statuseffects && it.statuseffects.owner == it && it.statuseffects_store, { sc = it; });
	MVDemo_SelfTest_Check("Inventory_customize", !Inventory_customize(e, t) && (!pc || Inventory_customize(Inventory_OwnedBy(pc), t)));
	MVDemo_SelfTest_Check("StatusEffects_customize", !StatusEffects_customize(e, t) && (!sc || StatusEffects_customize(sc.statuseffects, t)));
	e.owner = NULL;
	e.active = ACTIVE_ACTIVE;
	MVDemo_SelfTest_Check("spawnpoint_customize", spawnpoint_customize(e, t));
	e.owner = o; e.scale = 5; e.effects = EF_FLAME;
	MVDemo_SelfTest_Check("ball_customize", ball_customize(e, t) && e.scale == 1 && !(e.effects & EF_FLAME));
	e.effects = 0; e.scale = 0;
	e.owner = o; o.statuseffects = NULL;
	MVDemo_SelfTest_Check("buffs_BuffModel_Customize", !buffs_BuffModel_Customize(e, t)); // owner holds no buff
	e.buff_active = true; e.buffdef = o; e.team_forced = NUM_TEAM_1; e.alpha = 0;
	MVDemo_SelfTest_Check("buff_Customize", buff_Customize(e, t) && e.alpha == 1);
	e.buff_active = false; e.buffdef = NULL; e.team_forced = 0; e.alpha = 0; e.effects = 0;
	e.exteriormodeltoclient = o; e.traileffectnum = 1; e.alpha = -1;
	MVDemo_SelfTest_Check("nade_customize", nade_customize(e, t) && e.alpha == 1);
	e.exteriormodeltoclient = NULL; e.traileffectnum = 0; e.alpha = 0;
	if (!autocvar_loddebug)
	{
		e.lodmodelindex0 = 3; e.lodmodelindex1 = 4; e.lodmodelindex2 = 5; e.modelindex = 5;
		e.loddistance1 = 1; e.loddistance2 = 2;
		MVDemo_SelfTest_Check("LOD_customize", LOD_customize(e, t) && e.modelindex == 3);
		e.modelindex = 0;
	}

	// waypoint customize functions: per-player visibility masks
	e.owner = o; e.waypointsprite_visible_for_player = WaypointSprite_visible_for_player;
	MVDemo_SelfTest_Waypoint("ctf_Stalemate_Customize", ctf_Stalemate_Customize, e, t);
	MVDemo_SelfTest_Waypoint("ctf_Return_Customize", ctf_Return_Customize, e, t);
	MVDemo_SelfTest_Waypoint("ctf_FlagBase_Customize", ctf_FlagBase_Customize, e, t);
	MVDemo_SelfTest_Waypoint("nb_Goal_Customize", nb_Goal_Customize, e, t);
	MVDemo_SelfTest_Waypoint("WaypointSprite_Customize", WaypointSprite_Customize, e, t);
	e.team = NUM_TEAM_1; e.rule = SPRITERULE_DEFAULT; // team waypoint: the mask differs per player
	MVDemo_SelfTest_Waypoint("WaypointSprite_Customize team", WaypointSprite_Customize, e, t);
	e.team = 0;
	FOREACH_CLIENT(true, { e.enemy = it; break; }); // personal waypoint of one player
	MVDemo_SelfTest_Waypoint("WaypointSprite_Customize personal", WaypointSprite_Customize, e, t);
	e.enemy = NULL;
	e.SendFlags = 0;
	MVDemo_SelfTest_SetField(e, "assault_decreaser", ftos(etof(o)));
	MVDemo_SelfTest_Visible("WaypointSprite_visible_for_player", WaypointSprite_visible_for_player, e, t);
	MVDemo_SelfTest_Visible("race_waypointsprite_visible_for_player", race_waypointsprite_visible_for_player, e, t);
	MVDemo_SelfTest_Visible("assault_decreaser_sprite_visible", assault_decreaser_sprite_visible, e, t);
	MVDemo_SelfTest_Visible("tka_ballcarrier_waypointsprite_visible_for_player", tka_ballcarrier_waypointsprite_visible_for_player, e, t);
	MVDemo_SelfTest_Visible("ka_ballcarrier_waypointsprite_visible_for_player", ka_ballcarrier_waypointsprite_visible_for_player, e, t);
	MVDemo_SelfTest_Visible("kh_KeyCarrier_waypointsprite_visible_for_player", kh_KeyCarrier_waypointsprite_visible_for_player, e, t);
	MVDemo_SelfTest_Visible("kh_Key_waypointsprite_visible_for_player", kh_Key_waypointsprite_visible_for_player, e, t);
	MVDemo_SelfTest_Visible("buff_Waypoint_visible_for_player", buff_Waypoint_visible_for_player, e, t);
	MVDemo_SelfTest_Visible("lms_waypointsprite_visible_for_player", lms_waypointsprite_visible_for_player, e, t);

	// join state; MVDemo_RecorderJoin itself writes to R, which a stock engine
	// would broadcast, so only its parts without network writes are called here
	int session_before = mvdemo_session;
	MVDemo_RecorderJoin(o, 0);
	MVDemo_SelfTest_Check("MVDemo_RecorderJoin ignores other entities", mvdemo_session == session_before);
	GlobalStats_update(t);
	MVDemo_SelfTest_Check("GlobalStats_update(R)", STAT(MOVEVARS_TICRATE, t) == autocvar_sys_ticrate && STAT(MOVEVARS_TICRATE, t) > 0
		&& STAT(TIMELIMIT, t) == autocvar_timelimit);
	t.origin = '0 0 0'; t.angles = '0 0 0';
	MVDemo_PlaceRecorder(t);
	bool placed = false, spots = false;
	IL_EACH(g_observepoints, true, { spots = true; if (t.origin == it.origin) placed = true; });
	IL_EACH(g_spawnpoints, true, { spots = true; if (t.origin == it.origin + autocvar_sv_player_viewoffset) placed = true; });
	MVDemo_SelfTest_Check("MVDemo_PlaceRecorder", (placed || !spots) && t.angles.z == 0 && !t.modelindex && !t.solid);

	// announce path and URL checks (they are spliced into a stuffcmd)
	string d = "demos/mv/";
	string x200 = "";
	for (int i = 0; i < 20; ++i)
		x200 = strcat(x200, "xxxxxxxxxx");
	MVDemo_SelfTest_Check("MVDemo_SafePath", MVDemo_SafePathIn("demos/mv/2026-12-16_12-00-00_dance_a1-B2.c.dem", d)
		&& !MVDemo_SafePathIn("demos/mv/../x.dem", d) && !MVDemo_SafePathIn("demos/mv/sub/x.dem", d)
		&& !MVDemo_SafePathIn("demos/mv/x.cfg", d) && !MVDemo_SafePathIn("demos/other.dem", d)
		&& !MVDemo_SafePathIn("demos/mv/a;b.dem", d) && !MVDemo_SafePathIn("demos/mv/a b.dem", d)
		&& !MVDemo_SafePathIn("demos/mv/a\"b.dem", d) && !MVDemo_SafePathIn("demos/mv/a$b.dem", d)
		&& !MVDemo_SafePathIn("demos/mv/a\nb.dem", d) && !MVDemo_SafePathIn("demos/mv/.dem", d)
		&& !MVDemo_SafePathIn("x.dem", "/") && !MVDemo_SafePathIn("demos/mv/x.dem", "demos/m;v/")
		&& !MVDemo_SafePathIn(strcat("demos/mv/", x200, ".dem"), d));
	MVDemo_SelfTest_Check("MVDemo_SafeURL", MVDemo_SafeURL("https://example.org/mv/x_1-2.dem?a=b&c=%20~")
		&& MVDemo_SafeURL("http://example.org/x.dem") && !MVDemo_SafeURL("ftp://example.org/x.dem")
		&& !MVDemo_SafeURL("http://a b/x.dem") && !MVDemo_SafeURL("http://a;b/x.dem")
		&& !MVDemo_SafeURL("http://a/\"x.dem") && !MVDemo_SafeURL("http://a/$x.dem")
		&& !MVDemo_SafeURL(strcat("http://", x200, x200)));

	sv_mvdemo_recorder = NULL;
	MVDemo_SelfTest_Check("inertness counter", mvdemo_mvwrites_live == live_before);
	for (int i = 0; i < mvdemo_selftest_count; ++i)
		delete(mvdemo_selftest_list[i]);
	mvdemo_selftest_count = 0;
	LOG_INFOF("MVSELFTEST ok=%d fail=%d mvwrites_live=%d", mvdemo_selftest_ok, mvdemo_selftest_fail, mvdemo_mvwrites_live);
}

bool MVDemo_ServerCommand(int argc, string command)
{
	switch (strtolower(argv(0)))
	{
		case "mvdemo_selftest":
			if (autocvar_developer <= 0)
				LOG_INFO("mvdemo_selftest: requires developer 1");
			else
				MVDemo_SelfTest();
			return true;
	}
	return false;
}
