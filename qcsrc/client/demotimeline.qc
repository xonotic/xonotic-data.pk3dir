#include "demotimeline.qh"

#include <client/hud/hud.qh>
#include <client/hud/panel/chat.qh>
#include <client/hud/panel/demotimeline.qh>
#include <client/hud/panel/quickmenu.qh>
#include <client/hud/panel/radar.qh>
#include <client/hud/panel/scoreboard.qh>
#include <client/main.qh>
#include <client/mvdemo.qh>
#include <client/view.qh>
#include <common/minigames/cl_minigames_hud.qh>

// Demo timeline, CSQC side. See client/demotimeline.qh.
//
// Engine contract (cvars and commands of the engine's demo playback, they survive the CSQC VM restart
// a seek may cause):
//   cl_demo_time / cl_demo_length (RO)  position and length in seconds from the start of the demo
//   cl_demo_paused / cl_demo_seeking / cl_demo_seektarget (RO)
//   cl_demo_speed (rw), cl_demo_skipstep (rw)
//   demo_seek <t>, demo_skip [+-seconds], demo_speedup, demo_speeddown, pausedemo
// An engine without them never gets past the cl_demo_length check of DemoTimeline_Frame().
//
// Multiview demos (client/mvdemo.qc) extend it: their seeks and skips go through MVD_SeekAbs (the
// playback state is saved for the VM restart of the seek), the bar hit test includes the event icons above
// the bar, Multiview_InputEvent runs first and owns mouse1 and the mouse grab, the cursor follows
// Multiview_WantsCursor, and the timeline keys stay taken while the panel is off or hidden with H.

void DemoTimeline_RestoreMouseGrab()
{
	if (!demotl_mousegrab_set) return;
	demotl_mousegrab_set = false;
	cvar_set("cl_demo_mousegrab", ftos(demotl_mousegrab_saved));
}

void DemoTimeline_Reset()
{
	demotl_keys_down = 0;
	demotl_drag = false;
	demotl_hover_time = -1;
	demotl_rect_frame = -10;
}

// First statement of CSQC_UpdateView.
void DemoTimeline_Frame()
{
	bool was_active = demotl_active;
	demotl_active = false;
	if (isdemo() && (cvar_type("cl_demo_length") & CVAR_TYPEFLAG_EXISTS))
		demotl_active = true;
	if (!demotl_active)
	{
		if (was_active)
		{
			DemoTimeline_RestoreMouseGrab();
			DemoTimeline_Reset();
		}
		return;
	}

	demotl_time = cvar("cl_demo_time");
	demotl_length = cvar("cl_demo_length");
	demotl_speed = cvar("cl_demo_speed");
	demotl_paused = boolean(cvar("cl_demo_paused"));
	demotl_seeking = boolean(cvar("cl_demo_seeking"));
	demotl_seektarget = demotl_seeking ? cvar("cl_demo_seektarget") : -1;

	if (!DemoTimeline_Shown())
		demotl_drag = false;

	// the emulated cursor of hud_cursormode 0 (update_mousepos) needs relative mouse deltas, which only
	// arrive while the mouse is grabbed
	if (MVD_Detect())
		DemoTimeline_RestoreMouseGrab(); // multiview playback grabs the mouse itself (free camera)
	else if (DemoTimeline_WantsCursor() && !autocvar_hud_cursormode)
	{
		if (!demotl_mousegrab_set)
		{
			demotl_mousegrab_saved = cvar("cl_demo_mousegrab");
			demotl_mousegrab_set = true;
			cvar_set("cl_demo_mousegrab", "1");
		}
	}
	else
		DemoTimeline_RestoreMouseGrab();
}

void DemoTimeline_Shutdown()
{
	DemoTimeline_RestoreMouseGrab();
	DemoTimeline_Reset();
	demotl_active = false;
}

bool DemoTimeline_Shown()
{
	return demotl_active && autocvar_hud_panel_demotimeline && autocvar_cl_demo_timeline;
}

bool DemoTimeline_WantsCursor()
{
	if (mvd_active)
		return Multiview_WantsCursor();
	// not with the demo camera (camera_enable), it is steered with the mouse
	return DemoTimeline_Shown() && autocvar_cl_demo_timeline_cursor && !camera_active;
}

bool DemoTimeline_CursorShown()
{
	return DemoTimeline_WantsCursor() && cursor_active > 0;
}

// ---- seeking ----

