#include "net.qh"

#include "waypoints.qh"

#ifdef SVQC
bool WaypointSprite_SendEntity(entity this, entity to, float sf)
{
	WriteHeader(MSG_ENTITY, waypointsprites);

	sf &= ~SF_WAYPOINTS_HEALTH;
	if (this.max_health || (this.pain_finished && time < this.pain_finished + 0.25))
		sf |= SF_WAYPOINTS_HEALTH;

	int hide_flags = 0;
	if (this.currentammo == 1)
		hide_flags |= 1; // hideable
	else if (this.currentammo == 2)
		hide_flags |= 2; // radar only
	if (this.exteriormodeltoclient == to)
		hide_flags |= 2; // my own

	MUTATOR_CALLHOOK(SendWaypoint, this, to, sf, hide_flags);
	sf = M_ARGV(2, int);
	hide_flags = M_ARGV(3, int);

	WriteByte(MSG_ENTITY, sf);
	WriteByte(MSG_ENTITY, this.wp_extra);

	if (sf & SF_WAYPOINTS_HEALTH)
	{
		if (this.max_health)
			WriteByte(MSG_ENTITY, (GetResource(this, RES_HEALTH) / this.max_health) * 191.0);
		else
		{
			float dt = this.pain_finished - time;
			dt = bound(0, dt * 32, 16383);
			WriteByte(MSG_ENTITY, (dt & 0xFF00) / 256 + 192);
			WriteByte(MSG_ENTITY, (dt & 0x00FF));
		}
	}

	if (sf & SF_WAYPOINTS_ORIGIN)
		WriteVector(MSG_ENTITY, this.origin);

	if (sf & SF_WAYPOINTS_RULE)
	{
		WriteByte(MSG_ENTITY, this.team);
		WriteByte(MSG_ENTITY, this.rule);
	}

	if (sf & SF_WAYPOINTS_MODEL1)
		WriteString(MSG_ENTITY, this.model1);
	if (sf & SF_WAYPOINTS_MODEL2)
		WriteString(MSG_ENTITY, this.model2);
	if (sf & SF_WAYPOINTS_MODEL3)
		WriteString(MSG_ENTITY, this.model3);

	if (sf & SF_WAYPOINTS_FADE)
	{
		WriteCoord(MSG_ENTITY, this.fade_time);
		WriteCoord(MSG_ENTITY, this.teleport_time);
		WriteShort(MSG_ENTITY, bound(0, this.fade_rate, 32767)); // maxdist
		WriteByte(MSG_ENTITY, hide_flags);
	}

	if (sf & SF_WAYPOINTS_TEAMRADAR)
	{
		WriteByte(MSG_ENTITY, this.cnt); // icon on radar
		WriteByte(MSG_ENTITY, this.colormod.x * 255.0);
		WriteByte(MSG_ENTITY, this.colormod.y * 255.0);
		WriteByte(MSG_ENTITY, this.colormod.z * 255.0);

		if (WaypointSprite_isteammate(this.owner, WaypointSprite_getviewentity(to)))
		{
			float dt = bound(0, (this.waypointsprite_helpmetime - time) / 0.1, 255);
			WriteByte(MSG_ENTITY, dt);
		}
		else
			WriteByte(MSG_ENTITY, 0);
	}

	return true;
}
#elifdef CSQC
NET_HANDLE(waypointsprites, bool isNew)
{
	int sf = ReadByte();
	this.wp_extra = ReadByte();

	if (!this.spawntime)
		this.spawntime = time;

	this.draw2d = Draw_WaypointSprite;
	if (isNew)
	{
		IL_PUSH(g_drawables_2d, this);
		IL_PUSH(g_radaricons, this);
	}

	InterpolateOrigin_Undo(this);
	this.iflags |= IFLAG_ORIGIN;

	if (sf & SF_WAYPOINTS_HEALTH)
	{
		int t = ReadByte();
		if (t < 192)
		{
			SetResourceExplicit(this, RES_HEALTH, t / 191.0);
			this.build_finished = 0;
		}
		else
		{
			t = (t - 192) * 256 + ReadByte();
			this.build_started = servertime;
			if (this.build_finished)
				this.build_starthealth = bound(0, GetResource(this, RES_HEALTH), 1);
			else
				this.build_starthealth = 0;
			this.build_finished = servertime + t / 32;
		}
	}
	else
	{
		SetResourceExplicit(this, RES_HEALTH, -1);
		this.build_finished = 0;
	}

	if (sf & SF_WAYPOINTS_ORIGIN)
	{
		// unfortunately, this needs to be exact (for the 3D display)
		this.origin = ReadVector();
		setorigin(this, this.origin);
	}

	if (sf & SF_WAYPOINTS_RULE)
	{
		this.team = ReadByte();
		this.rule = ReadByte();
	}

	if (sf & SF_WAYPOINTS_MODEL1)
		strcpy(this.netname, ReadString());
	if (sf & SF_WAYPOINTS_MODEL2)
		strcpy(this.netname2, ReadString());
	if (sf & SF_WAYPOINTS_MODEL3)
		strcpy(this.netname3, ReadString());

	if (sf & SF_WAYPOINTS_FADE)
	{
		this.lifetime = ReadCoord();
		this.fadetime = ReadCoord();
		this.maxdistance = ReadShort();
		this.hideflags = ReadByte();
	}

	if (sf & SF_WAYPOINTS_TEAMRADAR)
	{
		int f = ReadByte();
		this.teamradar_icon = (f & BITS(7));
		if (f & BIT(7))
		{
			this.(teamradar_times[this.teamradar_time_index]) = time;
			this.teamradar_time_index = (this.teamradar_time_index + 1) % MAX_TEAMRADAR_TIMES;
		}
		this.teamradar_color.x = ReadByte() / 255.0;
		this.teamradar_color.y = ReadByte() / 255.0;
		this.teamradar_color.z = ReadByte() / 255.0;
		this.helpme = ReadByte() * 0.1;
		if (this.helpme > 0)
			this.helpme += servertime;
	}

	InterpolateOrigin_Note(this);

	this.entremove = Ent_RemoveWaypointSprite;
	return true;
}
#endif

