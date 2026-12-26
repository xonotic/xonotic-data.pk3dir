#include "cl_tmayhem.qh"

#include <client/hud/panel/modicons.qh>

bool autocvar_hud_panel_modicons_tmayhem = false;

void HUD_Mod_TMayhem(vector myPos, vector mySize, bool should_draw)
{
	HUD_Mod_TeamScores_UpdateCache();

	if (!should_draw)
		return;

	mod_active = autocvar_hud_panel_modicons_tmayhem; // this mod function is opt-in since it's not very useful
	if (autocvar__hud_configure && !mod_active) // make up something, so the panel isn't empty & hidden
		mod_placeholder = mod_active = true;
	else if (!mod_active)
		return;
	else
		mod_placeholder = false;

	HUD_Mod_TableWithAR_Draw(myPos, mySize, team_count, 1, HUD_Mod_TeamScores_DrawItem);
}
