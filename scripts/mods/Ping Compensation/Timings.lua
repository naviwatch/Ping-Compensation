local mod = get_mod("Ping Compensation")
local pc = mod.pc

-- Animation timings the host needs to end a client's stagger or recoil on time (D14, D32):
--   length:  a stagger animation's length at normal speed, from its start to anim_cb_push_finished.
--   cue:     a recoil animation's time from its start to anim_cb_blocked_cooldown, after which the recoil ends once its
--            timer has run out too (BTBlockedAction.run).
--   stunned: a recoil animation's time from its start to anim_cb_stunned_finished, which ends the recoil at once by
--            clearing blackboard.blocked (animation_callback_templates.lua:37). The savage's recoils end this way.
-- A recoil's timings can depend on the attack it interrupted (the marauder's and the fanatic's do, build 3.1 playtest),
-- so they are looked up by the recoil animation and the blocked attack's animation: an entry is one value for every
-- attack, or a table of values by attack (D43).
-- They are fixed properties of each animation, so they ship with the mod in DEFAULTS, rebuilt from the playtest logs
-- with Docs/rebuild_timings.py, and the shipped values are final. A machine learns only what isn't shipped, and only
-- from readings taken at normal speed; what it learns is kept with mod:set. Every reading still goes to the debug log,
-- with the speed it was taken at, for the next rebuild. /pingcomp timings writes everything known to the console log in
-- the form DEFAULTS uses. Every enemy is timed, covered or not, so the data is there when later steps cover it (D47).
-- An entry of false is an animation whose readings at normal speed split into two real lengths (the shielded clan rat's
-- stun_fwd_sword: 0.61 or 0.81 s; from build 6.2's playtest also two of the packmaster's blast staggers), so no one value
-- fits: it counts as unknown, and isn't learned either, since a machine would learn a blend of the two.

local timings = {}

pc.timings = timings

timings.KINDS = { "length", "cue", "stunned" }

