#include "mvdemo_slots.qh"

#include <client/hud/hud.qh>
#include <client/hud/panel/racetimer.qh>
#include <client/main.qh>
#include <client/mvdemo.qh>
#include <client/view.qh>
#include <common/ent_cs.qh>
#include <common/gametypes/gametype/survival/cl_survival.qh>
#include <common/items/inventory.qh>
#include <common/mutators/mutator/status_effects/status_effects.qh>
#include <common/mutators/mutator/waypoints/waypointsprites.qh>
#include <common/notifications/all.qh>
#include <common/weapons/_all.qh>
#include <common/wepent.qh>

// Per-player stores of owner-tagged recorder data.
//
// Lifetime: a store belongs to an entnum, not to a connection. The networked entities that feed it
// (ClientData, accuracy, inventory, status effects, weapon entities) belong to one connection, and
// the server removes them when the player leaves, before the slot can be reused, so their entremove
// functions clear what they put into the store. MVD_SlotStoreReset() (slot reuse seen through the
// engine's roster) only drops data whose source entity is gone: it runs a frame after the new
// occupant's first messages may already have arrived, and must not wipe those.

entity mvd_slot[MVD_MAXSLOTS];
entity mvd_slot_scratch;   // owners outside 1..maxclients: parsed into, never applied
int mvd_applied_pov = -1;  // POV of the last Multiview_ApplyPOV
int mvd_cd_teamnagger;     // team size warning threshold from the last ClientData (server-wide)

// ClientData
.int mvd_cd_flags;
.int mvd_cd_spectatee;
.int mvd_cd_numspecs;
.int mvd_cd_speclist[MAX_SPECTATORS];
.bool mvd_cd_valid;
.entity mvd_cd_src;
// inventory and status effects: the networked entities themselves
.entity mvd_inventory;
.entity mvd_statuseffects;
// accuracy, same encoding as weapon_accuracy[]
.float mvd_acc[REGISTRY_MAX(Weapons)];
.bool mvd_acc_valid;
.entity mvd_acc_src;
// weapon entity stores, one per weapon slot, fields as viewmodels[]
.entity mvd_wepent[MAX_WEAPONSLOTS];
.entity mvd_wepent_src; // on a store: the networked weapon entity that writes it

int MVD_POV()
{
	return mvd_active ? mvd_pov : 0;
}

bool MVD_OwnerVisible(int owner)
{
	return mvd_active ? (owner > 0 && owner == mvd_pov) : false;
}

void MVD_StoreClearClientData(entity s)
{
	s.mvd_cd_flags = 0;
	s.mvd_cd_spectatee = 0;
	s.mvd_cd_numspecs = 0;
	for (int i = 0; i < MAX_SPECTATORS; ++i)
		s.mvd_cd_speclist[i] = 0;
	s.mvd_cd_valid = false;
	s.mvd_cd_src = NULL;
}

void MVD_StoreClearAccuracy(entity s)
{
	for (int w = 0; w < REGISTRY_MAX(Weapons); ++w)
		s.mvd_acc[w] = -1;
	s.mvd_acc_valid = false;
	s.mvd_acc_src = NULL;
}

entity MVD_Slot(int owner)
{
	if (owner < 1 || owner > MVD_MAXSLOTS || owner > maxclients)
	{
		if (!mvd_slot_scratch)
		{
			mvd_slot_scratch = new_pure(mvd_slot_scratch);
			MVD_StoreClearClientData(mvd_slot_scratch);
			MVD_StoreClearAccuracy(mvd_slot_scratch);
		}
		return mvd_slot_scratch;
	}
	entity s = mvd_slot[owner - 1];
	if (!s)
	{
		s = mvd_slot[owner - 1] = new_pure(mvd_slot);
		s.mvd_owner = owner;
		MVD_StoreClearClientData(s);
		MVD_StoreClearAccuracy(s);
	}
	return s;
}

// a networked entity that fed a store is still alive and still belongs to that owner
bool MVD_SrcValid(entity src, int owner)
{
	return src && !wasfreed(src) && src.enttype && src.mvd_owner == owner;
}

void MVD_SlotStoreReset(int owner)
{
	if (owner < 1 || owner > MVD_MAXSLOTS) return;
	entity s = mvd_slot[owner - 1];
	if (!s) return;
	if (!MVD_SrcValid(s.mvd_cd_src, owner))
		MVD_StoreClearClientData(s);
	if (!MVD_SrcValid(s.mvd_acc_src, owner))
		MVD_StoreClearAccuracy(s);
	if (!MVD_SrcValid(s.mvd_inventory, owner))
		s.mvd_inventory = NULL;
	if (!MVD_SrcValid(s.mvd_statuseffects, owner))
		s.mvd_statuseffects = NULL;
	for (int slot = 0; slot < MAX_WEAPONSLOTS; ++slot)
	{
		entity st = s.mvd_wepent[slot];
		if (st && !MVD_SrcValid(st.mvd_wepent_src, owner))
		{
			MVD_WepClear(st);
			st.mvd_wepent_src = NULL;
		}
	}
	if (owner == mvd_applied_pov)
		mvd_applied_pov = -1; // re-apply everything for the new occupant
}

