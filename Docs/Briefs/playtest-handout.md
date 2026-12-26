# Ping Compensation: playtest handout

For the mod's developers and playtesters. This describes **build 6.3**. It is updated with every build that changes what you see or what to test.

## What the mod does

In the normal game the host decides whether an enemy's attack hits you, and what your hits do to enemies, from a picture of you that is a ping out of date. This mod makes those decisions on your own screen: a block, dodge or step out of the way counts the way you saw it, the results of a hit on you show at once, and your staggers, kills and the recoil after your block show the instant they happen. The host accepts your game's results.

In this handout:

- **Trash** means slave rats, clan rats and marauders (with or without shields), fanatics, gors and ungors.
- **Elites** means stormvermin (with or without shields), maulers, Chaos warriors, bestigors, standard bearers and bulwarks.
- **Specials** means packmasters, gutter runners, Lifeleeches, ratling gunners, warpfire throwers, globadiers, ungor archers and Blightstormers.
- **Monsters** means rat ogres, stormfiends, Chaos spawn, Bile Trolls and minotaurs.
- **Lords** means the bosses at the end of some missions, such as Halescourge, Into the Nest, The War Camp, Skittergate and Castle Drachenfels.

## What's new since build 4

Builds 5 to 6.3 have been played only in part, so this covers all of them.

- **New after build 6.3.** A trash enemy that cannot see you on your screen, because a wall or a pillar is in the way, no longer hits you with its swing, and neither does an ungor archer up close. The normal game has this rule, but your game did not apply it.
- **New in build 6.3.** A bot leaving the party no longer costs you your hits: your game holds what it sends and passes it on about a ping later, without the "lost touch" message. The second push of a slam, a charge or an elite's sweep comes with the hit instead of a moment after it. Your kills count the game's damage bonus against staggered enemies, so fewer enemies flinch and then die a moment late. A pounce counts if it reached you on your screen, even if the gutter runner then bumped into something. Staggers on enemies that are spawning, falling or in a vortex show as the host plays them, instead of jumping. A grab or pin that is undone says why in your log. Everyone, the host included, needs this build.
- **Fixed since the 2026-12-02 playtest.** A packmaster's hook the host doesn't accept lets you go within about two seconds; before, you stayed stuck. Elites' overheads, and the Chaos warriors' sweeps, are judged on your screen; the host had still been judging most of them. A Blightstormer's vortex can catch you; before, the host refused every catch. An enemy that is climbing shows no stagger, as in the normal game.
- **Specials.** The packmaster's hook, the gutter runner's pounce and the Lifeleech's grab are judged on your screen, and the grab or pin starts at once. Bullets, arrows, the warpfire thrower's jet and the fire it leaves, the globadier's gas and the Blightstormer's vortex are judged from where you really are, and their damage shows at once. Your hits decide specials' staggers and kills on your screen.
- **Monsters and lords.** Their swings, slams, charges, the rat ogre's leap, the exalted champions' thrown axe and the Chaos spawn's grab are judged on your screen, and being thrown or knocked down plays at once, also from an elite's sweep. Your hits decide monsters' staggers and kills on your screen, and a Bile Troll falls the moment your hit brings it down.
- **Bosses' areas and explosions.** The Bile Troll's vomit, the stormfiend's warpfire, the pools and fire walls they leave, plague waves, Deathrattler's gun, enemies' explosions (the lords' missiles, standard bearers' banners, enemies that explode as they die) and the rings and death blast of the Castle Drachenfels lord are judged on your screen.
- **Vomit and plague waves push you once**, the moment they hit you on your screen. In the normal game every player's game pushes you once more, so you are pushed harder the more people play. The form asks how it feels.
- **Difficulty mods only the host runs** (build 6.2). When the host runs a mod that changes enemies and you don't, such as Onslaught or Dutch Spice, your game copies the host's enemy data at the start of each mission and in the keep, so your staggers and kills still show at once. Chat says so on your game and the host's.
- **Not met yet** in any playtest of these builds, so worth seeking out: beastmen, lords, monsters' charges, the rat ogre's leap, the thrown axe, the Chaos spawn's grab, the stormfiend's warpfire, plague waves and Deathrattler's gun.

## Before you play

1. Everyone who wants the mod uses the same build, the host included. Without it on the host, nothing changes for anyone.
2. Every player runs the same mods that change weapons. Mods that change enemies needn't match: your game copies the host's enemy data. With Deathwish, every player still needs "Cata 3 & Deathwish" enabled, and only the host switches it on.
3. In the keep, type `/pingcomp version`. Every player should show the same text in square brackets and "Enemy data matches yours". If a game has just copied the host's enemy data, that takes a few seconds.
4. If chat shows an error from Ping Compensation in the keep, send your log to the developers before starting a mission.
5. There is nothing to switch on for the log: playtest builds always write it, on every game, and `/pingcomp debug off` answers that it stays on.

