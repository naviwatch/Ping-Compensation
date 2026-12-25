local mod = get_mod("Ping Compensation")
local pc = mod.pc

-- Client side of D53. When a disabler's hook, grab or pounce lands on this player's screen (Client.lua, family F), this
-- client puts its own player in the grabbed or pinned state at once, the way the host's status message would a round
-- trip later: it calls the same status setter the message's handler calls (StatusSystem.rpc_status_change_bool), so the
-- player's own character state machine, camera and animations do what they always do. Then:
--   * the host's own copy of that message (the echo) is dropped, because the setter would play the grab again, and so
--     is a leech's second "start_beam", which would draw the beam twice;
--   * a gutter runner is moved onto the player and held there every frame until the host's pin arrives, because a
--     pinned player moves with the gutter runner (GenericStatusExtension.set_pounced_down, generic_status_extension
--     .lua:1104), and the host's copy is still flying;
--   * if the host refuses (the special died or was staggered there first) or nothing confirms it within
--     pc.GRAB_CONFIRM, the client undoes it with the game's own release statuses. A hook's way out takes two of them, and
--     in vanilla only the host sends the second, which a host that never had the hook never does, so this screen does
--     (releasing, below).
-- The next steps (the drag, the hoist, the drain, the release) come from the host as in vanilla.
-- Build 6 (D67): a chaos spawn's grab (its tentacle_grab, family E) shows the same way, with its own grab animation on
-- this screen's copy of the spawn, whose echo is dropped too; the chew, smash and throw come from the host.

local disablers = {}

pc.disablers = disablers

-- The status each kind's echo carries (BTPackMasterInitialPullAction.enter, BTCorruptorGrabAction.run,
-- BTTargetPouncedAction.enter, and the chaos spawn's grab, breed_chaos_spawn.lua:870).
local ECHO_STATUS = {
	hook = "pack_master_pulling",
	grab = "chaos_corruptor_grabbed",
	pounce = "pounced_down",
	spawn = "grabbed_by_chaos_spawn",
}
local SPAWN_GRAB_ANIM = "attack_grab_player" -- the animation the spawn's grab plays on every machine (breed_chaos_spawn.lua:869)

-- Every status a hook goes through on its player. Any of them from the host means the host has the hook (or had it).
local HOOK_STATUSES = {
	pack_master_pulling = true,
	pack_master_dragging = true,
	pack_master_hoisting = true,
	pack_master_hanging = true,
	pack_master_dropping = true,
	pack_master_unhooked = true,
	pack_master_released = true,
}

-- The longest a hook undone here waits for the game's own release time, which is 1.5 s, or 4 s for a player knocked down
-- meanwhile (player_unit_status_settings.lua:120).
local RELEASE_LIMIT = 6

local shown = {} -- swing id -> what this screen shows
local by_unit = {} -- special unit -> the same record
local releasing = {} -- player unit -> the hook undone here that this screen still has to let them go from

local function position(unit)
	return POSITION_LOOKUP[unit] or Unit.world_position(unit, 0)
end

local function forget(record)
	shown[record.id] = nil

	if by_unit[record.unit] == record then
		by_unit[record.unit] = nil
	end
end

function disablers.active()
	return next(shown) ~= nil
end

-- Client.lua: the swing's hook, grab or pounce landed on this screen, and its answer has gone to the host. kind: the
-- swing's own (family F), or "spawn" for a chaos spawn's grab (family E).
function disablers.start(swing, unit, target, kind)
	local status = ScriptUnit.has_extension(target, "status_system")

	if not status or not Unit.alive(unit) or not Unit.alive(target) then
		return
	end

	local t = pc.now()

	kind = kind or swing.kind

	local record = {
		id = swing.id,
		kind = kind,
		unit = unit,
		go_id = swing.go_id,
		target = target,
		breed_name = swing.breed.name,
		started_t = t,
		deadline = t + pc.GRAB_CONFIRM,
		confirmed = false,
	}

	shown[record.id] = record
	by_unit[unit] = record

	if kind == "pounce" then
		-- The host's pounce teleports the gutter runner onto the player before it pins them (bt_target_pounced_action
		-- .lua:52). The player's own state then plays its jump_attack on both (player_character_state_pounced_down.lua:28).
		record.position = Vector3Box(position(target))
		Unit.set_local_position(unit, 0, record.position:unbox())
		status:set_pounced_down(true, unit)
	elseif kind == "hook" then
		status:set_pack_master("pack_master_pulling", true, unit)
	elseif kind == "spawn" then
		-- What the host's status message does (StatusSystem.rpc_status_change_bool): the player's own grabbed state
		-- holds them in the spawn's hand (player_character_state_grabbed_by_chaos_spawn.lua:54). And the spawn's own
		-- animation for it, as its hit_player_func plays it on every machine.
		status:set_grabbed_by_chaos_spawn(true, unit)
		Managers.state.entity:system("animation_system"):anim_event(unit, SPAWN_GRAB_ANIM, true)
	else
		status:set_grabbed_by_corruptor("chaos_corruptor_grabbed", true, unit)

		-- What the host's next message does on every machine (AISystem.rpc_set_corruptor_beam_state): the beam from the
		-- leech to the player, in place of the projectile.
		local beam = ScriptUnit.has_extension(unit, "ai_beam_effect_system")

		if beam and beam.set_state then
			beam:set_state("start_beam", target)

			record.beam = true
		end
	end

	pc.count("client_grab_shown")
	pc.log("client grab=%d enemy=%s kind=%s shown at once", record.id, record.breed_name, kind)