void MVD_SlotStoresClear()
{
	for (int i = 0; i < MVD_MAXSLOTS; ++i)
	{
		entity s = mvd_slot[i];
		if (!s) continue;
		for (int slot = 0; slot < MAX_WEAPONSLOTS; ++slot)
			if (s.mvd_wepent[slot])
				delete(s.mvd_wepent[slot]);
		delete(s);
		mvd_slot[i] = NULL;
	}
	if (mvd_slot_scratch)
	{
		for (int slot = 0; slot < MAX_WEAPONSLOTS; ++slot)
			if (mvd_slot_scratch.mvd_wepent[slot])
				delete(mvd_slot_scratch.mvd_wepent[slot]);
		delete(mvd_slot_scratch);
		mvd_slot_scratch = NULL;
	}
	mvd_applied_pov = -1;
}

// ---- ClientData ----

void MVD_ApplyClientData(entity s)
{
	if (s && s.mvd_cd_valid)
	{
		int f = s.mvd_cd_flags;
		scoreboard_showscores_force = (f & BIT(0));
		spectatorbutton_zoom = (f & BIT(2));
		observe_blocked = (f & BIT(3));
		teamnagger = (f & 0x60) >> 5;
		num_spectators = s.mvd_cd_numspecs;
		for (int i = 0; i < MAX_SPECTATORS; ++i)
			spectatorlist[i] = s.mvd_cd_speclist[i];
	}
	else
	{
		// free camera, or no data for this player yet: an observer's view
		scoreboard_showscores_force = false;
		spectatorbutton_zoom = false;
		observe_blocked = false;
		teamnagger = mvd_cd_teamnagger; // the same for every player
		num_spectators = 0;
		for (int i = 0; i < MAX_SPECTATORS; ++i)
			spectatorlist[i] = 0;
	}
}

void MVD_ClientData_Remove(entity this)
{
	entity s = MVD_Slot(this.mvd_owner);
	if (s.mvd_cd_src == this)
		MVD_StoreClearClientData(s);
}

bool MVD_ClientData_Read(entity this)
{
	int owner = ReadByte();
	entity s = MVD_Slot(owner);
	int f = ReadByte();
	s.mvd_cd_flags = f;
	s.mvd_cd_spectatee = (f & BIT(1)) ? ReadByte() : 0;
	for (int i = 0; i < MAX_SPECTATORS; ++i)
		s.mvd_cd_speclist[i] = 0;
	s.mvd_cd_numspecs = 0;
	if (f & BIT(4))
	{
		// count, then at most MAX_SPECTATORS entnums (server/client.qc WriteSpectators)
		s.mvd_cd_numspecs = ReadByte();
		int limit = min(s.mvd_cd_numspecs, MAX_SPECTATORS);
		for (int i = 0; i < limit; ++i)
			s.mvd_cd_speclist[i] = ReadByte() - 1;
	}
	if (f & BIT(7))
		ReadString(); // the ignore list is never recorded; consumed to stay in sync
	s.mvd_cd_valid = true;
	s.mvd_cd_src = this;
	mvd_cd_teamnagger = (f & 0x60) >> 5;
	this.mvd_owner = owner;
	this.entremove = MVD_ClientData_Remove;
	if (MVD_OwnerVisible(owner))
		MVD_ApplyClientData(s);
	return true;
}

// ---- accuracy ----

void MVD_ApplyAccuracy(entity s)
{
	bool valid = (s && s.mvd_acc_valid);
	for (int w = 0; w <= WEP_LAST - WEP_FIRST; ++w)
		weapon_accuracy[w] = valid ? s.mvd_acc[w] : -1;
}

void MVD_Accuracy_Remove(entity this)
{
	entity s = MVD_Slot(this.mvd_owner);
	if (s.mvd_acc_src == this)
		MVD_StoreClearAccuracy(s);
}

