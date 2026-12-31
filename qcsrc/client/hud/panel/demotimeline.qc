#include "demotimeline.qh"

#include <client/demotimeline.qh>
#include <client/draw.qh>
#include <client/hud/panel/scoreboard.qh>
#include <client/view.qh>

// Demo timeline (#28)
//
// The bar shows the progress through the demo, the seek target, time / length, speed, pause and seek
// state. A mouse1 drag on it seeks once, to where it is released (input in client/demotimeline.qc,
// which hit-tests the bar rect cached in demotl_rect_*).
// Outside hud_configure the panel shrinks to the bar (and the help line) at its top, and it moves off
// the scoreboard while that is shown and would be covered.

void HUD_DemoTimeline_Export(int fh)
{
	// allow saving cvars that aesthetically change the panel into hud skin files
	HUD_Write_Cvar("hud_panel_demotimeline_timeline_height");
	HUD_Write_Cvar("hud_panel_demotimeline_fontscale");
	HUD_Write_Cvar("hud_panel_demotimeline_showhelp");
}

const vector DEMOTL_COLOR_PROGRESS = '0.25 0.5 1';
const vector DEMOTL_COLOR_SEEK = '1 0.8 0';

string DemoTimeline_TimeString(float t)
{
	t = max(0, floor(t));
	if (t >= 3600)
		return sprintf("%d:%02d:%02d", floor(t / 3600), floor((t % 3600) / 60), t % 60);
	return sprintf("%d:%02d", floor(t / 60), t % 60);
}

// text centred vertically in a box, clipped to width
void DemoTimeline_DrawText(vector pos, float h, string s, float width, vector fontsize, float a)
{
	if (width <= 0) return;
	s = textShortenToWidth(s, width, fontsize, stringwidth_colors);
	pos.y += (h - fontsize.y) * 0.5;
	drawcolorcodedstring(pos, s, fontsize, a, DRAWFLAG_NORMAL);
}

bool DemoTimeline_RectOverlapsScoreboard(vector p, vector sz)
{
	return (p.x < scoreboard_right && p.x + sz.x > scoreboard_left
		&& p.y < scoreboard_bottom && p.y + sz.y > scoreboard_top);
}

void DemoTimeline_DrawBar(vector pos, vector sz, vector fontsize, bool demo)
{
	float t, len, speed, seektarget;
	bool paused, seeking;
	if (demo)
	{
		len = 20 * 60;
		t = 0.4 * len;
		speed = 1;
		paused = seeking = false;
		seektarget = -1;
	}
	else
	{
		t = demotl_time;
		len = demotl_length;
		speed = demotl_speed;
		paused = demotl_paused;
		seeking = demotl_seeking;
		seektarget = demotl_seektarget;
	}
	float a = panel_fg_alpha;

	drawfill(pos, sz, '0 0 0', 0.5 * a, DRAWFLAG_NORMAL);
	if (len > 0)
	{
		float frac = bound(0, t / len, 1);
		drawfill(pos, vec2(sz.x * frac, sz.y), DEMOTL_COLOR_PROGRESS, 0.6 * a, DRAWFLAG_NORMAL);
		if (seektarget >= 0)
			drawfill(vec2(pos.x + sz.x * bound(0, seektarget / len, 1) - 1, pos.y), vec2(2, sz.y), DEMOTL_COLOR_SEEK, a, DRAWFLAG_NORMAL);
		drawfill(vec2(pos.x + sz.x * frac - 1, pos.y), vec2(2, sz.y), '1 1 1', a, DRAWFLAG_NORMAL);
	}

	// texts: time on the left, speed and state on the right
	float margin = fontsize.x * 0.5;
	string left = (len > 0) ? sprintf("%s / %s", DemoTimeline_TimeString(t), DemoTimeline_TimeString(len))
		: sprintf("%s  %s", DemoTimeline_TimeString(t), _("indexing…"));
	string right = strcat(ftos_mindecimals(speed), "x");
	if (paused) right = strcat("|| ", right);
	if (seeking) right = strcat(_("seeking…"), " ", right);
	float rw = stringwidth(right, true, fontsize);
	DemoTimeline_DrawText(vec2(pos.x + margin, pos.y), sz.y, left, sz.x * 0.5 - margin, fontsize, a);
	DemoTimeline_DrawText(vec2(pos.x + sz.x - margin - rw, pos.y), sz.y, right, rw + 1, fontsize, a);

	// tooltip with the time under the cursor, above the bar
	if (!demo && len > 0 && demotl_hover_time >= 0 && DemoTimeline_WantsCursor() && cursor_active > 0)
	{
		string tip = DemoTimeline_TimeString(demotl_hover_time);
		float tw = stringwidth(tip, true, fontsize);
		vector tp = vec2(pos.x + sz.x * bound(0, demotl_hover_time / len, 1) - tw * 0.5, pos.y - fontsize.y * 1.2);
		tp.x = bound(0, tp.x, vid_conwidth - tw);
		tp.y = max(0, tp.y);
		drawfill(tp - '1 1 0' * 0.1 * fontsize.y, vec2(tw, fontsize.y) + '2 2 0' * 0.1 * fontsize.y, '0 0 0', 0.7 * a, DRAWFLAG_NORMAL);
		drawcolorcodedstring(tp, tip, fontsize, a, DRAWFLAG_NORMAL);
	}
}