-- A recoil's timings are kept by the blocked attack's animation.
local BY_ATTACK = {
	cue = true,
	stunned = true,
}
-- The shortest real ones are about 0.4 s (a shield rat's stun_down) and 0.7 s (a rat's blocked_3). Shorter readings are
-- an earlier animation's callback arriving just after a new one started (0.11 to 0.17 s in the 2026-11-12 playtest).
local MIN_SECONDS = 0.3
local MAX_SECONDS = 6
local MIN_SHARE = 0.5 -- a reading under half of the value already known is taken for one of those, and ignored
local LEARN_WEIGHT = 0.3 -- how far a new reading moves a value this machine learned
local SPEED_TOLERANCE = 0.01 -- a reading counts as taken at normal speed within this much of 1
-- The saved timings move to new keys whenever the shipped ones are rebuilt from scratch, so every machine starts from
-- the new values (build 3.2; build 4 with D51, which also drops values machines learned from a stale callback, such as a
-- mauler recoil of 0.42 s; and after build 6.2's playtest). Earlier builds saved under "stagger_lengths" to
-- "stagger_lengths_4", "recoil_cues" to "recoil_cues_5", "recoil_stunned_1" and "recoil_stunned_2", which are no longer
-- read.
local SETTINGS = {
	length = "stagger_lengths_5",
	cue = "recoil_cues_6",
	stunned = "recoil_stunned_3",
}

-- Seconds, with how many readings each value came from, rebuilt from scratch (D43, D47, D51) by
-- Docs/rebuild_timings.py from the playtests of steps 2.1 and 2.2 and of builds 3, 3.1 and 3.2 (2026-11-12, -13 and
-- -15), Lance's three calibration logs (2026-11-14: build 3.1's ungor tests, the stage 1 session and the stage 2
-- animation state probe), Lance's two solo runs as host against elites (2026-11-16: the first on build 3.2, which Steam
-- had put back at launch, the second on build 4) and the playtests of builds 6.1 and 6.2 (2026-12-01 and -02; the second
-- one's host had its debug log off, so its readings are the client's), without the 2.1 and 2.2 hosts' recoil cues (timed
-- from the wrong start), and with the build 3.1 logs' readings counted as taken at normal speed. The 3.2 playtest ran as
-- vanilla (VMF dropped the host, "Playtest results" in the brief), so its readings are all of the host's own staggers and
-- recoils and of the client's copies of them, as are the solo runs'. "lowest of N groups": that stagger's readings in the
-- older logs fell into groups a speed factor apart, from staggers timed at a speed they didn't reach, and only the lowest
-- counts. "biggest of N groups" and "longer of the biggest of N groups": a recoil's readings fell into groups, and the
-- biggest counts, the longer one on a tie (D51), since a lone low reading is an earlier animation's callback and the
-- slower of two times leaves the enemy playing its recoil rather than standing still. "from <enemy>": a stagger length
-- taken from an enemy whose shared lengths all agree with this one's (D47): slave rats, clan rats and ungors; marauders,
-- shielded marauders, fanatics and maulers; the stormvermin patrol from gors. Not shipped: 89 stagger lengths with a
-- single reading, three animations whose readings at normal speed split (false), and two of the mauler's recoil stunned
-- cues (blocked after attack_move_2, 0.36 s, and blocked_2 after attack_pounce_3, 0.42 s), under half of what the same
-- recoils take after the other attacks (D51).
local DEFAULTS = {
	length = {
		beastmen_bestigor = {
			stagger_bwd = 1.08, -- 5
			stagger_bwd_2 = 0.81, -- 3
			stagger_bwd_3 = 0.81, -- 2
			stagger_bwd_4 = 0.81, -- 3
			stagger_left_exp = 2.75, -- 4
			stagger_right = 1.07, -- 3
			stagger_right_exp = 2.81, -- 5
		},
		beastmen_gor = {
			stagger_bwd = 1.08, -- 10
			stagger_bwd_2 = 0.81, -- 8
			stagger_bwd_3 = 0.81, -- 9
			stagger_bwd_4 = 0.81, -- 12
			stagger_bwd_exp = 2.78, -- 2
			stagger_fwd = 1.08, -- 7
			stagger_left = 1.08, -- 9
			stagger_left_exp = 2.75, -- 6
			stagger_left_heavy_2 = 1.08, -- 4
			stagger_right = 1.08, -- 16
			stagger_right_exp = 2.82, -- 2
			stagger_right_heavy_2 = 1.08, -- 12
			stun_bwd_sword = 0.81, -- 58
			stun_bwd_sword_2 = 0.81, -- 50
			stun_bwd_sword_3 = 0.81, -- 39
			stun_fwd_sword = 0.78, -- 2
			stun_fwd_sword_2 = 0.78, -- 4
			stun_left_sword = 0.74, -- 11
			stun_left_sword_2 = 0.74, -- 41
			stun_right_sword = 0.74, -- 16
			stun_right_sword_2 = 0.74, -- 19
			stun_right_sword_3 = 0.74, -- 10
		},
		beastmen_ungor = {
			stagger_bwd = 0.98, -- 21
			stagger_bwd_2 = 0.91, -- 19
			stagger_bwd_3 = 0.84, -- 18
			stagger_bwd_4 = 1.04, -- 11
			stagger_bwd_5 = 0.84, -- 22
			stagger_bwd_exp = 3.57, -- 22, from skaven_slave
			stagger_bwd_exp_2 = 3.83, -- 12, from skaven_slave
			stagger_bwd_fall = 2.04, -- 2
			stagger_bwd_fall_2 = 1.41, -- 4
			stagger_bwd_heavy = 1.61, -- 14, from skaven_slave
			stagger_bwd_heavy_2 = 1.71, -- 3
			stagger_bwd_heavy_3 = 2.02, -- 8, from skaven_slave
			stagger_bwd_heavy_4 = 1.81, -- 3
			stagger_fwd = 0.98, -- 3, from skaven_slave
			stagger_fwd_2 = 1.01, -- 3, from skaven_slave
			stagger_fwd_3 = 0.99, -- 8, from skaven_slave
			stagger_fwd_4 = 1.01, -- 2
			stagger_fwd_exp = 2.42, -- 3, from skaven_slave
			stagger_fwd_exp_2 = 2.66, -- 3, from skaven_slave
			stagger_left = 0.94, -- 6
			stagger_left_2 = 0.91, -- 2
			stagger_left_3 = 0.88, -- 3
			stagger_left_4 = 1.01, -- 6
			stagger_left_exp = 3.15, -- 4
			stagger_left_exp_2 = 3.53, -- 3, from skaven_slave
			stagger_left_heavy = 1.52, -- 2, from skaven_slave
			stagger_left_heavy_3 = 1.54, -- 2
			stagger_left_heavy_4 = 2.02, -- 5, from skaven_slave
			stagger_left_heavy_5 = 1.84, -- 2
			stagger_right = 0.94, -- 4
			stagger_right_2 = 0.95, -- 4
			stagger_right_3 = 0.94, -- 7
			stagger_right_4 = 1.11, -- 5
			stagger_right_exp = 3.59, -- 3, from skaven_slave
			stagger_right_exp_2 = 3.06, -- 2
			stagger_right_heavy_3 = 1.42, -- 5, from skaven_slave
			stagger_right_heavy_4 = 1.81, -- 2
			stagger_right_heavy_5 = 1.51, -- 3, from skaven_clan_rat
			stun_bwd_sword = 0.61, -- 4
			stun_down = 0.62, -- 2, from skaven_clan_rat
			stun_fwd_sword = 0.61, -- 34
			stun_left_sword = 0.61, -- 9
			stun_left_sword_2 = 0.61, -- 9
			stun_left_sword_3 = 0.61, -- 8
			stun_right_sword = 0.61, -- 11
			stun_right_sword_2 = 0.61, -- 11
			stun_right_sword_3 = 0.61, -- 9
		},
		chaos_berzerker = {
			run_stagger_left = 0.79, -- 8
			run_stagger_right = 0.79, -- 16
			stagger_bwd = 1.14, -- 3
			stagger_bwd_2 = 1.27, -- 5
			stagger_bwd_3 = 1.22, -- 25, lowest of 2 groups
			stagger_bwd_4 = 1.12, -- 4
			stagger_bwd_heavy = 2.52, -- 6, lowest of 2 groups
			stagger_bwd_heavy_2 = 2.85, -- 2
			stagger_bwd_heavy_3 = 2.59, -- 18
			stagger_bwd_heavy_4 = 2.57, -- 4
			stagger_bwd_light = 0.74, -- 10
			stagger_bwd_light_2 = 0.71, -- 16
			stagger_bwd_light_3 = 0.69, -- 14
			stagger_bwd_light_4 = 0.67, -- 11
			stagger_bwd_light_5 = 0.73, -- 12
			stagger_bwd_light_6 = 0.88, -- 22
			stagger_bwd_light_7 = 0.81, -- 14
			stagger_bwd_light_8 = 0.71, -- 13
			stagger_fwd_2 = 1.19, -- 2
			stagger_fwd_3 = 1.12, -- 2
			stagger_left = 0.83, -- 4
			stagger_left_2 = 1.20, -- 2, lowest of 2 groups
			stagger_left_3 = 1.38, -- 3, lowest of 2 groups
			stagger_left_4 = 1.38, -- 3, lowest of 2 groups
			stagger_left_5 = 1.15, -- 2, lowest of 2 groups
			stagger_left_light = 0.74, -- 7
			stagger_left_light_2 = 0.88, -- 11
			stagger_left_light_3 = 0.88, -- 10
			stagger_left_light_4 = 0.85, -- 4
			stagger_right = 1.09, -- 4
			stagger_right_3 = 1.35, -- 4, lowest of 3 groups
			stagger_right_4 = 1.23, -- 2
			stagger_right_5 = 1.19, -- 3
			stagger_right_heavy = 1.97, -- 3, lowest of 2 groups
			stagger_right_heavy_3 = 2.55, -- 3, lowest of 2 groups
			stagger_right_heavy_4 = 2.75, -- 2, lowest of 2 groups
			stagger_right_heavy_5 = 0.95, -- 2
			stagger_right_light = 0.73, -- 9
			stagger_right_light_2 = 0.76, -- 6
			stagger_right_light_3 = 0.96, -- 3
			stagger_right_light_4 = 0.73, -- 9
		},
		chaos_bulwark = {
			stagger_shield_block_02 = 1.10, -- 2
			stagger_shield_block_04 = 1.14, -- 2
			stagger_shield_block_05 = 1.50, -- 2
		},
		chaos_fanatic = {
			stagger_bwd = 1.15, -- 62
			stagger_bwd_2 = 1.28, -- 52
			stagger_bwd_3 = 1.17, -- 68
			stagger_bwd_4 = 1.12, -- 59
			stagger_bwd_heavy = 2.52, -- 7
			stagger_bwd_heavy_2 = 2.85, -- 8
			stagger_bwd_heavy_3 = 2.49, -- 13
			stagger_bwd_heavy_4 = 2.58, -- 11
			stagger_bwd_light = 0.73, -- 188
			stagger_bwd_light_2 = 0.71, -- 221
			stagger_bwd_light_3 = 0.69, -- 226
			stagger_bwd_light_4 = 0.66, -- 205
			stagger_bwd_light_5 = 0.73, -- 219
			stagger_bwd_light_6 = 0.88, -- 202
			stagger_bwd_light_7 = 0.80, -- 200
			stagger_bwd_light_8 = 0.71, -- 196
			stagger_bwd_shield = 3.07, -- 4, from chaos_marauder_with_shield
			stagger_bwd_shield_light = 2.60, -- 40, from chaos_marauder_with_shield
			stagger_explosion_back_2 = 4.20, -- 6
			stagger_fwd = 1.18, -- 7
			stagger_fwd_2 = 1.20, -- 7
			stagger_fwd_3 = 1.12, -- 4
			stagger_fwd_4 = 1.17, -- 14
			stagger_fwd_heavy_3 = 2.80, -- 2, from chaos_marauder
			stagger_fwd_light = 0.73, -- 13
			stagger_fwd_light_2 = 0.73, -- 19
			stagger_fwd_light_3 = 0.73, -- 14
			stagger_fwd_light_4 = 0.97, -- 12
			stagger_fwd_light_5 = 0.97, -- 11
			stagger_fwd_light_6 = 0.98, -- 12
			stagger_left = 0.84, -- 24
			stagger_left_2 = 1.20, -- 8
			stagger_left_3 = 1.38, -- 11
			stagger_left_4 = 1.38, -- 24
			stagger_left_5 = 1.15, -- 18
			stagger_left_heavy = 2.58, -- 3
			stagger_left_heavy_2 = 2.77, -- 5, from chaos_marauder
			stagger_left_heavy_3 = 2.52, -- 2, from chaos_raider
			stagger_left_heavy_4 = 2.64, -- 2
			stagger_left_light = 0.73, -- 83
			stagger_left_light_2 = 0.88, -- 80
			stagger_left_light_3 = 0.88, -- 80
			stagger_left_light_4 = 0.85, -- 92
			stagger_left_shield = 1.68, -- 6, from chaos_marauder_with_shield
			stagger_left_shield_light = 2.63, -- 14, from chaos_marauder_with_shield
			stagger_medium_downward_2 = 1.86, -- 3, from chaos_marauder_with_shield
			stagger_right = 1.10, -- 19
			stagger_right_2 = 1.35, -- 22
			stagger_right_3 = 1.35, -- 15
			stagger_right_4 = 1.23, -- 10
			stagger_right_5 = 1.20, -- 13
			stagger_right_heavy = 1.96, -- 6
			stagger_right_heavy_2 = 2.55, -- 10
			stagger_right_heavy_3 = 2.55, -- 3
			stagger_right_heavy_4 = 2.74, -- 7, from chaos_marauder
			stagger_right_light = 0.73, -- 121
			stagger_right_light_2 = 0.76, -- 98
			stagger_right_light_3 = 0.95, -- 76
			stagger_right_light_4 = 0.73, -- 98
			stagger_right_shield_light = 2.85, -- 16, from chaos_marauder_with_shield
			stagger_shield_light = 1.81, -- 180, from chaos_marauder_with_shield
			stagger_shield_medium = 2.32, -- 11, from chaos_marauder_with_shield
			stagger_shield_medium_break = 1.18, -- 116, from chaos_marauder_with_shield
			stagger_up_heavy = 3.51, -- 7
			stagger_up_heavy_2 = 3.41, -- 4
			stagger_up_heavy_3 = 3.38, -- 9
			stun_bwd_ranged_light = 1.68, -- 2, from chaos_marauder
			stun_down = 0.68, -- 2
			stun_left_ranged_light_2 = 1.39, -- 2, from chaos_marauder
		},
		chaos_marauder = {
			stagger_bwd = 1.15, -- 33
			stagger_bwd_2 = 1.27, -- 22
			stagger_bwd_3 = 1.17, -- 36
			stagger_bwd_4 = 1.12, -- 31
			stagger_bwd_heavy = 2.52, -- 10
			stagger_bwd_heavy_2 = 2.85, -- 11
			stagger_bwd_heavy_3 = 2.50, -- 5
			stagger_bwd_heavy_4 = 2.57, -- 12
			stagger_bwd_light = 0.73, -- 330
			stagger_bwd_light_2 = 0.71, -- 319
			stagger_bwd_light_3 = 0.69, -- 397
			stagger_bwd_light_4 = 0.66, -- 330
			stagger_bwd_light_5 = 0.73, -- 367
			stagger_bwd_light_6 = 0.88, -- 310
			stagger_bwd_light_7 = 0.80, -- 328
			stagger_bwd_light_8 = 0.71, -- 358
			stagger_bwd_shield = 3.07, -- 4, from chaos_marauder_with_shield
			stagger_bwd_shield_light = 2.60, -- 40, from chaos_marauder_with_shield
			stagger_explosion_back_2 = 4.20, -- 2
			stagger_fwd = 1.17, -- 13
			stagger_fwd_2 = 1.20, -- 7
			stagger_fwd_3 = 1.12, -- 13
			stagger_fwd_4 = 1.17, -- 5
			stagger_fwd_heavy_3 = 2.80, -- 2
			stagger_fwd_light = 0.73, -- 24
			stagger_fwd_light_2 = 0.73, -- 27
			stagger_fwd_light_3 = 0.73, -- 27
			stagger_fwd_light_4 = 0.97, -- 25
			stagger_fwd_light_5 = 0.97, -- 23
			stagger_fwd_light_6 = 0.97, -- 21
			stagger_left = 0.84, -- 10
			stagger_left_2 = 1.20, -- 12
			stagger_left_3 = 1.38, -- 9
			stagger_left_4 = 1.38, -- 10
			stagger_left_5 = 1.15, -- 9
			stagger_left_heavy = 2.58, -- 2
			stagger_left_heavy_2 = 2.77, -- 5
			stagger_left_heavy_3 = 2.52, -- 2, from chaos_raider
			stagger_left_heavy_4 = 2.63, -- 4
			stagger_left_light = 0.73, -- 186
			stagger_left_light_2 = 0.88, -- 134
			stagger_left_light_3 = 0.88, -- 136
			stagger_left_light_4 = 0.85, -- 154
			stagger_left_shield = 1.68, -- 6, from chaos_marauder_with_shield
			stagger_left_shield_light = 2.63, -- 14, from chaos_marauder_with_shield
			stagger_medium_downward_2 = 1.86, -- 3, from chaos_marauder_with_shield
			stagger_right = 1.09, -- 13
			stagger_right_2 = 1.35, -- 10
			stagger_right_3 = 1.35, -- 10
			stagger_right_4 = 1.22, -- 13
			stagger_right_5 = 1.20, -- 9
			stagger_right_heavy = 1.97, -- 6
			stagger_right_heavy_2 = 2.55, -- 10
			stagger_right_heavy_3 = 2.55, -- 6
			stagger_right_heavy_4 = 2.74, -- 7
			stagger_right_light = 0.73, -- 195
			stagger_right_light_2 = 0.76, -- 207
			stagger_right_light_3 = 0.95, -- 149
			stagger_right_light_4 = 0.73, -- 211
			stagger_right_shield_light = 2.85, -- 16, from chaos_marauder_with_shield
			stagger_shield_light = 1.81, -- 180, from chaos_marauder_with_shield
			stagger_shield_medium = 2.32, -- 11, from chaos_marauder_with_shield
			stagger_shield_medium_break = 1.18, -- 116, from chaos_marauder_with_shield
			stagger_up_heavy = 3.52, -- 10
			stagger_up_heavy_2 = 3.41, -- 8
			stagger_up_heavy_3 = 3.38, -- 13
			stun_bwd_ranged_light = 1.68, -- 2
			stun_down = 0.69, -- 13
			stun_left_ranged_light_2 = 1.39, -- 2
		},
		chaos_marauder_with_shield = {
			stagger_bwd = 1.14, -- 10
			stagger_bwd_2 = 1.27, -- 12
			stagger_bwd_3 = 1.17, -- 22
			stagger_bwd_4 = 1.12, -- 12
			stagger_bwd_heavy = 2.52, -- 5
			stagger_bwd_heavy_2 = 2.85, -- 2
			stagger_bwd_heavy_3 = 2.49, -- 4
			stagger_bwd_heavy_4 = 2.58, -- 2
			stagger_bwd_light = 0.73, -- 95
			stagger_bwd_light_2 = 0.70, -- 89
			stagger_bwd_light_3 = 0.68, -- 86
			stagger_bwd_light_4 = 0.66, -- 86
			stagger_bwd_light_5 = 0.73, -- 124
			stagger_bwd_light_6 = 0.87, -- 122
			stagger_bwd_light_7 = 0.80, -- 90
			stagger_bwd_light_8 = 0.70, -- 85
			stagger_bwd_shield = 3.07, -- 4
			stagger_bwd_shield_light = 2.60, -- 40
			stagger_explosion_back_2 = 4.19, -- 10
			stagger_fwd = 1.17, -- 13, from chaos_marauder
			stagger_fwd_2 = 1.20, -- 5
			stagger_fwd_3 = 1.12, -- 2
			stagger_fwd_4 = 1.17, -- 3
			stagger_fwd_heavy_3 = 2.80, -- 2, from chaos_marauder
			stagger_fwd_light = 0.73, -- 10
			stagger_fwd_light_2 = 0.73, -- 8
			stagger_fwd_light_3 = 0.73, -- 12
			stagger_fwd_light_4 = 0.97, -- 9
			stagger_fwd_light_5 = 0.97, -- 10
			stagger_fwd_light_6 = 0.97, -- 7
			stagger_left = 0.83, -- 7
			stagger_left_2 = 1.20, -- 9
			stagger_left_3 = 1.38, -- 3
			stagger_left_4 = 1.37, -- 8
			stagger_left_5 = 1.14, -- 8
			stagger_left_heavy = 2.58, -- 2, from chaos_marauder
			stagger_left_heavy_2 = 2.77, -- 5, from chaos_marauder
			stagger_left_heavy_3 = 2.52, -- 2, from chaos_raider
			stagger_left_heavy_4 = 2.63, -- 4, from chaos_marauder
			stagger_left_light = 0.73, -- 54
			stagger_left_light_2 = 0.87, -- 68
			stagger_left_light_3 = 0.87, -- 60
			stagger_left_light_4 = 0.85, -- 59
			stagger_left_shield = 1.68, -- 6
			stagger_left_shield_light = 2.63, -- 14
			stagger_medium_downward_2 = 1.86, -- 3
			stagger_right = 1.09, -- 6
			stagger_right_2 = 1.35, -- 5
			stagger_right_3 = 1.34, -- 9
			stagger_right_4 = 1.22, -- 2
			stagger_right_5 = 1.19, -- 5
			stagger_right_heavy = 1.97, -- 6, from chaos_marauder
			stagger_right_heavy_2 = 2.55, -- 10, from chaos_marauder
			stagger_right_heavy_3 = 2.55, -- 6, from chaos_marauder
			stagger_right_heavy_4 = 2.74, -- 7, from chaos_marauder
			stagger_right_light = 0.73, -- 50
			stagger_right_light_2 = 0.75, -- 44
			stagger_right_light_3 = 0.94, -- 43
			stagger_right_light_4 = 0.73, -- 38
			stagger_right_shield_light = 2.85, -- 16
			stagger_shield_light = 1.81, -- 180
			stagger_shield_medium = 2.32, -- 11
			stagger_shield_medium_break = 1.18, -- 116
			stagger_up_heavy = 3.52, -- 10, from chaos_marauder
			stagger_up_heavy_2 = 3.41, -- 8, from chaos_marauder
			stagger_up_heavy_3 = 3.38, -- 13, from chaos_marauder
			stun_bwd_ranged_light = 1.68, -- 2, from chaos_marauder
			stun_down = 0.69, -- 13, from chaos_marauder
			stun_left_ranged_light_2 = 1.39, -- 2, from chaos_marauder
		},
		chaos_raider = {
			stagger_bwd = 1.14, -- 4
			stagger_bwd_2 = 1.27, -- 19
			stagger_bwd_3 = 1.17, -- 17
			stagger_bwd_4 = 1.11, -- 14
			stagger_bwd_heavy = 2.52, -- 6
			stagger_bwd_heavy_2 = 2.85, -- 11, from chaos_marauder
			stagger_bwd_heavy_3 = 2.49, -- 7
			stagger_bwd_heavy_4 = 2.58, -- 4
			stagger_bwd_light = 0.73, -- 25
			stagger_bwd_light_2 = 0.71, -- 18
			stagger_bwd_light_3 = 0.68, -- 8
			stagger_bwd_light_4 = 0.66, -- 12
			stagger_bwd_light_5 = 0.73, -- 17
			stagger_bwd_light_6 = 0.87, -- 10
			stagger_bwd_light_7 = 0.81, -- 10
			stagger_bwd_light_8 = 0.71, -- 12
			stagger_bwd_shield = 3.07, -- 4, from chaos_marauder_with_shield
			stagger_bwd_shield_light = 2.60, -- 40, from chaos_marauder_with_shield
			stagger_explosion_back_2 = 4.20, -- 2
			stagger_fwd = 1.17, -- 7
			stagger_fwd_2 = 1.20, -- 7, from chaos_marauder
			stagger_fwd_3 = 1.12, -- 4
			stagger_fwd_4 = 1.18, -- 4
			stagger_fwd_heavy_3 = 2.80, -- 2, from chaos_marauder
			stagger_fwd_light = 0.73, -- 24, from chaos_marauder
			stagger_fwd_light_2 = 0.73, -- 27, from chaos_marauder
			stagger_fwd_light_3 = 0.73, -- 27, from chaos_marauder
			stagger_fwd_light_4 = 0.97, -- 25, from chaos_marauder
			stagger_fwd_light_5 = 0.97, -- 23, from chaos_marauder
			stagger_fwd_light_6 = 0.97, -- 21, from chaos_marauder
			stagger_left = 0.84, -- 3
			stagger_left_2 = 1.19, -- 2
			stagger_left_3 = 1.38, -- 2
			stagger_left_4 = 1.37, -- 7
			stagger_left_5 = 1.14, -- 6
			stagger_left_heavy = 2.58, -- 2, from chaos_marauder
			stagger_left_heavy_2 = 2.77, -- 5, from chaos_marauder
			stagger_left_heavy_3 = 2.52, -- 2
			stagger_left_heavy_4 = 2.63, -- 2
			stagger_left_light = 0.73, -- 8
			stagger_left_light_2 = 0.88, -- 5
			stagger_left_light_3 = 0.87, -- 3
			stagger_left_light_4 = 0.85, -- 3
			stagger_left_shield = 1.68, -- 6, from chaos_marauder_with_shield
			stagger_left_shield_light = 2.63, -- 14, from chaos_marauder_with_shield
			stagger_medium_downward_2 = 1.86, -- 3, from chaos_marauder_with_shield
			stagger_right = 1.08, -- 3
			stagger_right_2 = 1.35, -- 10, from chaos_marauder
			stagger_right_3 = 1.34, -- 3
			stagger_right_4 = 1.22, -- 2
			stagger_right_5 = 1.19, -- 2
			stagger_right_heavy = 1.97, -- 6, from chaos_marauder
			stagger_right_heavy_2 = 2.55, -- 2
			stagger_right_heavy_3 = 2.55, -- 6, from chaos_marauder
			stagger_right_heavy_4 = 2.73, -- 2
			stagger_right_light = 0.73, -- 195, from chaos_marauder
			stagger_right_light_2 = 0.76, -- 11
			stagger_right_light_3 = 0.95, -- 149, from chaos_marauder
			stagger_right_light_4 = 0.74, -- 4
			stagger_right_shield_light = 2.85, -- 16, from chaos_marauder_with_shield
			stagger_shield_light = 1.81, -- 180, from chaos_marauder_with_shield
			stagger_shield_medium = 2.32, -- 11, from chaos_marauder_with_shield
			stagger_shield_medium_break = 1.18, -- 116, from chaos_marauder_with_shield
			stagger_up_heavy = 3.52, -- 3
			stagger_up_heavy_2 = 3.41, -- 3
			stagger_up_heavy_3 = 3.38, -- 13, from chaos_marauder
			stun_bwd_ranged_light = 1.68, -- 2, from chaos_marauder
			stun_down = 0.68, -- 2
			stun_left_ranged_light_2 = 1.39, -- 2, from chaos_marauder
		},
		chaos_troll = {
			stagger_bwd_exp = 2.84, -- 3
		},
		chaos_warrior = {
			hit_react_bwd = 0.49, -- 28
			hit_react_left = 0.66, -- 4
			hit_react_right = 0.70, -- 2
			stagger_bwd_exp = 4.58, -- 46
			stagger_fwd_downed = 4.18, -- 2
			stagger_left_downed = 4.17, -- 11
			stagger_light_bwd = 0.58, -- 25
			stagger_light_left = 0.58, -- 6
			stagger_light_right = 0.61, -- 10
			stagger_medium_bwd = 3.02, -- 8
			stagger_medium_left = 2.69, -- 2
			stagger_medium_right = 2.32, -- 5
			stagger_right_downed = 4.18, -- 4
		},
		skaven_clan_rat = {
			stagger_bwd = 0.99, -- 11
			stagger_bwd_2 = 0.92, -- 5
			stagger_bwd_3 = 0.85, -- 10
			stagger_bwd_4 = 1.05, -- 8
			stagger_bwd_5 = 0.85, -- 9
			stagger_bwd_exp = 3.57, -- 48
			stagger_bwd_exp_2 = 3.82, -- 41
			stagger_bwd_fall = 2.05, -- 8
			stagger_bwd_fall_2 = 1.42, -- 12
			stagger_bwd_heavy = 1.62, -- 4
			stagger_bwd_heavy_2 = 1.72, -- 3
			stagger_bwd_heavy_3 = 2.01, -- 4
			stagger_bwd_heavy_4 = 1.82, -- 6
			stagger_fwd = 0.99, -- 44
			stagger_fwd_2 = 1.02, -- 25
			stagger_fwd_3 = 0.99, -- 2
			stagger_fwd_4 = 1.02, -- 26
			stagger_fwd_exp = 2.42, -- 4
			stagger_fwd_exp_2 = 2.66, -- 6
			stagger_left = 0.95, -- 4
			stagger_left_2 = 0.92, -- 3
			stagger_left_3 = 0.89, -- 9
			stagger_left_4 = 1.02, -- 4
			stagger_left_exp = 3.16, -- 11
			stagger_left_exp_2 = 3.52, -- 9
			stagger_left_heavy = 1.52, -- 2
			stagger_left_heavy_3 = 1.55, -- 8, from skaven_slave
			stagger_left_heavy_4 = 2.01, -- 3
			stagger_left_heavy_5 = 1.85, -- 2
			stagger_right = 0.95, -- 3
			stagger_right_2 = 0.95, -- 8
			stagger_right_3 = 0.95, -- 6
			stagger_right_4 = 1.12, -- 6
			stagger_right_exp = 3.59, -- 13
			stagger_right_exp_2 = 3.06, -- 20
			stagger_right_heavy_3 = 1.42, -- 5, from skaven_slave
			stagger_right_heavy_4 = 1.81, -- 2, from beastmen_ungor
			stagger_right_heavy_5 = 1.51, -- 3
			stun_bwd_sword = 0.62, -- 27
			stun_down = 0.62, -- 2
			stun_fwd_sword = 0.62, -- 243
			stun_left_sword = 0.62, -- 41
			stun_left_sword_2 = 0.62, -- 37
			stun_left_sword_3 = 0.61, -- 33
			stun_right_sword = 0.62, -- 29
			stun_right_sword_2 = 0.62, -- 40
			stun_right_sword_3 = 0.62, -- 34
		},
		skaven_clan_rat_with_shield = {
			stagger_bwd = 0.94, -- 13
			stagger_bwd_2 = 0.88, -- 15
			stagger_bwd_exp = 3.60, -- 6
			stagger_bwd_exp_2 = 3.60, -- 2
			stagger_bwd_fall_2 = 1.45, -- 2
			stagger_bwd_shield = 0.84, -- 9
			stagger_bwd_shield_2 = 0.84, -- 9
			stagger_bwd_shield_3 = 0.94, -- 6
			stagger_bwd_shield_light = 0.62, -- 67
			stagger_bwd_shield_up_light = 0.64, -- 64
			stagger_bwd_shield_up_light_head = 0.76, -- 8, lowest of 2 groups
			stagger_fwd = 0.95, -- 2
			stagger_left = 0.94, -- 2
			stagger_left_2 = 0.96, -- 3
			stagger_left_3 = 0.82, -- 8, lowest of 2 groups
			stagger_left_4 = 0.97, -- 2
			stagger_left_exp_2 = 3.42, -- 2
			stagger_left_heavy_3 = 1.53, -- 2
			stagger_left_shield = 0.96, -- 9
			stagger_left_shield_light = 0.62, -- 13
			stagger_left_shield_up = 0.99, -- 2
			stagger_left_shield_up_light = 0.64, -- 7
			stagger_right = 0.95, -- 3
			stagger_right_2 = 0.96, -- 2
			stagger_right_3 = 0.94, -- 5
			stagger_right_4 = 0.94, -- 2
			stagger_right_shield = 0.96, -- 8
			stagger_right_shield_light = 0.62, -- 4
			stagger_right_shield_up = 0.99, -- 4
			stagger_right_shield_up_light = 0.64, -- 3
			stagger_shield_break_bwd = 0.85, -- 8
			stagger_shield_break_left = 0.84, -- 2
			stun_bwd_sword = 0.64, -- 18
			stun_down = 0.61, -- 3
			stun_fwd_sword = false, -- split: 2 around 0.61, 22 around 0.81
			stun_left_sword = 0.64, -- 6
			stun_left_sword_2 = 0.64, -- 6
			stun_left_sword_3 = 0.64, -- 9
			stun_right_sword = 0.64, -- 9
			stun_right_sword_2 = 0.64, -- 5
			stun_right_sword_3 = 0.64, -- 3
		},
		skaven_gutter_runner = {
			stagger_bwd = 1.02, -- 8
			stagger_bwd_exp = 1.38, -- 4
			stagger_bwd_heavy = 1.13, -- 37
			stagger_fwd_heavy = 1.13, -- 10
			stagger_left = 1.02, -- 7
			stagger_left_heavy = 1.14, -- 15
			stagger_right = 1.02, -- 9
			stagger_right_heavy = 1.10, -- 15
			stun_bwd_sword = 1.02, -- 5
			stun_fwd_sword = 1.02, -- 2
			stun_right_sword = 1.03, -- 4
		},
		skaven_pack_master = {
			stagger_bwd = 1.05, -- 7
			stagger_bwd_exp = false, -- split: 3 around 3.77, 3 around 3.91
			stagger_left_exp = false, -- split: 3 around 3.23, 3 around 3.35
		},
		skaven_plague_monk = {
			stagger_bwd = 1.01, -- 2
			stagger_bwd_2 = 0.91, -- 6
			stagger_right = 1.02, -- 2
			stagger_run_heavy_bwd = 0.84, -- 2
			stagger_run_heavy_bwd_2 = 0.82, -- 2
			stagger_run_light_bwd = 0.41, -- 2
			stagger_run_light_bwd_2 = 0.31, -- 6
			stun_bwd_sword = 0.68, -- 4
			stun_fwd_sword = 0.68, -- 15
			stun_left_sword = 0.65, -- 7
			stun_right_sword = 0.64, -- 5
		},
		skaven_poison_wind_globadier = {
			stagger_bwd = 1.15, -- 26
			stagger_fwd = 1.09, -- 3
			stagger_fwd_exp = 1.34, -- 2
			stagger_left = 1.09, -- 3
			stagger_right = 1.08, -- 6
		},
		skaven_ratling_gunner = {
			stagger_bwd = 1.02, -- 3
			stagger_bwd_2 = 0.98, -- 2
			stagger_bwd_exp = 1.51, -- 2
			stagger_left = 1.02, -- 2
		},
		skaven_slave = {
			stagger_bwd = 0.98, -- 17
			stagger_bwd_2 = 0.92, -- 19
			stagger_bwd_3 = 0.85, -- 19
			stagger_bwd_4 = 1.05, -- 5
			stagger_bwd_5 = 0.84, -- 16
			stagger_bwd_exp = 3.57, -- 22
			stagger_bwd_exp_2 = 3.83, -- 12
			stagger_bwd_fall = 2.05, -- 13
			stagger_bwd_fall_2 = 1.42, -- 11
			stagger_bwd_heavy = 1.61, -- 14
			stagger_bwd_heavy_2 = 1.72, -- 10
			stagger_bwd_heavy_3 = 2.02, -- 8
			stagger_bwd_heavy_4 = 1.82, -- 8
			stagger_fwd = 0.98, -- 3
			stagger_fwd_2 = 1.01, -- 3
			stagger_fwd_3 = 0.99, -- 8
			stagger_fwd_4 = 1.02, -- 37
			stagger_fwd_exp = 2.42, -- 3
			stagger_fwd_exp_2 = 2.66, -- 3
			stagger_left = 0.95, -- 7
			stagger_left_2 = 0.92, -- 5
			stagger_left_3 = 0.89, -- 8
			stagger_left_4 = 1.01, -- 3
			stagger_left_exp = 3.16, -- 5
			stagger_left_exp_2 = 3.53, -- 3
			stagger_left_heavy = 1.52, -- 2
			stagger_left_heavy_3 = 1.55, -- 8
			stagger_left_heavy_4 = 2.02, -- 5
			stagger_left_heavy_5 = 1.85, -- 7
			stagger_right = 0.95, -- 5
			stagger_right_2 = 0.95, -- 6
			stagger_right_3 = 0.95, -- 4
			stagger_right_4 = 1.12, -- 3
			stagger_right_exp = 3.59, -- 3
			stagger_right_exp_2 = 3.06, -- 6
			stagger_right_heavy_3 = 1.42, -- 5
			stagger_right_heavy_4 = 1.81, -- 2, from beastmen_ungor
			stagger_right_heavy_5 = 1.51, -- 3, from skaven_clan_rat
			stun_bwd_sword = 0.62, -- 19
			stun_down = 0.62, -- 2, from skaven_clan_rat
			stun_fwd_sword = 0.62, -- 156
			stun_left_sword = 0.62, -- 24
			stun_left_sword_2 = 0.62, -- 24
			stun_left_sword_3 = 0.62, -- 27
			stun_right_sword = 0.62, -- 21
			stun_right_sword_2 = 0.62, -- 12
			stun_right_sword_3 = 0.62, -- 18
		},
		skaven_storm_vermin = {
			stagger_bwd = 1.07, -- 12
			stagger_bwd_2 = 0.81, -- 7
			stagger_bwd_3 = 0.81, -- 12
			stagger_bwd_4 = 0.81, -- 11
			stun_bwd_sword_2 = 0.81, -- 3
			stun_bwd_sword_3 = 0.81, -- 2
		},
		skaven_storm_vermin_commander = {
			stagger_bwd = 1.09, -- 2
			stagger_bwd_2 = 0.82, -- 5
			stagger_bwd_3 = 0.82, -- 8
			stagger_bwd_4 = 0.83, -- 3
			stagger_bwd_exp = 2.78, -- 2, from beastmen_gor
			stagger_fwd = 1.09, -- 7
			stagger_left = 1.08, -- 8
			stagger_left_exp = 2.75, -- 6, from beastmen_gor
			stagger_left_heavy_2 = 1.08, -- 4, from beastmen_gor
			stagger_right = 1.08, -- 16, from beastmen_gor
			stagger_right_exp = 2.82, -- 2, from beastmen_gor
			stagger_right_heavy_2 = 1.08, -- 12, from beastmen_gor
			stun_bwd_sword = 0.82, -- 2
			stun_bwd_sword_2 = 0.82, -- 2
			stun_bwd_sword_3 = 0.81, -- 10
			stun_fwd_sword = 0.79, -- 2
			stun_fwd_sword_2 = 0.78, -- 4, from beastmen_gor
			stun_left_sword = 0.75, -- 2
			stun_left_sword_2 = 0.74, -- 5
			stun_right_sword = 0.75, -- 2
			stun_right_sword_2 = 0.74, -- 19, from beastmen_gor
			stun_right_sword_3 = 0.75, -- 4
		},
		skaven_storm_vermin_with_shield = {
			stagger_bwd_exp = 2.78, -- 66
			stagger_bwd_open = 1.01, -- 12
			stagger_bwd_shield_up = 0.76, -- 5
			stagger_bwd_shield_up_2 = 1.02, -- 2
			stagger_bwd_shield_up_light = 0.61, -- 182
			stagger_bwd_shield_up_light_2 = 0.61, -- 166
			stagger_bwd_shield_up_light_head = 0.58, -- 21
			stagger_bwd_shield_up_light_head_2 = 0.63, -- 14
			stagger_fwd_exp = 2.15, -- 10
			stagger_left_exp = 2.75, -- 22
			stagger_left_open = 1.08, -- 2
			stagger_left_shield_up = 0.76, -- 2
			stagger_left_shield_up_light = 0.61, -- 54
			stagger_right_exp = 2.81, -- 10
			stagger_right_open = 1.02, -- 6
			stagger_right_shield_up_light = 0.61, -- 73
			stun_bwd_open = 0.78, -- 259
			stun_fwd_open = 0.81, -- 20
			stun_fwd_sword = 0.81, -- 11
			stun_left_open = 0.81, -- 45
			stun_right_open = 0.75, -- 60
		},
		skaven_warpfire_thrower = {
			stagger_bwd = 1.23, -- 3
			stagger_bwd_2 = 0.99, -- 2
			stagger_bwd_exp = 1.42, -- 2
			stagger_left = 1.19, -- 2
			stagger_right = 1.12, -- 3
		},
	},
	cue = {
		beastmen_bestigor = {
			blocked = {
				attack_move = 1.18, -- 2
				attack_move_2 = 1.18, -- 6
				attack_special = 1.05, -- 2
			},
			blocked_2 = {
				attack_move = 1.18, -- 2
				attack_move_2 = 1.18, -- 1
				attack_special = 1.04, -- 2
			},
		},
		beastmen_ungor = {
			blocked = 0.91, -- 24
			blocked_2 = 0.74, -- 31
			blocked_3 = 0.61, -- 33
		},
		chaos_fanatic = {
			blocked = {
				attack_move = 2.34, -- 4
				attack_move_2 = 2.04, -- 5
				attack_move_3 = 1.28, -- 6
				attack_move_4 = 1.65, -- 3
				attack_pounce = 0.94, -- 2
				attack_pounce_2 = 1.44, -- 1
				attack_pounce_3 = 0.94, -- 3
				attack_pounce_4 = 1.21, -- 5
				attack_pounce_5 = 1.28, -- 4
				attack_pounce_6 = 1.64, -- 7
				attack_pounce_7 = 0.94, -- 3
			},
		},
		chaos_marauder = {
			blocked = {
				attack_move = 2.34, -- 5
				attack_move_2 = 2.04, -- 4
				attack_move_3 = 1.27, -- 2
				attack_move_4 = 1.64, -- 7
				attack_pounce = 0.95, -- 19
				attack_pounce_2 = 1.44, -- 9
				attack_pounce_3 = 0.95, -- 10
				attack_pounce_4 = 1.22, -- 3
				attack_pounce_5 = 1.28, -- 8
				attack_pounce_6 = 1.65, -- 6
				attack_pounce_7 = 0.95, -- 10
				attack_run = 2.34, -- 5
				attack_run_2 = 1.22, -- 3
				attack_run_3 = 1.21, -- 8
			},
		},
		chaos_marauder_with_shield = {
			blocked = {
				attack_pounce = 0.94, -- 6
				attack_pounce_2 = 1.44, -- 1
				attack_pounce_3 = 0.94, -- 3
				attack_pounce_4 = 1.21, -- 1
				attack_pounce_5 = 1.28, -- 5
				attack_pounce_6 = 1.66, -- 3
				attack_pounce_7 = 0.95, -- 3
				attack_run = 0.94, -- 6
				attack_run_2 = 1.21, -- 1
				attack_run_3 = 1.21, -- 3
			},
		},
		skaven_clan_rat = {
			blocked = 0.81, -- 136
			blocked_2 = 1.01, -- 169
			blocked_3 = 0.68, -- 166
		},
		skaven_slave = {
			blocked = 0.82, -- 23
			blocked_2 = 1.02, -- 17
			blocked_3 = 0.68, -- 23
		},
		skaven_storm_vermin = {
			blocked = 0.88, -- 5
			blocked_2 = 0.98, -- 2
		},
		skaven_storm_vermin_commander = {
			blocked = 0.88, -- 16
			blocked_2 = 0.99, -- 19
		},
	},
	stunned = {
		beastmen_bestigor = {
			blocked = {
				attack_move = 1.21, -- 1, longer of the biggest of 2 groups
				attack_move_2 = 1.19, -- 6
				attack_special = 1.07, -- 1, longer of the biggest of 2 groups
			},
			blocked_2 = {
				attack_move = 1.21, -- 1, longer of the biggest of 2 groups
				attack_move_2 = 1.19, -- 1
				attack_special = 1.05, -- 2
			},
		},
		beastmen_gor = {
			blocked = {
				attack_1h = 1.40, -- 2
				attack_1h_2 = 1.40, -- 2
				attack_1h_3 = 1.40, -- 3
				attack_headbutt_2 = 1.41, -- 1
				attack_punch = 1.30, -- 1
				attack_run = 1.40, -- 1
				attack_step = 1.40, -- 2
				attack_step_2 = 1.40, -- 3
				attack_step_head = 1.40, -- 2
			},
			blocked_2 = 1.40, -- 38
		},
		beastmen_ungor = {
			blocked = 2.40, -- 17
			blocked_2 = 2.40, -- 14
			blocked_3 = 2.40, -- 14
		},
		chaos_berzerker = {
			blocked = {
				attack_combo_1_03 = 1.03, -- 1
				attack_lunge = 1.62, -- 1
				attack_pounce = 1.62, -- 8, biggest of 4 groups
				attack_pounce_2 = 2.13, -- 4, biggest of 2 groups
			},
			blocked_2 = {
				attack_lunge = 1.62, -- 1, longer of the biggest of 2 groups
				attack_pounce = 1.62, -- 5
				attack_pounce_2 = 2.13, -- 6, biggest of 3 groups
			},
			blocked_3 = {
				attack_combo_2_finish = 1.45, -- 1
				attack_lunge = 1.62, -- 1
				attack_pounce = 1.62, -- 5, biggest of 3 groups
				attack_pounce_2 = 2.13, -- 11
			},
		},
		chaos_fanatic = {
			blocked = {
				attack_move = 2.35, -- 4
				attack_move_2 = 2.06, -- 5
				attack_move_3 = 1.29, -- 6
				attack_move_4 = 1.65, -- 3
				attack_pounce = 0.95, -- 2
				attack_pounce_2 = 1.45, -- 1, longer of the biggest of 2 groups
				attack_pounce_3 = 0.95, -- 2, biggest of 2 groups
				attack_pounce_4 = 1.22, -- 5
				attack_pounce_5 = 1.29, -- 4
				attack_pounce_6 = 1.65, -- 7
				attack_pounce_7 = 0.96, -- 3
			},
		},
		chaos_marauder = {
			blocked = {
				attack_move = 2.35, -- 5
				attack_move_2 = 2.05, -- 4
				attack_move_3 = 1.28, -- 2
				attack_move_4 = 1.65, -- 7
				attack_pounce = 0.95, -- 5, biggest of 2 groups
				attack_pounce_2 = 1.45, -- 5, biggest of 3 groups
				attack_pounce_3 = 0.95, -- 2, biggest of 3 groups
				attack_pounce_4 = 1.22, -- 1
				attack_pounce_5 = 1.29, -- 7
				attack_pounce_6 = 1.66, -- 4, biggest of 2 groups
				attack_pounce_7 = 0.96, -- 6, biggest of 2 groups
				attack_run = 2.36, -- 4, biggest of 2 groups
				attack_run_2 = 1.24, -- 2, biggest of 2 groups
				attack_run_3 = 1.22, -- 8
			},
		},
		chaos_marauder_with_shield = {
			blocked = {
				attack_pounce = 0.95, -- 4, biggest of 3 groups
				attack_pounce_2 = 1.45, -- 1, longer of the biggest of 2 groups
				attack_pounce_3 = 0.95, -- 3
				attack_pounce_4 = 1.22, -- 1
				attack_pounce_5 = 1.29, -- 5
				attack_pounce_6 = 1.66, -- 2, biggest of 2 groups
				attack_pounce_7 = 0.95, -- 3
				attack_run = 0.95, -- 6
				attack_run_2 = 1.22, -- 1
				attack_run_3 = 1.22, -- 3
			},
		},
		chaos_raider = {
			blocked = 1.91, -- 18
			blocked_2 = {
				attack_move = 1.90, -- 7, biggest of 2 groups
				attack_move_2 = 1.90, -- 2
				attack_pounce = 1.90, -- 2
				attack_pounce_2 = 1.91, -- 3, biggest of 2 groups
				attack_pounce_3 = 1.91, -- 2
				attack_pounce_4 = 1.91, -- 1
				attack_run = 1.88, -- 1
				attack_run_2 = 1.68, -- 2
			},
		},
		chaos_warrior = {
			blocked = {
				attack_run = 0.86, -- 3
				attack_sweep_01 = 0.85, -- 2
				attack_sweep_02 = 0.62, -- 8
				attack_sweep_03 = 0.86, -- 4, biggest of 2 groups
				attack_sweep_moving_01 = 0.86, -- 23
				attack_sweep_run_01 = 0.85, -- 2
			},
		},
		skaven_clan_rat = {
			blocked = 0.82, -- 8
			blocked_2 = 1.02, -- 3
			blocked_3 = {
				attack_move_1 = 0.69, -- 1
				attack_move_2 = 0.75, -- 1, longer of the biggest of 2 groups
			},
		},
		skaven_clan_rat_with_shield = {
			blocked = 2.40, -- 6
			blocked_2 = 2.00, -- 2
			blocked_3 = 1.57, -- 6
		},
		skaven_plague_monk = {
			blocked = {
				attack_pounce = 0.97, -- 7
			},
			blocked_2 = {
				attack_pounce = 0.97, -- 10, biggest of 2 groups
			},
			blocked_3 = {
				attack_pounce = 0.97, -- 7, biggest of 2 groups
			},
		},
		skaven_slave = {
			blocked = 0.82, -- 9
			blocked_2 = 1.02, -- 4
			blocked_3 = {
				attack_move = 0.73, -- 3
				attack_move_2 = 0.69, -- 2
				attack_pounce = 0.69, -- 3
				attack_pounce_2 = 0.73, -- 4
				attack_pounce_3 = 0.68, -- 3
				attack_pounce_4 = 0.74, -- 1, longer of the biggest of 2 groups
			},
		},
		skaven_storm_vermin = {
			blocked = 0.89, -- 5, biggest of 2 groups
			blocked_2 = 0.99, -- 2
		},
		skaven_storm_vermin_commander = {
			blocked = {
				attack_move = 1.00, -- 1, longer of the biggest of 2 groups
				attack_move_2 = 0.94, -- 1, longer of the biggest of 3 groups
				attack_pounce = 0.90, -- 4
				attack_pounce_2 = 0.93, -- 3, biggest of 2 groups
				attack_special = 0.94, -- 1
			},
			blocked_2 = 1.00, -- 16, biggest of 3 groups
		},
		skaven_storm_vermin_with_shield = {
			blocked = 1.24, -- 4, biggest of 2 groups
			blocked_2 = 1.32, -- 3
		},
	},
}