end

-- The game's own way out of each state, as the host's release messages do it (BTPackMasterAttackAction.leave,
-- BTCorruptorGrabAction.leave, BTTargetPouncedAction.leave, and BTLeaveHooks.check_if_victim_was_grabbed,
-- bt_leave_hooks.lua:22, for a chaos spawn's grab, which the player's grabbed state notices).
local function undo(record, reason, refusal)
	local target = record.target
	local unit = record.unit
	local status = Unit.alive(target) and ScriptUnit.has_extension(target, "status_system")

	if status then
		if record.kind == "hook" then
			if status.pack_master_grabber == unit then
				status:set_pack_master("pack_master_pulling", false, unit)

				-- That only starts the way out: the player is "unhooked" for the game's release time, and then the server
				-- alone makes them "released", which gives them back control (generic_status_extension.lua:416,
				-- player_character_state_grabbed_by_pack_master.lua:350). In the 2026-12-02 playtest the host had refused
				-- the hook, so it never did, and the player stayed stuck.
				releasing[target] = {
					id = record.id,
					breed_name = record.breed_name,
					t = pc.now(),
					deadline = pc.now() + RELEASE_LIMIT,
				}
			end
		elseif record.kind == "grab" then
			if status.grabbed_by_corruptor and status.corruptor_unit == unit then
				status:set_grabbed_by_corruptor("chaos_corruptor_released", false, unit)
			end
		elseif record.kind == "spawn" then
			if status.grabbed_by_chaos_spawn and status.grabbed_by_chaos_spawn_unit == unit then
				status:set_grabbed_by_chaos_spawn(false, unit)
			end
		elseif status.pounced_down and status.pouncer_unit == unit then
			status:set_pounced_down(false, unit)
		end
	end

	local beam = record.beam and Unit.alive(unit) and ScriptUnit.has_extension(unit, "ai_beam_effect_system")

	if beam and beam.set_state then
		beam:set_state("stop_beam", target)
	end

	forget(record)

	pc.count("client_grab_undone")
	pc.log("client grab=%d enemy=%s kind=%s undone: %s, after %.3fs%s", record.id, record.breed_name, record.kind, reason, pc.now() - record.started_t,
		refusal and refusal ~= "" and " reason=" .. refusal or "")
end

-- The last step out of a hook undone here: what the host's message would do once the game's release time has passed
-- (its status update clears that time on every machine). at_once: now, because nothing will run this again. Nothing is
-- left to do once the player's unit has gone, another hook has them, or the host has let them go.
local function finish_release(target, record, at_once)
	local status = Unit.alive(target) and ScriptUnit.has_extension(target, "status_system")

	if not status or status.pack_master_status ~= "pack_master_unhooked" or status.pack_master_grabber then
		releasing[target] = nil
	elseif at_once or not status.release_unhook_time or pc.now() > record.deadline then
		releasing[target] = nil
		status.release_unhook_time = nil
		status:set_pack_master("pack_master_released", false, nil)

		pc.count("client_hook_released")
		pc.log("client grab=%d enemy=%s kind=hook let go here, %.3fs after it was undone", record.id, record.breed_name, pc.now() - record.t)
	end
end

-- The host's acknowledgement of a grab this screen showed (Host.lua, book_disabler).
function disablers.acknowledged(id, result, refusal)
	local record = shown[id]

	if not record then
		return
	end

	if result == "applied" then
		pc.count("client_grab_applied")
	else
		pc.count("client_grab_refused")
		undo(record, "the host refused it", refusal)
	end
end

-- StatusSystem.rpc_status_change_bool from the host. Returns true to drop it: the echo of a grab or pin this screen
-- already shows. Anything else about this player and that special goes on to the game.
function disablers.status_message(status_id, status_bool, game_object_id, other_object_id)
	local unit_storage = Managers.state.unit_storage
	local target = unit_storage:unit(game_object_id)
	local special = unit_storage:unit(other_object_id)
	local record = special and by_unit[special]
	local status_name = NetworkLookup.statuses[status_id]
	local echo = record and record.target == target and status_bool and status_name == ECHO_STATUS[record.kind] and not record.confirmed

	-- A hook the host booked can go on without its pull: straight to the drag, with no room to pull (bt_pack_master
	-- _initial_pull_action.lua:111), or to the way out, if the packmaster was stopped first (bt_pack_master_attack_action
	-- .lua:34). Either way it is the host's to end, so this screen doesn't undo it when the pull never comes.
	if target and not echo and HOOK_STATUSES[status_name] then
		for _, hook in pairs(shown) do
			if hook.kind == "hook" and hook.target == target and not hook.confirmed then
				hook.confirmed = true

				pc.count("client_hook_without_pull")
				pc.log("client grab=%d enemy=%s kind=hook: the host sent %s=%s in place of its pull, after %.3fs", hook.id, hook.breed_name, status_name, tostring(status_bool), pc.now() - hook.started_t)
			end
		end
	end

	if echo then
		record.confirmed = true
		-- The host has it now: its gutter runner is on the player, and the host's next steps follow.
		record.position = nil

		pc.count("client_grab_confirmed")
		pc.log("client grab=%d enemy=%s kind=%s confirmed by the host after %.3fs", record.id, record.breed_name, record.kind, pc.now() - record.started_t)

		-- The pin's setter does nothing for a pin it already has (generic_status_extension.lua:1082), so that echo
		-- can go through; the others would play the grab again.
		return record.kind ~= "pounce"
	end

	return false
