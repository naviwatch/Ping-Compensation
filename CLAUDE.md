# Ping Compensation

The Ping Compensation mod for Vermintide 2. This folder is its own git repo, cloned into Vermintide Mod Builder's (VMB) `mods` folder as `Ping Compensation`: the folder name must match `Ping Compensation.mod`, or VMB can't build it. If your VMB folder has its own `CLAUDE.md`, two levels up, its rules apply here too: if they aren't in your context, read that file before doing anything else.

## Design (keep this current)
The full design, its numbered decisions, the roadmap and the deferred work are in [Docs/Briefs/client-authoritative-melee.md](Docs/Briefs/client-authoritative-melee.md). Read it before changing anything. The tester handout is [Docs/Briefs/playtest-handout.md](Docs/Briefs/playtest-handout.md); update it whenever a build changes what testers see or should test. Testers get it as a PDF, so rebuild `Docs/Briefs/playtest-handout.pdf` with `handout_pdf.bat` after every change to it.

**The detail is in [Docs/Design_Reference.md](Docs/Design_Reference.md)**: how each mod file works, every network message's fields, every chat command, every hook in full, and the game functions the mod copies or relies on. It's about 200 KB, so don't read it whole. List its headings with `grep -n '^##' Docs/Design_Reference.md`, or search it for a name, and read that section:
- before changing a mod file: the sections headed with its name, and its lines in "Hooks" and "Not hooked, but relied on";
- before changing a network message or a chat command: its entry;
- when a log line isn't clear: search for its words;
- after a game patch, or an update of the Vermintide Mod Framework (VMF) or "Cata 3 & Deathwish": see "Hooks" below.

When a change to the code lands, its detail goes in the reference. Here, change only the summary, or the hook's or message's line, so this file stays short.

- Goal: client-authoritative enemy melee, and the player's own effect on enemies shown on their own screen at once. A swing aimed at a remote player is judged on that player's own screen, on the frame their copy of the enemy fires the damage animation event, from their live position, block and dodge. What the player's own hits and blocks do to an enemy is decided on their screen too. The host books whatever the client reports and never second-guesses it. It is PvE, so game feel beats fairness.
- Built so far: roadmap steps 1 to 4 and builds 5 to 6.3 (`VERSION` 18). What no playtest has shown yet is in the brief ("Not yet tested"), and what each build added is in the reference ("Build history").
- Runs on both sides:
  - **An enemy attacks a modded client.** The host announces the attack to that player (`pc_swing_begin`). Their screen turns its own copy of the enemy, judges the attack at that copy's damage frame (a single swing only if that copy can see them, by the game's own line-of-sight test), shows the result at once and answers (`pc_swing_answer`). The host leaves that player out of its own hit test and books the answer with the game's own damage code.
  - **A modded client hits an enemy.** Their screen works out the stagger or kill with the game's own maths, shows it at once and tells the host (`pc_stagger`, `pc_kill`, `pc_down`). The host books the damage as usual, skips its own stagger and plays the client's. This covers the enemies in `pc.REACTION_BREEDS`, and only while the client's enemy data is the host's (`Compat.lua`).
  - **The host's own copy** of anything a client already showed (the echo) is dropped on that client when it arrives. If the host refuses, the client undoes what it showed.
  - **Who takes part:** only remote human players whose client has said hello in the last 4 seconds, with the same `VERSION`. A client shows nothing early unless the host has replied in the last 4 seconds. Bots, the host's own hero and players without the mod stay vanilla.

### Attack families

