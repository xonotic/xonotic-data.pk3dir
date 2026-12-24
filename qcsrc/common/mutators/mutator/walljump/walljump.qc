#include "walljump.qh"

#ifdef GAMEQC
#define PHYS_WALLJUMP(s) 						STAT(WALLJUMP, s)
#define PHYS_WALLJUMP_VELOCITY_Z_FACTOR(s) 		STAT(WALLJUMP_VELOCITY_Z_FACTOR, s)
#define PHYS_WALLJUMP_VELOCITY_XY_FACTOR(s) 	STAT(WALLJUMP_VELOCITY_XY_FACTOR, s)
#define PHYS_WALLJUMP_DELAY(s) 					STAT(WALLJUMP_DELAY, s)
#define PHYS_WALLJUMP_FORCE(s) 					STAT(WALLJUMP_FORCE, s)

vector PlayerTouchWall(entity this)
{
#define TRACE(newvec) \
	WarpZone_TraceBox(start, this.mins, this.maxs, (newvec), true, this); \
	trans_plane_norm = WarpZone_UnTransformVelocity(WarpZone_trace_transform, trace_plane_normal); \
	if (trace_fraction < 1 && trans_plane_norm.z < max_normal \
	&& vdist(this.origin - WarpZone_UnTransformOrigin(WarpZone_trace_transform, trace_endpos), <, dist) \
	&& !(trace_dphitq3surfaceflags & Q3SURFACEFLAG_NOIMPACT)) \
		return trans_plane_norm;

	float dist = 10, max_normal = 0.2, scaler = 100;
	vector start = this.origin;
	vector forward, right, _up, trans_plane_norm;
	MAKE_VECTORS(this.angles, forward, right, _up);
	TRACE(start + forward * scaler)
	TRACE(start - forward * scaler)
	TRACE(start + right * scaler)
	TRACE(start - right * scaler)
#undef TRACE
	return '0 0 0';
}

/// Returns true if the player walljumped
bool walljump_Jump(entity player)
{
	if (PHYS_WALLJUMP(player)
	&& time - STAT(LASTWJ, player) > PHYS_WALLJUMP_DELAY(player) // can't do this on client, as it's too stupid to obey counters
	&& !IS_ONGROUND(player)
	&& player.move_movetype != MOVETYPE_NONE
	&& player.move_movetype != MOVETYPE_FOLLOW
	&& player.move_movetype != MOVETYPE_FLY
	&& player.move_movetype != MOVETYPE_NOCLIP
	&& !IS_JUMP_HELD(player)
	&& !STAT(FROZEN, player) && !StatusEffects_active(STATUSEFFECT_Frozen, player)
	&& !IS_DEAD(player))
	{
		vector plane_normal = PlayerTouchWall(player);

		if (plane_normal != '0 0 0')
		{
			float wj_force = PHYS_WALLJUMP_FORCE(player);
			float wj_xy_factor = PHYS_WALLJUMP_VELOCITY_XY_FACTOR(player);
			float wj_z_factor = PHYS_WALLJUMP_VELOCITY_Z_FACTOR(player);
			player.velocity.x += plane_normal.x * wj_force;
			player.velocity.x /= wj_xy_factor;
			player.velocity.y += plane_normal.y * wj_force;
			player.velocity.y /= wj_xy_factor;
			player.velocity.z = PHYS_JUMPVELOCITY(player) * wj_z_factor;
			if (PHYS_INPUT_BUTTON_CROUCH(player))
				player.velocity.z = -player.velocity.z;

#ifdef SVQC
			STAT(LASTWJ, player) = time;
			player.oldvelocity = player.velocity;
			Send_Effect(EFFECT_SMOKE_RING, trace_endpos, plane_normal, 5);
			PlayerSound(player, playersound_jump, CH_PLAYER, VOL_BASE, VOICETYPE_PLAYERSOUND, 1);
			animdecide_setaction(player, ANIMACTION_JUMP, true);
#endif

			return true;
		}
	}
	return false;
}

MUTATOR_HOOKFUNCTION(walljump, PlayerJump)
{
	entity player = M_ARGV(0, entity);
	if (walljump_Jump(player))
		M_ARGV(2, bool) = true; // multijump
}

#endif // GAMEQC
#ifdef MENUQC
METHOD(MutatorWallJump, describe, string(MutatorWallJump this))
{
	TC(MutatorWallJump, this);
	PAGE_TEXT_INIT();
	PAR(_("%s is a mutator that enables jumping off walls for added mobility. "
	      "To do a wall jump, tap %s when against a wall."), COLORED_NAME(this), strcat("^3", _("jump"), "^7"));
	PAR(_("This mutator adds a bit of versatility, allowing for more dynamic and unpredictable movement."));
	return PAGE_TEXT;
}
#endif // MENUQC
