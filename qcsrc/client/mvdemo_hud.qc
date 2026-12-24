#include "mvdemo_hud.qh"

#include <client/demotimeline.qh>
#include <client/draw.qh>
#include <client/main.qh>
#include <client/hud/panel/demotimeline.qh>
#include <client/hud/panel/scoreboard.qh>
#include <client/mvdemo.qh>
#include <client/view.qh>
#include <common/ent_cs.qh>
#include <common/resources/cl_resources.qh>
#include <common/teams.qh>
#include <lib/csqcmodel/cl_model.qh>

// Multiview demo additions to the demo timeline panel (client/hud/panel/demotimeline.qc, which calls the
// hooks below while mvd_active; the bar itself, seeking and the timeline keys are client/demotimeline.qc).
//
// Timeline: event marks and icons, and the watched player's name in the middle of the bar.
// Legend: the kinds of marks on the timeline, under the panel; a click hides or shows one.
// Player list: the selectable players in scoreboard order; a click watches that player.
// The drawn rects are cached in mvd_rect_* / mvd_row_* for the hit tests in client/mvdemo.qc.

// line height of the list in the vertical layout, and of a list entry in the horizontal one
float MVD_RowHeight(vector fontsize)
{
	return fontsize.y * 1.5;
}

// a 2 pixel mark at server time st on the timeline (off = server time at demo time 0)
void MVD_TimelineMark(vector pos, vector sz, float st, float off, float len, vector col, float a)
{
	float dt = st - off;
	if (dt < 0 || dt > len) return;
	drawfill(vec2(pos.x + sz.x * dt / len - 1, pos.y), vec2(2, sz.y), col, a, DRAWFLAG_NORMAL);
}

bool MVD_MarkHasIcon(int type)
{
	return type >= 0 && mvd_evd_has_icon[type];
}

vector MVD_MarkColor(int type)
{
	if (type == MVD_MK_KILL) return autocvar_hud_panel_demotimeline_timeline_kill_color;
	if (type == MVD_MK_DEATH) return autocvar_hud_panel_demotimeline_timeline_death_color;
	if (type == MVD_MK_START) return autocvar_hud_panel_demotimeline_timeline_start_color;
	return mvd_evd_color[type];
}

int MVD_MarkAt(vector p)
{
	if (!autocvar_hud_panel_demotimeline_timeline_events || demotl_length <= 0) return -1;
	bool icons = (mvd_rect_icons_h > 0 && p.y < demotl_rect_bar_pos.y && p.y >= demotl_rect_bar_pos.y - mvd_rect_icons_h);
	float best = icons ? mvd_rect_icons_h * 0.5 : 4;
	float off = MVD_ServerTimeAtStart();
	int found = -1;
	for (int i = 0; i < mvd_mk_n; ++i)
	{
		if (MVD_LegendHidden(mvd_mk_type[i]) || (icons && !MVD_MarkHasIcon(mvd_mk_type[i]))) continue;
		float dist = fabs(demotl_rect_bar_pos.x + demotl_rect_bar_size.x * (mvd_mk_t[i] - off) / demotl_length - p.x);
		if (dist <= best) { best = dist; found = i; } // the last one of equals is the one drawn on top
	}
	return found;
}

// "label (player)" of the mark under the cursor, "" if there is none
string MVD_MarkTooltip()
{
	int found = MVD_MarkAt(mousepos);
	if (found < 0) return "";
	int type = mvd_mk_type[found], e = mvd_mk_ent[found];
	if (type == MVD_MK_KILL) return _("Kill");
	if (type == MVD_MK_DEATH) return _("Death");
	if (e > 0)
	{
		// only while the player who did it is still in that slot
		vector occ = MVD_EventsOccupancy(e, MVD_ServerTimeAtStart() + demotl_time);
		if (mvd_mk_t[found] >= occ.x && mvd_mk_t[found] < occ.y)
			return sprintf("%s (%s^7)", mvd_evd_label[type], entcs_GetName(e - 1));
	}
	return mvd_evd_label[type];
}

