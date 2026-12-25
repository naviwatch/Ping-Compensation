local mod = get_mod("Ping Compensation")
local pc = mod.pc

-- Client side of the enemy reactions this player causes (decisions D13 and D26 to D28). They show on this screen at
-- once, and the host is told, so it applies exactly the same thing (HostReactions.lua):
--   * This player's hit staggers an enemy: worked out here with the game's own stagger maths, played here with its
--     movement, and sent as pc_stagger. The host skips its own stagger for that hit and applies this one.
--   * This player's hit kills an enemy by this machine's reckoning: it dies here at once and pc_kill tells the host,
--     which finishes it off if the hit left it alive there.
--   * This player blocks a swing: the enemy's recoil plays here at once. Client.lua sends the choice with the answer.
--   * This player's hit takes a troll under its line to go down (D63): its fall plays here at once and pc_down tells
--     the host, which forces the down if its own numbers fell short. Its kills follow its phases (troll_damage).
-- The host's own copy of the reaction comes back a ping later (the echo) and is dropped. Until it arrives, the host's
-- other animation changes for that enemy are held back as well: the host sent them before it applied this reaction,
-- and the reaction replaces them there too. The host acknowledges every stagger and recoil. If it refuses one, the
-- last change held back is played, so this screen catches up with the host.
-- Only for enemies in pc.REACTION_BREEDS, only while the host runs the same build (pc.host_fresh), and only for this
-- player's own hits and blocks. Every hit this client sends counts: melee, pushes, ranged, career skills (D31), and
-- so does every enemy in a blast this player sets off (Blasts.lua, D37). Damage over time stays with the host (T8).

local reactions = {}

pc.reactions = reactions

local stagger_types = pc.stagger_types

local ECHO_WAIT = 1.5 -- seconds to wait for the host's copy of a reaction before giving up on it
local BLAST_ECHO_WAIT = 3 -- the same for a blast's stagger, which reaches the host with many others
local MAX_MESSAGE_LENGTH = 450 -- characters; VMF packs a message's values into one string of at most 500 (mod_manager.lua:626)
local STAGGER_MARGIN = 2 -- seconds the position stays ours past the predicted end of a stagger, unless the host moves on
local RECOIL_HOLD = 2.5 -- the same for a recoil
-- Seconds a troll's fall shown here (show_down) is kept: past the echo's wait, and within its shortest down (3 s,
-- min_downed_duration, breed_chaos_troll.lua:1106).
local DOWN_HOLD = 2.5
local DEAD_MEMORY = 5 -- seconds the host's messages about an enemy killed on this screen are ignored
local SWEEP_INTERVAL = 1

local fakes = {} -- enemy unit -> what this client knows of that enemy's stagger state, in the shape of the host's blackboard
local predictions = {} -- enemy unit -> the reaction this screen is showing
local by_key = {} -- "stagger:<id>", "recoil:<swing id>" or "down:<id>" -> the same record, for the host's acknowledgement
local trolls = {} -- enemy unit -> { go_id, state, predicted, down } for a troll this player has hit (D63, troll_damage)
local climbs = {} -- enemy unit -> { go_id, t, climbing } while the host keeps it within bounds, as it does in a climb (climbing)
local climb_lookup = {} -- breed name -> { [animation] = true } for the animations its climbs begin with
local CLIMB_START = 0.25 -- seconds after its bounds that a climb's animation still arrives; the host sends both at once
-- T33: enemy unit -> { go_id, kind, landed, t } while the host's behaviour tree runs something before its stagger:
-- "vortex" or "umbral" (the game throws the stagger away), "fall" or "spawn" (the stagger waits), and "new" for a copy
-- that has just appeared, until an animation says it is spawning (note_state).
local states = {}
local order_lookup = {} -- breed name and node class -> whether its tree runs that node before its stagger
local SPAWN_START = 1 -- seconds after a copy appears that its spawn's animation arrives
local STATE_ANIMS = {
	vortex_loop = "vortex",
	umbral_leap = "umbral",
	falling_fwd = "fall",
	falling_bwd = "fall",
}
local STATE_NODES = {
	fall = "BTFallAction",
	spawn = "BTSpawningAction",
}
local STANCE_ANIMS = { to_combat = true, to_passive = true } -- a change of stance, which doesn't end a spawn
local dead = {} -- enemy unit -> { health = its health extension, t } for enemies killed on this screen
local stagger_lookup = {} -- breed name -> { [animation] = stagger type }
local recoil_lookup = {} -- breed name -> { [animation] = true } for its recoil animations
local measuring = {} -- enemy unit -> the stagger or recoil animation its copy here is playing, until its cue (Timings.lua)
local last_attacks = {} -- enemy unit -> the host's latest attack animation for it, which a recoil's cue reading names
local MEASURE_LIMIT = 10 -- seconds an animation is watched for its cue
local next_id = 0
local sweep_timer = 0
local inside_projectile = false -- true while the game's projectile code is sending a hit (see the hook at the bottom)

-- The hit being worked out. One table, refilled for every hit.
local hit = {}

local function animation_system()
	return Managers.state.entity:system("animation_system")
end

local function unit_position(unit)
	return POSITION_LOOKUP[unit] or Unit.world_position(unit, 0)
end

local function covered_breed(unit)
	local breed = Unit.get_data(unit, "breed")

	return breed and pc.REACTION_BREEDS[breed.name] and breed or nil
end

-- Whether this client decides what this player's hits do to this enemy. The host makes the same check from this
-- client's hello (host.peer_decides_attacks), so both sides agree on who decides. From build 6.2 (D72) that goes by the
-- enemy type: after a round copied the host's enemy data here, an enemy type it couldn't copy stays with the host.
function reactions.decides(unit)
	if not pc.attacks or pc.broken or not pc.host_fresh() or unit == nil then
		return false
	end

	local breed = covered_breed(unit)

	return breed ~= nil and pc.compat.decides_breed(breed.name)
end

function reactions.active()
	return next(predictions) ~= nil
end

local breed_actions = {} -- breed name -> { stagger = action, blocked = action } as the breed's behaviour tree uses them

local function find_node_action(node, class_name, depth)
	if type(node) ~= "table" or depth > 30 then
		return nil
	end

	if node[1] == class_name and type(node.action_data) == "table" then
		return node.action_data
	end

	for i = 2, #node do
		local found = find_node_action(node[i], class_name, depth + 1)

		if found then
			return found
		end
	end

	return nil
end

-- The stagger and recoil actions this breed's behaviour tree runs. A breed's actions aren't always filed under its
-- own name: slave rats (skaven_slave) keep theirs under BreedActions.skaven_slave_rat. The behaviour tree
-- (BreedBehaviors[breed.behavior]) points at the right tables, so it is asked first.
local function actions_of(breed)
	local cached = breed_actions[breed.name]

	if cached then
		return cached
	end

	local behaviors = rawget(_G, "BreedBehaviors")
	local tree = behaviors and breed.behavior and behaviors[breed.behavior]
	local own = BreedActions[breed.name]

	cached = {
		stagger = find_node_action(tree, "BTStaggerAction", 0) or own and own.stagger,
		blocked = find_node_action(tree, "BTBlockedAction", 0) or own and own.blocked,
	}
	breed_actions[breed.name] = cached

	return cached
end

local function stagger_action(breed)
	return actions_of(breed).stagger
end

local function add_stagger_anims(lookup, anims_by_type)
	if type(anims_by_type) ~= "table" then
		return
	end

	for stagger_type, by_direction in pairs(anims_by_type) do
		if type(stagger_type) == "number" and type(by_direction) == "table" then
			for _, list in pairs(by_direction) do
				if type(list) == "table" then
					for i = 1, #list do
						lookup[list[i]] = stagger_type
					end
				end
			end
		end
	end
end

local function stagger_type_of(breed, anim)
	local lookup = stagger_lookup[breed.name]

	if not lookup then
		local action = stagger_action(breed)

		lookup = {}

		if action then
			add_stagger_anims(lookup, action.stagger_anims)
			add_stagger_anims(lookup, action.standard_stagger_anims)
			add_stagger_anims(lookup, action.shield_block_anims)
			add_stagger_anims(lookup, action.shield_stagger_anims)
			add_stagger_anims(lookup, action.shield_break_anims)
			add_stagger_anims(lookup, action.grabbing_stagger_anims)
		end

		stagger_lookup[breed.name] = lookup
	end

	return lookup[anim]
end

local attack_lookup = {} -- breed name -> { [animation] = the attack action that plays it }

-- The fields an attack action names its animations in, besides a single attack's variants: the elites' sweeps also
-- pick from the knocked-down and step lists (bt_storm_vermin_attack_action.lua:109).
local ATTACK_ANIM_FIELDS = { "attack_anim", "knocked_down_attack_anim", "step_attack_anim" }

local function add_attack_anims(lookup, anims, action)
	if type(anims) == "string" then
		lookup[anims] = lookup[anims] or action
	elseif type(anims) == "table" then
		for i = 1, #anims do
			if type(anims[i]) == "string" then
				lookup[anims[i]] = lookup[anims[i]] or action
			end
		end
	end
end

-- An animation name, or a list or table of them by direction or distance, as the monsters' and lords' nodes keep them.
local function add_anim_names(lookup, value, action, depth)
	if type(value) == "string" then
		lookup[value] = lookup[value] or action
	elseif type(value) == "table" and depth < 3 then
		for _, item in pairs(value) do
			add_anim_names(lookup, item, action, depth + 1)
		end
	end
end

local function add_attack_list(list, add)
	if type(list) ~= "table" then
		return
	end

	for _, attack in pairs(list) do
		if type(attack) == "table" then
			add(attack.attack_anim)
			add(attack.multi_attack_anims)
			add(type(attack.wall_collision) == "table" and attack.wall_collision.animation or nil)
		end
	end
end

-- Build 6 part (c): the animations the monsters' and lords' attack nodes play while they run, besides
-- ATTACK_ANIM_FIELDS, so this client knows the attack an enemy is in (and its ignore_staggers) from any of them.
local NODE_ANIMS = {
	-- Each attack's own animation, or one of its multi_attack_anims by the target's side, from attacks or, when the
	-- target runs away, running_attacks (bt_melee_overlap_attack_action.lua:147 to :182); a charging attack's wall stun
	-- (:268).
	BTMeleeOverlapAttackAction = function (action, add)
		add_attack_list(action.attacks, add)
		add_attack_list(action.running_attacks, add)
	end,
	-- One of attack_anims by the target's side, else attack_anim (bt_melee_slam_action.lua:45 and :60).
	BTMeleeSlamAction = function (action, add)
		add(action.attack_anims)
	end,
	-- The charge's start, run, lunge, impact or blocked impact, and cancel (bt_charge_attack_action.lua:54, :296, :334 to
	-- :341, :412 and :1037). Its align after the charge is left out: that animation is a plain turn (the bestigor's
	-- turn_bwd), which other nodes play too.
	BTChargeAttackAction = function (action, add)
		add(action.start_animation)
		add(action.charging_animations)
		add(type(action.lunge) == "table" and action.lunge.animations or nil)
		add(action.impact_animation)
		add(action.charge_blocked_animation)
		add(action.cancel_animation)
	end,
	-- Each step of a lord's attack sequence (bt_champion_attack_action.lua:356), and its lunge's wall stun (:500).
	BTChampionAttackAction = function (action, add)
		if type(action.attack_sequence) == "table" then
			for _, step in pairs(action.attack_sequence) do
				if type(step) == "table" then
					add(step.attack_anim)
				end
			end
		end

		add(action.wall_collision_anim)
	end,
	-- The axe's throw, its catch and the close attack the lord makes instead (bt_throw_weapon_action.lua:20, :134 and
	-- :341).
	BTThrowWeaponAction = function (action, add)
		add(action.throw_animation)
		add(action.catch_animation)
		add(action.close_attack_animation)
	end,
}

local function add_node_anims(node, lookup, action)
	local add_all = NODE_ANIMS[node[1]]

	if add_all then
		add_all(action, function (value)
			add_anim_names(lookup, value, action, 0)
		end)
	end
end

local function collect_attack_anims(node, lookup, depth)
	if type(node) ~= "table" or depth > 30 then
		return
	end

	local action = node.action_data

	if type(action) == "table" and node[1] ~= "BTStaggerAction" and node[1] ~= "BTBlockedAction" then
		if node[1] == "BTComboAttackAction" then
			-- A combo plays its steps' animations, not the action's attack_anim, which other attacks share.
			if type(action.combo_attacks) == "table" then
				for _, step in pairs(action.combo_attacks) do
					if type(step) == "table" then
						add_attack_anims(lookup, step.anim, action)
						add_attack_anims(lookup, step.move_anim, action)
					end
				end
			end
		else
			-- An elite's sweep can play any of these, so this client knows the attack (and its ignore_staggers) from
			-- whichever the host played, even when the swing wasn't sent to this player (D49).
			for i = 1, #ATTACK_ANIM_FIELDS do
				add_attack_anims(lookup, action[ATTACK_ANIM_FIELDS[i]], action)
			end

			add_node_anims(node, lookup, action)
		end
	end

	for i = 2, #node do
		collect_attack_anims(node[i], lookup, depth + 1)
	end
end

-- Every animation a single attack can play. BTAttackAction picks one of its variants (default_attack, high_attack,
-- mid_attack, ...) and plays a random one of that variant's anims (bt_attack_action.lua:41); attack_anim is only set on
-- some attacks.
local function single_attack_anims(action, lookup)
	add_attack_anims(lookup, action.attack_anim, action)

	for _, variant in pairs(action) do
		local anims = type(variant) == "table" and rawget(variant, "anims")

		if type(anims) == "table" then
			add_attack_anims(lookup, anims, action)
		end
	end
end

-- Nodes whose animations a recoil never follows: a door, and the recoil and the stagger themselves.
local NOT_ATTACKS = {
	BTStaggerAction = true,
	BTBlockedAction = true,
	BTSmashDoorAction = true,
}

-- The attacks a block can make an enemy recoil from, each with the animations it plays: its single attacks
-- (BTAttackAction) and, since every enemy is timed (D47), the other attack nodes of its tree, such as the elites'
-- sweeps and shoves (BTStormVerminAttackAction, BTStormVerminPushAction), and from build 6 the monsters' and lords'
-- (NODE_ANIMS; of these, the bulwark's running attacks and the bestigor's charge recoil after a block). A blocked frenzy
-- step recoils only when its combo goes on to "stagger" (bt_combo_attack_action.lua:313), which no covered enemy's
-- does, so combos aren't listed.
local function collect_attacks(node, list, depth)
	if type(node) ~= "table" or depth > 30 then
		return
	end

	local action = node.action_data
	local class = node[1]

	if type(action) == "table" and type(class) == "string" and not NOT_ATTACKS[class] and action.combo_attacks == nil then
		local anims = {}

		if class == "BTAttackAction" then
			single_attack_anims(action, anims)
		else
			for i = 1, #ATTACK_ANIM_FIELDS do
				add_attack_anims(anims, action[ATTACK_ANIM_FIELDS[i]], action)
			end

			add_node_anims(node, anims, action)
		end

		if next(anims) ~= nil then
			list[#list + 1] = {
				action = action,
				anims = anims,
			}
		end
	end

	for i = 2, #node do
		collect_attacks(node[i], list, depth + 1)
	end