void HUD_DemoTimeline(bool should_draw)
{
	if (!should_draw)
		return;
	bool demo = autocvar__hud_configure && !demotl_active; // preview with made-up values
	if (!autocvar__hud_configure && !DemoTimeline_Shown())
		return;

	HUD_Panel_LoadCvars();

	if (autocvar_hud_panel_demotimeline_dynamichud)
		HUD_Scale_Enable();
	else
		HUD_Scale_Disable();

	vector fontsize = hud_fontsize * 0.8 * max(0.125, autocvar_hud_panel_demotimeline_fontscale);
	float helph = autocvar_hud_panel_demotimeline_showhelp ? fontsize.y * 1.25 : 0;

	// height of the bar: a fraction of the panel (horizontal panel), or two lines of text (vertical panel)
	vector inner = panel_size - '2 2 0' * panel_bg_padding;
	float barh = (inner.x >= inner.y)
		? (inner.y - helph) * bound(0.1, autocvar_hud_panel_demotimeline_timeline_height, 1)
		: min(fontsize.y * 2, inner.y - helph);
	if (!autocvar__hud_configure)
	{
		// only the bar and the help line, at the top of the configured rect
		barh = max(fontsize.y * 1.25, barh);
		panel_size.y = barh + helph + 2 * panel_bg_padding;
		if (scoreboard_fade_alpha > 0 && DemoTimeline_RectOverlapsScoreboard(HUD_Shift(panel_pos), HUD_Scale(panel_size)))
		{
			// screen coordinates from here on, like the scoreboard; above it, or below if there is no room
			panel_pos = HUD_Shift(panel_pos);
			panel_size = HUD_Scale(panel_size);
			HUD_Scale_Disable();
			float g = fontsize.y * 0.25;
			if (scoreboard_top - panel_size.y - g >= 0)
				panel_pos.y = scoreboard_top - panel_size.y - g;
			else
				panel_pos.y = min(scoreboard_bottom + g, vid_conheight - panel_size.y);
		}
	}
	HUD_Panel_DrawBg();

	if (panel_bg_padding)
	{
		panel_pos += '1 1 0' * panel_bg_padding;
		panel_size -= '2 2 0' * panel_bg_padding;
	}
	vector pos = panel_pos, sz = panel_size;
	if (sz.x <= 0 || sz.y <= 0)
		return;

	vector bar_pos = pos, bar_size = vec2(sz.x, max(0, min(barh, sz.y - helph)));
	DemoTimeline_DrawBar(bar_pos, bar_size, fontsize, demo);
	if (helph > 0)
	{
		float step = demo ? 10 : max(1, cvar("cl_demo_skipstep"));
		string help = sprintf(_("Click the bar to seek  Space pause  ←/→ ±%ss  +/- speed  Backspace 1x  H hide"), ftos_mindecimals(step));
		DemoTimeline_DrawText(pos + vec2(0, bar_size.y), helph, help, sz.x, fontsize, panel_fg_alpha);
	}

	if (!demo)
	{
		// the bar for the click / hover hit tests (screen coordinates, as drawn)
		demotl_rect_bar_pos = HUD_Shift(bar_pos);
		demotl_rect_bar_size = HUD_Scale(bar_size);
		demotl_rect_frame = framecount;
	}
}