// height of the icons above the timeline, 0 if the demo has no shown mark with one for this player
float MVD_IconsHeight(vector fontsize)
{
	if (!autocvar_hud_panel_demotimeline_timeline_events) return 0;
	MVD_EventsMarks(mvd_pov, MVD_ServerTimeAtStart() + demotl_time); // cached; rebuilt when the watched player or occupant changes
	for (int i = 0; i < mvd_mk_n; ++i)
		if (MVD_MarkHasIcon(mvd_mk_type[i]) && !MVD_LegendHidden(mvd_mk_type[i]))
			return fontsize.y * 1.6;
	return 0;
}

// the picture of an event above the timeline, with a thin line down through the bar at its time
void MVD_TimelineIcon(vector pos, vector sz, float st, float off, float len, string icon, float ih, vector col, float a)
{
	float dt = st - off;
	if (dt < 0 || dt > len) return;
	float x = pos.x + sz.x * dt / len, y = max(0, pos.y - ih);
	drawfill(vec2(x - 0.5, y + ih * 0.9), vec2(1, pos.y + sz.y - y - ih * 0.9), col, 0.9 * a, DRAWFLAG_NORMAL);
	drawpic_aspect_skin(vec2(x - ih * 0.5, y), icon, '1 1 0' * ih, '1 1 1', a, DRAWFLAG_NORMAL);
}

// The match start (violet), the watched player's kills (green) and deaths (red) and the events the
// server defined, from the events stored in the demo. Only the current occupant of the watched slot counts.
void MVD_DrawTimelineEvents(vector pos, vector sz, float len, float ih, float a)
{
	float off = MVD_ServerTimeAtStart();
	vector sc = autocvar_hud_panel_demotimeline_timeline_start_color;
	int ns = (mvd_ev_state == 2) ? buf_getsize(mvd_ev_sbuf) : 0;
	if (MVD_LegendHidden(MVD_MK_START))
		; // switched off in the legend
	else if (ns > 0)
	{
		// a start time that was replaced before it was reached (e.g. warmup changes) never happened
		for (int i = 0; i < ns; ++i)
		{
			tokenize_console(bufstr_get(mvd_ev_sbuf, i));
			float st = stof(argv(1));
			if (i < ns - 1)
			{
				tokenize_console(bufstr_get(mvd_ev_sbuf, i + 1));
				if (stof(argv(0)) < st) continue;
			}
			MVD_TimelineMark(pos, sz, st, off, len, sc, 0.9 * a);
		}
	}
	else if (STAT(GAMESTARTTIME) > 0)
		MVD_TimelineMark(pos, sz, STAT(GAMESTARTTIME), off, len, sc, 0.9 * a); // no events stored: the live value

	for (int i = 0; i < mvd_mk_n; ++i)
	{
		int type = mvd_mk_type[i];
		if (MVD_LegendHidden(type)) continue;
		if (MVD_MarkHasIcon(type))
			MVD_TimelineIcon(pos, sz, mvd_mk_t[i], off, len, mvd_evd_icon[type], ih, MVD_MarkColor(type), a);
		else
			MVD_TimelineMark(pos, sz, mvd_mk_t[i], off, len, MVD_MarkColor(type), 0.9 * a);
	}
}

string MVD_LegendLabel(int type)
{
	if (type == MVD_MK_START) return _("Match start");
	if (type == MVD_MK_KILL) return _("Kills");
	if (type == MVD_MK_DEATH) return _("Deaths");
	return mvd_evd_label[type];
}

