local mod = get_mod("Ping Compensation")

-- Enemy melee against remote players is judged on each player's own screen instead of the host's.
-- The design, its decisions and the roadmap are in Docs/Briefs/client-authoritative-melee.md.
mod:dofile("scripts/mods/Ping Compensation/Shared")
mod:dofile("scripts/mods/Ping Compensation/Timings")
mod:dofile("scripts/mods/Ping Compensation/Compat")
mod:dofile("scripts/mods/Ping Compensation/Geometry")
mod:dofile("scripts/mods/Ping Compensation/Host")
mod:dofile("scripts/mods/Ping Compensation/HostReactions")
mod:dofile("scripts/mods/Ping Compensation/Client")
mod:dofile("scripts/mods/Ping Compensation/Reactions")
mod:dofile("scripts/mods/Ping Compensation/HitResults")
mod:dofile("scripts/mods/Ping Compensation/Disablers")
mod:dofile("scripts/mods/Ping Compensation/Blasts")
mod:dofile("scripts/mods/Ping Compensation/EnemyBlasts")
mod:dofile("scripts/mods/Ping Compensation/Shots")
mod:dofile("scripts/mods/Ping Compensation/Areas")
mod:dofile("scripts/mods/Ping Compensation/BossAreas")
mod:dofile("scripts/mods/Ping Compensation/Probe")
mod:dofile("scripts/mods/Ping Compensation/Version")

local pc = mod.pc

-- Animation cues that the host's blackboard records for staggers and recoils. A client's copy of the enemy fires them
-- too, and Reactions.lua keeps the same record for the stagger maths it runs. Every machine also times them, for the
-- shared timings (Timings.lua): a stagger's push animation ends with anim_cb_push_finished (D32), a recoil reaches
-- anim_cb_blocked_cooldown or, for the savage, ends with anim_cb_stunned_finished (D14).
local TRACKED_CALLBACKS = {
	anim_cb_push_finished = true,
	anim_cb_stagger_immune = true,
	anim_cb_blocked_cooldown = true,
	anim_cb_stunned_finished = true,
	anim_cb_landing_finished = true,
}

