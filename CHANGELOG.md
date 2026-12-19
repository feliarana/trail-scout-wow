# Changelog

Newest version first. The section of a version is what goes in the changelog box when its zip
is uploaded to CurseForge.

## TrailScout 1.20.0

- Roll advice: a gain under 3% of what is worn is called a tie and gets GREED, not NEED.
- Hunters: opening Beast Training once lets TrailScout read what the pet can be taught, with
  the cost in training points. From then on an alert names what fits the pet's level and
  unspent points ("Copito can learn Bite Rank 6 (17 points)"), and a pet sitting on ten or
  more unspent points asks for the window to be opened once. The list is in the snapshot
  (`pet.teach`, `pet.teachNow`) and `tools/analyze.py` prints it under the pet. Ranks the pet
  already has are left out, and a window the game shows empty counts as read.
- The loot arrow turns on the game's interact key, a setting every character of the account
  shares, and with no key bound the game shows its own notice at each login. TrailScout now
  says so, names the binding as the client shows it and where it is set, until a key is bound.
- Close to the next level (90% of it), one line names the finished quests that will pay less
  XP after it, so the ones nearby get turned in first. What the client pays for each logged
  quest is kept per character level; `tools/analyze.py` prints those numbers under a finished
  quest, the only measure of how fast Forever cuts the XP of a quest left behind.
- A route stop can be tied to one objective of a quest (`quest:ID#N` in `tools/map_route.py`):
  three bosses of one quest in three places are ticked off one by one, not together.
- An empty neck, ring or trinket slot from level 30 is named once, and again only when the
  set of empty slots changes. The snapshot lists every empty gear slot (`upkeep.emptySlots`).
- Rested XP is said at login, at most once an hour: how much and what share of the level.
  Starting the logout countdown outside an inn or a city is said on screen and in chat.
- Arriving in a place where the character died two or more times says how often and to whom,
  at most every half hour for a place.
- Party members carry their race in the snapshot.
- New tool `tools/ah_upgrades.py`: gear on the auction house that beats what the character
  wears, slot by slot, from the last Auctionator scan, the character's stat weights and the
  opendata item table (`--fetch` downloads it). It says what it cannot score: greens with a
  random suffix and the items missing from the game files.
