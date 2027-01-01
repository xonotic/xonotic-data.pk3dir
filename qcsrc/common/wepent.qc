#include "wepent.qh"
#include <common/mvdemo.qh>

#define WEPENT_SET_NORMAL(var, x) MACRO_BEGIN \
	var = x; \
MACRO_END

// #define PROP(public, fld, set, sv, cl)
#define WEPENT_NETPROPS(PROP) PROP(false, sv_entnum, WEPENT_SET_NORMAL, {}, {}) /* sentinel */ \
	PROP(false, m_switchweapon, WEPENT_SET_NORMAL, \
	{ WriteRegistered(Weapons, chan, this.m_switchweapon); }, \
	{ wepent_dest.switchweapon = ReadRegistered(Weapons); }) \
    \
    PROP(false, m_switchingweapon, WEPENT_SET_NORMAL, \
	{ WriteRegistered(Weapons, chan, this.m_switchingweapon); }, \
	{ wepent_dest.switchingweapon = ReadRegistered(Weapons); }) \
    \
    PROP(false, m_weapon, WEPENT_SET_NORMAL, \
	{ WriteRegistered(Weapons, chan, this.m_weapon); }, \
	{ wepent_dest.activeweapon = ReadRegistered(Weapons); }) \
    \
    PROP(false, m_alpha, WEPENT_SET_NORMAL, \
	{ WriteByte(chan, rint(bound(-1, 254 * this.m_alpha, 254) - -1)); }, \
	{ wepent_dest.m_alpha = (ReadByte() + -1) / 254; }) \
    \
    PROP(false, vortex_charge, WEPENT_SET_NORMAL, \
	{ WriteByte(chan, this.vortex_charge * 255); }, \
	{ wepent_dest.vortex_charge = ReadByte() / 255; }) \
    \
    PROP(false, oknex_charge, WEPENT_SET_NORMAL, \
	{ WriteByte(chan, this.oknex_charge * 16); }, \
	{ wepent_dest.oknex_charge = ReadByte() / 16; }) \
    \
    PROP(false, m_gunalign, WEPENT_SET_NORMAL, \
	{ WriteByte(chan, this.m_gunalign); }, \
	{ wepent_dest.m_gunalign = ReadByte(); }) \
    \
    PROP(false, porto_v_angle_held, WEPENT_SET_NORMAL, \
	{ WriteByte(chan, this.porto_v_angle_held); if(this.porto_v_angle_held) { \
		 WriteAngleVector2D(chan, this.owner.porto_v_angle); \
		} }, \
	{ wepent_dest.angles_held_status = ReadByte(); if(wepent_dest.angles_held_status) { \
		wepent_dest.angles_held = ReadAngleVector2D(); } \
		else { wepent_dest.angles_held = '0 0 0'; } }) \
    \
    PROP(false, tuba_instrument, WEPENT_SET_NORMAL, \
	{ WriteByte(chan, this.tuba_instrument); }, \
	{ wepent_dest.tuba_instrument = ReadByte(); }) \
    \
    PROP(false, hagar_load, WEPENT_SET_NORMAL, \
	{ WriteByte(chan, this.hagar_load); }, \
	{ wepent_dest.hagar_load = ReadByte(); }) \
    \
    PROP(false, minelayer_mines, WEPENT_SET_NORMAL, \
	{ WriteByte(chan, this.minelayer_mines); }, \
	{ wepent_dest.minelayer_mines = ReadByte(); }) \
    \
    PROP(false, arc_heat_percent, WEPENT_SET_NORMAL, \
	{ WriteByte(chan, this.arc_heat_percent * 255); }, \
	{ wepent_dest.arc_heat_percent = ReadByte() / 255; }) \
    \
    PROP(false, vortex_chargepool_ammo, WEPENT_SET_NORMAL, \
	{ WriteByte(chan, this.vortex_chargepool_ammo * 16); }, \
	{ wepent_dest.vortex_chargepool_ammo = ReadByte() / 16; }) \
    \
	PROP(false, oknex_chargepool_ammo, WEPENT_SET_NORMAL, \
	{ WriteByte(chan, this.oknex_chargepool_ammo * 16); }, \
	{ wepent_dest.oknex_chargepool_ammo = ReadByte() / 16; }) \
    \
	PROP(false, clip_load, WEPENT_SET_NORMAL, \
	{ WriteShort(chan, this.clip_load); }, \
	{ wepent_dest.clip_load = ReadShort(); }) \
    \
    PROP(false, clip_size, WEPENT_SET_NORMAL, \
	{ WriteShort(chan, this.clip_size); }, \
	{ wepent_dest.clip_size = ReadShort(); }) \
    \
    PROP(false, skin, WEPENT_SET_NORMAL, \
	{ WriteShort(chan, this.skin); }, \
	{ wepent_dest.m_skin = ReadShort(); }) \
    \
	/**/

