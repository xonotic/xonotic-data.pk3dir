#include "mvdemo.qh"

#include <client/demotimeline.qh>
#include <client/hud/hud.qh>
#include <client/hud/panel/centerprint.qh>
#include <client/hud/panel/chat.qh>
#include <client/hud/panel/demotimeline.qh>
#include <client/hud/panel/quickmenu.qh>
#include <common/minigames/cl_minigames_hud.qh>
#include <client/hud/panel/scoreboard.qh>
#include <client/main.qh>
#include <client/mvdemo_hud.qh>
#include <client/view.qh>
#include <common/ent_cs.qh>
#include <common/physics/player.qh>
#include <common/weapons/weapon.qh>
#include <common/weapons/weapon/hook.qh>
#include <common/teams.qh>
#include <lib/csqcmodel/cl_model.qh>
#include <lib/csqcmodel/cl_player.qh>

// Multiview demo playback, CSQC side. See client/mvdemo.qh.
//
// Engine contract (cvars, all survive the CSQC VM restart a seek causes):
//   cl_demo_multiview (RO)      1 while a multiview demo plays
//   cl_demo_pov (rw)            POV request (entnum, 0 = free camera), applied by the engine next frame
//   cl_demo_pov_active (RO)     POV the engine applied for this frame (stats/angles follow it)
//   cl_demo_pov_follow (rw)     engine fallback when the watched slot leaves: 1 next player, 0 free camera
//   cl_demo_pov_auto (rw)       engine picks the first player on fresh playback
//   cl_demo_mvslots (RO)        "entnum:generation:flags ..." of selectable slots
//   cl_demo_time/length/speed/paused/seeking/seektarget/keyframes/mvmatchid/skipstep
// Only Multiview_Frame() assigns mvd_pov; everything else only requests a POV by writing cl_demo_pov.

void MVD_FreecamMovement(); // input section below

// Realtime clock for UI timeouts. GETTIME_UPTIME (host.realtime) is used instead of GETTIME_REALTIME:
// it is relative to engine start (no float precision loss) and keeps advancing under
// sys_usenoclockbutbenchmark, where the OS clock used by GETTIME_REALTIME barely moves.
float MVD_Now()
{
	return gettime(GETTIME_UPTIME);
}

bool MVD_Detect()
{
	return isdemo() && cvar("cl_demo_multiview") >= 1;
}

bool MVD_SeekingNow()
{
	return MVD_Detect() && cvar("cl_demo_seeking") != 0;
}

// ---- "whose view is this?" ----

int View_POVEntnum()
{
	return mvd_active ? mvd_pov : player_localentnum;
}

entity View_POVEntity() // NULL in free camera; never indexes CSQCModel_players[-1]
{
	int e = View_POVEntnum();
	return (e > 0) ? CSQCModel_server2csqc(e - 1) : NULL;
}

int View_SelfSlot() // 0-based slot that counts as "me"
{
	if (!mvd_active) return player_localnum;
	if (mvd_pov > 0) return mvd_pov - 1;
	// free camera: an index that is valid for the 255-sized per-slot arrays but is not a client
	// (with exactly 255 slots it aliases the last slot, which is cosmetic only)
	return min(maxclients, MVD_NOSLOT_MAX);
}

// ---- test output ----

// on a stock engine (fallback, or a multiview stream before the fallback starts) the view entity is
// the recorder, not a player, and cl_demo_time does not exist
int MVD_TestPOV()
{
	return (!mvd_active && (mvd_fallback || mvd_stream)) ? 0 : View_POVEntnum();
}

float MVD_TestTime()
{
	return cvar_type("cl_demo_time") ? cvar("cl_demo_time") : time;
}

void MVD_TestEvent(string ev, string reason)
{
	if (autocvar_cl_mvdemo_test < 2) return;
	print(sprintf("MVTEV %s reason=%s pov=%d time=%.3f free=%d\n", ev, reason, MVD_TestPOV(), MVD_TestTime(), mvd_freecam));
}

void MVD_TestLine()
{
	if (!mvd_active)
	{
		print(sprintf("MVTEST mvactive=0 pov=%d time=%.3f\n", MVD_TestPOV(), MVD_TestTime()));
		return;
	}
	// builtins take at most 8 parameters, so the line is assembled from several sprintf calls
	vector o = mvd_last_vieworigin, a = mvd_last_viewangles;
	print(strcat(
		sprintf("MVTEST pov=%d time=%.3f speed=%g free=%d ", View_POVEntnum(), cvar("cl_demo_time"), cvar("cl_demo_speed"), mvd_freecam),
		sprintf("origin=%.1f,%.1f,%.1f ", o.x, o.y, o.z),
		sprintf("angles=%.1f,%.1f,%.1f ", a.x, a.y, a.z),
		sprintf("paused=%d seeking=%d health=%d team=%d ", mvd_paused, mvd_seeking, STAT(HEALTH), myteam),
		sprintf("slots=%d keyframes=%d mvactive=%d\n", mvd_slot_count, mvd_keyframe_count, mvd_active)));
}

// ---- slot table and selection ----

bool MVD_SlotPresent(int e) // engine-side truth, valid immediately after a VM restart
{
	return e >= 1 && e <= maxclients && e <= MVD_MAXSLOTS && mvd_slot_gen[e - 1] >= 0;
}

bool MVD_SlotEligible(int e) // for picking and cycling
{
	if (!MVD_SlotPresent(e)) return false;
	if (!playerslots[e - 1].gotscores) return false; // CSQC does not know them yet
	return entcs_GetSpecState(e - 1) == 0; // playing
}

bool MVD_SlotShouldLeave(int e)
{
	if (mvd_seeking || MVD_Now() < mvd_settle_until) return false; // data not settled
	if (!MVD_SlotPresent(e)) return true; // disconnect
	if (mvd_pov_gen >= 0 && mvd_slot_gen[e - 1] != mvd_pov_gen) return true; // slot reused
	if (!playerslots[e - 1].gotscores) return false; // unknown != left
	return entcs_GetSpecState(e - 1) != 0; // spectator / eliminated
}

string MVD_LeaveReason(int e) // for test output, mirrors MVD_SlotShouldLeave
{
	if (!MVD_SlotPresent(e)) return "disconnect";
	if (mvd_pov_gen >= 0 && mvd_slot_gen[e - 1] != mvd_pov_gen) return "reused";
	return "spectator";
}

// Ascending entnum with wrap (the order of the server's SpectateNext). Returns the first eligible
// entnum after base, base itself if it is the only eligible one, or 0 if nothing is eligible.
int MVD_CycleFrom(int base, int dir)
{
	int n = min(maxclients, MVD_MAXSLOTS);
	if (n <= 0) return 0;
	dir = (dir < 0) ? -1 : 1;
	int e = base;
	if (e < 1 || e > n) e = (dir > 0) ? 0 : n + 1;
	for (int i = 0; i < n; ++i)
	{
		e += dir;
		if (e > n) e = 1;
		else if (e < 1) e = n;
		if (e != base && MVD_SlotEligible(e))
			return e;
	}
	return MVD_SlotEligible(base) ? base : 0;
}

void MVD_SlotReset(int e)
{
	if (e < 1 || e > MVD_MAXSLOTS) return;
	// references to networked entities are only cleared, the engine owns them
	for (int s = 0; s < MAX_WEAPONSLOTS; ++s)
		mvd_hook[(e - 1) * MAX_WEAPONSLOTS + s] = NULL;
	MVD_SlotStoreReset(e); // owner-tagged data of the previous occupant (client/mvdemo_slots.qc)
}