| Family | What | The game's behaviour node | Judged by |
|---|---|---|---|
| A | Single swings | `BTAttackAction` | the target |
| B | Frenzy combos, step by step | `BTComboAttackAction` | the target |
| C | Elites' sweeps and overheads | `BTStormVerminAttackAction` | every modded player, for themselves |
| D | Elites' shoves | `BTStormVerminPushAction` | the target |
| E | Monsters' and lords' attacks: `overlap`, `slam`, `charge`, `champion`, `jump`, `axe` | `BTMeleeOverlapAttackAction`, `BTMeleeSlamAction`, `BTChargeAttackAction`, `BTChampionAttackAction`, `BTJumpSlamImpactAction`, `BTThrowWeaponAction` | every modded player, for themselves |
| F | Disablers: `hook`, `grab`, `pounce` | `BTPackMasterAttackAction`, `BTCorruptorGrabAction`, `BTCrazyJumpAction` | the target (a pounce: every modded player) |
| G | Shots: ratling gunner, ungor archer, Deathrattler's gun | `BTRatlingGunnerShootAction`, `BTFireProjectileAction`, `BTStormfiendShootAction` | the player they reach |
| H | Areas: warpfire jet and ground fire, globadier's gas, blightstormer's vortex | - | the player they reach |

Build 6.1 added the bosses' vomit, beam, pools and waves (`BossAreas.lua`), and enemy blasts on players and the Drachenfels sorcerer's rings (`EnemyBlasts.lua`), each judged by every modded player for themselves.

### Mod files
All in `scripts/mods/Ping Compensation/`.

| File | What it does |
|---|---|
| `Ping Compensation.lua` | Loads the others; the animation callback hook at the core of the mod; the per-frame upkeep; `/pingcomp`; the end-of-mission summaries |
| `Shared.lua` | `VERSION`, `PLAYTEST_BUILD`, the shared constants, `pc.guard`, the message counters, turn speeds |
| `Host.lua` | Host: announces attacks, leaves modded players out of its own tests, books their answers (families A to F) |
| `Client.lua` | Client: turns its copy of the enemy, judges, answers; hello and keeping in touch with the host |
| `Reactions.lua` | Client: this player's hits on enemies (staggers, kills, troll downs, recoils), shown at once |
| `HostReactions.lua` | Host: applies those, and ends them early by the round trip |
| `HitResults.lua` | Client: a hit on this player shown at once (damage, push, catapult, knock-down, HP estimate) |
| `Blasts.lua` | Both: this player's own explosions and area skills |
| `Disablers.lua` | Client: hooks, grabs and pins shown at once, and undone if refused |
| `Shots.lua`, `Areas.lua` | Both: families G and H |
| `BossAreas.lua`, `EnemyBlasts.lua` | Both: build 6.1's areas, blasts and rings |
| `Geometry.lua` | Reach, cone and box tests |
| `Timings.lua` | Stagger lengths and recoil cue times; the shipped `DEFAULTS` are final and no longer rebuilt from logs (T38) |
| `Compat.lua` | Checks that the client's enemy data is the host's, and copies the host's where it differs |
| `Probe.lua`, `Version.lua` | `/pingcomp probe` and `missing`; `/pingcomp version` |

