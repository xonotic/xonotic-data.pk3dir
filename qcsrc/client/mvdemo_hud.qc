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
// Timeline: the watched player's name in the middle of the bar.
// Player list: the selectable players in scoreboard order; a click watches that player.
// The drawn rects are cached in mvd_rect_* / mvd_row_* for the hit tests in client/mvdemo.qc.

// line height of the list in the vertical layout, and of a list entry in the horizontal one
float MVD_RowHeight(vector fontsize)
{
	return fontsize.y * 1.5;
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

string MVD_TimelineCentre()
{
	return mvd_freecam ? _("Free camera") : ((mvd_pov > 0) ? entcs_GetName(mvd_pov - 1) : "");
}

string MVD_HelpText()
{
	return autocvar_hud_panel_demotimeline_list
		? _("LMB/RMB or Up/Down next/prev  TAB click a player  F free cam  Wheel list")
		: _("LMB/RMB, Up/Down or Wheel next/prev  TAB click a player  F free cam");
}

void MVD_TimelinePost(vector panel_pos, vector panel_size, float ih)
{
	mvd_rect_panel_pos = HUD_Shift(panel_pos);
	mvd_rect_panel_size = HUD_Scale(panel_size);
}