void DemoTimeline_Seek(float t)
{
	if (!demotl_active) return;
	if (mvd_active)
	{
		MVD_SeekAbs(t);
		return;
	}
	t = bound(0, t, (demotl_length > 0) ? demotl_length : max(0, t));
	localcmd(sprintf("\ndemo_seek %.3f\n", t));
}

void DemoTimeline_Skip(int dir)
{
	if (!demotl_active) return;
	if (mvd_active)
	{
		MVD_Skip(dir); // one absolute seek from the pending target
		return;
	}
	// relative to a seek that is still pending, so repeated presses add up (done by the engine)
	localcmd(sprintf("\ndemo_skip %s%g\n", ((dir < 0) ? "-" : "+"), max(1, cvar("cl_demo_skipstep"))));
}

// ---- hit tests on the rects of the last panel draw ----

bool DemoTimeline_RectsValid() // the panel was drawn in this or the previous frame
{
	return demotl_rect_frame == framecount || demotl_rect_frame == framecount - 1;
}

bool DemoTimeline_OverBar(vector p) // the bar, or a multiview event icon above it
{
	return DemoTimeline_RectsValid()
		&& ((p.x >= demotl_rect_bar_pos.x && p.x < demotl_rect_bar_pos.x + demotl_rect_bar_size.x
			&& p.y >= demotl_rect_bar_pos.y && p.y < demotl_rect_bar_pos.y + demotl_rect_bar_size.y)
		|| (mvd_active && MVD_OverTimelineIcon(p)));
}

float DemoTimeline_TimeAt(float x)
{
	if (demotl_rect_bar_size.x <= 0) return 0;
	return bound(0, (x - demotl_rect_bar_pos.x) / demotl_rect_bar_size.x, 1) * demotl_length;
}

// mouse1 press: starts a drag on the bar; false (not handled) anywhere else
bool DemoTimeline_Press(vector p)
{
	if (!DemoTimeline_OverBar(p))
		return false;
	if (demotl_length > 0) // ignored while the length is unknown (indexing)
	{
		demotl_drag = true;
		demotl_hover_time = DemoTimeline_TimeAt(p.x);
	}
	return true;
}

// mouse1 release: the drag seek (one seek per click)
void DemoTimeline_Release(vector p)
{
	if (!demotl_drag) return;
	demotl_drag = false;
	if (demotl_length > 0)
		DemoTimeline_Seek(DemoTimeline_TimeAt(p.x));
}

void DemoTimeline_Click(vector p)
{
	if (DemoTimeline_Press(p))
		DemoTimeline_Release(p);
}

// ---- input ----

int DemoTimeline_KeyBit(float k)
{
	switch (k)
	{
		case K_MOUSE1: return DEMOTL_KB_MOUSE1;
		case '=': return DEMOTL_KB_SPEEDUP;
		case K_KP_PLUS: return DEMOTL_KB_KP_PLUS;
		case '-': return DEMOTL_KB_SPEEDDOWN;
		case K_KP_MINUS: return DEMOTL_KB_KP_MINUS;
		case K_BACKSPACE: return DEMOTL_KB_BACKSPACE;
		case K_LEFTARROW: return DEMOTL_KB_LEFT;
		case K_RIGHTARROW: return DEMOTL_KB_RIGHT;
		case K_SPACE: return DEMOTL_KB_SPACE;
		case K_PAUSE: return DEMOTL_KB_PAUSE;
		case 'h': return DEMOTL_KB_TIMELINE;
	}
	return 0;
}

bool DemoTimeline_InputYield() // another UI owns the input
{
	return autocvar__hud_configure
		|| autocvar__menu_alpha > 0
		|| scoreboard_ui_enabled
		|| autocvar__con_chat_maximized
		|| QuickMenu_IsOpened()
		|| HUD_MinigameMenu_IsOpened()
		|| HUD_Radar_Clickable();
}

void DemoTimeline_KeyAction(int b)
{
	switch (b)
	{
		case DEMOTL_KB_SPEEDUP: case DEMOTL_KB_KP_PLUS: localcmd("\ndemo_speedup\n"); return;
		case DEMOTL_KB_SPEEDDOWN: case DEMOTL_KB_KP_MINUS: localcmd("\ndemo_speeddown\n"); return;
		case DEMOTL_KB_BACKSPACE: cvar_set("cl_demo_speed", "1"); return;
		case DEMOTL_KB_LEFT: DemoTimeline_Skip(-1); return;
		case DEMOTL_KB_RIGHT: DemoTimeline_Skip(+1); return;
		case DEMOTL_KB_SPACE: case DEMOTL_KB_PAUSE: localcmd("\npausedemo\n"); return;
		case DEMOTL_KB_TIMELINE:
			demotl_drag = false;
			cvar_set("cl_demo_timeline", (autocvar_cl_demo_timeline ? "0" : "1"));
			return;
	}
}

