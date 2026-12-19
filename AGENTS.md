# trail-scout-wow — guide for AI assistants

This file is for any AI agent (Claude Code, Codex, Cursor, Gemini CLI, Copilot…) opened on
this folder. You are helping a WoW Forever player use this toolkit: the in-game addon
TrailScout plus the offline Python tools that read its snapshot. You need to be able to read
files and run commands here; if you cannot, say so and fall back to the `/scout` copy box
(README → *Your first five minutes*).

Every player has a private `PLAYER.md` at the repo root (git-ignored): their character,
professions, language and any personal rules. Read it at the start of every session and
follow it; where it differs from this file, `PLAYER.md` wins. When it does not exist, this is
a new player: start with the onboarding below. `CLAUDE.md` only points Claude Code at these
two files.

`README.md` is the source of truth for commands, paths and features; this file says what to do
and in which order. The addon's own reference (slash commands, snapshot fields, alerts) is
`addon/TrailScout/README.md`.

## First session: onboarding

Work through these steps in order. Each ends on a check you can verify; move on only when it
passes.

1. **Player profile.** Ask the player for: main character name, class, race, faction, realm
   type (PvP or normal), professions, game client language, the folder of the game
   (`_forever_`, holding `Interface/` and `WTF/`), operating system, and whether they level
   with friends. Write the answers to `PLAYER.md` at the repo root (git-ignored, personal).
   Done when `PLAYER.md` exists with every field filled.
2. **Addon.** Guide the player through README → *Install* for their operating
   system, including Questie (Forever version) and TomTom. Done when the player confirms that
   TrailScout is enabled in game and they ran `/reload` with their main character.
3. **Tools.** Guide README → *Install the offline tools*, with `WOW_DIR` set to their game
   folder. Prefer setting `WOW_DIR` in the environment over editing `config.py`, which holds
   the author's defaults. Done when `tools/analyze.py` prints their own character name and a
   snapshot time from today.
4. **Tour.** Show the player what works for their class (README → *What works for each
   class*) and the in-game commands they will use most: `/scout`, `/reload`, `/whereis`,
   `/scout alerts`. Done when the player has tried `/whereis` on one NPC.

## Every session: "read"

The player's cue is a single word, **"read"** ("lee", "lê", "lis"... in their language),
usually right after a `/reload` in game. Treat it, and any request to plan their next steps,
as this routine:

1. Read `PLAYER.md`. Run `tools/analyze.py` (add `--char NAME` when they play an alt). If the
   snapshot is older than 30 minutes, ask for a `/reload` before planning.
2. Before planning, check the snapshot for: friends online and where they are (never plan
   around someone offline or far away), rested XP, and the NPC and location of every quest
   ready to turn in so none gets lost.
   Read the death lines and the *Mobs seen here* section too: they are what the game showed
   (level, rank, health, what was attacking at each death), not the quest database's Classic
   numbers. Do not send the player back solo to mobs that killed them or that sit three or
   more levels above; enemy nameplates must be on for the addon to see every attacker.
   In a group, quests marked `also on it:` are shared with those party members: plan those
   first, and after drawing a group route tell the player to type `/scout share`.
3. Read the *Bank, mail and other characters* section: quest items the player already owns
   away from their bags save a farming stop (plan the bank or mailbox visit instead), and mail
   close to expiring has to be collected. When the section says there is no data, the
   player lacks the Syndicator addon: say what they would gain by installing it.
4. Check upkeep and say what needs attention: the right weapon equipped and upgrades sitting
   in bags, free bag slots, durability, unspent talent or legacy points, professions close
   to their cap, empty gear slots, and for hunters ammo, pet food, pet level and what the pet
   can learn (`can learn now:` under the pet; when it says the list was not read, ask the
   player to open Beast Training once and `/reload`). For points and professions
   follow *Talents, legacy points and professions* below.
5. In the next steps, remind the player of the buffs worth grabbing before leaving (food,
   campfire and camp buffs they own) and say whether the hearthstone is worth using: where it
   is bound and its cooldown are in the snapshot (`hearth`), and it pays off when the route
   ends far from the turn-ins.
6. Before telling them to skip or abandon a quest, run `tools/route_check.py` with their
   planned route. A quest whose objectives sit on the route gets done on the way. Use the
   *Quest value here* section (estimated XP per minute, each quest timed alone) to rank what
   is left: a low number backs a skip, but say it is an estimate and name its caveats
   (assumed drop rate, elite, gray mobs).