bool MVD_Accuracy_Read(entity this)
{
	int owner = ReadByte();
	entity s = MVD_Slot(owner);
	int sf = ReadInt24_t();
	s.mvd_acc_src = this;
	this.mvd_owner = owner;
	this.entremove = MVD_Accuracy_Remove;
	if (sf == 0)
	{
		// no data (not fired yet, or the player does not share accuracy)
		for (int w = 0; w <= WEP_LAST - WEP_FIRST; ++w)
			s.mvd_acc[w] = -1;
		s.mvd_acc_valid = false;
	}
	else
	{
		// same decoding as the live reader (client/main.qc)
		int f = 1;
		for (int w = 0; w <= WEP_LAST - WEP_FIRST; ++w)
		{
			if (sf & f)
			{
				int b = ReadByte();
				if (b == 0)
					s.mvd_acc[w] = -1;
				else if (b == 255)
					s.mvd_acc[w] = 1.0;
				else
					s.mvd_acc[w] = (b - 1.0) / 100.0;
			}
			f = (f == 0x800000) ? 1 : f * 2;
		}
		s.mvd_acc_valid = true;
	}
	if (MVD_OwnerVisible(owner))
		MVD_ApplyAccuracy(s);
	return true;
}

// ---- inventory and status effects ----

void MVD_Inventory_Remove(entity this)
{
	entity s = MVD_Slot(this.mvd_owner);
	if (s.mvd_inventory == this)
		s.mvd_inventory = NULL;
	if (g_inventory == this)
		g_inventory = NULL;
}

void MVD_Inventory_Attach(entity this, int owner)
{
	MVD_Slot(owner).mvd_inventory = this;
	this.mvd_owner = owner;
	this.entremove = MVD_Inventory_Remove;
}

void MVD_StatusEffects_Remove(entity this)
{
	entity s = MVD_Slot(this.mvd_owner);
	if (s.mvd_statuseffects == this)
		s.mvd_statuseffects = NULL;
	if (g_statuseffects == this)
		g_statuseffects = NULL;
}

void MVD_StatusEffects_Attach(entity this, int owner)
{
	MVD_Slot(owner).mvd_statuseffects = this;
	this.mvd_owner = owner;
	this.entremove = MVD_StatusEffects_Remove;
}

// ---- weapon entities ----

entity MVD_WepentStore(int owner, int slot, entity src)
{
	entity s = MVD_Slot(owner);
	slot = bound(0, slot, MAX_WEAPONSLOTS - 1);
	entity st = s.mvd_wepent[slot];
	if (!st)
	{
		st = s.mvd_wepent[slot] = new_pure(mvd_wepent_store);
		st.mvd_owner = owner;
		st.m_wepent_slot = slot;
		MVD_WepClear(st);
	}
	if (src)
		st.mvd_wepent_src = src;
	return st;
}

void MVD_Wepent_Remove(entity this)
{
	entity st = MVD_Slot(this.mvd_owner).mvd_wepent[bound(0, this.m_wepent_slot, MAX_WEAPONSLOTS - 1)];
	if (st && (st.mvd_wepent_src == this || !st.mvd_wepent_src))
	{
		MVD_WepClear(st);
		st.mvd_wepent_src = NULL;
		if (MVD_OwnerVisible(this.mvd_owner))
			MVD_WepCopy(viewmodels[st.m_wepent_slot], st);
	}
}

// ---- applying the watched player's stores ----

void Multiview_ApplyPOV(int pov)
{
	if (!mvd_stream)
		return; // no MV blocks in this file: the ordinary readers own the globals
	bool changed = (pov != mvd_applied_pov);
	mvd_applied_pov = pov;
	entity s = (pov >= 1 && pov <= MVD_MAXSLOTS && pov <= maxclients) ? mvd_slot[pov - 1] : NULL;

	MVD_ApplyClientData(s);
	g_inventory = s ? s.mvd_inventory : NULL;
	g_statuseffects = s ? s.mvd_statuseffects : NULL;
	MVD_ApplyAccuracy(s);
	for (int slot = 0; slot < MAX_WEAPONSLOTS; ++slot)
	{
		entity st = s ? s.mvd_wepent[slot] : NULL;
		if (st)
			MVD_WepCopy(viewmodels[slot], st);
		else
			MVD_WepClear(viewmodels[slot]); // free camera or no weapon yet: no viewmodel is drawn
	}
	if (changed)
		MVD_Survival_Apply();
}

// ---- notifications ----

bool MVD_NotifVisible(int b, int r, int t)
{
	int P = MVD_POV();
	bool same_team;
	if (P > 0 && r == P)
		same_team = true; // the recipient itself
	else if (!teamplay)
		same_team = (P > 0 && t == 255); // without teams every player has .team -1 on the server
	else
		same_team = (P > 0 && t > 0 && t != 255 && t == entcs_GetTeam(P - 1) + 1);

	if (b == ORDINAL(NOTIF_ONE))
		return (P > 0 && r == P);
	if (b == ORDINAL(NOTIF_ONE_ONLY))
		return (P > 0 && r == P && autocvar_cl_mvdemo_notify_as_player);
	if (b == ORDINAL(NOTIF_TEAM))
		return same_team;
	if (b == ORDINAL(NOTIF_TEAM_EXCEPT))
		return (P > 0 && r != P && same_team);
	if (b == ORDINAL(NOTIF_ALL))
		return true;
	if (b == ORDINAL(NOTIF_ALL_EXCEPT))
		return (P == 0 || r != P);
	return false;
}