end

local function breed_tree(breed)
	local behaviors = rawget(_G, "BreedBehaviors")

	return behaviors and breed.behavior and behaviors[breed.behavior]
end

-- The animations whose timings this breed needs (/pingcomp missing, Probe.lua): its stagger animations by stagger type,
-- its recoil animations, and the attacks a block makes it recoil from (collect_attacks), each with its name and
-- animations.
function reactions.timing_animations(breed)
	local staggers = {}

	stagger_type_of(breed, "")

	for anim, stagger_type in pairs(stagger_lookup[breed.name] or {}) do
		staggers[anim] = stagger_type
	end

	local blocked = actions_of(breed).blocked
	local recoils = {}

	if blocked and type(blocked.blocked_anims) == "table" then
		for i = 1, #blocked.blocked_anims do
			recoils[#recoils + 1] = blocked.blocked_anims[i]
		end
	end

	local found = {}
	local attacks = {}
	local seen = {}

	collect_attacks(breed_tree(breed), found, 0)

	for i = 1, #found do
		local list = {}

		for anim in pairs(found[i].anims) do
			if not seen[anim] then
				seen[anim] = true
				list[#list + 1] = anim
			end
		end

		table.sort(list)

		if #list > 0 then
			attacks[#attacks + 1] = {
				name = tostring(found[i].action.name),
				anims = list,
			}
		end
	end

	return staggers, recoils, attacks
end

-- Which attack an animation of this breed belongs to, from its behaviour tree. The host's blackboard holds the attack
-- an enemy is in (blackboard.action), and some attacks ignore some staggers: a frenzying plague monk or savage shrugs
-- off light ones. This client only sees the host's animations, so it goes by those.
local function attack_actions_of(breed)
	local lookup = attack_lookup[breed.name]

	if not lookup then
		local behaviors = rawget(_G, "BreedBehaviors")
		local tree = behaviors and breed.behavior and behaviors[breed.behavior]

		lookup = {}

		collect_attack_anims(tree, lookup, 0)

		attack_lookup[breed.name] = lookup
	end

	return lookup
end

local attack_anim_lookup = {} -- breed name -> { [animation] = true } for every attack animation of the breed

-- Whether this animation of this breed is one of its attacks, of any kind: the attack a recoil after it interrupted,
-- which recoil timings are kept by (Timings.lua, D43). Used on both sides, for every enemy (D47).
function reactions.is_attack_anim(breed, anim)
	local lookup = attack_anim_lookup[breed.name]

	if not lookup then
		local found = {}

		lookup = {}

		collect_attacks(breed_tree(breed), found, 0)

		for i = 1, #found do
			for name in pairs(found[i].anims) do
				lookup[name] = true
			end
		end

		-- The frenzy combos' steps too, which attack_actions_of knows.
		for name in pairs(attack_actions_of(breed)) do
			lookup[name] = true
		end

		attack_anim_lookup[breed.name] = lookup
	end

	return lookup[anim] == true
end

-- The attack the stand-in's enemy is in now, or nil. A frenzy combo (BTComboAttackAction) clears the aborted flag of
-- its combo data when it starts, and a stagger that stops it sets it; the plague monk's and the savage's stagger code
-- reads that flag to play a shorter stagger (custom_enter_function in their breed files).
local function note_attack(fake, action)
	local was_combo = fake.attack_action ~= nil and fake.attack_action.combo_attacks ~= nil

	if action and action.combo_attacks and not was_combo then
		fake.combo_attack_data = fake.combo_attack_data or {}
		fake.combo_attack_data.aborted = false
	end

	fake.attack_action = action
end

-- A stagger, the host's or this client's, ends the attack the enemy was in.
local function attack_staggered(fake)
	if fake.attack_action and fake.attack_action.combo_attacks then
		fake.combo_attack_data = fake.combo_attack_data or {}
		fake.combo_attack_data.aborted = true
	end

	fake.attack_action = nil
	fake.shooting = nil
end

-- A special's hold on a player (D52): the node the host runs while the player's status says so. The packmaster's pull,
-- drag and hoist and the gutter runner's pin ignore some staggers (their ignore_staggers), which the host reads from
-- blackboard.action and this client can't tell from an animation.
local PACK_MASTER_NODES = {
	pack_master_pulling = "BTPackMasterInitialPullAction",
	pack_master_dragging = "BTPackMasterDragAction",
	pack_master_hoisting = "BTPackMasterHoistAction",
	pack_master_hanging = "BTPackMasterHoistAction",
}

-- The player this special holds on this screen, if any, and how: "pack_master", "pounce" or "corruptor".
local function held_player(unit)
	for _, player in pairs(Managers.player:players()) do
		local player_unit = player.player_unit
		local status = player_unit and Unit.alive(player_unit) and ScriptUnit.has_extension(player_unit, "status_system")

		if status then
			if status.pack_master_grabber == unit then
				return status, "pack_master"
			elseif status.pounced_down and status.pouncer_unit == unit then
				return status, "pounce"
			elseif status.grabbed_by_corruptor and status.corruptor_unit == unit then
				return status, "corruptor"
			end
		end
	end

	return nil
end

-- What a special is doing that its attack's ignore_staggers depends on, from what this client sees, written onto the
-- stand-in before the stagger maths runs: the player it holds (their status), whether it is shooting (from its first
-- turn or aim, track_host_animation, and the ratling gunner's rpc_ai_weapon_shoot_start, reactions.shooting), and the
-- globadier's suicide run (track_host_animation). A stagger that breaks the leech's grab picks its grabbing staggers
-- (BTCorruptorGrabAction.leave sets corruptor_grab_stagger, bt_corruptor_grab_action.lua:63, and its
-- custom_enter_function reads it).
local function special_attack(unit, breed, fake)
	local status, how = held_player(unit)
	local tree = breed_tree(breed)
	local action = nil

	fake.corruptor_grab_stagger = how == "corruptor" or nil

	if how == "pack_master" then
		local node = PACK_MASTER_NODES[status.pack_master_status]

		action = node and find_node_action(tree, node, 0)
	elseif how == "pounce" then
		action = find_node_action(tree, "BTTargetPouncedAction", 0)
	elseif fake.shooting then
		action = fake.shooting
	elseif fake.suicide_run then
		action = fake.suicide_run
	end

	if action then
		fake.attack_action = action
		fake.special_attack = action
	elseif fake.special_attack and fake.attack_action == fake.special_attack then
		-- The hold or the shooting is over.
		fake.attack_action = nil
		fake.special_attack = nil
	end
end

-- The game reuses a dead enemy's unit for a new enemy of the same breed (BreedFreezer), with a new network id, so
-- everything kept per unit here is checked against the id it was made for.
local function is_recoil_anim(breed, anim)
	local lookup = recoil_lookup[breed.name]

	if not lookup then
		local action = actions_of(breed).blocked
		local anims = action and action.blocked_anims

		lookup = {}

		if type(anims) == "table" then
			for i = 1, #anims do
				lookup[anims[i]] = true
			end
		end

		recoil_lookup[breed.name] = lookup
	end

	return lookup[anim] == true
end

-- Times a stagger or recoil animation on this client's copy of an enemy, from its start to its cues (see
-- reactions.animation_callback), for the shared timings the host uses to end a client's stagger or recoil on time.
-- kind is "length" for a stagger, "recoil" for a recoil, which is timed to both of its cues (Timings.lua). scale is the
-- speed it plays at: a stagger's length is kept at normal speed, and a reading not taken at normal speed isn't learned.
-- after: for a recoil, the animation of the attack that was blocked, which its timings are kept by (D43).
local function measure_start(unit, kind, anim, scale, breed, after)
	-- Some enemies' animations play at normal speed whatever the variable says (pc.STAGGER_SCALE_BREEDS).
	scale = pc.stagger_speed(breed.name, scale or 1)

	measuring[unit] = {
		kind = kind,
		anim = anim,
		scale = scale and scale > 0 and scale or 1,
		t = pc.now(),
		breed_name = breed.name,
		go_id = Managers.state.unit_storage:go_id(unit),
		after = after,
		done = {},
	}
end

local function measure_host_animation(unit, anim, variable_id, variable_value)
	local breed = Unit.get_data(unit, "breed")

	if type(breed) ~= "table" or not breed.name or breed.is_player or breed.is_hero then
		return
	end

	if stagger_type_of(breed, anim) then
		local scale = 1

		if variable_id and NetworkLookup.anims[variable_id] == "stagger_scale" and type(variable_value) == "number" then
			scale = variable_value
		end

		measure_start(unit, "length", anim, scale, breed)
	elseif is_recoil_anim(breed, anim) then
		measure_start(unit, "recoil", anim, 1, breed, last_attacks[unit])
	elseif reactions.is_attack_anim(breed, anim) then
		-- The attack a recoil after it interrupted: the last attack the enemy started. Every enemy is timed (D47).
		last_attacks[unit] = anim
	end
end

local function fake_for(unit, breed)
	local fake = fakes[unit]
	local go_id = Managers.state.unit_storage:go_id(unit)

	if not fake or fake.breed ~= breed or fake.go_id ~= go_id then
		fake = {
			breed = breed,
			go_id = go_id,
		}
		fakes[unit] = fake
	end

	return fake
end

-- The stand-in kept for this enemy, if any, and only while it is still the enemy it was made for (fake_for).
local function fake_of(unit)
	local fake = fakes[unit]

	return fake and fake.go_id == Managers.state.unit_storage:go_id(unit) and fake or nil
end

-- D63: the plain troll's own rule, from its husk's health extension (ChaosTrollHuskHealthExtension, whose action is its
-- downed action, chaos_troll_husk_health_extension.lua:48): its health goes in phases, and it goes down below a share of
-- it. The troll chief's fixed chunks are a lord's (D64), so its downs stay the host's. Returns the downed action.
local function troll_rule(health)
	local action = health and health.sync_damage_taken ~= nil and health.action

	return type(action) == "table" and type(action.become_downed_hp_percent) == "number" and not action.fixed_hp_chunks and action or nil
end

-- Whether this troll is down on this screen: the host's numbers say so, or this screen is showing its fall (show_down).
local function troll_down(unit)
	local health = ScriptUnit.has_extension(unit, "health_system")

	if not troll_rule(health) then
		return false
	end

	if health.state == "down" then
		return true
	end

	local record = trolls[unit]

	return record ~= nil and record.down ~= nil and record.go_id == Managers.state.unit_storage:go_id(unit)
end

local function add_climb_anims(set, thresholds)
	if type(thresholds) ~= "table" then
		return
	end

	for i = 1, #thresholds do
		for _, field in ipairs({ "animation_edge", "animation_fence" }) do
			local anims = thresholds[i][field]

			for _, anim in ipairs(type(anims) == "table" and anims or { anims }) do
				set[anim] = true
			end
		end
	end
end

-- The animations an enemy's climbs and jumps down begin with (BTClimbAction.run, bt_climb_action.lua:231 to :272).
local function climb_anims_of(breed)
	local set = climb_lookup[breed.name]

	if not set then
		local settings = rawget(_G, "SmartObjectSettings")
		local template = settings and breed.smart_object_template and settings.templates[breed.smart_object_template]

		set = {}
		climb_lookup[breed.name] = set

		if template then
			add_climb_anims(set, template.jump_up_anim_thresholds)
			add_climb_anims(set, template.jump_down_anim_thresholds)
		end
	end

	return set
end

-- The host has put bounds round an enemy, or taken them away (LocomotionSystem.rpc_constrain_ai). A climb sends them
-- as it begins and ends (bt_climb_action.lua:222 and :114), but so do a spawning enemy's landing and a rat ogre's jump
-- slam, so only bounds followed at once by one of its climb animations are a climb's.
function reactions.constrained(go_id, constrain)
	local unit = Managers.state.unit_storage:unit(go_id)

	if unit then
		climbs[unit] = constrain and { go_id = go_id, t = pc.now() } or nil
	end
end

local function note_climb(unit, go_id, anim)
	local climb = climbs[unit]

	if climb and not climb.climbing and climb.go_id == go_id and pc.now() - climb.t <= CLIMB_START then
		local breed = Unit.get_data(unit, "breed")

		climb.climbing = breed ~= nil and climb_anims_of(breed)[anim] == true
	end
end

-- Is this enemy climbing on this screen? The game staggers none that is: the climb sets stagger_prohibited (:176), and
-- the behaviour tree then drops the stagger (BTConditions.stagger, bt_conditions.lua:54).
local function climbing(unit)
	local climb = climbs[unit]

	return climb ~= nil and climb.climbing == true and climb.go_id == Managers.state.unit_storage:go_id(unit)
end

-- T33: keeps track of the states above from the host's animations. A vortex lasts until its landing is over (the
-- landing's animation, then its end cue or the next animation; an umbral leap's "idle"), a fall until the first
-- animation after its landing or a teleport, a spawn until the host's next animation for it, a change of stance aside,
-- or its teleport (reactions.teleported).
local function note_state(unit, go_id, anim)
	local state = states[unit]

	if state and state.go_id and state.go_id ~= go_id then
		state = nil
		states[unit] = nil
	end

	local kind = STATE_ANIMS[anim]
	local breed = state and Unit.get_data(unit, "breed")

	if kind then
		states[unit] = { go_id = go_id, kind = kind }
	elseif not state then
		return
	elseif state.kind ~= "new" and breed and stagger_type_of(breed, anim) then
		-- The host has staggered it, so whatever it was in is over.
		states[unit] = nil
	elseif state.kind == "new" then
		if pc.now() - state.t <= SPAWN_START then
			state.kind = "spawn"
			state.go_id = go_id
		else
			states[unit] = nil
		end
	elseif state.kind == "spawn" and STANCE_ANIMS[anim] then
		return -- the host can send one while the enemy is still climbing out
	elseif state.kind == "spawn" or state.kind == "umbral" or state.landed then
		states[unit] = nil
	elseif state.kind == "vortex" and (anim == "vortex_landing" or anim == "sot_landing") or state.kind == "fall" and anim == "jump_down_land" then
		state.landed = true
	end
end

-- Whether this breed's behaviour tree comes to class_name's node before its stagger node, so a stagger waits while
-- that node runs. A gutter runner's stagger comes before its spawning, for one.
local function before_stagger(breed, class_name)
	local key = breed.name .. " " .. class_name
	local cached = order_lookup[key]

	if cached == nil then
		local function walk(node, depth)
			if type(node) ~= "table" or depth > 30 then
				return nil
			end

			if node[1] == "BTStaggerAction" then
				return false
			elseif node[1] == class_name then
				return true
			end

			for i = 2, #node do
				local found = walk(node[i], depth + 1)

				if found ~= nil then
					return found
				end
			end

			return nil
		end

		cached = walk(breed_tree(breed), 0) == true
		order_lookup[key] = cached
	end

	return cached
end

-- What the host does with a stagger of this enemy now: "vortex" when it throws it away, "fall" or "spawn" when it
-- plays it only once that is over, or nil.
local function stagger_waits(unit, breed)
	local state = states[unit]

	if not state or state.kind == "new" or state.go_id ~= Managers.state.unit_storage:go_id(unit) then
		return nil
	end

	if state.kind == "vortex" or state.kind == "umbral" then
		return "vortex"
	end

	return before_stagger(breed, STATE_NODES[state.kind]) and state.kind or nil
end

-- This client has a new copy of an enemy, or one used again (AiHuskBaseExtension.init and unfreeze).
function reactions.appeared(unit)
	states[unit] = { kind = "new", t = pc.now() }
end

-- The host teleported an enemy, as it does when a spawn ends (bt_spawning_action.lua:162 and :205) and when a gutter
-- runner pins somebody (bt_target_pounced_action.lua:66). A leap the host held after a bump (T30) plays a fall first, and
-- the pin sends no landing after it, so the teleport ends that fall. BTFallAction itself never teleports.
function reactions.teleported(go_id)
	local unit = Managers.state.unit_storage:unit(go_id)
	local state = unit and states[unit]

	if state and (state.kind == "new" or state.kind == "spawn" or state.kind == "fall") then
		states[unit] = nil
	end
end

local function copy_table(source)
	local copy = {}

	for key, value in pairs(source) do
		copy[key] = value
	end

	return copy
end

-- A copy of the stand-in, with the tables a stagger writes into (its shield and its combo's record), for a stagger
-- this screen sends but doesn't show (stagger).
local function copy_fake(fake)
	local copy = copy_table(fake)

	copy.shield = copy.shield and copy_table(copy.shield)
	copy.combo_attack_data = copy.combo_attack_data and copy_table(copy.combo_attack_data)

	return copy
end

-- T15: the buff on this screen's copy of the enemy that makes it stagger immune, if any (pc.STAGGER_IMMUNE_BUFFS). The
-- host adds a grudge mark's buffs as server-controlled buffs (TerrorEventUtils.apply_breed_enhancements,
-- terror_event_utils.lua:101), which reach every client (BuffSystem.add_buff, buff_system.lua:305).
local function immunity_buff(unit)
	local buffs = ScriptUnit.has_extension(unit, "buff_system")

	if not buffs or not buffs.has_buff_type then
		return nil
	end

	for i = 1, #pc.STAGGER_IMMUNE_BUFFS do
		local name = pc.STAGGER_IMMUNE_BUFFS[i]

		if buffs:has_buff_type(name) then
			return name
		end
	end

	return nil
end

-- Whether this unit is an enemy killed on this screen, whose host messages are ignored. Only while the unit is still
-- that dead enemy: the same network id, and not alive again.
local function dead_here(unit)
	local record = dead[unit]

	if not record then
		return false
	end

	if HEALTH_ALIVE[unit] or Managers.state.unit_storage:go_id(unit) ~= record.go_id then
		dead[unit] = nil

		return false
	end

	return true
end

local PARKED_BELOW = -500 -- the game parks dead and removed enemies 600 m under the map (breed_freezer.lua:3)

-- How far the enemy is from where the host has it, for the debug log when this screen hands it back. "parked" once the
-- game has put it away under the map, where the distance would say nothing (T34).
local function offset_from_host(unit)
	-- A frozen enemy no longer counts as alive, so ask the game's own list of them first.
	if FROZEN[unit] or Unit.alive(unit) and Unit.local_position(unit, 0).z < PARKED_BELOW then
		return "parked"
	end

	local network = pc.network()
	local game = network and network:game()
	local go_id = Managers.state.unit_storage:go_id(unit)

	if not game or not go_id or not Unit.alive(unit) then
		return nil
	end

	local host_position = GameSession.game_object_field(game, go_id, "position")

	if host_position and host_position.z < PARKED_BELOW then
		return "parked"
	end

	return host_position and Vector3.distance(Unit.local_position(unit, 0), host_position) or nil
end

-- The shield on this client's copy of a shielded enemy (AIShieldUserHuskExtension) has neither the host's
-- shield_broken flag nor set_is_blocking, both of which the game's stagger code for shielded breeds uses. While that
-- code runs here, ScriptUnit hands it this stand-in instead, kept per enemy as the host keeps its shield.
local function shield_for(unit, fake)
	local shield = fake.shield

	if shield == nil then
		shield = ScriptUnit.has_extension(unit, "ai_shield_system") and {
			shield_broken = false,
			blocked_previous_attack = false,
			is_blocking = true,
			set_is_blocking = function (self, is_blocking)
				self.is_blocking = is_blocking
			end,
		} or false
		fake.shield = shield
	end

	return shield or nil
end

-- Whether the host has the enemy's shield up, as its game object says (AIShieldUserHuskExtension.get_is_blocking).
local function shield_up(unit)
	local extension = ScriptUnit.has_extension(unit, "ai_shield_system")

	return extension ~= nil and extension.get_is_blocking ~= nil and extension:get_is_blocking() == true
end

local function end_stand_ins(unit, previous_blackboard, real_extension, real_has_extension, ok, ...)
	BLACKBOARDS[unit] = previous_blackboard
	ScriptUnit.extension = real_extension
	ScriptUnit.has_extension = real_has_extension

	if not ok then
		error((...), 0)
	end

	return ...
end

-- Runs one of the game's functions as if this client were the host for this enemy: its blackboard is the stand-in,
-- and so is its shield. Both are put back however the call ends.
local function with_stand_ins(unit, fake, fn, ...)
	local shield = shield_for(unit, fake)
	local previous_blackboard = BLACKBOARDS[unit]
	local real_extension, real_has_extension = ScriptUnit.extension, ScriptUnit.has_extension

	BLACKBOARDS[unit] = fake

	if shield then
		ScriptUnit.extension = function (target, system_name)
			if target == unit and system_name == "ai_shield_system" then
				return shield
			end

			return real_extension(target, system_name)
		end
		ScriptUnit.has_extension = function (target, system_name)
			if target == unit and system_name == "ai_shield_system" then
				return shield
			end

			return real_has_extension(target, system_name)
		end
	end

	return end_stand_ins(unit, previous_blackboard, real_extension, real_has_extension, pcall(fn, ...))
end

-- What BTStaggerAction.run does to these timers as time passes (bt_stagger_action.lua:255).
local function expire_timers(fake, t)
	if fake.stagger_immune_time and t > fake.stagger_immune_time then
		fake.stagger_immune_time = nil
	end

	if fake.heavy_stagger_immune_time and t > fake.heavy_stagger_immune_time then
		fake.heavy_stagger_immune_time = nil
	end
end

-- What BTStaggerAction.clean_blackboard does when a stagger ends.
local function stagger_over(fake)
	fake.action = nil
	fake.heavy_stagger_immune_time = nil
	fake.stagger = nil
	fake.stagger_anim_done = nil
	fake.stagger_immune_time = nil
	fake.stagger_time = nil
	fake.stagger_type = nil
	fake.staggering_id = nil
	fake.stagger_idle_due = nil
	fake.waiting = nil
	fake.waiting_type = nil
end

-- T33: a stagger this screen sent for a falling or spawning enemy, which the host plays only once that is over. The
-- host's blackboard counts it from the moment it arrives (AiUtils.stagger, ai_utils.lua:1136), and the damage's bonus
-- and the next stagger's strength read that count, so the stand-in counts it too. Its type is kept apart from
-- stagger_type, which says that the enemy is staggered now. fake.waiting: stagger id -> what it added.
local function count_waiting(fake, id, stagger_type, stagger_value)
	fake.waiting = fake.waiting or {}
	fake.waiting[id] = stagger_value
	fake.waiting_type = stagger_type
	fake.stagger = (fake.stagger or 0) + stagger_value
end

-- The host's refusals of a waiting stagger after which its blackboard still counts it: only the client's animation is
-- lost. The host stops watching for one after FORCE_WAIT (HostReactions.lua), but the spawn and the fall keep it.
local STILL_COUNTED = {
	["another stagger overtook it"] = true,
	["never entered: falling"] = true,
	["never entered: spawn"] = true,
	["replaced by a newer stagger"] = true,
	["the host's enemy played its own animation"] = true,
}

-- The host refused a stagger this screen never showed: if it was waiting, it no longer counts.
local function waiting_refused(id, reason)
	if STILL_COUNTED[reason] then
		return
	end

	for _, fake in pairs(fakes) do
		local value = fake.waiting and fake.waiting[id]

		if value then
			fake.waiting[id] = nil

			if next(fake.waiting) == nil then
				fake.waiting = nil
				fake.waiting_type = nil
			end

			local left = (fake.stagger or 0) - value

			fake.stagger = left > 0 and left or nil

			return
		end
	end
end

-- The host raises and lowers the shield itself (a recoil's enter and every recoil's and stagger's leave,
-- bt_blocked_action.lua:33 and :68, bt_stagger_action.lua:205) and syncs it, so before the game's stagger code runs
-- here the stand-in shield starts from the host's (D57 review).
local function sync_shield(unit, fake)
	local shield = shield_for(unit, fake)

	if shield and not shield.shield_broken then
		shield.is_blocking = shield_up(unit)
	end
end

-- What BTBlockedAction.leave does when a stagger ends a recoil (bt_blocked_action.lua:59 to :72): it runs before the
-- stagger's enter (bt_node.lua:97), which then finds the recoil's flag gone, the stagger count at least 3 and the
-- shield up. The enemy is recoiling here while this screen shows its own recoil, or one the host played that nothing
-- has ended yet (D57 review).
local function leave_recoil(fake, unit, t)
	local prediction = predictions[unit]
	local recoiling = prediction ~= nil and prediction.kind == "recoil" or fake.recoil_until ~= nil and t < fake.recoil_until

	fake.recoil_until = nil
	fake.blocked = nil

	if not recoiling then
		return
	end

	if fake.stagger and fake.stagger < 3 then
		fake.stagger = 3
	end

	local shield = fake.shield

	if shield and not shield.shield_broken then
		shield.is_blocking = true
	end
end

-- A special's shooting attack, whose ignore_staggers the host reads from blackboard.action from the attack's first
-- frame, and the animations the host sends as it begins. The warpfire thrower first turns towards its target (one of
-- its attack_anims, BTWarpfireThrowerShootAction._start_align_towards_target, bt_warpfire_thrower_shoot_action.lua:250,
-- from enter) and the ratling gunner aims (attack_shoot_align, BTRatlingGunnerShootAction._start_align_towards_target,
-- bt_ratling_gunner_shoot_action.lua:408, from enter); both play attack_shoot_start when they open fire (:245 and
-- :437), and turn or aim again when they realign. No other node of theirs plays these animations, and their hit
-- reactions play on each machine, not from the host.
local shoot_lookup = {} -- breed name -> { action = its shooting action, starts = { [animation] = true } }, or false

-- Build 6.2 (D72): the lookups built from the enemies' action data go when Compat.lua copies the host's data here or
-- puts this client's own back. breed_actions holds the action tables themselves, which a copy writes into, so it stays.
pc.data_caches[#pc.data_caches + 1] = function ()
	stagger_lookup = {}
	recoil_lookup = {}
	attack_lookup = {}
	attack_anim_lookup = {}
	shoot_lookup = {}
end

local function shooting_of(breed)
	local entry = shoot_lookup[breed.name]

	if entry == nil then
		local tree = breed_tree(breed)
		local warpfire = find_node_action(tree, "BTWarpfireThrowerShootAction", 0)
		local ratling = not warpfire and find_node_action(tree, "BTRatlingGunnerShootAction", 0)

		entry = false

		if warpfire then
			entry = {
				action = warpfire,
				starts = {
					attack_shoot_start = true,
				},
			}

			if type(warpfire.attack_anims) == "table" then
				for _, name in pairs(warpfire.attack_anims) do
					entry.starts[name] = true
				end
			end
		elseif ratling then
			entry = {
				action = ratling,
				starts = {
					attack_shoot_align = true,
					attack_shoot_start = true,
				},
			}
		end

		shoot_lookup[breed.name] = entry
	end

	return entry or nil
end

-- An enemy animation the host played and this screen shows. Keeps the stand-in blackboard close to the host's.
local function track_host_animation(unit, anim)
	local fake = fake_of(unit)

	if anim == "stagger_finished" then
		if fake then
			stagger_over(fake)
		end

		return
	end

	local breed = fake and fake.breed or covered_breed(unit)
	local stagger_type = breed and stagger_type_of(breed, anim)
	local shooting = breed and shooting_of(breed)
	local state_kind = STATE_ANIMS[anim]

	-- A vortex throws a waiting stagger away on the host too (bt_in_vortex_action.lua:24).
	if fake and fake.waiting and (state_kind == "vortex" or state_kind == "umbral") then
		stagger_over(fake)
	end

	if fake and not stagger_type then
		if fake.stagger_type and fake.stagger_idle_due then
			-- The stagger's own idle, which BTStaggerAction.enter plays straight after its animation
			-- (bt_stagger_action.lua:81).
			fake.stagger_idle_due = nil
		elseif fake.stagger_type then
			-- Whatever BTStaggerAction.leave plays next ends the stagger: stagger_finished (above), or the event the
			-- breed's enter function returned in its place (bt_stagger_action.lua:54 and :226), which is the shielded
			-- stormvermin's idle after every stagger (breed_skaven_storm_vermin_with_shield.lua:799) and "to_sword" after
			-- a shielded clan rat's or marauder's shield breaks (breed_skaven_clan_rat_with_shield.lua:570) (D57 review).
			stagger_over(fake)
		end

		-- A recoil the host played is over once it plays anything else.
		fake.recoil_until = nil
	end

	-- A recoil the host plays, after another player's block or one left to the host: a stagger that ends it goes
	-- through BTBlockedAction.leave first (leave_recoil).
	if breed and is_recoil_anim(breed, anim) then
		fake = fake or fake_for(unit, breed)
		fake.recoil_until = pc.now() + RECOIL_HOLD
	end

	if shooting then
		if shooting.starts[anim] then
			fake = fake or fake_for(unit, breed)
			fake.shooting = shooting.action

			return
		end

		-- Any other animation from the host ends the shooting: the warpfire thrower's attack_shoot_end
		-- (BTWarpfireThrowerShootAction.leave, :97), or the ratling gunner's next move, since its leave plays none
		-- (bt_ratling_gunner_shoot_action.lua:80). So does a stagger (attack_staggered) and the ratling gunner's
		-- rpc_ai_weapon_shoot_end (reactions.shooting).
		if fake then
			fake.shooting = nil
		end
	end

	-- The globadier's suicide run (BTSuicideRunAction): suicide_run_start begins it (bt_suicide_run_action.lua:131) and
	-- attack_foff_self begins its detonation (:222). Its action's ignore_staggers let only explosions stagger it, and it
	-- stays the host's blackboard.action until the globadier dies, but for its staggers: the behaviour tree goes back to
	-- the run after each one, as its health stays under 70% (BTConditions.suicide_run, bt_conditions.lua:607), and
	-- blackboard.suicide_run, with explosion_started, is never cleared. So this stand-in keeps both until it dies.
	if breed and (anim == "suicide_run_start" or anim == "attack_foff_self") then
		local run = find_node_action(breed_tree(breed), "BTSuicideRunAction", 0)

		if run then
			fake = fake or fake_for(unit, breed)
			fake.suicide_run = run

			if anim == "attack_foff_self" then
				fake.detonating = true
			end

			return
		end
	end

	if not stagger_type then
		-- A new move. The host clears this flag when the enemy starts its next attack (bt_attack_action.lua:224).
		if fake then
			fake.anim_cb_stagger_immune = nil
		end

		-- The attack this animation belongs to, if any; any other move means the last attack is over.
		local attack = breed and attack_actions_of(breed)[anim]

		if attack or fake and fake.attack_action then
			note_attack(fake or fake_for(unit, breed), attack)
		end

		return
	end

	-- Someone else's stagger, seen as the host plays it. Its strength isn't sent, so it counts as one. If staggers of
	-- this screen's were waiting (count_waiting), this is them, and they count already.
	local t = pc.now()
	local action = stagger_action(breed)
	local health = ScriptUnit.has_extension(unit, "health_system")

	fake = fake_for(unit, breed)
	attack_staggered(fake)
	sync_shield(unit, fake)

	if fake.waiting then
		fake.waiting = nil
		fake.waiting_type = nil
	else
		fake.stagger = (fake.stagger or 0) + 1
	end

	leave_recoil(fake, unit, t)
	fake.stagger_type = stagger_type
	fake.stagger_anim_done = false
	fake.staggering_id = fake.stagger
	fake.stagger_idle_due = true
	fake.action = action
	-- The breeds' enter functions add to the stagger's timer, which AiUtils.stagger sets from a duration the host
	-- doesn't send; without one they stop there (D57 review).
	fake.stagger_time = t
	-- The shielded stormvermin's stagger code reads it (breed_skaven_storm_vermin_with_shield.lua:732).
	fake.current_health_percent = health and health:current_health_percent() or 1

	if action and action.custom_enter_function then
		pcall(with_stand_ins, unit, fake, action.custom_enter_function, unit, fake, t, action)
	end
end

-- Client.lua: the host announced a swing at this player, so the enemy is in that attack now.
function reactions.attack_started(unit, breed, action)
	if pc.REACTION_BREEDS[breed.name] then
		note_attack(fake_for(unit, breed), action)
	end
end

-- The host's rpc_ai_weapon_shoot_start and rpc_ai_weapon_shoot_end (BTRatlingGunnerShootAction._start_shooting and
-- stop_shooting, bt_ratling_gunner_shoot_action.lua:288 and :220): a ratling gunner fires between them, and its shooting
-- ignores some staggers.
function reactions.shooting(go_id, started)
	local unit = Managers.state.unit_storage:unit(go_id)
	local breed = unit and Unit.alive(unit) and covered_breed(unit)
	local shoot = breed and find_node_action(breed_tree(breed), "BTRatlingGunnerShootAction", 0)

	if shoot then
		fake_for(unit, breed).shooting = started and shoot or nil
	end
end

-- The host dropped an enemy's shield (AIShieldUserExtension.break_shield sends rpc_ai_drop_single_item).
function reactions.item_dropped(unit_id, reason_id)
	if NetworkLookup.item_drop_reasons[reason_id] ~= "shield_break" then
		return
	end

	local unit = Managers.state.unit_storage:unit(unit_id)
	local breed = unit and covered_breed(unit)
	local shield = breed and shield_for(unit, fake_for(unit, breed))

	if shield then
		shield.shield_broken = true
		shield.is_blocking = false
	end
end

-- The timing each animation cue gives, for the kind of animation being timed (measure_start).
local CUE_TIMINGS = {
	length = {
		anim_cb_push_finished = "length",
	},
	recoil = {
		anim_cb_blocked_cooldown = "cue",
		anim_cb_stunned_finished = "stunned",
	},
}

-- Animation cues seen on this client's copy of an enemy, which the host's blackboard records the same way
-- (animation_callback_templates.lua:31, :37 and :857).
function reactions.animation_callback(unit, callback_name)
	-- T33: an enemy thrown out of a vortex has landed and got up (note_state).
	if callback_name == "anim_cb_landing_finished" then
		local state = states[unit]

		if state and state.kind == "vortex" and state.landed then
			states[unit] = nil
		end

		return
	end

	local measure = measuring[unit]
	local timing_kind = measure and CUE_TIMINGS[measure.kind][callback_name]

	if timing_kind and not measure.done[timing_kind] then
		measure.done[timing_kind] = true

		-- A recoil is timed to both of its cues; most recoil animations fire only one of them.
		if measure.kind == "length" or measure.done.cue and measure.done.stunned then
			measuring[unit] = nil
		end

		if Managers.state.unit_storage:go_id(unit) == measure.go_id then
			local elapsed = pc.now() - measure.t

			pc.timings.learn(timing_kind, measure.breed_name, measure.anim, timing_kind == "length" and elapsed * measure.scale or elapsed, measure.after, measure.scale, measure.go_id)
		end
	end

	local fake = fakes[unit]

	if not fake then
		return
	end

	if callback_name == "anim_cb_push_finished" then
		fake.stagger_anim_done = true
	elseif callback_name == "anim_cb_stagger_immune" then
		fake.anim_cb_stagger_immune = true
	elseif callback_name == "anim_cb_stunned_finished" then
		fake.blocked = nil
	end
end

local function read_hit_args(...)
	hit.power_level = 0
	hit.target_index = 0
	hit.boost_curve_multiplier = 0
	hit.is_critical_strike = false
	hit.can_damage = true
	hit.can_stagger = true
	hit.ragdoll_actor_id = 1
	hit.ragdoll_actor_name = nil
	hit.blocking = false
	hit.shield_break_procced = false
	hit.backstab_multiplier = 1
	hit.first_hit = false
	hit.total_hits = 0

	for i = 1, select("#", ...) - 1, 2 do
		local name, value = select(i, ...)

		if value ~= nil then
			if name == "power_level" then
				hit.power_level = value
			elseif name == "hit_target_index" then
				hit.target_index = value
			elseif name == "boost_curve_multiplier" then
				hit.boost_curve_multiplier = value
			elseif name == "is_critical_strike" then
				hit.is_critical_strike = value
			elseif name == "can_damage" then
				hit.can_damage = value
			elseif name == "can_stagger" then
				hit.can_stagger = value
			elseif name == "hit_ragdoll_actor" then
				hit.ragdoll_actor_id = value
			elseif name == "blocking" then
				hit.blocking = value
			elseif name == "shield_break_procced" then
				hit.shield_break_procced = value
			elseif name == "backstab_multiplier" then
				hit.backstab_multiplier = value
			elseif name == "first_hit" then
				hit.first_hit = value
			elseif name == "total_hits" then
				hit.total_hits = value
			end
		end
	end

	-- WeaponSystem.send_rpc_attack_hit clamps it the same way before sending.
	local min_power, max_power = rawget(_G, "MIN_POWER_LEVEL"), rawget(_G, "MAX_POWER_LEVEL")

	if min_power and max_power then
		hit.power_level = math.clamp(hit.power_level, min_power, max_power)
	end
end

local function send(message, ...)
	local host_peer = pc.host_peer()

	if host_peer then
		mod:network_send(message, host_peer, pc.VERSION, ...)
	end
end

local function finish_prediction(prediction, reason, catch_up, refusal)
	if predictions[prediction.unit] == prediction then
		predictions[prediction.unit] = nil
	end

	by_key[prediction.key] = nil

	local held = prediction.held

	-- The host never played this stagger, so the stand-in isn't staggered by it either: nothing else would end it, and
	-- while it stays staggered no recoil shows at once and every hit counts the stagger as building (D57 review).
	if catch_up and not prediction.echo_seen and prediction.kind == "stagger" then
		local fake = fake_of(prediction.unit)

		if fake and fake.staggering_id == prediction.staggering_id then
			stagger_over(fake)
		end
	end

	-- A troll's fall shown here (D63): from now on the host's numbers alone say whether it is down. If the host refused
	-- it or never played it, the troll is up again here too.
	if prediction.kind == "down" then
		local record = trolls[prediction.unit]

		if record and record.down == prediction.id then
			record.down = nil
		end

		-- The fall has no end of its own: with no newer change from the host to play instead, the troll gets up into its
		-- idle here, and the host's next move takes it on from there.
		if catch_up and not prediction.echo_seen and not held and Unit.alive(prediction.unit) and Unit.has_animation_state_machine(prediction.unit) and Unit.has_animation_event(prediction.unit, "idle") then
			animation_system():anim_event(prediction.unit, "idle", true)
		end
	end

	-- The host never played this reaction, so this screen plays the newest change the host did make, and the stand-in
	-- follows it.
	if catch_up and held and not prediction.echo_seen and Unit.alive(prediction.unit) and Unit.has_animation_state_machine(prediction.unit) then
		local event = NetworkLookup.anims[held.anim_id]

		if held.variable_id then
			animation_system():anim_event_with_variable_float(prediction.unit, event, NetworkLookup.anims[held.variable_id], held.variable_value, true)
		else
			animation_system():anim_event(prediction.unit, event, true)
		end

		measure_host_animation(prediction.unit, event, held.variable_id, held.variable_value)
		track_host_animation(prediction.unit, event)
		pc.count("client_held_replayed")
	end

	local offset = pc.debug and offset_from_host(prediction.unit)

	pc.log("client %s=%s enemy=%s ended: %s, echo=%s, held=%s, moved=%.2fm, from_host=%s, lasted=%.3fs%s", prediction.kind, tostring(prediction.id), prediction.breed_name, reason, tostring(prediction.echo_seen), tostring(held ~= nil), prediction.moved,
		offset == "parked" and offset or offset and string.format("%.2fm", offset) or "n/a", pc.now() - prediction.started_t, refusal and refusal ~= "" and " reason=" .. refusal or "")
end

local function start_prediction(kind, id, unit, breed, echo, moves, scale, hold, t)
	local previous = predictions[unit]

	if previous then
		finish_prediction(previous, "replaced")
	end

	local prediction = {
		kind = kind,
		id = id,
		key = kind .. ":" .. tostring(id),
		unit = unit,
		breed_name = breed.name,
		echo = echo, -- animation names the host will play for this reaction, in order
		echo_index = 1,
		echo_seen = false,
		held = nil, -- the newest host animation change held back while waiting for the echo
		moves = moves,
		scale = scale,
		position = Vector3Box(Unit.local_position(unit, 0)),
		rotation = QuaternionBox(Unit.local_rotation(unit, 0)),
		started_t = t,
		echo_deadline = t + ECHO_WAIT,
		expires = t + hold,
		moved = 0,
	}

	predictions[unit] = prediction
	by_key[prediction.key] = prediction

	return prediction
end

-- Called for each new swing the host announces. Returns why it can't land on this screen, or nil.
function reactions.busy(unit)
	if dead_here(unit) then
		return "killed by you"
	end

	local prediction = predictions[unit]

	if not prediction then
		return nil
	end

	-- Before the echo, the host started this swing without knowing of the reaction this screen shows, and that
	-- reaction cancels the swing there as well. After the echo, a new swing means the host's reaction is over.
	if not prediction.echo_seen then
		return prediction.kind == "recoil" and "recoiling" or prediction.kind == "down" and "downed by you" or "staggered by you"
	end

	finish_prediction(prediction, "the host started a new swing")

	return nil
end

-- Moves the enemy by its own animation's root motion, the way the host moves it during a stagger or recoil, instead
-- of by the host's velocity, which is a ping behind here. The host's AI locomotion scales root motion by the
-- stagger length; a recoil uses 1.
local function move(prediction, unit, dt)
	if dt <= 0 then
		return
	end

	local pose = Unit.animation_wanted_root_pose(unit)
	local wanted = Matrix4x4.translation(pose)
	local current = prediction.position:unbox()
	local delta = wanted - current

	delta = Vector3(delta.x * prediction.scale, delta.y * prediction.scale, 0)

	local new_position = current + delta
	local ai_system = Managers.state.entity:system("ai_system")
	local nav_world = ai_system and ai_system:nav_world()
	local locomotion = ScriptUnit.has_extension(unit, "locomotion_system")

	if nav_world and locomotion and locomotion.traverse_logic then
		local on_navmesh = GwNavQueries.move_on_navmesh(nav_world, current, delta / dt, dt, locomotion:traverse_logic())

		if on_navmesh then
			new_position = on_navmesh
		end
	end

	prediction.position:store(new_position)
	prediction.moved = prediction.moved + Vector3.length(new_position - current)

	Unit.set_local_position(unit, 0, new_position)

	local current_rotation = prediction.rotation:unbox()
	local delta_rotation = Quaternion.multiply(Quaternion.inverse(current_rotation), Matrix4x4.rotation(pose))
	local rotation = Quaternion.multiply(current_rotation, Quaternion(Vector3.up(), Quaternion.yaw(delta_rotation)))

	prediction.rotation:store(rotation)
	Unit.set_local_rotation(unit, 0, rotation)
end

-- Runs after LocomotionSystem.update every frame while a reaction is showing, after the engine has moved every enemy
-- copy by the host's numbers, so the position set here is the one drawn.
function reactions.after_locomotion(t, dt)
	for unit, prediction in pairs(predictions) do
		if not Unit.alive(unit) or not HEALTH_ALIVE[unit] then
			finish_prediction(prediction, "enemy died")
		elseif not prediction.echo_seen and t > prediction.echo_deadline then
			pc.count("client_echo_timeout")
			finish_prediction(prediction, "the host never played it", true)
		elseif t > prediction.expires then
			finish_prediction(prediction, "held long enough")
		elseif prediction.moves then
			move(prediction, unit, dt)
		end
	end
end

-- Copy of action_ignores_stagger (damage_utils.lua:3537) for an enemy. The host reads blackboard.action, which is the
-- stagger while the enemy is staggered and the attack while it attacks.
local function action_ignores_stagger(fake, attack_template, stagger_type)
	if fake.anim_cb_stagger_immune then
		return true
	end

	local action = fake.action or fake.attack_action
	local ignore_staggers = action and action.ignore_staggers

	if not ignore_staggers or attack_template.always_stagger then
		return false
	end

	if ignore_staggers.allow_push and attack_template.is_push then
		return false
	end

	local ignore = ignore_staggers[stagger_type]

	if type(ignore) == "table" then
		if ignore.type == "ignore_by_health" then
			local percent = fake.current_health_percent or 1

			return percent > ignore.health.min and percent <= ignore.health.max
		end

		return ignore.type == "reset_attack"
	end

	return ignore == true
end

-- What DamageUtils.stagger_ai (damage_utils.lua:3578) and AiUtils.stagger decide for this hit, on this client's
-- stand-in for the host's blackboard. The stagger maths itself is the game's own DamageUtils.calculate_stagger_player,
-- which reads BLACKBOARDS[unit]; enemies have none on a client, so the stand-in is put there for the call.
-- A grudge mark's stagger immunity, which vanilla checks first (is_stagger_immune, damage_utils.lua:3496), is checked
-- before this, from the enemy's buffs (stagger, T15).
local function work_out_stagger(unit, breed, fake, attacker, damage_profile, target_index, hit_zone_name, attack_direction, damage_source, t, profile_name)
	local target_settings = damage_profile.targets and damage_profile.targets[target_index] or damage_profile.default_target
	local attack_template = target_settings and DamageUtils.get_attack_template(target_settings.attack_template)

	if not attack_template then
		return nil, "no attack template"
	end

	expire_timers(fake, t)
	special_attack(unit, breed, fake)

	local health = ScriptUnit.has_extension(unit, "health_system")

	fake.current_health_percent = health and health:current_health_percent() or 1

	local power_level = hit.can_stagger and hit.power_level or 0
	-- The host's blackboard.action is the attack the enemy is in, which the game's maths reads (the counter-push trait's
	-- bonus, damage_utils.lua:641; the attack's ignore_staggers, :795). The stand-in keeps the attack apart, so for the
	-- call it stands in as the action, unless the enemy is staggered (D57 review, T11).
	local own_action = fake.action

	fake.action = own_action or fake.attack_action

	sync_shield(unit, fake)

	-- D45: what the maths uses, to compare with the host's "host check maths" line for the same hit (go= is the enemy).
	local inputs = pc.debug and pc.CHECK_BREEDS[breed.name] and pc.stagger_inputs(unit, fake, attacker, damage_profile, target_index, hit_zone_name, power_level, hit.boost_curve_multiplier, hit.is_critical_strike, hit.blocking, damage_source, t)
	local ok, stagger_type, duration, length, stagger_value, strength = pcall(with_stand_ins, unit, fake, DamageUtils.calculate_stagger_player, ImpactTypeOutput, unit, attacker, hit_zone_name, power_level, hit.boost_curve_multiplier, hit.is_critical_strike, damage_profile, target_index, hit.blocking, damage_source)

	fake.action = own_action

	if not ok then
		error(stagger_type, 0)
	end

	if inputs then
		local result = type(stagger_type) == "number" and stagger_type or 0

		pc.log("client check maths enemy=%s go=%s profile=%s %s -> type=%s duration=%.2f strength=%.2f", breed.name, tostring(Managers.state.unit_storage:go_id(unit)), tostring(profile_name), inputs, pc.stagger_name(result), type(duration) == "number" and duration or 0,
			type(strength) == "number" and strength or 0)
	end

	-- The strength goes into the log, to compare with the host's check of the same hit (HostReactions.check_hit).
	if type(stagger_type) ~= "number" or stagger_type <= stagger_types.none then
		-- do_stagger_calculation returns all zeros when the enemy's action ignores the stagger (damage_utils.lua:802).
		return nil, stagger_value == 0 and duration == 0 and "its action ignores this stagger" or "too weak to stagger", strength
	end

	if action_ignores_stagger(fake, attack_template, stagger_type) then
		return nil, fake.anim_cb_stagger_immune and "stagger immune (animation cue)" or "its action ignores this stagger", strength
	end

	local is_push = damage_profile.is_push and true or false
	local always_stagger = attack_template.always_stagger and true or false
	-- AiUtils.stagger refuses these (ai_utils.lua:1117 and :1123), but vanilla's stagger_ai runs the hit's on-stagger
	-- procs all the same (damage_utils.lua:3639), so they still go to the host, which runs them (stagger, D57 review).
	local refused = nil

	if not always_stagger and not is_push and fake.stagger and (fake.stagger_type or fake.waiting_type) == stagger_types.explosion and stagger_type ~= stagger_types.explosion then
		refused = "already blown back"
	elseif breed.boss_staggers and stagger_type < stagger_types.explosion then
		refused = "boss"
	elseif troll_down(unit) then
		-- D63: a downed troll's behaviour tree runs its downed branch before its stagger (troll_downed,
		-- chaos_troll_behavior.lua:40), whose leave clears the stagger (bt_troll_downed_action.lua:59), so none shows.
		refused = "the troll is down"
	elseif climbing(unit) then
		refused = "climbing"
		pc.count("client_stagger_climbing")
	elseif stagger_waits(unit, breed) == "vortex" then
		-- T33: the host throws a stagger away in a vortex (bt_in_vortex_action.lua:24 and :185).
		refused = "in a vortex"
		pc.count("client_stagger_vortex")
	end

	local direction = attack_direction
	local stagger_angle = attack_template.stagger_angle
	local target_position = unit_position(unit)
	local attacker_position = unit_position(attacker)

	if stagger_angle == "down" or stagger_angle == "smiter" and hit.blocking then
		direction = Vector3.normalize(target_position - attacker_position)
		direction = Vector3(direction.x, direction.y, -1)
	elseif stagger_angle == "stab" or stagger_angle == "smiter" or hit.blocking then
		direction = Vector3.normalize(target_position - attacker_position)
	elseif stagger_angle == "pull" then
		direction = Vector3.normalize(attacker_position - target_position)
	end

	return stagger_type, duration or 0, length or 0, stagger_value or 1, direction, attack_template.stagger_animation_scale, always_stagger, is_push, refused
end

-- Copy of BTStaggerAction._select_animation (bt_stagger_action.lua:115). The host's distance to its destination
-- isn't known here, so the distance to this player stands in for it.
local function select_animation(unit, fake, impact_vec, stagger_anims, attacker)
	local impact_dir = Vector3.normalize(impact_vec)
	local my_fwd = Quaternion.forward(Unit.local_rotation(unit, 0))
	local dot = math.clamp(Vector3.dot(my_fwd, impact_dir), -1, 1)
	local angle = math.acos(dot)
	local action = fake.action
	local locomotion = ScriptUnit.has_extension(unit, "locomotion_system")
	local velocity = locomotion and locomotion:current_velocity() or Vector3.zero()
	local destination_dist = Vector3.distance(unit_position(unit), unit_position(attacker))
	local moving_stagger_distance = action.moving_stagger_minimum_destination_distance
	local in_moving_stagger_distance = moving_stagger_distance and moving_stagger_distance < destination_dist
	local moving_stagger_threshold = action.moving_stagger_threshold
	local in_moving_stagger_velocity = moving_stagger_threshold and moving_stagger_threshold < Vector3.dot(velocity, my_fwd)
	local moving_stagger = false

	if not fake.always_stagger_suffered then
		moving_stagger = in_moving_stagger_distance and in_moving_stagger_velocity
	end

	fake.always_stagger_suffered = nil

	local impact_rot, anim_table

	if impact_vec.z == -1 and stagger_anims.dwn then
		impact_dir = Vector3(impact_dir.x, impact_dir.y, 0)
		impact_rot = Quaternion.look(-impact_dir)
		anim_table = moving_stagger and stagger_anims.moving_dwn or stagger_anims.dwn
	else
		impact_dir = Vector3(impact_dir.x, impact_dir.y, 0)

		if angle > math.pi * 0.75 then
			impact_rot = Quaternion.look(-impact_dir)
			anim_table = moving_stagger and stagger_anims.moving_bwd or stagger_anims.bwd
		elseif angle < math.pi * 0.25 then
			impact_rot = Quaternion.look(impact_dir)
			anim_table = moving_stagger and stagger_anims.moving_fwd or stagger_anims.fwd
		elseif Vector3.cross(my_fwd, impact_dir).z > 0 then
			impact_rot = Quaternion.look(Vector3.cross(Vector3(0, 0, -1), impact_dir))
			anim_table = moving_stagger and stagger_anims.moving_left or stagger_anims.left
		else
			impact_rot = Quaternion.look(Vector3.cross(Vector3(0, 0, 1), impact_dir))
			anim_table = moving_stagger and stagger_anims.moving_right or stagger_anims.right
		end
	end

	local num_anims = anim_table and #anim_table or 0

	if num_anims == 0 then
		return nil
	end

	local index = math.random(1, num_anims)
	local anim = anim_table[index]

	if anim == fake.last_stagger_anim then
		anim = anim_table[index % num_anims + 1]
	end

	fake.last_stagger_anim = anim

	return anim, Quaternion(Vector3.up(), Quaternion.yaw(impact_rot))
end

-- What AiUtils.stagger writes to the host's blackboard, then what BTStaggerAction.enter does with it, on the
-- stand-in. Returns the animations the host will play and the enemy's new facing.
local function enter_stagger(unit, breed, fake, attacker, stagger_type, duration, length, stagger_value, direction, anim_scale, always_stagger, is_push, t)
	local action = stagger_action(breed)

	if not action then
		return nil
	end

	local difficulty_settings = Managers.state.difficulty:get_difficulty_settings()

	fake.stagger_length = length
	fake.stagger_time = duration * (difficulty_settings.stagger_modifier or 1) + t
	fake.stagger = (fake.stagger or 0) + stagger_value
	fake.stagger_type = stagger_type
	fake.stagger_animation_scale = anim_scale
	fake.always_stagger_suffered = always_stagger
	fake.stagger_was_push = is_push

	-- AiUtils.stagger: a shield user hit while attacking with its shield down counts as heavily staggered. The host's
	-- attack token isn't known here; an open swing at this player stands in for it.
	if fake.shield and fake.stagger < 3 and not shield_up(unit) and pc.client.swinging(unit) then
		fake.stagger = 3
	end

	attack_staggered(fake)
	leave_recoil(fake, unit, t)
	fake.stagger_anim_done = false
	fake.staggering_id = fake.stagger
	-- This screen's echo takes the host's idle (reactions.host_animation), so what the host plays after it ends this.
	fake.stagger_idle_due = nil
	fake.action = action

	local stagger_anims, idle_event, override_rotation

	if action.custom_enter_function then
		local _

		stagger_anims, idle_event, _, override_rotation = with_stand_ins(unit, fake, action.custom_enter_function, unit, fake, t, action)
	else
		idle_event = "idle"
		stagger_anims = action.stagger_anims and action.stagger_anims[stagger_type]
	end

	if type(stagger_anims) ~= "table" then
		return nil
	end

	local anim, impact_rotation = select_animation(unit, fake, direction, stagger_anims, attacker)

	if not anim then
		return nil
	end

	-- The host sends the variable with every stagger of these enemies (for ungors as well, D47), so this client's copy
	-- plays its own with it too, and a faster value the host sent earlier doesn't linger.
	local variable_scale = (action.scale_animation_speeds or pc.STAGGER_SCALE_BREEDS[breed.name]) and (action.stagger_animation_scale or anim_scale or 1) or nil

	return anim, idle_event or "idle", override_rotation or impact_rotation, variable_scale
end

-- A globadier staggered once its detonation has begun doesn't stagger: the behaviour tree picks
-- BTGlobadierSuicideStaggerAction over the stagger (skaven_poison_wind_globadier_behavior.lua:8, bt_conditions.lua:579),
-- whose enter kills it with no killer (bt_globadier_suicide_stagger_action.lua:12), and its death sets off its gas
-- (death_reactions.lua:1071). The host does that with the stagger this client sends; this screen shows the death now,
-- as the host's death message would (AiUtils.kill_unit, ai_utils.lua:1326, then HealthSystem.rpc_add_damage): the
-- globadier itself as the attacker, the damage source "suicide", straight down. The gas comes from the host.
local function detonation_death(unit, t)
	local health = ScriptUnit.has_extension(unit, "health_system")

	if not health then
		return
	end

	local amount = NetworkConstants.damage.max
	local position = Unit.world_position(unit, 0)
	local direction = Vector3(0, 0, -1)

	dead[unit] = {
		go_id = pc.network():unit_game_object_id(unit),
		t = t,
	}

	local prediction = predictions[unit]

	if prediction then
		finish_prediction(prediction, "killed by its detonation")
	end

	pc.client.reaction_started(unit, "killed by its detonation")
	health:add_damage(unit, amount, "full", "kinetic", position, direction, "suicide", nil, unit, nil, nil, false, false, nil, nil, nil, 1)

	if health:is_alive() then
		-- A plain table, as in kill below.
		local killing_blow = {}

		killing_blow[DamageDataIndex.DAMAGE_AMOUNT] = amount
		killing_blow[DamageDataIndex.DAMAGE_TYPE] = "kinetic"
		killing_blow[DamageDataIndex.ATTACKER] = unit
		killing_blow[DamageDataIndex.HIT_ZONE] = "full"
		killing_blow[DamageDataIndex.POSITION] = Vector3Aux.box(nil, position)
		killing_blow[DamageDataIndex.DIRECTION] = Vector3Aux.box(nil, direction)
		killing_blow[DamageDataIndex.DAMAGE_SOURCE_NAME] = "suicide"
		killing_blow[DamageDataIndex.SOURCE_ATTACKER_UNIT] = unit
		killing_blow[DamageDataIndex.FIRST_HIT] = false
		killing_blow[DamageDataIndex.TARGET_INDEX] = 1

		Managers.state.entity:system("death_system"):kill_unit(unit, killing_blow)
	end
end

-- batch: a blast's list of staggers (reactions.new_stagger_batch), which goes to the host after the blast is worked out.
local function stagger(unit, breed, attacker, damage_profile, profile_name, target_index, hit_zone_name, attack_direction, damage_source_name, t, batch)
	-- T15: vanilla's stagger_ai stops at a grudge mark's stagger immunity before its maths and the hit's on-stagger procs
	-- (damage_utils.lua:3598), so nothing shows and nothing is sent. The host checks it too (HostReactions.lua).
	local immune = immunity_buff(unit)

	if immune then
		pc.count("client_stagger_immune")
		pc.log("client hit enemy=%s profile=%s no stagger: stagger immune (%s)", breed.name, tostring(profile_name), immune)

		return
	end

	local fake = fake_for(unit, breed)
	local stagger_type, duration, length, stagger_value, direction, anim_scale, always_stagger, is_push, refused = work_out_stagger(unit, breed, fake, attacker, damage_profile, target_index, hit_zone_name, attack_direction, damage_source_name, t, profile_name)

	if not stagger_type then
		pc.count("client_hit_no_stagger")
		pc.log("client hit enemy=%s profile=%s no stagger: %s%s", breed.name, tostring(profile_name), tostring(duration), type(length) == "number" and string.format(" strength=%.2f", length) or "")

		return
	end

	-- A stagger AiUtils.stagger refuses: nothing shows, here or on the host, but the host runs the hit's on-stagger procs
	-- from it, as vanilla's stagger_ai does (damage_utils.lua:3639). An empty animation marks it (HostReactions.lua).
	if refused then
		local position = Unit.local_position(unit, 0)

		next_id = next_id + 1

		send("pc_stagger", next_id, pc.network():unit_game_object_id(unit), stagger_type, pc.finite(duration, 3), pc.finite(length, 3), pc.finite(direction.x, 3), pc.finite(direction.y, 3), pc.finite(direction.z, 3),
			anim_scale and pc.finite(anim_scale, 3) or -1, pc.finite(stagger_value, 3), always_stagger, is_push, "", 0, pc.finite(position.x, 3), pc.finite(position.y, 3), pc.finite(position.z, 3), false, profile_name, target_index or 0,
			damage_source_name)
		pc.count("client_hit_no_stagger")
		pc.count("client_stagger_procs_only")
		pc.log("client hit enemy=%s profile=%s no stagger: %s, sent for the host's procs", breed.name, tostring(profile_name), refused)

		return
	end

	-- T33: falling or spawning, the host plays the stagger only once that is over. This screen sends it as usual but
	-- shows nothing of its own, and works out its animation on a copy of the stand-in. On the stand-in itself it only
	-- counts as a stagger that waits (count_waiting).
	local waits = stagger_waits(unit, breed)
	local anim, idle_event, rotation, variable_scale = enter_stagger(unit, breed, waits and copy_fake(fake) or fake, attacker, stagger_type, duration, length, stagger_value, direction, anim_scale, always_stagger, is_push, t)

	if not anim then
		if not waits then
			stagger_over(fake)
		end
		pc.count("client_hit_no_stagger_animation")
		pc.print("client hit enemy=%s type=%d: no stagger animation found for this breed, so nothing was staggered", breed.name, stagger_type)

		return
	end

	next_id = next_id + 1

	local id = next_id
	local position = Unit.local_position(unit, 0)
	local go_id = pc.network():unit_game_object_id(unit)
	local anim_id = batch and rawget(NetworkLookup.anims, anim)
	local profile_id = batch and rawget(NetworkLookup.damage_profiles, profile_name)

	-- The host hears of it before anything plays here, so a problem in the local effects can't leave it out. A blast's
	-- staggers wait for the end of the blast, a moment later, and go several to a message, in the order of
	-- valid_blast_stagger in HostReactions.lua. They leave out the enemy's position: the host doesn't move enemies for
	-- a blast's stagger.
	if anim_id and profile_id then
		local entries = batch.entries

		entries[#entries + 1] = {
			id, go_id, stagger_type, pc.finite(duration, 2), pc.finite(length, 2), pc.finite(direction.x, 2), pc.finite(direction.y, 2), pc.finite(direction.z, 2),
			anim_scale and pc.finite(anim_scale, 2) or -1, pc.finite(stagger_value, 2), (always_stagger and 1 or 0) + (is_push and 2 or 0), anim_id, pc.finite(Quaternion.yaw(rotation), 3),
			profile_id, target_index or 0,
		}
	else
		send("pc_stagger", id, go_id, stagger_type, pc.finite(duration, 3), pc.finite(length, 3), pc.finite(direction.x, 3), pc.finite(direction.y, 3), pc.finite(direction.z, 3),
			anim_scale and pc.finite(anim_scale, 3) or -1, pc.finite(stagger_value, 3), always_stagger, is_push, anim, pc.finite(Quaternion.yaw(rotation), 4),
			pc.finite(position.x, 3), pc.finite(position.y, 3), pc.finite(position.z, 3), true, profile_name, target_index or 0, damage_source_name)
	end

	if fake.detonating then
		detonation_death(unit, t)
		pc.count("client_detonation_kill")
		pc.log("client stagger=%d enemy=%s type=%d: its detonation had begun, so it dies (the host's behaviour tree kills it)", id, breed.name, stagger_type)

		return
	end

	if waits then
		count_waiting(fake, id, stagger_type, stagger_value)
		pc.count("client_stagger_waits_" .. waits)
		pc.log("client stagger=%d enemy=%s type=%d duration=%.2f length=%.2f anim=%s push=%s accumulated=%.2f, not shown here: the host plays it after the %s", id, breed.name, stagger_type, duration, length, anim, tostring(is_push), fake.stagger or 0, waits)

		return
	end

	pc.client.reaction_started(unit, "staggered by you")

	-- What BTStaggerAction.enter shows on every machine, played here now.
	Unit.set_local_rotation(unit, 0, rotation)

	local animations = animation_system()

	if variable_scale then
		animations:anim_event_with_variable_float(unit, anim, "stagger_scale", variable_scale, true)
	else
		animations:anim_event(unit, anim, true)
	end

	animations:anim_event(unit, idle_event, true)

	local difficulty_settings = Managers.state.difficulty:get_difficulty_settings()

	local prediction = start_prediction("stagger", id, unit, breed, { anim, idle_event }, true, length, duration * (difficulty_settings.stagger_modifier or 1) + STAGGER_MARGIN, t)

	-- Which stagger of the stand-in this is, to undo it if the host never plays it (finish_prediction).
	prediction.staggering_id = fake.staggering_id

	if batch then
		prediction.echo_deadline = t + BLAST_ECHO_WAIT
	end

	measure_start(unit, "length", anim, variable_scale or 1, breed)

	pc.count("client_stagger")
	pc.log("client stagger=%d enemy=%s type=%d duration=%.2f length=%.2f anim=%s push=%s accumulated=%.2f", id, breed.name, stagger_type, duration, length, anim, tostring(is_push), fake.stagger or 0)
end

-- What HealthSystem.rpc_add_damage does on this machine when the host's killing blow arrives: the damage, which the
-- ragdoll and the blood read, then the death (health_system.lua:368).
local function kill(unit, breed, attacker, health, damage, damage_profile, target_index, hit_zone_name, hit_position, attack_direction, damage_source_name, t)
	local damage_type = DamageUtils.get_damage_type(damage_profile, target_index) or "kinetic"

	next_id = next_id + 1

	local id = next_id

	send("pc_kill", id, pc.network():unit_game_object_id(unit), hit_zone_name, damage_type, pc.finite(attack_direction.x, 3), pc.finite(attack_direction.y, 3), pc.finite(attack_direction.z, 3), damage_source_name)

	dead[unit] = {
		go_id = pc.network():unit_game_object_id(unit),
		t = t,
	}

	local prediction = predictions[unit]

	if prediction then
		finish_prediction(prediction, "killed by you")
	end

	pc.client.reaction_started(unit, "killed by you")

	-- A blast names its actor itself (blast_hit); a hit sends the actor's network id.
	local ragdoll_actor = hit.ragdoll_actor_name

	if not ragdoll_actor and hit.ragdoll_actor_id then
		ragdoll_actor = NetworkLookup.hit_ragdoll_actors[hit.ragdoll_actor_id]
	end

	if ragdoll_actor == "n/a" then
		ragdoll_actor = nil
	end

	health:add_damage(attacker, damage, hit_zone_name, damage_type, hit_position, attack_direction, damage_source_name, ragdoll_actor, attacker, nil, hit.is_critical_strike, false, hit.first_hit, hit.total_hits, damage_profile.charge_value, hit.backstab_multiplier, target_index)

	if health:is_alive() then
		-- A plain table: the death system keeps it until its own update, which may come a frame later, so a frame
		-- table could be reused by then.
		local killing_blow = {}

		killing_blow[DamageDataIndex.DAMAGE_AMOUNT] = damage
		killing_blow[DamageDataIndex.DAMAGE_TYPE] = damage_type
		killing_blow[DamageDataIndex.ATTACKER] = attacker
		killing_blow[DamageDataIndex.HIT_ZONE] = hit_zone_name
		killing_blow[DamageDataIndex.POSITION] = hit_position and Vector3Aux.box(nil, hit_position)
		killing_blow[DamageDataIndex.DIRECTION] = Vector3Aux.box(nil, attack_direction)
		killing_blow[DamageDataIndex.DAMAGE_SOURCE_NAME] = damage_source_name
		killing_blow[DamageDataIndex.HIT_RAGDOLL_ACTOR_NAME] = ragdoll_actor
		killing_blow[DamageDataIndex.SOURCE_ATTACKER_UNIT] = attacker
		killing_blow[DamageDataIndex.HIT_REACT_TYPE] = nil
		killing_blow[DamageDataIndex.CRITICAL_HIT] = hit.is_critical_strike
		killing_blow[DamageDataIndex.FIRST_HIT] = hit.first_hit
		killing_blow[DamageDataIndex.TOTAL_HITS] = hit.total_hits
		killing_blow[DamageDataIndex.ATTACK_TYPE] = damage_profile.charge_value
		killing_blow[DamageDataIndex.BACKSTAB_MULTIPLIER] = hit.backstab_multiplier
		killing_blow[DamageDataIndex.TARGET_INDEX] = target_index or 1

		Managers.state.entity:system("death_system"):kill_unit(unit, killing_blow)
	end

	pc.count("client_kill")
	pc.log("client kill=%d enemy=%s damage=%.1f", id, breed.name, damage)
end

local function troll_record(unit, health)
	local go_id = Managers.state.unit_storage:go_id(unit)
	local record = trolls[unit]

	if not record or record.go_id ~= go_id then
		record = {
			go_id = go_id,
			state = health.state, -- the phase the host's numbers last gave
			predicted = 0, -- this screen's damage that the host's numbers don't have yet
			down = nil, -- the id of the fall this screen is showing, until the host's numbers say it is down
		}
		trolls[unit] = record
	end

	return record
end

-- D63: a hit that takes an unhurt troll under its line (chaos_troll_health_extension.lua:210) shows its fall here at
-- once, as BTTrollDownedAction.enter plays it on every machine (bt_troll_downed_action.lua:24), and pc_down tells the
-- host, which forces the down if its own numbers fell short. As for a stagger, the host's echo is dropped and its other
-- changes held back until it. The host's troll doesn't move while it is down (:20, with no root motion), so this copy
-- goes on following the host's position, which stops as the host's troll goes down too.
local function show_down(unit, breed, health, record, damage_taken, line, t)
	next_id = next_id + 1

	local id = next_id

	send("pc_down", id, pc.network():unit_game_object_id(unit))

	record.down = id

	pc.client.reaction_started(unit, "downed by you")
	animation_system():anim_event(unit, "downed_intro", true)
	start_prediction("down", id, unit, breed, { "downed_intro" }, false, 1, DOWN_HOLD, t)

	pc.count("client_troll_down")
	pc.log("client down=%d enemy=%s go=%s health=%.1f damage=%.1f (this screen's own %.1f) line=%.1f", id, breed.name, tostring(record.go_id), health.health, damage_taken, record.predicted, line)
end

-- D63: the damage half of a hit on a troll, by its own rule (troll_rule). Its husk records no predicted damage
-- (chaos_troll_husk_health_extension.lua:121), so this screen keeps its own, on top of the host's numbers
-- (sync_damage_taken, :145), until the host's damage message for it arrives (troll_damaged). Returns true if it kills.
local function troll_damage(unit, breed, attacker, health, action, amount, damage_profile, target_index, hit_zone_name, hit_position, attack_direction, damage_source_name, t)
	local record = troll_record(unit, health)
	local max_health = health.health

	record.predicted = record.predicted + amount

	local damage_taken = health.damage + record.predicted

	if health.state == "unhurt" and not record.down then
		-- Its line, from its health now, as the host works it out (respawn_thresholds, chaos_troll_health_extension.lua:62).
		-- The husk's own go_down_health isn't worked out again when the host lowers its health after a down (:302).
		local line = max_health * action.become_downed_hp_percent

		if max_health - damage_taken < line then
			show_down(unit, breed, health, record, damage_taken, line, t)
		end

		return false
	end

	-- Only a wounded troll dies (_should_die, :188); a downed one's damage stops short of its health (:233).
	if health.state ~= "wounded" or damage_taken < max_health then
		return false
	end

	pc.count("client_troll_kill")
	pc.log("client troll kill enemy=%s go=%s damage=%.1f (this screen's own %.1f) of %.1f", breed.name, tostring(record.go_id), damage_taken, record.predicted, max_health)
	kill(unit, breed, attacker, health, amount, damage_profile, target_index, hit_zone_name, hit_position, attack_direction, damage_source_name, t)

	return true
end

-- The talents that count stagger steps on top (the "mainstay", "smiter" and "assassin" ones) are given by the host
-- alone (buffer = "server" in their settings), so this screen's copy of its own hero lacks their perks. The talents a
-- player put on are noted as the game applies them, and their perks lent to the hero's buffs while the maths runs.
local STAGGER_PERKS = {
	finesse_stagger_damage = true,
	linesman_stagger_damage = true,
	smiter_stagger_damage = true,
}
local talent_ids_applied = setmetatable({}, { __mode = "k" }) -- by talent extension

mod:hook_safe("TalentExtension", "apply_buffs_from_talents", function (self, talent_ids)
	talent_ids_applied[self] = talent_ids
end)

local function add_talent_perks(attacker)
	local talents = ScriptUnit.has_extension(attacker, "talent_system")
	local buffs = ScriptUnit.has_extension(attacker, "buff_system")

	if not talents or not buffs or not buffs._perks or Managers.state.game_mode:has_activated_mutator("whiterun") then
		return
	end

	local counts = {}

	-- Those applied since this mod loaded, else the ones saved for the career.
	for _, id in ipairs(talent_ids_applied[talents] or talents:get_talent_ids()) do
		local talent = TalentUtils.get_talent_by_id(talents._hero_name, id)

		if talent and talent.buffer == "server" then
			for _, name in ipairs(talent.buffs or {}) do
				local template = BuffUtils.get_buff_template(name)

				for _, buff in ipairs(template and template.buffs or {}) do
					for _, perk in ipairs(buff.perks or {}) do
						if STAGGER_PERKS[perk] then
							counts[perk] = (counts[perk] or 0) + 1
						end
					end
				end
			end
		end
	end

	for perk, count in pairs(counts) do
		buffs._perks[perk] = (buffs._perks[perk] or 0) + count
	end

	return buffs, counts
end

local function remove_talent_perks(buffs, counts)
	for perk, count in pairs(counts or {}) do
		buffs._perks[perk] = buffs._perks[perk] - count
	end
end

-- T44: the game's damage maths adds damage for each stagger step of the enemy, at most two, and two for a climbing
-- one, and lets the attacker's talents count the steps (damage_utils.lua:525 to :561). It reads them from the host's
-- blackboard, which a client doesn't have, so it runs on the stand-in: the steps the enemy had before this hit. A
-- stagger another player caused counts as one step here, since its strength isn't sent.
local function damage_with_steps(unit, breed, t, attacker, ...)
	local fake = fake_for(unit, breed)

	expire_timers(fake, t)

	fake.is_climbing = climbing(unit) or nil

	local buffs, counts = add_talent_perks(attacker)
	local ok, amount = pcall(with_stand_ins, unit, fake, DamageUtils.calculate_damage, DamageOutput, unit, attacker, ...)

	remove_talent_perks(buffs, counts)
	fake.is_climbing = nil

	if not ok then
		error(amount, 0)
	end

	return DamageUtils.networkify_damage(amount or 0)
end

-- The damage half of DamageUtils.server_apply_hit (damage_utils.lua:3666) and add_damage_network_player (:1864), as
-- far as this client can follow it: the game's damage maths, with the stagger bonus from the stand-in (T44). The host's
-- damage buffs (apply_buffs_to_damage) only run there, so a kill that depends on one still shows a ping late. Returns
-- true if the hit kills.
local function damage(unit, breed, attacker, damage_profile, target_index, hit_zone_name, hit_position, attack_direction, damage_source_name, t)
	if hit.blocking then
		return false
	end

	local health = ScriptUnit.has_extension(unit, "health_system")

	if not health or not health.apply_client_predicted_damage then
		return false
	end

	-- The game's projectile code has already recorded this hit's damage (player_projectile_unit_extension.lua:765).
	local already_recorded = inside_projectile

	if not already_recorded and not health:client_predicted_is_alive() then
		return false
	end

	local power_level = hit.can_damage and hit.power_level or 0

	if damage_profile.charge_value == "heavy_attack" then
		local status = ScriptUnit.has_extension(attacker, "status_system")
		local min_fall, fall_bonus = rawget(_G, "MinFallDistanceForBonus"), rawget(_G, "FallingPowerLevelBonusMultiplier")

		if status and min_fall and fall_bonus and status:fall_distance() >= min_fall then
			power_level = power_level * fall_bonus
		end
	end

	local amount, recorded

	if damage_profile.instant_death then
		amount = DamageUtils.networkify_damage(health:current_health())
	else
		local target_settings = damage_profile.targets and damage_profile.targets[target_index] or damage_profile.default_target
		local boost_curve = BoostCurves[target_settings.boost_curve_type]

		if already_recorded then
			-- What the game's projectile code worked out and recorded, without the stagger steps: it takes the default
			-- target's boost curve and no backstab (player_projectile_unit_extension.lua:713 and :762).
			local recorded_curve = BoostCurves[damage_profile.default_target.boost_curve_type]

			recorded = DamageUtils.networkify_damage(DamageUtils.calculate_damage(DamageOutput, unit, attacker, hit_zone_name, power_level, recorded_curve, hit.boost_curve_multiplier, hit.is_critical_strike, damage_profile, target_index, nil, damage_source_name) or 0)
		end

		amount = damage_with_steps(unit, breed, t, attacker, hit_zone_name, power_level, boost_curve, hit.boost_curve_multiplier, hit.is_critical_strike, damage_profile, target_index, hit.backstab_multiplier, damage_source_name)
	end

	if amount <= 0 then
		return false
	end

	-- D63: a troll goes down, then dies only once wounded; its husk predicts nothing, the projectile code's hits included.
	local troll = troll_rule(health)

	if troll then
		return troll_damage(unit, breed, attacker, health, troll, amount, damage_profile, target_index, hit_zone_name, hit_position, attack_direction, damage_source_name, t)
	end

	-- The game's own record of damage a client expects (player_projectile_unit_extension.lua:765 does the same). The
	-- host's damage message takes it off again when it arrives. For a hit the game recorded itself, only the stagger
	-- bonus it left out is added (T44), within the game's limit per hit (generic_health_extension.lua:285).
	if not already_recorded then
		health:apply_client_predicted_damage(amount)
	elseif recorded then
		local cap = health._damage_cap_per_hit or math.huge
		local extra = math.min(amount, cap) - math.min(recorded, cap)

		if extra > 0 then
			health:apply_client_predicted_damage(extra)
		end
	end

	if health:client_predicted_is_alive() then
		return false
	end

	kill(unit, breed, attacker, health, amount, damage_profile, target_index, hit_zone_name, hit_position, attack_direction, damage_source_name, t)

	return true
end

-- Called after the game has sent one of this player's hits to the host (WeaponSystem.send_rpc_attack_hit). The host
-- skips its own stagger for this hit when this client decides (HostReactions.lua), so this decides it: the damage
-- first, which may kill, then the stagger, as DamageUtils.server_apply_hit does on the host.
function reactions.attack_hit(damage_source_id, attacker_unit_id, hit_unit_id, hit_zone_id, hit_position, attack_direction, damage_profile_id, ...)
	local unit_storage = Managers.state.unit_storage
	local unit = unit_storage:unit(hit_unit_id)

	if not unit or not Unit.alive(unit) or not HEALTH_ALIVE[unit] or dead_here(unit) or not reactions.decides(unit) then
		return
	end

	local attacker = pc.local_player_unit()

	if not attacker or unit_storage:unit(attacker_unit_id) ~= attacker then
		return
	end

	local profile_name = NetworkLookup.damage_profiles[damage_profile_id]
	local damage_profile = profile_name and DamageProfileTemplates[profile_name]
	local damage_source_name = NetworkLookup.damage_sources[damage_source_id]

	if not damage_profile or not damage_source_name then
		return
	end

	read_hit_args(...)

	local breed = Unit.get_data(unit, "breed")
	local hit_zone_name = NetworkLookup.hit_zones[hit_zone_id] or "full"
	local target_index = hit.target_index ~= 0 and hit.target_index or nil
	local t = pc.now()

	local fake = fake_for(unit, breed)
	local shield = shield_for(unit, fake)
	local breaks_shield = shield ~= nil and hit.blocking and not shield.shield_broken and (damage_profile.shield_break or hit.shield_break_procced) and not breed.unbreakable_shield

	if damage(unit, breed, attacker, damage_profile, target_index, hit_zone_name, hit_position, attack_direction, damage_source_name, t) then
		return true
	end

	-- A hit taken on the shield that breaks it: no damage, the shield goes (AIShieldUserExtension.break_shield), and
	-- the stagger counts as unblocked (DamageUtils.server_apply_hit).
	if breaks_shield then
		shield.shield_broken = true
		shield.is_blocking = false
		fake.shield_breaking_hit = true
		fake.shield_user = false
		hit.blocking = false

		pc.count("client_shield_broken")
	end

	if not damage_profile.no_stagger then
		stagger(unit, breed, attacker, damage_profile, profile_name, target_index, hit_zone_name, attack_direction, damage_source_name, t)
	end

	-- Decided here, stagger or not, so a swing from this enemy is cut only if a stagger was shown.
	return true
end

-- Blasts.lua: whether this enemy was killed on this screen, so a blast leaves it alone.
function reactions.killed_here(unit)
	return dead_here(unit)
end

-- Blasts.lua: one enemy in a blast this player set off, as AreaDamageSystem._damage_unit books it on the host
-- (area_damage_system.lua:313): the damage, which may kill, then, if it lives, the stagger, with the blast's power
-- level at that enemy's distance. A blast's damage isn't stopped by a shield; its stagger is told whether the
-- shield blocked it, and goes into batch. Returns "kill" or "decided".
function reactions.blast_hit(unit, breed, attacker, damage_profile, profile_name, target_index, power_level, hit_zone_name, hit_position, direction, damage_source_name, shield_blocked, ragdoll_actor, t, batch)
	hit.power_level = power_level
	hit.target_index = target_index
	hit.boost_curve_multiplier = 0
	hit.is_critical_strike = false
	hit.can_damage = true
	hit.can_stagger = true
	hit.ragdoll_actor_id = nil
	hit.ragdoll_actor_name = ragdoll_actor or "n/a"
	hit.blocking = false
	hit.shield_break_procced = false
	hit.backstab_multiplier = 1
	hit.first_hit = false
	hit.total_hits = 0

	-- A blast is never a projectile's hit, whose damage the game records itself.
	local saved_inside_projectile = inside_projectile

	inside_projectile = false

	local ok, killed = pcall(damage, unit, breed, attacker, damage_profile, target_index, hit_zone_name, hit_position, direction, damage_source_name, t)

	inside_projectile = saved_inside_projectile

	if not ok then
		error(killed, 0)
	end

	if killed then
		return "kill"
	end

	hit.blocking = shield_blocked and true or false

	stagger(unit, breed, attacker, damage_profile, profile_name, target_index, hit_zone_name, direction, damage_source_name, t, batch)

	return "decided"
end

-- Blasts.lua: a big blast reaches dozens of enemies, and one message per stagger reached the host over seconds
-- (build 3), so a blast's staggers are gathered here and sent several to a message (pc_blast_staggers).
function reactions.new_stagger_batch(damage_source_name)
	return {
		damage_source = damage_source_name,
		entries = {},
	}
end

-- Sends the gathered staggers, as many to a message as fit in MAX_MESSAGE_LENGTH. Returns the number of messages.
function reactions.send_stagger_batch(batch)
	local entries = batch.entries
	local messages = 0
	local values = { pc.VERSION, batch.damage_source }
	local in_message = 0

	local function flush()
		if in_message > 0 then
			send("pc_blast_staggers", unpack(values, 2))

			messages = messages + 1
		end

		values = { pc.VERSION, batch.damage_source }
		in_message = 0
	end

	for i = 1, #entries do
		local entry = entries[i]
		local start = #values

		for j = 1, #entry do
			values[start + j] = entry[j]
		end

		-- VMF sends the values as one JSON string (cjson), so its length is what counts.
		if in_message > 0 and #cjson.encode(values) > MAX_MESSAGE_LENGTH then
			for j = #values, start + 1, -1 do
				values[j] = nil
			end

			flush()

			for j = 1, #entry do
				values[2 + j] = entry[j]
			end
		end

		in_message = in_message + 1
	end

	flush()

	batch.entries = {}

	return messages
end

local function blocked_action(swing)
	local set = swing.set_name and BreedActions[swing.set_name]

	return set and set.blocked and pc.tree_action(swing.breed, set.blocked) or actions_of(swing.breed).blocked
end

-- Called by Client.lua at a damage frame judged "blocked", before the answer goes out. Returns the recoil animation
-- the host should play, and where this screen shows the enemy (with /pingcomp recoil full), or nil to leave the
-- recoil to the host as before.
function reactions.choose_recoil(swing, unit)
	if pc.recoil == "off" or pc.broken or not pc.host_fresh() then
		return nil
	end

	local action = swing.action

	-- No recoil here either way: the attack has none, or the enemy is already staggered or recoiling (book_block).
	if action.no_block_stagger or predictions[unit] or dead_here(unit) or not Unit.alive(unit) or not HEALTH_ALIVE[unit] then
		return nil
	end

	local fake = fakes[unit]

	if fake and fake.stagger then
		return nil
	end

	local blocked = blocked_action(swing)
	local anims = blocked and blocked.blocked_anims
	local anim = action.blocked_anim or type(anims) == "table" and #anims > 0 and anims[math.random(1, #anims)] or nil

	if not anim then
		return nil
	end

	local position = pc.recoil == "full" and Unit.local_position(unit, 0) or nil

	return anim, position, Quaternion.yaw(Unit.local_rotation(unit, 0))
end

-- Plays the recoil chosen above, now. The host's copy comes back a ping later and is dropped.
function reactions.play_recoil(swing, unit, anim)
	local t = pc.now()

	animation_system():anim_event(unit, anim, true)
	measure_start(unit, "recoil", anim, 1, swing.breed, swing.attack_anim)
	start_prediction("recoil", swing.id, unit, swing.breed, { anim }, pc.recoil == "full", 1, RECOIL_HOLD, t)
	-- The host's copy of this recoil can outlast this screen's prediction, and a stagger that ends it goes through its
	-- leave first (leave_recoil).
	fake_for(unit, swing.breed).recoil_until = t + RECOIL_HOLD
	pc.count("client_recoil")
end

-- Every enemy animation message from the host comes here first (the hooks at the bottom). Returns true to drop it.
function reactions.host_animation(go_id, anim_id, variable_id, variable_value)
	local unit = Managers.state.unit_storage:unit(go_id)

	if not unit then
		return false
	end

	if dead_here(unit) then
		pc.count("client_dropped_after_kill")

		return true
	end

	local anim = NetworkLookup.anims[anim_id]

	note_climb(unit, go_id, anim)
	note_state(unit, go_id, anim)

	-- A gutter runner pinning this player on this screen while the host's copy still flies or lands, and a chaos spawn's
	-- own grab animation, which this screen played as it showed the grab (Disablers.lua, D67).
	if pc.disablers and pc.disablers.holds(unit, anim) then
		pc.count("client_grab_animation_held")

		return true
	end

	local prediction = predictions[unit]

	if prediction then
		if not prediction.echo_seen then
			if anim == prediction.echo[1] then
				prediction.echo_seen = true
				prediction.echo_index = 2

				pc.count("client_echo_dropped")

				return true
			end

			prediction.held = {
				anim_id = anim_id,
				variable_id = variable_id,
				variable_value = variable_value,
			}

			pc.count("client_held_back")

			return true
		end

		local expected = prediction.echo[prediction.echo_index]

		if expected and anim == expected then
			prediction.echo_index = prediction.echo_index + 1

			return true
		end

		-- The event after a stagger is the host's own pick of idle, which its enter plays straight after the stagger's
		-- animation (bt_stagger_action.lua:81), and which for a shielded enemy depends on its shield and stagger count:
		-- the shielded stormvermin picks one of three (breed_skaven_storm_vermin_with_shield.lua:749). Play the host's,
		-- still as part of the echo, whatever it is (D57 review).
		if expected and prediction.kind == "stagger" and prediction.echo_index == 2 and not (covered_breed(unit) and stagger_type_of(covered_breed(unit), anim)) then
			prediction.echo_index = 3

			animation_system():anim_event(unit, anim, true)

			return true
		end

		-- Something new from the host after the echo: it has moved the enemy on.
		finish_prediction(prediction, "the host moved on (" .. tostring(anim) .. ")")
	end

	measure_host_animation(unit, anim, variable_id, variable_value)
	track_host_animation(unit, anim)

	return false
end

-- The host switches an enemy's movement mode at the start and end of a stagger or recoil, and at the start it also
-- moves this screen's copy to where the host has it. While this screen is showing its own reaction for that enemy,
-- the mode switches but the copy stays where the reaction has taken it. Returns true if handled here.
function reactions.movement_message(unit_storage, game_object_id, animation_driven, script_driven_rotation, is_affected_by_gravity, is_on_transport)
	local unit = unit_storage:unit(game_object_id)

	if not unit then
		return false
	end

	if dead_here(unit) then
		return true
	end

	local prediction = predictions[unit]

	if not prediction then
		return false
	end

	-- The host's stagger or recoil is over (BTStaggerAction.leave and BTBlockedAction.leave), so the host has the
	-- enemy again. Before the echo this is the end of something older, and the reaction here goes on.
	if not animation_driven then
		if prediction.echo_seen then
			finish_prediction(prediction, "the host's reaction is over")

			-- Its recoil, if it was one, is over on the host too.
			local fake = fake_of(unit)

			if fake then
				fake.recoil_until = nil
			end
		end

		return false
	end

	if not prediction.moves then
		return false
	end

	local locomotion = ScriptUnit.has_extension(unit, "locomotion_system")

	if locomotion then
		locomotion:set_animation_driven(animation_driven, is_affected_by_gravity, script_driven_rotation, is_on_transport)
	end

	pc.count("client_teleport_skipped")

	return true
end

-- Returns true to drop a host message that would move an enemy this screen is moving itself, or one it has killed.
function reactions.keeps_position(unit_storage, game_object_id)
	local unit = unit_storage:unit(game_object_id)

	if not unit then
		return false
	end

	if dead_here(unit) then
		return true
	end

	local prediction = predictions[unit]

	return prediction ~= nil and prediction.moves
end

-- Returns true to drop the host's damage message for an enemy that is already dead on this screen.
function reactions.damage_message(victim_go_id)
	local unit = Managers.state.unit_storage:unit(victim_go_id)

	if unit and dead_here(unit) then
		pc.count("client_damage_after_kill")

		return true
	end

	return false
end

-- Returns true to drop the host's voice line, or the end of one, for an enemy killed on this screen. The host's copy of
-- that enemy is still alive and talking, but this screen's copy has lost its dialogue extension, which the game's
-- handlers index without a check (build 3: a client crashed on a plague monk's line 0.6 s after killing it). Any other
-- unit without a dialogue extension is dropped too, since the game's handler would crash on it the same way.
function reactions.dialogue_message(unit_extension_data, go_id, is_level_unit)
	local unit = Managers.state.network:game_object_or_level_unit(go_id, is_level_unit)

	if not unit then
		return false
	end

	if dead_here(unit) or unit_extension_data[unit] == nil then
		pc.count("client_dialogue_dropped")

		return true
	end

	return false
end

-- D63: the host's damage message for a troll reached its husk (HealthSystem.rpc_add_damage), so the host's numbers have
-- that damage now, and it comes off what this screen still adds itself, as the game does for any other enemy's
-- predicted damage (generic_health_extension.lua:372).
function reactions.troll_damaged(unit, amount)
	local record = trolls[unit]

	if record and type(amount) == "number" and record.go_id == Managers.state.unit_storage:go_id(unit) then
		record.predicted = math.max(record.predicted - amount, 0)
	end
end

-- D63: the host's numbers for a troll (ChaosTrollHealthExtension.sync_health_to_clients, chaos_troll_health_extension.lua:351).
-- Its damage starts again from nothing as it goes down and as it gets up (:213, :305), so what this screen added
-- itself is dropped at each change of phase.
function reactions.troll_synced(unit, health, set_max_health, state)
	local record = trolls[unit]

	if not record or set_max_health or state == record.state or record.go_id ~= Managers.state.unit_storage:go_id(unit) then
		return
	end

	local breed = Unit.get_data(unit, "breed")

	pc.log("client troll enemy=%s go=%s now %s (was %s): damage=%.1f of %.1f%s", breed and breed.name or "?", tostring(record.go_id), tostring(state), tostring(record.state), health.damage or 0, health.health or 0,
		record.down and string.format(", its fall shown here (down=%d)", record.down) or "")

	record.state = state
	record.predicted = 0
end

mod:network_register("pc_reaction_ack", function (sender, version, kind, id, result, reason)
	if pc.is_server() or sender ~= pc.host_peer() or version ~= pc.VERSION then
		return
	end

	-- A disabler's grab or pin this screen showed at once (D53).
	if kind == "grab" then
		if pc.disablers then
			pc.guard("client grab ack", pc.disablers.acknowledged, id, result, reason)
		end

		return
	end

	-- A vortex's catch this screen showed at once (D53, Areas.lua).
	if kind == "catch" then
		if pc.areas then
			pc.guard("client catch ack", pc.areas.acknowledged, id, result, reason)
		end

		return
	end

	local prediction = by_key[tostring(kind) .. ":" .. tostring(id)]

	if not prediction then
		-- A stagger this screen never showed (T33) or has already ended: the refusal is still logged (T29).
		if result ~= "applied" then
			pc.log("client %s=%s refused by the host: reason=%s", tostring(kind), tostring(id), tostring(reason))

			if kind == "stagger" then
				waiting_refused(id, reason)
			end
		end

		return
	end

	if result == "applied" then
		prediction.acked = true

		pc.count("client_ack_applied")
	else
		pc.count("client_ack_rejected")
		finish_prediction(prediction, "the host refused it", true, reason)
	end
end)

function reactions.update(dt)
	sweep_timer = sweep_timer - dt

	if sweep_timer > 0 then
		return
	end

	sweep_timer = SWEEP_INTERVAL

	local t = pc.now()

	for unit, record in pairs(dead) do
		if t - record.t > DEAD_MEMORY or not Unit.alive(unit) then
			dead[unit] = nil
		end
	end

	for unit in pairs(fakes) do
		if not Unit.alive(unit) or not HEALTH_ALIVE[unit] then
			fakes[unit] = nil
		end
	end

	for unit, measure in pairs(measuring) do
		if t - measure.t > MEASURE_LIMIT or not Unit.alive(unit) then
			measuring[unit] = nil
		end
	end

	for unit in pairs(last_attacks) do
		if not Unit.alive(unit) or not HEALTH_ALIVE[unit] then
			last_attacks[unit] = nil
		end
	end

	for unit in pairs(trolls) do
		if not Unit.alive(unit) or not HEALTH_ALIVE[unit] then
			trolls[unit] = nil
		end
	end

	for unit in pairs(climbs) do
		if not Unit.alive(unit) or not HEALTH_ALIVE[unit] then
			climbs[unit] = nil
		end
	end

	for unit, state in pairs(states) do
		if not Unit.alive(unit) or not HEALTH_ALIVE[unit] or state.kind == "new" and t - state.t > SPAWN_START then
			states[unit] = nil
		end
	end
end

function reactions.clear()
	measuring = {}
	last_attacks = {}
	fakes = {}
	trolls = {}
	climbs = {}
	states = {}
	predictions = {}
	by_key = {}
	dead = {}
	sweep_timer = 0
end

-- The host's animation messages for enemies. Echoes and held-back changes are dropped; everything else goes on to the
-- swing bookkeeping in Client.lua and to the game. These are mod:hooks, so everything except the original call runs
-- through pc.guard.
mod:hook("AnimationSystem", "rpc_anim_event", function (func, self, channel_id, anim_id, go_id)
	if self.is_server or pc.broken then
		return func(self, channel_id, anim_id, go_id)
	end

	local ok, drop = pc.guard("client animation message", reactions.host_animation, go_id, anim_id)

	if ok and drop then
		return
	end

	if pc.client.has_open_swings() then
		pc.guard("client swing animation", pc.client.animation_changed, go_id, anim_id)
	end

	-- A warpfire thrower's jet ends with its shooting (Areas.lua), and an archer's aim at this player with its node
	-- (Shots.lua).
	if pc.areas and pc.areas.has_jets() then
		pc.guard("client jet animation", pc.areas.animation_changed, go_id, anim_id)
	end

	if pc.shots and pc.shots.has_turning() then
		pc.guard("client shooter animation", pc.shots.animation_changed, go_id, anim_id)
	end

	-- Build 6.1: a troll's vomit ends with its node (BossAreas.lua).
	if pc.boss_areas and pc.boss_areas.has_vomits() then
		pc.guard("client vomit animation", pc.boss_areas.animation_changed, go_id, anim_id)
	end

	return func(self, channel_id, anim_id, go_id)
end)

mod:hook("AnimationSystem", "rpc_anim_event_variable_float", function (func, self, channel_id, anim_id, go_id, variable_id, variable_value)
	if self.is_server or pc.broken then
		return func(self, channel_id, anim_id, go_id, variable_id, variable_value)
	end

	local ok, drop = pc.guard("client animation message", reactions.host_animation, go_id, anim_id, variable_id, variable_value)

	if ok and drop then
		return
	end

	if pc.client.has_open_swings() then
		pc.guard("client swing animation", pc.client.animation_changed, go_id, anim_id)
	end

	if pc.areas and pc.areas.has_jets() then
		pc.guard("client jet animation", pc.areas.animation_changed, go_id, anim_id)
	end

	if pc.shots and pc.shots.has_turning() then
		pc.guard("client shooter animation", pc.shots.animation_changed, go_id, anim_id)
	end

	if pc.boss_areas and pc.boss_areas.has_vomits() then
		pc.guard("client vomit animation", pc.boss_areas.animation_changed, go_id, anim_id)
	end

	return func(self, channel_id, anim_id, go_id, variable_id, variable_value)
end)

mod:hook("LocomotionSystem", "rpc_set_animation_driven_movement", function (func, self, channel_id, game_object_id, animation_driven, script_driven_rotation, is_affected_by_gravity, is_on_transport, position, rotation)
	if not self.is_server and not pc.broken and (next(predictions) ~= nil or next(dead) ~= nil) then
		local ok, handled = pc.guard("client movement message", reactions.movement_message, self.unit_storage, game_object_id, animation_driven, script_driven_rotation, is_affected_by_gravity, is_on_transport)

		if ok and handled then
			return
		end
	end

	return func(self, channel_id, game_object_id, animation_driven, script_driven_rotation, is_affected_by_gravity, is_on_transport, position, rotation)
end)

local function leave_projectile(...)
	inside_projectile = false

	return ...
end

-- The game's projectile code records the expected damage of a hit on this client before it sends the hit, so while it
-- runs, damage() must not record it again.
mod:hook("PlayerProjectileUnitExtension", "hit_enemy_damage", function (func, self, ...)
	inside_projectile = not self._is_server

	return leave_projectile(func(self, ...))
end)

mod:hook_safe("AIInventorySystem", "rpc_ai_drop_single_item", function (self, channel_id, unit_id, item_inventory_index, item_drop_reason_id)
	if not self.is_server and not pc.broken then
		pc.guard("client shield drop", reactions.item_dropped, unit_id, item_drop_reason_id)
	end
end)

-- A ratling gunner starts and stops firing (reactions.shooting).
mod:hook_safe("WeaponSystem", "rpc_ai_weapon_shoot_start", function (self, channel_id, owner_unit_id, shoot_time)
	if not pc.is_server() and not pc.broken then
		pc.guard("client shooting", reactions.shooting, owner_unit_id, true)
	end
end)

mod:hook_safe("WeaponSystem", "rpc_ai_weapon_shoot_end", function (self, channel_id, owner_unit_id)
	if not pc.is_server() and not pc.broken then
		pc.guard("client shooting", reactions.shooting, owner_unit_id, false)
	end
end)

-- T33: a new copy of an enemy, or one used again, and the teleport that ends its spawn or a pinning gutter runner's
-- fall (reactions.appeared and reactions.teleported). Husk extensions exist only on clients.
mod:hook_safe("AiHuskBaseExtension", "init", function (self, extension_init_context, unit, extension_init_data)
	if not pc.broken and not pc.is_server() then
		pc.guard("client enemy appeared", reactions.appeared, unit)
	end
end)

mod:hook_safe("AiHuskBaseExtension", "unfreeze", function (self, unit, data)
	if not pc.broken and not pc.is_server() then
		pc.guard("client enemy appeared", reactions.appeared, unit)
	end
end)

mod:hook_safe("LocomotionSystem", "rpc_teleport_unit_to", function (self, channel_id, game_object_id, position, rotation)
	if not self.is_server and not pc.broken then
		pc.guard("client spawn teleport", reactions.teleported, game_object_id)
	end
end)

-- The bounds the host puts round a climbing enemy (reactions.constrained).
mod:hook_safe("LocomotionSystem", "rpc_constrain_ai", function (self, channel_id, game_object_id, constrain)
	if not self.is_server and not pc.broken then
		pc.guard("client climb", reactions.constrained, game_object_id, constrain)
	end
end)

mod:hook("LocomotionSystem", "rpc_teleport_unit_with_yaw_rotation", function (func, self, channel_id, game_object_id, position, yaw)
	if not self.is_server and not pc.broken and (next(predictions) ~= nil or next(dead) ~= nil) then
		local ok, keep = pc.guard("client teleport message", reactions.keeps_position, self.unit_storage, game_object_id)

		if ok and keep then
			pc.count("client_teleport_skipped")

			return
		end
	end

	return func(self, channel_id, game_object_id, position, yaw)
end)

-- The host's voice lines for enemies (DialogueSystem.rpc_play_dialogue_event and rpc_interrupt_dialogue_event). The
-- third dialogue message, rpc_trigger_dialogue_event, only ever goes from a client to the host, so it isn't hooked.
mod:hook("DialogueSystem", "rpc_play_dialogue_event", function (func, self, channel_id, go_id, is_level_unit, ...)
	if not self._is_server and not pc.broken then
		local ok, drop = pc.guard("client dialogue message", reactions.dialogue_message, self._unit_extension_data, go_id, is_level_unit)

		if ok and drop then
			return
		end
	end

	return func(self, channel_id, go_id, is_level_unit, ...)
end)

mod:hook("DialogueSystem", "rpc_interrupt_dialogue_event", function (func, self, channel_id, go_id, is_level_unit, ...)
	if not self._is_server and not pc.broken then
		local ok, drop = pc.guard("client dialogue message", reactions.dialogue_message, self._unit_extension_data, go_id, is_level_unit)

		if ok and drop then
			return
		end
	end

	return func(self, channel_id, go_id, is_level_unit, ...)
end)

-- D63: a troll's husk only exists on clients. Every damage message the host sends for it ends here
-- (HealthSystem.rpc_add_damage, health_system.lua:368), and so does every sync of its numbers (rpc_sync_damage_taken,
-- :602). Only trolls this player has hit are followed.
mod:hook_safe("ChaosTrollHuskHealthExtension", "add_damage", function (self, attacker_unit, damage_amount)
	if not pc.broken and trolls[self.unit] then
		pc.guard("client troll damage", reactions.troll_damaged, self.unit, damage_amount)
	end
end)

mod:hook_safe("ChaosTrollHuskHealthExtension", "sync_damage_taken", function (self, damage, set_max_health, state)
	if not pc.broken and trolls[self.unit] then
		pc.guard("client troll sync", reactions.troll_synced, self.unit, self, set_max_health, state)
	end
end)