#ifdef SVQC

	int WEPENT_PUBLICMASK = 0;
	STATIC_INIT(WEPENT_PUBLICMASK)
	{
		int i = 0;
		#define X(public, fld, set, sv, cl) { \
			if (public) { \
				WEPENT_PUBLICMASK |= BIT(i); \
			} \
			++i; \
		}
		WEPENT_NETPROPS(X);
	#undef X
		if (i >= BITS(24 - 1)) LOG_FATAL("Exceeded WEPENT_NETPROPS limit");
	}

	bool _wepent_send(entity this, entity to, int sf, int chan)
	{
		// multiview demo recorder: every player's weapon state, tagged with the player
		bool mv = (chan == MSG_ENTITY && IS_RECORDER(to));
		entity mv_owner = this.owner.owner; // wepent.owner = weaponentity, its .owner = player
		if (mv && !IS_CLIENT(mv_owner))
			return false;
		sf |= this.m_forceupdate;
		if (!mv)
			this.m_forceupdate = 0; // the recorder path is pure
		if (chan == MSG_ENTITY)
		{
			if (mv)
				WriteMVPrefix(chan);
			WriteHeader(chan, ENT_CLIENT_WEPENT);
		}
		else
			WriteHeader(chan, CLIENT_WEPENT);
		if (mv)
			WriteByte(chan, etof(mv_owner)); // MV block: owner entnum
		.entity weaponentity = this.owner.weaponentity_fld;
		WriteByte(chan, weaponslot(weaponentity));
		WriteInt24_t(chan, sf);
		int i = 0;
		#define X(public, fld, set, sv, cl) { \
			if (sf & BIT(i)) { \
				sv; \
			} \
			++i; \
		}
		WEPENT_NETPROPS(X);
	#undef X
		return true;
	}

	bool wepent_send(entity this, entity to, int sf)
	{
		return _wepent_send(this, to, sf, MSG_ENTITY);
	}

	void wepent_think(entity this)
	{
		if(wasfreed(this.owner) || !this.owner)
		{
			delete(this);
			return;
		}

		this.nextthink = time;

		entity o = this.owner;

		int i = 0;
		#define X(public, fld, set, sv, cl) { \
			if (this.fld != o.fld) { \
				set(this.fld, o.fld); \
				this.SendFlags |= BIT(i); \
			} \
			++i; \
		}
		WEPENT_NETPROPS(X);
	#undef X
	}

	bool wepent_customize(entity this, entity client)
	{
		if (IS_RECORDER(client))
			return true; // superset: the recorder gets every player's weapon
		entity e = WaypointSprite_getviewentity(client);
		.entity weaponentity = this.owner.weaponentity_fld;
		return e.(weaponentity) == this.owner;
	}

	void wepent_link(entity wep)
	{
		entity e = new_pure(wepent_sender);
		e.owner = wep;
		setthink(e, wepent_think);
		e.nextthink = time;
		//e.drawonlytoclient = wep.owner;
		setcefc(e, wepent_customize);
		Net_LinkEntity(e, false, 0, wepent_send);
	}

#endif

#ifdef CSQC

	#include <client/mvdemo.qh>

	bool ReadWepent(entity this)
	{
		// multiview demo recorder copy (net_mv, ENT_CLIENT_WEPENT only): every player's weapon
		// state, tagged with the player; it goes to that player's store, never directly to viewmodels[]
		int owner = net_mv ? ReadByte() : 0;
		int slot = ReadByte();
		if (owner)
		{
			wepent_dest = MVD_WepentStore(owner, slot, this);
			if (this)
			{
				this.m_wepent_slot = slot;
				this.mvd_owner = owner;
				this.entremove = MVD_Wepent_Remove;
			}
		}
		else
		{
			wepent_dest = viewmodels[slot];
			this.m_wepent_slot = slot;
			viewmodels[slot].m_wepent_slot = slot;
		}
		int sf = ReadInt24_t();
		int i = 0;
		#define X(public, fld, set, sv, cl) { \
			if (sf & BIT(i)) { \
				cl; \
			} \
			++i; \
		}
		WEPENT_NETPROPS(X);
	#undef X
		if (owner && MVD_OwnerVisible(owner))
			MVD_WepCopy(viewmodels[slot], wepent_dest); // the watched player: no one-frame lag
		return true;
	}

	// keep in sync with the cl parts of WEPENT_NETPROPS (every field they write)
	void MVD_WepCopy(entity dst, entity src)
	{
		dst.switchweapon = src.switchweapon;
		dst.switchingweapon = src.switchingweapon;
		dst.activeweapon = src.activeweapon;
		dst.m_alpha = src.m_alpha;
		dst.vortex_charge = src.vortex_charge;
		dst.oknex_charge = src.oknex_charge;
		dst.m_gunalign = src.m_gunalign;
		dst.angles_held_status = src.angles_held_status;
		dst.angles_held = src.angles_held;
		dst.tuba_instrument = src.tuba_instrument;
		dst.hagar_load = src.hagar_load;
		dst.minelayer_mines = src.minelayer_mines;
		dst.arc_heat_percent = src.arc_heat_percent;
		dst.vortex_chargepool_ammo = src.vortex_chargepool_ammo;
		dst.oknex_chargepool_ammo = src.oknex_chargepool_ammo;
		dst.clip_load = src.clip_load;
		dst.clip_size = src.clip_size;
		dst.m_skin = src.m_skin;
	}

	// keep in sync with MVD_WepCopy
	void MVD_WepClear(entity dst)
	{
		dst.switchweapon = WEP_Null;
		dst.switchingweapon = WEP_Null;
		dst.activeweapon = WEP_Null;
		dst.m_alpha = 0;
		dst.vortex_charge = 0;
		dst.oknex_charge = 0;
		dst.m_gunalign = 0;
		dst.angles_held_status = false;
		dst.angles_held = '0 0 0';
		dst.tuba_instrument = 0;
		dst.hagar_load = 0;
		dst.minelayer_mines = 0;
		dst.arc_heat_percent = 0;
		dst.vortex_chargepool_ammo = 0;
		dst.oknex_chargepool_ammo = 0;
		dst.clip_load = 0;
		dst.clip_size = 0;
		dst.m_skin = 0;
	}

	NET_HANDLE(ENT_CLIENT_WEPENT, bool isnew)
	{
		return ReadWepent(this);
	}

	NET_HANDLE(CLIENT_WEPENT, bool isnew)
	{
		return ReadWepent(NULL);
	}

#endif