for _, kind in ipairs(timings.KINDS) do
	DEFAULTS[kind] = DEFAULTS[kind] or {}
end

local function valid_seconds(seconds)
	return type(seconds) == "number" and seconds == seconds and seconds >= MIN_SECONDS and seconds <= MAX_SECONDS
end

local function load(kind)
	local saved = mod:get(SETTINGS[kind])
	local clean = {}

	if type(saved) ~= "table" then
		return clean
	end

	for breed_name, by_anim in pairs(saved) do
		if type(breed_name) == "string" and type(by_anim) == "table" then
			local values = {}

			for anim, entry in pairs(by_anim) do
				if type(anim) == "string" then
					if BY_ATTACK[kind] and type(entry) == "table" then
						local by_attack = {}

						for attack, seconds in pairs(entry) do
							if type(attack) == "string" and valid_seconds(seconds) then
								by_attack[attack] = seconds
							end
						end

						values[anim] = by_attack
					elseif not BY_ATTACK[kind] and valid_seconds(entry) then
						values[anim] = entry
					end
				end
			end

			clean[breed_name] = values
		end
	end

	return clean
end

local measured = {}
local dirty = {}

for _, kind in ipairs(timings.KINDS) do
	local ok, values = pcall(load, kind)

	measured[kind] = ok and values or {}

	if not ok then
		pc.print("could not read the saved %s: %s", SETTINGS[kind], tostring(values))
	end