int mvd_slot_gen_new[MVD_MAXSLOTS];
int mvd_slot_flags_new[MVD_MAXSLOTS];
void MVD_ParseSlots(string s)
{
	strcpy(mvd_slots_str_prev, s);
	for (int i = 0; i < MVD_MAXSLOTS; ++i)
	{
		mvd_slot_gen_new[i] = -1;
		mvd_slot_flags_new[i] = 0;
	}
	int n = tokenize_console(s);
	for (int i = 0; i < n; ++i)
	{
		string tok = argv(i);
		int p1 = strstrofs(tok, ":", 0);
		if (p1 <= 0) continue;
		int p2 = strstrofs(tok, ":", p1 + 1);
		if (p2 < 0) continue;
		int e = stof(substring(tok, 0, p1));
		int g = stof(substring(tok, p1 + 1, p2 - p1 - 1));
		int f = stof(substring(tok, p2 + 1, -1));
		if (e < 1 || e > MVD_MAXSLOTS || g < 0) continue;
		mvd_slot_gen_new[e - 1] = g;
		mvd_slot_flags_new[e - 1] = f;
	}
	mvd_slot_count = 0;
	for (int i = 0; i < MVD_MAXSLOTS; ++i)
	{
		int oldg = mvd_slot_gen[i], newg = mvd_slot_gen_new[i];
		mvd_slot_gen[i] = newg;
		mvd_slot_flags[i] = mvd_slot_flags_new[i];
		if (newg >= 0) ++mvd_slot_count;
		// the first parse after a VM restart (old = -1) is never a change; leaving is decided in Multiview_Frame
		if (oldg >= 0 && newg >= 0 && oldg != newg)
			MVD_SlotReset(i + 1);
	}
}

void MVD_ParseKeyframes(string s)
{
	strcpy(mvd_keyframes_str_prev, s);
	int n = tokenize_console(s);
	int step = max(1, ceil(n / MVD_MAX_KEYFRAMES));
	mvd_keyframe_count = 0;
	for (int i = 0; i < n && mvd_keyframe_count < MVD_MAX_KEYFRAMES; i += step)
		mvd_keyframe[mvd_keyframe_count++] = stof(argv(i));
}

void MVD_SetPOV(int e, string reason) // request only; Multiview_Frame applies it next frame
{
	if (!mvd_active) return;
	if (e > 0 && !MVD_SlotEligible(e)) return;
	mvd_autopick_pending = false;
	if (e > 0) mvd_last_pov = e;
	mvd_freecam_asked = (e <= 0 && reason != "leave");
	cvar_set("cl_demo_pov", itos(max(0, e)));
	MVD_TestEvent("pov", sprintf("%s target=%d", reason, max(0, e)));
}

// The next (dir +1) / previous (dir -1) row of the panel's player list (scoreboard order, wrapping),
// so that LMB/RMB move the highlight one row. A base that is not in the list (free camera, a player
// who just left) falls back to the entnum order of MVD_CycleFrom.
// The order as drawn in the last frame: score updates can re-sort the live list between that frame
// and the input event, and a click must move one row in the order that was on screen.
int mvd_snap_ent[255];
int mvd_snap_n;
int mvd_snap_frame = -10;
void Multiview_SnapshotList()
{
	if (!mvd_active) return;
	MVD_BuildList();
	for (int i = 0; i < mvd_list_n; ++i)
		mvd_snap_ent[i] = mvd_list_ent[i];
	mvd_snap_n = mvd_list_n;
	mvd_snap_frame = framecount;
}

int MVD_ListCycleFrom(int base, int dir)
{
	if (mvd_snap_frame < framecount - 1)
		Multiview_SnapshotList(); // no frame drawn recently (e.g. a console command right after a seek)
	dir = (dir < 0) ? -1 : 1;
	for (int i = 0; i < mvd_snap_n; ++i)
	{
		if (mvd_snap_ent[i] != base) continue;
		// skip a player who became ineligible since that frame
		for (int k = 1; k < mvd_snap_n; ++k)
		{
			int e = mvd_snap_ent[(i + k * dir + k * mvd_snap_n) % mvd_snap_n];
			if (MVD_SlotEligible(e)) return e;
		}
		return 0;
	}
	return MVD_CycleFrom(base, dir);
}

// next (dir +1) / previous (dir -1) player, based on the pending request so that two actions in
// one frame advance twice
void MVD_NextPrev(int dir, string reason)
{
	if (!mvd_active) return;
	int base = cvar("cl_demo_pov");
	if (base <= 0) base = mvd_last_pov;
	int n = MVD_ListCycleFrom(base, dir);
	if (n) MVD_SetPOV(n, reason);
}

void MVD_ToggleFreecam()
{
	if (!mvd_active) return;
	int pending = cvar("cl_demo_pov"); // not mvd_freecam: two presses in one frame must toggle twice
	if (pending == 0 && mvd_autopick_pending)
	{
		mvd_autopick_pending = false; // -> free camera (Multiview_Frame step 8)
		MVD_TestEvent("pov", "key target=0");
		return;
	}
	if (pending == 0)
	{
		int n = MVD_SlotEligible(mvd_last_pov) ? mvd_last_pov : MVD_CycleFrom(mvd_last_pov, +1);
		if (n) MVD_SetPOV(n, "key");
		else mvd_freecam_forced = false; // no eligible player: stay in free camera, now chosen (mouse look)
	}
	else
		MVD_SetPOV(0, "key");
}

// ---- seeking ----

void MVD_SeekAbs(float t)
{
	if (!mvd_active) return;
	t = bound(0, t, (mvd_length > 0) ? mvd_length : max(0, t));
	MVD_WriteState(); // safety net in case the engine restarts the VM before Shutdown() runs
	mvd_seek_local_target = t;
	mvd_seek_local_frame = framecount;
	mvd_seek_local_pending = true;
	localcmd(sprintf("\ndemo_seek %.3f\n", t));
	MVD_TestEvent("seek", sprintf("%.3f", t));
}

void MVD_Skip(int dir)
{
	if (!mvd_active) return;
	float base;
	if (mvd_seek_local_pending) base = mvd_seek_local_target; // issued, the engine may not have seen it yet
	else if (cvar("cl_demo_seeking")) base = cvar("cl_demo_seektarget");
	else base = cvar("cl_demo_time");
	MVD_SeekAbs(base + dir * max(1, cvar("cl_demo_skipstep")));
}

// ---- persistence across the seek VM restart ----

string MVD_MatchToken()
{
	string m = cvar_string("cl_demo_mvmatchid");
	if (m == "") return "-";
	m = strreplace(" ", "_", m);
	m = strreplace("\"", "_", m);
	return m;
}

// get_mi_min_max(1) traces across the whole map (about 40 ms on afterslime, half of CSQC_Init), and a
// seek restarts CSQC on the same map: the previous VM's results are reused, keyed by match, map name
// and world bounds. %.9g round-trips a float exactly.
string MVD_MiVec(vector v)
{
	return sprintf("%.9g %.9g %.9g", v.x, v.y, v.z);
}