// Entries left to right in lines as wide as the panel; draw false only measures. Returns the height.
float MVD_LayoutLegend(vector pos, float width, vector fontsize, bool draw)
{
	float lineh = fontsize.y * 1.4, box = fontsize.y * 0.7, gap = fontsize.x * 0.4;
	float x = 0, y = 0, a = panel_fg_alpha;
	bool hover_ok = DemoTimeline_WantsCursor() && cursor_active > 0;
	if (draw)
		mvd_legend_count = 0;
	// match start, kills, deaths (MVD_MK_*, -3 to -1), then the server's events
	for (int type = MVD_MK_START; type < mvd_evd_n; ++type)
	{
		if (mvd_ev_state != 2 && type != MVD_MK_START)
			break; // no events (yet): only the live match start is marked
		string s = textShortenToWidth(MVD_LegendLabel(type), width - box - 4 * gap, fontsize, stringwidth_nocolors);
		vector sz = vec2(box + 4 * gap + stringwidth(s, false, fontsize), lineh);
		if (x > 0 && x + sz.x > width) { x = 0; y += lineh; }
		if (draw)
		{
			vector p = pos + vec2(x, y);
			bool hidden = MVD_LegendHidden(type);
			if (hover_ok && mvd_hover_legend == mvd_legend_count)
				drawfill(p, sz, '1 1 1', 0.2 * a, DRAWFLAG_NORMAL);
			vector bp = p + vec2(gap, (lineh - box) * 0.5);
			vector col = MVD_MarkColor(type);
			if (MVD_MarkHasIcon(type))
			{
				// a little larger than the color boxes
				float is = fontsize.y * 1.1;
				drawpic_aspect_skin(bp - '1 1 0' * (is - box) * 0.5, mvd_evd_icon[type], '1 1 0' * is, '1 1 1', (hidden ? 0.3 : 1) * a, DRAWFLAG_NORMAL);
			}
			else if (hidden)
				drawborderlines(1, bp, '1 1 0' * box, col, 0.6 * a, DRAWFLAG_NORMAL);
			else
				drawfill(bp, '1 1 0' * box, col, 0.9 * a, DRAWFLAG_NORMAL);
			drawstring(p + vec2(box + 2 * gap, (lineh - fontsize.y) * 0.5), s, fontsize, '1 1 1', (hidden ? 0.4 : 1) * a, DRAWFLAG_NORMAL);
			mvd_legend_pos[mvd_legend_count] = HUD_Shift(p);
			mvd_legend_size[mvd_legend_count] = HUD_Scale(sz);
			mvd_legend_type[mvd_legend_count] = type;
			++mvd_legend_count;
		}
		x += sz.x;
	}
	return y + lineh;
}

// under the panel (pos, sz), or above it if that is off the screen or the scoreboard is shown (its title
// is above scoreboard_top)
void MVD_DrawLegend(vector pos, vector sz, vector fontsize, float ih)
{
	mvd_legend_count = 0;
	if (!autocvar_cl_mvdemo_legend || !autocvar_hud_panel_demotimeline_timeline_events || sz.x < fontsize.x * 8) return;
	float h = MVD_LayoutLegend(pos, sz.x, fontsize, false);
	vector p = pos + vec2(0, sz.y), ls = vec2(sz.x, h);
	if (HUD_Shift(p + ls).y > vid_conheight || scoreboard_fade_alpha > 0)
		p.y = max(0, pos.y - ih - h);
	drawfill(p, ls, '0 0 0', 0.35 * panel_fg_alpha, DRAWFLAG_NORMAL);
	MVD_LayoutLegend(p, sz.x, fontsize, true);
	mvd_rect_legend_pos = HUD_Shift(p);
	mvd_rect_legend_size = HUD_Scale(ls);
}