// First in CSQC_InputEvent. Keys are only taken while the panel is shown on a demo (while it is hidden
// with H, only H), and every key acted on is swallowed on press AND release, so the binds never see
// half a key press.
float DemoTimeline_InputEvent(int bInputType, float nPrimary, float nSecondary)
{
	TC(int, bInputType);
	// release of a key the timeline holds: before the yield checks, the UI may have changed since the press
	// (and before the demotl_active check: after the VM restart of a multiview seek the bits are restored
	// in CSQC_Init, and the release can arrive before the first frame)
	if (bInputType == 1)
	{
		int rb = DemoTimeline_KeyBit(nPrimary);
		if (rb && (demotl_keys_down & rb))
		{
			demotl_keys_down &= ~rb;
			if (rb == DEMOTL_KB_MOUSE1)
				DemoTimeline_Release(mousepos);
			return true;
		}
		return false;
	}

	// multiview playback takes the timeline keys whether the panel is shown or not, like its own keys
	if (!demotl_active || !(autocvar_hud_panel_demotimeline || mvd_active)) return false;
	if (DemoTimeline_InputYield())
		return false;

	if (bInputType == 3) // absolute mouse position (cursor mode)
	{
		if (!DemoTimeline_WantsCursor()) return false;
		mousepos.x = nPrimary;
		mousepos.y = nSecondary;
		if (demotl_drag) demotl_hover_time = DemoTimeline_TimeAt(mousepos.x);
		return true;
	}
	if (bInputType == 2) // relative mouse
		return false;

	// key press
	int b = DemoTimeline_KeyBit(nPrimary);
	if (!b) return false;
	if (!autocvar_cl_demo_timeline && b != DEMOTL_KB_TIMELINE && !mvd_active) return false; // hidden: only H shows it again
	if (demotl_keys_down & b) return true; // key repeat
	if (b == DEMOTL_KB_MOUSE1 && !(DemoTimeline_CursorShown() && DemoTimeline_Press(mousepos)))
		return false; // not on the bar: left to the binds
	demotl_keys_down |= b;
	DemoTimeline_KeyAction(b);
	return true;
}

// From HUD_Mouse while the cursor is shown: the time under the cursor, from the rects of the last panel draw.
void DemoTimeline_Mouse()
{
	cursor_type = CURSOR_NORMAL;
	demotl_hover_time = -1;
	if (demotl_length > 0 && (demotl_drag || DemoTimeline_OverBar(mousepos)))
		demotl_hover_time = DemoTimeline_TimeAt(mousepos.x);
}

// cl_cmd demotimeline key: the real key path (whole CSQC_InputEvent chain), plus the bind the engine
// would run for an unswallowed event (+cmd on press, -cmd on release).
void DemoTimeline_KeyCommand(string keyname)
{
	float k = stringtokeynum(keyname);
	if (k < 0)
	{
		LOG_INFOF("demotimeline: unknown key \"%s\"", keyname);
		return;
	}
	string b = getkeybind(k);
	bool swallowed = CSQC_InputEvent(0, k, 0);
	if (!swallowed && b != "")
		localcmd("\n", b, "\n");
	if (!CSQC_InputEvent(1, k, 0) && substring(b, 0, 1) == "+")
		localcmd("\n-", substring(b, 1, -1), "\n");
	LOG_INFOF("demotimeline: key %s %s", keyname, (swallowed ? "taken" : "passed"));
}

void DemoTimeline_PrintState()
{
	// builtins take at most 8 parameters, so the line is assembled from several sprintf calls
	vector bp = demotl_rect_bar_pos, bs = demotl_rect_bar_size;
	LOG_INFO(strcat(
		sprintf("demotimeline: active=%d shown=%d drawn=%d cursor=%d ", demotl_active, DemoTimeline_Shown(), DemoTimeline_RectsValid(), DemoTimeline_WantsCursor()),
		sprintf("time=%.3f length=%.3f speed=%g paused=%d ", demotl_time, demotl_length, demotl_speed, demotl_paused),
		sprintf("seeking=%d seektarget=%.3f keysdown=%d drag=%d yield=%d ", demotl_seeking, demotl_seektarget, demotl_keys_down, demotl_drag, DemoTimeline_InputYield()),
		sprintf("bar=%.1f,%.1f,%.1f,%.1f", bp.x, bp.y, bs.x, bs.y)));
}