string MVD_MiCacheKey(string shortname, vector mi, vector ma)
{
	return strcat("mi1 ", MVD_MatchToken(), " ", shortname, " ", strcat(MVD_MiVec(mi), " ", MVD_MiVec(ma), "|"));
}

bool MVD_MiCacheGet(string shortname, vector mi, vector ma)
{
	if (!MVD_SeekingNow()) return false;
	string key = MVD_MiCacheKey(shortname, mi, ma);
	string s = cvar_string("_cl_mvdemo_mi");
	if (substring(s, 0, strlen(key)) != key) return false;
	s = substring(s, strlen(key), -1);
	int sep = strstrofs(s, "|", 0);
	if (sep < 0) return false;
	mi_min = stov(substring(s, 0, sep));
	mi_max = stov(substring(s, sep + 1, -1));
	return true;
}

void MVD_MiCachePut(string shortname, vector mi, vector ma)
{
	if (!MVD_Detect()) return;
	registercvar("_cl_mvdemo_mi", "");
	cvar_set("_cl_mvdemo_mi", strcat(MVD_MiCacheKey(shortname, mi, ma), MVD_MiVec(mi_min), "|", MVD_MiVec(mi_max)));
}

// the held multiview keys and timeline keys, as one bitset (the timeline keys at the bits between the
// MVD_KB_* ones, see client/mvdemo.qh)
int MVD_KeysDown()
{
	int k = mvd_keys_down;
	for (int b = 1; b <= 9; ++b) // DEMOTL_KB_SPEEDUP .. DEMOTL_KB_PAUSE -> bits 4 .. 12
		if (demotl_keys_down & BIT(b))
			k |= BIT(b + 3);
	if (demotl_keys_down & DEMOTL_KB_TIMELINE) k |= BIT(16);
	if (demotl_keys_down & DEMOTL_KB_MOUSE1) k |= MVD_KB_MOUSE1;
	return k;
}

void MVD_SetKeysDown(int k)
{
	mvd_keys_down = k & MVD_KB_ALL;
	demotl_keys_down = 0;
	for (int b = 1; b <= 9; ++b)
		if (k & BIT(b + 3))
			demotl_keys_down |= BIT(b);
	if (k & BIT(16)) demotl_keys_down |= DEMOTL_KB_TIMELINE;
}

void MVD_WriteState()
{
	if (!mvd_active) return;
	vector o = mvd_last_vieworigin, a = mvd_last_viewangles;
	int hookbits = (calledhooks & HOOK_INTERMISSION) ? 1 : 0;
	string s = strcat(
		sprintf("mv1 %s %d %d %d ", MVD_MatchToken(), (mvd_freecam ? (mvd_freecam_forced ? 2 : 1) : 0), mvd_last_pov, (mvd_freecam ? -1 : mvd_pov_gen)),
		sprintf("%.2f %.2f %.2f ", o.x, o.y, o.z),
		sprintf("%.2f %.2f %.2f ", a.x, a.y, a.z),
		sprintf("%d %d %s", mvd_list_scroll, hookbits, ftos(mvd_saved_mousegrab)),
		// handled keys that are down across the VM restart (a skip key is usually
		// still down when its seek restarts the VM; its release must still be swallowed)
		sprintf(" %d", MVD_KeysDown()));
	cvar_set("_cl_mvdemo_state", s);
}

bool MVD_RestoreState()
{
	if (!cvar("cl_demo_seeking")) return false;
	string s = cvar_string("_cl_mvdemo_state");
	if (substring(s, 0, 4) != "mv1 ") return false;
	int ntok = tokenize_console(s);
	if (ntok != 14 && ntok != 15) return false;
	if (argv(1) != MVD_MatchToken()) return false;
	mvd_freecam = false;
	bool freecam = boolean(stof(argv(2)));
	mvd_freecam_forced = (stof(argv(2)) == 2);
	mvd_last_pov = bound(0, stof(argv(3)), MVD_MAXSLOTS);
	mvd_pov_gen = stof(argv(4));
	vector o = vec3(stof(argv(5)), stof(argv(6)), stof(argv(7)));
	vector a = vec3(stof(argv(8)), stof(argv(9)), stof(argv(10)));
	mvd_list_scroll = max(0, stof(argv(11)));
	int hookbits = stof(argv(12));
	mvd_saved_mousegrab = stof(argv(13));
	mvd_mousegrab_set = true;
	if (ntok == 15)
	{
		// the KEY load runs inside one engine frame and input is only dispatched between frames, so
		// the release of such a key arrives at this VM (if it were lost, the next press is taken as
		// a repeat and its release clears the bit)
		MVD_SetKeysDown(stof(argv(14)));
	}
	mvd_last_vieworigin = o;
	mvd_last_viewangles = a;
	mvd_have_lastview = true;
	if (freecam) MVD_FreecamEnter(o, a);
	if (hookbits & 1)
		calledhooks |= HOOK_INTERMISSION; // cl_hook_demointermission already fired in this playback
	return true;
}

// ---- POV switch ----

// Runs in Multiview_Frame before stats_get(). The parts that read stats (view height smoothing and
// hit sound counters) are deferred to Multiview_PostStats() through mvd_need_resync.
void MVD_OnPOVChange(int from, int to)
{
	SpectateeStatus_Set(to > 0 ? to : -1);
	entity v = View_POVEntity();
	if (v) v.csqcmodel_teleported = 1; // re-seed stair smoothing
	View_ResetPOVState(); // viewmodel effects, zoom, eventchase, view height smoothing
	mvd_need_resync = true;
	for (int s = 0; s < MAX_WEAPONSLOTS; ++s)
		viewmodels[s].hook = (to > 0 && to <= MVD_MAXSLOTS) ? mvd_hook[(to - 1) * MAX_WEAPONSLOTS + s] : NULL;
	centerprint_KillAll(); // private centerprints of the previous POV must not linger
}

// enter the free camera at the last rendered camera pose
void MVD_FreecamEnterLast()
{
	if (mvd_have_lastview)
		MVD_FreecamEnter(mvd_last_vieworigin, mvd_last_viewangles);
	else
		MVD_FreecamEnter(view_origin, view_angles);
}

// ---- mouse grab ----

void MVD_SetMouseGrab(float want)
{
	if (want == mvd_mousegrab_cur) return;
	mvd_mousegrab_cur = want;
	cvar_set("cl_demo_mousegrab", ftos(want));
}

void MVD_RestoreMouseGrab()
{
	if (mvd_mousegrab_cur >= 0 && mvd_mousegrab_set)
		cvar_set("cl_demo_mousegrab", ftos(mvd_saved_mousegrab));
	mvd_mousegrab_cur = -1;
}

// ---- lifecycle ----

void MVD_ResetSlotTable()
{
	for (int i = 0; i < MVD_MAXSLOTS; ++i)
	{
		mvd_slot_gen[i] = -1;
		mvd_slot_flags[i] = 0;
	}
	mvd_slot_count = 0;
	strfree(mvd_slots_str_prev);
	mvd_keyframe_count = 0;
	strfree(mvd_keyframes_str_prev);
}

void MVD_ResetInput()
{
	mvd_held_count = 0;
	mvd_keys_down = 0;
	mvd_row_count = 0;
	mvd_list_rows_total = mvd_list_rows_visible = 0;
	mvd_list_scroll_pov = 0;
	mvd_hover_row = -1;
}