end

-- An entry is a number, or for a recoil's timings a table by the blocked attack's animation.
local function lookup(by_breed, breed_name, anim, attack)
	local by_anim = by_breed[breed_name]
	local entry = by_anim and by_anim[anim]

	if type(entry) == "table" then
		return attack ~= nil and entry[attack] or nil
	end

	return entry
end

-- The timing for this breed's animation, and for a recoil the attack it interrupted: the shipped value, else what this
-- machine has learned, else nil. The second value says whether DEFAULTS decides it: true for a shipped value, and for
-- an animation whose readings split (nil then).
function timings.get(kind, breed_name, anim, attack)
	local shipped = lookup(DEFAULTS[kind], breed_name, anim, attack)

	if shipped then
		return shipped, true
	elseif shipped == false then
		return nil, true
	end

	return lookup(measured[kind], breed_name, anim, attack), false
end

-- One reading on this machine: seconds from the animation's start to its cue, for a stagger played faster multiplied
-- back to normal speed. after: for a recoil, the blocked attack's animation. speed: how fast the animation was asked to
-- play (1 for normal). go_id: the enemy's network id, so a reading can be traced to the enemy's other lines (T16).
-- Every reading is logged; only one taken at normal speed, of a timing that isn't shipped, is learned.
function timings.learn(kind, breed_name, anim, seconds, after, speed, go_id)
	if not SETTINGS[kind] or type(breed_name) ~= "string" or type(anim) ~= "string" or type(seconds) ~= "number" then
		return
	end

	speed = type(speed) == "number" and speed > 0 and speed or 1

	local attack = BY_ATTACK[kind] and type(after) == "string" and after or nil
	local known, shipped = timings.get(kind, breed_name, anim, attack)
	local reading = string.format("timing %s breed=%s anim=%s seconds=%.3f%s speed=%.2f%s", kind, breed_name, anim, seconds, attack and " after=" .. attack or "", speed, type(go_id) == "number" and string.format(" go=%d", go_id) or "")

	if not valid_seconds(seconds) or known and seconds < known * MIN_SHARE then
		pc.count("timings_ignored_" .. kind)
		pc.log("%s ignored: not this animation's own (known %s)", reading, known and string.format("%.3f", known) or "none")

		return
	end

	pc.count("timings_read_" .. kind)

	if shipped then
		if known then
			pc.log("%s shipped=%.3f", reading, known)
		else
			pc.log("%s not learned: its readings split (DEFAULTS)", reading)
		end

		return
	end

	if math.abs(speed - 1) > SPEED_TOLERANCE then
		pc.log("%s not learned: not at normal speed", reading)

		return
	end

	if BY_ATTACK[kind] and not attack then
		pc.log("%s not learned: the blocked attack isn't known", reading)

		return
	end

	local by_anim = measured[kind][breed_name]

	if not by_anim then
		by_anim = {}
		measured[kind][breed_name] = by_anim
	end

	local value = known and known + (seconds - known) * LEARN_WEIGHT or seconds

	if attack then
		local by_attack = type(by_anim[anim]) == "table" and by_anim[anim] or {}

		by_attack[attack] = value
		by_anim[anim] = by_attack
	else
		by_anim[anim] = value
	end

	dirty[kind] = true

	pc.count("timings_measured_" .. kind)
	pc.log("%s learned=%.3f", reading, value)
