#include "jump.qh"

#ifdef SVQC
#include <common/mutators/mutator/multijump/multijump.qh>
#include <common/mutators/mutator/walljump/walljump.qh>

float buff_Jump_ChangeDamage(float frag_damage, float frag_deathtype)
{
	if (frag_deathtype == DEATH_FALL.m_id)
		frag_damage = 0;
	return frag_damage;
}

MUTATOR_HOOKFUNCTION(buffs, PlayerPhysics)
{
	entity player = M_ARGV(0, entity);

	if (!MUTATOR_IS_ENABLED(multijump))
		multijump_Physics(player);

	// these automatically reset, no need to worry
	if (autocvar_g_buffs_jump_velocity && StatusEffects_active(BUFF_JUMP, player))
		STAT(MOVEVARS_JUMPVELOCITY, player) = autocvar_g_buffs_jump_velocity;
}

MUTATOR_HOOKFUNCTION(buffs, PlayerJump)
{
	entity player = M_ARGV(0, entity);
	if (!StatusEffects_active(BUFF_JUMP, player))
		return;

	if (!MUTATOR_IS_ENABLED(multijump))
		M_ARGV(2, bool) = multijump_Jump(player, M_ARGV(2, bool));

	if (!MUTATOR_IS_ENABLED(walljump) && walljump_Jump(player))
		M_ARGV(2, bool) = true;
}

void buff_Jump_UpdateStats(entity player)
{
	if (!StatusEffects_active(BUFF_JUMP, player))
		return;

	if (autocvar_g_buffs_jump_multijump && STAT(MULTIJUMP, player) >= 0)
		STAT(MULTIJUMP, player) = (autocvar_g_buffs_jump_multijump < 0)
			? -1
			: max(autocvar_g_buffs_jump_multijump, STAT(MULTIJUMP, player));

	if (autocvar_g_buffs_jump_walljump > 0)
		STAT(WALLJUMP, player) = autocvar_g_buffs_jump_walljump;
}
#endif // SVQC
#ifdef MENUQC
METHOD(JumpBuff, describe, string(JumpBuff this))
{
	TC(JumpBuff, this);
	PAGE_TEXT_INIT();
	PAR(_("The %s buff greatly increases your jump height, while the buff is active."), COLORED_NAME(this));
	PAR(_("It also makes you immune to fall damage."));
	return PAGE_TEXT;
}
#endif // MENUQC
