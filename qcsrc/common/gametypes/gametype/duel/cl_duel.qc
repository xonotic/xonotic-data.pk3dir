#include "cl_duel.qh"

#include <client/draw.qh>
#include <client/hud/panel/modicons.qh>
#include <client/shownames.qh>
#include <common/ent_cs.qh>
#include <common/resources/cl_resources.qh>
#include <common/weapons/_all.qh>

// Duel HUD mod icons
bool autocvar_hud_panel_modicons_duel = true;

int duel_count;
// Duelists' selected weapon and its ammo, only received while spectating
int duel_slot[2];
int duel_slot_health[2]; // max 65535
int duel_slot_armor[2]; // max 65535
int duel_slot_ammo[2]; // -1 = unlimited
Weapon duel_slot_weapon[2];

NET_HANDLE(ENT_CLIENT_DUEL_STATUSES, bool isNew)
{
	int sf = ReadByte();
	duel_count = ReadByte();
	for (int i = 0; i < duel_count; ++i)
	{
		duel_slot[i] = ReadByte();
		if (sf & SF_DUEL_WEPAMMO)
		{
			duel_slot_weapon[i] = ReadRegistered(Weapons);
			duel_slot_ammo[i] = ReadShort();
		}
		if (sf & SF_DUEL_HEALTH)
			duel_slot_health[i] = ReadShort();
		if (sf & SF_DUEL_ARMOR)
			duel_slot_armor[i] = ReadShort();
	}
	return true;
}

/// Draws a progressbar with an icon and number on it
void HUD_Mod_Duel_DrawBar(vector pos, vector size, string icon, int value, float maxvalue, vector barColor, bool vertical)
{
	float ratio = value / max(1, maxvalue);

	if (vertical) // only for the very tall layout
	{
		vector partSize = vec2(size.x, min(size.x, size.y * 0.2));
		vector barPos  = pos;
		vector barSize = size;
		barPos.y  += partSize.y;
		barSize.y -= partSize.y * 2;
		HUD_Panel_DrawProgressBar(barPos, barSize, "progressbar", ratio, true, 1, barColor, autocvar_hud_progressbar_alpha * panel_fg_alpha, DRAWFLAG_NORMAL);
		if (value <= 0)
			return;
		drawpic_aspect_skin(pos, icon, partSize, '1 1 1', panel_fg_alpha, DRAWFLAG_NORMAL);
		pos.y += size.y - partSize.y;
		drawstring_aspect(pos, itos(value), partSize, HUD_Get_Num_Color(value, maxvalue, true), panel_fg_alpha, DRAWFLAG_NORMAL);
		return;
	}

	HUD_Panel_DrawProgressBar(pos, size, "progressbar", ratio, false, 0, barColor, autocvar_hud_progressbar_alpha * panel_fg_alpha, DRAWFLAG_NORMAL);
	if (value <= 0)
		return;
	vector iconSize = vec2(min(size.x * (1/3), size.y), size.y);
	drawpic_aspect_skin(pos, icon, iconSize, '1 1 1', panel_fg_alpha, DRAWFLAG_NORMAL);
	size.x -= iconSize.x;
	pos.x  += iconSize.x;
	drawstring_aspect(pos, itos(value), size, HUD_Get_Num_Color(value, maxvalue, true), panel_fg_alpha, DRAWFLAG_NORMAL);
}

/// Draws the weapon icon with its ammo beside it or below it
void HUD_Mod_Duel_DrawWeapon(vector pos, vector size, Weapon wep, int ammo)
{
	if (!wep || wep == WEP_Null)
		return;

	// Draw the weapon icon
	vector iconSize = size;
	bool icon_beside = (size.x > 1.6 * size.y); // aspect ratio > 1.6
	if (icon_beside)
		iconSize.x *= 0.5; // icon takes half of the width
	else // icon below
		iconSize.y *= 2/3; // icon takes 2/3rds of the height
	drawpic_aspect_skin(pos, wep.model2, iconSize, '1 1 1', panel_fg_alpha, DRAWFLAG_NORMAL);

	if (wep.ammo_type == RES_NONE)
		return;

	// Draw the ammo number
	vector textPos  = pos;
	vector textSize = size;
	if (icon_beside)
	{
		textSize.x -= iconSize.x;
		textPos.x  += iconSize.x;
	}
	else
	{
		textSize.y -= iconSize.y;
		textPos.y  += iconSize.y;
	}

	vector textColor = HUD_Ammo_GetColor(ammo, ammo < 0, false);
	textColor = HUD_Ammo_GetColor_ForText(wep.ammo_type, textColor);
	string ammo_str = HUD_Ammo_GetText(ammo, ammo < 0);
	drawstring_aspect(textPos, ammo_str, textSize, textColor, panel_fg_alpha, DRAWFLAG_NORMAL);
}