- Quests tab: a reward the game has not told of yet now comes from the quest database
  (Questie's item table lists the quests that reward each item), so far fewer rows show
  "?" and the Reward order ranks the whole list, not only the rows on screen. The tooltip
  says when a reward list is the database's and not the game's.
- Offline tools: `tools/quest_rewards.py` lists the quests whose reward beats what the
  character wears, and `tools/guide.py` prints a quest's rewards from the quest database
  when the client cache has none. `tools/ah_upgrades.py` no longer offers thrown weapons to
  hunters.
- The snapshot says whether the game counted the character as resting (`resting`), and
  `tools/analyze.py` prints it.
- Tauren: with the loot arrow on, pointing at an herb while Cultivation is off cooldown says
  so once per herb, on screen and in chat. Its own switch is on the Settings page.
- Quest reward advice: a gain under half a point is now named as a slight upgrade. At low
  level a few points of armor are all an upgrade is, and the advice said "none is an upgrade".
- Quests tab: pressing "Copy for an AI" with no quest ticked now says to tick one first,
  instead of doing nothing, and the list no longer starts under the last lines of the
  summary on clients where that text wraps to more lines.

## TrailScout 1.19.0

- The NEED or GREED verdict is now also written over the roll window itself, beside the dice,
  not only in chat.
- The Quests tab has a "My level" tick, on by default: quests four or more levels above the
  character are left out (`/scout quests high` shows them, `level` hides them again). By XP
  they led the list, ahead of everything that can be done now. The tooltip of a row opens
  beside the window instead of over the buttons above the list.
- The Quests tab shows and filters by the game's own quest level once the game has answered
  for a quest; the tooltip says what the quest database had. The database had The Super
  Egg-O-Matic at level 60 where the client has it at 47. The game is asked about the rows in
  view under the current filters, and about the best paid quests hidden for their level, not
  only the first 200 by XP. A quest the game says it does not have is listed last.
- A quest a party member could not share for a missing prerequisite is recognised through
  whatever string the client has for it, so it works in English and every other language, not
  only through the Spanish text seen in game.
- `/scout quests` leaves out a quest that only sends the character on to one already done or
  in the log, when the quest database had not marked it as such.
- A recipe learned while the profession window is open, or from a trainer, is read again
  right away; before, the saved list missed it until the window was opened the next time. The
  list carries the skill it was read at, and `tools/analyze.py` says when it is ten points or
  more behind. A list saved without a profession name, or an old one made of another
  profession's recipes, is dropped at login.
- Pet training points are in the snapshot again: Forever answers through `C_PetInfo`, not the
  Classic call the addon used. On a client that answers neither, the snapshot carries the
  names of its pet functions (`pet.trainingApi`) and `tools/analyze.py` gives Classic's total
  for the pet's level and loyalty, labelled as such.
- The pet's stance ("Defensive") is no longer listed among the abilities it knows.
- `tools/analyze.py` no longer costs recipe lists kept from the addon's older names that are
  not a profession's own (one with no profession name, Fishing holding Leatherworking).
- Gear scores now count mana per 5 seconds. Forever reports it under a name the addon did
  not know, so an item with "Equip: Restores 2 mana per 5 sec." scored as if it had none and
  the stat was saved in the snapshot under its raw key.
- New switch on the Settings page, off by default: a bouncing arrow and an icon on the
  nearest corpse with loot, for when the game's sparkles are hard to see. It uses the client's
  own soft targeting, widened to 25 yards all around you, so the "Interact with Target" key
  loots that corpse and one a few steps away or behind you is marked too. The arrow hangs on
  the nameplate the client gives the corpse, which is switched on only while a corpse is in
  reach and you are out of combat; in a fight there is no arrow until it ends. Unticking the
  switch puts the game's settings back as they were.

## TrailScout 1.18.0

- Three commands got a place in the window: a route a party member shares now comes with an
  `[Accept]` link in chat, the Tools page has buttons to switch the Scout macro's attack on or
  off and to stop the macro, and the Start page has a "Nearest quest item" button
  (`/whereis quest`).
- Hunters: a melee weapon is no longer rated by its damage. The class default and the line
  `tools/rxp_weights.py` prints now set `dps=0`, so a plain dagger with more damage is not
  shown as an upgrade over one with agility. A hunter who typed weights before keeps the old
  `dps=3` until they type the new line; `tools/analyze.py` says so.
- A quest shared with you that fails for a missing earlier quest now tells you the chain even
  when the sharer does not run TrailScout: the addon reads the game's own message ("Porla
  couldn't share ..."), finds the quest by its title and prints how many earlier quests are
  missing, where the first one starts and the quest right before the shared one. Needs Questie.
- New `/scout quests` and a Quests tab in the window: every quest you could pick up right now,
  anywhere in the world, not just in your zone. Order it by XP at your level, by how much its
  reward improves your gear (your stat weights) or by zone, and tick which kinds to list: solo,
  group (the game's group tag, or an elite to kill) and dungeon. A click on a quest points the
  arrow at where it starts, and "Show on map" on its row opens the world map there. A small button beside the floating one opens it. Needs Questie.
  Rewards come from the game client, which only knows some quests ahead of time: a `?` means
  it has not said what that quest gives.
  The list comes from Questie's database, so each quest is also asked of the game: a green
  tick means the game knows it, a red cross that it does not (the quest may be gone from
  Forever). Tick the quests you want and press "Copy for an AI": the summary of your character
  is copied with those quests and where to pick each one up, asking for a route line back.
- Fixed the gear score of items with crit or hit: Forever hands those out in rating points
  (14 for "1% crit"), and the score counted each point as 1%. A warrior helm with 1% crit showed
  as a big upgrade for a hunter. The snapshot now saves crit and hit per 1% too.
- The gear score counts the enchant or armor kit on what you wear (stats, armor, attack and
  spell power), read from the green line of its tooltip. A drop used to look better than it
  was against enchanted gear. The snapshot saves it as `enchant`, and `tools/analyze.py`
  counts it too.
- `tools/analyze.py` checks bag upgrades with the weights typed in game with `/scout weights`
  before `config.STAT_WEIGHTS`, so the offline check and the tooltip agree and crit and hit
  count.

## TrailScout 1.17.0

- `/whereis` finds quest items: `/whereis <item name>` points at what an open quest's item
  comes from (the chest, plant or mob), and `/whereis quest` at the nearest thing to pick up
  of all your open quests. The Scout macro cannot do it: an object in the world is not
  something the game lets you target.
- Route buttons under the floating button while a route is loaded: Next stop, Previous stop,
  Restart route, View route (every stop with a Go button, to jump to any of them), Stop on
  map and Clear route, one click each instead of typing
  `/scout route next`. They move with the floating button, a small button beside it folds
  them away, and they have their own switch on the Settings page.
- `/scout addons load` opens its report in the copy box by itself when the 30 seconds are
  over, ready for Ctrl+C. In a fight it waits until the fight ends. The link in chat and
  `/scout addons copy` still open it again.
- `/scout route path on` hands Shortest Path Forever every stop left, not just the next one,
  so its tracker shows the time and distance of the whole route. Stops where you have
  something to do stay current until the route moves on.
- `tools/inventory.py` keeps more of what a character still uses instead of sending it to the
  vendor or the auction house: keys, bandages it can use, food its pet eats, the book that
  raises a profession's cap, and the materials of a recipe that still gives skill-ups.
- The quest reward advice stays quiet when no reward is an upgrade and none of them sells,
  such as the choice of your first mount. It used to name one as selling "for the most (0g 0s 0c)".

## TrailScout 1.16.0

- The snapshot TrailScout refreshes every 20 seconds now reuses your quest log, bags, online
  friends and communities until something changes them, so the addon allocates about a third less
  memory while you play. A `/reload` or a question still saves what the game holds right then.
- The snapshot now carries your reputations (`reputations`), and `tools/analyze.py` prints
  them by standing, so an AI can tell which discounts and faction rewards you already have.

## TrailScout 1.15.0

- `/scout route` can follow the real way to each stop when Shortest Path Forever is
  installed. Switch it on with **Follow the real path** on the Route page, or
  `/scout route path on`: the current stop is handed to that addon, so the road, the flights
  and the zeppelins show on both maps and in its journey tracker, and its arrow leads leg by
  leg. TomTom keeps the pins of the route but its straight arrow stays off, so two arrows
  never disagree, and the route no longer needs TomTom. Off by default: TomTom's arrow
  points straight at the stop and says how far it is, as before.

## TrailScout 1.14.1

- Loot advice, the tooltip score and the quest reward tip no longer recommend gear you cannot
  use. They ask the game: whatever its tooltip prints in red (an armor type you have not
  trained, a weapon skill you lack, another class) is not an upgrade, whatever its stats. A
  level 40 hunter was told to take mail shoulders as a quest reward before learning mail.
  The Classic table (mail and plate from level 40) is only used when the client gives no
  tooltip. Bag items carry the mark in the snapshot (`unusable`) and `tools/analyze.py`
  leaves them out of the upgrades.
- When the Scout macro lands on a mob another player already took (the grey health bar: no
  loot and no quest credit), TrailScout says so, takes the skull off it, and rewrites the
  macro so the next press moves on to the next enemy. Once your target is free the macro
  goes back to normal. An addon cannot pick a target and a macro cannot ask whether a mob is
  taken, so it costs one more press, and the next enemy may not be a quest mob.

## TrailScout 1.14.0

- The Scout macro takes targets of your own. `/scout macro add <name>` adds a mob by name,
  `/scout macro add` adds your current target, and `/scout macro targets` (or **Macro
  targets** on the Tools page) opens a small window: type names, or target a mob while it is
  open and its name goes in. Yours come before the quest mobs in the macro, so they win.
  `/scout macro remove <name>` and `/scout macro clear` take them out. Up to 8, kept across
  sessions.
- A quest mob can be left out of the Scout macro without dropping its quest: the targets
  window lists the quest mobs near you, each with a tick to untick, and
  `/scout macro skip <name>` / `unskip <name>` do the same. **Only my own targets** in that
  window, or `/scout macro only` (`only off` to undo), leaves every quest mob out.
- The targets window opens above the TrailScout window, which steps aside while it is up and
  comes back when it closes, with what was saved shown on the Tools page.
- The Help page's topic on a slow game mentions `/scout addons errors`.
- The Tools page lays its buttons out from the list of tools (three to a row, wrapping by
  group) and places the result box under the last row, so adding a tool no longer means
  moving the rest by hand. It looks the same.

## TrailScout 1.13.0

- Addon errors are counted. Every Lua error of every addon this session goes under the addon
  whose file raised it, with the first message and how many different ones there were;
  actions the game blocked for an addon are counted too. `/scout addons errors` lists them,
  most first, the Tools page has an **Addon errors** button, and `/scout addons load` shows
  the count beside what each addon costs: an addon that raises an error on every frame is a
  common reason for a slow game. Nothing is hidden: errors still reach the game's own window,
  and with BugGrabber installed TrailScout reads its list and leaves the handler alone.
  `tools/analyze.py` prints them. Errors are counted from the moment TrailScout loads, so
  an addon that fails while loading is in the list.
- `/whereis <party member>` no longer says it is following someone whose position the game
  hides (in an instance, or on another continent): it says why and stops there.
- A route stop tied to a quest is checked again when the quest log was not loaded yet at
  login; it used to wait for the next quest log event.
- Two buttons of the window were too narrow for their Spanish labels.
- Offline tools: an objective item that a quest NPC hands out is no longer shown as a drop.
  `tools/guide.py` says so and names that NPC's other quests with what they ask for (the fish
  of Catch of the Day come from a repeatable quest that wants shellfish), and the
  XP-per-minute estimate stops counting kills for it.
- `AGENTS.md` has a section on saying how something is done: read what the tools print, check
  numbers, look it up in a named Forever source, and say so when no source has it.

## TrailScout 1.12.2

- `/whereis map` after following a party member opens the map on them: the last place was
  written to the wrong variable, so the map stayed on the previous search.
- The window's Help page explains the features added since 1.11: playing in a group, the
  Scout macro, and the Tools page with your abilities and the addon load report.
- The addon load report's units are translated (ms per frame, peak).
- Tests: the route check, the inventory classifier and following a party member are covered,
  and `tests/coverage_tools.py` reports line coverage of the tools with nothing to install.
- Offline tools: `tools/map_route.py` says which quest stops it left out when they have
  nothing in the route's zone, and how to place them; they used to vanish without a word.
- Offline tools: the XP-per-minute estimate times the mob worth killing when several drop an
  objective item about as often. It used to take the first one listed, often a gray mob, and
  a quest like Centaur Bounty looked worthless.
- Offline tools: `tools/guide.py` shows the quest XP the game reports for a quest in the log,
  as `tools/analyze.py` does, not the database's guess for the level.
- Offline tools: Mulgore and Desolace are neighbours (Skyview Mesa opens on foot into east
  Desolace), so nearby-quest searches cover both.

## TrailScout 1.12.1

- Offline tools: with RestedXP (RXPGuides) installed, `tools/analyze.py` prints RestedXP's
  stat weights for Forever for your class and level bracket as a `/scout weights` line, and
  says whether the weights you use differ. `tools/rxp_weights.py` prints them alone.

- `/scout abilities` lists what the character has learned: each ability once with its highest
  rank, tab by tab, and the skills with their level. A `/scout` question that mentions
  abilities, spells or ranks brings the same list into the summary, and `tools/analyze.py`
  prints it.
- The TrailScout window has a Tools page: buttons grouped under Your character, Addons and
  Group (My abilities, Measure addon load, Last addon report, Check my addons, Share route,
  Ready check, Scout macro). Every answer lands in a box in the window that can be selected
  and copied (Select all, then Ctrl+C); the addon report appears there when it is ready.
- The window is easier to find your way in: the tabs follow the order they are used (Start,
  Route, Tools, Settings, Help), the tab of the page on show stays lit, and every tab and
  button says what it does, with its command, when the mouse is over it.

## TrailScout 1.12.0

- `/scout addons load` measures for 30 seconds what every loaded addon costs: memory, how much
  it allocates, and CPU time when the client measures it (`/console scriptProfile 1` and a
  `/reload`). The costliest are printed first, and a **[Copy the report]** link in chat (or
  `/scout addons copy`) opens the whole report in the copy box, to paste to whoever is helping
  find the addon that slows the game. `tools/analyze.py` prints the last report.
- The copy box keeps its text: a key pressed by accident no longer replaces the summary.
- TrailScout is much lighter on memory (it allocated some 300 KB per second on a hunter with
  a nearly full quest log). The upkeep check ran about once a second, set off by the pet's
  happiness, and read the whole quest log each time: now at most once every 5 seconds, and
  the quest log only when its warning is due. The Scout macro and the route's quest stops
  are only worked out again when the quest log changed or you moved. Ability counting
  listens to your casts and your pet's only.
- The snapshot records what the addon itself costs: memory by event and timer (`selfCost`)
  and per snapshot section (`buildCost`). `tools/analyze.py` prints both.
- Ability use is counted: every cast of the player and the pet that goes off, by name, next to
  the number of fights. `tools/analyze.py` ranks them and names the known abilities that were
  never used, on a bar or off it.
- Recipes are saved with what they take and make (open the profession window once), and
  `tools/analyze.py` costs each one: materials at auction prices against what the result
  sells for after the cut, best profit first.
- A quest share that fails for a missing earlier quest now says what is missing: the sharer
  sees the quest before it and where the chain begins, and a party member with TrailScout
  gets the earlier quests they still need, with the NPC, zone and coordinates where each
  starts.
- `tools/inventory.py` reads Auctionator's price database again: big databases are now saved
  as a list of chunks per realm, which showed as "0 prices, latest scan never".
- Route stops know their quest: a stop is ticked off by itself once its quest is complete or
  turned in, and a `/reload` skips what the quest log says is done instead of sending the
  player back. `tools/map_route.py` ties quest stops automatically and takes
  `ZONE:X,Y=quest:ID:label` and `ZONE:X,Y=turnin:ID:label` for hand-written ones.
- The `/scout` copy box summary is in the client's language too (Spanish on a Spanish client);
  the `FX1` marker and the `Q<id>` quest tags are unchanged.
- Routes written by `tools/map_route.py` are in the client's language throughout: the words
  around the names (buy, accept from, elite, more, the title) are Spanish on a Spanish client.
- The snapshot keeps what the hunter's pet knows (each ability with its rank) and its unspent
  training points; `tools/analyze.py` prints them under the pet.
- A route written with `tools/map_route.py --addon` can carry the rest of the plan:
  `--note TEXT` lines (what to buy and how many) are printed with `/scout route`, and
  `--talent NAME` makes the unspent talent point alert name the talent to take.
- `/scout route list` prints every stop with the current one marked, and
  `/scout route map <n>` opens the world map on any stop, passed ones included.
- The TrailScout window has a Route page: every stop as a row (click to open the world map
  on it, Go to make it the current stop), the plan's notes, and Follow, Next and Clear buttons.
- `tools/map_route.py`: a waypoint labelled `task:...` waits for `/scout route next` instead
  of being ticked off on arrival.
- A route written by the tools starts by itself after the `/reload`. TomTom no longer drops a
  stop on arrival and sends the arrow to the nearest other stop.
- Deaths with no enemy around are reported as a fall or other damage from the world, with
  the kind of damage when the game's death recap names it.
- The trainer window is read again once the client has filled it (the list was saved empty).
- `tools/analyze.py` no longer lists a wand as an upgrade for a class that cannot use one.

## TrailScout 1.11.0

- `/scout macro` writes a macro named Scout that targets the mobs of your open quests near you, marks the one it finds with a skull, pings it and attacks. Drag it to a bar once: it rewrites itself as your quests and position change, never in combat. `/scout macro noattack` only targets and marks.
- `/scout share` sends the loaded route to your party. Members with TrailScout take it with `/scout share accept`; everyone else reads the current stop, with zone and coordinates, in party chat.
- `/scout ready` says in party chat what you are short of before a dungeon (gear, bags, ammo or class supplies, drinks, bandages). Members with TrailScout answer with their own line, shown only to you.
- Deaths now record what killed you: the game's own death recap (who landed the last hits, with what and for how much) and the mobs that were on you or your pet. Turn enemy nameplates on to catch every attacker.
- Every mob you target or fight is kept with the level range, rank and health the game shows. The quest database has Classic's numbers and nothing for Forever's new mobs.
- New reminders: pet food low at a vendor that sells what your pet eats, drinks low at a vendor that sells water, quest log almost full (naming the gray quests you could drop), a long class buff that dropped, a shaman weapon with no imbue, a warlock with no demon, a tank with no shield, bandages running low for warriors, and more soul shards wanted once a warlock is grouped.
- A quest that lets you pick a reward now gets a chat line saying which choice is the upgrade for you, or which one sells for the most when none is.
- The snapshot lists, for each quest, the party members who have it too. The game answers this for anyone in your party; they do not need the addon.
- Offline tools: `tools/inventory.py` no longer tells you to sell what a character still uses: ammo for the ranged weapon it has equipped (and it says so when ammo fits no weapon of yours), materials of a profession it has, and recipes for its professions that it has not learned.
- Offline tools: `tools/guide.py` shows what the game client's own cache holds for a quest (level, what it asks for, reward choices) and where the quest database differs, and what you saw in game for its mobs. `tools/analyze.py` lists recent deaths with their cause and the mobs seen in your zone, hardest first.

## TrailScout 1.10.0

- New reminders for the classes that carry supplies: warlocks (Soul Shards), shamans (Ankh), mages (runes, Arcane Powder, Light Feather), priests (candles, Light Feather), druids (seeds, Wild Berries, Wild Thornroot), paladins (Symbols) and rogues (Flash Powder, Blinding Powder). You are told once when one runs low and once when it runs out.
- Only a supply your character has carried in the last week is watched, so nothing warns about a spell you have not learned or a reagent you no longer need. The switch is shared with the hunter's ammo reminder on the Settings page.
- A question you type yourself that mentions talents now brings the list of talents that can take a point, like the ready-made talent question does.

## TrailScout 1.9.0

- The summary you paste into an AI chat now says your race, class and faction, and lists the talents and perks you have taken.
- Asking "Where do my talent points go?" adds every talent that can take a point, with the game's own description, so the AI can answer without reading any file. The same list is added whenever you have a talent or legacy point to spend.
- Offline tools: a quest item that is bought, not looted, now shows who sells it near you (`tools/guide.py`) and becomes a "Buy ..." stop on the route (`tools/map_route.py`). It used to be listed as "no known spawns".
- Offline tools: opening one profession window no longer hides the recipes recorded earlier for your other professions.

## TrailScout 1.8.1

- `/whereis` on your target and the record of who gave you each quest no longer depend on the hidden parts of an NPC's identifier being plain numbers. Forever scrambles those parts, which could make both fail without a message.

## TrailScout 1.8.0

- Loot advice now works for every class out of the box. Warriors, paladins, rogues, priests, shamans, mages, warlocks and druids get their own stat weights, so NEED or GREED on rolls and the score line on tooltips appear without setting anything up.
- Classes with more than one job pick a role: damage, healer or tank. Use the new buttons on the Settings page or type `/scout weights healer` (`tank`, `melee`, `caster`).
- Spell critical strike and spell hit are now scored (`spellcrit`, `spellhit` in `/scout weights`).
- The new weights are TrailScout's own estimates for leveling, worked out from Classic's rules and not yet checked against Forever's changes. Hunters keep theirs. You can still tune any number with `/scout weights`.
- The floating button now sits above quest trackers and bag bars, so it can be clicked and dragged when it is next to one.

## TrailScout 1.7.0

- Routes from an AI chat, with no extra tools: the new question **Plan a route for me** asks the assistant to end its answer with one line that starts with `TSR1`. Paste that line into the new box on the Start page (or type `/scout import <line>`) and the route starts, with a waypoint per stop.
- The game places the stops itself from Questie's data: one stop for each place a quest's open objectives send you to (drops, objects and vendors), where it is turned in, or any NPC or object by name. Objectives you already finished are skipped, and stops that cannot be placed are listed in chat instead of failing the whole route.
- Stops in a row at the same place (several turn-ins in one town) are merged into one stop.
- The summary now carries the number of the map you are on, so a route can also name a plain place by coordinates.
- A **Clear route** button beside the route box takes the waypoints off the map.
- An imported route is kept across `/reload`. When the offline tools write a newer route, that one is used.

## TrailScout 1.6.1

- A floating TrailScout button that you can drag anywhere on screen, besides the one on the minimap. Each has its own switch in Settings.
- Window layout fixes: no button runs past the edge any more, and the stat weights line is full width and shown from its start.

## TrailScout 1.6.0

- New TrailScout window: click the button on the minimap. It opens by itself the first time you log in with a character, so nothing has to be typed.
- Start page: six ready-made questions for an AI (what to do next, quests to do or skip, talents, what to sell, gear in your bags, stat weights for your class) and a box for your own. One click copies the summary with the question in it, in your language.
- Start page: a search box to find NPCs, objects and party members, with Show on map and Clear arrow.
- Settings page: switch each reminder on or off (bags, durability, talent points, ammo, pet), the loot roll advice, the tooltip score line and the minimap button; edit your stat weights in place; buttons to copy the summary, start or clear a route and check your addons.
- Help page: every feature explained, with its commands. `/scout guide` opens it directly.
- The minimap button can be dragged around the minimap; right-click opens the copy box.
- Spanish is now neutral Latin American, and covers everything: the new window, the addon list note and the `/scout addons` categories.

## TrailScout 1.5.2

- The snapshot now includes the size of every zone in yards, measured from the game client. The offline tools use it to estimate walking time and rank your quests by XP per minute.

## TrailScout 1.5.1

- The snapshot now records what the game client itself says each quest in your log pays in XP at your level. This covers Forever's new quests, which quest databases do not have yet.
- It also remembers who gave you each quest and where you were when you accepted it.

## TrailScout 1.5.0

First public release. Works with any class and faction on World of Warcraft: Forever.

Before this release the addon was called ForeverScout. It was renamed because another addon
on CurseForge already has that name. If you had the earlier version: delete the old
`Interface/AddOns/ForeverScout` folder and install `TrailScout`. The game keeps addon data
per addon name, so in-game settings (your stat weights, the alerts switch) start fresh; the
offline tools still read the history saved under the old name.

### Ask an AI about your character
- `/scout` opens a box with a summary of your character (level, zone, quests with progress, bags, gear, party, friends online). Press Ctrl+C and paste it into any AI chat.
- `/scout <question>` includes your question in the summary.
- `/reload` writes the full snapshot to disk for the optional offline tools.

### Find things
- `/whereis <name>` finds an NPC or a world object: distance, a TomTom arrow and a clickable **[Show on map]** link. Works without TomTom too (no arrow).
- `/whereis <party member>` follows a party member live.
- `/whereis map` opens the map on the last result again.

### Routes
- `/scout route` walks a route stop by stop with TomTom waypoints. `/scout route next` moves on, `/scout route clear` removes it. The current stop survives a `/reload`.

### Loot advice
- NEED or GREED in chat on every loot roll, and a score line on gear tooltips against what you wear.
- Hunters have built-in stat weights. Every other class sets its own with `/scout weights`.

### Reminders
- Bags almost full, low durability, unspent talent points.
- Hunters: low ammo, and a dead, missing or unhappy pet.
- `/scout alerts on|off`.

### Snapshot contents
- Quests with objectives, quest log size, gear and bags with stats, professions and known recipes.
- Talents with the game's own descriptions and where a point can go.
- Legacy perk trees and unspent legacy points.
- Pet happiness, loyalty and diet.
- XP pace, deaths, dungeon runs, known flight paths.

### Other
- `/scout help` explains every command.
- English and Spanish (esMX, esES), following your game client.
- `/scout addons` lists addons you have that do the same job twice.
- Questie and TomTom are optional: only `/whereis` and `/scout route` use them.

### Known limits
- Tested on one setup so far (hunter, Spanish client). Reports are welcome on the GitHub issues page.
- Players outside your party cannot be located: the game does not give addons their position.
- Bank and mail are only read by the offline tools, and need the Syndicator addon.