// Becoming active: from Multiview_Init, or later if cl_demo_multiview appears during playback.
void MVD_Activate()
{
	registercvar("_cl_mvdemo_state", "");
	mvd_was_active = true;
	mvd_pov = 0;
	mvd_pov_gen = -1;
	mvd_mousegrab_cur = -1;
	mvd_init_time = MVD_Now();
	if (mvd_fallback)
	{
		// stock-engine fallback was running (cannot normally happen; the engine cvar appeared late)
		mvd_fallback = false;
		if (mvd_freecam) MVD_FreecamLeave();
	}
	bool restored = MVD_RestoreState();
	MVD_EventsStart(); // the timeline events stored in the demo
	if (!restored)
	{
		mvd_autopick_pending = true;
		mvd_freecam = false;
		cvar_set("cl_demo_pov", "0");
	}
	if (!mvd_mousegrab_set)
	{
		mvd_saved_mousegrab = cvar("cl_demo_mousegrab");
		mvd_mousegrab_set = true;
	}
	mvd_settle_until = MVD_Now() + 0.5;
	mvd_need_resync = true;
	view_zoom_snap = true; // a seek restarts the VM with current_viewzoom 1: no zoom animation from there
	mvd_pov_prev = bound(0, cvar("cl_demo_pov_active"), min(maxclients, MVD_MAXSLOTS));
	// the saved generation belongs to the saved POV; if the engine shows another one, it is unknown
	// (step 5 takes it from the slot table)
	mvd_restore_lost_pov = 0;
	mvd_leave_from = 0;
	if (restored && mvd_pov_prev != mvd_last_pov)
	{
		if (!mvd_freecam && mvd_last_pov > 0)
		{
			// the engine dropped the POV during the seek (absent or reused at the target): MVTEV leave
			// once the slot table is known (Multiview_Frame step 5)
			mvd_restore_lost_pov = mvd_last_pov;
			mvd_restore_lost_gen = mvd_pov_gen;
		}
		mvd_pov_gen = -1;
	}
	// readers that run before the first Multiview_Frame (the keyframe after a seek's VM restart)
	// filter owner data and notifications for the POV the engine is showing
	mvd_pov = mvd_pov_prev;
	mvd_seeking_prev = boolean(cvar("cl_demo_seeking"));
	mvd_speed_prev = cvar("cl_demo_speed");
	mvd_paused_prev = boolean(cvar("cl_demo_paused"));
	cvar_set("cl_demo_pov_follow", ftos(autocvar_cl_mvdemo_follow_on_leave));
	MVD_TestEvent((restored ? "restore" : "init"), (restored ? "seek" : "fresh"));
}

void Multiview_Init()
{
	mvd_pov = 0;
	mvd_pov_prev = 0;
	mvd_pov_gen = -1;
	mvd_mousegrab_cur = -1;
	MVD_ResetSlotTable();
	MVD_ResetInput();
	mvd_active = MVD_Detect();
	mvd_was_active = false;
	if (!mvd_active) return;
	MVD_Activate();
}

// multiview playback ended without a VM restart, or the VM shuts down outside a seek
void MVD_Leave()
{
	MVD_EventsReset();
	MVD_RestoreMouseGrab();
	// must run before the body of Shutdown(): it restores chase_active whenever camera_active is set
	if (mvd_freecam) MVD_FreecamLeave();
	cvar_set("_cl_mvdemo_state", "");
	mvd_was_active = false;
	mvd_autopick_pending = false;
	mvd_mousegrab_set = false;
	mvd_pov = mvd_pov_prev = 0;
	mvd_pov_gen = -1;
	MVD_ResetSlotTable();
	MVD_ResetInput();
	if (spectatee_status != mvd_base_spectatee_status)
		SpectateeStatus_Set(mvd_base_spectatee_status); // back to what the recorder stream says
	Multiview_ApplyPOV(0); // no player's private HUD data without a POV (mvd_active is already false)
	MVD_TestEvent("leave", "end");
}

void MVD_FallbackLeave()
{
	mvd_fallback = false;
	MVD_RestoreMouseGrab();
	if (mvd_freecam) MVD_FreecamLeave();
	mvd_mousegrab_set = false;
}

void Multiview_Shutdown()
{
	if (mvd_active && cvar("cl_demo_seeking"))
	{
		MVD_WriteState();
		if (mvd_freecam) MVD_FreecamLeave(); // the pose is in the state string
	}
	else if (mvd_active || mvd_was_active)
		MVD_Leave();
	if (mvd_fallback) MVD_FallbackLeave();
	for (int i = 0; i < MVD_MAXSLOTS * MAX_WEAPONSLOTS; ++i)
		mvd_hook[i] = NULL;
	strfree(mvd_slots_str_prev);
	strfree(mvd_keyframes_str_prev);
	mvd_active = false;
}

// Stock engine playing a multiview recording: the recorder entity is never networked and its own
// stats only carry global values. Show the HUD as an observer and a free camera.
void MVD_FallbackFrame()
{
	if (!(isdemo() && mvd_stream))
	{
		if (mvd_fallback) MVD_FallbackLeave();
		return;
	}
	if (!mvd_fallback)
	{
		mvd_fallback = true;
		mvd_saved_mousegrab = cvar("cl_demo_mousegrab");
		mvd_mousegrab_set = true;
		MVD_FreecamEnter(view_origin, view_angles);
	}
	SpectateeStatus_Set(-1);
	MVD_SetMouseGrab(1); // free camera mouse look needs relative deltas
}

