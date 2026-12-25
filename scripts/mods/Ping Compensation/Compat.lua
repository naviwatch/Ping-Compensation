local mod = get_mod("Ping Compensation")
local pc = mod.pc

-- Difficulty mods (D34, D72, D73). A client works out its own hits with its own copy of the game's enemy data, so that
-- copy has to match the host's:
--   * Deathwish ("Cata 3 & Deathwish", VMF mod "catas"). In Adventure its /deathwish changes the host's tables only,
--     so a client running the same mod switches its own copy on and off to match the host, with that mod's own start
--     and stop. It switches it off again once it hosts itself.
--   * Everything else: host and client fingerprint the enemy data the client's maths reads, in four sections. Behind
--     the fingerprint the data is split into entries (an enemy type's own fields, its actions, a group of templates),
--     each made of units (one field, one action node, one template). From build 6.2, when a client's fingerprint
--     differs, the host sends that client a round: its entries' hashes (pc_data_hashes); the client answers with its
--     units' hashes for the entries that differ (pc_data_detail); the host sends its values for the units that differ
--     (pc_data_values), which the client writes into its own copy for that game; and the client says what still
--     differs (pc_data_left). Until a round is done, that client's hits are decided on the host. What a round can't
--     copy stays with the host: the hits on an enemy type that still differs, or all that client's hits if a group of
--     templates still differs; its screen still judges every enemy's attacks. The client puts its own data back at the
--     end of every mission and keep, when the mod is disabled or switches itself off, when it hosts, and before it
--     switches a mirrored difficulty mod.

local compat = {}

pc.compat = compat

-- Difficulty mods whose switch is mirrored onto clients. Their state is a VMF persistent table with active, start and
-- stop (Managers.vmf.persistent_tables[mod_name][table_name]).
local TOGGLES = {
	{
		key = "deathwish",
		label = "Deathwish",
		mod_name = "catas",
		table_name = "catas",
		workshop_name = "Cata 3 & Deathwish",
	},
}

-- The breeds whose data the client's maths reads: those whose reactions it decides (pc.REACTION_BREEDS), and every other
-- enemy whose attacks it judges. The host sends a client the attacks of any enemy, bosses included since build 6
-- (Host.lua), so those are every breed whose behaviour tree has one of these nodes. In game version 6.13 that is the
-- bulwark, the lords, the ethereal skeletons of the wizard's tower map, the sorcerers of the skulking sorcerer mutator
-- and of its Chaos Wastes curse, the prologue's clan rat and marauder, chaos_skeleton, and the Necromancer's skeletons,
-- which fight only enemies. They are found from the game's own tables (fingerprint_breeds), so the list keeps up with
-- the game (D57 review: all but the bulwark had been left out of the list written by hand).
local JUDGED_NODES = {
	BTAttackAction = true, -- family A
	BTComboAttackAction = true, -- B
	BTStormVerminAttackAction = true, -- C
	BTStormVerminPushAction = true, -- D
	BTPackMasterAttackAction = true, -- F
	BTCorruptorGrabAction = true,
	BTCrazyJumpAction = true,
	BTRatlingGunnerShootAction = true, -- G
	BTFireProjectileAction = true,
	BTThrowPoisonGlobeAction = true, -- H
	BTWarpfireThrowerShootAction = true,
	BTMeleeOverlapAttackAction = true, -- E (build 6)
	BTMeleeSlamAction = true,
	BTChargeAttackAction = true,
	BTChampionAttackAction = true,
	BTJumpSlamImpactAction = true,
	BTThrowWeaponAction = true,
	BTVomitAction = true, -- build 6.1: the troll's vomit, the stormfiend's beam and Deathrattler's gun, the rings
	BTStormfiendShootAction = true,
	BTStormfiendDualShootAction = true,
	BTChaosSorcererSummoningAction = true,
}

local BREED_FIELDS = {
	"armor_category",
	"armored_boss_damage_reduction",
	"berzerking_stagger_time",
	"block_stagger_mod",
	"block_stagger_mod_2",
	"boost_curve_multiplier_override",
	"boss",
	"boss_damage_reduction",
	"boss_staggers",
	"diff_stagger_resist",
	"dodge_timer",
	"far_vomit",
	"hit_mass_counts",
	"hitzone_armor_categories",
	"hitzone_multiplier_types",
	"hitzone_primary_armor_categories",
	"lord_damage_reduction",
	"max_health",
	"max_stagger_duration",
	"near_vomit",
	"no_random_stagger_duration",
	"no_stagger_duration",
	"player_dodged_cone",
	"player_dodged_radius",
	"primary_armor_category",
	"race",
	"radius",
	"shield_opening_event",
	"small_boss_staggers",
	"stagger_armor_category",
	"stagger_duration",
	"stagger_duration_difficulty_mod",
	"stagger_duration_mod",
	"stagger_immune",
	"stagger_multiplier",
	"stagger_reduction",
	"stagger_resistance",
	"stagger_resistance_ranged",
	"stagger_threshold_explosion",
	"stagger_threshold_heavy",
	"stagger_threshold_light",
	"stagger_threshold_medium",
	"unbreakable_shield",
	"weapon_reach",
	"weapon_reach_cone",
}

-- For an enemy whose reactions the host decides, only the breed fields that judging its attacks reads (Geometry.lua,
-- Client.lua, HitResults.lua), so a change the host alone makes to the rest can't move every client's hits to the host:
-- the Chaos Wastes curse sets its sorcerer's health on the host only (mutator_curse_skulking_sorcerer.lua:36).
local REACH_FIELDS = {
	"dodge_timer",
	"far_vomit", -- build 6.1: the pools a troll's vomit leaves (bt_vomit_action.lua:299)
	"near_vomit",
	"player_dodged_cone",
	"player_dodged_radius",
	"race",
	"radius",
	"weapon_reach",
	"weapon_reach_cone",
}

-- The behaviour tree nodes whose action tables the client reads: swings it judges, and the stagger and recoil it plays.
local ACTION_NODES = {
	BTAttackAction = true,
	BTBlockedAction = true,
	BTComboAttackAction = true,
	BTStaggerAction = true,
	BTStormVerminAttackAction = true,
	BTStormVerminPushAction = true,
	-- Build 5 (D52): the disablers' attacks (family F), and the specials' holds, shooting and the globadier's suicide
	-- run, whose ignore_staggers the client's stagger maths reads.
	BTCorruptorGrabAction = true,
	BTCrazyJumpAction = true,
	BTPackMasterAttackAction = true,
	BTPackMasterDragAction = true,
	BTPackMasterHoistAction = true,
	BTPackMasterInitialPullAction = true,
	BTRatlingGunnerShootAction = true,
	BTSuicideRunAction = true,
	BTTargetPouncedAction = true,
	BTWarpfireThrowerShootAction = true,
	-- Build 5.1 (D52): the archer's arrows (family G) and the globadier's throw, whose impact the client judges (family H).
	BTFireProjectileAction = true,
	BTThrowPoisonGlobeAction = true,
	-- Build 6: the monsters' and lords' attacks (family E), and the troll's down, whose line the client's troll rule
	-- reads (D63).
	BTMeleeOverlapAttackAction = true,
	BTMeleeSlamAction = true,
	BTChargeAttackAction = true,
	BTChampionAttackAction = true,
	BTJumpSlamImpactAction = true,
	BTThrowWeaponAction = true,
	BTTrollDownedAction = true,
	-- Build 6.1: the troll's vomit, the stormfiend's beam and Deathrattler's gun, and the Drachenfels sorcerer's rings,
	-- whose ring_sequence is fed by its fixed fields only, since the host's node writes its progress into it (:957).
	BTVomitAction = true,
	BTStormfiendShootAction = true,
	BTStormfiendDualShootAction = true,
	BTChaosSorcererSummoningAction = true,
}

-- The fields of those action tables that the client's maths reads. Only these are fingerprinted, so state the host's
-- AI might keep in an action table can't make two machines look different. Family E's lists of attacks (attacks,
-- running_attacks, attack_sequence) and the charge's lunge go in whole, each attack with all its own fields; none of
-- the nodes writes to them (build 6).
local ACTION_FIELDS = {
	"aim_animation",
	"aim_cooldown",
	"aim_rotation_override_distance",
	"align_to_target_animation",
	"anim_driven",
	"anticipation_fx",
	"aoe_init_damage",
	"attack_anim",
	"attack_anims",
	"attack_anims_data",
	"attack_directions",
	"attack_sequence",
	"attack_time",
	"attacks",
	"become_downed_hp_percent",
	"blocked_anim",
	"blocked_anims",
	"blocked_damage",
	"blocked_velocity_scale",
	"buff_name",
	"cancel_animation",
	"catapult",
	"catapult_force_z",
	"catapult_on_push_other_targets",
	"catapult_on_push_z",
	"catapult_player",
	"catapult_players",
	"catapult_within_radius",
	"catapulted_player_speed",
	"catch_animation",
	"charge_blocked_animation",
	"charging_animations",
	"close_attack_animation",
	"close_attack_cooldown",
	"close_attack_range",
	"collision_filter",
	"collision_type",
	"combo_attacks",
	"damage",
	"damage_profile_name",
	"damage_type",
	"difficulty_duration",
	"direction",
	"dodge_angle",
	"dodge_distance",
	"dodge_mitigation_radius_squared",
	"dodge_past_push_speed",
	"dodge_window_duration",
	"dodge_window_start",
	"fatigue_type",
	"fire_rate_at_end",
	"fire_rate_at_start",
	"firing_time",
	"fixed_hp_chunks",
	"forward_offset",
	"grab_delay",
	"grabbing_stagger_anims",
	"head_radius",
	"height",
	"hit_during_impact_t",
	"hit_radius",
	"hit_react_type",
	"ignore_dodge",
	"ignore_shield_block",
	"ignore_staggers",
	"impact_animation",
	"impact_push_speed",
	"impact_shove_multiplier",
	"initial_radius",
	"knocked_down_attack_anim",
	"light_weight_projectile_template_name",
	"lunge",
	"max_distance_squared",
	"max_fire_rate_at_percentage",
	"max_impact_push_speed",
	"max_player_push_speed",
	"min_dodge_angle_squared",
	"mode",
	"movement_controlled_rotation",
	"moving_attack",
	"moving_stagger_minimum_destination_distance",
	"moving_stagger_threshold",
	"muzzle_node",
	"muzzle_nodes",
	"near_vomit_distance",
	"no_block_stagger",
	"offset_forward",
	"offset_right",
	"offset_up",
	"overlap_end_angle_offset",
	"overlap_end_time",
	"overlap_start_angle_offset",
	"overlap_start_time",
	"player_dodged_cone",
	"player_dodged_radius",
	"player_push_speed",
	"player_push_speed_blocked",
	"power_level",
	"projectile_gravity",
	"projectile_speed",
	"push",
	"push_speed",
	"push_speed_z",
	"radial_speed_feet_shooting",
	"radial_speed_upper_body_shooting",
	"radius",
	"range",
	"reset_attack_animations",
	"ring_info",
	"rotation_time",
	"rotation_time_step",
	"running_attacks",
	"scale_animation_speeds",
	"shield_block_anims",
	"shield_blocked_fatigue_type",
	"shield_break_anims",
	"shield_stagger_anims",
	"shoot_animation",
	"shoot_cooldown",
	"shove_speed",
	"shove_z_speed",
	"stagger_animation_scale",
	"stagger_anims",
	"stagger_reduction",
	"standard_stagger_anims",
	"start_animation",
	"step_attack_anim",
	"target_dodged_radius",
	"throw_animation",
	"unblockable",
	"unblockable_by_normal_blocks",
	"use_box_range",
	"wall_collision_anim",
	"wave_speed",
	"weapon_reach",
	"weapon_setup",
	"width",
}

-- Build 6.1: the fixed fields of a ring of the Drachenfels sorcerer (breed_chaos_exalted_sorcerer_drachenfels.lua:871).
local RING_FIELDS = {
	"catapult_direction",
	"catapult_strength",
	"delay",
	"position",
	"premination",
}

-- Build 6.1: what a client's copy of a pool reads from its template (BossAreas.lua; liquid_area_damage_extension.lua:26
-- to :106).
local POOL_FIELDS = {
	"above",
	"apply_buff_to_player",
	"below",
	"buff_condition_function",
	"buff_template_name",
	"buff_template_type",
	"cell_size",
	"damage_type",
	"delay",
	"difficulty_direct_damage",
	"do_direct_damage_player",
	"immune_breeds",
	"max_liquid",
}