7. The whole-zone route from `tools/map_route.py` is a starting point, not the plan: read it
   against the player's situation and cut what does not fit (stops marked `(elite)`, `(élite)` on a Spanish client, when they
   are solo, stops next to an enemy town on a PvP realm, poor XP per minute) with `--skip ID,ID`, which keeps the chains
   of everything else. When you propose a route, also draw it: if `WOW_AI_MAP_FILE` is set (a wow-ai chat), run
   `tools/map_route.py` with the quest IDs and waypoints of your plan; otherwise, for players
   with TomTom, run `tools/map_route.py --addon` and tell them to `/reload` and type
   `/scout route`. Put the rest of the plan in the same command: `--note "TEXT"` for each
   thing to buy or fetch, always with how many ("Auction house: 1 Elixir de sangre de trol
   inferior"), and `--talent "NAME"` for where the next talent points go, named as the client
   shows them. The addon prints the notes with the route and names the talent in its
   unspent-point alert, so the player does not have to come back and ask.
   The player reads the route in game: write every label and note in their language, with
   places, NPCs and quests named as their client shows them. The stops the script builds by
   itself already follow the client.
   A waypoint where the player has to do something (buy, train, turn in, use a mailbox)
   is written `ZONE:X,Y=task:label`: a plain waypoint is ticked off on arrival, so the
   player walking past it loses the step. When the stop is about quests in the log, tie it
   to them instead: `ZONE:X,Y=quest:ID[,ID]:label` (done once they are complete) or
   `ZONE:X,Y=turnin:ID[,ID]:label` (done once turned in). The addon ticks those off by
   itself and skips them after a `/reload`; a `task:` stop waits for `/scout route next`.
   When the objectives of one quest sit in different places, tie each stop to its own line:
   `ZONE:X,Y=quest:ID#N:label` (N = the objective's position in the quest log) is done when
   that line is, so the stops are not ticked off together.
8. Use `tools/guide.py <questID>` for quest details and `tools/inventory.py` for what to sell,
   auction or keep.
   Before telling the player to pick a quest up, read its `Status:` line: it says whether
   this character already turned it in, has it in the log, can take it now, or what still
   blocks it (level, a quest to turn in first). A quest missing from the log may be done,
   not waiting. `tools/map_route.py` refuses a quest that was already turned in.
   `tools/guide.py` also prints a *Client cache* block when the game client itself holds the
   quest (`Cache/WDB`, read by `tools/wdb.py`): its level, what it asks for and the reward
   choices, exactly as the server sent them. Where it differs from the quest database the
   client is right; name an item as the player's quest log shows it. The cache covers only
   quests and creatures this player has met and has no creature levels.
9. Look up game facts (quest rewards, item stats, zones) in current WoW Forever sources and
   say which ones you could not verify. Forever changes Classic in places, so Classic data is
   a fallback, labelled as such. Useful open sources: forever-xp.com (leveling routes with
   the reasons to skip a quest, talent builds, Blizzard's change notes) and the opendata
   project (github.com/wowlayerup-forever/opendata, with an MCP server). Quest XP in
   `analyze.py` already comes from the game client when the snapshot has it.

Answer in the player's language. Name quests, NPCs and zones as their game client shows them,
with the English name beside it.

## Saying how something is done

Most wrong advice here has come from filling a gap, not from bad data: a mechanic stated from
memory of Classic, or a guess presented as what the tools said. Before telling the player
*how* to do something (get an item, use an ability, tame a pet, run an escort, raise a
reputation), do one of these, in this order:

1. **Read what the tools already print.** `tools/guide.py <questID>` shows the quest text,
   what the client's own cache asks for, and for an item a quest NPC hands out, that NPC's
   other quests (`hands it out, not a drop`). A source with no drop rate is not a mob to
   kill.
2. **Check a number before repeating it.** Gear advice comes from the stats in the snapshot,
   not from the item's type or the tool's category. Compare with what is worn.
3. **Look it up in a source for Forever**, and name it. What each is good for:
   - Wowhead's Forever database: how a quest or an item works, from the comments.
   - Petopia's Forever pages (`wow-petopia.com/forever/`): which beast teaches which pet
     ability and rank, and how pets are trained.
   - forever-xp.com: leveling routes, talent builds, Blizzard's change notes.
   - opendata (`github.com/wowlayerup-forever/opendata`): exact, datamined items, spells and
     recipes. Its quest and NPC tables are small, and it has no dialogue or drop data yet.
   - QuestieDB, through the tools: where things are and how quests chain. It has no
     dialogue and no mechanics.
   - foreverchanges.pro: class spells and talent trees of the Forever client compared with
     Classic. Use it to confirm or drop a fact labelled "Classic rule".
   - Profession guides written for Forever, with its new recipes: Wowhead
     (`wowhead.com/forever/profession-leveling-guides/`) and
     `wow-professions.com/forever/`. Check one against the other.
   - Warcraft Tavern's Forever section (`warcrafttavern.com/forever/`): class leveling
     guides, and a database filled by what players meet in game. It is new: do not expect
     drop rates there yet.
   - Mobalytics (`mobalytics.gg/wow-forever/`): class guides, some with a talent path past
     level 40. Most were written for the beta, which stopped at level 30.
   - Metaforge (`metaforge.app/wow-forever/database`): a browsable item database.
   - The ForeverDB addon (CurseForge `forever-db`): drop chances, vendors, spawns, trainers
     and quest dialogue for other addons to read. The tools do not read it yet; when the
     player has it installed, its tables are in their AddOns folder.

   Blizzard hid about 40% of Forever's items from the game files (Icy Veins, September
   2026), so no item database is complete: what the player's client shows wins. Leave out
   sites that sell boosts (their guides are written to sell) and pages about a level cap
   other than 60.
4. **If none of them says, say so.** "The data does not say how he gives it: talk to him and
   tell me what he asks for" is a correct answer. A confident guess is not.

A screenshot or a line of chat from the player beats every source: ask for it when a step
depends on something only the game shows.

## Talents, legacy points and professions

`tools/analyze.py` prints two sections for this, *Talents and perk trees* and *Professions*.
Turn them into advice for this player, not a generic build:

- **Class talents.** The snapshot has every talent with its rank, the game's own description
  and whether a point can go there now. Recommend from the player's class, spec and how they
  play (`PLAYER.md`: solo or grouped, PvP realm, leveling or endgame), and say which talent
  the next points should open. Forever changed talents from Classic: trust the descriptions
  in the snapshot over anything you remember, and look up a current Forever build before
  recommending a full path.
- **Legacy points.** Forever has account-wide Legacy perk trees (Professions, Adventure,
  Resourcefulness) with their own points, earned from Legacy Challenges and capped per
  character. When the snapshot has them (`traitSystems`), treat unspent points like unspent
  talents and pick perks that match the player's professions and goals: a skinner or crafter
  gets more from the Professions tree, a solo leveler from Adventure. When the snapshot does
  not have them, say so and ask the player how many legacy points they have and where they
  are spent; do not guess.
- **Professions.** Use the skill levels and the skill-up recipes to say what to do next: the
  next rank to train before hitting the cap, which known recipes still give skill-ups (the
  *recipe costs* lines say which ones pay for themselves at auction and which lose money) and
  what materials they need (check the bags with `tools/inventory.py`), and whether a
  gathering skill is behind the zone (skinning below the level of the mobs being killed).
  Tie it to the route: a trainer on the way is a stop worth adding.
- Rules labelled "Classic rule" in the output are Classic values not confirmed on Forever.
  Pass that label on.

## Tools

Run them with the repo virtualenv: `.venv/bin/python tools/<script>.py` (on Windows
`.venv\Scripts\python tools\<script>.py`). Zones accept an ID or a partial zone name in
English or the client language (`17`, `barrens`, `"Mil Agujas"`).

| Script | Purpose |
|---|---|
| `tools/analyze.py [--char NAME] [zone …]` | Character summary, recent deaths with their attackers, mobs seen in the zone, the abilities learned with their highest rank, how often each ability is used and which never are, the last addon load report (`/scout addons load`: which addons cost the most), the Lua errors each addon raised this session, where talent and perk points can go, professions, reputations by standing, bank and mail, turn-ins, progress, unlocks, available quests |
| `tools/guide.py [--char NAME] <questID …>` | Where the character stands with the quest (`Status:` turned in, in the log, free to take, or what blocks it); start, turn-in, text, objectives with levels, ELITE and spawn clusters; what the game showed for a mob the player already met (`seen in game`); what the client's own cache holds for the quest (objectives, reward choices) and where the database differs; for a bought item, who sells it in the player's zone and the turn-in zone |
| `tools/route_check.py [--char NAME] ZONE:X,Y …` | Distance of each logged quest to a route, and XP at the current level |
| `tools/quest_value.py [--char NAME]` | Every logged quest ranked by estimated XP per minute, with minutes, quest XP and kill XP; other zones are timed from arriving there |
| `tools/map_route.py [--char NAME] [--addon \| --tomtom] [QUESTID \| turnin:QUESTID \| ZONE:X,Y=label …]` | Numbered route for the in-game map. No stops = the whole current zone with its quest chains: logged quests, what their turn-ins unlock and new quests to pick up, in dependency order (`--no-chains`, `--no-accept` to limit it). With stops: just those, turn-ins last. `--addon` writes it for `/scout route`; writes to `$WOW_AI_MAP_FILE` when set |
| `tools/inventory.py [--all]` | Vendor / auction / use / keep / turn-in for every character's bags, bank and mail (Syndicator + Auctionator). Ask for an Auctionator full scan and a `/reload` when prices are stale. It keeps ammo for the equipped ranged weapon, materials of a profession someone has and recipes not learned yet; the personal keep list is `config.KEEP_ITEMS` |
| `tools/ah_upgrades.py [--char NAME] [--fetch] [--max-gold N] [--days N]` | Gear on the auction house that beats what the character wears, per slot, scored with its stat weights from the last Auctionator scan and the opendata item table (`--fetch` downloads it once to `data/`). Random-suffix greens and items missing from the game files cannot be scored: it says how many |
| `tools/quest_rewards.py [--char NAME] [--items PATH] [--all]` | Quests not turned in whose reward beats what the character wears, best first, with trinkets listed apart. Rewards come from the client cache for quests it has met and from the quest database for the rest (it does not say which are choices); stats from the same item table as `ah_upgrades.py` |
| `tools/rxp_weights.py [--char NAME]` | RestedXP's stat weights for Forever for the character's class and level bracket, read from the installed RXPGuides addon, as a `/scout weights` line per spec |
| `tools/build_q.py` | Rebuild the `data/Q.pkl` cache from QuestieDB (the other tools do it when it is stale) |

## Class notes

Every class has built-in stat weights, one set per role (`CLASS_ROLES` in
`addon/TrailScout/TrailScout.lua`): damage, healer or tank, picked on the Settings page or
with `/scout weights <role>`. The ammo and pet alerts are hunter-only; the other
classes except warriors get a warning when a supply they carry (soul shards, reagents) runs low.

- The built-in sets are a starting point: the hunter one follows an older RestedXP table for
  levels 20-29, every other one is TrailScout's own estimate from Classic's rules, none
  checked against Forever: say so when you lean on one. RestedXP publishes weights for
  Forever per class, spec and ten-level bracket; `tools/analyze.py` (and
  `tools/rxp_weights.py`) read them from the player's own RXPGuides folder and print the
  `/scout weights` line for the character's bracket, saying whether the weights in use
  differ. Give the player that line when they do, and again when a new bracket starts. When the player's role does
  not match (`weights.role` in the snapshot), tell them which role to pick. To improve a set,
  look up current stat priorities for their class and spec and give them one line to type,
  for example `/scout weights int=1 sp=0.8 sta=0.5 spi=0.4`. Say where the numbers came from.
- Whether a character can use an item comes from the game, not from a table: the addon reads
  what the item's tooltip prints in red and marks such bag items `unusable` in the snapshot.
  Do not tell a player to equip or keep gear by its armor type and level alone (mail at 40
  has to be trained first, and Forever may not follow Classic there).
- Offline, `analyze.py` checks bag upgrades with the weights the player typed in game
  (`/scout weights`), then with `config.STAT_WEIGHTS` when the class is there, then with the
  class default the addon saved in the snapshot. Its output names which.

## Changing the repo

Write code, comments, script output and docs in English. Personal settings and rules go in
`PLAYER.md` or environment variables, never in tracked files; `CLAUDE.md` stays a pointer to
this file and `PLAYER.md`.

After any change to `addon/TrailScout/TrailScout.lua`, run `npm test` (see README →
*Development*) before asking the player to `/reload`.
