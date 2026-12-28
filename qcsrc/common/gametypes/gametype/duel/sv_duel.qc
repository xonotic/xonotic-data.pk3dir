#include "sv_duel.qh"

#include <common/resources/sv_resources.qh>
#include <common/weapons/_all.qh>
#include <common/wepent.qh>

// Duelists' selected weapon and its ammo, networked only to spectators
int duel_count;
int duel_slot[2];
int duel_slot_health[2];
int duel_slot_armor[2];
int duel_slot_ammo[2]; // -1 = unlimited
Weapon duel_slot_weapon[2];

bool DuelStatuses_SendEntity(entity this, entity to, int sf)
{
	WriteHeader(MSG_ENTITY, ENT_CLIENT_DUEL_STATUSES);
	WriteByte(MSG_ENTITY, sf);
	WriteByte(MSG_ENTITY, duel_count);
	for (int i = 0; i < duel_count; ++i)
	{
		WriteByte(MSG_ENTITY, duel_slot[i]);
		if (sf & SF_DUEL_WEPAMMO)
		{
			WriteRegistered(Weapons, MSG_ENTITY, duel_slot_weapon[i]); // networked so ammo is always in sync
			WriteShort(MSG_ENTITY, duel_slot_ammo[i]);
		}
		if (sf & SF_DUEL_HEALTH)
			WriteShort(MSG_ENTITY, duel_slot_health[i]);
		if (sf & SF_DUEL_ARMOR)
			WriteShort(MSG_ENTITY, duel_slot_armor[i]);
	}
	return true;
}

bool DuelStatuses_Customize(entity this, entity client)
{
	return IS_SPEC(client); // don't send this info to anyone who's playing
}

entity duelStatuses;
void Duel_Initialize()
{
	if (duelStatuses)
	{
		backtrace("Can't spawn duelStatuses again!");
		return;
	}
	Net_LinkEntity(duelStatuses = new_pure(duelStatuses), false, 0, DuelStatuses_SendEntity);
	setcefc(duelStatuses, DuelStatuses_Customize);
}

MUTATOR_HOOKFUNCTION(duel, SV_StartFrame)
{
	Weapon wep;
	int slot, health, armor, ammo;
	int player_count = 0;
	FOREACH_CLIENT(IS_PLAYER(it) && player_count < 2,
	{
		slot = etof(it) - 1;
		wep = it.(weaponentities[0]).m_switchweapon;
		health = bound(0, ceil(GetResource(it, RES_HEALTH)), BITS(16));
		armor  = bound(0, ceil(GetResource(it, RES_ARMOR)),  BITS(16));
		ammo = 0;
		if (wep.ammo_type != RES_NONE)
			ammo = (it.items & IT_UNLIMITED_AMMO)
				? -1
				: bound(0, ceil(GetResource(it, wep.ammo_type)), BITS(16 - 1));

		if (duel_slot[player_count] != slot)
		{
			duel_slot[player_count] = slot;
			duelStatuses.SendFlags = 0xFFFFFF;
		}
		if (duel_slot_weapon[player_count] != wep || duel_slot_ammo[player_count] != ammo)
		{
			duel_slot_weapon[player_count] = wep;
			duel_slot_ammo[player_count] = ammo;
			duelStatuses.SendFlags |= SF_DUEL_WEPAMMO;
		}
		if (duel_slot_health[player_count] != health)
		{
			duel_slot_health[player_count] = health;
			duelStatuses.SendFlags |= SF_DUEL_HEALTH;
		}
		if (duel_slot_armor[player_count] != armor)
		{
			duel_slot_armor[player_count] = armor;
			duelStatuses.SendFlags |= SF_DUEL_ARMOR;
		}
		++player_count;
	});

	if (duel_count != player_count)
	{
		duel_count = player_count;
		duelStatuses.SendFlags = 0xFFFFFF;
	}
}

MUTATOR_HOOKFUNCTION(duel, GetPlayerLimit)
{
	M_ARGV(0, int) = 2; // duel is always 1v1!
}

MUTATOR_HOOKFUNCTION(duel, Scores_CountFragsRemaining)
{
	// announce remaining frags?
	return true;
}

MUTATOR_HOOKFUNCTION(duel, FilterItemDefinition)
{
	entity definition = M_ARGV(0, entity);

	if(definition.instanceOfPowerup)
	{
		return !autocvar_g_duel_with_powerups;
	}
}