## What to test

Play Champion or higher. Over the session, play against all three factions (Skaven, Chaos and beastmen), and at least one mission with a lord. Beastmen and lords matter most, since no playtest of these builds has met them. Whenever something looks wrong, type `/pingcomp mark` and a few words at once, for example `/pingcomp mark rat ogre slam hit me through my dodge`. It puts a line in your log at that moment.

1. **Swings** (clients). Block and dodge every kind of melee attack, from elites, monsters and lords: sweeps, overheads, shoves, slams, charges, the rat ogre's leap and the thrown axe. Overheads above all, from maulers, Chaos warriors and stormvermin patrols. Get hit by some too. Mark any that hit you after you dodged or blocked it on your screen, or missed when it looked like a hit.
2. **Two of you against one enemy** (clients). Stand beside another player in front of an elite or a monster and block or dodge its sweep. Each of you should be judged by what your own screen showed.
3. **Grabs and pins** (clients). Get hooked by a packmaster, pounced by a gutter runner, grabbed by a Lifeleech and by a Chaos spawn, and dodge some of them. Each should start the moment it reaches you. Mark any that jumped when the host caught up (the special, you, the pull or the beam), or that started and was then undone. Let a teammate kill or push the packmaster just as it hooks you: if the hook ends early, you should have control back within about two seconds. Mark it if you don't.
4. **Shots** (clients). Get shot at by ratling gunners, ungor archers and Deathrattler, and block some with a shield. Mark any shot that hit you when it looked like a miss, or missed when it looked like a hit, and any shooter that didn't point where its shots went.
5. **Areas** (clients). Walk into and out of the warpfire thrower's jet and fire, globadier gas, a Blightstormer's vortex, the Bile Troll's vomit and its pools, the stormfiend's warpfire and its fire walls, and plague waves. Each should catch or spare you as it looked, your health should drop with each tick while you are in it, and a slow should end as you step out. A vortex that reaches you should now lift you. Mark any that didn't.
6. **Explosions and the Drachenfels rings** (clients). Mark any explosion or ring that hurt or threw you when it looked like it missed you, or spared you when it looked like a hit.
7. **Throws and knock-downs** (clients). Mark any that played twice, or a moment late.
8. **Staggers, kills and falls** (clients). Hit, push and kill elites, specials and monsters, and watch the moment each stagger ends. The enemy should carry straight on. Hit a Bile Troll until it falls: it should fall at once. An enemy that is climbing should climb on when you hit it. Mark any pause, a fall that came late, or a climber that staggered and then jumped, with the enemy's name.
9. **Build 3.2's tests** (clients). Hit, push and block gors, ungors, shielded stormvermin, marauders, fanatics and savages, and mark any pause after a stagger. One player uses a melee weapon with the Opportunist trait (more push power against attacking enemies) on plague monks and savages while they attack, and marks any hit that should have staggered one but didn't.
10. **Losing touch** (clients). A bot leaving the party shouldn't make chat say the mod lost touch with the host any more. If it says so, mark it and note what had just happened, such as a player joining.
11. **Watching others** (host, and clients near another player). Watch the staggers, recoils, grabs and falls other players cause. Mark any enemy or player that jumps, slides, freezes or reacts twice.
12. **High ping** (the client with the highest ping). Mark any attack that has become too easy to avoid, above all the gutter runner's pounce, the packmaster's hook, monsters' charges and the rat ogre's leap, sweeps you backed out of, the stormfiend's warpfire and the lords' missiles.
13. **Difficulty mods** (everyone). Early in the session, the host plays a mission with their usual difficulty mods switched on. At its start, chat may say that a player's enemy data differed from the host's and that the host's was copied; your staggers and kills should then still show at once. Mark it if chat says instead that hits are decided on the host, and note which mods the host had on.

## What to send back

Every player sends these, clients as well as the host. The host's log shows what the host did; only a client's log shows what that client saw.

1. **Your console log.** Press `Win + R`, paste `%APPDATA%\Fatshark\Vermintide 2\console_logs` and press Enter. The game writes one file per launch: sort by "Date modified" and send every file from the session. On Linux or Steam Deck the folder is `steamapps/compatdata/552500/pfx/drive_c/users/steamuser/AppData/Roaming/Fatshark/Vermintide 2/console_logs`.
2. **If the game crashed**, say what you were doing, and send the newest file in `%APPDATA%\Fatshark\Vermintide 2\crash_dumps`.
3. **The form below.** The log already records your ping, build, role, switches, every judged attack and every timing, so the form only asks what the log can't show.
4. **A video clip**, if you can, for anything that looked wrong.