-- The damage frames of the attack families: anim_cb_damage (A, single swings, C, elites' sweeps and overheads, and E,
-- monsters' and lords' attacks), anim_cb_special_damage (the game's second one, which only a node with a damage frame
-- of its own hears: C's, whose overheads and Chaos warriors' sweeps fire it in place of anim_cb_damage, and E's),
-- anim_cb_frenzy_damage (B, frenzy combo steps, and E's overlap attacks) and anim_cb_stormvermin_push (D, elites'
-- shoves). Family E's host test is switched off in its own nodes (Host.lua).
local DAMAGE_CALLBACKS = {
	anim_cb_damage = true,
	anim_cb_special_damage = true,
	anim_cb_frenzy_damage = true,
	anim_cb_stormvermin_push = true,
}

-- A charge's cues (family E3, build 6 part (b)), which start and end its test on a client's copy (Client.lua,
-- client.charge_cue; bt_charge_attack_action.lua:1125, :1149 and :1161).
local CHARGE_CALLBACKS = {
	anim_cb_charge_start_finished = true,
	anim_cb_charge_charging_finished = true,
	anim_cb_disable_charge_collision = true,
}

-- A troll's vomit's cues (build 6.1), which start and stop its puking on a client's copy (BossAreas.lua,
-- boss_areas.vomit_cue; the host's is_puking, animation_callback_templates.lua:767 and :782).
local VOMIT_CALLBACKS = {
	anim_cb_vomit = true,
	anim_cb_vomit_end = true,
}

-- The one place where both sides meet the game's damage frame. An enemy's attack animation fires anim_cb_damage on
-- every machine that plays it: on the host, where vanilla judges the swing, and on each client, where vanilla does
-- nothing with it.
--
-- This is a mod:hook, so an error in here would crash the game. Everything except the call to the original runs
-- through pc.guard, which catches errors and logs them.
mod:hook("AnimationSystem", "animation_callback", function (func, self, unit, callback_name, param)
	-- A restarted mission shuts the host's game session down a second or two before the level unloads, and enemy
	-- animations keep playing until then. The game's own damage frames then try to send messages into the closed
	-- session and crash it (2026-11-12 playtest: a monster's swing, rpc_set_catapulted). Nothing that happens in
	-- that gap matters, so the host skips its animation callbacks once the session is gone.
	if self.is_server and not pc.in_game() then
		return
	end

	-- pc.host, pc.client and pc.reactions are only missing if one of the files above failed to load.
	if pc.broken or not pc.host or not pc.client or not pc.reactions then
		return func(self, unit, callback_name, param)
	end

	-- Every family's damage frame is handled the same way.
	if not DAMAGE_CALLBACKS[callback_name] then
		if TRACKED_CALLBACKS[callback_name] then
			if not self.is_server then
				pc.guard("client animation cue", pc.reactions.animation_callback, unit, callback_name)
			elseif callback_name == "anim_cb_push_finished" and pc.host_reactions then
				pc.guard("host stagger length", pc.host_reactions.push_finished, unit)
			elseif callback_name == "anim_cb_blocked_cooldown" and pc.host_reactions then
				pc.guard("host recoil cue", pc.host_reactions.recoil_cue, unit, "cue")
			elseif callback_name == "anim_cb_stunned_finished" and pc.host_reactions then
				-- It ends the recoil (it clears blackboard.blocked). For a recoil a client played, the host holds it back
				-- until its time counted from the damage frame, and then does what it does itself (D14).
				local ok, hold = pc.guard("host recoil stunned", pc.host_reactions.recoil_stunned, unit)

				if ok and hold then
					return
				end
			end
		elseif callback_name == "anim_cb_attack_overlap_done" and not self.is_server then
			-- Family E1 (build 6): a monster's arm window is over on this screen's copy (Client.lua, client.window_done).
			pc.guard("client overlap window", pc.client.window_done, unit)
		elseif CHARGE_CALLBACKS[callback_name] and not self.is_server then
			pc.guard("client charge cue", pc.client.charge_cue, unit, callback_name)
		elseif VOMIT_CALLBACKS[callback_name] and not self.is_server and pc.boss_areas then
			pc.guard("client vomit cue", pc.boss_areas.vomit_cue, unit, callback_name)
		end

		return func(self, unit, callback_name, param)
	end

	if not self.is_server then
		-- Client: judge the swing now, on what this player sees, and send the result.
		pc.guard("client damage frame", pc.client.damage_frame, unit, callback_name)

		return func(self, unit, callback_name, param)
	end

	-- Host: if this swing was announced to a modded client, let vanilla do its bookkeeping but skip its hit test. For
	-- an elite's sweep (family C), before_damage_frame has set pc.host.box_skip instead: vanilla's box test then
	-- leaves out the players whose screens judge it.
	local ok, swing = pc.guard("host damage frame", pc.host.before_damage_frame, unit, callback_name)

	if not ok or not swing then
		pc.host.box_skip = nil

		return func(self, unit, callback_name, param)
	end

	pc.host.suppress = swing

	func(self, unit, callback_name, param)

	pc.host.suppress = nil
	pc.host.box_skip = nil
end)

local function role()
	return pc.is_server() and "host" or "client"
end

-- Whether this machine hosted the last mission. Once the game is closing the network is gone and every machine
-- looks like a client, so the summary written then uses this.
local hosted_last = nil

local USAGE = "Usage: /pingcomp version | stats | timings | missing [enemy] | debug on|off | attacks on|off | recoil off|anim|full | predict on|off | stagger speed|end|off | combowait on|off | echo on|off | facing on|off | dodgecount on|off | probe vars|speed|state|jump|off | mark <note>"

local SWITCH_VALUES = {
	on = true,
	["true"] = true,
	["1"] = true,
	off = false,
	["false"] = false,
	["0"] = false,
}

-- What a switch means, said when someone changes it, so nobody mistakes a comparison mode for the normal game.
local SWITCH_NOTES = {
	facing = {
		[false] = "Off is only for comparing. The enemy's facing on your screen then trails behind you, which makes you much harder to hit than in the normal game.",
	},
	dodgecount = {
		[true] = "Your weapon's dodge count applies to you, as it always has for the host.",
		[false] = "Off ignores your weapon's dodge count, as the normal game does for players who aren't hosting.",
	},
	debug = {
		[true] = "Every judged swing, stagger, kill, recoil and timing goes to your console log. Kept for your next games too.",
		[false] = "Nothing but errors, commands and summaries goes to your console log. Kept for your next games too.",
	},
	echo = {
		[true] = "On the host, swings judged differently from the host and swings never answered also show in chat.",
		[false] = "Those lines only go to the console log.",
	},
	combowait = {
		[true] = string.format("On the host, a plague monk's frenzy waits up to %.1f s for the targeted player's answer before choosing its next move, which depends on whether they blocked or were hit.", pc.COMBO_WAIT),
		[false] = "Off: the host chooses the frenzy's next move at once, from its own older view of that player's block. Damage and blocks still follow the answer.",
	},
	attacks = {
		[true] = "Your hits stagger and kill trash on your screen at once, and the host follows.",
		[false] = "Off leaves your hits to the host, as in step 1: staggers and kills show a ping late.",
	},
	predict = {
		[true] = "A hit on you shows its feedback, knockback and HP drop at once.",
		[false] = "Off waits for the host before showing a hit on you, as in step 1.",
	},
	recoil = {
		off = "Off: after your block, the enemy recoils when the host says so, a ping late.",
		anim = "Anim: the enemy's recoil plays at once, but it moves where the host has it.",
		full = "Full: the enemy's recoil plays at once and moves on your screen.",
	},
	stagger_timing = {
		speed = string.format("Speed: on the host, a stagger a client caused plays faster, so its next move reaches that client as the stagger ends there. Past %gx, or for ungors, it ends early instead.", pc.MAX_STAGGER_SPEEDUP),
		["end"] = "End: on the host, a stagger a client caused ends early by that client's ping, cutting its animation short for everyone else.",
		off = "Off: on the host, a stagger a client caused runs its full length, so that client sees the enemy pause for about a ping afterwards.",
	},
}

-- Switches with a word for a value instead of on|off: the chat word, the field in pc, the allowed values.
local CHOICES = {
	recoil = {
		field = "recoil",
		values = {
			off = true,
			anim = true,
			full = true,
		},
	},
	stagger = {
		field = "stagger_timing",
		values = {
			speed = true,
			["end"] = true,
			off = true,
		},
	},
}

local function switch(name, value)
	if value ~= nil then
		local wanted = SWITCH_VALUES[value]

		if wanted == nil then
			pc.say("Usage: /pingcomp %s on|off", name)

			return
		end

		if name == "debug" and not wanted and pc.playtest then
			pc.say("The debug log stays on in playtest builds.")

			return
		end

		pc[name] = wanted
	end

	pc.say("Ping Compensation %s is %s.", name, pc[name] and "on" or "off")

	local note = value ~= nil and SWITCH_NOTES[name] and SWITCH_NOTES[name][pc[name]]

	if note then
		pc.say("%s", note)
	end

	pc.print("switch %s=%s role=%s", name, tostring(pc[name]), role())

	-- The debug log stays as the player left it, so a tester who switched it on (or off) needn't do it again.
	if name == "debug" and value ~= nil then
		mod:set("debug", pc.debug)
	end

	-- The host decides who judges a player's hits from that player's hello, so it hears about this straight away.
	if name == "attacks" then
		pc.client.hello_now()
	end
end

local function choice_switch(name, value)
	local choice = CHOICES[name]
	local field = choice.field

	if value ~= nil then
		if not choice.values[value] then
			local names = {}

			for allowed in pairs(choice.values) do
				names[#names + 1] = allowed
			end

			table.sort(names)
			pc.say("Usage: /pingcomp %s %s", name, table.concat(names, "|"))

			return
		end

		pc[field] = value
	end

	pc.say("Ping Compensation %s is %s.", name, pc[field])

	if value ~= nil then
		pc.say("%s", SWITCH_NOTES[field][pc[field]])
	end

	pc.print("switch %s=%s role=%s", name, pc[field], role())
end

local function stat(name)
	return pc.stats[name] or 0
end

-- "name n, name n" for every stat whose name starts with prefix, largest first, or "none".
local function stats_by(prefix)
	local entries = {}

	for name, value in pairs(pc.stats) do
		local rest = string.sub(name, 1, #prefix) == prefix and string.sub(name, #prefix + 1) or nil

		if rest and rest ~= "" then
			entries[#entries + 1] = { rest, value }
		end
	end

	if #entries == 0 then
		return "none"
	end

	table.sort(entries, function (a, b)
		return a[2] > b[2] or a[2] == b[2] and a[1] < b[1]
	end)

	local parts = {}

	for i = 1, #entries do
		parts[i] = string.format("%s %d", entries[i][1], entries[i][2])
	end

	return table.concat(parts, ", ")
end

-- Everything here also goes to the console log (pc.say), because some players' VMF settings send echoes to chat only.
-- to_chat false writes the same lines to the console log only.
-- as_host: which side's lines to write, if not this machine's role now.
local function print_stats(to_chat, as_host)
	local out = to_chat == false and pc.print or pc.say
	local host = as_host

	if host == nil then
		host = pc.is_server()
	end

	out("Ping Compensation stats since the mission started (%s, message version %d):", host and "host" or "client", pc.VERSION)

	if host then
		local answer_count = stat("host_answer_time_n")
		local average = answer_count > 0 and stat("host_answer_time_sum") / answer_count * 1000 or 0
		local teleports = stat("host_teleports")

		out("Swings announced %d, answered %d: hit %d, blocked %d, miss %d, cut short %d, not judged %d.", stat("host_announced"), stat("host_answers"), stat("host_hit"), stat("host_blocked"), stat("host_miss"), stat("host_cut"), stat("host_unjudged"))
		out("Host would have judged differently %d. Never answered %d. Average answer time %.0f ms.", stat("host_disagree"), stat("host_unanswered"), average)

		local waits = stat("host_combo_wait_n")

		out("Frenzy combo steps announced %d. Next moves that waited for the answer %d (average %.0f ms), went by the host's guess %d (%d after the wait ran out).", stat("host_announced_B"), stat("host_combo_waited"), waits > 0 and stat("host_combo_wait_sum") / waits * 1000 or 0, stat("host_combo_guessed"), stat("host_combo_wait_ran_out"))
		out("Elite sweeps and overheads sent %d (one per modded player), elite shoves %d.", stat("host_announced_C"), stat("host_announced_D"))
		out("Disablers' hooks, grabs and pounces sent %d (a pounce to every modded player). Clients' grabs and pins booked %d, refused %d (%s). Held open for the answer %d. Pins after the leap had landed here %d, left without one as its mover didn't come back %d.", stat("host_announced_F"), stat("host_grab_booked"), stat("host_grab_refused"), stats_by("host_grab_refused_"), stat("host_grab_waited"), stat("host_pounce_mover_back"), stat("host_pounce_no_mover"))
		out("Monsters' and lords' attacks sent %d (one per modded player): overlaps %d, slams %d, charges %d, lords' attacks %d, jump slams %d, axes %d. Charge impacts started for the look %d, by a client's hit %d. Chaos spawn hits that couldn't grab %d. Swings a client couldn't judge, left to the host %d.", stat("host_announced_E"), stat("host_announced_E_overlap"), stat("host_announced_E_slam"), stat("host_announced_E_charge"), stat("host_announced_E_champion"),
			stat("host_announced_E_jump"), stat("host_announced_E_axe"), stat("host_charge_look"), stat("host_charge_client_impact"), stat("host_grab_hit_only"), stat("host_judged_unjudged"))
		out("Enemy shots: streams aimed at a modded player %d, archers aiming at one %d, Deathrattler's guns aimed at one %d. Arrows %d, %d of them rolled a miss; the others sent to %d modded players in all. Own shots stopped at modded players %d. Clients' shots %d (bullets %d, arrows %d, Deathrattler's %d): booked %d, blocked on their screen %d, ignored from a client gone quiet %d.", stat("host_streams_aimed"), stat("host_archers_aimed"), stat("host_guns_aimed"), stat("host_arrows"), stat("host_arrows_missed_roll"), stat("host_arrows_sent"), stat("host_shot_stopped"), stat("host_shots"), stat("host_shot_bullet"), stat("host_shot_arrow"), stat("host_shot_gun"), stat("host_shot_booked"), stat("host_shot_blocked"), stat("host_shot_ignored_stale"))
		out("Enemy areas: jets sent to modded players %d (one per player; new targets %d), modded players left out of the host's jet sweeps %d and of gas clouds' tests %d. Clients' reports %d: ticks %d (booked: gas %d, ground fire %d, jet %d; late %d, lost %d), impacts %d (booked %d), ground fire %d (entered %d, left %d), jet hits %d (booked %d), vortex catches %d (booked %d). Host burning ticks left to clients %d. Ignored from a client gone quiet %d.", stat("host_jets_aimed"), stat("host_jets_retargeted"), stat("host_jet_left_out"), stat("host_gas_left_to_client"), stat("host_area_reports"), stat("host_area_tick"), stat("host_gas_ticks"), stat("host_fire_ticks"), stat("host_jet_ticks"), stat("host_ticks_late"), stat("host_ticks_lost"),
			stat("host_area_impact"), stat("host_gas_impacts"), stat("host_area_fire"), stat("host_fire_entered"), stat("host_fire_left"), stat("host_area_jet"), stat("host_jet_hits"), stat("host_area_vortex"), stat("host_vortex_catches"), stat("host_burn_ticks_left_to_client"), stat("host_area_ignored_stale"))
		out("Bosses' areas (build 6.1): vomits sent to modded players %d (one per player); modded players left out of the host's vomit sweeps %d and beam sweeps %d, where its own sweeps would have reached them %d and %d times; pools' pulses left to clients %d. Clients' reports: vomit hits %d (booked %d), beam hits %d (booked %d), pools %d (entered %d, left %d), wave hits %d (booked %d). Ticks booked: vomit %d, beam %d, pool %d, pulse %d, wave %d.",
			stat("host_vomits_sent"), stat("host_vomit_left_out"), stat("host_beam_left_out"), stat("host_vomit_would"), stat("host_beam_would"), stat("host_pool_pulses_left_to_client"), stat("host_area_vomit"), stat("host_vomit_hits"), stat("host_area_beam"), stat("host_beam_hits"), stat("host_area_pool"), stat("host_pool_entered"), stat("host_pool_left"),
			stat("host_area_wave"), stat("host_wave_hits"), stat("host_vomit_ticks"), stat("host_beam_ticks"), stat("host_pool_ticks"), stat("host_pulse_ticks"), stat("host_wave_ticks"))
		out("Enemy blasts that left modded players to their screens %d (the host's own view reached them %d times). Clients' reports %d: booked %d, no such blast here %d, twice %d, from a client gone quiet %d; couldn't follow it %d (booked from the host's view %d). Blasts that went to no client, booked from the host's view %d. Rings sent %d, clients' ring reports %d (booked %d). Monsters' pushes aside on modded players, a ping late (T24) %d.",
			stat("host_enemy_blasts"), stat("host_enemy_blast_would"), stat("host_enemy_blast_reports"), stat("host_enemy_blast_booked"), stat("host_enemy_blast_unmatched"), stat("host_enemy_blast_twice"), stat("host_enemy_blast_ignored_stale"), stat("host_enemy_blast_unjudged"), stat("host_enemy_blast_unjudged_booked"), stat("host_enemy_blast_unsent"),
			stat("host_rings_sent"), stat("host_ring_reports"), stat("host_ring_booked"), stat("host_monster_pushes"))
		out("Damage booked on modded players by the host alone %d, by source: %s.", stat("host_damage_alone"), stats_by("host_damage_alone_"))
		local modded, matching = pc.host.modded_peer_count()

		out("Judged by the host after a client went quiet %d. Answers ignored %d, rejected %d. Modded clients now: %d, %d of them with your enemy data.", stat("host_judged_quiet_client"), stat("host_ignored"), stat("host_rejected"), modded, matching)
		out("Your enemy data copied to clients (build 6.2): rounds %d, finished %d, given up %d; units sent %d in %d parts, %d characters. Per player: %s.", stat("host_data_rounds"), stat("host_data_rounds_done"), stat("host_data_rounds_failed"), stat("host_data_units_sent"), stat("host_data_parts_sent"), stat("host_data_chars_sent"), pc.compat.host_summary())
		out("Client staggers received %d, applied %d, own animation %d, overtaken %d, replaced by a newer one %d, refused %d (%s), never entered %d (%s), on a detonating globadier (which it kills) %d, refused on the client's screen (procs only) %d. Host staggers left to clients %d, answered before the host's own hit %d, followed by no client stagger or kill %d.", stat("host_stagger_received"), stat("host_stagger_applied"), stat("host_stagger_own_animation"), stat("host_stagger_overtaken"), stat("host_stagger_replaced"), stat("host_stagger_refused"), stats_by("host_stagger_refused_"), stat("host_stagger_not_entered"), stats_by("host_stagger_not_entered_"), stat("host_stagger_detonation"), stat("host_stagger_procs_only"), stat("host_stagger_left_to_client"), stat("host_left_to_client_answered_first"), stat("host_left_to_client_unanswered"))
		out("Client kills received %d, finished off here %d, already dead here %d.", stat("host_kill_received"), stat("host_kill_finished"), stat("host_kill_already_dead"))
		out("Trolls downed on clients' screens %d: went down here itself %d, forced %d, refused %d. Troll kills from clients made wounded here first %d. Client staggers refused for a grudge mark's stagger immunity %d; client hits on stagger-immune enemies left to vanilla %d.",
			stat("host_down_received"), stat("host_down_itself"), stat("host_down_forced"), stat("host_down_refused"), stat("host_kill_troll_made_wounded"), stat("host_stagger_immune"), stat("host_stagger_immune_vanilla"))
		out("Client blasts %d (%d from projectiles), their lists %d, lists that never came %d. Blast targets on covered enemies %d, of which staggered here after all %d. Messages of blast staggers %d.", stat("host_blasts"), stat("host_projectile_blasts"), stat("host_blast_lists"), stat("host_blast_list_missing"), stat("host_blast_targets"), stat("host_blast_host_staggers"), stat("host_blast_stagger_messages"))
		out("Client recoils applied %d, own animation %d, refused %d, never entered %d, cue brought forward %d, early cues ignored %d, leftover cues cleared %d. Stunned cues brought forward %d, held back %d, late ones dropped %d. Moved to the client's spot %d times, average %.2f m.", stat("host_recoil_applied"), stat("host_recoil_own_animation"), stat("host_recoil_refused"), stat("host_recoil_not_entered"), stat("host_recoil_cue_brought_forward"), stat("host_recoil_early_cue_ignored"), stat("host_recoil_stale_cue_cleared"),
			stat("host_recoil_stunned_brought_forward"), stat("host_recoil_stunned_held"), stat("host_recoil_late_stunned_dropped"), teleports, teleports > 0 and stat("host_teleport_distance_sum") / teleports or 0)
		out("Recoils from clients' blocks ended by their timer and cue %d (the cue last %d), by their stunned cue %d, by a stagger %d (%d of them not the blocker's), by death %d, otherwise %d.", stat("host_recoil_end_done"), stat("host_recoil_end_cue_last"), stat("host_recoil_end_stunned"), stat("host_recoil_end_stagger"), stat("host_recoil_end_stagger_other"), stat("host_recoil_end_death"), stat("host_recoil_end_other"))
		out("Client hits on plague monks, savages, elites, specials and monsters checked against the host's own stagger maths %d: agreed %d, the host would have staggered and the client didn't %d, the client staggered and the host wouldn't have %d, a different stagger %d. Killed first %d. Attacks reset as in vanilla %d.", stat("host_check_compared"), stat("host_check_agreed"), stat("host_check_host_only"), stat("host_check_client_only"), stat("host_check_different"), stat("host_check_killed"), stat("host_attack_reset"))

		local sped_up = stat("host_stagger_sped_up")
		local checked = stat("host_stagger_speed_checked")

		out("Client staggers sped up %d (average %.2fx), ended early %d, timer only (length not yet known) %d. Speed checked at the end cue %d: slower than asked %d, average %.0f%% of the speed asked; earlier animations' cues passed over %d.", sped_up, sped_up > 0 and stat("host_stagger_speed_sum") / sped_up or 0, stat("host_stagger_ended_early"), stat("host_stagger_timer_only"),
			checked, stat("host_stagger_slow"), checked > 0 and stat("host_stagger_speed_share_sum") / checked * 100 or 0, stat("host_stagger_speed_early"))

		for name, value in pairs(pc.stats) do
			local breed_name = string.match(name, "^host_unanswered_(.+)$")

			if breed_name then
				out("Never answered, %s: %d.", breed_name, value)
			end
		end
	else
		local shown = stat("client_hit_shown")

		out("Swings announced %d, judged %d: hit %d, blocked %d, out of reach %d, outside the cone %d, out of the enemy's sight %d.", stat("client_announced"), stat("client_judged"), stat("client_hit"), stat("client_blocked"), stat("client_miss_reach"), stat("client_miss_cone"), stat("client_miss_no line of sight"))
		out("Cut short %d, %d of them by your own push and %d by your stagger, kill or recoil. Pushes taken on a shield %d. Damage events after a cut %d.", stat("client_cut"), stat("client_cut_pushed"), stat("client_cut_by_reaction"), stat("client_push_on_shield"), stat("client_damage_after_cut"))
		out("Hits during a swing where a dodge was over your dodge count %d. Could not judge %d. Open right now %d.", stat("client_hit_over_dodge_count"), stat("client_unjudged"), pc.client.open_swing_count())
		out("Your staggers %d, kills %d, globadiers killed by your stagger mid-detonation %d, recoils %d, shields broken %d. Hits that didn't stagger %d (refused by the game and sent for the host's procs %d, %d of them on climbing enemies). Host agreed %d, refused %d. Echoes dropped %d, host changes held back %d (replayed %d), no echo %d.", stat("client_stagger"), stat("client_kill"), stat("client_detonation_kill"), stat("client_recoil"), stat("client_shield_broken"), stat("client_hit_no_stagger"), stat("client_stagger_procs_only"), stat("client_stagger_climbing"), stat("client_ack_applied"), stat("client_ack_rejected"), stat("client_echo_dropped"), stat("client_held_back"), stat("client_held_replayed"), stat("client_echo_timeout"))
		out("Trolls: falls shown at once %d, kills while wounded %d. Hits that didn't stagger for a grudge mark's stagger immunity %d.", stat("client_troll_down"), stat("client_troll_kill"), stat("client_stagger_immune"))
		out("Hits on you shown at once %d (average estimate %.1f), host copies dropped %d, never booked %d. Knockbacks shown %d, host copies dropped %d.", shown, shown > 0 and stat("client_hit_estimate_sum") / shown or 0, stat("client_hit_message_dropped"), stat("client_hit_never_booked"), stat("client_push_shown"), stat("client_push_message_dropped"))
		out("Host messages dropped for enemies dead here: damage %d, animations %d, voice lines %d.", stat("client_damage_after_kill"), stat("client_dropped_after_kill"), stat("client_dialogue_dropped"))
		out("Your blasts worked out here %d, covered enemies in them %d, blasts left to the host %d.", stat("client_blasts"), stat("client_blast_targets"), stat("client_blast_not_followed"))
		out("Elite sweeps and overheads judged %d (%d where you weren't the one attacked; hit boxes found by the game's overlap %d, by shape %d), elite shoves judged %d.", stat("client_judged_C"), stat("client_judged_C_not_aimed"), stat("client_box_overlap"), stat("client_box_shape"), stat("client_judged_D"))
		out("Disablers' hooks, grabs and pounces judged %d: dodged %d, out of sight %d, landed without reaching you %d, when the game wouldn't take you %d. Grabs and pins shown at once %d: confirmed by the host %d, refused %d, never confirmed %d, undone %d. Hooks let go here after the host refused them %d, hooks the host went on with without their pull %d.", stat("client_judged_F"), stat("client_miss_dodged"), stat("client_miss_line of sight"), stat("client_miss_landed"), stat("client_miss_untakeable"), stat("client_grab_shown"), stat("client_grab_confirmed"), stat("client_grab_refused"), stat("client_grab_timeout"), stat("client_grab_undone"), stat("client_hook_released"), stat("client_hook_without_pull"))
		out("Monsters' and lords' attacks judged %d (%d where you weren't the one attacked): overlaps %d, slams %d, charges %d, lords' attacks %d, jump slams %d, axes %d; by the game's overlap %d, by shape %d. Shield blocks %d, pushed or thrown without a hit %d, pushed aside %d. Catapults shown at once %d (host copies dropped %d), knock-downs %d (dropped %d), never echoed %d.", stat("client_judged_E"), stat("client_judged_E_not_aimed"), stat("client_judged_E_overlap"), stat("client_judged_E_slam"), stat("client_judged_E_charge"),
			stat("client_judged_E_champion"), stat("client_judged_E_jump"), stat("client_judged_E_axe"), stat("client_E_overlap"), stat("client_E_shape"), stat("client_shield"), stat("client_pushed"), stat("client_pushed_aside"), stat("client_catapult_shown"), stat("client_catapult_message_dropped"), stat("client_knock_down_shown"), stat("client_knock_down_message_dropped"), stat("client_status_never_echoed"))
		out("Enemy shots judged on you %d (bullets %d, arrows %d, Deathrattler's %d): hit %d, blocked %d. Streams aimed at you %d (%d ran here). Archers aiming at you %d (ended %d). Arrows told of %d, aimed again at you %d; Deathrattler's aims at you %d, his bullets followed %d, aimed again at you %d; shots that hit something else first %d, lost %d, never seen %d; host removals held back %d, dropped for shots already gone here %d.", stat("client_shot_bullet") + stat("client_shot_arrow") + stat("client_shot_gun"), stat("client_shot_bullet"), stat("client_shot_arrow"), stat("client_shot_gun"), stat("client_shot_hit"), stat("client_shot_blocked"), stat("client_streams_announced"), stat("client_streams_aimed"),
			stat("client_archers_aimed"), stat("client_archers_ended"), stat("client_arrows"), stat("client_arrows_aimed"), stat("client_gun_aims"), stat("client_gun_bullets"), stat("client_gun_bullets_aimed"), stat("client_arrow_stopped"), stat("client_arrow_lost"), stat("client_arrow_never_seen"), stat("client_arrow_despawn_held"), stat("client_arrow_despawn_dropped"))
		out("Bosses' areas on you (build 6.1): vomits %d (aimed at you %d; sweeps by the game's sweep %d, by shape %d; hits %d), beams %d (sweeps by the game's sweep %d, by shape %d; hits %d), pools entered %d, left %d (their buffs started here %d, released %d; grids that didn't line up %d; the host told again you were out %d), pools' pulses %d, wave pushes %d, wave hits %d. Face buffs started here %d; other machines' pushes of them expected %d, dropped %d, never came %d (D71). Ticks shown and sent: vomit %d, beam %d, pool %d, wave %d.",
			stat("client_vomits_announced"), stat("client_vomits_aimed"), stat("client_vomit_sweep"), stat("client_vomit_shape"), stat("client_vomit_hits"), stat("client_beams"), stat("client_beam_sweep"), stat("client_beam_shape"), stat("client_beam_hits"), stat("client_pool_entered"), stat("client_pool_left"), stat("client_pool_buffs_started"), stat("client_pool_buffs_released"),
			stat("client_pool_grid_off"), stat("client_pool_out_again"), stat("client_pool_pulses"), stat("client_wave_pushes"), stat("client_wave_hits"), stat("client_face_buffs_started"), stat("client_face_pushes_expected"), stat("client_face_push_dropped"), stat("client_face_push_never_came"), stat("client_burn_ticks_vomit"), stat("client_burn_ticks_beam"), stat("client_burn_ticks_pool"), stat("client_burn_ticks_wave"))
		out("Enemy blasts worked out here %d: hits on you %d (blocked %d); couldn't follow one that may have reached you %d. Rings told of %d, hits on you %d.", stat("client_enemy_blasts"), stat("client_enemy_blast_hits"), stat("client_enemy_blast_blocked"), stat("client_enemy_blast_unjudged"), stat("client_rings"), stat("client_ring_hits"))
		out("Enemy areas on you: gas ticks %d, impacts %d; ground fire entered %d, left %d; jets judged here %d (aimed at you %d, new targets %d; hits %d, blocked %d, their target off the gun %d, ended %d); burnings started here %d, their ticks shown and sent %d (ground fire %d, jet %d; blocked %d, outside the fire %d, lost %d), host copies dropped %d, own copies released %d; vortex pulls %d, catches shown %d: confirmed %d, refused %d, never confirmed %d, undone %d.", stat("client_gas_ticks"), stat("client_gas_impacts"), stat("client_fire_entered"), stat("client_fire_left"),
			stat("client_jets_announced"), stat("client_jets_aimed"), stat("client_jets_retargeted"), stat("client_jet_hits"), stat("client_jet_blocked"), stat("client_jet_off_target"), stat("client_jets_ended"), stat("client_burns_started"), stat("client_burn_ticks"), stat("client_burn_ticks_fire"), stat("client_burn_ticks_jet"), stat("client_burn_ticks_blocked"), stat("client_burn_ticks_outside"), stat("client_burn_ticks_lost"),
			stat("client_burn_echo_dropped"), stat("client_burns_released"), stat("client_vortex_pulled"), stat("client_vortex_caught"), stat("client_vortex_confirmed") + stat("client_vortex_applied"), stat("client_vortex_refused"), stat("client_vortex_timeout"), stat("client_vortex_undone"))
		out("The host's enemy data copied here (build 6.2): rounds %d, given up %d; units copied %d, not copied %d; parts sent %d, %d characters. %s.", stat("client_data_rounds"), stat("client_data_rounds_failed"), stat("client_data_units_copied"), stat("client_data_units_not_copied"), stat("client_data_parts_sent"), stat("client_data_chars_sent"), pc.compat.client_summary())
		out("Host runs this build: %s. Enemy data: %s. Contact with the host lost %d times, VMF asked to ping again %d times.", pc.host_fresh() and "yes" or "no (nothing is shown early)", pc.compat.state(), stat("client_contact_lost"), stat("client_vmf_ping"))
	end

	out("Mod messages sent: %s. Received: %s.", stats_by("msg_sent_"), stats_by("msg_received_"))

	local lengths, own_lengths = pc.timings.count("length")
	local cues, own_cues = pc.timings.count("cue")
	local stunned, own_stunned = pc.timings.count("stunned")

	out("Timings known: stagger lengths %d (%d learned here), recoil cues %d (%d learned here), recoil stunned cues %d (%d learned here). Readings this mission: lengths %d (%d learned, %d ignored), cues %d (%d learned, %d ignored), stunned %d (%d learned, %d ignored). /pingcomp timings writes them to the console log.",
		lengths, own_lengths, cues, own_cues, stunned, own_stunned, stat("timings_read_length"), stat("timings_measured_length"), stat("timings_ignored_length"), stat("timings_read_cue"), stat("timings_measured_cue"), stat("timings_ignored_cue"), stat("timings_read_stunned"), stat("timings_measured_stunned"), stat("timings_ignored_stunned"))
	out("Switches: debug %s, attacks %s, recoil %s, predict %s, stagger %s, combowait %s, echo %s, facing %s, dodgecount %s.%s", pc.debug and "on" or "off", pc.attacks and "on" or "off", pc.recoil, pc.predict and "on" or "off", pc.stagger_timing, pc.combowait and "on" or "off", pc.echo and "on" or "off", pc.facing and "on" or "off", pc.dodgecount and "on" or "off", pc.broken and " The mod has switched itself off after errors." or "")
end

local SWITCHES = {
	debug = true,
	echo = true,
	attacks = true,
	predict = true,
	facing = true,
	dodgecount = true,
	combowait = true,
}

-- Words testers have typed for a command, mapped to the command.
local ALIASES = {
	attack = "attacks",
	dodge = "dodgecount",
}

-- Where a switch has an effect. Typed on the other side, it still changes, but the player is told it does nothing there.
local SWITCH_ROLE = {
	attacks = "client",
	recoil = "client",
	predict = "client",
	facing = "client",
	dodgecount = "client",
	stagger = "host",
	echo = "host",
	combowait = "host",
}

local function note_role(action)
	local needed = SWITCH_ROLE[action]

	if needed and needed ~= role() then
		pc.say("Note: '%s' only does something on the %s's game. On yours it has no effect.", action, needed)
	end
end

mod:command("pingcomp", mod:localize("pingcomp_command_description"), function (...)
	local args = {}

	for i = 1, select("#", ...) do
		args[i] = tostring((select(i, ...)))
	end

	local action = args[1] and string.lower(args[1])
	local value = args[2] and string.lower(args[2])

	action = ALIASES[action] or action

	-- Nothing else in the log shows what someone typed, and testers' typos are worth seeing.
	pc.print("command /pingcomp %s role=%s", table.concat(args, " "), role())

	if action == "version" then
		if not mod:is_enabled() then
			-- VMF still runs commands for a disabled mod but drops its replies, so everyone would look like they
			-- don't have it.
			mod:echo("Ping Compensation is disabled.")
		else
			pc.version.start()
		end
	elseif SWITCHES[action] then
		switch(action, value)
		note_role(action)
	elseif CHOICES[action] then
		choice_switch(action, value)
		note_role(action)
	elseif action == "stats" then
		print_stats()
	elseif action == "timings" then
		-- After a playtest these lines are copied into DEFAULTS in Timings.lua.
		pc.timings.dump()

		local lengths, own_lengths = pc.timings.count("length")
		local cues, own_cues = pc.timings.count("cue")
		local stunned, own_stunned = pc.timings.count("stunned")

		pc.say("Wrote %d stagger lengths (%d learned here), %d recoil cues (%d learned here) and %d recoil stunned cues (%d learned here) to the console log.", lengths, own_lengths, cues, own_cues, stunned, own_stunned)
	elseif action == "missing" then
		-- For calibration and playtests (D46, D47): what each covered enemy, or one enemy of any type, still lacks.
		pc.guard("missing timings", pc.probe_tools.missing, value)
	elseif action == "probe" then
		pc.guard("probe", pc.probe_tools.command, args)
	elseif action == "mark" then
		-- A line testers can drop into their log at the moment something looked wrong.
		local note = table.concat(args, " ", 2)

		pc.print("MARK role=%s game_time=%.3f note=%s", role(), pc.now(), note)
		mod:echo("Marked in the console log: %s", note ~= "" and note or "(no note)")
	else
		if action then
			pc.say("Ping Compensation doesn't know '%s'.", args[1])
		end

		pc.say("%s", USAGE)
	end
end)

-- reason: why a client's copy of the host's enemy data goes back now, for the log (Compat.lua, D72).
local function clear(reason)
	pc.version.clear()
	pc.host.clear()
	pc.client.clear()
	pc.compat.clear(reason)
	pc.probe_tools.clear()
	pc.timings.save()
end

-- Hooks stop running when the mod is disabled, so a swing that hasn't reached the host's damage frame yet simply
-- goes back to vanilla judging. A difficulty mod this client switched on to match its host goes off again, and from
-- build 6.2 its own enemy data comes back in place of the host's it copied.
mod.on_disabled = function ()
	pc.compat.restore("Ping Compensation is disabled")
	clear("Ping Compensation is disabled")
end

-- D73: every machine notes its own enemy data once every mod has loaded, so each mission's first fingerprint can log
-- what has changed here since (a difficulty mod switched on in chat).
mod.on_all_mods_loaded = function ()
	pc.compat.note_loaded()
end

-- VMF calls this every frame, even while the mod is disabled. It runs first in the game's frame (Boot.game_update,
-- boot.lua:751), before StateIngame.pre_update refreshes POSITION_LOOKUP (state_ingame.lua:808): until then every
-- position in it is last frame's, which the engine has already made stale, and any sum with one fails, in this mod's
-- code or in the game's code it calls (the build 6.1 playtest: the client's pool test, BossAreas.lua). So only work that
-- reads no position runs here; the rest runs after pre_update (below).
mod.update = function (dt)
	if not mod:is_enabled() then
		return
	end

	pc.host.update()
	pc.version.update(dt)
	pc.guard("difficulty mods", pc.compat.update, dt)

	if pc.in_game() then
		pc.guard("probe", pc.probe_tools.update)
	end

	if pc.in_game() then
		hosted_last = pc.is_server()
	end
end

-- Every frame in a level, after the game's own StateIngame.pre_update (state_ingame.lua:804): POSITION_LOOKUP is fresh,
-- this frame's messages have arrived, and the systems haven't updated yet. The client's upkeep tests its player's
-- position against the pools, waves, fires and vortices, and starts buffs whose apply reads positions (the plague
-- wave's face buff, buff_function_templates.lua:1058); the host's finishes the kills and downs clients decided, the
-- staggers held for a blast's list (DamageUtils.stagger_ai reads positions, damage_utils.lua:3623) and the enemy blasts
-- no client judged.
mod:hook_safe("StateIngame", "pre_update", function (self, dt)
	if not mod:is_enabled() then
		return
	end

	pc.host.after_positions()
	pc.client.update(dt)
end)

-- A fallback for players who don't type /pingcomp stats or /pingcomp timings: the same lines go to the console log,
-- not the chat, when a mission or the keep ends and when the game closes. The commands still work as before. A game
-- killed with Alt+F4 never gets here, but with the debug log on every event is in the log as it happens.
local summarised = nil -- the stats as last written, so the game closing right after a mission doesn't repeat them

local function stats_key()
	local names = {}

	for name, value in pairs(pc.stats) do
		names[#names + 1] = name .. "=" .. tostring(value)
	end

	table.sort(names)

	return table.concat(names, ",")
end

local function write_summary(reason)
	if next(pc.stats) == nil then
		return
	end

	local key = stats_key()

	if key == summarised then
		return
	end

	summarised = key

	pc.print("summary written because %s:", reason)
	print_stats(false, hosted_last)

	if (pc.stats.timings_measured_length or 0) + (pc.stats.timings_measured_cue or 0) + (pc.stats.timings_measured_stunned or 0) > 0 then
		pc.timings.dump()
	end
end

-- With a plain pcall, not pc.guard, which does nothing once the mod has switched itself off: the mission it switched
-- itself off in is the one whose summary is worth most (D57 review).
local function summarise(reason)
	local ok, problem = pcall(write_summary, reason)

	if not ok then
		pc.print("could not write the summary: %s", tostring(problem))
	end
end

-- VMF calls this when the mods reload and when the game closes.
mod.on_unload = function (exit_game)
	if exit_game then
		summarise("the game is closing")
	end

	pc.timings.save()
end

-- Nothing may leak from one mission into the next.
mod.on_game_state_changed = function (status, state_name)
	if state_name == "StateIngame" then
		if status == "exit" then
			summarise("the mission or keep ended")
		end

		clear(status == "exit" and "the mission or keep ended" or "a new mission or keep")

		if status == "enter" then
			pc.reset_stats()
			pc.reset_errors()
		end
	end
end
