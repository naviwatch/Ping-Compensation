local mod = get_mod("Ping Compensation")
local pc = mod.pc

-- Host side. The host still runs every enemy. For a swing aimed at a remote player who runs this mod it:
--   1. announces the swing to that player when the attack starts,
--   2. skips its own hit test when its copy of the swing reaches the damage frame,
--   3. books whatever the player's client answers: damage for a hit, the block for a block, nothing for a miss.
-- Families: A, single swings (BTAttackAction); B, frenzy combo steps (BTComboAttackAction); C, elites' sweeps and
-- overheads (BTStormVerminAttackAction), which reach every modded player near their box; D, elites' shoves
-- (BTStormVerminPushAction); F, disablers (D52): the packmaster's hook (BTPackMasterAttackAction), the leech's grab
-- (BTCorruptorGrabAction) and the gutter runner's pounce (BTCrazyJumpAction), which reaches every modded player; E,
-- monsters' and lords' attacks (build 6, D61), which reach every modded player: overlap sweeps (BTMeleeOverlapAttackAction),
-- slams (BTMeleeSlamAction), and from part (b) the charges (BTChargeAttackAction), the lords' attacks
-- (BTChampionAttackAction), the rat ogre's jump slam (BTJumpSlamImpactAction) and the exalted champion's axe
-- (BTThrowWeaponAction).
-- Bots, the host's own hero and players without the mod never get a record here, so they stay vanilla.

local host = {
	suppress = nil, -- the swing whose vanilla hit test is being skipped right now
	box_skip = nil, -- family C: the player units the next box overlap leaves out, during an elite's damage frame
	leap_skip = nil, -- family F: the player units the next leap overlap leaves out, during a gutter runner's leap
	-- Family E: while a monster's overlap test or slam runs, { filter, units, dropped, ... }: every overlap with that
	-- filter (its 13th argument) leaves those player units out, and notes the ones it dropped.
	overlap_skip = nil,
	-- Family E, the jump slam: while its landing's catapult runs, { units, group }: those player units are left out.
	jump_skip = nil,
	-- Build 6.1, an enemy blast: while DamageUtils.create_explosion runs, { filter, units, dropped }: its one overlap with
	-- that filter (its 9th argument) leaves those player units out (EnemyBlasts.lua).
	blast_skip = nil,
	booking = false, -- true while the host books what a client reported, so the damage-alone log leaves it out (D56)
}

pc.host = host