-- Build 6.1: what a client's copy of a wave reads from its template (BossAreas.lua; damage_wave_extension.lua:61 to :117).
local WAVE_FIELDS = {
	"apply_impact_buff_to_player",
	"buff_wave_impact_name",
	"buff_wave_impact_type",
	"player_push_data",
}

-- Build 6.1: what a client's copy of an enemy blast reads from its template (Blasts.lua, player_target; damage_utils.lua
-- :1131 to :1538, area_damage_system.lua:347 to :449).
local EXPLOSION_FIELDS = {
	"ai_friendly_fire",
	"allow_friendly_fire_override",
	"attacker_power_level_offset",
	"catapult_blocked_multiplier",
	"catapult_force",
	"catapult_force_z",
	"catapult_players",
	"collision_filter",
	"damage_profile",
	"damage_profile_glance",
	"difficulty_power_level",
	"explosion_cone_angle",
	"explosion_forward_scaling",
	"explosion_right_scaling",
	"exponential_falloff",
	"fatigue_type",
	"ignore_attacker_unit",
	"ignore_players",
	"immune_breeds",
	"max_damage_radius",
	"max_damage_radius_max",
	"max_damage_radius_min",
	"no_friendly_fire",
	"only_line_of_sight",
	"player_push_speed",
	"power_level",
	"power_level_glance",
	"power_level_max",
	"power_level_min",
	"radius",
	"radius_max",
	"radius_min",
	"scale_power_level",
	"use_attacker_power_level",
}

-- D58: the burnings the client ticks itself, from its own copy of their buffs (Areas.lua), and from build 6.1 the
-- bosses' areas' buffs, which it starts and ticks itself (BossAreas.lua).
local BURN_BUFFS = {
	"warpfire_thrower_ground_base",
	"warpfire_thrower_face_base",
	"warpfire_thrower_face_base_mutator",
	"bile_troll_vomit_face_base",
	"bile_troll_vomit_ground_base",
	"bile_troll_vomit_ground_downed",
	"stormfiend_warpfire_face_base",
	"stormfiend_warpfire_ground_base",
	"plague_wave_face_base",
	"vermintide_face_base",
}

