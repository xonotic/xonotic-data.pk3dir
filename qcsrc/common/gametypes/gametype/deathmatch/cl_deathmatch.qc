#include "cl_deathmatch.qh"

#include <client/hud/panel/modicons.qh>

bool autocvar_hud_panel_modicons_dm = false;

float playerscores_primary_cache; ///< Cache of pl.(scores(ps_primary))
float playerscores_primary_change_time; ///< Time when playerscores_primary_cache last changed

void HUD_Mod_DM(vector myPos, vector mySize, bool should_draw)
{
	bool score_to_show = !(spectatee_status == -1 && entcs_GetSpecState(player_localnum) == ENTCS_SPEC_PURE)
		&& playerslots[player_currententnum - 1];
	if (score_to_show)
	{
		float new_score = playerslots[player_currententnum - 1].scores(ps_primary);
		if (playerscores_primary_cache != new_score)
		{
			playerscores_primary_cache = new_score;
			playerscores_primary_change_time = time;
		}
	}

	if (!should_draw)
		return;

	mod_active = (score_to_show && autocvar_hud_panel_modicons_dm); // this mod function is opt-in since it's not very useful
	if (autocvar__hud_configure && !mod_active) // make up something, so the panel isn't empty & hidden
		mod_placeholder = mod_active = true;
	else if (!mod_active)
		return;
	else
		mod_placeholder = false;

	// draw text
	string stat = mod_placeholder ? "13" : ftos(playerscores_primary_cache);
	float f;
	if (autocvar_hud_panel_modicons_animations)
	{
		f = bound(0, (time - playerscores_primary_change_time) * 2, 1);
		if (f < 1)
			drawstring_aspect_expanding(myPos, stat, mySize, '1 1 1', panel_fg_alpha, DRAWFLAG_NORMAL, f);
	}
	else
		f = 1;
	drawstring_aspect(myPos, stat, mySize, '1 1 1', panel_fg_alpha * f, DRAWFLAG_NORMAL);
}