bool MVD_NotifIsTransient(int net_type)
{
	return (net_type == ORDINAL(MSG_ANNCE) || net_type == ORDINAL(MSG_INFO));
}

// ---- test output ----

string MVD_InventoryText(entity inv)
{
	if (!inv) return "-";
	string s = "";
	FOREACH(Items, inv.(inv_items[it.m_id]), {
		s = strcat(s, ((s == "") ? "" : ","), sprintf("%s:%d", it.netname, inv.(inv_items[it.m_id])));
	});
	return (s == "") ? "empty" : s;
}

string MVD_AccuracyText(entity s)
{
	if (!s || !s.mvd_acc_valid) return "-";
	string t = "";
	for (int w = 0; w <= WEP_LAST - WEP_FIRST; ++w)
		if (s.mvd_acc[w] >= 0)
			t = strcat(t, ((t == "") ? "" : ","), sprintf("%d:%d", w, rint(s.mvd_acc[w] * 100)));
	return (t == "") ? "none" : t;
}

// nothing of a connection left in the store (its sources were removed)
bool MVD_StoreEmpty(entity s)
{
	if (s.mvd_cd_valid || s.mvd_acc_valid || s.mvd_inventory || s.mvd_statuseffects)
		return false;
	for (int slot = 0; slot < MAX_WEAPONSLOTS; ++slot)
		if (s.mvd_wepent[slot] && s.mvd_wepent[slot].mvd_wepent_src)
			return false;
	return true;
}

void MVD_PrintStores()
{
	LOG_INFO(strcat(sprintf("mvdemo: stores pov=%d applied=%d stream=%d ", MVD_POV(), mvd_applied_pov, mvd_stream),
		sprintf("qcversion=%d maxclients=%d ", mvd_stream_qcversion, mvd_stream_maxclients),
		sprintf("notif_delivered=%d notif_dropped=%d", mvd_notif_delivered, mvd_notif_dropped)));
	for (int i = 0; i < MVD_MAXSLOTS; ++i)
	{
		entity s = mvd_slot[i];
		if (!s || MVD_StoreEmpty(s)) continue; // a store left behind by a player who left: as after a key load
		string w = "";
		for (int slot = 0; slot < MAX_WEAPONSLOTS; ++slot)
		{
			entity st = s.mvd_wepent[slot];
			w = strcat(w, sprintf(" wep%d=%s", slot, (st && st.activeweapon && st.activeweapon != WEP_Null) ? st.activeweapon.netname : "-"));
		}
		LOG_INFO(strcat(sprintf("mvdemo: slot %d team=%d cd=%s specs=%d ", i + 1, entcs_GetTeam(i), (s.mvd_cd_valid ? itos(s.mvd_cd_flags) : "-"), s.mvd_cd_numspecs),
			sprintf("se=%d acc=%s", etof(s.mvd_statuseffects), MVD_AccuracyText(s)), w,
			sprintf(" inv=%s", MVD_InventoryText(s.mvd_inventory))));
	}
	int wp_rec = 0, wp_vis = 0, wp_radar = 0, wp_help = 0;
	FOREACH_ENTITY(it.mvd_wp_isrec, {
		++wp_rec;
		if (!MVD_WaypointVisible(it)) continue;
		++wp_vis;
		if (MVD_WaypointHideflags(it) & 2) ++wp_radar;
		if (MVD_WaypointHelpme(it) > time) ++wp_help;
	});
	LOG_INFO(strcat(sprintf("mvdemo: waypoints rec=%d visible=%d radaronly=%d helpme=%d ", wp_rec, wp_vis, wp_radar, wp_help),
		sprintf("damagetext shown=%d dropped=%d", mvd_dt_shown, mvd_dt_dropped)));
	string aw = "";
	for (int slot = 0; slot < MAX_WEAPONSLOTS; ++slot)
		aw = strcat(aw, sprintf(" wep%d=%s", slot, (viewmodels[slot].activeweapon && viewmodels[slot].activeweapon != WEP_Null) ? viewmodels[slot].activeweapon.netname : "-"));
	LOG_INFO(strcat(sprintf("mvdemo: applied inv_owner=%d se_owner=%d ", (g_inventory ? g_inventory.mvd_owner : 0), (g_statuseffects ? g_statuseffects.mvd_owner : 0)),
		sprintf("specs=%d zoombutton=%d showscores=%d", num_spectators, spectatorbutton_zoom, scoreboard_showscores_force), aw,
		sprintf(" inv=%s", MVD_InventoryText(g_inventory))));
}