// one player entry
void MVD_DrawRow(vector pos, vector sz, vector fontsize, string name, vector teamcolor, bool isbot,
	float health, float armor, bool dead, bool watched, bool hovered)
{
	float a = panel_fg_alpha;
	if (watched)
		drawfill(pos, sz, panel_bg_color, 0.5 * a, DRAWFLAG_NORMAL);
	else if (hovered)
		drawfill(pos, sz, panel_bg_color, 0.25 * a, DRAWFLAG_NORMAL);

	float barw = max(2, sz.y * 0.15);
	drawfill(pos, vec2(barw, sz.y), teamcolor, 0.8 * a, DRAWFLAG_NORMAL);

	// small health / armor bars along the bottom edge
	float bh = max(1, sz.y * 0.1);
	float bx = pos.x + barw + 1, bw = sz.x - barw - 2;
	if (health > 0)
		drawfill(vec2(bx, pos.y + sz.y - 2 * bh), vec2(bw * bound(0, health / 200, 1), bh), '1 0.2 0.2', 0.7 * a, DRAWFLAG_NORMAL);
	if (armor > 0)
		drawfill(vec2(bx, pos.y + sz.y - bh), vec2(bw * bound(0, armor / 200, 1), bh), '0.2 1 0.2', 0.7 * a, DRAWFLAG_NORMAL);

	vector fs = fontsize;
	if (fs.y > sz.y * 0.75) fs *= (sz.y * 0.75) / fs.y;
	string prefix = watched ? "> " : "";
	if (dead) prefix = strcat(prefix, "^1☠^7 ");
	string suffix = isbot ? " ^8BOT" : "";
	float sw = stringwidth(suffix, true, fs);
	float tx = bx + fs.x * 0.25;
	float avail = pos.x + sz.x - tx - fs.x * 0.25;
	string s = strcat(prefix, textShortenToWidth(name, max(0, avail - sw - stringwidth(prefix, true, fs)), fs, stringwidth_colors), "^7", suffix);
	DemoTimeline_DrawText(vec2(tx, pos.y), sz.y - 2 * bh, s, avail, fs, (dead ? 0.6 : 1) * a);
}


void MVD_BuildList()
{
	mvd_list_n = 0;
	if (teamplay)
	{
		for (entity tm = teams.sort_next; tm; tm = tm.sort_next)
		{
			if (tm.team == NUM_SPECTATOR) continue;
			for (entity pl = players.sort_next; pl; pl = pl.sort_next)
				if (pl.team == tm.team && MVD_SlotEligible(pl.sv_entnum + 1) && mvd_list_n < 255)
					mvd_list_ent[mvd_list_n++] = pl.sv_entnum + 1;
		}
	}
	else
	{
		for (entity pl = players.sort_next; pl; pl = pl.sort_next)
			if (MVD_SlotEligible(pl.sv_entnum + 1) && mvd_list_n < 255)
				mvd_list_ent[mvd_list_n++] = pl.sv_entnum + 1;
	}
}