// First statement of CSQC_UpdateView, before stats_get() and CSQCPlayer_SetCamera().
void Multiview_Frame()
{
	float now = MVD_Now();

	// 1. detection
	mvd_active = MVD_Detect();
	if (!mvd_active)
	{
		if (mvd_was_active) MVD_Leave();
		MVD_FallbackFrame();
		if (autocvar_cl_mvdemo_test >= 1 && isdemo() && now >= mvd_test_next)
		{
			mvd_test_next = now + 1;
			MVD_TestLine();
		}
		return;
	}
	if (!mvd_was_active) MVD_Activate();
	MVD_EventsStep(); // reading the timeline events from the demo file, a slice per frame

	// 2. time, speed, pause, seek state
	mvd_time = cvar("cl_demo_time");
	mvd_length = cvar("cl_demo_length");
	mvd_speed = cvar("cl_demo_speed");
	mvd_paused = boolean(cvar("cl_demo_paused"));
	mvd_seeking = boolean(cvar("cl_demo_seeking"));
	if (mvd_seeking_prev && !mvd_seeking)
	{
		// a seek finished without a VM restart
		mvd_settle_until = now + 0.5;
		mvd_need_resync = true;
	}
	if (mvd_seek_local_pending && !mvd_seeking && framecount > mvd_seek_local_frame + 1)
		mvd_seek_local_pending = false;
	mvd_seeking_prev = mvd_seeking;
	if (mvd_speed != mvd_speed_prev)
	{
		mvd_speed_prev = mvd_speed;
		MVD_TestEvent("speed", sprintf("%g", mvd_speed));
	}
	if (mvd_paused != mvd_paused_prev)
	{
		mvd_paused_prev = mvd_paused;
		MVD_TestEvent("pause", itos(mvd_paused));
	}

	// The player list is filled on a 0.2 s timer of game time, which stands still while paused: after a
	// seek the scoreboard would stay empty (nobody to pick with TAB) until the demo is resumed.
	if (mvd_paused && !mvd_seeking)
		Playerchecker_Update();

	// 3. slot table
	string s = cvar_string("cl_demo_mvslots");
	if (s != mvd_slots_str_prev) MVD_ParseSlots(s);

	// 4. keyframes
	s = cvar_string("cl_demo_keyframes");
	if (s != mvd_keyframes_str_prev) MVD_ParseKeyframes(s);

	// 5. the POV the engine applied for this frame (stats and angles agree with it)
	mvd_pov = bound(0, cvar("cl_demo_pov_active"), min(maxclients, MVD_MAXSLOTS));
	if (mvd_pov != mvd_pov_prev)
	{
		// the engine applied another POV: on its own when the watched player left (cl_demo_pov_follow;
		// QC only sees the change, so the test hook is printed here), else on a request
		if (mvd_pov_prev > 0 && !mvd_seeking && mvd_leave_from != mvd_pov_prev
			&& (!MVD_SlotPresent(mvd_pov_prev) || (mvd_pov_gen >= 0 && mvd_slot_gen[mvd_pov_prev - 1] != mvd_pov_gen)))
			MVD_TestEvent("leave", sprintf("%s target=%d engine=1", MVD_LeaveReason(mvd_pov_prev), mvd_pov));
		// the generation belongs to the POV now applied, before the leave check of step 6 compares it
		mvd_pov_gen = (mvd_pov > 0) ? mvd_slot_gen[mvd_pov - 1] : -1;
		mvd_leave_from = 0;
	}
	else if (mvd_pov > 0 && mvd_pov_gen < 0)
		mvd_pov_gen = mvd_slot_gen[mvd_pov - 1]; // generation was unknown when the POV was applied
	if (mvd_restore_lost_pov && !mvd_seeking)
	{
		int e = mvd_restore_lost_pov;
		mvd_restore_lost_pov = 0;
		if (mvd_pov != e)
		{
			string why = !MVD_SlotPresent(e) ? "disconnect"
				: (mvd_restore_lost_gen >= 0 && mvd_slot_gen[e - 1] != mvd_restore_lost_gen) ? "reused" : "spectator";
			MVD_TestEvent("leave", sprintf("%s target=%d engine=1", why, mvd_pov));
		}
	}

	// 6. leave handling: QC-only conditions; disconnects and reuse normally arrive as a changed mvd_pov.
	// Only when no other request is pending, so a leave is requested once.
	if (mvd_pov > 0 && cvar("cl_demo_pov") == mvd_pov && MVD_SlotShouldLeave(mvd_pov))
	{
		int n = autocvar_cl_mvdemo_follow_on_leave ? MVD_CycleFrom(mvd_pov, +1) : 0;
		if (n == mvd_pov) n = 0; // the slot was reused by its only eligible player: do not jump to the new occupant
		MVD_TestEvent("leave", sprintf("%s target=%d", MVD_LeaveReason(mvd_pov), n));
		mvd_leave_from = mvd_pov; // the POV change it causes is not printed again by step 5
		MVD_SetPOV(n, "leave");
	}

	// 7. autopick: the engine does it (cl_demo_pov_auto); this is only the fallback
	if (mvd_pov > 0)
		mvd_autopick_pending = false;
	else if (mvd_autopick_pending)
	{
		if (now > mvd_init_time + 3)
			mvd_autopick_pending = false;
		else if (!mvd_seeking && cvar("cl_demo_pov_auto") == 0)
		{
			int n = MVD_CycleFrom(0, +1);
			if (n) MVD_SetPOV(n, "autopick");
		}
	}

	// 8. apply POV changes requested in earlier frames
	if (mvd_pov != mvd_pov_prev)
	{
		if (mvd_pov == 0 && !mvd_freecam)
		{
			MVD_FreecamEnterLast();
			mvd_freecam_forced = (!mvd_freecam_asked && autocvar_cl_mvdemo_follow_on_leave); // follow off: the viewer keeps the free camera
		}
		if (mvd_pov > 0 && mvd_freecam)
			MVD_FreecamLeave();
		if (mvd_pov > 0)
		{
			mvd_freecam_forced = false;
			mvd_last_pov = mvd_pov;
			mvd_pov_gen = mvd_slot_gen[mvd_pov - 1];
		}
		else
			mvd_pov_gen = -1;
		MVD_OnPOVChange(mvd_pov_prev, mvd_pov);
		mvd_pov_prev = mvd_pov;
	}
	// the watched player's weapon, inventory, status effects, accuracy and ClientData flags
	// (on a change and once per frame before the HUD)
	Multiview_ApplyPOV(mvd_pov);
	if (mvd_pov == 0 && !mvd_freecam && !mvd_autopick_pending)
	{
		MVD_FreecamEnterLast();
		mvd_freecam_forced = (!mvd_freecam_asked && autocvar_cl_mvdemo_follow_on_leave); // follow off: the viewer keeps the free camera
	}
	else if (mvd_pov > 0 && mvd_freecam)
		MVD_FreecamLeave(); // restored free camera, but the engine kept a POV
	// a forced free camera (everyone had left, e.g. the end of the demo) goes back to a player as soon as
	// there is one again, e.g. after seeking back from the end
	if (mvd_freecam && mvd_freecam_forced && !mvd_seeking && cvar("cl_demo_pov") == 0)
	{
		int back = MVD_SlotEligible(mvd_last_pov) ? mvd_last_pov : MVD_CycleFrom(mvd_last_pov, +1);
		if (back) MVD_SetPOV(back, "return");
	}

	// 9. spectatee status: POV entnum, or observer in free camera
	SpectateeStatus_Set(mvd_pov > 0 ? mvd_pov : -1);

	// 10. mouse grab: free camera mouse look needs relative deltas, and so does the emulated
	// cursor of hud_cursormode 0 (update_mousepos); they only arrive while the mouse is grabbed
	bool wantcursor = Multiview_WantsCursor();
	bool want = (mvd_freecam && !wantcursor) || (wantcursor && !autocvar_hud_cursormode);
	MVD_SetMouseGrab(want ? 1 : mvd_saved_mousegrab);

	// 11. free camera movement from the held keys
	if (autocvar__menu_alpha > 0)
		mvd_held_count = 0; // the menu owns the keyboard; releases may never reach CSQC
	if (mvd_freecam)
		MVD_FreecamMovement();
}

// Right after stats_get() in CSQC_UpdateView: the parts of a POV switch or seek end that read stats.
void Multiview_PostStats()
{
	if (!mvd_active) return;
	if (mvd_need_resync)
	{
		mvd_need_resync = false;
		View_HitSounds_Resync();
		CSQCPlayer_ResetSmoothing();
	}
}

// Right after View_DemoCamera() in CSQC_UpdateView.
void Multiview_PostCamera()
{
	if (!mvd_active && !mvd_fallback) return;
	mvd_last_vieworigin = getpropertyvec(VF_ORIGIN);
	mvd_last_viewangles = getpropertyvec(VF_ANGLES);
	mvd_have_lastview = true;
	if (mvd_freecam)
	{
		// the stock code captured these before View_DemoCamera, i.e. the engine's recorder view
		view_origin = mvd_last_vieworigin;
		view_angles = mvd_last_viewangles;
		MAKE_VECTORS(view_angles, view_forward, view_right, view_up);
	}
	if (mvd_active && autocvar_cl_mvdemo_test >= 1)
	{
		float now = MVD_Now();
		if (now >= mvd_test_next)
		{
			mvd_test_next = now + 1;
			MVD_TestLine();
		}
	}
}