end

local function sorted_union(a, b)
	local seen, keys = {}, {}

	for _, t in ipairs({ a, b }) do
		if type(t) == "table" then
			for key in pairs(t) do
				if not seen[key] then
					seen[key] = true
					keys[#keys + 1] = key
				end
			end
		end
	end

	table.sort(keys)

	return keys
end

-- Calls fn(breed_name, anim, attack, seconds, shipped) for every timing in use, sorted: the shipped ones, and the ones
-- this machine learned that no shipped one covers. attack is nil for a value that covers every attack.
local function each_known(kind, fn)
	local defaults, own = DEFAULTS[kind], measured[kind]

	for _, breed_name in ipairs(sorted_union(defaults, own)) do
		local shipped_anims, own_anims = defaults[breed_name] or {}, own[breed_name] or {}

		for _, anim in ipairs(sorted_union(shipped_anims, own_anims)) do
			local shipped, mine = shipped_anims[anim], own_anims[anim]

			if shipped == false then
				-- Its readings split: no value is used for it.
			elseif type(shipped) == "number" then
				fn(breed_name, anim, nil, shipped, true)
			elseif type(shipped) == "table" or type(mine) == "table" then
				local shipped_attacks = type(shipped) == "table" and shipped or {}
				local own_attacks = type(mine) == "table" and mine or {}

				for _, attack in ipairs(sorted_union(shipped_attacks, own_attacks)) do
					local value = shipped_attacks[attack]

					fn(breed_name, anim, attack, value or own_attacks[attack], value ~= nil)
				end
			elseif type(mine) == "number" then
				fn(breed_name, anim, nil, mine, false)
			end
		end
	end
end

timings.each_known = each_known

-- How many timings are known, and how many of those this machine measured itself.
function timings.count(kind)
	local total, own = 0, 0

	each_known(kind, function (_, _, _, _, shipped)
		total = total + 1

		if not shipped then
			own = own + 1
		end
	end)

	return total, own
end

-- /pingcomp timings: everything known, in the form DEFAULTS uses, one line per value.
function timings.dump()
	for _, kind in ipairs(timings.KINDS) do
		local breed_open, anim_open = nil, nil

		pc.print("timings %s = {", kind)

		each_known(kind, function (breed_name, anim, attack, seconds, shipped)
			if breed_name ~= breed_open then
				if anim_open then
					pc.print("timings 		},")
				end

				if breed_open then
					pc.print("timings 	},")
				end

				pc.print("timings 	%s = {", breed_name)

				breed_open, anim_open = breed_name, nil
			end

			if attack then
				if anim_open ~= anim then
					if anim_open then
						pc.print("timings 		},")
					end

					pc.print("timings 		%s = {", anim)

					anim_open = anim
				end

				pc.print("timings 			%s = %.2f,%s", attack, seconds, shipped and " -- default" or "")
			else
				if anim_open then
					pc.print("timings 		},")

					anim_open = nil
				end

				pc.print("timings 		%s = %.2f,%s", anim, seconds, shipped and " -- default" or "")
			end
		end)

		if anim_open then
			pc.print("timings 		},")
		end

		if breed_open then
			pc.print("timings 	},")
		end

		pc.print("timings },")
	end
end


function timings.save()
	for kind in pairs(dirty) do
		local ok, message = pcall(mod.set, mod, SETTINGS[kind], measured[kind])

		if not ok then
			pc.print("could not save %s: %s", SETTINGS[kind], tostring(message))
		end
	end

	dirty = {}
end