#ifdef SVQC
void WaypointSprite_UpdateSprites(entity e, entity _m1, entity _m2, entity _m3)
{
	string m1 = _m1.netname;
	string m2 = _m2.netname;
	string m3 = _m3.netname;
	if (m1 != e.model1)
	{
		e.model1 = m1;
		e.SendFlags |= SF_WAYPOINTS_MODEL1;
	}
	if (m2 != e.model2)
	{
		e.model2 = m2;
		e.SendFlags |= SF_WAYPOINTS_MODEL2;
	}
	if (m3 != e.model3)
	{
		e.model3 = m3;
		e.SendFlags |= SF_WAYPOINTS_MODEL3;
	}
}

void WaypointSprite_UpdateHealth(entity e, float f)
{
	f = bound(0, f, e.max_health);
	float step = e.max_health / 40;
	if ((floor(f / step) != floor(GetResource(e, RES_HEALTH) / step)) || e.pain_finished)
	{
		SetResourceExplicit(e, RES_HEALTH, f);
		e.pain_finished = 0;
		e.SendFlags |= SF_WAYPOINTS_HEALTH;
	}
}

void WaypointSprite_UpdateMaxHealth(entity e, float f)
{
	if (f == e.max_health && !e.pain_finished)
		return;

	e.max_health = f;
	e.pain_finished = 0;
	e.SendFlags |= SF_WAYPOINTS_HEALTH;
}

void WaypointSprite_UpdateBuildFinished(entity e, float f)
{
	if (f == e.pain_finished && !e.max_health)
		return;

	e.max_health = 0;
	e.pain_finished = f;
	e.SendFlags |= SF_WAYPOINTS_HEALTH;
}

void WaypointSprite_UpdateOrigin(entity e, vector o)
{
	if (o != e.origin)
	{
		setorigin(e, o);
		e.SendFlags |= SF_WAYPOINTS_ORIGIN;
	}
}

void WaypointSprite_UpdateRule(entity e, float t, float r)
{
	// no check, as this is never called without doing an actual change (usually only once)
	e.rule = r;
	e.team = t;
	e.SendFlags |= SF_WAYPOINTS_RULE;
}

void WaypointSprite_UpdateTeamRadar(entity e, entity icon, vector col)
{
	// no check, as this is never called without doing an actual change (usually only once)
	int new_cnt = (e.cnt & BIT(7)) | (icon.m_id & BITS(7));
	if (new_cnt != e.cnt || col != e.colormod)
	{
		e.cnt = new_cnt;
		e.colormod = col;
		e.SendFlags |= SF_WAYPOINTS_TEAMRADAR;
	}
}

void WaypointSprite_Ping(entity e)
{
	if (time < e.waypointsprite_pingtime) // antispam
		return;
	e.waypointsprite_pingtime = time + 0.3;
	// ALWAYS sends (this causes a radar circle), thus no check
	e.cnt |= BIT(7);
	e.SendFlags |= SF_WAYPOINTS_TEAMRADAR;
}

void WaypointSprite_HelpMePing(entity e)
{
	WaypointSprite_Ping(e);
	e.waypointsprite_helpmetime = time + waypointsprite_deployed_lifetime;
	e.SendFlags |= SF_WAYPOINTS_TEAMRADAR;
}

void WaypointSprite_FadeOutIn(entity e, float t)
{
	if (!e.fade_time)
	{
		e.fade_time = t;
		e.teleport_time = time + t;
	}
	else if (t < e.teleport_time - time)
	{
		// accelerate the waypoint's dying
		// ensure:
		//   (e.teleport_time - time) / wp.fade_time stays
		//   e.teleport_time = time + fadetime
		float current_fadetime = e.teleport_time - time;
		e.teleport_time = time + t;
		if (e.fade_time < 0)
			e.fade_time = -e.fade_time;
		e.fade_time *= t / current_fadetime;
	}

	e.SendFlags |= SF_WAYPOINTS_FADE;
}
#endif // SVQC