// ---- input, cursor ----

bool Multiview_WantsCursor()
{
	if (!mvd_active || !autocvar_hud_panel_demotimeline || !autocvar_cl_demo_timeline_cursor) return false;
	if (!autocvar_cl_demo_timeline && !MVD_ScoreboardShown()) return false; // hidden with H: nothing to click
	if (mvd_freecam) // CTRL shows the cursor and freezes the look; nobody to watch: always (timeline clicks)
		return mvd_freecam_forced || boolean(hudShiftState & S_CTRL) || MVD_ScoreboardShown(); // TAB: pick a player
	return true; // POV mode: the POV camera ignores the mouse, so the cursor is always available
}

bool MVD_FreecamLookFrozen()
{
	return mvd_active && mvd_freecam && Multiview_WantsCursor();
}

// The server time of the playing position is this + mvd_time. During a seek `time` is not: it is that of
// the keyframe or the fast-forward, while mvd_time is the target already.
float MVD_ServerTimeAtStart()
{
	return cvar("cl_demo_mvstarttime");
}

bool MVD_InRect(vector p, vector rpos, vector rsize)
{
	return p.x >= rpos.x && p.x < rpos.x + rsize.x && p.y >= rpos.y && p.y < rpos.y + rsize.y;
}

bool MVD_OverTimelineIcon(vector p) // an event icon above the timeline bar
{
	return mvd_rect_icons_h > 0
		&& MVD_InRect(p, demotl_rect_bar_pos - vec2(mvd_rect_icons_h, mvd_rect_icons_h), vec2(demotl_rect_bar_size.x + 2 * mvd_rect_icons_h, mvd_rect_icons_h))
		&& MVD_MarkAt(p) >= 0;
}

int MVD_RowAt(vector p) // index into mvd_row_*, -1 if none
{
	for (int i = 0; i < mvd_row_count; ++i)
		if (MVD_InRect(p, mvd_row_pos[i], mvd_row_size[i]))
			return i;
	return -1;
}

void MVD_ListScroll(int n)
{
	int maxscroll = max(0, mvd_list_rows_total - mvd_list_rows_visible);
	mvd_list_scroll = bound(0, mvd_list_scroll + n, maxscroll);
}

bool MVD_SbRowsValid() // the scoreboard was drawn in this or the previous frame
{
	return mvd_sb_rows_frame == framecount || mvd_sb_rows_frame == framecount - 1;
}

bool MVD_ScoreboardShown()
{
	return scoreboard_fade_alpha > 0 && MVD_SbRowsValid();
}

bool Multiview_ScoreboardRow(vector pos, vector size, int entnum)
{
	if (!mvd_active) return false;
	if (mvd_sb_rows_frame != framecount)
	{
		mvd_sb_rows_frame = framecount;
		mvd_sb_row_count = 0;
	}
	if (mvd_sb_row_count < MVD_MAX_SB_ROWS)
	{
		mvd_sb_row_pos[mvd_sb_row_count] = pos;
		mvd_sb_row_size[mvd_sb_row_count] = size;
		mvd_sb_row_entnum[mvd_sb_row_count] = entnum;
		++mvd_sb_row_count;
	}
	return MVD_CursorShown() && MVD_SlotEligible(entnum) && MVD_InRect(mousepos, pos, size);
}

// mouse1 on a scoreboard row (TAB, or the final scoreboard): watch that player
bool MVD_ScoreboardPress(vector p)
{
	if (!MVD_ScoreboardShown()) return false;
	for (int i = 0; i < mvd_sb_row_count; ++i)
		if (MVD_InRect(p, mvd_sb_row_pos[i], mvd_sb_row_size[i]))
		{
			MVD_SetPOV(mvd_sb_row_entnum[i], "scoreboard"); // ignored for spectators
			return true;
		}
	return false;
}

bool mvd_legend_hide_start, mvd_legend_hide_kill, mvd_legend_hide_death;

string MVD_LegendName(int type)
{
	if (type == MVD_MK_START) return "start";
	if (type == MVD_MK_KILL) return "kills";
	if (type == MVD_MK_DEATH) return "deaths";
	return mvd_evd_name[type];
}

bool MVD_LegendListed(int type)
{
	return strstrofs(strcat(" ", autocvar_cl_mvdemo_legend_hidden, " "), strcat(" ", MVD_LegendName(type), " "), 0) >= 0;
}

bool MVD_LegendHidden(int type)
{
	if (type == MVD_MK_START) return mvd_legend_hide_start;
	if (type == MVD_MK_KILL) return mvd_legend_hide_kill;
	if (type == MVD_MK_DEATH) return mvd_legend_hide_death;
	return mvd_evd_hidden[type];
}

void MVD_LegendUpdate()
{
	mvd_legend_hide_start = MVD_LegendListed(MVD_MK_START);
	mvd_legend_hide_kill = MVD_LegendListed(MVD_MK_KILL);
	mvd_legend_hide_death = MVD_LegendListed(MVD_MK_DEATH);
	for (int i = 0; i < mvd_evd_n; ++i)
	{
		mvd_evd_hidden[i] = MVD_LegendListed(i);
		mvd_evd_has_icon[i] = (mvd_evd_icon[i] != ""
			&& (precache_pic(strcat(hud_skin_path, "/", mvd_evd_icon[i])) != ""
				|| precache_pic(strcat("gfx/hud/default/", mvd_evd_icon[i])) != ""));
	}
}

// the list keeps names this demo does not have: the choice holds for other demos too
void MVD_LegendToggle(int type)
{
	string name = MVD_LegendName(type);
	string out = "";
	bool found = false;
	int n = tokenize_console(autocvar_cl_mvdemo_legend_hidden);
	for (int i = 0; i < n; ++i)
	{
		if (argv(i) == name) found = true;
		else out = strcat(out, (out == "" ? "" : " "), argv(i));
	}
	if (!found)
		out = strcat(out, (out == "" ? "" : " "), name);
	cvar_set("cl_mvdemo_legend_hidden", out);
}

int MVD_LegendAt(vector p) // index into mvd_legend_*, -1 if none
{
	for (int i = 0; i < mvd_legend_count; ++i)
		if (MVD_InRect(p, mvd_legend_pos[i], mvd_legend_size[i]))
			return i;
	return -1;
}

// mouse1 press at a screen position: a scoreboard row, the legend, the timeline bar (a drag of the demo
// timeline, client/demotimeline.qc) or a list row of the panel.
// Returns false if the position is not over any of them (or not over a panel drawn in the last frame).
bool MVD_PanelPress(vector p)
{
	if (MVD_ScoreboardPress(p))
		return true;
	if (DemoTimeline_RectsValid() && mvd_legend_count && MVD_InRect(p, mvd_rect_legend_pos, mvd_rect_legend_size))
	{
		int l = MVD_LegendAt(p);
		if (l >= 0)
			MVD_LegendToggle(mvd_legend_type[l]);
		return true;
	}
	if (DemoTimeline_Press(p)) // the bar or an event icon above it; checks DemoTimeline_RectsValid()
		return true;
	if (!DemoTimeline_RectsValid() || !MVD_InRect(p, mvd_rect_panel_pos, mvd_rect_panel_size))
		return false;
	int r = MVD_RowAt(p);
	if (r >= 0)
		MVD_SetPOV(mvd_row_entnum[r], "click");
	return true; // a click on the panel background does nothing
}