local MAX_FRAMES = 8
local MAX_DIRECTION_LENGTH = 16
local MAX_ANIMATION_LENGTH = 64
local RESULTS = {
	hit = true,
	blocked = true,
	miss = true,
	cut = true,
	unjudged = true,
	shield = true, -- family E: a shield's ranged block, after which only the push follows
	pushed = true, -- family E: pushed aside or catapulted without a hit (build 6's charges and jump slam)
}

local peers = {} -- peer id -> { t = main-clock time of that client's last hello, attacks = its /pingcomp attacks switch }
local mismatched = {} -- peer id -> true once we've said their build differs
local swings = {} -- swing id -> record
local by_attacker = {} -- enemy unit -> its newest record of families A, B and D
local boxes = {} -- enemy unit -> its newest family C attack: { action, blackboard, swings = { one per modded player } }
local leaps = {} -- gutter runner unit -> its newest leap (family F): { blackboard, jump_data, swings = { one per modded player } }
local overlaps = {} -- enemy unit -> its newest family E attack, overlap or slam: { kind, action, attack, swings, by_target, ... }
local push_hidden = nil -- family E: { side, units } while an overlap attack's push aside runs without the modded players
local action_sets = {} -- action table -> name of the BreedActions set it lives in, or false
-- BreedActions as it was when the mod loaded. A mutator that ends can put a copy of the whole table in its place
-- (MutatorUtils.restore_breed_and_action_settings, mutator_utils.lua:108: the Chaos Wastes curse of the skulking
-- sorcerer, the elite specials), and the behaviour trees, which the enemies run from, keep the tables they had. Without
-- this no attack first seen after that could be announced until the game restarts.
local first_sets = {}

for set_name, set in pairs(rawget(_G, "BreedActions") or {}) do
	first_sets[set_name] = set
end

local next_id = 0

local function peer_is_fresh(peer)
	local record = peers[peer]

	return record ~= nil and pc.clock() - record.t <= pc.PEER_EXPIRY
end

-- Whether that player's client decides what their hits do to the enemies in pc.REACTION_BREEDS (D26 to D29). Their
-- client makes the same check from the host's replies, so both sides agree on who decides. From build 6.2 (D72), with
-- breed_name: whether it decides its hits on that enemy type, since after a round copied this host's enemy data to it,
-- an enemy type the round couldn't copy stays here; without: whether it decides its hits on any.
function host.peer_decides_attacks(peer, breed_name)
	if not peer_is_fresh(peer) or peers[peer].attacks ~= true then
		return false
	end

	return peers[peer].matched == true or pc.compat.host_partial(peer, breed_name)
end

-- The peer whose own screen judges what reaches this player unit, if any: a remote human player whose client has said
-- hello in the last pc.PEER_EXPIRY seconds. Families G and H (Shots.lua, Areas.lua) leave such players out of the
-- host's own tests, as the other families do.
function host.client_judges(unit)
	local owner = unit and Managers.player:unit_owner(unit)
	local peer = owner and owner.remote and not owner.bot_player and owner.peer_id

	return peer and peer_is_fresh(peer) and peer or nil
end

-- The enemy's damage against this target is scaled down by how many enemies surround the target. Only the host has
-- the slot data, so the client gets the number for its HP estimate (D11).
local function damage_scale(action, target)
	local diminishing = action.diminishing_damage
	local slot_extension = ScriptUnit.has_extension(target, "ai_slot_system")

	if not diminishing or not slot_extension or not slot_extension.has_slots_attached then
		return 1
	end

	local slots = slot_extension.delayed_num_occupied_slots
	local entry = slots and slots > 0 and diminishing[math.min(slots, 9)]

	return entry and entry.damage or 1
end

-- An enemy's attack table doesn't always live under its own breed name: a stormvermin commander, for one, uses the
-- plain stormvermin's set. The client needs the set's name to find the same table in its own copy of the data.
local function action_set_name(action, breed)
	local cached = action_sets[action]

	if cached ~= nil then
		return cached or nil
	end

	local name = action.name
	local found = false
	local own = name and BreedActions[breed.name]
	local first = name and first_sets[breed.name]

	if own and own[name] == action or first and first[name] == action then
		found = breed.name
	elseif name then
		for _, sets in ipairs({ BreedActions, first_sets }) do
			for set_name, set in pairs(sets) do
				if not found and set[name] == action then
					found = set_name
				end
			end
		end
	end

	action_sets[action] = found

	return found or nil
end

-- Whether the enemy is still in the combo step this swing announced (family B). The same step name can come round
-- again in a later combo, so its start time tells them apart.
local function in_combo_step(swing, blackboard)
	local combo = blackboard and blackboard.combo_attack_data

	return combo ~= nil and blackboard.active_node == BTComboAttackAction and blackboard.action == swing.action and combo.current_attack_name == swing.step_name
		and combo.attack_start_time == swing.step_start_t and combo.attacking_target == swing.target
end

-- One swing aimed at, or reaching, one modded player.
local function new_swing(unit, blackboard, family, action, breed, target, peer, attacker_go_id, set_name, attack_anim, t, step, step_name)
	local combo = blackboard.combo_attack_data

	next_id = next_id + 1

	local swing = {
		id = next_id,
		peer = peer,
		family = family,
		attacker = unit,
		attacker_go_id = attacker_go_id,
		target = target,
		action = action,
		set_name = set_name,
		step = step, -- family B: the combo step, which has its own damage, block cost and follow-ups
		step_name = step_name,
		attack_anim = attack_anim, -- for the log lines of the recoil that a block of it causes
		step_start_t = combo and step and combo.attack_start_time or nil,
		damage = pc.attack_damage(action, step),
		blackboard = blackboard,
		breed_name = breed.name,
		start_t = t,
		expires = t + pc.SWING_LIFETIME,
		frames = 0, -- damage frames the host's own copy has reached
		frame_t = {},
		would = {}, -- what the host would have judged at each of those frames, for the debug log
		answers = {}, -- the client's answer per damage frame
		answered = false,
		host_judged = false,
	}

	swings[swing.id] = swing

	return swing
end

-- aimed: whether the swing's player is the one the enemy attacks, whose screen turns the enemy. Families C, E and the
-- pounce of F also reach players they aren't aimed at. The last value is a family E overlap attack's place in its
-- action's attacks, negative in its running_attacks, and 0 otherwise.
local function send_begin(swing, blackboard, aimed)
	local action = swing.action
	local box_up, box_down, box_flat = 0, 0, 0

	if action.use_box_range then
		box_up = blackboard.attack_range_up or 0
		box_down = blackboard.attack_range_down or 0
		box_flat = blackboard.attack_range_flat or 0
	end

	local ok, scale = pcall(damage_scale, action, swing.target)

	pc.count("host_announced")

	if swing.family ~= "A" then
		pc.count("host_announced_" .. swing.family)
	end

	mod:network_send("pc_swing_begin", swing.peer, pc.VERSION, swing.id, swing.attacker_go_id, swing.family, swing.set_name, action.name, swing.attack_anim, box_up, box_down, box_flat, pc.finite(ok and scale or 1, 3), swing.step_name or "", aimed and true or false, swing.attack_index or 0)
end

-- Runs once per attack, on the host: after BTAttackAction.enter for family A, after every
-- BTComboAttackAction._start_attack for family B, whose combos announce each step as its own swing, and after
-- BTStormVerminPushAction.enter for family D, an elite's shove.
local function announce(unit, blackboard, family, step_name)
	local action = blackboard.action
	local breed = blackboard.breed
	local combo = blackboard.combo_attack_data
	local attack_anim = blackboard.attack_anim
	local target, step

	if family == "B" then
		step = action and action.combo_attacks and action.combo_attacks[step_name]
		target = combo and combo.attacking_target

		if not step or not combo or combo.current_attack_name ~= step_name then
			return
		end
	else
		target = blackboard.attacking_target
	end

	-- A shove plays its animation without writing it to the blackboard; the host noted it as it played (D47).
	if family == "D" then
		attack_anim = pc.host_reactions.last_attack_anim(unit)
	end

	-- The vanilla damage frame does nothing without action.damage. A lord's shove counts too (build 6): no boss runs
	-- families A and B.
	if not target or not action or not action.damage or not breed or not attack_anim then
		return
	end

	local owner = Managers.player:unit_owner(target)
	local peer = owner and owner.remote and not owner.bot_player and owner.peer_id

	if not peer or not peer_is_fresh(peer) then
		return
	end

	local attacker_go_id = pc.network():unit_game_object_id(unit)
	local set_name = action_set_name(action, breed)

	if not attacker_go_id or not set_name then
		return
	end

	local swing = new_swing(unit, blackboard, family, action, breed, target, peer, attacker_go_id, set_name, attack_anim, pc.now(), step, step_name)

	by_attacker[unit] = swing

	send_begin(swing, blackboard, true)
end

-- Family C (D49, D50): an elite's sweep or overhead hits every player in a box in front of the enemy at its damage
-- frame (BTStormVerminAttackAction.anim_cb_damage, bt_storm_vermin_attack_action.lua:374). Every modded player gets a
-- swing of their own when the attack starts, wherever they are, and their own screen judges whether the box reaches
-- them (a far-off player's answer is a miss). So the host never judges a modded player's part in a sweep: its own box
-- test leaves them all out (the PhysicsWorld.immediate_overlap hook) and still hits bots, the host's own hero and
-- players without the mod. Runs after BTStormVerminAttackAction.enter.
local function announce_box(unit, blackboard)
	local action = blackboard.action
	local breed = blackboard.breed
	local attack_anim = pc.host_reactions.last_attack_anim(unit)

	boxes[unit] = nil

	-- The game's damage frame reaches the node only with action.damage (animation_callback_templates.lua:141). The
	-- lords' sweeps (the exalted champions', the Drachenfels sorcerer's while downed) and the shadow lieutenant's count
	-- too, from build 6.
	if not action or not action.damage or not breed or not attack_anim or blackboard.attacking_target_is_ai_breed then
		return
	end

	local attacker_go_id = pc.network():unit_game_object_id(unit)
	local set_name = action_set_name(action, breed)

	if not attacker_go_id or not set_name then
		return
	end

	local aimed_at = blackboard.attacking_target
	local group = {
		action = action,
		blackboard = blackboard,
		swings = {},
	}
	local t = pc.now()

	for _, player in pairs(Managers.player:human_players()) do
		local peer = player.remote and not player.bot_player and player.peer_id
		local player_unit = player.player_unit

		if peer and peer_is_fresh(peer) and player_unit and Unit.alive(player_unit) then
			local swing = new_swing(unit, blackboard, "C", action, breed, player_unit, peer, attacker_go_id, set_name, attack_anim, t)

			swing.group = group
			swing.aimed = player_unit == aimed_at
			group.swings[#group.swings + 1] = swing

			send_begin(swing, blackboard, swing.aimed)
		end
	end

	if #group.swings > 0 then
		boxes[unit] = group
	end
end

-- Family F: who the disabler is after, as each node records it in enter.
local function disabler_target(blackboard, kind)
	if kind == "hook" then
		return blackboard.drag_target_unit
	elseif kind == "grab" then
		return blackboard.corruptor_target
	end

	return blackboard.jump_data and blackboard.jump_data.target_unit
end

-- Family F (D52): a disabler's hook, grab or pounce, announced after the node's enter. The hook and the grab go to
-- their target, whose own screen judges them. A pounce goes to every modded player, because the sphere round the
-- gutter runner's neck catches whichever player it flies into (bt_crazy_jump_action.lua:415), aimed only for its
-- target, whose screen also judges the snap of its last 2.7 m.
local function announce_disabler(unit, blackboard, kind)
	local action = blackboard.action
	local breed = blackboard.breed
	local target = disabler_target(blackboard, kind)

	if kind == "pounce" then
		leaps[unit] = nil
	end

	-- No boss runs these nodes, so build 6's lifting of the boss filter changes nothing here.
	if not action or not breed or not target then
		return
	end

	local attacker_go_id = pc.network():unit_game_object_id(unit)
	local set_name = action_set_name(action, breed)

	if not attacker_go_id or not set_name then
		return
	end

	local t = pc.now()
	local attack_anim = type(action.attack_anim) == "string" and action.attack_anim or kind

	if kind ~= "pounce" then
		local owner = Managers.player:unit_owner(target)
		local peer = owner and owner.remote and not owner.bot_player and owner.peer_id

		if not peer or not peer_is_fresh(peer) then
			return
		end

		local swing = new_swing(unit, blackboard, "F", action, breed, target, peer, attacker_go_id, set_name, attack_anim, t, nil, kind)

		swing.kind = kind
		by_attacker[unit] = swing

		send_begin(swing, blackboard, true)

		return
	end

	local group = {
		blackboard = blackboard,
		jump_data = blackboard.jump_data,
		target = target,
		swings = {},
		by_target = {},
	}

	for _, player in pairs(Managers.player:human_players()) do
		local peer = player.remote and not player.bot_player and player.peer_id
		local player_unit = player.player_unit

		if peer and peer_is_fresh(peer) and player_unit and Unit.alive(player_unit) then
			local swing = new_swing(unit, blackboard, "F", action, breed, player_unit, peer, attacker_go_id, set_name, attack_anim, t, nil, kind)

			swing.kind = kind
			swing.group = group
			swing.aimed = player_unit == target
			group.swings[#group.swings + 1] = swing
			group.by_target[player_unit] = swing

			send_begin(swing, blackboard, swing.aimed)
		end
	end

	if #group.swings == 0 then
		return
	end

	leaps[unit] = group

	-- In its last 2.7 m the host's leap would also catch its target in a wider zone than the sphere, the snap
	-- (bt_crazy_jump_action.lua:177), from where the host sees them. A modded target's own screen judges that, so the
	-- host's copy never snaps at them.
	if group.by_target[target] then
		group.jump_data.snap_failed = true
	end
end

-- Family E (build 6, D61): an overlap attack's place in its action's attacks, negative in its running_attacks, so a
-- client finds the same attack table in its own copy of the data. Nil if it is in neither.
local function attack_index_of(action, attack)
	if type(action) ~= "table" or type(attack) ~= "table" then
		return nil
	end

	if type(action.attacks) == "table" then
		for i = 1, #action.attacks do
			if action.attacks[i] == attack then
				return i
			end
		end
	end

	if type(action.running_attacks) == "table" then
		for i = 1, #action.running_attacks do
			if action.running_attacks[i] == attack then
				return -i
			end
		end
	end

	return nil
end

-- Family E: whether the overlap attack this enemy has just started can be announced. Its _init_attack pushes players
-- aside before the announcement goes out (bt_melee_overlap_attack_action.lua:275), and the push hook asks this.
local function overlap_announceable(unit, blackboard)
	local action = blackboard.action
	local breed = blackboard.breed

	return type(action) == "table" and action.damage ~= nil and breed ~= nil and type(blackboard.chosen_attack_anim) == "string"
		and attack_index_of(action, blackboard.attack) ~= nil and action_set_name(action, breed) ~= nil and pc.network():unit_game_object_id(unit) ~= nil
end

-- Family E, part (b): the node of each new kind. Looked up when used, not as the file loads.
local function e_node(kind)
	if kind == "charge" then
		return BTChargeAttackAction
	elseif kind == "champion" then
		return BTChampionAttackAction
	elseif kind == "jump" then
		return BTJumpSlamImpactAction
	elseif kind == "axe" then
		return BTThrowWeaponAction
	end

	return nil
end

-- Family E, part (b): the table each new kind's node makes as an attack starts and clears as it leaves, which tells
-- one attack from the next of the same action: a charge's and a throw's hit_units (bt_charge_attack_action.lua:71 and
-- :165, bt_throw_weapon_action.lua:34 and :70), a lord's attack_rotation (bt_champion_attack_action.lua:89 and :278),
-- the jump slam's jump_slam_data (bt_prepare_jump_slam_action.lua:16, bt_jump_slam_impact_action.lua:31).
local function e_token(kind, blackboard)
	if kind == "charge" or kind == "axe" then
		return blackboard.hit_units
	elseif kind == "champion" then
		return blackboard.attack_rotation
	elseif kind == "jump" then
		return blackboard.jump_slam_data
	end

	return nil
end

-- Family E (D61): a monster's or lord's attack that can reach several players goes to every modded player it is an
-- enemy of, wherever they are, each as a swing of their own, aimed for its target (blackboard.attacking_target, unless
-- aimed_at says), whose screen turns the enemy. The Necromancer's skeletons attack enemies only, and their charge too
-- (pet_skeleton_behavior.lua:388), so they never send one. Returns the attack's group, or nil.
local function announce_monster(unit, blackboard, kind, attack, attack_anim, attack_index, t, aimed_at)
	local action = blackboard.action
	local breed = blackboard.breed

	-- Every node deals action.damage (bt_melee_overlap_attack_action.lua:658, bt_melee_slam_action.lua:195,
	-- bt_charge_attack_action.lua:560, bt_champion_attack_action.lua:845, bt_throw_weapon_action.lua:327), and the
	-- game's damage frame reaches them only with it (animation_callback_templates.lua:141).
	if type(action) ~= "table" or not action.damage or not breed or type(attack_anim) ~= "string" then
		return nil
	end

	local attacker_go_id = pc.network():unit_game_object_id(unit)
	local set_name = action_set_name(action, breed)

	if not attacker_go_id or not set_name then
		return nil
	end

	aimed_at = aimed_at or blackboard.attacking_target

	local side_manager = Managers.state.side
	local group = {
		kind = kind,
		action = action,
		attack = attack,
		blackboard = blackboard,
		started_t = blackboard.attack_started_at_t,
		token = e_token(kind, blackboard), -- part (b)'s kinds: this attack's own table
		swings = {},
		by_target = {},
		box_frames = 0, -- damage frames of the host's copy so far
		grab = pc.GRAB_ATTACKS[action.name] == true, -- the chaos spawn's grab (D67)
	}

	for _, player in pairs(Managers.player:human_players()) do
		local peer = player.remote and not player.bot_player and player.peer_id
		local player_unit = player.player_unit

		if peer and peer_is_fresh(peer) and player_unit and Unit.alive(player_unit) and side_manager:is_enemy(unit, player_unit) then
			local swing = new_swing(unit, blackboard, "E", action, breed, player_unit, peer, attacker_go_id, set_name, attack_anim, t, nil, kind)

			swing.kind = kind
			swing.group = group
			swing.attack = attack
			swing.attack_index = attack_index
			swing.aimed = player_unit == aimed_at
			group.swings[#group.swings + 1] = swing
			group.by_target[player_unit] = swing

			pc.count("host_announced_E_" .. kind)
			send_begin(swing, blackboard, swing.aimed)
		end
	end

	if #group.swings == 0 then
		return nil
	end

	return group
end

-- Family E1, called after BTMeleeOverlapAttackAction._init_attack (bt_melee_overlap_attack_action.lua:104), which
-- starts each attack, and each step of a combo (_attack_finished, :392), each its own swing as family B's are. It
-- returns without starting one after a combo's last step (:105), which leaves attack_started_at_t as it was.
function host.announce_overlap(unit, blackboard, t)
	overlaps[unit] = nil

	if blackboard.attack_started_at_t ~= t or blackboard.active_node ~= BTMeleeOverlapAttackAction then
		return
	end

	local attack = blackboard.attack
	local attack_anim = blackboard.chosen_attack_anim
	local index = attack_index_of(blackboard.action, attack)

	if not index then
		return
	end

	local group = announce_monster(unit, blackboard, "overlap", attack, attack_anim, index, t)

	if not group then
		return
	end

	-- An arm or weapon box on every frame of a window (:598) is the swing's first frame; the box in front at each
	-- damage frame (:722) comes after it.
	local window = type(attack.continious_overlap) == "table" and attack.continious_overlap[attack_anim]
	local data = blackboard.continous_overlap_data

	-- window is false, not nil, for an attack without any (the and above), so it is tested by its type.
	group.window = type(window) == "table"
	group.window_units = group.window and data and data.hit_units or nil
	overlaps[unit] = group
end

-- Family E2, called after BTMeleeSlamAction.enter (bt_melee_slam_action.lua:21). The slam plays its animation without
-- writing it to the blackboard (:60); the host noted it as it played (D47).
function host.announce_slam(unit, blackboard, t)
	overlaps[unit] = nil

	local attack_anim = pc.host_reactions.last_attack_anim(unit) or "slam"

	overlaps[unit] = announce_monster(unit, blackboard, "slam", nil, attack_anim, 0, t)
end

-- The first entry of a field that names one animation or a list of them to pick from.
local function first_anim(anims)
	if type(anims) == "table" then
		anims = anims[1]
	end

	return type(anims) == "string" and anims or nil
end

-- Family E3, called after BTChargeAttackAction.enter (bt_charge_attack_action.lua:23): the bestigor's and the
-- minotaur's charges, both the same way (D65). The run is the host's (question 2 of the build 6 notes, D69): every
-- screen judges its own player against its copy as the host moves it.
function host.announce_charge(unit, blackboard, t)
	overlaps[unit] = nil

	if blackboard.active_node ~= BTChargeAttackAction or type(blackboard.hit_units) ~= "table" or type(blackboard.action) ~= "table" then
		return
	end

	overlaps[unit] = announce_monster(unit, blackboard, "charge", nil, first_anim(blackboard.action.start_animation) or "charge_start", 0, t)
end

local enter_hits = {} -- lord unit -> { would = { [player unit] = verdict }, t } for the hit of an attack inside its enter

-- Family E4, called after BTChampionAttackAction.enter (bt_champion_attack_action.lua:21), with the attack's first
-- animation. From build 6.1 (D70 question 4), an attack without one, which hit inside enter before anything could be
-- announced (:82), the Drachenfels sorcerer's death_explosion: its hit left the modded players out (champion_enter_hit),
-- and its swings go out with an empty animation, which tells their screens to judge it at once, as its frame 1.
function host.announce_champion(unit, blackboard, t)
	overlaps[unit] = nil

	local action = blackboard.action
	local enter_hit = enter_hits[unit]

	enter_hits[unit] = nil

	if type(action) ~= "table" or blackboard.active_node ~= BTChampionAttackAction or not blackboard.attack_rotation then
		return
	end

	local sequence = type(action.attack_sequence) == "table" and action.attack_sequence[1]
	local attack_anim = first_anim(type(sequence) == "table" and sequence.attack_anim or action.attack_anim)

	if attack_anim then
		if not blackboard.attack_finished then
			overlaps[unit] = announce_monster(unit, blackboard, "champion", nil, attack_anim, 0, t)
		end

		return
	elseif action.attack_sequence then
		return
	end

	local group = announce_monster(unit, blackboard, "champion", nil, "", 0, t)

	overlaps[unit] = group

	for i = 1, group and #group.swings or 0 do
		local swing = group.swings[i]

		swing.frames = 1
		swing.frame_t[1] = enter_hit and enter_hit.t or t
		swing.would[1] = enter_hit and enter_hit.would[swing.target] or "miss"
	end
end

-- Family E, called after BTJumpSlamImpactAction.enter (bt_jump_slam_impact_action.lua:16): the rat ogre's jump slam
-- lands. Its flight was the host's, aimed where it saw its target, as a gutter runner's leap is (T17).
function host.announce_jump(unit, blackboard, t)
	overlaps[unit] = nil

	if blackboard.active_node == BTJumpSlamImpactAction and type(blackboard.jump_slam_data) == "table" then
		overlaps[unit] = announce_monster(unit, blackboard, "jump", nil, "attack_jump_land", 0, t)
	end
end

-- Family E, called after BTThrowWeaponAction.enter (bt_throw_weapon_action.lua:13): the exalted champion's axe (D68),
-- aimed for its target_unit, which it turns to until the throw. The axe flies where the host's champion faced.
function host.announce_axe(unit, blackboard, t)
	overlaps[unit] = nil

	local action = blackboard.action

	if blackboard.active_node ~= BTThrowWeaponAction or type(blackboard.hit_units) ~= "table" or type(action) ~= "table" then
		return
	end

	overlaps[unit] = announce_monster(unit, blackboard, "axe", nil, first_anim(action.throw_animation) or "throw_weapon", 0, t, blackboard.target_unit)
end

-- Family E at a frame of the host's copy: notes the frame on each player's swing and returns the players whose own
-- screens judge it, or nil to leave the whole frame to vanilla. A player whose client has gone quiet is the host's to
-- judge again, as for family C. new_frame is false on a window's later frames, which belong to its first.
local function monster_frame(group, frame, new_frame, t)
	local skip = nil

	for i = 1, #group.swings do
		local swing = group.swings[i]

		if not swing.host_judged and frame <= MAX_FRAMES then
			if peer_is_fresh(swing.peer) then
				if new_frame then
					swing.frames = math.max(swing.frames, frame)
					swing.frame_t[frame] = t
					swing.would[frame] = "miss"
					swing.expires = math.max(swing.expires, t + pc.SWING_LIFETIME)
				end

				skip = skip or {}
				skip[swing.target] = true
			else
				swing.host_judged = true

				pc.count("host_judged_quiet_client")
			end
		end
	end

	return skip
end

-- Family E1, called around BTMeleeOverlapAttackAction.overlap_checks (bt_melee_overlap_attack_action.lua:890): at each
-- damage frame of the host's copy (the box in front, :754) and on every frame of a window (the arm or weapon, :878),
-- whose hit_units is the window's own. Returns the scope for the overlap hook below, or nil.
function host.overlap_frame(unit, blackboard, attack, hit_units)
	local group = overlaps[unit]

	if not group or group.kind ~= "overlap" or blackboard ~= group.blackboard or blackboard.active_node ~= BTMeleeOverlapAttackAction
		or blackboard.attack ~= group.attack or attack ~= group.attack or blackboard.attack_started_at_t ~= group.started_t then
		return nil
	end

	local frame, new_frame

	if group.window and hit_units == group.window_units then
		frame, new_frame = 1, not group.window_started
		group.window_started = true
	else
		group.box_frames = group.box_frames + 1
		frame, new_frame = group.box_frames + (group.window and 1 or 0), true
	end

	local skip = monster_frame(group, frame, new_frame, pc.now())

	if not skip then
		return nil
	end

	return {
		filter = attack.hit_only_players and "filter_player_hit_box_check" or "filter_player_and_enemy_hit_box_check",
		units = skip,
		dropped = {},
		group = group,
		frame = frame,
		unit = unit,
	}
end

-- Family E2, called around BTMeleeSlamAction.anim_cb_damage (bt_melee_slam_action.lua:140), once per slam.
function host.slam_frame(unit, blackboard)
	local group = overlaps[unit]

	if not group or group.kind ~= "slam" or blackboard ~= group.blackboard or blackboard.active_node ~= BTMeleeSlamAction or blackboard.action ~= group.action
		or blackboard.attack_started_at_t ~= group.started_t or blackboard.is_illusion then
		return nil
	end

	group.box_frames = group.box_frames + 1

	local frame = group.box_frames
	local skip = monster_frame(group, frame, true, pc.now())

	if not skip then
		return nil
	end

	return {
		filter = "filter_rat_ogre_melee_slam",
		units = skip,
		dropped = {},
		group = group,
		frame = frame,
		unit = unit,
	}
end

-- Family E: whether the host sees this player blocking this enemy now, as DamageUtils.check_block would decide it
-- (damage_utils.lua:2697), for host_would: "blocked" or "hit". Nothing here has side effects.
local function block_would(unit, target)
	local status = Unit.alive(target) and ScriptUnit.has_extension(target, "status_system")

	if not status then
		return "miss"
	end

	local buff_extension = ScriptUnit.has_extension(target, "buff_system")

	if status:is_blocking() and status:can_block(unit) and not (buff_extension and buff_extension:has_buff_perk("invulnerable")) then
		return "blocked"
	end

	return "hit"
end

-- Family E: what the node would have done at this frame for a modded player its overlap found, for the debug log:
-- the slam's dodge (bt_melee_slam_action.lua:173), an overlap attack passing over a player behind it
-- (bt_melee_overlap_attack_action.lua:937), then the block. Nothing here has side effects.
local function monster_would(scope, swing)
	local unit = scope.unit
	local target = swing.target
	local group = scope.group
	local status = Unit.alive(target) and ScriptUnit.has_extension(target, "status_system")
	local self_position = POSITION_LOOKUP[unit]
	local target_position = POSITION_LOOKUP[target]

	if not status or not self_position or not target_position then
		return "miss"
	end

	local forward = Quaternion.forward(Unit.local_rotation(unit, 0))

	if group.kind == "slam" then
		local centre = self_position + forward * (group.action.forward_offset or 0)

		if status.is_dodging and Vector3.length_squared(Vector3.flat(target_position - centre)) > (group.action.dodge_mitigation_radius_squared or 0) then
			return "miss"
		elseif status:is_disabled() then
			return "hit"
		end
	elseif group.attack.ignore_targets_behind and Vector3.dot(Vector3.normalize(target_position - self_position), forward) <= 0 then
		return "miss"
	end

	return block_would(unit, target)
end

-- Family E, after the host's own overlap at that frame: the modded players it found and left out, for host_would.
function host.overlap_noted(scope)
	for target in pairs(scope.dropped) do
		local swing = scope.group.by_target[target]

		if swing and swing.would[scope.frame] == "miss" then
			local ok, verdict = pcall(monster_would, scope, swing)

			swing.would[scope.frame] = ok and verdict or "unknown"
		end
	end
end

-- Family E1, called around BTMeleeOverlapAttackAction.push_close_units (bt_melee_overlap_attack_action.lua:765): the
-- players in front of an overlap attack are pushed aside. Every modded player's own screen pushes its own player
-- (question 1 of the build 6 notes, D69), so the host's push leaves them out. Returns true once the side's list holds
-- only the others, which host.push_restore puts back.
function host.push_filter(unit, blackboard)
	local side = blackboard.side
	local units = side and side.ENEMY_PLAYER_AND_BOT_UNITS

	if push_hidden or type(units) ~= "table" or not overlap_announceable(unit, blackboard) then
		return false
	end

	local kept = nil

	for i = 1, #units do
		if host.client_judges(units[i]) then
			kept = {}

			break
		end
	end

	if not kept then
		return false
	end

	for i = 1, #units do
		if not host.client_judges(units[i]) then
			kept[#kept + 1] = units[i]
		end
	end

	push_hidden = {
		side = side,
		units = units,
	}
	side.ENEMY_PLAYER_AND_BOT_UNITS = kept

	return true
end

function host.push_restore()
	if push_hidden then
		push_hidden.side.ENEMY_PLAYER_AND_BOT_UNITS = push_hidden.units
		push_hidden = nil
	end
end

-- Family E3: whether the charge's impact can still start on a hit, as BTChargeAttackAction._check_unit_and_wall_collision
-- starts it (bt_charge_attack_action.lua:424), which runs while charging (:879) and lunging, until the lunge's
-- collision ends (:970). A hit while approaching on a path starts none (:785).
local function charge_can_impact(blackboard)
	return blackboard.charge_state == "charging" or blackboard.charge_state == "lunge" and not blackboard.anim_cb_disable_charge_collision
end

-- Family E3, called around BTChargeAttackAction._check_overlap (bt_charge_attack_action.lua:443), every frame of the run
-- and of the minotaur's impact after a miss (:1001): the modded players the charge went to go into its hit and push
-- lists for the call, so that the node passes them over, and come back out after it (charge_test_done). Their own
-- screens judge the charge. The host notes what its own test would have done to each of them, for host_would, and
-- whether it would have hit the charge's target, which then starts the impact here for the look alone (D65). Every swing
-- of the charge is kept for as long as it runs, which can be longer than a swing is remembered. Returns the scope, or nil.
function host.charge_frame(unit, blackboard, action)
	local group = overlaps[unit]

	if not group or group.kind ~= "charge" or blackboard ~= group.blackboard or blackboard.active_node ~= BTChargeAttackAction or action ~= group.action or blackboard.is_illusion
		or blackboard.hit_units ~= group.token or type(blackboard.pushed_units) ~= "table" then
		return nil
	end

	local t = pc.now()
	local hit_units = blackboard.hit_units
	local pushed_units = blackboard.pushed_units
	local self_position = Unit.local_position(unit, 0)
	local forward = Quaternion.forward(Unit.local_rotation(unit, 0))
	local scope = nil

	for i = 1, #group.swings do
		local swing = group.swings[i]
		local target = swing.target

		swing.expires = math.max(swing.expires, t + pc.SWING_LIFETIME)

		if not swing.host_judged then
			if peer_is_fresh(swing.peer) and Unit.alive(target) then
				if swing.frames == 0 then
					-- Frame 1 is the hit, frame 2 a push aside (Client.lua).
					swing.frames = 2
					swing.frame_t[1] = t
					swing.frame_t[2] = t
					swing.would[1] = "miss"
					swing.would[2] = "miss"
				end

				scope = scope or {
					group = group,
					blackboard = blackboard,
					saved = {},
				}

				-- What the node's own test would have done to this player now (:460 to :486), from the host's view.
				local status = ScriptUnit.has_extension(target, "status_system")
				local target_position = POSITION_LOOKUP[target]

				if not hit_units[target] and status and target_position and not status:is_invisible() then
					local to_target = target_position - self_position
					local distance = Vector3.length(to_target)

					if distance > 0 and Vector3.dot(to_target / distance, forward) > 0 then
						local head_radius = status:get_is_dodging() and action.target_dodged_radius or action.head_radius

						if distance < (head_radius or 0) then
							if swing.would[1] == "miss" then
								swing.would[1] = not action.unblockable_by_normal_blocks and block_would(unit, target) or "hit"
							end

							if swing.aimed and not group.impact_started and charge_can_impact(blackboard) then
								scope.look = distance
								scope.look_swing = swing
							end
						elseif not pushed_units[target] and distance < (action.radius or 0) and swing.would[1] == "miss" then
							swing.would[2] = "pushed"
						end
					end
				end

				scope.saved[target] = {
					hit = hit_units[target],
					pushed = pushed_units[target],
				}
			else
				swing.host_judged = true

				pc.count("host_judged_quiet_client")
			end
		end
	end

	return scope
end

-- Family E3, before the charge's own test: the modded players of the scope go into its hit and push lists, so that it
-- passes them over. Plain table work, outside pc.guard, so that it can't stop halfway.
local function charge_skip(scope)
	local blackboard = scope.blackboard

	for target in pairs(scope.saved) do
		blackboard.hit_units[target] = true
		blackboard.pushed_units[target] = true
	end
end

-- Family E3, after the charge's own test ran with the modded players in its lists: they come back out, with no
-- pc.guard, so that it happens even once the mod has switched itself off. Where the host would have hit the charge's
-- target (scope.look), the test reports a hit, which starts the impact there as vanilla's would (:428), for the look
-- alone: the host books only what the target's own screen says (D65, T22). Passes the original's results through.
local function charge_test_done(scope, hit_target, blocked, ...)
	local blackboard = scope.blackboard

	if type(blackboard.hit_units) == "table" and type(blackboard.pushed_units) == "table" then
		for target, saved in pairs(scope.saved) do
			blackboard.hit_units[target] = saved.hit
			blackboard.pushed_units[target] = saved.pushed
		end
	end

	if scope.look and not hit_target then
		local swing = scope.look_swing

		scope.group.impact_started = "look"

		pc.count("host_charge_look")
		pc.log("host swing=%d enemy=%s charge impact started here for the look alone (T22): its target %.2f m away as the host sees them", swing.id, swing.breed_name, scope.look)

		return true, blocked, ...
	end

	return hit_target, blocked, ...
end

-- Family E4, called around BTChampionAttackAction._deal_damage (bt_champion_attack_action.lua:767): at each damage frame
-- of an attack without a mode (anim_cb_damage, :598), and every frame of a window (a lunge, a spin, a wave; :477, :729,
-- :593), all of which are its frame 1. Returns the scope for champion_filter, or nil.
function host.champion_frame(unit, blackboard, action)
	local group = overlaps[unit]

	if not group or group.kind ~= "champion" or blackboard ~= group.blackboard or blackboard.active_node ~= BTChampionAttackAction or action ~= group.action
		or blackboard.attack_rotation ~= group.token then
		return nil
	end

	local frame, new_frame

	if action.mode then
		frame, new_frame = 1, not group.window_started
		group.window_started = true
	else
		group.box_frames = group.box_frames + 1
		frame, new_frame = group.box_frames, true
	end

	local skip = monster_frame(group, frame, new_frame, pc.now())

	if not skip then
		return nil
	end

	return {
		units = skip,
		group = group,
		frame = frame,
		unit = unit,
	}
end

-- Build 6.1 (D70 question 4), called around BTChampionAttackAction._deal_damage for a hit before attack_rotation is set,
-- which is the hit of an attack without an animation inside its enter (bt_champion_attack_action.lua:82, :89): it
-- leaves out every fresh modded player the lord is an enemy of, if the announcement after enter can reach them, and
-- notes what the host would have judged for each, until that announcement makes their swings. Returns the scope for
-- enter_hit_filter, or nil.
function host.champion_enter_hit(unit, blackboard, action)
	local breed = blackboard.breed

	if blackboard.active_node ~= BTChampionAttackAction or action.attack_anim or action.attack_sequence or not action.damage or not breed
		or not action_set_name(action, breed) or not pc.network():unit_game_object_id(unit) then
		return nil
	end

	local side_manager = Managers.state.side
	local skip = nil

	for _, player in pairs(Managers.player:human_players()) do
		local peer = player.remote and not player.bot_player and player.peer_id
		local player_unit = player.player_unit

		if peer and peer_is_fresh(peer) and player_unit and Unit.alive(player_unit) and side_manager:is_enemy(unit, player_unit) then
			skip = skip or {}
			skip[player_unit] = true
		end
	end

	if not skip then
		return nil
	end

	local record = {
		would = {},
		t = pc.now(),
	}

	enter_hits[unit] = record

	return {
		units = skip,
		record = record,
		unit = unit,
	}
end

-- Family E4: the actors a lord's attack reached, without those of the modded players whose own screens judge it, who
-- are noted for host_would. A list of its own, since the original may pass one it reuses (:535).
local function champion_filter(scope, hit_actors, actor_count)
	local kept = {}

	for i = 1, actor_count do
		local actor = hit_actors[i]
		local target = actor and Actor.unit(actor)

		if target and scope.units[target] then
			local swing = scope.group.by_target[target]

			if swing and swing.would[scope.frame] == "miss" then
				swing.would[scope.frame] = block_would(scope.unit, target)
			end
		elseif actor then
			kept[#kept + 1] = actor
		end
	end

	return kept, #kept
end

-- Build 6.1: the same for the hit inside enter, whose swings don't exist yet (champion_enter_hit).
local function enter_hit_filter(scope, hit_actors, actor_count)
	local kept = {}

	for i = 1, actor_count do
		local actor = hit_actors[i]
		local target = actor and Actor.unit(actor)

		if target and scope.units[target] then
			if not scope.record.would[target] then
				scope.record.would[target] = block_would(scope.unit, target)
			end
		elseif actor then
			kept[#kept + 1] = actor
		end
	end

	return kept, #kept
end

-- Family E, the rat ogre's jump slam, at the generic damage frame of its landing (animation_callback_templates.lua:175
-- to :216), whose test reaches only its target: that player's swing is the one whose test is switched off there, as
-- family A's is (check_distance), as its frame 1. Returns it, or nil, and whether this is its first time.
local function jump_frame(unit, group)
	local blackboard = BLACKBOARDS[unit]

	if not blackboard or blackboard ~= group.blackboard or blackboard.active_node ~= BTJumpSlamImpactAction or blackboard.action ~= group.action or blackboard.jump_slam_data ~= group.token then
		return nil
	end

	local swing = blackboard.attacking_target and group.by_target[blackboard.attacking_target]

	if not swing or swing.host_judged then
		return nil
	end

	-- Its test runs again if the frame fires again before the impact clears the target (bt_jump_slam_impact_action.lua:48).
	if swing.frames > 0 then
		return swing, false
	end

	if not peer_is_fresh(swing.peer) then
		swing.host_judged = true

		pc.count("host_judged_quiet_client")

		return nil
	end

	local t = pc.now()

	swing.frames = 1
	swing.frame_t[1] = t
	swing.expires = math.max(swing.expires, t + pc.SWING_LIFETIME)

	return swing, true
end

-- Family E, called around BTJumpSlamImpactAction.jump_slam_impact (bt_jump_slam_impact_action.lua:56), once per landing:
-- notes where the host's copy landed, for the catapults that screens report, and the frame of the catapult of every
-- player within 7 m (catapult_players, :70), its frame 2. Returns the scope for the catapult hook, or nil.
function host.jump_impact(unit, blackboard)
	local group = overlaps[unit]

	if not group or group.kind ~= "jump" or blackboard ~= group.blackboard or blackboard.active_node ~= BTJumpSlamImpactAction or blackboard.jump_slam_data ~= group.token then
		return nil
	end

	local landing = POSITION_LOOKUP[unit]

	group.landing = landing and Vector3Box(landing) or nil

	local skip = monster_frame(group, 2, true, pc.now())

	if not skip then
		return nil
	end

	return {
		units = skip,
		group = group,
	}
end

-- Family E, the jump slam's catapult: the players it throws (BTJumpSlamImpactAction.catapult_players, :70), without the
-- modded players whose own screens judge it, who are noted for host_would.
local function jump_filter(scope, unit_list, impact_position, radius)
	local kept = {}

	for i = 1, #unit_list do
		local target = unit_list[i]

		if scope.units[target] then
			local swing = scope.group.by_target[target]
			local target_position = POSITION_LOOKUP[target]

			if swing and target_position and impact_position and type(radius) == "number" and Vector3.length(target_position - impact_position) <= radius then
				swing.would[2] = "pushed"
			end
		else
			kept[#kept + 1] = target
		end
	end

	return kept
end

-- Family E, the exalted champion's axe (D68), called around BTThrowWeaponAction.check_overlap
-- (bt_throw_weapon_action.lua:286), per player per frame of the axe's flight: a modded player the throw went to is passed
-- over, since their own screen judges it against its own copy of the axe, and what the node would have done to them is
-- noted for host_would. Returns true to pass the original over for this player.
function host.axe_overlap(unit, blackboard, thrown_unit, target)
	local group = overlaps[unit]

	if not group or group.kind ~= "axe" or blackboard ~= group.blackboard or blackboard.active_node ~= BTThrowWeaponAction or blackboard.hit_units ~= group.token then
		return false
	end

	local swing = group.by_target[target]

	if not swing or swing.host_judged then
		return false
	end

	if not peer_is_fresh(swing.peer) then
		swing.host_judged = true

		pc.count("host_judged_quiet_client")

		return false
	end

	local t = pc.now()

	if swing.frames == 0 then
		swing.frames = 1
		swing.frame_t[1] = t
		swing.would[1] = "miss"
	end

	swing.expires = math.max(swing.expires, t + pc.SWING_LIFETIME)

	-- What the node's own test would have done (:291 to :307), from the host's view.
	local action = group.action
	local status = ScriptUnit.has_extension(target, "status_system")
	local target_position = POSITION_LOOKUP[target]

	if swing.would[1] == "miss" and not blackboard.hit_units[target] and status and target_position and thrown_unit and Unit.alive(thrown_unit) and not status:is_invisible() then
		local radius = status:get_is_dodging() and action.target_dodged_radius or action.radius

		if Vector3.length(Vector3.flat(target_position - Unit.local_position(thrown_unit, 0))) < (radius or 0) then
			swing.would[1] = block_would(unit, target)
		end
	end

	return true
end

-- Family F: what the packmaster's damage frame and BTPackMasterAttackAction.attack_success
-- (bt_pack_master_attack_action.lua:110) would have decided, for the debug log. Nothing here has side effects.
local function hook_would(swing, blackboard, unit)
	if blackboard.attack_aborted then
		return "aborted"
	end

	local target = swing.target
	local action = swing.action

	if not Unit.alive(target) or not DamageUtils.check_distance(action, blackboard, unit, target) or not DamageUtils.check_infront(unit, target) then
		return "miss"
	end

	local status = ScriptUnit.has_extension(target, "status_system")

	if status and (status:get_is_dodging() or status:is_invisible()) then
		local position = POSITION_LOOKUP[unit]
		local dodge_position = POSITION_LOOKUP[target]
		local direction = Vector3.normalize(Vector3.flat(dodge_position - position))
		local forward = Quaternion.forward(Unit.local_rotation(unit, 0))
		local angle = math.deg(math.acos(math.clamp(Vector3.dot(direction, forward), -1, 1)))

		if angle > action.dodge_angle or Vector3.distance_squared(position, dodge_position) >= action.dodge_distance * action.dodge_distance then
			return "miss"
		end
	end

	return PerceptionUtils.pack_master_has_line_of_sight_for_attack(blackboard.physics_world, unit, target) and "hit" or "miss"
end

-- Family F: what BTCorruptorGrabAction.grab_player (bt_corruptor_grab_action.lua:221) would have decided once the
-- host's own projectile arrived, without its grab_delay, for the debug log. Nothing here has side effects.
local function grab_would(swing, blackboard, unit)
	local target = swing.target
	local action = swing.action
	local self_position = POSITION_LOOKUP[unit]
	local target_position = POSITION_LOOKUP[target]

	if not self_position or not target_position or not blackboard.projectile_target_position then
		return "miss"
	end

	local target_distance_squared = Vector3.distance_squared(blackboard.projectile_target_position:unbox(), target_position)
	local status = blackboard.target_unit_status_extension
	local physics_world = World.physics_world(blackboard.world)

	if not action.ignore_dodge and blackboard.target_dodged or status and status:is_invisible() then
		local direction = Vector3.normalize(Vector3.flat(target_position - self_position))
		local forward = Quaternion.forward(Unit.local_rotation(unit, 0))
		local angle = math.deg(math.acos(math.clamp(Vector3.dot(direction, forward), -1, 1)))

		if Vector3.distance_squared(self_position, target_position) < action.min_dodge_angle_squared and angle <= action.dodge_angle or target_distance_squared < action.dodge_distance * action.dodge_distance then
			return PerceptionUtils.is_position_in_line_of_sight(unit, self_position, target_position, physics_world) and "hit" or "miss"
		end

		return "miss"
	elseif not not action.ignore_dodge and Vector3.distance_squared(self_position, target_position) > action.max_distance_squared or target_distance_squared > 25 then
		return "miss"
	end

	return PerceptionUtils.is_position_in_line_of_sight(unit, self_position + Vector3.up(), target_position + Vector3.up(), physics_world) and "hit" or "miss"
end

-- What vanilla would have decided at this frame. Nothing here has side effects.
local function would_have_judged(swing, blackboard, unit)
	if blackboard.attack_aborted then
		return "aborted"
	end

	local target = swing.target
	local action = swing.action
	local combo = swing.family == "B"

	-- A frenzy combo's damage frame checks neither line of sight nor unblockable (bt_combo_attack_action.lua:524), and
	-- a shove doesn't check line of sight (bt_storm_vermin_push_action.lua:99).
	if not Unit.alive(target) or swing.family == "A" and blackboard.has_line_of_sight == false then
		return "miss"
	end

	if not DamageUtils.check_distance(action, blackboard, unit, target) or not DamageUtils.check_infront(unit, target) then
		return "miss"
	end

	if combo or not action.unblockable then
		local status = ScriptUnit.has_extension(target, "status_system")

		if status and status:is_blocking() then
			local direction = action.attack_directions and action.attack_directions[blackboard.attack_anim]
			local buff_extension = ScriptUnit.has_extension(target, "buff_system")
			local invulnerable = buff_extension and buff_extension:has_buff_perk("invulnerable")
			local can_block = status:can_block(unit, direction)

			if can_block and not invulnerable then
				return "blocked"
			end
		end
	end

	return "hit"
end

-- D15 with /pingcomp combowait off: the follow-up of a combo step goes by what the host would have judged, as soon as
-- vanilla would choose it. A step whose block cuts it short does so at the host's damage frame, as in vanilla.
local function apply_guess(swing, blackboard, verdict)
	if swing.guessed or not in_combo_step(swing, blackboard) then
		return
	end

	swing.guessed = true

	local combo = blackboard.combo_attack_data

	if verdict == "hit" then
		combo.successful_hit = true
	elseif verdict == "blocked" then
		blackboard.blocked = false
		combo.blocked = true
	end
end

-- Whether the next move after this combo step depends on whether it landed or was blocked (two plague monk steps, in
-- the current game data). A step that a block cuts short (block_interrupts) needs no wait: the answer cuts it when it
-- arrives.
local function follow_up_depends(step)
	return step.next_hit ~= nil and step.next_hit ~= step.next or step.next_blocked ~= nil and step.next_blocked ~= step.next
end

-- Family C: what vanilla's box test would do at this frame for each player the attack was sent to, without its
-- effects: "hit", "blocked" or "miss" by player unit. The overlap goes through the hook below before host.box_skip is
-- set, so it sees everyone.
local function box_would(unit, blackboard, group)
	local centre, rotation, size = pc.geometry.elite_box(group.action, Unit.local_position(unit, 0), Unit.local_rotation(unit, 0))
	local inside = pc.geometry.units_in_box(Unit.world(unit), centre, rotation, size)
	local verdicts = {}

	for i = 1, #group.swings do
		local swing = group.swings[i]
		local target = swing.target
		local verdict = "miss"

		if Unit.alive(target) and inside[target] then
			verdict = "hit"

			local status = ScriptUnit.has_extension(target, "status_system")

			if status and status:is_blocking() and not group.action.unblockable then
				local direction = group.action.attack_directions and group.action.attack_directions[swing.attack_anim]
				local buff_extension = ScriptUnit.has_extension(target, "buff_system")
				local invulnerable = buff_extension and buff_extension:has_buff_perk("invulnerable")

				if status:can_block(unit, direction) and not invulnerable then
					verdict = "blocked"
				end
			end
		end

		verdicts[target] = verdict
	end

	return verdicts
end

-- Family C at the host's damage frame: notes the frame on each player's swing, and sets host.box_skip to the players
-- whose screens judge it. Returns the group, or nil to leave the whole frame to vanilla.
local function box_frame(unit, blackboard)
	local group = boxes[unit]

	if not group or blackboard ~= group.blackboard or blackboard.active_node ~= BTStormVerminAttackAction or blackboard.action ~= group.action then
		return nil
	end

	local ok, verdicts = pcall(box_would, unit, blackboard, group)
	local t = pc.now()
	local skip = nil

	for i = 1, #group.swings do
		local swing = group.swings[i]

		if not swing.host_judged and swing.frames < MAX_FRAMES then
			if peer_is_fresh(swing.peer) then
				local frame = swing.frames + 1

				swing.frames = frame
				swing.frame_t[frame] = t
				swing.expires = math.max(swing.expires, t + pc.SWING_LIFETIME)
				swing.would[frame] = ok and verdicts[swing.target] or "unknown"

				skip = skip or {}
				skip[swing.target] = true
			else
				-- That client has gone quiet, so the host's box test reaches them as in vanilla.
				swing.host_judged = true

				pc.count("host_judged_quiet_client")
			end
		end
	end

	if not skip then
		return nil
	end

	host.box_skip = skip

	return group
end

-- Called from the AnimationSystem.animation_callback hook when an enemy's anim_cb_damage (families A and C),
-- anim_cb_special_damage (family C), anim_cb_frenzy_damage (family B) or anim_cb_stormvermin_push (family D) fires on
-- the host. Returns the swing whose vanilla hit test must be skipped (for family C, the attack's group, with
-- host.box_skip set), or nil to leave this frame to vanilla. Everything here is plain table work, so it can't
-- realistically fail halfway.
function host.before_damage_frame(unit, callback_name)
	-- The elites' overheads and the Chaos warriors' sweeps fire anim_cb_special_damage in place of anim_cb_damage, which
	-- reaches the same code of the node (animation_callback_templates.lua:169 and :239). Before 2026-12-03 the mod heard
	-- only the first, so the host's own box hit modded players with those attacks (the 2026-12-01 playtest's `host
	-- damage alone` lines).
	if (callback_name == "anim_cb_damage" or callback_name == "anim_cb_special_damage") and boxes[unit] then
		local blackboard = BLACKBOARDS[unit]

		if blackboard and blackboard.active_node == BTStormVerminAttackAction then
			return box_frame(unit, blackboard)
		end
	end

	-- Family E, the rat ogre's jump slam: its landing's hit on its target goes through this generic damage frame, as no
	-- other part of family E does (the other nodes have their own, animation_callback_templates.lua:169).
	local monster = overlaps[unit]

	if callback_name == "anim_cb_damage" and monster and monster.kind == "jump" then
		local swing, first = jump_frame(unit, monster)

		if swing and first then
			local ok, verdict = pcall(would_have_judged, swing, BLACKBOARDS[unit], unit)

			swing.would[1] = ok and verdict or "unknown"
		end

		return swing
	end

	local swing = by_attacker[unit]

	if not swing or swing.host_judged then
		return nil
	end

	local blackboard = BLACKBOARDS[unit]

	if not blackboard or blackboard ~= swing.blackboard then
		return nil
	end

	if swing.family == "B" then
		if callback_name ~= "anim_cb_frenzy_damage" or not in_combo_step(swing, blackboard) then
			return nil
		end
	elseif swing.family == "D" then
		if callback_name ~= "anim_cb_stormvermin_push" or blackboard.active_node ~= BTStormVerminPushAction or blackboard.action ~= swing.action or blackboard.attacking_target ~= swing.target then
			return nil
		end
	elseif swing.family == "F" then
		-- Only the hook has a damage frame, the generic one (animation_callback_templates.lua:132, whose target is the
		-- drag target here). A leech's damage frame only sends its projectile off, which goes on as in vanilla.
		if swing.kind ~= "hook" or callback_name ~= "anim_cb_damage" or blackboard.active_node ~= BTPackMasterAttackAction or blackboard.action ~= swing.action or blackboard.drag_target_unit ~= swing.target then
			return nil
		end
	elseif callback_name ~= "anim_cb_damage" or blackboard.active_node ~= BTAttackAction or blackboard.action ~= swing.action or blackboard.attacking_target ~= swing.target then
		return nil
	end

	if not peer_is_fresh(swing.peer) then
		-- The client has gone quiet for longer than PEER_EXPIRY, so this swing goes back to the host's own judgment.
		swing.host_judged = true

		pc.count("host_judged_quiet_client")

		return nil
	end

	local t = pc.now()
	local frame = swing.frames + 1

	swing.frames = frame
	swing.frame_t[frame] = t
	swing.expires = math.max(swing.expires, t + pc.SWING_LIFETIME)

	local ok, verdict = pcall(swing.family == "F" and hook_would or would_have_judged, swing, blackboard, unit)

	swing.would[frame] = ok and verdict or "unknown"

	-- Without the combo wait, a step whose block cuts it short goes by the host's own verdict now, as in vanilla.
	if swing.family == "B" and not pc.combowait and swing.step.block_interrupts and swing.would[frame] == "blocked" then
		apply_guess(swing, blackboard, "blocked")
	end

	return swing
end

-- D15: called before BTComboAttackAction.run. Returns true while the combo step's next move must wait for the
-- client's answer. Vanilla chooses it once the step's animation ends (attack_finished), from whether the step landed
-- or was blocked; here that is only known once the answer arrives, a round trip after the host's damage frame. With
-- /pingcomp combowait on the enemy holds the end of its animation until then, for at most pc.COMBO_WAIT, and then
-- goes with what the host would have judged. Damage and blocks always follow the answer.
function host.combo_hold(unit, blackboard, t)
	local swing = by_attacker[unit]

	if not swing or swing.family ~= "B" or not blackboard.attack_finished or swing.frames == 0 or swing.answers[1] or swing.host_judged or not follow_up_depends(swing.step) then
		return false
	end

	if blackboard ~= swing.blackboard or not in_combo_step(swing, blackboard) then
		return false
	end

	if pc.combowait then
		if not swing.wait_t then
			swing.wait_t = t

			pc.count("host_combo_waited")
		end

		if t - swing.wait_t < pc.COMBO_WAIT then
			return true
		end

		pc.count("host_combo_wait_ran_out")
		pc.log("host swing=%d enemy=%s combo step=%s: no answer within %.1fs, its next move goes by the host's guess (%s)", swing.id, swing.breed_name, tostring(swing.step_name), pc.COMBO_WAIT, tostring(swing.would[1]))
	end

	if not swing.guessed then
		pc.count("host_combo_guessed")
	end

	apply_guess(swing, blackboard, swing.would[1])

	return false
end

-- Family F: the disabler's hook or grab whose answer is still due, or nil.
local function waiting_disabler(unit, blackboard, kind)
	local swing = by_attacker[unit]

	if not swing or swing.family ~= "F" or swing.kind ~= kind or swing.host_judged or swing.answered or blackboard ~= swing.blackboard then
		return nil
	end

	return swing
end

-- Family F, called before BTPackMasterAttackAction.run: once the host's own copy of the hook has reached its damage
-- frame, the attack doesn't time out (bt_pack_master_attack_action.lua:105) until the target's answer arrives, for at
-- most pc.GRAB_WAIT. The answer comes a round trip after that frame, and a hit makes run go on to the pull.
function host.hook_hold(unit, blackboard, t)
	local swing = waiting_disabler(unit, blackboard, "hook")

	if not swing or swing.frames == 0 or t - swing.frame_t[1] >= pc.GRAB_WAIT then
		return
	end

	if blackboard.attack_time_ends and t + 0.05 > blackboard.attack_time_ends then
		blackboard.attack_time_ends = t + 0.05

		if not swing.grab_wait_t then
			swing.grab_wait_t = t

			pc.count("host_grab_waited")
		end
	end
end

-- Family F, called before BTCorruptorGrabAction.overlap_players: vanilla grabs once the host's own copy of the leech's
-- projectile is within 2 m of where it aimed (bt_corruptor_grab_action.lua:202). A modded target's screen judges that
-- with its own copy instead, so here the host only notes when its copy arrived, for the hold and the log. Returns true
-- to skip vanilla's test.
function host.grab_overlap(unit, blackboard, t)
	local swing = by_attacker[unit]

	if not swing or swing.family ~= "F" or swing.kind ~= "grab" or swing.host_judged or blackboard ~= swing.blackboard or blackboard.corruptor_target ~= swing.target then
		return false
	end

	if not peer_is_fresh(swing.peer) then
		-- That client has gone quiet, so the grab is the host's again.
		swing.host_judged = true

		pc.count("host_judged_quiet_client")

		return false
	end

	if swing.frames == 0 and blackboard.projectile_target_position and blackboard.projectile_position then
		local to_target = blackboard.projectile_target_position:unbox() - blackboard.projectile_position:unbox()

		if Vector3.length(Vector3.flat(to_target)) < 2 then
			local ok, verdict = pcall(grab_would, swing, blackboard, unit)

			swing.frames = 1
			swing.frame_t[1] = t
			swing.would[1] = ok and verdict or "unknown"
			swing.expires = math.max(swing.expires, t + pc.SWING_LIFETIME)
		end
	end

	return true
end

-- Family F, called before BTCorruptorGrabAction.run: once the host's own projectile has arrived, the attack doesn't
-- end with its animation (bt_corruptor_grab_action.lua:139) until the target's answer arrives, for at most
-- pc.GRAB_WAIT. Returns true while vanilla mustn't see that the animation has ended.
function host.grab_hold(unit, blackboard, t)
	local swing = waiting_disabler(unit, blackboard, "grab")

	if not swing or swing.frames == 0 or t - swing.frame_t[1] >= pc.GRAB_WAIT then
		return false
	end

	if not swing.grab_wait_t then
		swing.grab_wait_t = t

		pc.count("host_grab_waited")
	end

	return true
end

-- Family F, called around BTCrazyJumpAction.check_colliding_players: the modded players this leap was sent to, which
-- its sphere leaves out because their own screens judge it, or nil.
function host.leap_skip_for(unit)
	local group = leaps[unit]

	if not group then
		return nil
	end

	local skip = nil

	for i = 1, #group.swings do
		local swing = group.swings[i]

		if not swing.host_judged then
			if peer_is_fresh(swing.peer) then
				skip = skip or {}
				skip[swing.target] = true
			else
				-- That client has gone quiet, so the host's sphere reaches them as in vanilla.
				swing.host_judged = true

				pc.count("host_judged_quiet_client")
			end
		end
	end

	return skip
end

local function leap_answer_due(group)
	for i = 1, #group.swings do
		local swing = group.swings[i]

		if not swing.answered and not swing.host_judged then
			return true
		end
	end

	return false
end

local LEAP_BUMP_REACH = 2.5 -- metres: the leap's 1 m sphere, a player's width and a little for lag

-- T30: whether a client's answer may still pin after the leap bumped into something: one from the player the leap was
-- aimed at, or from one the host's gutter runner is by (it may have bumped into their body). For anyone else the leap
-- ends as in vanilla.
local function leap_pin_due(group, unit)
	local position = Unit.world_position(unit, 0)

	for i = 1, #group.swings do
		local swing = group.swings[i]

		if not swing.answered and not swing.host_judged and (swing.aimed or Unit.alive(swing.target) and Vector3.distance(Unit.world_position(swing.target, 0), position) <= LEAP_BUMP_REACH) then
			return true
		end
	end

	return false
end

-- BTFallAction's choice of fall animation (get_fall_animation, bt_fall_action.lua:5).
local function fall_animation(unit, blackboard)
	local velocity = blackboard.locomotion_extension:current_velocity()
	local x, y = velocity.x, velocity.y

	if x * x + y * y < 1e-07 then
		return "falling_fwd"
	end

	local forward = Quaternion.forward(Unit.local_rotation(unit, 0))

	return x * forward.x + y * forward.y >= 0 and "falling_fwd" or "falling_bwd"
end

-- Family F, called after BTCrazyJumpAction.run returns "failed". A leap that bumped into something on the host ends at
-- once there (bt_crazy_jump_action.lua:340), but a client may still have seen it pin them before that. While such an
-- answer is due, the leap is held for at most pc.GRAB_WAIT (leap_before): the fall plays at once, so every screen sees
-- the leap end and each client's test stops there. The tree's falling branch would take over, so is_falling waits until
-- the hold ends. Returns true when the leap is held.
function host.leap_bumped(unit, blackboard, t)
	local group = leaps[unit]
	local data = blackboard.jump_data

	if not group or blackboard ~= group.blackboard or not data or data ~= group.jump_data or group.left or group.bump_t
		or data.state ~= "hit_obstacle" or not leap_pin_due(group, unit) then
		return false
	end

	group.bump_t = t
	blackboard.is_falling = false

	Managers.state.network:anim_event(unit, fall_animation(unit, blackboard))
	pc.count("host_leap_held")

	return true
end

-- T30: one line for how each leap with a modded player's swing ended on the host, with the state it was in.
function host.leap_ended(unit, group, reason)
	if not pc.debug then
		return
	end

	local ids = {}

	for i = 1, #group.swings do
		ids[i] = tostring(group.swings[i].id)
	end

	local target = group.target
	local distance = target and Unit.alive(target) and Unit.alive(unit) and string.format("%.2fm", Vector3.distance(Unit.world_position(target, 0), Unit.world_position(unit, 0))) or "n/a"

	pc.log("host leap swing=%s enemy=skaven_gutter_runner ended: reason=%s state=%s distance=%s held_after_bump=%s pinned=%s swings=%s", ids[1], tostring(reason),
		tostring(group.jump_data.state), distance, tostring(group.bump_t ~= nil), tostring(group.pounced == true), table.concat(ids, ","))
end

-- Family F: BTTargetPouncedAction.enter moves the gutter runner's mover onto the player (bt_target_pounced_action.lua:30
-- and :56), but a leap that has landed has none: landing switches it to snap_to_navmesh (bt_crazy_jump_action.lua:330),
-- which takes its mover away (mover_helper.lua:45), and a client's answer can still arrive and be booked in the half
-- second the landing lasts. So the gutter runner gets back the movement the leap flew with (setup_jump,
-- bt_crazy_jump_action.lua:467), which the pin keeps until its own leave (bt_target_pounced_action.lua:137). The
-- 2026-12-01 playtest crashed the host on a pin booked while the leap was landing. Returns false, with the landing's
-- movement put back, if there is still no mover.
local function leap_mover(unit, blackboard)
	if Unit.mover(unit) then
		return true
	end

	local locomotion = blackboard.locomotion_extension

	-- Not killed if its mover can't be pushed clear where it landed (ai_locomotion_extension_c.lua:286): the pin moves
	-- the mover onto the player straight after.
	locomotion:set_movement_type("constrained_by_mover", blackboard.breed.override_mover_move_distance, true)

	if Unit.mover(unit) then
		pc.count("host_pounce_mover_back")
		pc.log("host leap enemy=%s pinned after its landing: its mover is back", blackboard.breed.name)

		return true
	end

	locomotion:set_movement_type("snap_to_navmesh")
	pc.count("host_pounce_no_mover")
	pc.log("host leap enemy=%s pinned after its landing, but its mover didn't come back: no pin here", blackboard.breed.name)

	return false
end

-- Family F, called before BTCrazyJumpAction.run. Returns true when a modded player's screen said the leap pinned them:
-- run then ends the leap as vanilla does when its own test finds a player, and BTTargetPouncedAction teleports the
-- gutter runner onto them and pins them (bt_target_pounced_action.lua:15), with its mover back if the leap had landed
-- (leap_mover). Otherwise, once the leap has landed, it doesn't end (bt_crazy_jump_action.lua:322) while an answer is
-- still due, for at most pc.GRAB_WAIT.
function host.leap_before(unit, blackboard, t)
	local group = leaps[unit]
	local data = blackboard.jump_data

	if not group or blackboard ~= group.blackboard or not data or data ~= group.jump_data or group.left then
		return false
	end

	if group.pounce then
		local target = group.pounce

		group.pounce = nil

		-- No mover, no pin: the leap goes on as vanilla's, and the client, which the host never confirms, undoes its
		-- own pin after pc.GRAB_CONFIRM (Disablers.lua).
		if not leap_mover(unit, blackboard) then
			return false
		end

		data.target_unit = target
		blackboard.target_unit = target

		return true
	end

	-- T30: a leap held after it bumped into something (leap_bumped). It ends as vanilla's bump does, falling, once no
	-- answer is due or the time is up.
	if group.bump_t then
		if t - group.bump_t < pc.GRAB_WAIT and leap_pin_due(group, unit) then
			return false, "running"
		end

		blackboard.is_falling = true

		return false, "failed"
	end

	if data.state == "landing" and data.land_time then
		group.land_t = group.land_t or t

		if t - group.land_t < pc.GRAB_WAIT and t + 0.05 > data.land_time and leap_answer_due(group) then
			data.land_time = t + 0.05

			if not group.waited then
				group.waited = true

				pc.count("host_grab_waited")
			end
		end
	end

	return false
end

-- The enemy that swung is no longer a networked unit on the host, which takes far longer than an answer normally
-- does. The hit still counts (decision D5), credited to the enemy's type. The game does the same for damage whose
-- attacker has gone: the victim stands in as the attacker unit and the damage source carries the name.
local function book_hit_without_attacker(swing)
	local target = swing.target
	local action = swing.action
	local damage = DamageUtils.calculate_damage(swing.damage, target, nil)
	local diminishing = action.diminishing_damage
	local slot_extension = ScriptUnit.has_extension(target, "ai_slot_system")

	if diminishing and slot_extension and slot_extension.has_slots_attached then
		local slots = slot_extension.delayed_num_occupied_slots
		local entry = slots and slots > 0 and diminishing[math.min(slots, 9)]

		if entry and entry.damage then
			damage = damage * entry.damage
		end
	end

	DamageUtils.add_damage_network(target, target, damage, "torso", action.damage_type, nil, Vector3(0, 0, -1), swing.breed_name, nil, nil, nil, action.hit_react_type, nil, nil, nil, nil, nil, true, 1)
end

local function book_hit(swing, through_block)
	local target = swing.target
	local attacker = swing.attacker
	local action = swing.action

	if not Unit.alive(target) then
		return "target gone"
	end

	-- Same enemy, alive or freshly dead, as long as it still has the network id it started the swing with.
	-- A pooled unit that has been recycled into a new enemy has a new id.
	if Unit.alive(attacker) and pc.network():unit_game_object_id(attacker) == swing.attacker_go_id then
		local blackboard = BLACKBOARDS[attacker]
		local same_enemy = blackboard ~= nil and blackboard == swing.blackboard

		if same_enemy and through_block then
			blackboard.hit_through_block = true
		end

		if swing.family == "B" then
			-- What BTComboAttackAction.anim_cb_frenzy_damage does for a hit (bt_combo_attack_action.lua:551): the step
			-- landed, which can change its next move, then the damage. Only while the enemy is still in that step.
			if same_enemy and in_combo_step(swing, blackboard) then
				blackboard.combo_attack_data.successful_hit = true

				local dialogue = ScriptUnit.has_extension(target, "dialogue_system")
				local surrounding = Managers.state.entity:system("surrounding_aware_system")

				if dialogue and dialogue.context and surrounding then
					pcall(surrounding.add_system_event, surrounding, attacker, "enemy_attack", DialogueSettings.armor_hit_broadcast_range, "attack_tag", "frenzy_attack_damage", "target_name", dialogue.context.player_profile)
				end
			end

			AiUtils.damage_target(target, attacker, action, swing.damage)

			return "booked"
		end

		AiUtils.damage_target(target, attacker, action, swing.damage)

		-- Vanilla calls this straight after the damage. It only makes sense while the enemy is still in that attack.
		if same_enemy and blackboard.active_node == BTAttackAction and blackboard.action == action and blackboard.attacking_target == target then
			blackboard.active_node:attack_success(attacker, blackboard)
		end

		return "booked"
	end

	local ok, message = pcall(book_hit_without_attacker, swing)

	if not ok then
		pc.print("host swing=%d could not book a hit without its attacker: %s", swing.id, tostring(message))

		return "failed"
	end

	return "booked without attacker"
end

-- recoil: what the client played for the enemy's recoil, or nil if it left the recoil to the host (D13).
local function book_block(swing, multiplier, improved, direction, recoil)
	local target = swing.target
	local attacker = swing.attacker
	local action = swing.action
	local reactions = pc.host_reactions

	if not Unit.alive(target) then
		reactions.recoil_refused(swing, recoil, "target gone")

		return "target gone"
	end

	local network = pc.network()

	if not Unit.alive(attacker) or network:unit_game_object_id(attacker) ~= swing.attacker_go_id then
		reactions.recoil_refused(swing, recoil, "attacker gone")

		return "attacker gone"
	end

	local fatigue_type = pc.fatigue_type(action, swing.step)
	local status = ScriptUnit.has_extension(target, "status_system")
	local target_go_id = Managers.state.unit_storage:go_id(target)
	local fatigue_type_id = NetworkLookup.fatigue_types[fatigue_type]

	-- The client has already played its own block. Show it on the host, then to every other client, which is what
	-- DamageUtils.check_block does, minus the message back to the blocker.
	if status and target_go_id and fatigue_type_id then
		status:blocked_attack(fatigue_type, attacker, multiplier, improved, direction)
		network.network_transmit:send_rpc_clients_except("rpc_player_blocked_attack", swing.peer, target_go_id, fatigue_type_id, swing.attacker_go_id, multiplier, improved, direction, false)
	end

	local blackboard = BLACKBOARDS[attacker]
	local recoil_outcome = "no recoil"

	-- A blocked combo step has no recoil. What BTComboAttackAction.anim_cb_frenzy_damage does for a block
	-- (bt_combo_attack_action.lua:544): the step was blocked, which can cut it short and changes its next move. Only
	-- while the enemy is still in that step.
	if swing.family == "B" then
		reactions.recoil_refused(swing, recoil, "a combo step has no recoil")

		if blackboard and blackboard == swing.blackboard and HEALTH_ALIVE[attacker] and in_combo_step(swing, blackboard) then
			blackboard.blocked = false
			blackboard.combo_attack_data.blocked = true

			return "booked, the combo step was blocked"
		end

		return "booked, the combo had moved on"
	end

	if blackboard and blackboard == swing.blackboard and HEALTH_ALIVE[attacker] then
		if blackboard.active_node == BTAttackAction and blackboard.action == action and blackboard.attacking_target == target then
			blackboard.active_node:attack_blocked(attacker, blackboard, direction)
		end

		-- The enemy's recoil. If it has already started another swing, this cancels that swing (decision D13).
		-- One that is already recoiling or staggered gets no new recoil, here or in vanilla.
		if not action.no_block_stagger and not blackboard.stagger and not blackboard.blocked then
			blackboard.blocked = true
			recoil_outcome = reactions.recoil_booked(swing, blackboard, recoil)
		else
			reactions.recoil_refused(swing, recoil, "already recoiling or staggered")
		end
	else
		reactions.recoil_refused(swing, recoil, "enemy dead or recycled")
	end

	return "booked, " .. recoil_outcome
end

-- Whether the enemy that swung is still the one that started the swing: alive or freshly dead, with the network id
-- it had. A pooled unit recycled into a new enemy has a new id.
local function same_attacker(swing)
	local attacker = swing.attacker

	return Unit.alive(attacker) and pc.network():unit_game_object_id(attacker) == swing.attacker_go_id
end

-- Family C: what the box test does for one player it reached (bt_storm_vermin_attack_action.lua:420), for that
-- player's answer: the damage or, through a block, the blocked damage, the guard-break line, the catapult (which also
-- damages a player who didn't block, bt_storm_vermin_attack_action.lua:531) and the push. A block itself is booked
-- first by book_block.
local function book_box(swing, blocked, through_block)
	local target = swing.target
	local attacker = swing.attacker
	local action = swing.action

	if not Unit.alive(target) then
		return "target gone"
	end

	if not same_attacker(swing) then
		if blocked then
			return "attacker gone"
		end

		local ok, message = pcall(book_hit_without_attacker, swing)

		if not ok then
			pc.print("host swing=%d could not book a hit without its attacker: %s", swing.id, tostring(message))

			return "failed"
		end

		return "booked without attacker"
	end

	local blackboard = BLACKBOARDS[attacker]

	if through_block and blackboard and blackboard == swing.blackboard then
		blackboard.hit_through_block = true
	end

	if action.damage then
		if not blocked then
			AiUtils.damage_target(target, attacker, action, action.damage)
		elseif action.blocked_damage then
			AiUtils.damage_target(target, attacker, action, action.blocked_damage)
		end

		if blocked and action.fatigue_type == "complete" then
			pcall(function ()
				SurroundingAwareSystem.add_event(target, "breaking_hit", DialogueSettings.grabbed_broadcast_range, "profile_name", ScriptUnit.extension(target, "dialogue_system").context.player_profile)
			end)
		end
	end

	if action.catapult and blackboard then
		BTStormVerminAttackAction.catapult_enemy(attacker, blackboard, action, target, blocked)
	end

	local push_speed = action.push and action.player_push_speed
	local status = ScriptUnit.has_extension(target, "status_system")
	local locomotion = ScriptUnit.has_extension(target, "locomotion_system")

	if push_speed and status and not status.knocked_down and locomotion then
		local direction = Vector3.normalize(POSITION_LOOKUP[target] - POSITION_LOOKUP[attacker])

		locomotion:add_external_velocity(push_speed * direction, action.max_player_push_speed)
	end

	return blocked and "blocked damage booked" or "booked"
end

-- Family D: what an elite's shove does after its reach and cone test (bt_storm_vermin_push_action.lua:104): the
-- damage, the pushed state and the knockback along the enemy's facing.
local function book_shove(swing)
	local target = swing.target
	local attacker = swing.attacker
	local action = swing.action

	if not Unit.alive(target) then
		return "target gone"
	end

	if not same_attacker(swing) then
		local ok, message = pcall(book_hit_without_attacker, swing)

		if not ok then
			pc.print("host swing=%d could not book a shove without its attacker: %s", swing.id, tostring(message))

			return "failed"
		end

		return "booked without attacker"
	end

	AiUtils.damage_target(target, attacker, action, action.damage)

	local status = ScriptUnit.has_extension(target, "status_system")
	local locomotion = ScriptUnit.has_extension(target, "locomotion_system")

	if status and not status:is_disabled() and locomotion then
		StatusUtils.set_pushed_network(target, true)

		if action.impact_push_speed then
			locomotion:add_external_velocity(Quaternion.forward(Unit.local_rotation(attacker, 0)) * action.impact_push_speed, action.max_impact_push_speed)
		end
	end

	return "booked"
end

-- Family E: whether the enemy is still in the attack this swing announced. Part (b)'s kinds tell one attack from the
-- next by the table their node makes for each (e_token).
local function in_monster_attack(swing, blackboard)
	local group = swing.group

	if not group or blackboard ~= swing.blackboard or blackboard.action ~= swing.action then
		return false
	end

	local node = e_node(group.kind)

	if node then
		return blackboard.active_node == node and group.token ~= nil and e_token(group.kind, blackboard) == group.token
	end

	if blackboard.attack_started_at_t ~= group.started_t then
		return false
	end

	if group.kind == "slam" then
		return blackboard.active_node == BTMeleeSlamAction
	end

	return blackboard.active_node == BTMeleeOverlapAttackAction and blackboard.attack == swing.attack
end

-- BTMeleeOverlapAttackAction.push_player (bt_melee_overlap_attack_action.lua:619), which tests nothing: the push away
-- from the enemy, or the catapult (StatusUtils.set_catapulted_network). The player's own screen already showed it
-- (D62), and drops this copy.
local function push_player(attacker, target, speed, speed_z, catapult)
	if speed then
		BTMeleeOverlapAttackAction.push_player(BTMeleeOverlapAttackAction, attacker, target, speed, speed_z, catapult)
	end
end

local function book_monster_without_attacker(swing, result)
	if result ~= "hit" then
		return "attacker gone"
	end

	local ok, message = pcall(book_hit_without_attacker, swing)

	if not ok then
		pc.print("host swing=%d could not book a hit without its attacker: %s", swing.id, tostring(message))

		return "failed"
	end

	return "booked without attacker"
end

-- Family E1: what BTMeleeOverlapAttackAction.hit_player (bt_melee_overlap_attack_action.lua:638) does for one player
-- its overlap found, for that player's answer: the damage or, through a block, the blocked damage, and the push or
-- catapult unless they are knocked down; after a shield's ranged block ("shield") only the push; then the attack's
-- hit_player_func. A block itself is booked first by book_block. Every player's answer is booked, also for an attack
-- that hits one target only (question 3 of the build 6 notes, D69).
local function book_overlap(swing, result, through_block)
	local target = swing.target
	local attacker = swing.attacker
	local action = swing.action
	local attack = swing.attack

	if not Unit.alive(target) then
		return "target gone"
	end

	if not same_attacker(swing) then
		return book_monster_without_attacker(swing, result)
	end

	local blackboard = BLACKBOARDS[attacker]
	local same_enemy = blackboard ~= nil and blackboard == swing.blackboard

	if through_block and same_enemy then
		blackboard.hit_through_block = true
	end

	local status = ScriptUnit.has_extension(target, "status_system")
	local knocked_down = status and status.knocked_down
	local dealt_damage = false

	if result == "hit" then
		AiUtils.damage_target(target, attacker, action, action.damage)

		dealt_damage = true

		if not knocked_down then
			push_player(attacker, target, attack.player_push_speed, attack.player_push_speed_z, attack.catapult_player)
		end
	elseif result == "blocked" then
		if action.blocked_damage then
			AiUtils.damage_target(target, attacker, action, action.blocked_damage)

			dealt_damage = true
		end

		if not knocked_down then
			push_player(attacker, target, attack.player_push_speed_blocked, attack.player_push_speed_blocked_z, attack.catapult_player)
		end
	else
		push_player(attacker, target, attack.player_push_speed_blocked, attack.player_push_speed_blocked_z, false)
	end

	-- The attack's own follow-up (the rat ogre's notes that it dealt damage), only while the enemy is in that attack.
	if attack.hit_player_func and same_enemy and HEALTH_ALIVE[attacker] and in_monster_attack(swing, blackboard) then
		local ok, message = pcall(attack.hit_player_func, attacker, blackboard, target, action, attack, dealt_damage)

		if not ok then
			pc.print("host swing=%d: the attack's hit_player_func failed: %s", swing.id, tostring(message))
		end
	end

	-- In a window the player is one the arm has hit, as for the node's own hits (:941).
	local data = same_enemy and blackboard.continous_overlap_data
	local window_units = swing.group and swing.group.window_units

	if data and window_units and data.hit_units == window_units then
		window_units[target] = true
	end

	return result == "hit" and "booked" or "blocked results booked"
end

-- Family E2: what BTMeleeSlamAction.anim_cb_damage (bt_melee_slam_action.lua:169 to :200) does for one player its
-- capsule found, for that player's answer: a hit, a disabled player's too, deals the slam's damage; a block pushes the
-- player back and deals the blocked damage; a shield's ranged block only pushes. Then the slam's hit_player_func for any
-- damage. The player's own screen played the shield's block and told the host itself (DamageUtils.check_ranged_block).
local function book_slam(swing, result)
	local target = swing.target
	local attacker = swing.attacker
	local action = swing.action

	if not Unit.alive(target) then
		return "target gone"
	end

	if not same_attacker(swing) then
		return book_monster_without_attacker(swing, result)
	end

	local blackboard = BLACKBOARDS[attacker]
	local damage = nil

	if result == "hit" then
		damage = action.damage
	else
		local locomotion = ScriptUnit.has_extension(target, "locomotion_system")

		if locomotion and action.player_push_speed_blocked then
			locomotion:add_external_velocity(action.player_push_speed_blocked * Vector3.normalize(POSITION_LOOKUP[target] - POSITION_LOOKUP[attacker]))
		end

		if result == "blocked" then
			damage = action.blocked_damage
		end
	end

	if damage and action.hit_player_func and blackboard and blackboard == swing.blackboard and HEALTH_ALIVE[attacker] and in_monster_attack(swing, blackboard) then
		local ok, message = pcall(action.hit_player_func, attacker, blackboard, target, damage)

		if not ok then
			pc.print("host swing=%d: the slam's hit_player_func failed: %s", swing.id, tostring(message))
		end
	end

	if damage then
		AiUtils.damage_target(target, attacker, action, damage)
	end

	return result == "hit" and "booked" or result == "blocked" and "blocked results booked" or "shield push booked"
end

-- Family E1, the chaos spawn's grab (D67): its arm grabs the first player it reaches, through a block too
-- (breed_chaos_spawn.lua:860). The first answer that says it reached its player is booked, as one leap pins one player
-- (D54), while the spawn is alive, not staggered, still in that attack and holding nobody: the block or the damage, then
-- the attack's own hit_player_func, which grabs them unless they are disabled or invisible (breed_chaos_spawn.lua:863),
-- and the arm's test stops, as at the node's own first hit (bt_melee_overlap_attack_action.lua:880). A disabled or
-- invisible player is hit all the same, as in vanilla, and only the grab is refused. The tree's leave hook
-- (check_if_victim_was_grabbed, bt_leave_hooks.lua:13) then takes the spawn to the chew, smash or throw, all the host's.
-- A later answer is refused. Either way the client hears of it, and undoes the grab it showed if refused.
local function book_grab(swing, result, multiplier, improved, direction)
	local attacker = swing.attacker
	local target = swing.target
	local blackboard = BLACKBOARDS[attacker]
	local status = Unit.alive(target) and ScriptUnit.has_extension(target, "status_system")
	local refused = nil
	local outcome = nil -- what was booked, if anything

	if not status then
		refused = "target gone"
	elseif not same_attacker(swing) or not HEALTH_ALIVE[attacker] then
		refused = "the spawn is dead"
	elseif not blackboard or blackboard ~= swing.blackboard then
		refused = "the spawn is gone"
	elseif blackboard.stagger then
		refused = "the spawn is staggered"
	elseif not in_monster_attack(swing, blackboard) then
		refused = "the grab was over"
	elseif blackboard.victim_grabbed then
		refused = "it holds someone already"
	else
		local action = swing.action
		local attack = swing.attack
		local takeable = not status:is_disabled() and not status:is_invisible()

		if result == "blocked" then
			outcome = book_block(swing, multiplier, improved, direction, nil)
		else
			AiUtils.damage_target(target, attacker, action, action.damage)

			outcome = "booked"
		end

		local ok, message = pcall(attack.hit_player_func, attacker, blackboard, target, action, attack, result == "hit")

		if not ok then
			pc.print("host swing=%d: the grab's hit_player_func failed: %s", swing.id, tostring(message))
		end

		if blackboard.victim_grabbed ~= target then
			refused = takeable and "the grab didn't take" or "the game wouldn't take them now"
		end

		local data = blackboard.continous_overlap_data

		if data then
			data.perform_overlap = false
		end
	end

	mod:network_send("pc_reaction_ack", swing.peer, pc.VERSION, "grab", swing.id, refused and "rejected" or "applied", refused or "")
	pc.count(not refused and "host_grab_booked" or outcome and "host_grab_hit_only" or "host_grab_refused")

	if refused then
		pc.count("host_grab_refused_spawn, " .. refused .. ":")
	end

	if not refused then
		return outcome .. ", grabbed"
	end

	return outcome and outcome .. ", not grabbed: " .. refused or "refused: " .. refused
end

-- Family E3: BTChargeAttackAction._push_player (bt_charge_attack_action.lua:531), with whether the player is the
-- charge's target from the swing, since the charge may be over by the time its answer arrives: pushed away from the
-- charger, harder after a block, or for the minotaur's other targets thrown (catapult_on_push_other_targets).
local function charge_push(attacker, target, action, aimed, blocked)
	local speed = action.dodge_past_push_speed

	if not speed then
		return
	end

	local velocity = speed * Vector3.normalize(POSITION_LOOKUP[target] - POSITION_LOOKUP[attacker])

	if not aimed and action.catapult_on_push_other_targets then
		Vector3.set_z(velocity, action.catapult_on_push_z or 3)
		StatusUtils.set_catapulted_network(target, true, velocity)

		return
	end

	if blocked and action.blocked_velocity_scale then
		velocity = velocity * action.blocked_velocity_scale
	end

	local locomotion = ScriptUnit.has_extension(target, "locomotion_system")

	if locomotion then
		locomotion:add_external_velocity(velocity)
	end
end

-- Family E3: what BTChargeAttackAction._hit_player (bt_charge_attack_action.lua:553) and the radius's push (:482) do for
-- one player, for that player's answer. The target, hit or blocked with a weapon, is knocked down or thrown
-- (_charged_at_player, :517), and takes the damage unless it blocked; after a shield's block it is pushed. Anyone else
-- the charge reached is pushed (the minotaur's thrown) and takes no damage. "pushed": only the push aside. A block
-- shows first as check_block shows it, unless weapons can't block the charge (the minotaur's); its recoil, the
-- bestigor's, is the host's. While the charge is in its run, the player goes into its lists, and a hit on its target
-- that arrives before the host's look starts the impact too (D65).
local function book_charge(swing, result, multiplier, improved, direction)
	local target = swing.target
	local attacker = swing.attacker
	local action = swing.action

	if not Unit.alive(target) then
		return "target gone"
	end

	if not same_attacker(swing) then
		return book_monster_without_attacker(swing, swing.aimed and result or "push")
	end

	local blackboard = BLACKBOARDS[attacker]
	local current = blackboard ~= nil and HEALTH_ALIVE[attacker] and in_monster_attack(swing, blackboard)
	local status = ScriptUnit.has_extension(target, "status_system")
	local knocked_down = status and status.knocked_down
	local outcome = nil

	if (result == "blocked" or result == "shield") and not action.unblockable_by_normal_blocks then
		outcome = book_block(swing, multiplier, improved, direction, nil)
	end

	if result == "pushed" then
		charge_push(attacker, target, action, swing.aimed, false)

		if current and type(blackboard.pushed_units) == "table" then
			blackboard.pushed_units[target] = true
		end

		return "push booked"
	end

	if swing.aimed and result ~= "shield" then
		if result == "hit" then
			AiUtils.damage_target(target, attacker, action, action.damage)
		end

		if action.player_push_speed and not knocked_down and blackboard then
			BTChargeAttackAction._charged_at_player(BTChargeAttackAction, attacker, target, blackboard, action)

			-- The charge's leave takes the knock-down's status back (:144), which monsters' target choice reads
			-- (target_selection_utils.lua:1425). Once it has left, the status goes at once; the player's own
			-- knocked-down state ends by its own timer (player_character_state_charged.lua:133).
			if not current and not action.catapult_player then
				StatusUtils.set_charged_network(target, false)
			end
		end
	elseif action.player_push_speed and not knocked_down then
		charge_push(attacker, target, action, swing.aimed, result ~= "hit")
	end

	local booked = not swing.aimed and "pushed, not its target" or result == "hit" and "booked" or result == "blocked" and "charged at through the block" or "pushed after the shield"

	if current then
		if type(blackboard.hit_units) == "table" then
			blackboard.hit_units[target] = true
		end

		-- The original starts the impact for a hit on its target (:428), blocked or not.
		local group = swing.group

		if swing.aimed and not group.impact_started and charge_can_impact(blackboard) then
			group.impact_started = "client"

			BTChargeAttackAction._start_impact(BTChargeAttackAction, attacker, blackboard, true, false, nil)
			pc.count("host_charge_client_impact")
			pc.log("host swing=%d enemy=%s charge impact started by its target's %s (T22): the host's charger %.2f m from them", swing.id, swing.breed_name, result, Vector3.distance(POSITION_LOOKUP[attacker], POSITION_LOOKUP[target]))

			booked = booked .. ", impact started"
		end
	end

	return outcome and outcome .. ", " .. booked or booked
end

-- Family E4: what BTChampionAttackAction._deal_damage (bt_champion_attack_action.lua:767) does for one player it reached,
-- for that player's answer: through a block the blocked push and the blocked damage, else the damage; then the throw
-- with the attack's shove_speed, through a block too (_catapult_player, :872). The player is one the attack has hit,
-- which stops its turning (:390). Every answer is booked, so a block no longer ends the hits of that frame on the
-- players after the blocker (question 3 of the build 6 notes, D69). A block itself is booked first by book_block.
local function book_champion(swing, result)
	local target = swing.target
	local attacker = swing.attacker
	local action = swing.action

	if not Unit.alive(target) then
		return "target gone"
	end

	if not same_attacker(swing) then
		return book_monster_without_attacker(swing, result)
	end

	local blackboard = BLACKBOARDS[attacker]

	if blackboard and HEALTH_ALIVE[attacker] and in_monster_attack(swing, blackboard) and type(blackboard.hit_players) == "table" then
		blackboard.hit_players[target] = true
	end

	local direction = Vector3.normalize(POSITION_LOOKUP[target] - POSITION_LOOKUP[attacker])

	if result == "blocked" then
		local locomotion = ScriptUnit.has_extension(target, "locomotion_system")

		if action.player_push_speed_blocked and locomotion then
			locomotion:add_external_velocity(action.player_push_speed_blocked * direction)
		end

		if action.blocked_damage then
			AiUtils.damage_target(target, attacker, action, action.blocked_damage)
		end
	else
		AiUtils.damage_target(target, attacker, action, action.damage)
	end

	local shove_speed = action.shove_speed

	if action.impact_shove_multiplier and blackboard and blackboard.locomotion_extension then
		shove_speed = Vector3.length(blackboard.locomotion_extension:current_velocity()) * action.impact_shove_multiplier
	end

	if shove_speed and action.shove_z_speed then
		BTChampionAttackAction._catapult_player(BTChampionAttackAction, attacker, shove_speed, action.shove_z_speed, target, result == "blocked", direction)
	end

	return result == "hit" and "booked" or "blocked results booked"
end

-- Family E, the rat ogre's jump slam. Frame 1, its target's hit, as the game's generic damage frame books family A's
-- (book_hit); frame 2, the throw of a player within its radius, with the node's own catapult from where the host's copy
-- landed (BTJumpSlamImpactAction.catapult_player, bt_jump_slam_impact_action.lua:78), without its radius test: that
-- player's screen found them within its own copy's radius and has shown it (D62, D5).
local function book_jump(swing, frame, result, multiplier, improved, direction, through_block)
	if frame == 1 then
		if result == "hit" then
			return book_hit(swing, through_block)
		elseif result == "blocked" then
			return book_block(swing, multiplier, improved, direction, nil)
		end

		return "nothing to book"
	end

	local target = swing.target
	local attacker = swing.attacker
	local action = swing.action
	local group = swing.group
	local landing = group and group.landing and group.landing:unbox() or Unit.alive(attacker) and POSITION_LOOKUP[attacker]

	if result ~= "pushed" or not action.catapulted_player_speed then
		return "nothing to book"
	elseif not Unit.alive(target) then
		return "target gone"
	elseif not landing then
		return "attacker gone"
	end

	BTJumpSlamImpactAction.catapult_player(target, landing, math.huge, action.catapulted_player_speed)

	return "throw booked"
end

-- Family E, the exalted champion's axe (D68): what BTThrowWeaponAction.check_overlap (bt_throw_weapon_action.lua:286)
-- does for one player it reached, for that player's answer: they are thrown away from the axe (pushed, if the throw
-- doesn't catapult), through a block too, then take the damage unless they blocked. The player is one the throw has
-- hit. A block shows as check_block shows it.
local function book_axe(swing, result, multiplier, improved, direction)
	local target = swing.target
	local attacker = swing.attacker
	local action = swing.action

	if not Unit.alive(target) then
		return "target gone"
	end

	if not same_attacker(swing) then
		return book_monster_without_attacker(swing, result)
	end

	local blackboard = BLACKBOARDS[attacker]
	local current = blackboard ~= nil and HEALTH_ALIVE[attacker] and in_monster_attack(swing, blackboard)
	local axe = current and blackboard.thrown_unit
	local feet = POSITION_LOOKUP[target]
	local from = axe and Unit.alive(axe) and Unit.local_position(axe, 0) or POSITION_LOOKUP[attacker]
	local velocity = (action.push_speed or 0) * Vector3.normalize(feet - Vector3(from.x, from.y, feet.z))

	if action.push_speed_z then
		Vector3.set_z(velocity, action.push_speed_z)
	end

	if action.catapult_players then
		StatusUtils.set_catapulted_network(target, true, velocity)
	else
		local locomotion = ScriptUnit.has_extension(target, "locomotion_system")

		if locomotion then
			locomotion:add_external_velocity(velocity)
		end
	end

	if current and type(blackboard.hit_units) == "table" then
		blackboard.hit_units[target] = true
	end

	if result == "blocked" then
		return "thrown, " .. book_block(swing, multiplier, improved, direction, nil)
	end

	AiUtils.damage_target(target, attacker, action, action.damage)

	return "booked"
end

-- Family E: one modded player's answer for a monster's or lord's attack (D61). frame: which of the swing's frames it
-- answers (the jump slam's 1 is its target's hit, its 2 the throw).
local function book_monster(swing, frame, result, multiplier, improved, direction, through_block)
	if swing.group and swing.group.grab then
		-- The grab ignores shields (ignore_shield_block), so no screen says "shield" for it.
		if result == "shield" or result == "pushed" then
			return "nothing to book"
		end

		return book_grab(swing, result, multiplier, improved, direction)
	end

	local kind = swing.kind

	if kind == "charge" then
		return book_charge(swing, result, multiplier, improved, direction)
	elseif kind == "jump" then
		return book_jump(swing, frame, result, multiplier, improved, direction, through_block)
	elseif result == "pushed" or result == "shield" and (kind == "champion" or kind == "axe") then
		-- Only a charge and a jump slam push or throw without a hit, and neither a lord's attack nor the axe tries a
		-- shield's block, so no screen says these for them.
		return "nothing to book"
	elseif kind == "champion" then
		local outcome = result == "blocked" and book_block(swing, multiplier, improved, direction, nil) or nil
		local booked = book_champion(swing, result)

		return outcome and outcome .. ", " .. booked or booked
	elseif kind == "axe" then
		return book_axe(swing, result, multiplier, improved, direction)
	end

	-- A block shows as DamageUtils.check_block shows it on the host. A slam's shield block isn't a melee block at all
	-- (bt_melee_slam_action.lua:182), and the player's own screen has sent it already.
	local outcome = nil

	if result == "blocked" or result == "shield" and swing.kind ~= "slam" then
		outcome = book_block(swing, multiplier, improved, direction, nil)
	end

	local booked = swing.kind == "slam" and book_slam(swing, result) or book_overlap(swing, result, through_block)

	return outcome and outcome .. ", " .. booked or booked
end

-- Family F: the game's own filter for who this disabler can take (ai_utils.lua): the packmaster's and the leech's
-- nodes check theirs every frame (bt_pack_master_attack_action.lua:59, bt_corruptor_grab_action.lua:83), and the
-- leap's sphere takes only a player the gutter runner's accepts (bt_crazy_jump_action.lua:425), which alone knows
-- whether another special has disabled them. The pin that follows checks it too, but lets a downed player through
-- (bt_target_pounced_action.lua:27), which the sphere never takes (D57 review).
local function takes_now(kind, attacker, target, blackboard)
	if kind == "hook" then
		return AiUtils.is_of_interest_to_packmaster(attacker, target) == true
	elseif kind == "grab" then
		return AiUtils.is_of_interest_to_corruptor(attacker, target) == true
	end

	return AiUtils.is_of_interest_to_gutter_runner(attacker, target, blackboard) == true
end

-- Family F: a hook, grab or pounce that landed on its target's screen (D52), where it already shows (D53). The
-- disabler goes on as vanilla does when its own test finds the player: the pull, the grab or the pin. Only while it
-- still can here: alive, not staggered, still in that attack, and a player the game's filter would take. Either way
-- the client hears of it, and undoes what it showed if the host refused.
local function book_disabler(swing)
	local attacker = swing.attacker
	local target = swing.target
	local blackboard = BLACKBOARDS[attacker]
	local refused = nil

	if not Unit.alive(target) then
		refused = "target gone"
	elseif not same_attacker(swing) or not HEALTH_ALIVE[attacker] then
		refused = "the special is dead"
	elseif not blackboard or blackboard ~= swing.blackboard then
		refused = "the special is gone"
	elseif blackboard.stagger then
		refused = "the special is staggered"
	elseif not takes_now(swing.kind, attacker, target, blackboard) then
		refused = "the game wouldn't take them now"
	elseif swing.kind == "hook" then
		if blackboard.active_node ~= BTPackMasterAttackAction or blackboard.action ~= swing.action or blackboard.drag_target_unit ~= target or blackboard.attack_aborted then
			refused = "the hook was over"
		else
			-- What the damage frame and attack_success do for a hook that lands (animation_callback_templates.lua:216,
			-- bt_pack_master_attack_action.lua:110): the damage (none, for the packmaster), then run goes on to the pull.
			AiUtils.damage_target(target, attacker, swing.action, swing.action.damage)

			blackboard.attack_success = true
		end
	elseif swing.kind == "grab" then
		if blackboard.active_node ~= BTCorruptorGrabAction or blackboard.action ~= swing.action or blackboard.corruptor_target ~= target or blackboard.grabbed_unit or blackboard.attack_aborted then
			refused = "the grab was over"
		else
			-- What grab_player does for a grab that lands (bt_corruptor_grab_action.lua:274); run grabs the player next.
			blackboard.grabbed_unit = target
			blackboard.attack_success = true
		end
	else
		local group = swing.group

		if not group or leaps[attacker] ~= group or group.left or group.pounced or blackboard.jump_data ~= group.jump_data then
			refused = "the leap was over"
		else
			group.pounce = target
			group.pounced = true
		end
	end

	mod:network_send("pc_reaction_ack", swing.peer, pc.VERSION, "grab", swing.id, refused and "rejected" or "applied", refused or "")
	pc.count(refused and "host_grab_refused" or "host_grab_booked")

	-- By kind and reason, for the stats, which a host whose debug log is off writes too (the 2026-12-02 playtest's was).
	if refused then
		pc.count("host_grab_refused_" .. tostring(swing.kind) .. ", " .. refused .. ":")
	end

	return refused and "refused: " .. refused or "booked"
end

local function valid_answer(id, frame, result, multiplier, improved, direction, through_block, distance, angle, recoil_anim, has_position, x, y, z, yaw)
	return type(id) == "number" and type(frame) == "number" and frame >= 1 and frame <= MAX_FRAMES and frame == math.floor(frame)
		and RESULTS[result] == true and type(multiplier) == "number" and multiplier == multiplier and multiplier >= 0 and multiplier <= 100
		and type(improved) == "boolean" and type(direction) == "string" and #direction <= MAX_DIRECTION_LENGTH
		and type(through_block) == "boolean" and type(distance) == "number" and type(angle) == "number"
		and type(recoil_anim) == "string" and #recoil_anim <= MAX_ANIMATION_LENGTH and type(has_position) == "boolean"
		and type(x) == "number" and type(y) == "number" and type(z) == "number" and type(yaw) == "number"
		and x == x and y == y and z == z and yaw == yaw
end

local function player_name(peer)
	local player = Managers.player and Managers.player:player_from_peer_id(peer)

	return player and player:name() or tostring(peer)
end

host.player_name = player_name

-- fingerprint: the client's fingerprint of its enemy data (Compat.lua). Only a client whose enemy data is the host's
-- decides its own hits (D34). From build 6.2 (D72) a client whose data differs gets a round that copies this host's
-- data to it (Compat.lua, which also tells both players when it differs or matches again).
mod:network_register("pc_hello", function (sender, version, attacks, fingerprint)
	-- A host that has switched itself off no longer applies what its clients decide, so it stops replying: they stop
	-- judging within pc.PEER_EXPIRY, as they do when they switch themselves off (D57 review, G1-1).
	if not pc.is_server() or pc.broken then
		return
	end

	if version == pc.VERSION then
		local own = pc.compat.fingerprint()
		local matched = type(fingerprint) == "string" and fingerprint == own
		local record = peers[sender] or {}

		record.t = pc.clock()
		record.attacks = attacks == true
		record.matched = matched
		peers[sender] = record

		pc.guard("host enemy data", pc.compat.host_hello, sender, fingerprint, own, matched, player_name(sender))

		-- Build 6.2: whether this host takes that client's hits on the enemy types its round copied, although its
		-- fingerprint differs.
		local partial = not matched and pc.compat.host_partial(sender) or false

		-- The client predicts nothing until it hears this: only a host with the same build applies what it decides.
		-- It also learns the host's fingerprint and difficulty mods, and whether its own fingerprint matched.
		mod:network_send("pc_hello_reply", sender, pc.VERSION, own, pc.compat.active_toggles(), matched, partial)
	elseif not mismatched[sender] then
		mismatched[sender] = true

		local player = Managers.player and Managers.player:player_from_peer_id(sender)
		local name = player and player:name() or tostring(sender)

		pc.say("%s runs a different build of Ping Compensation, so the game judges them as vanilla. Compare builds with /pingcomp version.", name)
	end
end)

mod:network_register("pc_swing_answer", function (sender, version, id, frame, result, multiplier, improved, direction, through_block, distance, angle, recoil_anim, has_position, x, y, z, yaw)
	if not pc.is_server() or not pc.in_game() or version ~= pc.VERSION then
		return
	end

	if not valid_answer(id, frame, result, multiplier, improved, direction, through_block, distance, angle, recoil_anim, has_position, x, y, z, yaw) then
		pc.count("host_rejected")
		pc.print("host rejected a malformed answer from %s", player_name(sender))

		return
	end

	local swing = swings[id]

	-- Unknown swing, someone else's swing, one the host already judged itself, or a second answer for the same frame.
	if not swing or swing.peer ~= sender or swing.host_judged or swing.answers[frame] then
		pc.count("host_ignored")

		return
	end

	swing.answers[frame] = result
	swing.answered = true

	-- A client that can't judge a swing (it can't find the attack or the enemy, or a lord's wave's points) leaves it to
	-- the host, as a client gone quiet does: the host's own test reaches that player from now on.
	if result == "unjudged" then
		swing.host_judged = true

		pc.count("host_judged_unjudged")
	end

	local outcome = "nothing to book"

	-- What follows books what the client reported, which the damage-alone log leaves out (host.damage_alone).
	host.booking = true

	if swing.family == "E" then
		if result == "hit" or result == "blocked" or result == "shield" or result == "pushed" then
			-- For the log line of a recoil left to the host (a bulwark's, after a block of its running attack).
			swing.blocked_frame_t = swing.frame_t[frame]
			outcome = book_monster(swing, frame, result, multiplier, improved, direction, through_block)
		end
	elseif result == "hit" then
		if swing.family == "C" then
			outcome = book_box(swing, false, through_block)
		elseif swing.family == "D" then
			outcome = book_shove(swing)
		elseif swing.family == "F" then
			outcome = book_disabler(swing)
		else
			outcome = book_hit(swing, through_block)
		end
	elseif result == "blocked" and swing.family ~= "F" then
		-- A disabler's hook, grab or pounce can't be blocked, so a client never says so.
		local recoil = recoil_anim ~= "" and {
			anim = recoil_anim,
			position = has_position and Vector3(x, y, z) or nil,
			yaw = yaw,
			frame_t = swing.frame_t[frame],
		} or nil

		-- For the log line of a recoil left to the host (HostReactions.recoil_ended).
		swing.blocked_frame_t = swing.frame_t[frame]
		outcome = book_block(swing, multiplier, improved, direction, recoil)

		-- An elite's sweep still does its blocked damage, catapult and push after a block.
		if swing.family == "C" then
			outcome = outcome .. ", " .. book_box(swing, true, false)
		end
	end

	host.booking = false

	local t = pc.now()
	local frame_t = swing.frame_t[frame]
	local would = swing.would[frame] or "n/a"

	pc.count("host_answers")
	pc.count("host_" .. result)

	if frame_t then
		pc.count("host_answer_time_sum", t - frame_t)
		pc.count("host_answer_time_n")
	end

	-- The combo step held the end of its animation for this answer (D15).
	if swing.wait_t and not swing.guessed then
		pc.count("host_combo_wait_sum", t - swing.wait_t)
		pc.count("host_combo_wait_n")
	end

	-- A cut-short swing never reached the client's damage frame, so it has no verdict to compare.
	local disagree = would ~= "n/a" and would ~= "unknown" and result ~= "cut" and result ~= "unjudged" and would ~= result
		and not (would == "aborted" and result == "miss") and not (would == "blocked" and result == "shield")

	if disagree then
		pc.count("host_disagree")
	end

	if pc.debug then
		local ping = pc.network():ping_by_peer(sender)

		pc.log("host swing=%d enemy=%s attack=%s%s frame=%d answer=%s host_would=%s outcome=%s answer_after=%s ping=%s client_distance=%.2f client_angle=%.1f%s", swing.id, swing.breed_name, tostring(swing.action.name), swing.step_name and "/" .. swing.step_name or "", frame, result, would, outcome,
			frame_t and string.format("%.3fs", t - frame_t) or "n/a", type(ping) == "number" and string.format("%.0fms", ping * 1000) or "n/a", distance, angle,
			swing.wait_t and string.format(" combo_wait=%s", swing.guessed and "ran out" or string.format("%.3fs", t - swing.wait_t)) or swing.grab_wait_t and string.format(" grab_wait=%.3fs", t - swing.grab_wait_t) or "")

	end

	if disagree and pc.echo then
		pc.chat("swing %d (%s): client says %s, host would have said %s", swing.id, swing.breed_name, result, would)
	end
end)

mod:hook_safe("BTAttackAction", "enter", function (self, unit, blackboard, t)
	if pc.broken or not pc.is_server() or not pc.in_game() then
		return
	end

	-- BTAttackAction.leave clears blackboard.attack_anim before a recoil begins, and recoil cues are looked up and
	-- measured by the attack that was blocked (Timings.lua, D43).
	pc.host_reactions.note_attack(unit, blackboard.attack_anim)
	announce(unit, blackboard, "A")
end)

-- Family B: every step of a frenzy combo starts here, the first from enter and the rest from run.
mod:hook_safe("BTComboAttackAction", "_start_attack", function (self, unit, blackboard, t, action, attack_name)
	if pc.broken or not pc.is_server() or not pc.in_game() then
		return
	end

	announce(unit, blackboard, "B", attack_name)
end)

-- Family C (D49): an elite's sweep or overhead starts here, with its animation already played and noted.
mod:hook_safe("BTStormVerminAttackAction", "enter", function (self, unit, blackboard, t)
	if pc.broken or not pc.is_server() or not pc.in_game() then
		return
	end

	announce_box(unit, blackboard)
end)

-- Family D (D49): an elite's shove.
mod:hook_safe("BTStormVerminPushAction", "enter", function (self, unit, blackboard, t)
	if pc.broken or not pc.is_server() or not pc.in_game() then
		return
	end

	announce(unit, blackboard, "D")
end)

-- Family E1 (D61): every overlap attack of a monster or lord starts here, and every step of a combo.
mod:hook_safe("BTMeleeOverlapAttackAction", "_init_attack", function (self, unit, target_unit, blackboard, action, t, start_attack_index)
	if pc.broken or not pc.is_server() or not pc.in_game() then
		return
	end

	pc.guard("host overlap announce", host.announce_overlap, unit, blackboard, t)
end)

-- Family E2 (D61): a rat ogre's or chaos spawn's slam.
mod:hook_safe("BTMeleeSlamAction", "enter", function (self, unit, blackboard, t)
	if pc.broken or not pc.is_server() or not pc.in_game() then
		return
	end

	pc.guard("host slam announce", host.announce_slam, unit, blackboard, t)
end)

-- Family E, part (b): a charge, a lord's attack, the jump slam's landing and the axe's throw start here.
local E_ANNOUNCERS = {
	BTChargeAttackAction = "announce_charge",
	BTChampionAttackAction = "announce_champion",
	BTJumpSlamImpactAction = "announce_jump",
	BTThrowWeaponAction = "announce_axe",
}

for node_name, announcer in pairs(E_ANNOUNCERS) do
	mod:hook_safe(node_name, "enter", function (self, unit, blackboard, t)
		if pc.broken or not pc.is_server() or not pc.in_game() then
			return
		end

		pc.guard("host " .. announcer, host[announcer], unit, blackboard, t)
	end)
end

-- After a family E test the host ran with the modded players left out (host.overlap_skip): puts the skip back, notes
-- which of them the test found, for host_would, and passes the original's results through, however many there are.
local function overlap_test_done(name, scope, previous, ...)
	host.overlap_skip = previous

	pc.guard(name, host.overlap_noted, scope)

	return ...
end

-- Family E1: the host's own overlap test leaves out the players whose screens judge the attack (host.overlap_skip, used
-- by the overlap hook below) and notes which of them it would have reached. Everything but the original runs through
-- pc.guard.
mod:hook("BTMeleeOverlapAttackAction", "overlap_checks", function (func, self, unit, blackboard, physics_world, t, action, attack, oobb_pos, box_rot, box_size, hit_units, overlap_update_radius, ...)
	if pc.broken or not overlaps[unit] then
		return func(self, unit, blackboard, physics_world, t, action, attack, oobb_pos, box_rot, box_size, hit_units, overlap_update_radius, ...)
	end

	local ok, scope = pc.guard("host overlap frame", host.overlap_frame, unit, blackboard, attack, hit_units)

	if not ok or not scope then
		return func(self, unit, blackboard, physics_world, t, action, attack, oobb_pos, box_rot, box_size, hit_units, overlap_update_radius, ...)
	end

	local previous = host.overlap_skip

	host.overlap_skip = scope

	return overlap_test_done("host overlap verdicts", scope, previous, func(self, unit, blackboard, physics_world, t, action, attack, oobb_pos, box_rot, box_size, hit_units, overlap_update_radius, ...))
end)

-- Family E2: the same for a slam's capsule.
mod:hook("BTMeleeSlamAction", "anim_cb_damage", function (func, self, unit, blackboard, ...)
	if pc.broken or not overlaps[unit] then
		return func(self, unit, blackboard, ...)
	end

	local ok, scope = pc.guard("host slam frame", host.slam_frame, unit, blackboard)

	if not ok or not scope then
		return func(self, unit, blackboard, ...)
	end

	local previous = host.overlap_skip

	host.overlap_skip = scope

	return overlap_test_done("host slam verdicts", scope, previous, func(self, unit, blackboard, ...))
end)

-- After an overlap attack's push aside ran with the modded players left out (host.push_filter): puts the side's list
-- back, with no pc.guard, so that it happens even once the mod has switched itself off, and passes the original's
-- results through.
local function push_done(...)
	host.push_restore()

	return ...
end

-- Family E1: an overlap attack's push aside leaves out the modded players, whose own screens push them (host.push_filter).
mod:hook("BTMeleeOverlapAttackAction", "push_close_units", function (func, self, unit, blackboard, t, data, ...)
	if pc.broken or not pc.is_server() then
		return func(self, unit, blackboard, t, data, ...)
	end

	local ok, filtered = pc.guard("host push filter", host.push_filter, unit, blackboard)

	if not ok or not filtered then
		return func(self, unit, blackboard, t, data, ...)
	end

	return push_done(func(self, unit, blackboard, t, data, ...))
end)

-- Family E3: the charge's own test passes over the modded players its swings went to (host.charge_frame, charge_skip),
-- who come back out of its lists after it (charge_test_done), and it may start the impact for the look (D65).
mod:hook("BTChargeAttackAction", "_check_overlap", function (func, self, unit, blackboard, action, ...)
	if pc.broken or not overlaps[unit] then
		return func(self, unit, blackboard, action, ...)
	end

	local ok, scope = pc.guard("host charge test", host.charge_frame, unit, blackboard, action)

	if not ok or not scope then
		return func(self, unit, blackboard, action, ...)
	end

	charge_skip(scope)

	return charge_test_done(scope, func(self, unit, blackboard, action, ...))
end)

-- Family E4: a lord's attack deals its damage to every player it reached but the modded players its swings went to
-- (host.champion_frame, champion_filter). From build 6.1, the hit of an attack inside its enter, before attack_rotation
-- is set, leaves out every fresh modded player too (host.champion_enter_hit, enter_hit_filter), whose swings follow.
-- Everything but the original runs through pc.guard.
mod:hook("BTChampionAttackAction", "_deal_damage", function (func, self, unit, blackboard, action, self_pos, hit_actors, actor_count, is_animation_callback, ...)
	if pc.broken or not pc.is_server() or type(blackboard) ~= "table" or type(action) ~= "table" or type(hit_actors) ~= "table" or type(actor_count) ~= "number"
		or not overlaps[unit] and blackboard.attack_rotation ~= nil then
		return func(self, unit, blackboard, action, self_pos, hit_actors, actor_count, is_animation_callback, ...)
	end

	local ok, scope, filter = true, nil, champion_filter
	local kept, kept_count

	if overlaps[unit] then
		ok, scope = pc.guard("host lord's attack frame", host.champion_frame, unit, blackboard, action)
	end

	if ok and not scope and blackboard.attack_rotation == nil then
		ok, scope = pc.guard("host lord's attack in enter", host.champion_enter_hit, unit, blackboard, action)
		filter = enter_hit_filter
	end

	if ok and scope then
		ok, kept, kept_count = pc.guard("host lord's attack filter", filter, scope, hit_actors, actor_count)
	end

	if not ok or not scope then
		return func(self, unit, blackboard, action, self_pos, hit_actors, actor_count, is_animation_callback, ...)
	end

	return func(self, unit, blackboard, action, self_pos, kept, kept_count, is_animation_callback, ...)
end)

-- Family E, the jump slam: puts the skip back after its landing, with no pc.guard, and passes the original's results
-- through.
local function jump_done(previous, ...)
	host.jump_skip = previous

	return ...
end

-- Family E, the jump slam: its landing throws every player within its radius but the modded players its swings went to
-- (host.jump_impact, then the catapult hook below).
mod:hook("BTJumpSlamImpactAction", "jump_slam_impact", function (func, self, unit, blackboard, t, ...)
	if pc.broken or not overlaps[unit] then
		return func(self, unit, blackboard, t, ...)
	end

	local ok, scope = pc.guard("host jump landing", host.jump_impact, unit, blackboard)

	if not ok or not scope then
		return func(self, unit, blackboard, t, ...)
	end

	local previous = host.jump_skip

	host.jump_skip = scope

	return jump_done(previous, func(self, unit, blackboard, t, ...))
end)

-- Family E, the jump slam's throw (BTJumpSlamImpactAction.catapult_players, bt_jump_slam_impact_action.lua:70, a plain
-- function rather than a method): while host.jump_skip is set, its list leaves out the modded players whose own screens
-- judge it.
mod:hook("BTJumpSlamImpactAction", "catapult_players", function (func, unit_list, impact_position, radius, speed, ...)
	local scope = host.jump_skip

	if pc.broken or not scope or type(unit_list) ~= "table" then
		return func(unit_list, impact_position, radius, speed, ...)
	end

	local ok, kept = pc.guard("host jump throw filter", jump_filter, scope, unit_list, impact_position, radius)

	if not ok then
		return func(unit_list, impact_position, radius, speed, ...)
	end

	return func(kept, impact_position, radius, speed, ...)
end)

-- Family E, the axe (D68): its own test passes over the modded players its swing went to (host.axe_overlap).
mod:hook("BTThrowWeaponAction", "check_overlap", function (func, self, action, thrown_unit, unit, blackboard, target_unit, ...)
	if not pc.broken and overlaps[unit] then
		local ok, skip = pc.guard("host axe test", host.axe_overlap, unit, blackboard, thrown_unit, target_unit)

		if ok and skip then
			return
		end
	end

	return func(self, action, thrown_unit, unit, blackboard, target_unit, ...)
end)

-- Family F (D52): a disabler's hook, grab or pounce starts here.
for node_name, kind in pairs(pc.DISABLER_KINDS) do
	mod:hook_safe(node_name, "enter", function (self, unit, blackboard, t)
		if pc.broken or not pc.is_server() or not pc.in_game() then
			return
		end

		announce_disabler(unit, blackboard, kind)
	end)
end

-- Family F: the hook's answer is waited for (host.hook_hold). Runs everything but the original through pc.guard.
mod:hook("BTPackMasterAttackAction", "run", function (func, self, unit, blackboard, t, dt)
	if not pc.broken then
		pc.guard("host hook wait", host.hook_hold, unit, blackboard, t)
	end

	return func(self, unit, blackboard, t, dt)
end)

-- Family F: a modded target's screen judges the leech's grab, so vanilla's test is skipped (host.grab_overlap).
mod:hook("BTCorruptorGrabAction", "overlap_players", function (func, self, unit, t, dt, blackboard)
	if not pc.broken then
		local ok, skip = pc.guard("host grab test", host.grab_overlap, unit, blackboard, t)

		if ok and skip then
			return
		end
	end

	return func(self, unit, t, dt, blackboard)
end)

-- Family F: the grab's answer is waited for (host.grab_hold): vanilla's run mustn't see that the attack's animation
-- has ended until then.
mod:hook("BTCorruptorGrabAction", "run", function (func, self, unit, blackboard, t, dt)
	if pc.broken or not blackboard.attack_finished then
		return func(self, unit, blackboard, t, dt)
	end

	local ok, hold = pc.guard("host grab wait", host.grab_hold, unit, blackboard, t)

	if not ok or not hold then
		return func(self, unit, blackboard, t, dt)
	end

	blackboard.attack_finished = false

	local result = func(self, unit, blackboard, t, dt)

	blackboard.attack_finished = true

	return result
end)

-- Family F: the leap's sphere leaves out the modded players its swings went to (host.leap_skip, used up by the overlap
-- hook below).
mod:hook("BTCrazyJumpAction", "check_colliding_players", function (func, self, unit, blackboard, pos)
	if pc.broken then
		return func(self, unit, blackboard, pos)
	end

	local ok, skip = pc.guard("host leap filter", host.leap_skip_for, unit)

	if not ok or not skip then
		return func(self, unit, blackboard, pos)
	end

	host.leap_skip = skip

	local hit_unit = func(self, unit, blackboard, pos)

	host.leap_skip = nil

	return hit_unit
end)

-- Family F: a pounce a modded player's screen saw ends the leap with them as its target, as vanilla's run does when its
-- own test finds a player (bt_crazy_jump_action.lua:203), and a leap whose answers are due is held (host.leap_before).
mod:hook("BTCrazyJumpAction", "run", function (func, self, unit, blackboard, t, dt)
	if pc.broken or not leaps[unit] then
		return func(self, unit, blackboard, t, dt)
	end

	local ok, pounce, held = pc.guard("host leap wait", host.leap_before, unit, blackboard, t)

	if ok and pounce then
		return "done"
	end

	-- T30: held after a bump, so vanilla's run waits, or the hold has just ended.
	if ok and held then
		return held
	end

	local result = func(self, unit, blackboard, t, dt)

	if result == "failed" then
		local ok_bump, hold = pc.guard("host leap bump", host.leap_bumped, unit, blackboard, t)

		if ok_bump and hold then
			return "running"
		end
	end

	return result
end)

-- Family F: the leap is over, whichever way, so a later answer can't pin anyone.
mod:hook_safe("BTCrazyJumpAction", "leave", function (self, unit, blackboard, t, reason, destroy)
	local group = leaps[unit]

	if group and group.blackboard == blackboard and not group.left then
		group.left = true

		pc.guard("host leap log", host.leap_ended, unit, group, reason)
	end
end)

-- dropped: a set that gets the units left out, for family E's host_would.
local function without_skipped(actors, skip, dropped)
	local kept = {}

	for i = 1, #actors do
		local unit = Actor.unit(actors[i])

		if not unit or not skip[unit] then
			kept[#kept + 1] = actors[i]
		elseif dropped then
			dropped[unit] = true
		end
	end

	return kept, #kept
end

-- Family C: while host.box_skip is set, an elite's box test is running (bt_storm_vermin_attack_action.lua:393), and
-- its overlap leaves out the players whose own screens judge the swing. Only that one overlap, the one that looks for
-- player hit boxes (its 13th argument): host.box_skip is cleared as it is used. Family F: the same with host.leap_skip
-- for a gutter runner's leap test (bt_crazy_jump_action.lua:418), whose sphere looks for players' triggers (its 11th
-- argument). Family E: while host.overlap_skip is set, a monster's overlap test or slam is running
-- (BTMeleeOverlapAttackAction.overlap_checks, BTMeleeSlamAction.anim_cb_damage), and every overlap with its filter (the
-- 13th argument) leaves out the players whose screens judge it, for as long as that call runs. A mod:hook on an engine
-- function the whole game calls, so every other call goes straight through, and its own work runs through pc.guard.
mod:hook(PhysicsWorld, "immediate_overlap", function (func, ...)
	local skip = nil
	local dropped = nil

	if host.box_skip and select(13, ...) == "filter_player_hit_box_check" then
		skip = host.box_skip
		host.box_skip = nil
	elseif host.leap_skip and select(11, ...) == "filter_player_and_husk_trigger" then
		skip = host.leap_skip
		host.leap_skip = nil
	elseif host.overlap_skip and select(13, ...) == host.overlap_skip.filter then
		skip = host.overlap_skip.units
		dropped = host.overlap_skip.dropped
	elseif host.blast_skip and select(9, ...) == host.blast_skip.filter then
		-- Build 6.1: an enemy blast's one overlap (damage_utils.lua:1240).
		skip = host.blast_skip.units
		dropped = host.blast_skip.dropped
		host.blast_skip = nil
	else
		return func(...)
	end

	local actors, count = func(...)

	if type(actors) ~= "table" then
		return actors, count
	end

	local ok, kept, kept_count = pc.guard("host box filter", without_skipped, actors, skip, dropped)

	if ok then
		return kept, kept_count
	end

	return actors, count
end)

-- D15: while the step's next move waits for the client's answer, vanilla's run must not see that the step's
-- animation has ended. This is a mod:hook, so everything except the original call runs through pc.guard.
mod:hook("BTComboAttackAction", "run", function (func, self, unit, blackboard, t, dt)
	if pc.broken or not blackboard.attack_finished then
		return func(self, unit, blackboard, t, dt)
	end

	local ok, hold = pc.guard("host combo wait", host.combo_hold, unit, blackboard, t)

	if not ok or not hold then
		return func(self, unit, blackboard, t, dt)
	end

	blackboard.attack_finished = false

	local result = func(self, unit, blackboard, t, dt)

	blackboard.attack_finished = true

	return result
end)

-- While a swing is in host.suppress, vanilla's own damage frame stops at its reach test and never gets to the block
-- or the damage. Its bookkeeping before that point (cooldown, "the swing has passed") still runs.
mod:hook("DamageUtils", "check_distance", function (func, action, blackboard, attacker, target)
	local swing = host.suppress

	if swing and swing.attacker == attacker and swing.target == target and swing.action == action then
		return false
	end

	return func(action, blackboard, attacker, target)
end)

-- D56: damage the host books on a modded player that didn't come from that player's own report. Every attack the
-- mod doesn't judge on the player's screen yet shows up here (monsters until build 6, damage over time, falls), and so
-- does what follows a grab a client reported, such as the packmaster's drag and the leech's drain: the attacker's
-- action tells them apart. So one session's logs show every gap that is left.
function host.damage_alone(unit, attacker, amount, damage_type, source)
	local peer = host.client_judges(unit)

	if not peer or type(amount) ~= "number" or amount <= 0 then
		return
	end

	pc.count("host_damage_alone")
	pc.count("host_damage_alone_" .. tostring(source))

	if pc.debug then
		local breed = attacker and Unit.alive(attacker) and Unit.get_data(attacker, "breed")
		local blackboard = attacker and BLACKBOARDS[attacker]
		local action = blackboard and type(blackboard.action) == "table" and blackboard.action.name

		pc.log("host damage alone target=%s amount=%.2f type=%s source=%s attacker=%s action=%s", player_name(peer), amount, tostring(damage_type), tostring(source), breed and breed.name or attacker and "unit" or "none", tostring(action))
	end
end

-- The host books every player's damage on its own copy of their health (player_unit_health_extension.lua:530).
mod:hook_safe("PlayerUnitHealthExtension", "add_damage", function (self, attacker_unit, damage_amount, hit_zone_name, damage_type, hit_position, damage_direction, damage_source_name)
	if host.booking or pc.broken or not pc.is_server() or not pc.in_game() then
		return
	end

	pc.guard("host damage alone", host.damage_alone, self.unit, attacker_unit, damage_amount, damage_type, damage_source_name)
end)

-- T24 (D70 question 6): a monster walking into a player pushes them aside (AiUtils.push_intersecting_players with its
-- displace_players_data, ai_utils.lua:1452, from ai_breed_snippets.lua and perception_utils.lua), which reaches a
-- modded player a ping late. Until their own screens push them, the host counts and logs each such push on them: a
-- player it displaced in this call who wasn't before (:1510). The waves' pushes leave modded players out
-- (BossAreas.lua), so these are the monsters'.
local push_logged = {} -- enemy unit -> when its last such push was logged

local function monster_push_before(displaced_units)
	local before = nil

	for _, player in pairs(Managers.player:human_players()) do
		local player_unit = player.player_unit

		if player_unit and displaced_units[player_unit] == nil and host.client_judges(player_unit) then
			before = before or {}
			before[player_unit] = true
		end
	end

	return before
end

local function monster_push_after(unit, displaced_units, before)
	for player_unit in pairs(before) do
		if displaced_units[player_unit] ~= nil then
			local t = pc.now()
			local breed = Unit.alive(unit) and Unit.get_data(unit, "breed")

			pc.count("host_monster_pushes")

			if not push_logged[unit] or t - push_logged[unit] > 1 then
				push_logged[unit] = t

				local peer = host.client_judges(player_unit)

				pc.log("host monster push enemy=%s target=%s: pushed aside from the host's view, which reaches them a ping late (T24)", breed and breed.name or "unit", peer and player_name(peer) or "a player")
			end
		end
	end
end

mod:hook("AiUtils", "push_intersecting_players", function (func, unit, source_unit, displaced_units, data, t, dt, hit_func, ...)
	if pc.broken or next(peers) == nil or type(displaced_units) ~= "table" or not pc.is_server() then
		return func(unit, source_unit, displaced_units, data, t, dt, hit_func, ...)
	end

	local ok, before = pc.guard("host monster push", monster_push_before, displaced_units)

	if not ok or not before then
		return func(unit, source_unit, displaced_units, data, t, dt, hit_func, ...)
	end

	func(unit, source_unit, displaced_units, data, t, dt, hit_func, ...)

	pc.guard("host monster push", monster_push_after, unit, displaced_units, before)
end)

-- Every frame, from mod.update, before the game's frame (Ping Compensation.lua): the safety nets for a host test whose
-- original call failed, which must put a side's list back before the game rebuilds its frame tables
-- (SideManager.update_frame_tables, state_ingame.lua:809), and the upkeep that reads no position. The upkeep that runs
-- the game's own code goes after the game's pre_update (host.after_positions).
function host.update()
	host.suppress = nil
	host.box_skip = nil
	host.leap_skip = nil
	host.overlap_skip = nil
	host.jump_skip = nil
	host.blast_skip = nil
	host.booking = false

	-- A push aside whose original call failed leaves the side's list filtered; it comes back here.
	host.push_restore()

	if not pc.is_server() or not pc.in_game() then
		return
	end

	-- Build 6.1: its tests' scope and the side lists they filter, then its memory.
	if pc.boss_areas then
		pc.guard("host boss areas update", pc.boss_areas.host_update)
	end

	local t = pc.now()

	for unit, record in pairs(enter_hits) do
		if t - record.t > 1 then
			enter_hits[unit] = nil
		end
	end

	for unit, logged_t in pairs(push_logged) do
		if t - logged_t > 5 then
			push_logged[unit] = nil
		end
	end

	for id, swing in pairs(swings) do
		if t > swing.expires then
			-- The host's copy landed, the client never said anything, and the host didn't judge it either.
			if swing.frames > 0 and not swing.answered and not swing.host_judged then
				pc.count("host_unanswered")
				pc.count("host_unanswered_" .. swing.breed_name)
				pc.log("host swing=%d enemy=%s attack=%s was never answered", swing.id, swing.breed_name, tostring(swing.action.name))

				if pc.echo then
					pc.chat("swing %d (%s) was never answered by the client", swing.id, swing.breed_name)
				end
			end

			swings[id] = nil

			if by_attacker[swing.attacker] == swing then
				by_attacker[swing.attacker] = nil
			end

			local group = boxes[swing.attacker]

			if group and swing.group == group and group.swings[1] == swing then
				boxes[swing.attacker] = nil
			end

			local leap = leaps[swing.attacker]

			if leap and swing.group == leap and leap.swings[1] == swing then
				leaps[swing.attacker] = nil
			end

			local monster = overlaps[swing.attacker]

			if monster and swing.group == monster and monster.swings[1] == swing then
				overlaps[swing.attacker] = nil
			end
		end
	end
end

-- Every frame, after the game's StateIngame.pre_update (Ping Compensation.lua), once POSITION_LOOKUP is fresh: the
-- upkeep that runs the game's own code, which can read positions (DamageUtils.stagger_ai does, damage_utils.lua:3623):
-- the kills and troll downs clients decided, the staggers held for a blast's list and the enemy blasts that went to no
-- client.
function host.after_positions()
	if not pc.is_server() or not pc.in_game() then
		return
	end

	pc.guard("host reactions update", pc.host_reactions.update)
	pc.guard("host blasts update", pc.blasts.update)

	-- Build 6.1.
	if pc.enemy_blasts then
		pc.guard("host enemy blasts update", pc.enemy_blasts.host_update)
	end
end

function host.clear()
	peers = {}
	mismatched = {}
	swings = {}
	by_attacker = {}
	boxes = {}
	leaps = {}
	overlaps = {}
	host.suppress = nil
	host.box_skip = nil
	host.leap_skip = nil
	host.overlap_skip = nil
	host.jump_skip = nil
	host.blast_skip = nil
	host.booking = false
	host.push_restore()

	enter_hits = {}
	push_logged = {}

	pc.host_reactions.clear()
	pc.blasts.clear()

	if pc.areas then
		pc.areas.host_clear()
	end

	if pc.boss_areas then
		pc.boss_areas.host_clear()
	end

	if pc.enemy_blasts then
		pc.enemy_blasts.host_clear()
	end
end

function host.modded_peer_count()
	local count, matching = 0, 0

	for peer, record in pairs(peers) do
		if peer_is_fresh(peer) then
			count = count + 1

			if record.matched then
				matching = matching + 1
			end
		end
	end

	return count, matching
end