-- Build 6.2 (D72, question 3): the fields of a DifficultySettings entry that the client's maths reads, so a host mod
-- that changes only the rest of it (the players' health, the chests) no longer counts as a difference. Checked as it
-- was written, in the decompiled source at 93dea911: the plan's list lacked the power level cap and melee friendly fire.
local DIFFICULTY_FIELDS = {
	"damage_multiplier", -- AiUtils.damage_target (ai_utils.lua:325), HitResults.lua
	"damage_percent_cap", -- ai_utils.lua:318, HitResults.lua
	"friendly_fire_melee", -- DamageUtils.allow_friendly_fire_melee (damage_utils.lua:2924)
	"friendly_fire_multiplier", -- DamageUtils.calculate_damage (damage_utils.lua:368)
	"friendly_fire_ranged", -- DamageUtils.allow_friendly_fire_ranged (damage_utils.lua:2908), Blasts.lua
	"knocked_down_damage_multiplier", -- ai_utils.lua:310, HitResults.lua
	"min_stagger_damage_coefficient", -- damage_utils.lua:546 and :3866
	"power_level_cap", -- ActionUtils.scale_power_levels (action_utils.lua:162), which every hit's power goes through
	"power_level_max_target", -- action_utils.lua:164
	"rank", -- damage_utils.lua:358 and :669
	"stagger_damage_multiplier", -- damage_utils.lua:547 and :3867
	"stagger_modifier", -- damage_utils.lua:964, AiUtils.stagger (ai_utils.lua:1127), Reactions.lua
}

-- The stagger tables the client's stagger maths reads, each copied whole.
local STAGGER_TABLES = {
	"ImpactTypeOutput",
	"DefaultStaggerDuration",
	"DefaultStaggerDurationModifier",
	"DefaultStaggerDistanceModifier",
}

-- D73: the difficulty mods the playtests have met, by Workshop id, marked in the logs when one side runs them and the
-- other doesn't. The list grows as playtests name more.
local KNOWN_DIFFICULTY_MODS = {
	["1619024877"] = "Onslaught",
	["3377074414"] = "Apocalypse Onslaught",
	["3501596694"] = "DNslaught",
	["2559718905"] = "Dutch Spice",
	["2157602864"] = "Spicy Onslaught",
	["3775228193"] = "Spicy Onslaught - Private Development Test",
	["1393694530"] = "Spawn Tweaks",
	["3579882542"] = "Deed Mutators Selector [Fix]",
	["1835393505"] = "Cata 3 & Deathwish",
}

local function global_table(name)
	return rawget(_G, name)
end

local function templates_of(name)
	local holder = rawget(_G, name)

	return type(holder) == "table" and holder.templates or nil
end

-- The groups of templates the client's judging reads (build 5.1 on), one level-1 entry each, each template one unit.
-- kind: "whole" copies each template whole (from a list of names if it has one), "fields" only the listed fields, and
-- "explosion" a blast template's is_grenade and its explosion's listed fields.
local GROUPS = {
	{
		key = "projectiles", -- Shots.lua
		section = "actions",
		kind = "whole",
		container = function ()
			return global_table("LightWeightProjectiles")
		end,
	},
	{
		key = "vortices", -- Areas.lua
		section = "actions",
		kind = "whole",
		container = function ()
			return global_table("VortexTemplates")
		end,
	},
	{
		key = "blobs", -- the ground fire, Areas.lua
		section = "actions",
		kind = "whole",
		container = function ()
			return templates_of("DamageBlobTemplates")
		end,
	},
	{
		key = "burnings",
		section = "actions",
		kind = "whole",
		names = BURN_BUFFS,
		container = function ()
			return global_table("BuffTemplates")
		end,
	},
	{
		key = "pools", -- BossAreas.lua
		section = "actions",
		kind = "fields",
		fields = POOL_FIELDS,
		container = function ()
			return templates_of("LiquidAreaDamageTemplates")
		end,
	},
	{
		key = "waves", -- BossAreas.lua
		section = "actions",
		kind = "fields",
		fields = WAVE_FIELDS,
		container = function ()
			return templates_of("DamageWaveTemplates")
		end,
	},
	{
		key = "explosions", -- Blasts.lua, EnemyBlasts.lua
		section = "actions",
		kind = "explosion",
		container = function ()
			return global_table("ExplosionTemplates")
		end,
	},
	{
		key = "difficulty",
		section = "difficulty",
		kind = "fields",
		fields = DIFFICULTY_FIELDS,
		container = function ()
			return global_table("DifficultySettings")
		end,
	},
	{
		key = "staggers",
		section = "staggers",
		kind = "whole",
		names = STAGGER_TABLES,
		container = function ()
			return _G
		end,
	},
}

local SECTIONS = {
	"enemies",
	"actions",
	"difficulty",
	"staggers",
}

local SECTION_LABELS = {
	enemies = "enemy health, armour and stagger resistance",
	actions = "enemy attacks, recoils and staggers",
	difficulty = "difficulty settings",
	staggers = "stagger tables",
}

local MAX_DEPTH = 6
local CHECK_INTERVAL = 1
local PART_LENGTH = 400 -- characters of text in one part of a round's messages, as cjson sends it
local MAX_TEXT_LENGTH = 450 -- a longer part is refused
local MAX_PARTS = 4000 -- parts one of a round's messages may have
local ROUND_TIMEOUT = 10 -- seconds a round waits for its next part before it is given up
local PARTS_PER_FRAME = 3 -- a round's parts go out a few a frame
local MAX_ROUNDS = 4 -- rounds a host runs with one client in one mission
local MOD_NAME_LENGTH = 40
local LIST_LENGTH = 40 -- keys a log line names before it counts the rest
local CHANGE_LIMIT = 10 -- changed fields a copied unit's log line names before it counts the rest
local LEFT_LENGTH = 400 -- characters of pc_data_left's keys

-- Decoded values that aren't data.
local ABSENT = {} -- the host has nothing there
local CUT = {} -- a table deeper than MAX_DEPTH, whose contents the fingerprint doesn't read
local UNSENDABLE = {} -- a value no message can carry, such as a function

local fingerprint = nil -- this machine's, until something may have changed it
local level1 = nil -- level-1 key -> hash, worked out with the fingerprint (build 6.2)
local level1_keys = nil -- those keys, in the order they are fed
local entries_by_key = nil -- level-1 key -> its entry
local loaded_level1 = nil -- this machine's level-1 hashes once every mod had loaded (D73)
local since_load_pending = false -- the first fingerprint of a mission logs what has changed since then
local quiet_breeds = false -- leaves out the per-enemy debug lines, for the fingerprint worked out again after a copy
local started = {} -- toggle key -> true while this client has a toggle on to match its host
local data_state = nil -- client: "matches", "pending" (same data, the host hasn't confirmed yet), "partial" or "differs"
local differs_since = nil -- client: when the data last started to differ from the host's
local warned = false -- client: whether the player has been told it differs
local last_toggles = nil
local check_timer = 0
local last_host_fingerprint = nil -- client: the host's, from its last reply

-- Build 6.2 (D72): the rounds.
local send_queue = {}
local send_head = 1
local send_tail = 0
local next_round_id = 0
local client_round = nil -- client: this mission's latest round with the host
local client_gathering = {
	hashes = {},
	values = {},
}
local client_left = nil -- client: what its last round left different, for its fingerprint after that round
local saved = {} -- client: each unit it has written, in order, with its own values from before: { key, snaps }
local saved_keys = {} -- client: level-2 key -> true once its own values are kept
local client_record = nil -- client: this mission's rounds, for the stats line
local announced = nil -- client: the round's outcome last said in chat this mission
local host_states = {} -- host: peer -> its client's rounds this mission
local host_gathering = {} -- host: peer -> the parts of its client's detail

-- Seconds enemy data must differ before either side says so in chat (the hits move to the host at once).
compat.WARN_AFTER = 3

local function toggle_state(toggle)
	local other = get_mod(toggle.mod_name)

	if not other or other.is_enabled and not other:is_enabled() then
		return nil
	end

	local tables = Managers.vmf and Managers.vmf.persistent_tables
	local by_mod = tables and tables[toggle.mod_name]
	local state = by_mod and by_mod[toggle.table_name]

	return type(state) == "table" and state or nil
end

-- The mirrored toggles switched on here, as a comma-separated list of keys ("" for none).
function compat.active_toggles()
	local keys = {}

	for i = 1, #TOGGLES do
		local state = toggle_state(TOGGLES[i])

		if state and state.active then
			keys[#keys + 1] = TOGGLES[i].key
		end
	end

	return table.concat(keys, ",")
end

-- The entries of a table that the fingerprint reads, and so a round copies: string and number keys, with numbers,
-- strings, booleans or tables. Functions and the like are left out, on both sides, and so are the bots' own values
-- (keys beginning bot_threat, T31): only bots read them, and bots run on the host, so a copy leaves this client's.
local function hashable(key, value)
	local key_type = type(key)
	local value_type = type(value)

	if key_type == "string" and string.find(key, "^bot_threat") then
		return false
	end

	return (key_type == "string" or key_type == "number") and (value_type == "number" or value_type == "string" or value_type == "boolean" or value_type == "table")
end

local function sorted_keys(t)
	local keys = {}

	for key, value in pairs(t) do
		if hashable(key, value) then
			keys[#keys + 1] = key
		end
	end

	table.sort(keys, function (a, b)
		local type_a, type_b = type(a), type(b)

		if type_a ~= type_b then
			return type_a < type_b
		end

		return a < b
	end)

	return keys
end

-- Writes a value as text in a fixed order, so the same data gives the same text on every machine.
local function feed(out, value, depth)
	local value_type = type(value)

	if value_type == "number" then
		out[#out + 1] = string.format("%.4f", value)
	elseif value_type == "string" then
		out[#out + 1] = value
	elseif value_type == "boolean" then
		out[#out + 1] = value and "T" or "F"
	elseif value_type == "table" then
		if depth >= MAX_DEPTH then
			out[#out + 1] = "{}"

			return
		end

		out[#out + 1] = "{"

		local keys = sorted_keys(value)

		for i = 1, #keys do
			local key = keys[i]

			out[#out + 1] = tostring(key)
			out[#out + 1] = "="

			feed(out, value[key], depth + 1)
		end

		out[#out + 1] = "}"
	else
		out[#out + 1] = "-"
	end
end

-- The listed fields of a table that it has, each with its name, in the list's order.
local function feed_fields(out, value, fields)
	for i = 1, #fields do
		local field_value = value[fields[i]]

		if field_value ~= nil then
			out[#out + 1] = fields[i]

			feed(out, field_value, 0)
		end
	end
end

-- djb2, kept exact in a double: the hash stays below 2^32 and h * 33 below 2^38.
local function hash_text(text)
	local hash = 5381
	local length = #text
	local i = 1

	while i <= length do
		local last = math.min(i + 63, length)
		local bytes = { string.byte(text, i, last) }

		for k = 1, #bytes do
			hash = (hash * 33 + bytes[k]) % 4294967296
		end

		i = last + 1
	end

	return string.format("%04x%04x", math.floor(hash / 65536), hash % 65536)
end

-- A name in a key: letters, digits, "_", "." and "-" as they are, every other byte as %XX, so the lists' separators
-- (";", "=", ":", "@" and "#") never appear in one.
local function escape_key(text)
	return (string.gsub(tostring(text), "[^%w_%.%-]", function (char)
		return string.format("%%%02X", string.byte(char))
	end))
end

-- A string value: as it is but for "%", the characters cjson would lengthen ('"', "\" and control characters) and
-- bytes past 127, each as %XX.
local function escape_value(text)
	return (string.gsub(text, "[%%\"\\%c\128-\255]", function (char)
		return string.format("%%%02X", string.byte(char))
	end))
end

local function unescape(text)
	return (string.gsub(text, "%%(%x%x)", function (hex)
		return string.char(tonumber(hex, 16))
	end))
end

-- A mod's name for the lists (D73): "?" for every character outside a plain set, cut to MOD_NAME_LENGTH.
local function clean_name(name)
	local text = string.gsub(tostring(name or "?"), "[^%w _%.%-%(%)%[%]&!'+,]", "?")

	return string.sub(text, 1, MOD_NAME_LENGTH)
end

-- A number exactly, as the shortest text that reads back as the same number.
local function number_text(value)
	if value ~= value then
		return "nan"
	elseif value == math.huge then
		return "inf"
	elseif value == -math.huge then
		return "-inf"
	end

	local short = string.format("%.15g", value)

	if tonumber(short) == value then
		return short
	end

	return string.format("%.17g", value)
end

local function text_number(text)
	if text == "nan" then
		return 0 / 0
	elseif text == "inf" then
		return math.huge
	elseif text == "-inf" then
		return -math.huge
	end

	return tonumber(text)
end

local function player_name(peer)
	local player = peer and Managers.player and Managers.player:player_from_peer_id(peer)

	return player and player:name() or tostring(peer)
end

local function own_name()
	local player = Managers.player and Managers.player:local_player()

	return player and player:name() or "this player"
end

local function key_list(keys)
	if #keys == 0 then
		return "none"
	end

	if #keys <= LIST_LENGTH then
		return table.concat(keys, ", ")
	end

	local shown = {}

	for i = 1, LIST_LENGTH do
		shown[i] = keys[i]
	end

	return string.format("%s and %d more", table.concat(shown, ", "), #keys - LIST_LENGTH)
end

local function collect_actions(node, list, depth)
	if type(node) ~= "table" or depth > 30 then
		return
	end

	if ACTION_NODES[node[1]] and type(node.action_data) == "table" then
		list[#list + 1] = {
			name = tostring(node.name or node[1]),
			action = node.action_data,
		}
	end

	for i = 2, #node do
		collect_actions(node[i], list, depth + 1)
	end
end

local function has_judged_node(node, depth)
	if type(node) ~= "table" or depth > 30 then
		return false
	end

	if JUDGED_NODES[node[1]] then
		return true
	end

	for i = 2, #node do
		if has_judged_node(node[i], depth + 1) then
			return true
		end
	end

	return false
end

local judged_breeds = nil -- worked out once: the game's breeds and trees don't change while it runs

-- The breeds to fingerprint, sorted by name so every machine feeds them in the same order: { name, decides }, where
-- decides says this client decides that enemy's reactions. Bosses count since build 6: the monsters' reactions are
-- decided on clients (D63), and every boss's attacks are judged there (D61); the lords, whose reactions stay with the
-- host (D64), get only the breed fields judging reads (REACH_FIELDS).
local function fingerprint_breeds()
	if judged_breeds then
		return judged_breeds
	end

	local list = {}

	for name, breed in pairs(Breeds) do
		if type(breed) == "table" and breed.name == name then
			local decides = pc.REACTION_BREEDS[name] == true

			if decides or not breed.is_player and has_judged_node(pc.tree_of(breed), 0) then
				list[#list + 1] = {
					name = name,
					decides = decides,
				}
			end
		end
	end

	table.sort(list, function (a, b)
		return a.name < b.name
	end)

	judged_breeds = list

	return list
end

-- Build 6.2: the units of an enemy type's entry. Its own fields ("e"), each one unit of Breeds[name], all the listed
-- ones whether it has them or not; or its actions ("a"), one unit per action node of its behaviour tree, named as the
-- tree names it, with "#<n>" for the n-th where two share a name.
local function breed_units(entry)
	local breed = Breeds[entry.breed.name]
	local units = {}

	if type(breed) ~= "table" then
		return units
	end

	if entry.part == "e" then
		local fields = entry.breed.decides and BREED_FIELDS or REACH_FIELDS

		for i = 1, #fields do
			units[i] = {
				key = fields[i],
				kind = "field",
				parent = breed,
				name = fields[i],
			}
		end

		return units
	end

	local list = {}

	collect_actions(pc.tree_of(breed), list, 0)

	local counts, seen = {}, {}

	for i = 1, #list do
		counts[list[i].name] = (counts[list[i].name] or 0) + 1
	end

	for i = 1, #list do
		local name = list[i].name

		seen[name] = (seen[name] or 0) + 1
		units[#units + 1] = {
			key = escape_key(name) .. (counts[name] > 1 and "#" .. seen[name] or ""),
			kind = "node",
			target = list[i].action,
		}
	end

	table.sort(units, function (a, b)
		return a.key < b.key
	end)

	return units
end

-- Build 6.2: the units of a group's entry, one per template, sorted by name.
local function group_units(group)
	local container = group.container()
	local units = {}

	if type(container) ~= "table" then
		return units
	end

	if group.names then
		for i = 1, #group.names do
			units[i] = {
				key = escape_key(group.names[i]),
				kind = "whole",
				parent = container,
				name = group.names[i],
			}
		end

		return units
	end

	local names = {}

	for name, template in pairs(container) do
		if type(name) == "string" and type(template) == "table" and (group.kind ~= "explosion" or type(template.explosion) == "table") then
			names[#names + 1] = name
		end
	end

	table.sort(names)

	for i = 1, #names do
		local name = names[i]

		if group.kind == "whole" then
			units[i] = {
				key = escape_key(name),
				kind = "whole",
				parent = container,
				name = name,
			}
		else
			units[i] = {
				key = escape_key(name),
				kind = group.kind,
				target = container[name],
				fields = group.fields,
			}
		end
	end

	return units
end

local function entry_units(entry)
	if entry.group then
		return group_units(entry.group)
	end

	return breed_units(entry)
end

-- One unit's data as the text its hash is taken from.
local function unit_text(unit)
	local out = {
		unit.key,
	}
	local kind = unit.kind

	if kind == "field" or kind == "whole" then
		feed(out, unit.parent[unit.name], 0)
	elseif kind == "fields" then
		feed_fields(out, unit.target, unit.fields)
	elseif kind == "explosion" then
		feed(out, unit.target.is_grenade, 0)
		feed_fields(out, unit.target.explosion, EXPLOSION_FIELDS)
	else
		local action = unit.target

		feed_fields(out, action, ACTION_FIELDS)

		-- Build 6.1: the rings' own data, without what the host's node writes into it as the spell runs.
		if type(action.ring_sequence) == "table" then
			out[#out + 1] = "ring_sequence"

			for k = 1, #action.ring_sequence do
				if type(action.ring_sequence[k]) == "table" then
					feed_fields(out, action.ring_sequence[k], RING_FIELDS)
				end
			end
		end
	end

	return table.concat(out, "|")
end

local function entry_hash(entry)
	local units = entry_units(entry)
	local texts = {}

	for i = 1, #units do
		texts[i] = unit_text(units[i])
	end

	return hash_text(table.concat(texts, "|"))
end

-- The level-2 hashes of one entry: unit key -> hash, unit key -> unit, and the keys in order.
local function unit_hashes(entry)
	local units = entry_units(entry)
	local hashes, by_key, order = {}, {}, {}

	for i = 1, #units do
		local unit = units[i]

		hashes[unit.key] = hash_text(unit_text(unit))
		by_key[unit.key] = unit
		order[i] = unit.key
	end

	return hashes, by_key, order
end

-- The level-1 entries, in the order they are fed: every fingerprinted enemy type's own fields, then their actions,
-- then the groups.
local function level1_entries()
	local entries = {}
	local breeds = fingerprint_breeds()

	for i = 1, #breeds do
		entries[#entries + 1] = {
			key = "b:" .. escape_key(breeds[i].name) .. ":e",
			section = "enemies",
			breed = breeds[i],
			part = "e",
		}
	end

	for i = 1, #breeds do
		entries[#entries + 1] = {
			key = "b:" .. escape_key(breeds[i].name) .. ":a",
			section = "actions",
			breed = breeds[i],
			part = "a",
		}
	end

	for i = 1, #GROUPS do
		entries[#entries + 1] = {
			key = "g:" .. GROUPS[i].key,
			section = GROUPS[i].section,
			group = GROUPS[i],
		}
	end

	return entries
end

-- This machine's fingerprint: one 8-character hash per section, joined with "-", each from the hashes of its level-1
-- entries. Also returns those hashes, their keys in order, and the entries by key.
local function compute()
	local hashes, keys, by_key = {}, {}, {}
	local sections = {}

	for i = 1, #SECTIONS do
		sections[SECTIONS[i]] = {}
	end

	local ok_list, entries = pcall(level1_entries)

	if not ok_list then
		pc.print("could not list the enemy data: %s", tostring(entries))

		entries = {}
	end

	for i = 1, #entries do
		local entry = entries[i]
		local ok, hash = pcall(entry_hash, entry)

		if not ok then
			pc.print("could not fingerprint the enemy data's %s: %s", entry.key, tostring(hash))

			hash = "error000"
		end

		hashes[entry.key] = hash
		keys[#keys + 1] = entry.key
		by_key[entry.key] = entry

		local list = sections[entry.section]

		list[#list + 1] = entry.key .. "=" .. hash
	end

	local parts = {}

	for i = 1, #SECTIONS do
		parts[i] = hash_text(table.concat(sections[SECTIONS[i]], "|"))
	end

	return table.concat(parts, "-"), hashes, keys, by_key
end

-- D73: which level-1 entries have changed here since every mod had loaded, so a host's log shows what a mod switched
-- on in chat changes, even with no client.
local function log_since_loading()
	if not loaded_level1 or not level1 then
		return
	end

	local changed = {}

	for i = 1, #level1_keys do
		local key = level1_keys[i]
		local before = loaded_level1[key]

		if before == nil then
			changed[#changed + 1] = key .. " (new)"
		elseif before ~= level1[key] then
			changed[#changed + 1] = key
		end
	end

	for key in pairs(loaded_level1) do
		if level1[key] == nil then
			changed[#changed + 1] = key .. " (gone)"
		end
	end

	table.sort(changed)
	pc.log("enemy data changed here since loading: %s", key_list(changed))
end

-- This machine's fingerprint of the enemy data: one 8-character hash per section, joined with "-".
function compat.fingerprint()
	-- A difficulty mod switched on or off here changes the data. The host's reply carries its toggles and its
	-- fingerprint together, so they must agree (2026-11-12: a reply with Deathwish on still had the old fingerprint).
	local toggles = compat.active_toggles()

	if toggles ~= last_toggles then
		last_toggles = toggles
		fingerprint = nil
	end

	if fingerprint then
		return fingerprint
	end

	local ok, result, hashes, keys, by_key = pcall(compute)

	if ok then
		fingerprint, level1, level1_keys, entries_by_key = result, hashes, keys, by_key
	else
		pc.print("could not fingerprint the enemy data: %s", tostring(result))

		fingerprint, level1, level1_keys, entries_by_key = "error000-error000-error000-error000", {}, {}, {}
	end

	pc.log("enemy data fingerprint %s", fingerprint)

	-- One line per enemy type, so the host's and a client's logs show which enemies differ, which points at the mod
	-- that changes them (2.2 playtest: one client's enemies and attacks differed for an hour, cause unknown).
	if pc.debug and not quiet_breeds then
		local ok_list, breeds = pcall(fingerprint_breeds)

		for i = 1, ok_list and #breeds or 0 do
			local entry = breeds[i]
			local name = escape_key(entry.name)

			pc.log("enemy data breed=%s reactions=%s enemy=%s actions=%s", entry.name, entry.decides and "client" or "host", tostring(level1["b:" .. name .. ":e"]), tostring(level1["b:" .. name .. ":a"]))
		end
	end

	if since_load_pending then
		since_load_pending = false

		log_since_loading()
	end

	return fingerprint
end

function compat.invalidate()
	fingerprint = nil
end

-- D73: called once every mod has loaded (VMF's on_all_mods_loaded), for the "changed here since loading" lines.
function compat.note_loaded()
	local ok, result, hashes = pcall(compute)

	if ok then
		loaded_level1 = hashes
	else
		pc.print("could not note the enemy data once the mods had loaded: %s", tostring(result))
	end
end

-- What differs between two fingerprints, in words.
function compat.differences(a, b)
	local labels = {}

	if type(a) ~= "string" or type(b) ~= "string" then
		return "unknown"
	end

	for i = 1, #SECTIONS do
		local first = (i - 1) * 9 + 1

		if string.sub(a, first, first + 7) ~= string.sub(b, first, first + 7) then
			labels[#labels + 1] = SECTION_LABELS[SECTIONS[i]]
		end
	end

	return #labels > 0 and table.concat(labels, ", ") or "nothing"
end

-- Build 6.2: a value for pc_data_values. Numbers exactly, strings with their length, booleans, and tables with their
-- keys' types, to the depth the fingerprint reads them, past which a table is only marked as one.
local function encode(out, value, depth)
	local value_type = type(value)

	if value_type == "number" then
		out[#out + 1] = "n" .. number_text(value) .. ";"
	elseif value_type == "string" then
		local text = escape_value(value)

		out[#out + 1] = "s" .. #text .. ":" .. text
	elseif value_type == "boolean" then
		out[#out + 1] = value and "t" or "f"
	elseif value_type == "table" then
		if depth >= MAX_DEPTH then
			out[#out + 1] = "c"

			return
		end

		out[#out + 1] = "{"

		local keys = sorted_keys(value)

		for i = 1, #keys do
			encode(out, keys[i], 0)
			encode(out, value[keys[i]], depth + 1)
		end

		out[#out + 1] = "}"
	else
		out[#out + 1] = "x"
	end
end

-- A field's value: "x" if the host doesn't have it, "u" for a value no message can carry.
local function encode_slot(out, value)
	if value == nil then
		out[#out + 1] = "x"
	elseif hashable("key", value) then
		encode(out, value, 0)
	else
		out[#out + 1] = "u"
	end
end

-- The listed fields a table has, as one table.
local function encode_fields(out, target, fields)
	out[#out + 1] = "{"

	for i = 1, #fields do
		local value = target[fields[i]]

		if value ~= nil then
			encode(out, fields[i], 0)
			encode_slot(out, value)
		end
	end

	out[#out + 1] = "}"
end

local function encode_unit(out, unit)
	local kind = unit.kind

	if kind == "field" or kind == "whole" then
		encode_slot(out, unit.parent[unit.name])
	elseif kind == "fields" then
		encode_fields(out, unit.target, unit.fields)
	elseif kind == "explosion" then
		out[#out + 1] = "{"

		if unit.target.is_grenade ~= nil then
			encode(out, "is_grenade", 0)
			encode_slot(out, unit.target.is_grenade)
		end

		encode(out, "explosion", 0)
		encode_fields(out, unit.target.explosion, EXPLOSION_FIELDS)

		out[#out + 1] = "}"
	else
		local action = unit.target

		out[#out + 1] = "{"

		for i = 1, #ACTION_FIELDS do
			local value = action[ACTION_FIELDS[i]]

			if value ~= nil then
				encode(out, ACTION_FIELDS[i], 0)
				encode_slot(out, value)
			end
		end

		local rings = action.ring_sequence

		if type(rings) == "table" then
			encode(out, "ring_sequence", 0)

			out[#out + 1] = "{"

			for k = 1, #rings do
				encode(out, k, 0)

				if type(rings[k]) == "table" then
					encode_fields(out, rings[k], RING_FIELDS)
				else
					out[#out + 1] = "x"
				end
			end

			out[#out + 1] = "}"
		end

		out[#out + 1] = "}"
	end
end

-- One value from position pos of the text: the value and the position after it, or nil if the text is malformed.
local function decode(text, pos)
	local token = string.sub(text, pos, pos)

	if token == "n" then
		local stop = string.find(text, ";", pos + 1, true)
		local number = stop and text_number(string.sub(text, pos + 1, stop - 1))

		if number == nil then
			return nil
		end

		return number, stop + 1
	elseif token == "s" then
		local colon = string.find(text, ":", pos + 1, true)
		local length = colon and tonumber(string.sub(text, pos + 1, colon - 1))

		if not length or length < 0 or length ~= math.floor(length) or colon + length > #text then
			return nil
		end

		return unescape(string.sub(text, colon + 1, colon + length)), colon + length + 1
	elseif token == "t" then
		return true, pos + 1
	elseif token == "f" then
		return false, pos + 1
	elseif token == "x" then
		return ABSENT, pos + 1
	elseif token == "c" then
		return CUT, pos + 1
	elseif token == "u" then
		return UNSENDABLE, pos + 1
	elseif token == "{" then
		local result = {}

		pos = pos + 1

		while string.sub(text, pos, pos) ~= "}" do
			local key, after_key = decode(text, pos)
			local key_type = type(key)

			-- A number key can't be NaN in a Lua table.
			if key_type ~= "string" and (key_type ~= "number" or key ~= key) then
				return nil
			end

			local value, after_value = decode(text, after_key)

			if value == nil then
				return nil
			end

			result[key] = value
			pos = after_value
		end

		return result, pos + 1
	end

	return nil
end

-- The units of pc_data_values: each a key, then its value or a marker: "L" the host has it and this client doesn't, "H"
-- this client has it and the host doesn't, "T" (for an enemy type's actions) the two behaviour trees differ.
local function parse_values(text)
	local items = {}
	local pos = 1
	local length = #text

	while pos <= length do
		local key, after = decode(text, pos)

		if type(key) ~= "string" then
			return nil, "malformed key at " .. pos
		end

		local marker = string.sub(text, after, after)

		if marker == "L" or marker == "H" or marker == "T" then
			items[#items + 1] = {
				key = key,
				marker = marker,
			}
			pos = after + 1
		else
			local value, next_pos = decode(text, after)

			if value == nil then
				return nil, "malformed value of " .. key
			end

			items[#items + 1] = {
				key = key,
				value = value,
			}
			pos = next_pos
		end
	end

	return items
end

-- A list's entries in parts of at most PART_LENGTH characters, joined with ";" within each.
local function split_list(items)
	local parts = {}
	local current = {}
	local length = 0

	for i = 1, #items do
		local item = items[i]
		local added = length > 0 and #item + 1 or #item

		if length > 0 and length + added > PART_LENGTH then
			parts[#parts + 1] = table.concat(current, ";")
			current = {}
			length = 0
			added = #item
		end

		current[#current + 1] = item
		length = length + added
	end

	parts[#parts + 1] = table.concat(current, ";")

	return parts
end

-- A text in parts of at most PART_LENGTH characters as cjson sends them, where a "/" may take two.
local function split_text(text)
	local parts = {}
	local start = 1
	local length = #text

	while start <= length do
		local budget = PART_LENGTH
		local stop = start - 1

		while stop < length and budget > 0 do
			stop = stop + 1
			budget = budget - (string.byte(text, stop) == 47 and 2 or 1)
		end

		parts[#parts + 1] = string.sub(text, start, stop)
		start = stop + 1
	end

	if #parts == 0 then
		parts[1] = ""
	end

	return parts
end

-- A list of key=value entries joined with ";". An "@<prefix>" entry puts that prefix and ":" before the keys after it
-- ("@" alone clears it), and "m:<id>=<VMF flag><name>" entries outside a prefix are mods. Returns full key -> value,
-- the keys in order, mod id -> { id, vmf, name }, and prefix -> its keys in order.
local function parse_list(text)
	local values, order, mods, groups = {}, {}, {}, {}
	local prefix = ""

	for item in string.gmatch(text, "[^;]+") do
		if string.sub(item, 1, 1) == "@" then
			prefix = string.sub(item, 2)
		else
			local key, value = string.match(item, "^([^=]+)=(.*)$")

			if key then
				if prefix == "" and string.sub(key, 1, 2) == "m:" then
					local id = string.sub(key, 3)

					mods[id] = {
						id = id,
						vmf = string.sub(value, 1, 1),
						name = string.sub(value, 2),
					}
				else
					local full = prefix ~= "" and prefix .. ":" .. key or key

					values[full] = value
					order[#order + 1] = full

					if prefix ~= "" then
						local list = groups[prefix]

						if not list then
							list = {}
							groups[prefix] = list
						end

						list[#list + 1] = key
					end
				end
			end
		end
	end

	return values, order, mods, groups
end

-- D73: the mods this machine runs, from the game's mod list (Managers.mod._mods), each with whether VMF has it
-- switched on ("1" or "0"), or "-" where it isn't a VMF mod.
local function mod_entries()
	local list = {}
	local manager = Managers.mod
	local mods = manager and manager._mods

	if type(mods) ~= "table" then
		return list
	end

	local states = {}
	local vmf = get_mod("VMF")
	local vmf_mods = vmf and vmf.mods

	if type(vmf_mods) == "table" then
		for _, other in pairs(vmf_mods) do
			if type(other) == "table" and type(other.get_internal_data) == "function" then
				local ok, id = pcall(other.get_internal_data, other, "workshop_id")
				local ok_on, on = pcall(other.is_enabled, other)

				if ok and id ~= nil then
					local key = tostring(id)

					-- A Workshop item can hold several VMF mods: on if any of them is.
					states[key] = (states[key] == "1" or ok_on and on == true) and "1" or "0"
				end
			end
		end
	end

	for i = 1, #mods do
		local entry = mods[i]

		if type(entry) == "table" and entry.id ~= nil and entry.enabled ~= false then
			local id = tostring(entry.id)

			list[#list + 1] = {
				id = id,
				vmf = states[id] or "-",
				name = clean_name(entry.name),
			}
		end
	end

	table.sort(list, function (a, b)
		return a.id < b.id
	end)

	return list
end

local function mod_items()
	local items = {}
	local mods = mod_entries()

	for i = 1, #mods do
		items[i] = "m:" .. escape_key(mods[i].id) .. "=" .. mods[i].vmf .. mods[i].name
	end

	return items
end

local function mods_by_id()
	local by_id = {}
	local mods = mod_entries()

	for i = 1, #mods do
		by_id[mods[i].id] = mods[i]
	end

	return by_id
end

local function describe_mod(entry)
	return string.format("%s (%s)%s", entry.name, entry.id, KNOWN_DIFFICULTY_MODS[entry.id] and " [difficulty mod]" or "")
end

-- D73: the mods only one side runs and, of those both run, the ones VMF has switched on for one side only, each
-- described; and the known difficulty mods among them, for the stats line.
local function compare_mods(mine, theirs, my_label, their_label)
	local only_mine, only_theirs, one_side_on, difficulty = {}, {}, {}, {}

	for id, entry in pairs(mine) do
		local other = theirs[id]

		if not other then
			only_mine[#only_mine + 1] = describe_mod(entry)

			if KNOWN_DIFFICULTY_MODS[id] then
				difficulty[#difficulty + 1] = string.format("%s (%s only)", entry.name, my_label)
			end
		elseif entry.vmf ~= other.vmf and entry.vmf ~= "-" and other.vmf ~= "-" then
			local on_for = entry.vmf == "1" and my_label or their_label

			one_side_on[#one_side_on + 1] = string.format("%s, on for %s only", describe_mod(entry), on_for)

			if KNOWN_DIFFICULTY_MODS[id] then
				difficulty[#difficulty + 1] = string.format("%s (on for %s only)", entry.name, on_for)
			end
		end
	end

	for id, entry in pairs(theirs) do
		if not mine[id] then
			only_theirs[#only_theirs + 1] = describe_mod(entry)

			if KNOWN_DIFFICULTY_MODS[id] then
				difficulty[#difficulty + 1] = string.format("%s (%s only)", entry.name, their_label)
			end
		end
	end

	table.sort(only_mine)
	table.sort(only_theirs)
	table.sort(one_side_on)
	table.sort(difficulty)

	return only_mine, only_theirs, one_side_on, difficulty
end

-- Build 6.2: this client's own value of one slot of a unit, as it was before the first write: each table it holds to
-- the depth a write reaches, and the table itself, so putting it back gives code holding that table its own values.
local function snapshot(value, depth)
	if type(value) == "table" and depth < MAX_DEPTH then
		local entries = {}

		for key, child in pairs(value) do
			entries[key] = snapshot(child, depth + 1)
		end

		return {
			ref = value,
			entries = entries,
		}
	end

	return {
		value = value,
	}
end

local function restore_slot(parent, name, snap)
	if snap.ref then
		local target = snap.ref

		if parent[name] ~= target then
			parent[name] = target
		end

		local stale = {}

		for key in pairs(target) do
			if snap.entries[key] == nil then
				stale[#stale + 1] = key
			end
		end

		for i = 1, #stale do
			target[stale[i]] = nil
		end

		for key, child in pairs(snap.entries) do
			restore_slot(target, key, child)
		end
	elseif parent[name] ~= snap.value then
		parent[name] = snap.value
	end
end

-- Writes the host's value into parent[name] in place. A table is merged into the one already there, so code holding
-- that table sees the host's values; entries the host doesn't have go, except those the fingerprint never reads
-- (functions and the like), which stay.
local function merge_into(parent, name, value, depth)
	if value == ABSENT then
		if parent[name] ~= nil then
			parent[name] = nil
		end

		return
	elseif value == CUT then
		if type(parent[name]) ~= "table" then
			parent[name] = {}
		end

		return
	elseif value == UNSENDABLE then
		return
	elseif type(value) ~= "table" then
		if parent[name] ~= value then
			parent[name] = value
		end

		return
	end

	local target = parent[name]

	if type(target) ~= "table" then
		target = {}
		parent[name] = target
	end

	local stale = {}

	for key, current in pairs(target) do
		if value[key] == nil and hashable(key, current) then
			stale[#stale + 1] = key
		end
	end

	for i = 1, #stale do
		target[stale[i]] = nil
	end

	for key, incoming in pairs(value) do
		merge_into(target, key, incoming, depth + 1)
	end
end

local function present(value)
	if value == nil then
		return ABSENT
	end

	return value
end

-- The places a unit's write reaches, { table, key, label } each, and the host's values for them, in the same order.
local function unit_slots(unit, value)
	local slots, values = {}, {}
	local kind = unit.kind

	if kind == "field" or kind == "whole" then
		slots[1] = {
			unit.parent,
			unit.name,
			unit.name,
		}
		values[1] = value
	elseif kind == "fields" then
		for i = 1, #unit.fields do
			slots[i] = {
				unit.target,
				unit.fields[i],
				unit.fields[i],
			}
			values[i] = present(value[unit.fields[i]])
		end
	elseif kind == "explosion" then
		slots[1] = {
			unit.target,
			"is_grenade",
			"is_grenade",
		}
		values[1] = present(value.is_grenade)

		for i = 1, #EXPLOSION_FIELDS do
			slots[#slots + 1] = {
				unit.target.explosion,
				EXPLOSION_FIELDS[i],
				"explosion." .. EXPLOSION_FIELDS[i],
			}
			values[#values + 1] = present(value.explosion[EXPLOSION_FIELDS[i]])
		end
	else
		local action = unit.target

		for i = 1, #ACTION_FIELDS do
			slots[i] = {
				action,
				ACTION_FIELDS[i],
				ACTION_FIELDS[i],
			}
			values[i] = present(value[ACTION_FIELDS[i]])
		end

		local rings = action.ring_sequence

		if type(rings) == "table" then
			for k = 1, #rings do
				for i = 1, #RING_FIELDS do
					slots[#slots + 1] = {
						rings[k],
						RING_FIELDS[i],
						string.format("ring_sequence.%d.%s", k, RING_FIELDS[i]),
					}
					values[#values + 1] = present(value.ring_sequence[k][RING_FIELDS[i]])
				end
			end
		end
	end

	return slots, values
end

-- A decoded table of data, not one of the markers above.
local function data_table(value)
	return type(value) == "table" and value ~= ABSENT and value ~= CUT and value ~= UNSENDABLE
end

-- Whether this client can take the host's value of a unit: true, or why not.
local function can_write(unit, value)
	local kind = unit.kind

	if kind == "field" then
		return type(unit.parent) == "table" or "no such enemy type here"
	elseif kind == "whole" then
		if type(unit.parent) ~= "table" or type(unit.parent[unit.name]) ~= "table" then
			return "no such template here"
		end

		return data_table(value) or "the host doesn't have it"
	end

	if type(unit.target) ~= "table" or not data_table(value) then
		return "the host's value isn't one this client can take"
	end

	if kind == "explosion" then
		return type(unit.target.explosion) == "table" and data_table(value.explosion) or "no blast data"
	elseif kind == "node" then
		local own_rings = unit.target.ring_sequence
		local host_rings = value.ring_sequence

		if type(own_rings) == "table" or host_rings ~= nil then
			if type(own_rings) ~= "table" or not data_table(host_rings) or #own_rings ~= #host_rings then
				return "its rings differ in number"
			end

			for k = 1, #own_rings do
				if type(own_rings[k]) ~= "table" or not data_table(host_rings[k]) then
					return "its rings differ"
				end
			end
		end
	end

	return true
end

local function short(value)
	if value == nil or value == ABSENT then
		return "nil"
	elseif value == CUT then
		return "{...}"
	elseif value == UNSENDABLE then
		return "(a function)"
	end

	local value_type = type(value)

	if value_type == "number" then
		return string.format("%.4g", value)
	elseif value_type == "string" then
		return #value > 24 and string.sub(value, 1, 24) .. "..." or value
	elseif value_type == "table" then
		local count = 0

		for _ in pairs(value) do
			count = count + 1
		end

		return "{" .. count .. "}"
	elseif value_type == "boolean" then
		return tostring(value)
	end

	return "(a " .. value_type .. ")"
end

-- The leaves that differ between this client's value and the host's, as "path old -> new", for the log.
local function diff(path, current, incoming, out, depth)
	if incoming == ABSENT then
		incoming = nil
	elseif incoming == UNSENDABLE then
		return
	elseif incoming == CUT then
		if type(current) ~= "table" then
			out[#out + 1] = path .. " " .. short(current) .. " -> {...}"
		end

		return
	end

	if type(current) == "table" and type(incoming) == "table" and depth < MAX_DEPTH then
		local keys = sorted_keys(current)

		for i = 1, #keys do
			if incoming[keys[i]] == nil then
				diff(path .. "." .. tostring(keys[i]), current[keys[i]], nil, out, depth + 1)
			end
		end

		local incoming_keys = {}

		for key in pairs(incoming) do
			incoming_keys[#incoming_keys + 1] = key
		end

		table.sort(incoming_keys, function (a, b)
			local type_a, type_b = type(a), type(b)

			if type_a ~= type_b then
				return type_a < type_b
			end

			return a < b
		end)

		for i = 1, #incoming_keys do
			diff(path .. "." .. tostring(incoming_keys[i]), current[incoming_keys[i]], incoming[incoming_keys[i]], out, depth + 1)
		end

		return
	end

	if current == incoming or current ~= current and incoming ~= incoming then
		return
	end

	out[#out + 1] = path .. " " .. short(current) .. " -> " .. short(incoming)
end

-- Writes the host's value of one unit into this client's copy, keeping this client's own values the first time.
-- Returns true and what changed, or false and why not.
local function write_unit(key, unit, value)
	local allowed = can_write(unit, value)

	if allowed ~= true then
		return false, allowed
	end

	local slots, values = unit_slots(unit, value)
	local changes = {}

	for i = 1, #slots do
		diff(slots[i][3], slots[i][1][slots[i][2]], values[i], changes, 0)
	end

	local saved_now = false

	if not saved_keys[key] then
		local snaps = {}

		for i = 1, #slots do
			snaps[i] = {
				slots[i][1],
				slots[i][2],
				snapshot(slots[i][1][slots[i][2]], 0),
			}
		end

		saved[#saved + 1] = {
			key = key,
			snaps = snaps,
		}
		saved_keys[key] = true
		saved_now = true
	end

	local ok, problem = pcall(function ()
		for i = 1, #slots do
			merge_into(slots[i][1], slots[i][2], values[i], 0)
		end
	end)

	if not ok then
		-- A table the game won't let a mod change: this unit goes back to its own values.
		if saved_now then
			local snaps = saved[#saved].snaps

			for i = #snaps, 1, -1 do
				pcall(restore_slot, snaps[i][1], snaps[i][2], snaps[i][3])
			end
		end

		return false, "the write failed: " .. tostring(problem)
	end

	return true, changes
end

local function change_list(changes)
	if #changes == 0 then
		return "nothing the log can show (a difference only in the decimals past the fingerprint's)"
	end

	if #changes <= CHANGE_LIMIT then
		return table.concat(changes, ", ")
	end

	local shown = {}

	for i = 1, CHANGE_LIMIT do
		shown[i] = changes[i]
	end

	return string.format("%s and %d more", table.concat(shown, ", "), #changes - CHANGE_LIMIT)
end

-- Puts back this client's own values of every unit it has written, newest first, so a table two units share ends with
-- its own values; then the caches built from them are emptied, and the fingerprint is worked out again.
function compat.put_back(reason)
	if #saved == 0 then
		return
	end

	local count = #saved

	for i = #saved, 1, -1 do
		local record = saved[i]
		local snaps = record.snaps

		for j = #snaps, 1, -1 do
			local ok, problem = pcall(restore_slot, snaps[j][1], snaps[j][2], snaps[j][3])

			if not ok then
				pc.print("client data could not put back %s: %s", record.key, tostring(problem))
			end
		end
	end

	saved = {}
	saved_keys = {}
	client_left = nil
	fingerprint = nil
	-- Its hits wait for the host's next reply, which goes by the fingerprint of this client's own data again.
	data_state = nil

	pcall(pc.empty_data_caches)
	pc.log("client data restored %d units: %s", count, tostring(reason))

	if not pc.is_server() and pc.client then
		pc.client.hello_now()
	end
end

local function queue(name, peer, ...)
	send_tail = send_tail + 1
	send_queue[send_tail] = {
		name = name,
		peer = peer,
		count = select("#", ...),
		args = {
			...,
		},
	}
end

local function flush_queue()
	local sent = 0

	while sent < PARTS_PER_FRAME and send_head <= send_tail do
		local entry = send_queue[send_head]

		send_queue[send_head] = nil
		send_head = send_head + 1
		sent = sent + 1

		mod:network_send(entry.name, entry.peer, unpack(entry.args, 1, entry.count))
	end

	if send_head > send_tail then
		send_queue = {}
		send_head = 1
		send_tail = 0
	end
end

local function queue_parts(name, peer, round_id, parts)
	local characters = 0

	for i = 1, #parts do
		characters = characters + #parts[i]

		queue(name, peer, pc.VERSION, round_id, i, #parts, parts[i])
	end

	return characters
end

-- One message's parts, per sender and round. Returns the parts in order once every one has arrived.
local function gather(store, sender, round_id, part, parts, text)
	local entry = store[sender]

	if not entry or entry.round ~= round_id or entry.parts ~= parts then
		entry = {
			round = round_id,
			parts = parts,
			texts = {},
			count = 0,
		}
		store[sender] = entry
	end

	if entry.texts[part] == nil then
		entry.texts[part] = text
		entry.count = entry.count + 1
	end

	if entry.count < parts then
		return nil
	end

	store[sender] = nil

	return entry.texts
end

local function client_label(round)
	return string.format("round=%d host=%s client=%s", round.id, round.host_name, own_name())
end

local function round_running(round)
	return round ~= nil and (round.phase == "hashes" or round.phase == "values")
end

local function present_warning(own, host_fingerprint)
	if warned then
		return
	end

	warned = true

	pc.say("Your enemy data differs from the host's (%s). Your hits are decided on the host until it matches.", compat.differences(own, host_fingerprint))
end

-- Client: a round that can't finish. With quiet, a new round comes, so nothing is said in chat.
local function fail_client_round(round, reason, quiet)
	round.phase = "failed"

	pc.count("client_data_rounds_failed")
	pc.log("client data %s given up: %s", client_label(round), reason)

	if not quiet then
		present_warning(compat.fingerprint(), last_host_fingerprint)
	end
end

-- Client: the host's level-1 hashes have all arrived. Answers with this client's level-2 hashes for each entry that
-- differs, marks the entries only one side has, and adds its own mods (D73).
local function client_take_hashes(round, text)
	local host_level1, host_keys, host_mods = parse_list(text)
	local own = compat.fingerprint()
	local differ, host_only, own_only = {}, {}, {}

	for i = 1, #host_keys do
		local key = host_keys[i]
		local own_hash = level1[key]

		if own_hash == nil then
			host_only[#host_only + 1] = key
		elseif own_hash ~= host_level1[key] then
			differ[#differ + 1] = key
		end
	end

	for i = 1, #level1_keys do
		if host_level1[level1_keys[i]] == nil then
			own_only[#own_only + 1] = level1_keys[i]
		end
	end

	local items = {}

	if #host_only > 0 or #own_only > 0 then
		items[#items + 1] = "@"

		for i = 1, #host_only do
			items[#items + 1] = host_only[i] .. "=-"
		end

		for i = 1, #own_only do
			items[#items + 1] = own_only[i] .. "=+"
		end
	end

	local unit_count = 0

	for i = 1, #differ do
		local key = differ[i]
		local ok, hashes, _, order = pcall(unit_hashes, entries_by_key[key])

		if ok then
			items[#items + 1] = "@" .. key

			for j = 1, #order do
				items[#items + 1] = order[j] .. "=" .. hashes[order[j]]
			end

			unit_count = unit_count + #order
		else
			pc.print("client data %s could not hash the units of %s: %s", client_label(round), key, tostring(hashes))
		end
	end

	items[#items + 1] = "@"

	local mod_list = mod_items()

	for i = 1, #mod_list do
		items[#items + 1] = mod_list[i]
	end

	local parts = split_list(items)
	local characters = queue_parts("pc_data_detail", round.host, round.id, parts)

	round.phase = "values"
	round.last = pc.clock()
	round.own_fingerprint = own
	round.host_level1 = host_level1
	round.host_keys = host_keys
	round.host_only = host_only
	round.own_only = own_only

	local only_mine, only_theirs, one_side_on, difficulty = compare_mods(mods_by_id(), host_mods, "you", "the host")

	client_record = client_record or {
		host = round.host_name,
		rounds = 0,
		units = 0,
		left = {},
		difficulty = {},
	}
	client_record.difficulty = difficulty

	pc.count("client_data_rounds")
	pc.count("client_data_parts_sent", #parts)
	pc.count("client_data_chars_sent", characters)
	pc.log("client data %s: %d entries differ: %s; only the host has %d: %s; only you have %d: %s", client_label(round), #differ, key_list(differ), #host_only, key_list(host_only), #own_only, key_list(own_only))
	pc.log("client data %s mods only the host runs: %s; only you run: %s; switched on for one side only: %s", client_label(round), key_list(only_theirs), key_list(only_mine), key_list(one_side_on))
	pc.log("client data %s sent its detail: %d units in %d parts, %d characters", client_label(round), unit_count, #parts, characters)
end

local function split_key(key)
	local entry_key, unit_key = string.match(key, "^(b:[^:]+:[ea]):(.+)$")

	if entry_key then
		return entry_key, unit_key
	end

	return string.match(key, "^(g:[^:]+):(.+)$")
end

local function find_unit(key, cache)
	local entry_key, unit_key = split_key(key)

	if not entry_key then
		return nil, "malformed key"
	end

	local entry = entries_by_key and entries_by_key[entry_key]

	if not entry then
		return nil, "no such entry here"
	end

	local units = cache[entry_key]

	if not units then
		local ok, list = pcall(entry_units, entry)

		units = {}

		if ok then
			for i = 1, #list do
				units[list[i].key] = list[i]
			end
		end

		cache[entry_key] = units
	end

	local unit = units[unit_key]

	if not unit then
		return nil, entry.part == "a" and "no such action node here" or "no such unit here"
	end

	return unit
end

-- pc_data_left's keys: the groups and the covered enemy types first, which are what the host goes by, then the rest
-- while they fit, then "+<n>" for the rest, or "*" if even the first don't fit.
local function left_text(left)
	local first, rest = {}, {}

	for i = 1, #left do
		local key = left[i]
		local name = string.match(key, "^b:([^:]+):")

		if not name or pc.REACTION_BREEDS[unescape(name)] then
			first[#first + 1] = key
		else
			rest[#rest + 1] = key
		end
	end

	local text = table.concat(first, ";")

	if #text > LEFT_LENGTH then
		return "*"
	end

	local dropped = 0

	for i = 1, #rest do
		if #text + #rest[i] + 1 <= LEFT_LENGTH - 8 then
			text = text ~= "" and text .. ";" .. rest[i] or rest[i]
		else
			dropped = dropped + 1
		end
	end

	if dropped > 0 then
		text = text ~= "" and text .. ";+" .. dropped or "+" .. dropped
	end

	return text
end

-- Client: the host's values have all arrived. Writes them in, works out its fingerprint again, and tells the host
-- what still differs (pc_data_left) before it says hello again.
local function client_take_values(round, text)
	-- This client's data changed during the round (a mirrored difficulty mod was switched): a new round comes.
	if compat.fingerprint() ~= round.own_fingerprint then
		fail_client_round(round, "this client's enemy data changed during the round", true)

		return
	end

	local items, problem = parse_values(text)

	if not items then
		fail_client_round(round, "the host's values couldn't be read: " .. tostring(problem))

		return
	end

	local label = client_label(round)
	local cache = {}
	local copied, not_copied = 0, {}
	local trees, one_sided = {}, {}

	for i = 1, #items do
		local item = items[i]

		if item.marker == "T" then
			trees[item.key] = true
		elseif item.marker then
			local entry_key = split_key(item.key) or item.key
			local list = one_sided[entry_key] or {}

			list[#list + 1] = (item.marker == "L" and "only the host has " or "only you have ") .. tostring(select(2, split_key(item.key)) or item.key)
			one_sided[entry_key] = list
		else
			local unit, why = find_unit(item.key, cache)
			local ok, result = false, why

			if unit then
				ok, result = write_unit(item.key, unit, item.value)
			end

			if ok then
				copied = copied + 1

				pc.log("client data %s copied %s: %s", label, item.key, change_list(result))
			else
				not_copied[#not_copied + 1] = item.key

				pc.log("client data %s not copied %s: %s", label, item.key, tostring(result))
			end
		end
	end

	-- The fingerprint again, with the caches built from the data emptied.
	quiet_breeds = true
	compat.invalidate()

	pcall(pc.empty_data_caches)

	local own = compat.fingerprint()

	quiet_breeds = false

	local left = {}

	for i = 1, #round.host_keys do
		local key = round.host_keys[i]

		if level1[key] ~= round.host_level1[key] then
			left[#left + 1] = key
		end
	end

	for i = 1, #level1_keys do
		if round.host_level1[level1_keys[i]] == nil then
			left[#left + 1] = level1_keys[i]
		end
	end

	local host_only, own_only, failed_in = {}, {}, {}

	for i = 1, #round.host_only do
		host_only[round.host_only[i]] = true
	end

	for i = 1, #round.own_only do
		own_only[round.own_only[i]] = true
	end

	for i = 1, #not_copied do
		local entry_key = split_key(not_copied[i]) or not_copied[i]

		failed_in[entry_key] = (failed_in[entry_key] or 0) + 1
	end

	local global, breeds, covered = false, {}, {}

	for i = 1, #left do
		local key = left[i]
		local why

		if host_only[key] then
			why = "only the host has it"
		elseif own_only[key] then
			why = "only you have it"
		elseif trees[key] then
			why = "the two behaviour trees differ"
		elseif one_sided[key] then
			why = table.concat(one_sided[key], ", ")
		elseif failed_in[key] then
			why = string.format("%d of its units couldn't be copied", failed_in[key])
		else
			why = "it still differs after the copy"
		end

		pc.log("client data %s left %s: %s", label, key, why)

		local name = string.match(key, "^b:([^:]+):")

		if name then
			name = unescape(name)

			if not breeds[name] then
				breeds[name] = true

				if pc.REACTION_BREEDS[name] then
					covered[#covered + 1] = name
				end
			end
		else
			global = true
		end
	end

	table.sort(covered)

	client_left = {
		fingerprint = own,
		global = global,
		breeds = breeds,
		covered = covered,
	}

	local keys = left_text(left)

	-- The host hears what still differs before the hello with the new fingerprint, so both go by it at once.
	mod:network_send("pc_data_left", round.host, pc.VERSION, round.id, own, keys)
	pc.client.hello_now()

	round.phase = "done"

	local record = client_record

	if record then
		record.rounds = record.rounds + 1
		record.units = record.units + copied
		record.left = covered
	end

	pc.count("client_data_units_copied", copied)
	pc.count("client_data_units_not_copied", #not_copied)
	pc.log("client data %s done in %.2f s: copied %d units, %d not; left %d entries (%s); fingerprint now %s, the host's %s", label, pc.clock() - round.t, copied, #not_copied, #left, key_list(left), own, tostring(last_host_fingerprint))

	-- D72, question 4: one line in chat when a round ran, unless it says what was said already this mission.
	if global then
		present_warning(own, last_host_fingerprint)

		return
	end

	local line

	if #covered > 0 then
		line = string.format("Your enemy data (%s) differed from the host's (%s). The host's was copied for this game, except for %s: your hits on them are decided on the host.", own_name(), round.host_name, table.concat(covered, ", "))
	else
		line = string.format("Your enemy data (%s) differed from the host's (%s). The host's was copied for this game.", own_name(), round.host_name)
	end

	if line ~= announced then
		announced = line

		pc.say("%s", line)
	end
end

local function client_hashes_part(sender, round_id, part, parts, list)
	local round = client_round

	if not round or round.id ~= round_id then
		if round_running(round) then
			pc.log("client data %s given up: the host started round %d", client_label(round), round_id)
		end

		round = {
			id = round_id,
			host = sender,
			host_name = player_name(sender),
			t = pc.clock(),
			phase = "hashes",
		}
		client_round = round
		client_gathering = {
			hashes = {},
			values = {},
		}
	elseif round.phase ~= "hashes" then
		return
	end

	round.last = pc.clock()

	local texts = gather(client_gathering.hashes, sender, round_id, part, parts, list)

	if texts then
		client_take_hashes(round, table.concat(texts, ";"))
	end
end

local function client_values_part(sender, round_id, part, parts, text)
	local round = client_round

	if not round or round.id ~= round_id or round.phase ~= "values" or sender ~= round.host then
		return
	end

	round.last = pc.clock()

	local texts = gather(client_gathering.values, sender, round_id, part, parts, text)

	if texts then
		client_take_values(round, table.concat(texts))
	end
end

local function host_state(peer)
	local state = host_states[peer]

	if not state then
		state = {
			rounds = {}, -- "<host fingerprint>/<client fingerprint>" -> true for each round run this mission
			after = {}, -- client fingerprint -> true for each one it reported after a round
			count = 0,
			total = 0,
			units = 0,
		}
		host_states[peer] = state
	end

	return state
end

local function host_label(round, state)
	return string.format("round=%d client=%s host=%s", round.id, state.name or "?", own_name())
end

local function host_warning(state, own, client_fingerprint)
	if state.warned then
		return
	end

	state.warned = true

	pc.say("%s's enemy data differs from yours (%s), for example a difficulty mod that one of you doesn't run. Their hits are decided here until it matches.", state.name or "?", compat.differences(own, client_fingerprint))
end

local function fail_host_round(state, reason, quiet)
	local round = state.round

	round.phase = "failed"

	pc.count("host_data_rounds_failed")
	pc.log("host data %s given up: %s", host_label(round, state), reason)

	if not quiet then
		host_warning(state, compat.fingerprint(), state.fingerprint)
	end
end

-- Host: a round with one client (step 1): this host's level-1 hashes, an enemy type's two under its name, and its mods.
-- Once per mission and pair of fingerprints, never for a fingerprint the client reported after a round, so nothing a
-- round can't fix makes it loop, and at most MAX_ROUNDS.
local function maybe_start_round(peer, state, own, client_fingerprint)
	if type(client_fingerprint) ~= "string" or round_running(state.round) or state.after[client_fingerprint] then
		return
	end

	local pair = own .. "/" .. client_fingerprint

	if state.rounds[pair] or state.count >= MAX_ROUNDS or not level1 then
		return
	end

	state.rounds[pair] = true
	state.count = state.count + 1
	state.total = state.total + 1
	next_round_id = next_round_id + 1

	local round = {
		id = next_round_id,
		phase = "hashes",
		t = pc.clock(),
		host_fingerprint = own,
		client_fingerprint = client_fingerprint,
	}

	round.last = round.t
	state.round = round

	local items, prefixes, by_prefix, plain = {}, {}, {}, {}

	for i = 1, #level1_keys do
		local key = level1_keys[i]
		local prefix, part = string.match(key, "^(b:[^:]+):([ea])$")

		if prefix then
			local list = by_prefix[prefix]

			if not list then
				list = {}
				by_prefix[prefix] = list
				prefixes[#prefixes + 1] = prefix
			end

			list[#list + 1] = part .. "=" .. level1[key]
		else
			plain[#plain + 1] = key .. "=" .. level1[key]
		end
	end

	for i = 1, #prefixes do
		items[#items + 1] = "@" .. prefixes[i]

		local list = by_prefix[prefixes[i]]

		for j = 1, #list do
			items[#items + 1] = list[j]
		end
	end

	items[#items + 1] = "@"

	for i = 1, #plain do
		items[#items + 1] = plain[i]
	end

	local mod_list = mod_items()

	for i = 1, #mod_list do
		items[#items + 1] = mod_list[i]
	end

	local parts = split_list(items)
	local characters = queue_parts("pc_data_hashes", peer, round.id, parts)

	pc.count("host_data_rounds")
	pc.count("host_data_parts_sent", #parts)
	pc.count("host_data_chars_sent", characters)
	pc.log("host data %s started: their fingerprint %s, yours %s; your hashes in %d parts, %d characters", host_label(round, state), client_fingerprint, own, #parts, characters)
end

-- Host: the client's detail has all arrived (step 3). Sends this host's values for every unit that differs, the units
-- only one side has, and for an enemy type's actions whose trees differ only that mark, since a node numbered by its
-- name there may be another one here.
local function host_take_detail(peer, state, text)
	local round = state.round
	local own = compat.fingerprint()

	-- This host's data changed since the round began: the client's next hello starts a round for the new data.
	if own ~= round.host_fingerprint then
		fail_host_round(state, "your enemy data changed during the round", true)

		return
	end

	local values, order, mods, groups = parse_list(text)
	local lacking, theirs_only = {}, {}

	for i = 1, #order do
		local value = values[order[i]]

		if value == "-" then
			lacking[#lacking + 1] = order[i]
		elseif value == "+" then
			theirs_only[#theirs_only + 1] = order[i]
		end
	end

	local differ = {}

	for i = 1, #level1_keys do
		if groups[level1_keys[i]] then
			differ[#differ + 1] = level1_keys[i]
		end
	end

	local label = host_label(round, state)
	local out = {}
	local sent, lacked, extra, trees = 0, 0, 0, {}

	for i = 1, #differ do
		local key = differ[i]
		local ok, hashes, units_by_key, unit_order = pcall(unit_hashes, entries_by_key[key])

		if not ok then
			pc.print("host data %s could not hash the units of %s: %s", label, key, tostring(hashes))
		else
			local unit_keys = groups[key]
			local theirs = {}

			for j = 1, #unit_keys do
				theirs[unit_keys[j]] = values[key .. ":" .. unit_keys[j]]
			end

			local host_only, their_only, differing = {}, {}, {}

			for j = 1, #unit_order do
				local unit_key = unit_order[j]

				if theirs[unit_key] == nil then
					host_only[#host_only + 1] = unit_key
				elseif theirs[unit_key] ~= hashes[unit_key] then
					differing[#differing + 1] = unit_key
				end
			end

			for j = 1, #unit_keys do
				if hashes[unit_keys[j]] == nil then
					their_only[#their_only + 1] = unit_keys[j]
				end
			end

			if entries_by_key[key].part == "a" and (#host_only > 0 or #their_only > 0) then
				trees[#trees + 1] = key

				encode(out, key, 0)

				out[#out + 1] = "T"
			else
				for j = 1, #differing do
					local piece = {}
					local ok_unit, problem = pcall(encode_unit, piece, units_by_key[differing[j]])

					if ok_unit then
						encode(out, key .. ":" .. differing[j], 0)

						for k = 1, #piece do
							out[#out + 1] = piece[k]
						end

						sent = sent + 1
					else
						pc.print("host data %s could not send %s: %s", label, key .. ":" .. differing[j], tostring(problem))
					end
				end

				for j = 1, #host_only do
					encode(out, key .. ":" .. host_only[j], 0)

					out[#out + 1] = "L"
					lacked = lacked + 1
				end

				for j = 1, #their_only do
					encode(out, key .. ":" .. their_only[j], 0)

					out[#out + 1] = "H"
					extra = extra + 1
				end
			end
		end
	end

	local parts = split_text(table.concat(out))
	local characters = queue_parts("pc_data_values", peer, round.id, parts)

	round.phase = "values"
	round.last = pc.clock()
	state.units = state.units + sent

	local only_mine, only_theirs, one_side_on, difficulty = compare_mods(mods_by_id(), mods, "you", state.name or "?")

	state.difficulty = difficulty

	pc.count("host_data_units_sent", sent)
	pc.count("host_data_parts_sent", #parts)
	pc.count("host_data_chars_sent", characters)
	pc.log("host data %s: %d entries differ: %s; they lack %d: %s; only they have %d: %s; trees differ: %s", label, #differ, key_list(differ), #lacking, key_list(lacking), #theirs_only, key_list(theirs_only), key_list(trees))
	pc.log("host data %s mods only you run: %s; only they run: %s; switched on for one side only: %s", label, key_list(only_mine), key_list(only_theirs), key_list(one_side_on))
	pc.log("host data %s sent %d units (%d only you have, %d only they have) in %d parts, %d characters", label, sent, lacked, extra, #parts, characters)
end

-- Host: the client says what still differs after its copy (step 4), with its fingerprint after it.
local function host_take_left(peer, state, round_id, client_fingerprint, keys)
	local round = state.round

	if not round or round.id ~= round_id or round.phase ~= "values" then
		return
	end

	local left = {
		fingerprint = client_fingerprint,
		global = false,
		breeds = {},
	}
	local covered = {}

	for item in string.gmatch(keys, "[^;]+") do
		if item == "*" or string.sub(item, 1, 2) == "g:" then
			left.global = true
		else
			local name = string.match(item, "^b:([^:]+):[ea]$")

			if name then
				name = unescape(name)

				if not left.breeds[name] then
					left.breeds[name] = true

					if pc.REACTION_BREEDS[name] then
						covered[#covered + 1] = name
					end
				end
			end
		end
	end

	table.sort(covered)

	state.left = left
	state.left_covered = covered
	state.after[client_fingerprint] = true
	round.phase = "done"

	local own = compat.fingerprint()

	pc.count("host_data_rounds_done")
	pc.log("host data %s done in %.2f s: their fingerprint now %s, yours %s; left %s", host_label(round, state), pc.clock() - round.t, client_fingerprint, own, keys ~= "" and keys or "nothing")

	if left.global then
		host_warning(state, own, client_fingerprint)

		return
	end

	local line

	if #covered > 0 then
		line = string.format("%s's enemy data differed from yours (%s). Yours was copied to their game, except for %s: their hits on them are decided here.", state.name or "?", own_name(), table.concat(covered, ", "))
	else
		line = string.format("%s's enemy data differed from yours (%s). Yours was copied to their game.", state.name or "?", own_name())
	end

	if line ~= state.announced then
		state.announced = line

		pc.say("%s", line)
	end
end

-- Host: called with every hello from a client running this build (Host.lua), after the host has worked out its own
-- fingerprint. Starts a round when the client's differs, and warns as before 6.2 when no round answers it.
function compat.host_hello(peer, client_fingerprint, own, matched, name)
	local state = host_state(peer)
	local now = pc.clock()

	-- A client that left and came back starts again from its own data.
	if state.last_hello and now - state.last_hello > pc.PEER_EXPIRY then
		state.rounds = {}
		state.after = {}
		state.count = 0
		state.round = nil
		state.left = nil
		state.left_covered = nil
		state.announced = nil
		state.differs_since = nil
		state.warned = nil
	end

	state.last_hello = now
	state.fingerprint = client_fingerprint
	state.name = name

	if matched then
		if state.warned then
			pc.say("%s's enemy data matches yours again. Their hits are decided on their screen.", name)
		end

		state.differs_since = nil
		state.warned = nil

		return
	end

	-- Their hits are decided here from the first hello that differs. The warning waits, because a difficulty mod
	-- switched here takes a hello or two to be switched on their side as well, and from build 6.2 while a round may
	-- copy this host's data to them; a round says its own outcome.
	state.differs_since = state.differs_since or now

	maybe_start_round(peer, state, own, client_fingerprint)

	if state.round == nil and now - state.differs_since >= compat.WARN_AFTER then
		host_warning(state, own, client_fingerprint)
	end
end

-- Host: whether this client decides its hits on this enemy type although its fingerprint differs, because its last
-- round left only other enemy types different and its hello still carries the fingerprint it reported after it. With
-- no breed: whether it decides any.
function compat.host_partial(peer, breed_name)
	local state = host_states[peer]
	local left = state and state.left

	if not left or left.global or left.fingerprint ~= state.fingerprint then
		return false
	end

	return breed_name == nil or not left.breeds[breed_name]
end

local function start_toggle(toggle, state)
	-- Build 6.2: that mod saves and puts back its own values, so this client's own go back first; the next hello
	-- starts a new round.
	compat.put_back("before switching " .. toggle.label .. " on")

	local ok, message = pcall(state.start)

	compat.invalidate()

	if ok then
		started[toggle.key] = true

		pc.say("The host plays with %s, so it is switched on here too. Your hits follow its rules.", toggle.label)
	else
		pc.print("could not switch %s on: %s", toggle.label, tostring(message))
	end
end

local function stop_toggle(toggle, state, reason)
	compat.put_back("before switching " .. toggle.label .. " off")

	local ok, message = pcall(state.stop)

	compat.invalidate()

	started[toggle.key] = nil

	if ok then
		pc.say("%s is switched off here again: %s.", toggle.label, reason)
	else
		pc.print("could not switch %s off: %s", toggle.label, tostring(message))
	end
end

-- Client: switches this machine's difficulty mods to match what the host says it runs. Returns the labels of those the
-- host runs that this machine doesn't have.
local function match_host_toggles(host_toggles)
	local wanted = {}
	local missing = {}

	for key in string.gmatch(type(host_toggles) == "string" and host_toggles or "", "[^,]+") do
		wanted[key] = true
	end

	for i = 1, #TOGGLES do
		local toggle = TOGGLES[i]
		local state = toggle_state(toggle)
		local want = wanted[toggle.key] == true

		if state and type(state.start) == "function" and type(state.stop) == "function" then
			if want and not state.active then
				start_toggle(toggle, state)
			elseif not want and state.active and started[toggle.key] then
				stop_toggle(toggle, state, "the host has it off")
			end
		elseif want then
			missing[#missing + 1] = toggle
		end
	end

	return missing
end

-- Client: called with every reply to a hello. matched is the host's verdict on the fingerprint this client last sent,
-- partial whether the host takes this client's hits on the enemy types its last round copied (build 6.2).
function compat.on_host_reply(host_fingerprint, host_toggles, matched, partial)
	local missing = match_host_toggles(host_toggles)
	local own = compat.fingerprint()
	local state

	if type(host_fingerprint) ~= "string" then
		state = "differs"
	elseif own == host_fingerprint then
		state = matched == true and "matches" or "pending"
	elseif partial == true and client_left and client_left.fingerprint == own and not client_left.global then
		state = "partial"
	else
		state = "differs"
	end

	if type(host_fingerprint) == "string" then
		last_host_fingerprint = host_fingerprint
	end

	local now = pc.clock()

	if state ~= data_state then
		if state == "differs" then
			differs_since = differs_since or now
		elseif state == "matches" or state == "partial" then
			if warned then
				pc.say("Your enemy data matches the host's again. Your hits are decided on your screen.")
			end

			differs_since = nil
			warned = false
		end

		pc.print("enemy data %s (own %s, host %s)", state, own, tostring(host_fingerprint))

		-- A changed fingerprint goes to the host at once, so it confirms without waiting for the next hello.
		if state == "pending" then
			pc.client.hello_now()
		end

		data_state = state
	end

	-- The hits are decided on the host from the first reply that differs. The warning waits, because a difficulty
	-- mod the host has just switched takes a hello or two to be switched here as well, and from build 6.2 while a
	-- round may still copy the host's data here.
	local confirming = client_left ~= nil and client_left.fingerprint == own and not client_left.global

	if state == "differs" and not warned and differs_since and now - differs_since >= compat.WARN_AFTER and not round_running(client_round) and not confirming then
		present_warning(own, host_fingerprint)

		for i = 1, #missing do
			pc.say("The host plays with %s. Install and enable \"%s\" to match it.", missing[i].label, missing[i].workshop_name)
		end
	end
end

-- Client: whether this machine's enemy data is the host's, as both sides see it.
function compat.matches()
	return data_state == "matches"
end

-- Client (build 6.2): whether this client decides its hits on this enemy type: all of them while its data is the
-- host's, and after a round that left some enemy types different, all but those.
function compat.decides_breed(breed_name)
	if data_state == "matches" then
		return true
	end

	return data_state == "partial" and client_left ~= nil and not client_left.breeds[breed_name]
end

-- Client: whether it decides its hits on any enemy type.
function compat.decides_some()
	return data_state == "matches" or data_state == "partial"
end

function compat.state()
	if data_state == "partial" and client_left then
		local covered = client_left.covered or {}

		return string.format("the host's copied, but your hits on %s are decided on the host", #covered > 0 and table.concat(covered, ", ") or "a few enemy types")
	end

	return data_state or "waiting for the host"
end

-- Switches off whatever this client switched on to match a host.
function compat.restore(reason)
	for i = 1, #TOGGLES do
		local toggle = TOGGLES[i]

		if started[toggle.key] then
			local state = toggle_state(toggle)

			if state and state.active and type(state.stop) == "function" then
				stop_toggle(toggle, state, reason)
			else
				started[toggle.key] = nil
			end
		end
	end
end

-- The stats line's summaries (D73): per player, the rounds, the units copied, the enemy types left with the host and
-- the difficulty mods only one side runs.
function compat.client_summary()
	local record = client_record

	if not record then
		return "No rounds with this host"
	end

	return string.format("With %s: rounds %d, units copied %d, enemy types whose hits stay with the host: %s, one-sided difficulty mods: %s", record.host, record.rounds, record.units, #record.left > 0 and table.concat(record.left, ", ") or "none", #record.difficulty > 0 and table.concat(record.difficulty, ", ") or "none")
end

function compat.host_summary()
	local lines = {}

	for _, state in pairs(host_states) do
		if state.total > 0 then
			local covered = state.left_covered or {}
			local difficulty = state.difficulty or {}

			lines[#lines + 1] = string.format("%s: rounds %d, units sent %d, enemy types whose hits stay with you: %s, one-sided difficulty mods: %s", state.name or "?", state.total, state.units, #covered > 0 and table.concat(covered, ", ") or "none", #difficulty > 0 and table.concat(difficulty, ", ") or "none")
		end
	end

	table.sort(lines)

	return #lines > 0 and table.concat(lines, "; ") or "no rounds"
end

-- A round waits ROUND_TIMEOUT for its next part, then gives up.
local function check_rounds()
	local now = pc.clock()

	if round_running(client_round) and now - client_round.last > ROUND_TIMEOUT then
		fail_client_round(client_round, string.format("nothing from the host for %d s", ROUND_TIMEOUT))
	end

	for _, state in pairs(host_states) do
		if round_running(state.round) and now - state.round.last > ROUND_TIMEOUT then
			fail_host_round(state, string.format("nothing from the client for %d s", ROUND_TIMEOUT))
		end
	end
end

-- Every frame: sends a few of a round's parts and gives up rounds gone quiet; once a second, notices a difficulty mod
-- switched on or off here, which changes this machine's enemy data, and hands back what a former client switched on or
-- copied once it hosts itself.
function compat.update(dt)
	flush_queue()
	check_rounds()

	check_timer = check_timer - dt

	if check_timer > 0 then
		return
	end

	check_timer = CHECK_INTERVAL

	local toggles = compat.active_toggles()

	if toggles ~= last_toggles then
		last_toggles = toggles

		compat.invalidate()
	end

	if pc.is_server() then
		if next(started) ~= nil then
			compat.restore("you are hosting now")
		end

		compat.put_back("you are hosting now")
	end

	-- D73: a host with no client still logs what has changed here since loading.
	if since_load_pending and pc.in_game() then
		compat.fingerprint()
	end
end

-- A new mission or keep: this client's own data goes back, data may have been changed by a mod, and the host must
-- confirm the fingerprint again.
function compat.clear(reason)
	local ok, problem = pcall(compat.put_back, reason or "a new mission or keep")

	if not ok then
		pc.print("client data could not be put back: %s", tostring(problem))
	end

	compat.invalidate()

	data_state = nil
	differs_since = nil
	warned = false
	last_host_fingerprint = nil
	client_round = nil
	client_gathering = {
		hashes = {},
		values = {},
	}
	client_left = nil
	client_record = nil
	announced = nil
	host_states = {}
	host_gathering = {}
	send_queue = {}
	send_head = 1
	send_tail = 0
	since_load_pending = true
end

local function valid_part(round_id, part, parts, text)
	return type(round_id) == "number" and type(part) == "number" and type(parts) == "number" and part == math.floor(part) and parts == math.floor(parts) and part >= 1 and part <= parts and parts <= MAX_PARTS
		and type(text) == "string" and #text <= MAX_TEXT_LENGTH
end

-- pc_data_hashes: host to client, the host's level-1 hashes and mods (step 1).
mod:network_register("pc_data_hashes", function (sender, version, round_id, part, parts, list)
	if pc.broken or pc.is_server() or version ~= pc.VERSION or sender ~= pc.host_peer() then
		return
	end

	if not valid_part(round_id, part, parts, list) then
		pc.count("client_data_rejected")

		return
	end

	pc.guard("client enemy data", client_hashes_part, sender, round_id, part, parts, list)
end)

-- pc_data_detail: client to host, the client's level-2 hashes for the entries that differ, and its mods (step 2).
mod:network_register("pc_data_detail", function (sender, version, round_id, part, parts, list)
	if pc.broken or not pc.is_server() or version ~= pc.VERSION then
		return
	end

	if not valid_part(round_id, part, parts, list) then
		pc.count("host_data_rejected")

		return
	end

	local state = host_states[sender]
	local round = state and state.round

	if not round or round.id ~= round_id or round.phase ~= "hashes" then
		return
	end

	round.last = pc.clock()

	local texts = gather(host_gathering, sender, round_id, part, parts, list)

	if texts then
		pc.guard("host enemy data", host_take_detail, sender, state, table.concat(texts, ";"))
	end
end)

-- pc_data_values: host to client, the host's values for the units that differ (step 3).
mod:network_register("pc_data_values", function (sender, version, round_id, part, parts, text)
	if pc.broken or pc.is_server() or version ~= pc.VERSION then
		return
	end

	if not valid_part(round_id, part, parts, text) then
		pc.count("client_data_rejected")

		return
	end

	pc.guard("client enemy data", client_values_part, sender, round_id, part, parts, text)
end)

-- pc_data_left: client to host, what still differs after the copy, with the client's fingerprint after it (step 4).
mod:network_register("pc_data_left", function (sender, version, round_id, client_fingerprint, keys)
	if pc.broken or not pc.is_server() or version ~= pc.VERSION then
		return
	end

	if type(round_id) ~= "number" or type(client_fingerprint) ~= "string" or #client_fingerprint > 64 or type(keys) ~= "string" or #keys > MAX_TEXT_LENGTH then
		pc.count("host_data_rejected")

		return
	end

	local state = host_states[sender]

	if state then
		pc.guard("host enemy data", host_take_left, sender, state, round_id, client_fingerprint, keys)
	end
end)