end

-- AISystem.rpc_set_corruptor_beam_state from the host. Returns true to drop the second start of a beam this screen
-- already started.
function disablers.beam_message(unit_id, state)
	local unit = Managers.state.unit_storage:unit(unit_id)
	local record = unit and by_unit[unit]

	if record and record.beam and state == "start_beam" and not record.beam_echoed then
		record.beam_echoed = true

		return true
	end

	return false
end

-- While a pin waits for the host, the host's animations for that gutter runner are from its own leap, still flying or
-- landing there. And a chaos spawn's grab animation, which this screen played as it showed the grab, would play again.
-- Returns true to drop the host's animation anim for that unit.
function disablers.holds(unit, anim)
	local record = by_unit[unit]

	if not record then
		return false
	end

	if record.kind == "spawn" then
		if anim == SPAWN_GRAB_ANIM and not record.anim_echoed then
			record.anim_echoed = true

			return true
		end

		return false
	end

	return record.kind == "pounce" and record.position ~= nil
end

-- Every frame after LocomotionSystem.update, which has just moved every enemy copy by the host's numbers.
function disablers.after_locomotion(t)
	for unit, record in pairs(by_unit) do
		if record.position then
			if Unit.alive(unit) and HEALTH_ALIVE[unit] then
				Unit.set_local_position(unit, 0, record.position:unbox())
			else
				record.position = nil
			end
		end
	end
end

function disablers.update()
	local t = pc.now()

	for _, record in pairs(shown) do
		if t > record.deadline then
			if record.confirmed then
				forget(record)
			else
				pc.count("client_grab_timeout")
				undo(record, "the host never confirmed it")
			end
		end
	end

	for target, record in pairs(releasing) do
		finish_release(target, record, false)
	end
end

-- Once the mod has switched itself off on this screen (Client.lua), nothing else would ever end a grab or pin shown at
-- once that the host hasn't confirmed, so it is undone; one the host has confirmed is the host's to end (D57 review). A
-- hook undone here is let go at once, since no later frame will.
function disablers.release_all(reason)
	for _, record in pairs(shown) do
		if record.confirmed then
			forget(record)
		else
			undo(record, reason)
		end
	end

	for target, record in pairs(releasing) do
		finish_release(target, record, true)
	end
end

function disablers.clear()
	shown = {}
	by_unit = {}
	releasing = {}
end

-- The host's status messages for players. Only while this screen shows a grab; everything except the original call
-- runs through pc.guard. "..." passes on whatever else the game sends: from 6.14 skip_third_person, which keeps a
-- Handmaiden's dash from fading them on other players' screens (status_system.lua:278).
mod:hook("StatusSystem", "rpc_status_change_bool", function (func, self, channel_id, status_id, status_bool, game_object_id, other_object_id, ...)
	if not pc.broken and next(shown) ~= nil and not pc.is_server() then
		local ok, drop = pc.guard("client grab echo", disablers.status_message, status_id, status_bool, game_object_id, other_object_id)

		if ok and drop then
			return
		end
	end

	-- A knock-down this screen showed at once (HitResults.lua, D62): the host's echo would knock the player down again
	-- once the knocked-down state has ended by itself (player_character_state_charged.lua:93).
	if not pc.broken and pc.hit_results and not pc.is_server() then
		local ok, drop = pc.guard("client knock-down echo", pc.hit_results.status_message, status_id, status_bool, game_object_id)

		if ok and drop then
			return
		end
	end

	-- A vortex's catch this screen shows (Areas.lua, D53): the host's echo is dropped, and its own vortex statuses for
	-- this player are those this screen sets itself.
	if not pc.broken and pc.areas and not pc.is_server() then
		local ok, drop = pc.guard("client vortex echo", pc.areas.status_message, status_id, status_bool, game_object_id, other_object_id)

		if ok and drop then
			return
		end
	end

	return func(self, channel_id, status_id, status_bool, game_object_id, other_object_id, ...)
end)

mod:hook("AISystem", "rpc_set_corruptor_beam_state", function (func, self, channel_id, unit_id, state, target_unit_id)
	if not pc.broken and next(shown) ~= nil and not pc.is_server() then
		local ok, drop = pc.guard("client beam echo", disablers.beam_message, unit_id, state)

		if ok and drop then
			return
		end
	end

	return func(self, channel_id, unit_id, state, target_unit_id)
end)