/// Returns the playerslot of the duelist who isn't being spectated, or -1
int HUD_Mod_Duel_OtherPlayer()
{
	if (spectatee_status <= 0)
		return -1;

	int other = -1;
	bool spectating_duelist = false;
	for (int i = 0; i < maxclients; ++i)
	{
		if (!playerslots[i] || entcs_IsSpectating(i))
			continue;
		if (i == player_currententnum - 1)
			spectating_duelist = true;
		else
			other = i;
	}
	return (spectating_duelist ? other : -1);
}

void HUD_Mod_Duel(vector myPos, vector mySize, bool should_draw)
{
	if (!should_draw)
		return;

	int other = HUD_Mod_Duel_OtherPlayer();
	entity e = (other < 0) ? NULL : entcs_receiver(other);

	mod_active = (autocvar_hud_panel_modicons_duel && e && e.m_entcs_private);
	if (!mod_active)
	{
		if (autocvar__hud_configure) // we'll make up something, so the panel isn't empty
			mod_placeholder = mod_active = true;
		else
			return;
	}
	else
		mod_placeholder = false;

	Weapon weapon;
	string name = string_null;
	int health, armor, ammo;
	if (mod_placeholder)
	{
		strcpy(name, sprintf(_("Player %d"), 1));
		health = autocvar_hud_panel_healtharmor_maxhealth * (7/8);
		armor  = autocvar_hud_panel_healtharmor_maxarmor  * (1/4);
		weapon = WEP_VORTEX;
		ammo = 24;
	}
	else
	{
		strcpy(name, entcs_GetName(other));
		health = 0;
		armor = 0;
		weapon = NULL;
		ammo = 0;
		for (int i = 0; i < duel_count; ++i)
		{
			if (duel_slot[i] != other)
				continue;
			health = duel_slot_health[i];
			armor  = duel_slot_armor[i];
			weapon = duel_slot_weapon[i];
			ammo   = duel_slot_ammo[i];
		}
	}

	vector healthPos, armorPos, barSize, weaponPos, weaponSize, nameSize = mySize;
	float ar = mySize.x / mySize.y;
	bool vertical;
	if (ar > 6) // very wide: everything in one row (horizontally 30:25:25:20 for name:H:A:wep)
	{
		vertical = false;
		nameSize.x *= 0.3;
		barSize = vec2(mySize.x * 0.25, mySize.y);
		healthPos = myPos;
		healthPos.x += nameSize.x;
		armorPos = healthPos;
		armorPos.x += barSize.x;
		weaponPos = armorPos;
		weaponPos.x += barSize.x;
		weaponSize = vec2(mySize.x * 0.2, mySize.y);
	}
	else if (ar > 2) // wide: name on top, bars beside the weapon (vertically 1:1:1 for name:H:A, 1:2 for name:wep; horizontally 2:1 for bars:wep)
	{
		vertical = false;
		nameSize.y *= 1/3;
		barSize = vec2(mySize.x * (2/3), mySize.y * (1/3));
		healthPos = myPos;
		healthPos.y += nameSize.y;
		armorPos = healthPos;
		armorPos.y += barSize.y;
		weaponPos = healthPos;
		weaponPos.x += barSize.x;
		weaponSize = vec2(mySize.x - barSize.x, mySize.y - nameSize.y);
	}
	else if (ar > 0.8) // roughly square: everything stacked (vertically 20:25:25:30 for name:H:A:wep)
	{
		vertical = false;
		nameSize.y *= 0.2;
		barSize = vec2(mySize.x, mySize.y * 0.25);
		healthPos = myPos;
		healthPos.y += nameSize.y;
		armorPos = healthPos;
		armorPos.y += barSize.y;
		weaponPos = armorPos;
		weaponPos.y += barSize.y;
		weaponSize = vec2(mySize.x, mySize.y * 0.3);
	}
	else // tall: vertical bars side by side (vertically 15:60:25 for name:bars:wep)
	{
		vertical = true;
		nameSize.y *= 0.15;
		barSize = vec2(mySize.x * 0.5, mySize.y * 0.6);
		healthPos = myPos;
		healthPos.y += nameSize.y;
		armorPos = healthPos;
		armorPos.x += barSize.x;
		weaponPos = healthPos;
		weaponPos.y += barSize.y;
		weaponSize = vec2(mySize.x, mySize.y * 0.25);
	}

	drawcolorcodedstring_aspect(myPos, name, nameSize, panel_fg_alpha, DRAWFLAG_NORMAL);
	HUD_Mod_Duel_DrawBar(healthPos, barSize, "health", health, autocvar_hud_panel_healtharmor_maxhealth, autocvar_hud_progressbar_health_color, vertical);
	HUD_Mod_Duel_DrawBar(armorPos,  barSize, "armor",  armor,  autocvar_hud_panel_healtharmor_maxarmor,  autocvar_hud_progressbar_armor_color,  vertical);
	HUD_Mod_Duel_DrawWeapon(weaponPos, weaponSize, weapon, ammo);
}