void MVD_Click(vector p)
{
	if (!MVD_PanelPress(p))
		MVD_NextPrev(+1, "cmd");
	DemoTimeline_Release(p);
}

int MVD_KeyBit(float k)
{
	switch (k)
	{
		case K_MOUSE1: return MVD_KB_MOUSE1;
		case K_MOUSE2: return MVD_KB_MOUSE2;
		case K_MWHEELUP: return MVD_KB_WHEELUP;
		case K_MWHEELDOWN: return MVD_KB_WHEELDOWN;
		case 'f': return MVD_KB_FREECAM;
		case 'l': return MVD_KB_LEGEND;
		case K_UPARROW: return MVD_KB_UP;
		case K_DOWNARROW: return MVD_KB_DOWN;
	}
	return 0;
}

// keys currently held, maintained for every key event (swallowed or not, before any yield check)
void MVD_TrackHeld(bool down, float k)
{
	int i;
	for (i = 0; i < mvd_held_count; ++i)
		if (mvd_held_key[i] == k)
			break;
	if (down)
	{
		if (i < mvd_held_count || mvd_held_count >= MVD_MAX_HELD) return; // already held / list full
		mvd_held_key[mvd_held_count++] = k;
	}
	else if (i < mvd_held_count)
	{
		mvd_held_key[i] = mvd_held_key[--mvd_held_count];
	}
}

// Free camera movement is derived from the held keys every frame (instead of the stock +forward
// counters), so an unmatched +/- half (key held across a free camera toggle) cannot make it drift.
void MVD_FreecamMovement()
{
	vector d = '0 0 0';
	for (int i = 0; i < mvd_held_count; ++i)
	{
		float k = mvd_held_key[i];
		if (MVD_KeyBit(k) || DemoTimeline_KeyBit(k)) continue; // swallowed by multiview or the timeline (e.g. LEFTARROW is +moveleft by default)
		string b = getkeybind(k);
		if (b == "+forward") d.x += 1;
		else if (b == "+back") d.x -= 1;
		else if (b == "+moveleft") d.y += 1;
		else if (b == "+moveright") d.y -= 1;
		else if (b == "+moveup" || b == "+jump") d.z += 1;
		else if (b == "+movedown" || b == "+crouch") d.z -= 1;
	}
	camera_direction = d;
}

bool MVD_CursorShown()
{
	return Multiview_WantsCursor() && cursor_active > 0;
}

void MVD_KeyAction(int b)
{
	switch (b)
	{
		case MVD_KB_MOUSE1:
			if (!(MVD_CursorShown() && MVD_PanelPress(mousepos)))
				MVD_NextPrev(+1, "key");
			return;
		case MVD_KB_MOUSE2: MVD_NextPrev(-1, "key"); return;
		// the wheel scrolls the player list when it is shown, else it changes the player like Up/Down
		case MVD_KB_WHEELUP: if (autocvar_hud_panel_demotimeline_list) MVD_ListScroll(-1); else MVD_NextPrev(-1, "key"); return;
		case MVD_KB_WHEELDOWN: if (autocvar_hud_panel_demotimeline_list) MVD_ListScroll(+1); else MVD_NextPrev(+1, "key"); return;
		case MVD_KB_UP: MVD_NextPrev(-1, "key"); return;
		case MVD_KB_DOWN: MVD_NextPrev(+1, "key"); return;
		case MVD_KB_FREECAM: MVD_ToggleFreecam(); return;
		case MVD_KB_LEGEND:
			// with the timeline hidden there is no legend either: show both
			cvar_set("cl_mvdemo_legend", ((autocvar_cl_mvdemo_legend && autocvar_cl_demo_timeline) ? "0" : "1"));
			cvar_set("cl_demo_timeline", "1");
			return;
	}
}

// First in CSQC_InputEvent, before DemoTimeline_InputEvent (which takes the timeline keys: Space, Pause,
// Left/Right, speed, Backspace, H). Every key multiview acts on is swallowed on press AND release, so the
// default binds (+fire, +jump, +moveleft, weapnext, ...) never see half a key press.
float Multiview_InputEvent(int bInputType, float nPrimary, float nSecondary)
{
	TC(int, bInputType);
	if (!mvd_active) return false;

	if (bInputType == 0 || bInputType == 1)
		MVD_TrackHeld(bInputType == 0, nPrimary);

	// release of a key multiview holds: before the yield checks, the UI may have changed since the press
	if (bInputType == 1)
	{
		int rb = MVD_KeyBit(nPrimary);
		if (rb && (mvd_keys_down & rb))
		{
			mvd_keys_down &= ~rb;
			if (rb == MVD_KB_MOUSE1)
				DemoTimeline_Release(mousepos); // the seek of a drag on the bar
			return true;
		}
		return false;
	}

	// absolute mouse position (cursor mode): DemoTimeline_InputEvent, for the cursor of Multiview_WantsCursor;
	// relative mouse: the free camera reads getmousepos() itself
	if (bInputType == 2 || bInputType == 3)
		return false;

	if (DemoTimeline_InputYield())
		return false;

	// key press
	int b = MVD_KeyBit(nPrimary);
	if (!b) return false; // the timeline keys, K_CTRL, WASD, TAB, ESC, ...: left to DemoTimeline_InputEvent and the binds
	if (mvd_keys_down & b) return true; // key repeat
	if ((b == MVD_KB_WHEELUP || b == MVD_KB_WHEELDOWN)
		&& IsZooming(true) && autocvar_cl_zoomscroll && autocvar_cl_zoomscroll_scale != 0)
		return false; // zoom scroll (View_InputEvent)
	mvd_keys_down |= b;
	MVD_KeyAction(b);
	return true;
}

// From HUD_Mouse while the cursor is shown, after DemoTimeline_Mouse (the time under the cursor on the
// bar): hover row and legend entry from the rects of the last panel draw.
void Multiview_Mouse()
{
	cursor_type = CURSOR_NORMAL;
	mvd_hover_row = -1;
	mvd_hover_legend = -1;
	if (!DemoTimeline_RectsValid()) return;
	if (!(demotl_drag || (demotl_length > 0 && DemoTimeline_OverBar(mousepos))))
	{
		mvd_hover_legend = MVD_LegendAt(mousepos);
		mvd_hover_row = MVD_RowAt(mousepos);
	}
}

// cl_cmd mvdemo key/hold/release: the real key path (whole CSQC_InputEvent chain, so modifier
// tracking and the other handlers see it too), plus the bind the engine would run for an
// unswallowed event (+cmd on press, -cmd on release).
void MVD_KeyCommand(string keyname, int halves)
{
	float k = stringtokeynum(keyname);
	if (k < 0)
	{
		LOG_INFOF("mvdemo: unknown key \"%s\"", keyname);
		return;
	}
	string b = getkeybind(k);
	if (halves & 1)
	{
		if (!CSQC_InputEvent(0, k, 0) && b != "")
			localcmd("\n", b, "\n");
	}
	if (halves & 2)
	{
		if (!CSQC_InputEvent(1, k, 0) && substring(b, 0, 1) == "+")
			localcmd("\n-", substring(b, 1, -1), "\n");
	}
}