The console log contains your Steam name and ID, your PC's hardware and your Windows user name. Send it to the developers directly, not to a public channel.

## The form

Fill in your section only. Give each problem its own lines, with the enemy and roughly when, rather than one answer for all enemies.

```
EVERYONE
Name in game:
Career and melee weapon (and its trait):
Each problem (copy these four lines for every one):
  What happened:
  Which enemy:
  Roughly when (the time, or what you were doing):
  Marked with /pingcomp mark? (yes/no)

CLIENTS ONLY (skip if you hosted)
Attacks that hit you through a dodge, block or step aside, or missed when they shouldn't have (which enemy, roughly when):
Grabs or pins that looked wrong as they began or when the host caught up (which special, roughly when):
Shots, areas or explosions that caught or spared you against what you saw (which, roughly when):
Throws or knock-downs that played twice or late (which enemy, roughly when):
Enemies that paused after your stagger, or a Bile Troll that fell late (which enemy, roughly when):
Recoils that ended too early or too late (which enemy, roughly when):
Hits on plague monks or savages that should have staggered them (roughly when):
How hard vomit and plague waves pushed you (too weak, about right or too strong):
Attacks that felt too easy to avoid (which, roughly when):
Chat said the mod lost touch with the host (roughly when, what had just happened):
Chat said your enemy data differed from the host's (what it said, roughly when):

HOST ONLY (skip if you were a client)
Clients' staggers, recoils, grabs or falls that looked wrong (which enemy, roughly when):
Difficulty mods you had switched on (which, in which missions):
Chat said a player's enemy data differed from yours (what it said, roughly when):
```

## Commands

Typed into the game's chat. Every switch goes back to its default when the game restarts.

| Command | What it does |
|---|---|
| `/pingcomp version` | Lists the build each connected player runs, and whether their enemy data matches yours. |
| `/pingcomp mark <note>` | Writes a marker into your console log. |
| `/pingcomp stats` | Totals since the mission started. Also written to the log when a mission ends. |
| `/pingcomp timings` | Writes the stagger and recoil timings your game knows to the log. |
| `/pingcomp missing` or `missing <enemy>` | What the timings still lack: each covered enemy and a line for the rest, or one enemy, such as `missing chaos_warrior`. |
| `/pingcomp debug on` or `off` | The per-event lines in your log. Always on in playtest builds: `off` answers that it stays on. |
| `/pingcomp recoil anim`, `full` or `off` | Clients. The recoil after your block: `anim` (default) plays it at once, `full` its movement too, `off` waits for the host. |
| `/pingcomp attacks on` or `off` | Clients. Off leaves your staggers and kills to the host, a moment late. |
| `/pingcomp predict on` or `off` | Clients. Off waits for the host before showing a hit on you. |
| `/pingcomp dodgecount on` or `off` | Clients. On (default) applies your weapon's dodge count, as the game does for the host. |
| `/pingcomp facing on` or `off` | Clients. Leave it on; off makes you far harder to hit than in the normal game. |
| `/pingcomp stagger speed`, `end` or `off` | Host. How a client's stagger is shortened: `speed` (default) plays Skaven and ungor staggers faster and ends the others early, `end` ends all early, `off` leaves them full length. |
| `/pingcomp combowait on` or `off` | Host. On (default), a plague monk's frenzy waits up to half a second for the client's answer before its next blow. |
| `/pingcomp echo on` or `off` | Host. Also shows in chat when the host would have judged a swing differently. Off by default. |

## What is covered

- **Judged on your screen:** every enemy's melee attacks, from trash to lords, including charges, leaps and the thrown axe; the hook, pounce and both grabs; enemies' bullets and arrows; the warpfire thrower's jet and fire, globadier gas and the Blightstormer's vortex; the Bile Troll's vomit, the stormfiend's warpfire, their pools and fire walls, and plague waves; enemies' explosions, and the Drachenfels lord's rings and death blast.
- **Shown on your screen at once:** staggers and kills from your hits and blasts on every enemy but bulwarks and lords, and a Bile Troll's fall; the enemy's recoil after your block; the results of a hit on you, with its knockback, throw or knock-down; a grab, pin or vortex catch; each tick of damage from an area.
- **Still as in the normal game**, so a moment late when you aren't the host: bulwarks' and lords' staggers; staggers and kills from damage over time; a packmaster's drag and hoist and a Lifeleech's drain once you are caught; staggers on enemies that are spawning or falling, which play once that is over; the lords' missiles until they explode; a monster walking into you and pushing you aside; what an explosion a player set off does to you; and the staggers from another player's explosions.

## Known limits