void MVD_DrawPlayerList(vector pos, vector sz, vector fontsize, bool horiz, bool demo)
{
	if (sz.x <= 0 || sz.y <= 0) return;
	if (!autocvar_hud_panel_demotimeline_list && !demo)
	{
		// no list: the info messages already say "Multiview: <player>"
		mvd_row_count = 0;
		mvd_list_rows_total = mvd_list_rows_visible = 0;
		return;
	}
	int n;
	if (demo)
		n = 6;
	else
	{
		MVD_BuildList();
		n = mvd_list_n;
	}

	// layout: lines of `cols` entries
	int cols, lines_visible;
	float rowh;
	if (horiz)
	{
		lines_visible = max(1, autocvar_hud_panel_demotimeline_list_rows);
		rowh = sz.y / lines_visible;
		float minw = fontsize.x * 8;
		cols = bound(1, ceil(max(1, n) / lines_visible), max(1, floor(sz.x / minw)));
	}
	else
	{
		rowh = MVD_RowHeight(fontsize);
		lines_visible = max(1, floor(sz.y / rowh));
		cols = 1;
	}
	int lines_total = ceil(n / cols);
	float colw = sz.x / cols;

	int scroll = 0;
	if (!demo)
	{
		mvd_list_rows_total = lines_total;
		mvd_list_rows_visible = lines_visible;
		// keep the watched player visible after a POV change
		if (mvd_pov != mvd_list_scroll_pov)
		{
			if (mvd_pov == 0)
				mvd_list_scroll_pov = 0;
			else
				for (int i = 0; i < n; ++i)
					if (mvd_list_ent[i] == mvd_pov)
					{
						int line = floor(i / cols);
						if (line < mvd_list_scroll) mvd_list_scroll = line;
						else if (line >= mvd_list_scroll + lines_visible) mvd_list_scroll = line - lines_visible + 1;
						mvd_list_scroll_pov = mvd_pov;
						break;
					}
		}
		mvd_list_scroll = bound(0, mvd_list_scroll, max(0, lines_total - lines_visible));
		scroll = mvd_list_scroll;
		mvd_row_count = 0;
	}

	bool hover_ok = !demo && DemoTimeline_WantsCursor() && cursor_active > 0;
	float gap = max(1, fontsize.x * 0.15);
	for (int i = scroll * cols; i < n && i < (scroll + lines_visible) * cols; ++i)
	{
		int k = i - scroll * cols;
		vector p = pos + vec2((k % cols) * colw, floor(k / cols) * rowh);
		vector rs = vec2(colw - gap, rowh - gap);
		if (demo)
		{
			MVD_DrawRow(p, rs, fontsize, sprintf("Player%d", i + 1), '1 1 1' * 0.6, false, 100, 50, false, (i == 1), false);
			continue;
		}
		int e = mvd_list_ent[i];
		int slot = e - 1;
		entity pl = playerslots[slot];
		vector col = teamplay ? Team_ColorRGB(pl.team) : '1 1 1' * 0.6;
		entity ec = entcs_receiver(slot);
		float h = ec ? GetResource(ec, RES_HEALTH) : 0;
		float ar = ec ? GetResource(ec, RES_ARMOR) : 0;
		entity cm = CSQCModel_server2csqc(slot);
		bool dead = cm && cm.csqcmodel_isdead;
		bool hovered = hover_ok && mvd_hover_row == mvd_row_count;
		MVD_DrawRow(p, rs, fontsize, entcs_GetName(slot), col, boolean(mvd_slot_flags[slot] & MVD_SLOTFLAG_BOT),
			h, ar, dead, (e == mvd_pov), hovered);
		if (mvd_row_count < MVD_MAX_ROWS)
		{
			mvd_row_pos[mvd_row_count] = HUD_Shift(p);
			mvd_row_size[mvd_row_count] = HUD_Scale(rs);
			mvd_row_entnum[mvd_row_count] = e;
			++mvd_row_count;
		}
	}

	// scroll indicators
	vector afs = fontsize * 0.8;
	if (scroll > 0)
		drawstring(vec2(pos.x + sz.x - afs.x, pos.y), "▲", afs, '1 1 1', panel_fg_alpha, DRAWFLAG_NORMAL);
	if (scroll + lines_visible < lines_total)
		drawstring(vec2(pos.x + sz.x - afs.x, pos.y + sz.y - afs.y), "▼", afs, '1 1 1', panel_fg_alpha, DRAWFLAG_NORMAL);
}

// ---- hooks of the demo timeline panel ----

float MVD_TimelinePre(vector panel_pos, vector panel_size, vector fontsize)
{
	MVD_LegendUpdate();
	float ih = MVD_IconsHeight(fontsize);
	MVD_DrawLegend(panel_pos, panel_size, fontsize, ih); // before the timeline: its tooltip may overlap
	return ih;
}

string MVD_TimelineCentre()
{
	return mvd_freecam ? _("Free camera") : ((mvd_pov > 0) ? entcs_GetName(mvd_pov - 1) : "");
}

string MVD_HelpText()
{
	return autocvar_hud_panel_demotimeline_list
		? _("LMB/RMB or Up/Down next/prev  TAB click a player  F free cam  L legend  Wheel list")
		: _("LMB/RMB, Up/Down or Wheel next/prev  TAB click a player  F free cam  L legend");
}

void MVD_TimelinePost(vector panel_pos, vector panel_size, float ih)
{
	mvd_rect_panel_pos = HUD_Shift(panel_pos);
	mvd_rect_panel_size = HUD_Scale(panel_size);
	mvd_rect_icons_h = HUD_Scale(vec2(0, ih)).y;
}