### What every change must keep
- **Silence is never a hit.** The host books nothing until an answer arrives. It judges a swing itself only if the client has gone quiet or answered `unjudged`. A kill is always honoured.
- **Every enemy works the same way** (principle 4): coverage goes by behaviour node, not by enemy.
- **Errors never reach the game.** Every `mod:hook` handler runs everything but the original call through `pc.guard`. After 5 errors in one place the mod sets `pc.broken` and the game carries on with vanilla rules until the next mission.
- **Where per-frame code runs.** What reads positions or runs the game's own code goes in `client.update` or `host.after_positions`, which run after `StateIngame.pre_update`. The host's safety nets (`host.update`) stay in `mod.update`, because they must put a side's player list back before the game rebuilds it.
- **Match an enemy by its network id,** not its unit: the game reuses a dead enemy's unit for a new one.
- **After the host's session has shut down** it skips every animation callback, or the game crashes.
- **A message can hold 500 characters at most** (VMF's limit), so long lists go in parts.
- **`PLAYTEST_BUILD` is true,** which forces the debug log on. Set it to false for a public release.

Not shown early yet, so still a ping late as in vanilla: staggers and kills on bulwarks (T14) and lords (T21; the troll chief's downs too, D64), from damage over time and lingering areas (T8) and from blasts the player didn't set off; and an enemy blast's debuff on the player (T27).

### Settings and chat commands
No settings but the on/off toggle. The chat commands are all under `/pingcomp`:
- Either side: `version`, `stats`, `timings`, `missing [enemy]`, `debug on|off`, `mark <note>`.
- Host: `echo on|off`, `combowait on|off`, `stagger speed|end|off`, `probe vars|speed|state|jump|off`.
- Client: `attacks on|off`, `recoil off|anim|full`, `predict on|off`, `facing on|off`, `dodgecount on|off`.

### Network messages
Bump `VERSION` in `Shared.lua` when any of these changes. Their fields are in the reference ("Network messages").
- Client to host: `pc_hello`, `pc_swing_answer`, `pc_stagger`, `pc_kill`, `pc_down`, `pc_blast`, `pc_blast_staggers`, `pc_shots`, `pc_area`, `pc_blast_hit`, `pc_ring_hit`, `pc_data_detail`, `pc_data_left`.
- Host to client: `pc_hello_reply`, `pc_swing_begin`, `pc_reaction_ack`, `pc_aim`, `pc_arrow`, `pc_ring`, `pc_data_hashes`, `pc_data_values`.
- Between any two modded players, with no `VERSION` bump: `pc_version_request`, `pc_version_reply`.

## Hooks
One line per hook, so they can be checked after game patches:
`Class.method` — file:line in the decompiled source — hook type — why.

- Line numbers are from the [decompiled source](https://github.com/Aussiemon/Vermintide-2-Source-Code) at `93dea911` (game version 6.13.0). File names are unique in it, and the full paths are in the reference.
- **After a game patch,** also check the functions this mod copies or relies on without hooking them, in the reference under "Not hooked, but relied on". After an update of VMF or "Cata 3 & Deathwish", check "Other mods relied on" there.
- What each hook does in full is in the reference, under "Hooks".

### `Ping Compensation.lua` (both sides)
- `AnimationSystem.animation_callback` — `animation_system.lua:54` — `hook` — The core of the mod, at every animation callback: a client judges at the damage frame, the host switches off its own hit test for that swing, both time staggers and recoils; also the crash guard.
- `StateIngame.pre_update` — `state_ingame.lua:804` — `hook_safe` — Every frame, once positions are fresh: `client.update` and `host.after_positions`.

### `Host.lua` (host)
- `BTAttackAction.enter` — `bt_attack_action.lua:24` — `hook_safe` — Announces a single swing (family A).
- `BTComboAttackAction._start_attack` — `bt_combo_attack_action.lua:150` — `hook_safe` — Announces each frenzy step (B).
- `BTComboAttackAction.run` — `bt_combo_attack_action.lua:279` — `hook` — Holds the end of a step whose next step waits for the client's answer (D15).
- `BTStormVerminAttackAction.enter` — `bt_storm_vermin_attack_action.lua:21` — `hook_safe` — Announces an elite's sweep or overhead (C).
- `BTStormVerminPushAction.enter` — `bt_storm_vermin_push_action.lua:21` — `hook_safe` — Announces an elite's shove (D).
- `BTMeleeOverlapAttackAction._init_attack` — `bt_melee_overlap_attack_action.lua:104` — `hook_safe` — Announces an overlap attack or combo step (E).
- `BTMeleeOverlapAttackAction.overlap_checks` — `bt_melee_overlap_attack_action.lua:890` — `hook` — Leaves modded players out of its test.
- `BTMeleeOverlapAttackAction.push_close_units` — `bt_melee_overlap_attack_action.lua:765` — `hook` — Leaves modded players out of the push aside.
- `BTMeleeSlamAction.enter` and `anim_cb_damage` — `bt_melee_slam_action.lua:21` and `:140` — `hook_safe` and `hook` — Announces a slam (E); leaves modded players out of its test.
- `BTChargeAttackAction.enter`, `BTChampionAttackAction.enter`, `BTJumpSlamImpactAction.enter` and `BTThrowWeaponAction.enter` — `bt_charge_attack_action.lua:23`, `bt_champion_attack_action.lua:21`, `bt_jump_slam_impact_action.lua:16` and `bt_throw_weapon_action.lua:13` — `hook_safe` — Announce a charge, a lord's attack, a jump slam's landing and an axe throw (E).
- `BTChargeAttackAction._check_overlap` — `bt_charge_attack_action.lua:443` — `hook` — Leaves modded players out of a charge's test, but still starts the impact's look (D65).
- `BTChampionAttackAction._deal_damage` — `bt_champion_attack_action.lua:767` — `hook` — Leaves modded players out of a lord's hits, the death explosion's too.
- `BTJumpSlamImpactAction.jump_slam_impact` and `catapult_players` — `bt_jump_slam_impact_action.lua:56` and `:70` — `hook` — Leave modded players out of the landing's throw.
- `BTThrowWeaponAction.check_overlap` — `bt_throw_weapon_action.lua:286` — `hook` — The flying axe passes over modded players.
- `BTPackMasterAttackAction.enter`, `BTCorruptorGrabAction.enter` and `BTCrazyJumpAction.enter` — `bt_pack_master_attack_action.lua:13`, `bt_corruptor_grab_action.lua:13` and `bt_crazy_jump_action.lua:21` — `hook_safe` — Announce a hook, grab or leap (F).
- `BTPackMasterAttackAction.run` — `bt_pack_master_attack_action.lua:58` — `hook` — Keeps the hook going while its answer is due.
- `BTCorruptorGrabAction.overlap_players` — `bt_corruptor_grab_action.lua:202` — `hook` — Skipped for a modded target; notes when the host's projectile arrived.
- `BTCorruptorGrabAction.run` — `bt_corruptor_grab_action.lua:79` — `hook` — Keeps the grab going while its answer is due.
- `BTCrazyJumpAction.check_colliding_players` — `bt_crazy_jump_action.lua:415` — `hook` — Leaves modded players out of the leap's test.
- `BTCrazyJumpAction.run` — `bt_crazy_jump_action.lua:109` — `hook` — Pins the player whose screen said so; holds a leap open while a pin is due (T30).
- `BTCrazyJumpAction.leave` — `bt_crazy_jump_action.lua:68` — `hook_safe` — Marks the leap over and logs how it ended.
- `PhysicsWorld.immediate_overlap` — engine — `hook` — Every overlap in the game: takes modded players out of the one an enemy's sweep, leap, monster attack or blast makes.
- `DamageUtils.check_distance` — `damage_utils.lua:2626` — `hook` — Returns false at a client-judged swing's damage frame, which switches off the host's hit test.
- `PlayerUnitHealthExtension.add_damage` — `player_unit_health_extension.lua:530` — `hook_safe` — Logs damage on a modded player that their own client didn't report (D56).
- `AiUtils.push_intersecting_players` — `ai_utils.lua:1452` — `hook` — Counts and logs monsters' pushes aside on modded players (T24).

### `HostReactions.lua` (host)
- `WeaponSystem.rpc_attack_hit` — `weapon_system.lua:205` — `hook` — Marks the enemy whose stagger the client decides while its hit is booked.
- `DamageUtils.stagger_ai` — `damage_utils.lua:3578` — `hook` — Skips the host's own stagger of that enemy; runs the checks and logs.
- `BTStaggerAction.enter` — `bt_stagger_action.lua:17` — `hook` — Starts a client's stagger from where they saw the enemy, sped up or shortened (D32); times staggers.
- `BTStaggerAction._select_animation` — `bt_stagger_action.lua:115` — `hook` — Plays the client's animation and facing.
- `BTBlockedAction.enter` — `bt_blocked_action.lua:13` — `hook` — Starts a client's recoil, and picks the host's own so it can be timed.
- `BTBlockedAction.run` — `bt_blocked_action.lua:96` — `hook` — Ends a client's recoil on time (D14).
- `BTBlockedAction.leave` — `bt_blocked_action.lua:58` — `hook_safe` — Logs why a recoil ended, and hands its stagger count on.
- `AnimationSystem.anim_event` and `anim_event_with_variable_float` — `animation_system.lua:119` and `:139` — `hook_safe` — Note each enemy's attack animation, for the recoil after it (D43).

### `Client.lua` (client)
- `LocomotionSystem.update` — `locomotion_system.lua:185` — `hook_safe` — Every frame, after the engine has moved the enemies: turns and moves the ones this screen decides (`Reactions.lua`, `Areas.lua`, `Shots.lua` and `BossAreas.lua` too).
- `WeaponSystem.send_rpc_attack_hit` — `weapon_system.lua:148` — `hook_safe` — Each hit this player lands: works out the stagger or kill.
- `ThrownUnitHuskExtension.init` — `thrown_unit_husk_extension.lua:8` — `hook_safe` — Finds the copy of a thrown axe (D68).
- `WeaponSystem.rpc_play_fx` — `weapon_system.lua:867` — `hook_safe` — Keeps the points of a lord's ground wave.

### `Reactions.lua` (client)
- `AnimationSystem.rpc_anim_event` — `animation_system.lua:358` — `hook` — Drops echoes, holds back the host's other changes until the echo, and ends swings, jets, aims and vomits.
- `AnimationSystem.rpc_anim_event_variable_float` — `animation_system.lua:292` — `hook` — The same; staggers arrive this way.
- `LocomotionSystem.rpc_set_animation_driven_movement` — `locomotion_system.lua:287` — `hook` — Skips the teleport while this screen moves the enemy.
- `LocomotionSystem.rpc_teleport_unit_with_yaw_rotation` — `locomotion_system.lua:406` — `hook` — The same, for a restagger's teleport.
- `LocomotionSystem.rpc_teleport_unit_to` — `locomotion_system.lua:386` — `hook_safe` — Sees a spawn end (T33).
- `LocomotionSystem.rpc_constrain_ai` — `locomotion_system.lua:493` — `hook_safe` — Sees climbs, which show no stagger.
- `AiHuskBaseExtension.init` and `unfreeze` — `ai_husk_base_extension.lua:5` and `:74` — `hook_safe` — A new or reused enemy copy: it may be spawning (T33).
- `PlayerProjectileUnitExtension.hit_enemy_damage` — `player_projectile_unit_extension.lua:682` — `hook` — Marks hits whose expected damage the game has already recorded.
- `TalentExtension.apply_buffs_from_talents` — `talent_extension.lua:78` — `hook_safe` — Notes the talents, for the damage maths (T44).
- `WeaponSystem.rpc_ai_weapon_shoot_start` and `rpc_ai_weapon_shoot_end` — `weapon_system.lua:491` and `:523` — `hook_safe` — Sees a ratling gunner shooting, which ignores some staggers.
- `AIInventorySystem.rpc_ai_drop_single_item` — `ai_inventory_system.lua:257` — `hook_safe` — Sees an enemy's shield break.
- `ChaosTrollHuskHealthExtension.add_damage` and `sync_damage_taken` — `chaos_troll_husk_health_extension.lua:125` and `:145` — `hook_safe` — Follow the host's numbers for a troll (D63).
- `DialogueSystem.rpc_play_dialogue_event` and `rpc_interrupt_dialogue_event` — `dialogue_system.lua:1735` and `:1862` — `hook` — Drop voice lines of enemies already dead here, which would crash the game.

### `HitResults.lua` (client)
- `HealthSystem.rpc_add_damage` — `health_system.lua:368` — `hook` — Drops the host's copy of a hit already shown.
- `StatusSystem.rpc_set_catapulted` — `status_system.lua:376` — `hook` — Drops the host's copy of a catapult already shown (D62).
- `LocomotionSystem.rpc_add_external_velocity` and `rpc_add_external_velocity_with_upper_limit` — `locomotion_system.lua:451` and `:465` — `hook` — Drop the host's copy of a push already applied.
- `UnitFramesHandler._sync_player_stats` and `UnitFrameUI.update_numeric_ui_health` — `unit_frames_handler.lua:649` and `unit_frame_ui.lua:1477` — `hook` — Mark when the HUD reads health.
- `PlayerUnitHealthExtension.current_health_percent`, `current_permanent_health_percent`, `current_permanent_health` and `current_temporary_health` — `player_unit_health_extension.lua:1000`, `:1019`, `:1073` and `:1090` — `hook` — Give the HUD, and only the HUD, the HP estimate.

### `Disablers.lua` (client)
- `StatusSystem.rpc_status_change_bool` — `status_system.lua:278` — `hook` — Drops the host's copy of a grab, pin, catch or knock-down already shown, and takes it as confirmed (D53).
- `AISystem.rpc_set_corruptor_beam_state` — `ai_system.lua:1519` — `hook` — Drops the second start of a leech's beam.

### `Blasts.lua`
- `NetworkTransmit.send_rpc_server` — `network_transmit.lua:185` — `hook_safe` — Client: this player's explosion goes out, so it's worked out here (D37).
- `PlayerProjectileUnitExtension.do_aoe` — `player_projectile_unit_extension.lua:1398` — `hook_safe` — Client: the same for their projectile's blast.
- `PlayerProjectileHuskExtension.do_aoe` — `player_projectile_husk_extension.lua:850` — `hook` — Host: notes a client's projectile blast.
- `AreaDamageSystem.rpc_create_explosion` — `area_damage_system.lua:473` — `hook` — Host: notes a client's blast. Client: judges an enemy blast (`EnemyBlasts.lua`).
- `AreaDamageSystem._damage_unit` — `area_damage_system.lua:313` — `hook` — Host: skips or holds its own stagger for a client's blast.

### `Shots.lua`
- `ProjectileSystem.physics_cb_light_weight_projectile_hit` — `projectile_system.lua:1683` — `hook` — Host: stops an enemy's shot at a modded player without hurting them. Client: judges the stream's bullets.
- `ProjectileSystem._fire_from_position_direction` — `projectile_system.lua:1174` — `hook` — Client: aims a stream at this player's live position.
- `ProjectileSystem.rpc_clients_continuous_shoot_stop` — `projectile_system.lua:1220` — `hook_safe` — Client: ends that aim.
- `ProjectileSystem.create_light_weight_projectile` — `projectile_system.lua:947` — `hook` — Host: captures an archer's arrow.
- `ProjectileSystem.rpc_client_spawn_light_weight_projectile` and `rpc_client_despawn_light_weight_projectile` — `projectile_system.lua:1237` and `:1246` — `hook_safe` and `hook` — Client: follow the copies of arrows and Deathrattler's bullets until judged.
- `ProjectileSystem.update` — `projectile_system.lua:122` — `hook_safe` — Client: ray-tests the shots it follows.
- `BTRatlingGunnerShootAction._start_shooting` — `bt_ratling_gunner_shoot_action.lua:284` — `hook_safe` — Host: tells the stream's target.
- `BTFireProjectileAction._fire_projectile` — `bt_fire_projectile_action.lua:271` — `hook` — Host: announces an arrow.
- `BTFireProjectileAction.enter` — `bt_fire_projectile_action.lua:24` — `hook_safe` — Host: tells the archer's target (D59).
- `BTStormfiendShootAction.initiate_firing_ratling_gun` — `bt_stormfiend_shoot_action.lua:758` — `hook_safe` — Host: tells the target of Deathrattler's gun.

### `Areas.lua`
- `AreaDamageTemplates.templates.globadier_area_dot_damage.server.update` — `area_damage_templates.lua:10` — `hook` — Host: leaves modded players out of the gas.
- `AreaDamageExtension.start_area_damage`, `update` and `destroy` — `area_damage_extension.lua:163`, `:299` and `:63` — `hook_safe` — Client: judges the gas's impact and ticks (D58).
- `BTWarpfireThrowerShootAction._close_range_attack`, `_attack_fire` and `_aim_at_target` — `bt_warpfire_thrower_shoot_action.lua:339`, `:530` and `:424` — `hook`, `hook_safe` and `hook_safe` — Host: leaves modded players out of the jet (T19), and announces it.
- `PhysicsWorld.linear_sphere_sweep` — engine — `hook` — Host, every sphere sweep in the game: takes modded players out of the jet's, the vomit's and the beam's.
- `BuffFunctionTemplates.functions.update_moving_through_warpfire`, `update_warpfirethrower_in_face`, `update_vomit_in_face`, `update_moving_through_vomit`, `update_warpfire_in_face` and `update_vermintide_in_face` — `buff_function_templates.lua:1401`, `:1788`, `:1225`, `:775`, `:1890` and `:1117` — `hook` — Both: the host's ticks of these buffs don't hurt a modded player; the client shows and reports its own (D58).
- `BuffSystem.rpc_add_buff` — `buff_system.lua:417` — `hook` — Client: drops the host's copy of those buffs for this player.
- `DamageBlobExtension.check_overlap` — `damage_blob_extension.lua:603` — `hook` — Host: leaves modded players out of a ground fire.
- `DamageBlobHuskExtension.init`, `add_damage_blob_fx` and `destroy` — `damage_blob_husk_extension.lua:5`, `:162` and `:55` — `hook_safe` — Client: rebuild the ground fire's line.
- `VortexExtension._update_attract_players` — `vortex_extension.lua:512` — `hook` — Host: leaves modded players out of a vortex's pull and catch.
- `VortexHuskExtension.init` and `destroy` — `vortex_husk_extension.lua:5` and `:77` — `hook_safe` — Client: the vortices to test this player against.

### `BossAreas.lua`
- `BTVomitAction.enter` — `bt_vomit_action.lua:19` — `hook_safe` — Host: announces a troll's vomit.
- `BTVomitAction.player_vomit_hit_check` — `bt_vomit_action.lua:255` — `hook` — Host: leaves modded players out of it.
- `BTStormfiendShootAction.shoot_hit_check` — `bt_stormfiend_shoot_action.lua:593` — `hook` — Host: leaves modded players out of the beam.
- `WeaponSystem.rpc_set_stormfiend_beam` — `weapon_system.lua:837` — `hook_safe` — Client: the beam goes on or off.
- `LiquidAreaDamageExtension._update_collision_detection` and `_pulse_damage` — `liquid_area_damage_extension.lua:630` and `:774` — `hook` — Host: leave modded players out of pools and fire walls.
- `LiquidAreaDamageHuskExtension.init`, `add_damage_blob` and `destroy` — `liquid_area_damage_husk_extension.lua:5`, `:65` and `:125` — `hook_safe` — Client: rebuild a pool's grid.
- `DamageWaveExtension.update` — `damage_wave_extension.lua:668` — `hook` — Host: leaves modded players out of a plague wave.
- `DamageWaveHuskExtension.set_running_wave` and `destroy` — `damage_wave_husk_extension.lua:145` and `:65` — `hook_safe` — Client: the waves to test this player against.

### `EnemyBlasts.lua` (host)
- `DamageUtils.create_explosion` — `damage_utils.lua:1049` — `hook` — Leaves modded players out of an enemy's blast, and remembers it.
- `NetworkTransmit.send_rpc_clients` — `network_transmit.lua:431` — `hook_safe` — Marks that blast as sent to the clients.
- `BTChaosSorcererSummoningAction.update_boss_rings` — `bt_chaos_sorcerer_summoning_action.lua:812` — `hook` — Leaves modded players out of the Drachenfels sorcerer's rings, and announces them.

## Commands
Run this from this folder.
- Build: `./build.bat < /dev/null` in Git Bash, or `.\build.bat` in PowerShell. Use this rather than calling `vmb build` directly, because it also writes the commit and branch that `/pingcomp version` reports. The output is saved to `build_log.txt`. Since the SDK's 2026-11-26 update its compiler won't bundle without `bundle_stripping.sjson` in this folder (`root_packages = false` builds every package, as the old compiler did), so keep that file. Steam puts the last Workshop upload back over the Workshop folder whenever the game launches, so build while the game is running and reload with Ctrl+Shift+R: a build made before launching is undone (2026-11-16: a solo test ran 3.2 instead of build 4). Check that `/pingcomp version` shows the build's stamp before testing.
- Handout PDF: `./handout_pdf.bat < /dev/null` in Git Bash, or `.\handout_pdf.bat` in PowerShell. It turns `Docs/Briefs/playtest-handout.md` into `Docs/Briefs/playtest-handout.pdf` (gitignored) with `Docs/handout_to_html.py` and headless Edge or Chrome. It needs Python 3 and installs nothing. The converter only understands the Markdown the handout uses, so check the PDF after adding anything new to the handout, such as nested lists or images.
- Timings: `py Docs/rebuild_timings.py [options] <log> [<log> ...]` (`python` if there is no `py`), with every host and client log that has readings; each log's side is worked out from its lines. It rebuilds `DEFAULTS` in `Timings.lua` from scratch from the logs' `[PingComp] timing` lines and the host's recoil-end lines, for every enemy (D47), shares stagger lengths between enemies whose shared ones all agree, writes stagger animations whose readings split as `false`, takes a recoil timing's biggest group of readings, the longer on a tie, after dropping readings under half of what the same recoil takes after the other attacks (D51), and prints what it shipped, what it left out and why (its docstring has the rules). A reading that names its speed counts only at normal speed. `--normal-speed <log>`: a log without speeds whose readings were all at normal speed (the 3.1 logs); in other logs without speeds, only an animation's lowest group of readings counts. `--no-host-cues <log>` leaves out a host log's recoil cues (the 2.1 and 2.2 hosts timed some from the wrong start). Recoil timings ship per attack when the attacks differ. `--dry-run` only prints. A log given to a flag must be given as a log too. `--handout Docs/Briefs/playtest-handout.md` writes the tally into the handout, between its tally lines (then rebuild the PDF); `--source` is the decompiled breed files it counts from (the reference repo by default). The 3.2 rebuild used every log in `TestLogs/` from 2.1 to the calibration session, with `--no-host-cues` for the 2.1 and 2.2 host logs and `--normal-speed` for both 3.1 logs and the build 3.1 calibration log (`TestLogs/2026-11-14-calibration/console-2026-11-14-00.21.27-…`); logs from 3.2 on name their speeds and need neither. Build 4's rebuild (D51) added Lance's two solo logs in `TestLogs/2026-11-16-solo/`, and the 2026-12-03 rebuild `TestLogs/2026-12-01-testers/` and `TestLogs/2026-12-02-testers/`. It is no longer run after playtests (T38).
- Stagger speed-ups: `py Docs/stagger_speedups.py <host log> <client log>`. From one session: how many of that client's staggers each speed-up limit cuts at the logged ping and at 100 ms more, the speed they need, and how far the client's copy was from the host's when it handed each enemy back (lines of enemies parked under the map, `from_host=parked`, are passed over, T34). With several clients, add `--from <name>`, the client's in-game name as the host's log writes it.

## Playtest logs
- Lance's own logs are in the game's `console_logs` folder (newest file = last session). Search them for `[PingComp]`.
- Logs sent in by other testers go in `TestLogs/` in this folder, which is gitignored because console logs contain Steam names and IDs. Read them from there. One subfolder per session keeps host and client logs together.
- A client line starts `[PingComp] client swing=` and a host line `[PingComp] host swing=`. The same swing has the same number in both logs, so a host log and a client log from one session can be matched line by line. `[PingComp] MARK` lines are testers' notes, and `[PingComp] ERROR` lines are caught errors.
- Before building on top of a playtested build, go through the brief's checklist for its logs (now the one in "Fixes after the 2026-12-02 playtest", and what "Not yet tested" still lists).

## Rules for this repo
- Edit only files inside this folder.
- Commit only after Lance confirms that commit, and never push (see the shared rules). When a change works, propose a one-line commit message.
- Never run `vmb upload`, `vmb publish` or `vmb create`. Workshop uploads are done by hand.