void MVD_PrintState()
{
	LOG_INFO(strcat(sprintf("mvdemo: active=%d fallback=%d stream=%d ", mvd_active, mvd_fallback, mvd_stream),
		sprintf("pov=%d gen=%d free=%d last_pov=%d ", mvd_pov, mvd_pov_gen, mvd_freecam, mvd_last_pov),
		sprintf("autopick=%d scroll=%d", mvd_autopick_pending, mvd_list_scroll)));
	LOG_INFOF("mvdemo: state=\"%s\"", cvar_string("_cl_mvdemo_state"));
	string s = "";
	for (int i = 0; i < MVD_MAXSLOTS; ++i)
		if (mvd_slot_gen[i] >= 0)
			s = strcat(s, sprintf(" %d:%d:%d%s", i + 1, mvd_slot_gen[i], mvd_slot_flags[i], MVD_SlotEligible(i + 1) ? "" : "(x)"));
	LOG_INFOF("mvdemo: slots(%d):%s", mvd_slot_count, s);
	LOG_INFOF("mvdemo: keyframes=%d", mvd_keyframe_count);
	LOG_INFO(strcat(sprintf("mvdemo: list scroll=%d lines=%d visible=%d rows=%d ", mvd_list_scroll, mvd_list_rows_total, mvd_list_rows_visible, mvd_row_count),
		sprintf("panel=%d keysdown=%d held=%d cursor=%d drag=%d", DemoTimeline_RectsValid(), MVD_KeysDown(), mvd_held_count, Multiview_WantsCursor(), demotl_drag)));
	// the whole player list in display order (the order of next/prev), also the rows scrolled out of view
	MVD_BuildList();
	string l = "";
	for (int i = 0; i < mvd_list_n; ++i)
		l = strcat(l, sprintf(" %d", mvd_list_ent[i]));
	LOG_INFOF("mvdemo: list(%d):%s", mvd_list_n, l);
	if (DemoTimeline_RectsValid())
	{
		vector pp = mvd_rect_panel_pos, ps = mvd_rect_panel_size;
		string r = "";
		for (int i = 0; i < mvd_row_count; ++i)
		{
			// row centre in panel-relative coordinates (for "cl_cmd mvdemo click")
			vector c = mvd_row_pos[i] + 0.5 * mvd_row_size[i] - pp;
			r = strcat(r, sprintf(" %d@%.3f,%.3f", mvd_row_entnum[i], c.x / ps.x, c.y / ps.y));
		}
		LOG_INFOF("mvdemo: rows:%s", r);
	}
	{
		// scoreboard rows (TAB) as screen coordinates of their centers: entnum@x,y
		string r = "";
		if (MVD_ScoreboardShown())
			for (int i = 0; i < mvd_sb_row_count; ++i)
			{
				vector c = mvd_sb_row_pos[i] + 0.5 * mvd_sb_row_size[i];
				r = strcat(r, sprintf(" %d@%.1f,%.1f", mvd_sb_row_entnum[i], c.x, c.y));
			}
		LOG_INFOF("mvdemo: sbrows:%s", r);
	}
	entity v = View_POVEntity();
	LOG_INFOF("mvdemo: pov entity=%d origin=%s", etof(v), (v ? vtos(v.origin) : "-"));
}

// ---- stuffcmd filter ----

bool MVD_FilterActive()
{
	// also on an engine without multiview support: the file's base stream is the recorder's
	return mvd_active || (isdemo() && mvd_stream);
}

const string MVD_CVARNAME_CHARS = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_";

bool MVD_CharsetOK(string s, string allowed)
{
	for (int i = 0, n = strlen(s); i < n; ++i)
		if (strstrofs(allowed, substring(s, i, 1), 0) < 0)
			return false;
	return true;
}

// a "_name" temporary cvar name: not an engine cvar (_cl_name, _cl_color, _cl_rate, _snd_mixahead ...),
// not archived, and not the playback's own state (_cl_mvdemo_*): the temporaries the server sets are
// game cvars like _teams_available, _nextmap, _vehicles_shownchasemessage
bool MVD_StuffTempCvarName(string s)
{
	if (!(strlen(s) >= 2 && substring(s, 0, 1) == "_" && MVD_CharsetOK(s, MVD_CVARNAME_CHARS)))
		return false;
	if (substring(s, 0, 4) == "_cl_")
		return false;
	int t = cvar_type(s);
	return !(t & (CVAR_TYPEFLAG_ENGINE | CVAR_TYPEFLAG_SAVED | CVAR_TYPEFLAG_READONLY));
}

// a value that can be re-emitted inside double quotes
bool MVD_StuffValueSafe(string s)
{
	return strstrofs(s, "\"", 0) < 0 && strstrofs(s, "\n", 0) < 0 && strstrofs(s, "\r", 0) < 0
		&& strstrofs(s, ";", 0) < 0 && strstrofs(s, "$", 0) < 0;
}

// one line: the allowed command rebuilt from its tokens, or "" (dropped)
string MVD_FilterStuffLine(string line)
{
	// chaining or expansion: the console would run whatever follows an allowed first command
	if (strstrofs(line, ";", 0) >= 0 || strstrofs(line, "$", 0) >= 0)
		return "";
	int n = tokenize_console(line);
	if (n == 0)
		return "";
	string c = argv(0);
	if ((c == "set" || c == "settemp") && n == 3 && MVD_StuffTempCvarName(argv(1)) && MVD_StuffValueSafe(argv(2)))
		return sprintf("%s %s \"%s\"\n", c, argv(1), argv(2));
	if (c == "cl_cmd" && n == 4 && argv(1) == "settemp" && MVD_StuffTempCvarName(argv(2)) && MVD_StuffValueSafe(argv(3)))
		return sprintf("cl_cmd settemp %s \"%s\"\n", argv(2), argv(3));
	if (c == "infobar" && n == 3 && MVD_CharsetOK(argv(1), "0123456789.-") && argv(1) != "" && MVD_StuffValueSafe(argv(2)))
		return sprintf("infobar %s \"%s\"\n", ftos(stof(argv(1))), argv(2));
	if (c == "cl_particles_reloadeffects" && n == 1)
		return "cl_particles_reloadeffects\n";
	if (c == "defer" && n == 2 && argv(1) == "clear")
		return "defer clear\n";
	return "";
}

string MVD_FilterStuffCmd(string msg)
{
	string out = "";
	string rest = msg;
	while (rest != "")
	{
		int p = strstrofs(rest, "\n", 0);
		string line = (p < 0) ? rest : substring(rest, 0, p);
		rest = (p < 0) ? "" : substring(rest, p + 1, -1);
		if (line == "" || line == "\r" || substring(line, 0, 2) == "//") // "//": timeline events
			continue;
		string r = MVD_FilterStuffLine(line);
		if (r == "")
		{
			LOG_DEBUGF("mvdemo: dropped stuffcmd %s", line);
			if (autocvar_cl_mvdemo_test >= 2)
				MVD_TestEvent("stuffcmd", sprintf("drop line=%s", strreplace(" ", "_", line)));
			continue;
		}
		if (autocvar_cl_mvdemo_test >= 2)
			MVD_TestEvent("stuffcmd", sprintf("allow line=%s", strreplace(" ", "_", substring(r, 0, strlen(r) - 1))));
		out = strcat(out, r);
	}
	return out;
}