- A stagger or recoil whose timing isn't known yet (see the table below) can be followed by a pause of about a ping.
- No enemy's recoil can be played faster, so the host ends it early instead, and other players see its end cut short. The same goes for staggers on Chaos enemies, gors and shielded stormvermin.
- An enemy at the very edge of a blast that only the host's blast reached gets the host's stagger, a moment late.
- Your game's damage reckoning doesn't include every damage bonus the host knows about. A kill that falls short shows a moment late; one that overshoots is finished off by the host and credited to you.
- If your game freezes or your connection stalls for more than 4 seconds, the host treats you as having no mod until you are back. Chat tells you when that happens.
- A mod that changes how an enemy behaves, not only its numbers, can't be copied to your game: your staggers and kills on that enemy then come from the host, a moment late, and chat names the enemy. If what can't be copied is shared by every enemy, such as an explosion only one game has, all your staggers and kills come from the host, and chat says so. Weapon balance mods must match on every player's game; that isn't checked.
- When an elite's shove knocks you off balance, that part still comes from the host, a moment late. The hit and its knockback show at once.
- When an attack reaches you but is aimed at another player, your screen judges it with the enemy facing the way the host shows it, which trails slightly.
- Vomit and plague waves push you once, not once per player as in the normal game.
- An explosion pushes you by your own distance from it. In the normal game everything nearer the blast weakens its push on you, so an explosion can push you a little harder than usual.
- A lasting effect an explosion leaves on you comes from the host, a moment late.
- A charge, a bestigor's or a minotaur's, can be seen to strike you when your screen judged that it missed. You take no damage from it.
- After repeated internal errors the mod switches itself off until the next mission and says so in chat. Send the log if you see that message.

## Timings the mod ships with

The mod ships with the stagger and recoil timings learned from earlier playtests. They are no longer rebuilt from new logs: they will be reworked with Fatshark's mod tools. Every game still writes its own timings to your log. A stagger counts once its animation has a length, a recoil once it has a timing after at least one kind of swing. Enemies that share animations share their timings: slave rats, clan rats and ungors; marauders, shielded marauders, fanatics and maulers; and stormvermin patrols and gors.

<!-- tally start: written by Docs/rebuild_timings.py --handout -->
| Enemy | Staggers timed | Recoils timed |
|---|---|---|
| Bestigor | 7 of 34 | 2 of 2 |
| Bile Troll | 1 of 4 | 0 of 0 |
| Blightstormer | 0 of 12 | 0 of 0 |
| Chaos spawn | 0 of 4 | 0 of 0 |
| Chaos spawn (Norsca) | 0 of 4 | 0 of 0 |
| Chaos warrior | 13 of 21 | 1 of 1 |
| Clan rat | 47 of 74 | 3 of 3 |
| Fanatic | 61 of 83 | 1 of 1 |
| Globadier | 5 of 17 | 0 of 0 |
| Gor | 22 of 36 | 2 of 2 |
| Gutter runner | 11 of 16 | 0 of 0 |
| Lifeleech | 0 of 12 | 0 of 0 |
| Marauder | 61 of 83 | 1 of 1 |
| Mauler | 61 of 83 | 2 of 2 |
| Mauler (tutorial) | 0 of 83 | 0 of 2 |
| Minotaur | 0 of 4 | 0 of 0 |
| Packmaster | 1 of 13 | 0 of 0 |
| Plague monk | 7 of 15 | 3 of 3 |
| Rat ogre | 0 of 4 | 0 of 0 |
| Ratling gunner | 4 of 25 | 0 of 0 |
| Savage | 39 of 79 | 3 of 3 |
| Shielded clan rat | 40 of 74 | 3 of 3 |
| Shielded marauder | 65 of 86 | 1 of 1 |
| Shielded stormvermin | 21 of 33 | 2 of 2 |
| Slave rat | 47 of 74 | 3 of 3 |
| Standard bearer | 0 of 30 | 0 of 2 |
| Standard bearer (crater) | 0 of 30 | 0 of 2 |
| Stormfiend | 0 of 5 | 0 of 0 |
| Stormvermin | 6 of 32 | 2 of 2 |
| Stormvermin patrol | 22 of 32 | 2 of 2 |
| Ungor | 47 of 83 | 3 of 3 |
| Ungor archer | 0 of 79 | 0 of 2 |
| Warpfire thrower | 5 of 25 | 0 of 0 |
| Other Skaven (7 types) | 0 of 225 | 0 of 5 |
| Other Chaos (12 types) | 3 of 273 | 0 of 4 |
| Other Beastmen (3 types) | 0 of 153 | 0 of 7 |
<!-- tally end -->

**For developers:** the message version is 18 (`VERSION` in `Shared.lua`), so build 6.3 can't play with build 6.2 or earlier. `Docs/Design_Reference.md` lists every hook, message and log line, and the design brief's "Not yet tested" and "Fixes after the 2026-12-02 playtest" say what to look for in the logs.
