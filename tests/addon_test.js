// Loads addon/TrailScout/TrailScout.lua in a Lua VM (fengari) against tests/wow_stub.lua
// and checks its behaviour without the game. Run with: npm test
//
// Each test gets a fresh VM. `setup` is Lua run before the addon loads (to configure STUB),
// `body` is Lua run after it; a failed assert() fails the test.
const test = require("node:test");
const assert = require("node:assert");
const fs = require("node:fs");
const path = require("node:path");
const luaparse = require("luaparse");
const { lua, lauxlib, lualib, to_luastring } = require("fengari");

const ADDON = path.join(__dirname, "..", "addon", "TrailScout", "TrailScout.lua");
const STUB = path.join(__dirname, "wow_stub.lua");

function exec(L, code, name) {
  const buffer = to_luastring(code);
  const status = lauxlib.luaL_loadbuffer(L, buffer, buffer.length, to_luastring("@" + name));
  if (status !== lua.LUA_OK || lua.lua_pcall(L, 0, 0, 0) !== lua.LUA_OK) {
    const message = lua.lua_tojsstring(L, -1);
    lua.lua_pop(L, 1);
    throw new Error(message);
  }
}

function withAddon(setup, body) {
  const L = lauxlib.luaL_newstate();
  lualib.luaL_openlibs(L);
  exec(L, fs.readFileSync(STUB, "utf8"), "wow_stub.lua");
  exec(L, setup || "", "setup");
  exec(L, fs.readFileSync(ADDON, "utf8"), "TrailScout.lua");
  exec(L, body, "test");
}

// Like withAddon, but returns the string the test left in the global EXPORT, so one VM's
// output (messages a player sent) can be fed to another VM (the player who receives them).
function withAddonExport(setup, body) {
  const L = lauxlib.luaL_newstate();
  lualib.luaL_openlibs(L);
  exec(L, fs.readFileSync(STUB, "utf8"), "wow_stub.lua");
  exec(L, setup || "", "setup");
  exec(L, fs.readFileSync(ADDON, "utf8"), "TrailScout.lua");
  exec(L, body, "test");
  lua.lua_getglobal(L, to_luastring("EXPORT"));
  const out = lua.lua_tojsstring(L, -1);
  lua.lua_pop(L, 1);
  return out;
}

// Shared Lua helpers: log in and let the first snapshot, welcome line and alert check run.
const LOGIN = `
  local function login()
    STUB.fire("PLAYER_LOGIN")
    STUB.advance(12)
  end
  local function slash(text) SlashCmdList.TRAILSCOUT(text) end
`;

// A bag with one junk item so the snapshot counts as valid (it must see bag contents).
const ONE_ITEM = `
  local junk = STUB.item({ id = 1, name = "Linen Cloth", type = "Trade Goods" })
  STUB.bags[0] = { size = 16, [1] = { junk, 5 } }
`;

test("addon source is valid Lua 5.1", () => {
  assert.doesNotThrow(() => luaparse.parse(fs.readFileSync(ADDON, "utf8"), { luaVersion: "5.1" }));
});

test("login builds a complete snapshot with no section errors", () => {
  withAddon(ONE_ITEM + `
    STUB.quests = { { id = 549, title = "WANTED: Syndicate Personnel", level = 22 },
                    { id = 5881, title = "Calling in the Reserves", level = 28, complete = true } }
  `, LOGIN + `
    login()
    local snap = TrailScoutDB
    assert(snap, "no snapshot saved")
    if snap.errors then
      for key, message in pairs(snap.errors) do error("section " .. key .. " failed: " .. message) end
    end
    assert(snap.level == 30 and snap.class == "HUNTER" and snap.race == "Troll")
    assert(#snap.quests == 2 and snap.quests[2].complete == 1)
    assert(snap.questLog.count == 2 and snap.questLog.max == 40)
    assert(#snap.completedQuests == 3)
    assert(snap.location.mapID == 1424 and snap.location.x == 61)
    assert(snap.upkeep.freeSlots == 15 and snap.upkeep.totalSlots == 16)
    assert(snap.pace and snap.pace.sessionXP == 0)
    assert(snap.talents.trees[1].nodes[1].name == "Endurance Training")
    -- Reputations: the open header is dropped, the collapsed one is kept by name.
    local reps = snap.reputations
    assert(#reps == 3, "reputations: " .. #reps)
    assert(reps[1].name == "Darkspear Trolls" and reps[1].standing == 6 and reps[1].id == 530)
    assert(reps[1].value == 3500 and reps[1].max == 12000)
    assert(reps[3].name == "Steamwheedle Cartel" and reps[3].collapsed == true)
  `);
});

test("a snapshot with empty bags never overwrites a good one", () => {
  withAddon(ONE_ITEM, LOGIN + `
    login()
    assert(TrailScoutDB.level == 30)
    STUB.bags[0] = { size = 16 }
    STUB.player.level = 31
    STUB.fire("PLAYER_LOGOUT")
    assert(TrailScoutDB.level == 30, "torn-down logout data replaced the snapshot")
  `);
});

test("bag stacks are keyed by item string, so random suffixes stay separate", () => {
  withAddon(`
    local monkey = STUB.item({ id = 9000, suffix = 588, name = "Bandit Boots of the Monkey",
      equipLoc = "INVTYPE_FEET", classID = 4, subClassID = 2, stats = { ITEM_MOD_AGILITY_SHORT = 5 } })
    local bear = STUB.item({ id = 9000, suffix = 1200, name = "Bandit Boots of the Bear",
      equipLoc = "INVTYPE_FEET", classID = 4, subClassID = 2, stats = { ITEM_MOD_STRENGTH_SHORT = 5 } })
    local arrows = STUB.item({ id = 3030, name = "Razor Arrow", classID = 6 })
    STUB.bags[0] = { size = 16, [1] = { monkey, 1 }, [2] = { bear, 1 }, [3] = { arrows, 200 }, [4] = { arrows, 150 } }
  `, LOGIN + `
    login()
    local boots, arrows = 0, nil
    for _, item in ipairs(TrailScoutDB.bags) do
      if item.id == 9000 then boots = boots + 1 end
      if item.id == 3030 then arrows = item end
    end
    assert(boots == 2, "expected two boot entries, got " .. boots)
    assert(arrows and arrows.count == 350, "identical stacks must still merge")
  `);
});

test("crit and hit come from the client as rating points and are saved per 1%", () => {
  withAddon(`
    CR_CRIT_MELEE, CR_HIT_MELEE = 9, 6
    function GetCombatRatingBonusForCombatRatingValue(kind, value)
      return kind == CR_CRIT_MELEE and value / 14 or value / 10
    end
    local helm = STUB.item({ id = 9100, name = "Raging Berserker's Helm", equipLoc = "INVTYPE_HEAD", classID = 4,
      subClassID = 3, stats = { ITEM_MOD_STRENGTH_SHORT = 13, ITEM_MOD_CRIT_RATING_SHORT = 14, ITEM_MOD_HIT_RATING_SHORT = 20 } })
    STUB.bags[0] = { size = 16, [1] = { helm, 1 } }
  `, LOGIN + `
    login()
    local helm
    for _, item in ipairs(TrailScoutDB.bags) do if item.id == 9100 then helm = item end end
    assert(helm and helm.stats.crit == 1, "14 crit rating is 1% crit, got " .. tostring(helm and helm.stats.crit))
    assert(helm.stats.hit == 2 and helm.stats.str == 13)
  `);
});

test("mana per 5 seconds is read under the name Forever gives it", () => {
  withAddon(`
    local pads = STUB.item({ id = 9150, name = "Unstable Crystal Shoulderpads", equipLoc = "INVTYPE_SHOULDER",
      classID = 4, subClassID = 2, stats = { ITEM_MOD_AGILITY_SHORT = 9, ITEM_MOD_MANA_REGENERATION_SHORT = 2 } })
    STUB.bags[0] = { size = 16, [1] = { pads, 1 } }
  `, LOGIN + `
    login()
    local pads
    for _, item in ipairs(TrailScoutDB.bags) do if item.id == 9150 then pads = item end end
    assert(pads and pads.stats.mp5 == 2, "expected mp5 = 2, got " .. tostring(pads and pads.stats.mp5))
    assert(pads.stats.ITEM_MOD_MANA_REGENERATION_SHORT == nil, "the raw key must not be saved")
  `);
});

test("the enchant on worn gear counts when a drop is compared with it", () => {
  withAddon(`
    ENCHANTED_TOOLTIP_LINE = "Encantado: %s"
    ITEM_MOD_STAMINA_SHORT, ITEM_MOD_AGILITY_SHORT, RESISTANCE0_NAME = "Aguante", "Agilidad", "Armadura"
    ITEM_MOD_ATTACK_POWER_SHORT, ITEM_MOD_RANGED_ATTACK_POWER_SHORT = "Poder de ataque", "Poder de ataque a distancia"
    WORN = "|cff1eff00|Hitem:9200:66:0:0:0:0:0:0|h[Vorrel's Boots]|h|r"
    STUB.items[WORN] = { id = 9200, name = "Vorrel's Boots", link = WORN, equipLoc = "INVTYPE_FEET", classID = 4,
      subClassID = 2, stats = { ITEM_MOD_AGILITY_SHORT = 7 } }
    STUB.equipped[8] = WORN
    DROP = STUB.item({ id = 9201, name = "Scarlet Boots", equipLoc = "INVTYPE_FEET", classID = 4, subClassID = 2,
      stats = { ITEM_MOD_AGILITY_SHORT = 8 } })
    STUB.bags[0] = { size = 16, [1] = { DROP, 1 } }
    C_TooltipInfo = { GetHyperlink = function(link)
      local def = STUB.items[link]
      if not def then return nil end
      local lines = { { leftText = def.name }, { leftText = "Feet" } }
      if link == WORN then lines[3] = { leftText = "Encantado: Aguante +3 y armadura +24" } end
      return { lines = lines }
    end }
  `, LOGIN + `
    login()
    slash("weights agi=1 sta=1 armor=0.5")
    STUB.clearChat()
    slash(DROP)
    -- 8 agility against 7 agility + 3 stamina + 24 armor (12): not an upgrade any more.
    assert(STUB.said("GREED") and not STUB.said("upgrade"), table.concat(STUB.chat, " | "))
    STUB.fire("PLAYER_LOGOUT")
    local worn = TrailScoutDB.equipment and (TrailScoutDB.equipment[8] or TrailScoutDB.equipment["8"])
    assert(worn and worn.enchant and worn.enchant.sta == 3 and worn.enchant.armor == 24, "enchant missing from the snapshot")
  `);
});

test("a death is logged once, with an unknown killer unless a hostile target is up", () => {
  withAddon(ONE_ITEM, LOGIN + `
    login()
    STUB.fire("PLAYER_DEAD")
    STUB.fire("PLAYER_DEAD")  -- the client fires it twice
    local deaths = TrailScoutHistory.deaths
    assert(#deaths == 1, "duplicate death logged")
    assert(deaths[1].killer == nil and deaths[1].killerIsPlayer == nil, "unknown killer must stay empty")

    STUB.advance(60)
    STUB.target = { name = "Gankerino", hostile = true, player = true }
    STUB.fire("PLAYER_DEAD")
    assert(#deaths == 2 and deaths[2].killer == "Gankerino" and deaths[2].killerIsPlayer == true)
  `);
});

test("the quest log and bags are rebuilt only after an event, when too old, or at logout", () => {
  withAddon(ONE_ITEM + `
    STUB.quests = { { id = 549, title = "WANTED: Syndicate Personnel", level = 22 } }
  `, LOGIN + `
    login()
    local quests, bags, friends = TrailScoutDB.quests, TrailScoutDB.bags, TrailScoutDB.onlineFriends
    STUB.advance(20)
    assert(TrailScoutDB.quests == quests and TrailScoutDB.bags == bags, "rebuilt with nothing changed")
    -- An event makes only its own section stale.
    STUB.fire("QUEST_LOG_UPDATE")
    STUB.advance(20)
    assert(TrailScoutDB.quests ~= quests, "quest log not rebuilt after its event")
    assert(TrailScoutDB.bags == bags, "bags rebuilt by a quest log event")
    STUB.fire("BAG_UPDATE_DELAYED")
    STUB.advance(20)
    assert(TrailScoutDB.bags ~= bags, "bags not rebuilt after their event")
    -- With no event at all a section still expires: friends after a minute, the rest after two.
    quests, bags = TrailScoutDB.quests, TrailScoutDB.bags
    STUB.advance(60)
    assert(TrailScoutDB.onlineFriends ~= friends, "friends older than a minute were kept")
    STUB.advance(80)
    assert(TrailScoutDB.quests ~= quests and TrailScoutDB.bags ~= bags, "sections older than two minutes were kept")
    -- A /reload saves what the game holds right now.
    quests = TrailScoutDB.quests
    STUB.fire("PLAYER_LOGOUT")
    assert(TrailScoutDB.quests ~= quests, "the logout snapshot reused an old quest log")
  `);
});

test("the periodic snapshot is skipped in combat and catches up after", () => {
  withAddon(ONE_ITEM, LOGIN + `
    login()
    STUB.inCombat = true
    STUB.player.xp = 9999
    STUB.advance(60)
    assert(TrailScoutDB.xp == 7000, "snapshot rebuilt during combat")
    STUB.inCombat = false
    STUB.advance(20)
    assert(TrailScoutDB.xp == 9999, "snapshot did not catch up after combat")
  `);
});

test("heavy sections are cached until their event or an explicit /scout", () => {
  withAddon(ONE_ITEM, LOGIN + `
    login()
    STUB.completedQuests = { 1, 2, 3, 4 }
    STUB.advance(20)
    assert(#TrailScoutDB.completedQuests == 3, "cache was rebuilt without an event")
    STUB.fire("QUEST_TURNED_IN")
    STUB.advance(20)
    assert(#TrailScoutDB.completedQuests == 4, "QUEST_TURNED_IN did not invalidate the cache")
    STUB.completedQuests = { 1, 2, 3, 4, 5 }
    slash("")
    assert(#TrailScoutDB.completedQuests == 5, "/scout must rebuild everything")
  `);
});

test("XP pace: the session survives a reload and reports a rate after five minutes", () => {
  withAddon(ONE_ITEM, LOGIN + `
    login()
    STUB.fire("PLAYER_XP_UPDATE")
    STUB.player.xp = 8000
    STUB.fire("PLAYER_XP_UPDATE")
    STUB.advance(20)
    assert(TrailScoutDB.pace.sessionXP == 1000)
    local started = TrailScoutHistory.pace.start
    STUB.fire("PLAYER_LOGIN")  -- a /reload
    STUB.advance(20)
    assert(TrailScoutHistory.pace.start == started, "reload reset the session")
  `);
});

test("first login prints the welcome line once", () => {
  withAddon(ONE_ITEM, LOGIN + `
    login()
    assert(STUB.said("Type /scout help"), "no welcome line")
    STUB.clearChat()
    login()
    assert(not STUB.said("Type /scout help"), "welcome line repeated")
  `);
});

test("/scout help lists the commands, in the client language", () => {
  withAddon(ONE_ITEM, LOGIN + `
    slash("help")
    assert(STUB.said("/scout weights") and STUB.said("/whereis") and STUB.said("Privacy:"))
    assert(#STUB.chat == 17, "help should be seventeen lines for a class with weights, got " .. #STUB.chat)
    assert(STUB.said("/scout config"))
    assert(STUB.said("/scout route"))
    assert(STUB.said("Questie not installed or disabled, TomTom not installed or disabled"))
    TomTom = {}
    STUB.clearChat()
    slash("help")
    assert(STUB.said("TomTom loaded"), "help must report an optional addon that is present")
  `);
  withAddon(ONE_ITEM + `STUB.locale = "esMX"`, LOGIN + `
    slash("ayuda")
    assert(STUB.said("Privacidad:") and STUB.said("guarda una foto"), "help is not in Spanish")
    assert(not STUB.said("Privacy:"))
  `);
});

test("every English string passed through the help has a Spanish translation", () => {
  withAddon(ONE_ITEM + `STUB.locale = "esMX" STUB.player.class = "MAGE"`, LOGIN + `
    slash("help")
    for _, line in ipairs(STUB.chat) do
      assert(not line:find("snapshot", 1, true) and not line:find("stat weights", 1, true),
        "untranslated help line: " .. line)
    end
  `);
});

const GEAR = `
  local worn = STUB.item({ id = 100, name = "Old Vest", equipLoc = "INVTYPE_CHEST", classID = 4, subClassID = 2,
    stats = { ITEM_MOD_AGILITY_SHORT = 2, ITEM_MOD_INTELLECT_SHORT = 2 } })
  STUB.equipped[5] = worn
  BETTER = STUB.item({ id = 101, name = "Fine Vest", equipLoc = "INVTYPE_CHEST", classID = 4, subClassID = 2,
    stats = { ITEM_MOD_AGILITY_SHORT = 9, ITEM_MOD_INTELLECT_SHORT = 9 } })
  MAIL = STUB.item({ id = 102, name = "Chain Vest", equipLoc = "INVTYPE_CHEST", classID = 4, subClassID = 3,
    stats = { ITEM_MOD_AGILITY_SHORT = 20 } })
  PLATE = STUB.item({ id = 103, name = "Plate Vest", equipLoc = "INVTYPE_CHEST", classID = 4, subClassID = 4,
    stats = { ITEM_MOD_AGILITY_SHORT = 20 } })
  SHIELD = STUB.item({ id = 104, name = "Buckler", equipLoc = "INVTYPE_WEAPONOFFHAND", classID = 4, subClassID = 6,
    stats = { ITEM_MOD_STAMINA_SHORT = 20 } })
  STUB.bags[0] = { size = 16, [1] = { BETTER, 1 } }
`;

// The item tooltip as the client hands it over: line 1 the name, line 2 the slot and the armor
// type. An item's `red` is what the game prints in red (cannot be used), `needs` a level line.
const TOOLTIPS = `
  ITEM_MIN_LEVEL = "Requires Level %d"
  local WHITE, RED = { r = 1, g = 1, b = 1 }, { r = 1, g = 0.13, b = 0.13 }
  C_TooltipInfo = { GetHyperlink = function(link)
    local def = STUB.items[link]
    if not def or def.notLoaded then return nil end
    local lines = { { leftText = def.name, leftColor = WHITE },
                    { leftText = "Chest", leftColor = WHITE, rightText = def.red or "Armor", rightColor = def.red and RED or WHITE } }
    if def.needs then lines[#lines + 1] = { leftText = "Requires Level " .. def.needs, leftColor = RED } end
    return { lines = lines }
  end }
`;

test("loot advice asks the game whether an item can be used, before any class table", () => {
  // A level 40 hunter who has not trained mail: the client prints "Mail" in red.
  withAddon(GEAR + TOOLTIPS + `
    STUB.player.level = 40
    STUB.items[MAIL].red = "Mail"
    STUB.bags[0] = { size = 16, [1] = { MAIL, 1 }, [2] = { BETTER, 1 } }
  `, LOGIN + `
    login()
    STUB.clearChat()
    slash(MAIL)
    assert(STUB.said("GREED") and STUB.said("the game shows it as not usable by you: Mail"), table.concat(STUB.chat, " | "))
    assert(not STUB.said("upgrade"), "an item the character cannot wear is not an upgrade")

    -- As a quest reward it is not the one to take, though its numbers are higher.
    STUB.clearChat()
    STUB.questChoices = { MAIL, BETTER }
    STUB.fire("QUEST_COMPLETE")
    assert(STUB.said("Fine Vest") and not STUB.said("take [Chain Vest]") and not STUB.said("Chain Vest] (upgrade"),
      "reward advice: " .. table.concat(STUB.chat, " | "))

    -- The snapshot carries the mark, so the offline tools leave it out too.
    slash("")
    local marked
    for _, item in ipairs(TrailScoutDB.bags) do
      if item.name == "Chain Vest" then marked = item.unusable end
      if item.name == "Fine Vest" then assert(item.unusable == nil, "a usable item was marked") end
    end
    assert(marked == "Mail", "bag item not marked: " .. tostring(marked))

    -- Trained at last: the game stops printing it in red, and the advice follows.
    STUB.items[MAIL].red = nil
    STUB.fire("SPELLS_CHANGED")
    STUB.clearChat()
    slash(MAIL)
    assert(STUB.said("NEED") and STUB.said("upgrade"), "after training: " .. table.concat(STUB.chat, " | "))
  `);
  // The game allows what the Classic table forbids (a rule Forever changed): the game wins.
  withAddon(GEAR + TOOLTIPS + `STUB.player.class = "MAGE"`, LOGIN + `
    login()
    STUB.clearChat()
    slash(BETTER)   -- leather, on a mage
    assert(not STUB.said("too heavy"), "the table overruled the game: " .. table.concat(STUB.chat, " | "))
  `);
  // A red level line is not "unusable": it keeps its own message.
  withAddon(GEAR + TOOLTIPS + `STUB.items[BETTER].needs = 45`, LOGIN + `
    login()
    STUB.clearChat()
    slash(BETTER)
    assert(not STUB.said("not usable by you"), "a level requirement was taken for an unusable item")
  `);
  // No tooltip yet (item not loaded): the class tables decide, as before.
  withAddon(GEAR + TOOLTIPS + `STUB.items[MAIL].notLoaded = true`, LOGIN + `
    login()
    STUB.clearChat()
    slash(MAIL)
    assert(STUB.said("from level 40"), "fallback to the table: " .. table.concat(STUB.chat, " | "))
  `);
  withAddon(GEAR + TOOLTIPS + `
    STUB.locale = "esMX"
    STUB.player.level = 40
    STUB.items[MAIL].red = "Malla"
  `, LOGIN + `
    login()
    STUB.clearChat()
    slash(MAIL)
    assert(STUB.said("el juego lo muestra como no utilizable por ti: Malla"), table.concat(STUB.chat, " | "))
  `);
});

test("hunter loot advice: upgrade, and armor rules by class and level", () => {
  withAddon(GEAR, LOGIN + `
    slash(BETTER)
    assert(STUB.said("NEED") and STUB.said("upgrade"), "an agility upgrade must be NEED")
    STUB.clearChat()
    -- A gain under 3% of what is worn is a tie: greed, and said as such.
    STUB.equipped[5] = STUB.item({ id = 110, name = "Great Vest", equipLoc = "INVTYPE_CHEST", classID = 4, subClassID = 2,
      stats = { ITEM_MOD_AGILITY_SHORT = 100 } })
    slash(STUB.item({ id = 111, name = "Twin Vest", equipLoc = "INVTYPE_CHEST", classID = 4, subClassID = 2,
      stats = { ITEM_MOD_AGILITY_SHORT = 101 } }))
    assert(STUB.said("GREED") and STUB.said("about the same") and not STUB.said("NEED"), table.concat(STUB.chat, " | "))
    STUB.equipped[5] = STUB.item({ id = 100, name = "Old Vest", equipLoc = "INVTYPE_CHEST", classID = 4, subClassID = 2,
      stats = { ITEM_MOD_AGILITY_SHORT = 2, ITEM_MOD_INTELLECT_SHORT = 2 } })
    STUB.clearChat()
    slash(MAIL)
    assert(STUB.said("GREED") and STUB.said("from level 40"), "mail before 40 is not wearable")
    STUB.clearChat()
    STUB.player.level = 40
    slash(MAIL)
    assert(STUB.said("NEED"), "mail at 40 is an upgrade for a hunter")
    STUB.clearChat()
    slash(PLATE)
    assert(STUB.said("too heavy"))
    STUB.clearChat()
    slash(SHIELD)
    assert(STUB.said("cannot use shields"))
  `);
});

test("a class without built-in weights gets a clear message, then its own weights work", () => {
  withAddon(GEAR + `
    STUB.player.class = "MONK"  -- not a Forever class: stands for any class with no set
    ROBE = STUB.item({ id = 105, name = "Silk Robe", equipLoc = "INVTYPE_ROBE", classID = 4, subClassID = 1,
      stats = { ITEM_MOD_INTELLECT_SHORT = 9, ITEM_MOD_STAMINA_SHORT = 4 } })
  `, LOGIN + `
    slash(ROBE)
    assert(STUB.said("no stat weights for your class yet"), "missing-weights message not shown")
    assert(not STUB.said("NEED") and not STUB.said("GREED"))

    STUB.clearChat()
    slash("weights bogus=3")
    assert(STUB.said('unknown stat "bogus"'))
    assert(TrailScoutHistory.weights == nil, "an invalid line must not save anything")

    STUB.clearChat()
    slash("weights int=1 sta=0.5")
    assert(TrailScoutHistory.weights.int == 1 and TrailScoutHistory.weights.sta == 0.5)
    assert(STUB.said("int=1") and STUB.said("yours"))

    STUB.clearChat()
    slash(ROBE)
    assert(STUB.said("NEED"), "with intellect weighted, the robe is an upgrade")
    slash("weights reset")
    assert(TrailScoutHistory.weights == nil)
  `);
});

const ROBE = `
  ROBE = STUB.item({ id = 105, name = "Silk Robe", equipLoc = "INVTYPE_ROBE", classID = 4, subClassID = 1,
    stats = { ITEM_MOD_INTELLECT_SHORT = 9, ITEM_MOD_STAMINA_SHORT = 4 } })
  HEALROBE = STUB.item({ id = 106, name = "Robe of Mending", equipLoc = "INVTYPE_ROBE", classID = 4, subClassID = 1,
    stats = { ITEM_MOD_SPELL_HEALING_DONE_SHORT = 20, ITEM_MOD_CRIT_SPELL_RATING_SHORT = 1 } })
`;

test("every class has built-in weights: a mage gets loot advice with nothing to set up", () => {
  withAddon(GEAR + ROBE + `STUB.player.class = "MAGE"`, LOGIN + `
    slash(ROBE)
    assert(STUB.said("NEED"), "intellect and stamina are worth something to a mage out of the box")
    STUB.clearChat()
    slash(BETTER)
    assert(STUB.said("too heavy"), "a mage cannot wear leather")
    STUB.clearChat()
    slash("weights")
    assert(STUB.said("stat weights (class default: Spell damage): ") and STUB.said("sp=1") and STUB.said("spellcrit=9"))
    slash("")
    assert(TrailScoutDB.weights.role == "caster" and TrailScoutDB.weights.values.int == 1.1,
      "the snapshot must carry the weights in use for the offline tools")
  `);
  // The nine classes of the game, each with at least one role.
  const source = fs.readFileSync(ADDON, "utf8");
  const roles = source.slice(source.indexOf("local CLASS_ROLES = {"), source.indexOf("local ROLE_LABELS"));
  for (const cls of ["WARRIOR", "PALADIN", "HUNTER", "ROGUE", "PRIEST", "SHAMAN", "MAGE", "WARLOCK", "DRUID"]) {
    assert.match(roles, new RegExp("^  " + cls + " = \\{\\s*\\{ key = \"", "m"), cls + " has no weights");
  }
});

test("a class with several roles picks one, and its own numbers still win", () => {
  withAddon(GEAR + ROBE + `STUB.player.class = "PRIEST"`, LOGIN + `
    -- Leveling priests default to damage: a healing robe is worth little.
    slash(HEALROBE)
    local asDamage = STUB.chat[#STUB.chat]
    slash("weights healer")
    assert(TrailScoutHistory.weightRole == "healer")
    assert(STUB.said("stat weights (class default: Healer): ") and STUB.said("heal=1"))
    STUB.clearChat()
    slash(HEALROBE)
    assert(STUB.said("NEED") and STUB.chat[#STUB.chat] ~= asDamage, "healing must count for a healer")
    -- 20 healing and 1% spell crit at 6 make 26 points, against 2.4 for the vest she wears.
    assert(STUB.said("+23.6"), STUB.chat[#STUB.chat])

    STUB.clearChat()
    slash("weights tank")
    assert(STUB.said("your class has no weights for that role.") and TrailScoutHistory.weightRole == "healer")

    -- Tuning one stat keeps the rest of the role's set; picking a role again drops the tuning.
    slash("weights heal=2")
    assert(TrailScoutHistory.weights.heal == 2 and TrailScoutHistory.weights.int == 1.2)
    slash("weights caster")
    assert(TrailScoutHistory.weights == nil and TrailScoutHistory.weightRole == "caster")
  `);
  withAddon(GEAR + `STUB.player.class = "DRUID"; STUB.locale = "esMX"`, LOGIN + `
    login()
    slash("weights sanador")
    assert(TrailScoutHistory.weightRole == "healer" and STUB.said("por defecto de la clase: Sanador"))
    slash("config")
    local frame = TrailScoutOptionsFrame
    assert(#frame.roles == 3 and frame.roles[1].text == "Daño cuerpo a cuerpo" and frame.roles[3].text == "Sanador")
    STUB.click(frame.roles[2])
    assert(TrailScoutHistory.weightRole == "caster" and frame.weights.text:find("sp=1", 1, true))
    assert(frame.weightsSource.text:find("Daño con hechizos", 1, true), frame.weightsSource.text)
  `);
});

test("upkeep alerts: unspent talent point out of combat only, full bags, low durability", () => {
  withAddon(ONE_ITEM + `
    STUB.talentPoints = 1
    STUB.inCombat = true
  `, LOGIN + `
    login()
    assert(not STUB.said("unspent talent point"), "talent alert fired in combat")
    STUB.inCombat = false
    STUB.fire("PLAYER_REGEN_ENABLED")
    STUB.advance(6)
    assert(STUB.said("1 unspent talent point"), "talent alert missing out of combat")
  `);
  withAddon(`
    local junk = STUB.item({ id = 1, name = "Linen Cloth", type = "Trade Goods" })
    STUB.bags[0] = { size = 2, [1] = { junk, 5 } }
    STUB.durability[5] = { 10, 100 }
  `, LOGIN + `
    login()
    assert(STUB.said("Bags almost full: 1 free slot"))
    assert(STUB.said("Gear at 10% durability"))
    STUB.clearChat()
    slash("alerts off")
    STUB.advance(600)
    assert(not STUB.said("Bags almost full"), "alerts kept firing after /scout alerts off")
  `);
});

test("plan: a route's notes are printed and the talent alert names the planned talent", () => {
  withAddon(ONE_ITEM + `
    STUB.installTomTom()
    STUB.talentPoints = 1
    TrailScoutRoute = { title = "Plan", createdAt = "2026-11-24 14:00:00", loop = false,
      points = { { m = 1424, x = 61, y = 20, label = "1. Tarren Mill", kind = "poi" } },
      notes = { "Auction house: 1 Lesser Troll's Blood Elixir" },
      talents = { "Missing Talent", "endurance training" } }
  `, LOGIN + `
    login()
    STUB.advance(30)
    -- The point is spent and a new one arrives: the alert fires again, now with the tree read.
    STUB.talentPoints = 0
    STUB.advance(30)
    STUB.talentPoints = 1
    STUB.advance(30)
    assert(STUB.said("your plan says Endurance Training (3/5)"), "planned talent not named in the alert")
    STUB.clearChat()
    slash("route")
    assert(STUB.said("plan note: Auction house: 1 Lesser Troll's Blood Elixir"), "route note not printed")
    assert(STUB.said("talent point goes into Endurance Training"), "planned talent not printed with the route")
  `);
});

test("hunter alerts: low ammo and unhappy pet, in Spanish on an esMX client", () => {
  withAddon(`
    STUB.locale = "esMX"
    local arrows = STUB.item({ id = 3030, name = "Flecha navaja", classID = 6 })
    STUB.bags[0] = { size = 16, [1] = { arrows, 120 } }
    STUB.equipped[0] = arrows
    STUB.pet = { name = "Boar", level = 29, happiness = 1 }
  `, LOGIN + `
    login()
    assert(STUB.said("Poca munición: quedan 120 Flecha navaja"), "low ammo alert missing or untranslated")
    assert(STUB.said("La mascota está descontenta"), "unhappy pet alert missing or untranslated")
  `);
});

test("the copy box summary follows the client language", () => {
  withAddon(ONE_ITEM, LOGIN + `
    slash("where do I go next?")
    local text = TrailScoutCopyFrame.box.text
    assert(text:find("FX1", 1, true) and text:find("level 30", 1, true), "summary header missing")
    assert(text:find("QUESTION: where do I go next?", 1, true) and text:find("friends online: none", 1, true))
  `);
  withAddon(ONE_ITEM + `STUB.locale = "esMX"`, LOGIN + `
    slash("where do I go next?")
    local text = TrailScoutCopyFrame.box.text
    assert(text:find("FX1", 1, true) and text:find("nivel 30", 1, true), "summary header missing or untranslated")
    assert(text:find("PREGUNTA: where do I go next?", 1, true))
    assert(text:find("amigos conectados: ninguno", 1, true) and text:find("bolsas: ", 1, true)
      and text:find("talentos (0 sin gastar)", 1, true), "summary lines must be in Spanish")
    assert(not text:find("free bag slots", 1, true) and not text:find("gear: ", 1, true), "English left in the summary")
    assert(TrailScoutDB.question == "where do I go next?")
    -- The box says what the text is, in the client language, with its length.
    assert(TrailScoutCopyFrame.info.text:find("Resumen de tu personaje (" .. #text .. " caracteres)", 1, true))
    assert(TrailScoutCopyFrame.box.cursor == 0, "the box must show the start of the summary")
  `);
});

test("the summary names the class and the talents, with options when a point is free or asked about", () => {
  withAddon(ONE_ITEM, LOGIN + `
    slash("where do I go next?")
    local text = TrailScoutCopyFrame.box.text
    assert(text:find("HUNTER", 1, true), "the class is missing from the summary")
    assert(text:find("talents (0 unspent): Endurance Training 3/5", 1, true), "taken talents missing")
    assert(not text:find("that can take a point", 1, true), "options belong to the talent question")

    -- The talent question lists where a point could go, with the game's description.
    slash("Where should I put my next talent points for my class and the way I am playing?")
    text = TrailScoutCopyFrame.box.text
    assert(text:find("talents that can take a point: Endurance Training 3/5: Increases the Health of your pet by 15%.", 1, true),
      "talent options missing from the talent question")
  `);
  withAddon(ONE_ITEM, LOGIN + `
    slash("que talentos me conviene poner?")
    assert(TrailScoutCopyFrame.box.text:find("talents that can take a point", 1, true),
      "a typed question about talents must bring the options too")
  `);
  withAddon(ONE_ITEM + `STUB.talentPoints = 1 STUB.legacy = { points = 1, placeholders = true }`, LOGIN + `
    slash("where do I go next?")
    local text = TrailScoutCopyFrame.box.text
    assert(text:find("talents (1 unspent)", 1, true) and text:find("talents that can take a point", 1, true),
      "a free point must bring the options along")
    assert(text:find("Legacy (1 unspent): Skilled Skinner 2/3", 1, true), "perk trees missing")
    assert(text:find("Legacy that can take a point: Well Rested 0/5", 1, true), "perk options missing")
    local _, placeholders = text:gsub("Unknown 0/1", "")
    assert(placeholders == 1, "perks not released yet must be listed once, got " .. placeholders)
  `);
});

// A three-stop route as tools/map_route.py --addon writes it into Route.lua: a waypoint,
// a quest objective and a turn-in, all on the map the stub player stands on (1424).
const ROUTE = `
  TrailScoutRoute = { title = "Route: Hillsbrad", createdAt = "2026-11-16 09:00:00", loop = false, points = {
    { m = 1424, x = 61, y = 20, label = "1. Tarren Mill", kind = "poi" },
    { m = 1424, x = 64.4, y = 61.3, label = "2. Mudsnout Blossoms", kind = "loot" },
    { m = 1424, x = 61.4, y = 19.1, label = "3. Lydon: Elixir of Agony", kind = "turnin" },
  } }
`;

test("/scout route: needs a route file and TomTom, and says which one is missing", () => {
  withAddon(ONE_ITEM, LOGIN + `
    slash("route")
    assert(STUB.said("no route loaded"), "missing route not reported")
  `);
  withAddon(ONE_ITEM + ROUTE, LOGIN + `
    slash("route")
    assert(STUB.said("TomTom is not enabled"), "missing TomTom not reported")
  `);
});

test("/scout route: one waypoint per stop, arrow on the current one, advancing by kind", () => {
  withAddon(ONE_ITEM + ROUTE + `
    STUB.installTomTom()
    STUB.x, STUB.y = 0.30, 0.30  -- away from every stop
  `, LOGIN + `
    slash("route")
    assert(STUB.waypointCount() == 3, "expected three waypoints, got " .. STUB.waypointCount())
    assert(STUB.arrow == "1. Tarren Mill", "arrow must start on stop 1")
    assert(STUB.said('route "Route: Hillsbrad": 3 stops.'))

    -- A plain waypoint advances as soon as the player stands on it.
    STUB.x, STUB.y = 0.61, 0.20
    STUB.advance(2)
    assert(STUB.arrow == "2. Mudsnout Blossoms", "waypoint stop did not advance on arrival")
    assert(STUB.waypointCount() == 2, "the reached stop must be removed")

    -- A quest stop waits: farming takes time, so only "/scout route next" moves on.
    STUB.clearChat()
    STUB.x, STUB.y = 0.644, 0.613
    STUB.advance(5)
    assert(STUB.arrow == "2. Mudsnout Blossoms", "quest stop advanced by itself")
    assert(STUB.said("you reached 2. Mudsnout Blossoms"))
    assert(#STUB.chat == 1, "the arrival line must be said once, got " .. #STUB.chat)
    slash("route next")
    assert(STUB.arrow == "3. Lydon: Elixir of Agony")

    slash("route next")
    assert(STUB.said("route finished.") and STUB.waypointCount() == 0)
    assert(TrailScoutHistory.routeState == nil)
  `);
});

// Shortest Path Forever's public API as TrailScout uses it: Navigate records the stop and
// answers STUB.pathAccepts, Cancel records the owner.
const SHORTEST_PATH = `
  STUB.pathCalls, STUB.pathCancelled, STUB.pathAccepts = {}, 0, true
  ShortestPathForever = { API = {
    Navigate = function(owner, map, x, y, title)
      STUB.pathCalls[#STUB.pathCalls + 1] = { owner = owner, map = map, x = x, y = y, title = title }
      return STUB.pathAccepts
    end,
    Cancel = function(owner) STUB.pathCancelled = STUB.pathCancelled + 1; return true end,
  } }
`;

test("/scout route: Shortest Path Forever leads when installed, TomTom keeps the pins", () => {
  withAddon(ONE_ITEM + ROUTE + SHORTEST_PATH + `
    STUB.installTomTom()
    STUB.x, STUB.y = 0.30, 0.30
  `, LOGIN + `
    slash("route path on")
    slash("route")
    local call = STUB.pathCalls[#STUB.pathCalls]
    assert(call and call.owner == "TrailScout" and call.title == "1. Tarren Mill", "stop not handed to Shortest Path")
    assert(call.map == 1424 and math.abs(call.x - 0.61) < 1e-9 and math.abs(call.y - 0.20) < 1e-9, "the API takes map fractions")
    assert(STUB.arrow == nil, "TomTom's arrow must stay off while Shortest Path leads")
    assert(STUB.waypointCount() == 3, "the pins stay on the map")
    assert(STUB.said("Shortest Path Forever shows the way"))

    slash("route next")
    assert(STUB.pathCalls[#STUB.pathCalls].title == "2. Mudsnout Blossoms" and STUB.arrow == nil)

    -- The player prefers the straight arrow: the journey is cancelled and TomTom points again.
    slash("route path off")
    assert(STUB.pathCancelled == 1 and TrailScoutHistory.routePath == false)
    assert(STUB.arrow == "2. Mudsnout Blossoms", "TomTom's arrow did not come back")
    local calls = #STUB.pathCalls
    slash("route next")
    assert(#STUB.pathCalls == calls and STUB.arrow == "3. Lydon: Elixir of Agony")

    slash("route path on")
    assert(STUB.pathCalls[#STUB.pathCalls].title == "3. Lydon: Elixir of Agony" and STUB.arrow == nil)
    slash("route clear")
    assert(STUB.pathCancelled == 2, "clearing the route must end the journey")
  `);
});

// A Shortest Path that takes whole routes: NavigateRoute records the stops it was given.
const SHORTEST_PATH_ROUTES = SHORTEST_PATH + `
  STUB.pathRoutes, STUB.pathStop = {}, 1
  ShortestPathForever.API.NavigateRoute = function(owner, stops)
    STUB.pathRoutes[#STUB.pathRoutes + 1] = { owner = owner, stops = stops }
    STUB.pathStop = 1
    return STUB.pathAccepts
  end
  ShortestPathForever.API.CurrentStop = function() return STUB.pathStop end
`;

test("/scout route: Shortest Path Forever gets every stop left, so it can show the whole way", () => {
  withAddon(ONE_ITEM + ROUTE + SHORTEST_PATH_ROUTES + `
    STUB.installTomTom()
    STUB.x, STUB.y = 0.30, 0.30
  `, LOGIN + `
    slash("route path on")
    slash("route")
    local sent = STUB.pathRoutes[#STUB.pathRoutes]
    assert(sent and sent.owner == "TrailScout" and #sent.stops == 3, "the whole route was not handed over")
    assert(#STUB.pathCalls == 0, "one stop alone must not be sent when routes are taken")
    local first, second = sent.stops[1], sent.stops[2]
    assert(first.map == 1424 and math.abs(first.x - 0.61) < 1e-9 and first.title == "1. Tarren Mill")
    assert(first.hold == false, "a place to pass through is left to Shortest Path's own arrival")
    assert(second.hold == true, "a stop with work to do must wait for the route")
    assert(STUB.arrow == nil and STUB.waypointCount() == 3)

    -- Shortest Path reached the first place by itself: the route follows it.
    STUB.pathStop = 2
    STUB.advance(1)
    sent = STUB.pathRoutes[#STUB.pathRoutes]
    assert(#sent.stops == 2 and sent.stops[1].title == "2. Mudsnout Blossoms", "the route did not follow Shortest Path")

    -- A held stop only moves on when the route says so.
    STUB.pathStop = 2
    STUB.advance(3)
    assert(#STUB.pathRoutes[#STUB.pathRoutes].stops == 2, "a stop with work to do must not be skipped")
    slash("route next")
    sent = STUB.pathRoutes[#STUB.pathRoutes]
    assert(#sent.stops == 1 and sent.stops[1].title == "3. Lydon: Elixir of Agony")
  `);
});

test("Route page: a switch chooses between Shortest Path's way and TomTom's arrow", () => {
  withAddon(ONE_ITEM + ROUTE + SHORTEST_PATH + `
    STUB.installTomTom()
    STUB.x, STUB.y = 0.30, 0.30
  `, LOGIN + `
    slash("route")
    assert(#STUB.pathCalls == 0 and STUB.arrow == "1. Tarren Mill", "the straight arrow is the default")
    slash("options")
    local frame = TrailScoutOptionsFrame
    STUB.click(frame.tabs.route)
    assert(frame.routePath.checked ~= true, "the real path must be off by default")
    STUB.click(frame.routePath)
    assert(TrailScoutHistory.routePath == true and STUB.arrow == nil, "switching on must hand the stop over")
    STUB.click(frame.routePath)
    assert(TrailScoutHistory.routePath == false and STUB.arrow == "1. Tarren Mill", "switching off must bring TomTom's arrow back")
  `);
  // Without Shortest Path the switch is unticked and says what it needs.
  withAddon(ONE_ITEM + ROUTE + `
    STUB.installTomTom()
  `, LOGIN + `
    slash("options")
    local frame = TrailScoutOptionsFrame
    STUB.click(frame.tabs.route)
    assert(frame.routePath.checked ~= true, "nothing to switch on without Shortest Path")
    assert(frame.routePath.label.text:find("needs the addon", 1, true), "the label must say what is missing")
  `);
});

test("/scout route: a stop Shortest Path refuses keeps TomTom's arrow and is offered again", () => {
  withAddon(ONE_ITEM + ROUTE + SHORTEST_PATH + `
    STUB.installTomTom()
    STUB.x, STUB.y = 0.30, 0.30
    STUB.pathAccepts = false  -- in combat
  `, LOGIN + `
    slash("route path on")
    slash("route")
    assert(STUB.arrow == "1. Tarren Mill", "a refused stop must fall back to TomTom's arrow")
    STUB.pathAccepts = true
    STUB.advance(2)
    assert(STUB.arrow == nil and STUB.waypointCount() == 3, "the stop was not handed over after the refusal")
    -- Moving on in a fight: the old journey ends at once, and the stop is handed over when the
    -- fight is over, however long it took.
    local cancelled = STUB.pathCancelled
    STUB.pathAccepts = false
    STUB.inCombat = true
    slash("route next")
    assert(STUB.pathCancelled == cancelled + 1, "the journey to the stop before must end")
    assert(STUB.arrow == "2. Mudsnout Blossoms", "TomTom's arrow must fill in during the fight")
    STUB.advance(60)
    STUB.inCombat = false
    STUB.pathAccepts = true
    STUB.advance(2)
    assert(STUB.pathCalls[#STUB.pathCalls].title == "2. Mudsnout Blossoms" and STUB.arrow == nil, "not handed over after a long fight")
    slash("route 1")
    -- Refused for good: it stops asking.
    STUB.pathAccepts = false
    slash("route 2")
    STUB.advance(40)
    local calls = #STUB.pathCalls
    STUB.advance(5)
    assert(#STUB.pathCalls == calls and STUB.arrow == "2. Mudsnout Blossoms", "it must give up after a while")
  `);
});

test("/scout route: works with Shortest Path Forever alone, without TomTom", () => {
  withAddon(ONE_ITEM + ROUTE + SHORTEST_PATH + `
    STUB.x, STUB.y = 0.30, 0.30
  `, LOGIN + `
    slash("route path on")
    slash("route")
    assert(not STUB.said("TomTom is not enabled"), "TomTom is not needed when Shortest Path leads")
    assert(STUB.pathCalls[#STUB.pathCalls].title == "1. Tarren Mill")
    STUB.x, STUB.y = 0.61, 0.20
    STUB.advance(2)
    assert(STUB.pathCalls[#STUB.pathCalls].title == "2. Mudsnout Blossoms", "arrival did not move the journey on")
  `);
});

test("/scout route: a new route starts by itself, a reload resumes at the saved stop", () => {
  withAddon(ONE_ITEM + ROUTE + `
    STUB.installTomTom()
    STUB.x, STUB.y = 0.30, 0.30
  `, LOGIN + `
    login()
    assert(STUB.said("Route: Hillsbrad") and STUB.said("3 stops.") and STUB.arrow == "1. Tarren Mill", "new route not started")
    for _, w in pairs(STUB.waypoints) do assert(w.cleardistance == 0, "TomTom may drop a stop on arrival") end
    slash("route 2")
    assert(STUB.arrow == "2. Mudsnout Blossoms" and STUB.waypointCount() == 2)

    -- /reload: TomTom forgets non-persistent waypoints, the addon puts them back.
    STUB.installTomTom()
    STUB.clearChat()
    login()
    assert(STUB.arrow == "2. Mudsnout Blossoms", "route not resumed after reload")
    assert(not STUB.said("3 stops."), "a resumed route must not be announced again")

    slash("route clear")
    assert(STUB.waypointCount() == 0 and STUB.said("route cleared."))
  `);
});

test("/scout route: a stop tied to one objective is ticked off when that line is done, not the whole quest", () => {
  withAddon(ONE_ITEM + `
    TrailScoutRoute = { title = "Route: Ships", createdAt = "2026-12-18 09:00:00", loop = false, points = {
      { m = 1434, x = 32, y = 88, label = "1. Captain Stillwater", kind = "task", done = { { 608, "complete", 1 } } },
      { m = 1434, x = 29, y = 88, label = "2. Captain Keelhaul", kind = "task", done = { { 608, "complete", 2 } } },
      { m = 1434, x = 27, y = 77, label = "3. Booty Bay", kind = "turnin", done = { { 608, "gone" } } },
    } }
    STUB.installTomTom()
    STUB.x, STUB.y = 0.90, 0.90
    STUB.quests = { { id = 608, title = "The Bloodsail Buccaneers", level = 45, objectives = {
      { text = "Captain Stillwater slain: 1/1", type = "monster", finished = true, numFulfilled = 1, numRequired = 1 },
      { text = "Captain Keelhaul slain: 0/1", type = "monster", finished = false, numFulfilled = 0, numRequired = 1 },
    } } }
  `, LOGIN + `
    login()
    assert(STUB.said("already done, skipped: 1. Captain Stillwater"), "the stop of the finished line was not skipped")
    assert(STUB.arrow == "2. Captain Keelhaul", "the second captain is not done: " .. tostring(STUB.arrow))
    STUB.quests[1].objectives[2].finished = true
    STUB.fire("QUEST_LOG_UPDATE")
    STUB.advance(4)
    assert(STUB.arrow == "3. Booty Bay", "second line done: " .. tostring(STUB.arrow))
  `);
});

test("/scout route: a stop tied to a quest is skipped once the quest log says it is done", () => {
  withAddon(ONE_ITEM + `
    TrailScoutRoute = { title = "Route: Needles", createdAt = "2026-11-25 07:47:22", loop = false, points = {
      { m = 1424, x = 17, y = 38, label = "1. Kill Rok'Alim", kind = "task", done = { { 1151, "complete" } } },
      { m = 1424, x = 54, y = 41, label = "2. Dorn: Test of Strength", kind = "turnin", done = { { 1151, "gone" } } },
      { m = 1424, x = 45, y = 49, label = "3. Fly to Ratchet", kind = "task" },
    } }
    STUB.installTomTom()
    STUB.x, STUB.y = 0.90, 0.90
    STUB.quests = { { id = 1151, title = "Test of Strength", level = 30, complete = true },
                    { id = 549, title = "Other", level = 22 } }
  `, LOGIN + `
    login()
    assert(STUB.said("already done, skipped: 1. Kill Rok'Alim"), "finished stop not skipped")
    assert(STUB.arrow == "2. Dorn: Test of Strength", "arrow not on the turn-in")

    -- Turned in far from the stop's pin: the route moves on by itself.
    -- The quest log is only read again after the client says it changed.
    STUB.advance(12)
    assert(STUB.arrow == "2. Dorn: Test of Strength")
    table.remove(STUB.quests, 1)
    STUB.fire("QUEST_LOG_UPDATE")
    STUB.advance(4)
    assert(STUB.arrow == "3. Fly to Ratchet", "turn-in not ticked off: " .. tostring(STUB.arrow))

    -- An empty quest log (not loaded yet) proves nothing.
    STUB.quests = {}
    STUB.fire("QUEST_LOG_UPDATE")  -- the game announces every change of the log
    slash("route 2")
    assert(STUB.arrow == "2. Dorn: Test of Strength", "skipped on an empty quest log")
  `);
});

test("/scout route: messages are in Spanish on an esMX client", () => {
  withAddon(ONE_ITEM + ROUTE + `
    STUB.locale = "esMX"
    STUB.installTomTom()
    STUB.x, STUB.y = 0.30, 0.30
  `, LOGIN + `
    slash("ruta")
    assert(STUB.said("próxima parada: 1. Tarren Mill (1 de 3)"), "route line missing or untranslated")
  `);
});

// Quest data for route imports: quest 514 wants ten Mudsnout Blossoms (item 3502, picked
// from object 1728) and Hillsbrad Farmers killed; it is turned in to Apothecary Lydon.
const ROUTE_QUESTS = `
  STUB.questie.npcs[2300] = { name = "Hillsbrad Farmer", zone = 267, x = 33.4, y = 38.9, dist = 300 }
  STUB.questie.items[3502] = { name = "Mudsnout Blossom", objectDrops = { 1728 } }
  STUB.questie.quests[514] = { name = "Elixir of Agony",
    objectives = { { { 2300, "Farmers slain" } }, nil, { { 3502 } } },
    finishedBy = { { 2216 }, nil } }
`;

test("/scout route list and map: every stop in chat, and the world map on any of them", () => {
  withAddon(ONE_ITEM + ROUTE + `
    STUB.installTomTom()
  `, LOGIN + `
    slash("route list")
    assert(STUB.said(">> 1. Tarren Mill"), "current stop not marked in the list")
    assert(STUB.said("3. Lydon: Elixir of Agony"), "last stop missing from the list")
    slash("route map 3")
    assert(STUB.mapOpened == 1424, "world map not opened on the stop's zone")
    assert(STUB.said("world map opened on 3. Lydon"), "opened stop not named")
    slash("route map 9")
    assert(STUB.said("there is no stop 9"), "missing stop not reported")
  `);
});

test("Route page: stops as rows, a click opens the world map, Go and Next move the route", () => {
  withAddon(ONE_ITEM + ROUTE + `
    STUB.installTomTom()
    TrailScoutRoute.notes = { "Buy 1 potion" }
  `, LOGIN + `
    slash("config")
    local frame = TrailScoutOptionsFrame
    STUB.click(frame.tabs.route)
    assert(frame.page == "route", "Route tab did not open its page")
    assert(#frame.routeRows == 3, "expected one row per stop")
    assert(frame.routeRows[3].label:GetText():find("3. Lydon", 1, true), "stop label missing")
    assert(frame.routeNotes:GetText():find("Buy 1 potion", 1, true), "plan note missing from the page")
    STUB.click(frame.routeRows[3])
    assert(STUB.mapOpened == 1424, "clicking a stop did not open the world map")
    STUB.click(frame.routeRows[2].go)
    assert(STUB.said("next stop: 2. Mudsnout Blossoms"), "Go did not make the stop current")
    assert(frame.routeRows[2].label:GetText():find(">> 2.", 1, true), "current stop not marked")
  `);
});

test("route import: a line from an AI chat becomes a route placed from Questie's data", () => {
  withAddon(ONE_ITEM + QUESTIE + ROUTE_QUESTS + `
    STUB.installTomTom()
    STUB.x, STUB.y = 0.30, 0.30
  `, LOGIN + `
    -- Code fence, line break and a final period, as chats tend to answer.
    slash("import \`\`\`TSR1; Hillsbrad run; q514; find mudsnout;\\nat 1424 61 20 Tarren Mill; t514.\`\`\`")
    assert(STUB.said("route imported: Hillsbrad run (4 stops)."), "import not confirmed")
    local route = TrailScoutHistory.importedRoute
    assert(route and #route.points == 4, "route not saved")
    -- The quest sends the player to two places, so it gets two stops: the farmers and the
    -- blossoms (named after the item to collect). "find mudsnout" is that same spot.
    local quest, find, at, turnin = route.points[1], route.points[2], route.points[3], route.points[4]
    assert(quest.label == "1. Elixir of Agony: Hillsbrad Farmer" and quest.kind == "quest" and quest.m == 1267 and quest.x == 33.4)
    assert(find.label == "2. Elixir of Agony: Mudsnout Blossom (+1)" and find.kind == "quest" and find.y == 61.3, find.label)
    assert(at.label == "3. Tarren Mill" and at.m == 1424 and at.x == 61 and at.y == 20 and at.kind == "poi")
    assert(turnin.label == "4. Turn in Elixir of Agony: Apothecary Lydon" and turnin.kind == "turnin" and turnin.x == 61.4)
    -- It starts right away, and plain /scout route finds it again.
    assert(STUB.arrow == "1. Elixir of Agony: Hillsbrad Farmer" and STUB.waypointCount() == 4)
    slash("route clear")
    slash("route")
    assert(STUB.arrow == "1. Elixir of Agony: Hillsbrad Farmer", "the imported route must stay loaded")
  `);
});

test("route import: finished objectives are skipped and unknown stops are reported", () => {
  withAddon(ONE_ITEM + QUESTIE + ROUTE_QUESTS + `
    STUB.installTomTom()
    STUB.quests = { { id = 514, title = "Elixir de agonía", level = 24,
      objectives = { { text = "Hillsbrad Farmer slain: 6/6", finished = true },
                     { text = "Mudsnout Blossom: 2/10", finished = false } } } }
  `, LOGIN + `
    login()
    slash("TSR1; q514; q999; find nobody here; dance a little; t999")
    local route = TrailScoutHistory.importedRoute
    -- The farmers are done, so the stop is at the blossoms; the title is the log's own.
    assert(#route.points == 1 and route.points[1].label == "1. Elixir de agonía: Mudsnout Blossom", route.points[1].label)
    assert(route.title == "Route from the AI")
    assert(STUB.said("4 stops left out"), "problems not reported")
    assert(STUB.said("q999 (no place known for this quest)") and STUB.said("find nobody here (name not found)"))
    assert(STUB.said("dance a little (not understood)"))
  `);
});

test("route import: works without Questie for plain places, falls back to where a quest was accepted", () => {
  withAddon(ONE_ITEM + `STUB.installTomTom()`, LOGIN + `
    slash("import nothing useful")
    assert(STUB.said("that is not a route line"), "a line without the tag must be refused")
    slash("import TSR1; q514")
    assert(STUB.said("no stop of that route could be placed") and STUB.said("q514 (Questie is needed)"))
    assert(not (TrailScoutHistory and TrailScoutHistory.importedRoute), "nothing is saved when no stop could be placed")
    slash("import TSR1; at 1424 50.5, 40 ")
    assert(TrailScoutHistory.importedRoute.points[1].label == "1. 50.5, 40.0")
  `);
  withAddon(ONE_ITEM + QUESTIE + `STUB.installTomTom()`, LOGIN + `
    TrailScoutHistory = { questGivers = { [777] = { name = "Krusk", mapID = 1424, x = 63.2, y = 20.7 } } }
    slash("import TSR1; t777")
    local point = TrailScoutHistory.importedRoute.points[1]
    assert(point.m == 1424 and point.x == 63.2 and point.label:find("where you accepted it", 1, true), point.label)

    -- A "go to this place" quest has only a spot in the database.
    STUB.questie.quests[888] = { name = "Scout the tower", triggerEnd = { "Tower scouted", { [267] = { { 52.3, 47.8 } } } } }
    slash("import TSR1; q888")
    point = TrailScoutHistory.importedRoute.points[1]
    assert(point.m == 1267 and point.x == 52.3 and point.label == "1. Scout the tower: Tower scouted", point.label)
  `);
});

test("route import: a quest gets a stop per place, counting vendors, and nearby objectives share one", () => {
  withAddon(ONE_ITEM + QUESTIE + `
    STUB.installTomTom()
    STUB.questie.npcs[10] = { name = "Snapjaw", zone = 267, x = 63.8, y = 35.6, dist = 500 }
    STUB.questie.npcs[11] = { name = "Derak Nightfall", zone = 267, x = 62.6, y = 19.0, dist = 5 }
    STUB.questie.npcs[12] = { name = "Farmer Ray", zone = 267, x = 33.2, y = 34.8, dist = 900 }
    STUB.questie.npcs[13] = { name = "Farmer Getz", zone = 267, x = 35.2, y = 38.0, dist = 950 }
    STUB.questie.items[1] = { name = "Turtle Meat", npcDrops = { 10 } }
    STUB.questie.items[2] = { name = "Soothing Spices", vendors = { 11 } }
    STUB.questie.quests[7321] = { name = "Soothing Turtle Bisque", objectives = { nil, nil, { { 1 }, { 2 } } } }
    STUB.questie.npcs[14] = { name = "Hillsbrad Farmhand", zone = 267, x = 34.0, y = 37.0, dist = 920 }
    STUB.questie.quests[527] = { name = "Battle of Hillsbrad", objectives = { { { 12 }, { 13 }, { 14 } } } }
  `, LOGIN + `
    slash("import TSR1; q7321; q527")
    local points = TrailScoutHistory.importedRoute.points
    assert(#points == 3, "expected 3 stops, got " .. #points)
    -- The vendor next door must not hide the turtles: each item is its own stop.
    assert(points[1].label == "1. Soothing Turtle Bisque: Turtle Meat" and points[1].x == 63.8, points[1].label)
    assert(points[2].label == "2. Soothing Turtle Bisque: Soothing Spices" and points[2].x == 62.6, points[2].label)
    -- Farmers in the same fields are one stop that names the first two and counts the rest.
    assert(points[3].label == "3. Battle of Hillsbrad: Farmer Ray + Farmer Getz (+1)", points[3].label)
  `);
});

test("route import: stops in a row at the same place are one stop", () => {
  withAddon(ONE_ITEM + QUESTIE + ROUTE_QUESTS + `STUB.installTomTom()`, LOGIN + `
    -- Lydon stands at 61.4, 19.1: the turn-in and the two places next to him share a stop.
    slash("import TSR1; at 1267 61 20 Tarren Mill; t514; at 1267 62 19.5 Inn; at 1267 30 40 Fields; at 1267 61 20 Tarren Mill")
    local points = TrailScoutHistory.importedRoute.points
    assert(#points == 3, "expected 3 stops, got " .. #points)
    assert(points[1].label == "1. Tarren Mill (+2)" and points[1].kind == "turnin", points[1].label .. " " .. points[1].kind)
    assert(points[2].label == "2. Fields" and points[3].label == "3. Tarren Mill")
    assert(STUB.said("(3 stops)"))
  `);
});

test("route import: the newer of the tool's route and the imported one is used", () => {
  withAddon(ONE_ITEM + ROUTE + `STUB.installTomTom()`, LOGIN + `
    slash("import TSR1; Mine; at 1424 10 10 First")
    slash("route")
    assert(STUB.arrow == "1. First", "an import made now is newer than the 2026-11-16 route file")
    TrailScoutHistory.importedRoute.createdAt = "2020-01-01 00:00:00"
    slash("route")
    assert(STUB.arrow == "1. Tarren Mill", "a newer route file must win over an old import")
  `);
});

test("Start page: the route question asks for a TSR1 line and the box loads it", () => {
  withAddon(ONE_ITEM + `STUB.installTomTom()`, LOGIN + `
    login()
    local frame = TrailScoutOptionsFrame
    assert(frame.questions[6].text == "Plan a route for me")
    STUB.click(frame.questions[6])
    local text = TrailScoutCopyFrame.box.text
    assert(text:find("TSR1; route name; q123; t123", 1, true), "the question must carry the line format")
    assert(text:find(" map 1424", 1, true), "the summary must carry the map number for 'at' stops")

    slash("config")
    STUB.click(frame.tabs.start)
    frame.routeBox.text = "not a route"
    STUB.click(frame.routeStart)
    assert(frame.shown and frame.routeBox.text == "not a route", "a bad line stays in the box to be fixed")
    frame.routeBox.text = "TSR1; at 1424 61 20 Tarren Mill"
    STUB.click(frame.routeStart)
    assert(not frame.shown and frame.routeBox.text == "", "a loaded route closes the window")
    assert(STUB.arrow == "1. Tarren Mill")
    -- The button beside it takes the route's waypoints off the map again.
    STUB.click(frame.routeClear)
    assert(STUB.waypointCount() == 0 and STUB.said("route cleared."))
  `);
  withAddon(ONE_ITEM + `STUB.locale = "esMX"`, LOGIN + `
    login()
    local frame = TrailScoutOptionsFrame
    assert(frame.questions[6].text == "Ármame una ruta" and frame.routeStart.text == "Empezar esta ruta")
    slash("import nada")
    assert(STUB.said("eso no es una línea de ruta"))
  `);
});

// Lua allows 200 local variables per function, and the file's top level is one function.
// Going over is a load error in game, so leave room and fail here first.
test("the addon stays under Lua's limit of 200 top-level locals", () => {
  const ast = luaparse.parse(fs.readFileSync(ADDON, "utf8"), { luaVersion: "5.1" });
  let locals = 0;
  for (const node of ast.body) {
    if (node.type === "LocalStatement") locals += node.variables.length;
    if (node.type === "FunctionDeclaration" && node.isLocal) locals += 1;
  }
  assert.ok(locals <= 198, "top-level locals: " + locals + " (limit 200): move one into a function or a table");
});

test("the placeholder Route.lua and the TOC load order are in place", () => {
  const dir = path.join(__dirname, "..", "addon", "TrailScout");
  const toc = fs.readFileSync(path.join(dir, "TrailScout.toc"), "utf8").split(/\r?\n/);
  assert.ok(toc.indexOf("Route.lua") >= 0 && toc.indexOf("Route.lua") < toc.indexOf("TrailScout.lua"),
    "Route.lua must be listed before TrailScout.lua");
  assert.doesNotThrow(() => luaparse.parse(fs.readFileSync(path.join(dir, "Route.lua"), "utf8"), { luaVersion: "5.1" }));
});

test("talents carry their description and whether a point can go there", () => {
  withAddon(ONE_ITEM + `STUB.talentPoints = 1`, LOGIN + `
    login()
    local node = TrailScoutDB.talents.trees[1].nodes[1]
    assert(node.name == "Endurance Training" and node.rank == 3 and node.max == 5)
    assert(node.desc == "Increases the Health of your pet by 15%.", "talent description missing")
    assert(node.canBuy == true and node.open == true)
    assert(TrailScoutDB.traitApi and TrailScoutDB.traitApi.C_Traits, "API names must be saved while no other system is found")
  `);
});

test("other trait systems (legacy perks) are saved with their own points", () => {
  withAddon(ONE_ITEM + `
    STUB.legacy = { points = 3 }
    STUB.spellText[901] = "Rested experience lasts 10% longer."
    STUB.spellText[902] = "Skinning yields extra leather."
  `, LOGIN + `
    login()
    local systems = TrailScoutDB.traitSystems
    assert(#systems == 1, "expected one extra trait system, got " .. #systems)
    assert(systems[1].name == "Legacy" and systems[1].systemID == 7)
    local tree = systems[1].trees[1]
    assert(tree.currencies[1].available == 3 and tree.currencies[1].spent == 2)
    assert(#tree.nodes == 2 and tree.nodes[1].name == "Well Rested" and tree.nodes[1].canBuy == true)
    assert(tree.nodes[2].desc == "Skinning yields extra leather.")
    assert(TrailScoutDB.traitApi == nil, "API names are only needed while nothing is found")
  `);
});

test("talent text that loads late is picked up by a later snapshot", () => {
  withAddon(ONE_ITEM + `STUB.spellText[900] = nil`, LOGIN + `
    login()
    assert(TrailScoutDB.talents.trees[1].nodes[1].desc == nil)
    STUB.spellText[900] = "Increases the Health of your pet by 15%."
    STUB.advance(20)
    assert(TrailScoutDB.talents.trees[1].nodes[1].desc ~= nil, "description was never retried")
  `);
});

test("spending a talent point refreshes the cached talents", () => {
  withAddon(ONE_ITEM + `STUB.talentPoints = 1`, LOGIN + `
    login()
    assert(TrailScoutDB.talents.trees[1].currencies[1].available == 1)
    STUB.talentPoints = 0
    STUB.advance(20)
    assert(TrailScoutDB.talents.trees[1].currencies[1].available == 1, "talents are cached between events")
    STUB.fire("TRAIT_CONFIG_UPDATED")
    STUB.advance(20)
    assert(TrailScoutDB.talents.trees[1].currencies[1].available == 0, "TRAIT_CONFIG_UPDATED did not refresh talents")
  `);
});

test("perk trees that load after login are picked up without an event", () => {
  withAddon(ONE_ITEM, LOGIN + `
    login()
    assert(#TrailScoutDB.traitSystems == 0)
    STUB.legacy = { points = 1 }
    STUB.spellText[901], STUB.spellText[902] = "a", "b"
    STUB.advance(40)
    assert(#TrailScoutDB.traitSystems == 1, "late perk trees were cached as empty")
  `);
});

const QUESTIE = `
  STUB.installQuestie()
  STUB.questie.npcs[2216] = { name = "Apothecary Lydon", zone = 267, x = 61.4, y = 19.1, dist = 40 }
  STUB.questie.npcs[2500] = { name = "Lydia the Far", zone = 45, x = 10, y = 10, dist = 900000 }
  STUB.questie.objects[1728] = { name = "Mudsnout Blossom", zone = 267, x = 64.4, y = 61.3, dist = 800 }
`;

test("/whereis: finds an NPC, sets the arrow and offers the map", () => {
  withAddon(ONE_ITEM + QUESTIE + `STUB.installTomTom()`, `
    SlashCmdList.TRAILSCOUTWHERE("lydon")
    assert(STUB.said("Apothecary Lydon (2216)") and STUB.said("61.4, 19.1") and STUB.said("40 yd"))
    assert(STUB.arrow == "Apothecary Lydon", "arrow not set")
    assert(STUB.said("|Haddon:TrailScout:map|h[Show on map]|h"), "map link missing from the chat line")

    -- Clicking the link, or typing /whereis map, opens the world map on the spawn's zone.
    STUB.clickLink("addon:TrailScout:map")
    assert(STUB.mapOpened == 1267, "the link did not open the map")
    STUB.mapOpened = nil
    SlashCmdList.TRAILSCOUTWHERE("map")
    assert(STUB.mapOpened == 1267, "/whereis map did not open the map")
  `);
});

test("/whereis <party member>: the arrow follows them, the map opens on them, and it stops when they leave", () => {
  withAddon(ONE_ITEM + `
    STUB.installTomTom()
    STUB.units.party1 = { name = "Porla" }
    STUB.x, STUB.y = 0.40, 0.60
  `, LOGIN + `
    login()
    SlashCmdList.TRAILSCOUTWHERE("porl")
    assert(STUB.arrow == "Porla", "no arrow on the party member: " .. tostring(STUB.arrow))
    local first
    for _, w in pairs(STUB.waypoints) do first = w end
    assert(math.abs(first.x - 0.40) < 0.001 and math.abs(first.y - 0.60) < 0.001, "arrow not where they stand")

    -- A step does not move the arrow; a real move does, within two seconds.
    STUB.x = 0.401
    STUB.advance(3)
    local count = 0
    for _ in pairs(STUB.waypoints) do count = count + 1 end
    assert(count == 1, "the arrow was replaced for a step")
    STUB.x, STUB.y = 0.55, 0.20
    STUB.advance(3)
    local moved
    for _, w in pairs(STUB.waypoints) do moved = w end
    assert(math.abs(moved.x - 0.55) < 0.001 and math.abs(moved.y - 0.20) < 0.001, "the arrow did not follow")

    -- "/whereis map" opens the map where they are now, and nothing leaks into the globals.
    assert(rawget(_G, "lastWhere") == nil, "lastWhere leaked into the global table")
    STUB.mapOpened = nil
    SlashCmdList.TRAILSCOUTWHERE("map")
    assert(STUB.mapOpened ~= nil, "/whereis map did not open on the party member")

    STUB.clearChat()
    STUB.units.party1 = nil
    STUB.advance(3)
    assert(STUB.said("Porla left the party; arrow cleared."), "no message when they leave")
    assert(STUB.arrow == nil, "the arrow stayed after they left")
  `);
});

test("/whereis <party member>: a hidden position says so once, without claiming to follow", () => {
  withAddon(ONE_ITEM + `
    STUB.installTomTom()
    STUB.units.party1 = { name = "Porla" }
    STUB.x, STUB.y = nil, nil   -- in an instance: the client gives no position
  `, LOGIN + `
    login()
    STUB.clearChat()
    SlashCmdList.TRAILSCOUTWHERE("Porla")
    assert(STUB.said("Porla: position hidden (instance or other continent)."), "the reason is missing")
    assert(not STUB.said("following Porla"), "it must not say it follows someone it cannot place")
    assert(STUB.arrow == nil)
  `);
});

test("/whereis: with no argument reads the NPC id from an obfuscated target GUID", () => {
  withAddon(ONE_ITEM + QUESTIE + `STUB.installTomTom()`, `
    STUB.target = { name = "Apothecary Lydon", id = 2216 }
    SlashCmdList.TRAILSCOUTWHERE("")
    assert(STUB.said("Apothecary Lydon (2216)"), "the target's NPC id was not read")
  `);
});

test("/whereis: also finds world objects by name", () => {
  withAddon(ONE_ITEM + QUESTIE + `STUB.installTomTom()`, `
    SlashCmdList.TRAILSCOUTWHERE("mudsnout")
    assert(STUB.said("Mudsnout Blossom (1728)") and STUB.said("64.4, 61.3"), "object not found")
    assert(STUB.arrow == "Mudsnout Blossom")
    -- A number is an NPC id: object 1728 must not be picked by "/whereis 1728".
    STUB.clearChat()
    SlashCmdList.TRAILSCOUTWHERE("1728")
    assert(STUB.said("nothing matches"), "an object was matched by NPC id")
  `);
});

test("/whereis: finds a quest item by its name, and the nearest thing to pick up with /whereis quest", () => {
  withAddon(ONE_ITEM + QUESTIE + `
    STUB.installTomTom()
    STUB.questie.objects[2000] = { name = "Gri'lek the Wanderer", zone = 33, x = 24.8, y = 23.0, dist = 120 }
    STUB.questie.npcs[700] = { name = "Bloodscalp Hunter", zone = 33, x = 25.4, y = 12.2, dist = 60 }
    STUB.questie.items[4094] = { name = "Tablet Shard", objectDrops = { 2000 } }
    STUB.questie.items[1519] = { name = "Bloodscalp Ear", npcDrops = { 700 } }
    STUB.questie.quests[629] = { name = "The Vile Reef", objectives = { nil, nil, { 4094 } } }
    STUB.questie.quests[189] = { name = "Bloodscalp Ears", objectives = { nil, nil, { 1519 } } }
    STUB.quests = { { id = 629, title = "The Vile Reef", level = 37 }, { id = 189, title = "Bloodscalp Ears", level = 35 } }
  `, LOGIN + `
    login()
    -- The item is no NPC or object: it is found through the quest that asks for it.
    SlashCmdList.TRAILSCOUTWHERE("tablet shard")
    assert(STUB.said("Tablet Shard: Gri'lek the Wanderer (2000)") and STUB.said("24.8, 23.0"), "quest item not found")
    assert(STUB.arrow == "Tablet Shard: Gri'lek the Wanderer", tostring(STUB.arrow))
    -- An item that drops from a mob is found by name too.
    SlashCmdList.TRAILSCOUTWHERE("bloodscalp ear")
    assert(STUB.arrow == "Bloodscalp Ear: Bloodscalp Hunter", tostring(STUB.arrow))
    -- "/whereis quest": the nearest thing to pick up, mobs left to the Scout macro.
    SlashCmdList.TRAILSCOUTWHERE("misión")
    assert(STUB.arrow == "Tablet Shard: Gri'lek the Wanderer", "the mob is nearer but is not picked up: " .. tostring(STUB.arrow))
    -- A finished quest has nothing left to pick up.
    STUB.quests[1].complete = true
    STUB.fire("QUEST_LOG_UPDATE")
    STUB.clearChat()
    SlashCmdList.TRAILSCOUTWHERE("quest")
    assert(STUB.said("no open quest has an item to pick up"), "a finished quest must not be pointed at")
  `);
});

test("/whereis: works without TomTom (no arrow), and explains an empty map request", () => {
  withAddon(ONE_ITEM + QUESTIE, `
    SlashCmdList.TRAILSCOUTWHERE("map")
    assert(STUB.said("nothing to show yet"))
    SlashCmdList.TRAILSCOUTWHERE("lydon")
    assert(STUB.said("Apothecary Lydon (2216)") and STUB.said("TomTom is not enabled"))
    SlashCmdList.TRAILSCOUTWHERE("map")
    assert(STUB.mapOpened == 1267)
  `);
});

test("/whereis: old aliases still work and the link is translated on esMX", () => {
  withAddon(ONE_ITEM + QUESTIE + `STUB.installTomTom() STUB.locale = "esMX"`, `
    assert(SLASH_TRAILSCOUTWHERE1 == "/whereis" and SLASH_TRAILSCOUTWHERE2 == "/where" and SLASH_TRAILSCOUTWHERE3 == "/donde")
    SlashCmdList.TRAILSCOUTWHERE("lydia")
    assert(STUB.said("otro continente") and STUB.said("[Ver en mapa]"))
  `);
});

test("pet happiness is read from C_PetInfo on Forever, with the pet's diet", () => {
  withAddon(ONE_ITEM + `
    STUB.installPetInfo()
    Enum = Enum or {}
    Enum.SpellBookItemType = { Spell = 1, PetAction = 2 }
    PET_ACTION_FOLLOW = "Follow"
    STUB.pet = { name = "Boar", level = 29, happiness = 1, foods = { "Meat", "Fish" },
                 abilities = { { "Bite", "Rank 4" }, { "Growl", "Rank 4" }, { "Follow", "" }, { "Charge", "" },
                               { "Defensiva", "Actitud de mascota" } }, training = { 120, 95 } }
  `, LOGIN + `
    login()
    assert(STUB.said("Pet is unhappy"), "the unhappy alert must fire from C_PetInfo data")
    local pet = TrailScoutDB.pet
    assert(pet.happiness == 1 and pet.damagePercent == 75, "happiness missing from the snapshot")
    assert(pet.foodTypes[1] == "Meat" and pet.foodTypes[2] == "Fish", "diet missing from the snapshot")
    assert(#pet.abilities == 3 and pet.abilities[1].name == "Bite" and pet.abilities[1].rank == "Rank 4",
      "the pet's abilities must be in the snapshot, without its commands")
    assert(pet.abilities[3].name == "Charge" and pet.abilities[3].rank == nil, "an empty rank is left out")
    assert(pet.trainingPoints == 25, "unspent training points missing")
    STUB.clearChat()
    STUB.pet.happiness = 3
    STUB.advance(400)
    assert(not STUB.said("Pet is unhappy") and not STUB.said("only content"), "a happy pet must be quiet")
  `);
});

test("pet training points: C_PetInfo first, and the client's pet functions when nothing answers", () => {
  withAddon(ONE_ITEM + `
    STUB.installPetInfo()
    STUB.pet = { name = "Copito", level = 43, happiness = 3 }
    function C_PetInfo.GetPetTrainingPoints() return 215, 190 end
  `, LOGIN + `
    login()
    assert(TrailScoutDB.pet.trainingPoints == 25, tostring(TrailScoutDB.pet.trainingPoints))
    assert(TrailScoutDB.pet.trainingApi == nil)

    -- Forever today: no call answers. The names to look into are saved instead of nothing.
    C_PetInfo.GetPetTrainingPoints = nil
    GetPetTrainingPoints = nil
    function GetPetSomethingNew() end
    slash("save")
    local pet = TrailScoutDB.pet
    assert(pet.trainingPoints == nil)
    local found = {}
    for _, name in ipairs(pet.trainingApi or {}) do found[name] = true end
    assert(found["C_PetInfo.GetPetHappiness"] and found["GetPetSomethingNew"], "the pet functions of the client are missing")
  `);
});

test("pet training: the Beast Training list is kept and what fits the pet now is named", () => {
  withAddon(ONE_ITEM + `
    STUB.player.class = "HUNTER"
    STUB.installPetInfo()
    local arrows = STUB.item({ id = 3030, name = "Arrow", classID = 6 })
    STUB.bags[0][2] = { arrows, 2000 }
    STUB.equipped[0] = arrows
    STUB.pet = { name = "Copito", level = 46, happiness = 3, abilities = { { "Claw", "Rank 5" } }, training = { 300, 268 } }
  `, LOGIN + `
    login()
    assert(STUB.said("Copito has 32 unspent training points: open"), "with points and no list, the window is asked for once")
    assert(TrailScoutDB.pet.teach == nil)

    -- A class trainer is not the pet's list.
    STUB.installPetTrainer({ { "Aimed Shot", "Rank 4", "available", 0, 44 } })
    STUB.trainerType = Enum.TrainerType.Class
    STUB.fire("TRAINER_SHOW")
    assert(TrailScoutHistory.petTeach == nil, "a class trainer was read as Beast Training")

    STUB.trainerClassic = true
    STUB.installPetTrainer({
      { "Bite", "Rank 5", "available", 13, 32 }, { "Bite", "Rank 6", "available", 17, 40 },
      { "Bite", "Rank 7", "unavailable", 21, 48 }, { "Claw", "Rank 5", "used", 13, 32 },
      { "Dash", "Rank 2", "unavailable", 40, 40 }, { "Screech", "Rank 3", "unavailable", 15, 32 },
    })
    STUB.clearChat()
    STUB.fire("TRAINER_SHOW")
    STUB.advance(12)
    local saved = TrailScoutHistory.petTeach
    assert(saved.pet == "Copito" and saved.level == 46 and saved.points == 32 and #saved.list == 6)
    assert(saved.list[2].points == 17 and saved.list[2].levelReq == 40 and saved.list[2].id == 1002)
    assert(saved.list[1].tip[1] == "Bite" and #saved.list[1].tip == 1, "the tooltip lines are kept, without empty ones")
    assert(STUB.said("Copito can learn Bite Rank 6 (17 points): open"), "the highest rank that fits must be named")
    assert(not STUB.said("Dash") and not STUB.said("Screech") and not STUB.said("Claw"),
      "too many points, another family's ability and one it has must stay out")
    assert(not STUB.said("unspent training points"), "the list was read: no need to ask for the window")

    slash("save")
    local pet = TrailScoutDB.pet
    assert(#pet.teachNow == 1 and pet.teachNow[1].rank == "Rank 6" and #pet.teach.list == 6)

    -- The pet levels to 48 and gains points: what was out for its level or points now fits.
    STUB.pet.level, STUB.pet.training = 48, { 340, 295 }
    slash("save")
    local now = {}
    for _, row in ipairs(TrailScoutDB.pet.teachNow) do now[#now + 1] = row.name .. " " .. row.rank end
    assert(table.concat(now, ", ") == "Bite Rank 7, Dash Rank 2", table.concat(now, ", "))

    -- Another pet: the list is not its own.
    STUB.pet = { name = "Spider", level = 40, happiness = 3, training = { 100, 100 } }
    slash("save")
    assert(TrailScoutDB.pet.teach == nil and TrailScoutDB.pet.teachNow == nil)
  `);
});

test("Beast Training lists ranks the pet already has as available: only a new one is named", () => {
  withAddon(ONE_ITEM + `
    STUB.class = "HUNTER"
    STUB.level = 48
    STUB.pet = { name = "Copito", level = 47, happiness = 3, training = { 300, 268 },
      abilities = { { "Natural Armor", "Rank 7" }, { "Growl", "Rank 5" }, { "Claw", "Rank 5" } } }
  `, LOGIN + `
    login()
    -- What the game showed for this pet: every rank the hunter knows, all "available", the
    -- taught top rank with nothing left to pay, and Claw only at the rank it has.
    local rows = {
      { "Natural Armor", "Rank 1", "available", 1, 1 }, { "Growl", "Rank 1", "available", 0, 1 },
      { "Natural Armor", "Rank 6", "available", 50, 36 }, { "Claw", "Rank 5", "available", 0, 32 },
      { "Growl", "Rank 5", "available", 0, 40 }, { "Natural Armor", "Rank 7", "available", 0, 42 },
    }
    STUB.installPetTrainer(rows)
    STUB.clearChat()
    STUB.fire("TRAINER_SHOW")
    STUB.advance(12)
    local saved = TrailScoutHistory.petTeach
    assert(saved.list[1].status == "available" and saved.list[1].rank == "Rank 1" and saved.list[1].points == 1,
      "state, rank and points must be read in Forever's order")
    assert(saved.list[4].points == nil)
    assert(not STUB.said("can learn"), "everything listed is already taught")
    slash("save")
    assert(#TrailScoutDB.pet.teachNow == 0)

    -- The hunter learns a new rank at the pet trainer and opens the window again.
    rows[#rows + 1] = { "Natural Armor", "Rank 8", "available", 25, 46 }
    STUB.fire("TRAINER_UPDATE")
    STUB.advance(12)
    assert(STUB.said("Copito can learn Natural Armor Rank 8 (25 points): open"), "the new rank must be named")

    -- With no rank to compare, a taught ability with nothing left to pay stays out.
    function GetSpellSubtext() return nil end
    STUB.fire("TRAINER_UPDATE")
    slash("save")
    local now = TrailScoutDB.pet.teachNow
    assert(#now == 1 and now[1].name == "Natural Armor" and now[1].points == 25, "only the unpaid top row")

    -- A list saved with the icon where the state belongs counts as not read.
    TrailScoutHistory.petTeach.list[1].status = 136094
    slash("save")
    assert(TrailScoutDB.pet.teach == nil and TrailScoutDB.pet.teachNow == nil)

    -- The window opens empty (the game's filter hides what the pet has): that is a reading,
    -- and the request to open the window stops.
    STUB.installPetTrainer({})
    STUB.advance(12)
    STUB.clearChat()
    STUB.fire("TRAINER_SHOW")
    STUB.advance(12)
    assert(#TrailScoutHistory.petTeach.list == 0, "an empty window must replace the bad list")
    slash("save")
    assert(TrailScoutDB.pet.teach ~= nil and #TrailScoutDB.pet.teachNow == 0)
    assert(not STUB.said("unspent training points") and not STUB.said("can learn"))
  `);
});

test("the loot arrow says once at login when the game's interact key has no key bound", () => {
  withAddon(ONE_ITEM + `
    STUB.locale = "esMX"
    STUB.bound = {}
    function GetBindingKey(name) return STUB.bound[name] end
    BINDING_NAME_INTERACTTARGET = "Interactuar con objetivo"
    cvars = { SoftTargetInteract = "0", SoftTargetIconInteract = "0", SoftTargetLowPriorityIcons = "0" }
    GetCVar = function(name) return cvars[name] end
    SetCVar = function(name, value) cvars[name] = tostring(value) end
  `, LOGIN + `
    login()
    assert(not STUB.said("tecla de interacción"), "nothing to say while the interact key is off")
    slash("config")
    STUB.click(TrailScoutOptionsFrame.checks.lootIcon)
    assert(TrailScoutHistory.settings.lootIcon == true)
    assert(STUB.said('hasta que "Interactuar con objetivo" tenga una tecla'), "ticking the arrow must name the missing key")
    STUB.clearChat()
    login()   -- a /reload
    assert(STUB.said("no tiene tecla asignada"), "said again at the next login while no key is set")
    STUB.clearChat()
    STUB.bound.INTERACTTARGET = "F"
    login()
    assert(not STUB.said("tecla de interacción"), "quiet once a key is bound")

    -- Another character of the account: the arrow is not ticked here, but the game setting is on.
    TrailScoutHistory.settings.lootIcon = nil
    STUB.bound.INTERACTTARGET = nil
    STUB.clearChat()
    login()
    assert(STUB.said("no tiene tecla asignada"), "the game setting is shared: this character gets the notice too")
  `);
});

test("near a level: the finished quests about to pay less are named once, and their XP per level is kept", () => {
  withAddon(ONE_ITEM + `
    STUB.player.level, STUB.player.xp, STUB.player.xpMax = 47, 50000, 129100
    STUB.quests = {
      { id = 1, title = "A Tale Spun", level = 40, complete = true, xp = 1400 },
      { id = 2, title = "Fresh Work", level = 45, complete = true, xp = 3900 },
      { id = 3, title = "Old Errand", level = 30, complete = true, xp = 300 },
      { id = 4, title = "Half Done", level = 41, xp = 1900 },
    }
  `, LOGIN + `
    login()
    assert(not STUB.said("pay less XP"), "nothing to say far from the level")
    local seen = TrailScoutHistory.questXp
    assert(seen[1].level == 40 and seen[1].at[47] == 1400, "what the quest pays at this level must be kept")

    STUB.player.xp = 120000
    STUB.fire("PLAYER_LEVEL_UP") STUB.advance(12)
    assert(STUB.said("Level 48 is close. Finished quests that pay less XP after it: A Tale Spun (40)."),
      "the finished quest five to eight levels below must be named, alone")
    STUB.clearChat()
    STUB.fire("BAG_UPDATE_DELAYED") STUB.advance(400)
    assert(not STUB.said("pay less XP"), "once per level")

    -- Level 48: the quest pays less, both numbers are kept, and the notice can come again.
    STUB.player.level, STUB.player.xp, STUB.quests[1].xp = 48, 1000, 1200
    STUB.fire("PLAYER_LEVEL_UP") STUB.advance(12)
    slash("save")
    assert(seen[1].at[47] == 1400 and seen[1].at[48] == 1200, "both levels must be kept")
    assert(not STUB.said("pay less XP"))
  `);
});

test("empty jewellery slots are named once, and again only when the set changes", () => {
  withAddon(ONE_ITEM + `
    STUB.player.level = 44
    for slot = 1, 16 do STUB.equipped[slot] = STUB.equipped[slot] or "|cffffffff|Hitem:1::::::::|h[Thing]|h|r" end
    STUB.equipped[13], STUB.equipped[14] = nil, nil
  `, LOGIN + `
    login()
    slash("alerts on") STUB.advance(6)
    assert(STUB.said("Nothing equipped in: Trinket, Trinket."), "the empty trinket slots were not named")
    assert(TrailScoutDB.upkeep.emptySlots[1] == 13 and TrailScoutDB.upkeep.emptySlots[2] == 14, "the snapshot must list them")
    STUB.clearChat()
    login() STUB.advance(6)
    assert(not STUB.said("Nothing equipped"), "a /reload must not repeat it")
    STUB.equipped[2] = nil
    STUB.fire("PLAYER_EQUIPMENT_CHANGED") STUB.advance(12)
    assert(STUB.said("Nothing equipped in: Neck, Trinket, Trinket."), "a new empty slot must be said")

    -- Below the level where such items show up: quiet.
    TrailScoutHistory.emptySlotsSaid = nil
    STUB.player.level = 12
    STUB.clearChat()
    login() STUB.advance(6)
    assert(not STUB.said("Nothing equipped"))
  `);
});

test("rested XP is said at login at most once an hour, and logging out away from an inn is noted", () => {
  withAddon(ONE_ITEM + `
    STUB.player.level, STUB.player.xpMax, STUB.player.rested = 47, 129100, 10590
  `, LOGIN + `
    login() STUB.advance(9)
    assert(STUB.said("Rested XP: 10590 (8% of this level)."), "rested XP not said at login")
    STUB.clearChat()
    login() STUB.advance(9)
    assert(not STUB.said("Rested XP"), "said again within the hour")
    TrailScoutHistory.restedSaidAt = time() - 4000
    login() STUB.advance(9)
    assert(STUB.said("Rested XP"), "an hour later it may be said again")

    STUB.clearChat()
    local shown = {}
    RaidWarningFrame = {}
    function RaidNotice_AddMessage(_, text) shown[#shown + 1] = text end
    STUB.fire("PLAYER_CAMPING")
    assert(STUB.said("Logging out outside an inn or a city"), "the logout countdown outside an inn must be noted")
    assert(#shown == 1 and shown[1]:find("Logging out"), "it must also show in the middle of the screen")
    slash("save")
    assert(TrailScoutDB.resting == false, "the snapshot must say the character is not resting")
    STUB.clearChat()
    IsResting = function() return true end
    STUB.fire("PLAYER_CAMPING")
    assert(not STUB.said("Logging out"), "quiet inside an inn")
    slash("save")
    assert(TrailScoutDB.resting == true)
  `);
});

test("arriving where the character died twice says how often and to whom", () => {
  withAddon(ONE_ITEM + `
    STUB.zone, STUB.subZone = "Stranglethorn Vale", "Nesingwary's Expedition"
  `, LOGIN + `
    login()
    TrailScoutHistory.deaths = {
      { zone = "Stranglethorn Vale", subZone = "Bloodsail Compound", killer = "Bloodsail Mage", killerLevel = 44 },
      { zone = "Stranglethorn Vale", subZone = "Bloodsail Compound", killer = "Gankerino", killerIsPlayer = true },
      { zone = "Stranglethorn Vale", subZone = "Wild Shore", killer = "Naga", killerLevel = 45 },
    }
    STUB.clearChat()
    STUB.subZone = "Wild Shore"
    STUB.fire("ZONE_CHANGED")
    assert(not STUB.said("You died"), "one death is not a pattern")
    STUB.subZone = "Bloodsail Compound"
    STUB.fire("ZONE_CHANGED")
    assert(STUB.said("You died 2 times in Bloodsail Compound. Killed by: Bloodsail Mage (level 44), Gankerino (a player)."),
      "the place and the killers were not named")
    STUB.clearChat()
    STUB.fire("ZONE_CHANGED")
    assert(not STUB.said("You died"), "not again within half an hour")
  `);
});

test("party members carry their race in the snapshot", () => {
  withAddon(ONE_ITEM + `
    STUB.inGroup = true
    STUB.units.party1 = { name = "Porla", level = 48, race = "Orc" }
  `, LOGIN + `
    login()
    slash("save")
    assert(TrailScoutDB.party[1].name == "Porla" and TrailScoutDB.party[1].race == "Orc", "race missing from the party entry")
  `);
});

test("recipes are filed under their own profession, not the window that was opened", () => {
  withAddon(ONE_ITEM + `STUB.installTradeSkills()`, LOGIN + `
    STUB.recipeIDs[1] = { name = "Linen Bandage", profession = "First Aid", difficulty = 3 }
    STUB.recipeIDs[2] = { name = "Wool Bandage", profession = "First Aid", difficulty = 1 }
    STUB.openProfession = "First Aid"
    STUB.fire("TRADE_SKILL_SHOW")
    local recipes = TrailScoutHistory.recipes
    assert(#recipes["First Aid"].list == 2)

    -- Fishing has no recipes: the client keeps answering with the First Aid list.
    STUB.openProfession = "Fishing"
    STUB.fire("TRADE_SKILL_SHOW")
    assert(recipes["Fishing"] == nil, "First Aid recipes were saved under Fishing")
    assert(#recipes["First Aid"].list == 2)
  `);
});

test("recipes keep what they take and make, through either client API", () => {
  withAddon(ONE_ITEM + `STUB.installTradeSkills()`, LOGIN + `
    STUB.recipeIDs[1] = { name = "Heavy Armor Kit", profession = "Leatherworking", difficulty = 1, makes = 4265, count = 1,
                          reagents = { { id = 4234, n = 5, name = "Heavy Leather" }, { id = 2321, n = 1, name = "Fine Thread" },
                                       { id = 9999, n = 1, name = "Optional", optional = true } } }
    STUB.recipeIDs[2] = { name = "Old Trick", profession = "Leatherworking", difficulty = 3 }
    STUB.openProfession = "Leatherworking"
    STUB.fire("TRADE_SKILL_SHOW")
    local kit = TrailScoutHistory.recipes["Leatherworking"].list[1]
    assert(kit.makes == 4265 and kit.count == 1, "what the recipe makes")
    assert(#kit.reagents == 2, "optional slots are not part of the cost")
    assert(kit.reagents[1].id == 4234 and kit.reagents[1].n == 5)
    assert(TrailScoutHistory.recipes["Leatherworking"].list[2].reagents == nil, "a recipe without data stays plain")

    -- A client without schematics answers reagent by reagent.
    STUB.oldReagentApi = true
    STUB.recipeIDs[1].reagents[3] = nil
    STUB.fire("TRADE_SKILL_SHOW")
    kit = TrailScoutHistory.recipes["Leatherworking"].list[1]
    assert(kit.makes == 4265 and #kit.reagents == 2 and kit.reagents[2].id == 2321 and kit.reagents[2].name == "Fine Thread")
  `);
});

test("a recipe learned later is read again, with the skill the list was read at", () => {
  withAddon(ONE_ITEM + `
    STUB.installTradeSkills()
    function GetNumSkillLines() return 1 end
    function GetSkillLineInfo() return "First Aid", false, nil, 200, nil, nil, 225 end
  `, LOGIN + `
    STUB.recipeIDs[1] = { name = "Silk Bandage", profession = "First Aid", difficulty = 2 }
    STUB.openProfession = "First Aid"
    STUB.fire("TRADE_SKILL_SHOW")
    local recipes = TrailScoutHistory.recipes
    assert(#recipes["First Aid"].list == 1 and recipes["First Aid"].rank == 200)

    -- Learned from a trainer: no window opens, the client only says a recipe was learned.
    STUB.recipeIDs[2] = { name = "Heavy Silk Bandage", profession = "First Aid", difficulty = 1 }
    STUB.fire("NEW_RECIPE_LEARNED", 2)
    STUB.fire("TRADE_SKILL_LIST_UPDATE")
    assert(#recipes["First Aid"].list == 1, "the list is read once the burst of events is over")
    STUB.advance(2)
    assert(#recipes["First Aid"].list == 2, "the new recipe is missing")
  `);
});

test("old recipe lists without a profession, or made of another one's recipes, are dropped", () => {
  withAddon(ONE_ITEM + `
    local function list(...) local out = {} for _, name in ipairs({ ... }) do out[#out + 1] = { name = name } end return out end
    TrailScoutHistory = { recipes = {
      ["Leatherworking"] = { at = "2026-12-13 00:27", list = list("Light Armor Kit", "Medium Armor Kit", "Camping Tent") },
      [""] = { at = "2026-11-13 23:51", list = list("Light Armor Kit", "Camping Tent") },
      ["Fishing"] = { at = "2026-11-14 00:01", list = list("Camping Tent", "Light Armor Kit") },
      ["Cooking"] = { at = "2026-11-14 00:01", list = list("Charred Wolf Meat", "Camping Tent") },
      ["Skinning"] = { at = "2026-12-12 02:45", list = list("Skinning") },
    } }
  `, LOGIN + `
    login()
    local recipes = TrailScoutHistory.recipes
    assert(recipes[""] == nil, "the nameless list was kept")
    assert(recipes["Fishing"] == nil, "last month's Leatherworking was kept under Fishing")
    assert(recipes["Leatherworking"] and recipes["Cooking"] and recipes["Skinning"], "a real list was dropped")
  `);
});

test("recipe lists copied to the wrong profession by older versions are cleaned at login", () => {
  withAddon(ONE_ITEM + `
    local bandages = { { name = "Linen Bandage", color = 3 }, { name = "Wool Bandage", color = 1 } }
    TrailScoutHistory = { recipes = {
      ["First Aid"] = { at = "2026-11-15 20:17", list = bandages },
      ["Fishing"] = { at = "2026-11-15 20:18", list = { { name = "Linen Bandage", color = 3 }, { name = "Wool Bandage", color = 1 } } },
      ["Cooking"] = { at = "2026-11-15 20:18", list = { { name = "Charred Wolf Meat", color = 0 } } },
    } }
  `, LOGIN + `
    login()
    local recipes = TrailScoutHistory.recipes
    assert(recipes["Fishing"] == nil, "the copied list was kept")
    assert(recipes["First Aid"] and recipes["Cooking"], "a real list was dropped")
  `);
});

test("logged quests carry the client's own XP, next waypoint and quest giver", () => {
  withAddon(ONE_ITEM + `
    STUB.quests = { { id = 92421, title = "Light's Justice", level = 22, xp = 1850, waypoint = { 1420, 0.652, 0.602 } },
                    { id = 549, title = "WANTED: Syndicate Personnel", level = 22 } }
  `, LOGIN + `
    -- Accepting a quest records who gave it and where the player stood.
    STUB.npc = { name = "Morbin Lightbane", id = 4488 }
    STUB.fire("QUEST_ACCEPTED", 92421)
    STUB.npc = nil
    STUB.fire("QUEST_ACCEPTED", 3, 549)  -- Classic-era argument order, started without an NPC
    login()
    local first, second = TrailScoutDB.quests[1], TrailScoutDB.quests[2]
    assert(first.xp == 1850, "quest XP from the client is missing")
    assert(first.waypoint.mapID == 1420 and first.waypoint.x == 65.2 and first.waypoint.y == 60.2)
    assert(first.giver.name == "Morbin Lightbane" and first.giver.id == 4488 and first.giver.kind == "Creature")
    assert(first.giver.mapID == 1424 and first.giver.x == 61)
    assert(second.xp == nil and second.waypoint == nil, "no data must stay empty, not zero")
    assert(second.giver and second.giver.name == nil and second.giver.x == 61, "an NPC-less accept still records the place")
  `);
});

test("zone sizes in yards are saved for every zone the client knows", () => {
  withAddon(ONE_ITEM, LOGIN + `
    login()
    local sizes = TrailScoutDB.mapSizes
    assert(sizes[1424].w == 3200 and sizes[1424].h == 2133, "Hillsbrad size wrong or missing")
    assert(sizes[1413].w == 10133, "a zone the player is not in must be measured too")
    local count = 0
    for _ in pairs(sizes) do count = count + 1 end
    assert(count == 2, "only zone maps belong in the table, got " .. count)
  `);
});

test("class supplies: warned once when low and once when out, only for what the character carried", () => {
  withAddon(`
    STUB.player.class = "SHAMAN"
    ankh = STUB.item({ id = 17030, name = "Ankh", type = "Reagent" })
    STUB.bags[0] = { size = 16 }
  `, LOGIN + `
    login()
    STUB.advance(5)
    assert(not STUB.said("Ankh"), "a reagent never carried must not warn")

    STUB.bags[0][1] = { ankh, 3 }
    STUB.fire("BAG_UPDATE_DELAYED") STUB.advance(5)
    assert(not STUB.said("Ankh"), "three ankhs is enough")
    assert(TrailScoutHistory.supplies[17030].name == "Ankh")

    STUB.bags[0][1] = { ankh, 1 }
    STUB.fire("BAG_UPDATE_DELAYED") STUB.advance(5)
    assert(STUB.said("Low on Ankh: 1 left."), "low supply alert missing")
    STUB.clearChat()
    STUB.fire("BAG_UPDATE_DELAYED") STUB.advance(400)
    assert(not STUB.said("Low on Ankh"), "the supply alert must not repeat")

    STUB.bags[0][1] = nil
    STUB.fire("BAG_UPDATE_DELAYED") STUB.advance(5)
    assert(STUB.said("No Ankh left."), "out of supply alert missing")

    -- Dying with the last one (Reincarnation) warns again once alive; the shared switch mutes it.
    STUB.clearChat()
    slash("alerts on") STUB.advance(5)
    assert(STUB.said("No Ankh left."), "the alert must come back after the alerts are reset")
    STUB.clearChat()
    TrailScoutHistory.settings = { alert_ammo = false }
    slash("alerts on") STUB.advance(5)
    assert(not STUB.said("Ankh"), "the ammo and supplies switch must mute it")
    TrailScoutHistory.settings = nil

    -- Not carried for more than a week (a perk made it unnecessary): stop watching.
    STUB.clearChat()
    TrailScoutHistory.supplies[17030].at = time() - 8 * 86400
    slash("alerts on") STUB.advance(5)
    assert(not STUB.said("Ankh"), "a supply not carried for a week must be forgotten")
  `);
  // A failure while counting supplies leaves the other reminders working.
  withAddon(`
    STUB.player.class = "SHAMAN"
    local junk = STUB.item({ id = 1, name = "Linen Cloth", type = "Trade Goods" })
    STUB.bags[0] = { size = 1, [1] = { junk, 5 } }
  `, LOGIN + `
    login()
    -- A stack count that cannot be added up, like a value the client keeps to itself.
    local real = C_Container.GetContainerItemInfo
    C_Container.GetContainerItemInfo = function(bag, slot)
      local info = real(bag, slot)
      if info then info.stackCount = {} end
      return info
    end
    STUB.clearChat()
    slash("alerts on") STUB.advance(5)
    assert(STUB.said("Bags almost full"), "a supplies failure must not silence the other alerts")
  `);
  // Soul shards are counted across every bag; a hunter carrying a reagent is not warned.
  withAddon(`
    STUB.player.class = "WARLOCK"
    shard = STUB.item({ id = 6265, name = "Soul Shard", type = "Reagent" })
    STUB.bags[0] = { size = 16, [1] = { shard, 1 } }
    STUB.bags[4] = { size = 8, [3] = { shard, 1 } }
  `, LOGIN + `
    login()
    STUB.advance(5)
    assert(not STUB.said("Soul Shard"), "two shards in different bags are enough")
    STUB.bags[4][3] = nil
    STUB.fire("BAG_UPDATE_DELAYED") STUB.advance(5)
    assert(STUB.said("Low on Soul Shard: 1 left."), "shards must be counted across bags")
  `);
  withAddon(`
    ankh = STUB.item({ id = 17030, name = "Ankh", type = "Reagent" })
    STUB.bags[0] = { size = 16, [1] = { ankh, 1 } }
  `, LOGIN + `
    login()
    STUB.advance(5)
    assert(not STUB.said("Ankh"), "another class's reagent is not this class's supply")
  `);
  withAddon(`
    STUB.player.class = "SHAMAN"
    STUB.locale = "esMX"
    ankh = STUB.item({ id = 17030, name = "Ankh", type = "Reagent" })
    STUB.bags[0] = { size = 16, [1] = { ankh, 1 } }
  `, LOGIN + `
    login()
    STUB.advance(5)
    assert(STUB.said("Queda poco de Ankh: 1."), "supply alert missing or untranslated")
  `);
});

test("the loot icon puts an arrow on the corpse the client would loot, out of combat only", () => {
  withAddon(`
    cvars = { SoftTargetInteract = "1", SoftTargetIconInteract = "0", SoftTargetLowPriorityIcons = "0",
              SoftTargetNameplateInteract = "0", SoftTargetInteractRange = "10", SoftTargetInteractArc = "0" }
    GetCVar = function(name) return cvars[name] end
    SetCVar = function(name, value) cvars[name] = tostring(value) end
    soft = nil  -- what the client's soft targeting points at
    local realExists, realDead, realPlayer = UnitExists, UnitIsDead, UnitIsPlayer
    UnitExists = function(unit) if unit == "softinteract" then return soft ~= nil end return realExists(unit) end
    UnitIsDead = function(unit) if unit == "softinteract" then return soft ~= nil and soft.dead or false end return realDead(unit) end
    UnitIsPlayer = function(unit) if unit == "softinteract" then return soft ~= nil and soft.player or false end return realPlayer(unit) end
    plate = nil
    C_NamePlate.GetNamePlateForUnit = function(unit) return unit == "softinteract" and plate or nil end
    function arrow()
      for _, f in ipairs(STUB.frames) do
        if f.parent ~= nil and f.scripts.OnUpdate ~= nil and f.shown then return f end
      end
    end
  `, LOGIN + `
    login()
    -- Switched off: a corpse changes nothing.
    soft = { dead = true }
    STUB.fire("PLAYER_SOFT_INTERACT_CHANGED")
    assert(cvars.SoftTargetNameplateInteract == "0" and not arrow(), "an arrow with the switch off")
    soft = nil
    slash("config")
    STUB.click(TrailScoutOptionsFrame.checks.lootIcon)
    assert(cvars.SoftTargetNameplateInteract == "0", "the nameplate setting must wait for a corpse")
    -- A client that knows the range settings gets them widened; one that does not is left alone.
    assert(cvars.SoftTargetInteractRange == "25" and cvars.SoftTargetInteractArc == "2", "the reach was not widened")
    assert(cvars.SoftTargetInteractOnlyInRange == nil, "a setting the client does not have was written")
    assert(TrailScoutHistory.lootIconSaved.SoftTargetInteractRange == "10", "the old reach was not kept")
    -- A vendor is not a corpse.
    soft = { dead = false }
    STUB.fire("PLAYER_SOFT_INTERACT_CHANGED")
    assert(cvars.SoftTargetNameplateInteract == "0" and not arrow(), "an arrow on a living NPC")
    -- A corpse: the setting goes on, and the arrow comes with the nameplate.
    soft = { dead = true }
    STUB.fire("PLAYER_SOFT_INTERACT_CHANGED")
    assert(cvars.SoftTargetNameplateInteract == "1", "the corpse got no nameplate setting")
    assert(not arrow(), "an arrow before there is a nameplate")
    plate = CreateFrame("Frame")
    STUB.fire("NAME_PLATE_UNIT_ADDED", "softinteract")
    local f = arrow()
    assert(f and f.parent == plate, "no arrow on the corpse's nameplate")
    assert(f.point[1] == "BOTTOM" and f.point[2] == plate and f.point[3] == "TOP", "the arrow is not above the plate")
    f.scripts.OnUpdate(f, 0.2)
    assert(f.point[5] > 4, "the arrow does not bounce")
    -- A fight starts: the setting goes back before it locks, and the arrow leaves.
    STUB.fire("PLAYER_REGEN_DISABLED")
    assert(cvars.SoftTargetNameplateInteract == "0" and not arrow(), "the arrow stayed into the fight")
    -- In combat nothing is changed; after it the corpse is marked again.
    local realCombat = InCombatLockdown
    InCombatLockdown = function() return true end
    STUB.fire("PLAYER_SOFT_INTERACT_CHANGED")
    assert(cvars.SoftTargetNameplateInteract == "0", "a setting changed in combat")
    InCombatLockdown = realCombat
    STUB.fire("PLAYER_REGEN_ENABLED")
    assert(cvars.SoftTargetNameplateInteract == "1" and arrow(), "no arrow after the fight")
    -- Looted: the client moves on, the setting returns to what the player had.
    soft = nil
    STUB.fire("PLAYER_SOFT_INTERACT_CHANGED")
    assert(cvars.SoftTargetNameplateInteract == "0" and not arrow(), "the arrow outlived the corpse")
    assert(TrailScoutHistory.lootArrowWas == nil)
    -- A dead player is not loot.
    soft = { dead = true, player = true }
    STUB.fire("PLAYER_SOFT_INTERACT_CHANGED")
    assert(cvars.SoftTargetNameplateInteract == "0" and not arrow(), "an arrow on a dead player")
    -- An herb at hand with Cultivation ready: said once per node; not on cooldown, not unknown.
    soft = nil
    STUB.fire("PLAYER_SOFT_INTERACT_CHANGED")
    local realGUID, realName = UnitGUID, UnitName
    UnitGUID = function(unit) if unit == "softinteract" then return soft and soft.guid end return realGUID(unit) end
    UnitName = function(unit) if unit == "softinteract" then return soft and soft.name end return realName(unit) end
    STUB.spellNames[20552] = "Cultivation"
    local known, cooldown = false, 0
    IsPlayerSpell = function(id) return id == 20552 and known end
    C_Spell.GetSpellCooldown = function() return { startTime = 0, duration = cooldown } end
    local herb = { dead = false, guid = "GameObject-0-a1B2c3-0-55-1618-x9Yz00ABCD", name = "Peacebloom" }
    STUB.clearChat()
    soft = herb
    STUB.fire("PLAYER_SOFT_INTERACT_CHANGED")
    assert(not STUB.said("second herb"), "Cultivation named for a character that does not have it")
    known, cooldown = true, 300
    STUB.fire("PLAYER_SOFT_INTERACT_CHANGED")
    assert(not STUB.said("second herb"), "Cultivation named while on cooldown")
    cooldown = 0
    STUB.fire("PLAYER_SOFT_INTERACT_CHANGED")
    assert(STUB.said("Cultivation is ready") and STUB.said("Peacebloom"),
      "no Cultivation reminder: " .. table.concat(STUB.chat, " | "))
    STUB.clearChat()
    STUB.fire("PLAYER_SOFT_INTERACT_CHANGED")
    assert(not STUB.said("second herb"), "the reminder repeated on the same node")
    -- A chest is not an herb; the switch silences it.
    soft = { dead = false, guid = "GameObject-0-a1B2c3-0-55-2843-x9Yz00ABCD", name = "Battered Chest" }
    STUB.fire("PLAYER_SOFT_INTERACT_CHANGED")
    assert(not STUB.said("second herb"), "Cultivation named on a chest")
    TrailScoutHistory.settings = TrailScoutHistory.settings or {}
    TrailScoutHistory.settings.alert_cultivation = false
    soft = { dead = false, guid = "GameObject-0-a1B2c3-0-55-1617-x9Yz00ABCD", name = "Silverleaf" }
    STUB.fire("PLAYER_SOFT_INTERACT_CHANGED")
    assert(not STUB.said("second herb"), "reminded with the switch off")
    TrailScoutHistory.settings.alert_cultivation = nil
    UnitGUID, UnitName = realGUID, realName
    soft = nil

    -- A player who keeps that nameplate on gets it back as it was.
    cvars.SoftTargetNameplateInteract = "1"
    soft = { dead = true }
    STUB.fire("PLAYER_SOFT_INTERACT_CHANGED")
    soft = nil
    STUB.fire("PLAYER_SOFT_INTERACT_CHANGED")
    assert(cvars.SoftTargetNameplateInteract == "1", "the player's own setting was lost")
    -- Unticking stops the listening.
    soft = nil
    STUB.click(TrailScoutOptionsFrame.checks.lootIcon)
    soft = { dead = true }
    STUB.fire("PLAYER_SOFT_INTERACT_CHANGED")
    assert(not arrow(), "an arrow after the switch went off")
    assert(cvars.SoftTargetInteractRange == "10" and cvars.SoftTargetInteractArc == "0", "the reach was not put back")
  `);
});

test("/scout config opens a window with a switch per feature and the help", () => {
  withAddon(ONE_ITEM, LOGIN + `
    login()
    slash("config")
    local frame = TrailScoutOptionsFrame
    assert(frame and frame.shown, "the window did not open")
    assert(frame.pages.settings.shown and not frame.pages.help.shown, "it must open on the settings page")
    for _, key in ipairs({ "alerts", "alert_bags", "alert_durability", "alert_talents", "alert_quests", "alert_ammo", "alert_buffs", "alert_pet",
                           "lootAdvice", "tooltip", "minimap", "floating", "routeBar" }) do
      assert(frame.checks[key], "no switch for " .. key)
      assert(frame.checks[key].checked == true, key .. " must start switched on")
    end
    assert(frame.checks.alert_bags.label.text == "Bags almost full")
    -- The loot icon starts off; ticking it sets the client's soft targeting and unticking
    -- puts back what was there, except a value the player changed meanwhile.
    local cvars = { SoftTargetInteract = "1", SoftTargetIconInteract = "0", SoftTargetLowPriorityIcons = "0" }
    local realGet, realSet = GetCVar, SetCVar
    GetCVar = function(name) return cvars[name] end
    SetCVar = function(name, value) cvars[name] = tostring(value) end
    local loot = frame.checks.lootIcon
    assert(loot and loot.checked == false, "the loot icon must start switched off")
    STUB.click(loot)
    assert(loot.checked == true and TrailScoutHistory.settings.lootIcon == true)
    assert(cvars.SoftTargetInteract == "3" and cvars.SoftTargetIconInteract == "1" and cvars.SoftTargetLowPriorityIcons == "1")
    assert(TrailScoutHistory.lootIconSaved.SoftTargetInteract == "1", "the old value was not kept")
    assert(STUB.said("Interact with Target"))
    cvars.SoftTargetIconInteract = "0"  -- the player changed this one by hand
    STUB.click(loot)
    assert(loot.checked == false and TrailScoutHistory.settings.lootIcon == false)
    assert(cvars.SoftTargetInteract == "1" and cvars.SoftTargetLowPriorityIcons == "0", "old values not put back")
    assert(cvars.SoftTargetIconInteract == "0" and TrailScoutHistory.lootIconSaved == nil)
    -- In combat nothing changes and the box stays as it was.
    local realCombat = InCombatLockdown
    InCombatLockdown = function() return true end
    STUB.click(loot)
    assert(loot.checked == false and cvars.SoftTargetInteract == "1", "changed in combat")
    InCombatLockdown = realCombat
    GetCVar, SetCVar = realGet, realSet
    assert(frame.weights.text:find("agi=2.33", 1, true), "the hunter's stat weights must be shown for editing")
    assert(frame.weights.cursor == 0, "the weights line must show its start")

    -- The Help tab explains every feature.
    STUB.click(frame.tabs.help)
    assert(frame.pages.help.shown and not frame.pages.settings.shown)
    for _, word in ipairs({ "/scout", "/whereis", "/scout route", "NEED or GREED", "Questie", "cannot use the internet" }) do
      assert(frame.helpText.text:find(word, 1, true), "the help does not mention " .. word)
    end

    slash("config")   -- on another page: switches to settings instead of closing
    assert(frame.shown and frame.pages.settings.shown)
    slash("config")   -- same page again: closes
    assert(not frame.shown)
    slash("guide")
    assert(frame.shown and frame.pages.help.shown, "/scout guide opens the help page")
  `);
});

test("switching a reminder off in the window silences just that one", () => {
  withAddon(`
    local junk = STUB.item({ id = 1, name = "Linen Cloth", type = "Trade Goods" })
    STUB.bags[0] = { size = 2, [1] = { junk, 5 } }
    STUB.durability[5] = { 10, 100 }
  `, LOGIN + `
    login()
    assert(STUB.said("Bags almost full") and STUB.said("Gear at 10% durability"))
    slash("config")
    STUB.click(TrailScoutOptionsFrame.checks.alert_bags)
    assert(TrailScoutHistory.settings.alert_bags == false, "the choice must be saved per character")
    STUB.clearChat()
    STUB.advance(400)
    assert(not STUB.said("Bags almost full"), "the bags reminder kept firing")
    assert(STUB.said("Gear at 10% durability"), "other reminders must keep working")

    -- Switching it back on makes it fire again right away.
    STUB.clearChat()
    STUB.click(TrailScoutOptionsFrame.checks.alert_bags)
    STUB.advance(2)
    assert(STUB.said("Bags almost full"))

    -- The master switch is the same one "/scout alerts" uses.
    STUB.click(TrailScoutOptionsFrame.checks.alerts)
    assert(TrailScoutHistory.alerts.enabled == false)
    STUB.clearChat()
    STUB.advance(400)
    assert(not STUB.said("Bags almost full") and not STUB.said("durability"))
  `);
});

test("loot advice on rolls can be switched off; asking about an item still works", () => {
  withAddon(GEAR + `function GetLootRollItemLink() return BETTER end`, LOGIN + `
    login()
    STUB.clearChat()
    STUB.fire("START_LOOT_ROLL", 1)
    assert(STUB.said("NEED"), "roll advice is on by default")
    slash("config")
    STUB.click(TrailScoutOptionsFrame.checks.lootAdvice)
    STUB.clearChat()
    STUB.fire("START_LOOT_ROLL", 2)
    assert(not STUB.said("NEED") and not STUB.said("GREED"), "roll advice was switched off")
    slash(BETTER)
    assert(STUB.said("NEED"), "an explicit /scout <item> must still answer")
  `);
});

test("the roll verdict is written on the roll window, and cleared when the frame is reused", () => {
  withAddon(GEAR + `
    WORSE = STUB.item({ id = 105, name = "Thin Vest", equipLoc = "INVTYPE_CHEST", classID = 4, subClassID = 2,
      stats = { ITEM_MOD_AGILITY_SHORT = 1 } })
    ROLLS = { [1] = BETTER, [2] = WORSE }
    function GetLootRollItemLink(id) return ROLLS[id] end
  `, LOGIN + `
    login()
    local first, second = CreateFrame("Frame", "GroupLootFrame1"), CreateFrame("Frame", "GroupLootFrame2")
    first.rollID, second.rollID = 1, 2
    second:Hide()
    STUB.fire("START_LOOT_ROLL", 1)
    local label = first.trailScoutVerdict
    assert(label and label.text:find("NEED", 1, true) and label.text:find("TrailScout", 1, true), tostring(label and label.text))
    assert(label.point[1] == "BOTTOMLEFT" and label.point[2] == first and label.point[3] == "TOPLEFT")
    assert(second.trailScoutVerdict == nil, "a hidden roll frame gets no label")

    -- The second roll opens in the other frame; the first frame is reused for a worse item.
    second:Show()
    first.rollID = 2
    STUB.fire("START_LOOT_ROLL", 2)
    assert(second.trailScoutVerdict.text:find("GREED", 1, true))
    assert(first.trailScoutVerdict == label and label.text:find("GREED", 1, true), "the reused frame says the new verdict")

    -- A frame whose roll the client no longer knows is cleared, and so is every frame once
    -- roll advice is switched off.
    first.rollID = 9
    STUB.fire("START_LOOT_ROLL", 2)
    assert(label.text == "", "a stale verdict stayed: " .. tostring(label.text))
    slash("config")
    STUB.click(TrailScoutOptionsFrame.checks.lootAdvice)
    STUB.fire("START_LOOT_ROLL", 2)
    assert(second.trailScoutVerdict.text == "")
  `);
});

test("stat weights can be edited and reset from the window", () => {
  withAddon(GEAR + `STUB.player.class = "MONK"`, LOGIN + `
    login()
    slash("config")
    local frame = TrailScoutOptionsFrame
    assert(frame.weights.text == "" and #frame.roles == 0, "a class without weights starts with an empty line")
    frame.weights.text = "int=1 sta=0.5"
    STUB.click(frame.applyWeights)
    assert(TrailScoutHistory.weights.int == 1 and TrailScoutHistory.weights.sta == 0.5)
    assert(frame.weights.text == "sta=0.5 int=1", "the line is rewritten in the canonical order, got " .. frame.weights.text)
    STUB.click(frame.resetWeights)
    assert(TrailScoutHistory.weights == nil and frame.weights.text == "")
  `);
});

test("minimap button: created at login, opens the window, right-click copies, can be hidden", () => {
  withAddon(ONE_ITEM, LOGIN + `
    login()
    local button = TrailScoutMinimapButton
    assert(button and button.shown, "no minimap button after login")
    -- The window opened by itself on this first login; a left-click toggles it.
    assert(TrailScoutOptionsFrame.shown and TrailScoutOptionsFrame.page == "start")
    STUB.click(button, "LeftButton")
    assert(not TrailScoutOptionsFrame.shown, "left-click on the open Start page must close it")
    STUB.click(button, "LeftButton")
    assert(TrailScoutOptionsFrame.shown, "left-click must open the window")
    STUB.click(button, "RightButton")
    assert(TrailScoutCopyFrame and TrailScoutCopyFrame.shown, "right-click must open the copy box")
    STUB.click(TrailScoutOptionsFrame.checks.minimap)
    assert(not button.shown, "the button must hide when its switch is off")
    assert(TrailScoutHistory.settings.minimap == false)
  `);
});

test("the settings window is in Spanish on an esMX client", () => {
  withAddon(ONE_ITEM + `STUB.locale = "esMX"`, LOGIN + `
    slash("opciones")
    local frame = TrailScoutOptionsFrame
    assert(frame.checks.alert_bags.label.text == "Bolsas casi llenas")
    assert(frame.tabs.help.text == "Ayuda" and frame.actions[1].text == "Copiar resumen")
    assert(frame.helpText.text:find("Para qué sirve TrailScout", 1, true))
    assert(not frame.helpText.text:find("What TrailScout is for", 1, true), "help topics must be translated")
  `);
});

test("what this version added reads in English on an English client and in Spanish on esMX", () => {
  const check = `
    login()
    slash("quests")
    local frame = TrailScoutOptionsFrame
    local tools = {}
    for _, b in ipairs(frame.toolButtons) do tools[b.text] = true end
    local function has(text) for _, line in ipairs(STUB.chat) do if line:find(text, 1, true) then return true end end end
    assert(frame.questsLevel.label.text == WANT.level, tostring(frame.questsLevel.label.text))
    assert(frame.checks.lootIcon.label.text:find(WANT.icon, 1, true), frame.checks.lootIcon.label.text)
    assert(frame.checks.lootAdvice.label.text:find(WANT.advice, 1, true), frame.checks.lootAdvice.label.text)
    assert(frame.findQuest.text == WANT.nearest, tostring(frame.findQuest.text))
    assert(tools[WANT.stop] and tools[WANT.attack], "the macro buttons are missing or not translated")
    assert(frame.questsSummary:GetText():find(WANT.summary, 1, true), frame.questsSummary:GetText())
    STUB.clearChat()
    slash("help")
    assert(has("[level|high]"), "the help does not name the level words")
    assert(has(WANT.help), "the help is not in the client's language")
  `;
  withAddon(ONE_ITEM + SURVEY + `
    WANT = { level = "My level", icon = "Arrow and icon on the nearest corpse", advice = "roll window", nearest = "Nearest quest item",
             stop = "Stop the macro", attack = "Macro attack on/off", summary = "quests you can pick up now", help = "every quest you could pick up now" }
  `, LOGIN + check);
  withAddon(ONE_ITEM + SURVEY + `
    STUB.locale = "esMX"
    WANT = { level = "A mi nivel", icon = "Flecha e icono sobre el cadáver", advice = "ventana de dados", nearest = "Objeto de misión más cercano",
             stop = "Detener la macro", attack = "Ataque de la macro sí/no", summary = "misiones que puedes tomar ahora", help = "todas las misiones que podrías tomar ahora" }
  `, LOGIN + check);
});

test("if the window cannot be built, /scout config falls back to the help in chat", () => {
  withAddon(ONE_ITEM, LOGIN + `
    local realCreateFrame = CreateFrame
    CreateFrame = function(frameType, name, ...)
      if name == "TrailScoutOptionsFrame" then error("no such template") end
      return realCreateFrame(frameType, name, ...)
    end
    slash("config")
    assert(STUB.said("could not be built"), "the failure must be reported, not raised")
    assert(STUB.said("/scout weights"), "the chat help must follow")
  `);
});

test("every string the addon shows has a Spanish translation, in neutral Latin American Spanish", () => {
  const source = fs.readFileSync(ADDON, "utf8");
  const literal = '"((?:[^"\\\\]|\\\\.)*)"';
  const keys = new Set([...source.matchAll(new RegExp("^\\s*L\\[" + literal + "\\]\\s*=", "gm"))].map((m) => m[1]));
  const shown = new Set([...source.matchAll(new RegExp("\\bT\\(" + literal + "\\)", "g"))].map((m) => m[1]));
  // Strings kept in tables and passed to T() later: window switches, help topics, help lines,
  // window buttons and the addon overlap categories.
  const tables = source.slice(source.indexOf("local OPTION_CHECKS"), source.indexOf("-- Create a frame from a template"));
  for (const m of tables.matchAll(new RegExp("label = " + literal, "g"))) shown.add(m[1]);
  for (const m of tables.matchAll(new RegExp("^\\s*\\{ " + literal + ",\\s*$", "gm"))) shown.add(m[1]);
  for (const m of tables.matchAll(new RegExp("^\\s+" + literal + " \\},\\s*$", "gm"))) shown.add(m[1]);
  const helpLines = source.slice(source.indexOf("local HELP_LINES = {"), source.indexOf("local function helpCommand"));
  for (const m of helpLines.matchAll(new RegExp("^\\s*" + literal + ",\\s*$", "gm"))) shown.add(m[1]);
  const actions = source.slice(source.indexOf("local actions = {"), source.indexOf("frame.actions = {}"));
  for (const m of actions.matchAll(new RegExp("\\{ " + literal + ", function", "g"))) shown.add(m[1]);
  for (const m of source.matchAll(new RegExp("\\{ label = " + literal + ", names = ", "g"))) shown.add(m[1]);
  const questions = source.slice(source.indexOf("local AI_QUESTIONS = {"), source.indexOf("local function refreshOptions"));
  for (const m of questions.matchAll(new RegExp("(?:label|question) = " + literal, "g"))) shown.add(m[1]);
  for (const m of questions.matchAll(new RegExp("local AI_STEPS = " + literal, "g"))) shown.add(m[1]);
  assert.ok(shown.size > 100, "expected to find the addon's strings, found " + shown.size);
  // Words that read the same in both languages need no entry.
  const same = new Set(["Chat", "Tooltips", "Addons"]);
  const missing = [...shown].filter((text) => !keys.has(text) && !same.has(text));
  assert.deepStrictEqual(missing, [], "strings without a Spanish translation");

  // Regional verb forms (voseo) must not come back: the Spanish is for all of Latin America.
  const spanish = source.slice(source.indexOf('if clientLocale == "esMX"'), source.indexOf("local function itemIdFromLink"));
  const values = [...spanish.matchAll(new RegExp("=\\s*\\n?\\s*" + literal + "\\s*$", "gm"))].map((m) => m[1]).join("\n");
  const regional = values.match(/(?<![A-Za-zÁÉÍÓÚáéíóúñü])(vos|tenés|podés|querés|apretá|escribí|pegalo|usá|poné|mirá|probá|abrí|comprá|acá)(?![A-Za-zÁÉÍÓÚáéíóúñü])/gi);
  assert.strictEqual(regional, null, "regional forms found: " + regional);
});

test("first login opens the window on its Start page, once per character", () => {
  withAddon(ONE_ITEM, LOGIN + `
    login()
    assert(TrailScoutOptionsFrame and TrailScoutOptionsFrame.shown, "a new player must see the window without typing anything")
    assert(TrailScoutOptionsFrame.page == "start")
    TrailScoutOptionsFrame:Hide()
    login()   -- a /reload
    assert(not TrailScoutOptionsFrame.shown, "the window must not come back on every login")
  `);
});

test("Start page: a question button copies the summary with that question, in the player's language", () => {
  withAddon(ONE_ITEM, LOGIN + `
    login()
    local frame = TrailScoutOptionsFrame
    assert(#frame.questions == 7 and frame.questions[1].text == "What should I do next?")
    assert(frame.steps.text:find("press Ctrl+C", 1, true), "the steps must be on the page")
    STUB.click(frame.questions[1])
    assert(not frame.shown, "the window steps aside for the copy box")
    assert(TrailScoutCopyFrame.shown)
    assert(TrailScoutCopyFrame.box.text:find("QUESTION: What should I do next? Give me the next steps in order.", 1, true))
    assert(TrailScoutDB.question:find("What should I do next?", 1, true))

    -- Her own question, typed in the box.
    slash("config")
    STUB.click(frame.tabs.start)
    frame.ownQuestion.text = "is this dungeon worth it?"
    STUB.click(frame.askOwn)
    assert(TrailScoutCopyFrame.box.text:find("QUESTION: is this dungeon worth it?", 1, true))
  `);
  withAddon(ONE_ITEM + `STUB.locale = "esMX"`, LOGIN + `
    login()
    local frame = TrailScoutOptionsFrame
    assert(frame.tabs.start.text == "Inicio" and frame.questions[1].text == "¿Qué hago ahora?")
    STUB.click(frame.questions[3])
    local text = TrailScoutCopyFrame.box.text
    assert(text:find("puntos de talento", 1, true), "the question must be asked in Spanish")
    assert(text:find("Respóndeme en español", 1, true), "and ask for the answer in Spanish")
  `);
});

test("Start page: the search box finds things without typing a command", () => {
  withAddon(ONE_ITEM + QUESTIE + `STUB.installTomTom()`, LOGIN + `
    login()
    local frame = TrailScoutOptionsFrame
    assert(frame.findHelp.text:find("Questie (loaded)", 1, true) and frame.findHelp.text:find("TomTom (loaded)", 1, true))
    frame.findBox.text = "  lydon "
    STUB.click(frame.find)
    assert(STUB.said("Apothecary Lydon (2216)"), "the search did not run")
    assert(STUB.arrow == "Apothecary Lydon")
    STUB.click(frame.findMap)
    assert(STUB.mapOpened == 1267, "Show on map must open the map on the result")
    STUB.click(frame.findClear)
    assert(STUB.arrow == nil and STUB.said("arrow cleared."))
    STUB.clearChat()
    frame.findBox.text = "   "
    STUB.click(frame.find)
    assert(#STUB.chat == 0, "an empty search does nothing")
    -- The nearest quest item has its own button: the same as /whereis quest.
    assert(frame.findQuest.text == "Nearest quest item" and frame.findQuest.tip:find("/whereis quest", 1, true))
    STUB.click(frame.findQuest)
    local fromButton = table.concat(STUB.chat, " | ")
    STUB.clearChat()
    SlashCmdList.TRAILSCOUTWHERE("quest")
    assert(#fromButton > 0 and fromButton == table.concat(STUB.chat, " | "), "button and command differ: " .. fromButton)
  `);
  withAddon(ONE_ITEM, LOGIN + `
    login()
    assert(TrailScoutOptionsFrame.findHelp.text:find("Questie (not installed or disabled)", 1, true),
      "the page must say when Questie is missing")
  `);
});

test("route buttons: under the floating button while a route is loaded, one click per command", () => {
  // No route: no buttons.
  withAddon(ONE_ITEM, LOGIN + `
    login()
    assert(TrailScoutRouteBar and not TrailScoutRouteBar.shown, "no buttons without a route")
  `);
  withAddon(ONE_ITEM + ROUTE + `
    STUB.installTomTom()
    STUB.x, STUB.y = 0.30, 0.30
  `, LOGIN + `
    login()
    local bar = TrailScoutRouteBar
    assert(bar and bar.shown, "the buttons must show while a route is loaded")
    assert(bar.buttons.next.text == "Next stop" and bar.buttons.clear.text == "Clear route")
    assert(STUB.arrow == "1. Tarren Mill")
    STUB.click(bar.buttons.next)
    assert(STUB.arrow == "2. Mudsnout Blossoms", "Next stop must move on")
    STUB.click(bar.buttons.next)
    STUB.click(bar.buttons.back)
    assert(STUB.arrow == "2. Mudsnout Blossoms", "Previous stop must go back one")
    STUB.click(bar.buttons["1"])
    assert(STUB.arrow == "1. Tarren Mill", "Restart must go to the first stop")
    STUB.click(bar.buttons.clear)
    assert(STUB.arrow == nil and STUB.said("route cleared."))
    -- With no route under way, Next stop starts it again.
    STUB.click(bar.buttons.next)
    assert(STUB.arrow == "1. Tarren Mill", "Next stop must start a route that is not under way")

    -- View route opens the window on the Route page, where every stop has a Go button.
    if TrailScoutOptionsFrame then TrailScoutOptionsFrame:Hide() end
    STUB.click(bar.buttons.view)
    assert(TrailScoutOptionsFrame.shown and TrailScoutOptionsFrame.page == "route", "View route must open the Route page")
    STUB.click(TrailScoutOptionsFrame.routeRows[3].go)
    assert(STUB.arrow == "3. Lydon: Elixir of Agony", "Go must jump to that stop")
    TrailScoutOptionsFrame:Hide()

    -- The small button beside the floating one folds the column and brings it back.
    local fold = TrailScoutRouteBarFold
    assert(fold.shown and fold.text == "-")
    STUB.click(fold)
    assert(not bar.shown and fold.shown and fold.text == "+", "folding hides the column, not its button")
    assert(TrailScoutHistory.routeBarFolded == true)
    login()   -- a /reload keeps it folded
    assert(not bar.shown and fold.text == "+")
    STUB.click(fold)
    assert(bar.shown and fold.text == "-" and TrailScoutHistory.routeBarFolded == nil)

    -- Its own switch hides it; hiding the floating button hides it too.
    slash("config")
    STUB.click(TrailScoutOptionsFrame.checks.routeBar)
    assert(not bar.shown and not fold.shown and TrailScoutHistory.settings.routeBar == false)
    STUB.click(TrailScoutOptionsFrame.checks.routeBar)
    assert(bar.shown and fold.shown)
  `);
});

test("floating button: shown at login, opens the window, remembers where it was dragged, can be hidden", () => {
  withAddon(ONE_ITEM, LOGIN + `
    login()
    local button = TrailScoutFloatButton
    assert(button and button.shown, "no floating button after login")
    assert(button.point[1] == "LEFT" and button.point[4] == 24, "default place is the left edge of the screen")
    TrailScoutOptionsFrame:Hide()
    STUB.click(button, "LeftButton")
    assert(TrailScoutOptionsFrame.shown and TrailScoutOptionsFrame.page == "start")
    STUB.click(button, "RightButton")
    assert(TrailScoutCopyFrame.shown, "right-click must open the copy box")

    -- Dragging: the game moves the frame; on release the addon saves the new anchor.
    button.scripts.OnDragStart(button)
    button.point = { "TOPLEFT", UIParent, "TOPLEFT", 315.4, -8.6 }
    button.scripts.OnDragStop(button)
    local saved = TrailScoutHistory.floatPos
    assert(saved[1] == "TOPLEFT" and saved[3] == 315 and saved[4] == -9, "the dragged place was not saved")

    login()   -- a /reload puts it back where it was left
    assert(button.point[1] == "TOPLEFT" and button.point[4] == 315)

    STUB.click(TrailScoutOptionsFrame.checks.floating)
    assert(not button.shown and TrailScoutHistory.settings.floating == false)
    assert(TrailScoutMinimapButton.shown, "hiding one launcher must not hide the other")
  `);
});

// A hunter with two kill quests placed by Questie, a collect quest and a quest Questie
// does not know (a Forever one), whose mob comes from the log text.
const MACRO_QUESTS = `
  STUB.installQuestie()
  STUB.questie.npcs[10] = { name = "Boulderfist Ogre", zone = 45, x = 34, y = 45, dist = 300 }
  STUB.questie.npcs[11] = { name = "Boulderfist Enforcer", zone = 45, x = 33, y = 45, dist = 120 }
  STUB.questie.npcs[12] = { name = "Highland Strider", zone = 45, x = 44, y = 47, dist = 800 }
  STUB.questie.npcs[13] = { name = "Daggerspine Siren", zone = 267, x = 60, y = 75, dist = 9000 }
  STUB.questie.quests[676] = { name = "The Hammer May Fall", objectives = { { { 10 }, { 11 } } } }
  STUB.questie.quests[672] = { name = "Raising Spirits", objectives = { nil, nil, { { 500 } } } }
  STUB.questie.items[500] = { name = "Highland Raptor Eye", npcDrops = { 12 } }
  STUB.questie.quests[515] = { name = "Elixir of Agony", objectives = { { { 13 } } } }
  STUB.quests = {
    { id = 676, title = "The Hammer May Fall", level = 32 },
    { id = 672, title = "Raising Spirits", level = 34 },
    { id = 515, title = "Elixir of Agony", level = 30 },
    { id = 96988, title = "Source of Power", level = 33,
      objectives = { { text = "0/6 Fragmented Sentry", type = "monster", finished = false } } },
  }
`;

test("/scout macro: writes a macro with the nearby quest mobs, nearest one winning", () => {
  withAddon(ONE_ITEM + MACRO_QUESTS, LOGIN + `
    login()
    slash("macro")
    local macro = STUB.macros[1]
    assert(macro and macro.name == "Scout" and macro.perCharacter == true)
    assert(#macro.body <= 255, "macro too long: " .. #macro.body)
    assert(macro.body == table.concat({
      "/cleartarget",
      "/tar Fragmented Sentry",   -- from the log text: Questie has no data, so it goes last
      "/tar Highland Strider",    -- drops the quest item
      "/tar Boulderfist Ogre",
      "/tar Boulderfist Enforcer", -- nearest: the last /tar wins
      "/cleartarget [dead]",
      "/tm [exists,nodead] !8",
      "/ping [@target,exists,nodead] Ping",
      "/startattack [exists,nodead]",
      "/petattack [exists,nodead]",
    }, "\\n"), macro.body)
    assert(not macro.body:find("Daggerspine"), "a mob far away got a line")
    assert(STUB.chat[#STUB.chat - 1]:find("Boulderfist Enforcer, Boulderfist Ogre", 1, true))
  `);
});

test("/scout macro: the player's own targets go in first, by command or from the dialog", () => {
  withAddon(ONE_ITEM + MACRO_QUESTS, LOGIN + `
    login()
    -- By name, capitals kept; the macro is written with it as the winning (last) /tar.
    slash("macro add Khan Hratha")
    assert(STUB.said("Scout macro, your targets: Khan Hratha."), table.concat(STUB.chat, " / "))
    local body = STUB.macros[1].body
    local own, quest = body:find("/tar Khan Hratha", 1, true), body:find("/tar Boulderfist Enforcer", 1, true)
    assert(own and quest and own > quest, "the player's target must be the last /tar: " .. body)
    assert(TrailScoutHistory.macroTargets[1] == "Khan Hratha", "saved for the next session")

    -- From the current target; a player is refused; a repeat changes nothing.
    STUB.target = { name = "Lord Kragaru" }
    slash("macro add")
    slash("macro add lord kragaru")
    assert(#TrailScoutHistory.macroTargets == 2 and TrailScoutHistory.macroTargets[2] == "Lord Kragaru", "target not added once")
    function UnitIsPlayer(unit) return unit == "target" end
    STUB.target = { name = "Hinako" }
    STUB.clearChat()
    slash("macro add")
    assert(STUB.said("Target a mob first (players cannot go in the macro)."), "a player was accepted")
    assert(#TrailScoutHistory.macroTargets == 2)
    UnitIsPlayer = nil

    slash("macro remove khan hratha")
    assert(#TrailScoutHistory.macroTargets == 1 and not STUB.macros[1].body:find("Khan Hratha", 1, true), "not removed")
    slash("macro clear")
    assert(#TrailScoutHistory.macroTargets == 0 and not STUB.macros[1].body:find("Lord Kragaru", 1, true), "not cleared")

    -- The dialog: it shows the saved list, a new target fills the box, Save writes the macro.
    slash("macro add Old Name")
    slash("macro targets")
    local f = TrailScoutMacroFrame
    assert(f.shown and f.box.text == "Old Name", "dialog: " .. tostring(f.box.text))
    STUB.target = { name = "Vidente Filo Ardiente" }
    STUB.fire("PLAYER_TARGET_CHANGED")
    assert(f.box.text == "Old Name, Vidente Filo Ardiente", f.box.text)
    STUB.fire("PLAYER_TARGET_CHANGED")
    assert(f.box.text == "Old Name, Vidente Filo Ardiente", "the same target twice")
    f.box.text = "  Vidente Filo Ardiente ,, vidente filo ardiente; Gema  "   -- typed by hand, messy
    STUB.click(f.save)
    assert(not f.shown, "Save closes the dialog")
    assert(#TrailScoutHistory.macroTargets == 2 and TrailScoutHistory.macroTargets[2] == "Gema", "cleaned list")
    assert(STUB.macros[1].body:find("/tar Vidente Filo Ardiente", 1, true), "macro not rewritten from the dialog")
    -- Closed, a new target leaves the list alone; Cancel throws the edit away.
    STUB.target = { name = "Someone Else" }
    STUB.fire("PLAYER_TARGET_CHANGED")
    slash("macro targets")
    f.box.text = "Throwaway"
    STUB.click(f.cancel)
    assert(#TrailScoutHistory.macroTargets == 2 and not f.shown, "Cancel must not save")

    -- More names than fit: eight at most, and the macro stays within its 255 bytes.
    slash("macro clear")
    f.box.text = "A one, B two, C three, D four, E five, F six, G seven, H eight, I nine, J ten"
    slash("macro targets")
    f.box.text = "A one, B two, C three, D four, E five, F six, G seven, H eight, I nine, J ten"
    STUB.click(f.save)
    assert(#TrailScoutHistory.macroTargets == 8, "cap: " .. #TrailScoutHistory.macroTargets)
    assert(#STUB.macros[1].body <= 255, "macro too long: " .. #STUB.macros[1].body)
    -- The old orders still work, in any case.
    slash("MACRO NoAttack")
    assert(not STUB.macros[1].body:find("/startattack", 1, true), "noattack ignored")
  `);
  withAddon(ONE_ITEM + MACRO_QUESTS + `STUB.locale = "esMX"`, LOGIN + `
    login()
    slash("macro agregar Lord Kragaru")
    assert(STUB.said("Macro Scout, tus objetivos: Lord Kragaru."), table.concat(STUB.chat, " / "))
    slash("macro objetivos")
    assert(TrailScoutMacroFrame.addTarget.text == "Agregar mi objetivo" and TrailScoutMacroFrame.save.text == "Guardar")
  `);
});

test("/scout macro: a quest mob can be left out, by command or by unticking it in the window", () => {
  withAddon(ONE_ITEM + MACRO_QUESTS, LOGIN + `
    login()
    slash("macro")
    local function has(name) return STUB.macros[1].body:find("/tar " .. name, 1, true) ~= nil end
    assert(has("Boulderfist Ogre") and has("Boulderfist Enforcer") and has("Highland Strider"), STUB.macros[1].body)

    -- By command: the mob goes, the quest stays, and it can come back.
    slash("macro skip Boulderfist Ogre")
    assert(STUB.said("Scout macro, quest mobs left out: Boulderfist Ogre."), table.concat(STUB.chat, " / "))
    assert(not has("Boulderfist Ogre") and has("Boulderfist Enforcer"), "skip: " .. STUB.macros[1].body)
    assert(#STUB.quests == 4, "the quest log is not touched")
    slash("macro unskip boulderfist ogre")
    assert(has("Boulderfist Ogre"), "unskip did not bring it back")

    -- The window lists the quest mobs near the player, nearest first, each with a tick.
    slash("macro targets")
    local f = TrailScoutMacroFrame
    local byName = {}
    for _, row in ipairs(f.rows) do
      if row.name then byName[row.name] = row end
    end
    assert(f.rows[1].name == "Boulderfist Enforcer", "nearest first: " .. tostring(f.rows[1].name))
    assert(byName["Highland Strider"] and byName["Fragmented Sentry"], "a quest mob is missing from the window")
    assert(not byName["Daggerspine Siren"], "a mob 9000 yards away is not near")
    assert(f.rows[1].checked and f.rows[1].shown and f.rows[1].label.text == "Boulderfist Enforcer")
    assert(not f.none.shown, "the 'none near you' line must be hidden")
    assert(not f.rows[8].shown, "unused rows are hidden")

    -- Untick one and add a target of your own: Save writes both.
    STUB.click(byName["Highland Strider"])
    f.box.text = "Khan Hratha"
    STUB.click(f.save)
    assert(not has("Highland Strider") and has("Khan Hratha") and has("Boulderfist Ogre"), STUB.macros[1].body)
    assert(TrailScoutHistory.macroSkip[1] == "Highland Strider", "the skip list is saved")

    -- Reopened, the tick is still off; a mob left out that is no longer near stays left out.
    TrailScoutHistory.macroSkip[2] = "Far Away Mob"
    slash("macro targets")
    for _, row in ipairs(f.rows) do
      if row.name == "Highland Strider" then assert(not row.checked, "the tick came back") end
    end
    STUB.click(f.save)
    local kept = table.concat(TrailScoutHistory.macroSkip, ",")
    assert(kept:find("Far Away Mob", 1, true) and kept:find("Highland Strider", 1, true), "skips lost: " .. kept)

    -- "Only my own targets": no quest mob at all, and it survives a save; off brings them back.
    slash("macro targets")
    STUB.click(f.onlyMine)
    STUB.click(f.save)
    assert(TrailScoutHistory.macroOnly == true, "only-mine not saved")
    assert(has("Khan Hratha") and not has("Boulderfist Ogre") and not has("Boulderfist Enforcer"), STUB.macros[1].body)
    slash("macro targets")
    assert(f.onlyMine.checked, "the window forgot only-mine")
    STUB.click(f.cancel)
    slash("macro only off")
    assert(STUB.said("Scout macro: your own targets and your quest mobs."))
    assert(has("Boulderfist Ogre") and TrailScoutHistory.macroOnly == nil, "quest mobs did not come back")
    slash("macro only")
    assert(not has("Boulderfist Ogre"), "only: " .. STUB.macros[1].body)
  `);
  withAddon(ONE_ITEM, LOGIN + `
    login()
    slash("macro targets")
    local f = TrailScoutMacroFrame
    assert(f.none.shown and not f.rows[1].shown, "with no quest mobs the window says so")
  `);
  // Opened from the Tools page, the main window steps aside and comes back when it closes:
  // the two used to sit on top of each other, with the buttons of one showing through.
  withAddon(ONE_ITEM + MACRO_QUESTS, LOGIN + `
    login()
    slash("config")
    local main = TrailScoutOptionsFrame
    STUB.click(main.tabs.tools)
    local open
    for _, b in ipairs(main.toolButtons) do if b.text == "Macro targets" then open = b end end
    STUB.click(open)
    local f = TrailScoutMacroFrame
    assert(f.shown and not main.shown, "the main window must step aside")
    STUB.click(f.cancel)
    assert(not f.shown and main.shown and main.page == "tools", "it must come back on its Tools page")
    STUB.click(open)
    f.box.text = "Lord Kragaru"
    STUB.click(f.save)
    assert(not f.shown and main.shown, "it comes back after Save too")
    assert(main.toolsBox.text:find("Lord Kragaru", 1, true), "what Save answered is in the Tools box: " .. tostring(main.toolsBox.text))
    -- Opened by command, there is nothing to bring back.
    main.shown = false
    slash("macro targets")
    STUB.click(f.cancel)
    assert(not main.shown, "a window that was closed must stay closed")
  `);
  withAddon(ONE_ITEM + MACRO_QUESTS + `STUB.locale = "esMX"`, LOGIN + `
    login()
    slash("macro saltar Boulderfist Ogre")
    assert(STUB.said("Macro Scout, enemigos de misión que quedan fuera: Boulderfist Ogre."), table.concat(STUB.chat, " / "))
    slash("macro solo")
    assert(STUB.said("Macro Scout: solo tus objetivos, sin enemigos de misión."), "Spanish only-mine")
    slash("macro objetivos")
    assert(TrailScoutMacroFrame.onlyMine.label.text == "Solo mis objetivos: dejar fuera a todos los enemigos de misión")
  `);
});

test("/scout macro: on a mob another player already took, it says so and the next press moves on", () => {
  withAddon(ONE_ITEM + MACRO_QUESTS + `
    -- What the client says about the target: taken by someone else, and its raid mark.
    function UnitIsTapDenied(unit) return unit == "target" and STUB.target ~= nil and STUB.target.taken == true end
    function GetRaidTargetIndex(unit) return unit == "target" and STUB.target and STUB.target.mark or nil end
    function SetRaidTarget(unit, index) if unit == "target" and STUB.target then STUB.target.mark = index end end
  `, LOGIN + `
    login()
    slash("macro")
    local normal = STUB.macros[1].body
    assert(normal:find("/tar Boulderfist Enforcer", 1, true) and not normal:find("/targetenemy", 1, true), normal)

    -- A free mob of the macro: nothing changes.
    STUB.target = { name = "Boulderfist Enforcer", hostile = true }
    STUB.fire("PLAYER_TARGET_CHANGED")
    assert(STUB.macros[1].body == normal, "the macro changed on a free mob")

    -- The macro landed on one that is taken, and marked it with the skull.
    STUB.clearChat()
    STUB.target = { name = "Boulderfist Enforcer", hostile = true, taken = true, mark = 8, id = 11 }
    STUB.fire("PLAYER_TARGET_CHANGED")
    assert(STUB.said("Boulderfist Enforcer is already taken by another player: press the Scout macro again for the next enemy."), table.concat(STUB.chat, " / "))
    assert(STUB.target.mark == 0, "the skull stays on a mob that pays nothing")
    local skip = STUB.macros[1].body
    assert(skip:find("^/targetenemy" .. string.char(10) .. "/cleartarget %[dead%]"), "the next press must move on: " .. skip)
    assert(not skip:find("/tar ", 1, true), "it must not go back to the same name")
    assert(skip:find("/tm [exists,nodead] !8", 1, true) and skip:find("/startattack", 1, true), "the rest of the macro stays")
    -- Said once for that mob, not on every check.
    STUB.clearChat()
    STUB.advance(2)
    STUB.fire("PLAYER_TARGET_CHANGED")
    assert(not STUB.said("already taken"), "repeated for the same mob")

    -- The next one is free: the macro goes back to normal.
    STUB.target = { name = "Boulderfist Ogre", hostile = true }
    STUB.fire("PLAYER_TARGET_CHANGED")
    assert(STUB.macros[1].body == normal, "not restored: " .. STUB.macros[1].body)

    -- Taken again, and the player starts a fight before it can be restored: it waits.
    STUB.target = { name = "Boulderfist Ogre", hostile = true, taken = true, id = 10 }
    STUB.fire("PLAYER_TARGET_CHANGED")
    assert(STUB.macros[1].body == skip, "skip mode expected")
    STUB.inCombat = true
    STUB.target = { name = "Highland Strider", hostile = true }
    STUB.fire("PLAYER_TARGET_CHANGED")
    assert(STUB.macros[1].body == skip, "a macro cannot be rewritten in a fight")
    STUB.inCombat = false
    STUB.advance(25)
    assert(STUB.macros[1].body == normal, "restored after the fight: " .. STUB.macros[1].body)

    -- A taken mob that is not one of the macro's is none of its business.
    STUB.clearChat()
    STUB.target = { name = "Some Other Mob", hostile = true, taken = true }
    STUB.fire("PLAYER_TARGET_CHANGED")
    assert(not STUB.said("already taken") and STUB.macros[1].body == normal, "it reacted to a mob that is not in the macro")

    -- With the macro switched off, it is left alone.
    slash("macro off")
    STUB.target = { name = "Boulderfist Enforcer", hostile = true, taken = true }
    STUB.fire("PLAYER_TARGET_CHANGED")
    assert(STUB.macros[1].body == normal, "changed with updates off")
  `);
  withAddon(ONE_ITEM + MACRO_QUESTS + `
    STUB.locale = "esMX"
    function UnitIsTapDenied(unit) return unit == "target" and STUB.target ~= nil and STUB.target.taken == true end
  `, LOGIN + `
    login()
    slash("macro")
    STUB.clearChat()
    STUB.target = { name = "Boulderfist Enforcer", hostile = true, taken = true }
    STUB.fire("PLAYER_TARGET_CHANGED")
    assert(STUB.said("Boulderfist Enforcer ya es de otro jugador: presiona la macro Scout otra vez para pasar al siguiente enemigo."), table.concat(STUB.chat, " / "))
  `);
});

test("/scout macro: it is only worked out again when the quest log changed or the player moved", () => {
  withAddon(ONE_ITEM + MACRO_QUESTS, LOGIN + `
    login()
    slash("macro")
    STUB.advance(25)  -- the first periodic tick notes where the player stands
    local lookups = 0
    local find = GetMacroIndexByName
    function GetMacroIndexByName(name) lookups = lookups + 1 return find(name) end

    STUB.advance(65)  -- three periodic ticks, standing still, nothing new in the log
    assert(lookups == 0, "refreshed with nothing changed: " .. lookups)

    -- A burst of quest log events is one refresh, two seconds later.
    for _ = 1, 6 do STUB.fire("QUEST_LOG_UPDATE") end
    STUB.advance(3)
    assert(lookups == 1, "after a burst: " .. lookups)
    -- The client keeps sending them: the next refresh waits ten seconds from the last one.
    STUB.fire("QUEST_LOG_UPDATE")
    STUB.advance(5)
    STUB.fire("QUEST_LOG_UPDATE")
    assert(lookups == 1, "refreshed again within the pause: " .. lookups)
    STUB.advance(6)
    assert(lookups == 2, "the owed refresh did not run: " .. lookups)
    STUB.advance(45)
    assert(lookups == 2, "nothing changed since: " .. lookups)

    -- Walking far enough is a reason too; a few steps are not.
    STUB.x = STUB.x + 0.001
    STUB.advance(21)
    assert(lookups == 2, "a few steps refreshed it: " .. lookups)
    STUB.x = STUB.x + 0.05
    STUB.advance(21)
    assert(lookups == 3, "moving did not refresh it: " .. lookups)

    -- A change during a fight is written by the first tick after it.
    STUB.quests[1].complete = true
    STUB.inCombat = true
    STUB.fire("QUEST_LOG_UPDATE")
    STUB.advance(12)
    assert(STUB.macros[1].body:find("Boulderfist Ogre", 1, true), "macro changed in combat")
    STUB.inCombat = false
    STUB.advance(21)
    assert(not STUB.macros[1].body:find("Boulderfist Ogre", 1, true), "the change made in combat was lost")
  `);
});

test("/scout macro: follows the quest log, stays out of combat, and can be switched off", () => {
  withAddon(ONE_ITEM + MACRO_QUESTS, LOGIN + `
    login()
    STUB.fire("QUEST_LOG_UPDATE")
    STUB.advance(30)
    assert(#STUB.macros == 0, "a macro was made before the player asked for one")
    slash("macro")

    -- A finished quest drops its mobs, but not while fighting.
    STUB.quests[1].complete = true
    STUB.inCombat = true
    STUB.fire("QUEST_LOG_UPDATE")
    STUB.advance(30)
    assert(STUB.macros[1].body:find("Boulderfist Ogre", 1, true), "macro changed in combat")
    slash("macro")
    assert(STUB.chat[#STUB.chat]:find("combat", 1, true))
    STUB.inCombat = false
    STUB.fire("QUEST_LOG_UPDATE")
    STUB.advance(3)
    assert(not STUB.macros[1].body:find("Boulderfist", 1, true), STUB.macros[1].body)
    assert(STUB.macros[1].body:find("/tar Highland Strider", 1, true))

    -- Nothing changed: the macro is not rewritten.
    local edits = STUB.macroEdits
    STUB.advance(60)
    assert(STUB.macroEdits == edits, "macro rewritten with the same text")

    slash("macro noattack")
    assert(not STUB.macros[1].body:find("attack", 1, true))
    assert(STUB.macros[1].body:find("/tm [exists,nodead] !8", 1, true))

    slash("macro off")
    STUB.quests[2].complete = true
    STUB.fire("QUEST_LOG_UPDATE")
    STUB.advance(30)
    assert(STUB.macros[1].body:find("Highland Strider", 1, true), "macro updated while switched off")
  `);
});

test("/scout macro: long lists are cut to the macro size, and it works without Questie", () => {
  withAddon(ONE_ITEM + `
    STUB.player.class = "WARRIOR"
    STUB.quests = { { id = 1, title = "Many mobs", level = 30, objectives = {} },
                    { id = 2, title = "Done part", level = 30, objectives = {
                      { text = "Old Mob slain: 5/5", type = "monster", finished = true },
                      { text = "Torn Fin Eye: 0/5", type = "item", finished = false } } } }
    for i = 1, 12 do
      STUB.quests[1].objectives[i] = { text = string.format("Hatefury Hellcaller Number %02d slain: 0/7", i),
                                       type = "monster", finished = false }
    end
  `, LOGIN + `
    login()
    slash("macro")
    local body = STUB.macros[1].body
    assert(#body <= 255, "macro too long: " .. #body)
    assert(body:find("/tar Hatefury Hellcaller Number 01\\n", 1, true), body)
    assert(not body:find("slain", 1, true) and not body:find("Old Mob", 1, true) and not body:find("Torn Fin", 1, true))
    assert(not body:find("Number 12", 1, true), "every name was kept")
    assert(body:find("/startattack", 1, true) and not body:find("/petattack", 1, true))

    STUB.macros, STUB.macroCap = {}, 0
    slash("macro")
    assert(STUB.chat[#STUB.chat]:find("No free macro slot", 1, true))
  `);
});

test("a death records the mobs that were on the player or the pet, highest level first", () => {
  withAddon(ONE_ITEM, LOGIN + `
    login()
    STUB.pet = { name = "Copito", level = 34, happiness = 3 }
    STUB.units.nameplate1 = { name = "Crushridge Mauler", level = 38, classification = "elite", hp = 4200,
                              hostile = true, id = 2254, targets = "player" }
    STUB.units.nameplate2 = { name = "Crushridge Ogre", level = 35, hp = 1800, hostile = true, targets = "pet" }
    STUB.units.nameplate3 = { name = "Crushridge Ogre", level = 36, hp = 1900, hostile = true, targets = "player" }
    STUB.units.nameplate4 = { name = "Mountain Lion", level = 33, hostile = true }  -- on screen, not fighting
    STUB.nameplates = { "nameplate1", "nameplate2", "nameplate3", "nameplate4" }
    STUB.inCombat = true
    STUB.advance(3)
    STUB.nameplates = { "nameplate1" }  -- the others leave the screen just before the death
    STUB.advance(2)
    STUB.fire("PLAYER_DEAD")
    local death = TrailScoutHistory.deaths[1]
    assert(death.killer == "Crushridge Mauler" and death.killerLevel == 38 and death.killerIsPlayer == false)
    assert(#death.attackers == 2, "attackers: " .. #death.attackers)
    local first, second = death.attackers[1], death.attackers[2]
    assert(first.name == "Crushridge Mauler" and first.elite == "elite" and first.hp == 4200 and first.n == 1)
    assert(second.name == "Crushridge Ogre" and second.level == 36 and second.n == 2)

    -- Attackers of an old fight are not blamed for the next death.
    STUB.inCombat, STUB.nameplates = false, {}
    STUB.advance(60)
    STUB.fire("PLAYER_DEAD")
    local quiet = TrailScoutHistory.deaths[2]
    assert(quiet.killer == nil and quiet.attackers == nil and quiet.killerIsPlayer == nil)
  `);
});

test("mobs the player targets or fights are kept with level range, rank and health", () => {
  withAddon(ONE_ITEM, LOGIN + `
    login()
    STUB.target = { name = "Syndicate Sentry", level = 36, hp = 2100, hostile = true, id = 2261 }
    STUB.fire("PLAYER_TARGET_CHANGED")
    STUB.target = { name = "Syndicate Sentry", level = 37, hp = 2300, classification = "elite", hostile = true, id = 2261 }
    STUB.fire("PLAYER_TARGET_CHANGED")
    STUB.target = { name = "Syndicate Sentry", level = 36, hp = 2100, hostile = true, id = 2261 }
    STUB.fire("PLAYER_TARGET_CHANGED")
    local mob = TrailScoutHistory.mobs["Syndicate Sentry"]
    assert(mob.min == 36 and mob.max == 37 and mob.hp == 2300 and mob.elite == "elite" and mob.id == 2261)
    assert(mob.zone == "Hillsbrad Foothills" and mob.at)

    -- Friendly NPCs and players are not mobs; a skull level is kept as such.
    STUB.target = { name = "Innkeeper Shay", level = 30, hostile = false }
    STUB.fire("PLAYER_TARGET_CHANGED")
    STUB.target = { name = "Gankerino", level = 60, hostile = true, player = true }
    STUB.fire("PLAYER_TARGET_CHANGED")
    STUB.target = { name = "Araj the Summoner", level = -1, hostile = true }
    STUB.fire("PLAYER_TARGET_CHANGED")
    assert(TrailScoutHistory.mobs["Innkeeper Shay"] == nil and TrailScoutHistory.mobs["Gankerino"] == nil)
    local boss = TrailScoutHistory.mobs["Araj the Summoner"]
    assert(boss.skull == true and boss.min == nil)

    -- Without nameplates, a fight still notes the pet's target.
    STUB.target = nil
    STUB.units.pettarget = { name = "Highland Thrasher", level = 33, hp = 1500, hostile = true, targets = "pet" }
    STUB.inCombat = true
    STUB.advance(2)
    assert(TrailScoutHistory.mobs["Highland Thrasher"].max == 33)
  `);
});

test("the mob book stays under its cap, dropping the mobs seen longest ago", () => {
  withAddon(ONE_ITEM, LOGIN + `
    login()
    TrailScoutHistory.mobs = {}
    for i = 1, 400 do
      TrailScoutHistory.mobs["Mob " .. i] = { min = 10, max = 10, at = string.format("2026-11-%02d 10:00", 1 + i % 20) }
    end
    TrailScoutHistory.mobs["Oldest"] = { min = 5, max = 5, at = "2026-10-01 10:00" }
    STUB.target = { name = "New Mob", level = 34, hostile = true }
    STUB.fire("PLAYER_TARGET_CHANGED")
    local count = 0
    for _ in pairs(TrailScoutHistory.mobs) do count = count + 1 end
    assert(count == 400, "book size: " .. count)
    assert(TrailScoutHistory.mobs["Oldest"] == nil and TrailScoutHistory.mobs["New Mob"].max == 34)
  `);
});

test("ability use: casts of the player and the pet are counted by name, with the fights", () => {
  withAddon(ONE_ITEM, LOGIN + `
    login()
    STUB.spellNames[3044], STUB.spellNames[2649] = "Arcane Shot", "Growl"
    STUB.fire("PLAYER_REGEN_DISABLED")
    STUB.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "Cast-1", 3044)
    STUB.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "Cast-2", 3044)
    STUB.fire("UNIT_SPELLCAST_SUCCEEDED", "pet", "Cast-3", 2649)
    STUB.fire("UNIT_SPELLCAST_SUCCEEDED", "target", "Cast-4", 3044)  -- someone else's cast
    STUB.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "Cast-5", 99999)  -- a spell with no name
    local casts = TrailScoutHistory.casts
    assert(casts.fights == 1 and type(casts.since) == "string", "fights: " .. tostring(casts.fights))
    assert(casts.player["Arcane Shot"].n == 2 and casts.player["Arcane Shot"].id == 3044)
    assert(casts.pet["Growl"].n == 1)
    local names = 0
    for _ in pairs(casts.player) do names = names + 1 end
    assert(names == 1, "player abilities: " .. names)
    SlashCmdList["TRAILSCOUT"]("")
    assert(TrailScoutDB.casts.player["Arcane Shot"].n == 2, "casts missing from the snapshot")
  `);
});

test("addon load: two samples 30 seconds apart rank the loaded addons and go to the copy box", () => {
  withAddon(ONE_ITEM, LOGIN + `
    login()
    local names = { "Details", "TomTom", "Sleeper" }
    STUB.addonMem = { Details = 10240, TomTom = 2048, Sleeper = 99999 }
    function GetNumAddOns() return #names end
    function GetAddOnInfo(i) return names[i], names[i] end
    function IsAddOnLoaded(i) return names[i] ~= "Sleeper" end
    function UpdateAddOnMemoryUsage() end
    function GetAddOnMemoryUsage(name) return STUB.addonMem[name] end
    function GetFramerate() return 41.4 end
    function GetNetStats() return 0, 0, 30, 45 end
    STUB.clearChat()
    SlashCmdList["TRAILSCOUT"]("addons load")
    SlashCmdList["TRAILSCOUT"]("addons load")  -- a second run while measuring does nothing
    STUB.addonMem.Details = 10240 + 3000
    STUB.addonMem.TomTom = 2048 + 30
    STUB.advance(31)
    local report = TrailScoutHistory.addonLoad
    assert(report and report.by == "grow", "no report, or sorted by " .. tostring(report and report.by))
    assert(report.loaded == 2 and #report.addons == 2, "loaded: " .. tostring(report.loaded))
    assert(report.addons[1].name == "Details" and report.addons[1].grow > 90, "first: " .. report.addons[1].name)
    assert(report.fps == 41 and report.world == 45, "fps " .. tostring(report.fps))
    assert(STUB.said("Details: 12.9 MB"), "report line not printed")
    assert(STUB.said("scriptProfile"), "no hint about CPU profiling")

    -- With script profiling on, CPU time decides the order.
    function GetCVar(name) return name == "scriptProfile" and "1" or nil end
    function UpdateAddOnCPUUsage() end
    STUB.addonCpu = { Details = 100, TomTom = 100 }
    function GetAddOnCPUUsage(name) return STUB.addonCpu[name] end
    SlashCmdList["TRAILSCOUT"]("addons load")
    STUB.addonCpu.TomTom = 100 + 900
    STUB.advance(31)
    report = TrailScoutHistory.addonLoad
    assert(report.by == "cpu" and report.addons[1].name == "TomTom", "cpu order: " .. report.addons[1].name)
    SlashCmdList["TRAILSCOUT"]("")
    assert(TrailScoutDB.addonLoad.by == "cpu", "report missing from the snapshot")
  `);
});

// Client functions the addon load report reads; STUB.addonNames / addonMem drive them.
const ADDON_API = `
  STUB.addonNames = { "Details", "TomTom" }
  STUB.addonMem = { Details = 10240, TomTom = 2048 }
  STUB.notLoaded = {}
  function GetNumAddOns() return #STUB.addonNames end
  function GetAddOnInfo(i) return STUB.addonNames[i], STUB.addonNames[i] end
  function IsAddOnLoaded(i) return not STUB.notLoaded[STUB.addonNames[i]] end
  function UpdateAddOnMemoryUsage() end
  function GetAddOnMemoryUsage(name) return STUB.addonMem[name] end
  function GetFramerate() return 41.4 end
  function GetNetStats() return 0, 0, 30, 45 end
`;

test("addon load: the report is in Spanish on an esMX client, in chat and in the copy box", () => {
  withAddon(ONE_ITEM + ADDON_API + `STUB.locale = "esMX"`, LOGIN + `
    login()
    STUB.clearChat()
    slash("addons carga")
    assert(STUB.said("midiendo la carga de addons durante 30 segundos"), "start message not in Spanish")
    slash("addons load")
    assert(STUB.said("ya está midiendo"), "a second run must say it is already measuring")
    -- It allocates 600 KB and the collector takes it all back before the end: still 600 KB.
    STUB.addonMem.Details = 10240 + 600
    STUB.advance(10)
    STUB.addonMem.Details = 10240
    STUB.advance(21)
    assert(STUB.said("carga de addons en 30 s: 2 addons, 12.0 MB, 41 fps, ordenados por memoria reservada."), "header not in Spanish")
    assert(STUB.said("1. Details: 10.0 MB, 20.0 KB/s"), "first line")
    assert(STUB.said("2. TomTom: 2.0 MB, 0.0 KB/s"), "second line")
    assert(STUB.said("/console scriptProfile 1"), "CPU hint missing")
    -- The report opens in the copy box by itself; the link opens it again.
    assert(TrailScoutCopyFrame and TrailScoutCopyFrame.shown, "the copy box must open with the report")
    TrailScoutCopyFrame:Hide()
    assert(STUB.said("reporte completo, listo para pegárselo a alguien:") and STUB.said("|Haddon:TrailScout:load|h[Copiar el reporte]|h"), "link line")
    STUB.clickLink("addon:TrailScout:load")
    assert(TrailScoutCopyFrame.shown, "the link opens the copy box")
    local text = TrailScoutCopyFrame.box.text
    assert(text:find("carga de addons en 30 s", 1, true) and text:find(" | 2. TomTom: 2.0 MB", 1, true), "copy box: " .. text)
    assert(text:find("^TrailScout %d%d%d%d%-%d%d%-%d%d %d%d:%d%d "), "the pasted report says when it was measured")
    assert(not text:find(string.char(10), 1, true), "the copy box is one line")
    assert(TrailScoutCopyFrame.info.text:find("Reporte de carga de addons (" .. #text .. " caracteres)", 1, true), TrailScoutCopyFrame.info.text)
    -- Once it finished, it can be run again.
    STUB.clearChat()
    slash("addons load")
    assert(STUB.said("midiendo la carga"), "it must start again after a report")
  `);
});

test("addon load: the client's own profiler sorts by time per frame and needs no CVar", () => {
  withAddon(ONE_ITEM + ADDON_API, LOGIN + `
    login()
    Enum = Enum or {}
    Enum.AddOnProfilerMetric = { RecentAverageTime = 1, PeakTime = 4 }
    local times = { Details = { [1] = 0.25, [4] = 8 }, TomTom = { [1] = 1.5, [4] = 30.26 } }
    C_AddOnProfiler = { GetAddOnMetric = function(name, kind) return times[name][kind] end }
    STUB.clearChat()
    slash("addons load")
    STUB.addonMem.Details = 10240 + 9000  -- grows fast, but TomTom takes more time per frame
    STUB.advance(31)
    local report = TrailScoutHistory.addonLoad
    assert(report.by == "frame" and report.addons[1].name == "TomTom", "order: " .. report.by .. " " .. report.addons[1].name)
    assert(report.addons[1].frame == 1.5 and report.addons[1].peak == 30.3, "frame " .. tostring(report.addons[1].frame))
    assert(report.addons[1].cpu == nil, "no CPU number without scriptProfile")
    assert(STUB.said("1. TomTom: 2.0 MB, 0.0 KB/s, 1.50 ms/frame, peak 30.3 ms"), "line with the profiler numbers")
    assert(STUB.said("sorted by time per frame"), "header")
    assert(not STUB.said("scriptProfile"), "no CVar hint when the client already measures time")
  `);
});

test("addon load: many addons, memory given back and one loaded halfway are all handled", () => {
  withAddon(ONE_ITEM + ADDON_API, LOGIN + `
    login()
    for i = 1, 60 do
      STUB.addonNames[#STUB.addonNames + 1] = "Extra" .. i
      STUB.addonMem["Extra" .. i] = 100 + i
    end
    STUB.addonNames[#STUB.addonNames + 1] = "OnDemand"
    STUB.addonMem.OnDemand = 4096
    STUB.notLoaded.OnDemand = true
    STUB.notLoaded.Extra60 = true
    STUB.clearChat()
    slash("addons load")
    STUB.addonMem.Details = 10240 - 5000  -- the garbage collector ran
    STUB.addonMem.Extra7 = 107 + 300
    STUB.notLoaded.OnDemand = nil          -- loaded while measuring
    STUB.advance(31)
    local report = TrailScoutHistory.addonLoad
    assert(report.loaded == 62, "loaded: " .. report.loaded)
    assert(#report.addons == 40, "kept: " .. #report.addons)
    assert(report.addons[1].name == "Extra7" and report.addons[1].grow == 10, "first: " .. report.addons[1].name)
    local byName = {}
    for i, row in ipairs(report.addons) do byName[row.name] = i end
    assert(report.addons[byName.OnDemand].grow == 0, "an addon with no first sample has no growth")
    assert(report.addons[byName.OnDemand].mem == 4096)
    assert(report.addons[byName.Details].grow == 0 and report.addons[byName.Details].mem == 5240, "memory given back is not negative growth")
    assert(not byName.Extra60, "an addon that is not loaded is not measured")
    local printed = 0
    for _, line in ipairs(STUB.chat) do if line:find("KB/s", 1, true) then printed = printed + 1 end end
    assert(printed == 8, "chat lines: " .. printed)
    -- The report opens in the copy box by itself when the measuring ends.
    assert(TrailScoutCopyFrame and TrailScoutCopyFrame.shown, "the copy box must open with the report")
    local _, inBox = TrailScoutCopyFrame.box.text:gsub("KB/s", "")
    assert(inBox == 40, "copy box lines: " .. inBox)
    TrailScoutCopyFrame:Hide()
    slash("addons copy")
    assert(TrailScoutCopyFrame.shown, "/scout addons copy opens it again")
    -- In a fight the box would take the keys of the player's abilities: it waits.
    TrailScoutCopyFrame:Hide()
    STUB.inCombat = true
    slash("addons load")
    STUB.advance(35)
    assert(not TrailScoutCopyFrame.shown, "the copy box must not open during a fight")
    STUB.inCombat = false
    STUB.advance(3)
    assert(TrailScoutCopyFrame.shown, "the copy box must open once the fight is over")
    -- The report survives into the snapshot as plain data.
    slash("")
    assert(#TrailScoutDB.addonLoad.addons == 40 and TrailScoutDB.addonLoad.memory > 0)
  `);
});

test("the snapshot says what it cost to build, heaviest sections first", () => {
  withAddon(ONE_ITEM + `
    -- Every reading is 10 KB above the last, so each section "allocates" 10 KB.
    STUB.kb = 0
    function collectgarbage(what) STUB.kb = STUB.kb + 10 return STUB.kb end
    function debugprofilestop() return STUB.kb / 4 end
  `, LOGIN + `
    login()
    local cost = TrailScoutDB.buildCost
    assert(type(cost) == "table" and cost.kb > 100 and cost.ms > 0, "no build cost in the snapshot")
    assert(#cost.top == 8 and cost.top[1].key and cost.top[1].kb == 10 and cost.top[1].ms == 2.5, "top sections")
    collectgarbage = function() error("not allowed here") end
    slash("")
    assert(TrailScoutDB.buildCost.kb == 0 and TrailScoutDB.level == 30, "a client without the call still builds the snapshot")
  `);
});

test("the snapshot says where the addon's memory goes, by event and timer", () => {
  withAddon(ONE_ITEM + `
    STUB.kb = 0
    function collectgarbage(what) STUB.kb = STUB.kb + 10 return STUB.kb end
  `, LOGIN + `
    login()
    for _ = 1, 5 do STUB.fire("QUEST_LOG_UPDATE") end
    STUB.advance(60)
    slash("")
    local cost = TrailScoutDB.selfCost
    assert(type(cost) == "table" and cost.seconds >= 60 and cost.kbPerSecond > 0, "no self cost in the snapshot")
    local byKey = {}
    for _, row in ipairs(cost.top) do byKey[row.key] = row end
    assert(byKey.QUEST_LOG_UPDATE and byKey.QUEST_LOG_UPDATE.n == 5, "events are booked by name")
    assert(byKey["timer: combat"] and byKey["timer: combat"].n >= 60, "the one-second timer is booked")
    assert(byKey["timer: snapshot and macro"], "the snapshot timer is booked")
    assert(#cost.top <= 12 and cost.top[1].kb >= cost.top[2].kb, "heaviest first")
  `);
});

test("upkeep alerts: an event that never stops asks for one check every five seconds, not one a second", () => {
  withAddon(ONE_ITEM + `
    STUB.kb = 0
    function collectgarbage(what) STUB.kb = STUB.kb + 10 return STUB.kb end
  `, LOGIN + `
    login()
    for _ = 1, 60 do          -- a hunter's pet reports its happiness about once a second
      STUB.fire("UNIT_HAPPINESS", "pet")
      STUB.advance(1)
    end
    slash("")
    local checks
    for _, row in ipairs(TrailScoutDB.selfCost.top) do if row.key == "alerts" then checks = row.n end end
    assert(checks and checks >= 11 and checks <= 15, "alert checks in a minute: " .. tostring(checks))
  `);
});

// A spellbook as the Forever client serves it: one line per rank, passives flagged.
const SPELLBOOK = `
  local book = {
    { name = "General", spells = { { "Attack", "" }, { "Dodge", "Passive", true } } },
    { name = "Marksmanship", spells = { { "Arcane Shot", "Rank 1" }, { "Arcane Shot", "Rank 2" }, { "Arcane Shot", "Rank 5" },
                                        { "Auto Shot", "" }, { "Serpent Sting", "Rank 4" }, { "Serpent Sting", "Rank 3" },
                                        { "Aspect", "", nil, true } } },  -- a menu of spells: no spell id
  }
  local flat, lines = {}, {}
  for _, tab in ipairs(book) do
    lines[#lines + 1] = { name = tab.name, itemIndexOffset = #flat, numSpellBookItems = #tab.spells }
    for _, spell in ipairs(tab.spells) do
      flat[#flat + 1] = { name = spell[1], subName = spell[2], isPassive = spell[3], spellID = not spell[4] and 1000 + #flat or nil }
    end
  end
  C_SpellBook = {
    GetNumSpellBookSkillLines = function() return #lines end,
    GetSpellBookSkillLineInfo = function(i) return lines[i] end,
    GetSpellBookItemInfo = function(j) return flat[j] end,
  }
  function GetProfessions() return 1, 2 end
  function GetProfessionInfo(i) if i == 1 then return "Skinning", nil, 252, 300 end return "Cooking", nil, 78, 150 end
`;

test("/scout abilities: each ability once with its highest rank, then the skills with their level", () => {
  withAddon(ONE_ITEM + SPELLBOOK, LOGIN + `
    login()
    STUB.clearChat()
    slash("abilities")
    assert(STUB.said("abilities you know, with the highest rank learned:"), "header")
    assert(STUB.said("General|r: Attack"), "a tab with one ability; the passive is left out")
    assert(not STUB.said("Dodge"), "passives are not abilities to press")
    assert(STUB.said("Marksmanship|r: Arcane Shot 5, Auto Shot, Serpent Sting 4"), table.concat(STUB.chat, " / "))
    assert(STUB.said("Skills|r: Skinning 252/300, Cooking 78/150"), table.concat(STUB.chat, " / "))
    assert(#STUB.chat == 4, "four lines, got " .. #STUB.chat)

    -- A question about abilities brings the list into the summary; any other does not.
    slash("which abilities should I use?")
    local text = TrailScoutCopyFrame.box.text
    assert(text:find("abilities (highest rank learned): Attack, Arcane Shot 5, Auto Shot, Serpent Sting 4", 1, true), text)
    slash("what do I sell?")
    assert(not TrailScoutCopyFrame.box.text:find("highest rank learned", 1, true), "listed without being asked")
  `);
  withAddon(ONE_ITEM + SPELLBOOK + `STUB.locale = "esMX"`, LOGIN + `
    login()
    STUB.clearChat()
    slash("habilidades")
    assert(STUB.said("habilidades que conoces, con el rango más alto aprendido:"), "Spanish header")
    assert(STUB.said("Profesiones|r: Skinning 252/300"), "Spanish skills label")
    slash("que rango tengo de cada hechizo")
    assert(TrailScoutCopyFrame.box.text:find("habilidades (rango más alto aprendido): Attack", 1, true), "Spanish summary line")
  `);
  withAddon(ONE_ITEM, LOGIN + `
    login()
    STUB.clearChat()
    slash("abilities")
    assert(STUB.said("the spellbook is not loaded yet"), "message with an empty spellbook")
  `);
});

test("Tools page: every button answers in a box that can be selected and copied", () => {
  withAddon(ONE_ITEM + SPELLBOOK + ADDON_API, LOGIN + `
    login()
    slash("config")
    local frame = TrailScoutOptionsFrame
    STUB.click(frame.tabs.tools)
    assert(frame.pages.tools.shown and not frame.pages.settings.shown, "the Tools page did not open")
    assert(frame.tabs.tools.current and not frame.tabs.start.current, "the current tab is marked")
    -- Opening the page already shows what the character knows, as plain text to copy.
    local box = frame.toolsBox
    local text = box.text
    assert(text:find("abilities you know, with the highest rank learned:", 1, true), "header: " .. tostring(text))
    assert(text:find("Marksmanship: Arcane Shot 5, Auto Shot, Serpent Sting 4", 1, true), text)
    assert(text:find("Skills: Skinning 252/300, Cooking 78/150", 1, true), "skills in the window")
    assert(not text:find("|c", 1, true) and not text:find("|r", 1, true), "colour codes left in the text to copy")

    -- A key typed over the selection does not wipe it.
    STUB.click(frame.toolsSelect)
    box.text = "w"
    box.scripts.OnTextChanged(box, true)
    assert(box.text == text, "the result must come back")

    local byText = {}
    for _, b in ipairs(frame.toolButtons) do
      byText[b.text] = b
      assert(type(b.tip) == "string" and #b.tip > 20, "every button says what it does: " .. tostring(b.text))
    end
    assert(#frame.toolButtons == 11, "buttons: " .. #frame.toolButtons)
    -- Laid out from the list: the four addon tools and the four macro tools each wrap onto a
    -- second row, the result box starts under the last row, and no two buttons share a place.
    assert(frame.toolRows == 6, "rows: " .. tostring(frame.toolRows))
    -- The macro's attack and its automatic update have a button each, like their commands.
    assert(byText["Macro attack on/off"] and byText["Stop the macro"], "no macro switches")
    STUB.click(byText["Macro attack on/off"])
    assert(TrailScoutHistory.settings.macroAttack == false, "attack not switched off")
    STUB.click(byText["Macro attack on/off"])
    assert(TrailScoutHistory.settings.macroAttack == true, "attack not switched back on")
    STUB.click(byText["Stop the macro"])
    assert(TrailScoutHistory.settings.macroAuto == false, "the macro was not stopped")
    local places = {}
    for _, b in ipairs(frame.toolButtons) do
      local _, bx, by = b:GetPoint()  -- SetPoint(point, x, y): the stub keeps x and y next
      local key = bx .. "," .. by
      assert(not places[key], "two buttons at " .. key)
      assert(bx + 144 <= 568, b.text .. " runs past the page: " .. bx)
      places[key] = true
    end
    local _, ex, ey = byText["Addon errors"]:GetPoint()
    assert(ex == 118 and ey == -60, "the fourth addon tool starts the next row: " .. ex .. "," .. ey)
    local _, _, selectY = frame.toolsSelect:GetPoint()
    assert(selectY == -188, "the result controls sit under the last row: " .. selectY)
    STUB.click(byText["Addon errors"])
    assert(box.text == "no addon errors this session.", box.text)
    STUB.click(byText["Last addon report"])
    assert(box.text == "no addon load report yet: type /scout addons load.", box.text)
    STUB.click(byText["Measure addon load"])
    assert(box.text:find("measuring addon load for 30 seconds", 1, true), box.text)
    STUB.addonMem.Details = 10240 + 600
    STUB.advance(31)
    -- The report shows up by itself when the measurement ends, one addon per line.
    text = box.text
    assert(text:find("addon load over 30 s: 2 addons", 1, true) and text:find("1. Details: 10.6 MB, 20.0 KB/s", 1, true), text)
    assert(text:find(string.char(10) .. "2. TomTom", 1, true), "one addon per line")
    -- A command that used to answer only in chat is shown here too (and still printed).
    STUB.clearChat()
    STUB.click(byText["Check my addons"])
    assert(box.text:find("2 addons loaded (of 2 installed).", 1, true), box.text)
    assert(STUB.said("2 addons loaded (of 2 installed)."), "still printed in chat")
    STUB.click(byText["My abilities"])
    assert(box.text:find("Arcane Shot 5", 1, true), "back to the abilities")
    -- Nothing is collected once the button is done.
    STUB.clearChat()
    slash("addons")
    assert(box.text:find("Arcane Shot 5", 1, true), "a later command must not change the box")

    -- Tabs in the order they are used, each with a line of help; the settings buttons too.
    for _, name in ipairs({ "start", "route", "quests", "tools", "settings", "help" }) do
      assert(type(frame.tabs[name].tip) == "string", "tab without help: " .. name)
    end
    assert(frame.tabs.start.point[1] == "TOPLEFT" and frame.tabs.route.point[2] == frame.tabs.start
      and frame.tabs.quests.point[2] == frame.tabs.route and frame.tabs.tools.point[2] == frame.tabs.quests and frame.tabs.help.point[2] == frame.tabs.settings, "tab order")
    assert(frame.actions[1].tip and frame.actions[4].tip, "settings buttons say what they do")
    STUB.click(frame.tabs.help)
    assert(frame.tabs.help.current and not frame.tabs.tools.current)
  `);
  withAddon(ONE_ITEM + SPELLBOOK + `STUB.locale = "esMX"`, LOGIN + `
    login()
    slash("config")
    local frame = TrailScoutOptionsFrame
    assert(frame.tabs.tools.text == "Herramientas" and frame.toolButtons[1].text == "Mis habilidades")
    assert(frame.toolButtons[1].tip:find("Igual que /scout abilities", 1, true), "Spanish tooltip")
    assert(frame.toolsSelect.text == "Seleccionar todo")
    STUB.click(frame.tabs.tools)
    assert(frame.toolsBox.text:find("habilidades que conoces", 1, true), "Spanish text in the window")
  `);
});

test("addon errors: counted per addon with the first message, and still shown by the game", () => {
  withAddon(ONE_ITEM + ADDON_API, LOGIN + `
    login()
    STUB.clearChat()
    slash("addons errors")
    assert(STUB.said("no addon errors this session."), "nothing raised yet")

    -- The same error over and over, as a broken OnUpdate does, and a second kind once.
    for _ = 1, 340 do STUB.raise("Interface/AddOns/Details/core/parser.lua:120: attempt to index field 'actor' (a nil value)") end
    local bs = string.char(92)  -- a Windows path, with backslashes
    STUB.raise("Interface" .. bs .. "AddOns" .. bs .. "Details" .. bs .. "frames" .. bs .. "window.lua:8: bad argument #1 to 'pairs'")
    STUB.raise("|cffff0000Interface/AddOns/TomTom/TomTom.lua:55: attempt to call a nil value|r")
    STUB.raise("Interface/FrameXML/ChatFrame.lua:1: something of the game itself")
    STUB.raise("an error with no file in it")
    STUB.fire("ADDON_ACTION_BLOCKED", "Bartender4", "CastSpellByName()")

    local book = TrailScoutHistory.luaErrors
    assert(book.total == 345, "total: " .. tostring(book.total))
    assert(book.addons.Details.n == 341 and book.addons.Details.kinds == 2, "Details: " .. tostring(book.addons.Details.n))
    assert(book.addons.Details.first:find("parser.lua:120", 1, true), "the first message is kept")
    assert(book.addons.TomTom.n == 1 and not book.addons.TomTom.first:find("|c", 1, true), "colour codes are stripped")
    assert(book.addons.Blizzard.n == 1 and book.addons["?"].n == 1, "errors with no addon path")
    assert(book.addons.Bartender4.n == 1 and book.addons.Bartender4.first == "blocked action: CastSpellByName()", "blocked action")
    -- Nothing is swallowed: the client's own handler got every error.
    assert(#STUB.shownErrors == 344, "errors passed on: " .. #STUB.shownErrors)

    STUB.clearChat()
    slash("addons errors")
    assert(STUB.said("addon errors this session, most first:"), "header")
    assert(STUB.chat[2]:find("Details: 341 errors (2 different). First: Interface/AddOns/Details/core/parser.lua:120", 1, true), STUB.chat[2])

    -- The load report shows them beside what the addon costs, and the snapshot keeps them.
    slash("addons load")
    STUB.advance(31)
    assert(STUB.said("341 errors"), "errors missing from the load report")
    slash("")
    assert(TrailScoutDB.luaErrors.addons.Details.n == 341, "errors missing from the snapshot")

    -- An error while recording does not loop, and a broken message is still counted.
    STUB.raise(nil)
    assert(TrailScoutHistory.luaErrors.total == 346)
  `);
  withAddon(ONE_ITEM + `STUB.locale = "esMX"`, LOGIN + `
    login()
    STUB.raise("Interface/AddOns/Details/core.lua:1: boom")
    STUB.clearChat()
    slash("addons errores")
    assert(STUB.said("errores de addons en esta sesión, de más a menos:"), "Spanish header")
    assert(STUB.said("Details: 1 errores (1 distintos). El primero: Interface/AddOns/Details/core.lua:1: boom"), STUB.chat[2])
  `);
});

test("addon errors: one raised before login is counted, and a flood of different messages stays honest", () => {
  withAddon(ONE_ITEM, LOGIN + `
    -- An addon that fails while its files load, before any character is in the world.
    STUB.raise("Interface/AddOns/Early/init.lua:3: attempt to call global 'Missing' (a nil value)")
    login()
    assert(TrailScoutHistory.luaErrors.addons.Early.n == 1, "an error before login was lost")

    -- 400 different messages from one addon: only 300 are remembered. A repeat of a
    -- forgotten one is another error, not another kind.
    for i = 1, 400 do STUB.raise("Interface/AddOns/Noisy/a.lua:1: value " .. i) end
    for _ = 1, 50 do STUB.raise("Interface/AddOns/Noisy/a.lua:1: value 400") end
    local noisy = TrailScoutHistory.luaErrors.addons.Noisy
    assert(noisy.n == 450, "count: " .. noisy.n)
    assert(noisy.kinds == 299, "kinds must stop at what is remembered (300 with Early's): " .. noisy.kinds)

    -- More addons than the book holds: the rest share one line and nothing grows past the cap.
    for i = 1, 60 do STUB.raise("Interface/AddOns/Addon" .. i .. "/x.lua:1: boom") end
    local owners = 0
    for _ in pairs(TrailScoutHistory.luaErrors.addons) do owners = owners + 1 end
    assert(owners == 40, "owners: " .. owners)
    assert(TrailScoutHistory.luaErrors.addons["?"].n >= 20, "the overflow goes under ?")
    slash("")
    assert(TrailScoutDB.luaErrorSource == "handler", "source: " .. tostring(TrailScoutDB.luaErrorSource))
  `);
});

test("addon errors: BugGrabber without callbacks means no count, and the list says so", () => {
  withAddon(ONE_ITEM + `BugGrabber = {}`, LOGIN + `
    local before = geterrorhandler()
    login()
    assert(geterrorhandler() == before, "the handler must not be wrapped next to BugGrabber")
    STUB.clearChat()
    slash("addons errors")
    assert(STUB.said("errors cannot be counted here"), "it must not claim there were no errors")
    assert(not STUB.said("no addon errors this session."))
  `);
});

test("addon errors: with BugGrabber installed its list is read and the handler is left alone", () => {
  withAddon(ONE_ITEM + `
    local listeners = {}
    BugGrabber = { RegisterCallback = function(owner, event, fn) listeners[event] = fn end }
    STUB.bug = function(message) listeners["BugGrabber_BugGrabbed"]("BugGrabber_BugGrabbed", { message = message }) end
  `, LOGIN + `
    local before = geterrorhandler()
    login()
    assert(geterrorhandler() == before, "the error handler must not be replaced next to BugGrabber")
    STUB.bug("Interface/AddOns/Questie/Modules/Tracker.lua:9: attempt to compare nil with number")
    assert(TrailScoutHistory.luaErrors.addons.Questie.n == 1, "BugGrabber's error was not counted")
    -- BugGrabber reports a blocked action as an error of its own: it is not counted twice.
    STUB.fire("ADDON_ACTION_BLOCKED", "Bartender4", "CastSpellByName()")
    assert(TrailScoutHistory.luaErrors.addons.Bartender4 == nil and TrailScoutHistory.luaErrors.total == 1, "counted twice")
  `);
});

test("the copy box keeps its text: a key typed over the selection does not erase it", () => {
  withAddon(ONE_ITEM + ADDON_API, LOGIN + `
    login()
    slash("what now?")
    local box = TrailScoutCopyFrame.box
    local summary = box.text
    assert(#summary > 50, "summary expected")
    box.text = "w"                        -- the player was walking: the key replaced the selection
    box.scripts.OnTextChanged(box, true)
    assert(box.text == summary and box.cursor == 0, "the summary must come back")
    box.text = ""                         -- backspace
    box.scripts.OnTextChanged(box, true)
    assert(box.text == summary, "the summary must come back after deleting it")
    box.scripts.OnTextChanged(box, false)  -- the addon's own SetText is left alone
    assert(box.text == summary)

    -- A report from an earlier session can still be copied; with none, it says how to get one.
    STUB.clearChat()
    slash("addons copy")
    assert(STUB.said("no addon load report yet: type /scout addons load."), "hint without a report")
    assert(box.text == summary, "nothing new in the box")
    TrailScoutHistory.addonLoad = { at = "2026-11-30 12:00", seconds = 30, by = "grow", loaded = 1, memory = 2048, fps = 60,
                                    addons = { { name = "TomTom", mem = 2048, grow = 1.5 } } }
    slash("addons copiar")
    assert(box.text == "TrailScout 2026-11-30 12:00 addon load over 30 s: 1 addons, 2.0 MB, 60 fps, sorted by memory allocated. | 1. TomTom: 2.0 MB, 1.5 KB/s", box.text)
    box.text = "x"
    box.scripts.OnTextChanged(box, true)
    assert(box.text:find("1. TomTom", 1, true), "the report comes back too")
  `);
});

test("addon load: a client with no addon memory API or no timers does not break", () => {
  withAddon(ONE_ITEM, LOGIN + `
    login()
    STUB.clearChat()
    slash("addons load")
    STUB.advance(31)
    local report = TrailScoutHistory.addonLoad
    assert(report and report.loaded == 0 and #report.addons == 0, "empty report expected")
    assert(STUB.said("0 addons, 0.0 MB, 0 fps"), "header for an empty report")
    TrailScoutHistory.addonLoad = nil
    C_Timer.After = nil
    slash("addons load")
    assert(STUB.said("no timers"), "no message without timers")
    assert(TrailScoutHistory.addonLoad == nil)
  `);
});

test("/scout addons: still lists the loaded addons that do the same job", () => {
  withAddon(ONE_ITEM + ADDON_API + `
    STUB.addonNames = { "Bagnon", "Baganator", "Details", "Details_Streamer", "AdiBags" }
    STUB.notLoaded.AdiBags = true
  `, LOGIN + `
    login()
    STUB.clearChat()
    slash("addons")
    assert(STUB.said("4 addons loaded (of 5 installed)."), "count line")
    assert(STUB.said("Bagnon, Baganator"), "the two bag addons")
    assert(not STUB.said("Damage meters"), "a plugin is not a second damage meter")
    assert(not STUB.said("measuring"), "plain /scout addons must not start a measurement")
    slash("")
    assert(#TrailScoutDB.addons.loaded == 4 and TrailScoutDB.addons.total == 5)
  `);
});

test("pet food: a vendor that sells what the pet eats warns when the bags are short of it", () => {
  withAddon(`
    local haunch = STUB.item({ id = 2287, name = "Haunch of Meat", type = "Consumable" })
    STUB.ham = STUB.item({ id = 4599, name = "Cured Ham Steak", type = "Consumable" })
    STUB.bread = STUB.item({ id = 4601, name = "Soft Banana Bread", type = "Consumable" })
    STUB.bags[0] = { size = 16, [1] = { haunch, 6 } }
    STUB.pet = { name = "Copito", level = 34, happiness = 3, foods = { "Meat", "Fish" } }
  `, LOGIN + `
    login()
    STUB.clearChat()
    STUB.merchant = { { STUB.bread, 2000 } }
    STUB.fire("MERCHANT_SHOW")
    assert(not STUB.said("Pet food"), "warned at a vendor with nothing the pet eats")

    STUB.merchant = { { STUB.bread, 2000 }, { STUB.ham, 800 }, { STUB.items[STUB.bags[0][1][1]].link, 100 } }
    STUB.fire("MERCHANT_SHOW")
    assert(STUB.said("Pet food is low (6 left): this vendor sells Cured Ham Steak."), "no pet food warning")

    -- Enough food in the bags: nothing to say. Neither with the pet switch off.
    STUB.advance(600)
    STUB.clearChat()
    STUB.bags[0][1][2] = 20
    STUB.fire("MERCHANT_SHOW")
    assert(not STUB.said("Pet food"), "warned with a full stack")
    STUB.bags[0][1][2] = 3
    TrailScoutHistory.settings = { alert_pet = false }
    STUB.fire("MERCHANT_SHOW")
    assert(not STUB.said("Pet food"), "warned with the pet reminders switched off")
  `);
});

test("quest log almost full: warned once, naming the gray quests that are not finished", () => {
  withAddon(ONE_ITEM + `
    STUB.player.level = 34
    for i = 1, 36 do STUB.quests[i] = { id = 100 + i, title = "Quest " .. i, level = 33 } end
    STUB.quests[5] = { id = 6442, title = "Naga at the Zoram Strand", level = 19 }
    STUB.quests[9] = { id = 25, title = "Stonetalon Standstill", level = 25 }
    STUB.quests[12] = { id = 1150, title = "Test of Endurance", level = 20, complete = true }
    STUB.quests[14] = { id = 5088, title = "Arikara", level = 28 }  -- green at 34, not gray
  `, LOGIN + `
    login()
    assert(not STUB.said("Quest log almost full"), "warned with four entries free")
    STUB.quests[37] = { id = 200, title = "One more", level = 34 }
    STUB.fire("BAG_UPDATE_DELAYED")
    STUB.advance(6)
    assert(STUB.said("Quest log almost full (37/40). Low-level quests you could drop: Naga at the Zoram Strand, Stonetalon Standstill."),
      "no quest log warning: " .. table.concat(STUB.chat, " | "))
    STUB.clearChat()
    STUB.advance(900)
    assert(not STUB.said("Quest log almost full"), "the warning repeated while the log stayed full")

    -- Dropping below the limit re-arms it; the switch silences it.
    STUB.quests[37] = nil
    STUB.advance(30)
    TrailScoutHistory.settings = { alert_quests = false }
    STUB.quests[37] = { id = 200, title = "One more", level = 34 }
    STUB.advance(30)
    assert(not STUB.said("Quest log almost full"), "warned with the switch off")
  `);
});

test("quest reward: says which choice is the upgrade, or which sells best when none is", () => {
  withAddon(ONE_ITEM + `
    STUB.equipped[6] = STUB.item({ id = 5001, name = "Beastmaster's Girdle", equipLoc = "INVTYPE_WAIST", classID = 4,
      subClassID = 2, stats = { ITEM_MOD_AGILITY_SHORT = 5, ITEM_MOD_STAMINA_SHORT = 5 } })
    STUB.belt = STUB.item({ id = 279846, name = "Mugger's Belt", equipLoc = "INVTYPE_WAIST", classID = 4, subClassID = 2,
      sell = 1916, stats = { ITEM_MOD_AGILITY_SHORT = 6, ITEM_MOD_STAMINA_SHORT = 8 } })
    STUB.ring = STUB.item({ id = 279845, name = "Solid Gold Ring", equipLoc = "INVTYPE_FINGER", classID = 4, subClassID = 0,
      sell = 10000, stats = { ITEM_MOD_SPIRIT_SHORT = 1 } })
    STUB.robe = STUB.item({ id = 5002, name = "Plain Robe", equipLoc = "INVTYPE_ROBE", classID = 4, subClassID = 1, sell = 300 })
  `, LOGIN + `
    login()
    STUB.clearChat()
    STUB.questChoices = { STUB.ring, STUB.belt }
    STUB.fire("QUEST_COMPLETE")
    assert(STUB.said("Quest reward: take") and STUB.said("Mugger's Belt") and STUB.said("upgrade, +"),
      "no reward advice: " .. table.concat(STUB.chat, " | "))
    assert(not STUB.said("sells for the most"))

    STUB.clearChat()
    STUB.equipped[11] = STUB.ring
    STUB.equipped[12] = STUB.ring
    STUB.questChoices = { STUB.robe, STUB.ring }
    STUB.fire("QUEST_COMPLETE")
    assert(STUB.said("none is an upgrade") and STUB.said("Solid Gold Ring") and STUB.said("(1g 0s 0c)"),
      "no sell advice: " .. table.concat(STUB.chat, " | "))

    -- A gain under half a point is named as a slight upgrade, not passed over.
    STUB.clearChat()
    STUB.questChoices = { STUB.robe, STUB.item({ id = 5003, name = "Sturdier Girdle", equipLoc = "INVTYPE_WAIST", classID = 4,
      subClassID = 2, sell = 5, stats = { ITEM_MOD_AGILITY_SHORT = 5, ITEM_MOD_STAMINA_SHORT = 5, ITEM_MOD_STRENGTH_SHORT = 1 } }) }
    STUB.fire("QUEST_COMPLETE")
    assert(STUB.said("Sturdier Girdle") and STUB.said("slight upgrade") and not STUB.said("none is an upgrade"),
      "no slight-upgrade advice: " .. table.concat(STUB.chat, " | "))

    -- A choice of things no vendor buys (three mount whistles): nothing to advise.
    STUB.clearChat()
    STUB.questChoices = { STUB.item({ id = 8588, name = "Whistle of the Emerald Raptor", classID = 15, subClassID = 5, sell = 0 }),
                          STUB.item({ id = 8591, name = "Whistle of the Turquoise Raptor", classID = 15, subClassID = 5, sell = 0 }) }
    STUB.fire("QUEST_COMPLETE")
    assert(#STUB.chat == 0, "advice on rewards that do not sell: " .. table.concat(STUB.chat, " | "))

    -- One reward, or advice switched off: silent.
    STUB.clearChat()
    STUB.questChoices = { STUB.belt }
    STUB.fire("QUEST_COMPLETE")
    TrailScoutHistory.settings = { lootAdvice = false }
    STUB.questChoices = { STUB.ring, STUB.belt }
    STUB.fire("QUEST_COMPLETE")
    assert(not STUB.said("Quest reward"), "advice given when it should stay silent")
  `);
});

test("/scout share: the route goes to the group as addon messages plus one chat line", () => {
  withAddon(ONE_ITEM + ROUTE, LOGIN + `
    login()
    assert(STUB.prefixes.TrailScout, "addon message prefix not registered")
    slash("share")
    assert(STUB.said("you are not in a group"), "sharing alone must say so")
    assert(#STUB.addonSent == 0 and #STUB.chatSent == 0)

    STUB.inGroup = true
    slash("share")
    STUB.advance(2)
    assert(#STUB.addonSent == 4, "messages sent: " .. #STUB.addonSent)
    assert(STUB.addonSent[1].text == "R1\\t2026-11-16 09:00:00\\t3\\tRoute: Hillsbrad" and STUB.addonSent[1].channel == "PARTY")
    assert(STUB.addonSent[3].text == "R2\\t2026-11-16 09:00:00\\t2\\t1424\\t64.4\\t61.3\\tloot\\t2. Mudsnout Blossoms", STUB.addonSent[3].text)
    assert(#STUB.chatSent == 1 and STUB.chatSent[1].channel == "PARTY")
    assert(STUB.chatSent[1].text:find('stop 1 of 3', 1, true) and STUB.chatSent[1].text:find("61.0, 20.0: 1. Tarren Mill", 1, true),
      STUB.chatSent[1].text)
    assert(STUB.said("route sent to your group (3 stops)"))

    slash("share quiet")
    STUB.advance(2)
    assert(#STUB.addonSent == 8 and #STUB.chatSent == 1, "quiet must not write in party chat")
  `);
});

test("/scout share accept: a route a party member sent is offered when whole, then walked", () => {
  withAddon(ONE_ITEM, LOGIN + `
    STUB.installTomTom()
    login()
    slash("share accept")
    assert(STUB.said("nobody has shared a route"))

    local function from(sender, text, channel) STUB.fire("CHAT_MSG_ADDON", "TrailScout", text, channel or "PARTY", sender) end
    from("Porla-Realm", "R1\\tid1\\t2\\tDalaran loop")
    from("Porla-Realm", "R2\\tid1\\t2\\t1416\\t19.2\\t88.2\\tturnin\\t2. Dalaran city")
    assert(not STUB.said("Porla shared a route"), "offered before every stop arrived")
    from("Stranger", "R2\\tid1\\t1\\t1424\\t10\\t10\\tpoi\\t1. Trap", "WHISPER")   -- not the group
    from("Other", "R2\\tid1\\t1\\t1424\\t10\\t10\\tpoi\\t1. Trap")                 -- not the sender
    from("Tester", "R1\\tid9\\t1\\tMy own echo")                                   -- myself
    from("OtherAddon", "garbage")
    assert(not STUB.said("Porla shared a route"))
    from("Porla-Realm", "R2\\tid1\\t1\\t1424\\t61\\t20\\tpoi\\t1. Tarren Mill")
    assert(STUB.said("Porla shared a route: Dalaran loop (2 stops). Type /scout share accept"), table.concat(STUB.chat, " | "))
    assert(TrailScoutHistory.importedRoute == nil, "the route was loaded without asking")
    assert(STUB.said("|Haddon:TrailScout:accept|h[Accept]|h"), "no link to accept the route")

    STUB.clickLink("addon:TrailScout:accept")
    local route = TrailScoutHistory.importedRoute
    assert(route.title == "Dalaran loop" and route.sharedBy == "Porla" and #route.points == 2)
    assert(route.points[2].m == 1416 and route.points[2].x == 19.2 and route.points[2].kind == "turnin")
    assert(STUB.said("route from Porla loaded") and STUB.arrow, "the accepted route did not start")
  `);
});

test("logged quests name the party members who have them too", () => {
  withAddon(ONE_ITEM + `
    STUB.quests = { { id = 96988, title = "Source of Power", level = 33 }, { id = 1150, title = "Test of Endurance", level = 30 } }
    STUB.inGroup = true
    STUB.units.party1 = { name = "Porla", level = 36 }
    STUB.units.party2 = { name = "Templario", level = 32 }
    STUB.partyQuests = { party1 = { [96988] = true }, party2 = { [96988] = true } }
  `, LOGIN + `
    login()
    local quests = TrailScoutDB.quests
    assert(quests[1].party and quests[1].party[1] == "Porla" and quests[1].party[2] == "Templario")
    assert(quests[2].party == nil, "a quest nobody else has must carry no list")
  `);
});

test("a shared route survives the trip: 30 stops with long accented labels, received out of order", () => {
  // The sender: a long route as the offline tools write it, Spanish labels longer than a message.
  const sent = withAddonExport(ONE_ITEM + `
    local points = {}
    for i = 1, 30 do
      points[i] = { m = 1416 + i % 3, x = 10 + i * 2.5, y = 90 - i * 2.25, kind = i % 2 == 0 and "turnin" or "poi",
        label = i .. ". Campamento de Dalaran: " .. string.rep("ñandú áéíóú ", 20) }
    end
    TrailScoutRoute = { title = "Vuelta larga: Dalaran, Faucehielo y Gol'dir", createdAt = "2026-11-24 09:00:00",
                        loop = false, points = points }
    STUB.inGroup = true
  `, LOGIN + `
    login()
    slash("share")
    STUB.advance(30)
    assert(#STUB.addonSent == 31, "messages sent: " .. #STUB.addonSent)
    local lines = {}
    for i, message in ipairs(STUB.addonSent) do lines[i] = message.text end
    EXPORT = table.concat(lines, "\\n")
  `);
  const messages = sent.split("\n");
  assert.strictEqual(messages.length, 31);
  for (const message of messages) {
    assert.ok(Buffer.byteLength(message, "utf8") <= 255, "message over 255 bytes");
    assert.ok(!Buffer.from(message, "utf8").toString("utf8").includes("�"), "a label was cut inside a letter");
  }
  // The receiver gets the header first and the stops shuffled, one of them twice.
  const [header, ...stops] = messages;
  const shuffled = stops.slice().reverse();
  shuffled.splice(5, 0, shuffled[2]);
  const lua_list = [header, ...shuffled].map((m) => "[==[" + m + "]==]").join(",\n");
  withAddon(ONE_ITEM, LOGIN + `
    STUB.installTomTom()
    login()
    for _, text in ipairs({ ${lua_list} }) do
      STUB.fire("CHAT_MSG_ADDON", "TrailScout", text, "PARTY", "Porla")
    end
    assert(STUB.said("Porla shared a route: Vuelta larga: Dalaran, Faucehielo y Gol'dir (30 stops)"), table.concat(STUB.chat, " | "))
    slash("share accept")
    local route = TrailScoutHistory.importedRoute
    assert(#route.points == 30, "stops received: " .. #route.points)
    for i, point in ipairs(route.points) do
      assert(point.m == 1416 + i % 3 and point.x == 10 + i * 2.5, "stop " .. i .. " is out of place")
      assert(math.abs(point.y - (90 - i * 2.25)) < 0.06, "stop " .. i .. " y: " .. point.y)
      assert(point.kind == (i % 2 == 0 and "turnin" or "poi"))
      assert(point.label:find("^" .. i .. "%. Campamento de Dalaran"), point.label)
    end
    -- The receiver can pass it on, and it survives a /reload (it is in the saved history).
    STUB.inGroup = true
    slash("share quiet")
    STUB.advance(30)
    assert(#STUB.addonSent == 31)
  `);
});

test("a death takes its killer from the game's death recap, even when it arrives late", () => {
  withAddon(ONE_ITEM, LOGIN + `
    STUB.installRecap()
    login()
    TrailScoutHistory.mobs = { ["Jailor Borhuin"] = { min = 37, max = 37 } }
    -- The player was shooting something else when the jailor landed the blow.
    STUB.target = { name = "Syndicate Sentry", level = 36, hostile = true }
    STUB.fire("PLAYER_DEAD")
    local death = TrailScoutHistory.deaths[1]
    assert(death.killer == "Syndicate Sentry" and death.recap == nil, "no recap yet: the target is the guess")
    STUB.recap = { id = 7, events = {
      { sourceName = "Jailor Borhuin", sourceGUID = "Creature-0-a-0-1-2427-x", spellName = "Strike", amount = 412, timestamp = os.time() },
      { sourceName = "Syndicate Sentry", sourceGUID = "Creature-0-a-0-1-2261-x", amount = 118, timestamp = os.time() },
    } }
    STUB.advance(2)
    assert(death.killer == "Jailor Borhuin" and death.killerFrom == "recap" and death.killerIsPlayer == false)
    assert(death.killerLevel == 37, "level from the mob book: " .. tostring(death.killerLevel))
    assert(#death.recap == 2 and death.recap[1].spell == "Strike" and death.recap[1].amount == 412)

    -- The next death must not reuse that recap; a fresh one by a player is marked as such.
    STUB.target = nil
    STUB.advance(60)
    STUB.fire("PLAYER_DEAD")
    STUB.advance(5)
    local second = TrailScoutHistory.deaths[2]
    assert(second.killer == nil and second.recap == nil, "an old recap was blamed for a new death")
    STUB.advance(60)
    STUB.recap = { id = 8, events = { { sourceName = "Gankerino", sourceGUID = "Player-12-ABCDEF", spellName = "Ambush", amount = 900, timestamp = os.time() } } }
    STUB.fire("PLAYER_DEAD")
    local third = TrailScoutHistory.deaths[3]
    assert(third.killer == "Gankerino" and third.killerIsPlayer == true and third.recap[1].player == true)

    -- A recap left over from before a /reload (old timestamp) is ignored.
    STUB.advance(60)
    STUB.recap = { id = 9, events = { { sourceName = "Old Wolf", amount = 50, timestamp = os.time() - 600 } } }
    STUB.fire("PLAYER_DEAD")
    STUB.advance(5)
    assert(TrailScoutHistory.deaths[4].killer == nil and TrailScoutHistory.deaths[4].recap == nil)
  `);
});

// Fires the alert check and lets its one-second delay pass.
const CHECK = `
  local function check()
    STUB.fire("BAG_UPDATE_DELAYED")
    STUB.advance(6)  -- checks are at least five seconds apart
  end
`;

test("shaman: a dropped Lightning Shield and a weapon with no imbue are called out, out of combat", () => {
  withAddon(ONE_ITEM + `
    STUB.player.class = "SHAMAN"
    STUB.spellNames[324] = "Lightning Shield"
    STUB.knownSpells = { "Lightning Shield", "Rockbiter Weapon" }
    STUB.equipped[16] = STUB.item({ id = 900, name = "Mace", equipLoc = "INVTYPE_WEAPON", classID = 2, subClassID = 4 })
    STUB.imbue = false
  `, LOGIN + CHECK + `
    STUB.inCombat = true
    login()
    assert(not STUB.said("Lightning Shield is not up") and not STUB.said("no imbue"), "class reminders fired in combat")
    STUB.inCombat = false
    check()
    assert(STUB.said("Lightning Shield is not up: cast it."), table.concat(STUB.chat, " | "))
    assert(STUB.said("Your weapon has no imbue"))

    STUB.clearChat()
    STUB.auras, STUB.imbue = { "Lightning Shield" }, true
    STUB.advance(600)
    assert(not STUB.said("Lightning Shield") and not STUB.said("no imbue"), "warned with everything up")

    STUB.auras, STUB.imbue = {}, false
    TrailScoutHistory.settings = { alert_buffs = false }
    STUB.advance(600)
    assert(not STUB.said("Lightning Shield") and not STUB.said("no imbue"), "warned with the switch off")
  `);
});

test("paladin: an aura and a blessing are each wanted; a Greater Blessing counts; unknown spells never warn", () => {
  withAddon(ONE_ITEM + `
    STUB.player.class = "PALADIN"
    STUB.spellNames = { [465] = "Devotion Aura", [7294] = "Retribution Aura", [19740] = "Blessing of Might", [20217] = "Blessing of Kings" }
    STUB.knownSpells = { "Devotion Aura", "Blessing of Might" }
  `, LOGIN + CHECK + `
    login()
    assert(STUB.said("Devotion Aura is not up") and STUB.said("Blessing of Might is not up"), table.concat(STUB.chat, " | "))
    STUB.clearChat()
    STUB.auras = { "Retribution Aura", "Greater Blessing of Might" }
    STUB.advance(600)
    assert(not STUB.said("is not up"), "another aura of the group and a greater blessing must count")
    -- A level 4 paladin knows no aura yet.
    STUB.knownSpells = {}
    STUB.advance(120)  -- the spellbook is read again at most once a minute
    STUB.auras = {}
    STUB.advance(600)
    assert(not STUB.said("is not up"), "warned about spells the character does not know")
  `);
});

test("warlock: no demon out, and more shards wanted once grouped", () => {
  withAddon(`
    STUB.player.class = "WARLOCK"
    STUB.shard = STUB.item({ id = 6265, name = "Soul Shard", type = "Miscellaneous" })
    STUB.bags[0] = { size = 16, [1] = { STUB.shard, 3 } }
  `, LOGIN + CHECK + `
    login()
    assert(STUB.said("No demon out: summon one."))
    assert(not STUB.said("Low on Soul Shard"), "three shards are enough alone")
    STUB.inGroup = true
    check()
    assert(STUB.said("Low on Soul Shard: 3 left."), table.concat(STUB.chat, " | "))
    STUB.clearChat()
    STUB.pet = { name = "Imp", level = 30, happiness = 3 }
    STUB.advance(600)
    assert(not STUB.said("No demon out"))
  `);
});

test("warrior: a tank in a group with no shield is told; bandages running low too", () => {
  withAddon(`
    STUB.player.class = "WARRIOR"
    STUB.bandage = STUB.item({ id = 3530, name = "Wool Bandage", type = "Consumable" })
    STUB.bags[0] = { size = 16, [1] = { STUB.bandage, 12 } }
    STUB.shield = STUB.item({ id = 901, name = "Round Shield", equipLoc = "INVTYPE_SHIELD", classID = 4, subClassID = 6 })
  `, LOGIN + CHECK + `
    login()
    slash("weights tank")
    STUB.inGroup = true
    check()
    assert(STUB.said("You are set as tank and have no shield equipped."), table.concat(STUB.chat, " | "))
    STUB.clearChat()
    STUB.equipped[17] = STUB.shield
    STUB.bags[0][1][2] = 3
    STUB.advance(600)
    assert(not STUB.said("no shield"), "warned with a shield on")
    assert(STUB.said("Low on Wool Bandage: 3 left."), table.concat(STUB.chat, " | "))
  `);
});

test("drinks: a mana class short of water is told at a vendor that sells it; a warrior never", () => {
  const vendor = `
    STUB.water = STUB.item({ id = 1205, name = "Melon Juice", type = "Consumable" })
    STUB.bags[0] = { size = 16, [1] = { STUB.water, 4 } }
  `;
  withAddon(vendor + `STUB.player.class = "PRIEST"`, LOGIN + `
    login()
    STUB.clearChat()
    STUB.merchant = { { STUB.water, 500 } }
    STUB.fire("MERCHANT_SHOW")
    assert(STUB.said("Drinks are low (4 left): this vendor sells Melon Juice."), table.concat(STUB.chat, " | "))
  `);
  withAddon(vendor + `STUB.player.class = "WARRIOR"`, LOGIN + `
    login()
    STUB.clearChat()
    STUB.merchant = { { STUB.water, 500 } }
    STUB.fire("MERCHANT_SHOW")
    assert(not STUB.said("Drinks are low"))
  `);
});

test("/scout ready: one line of what is short, said to the group; TrailScout members answer unseen", () => {
  withAddon(`
    local shot = STUB.item({ id = 3033, name = "Solid Shot", type = "Projectile", classID = 6 })
    local bandage = STUB.item({ id = 3530, name = "Wool Bandage", type = "Consumable" })
    STUB.bags[0] = { size = 16, [1] = { shot, 200 }, [2] = { bandage, 7 } }
    STUB.equipped[0] = shot
    STUB.durability[5] = { 40, 100 }
  `, LOGIN + `
    login()
    STUB.clearChat()
    slash("ready")
    local line = STUB.chat[#STUB.chat]
    assert(line:find("Tester: gear 40% (!), bags 14 free, ammo 200 (!), drinks 0 (!), bandages 7", 1, true), line)
    assert(not line:find("ready", 1, true), "short of things: not ready")
    assert(#STUB.chatSent == 0 and #STUB.addonSent == 0, "alone: nothing goes out")

    STUB.inGroup = true
    slash("ready")
    assert(#STUB.chatSent == 1 and STUB.chatSent[1].text:find("TrailScout: Tester: gear 40%", 1, true))
    assert(STUB.addonSent[1].text == "Q1" and STUB.addonSent[1].channel == "PARTY")

    -- Someone else asks: we answer through the addon channel, not in chat.
    STUB.fire("CHAT_MSG_ADDON", "TrailScout", "Q1", "PARTY", "Porla-Realm")
    assert(#STUB.chatSent == 1, "answered a ready check in party chat")
    assert(STUB.addonSent[2].text:find("^Q2\tTester: gear 40%%"), STUB.addonSent[2].text)
    -- And their answer to ours is shown.
    STUB.clearChat()
    STUB.fire("CHAT_MSG_ADDON", "TrailScout", "Q2\tPorla: gear 95%, bags 20 free, bandages 12 - ready", "PARTY", "Porla-Realm")
    assert(STUB.said("Porla: gear 95%, bags 20 free, bandages 12 - ready"))
  `);
});

// A chain of three: 100 -> 101 -> 102, each started by its own NPC.
const PREREQ_CHAIN = `
  STUB.installQuestie()
  STUB.zoneMaps[1267] = { 3000, 2000 }
  STUB.questie.npcs[7001] = { name = "First Giver", zone = 267, x = 20.5, y = 30.5, dist = 100 }
  STUB.questie.npcs[7002] = { name = "Second Giver", zone = 267, x = 40.5, y = 50.5, dist = 100 }
  STUB.questie.npcs[7003] = { name = "Third Giver", zone = 267, x = 60.5, y = 70.5, dist = 100 }
  STUB.questie.quests[100] = { name = "Chain One", startedBy = { { 7001 } } }
  STUB.questie.quests[101] = { name = "Chain Two", startedBy = { { 7002 } }, preQuestSingle = { 100 } }
  STUB.questie.quests[102] = { name = "Chain Three", startedBy = { { 7003 } }, preQuestSingle = { 101 } }
`;

test("quest share blocked by a prerequisite: the sharer sees the chain, the member where to start", () => {
  withAddon(ONE_ITEM + PREREQ_CHAIN, LOGIN + `
    login()
    STUB.inGroup = true
    STUB.clearChat()
    -- We share 102; the game says Porla lacks an earlier quest.
    STUB.selectedQuest = 102
    QuestLogPushQuest()
    STUB.fire("CHAT_MSG_SYSTEM", "Porla Gorda todavía no ha completado todas las misiones requeridas para esa misión.", "", "", "")
    assert(STUB.said("Porla Gorda cannot take Chain Three yet"), "no failure line")
    assert(STUB.said("quest before it: Chain Two (101) - Second Giver"), "no previous quest")
    assert(STUB.said("the chain begins at: Chain One (100) - First Giver"), "no chain start")
    local sent = STUB.addonSent[#STUB.addonSent]
    assert(sent.text == "P1\\t102\\tPorla Gorda", sent.text)

    -- An unrelated system line, or one long after the push, does nothing.
    STUB.clearChat()
    STUB.fire("CHAT_MSG_SYSTEM", "Salvador Bilardo ya está en esa misión.")
    assert(#STUB.chat == 0, "reacted to another system line")

    -- The client's own string is read too, whatever its wording.
    ERR_QUEST_PUSH_PREREQUISITE_TO_RECIPIENT_S = "%s (test) lacks earlier quests."
    STUB.fire("UI_INFO_MESSAGE", 0, "Fatty (test) lacks earlier quests.")
    assert(STUB.said("Fatty cannot take Chain Three yet"), "client string not matched")
    ERR_QUEST_PUSH_PREREQUISITE_TO_RECIPIENT_S = nil

    STUB.clearChat()
    STUB.now = STUB.now + 60
    STUB.selectedQuest = nil
    STUB.fire("CHAT_MSG_SYSTEM", "Porla Gorda todavía no ha completado todas las misiones requeridas para esa misión.")
    assert(#STUB.chat == 0, "reacted long after the share")

    -- A client whose GetSelectedQuest gives 0: the log selection names the quest.
    STUB.selectedQuest = 0
    STUB.quests = { { id = 102, title = "Chain Three", level = 30 } }
    GetQuestLogSelection = function() return 1 end
    QuestLogPushQuest()
    STUB.fire("CHAT_MSG_SYSTEM", "Porla Gorda todavía no ha completado todas las misiones requeridas para esa misión.")
    assert(STUB.said("Porla Gorda cannot take Chain Three yet"), "selection fallback")
    assert(#TrailScoutHistory.shareLog > 0, "nothing logged")
    GetQuestLogSelection, STUB.quests = nil, {}
    STUB.clearChat()
    STUB.now = STUB.now + 60

    -- On the member's side: they did 100, so 101 is where to start.
    STUB.completedQuests = { 100 }
    STUB.fire("CHAT_MSG_ADDON", "TrailScout", "P1\\t102\\tSomeoneElse", "PARTY", "Porla-Realm")
    assert(#STUB.chat == 0, "answered a request meant for someone else")
    STUB.fire("CHAT_MSG_ADDON", "TrailScout", "P1\\t102\\tTester", "PARTY", "Porla-Realm")
    assert(STUB.said("Porla tried to share Chain Three with you. Earlier quests missing: 1."), "no member line")
    assert(STUB.said("Chain Two (101) - Second Giver, Hillsbrad Foothills 40.5, 50.5"), "no start place")
    local reply = STUB.addonSent[#STUB.addonSent]
    assert(reply.text:find("^P2\\tPorla\\tTester: 1 earlier quests missing for Chain Three. Starts with Chain Two"), reply.text)

    -- The answer is shown only to the sharer it is addressed to.
    STUB.clearChat()
    STUB.fire("CHAT_MSG_ADDON", "TrailScout", "P2\\tSomeoneElse\\tPorla: 2 missing", "PARTY", "Porla-Realm")
    assert(#STUB.chat == 0, "showed an answer meant for someone else")
    STUB.fire("CHAT_MSG_ADDON", "TrailScout", "P2\\tTester\\tPorla: 2 missing", "PARTY", "Porla-Realm")
    assert(STUB.said("Porla: 2 missing"))
  `);
});

test("a failed share is recognised on an English client, whatever the client calls its string", () => {
  withAddon(ONE_ITEM + PREREQ_CHAIN + `
    -- Not the name the addon knows, and not the Spanish text it has seen.
    ERR_QUEST_PUSH_NEEDS_PREREQS_RECIPIENT = '%s could not share the quest "%s". You must complete its required quests first.'
    ERR_QUEST_PUSH_ACCEPTED_S = "%s has accepted your quest."
  `, LOGIN + `
    login()
    STUB.inGroup = true
    STUB.clearChat()
    STUB.fire("CHAT_MSG_SYSTEM", 'Porla could not share the quest "Chain Three". You must complete its required quests first.')
    assert(STUB.said("Porla tried to share Chain Three with you. Earlier quests missing: 2."), "the English line was not recognised")
    assert(STUB.said("Chain One (100) - First Giver"), "no chain start")
    STUB.clearChat()
    STUB.fire("CHAT_MSG_SYSTEM", "Porla has accepted your quest.")
    assert(#STUB.chat == 0, "another share message was taken for a failed one")
  `);
});

test("a quest shared with us fails on a prerequisite: the game's message alone names the chain", () => {
  withAddon(ONE_ITEM + PREREQ_CHAIN, LOGIN + `
    login()
    STUB.inGroup = true
    STUB.clearChat()
    -- The sharer has no TrailScout: only the game's line arrives, with the quest title.
    local line = 'Porla Gorda no pudo compartir la misión "Chain Three". Primero debes completar todas las misiones requeridas.'
    STUB.fire("CHAT_MSG_SYSTEM", line, "", "", "")
    assert(STUB.said("Porla Gorda tried to share Chain Three with you. Earlier quests missing: 2."), "no member line")
    assert(STUB.said("Chain One (100) - First Giver, Hillsbrad Foothills 20.5, 30.5"), "no chain start")
    assert(STUB.said("quest before it: Chain Two (101) - Second Giver"), "no previous quest")
    assert(#STUB.addonSent == 0, "sent an addon message for the game's own line")

    -- The same line on the other event, or the sharer's TrailScout asking, is not repeated.
    local count = #STUB.chat
    STUB.fire("UI_INFO_MESSAGE", 0, line)
    STUB.fire("CHAT_MSG_ADDON", "TrailScout", "P1\\t102\\tTester", "PARTY", "Porla-Realm")
    assert(#STUB.chat == count, "said it twice")
    assert(STUB.addonSent[#STUB.addonSent].text:find("^P2\\tPorla\\tTester: 2 earlier quests missing"), "no reply to the sharer")

    -- With the first quest done, the second is where to start and nothing else is named.
    STUB.clearChat()
    STUB.now = STUB.now + 60
    STUB.completedQuests = { 100 }
    STUB.fire("CHAT_MSG_SYSTEM", line)
    assert(STUB.said("Earlier quests missing: 1."), "wrong count")
    assert(STUB.said("Chain Two (101) - Second Giver"), "wrong start")
    assert(not STUB.said("quest before it:"), "named the same quest twice")

    -- The client's own string, with its placeholders the other way round.
    STUB.clearChat()
    STUB.now = STUB.now + 60
    ERR_QUEST_PUSH_PREREQUISITE_TO_RECIPIENT_S = "Cannot take %2$s from %1$s (test)."
    STUB.fire("CHAT_MSG_SYSTEM", "Cannot take Chain Three from Fatty (test).")
    assert(STUB.said("Fatty tried to share Chain Three with you"), "client string not matched")
    ERR_QUEST_PUSH_PREREQUISITE_TO_RECIPIENT_S = nil

    -- A quest Questie does not have: said plainly.
    STUB.clearChat()
    STUB.fire("CHAT_MSG_SYSTEM", 'Porla Gorda no pudo compartir la misión "Unknown Quest". Primero debes completar todas las misiones requeridas.')
    assert(STUB.said("Questie does not know that quest"), "no fallback line")
  `);
});

// Four open quests in three zones, one closed by its chain, one gray, one above the character
// and one already in the log. The player is level 30.
const SURVEY = `
  STUB.installQuestie()
  local q, npcs = STUB.questie.quests, STUB.questie.npcs
  npcs[1] = { name = "Camp Elder", zone = 400, x = 45, y = 50, dist = 100 }
  npcs[2] = { name = "Far Scout", zone = 17, x = 10, y = 20, dist = 9000 }
  npcs[3] = { name = "Ogre Lord", zone = 400, x = 60, y = 60, dist = 300, rank = 1 }
  npcs[4] = { name = "Gnoll", zone = 400, x = 61, y = 61, dist = 300 }
  q[10] = { name = "Gnoll Manes", questLevel = 30, requiredLevel = 25, startedBy = { { 1 } }, xp = 2500,
            objectives = { { { 4 } } } }
  q[11] = { name = "The Ogre Lord", questLevel = 32, requiredLevel = 28, startedBy = { { 1 } }, xp = 3900,
            objectives = { { { 3 } } } }
  q[12] = { name = "Into the Depths", questLevel = 33, requiredLevel = 28, startedBy = { { 2 } }, xp = 5000, tag = 81 }
  q[13] = { name = "A Far Errand", questLevel = 29, requiredLevel = 20, startedBy = { { 2 } }, xp = 1200 }
  q[14] = { name = "Later in the Chain", questLevel = 30, requiredLevel = 25, startedBy = { { 1 } }, xp = 9000, doable = false }
  q[15] = { name = "Gray Errand", questLevel = 12, requiredLevel = 10, startedBy = { { 1 } }, xp = 90 }
  q[16] = { name = "Too Soon", questLevel = 40, requiredLevel = 35, startedBy = { { 1 } }, xp = 8000 }
  q[17] = { name = "Already Mine", questLevel = 30, requiredLevel = 25, startedBy = { { 1 } }, xp = 7000 }
  q[18] = { name = "Battleground Marks", questLevel = 30, requiredLevel = 25, startedBy = { { 1 } }, xp = 6000, tag = 41 }
  STUB.quests = { { id = 17, title = "Already Mine", level = 30 } }
  function C_Map.GetMapInfo(mapID) return { name = mapID == 1400 and "Feralas" or "The Barrens" } end
`;

test("/scout quests: every quest open to the character, by XP, told apart as solo, group or dungeon", () => {
  withAddon(ONE_ITEM + SURVEY, LOGIN + `
    login()
    slash("quests")
    local frame = TrailScoutOptionsFrame
    assert(frame.shown and frame.page == "quests", "the command opens the Quests page")
    local rows = {}
    for _, row in ipairs(frame.questRows) do if row.shown then rows[#rows + 1] = row end end
    assert(#rows == 4, "four quests are open, got " .. #rows)
    -- Most XP first; the closed, gray, too high, logged and battleground quests are left out.
    assert(rows[1].quest.id == 12 and rows[2].quest.id == 11 and rows[3].quest.id == 10 and rows[4].quest.id == 13)
    assert(rows[1].kind:GetText():find("Dungeon", 1, true), "a dungeon quest by its tag")
    assert(rows[2].kind:GetText():find("Group", 1, true), "an elite to kill makes it a group quest")
    assert(rows[3].kind:GetText():find("Solo", 1, true))
    assert(rows[2].label:GetText():find("[32]", 1, true) and rows[2].label:GetText():find("The Ogre Lord", 1, true))
    assert(rows[2].xp:GetText() == "3900 XP" and rows[2].zone:GetText() == "Feralas")
    assert(frame.questsSummary:GetText():find("4 quests", 1, true))

    -- The ticks filter by kind.
    STUB.click(frame.questChecks.dungeon)
    STUB.click(frame.questChecks.group)
    rows = {}
    for _, row in ipairs(frame.questRows) do if row.shown then rows[#rows + 1] = row end end
    assert(#rows == 2 and rows[1].quest.id == 10 and rows[2].quest.id == 13, "only the solo quests stay")

    -- By zone, and the words of the command do the same as the buttons.
    slash("quests zone all")
    assert(frame.shown and frame.questRows[1].quest.zone == "Feralas" and frame.questRows[4].quest.zone == "The Barrens")
    slash("quests xp dungeon")
    assert(frame.questRows[1].quest.id == 12 and not frame.questRows[2].shown)

    -- A click says where the quest starts.
    STUB.clearChat()
    STUB.click(frame.questRows[1])
    assert(STUB.said("Into the Depths (12) - Far Scout"), "the click names the quest giver")
    -- "Show on map" on the row opens the world map on the zone where the quest starts.
    assert(STUB.mapOpened == nil and frame.questRows[1].map.shown)
    STUB.click(frame.questRows[1].map)
    assert(STUB.mapOpened == 1017, "the world map opens on the quest giver's zone, got " .. tostring(STUB.mapOpened))

    -- The small button beside the floating one opens and closes the same page.
    STUB.click(TrailScoutQuestsButton)
    assert(not frame.shown)
    STUB.click(TrailScoutQuestsButton)
    assert(frame.shown and frame.page == "quests")
  `);
});

test("/scout quests leaves out a quest that only leads to one already done or in the log", () => {
  withAddon(ONE_ITEM + SURVEY + `
    local q = STUB.questie.quests
    -- 20 or 21 opens 22, done through 21: 20 is still "available" in the database.
    q[20] = { name = "Word from the Other City", questLevel = 30, requiredLevel = 25, startedBy = { { 1 } }, xp = 800 }
    q[22] = { name = "The Real Work", questLevel = 30, requiredLevel = 25, startedBy = { { 1 } }, xp = 4000,
              preQuestSingle = { 20, 21 }, doable = false }
    -- 23 points at a quest that is already in the log.
    q[23] = { name = "Go See the Elder", questLevel = 30, requiredLevel = 25, startedBy = { { 1 } }, xp = 700,
              nextQuestInChain = 17 }
    -- 24 leads to a quest still to do: it stays.
    q[24] = { name = "A Fresh Lead", questLevel = 30, requiredLevel = 25, startedBy = { { 1 } }, xp = 600,
              nextQuestInChain = 10 }
    -- 25 also opens 22, but has kills of its own: it still pays, so it stays.
    q[25] = { name = "Thin the Pack", questLevel = 30, requiredLevel = 25, startedBy = { { 1 } }, xp = 2100,
              objectives = { { { 4 } } } }
    q[22].preQuestSingle = { 20, 21, 25 }
    STUB.completedQuests = { 21, 22 }
  `, LOGIN + `
    login()
    slash("quests")
    local seen = {}
    for _, row in ipairs(TrailScoutOptionsFrame.questRows) do if row.shown then seen[row.quest.id] = true end end
    assert(not seen[20], "a lead-in to a finished quest is listed")
    assert(not seen[23], "a lead-in to a quest in the log is listed")
    assert(seen[24] and seen[10] and seen[12], "open quests must stay")
    assert(seen[25], "a quest with work of its own was dropped")
  `);
});

test("/scout quests hides quests well above the character until asked for them", () => {
  withAddon(ONE_ITEM + SURVEY + `
    local q = STUB.questie.quests
    -- Open from level 1 but made for level 60: most XP of all, and nothing to do with it yet.
    q[30] = { name = "The Horde Needs You!", questLevel = 60, requiredLevel = 1, startedBy = { { 1 } }, xp = 9950 }
    q[31] = { name = "Three Above", questLevel = 33, requiredLevel = 28, startedBy = { { 1 } }, xp = 4100 }
  `, LOGIN + `
    login()
    slash("quests")
    local frame = TrailScoutOptionsFrame
    local function ids()
      local out = {}
      for _, row in ipairs(frame.questRows) do if row.shown then out[row.quest.id] = true end end
      return out
    end
    assert(frame.questsLevel:GetChecked(), "the level filter is on by default")
    assert(not ids()[30] and ids()[31] and ids()[12], "three levels above stays, thirty does not")
    assert(frame.questsSummary:GetText():find("1 more are well above your level", 1, true), frame.questsSummary:GetText())

    STUB.click(frame.questsLevel)
    assert(ids()[30] and frame.questRows[1].quest.id == 30, "unticked, the highest quest leads the list")
    assert(not frame.questsSummary:GetText():find("well above", 1, true))

    -- The words of the command do the same.
    slash("quests level")
    assert(not ids()[30] and frame.questsLevel:GetChecked())
    slash("quests altas")
    assert(ids()[30] and not frame.questsLevel:GetChecked())
  `);
});

test("/scout quests shows and filters by the game's own quest level, and lists a quest it lacks last", () => {
  withAddon(ONE_ITEM + SURVEY + `
    local q = STUB.questie.quests
    -- The database says 60; Forever made it a level 32 quest. And the other way round.
    q[30] = { name = "The Super Egg-O-Matic", questLevel = 60, requiredLevel = 28, startedBy = { { 1 } }, xp = 4950 }
    q[31] = { name = "Head of the Obliterator", questLevel = 31, requiredLevel = 28, startedBy = { { 1 } }, xp = 4100 }
    KNOWN = { [30] = "The Super Egg-O-Matic", [31] = "Head of the Obliterator", [12] = "Into the Depths" }
    REAL = { [30] = 32, [31] = 50, [12] = 33 }
    C_QuestLog.RequestLoadQuestByID = function() end
    function C_QuestLog.GetTitleForQuestID(id) return KNOWN[id] end
    function C_QuestLog.GetQuestDifficultyLevel(id) return REAL[id] or 0 end
  `, LOGIN + `
    login()
    slash("quests")
    local frame = TrailScoutOptionsFrame
    local function row(id)
      for _, r in ipairs(frame.questRows) do if r.shown and r.quest.id == id then return r end end
    end
    assert(row(30) and row(30).label:GetText():find("[32]", 1, true), "a quest hidden for its database level is shown at the game's")
    assert(row(30).quest.dbLevel == 60)
    assert(not row(31), "a quest the game places far above the character is hidden")
    assert(row(12) and row(12).quest.dbLevel == nil, "the same level is not a correction")
    assert(row(10) and row(10).label:GetText():find("[30]", 1, true), "no answer from the game keeps the database's level")

    -- The best paid quest goes to the bottom once the game says it has no such quest.
    assert(frame.questRows[1].quest.id == 12)
    STUB.fire("QUEST_DATA_LOAD_RESULT", 12, false)
    frame.refreshQuests()
    local last
    for _, r in ipairs(frame.questRows) do if r.shown then last = r end end
    assert(last.quest.id == 12 and frame.questRows[1].quest.id == 30, "a quest the game lacks leads the list")
    slash("quests zone")
    last = nil
    for _, r in ipairs(frame.questRows) do if r.shown then last = r end end
    assert(last.quest.id == 12, "and in every order")
  `);
});

test("/scout quests: a reward the game knows is scored against what is worn", () => {
  withAddon(GEAR + SURVEY + `
    C_QuestLog.RequestLoadQuestByID = function(id) LOADED = (LOADED or 0) + 1 end
    function GetNumQuestLogChoices(id) return id == 10 and 2 or 0 end
    function GetQuestLogChoiceInfo(index, id)
      if id ~= 10 then return end
      if index == 1 then return "Fine Vest", 1, 1, 2, true, 101 end
      return "Chain Vest", 1, 1, 2, false, 102
    end
    function GetNumQuestLogRewards(id) return 0 end
    function GetQuestLogRewardInfo() end
  `, LOGIN + `
    login()
    slash("quests items")
    local frame = TrailScoutOptionsFrame
    local first = frame.questRows[1]
    -- The quest with less XP leads, because its vest is better than the one worn; mail is
    -- not counted for a hunter below 40.
    assert(first.quest.id == 10, "the quest with an upgrade comes first, got " .. tostring(first.quest.id))
    assert(first.reward:GetText():find("Fine Vest", 1, true) and first.reward:GetText():find("+", 1, true))
    assert(frame.questRows[2].reward:GetText():find("?", 1, true), "no data from the game is shown as unknown")
    assert(LOADED == 4, "each quest is asked of the game once, got " .. tostring(LOADED))
    STUB.click(frame.questSorts.xp)
    assert(frame.questRows[1].quest.id == 12)
    STUB.advance(3)
    assert(LOADED == 4, "a later read does not ask again")
  `);
});

test("/scout quests: a reward the game has not told of yet comes from the quest database", () => {
  withAddon(GEAR + SURVEY + `
    C_QuestLog.RequestLoadQuestByID = function() end
    function GetNumQuestLogChoices(id) return id == 10 and 1 or 0 end
    function GetQuestLogChoiceInfo(index, id) if id == 10 then return "Chain Vest", 1, 1, 2, false, 102 end end
    function GetNumQuestLogRewards() return 0 end
    function GetQuestLogRewardInfo() end
    -- The database's item table names the quests that reward each item.
    STUB.questie.items[101] = { name = "Fine Vest", questRewards = { 13, 10 } }
    STUB.questie.items[104] = { name = "Buckler", questRewards = { 13 } }
    STUB.questie.items[7] = { name = "Junk" }
  `, LOGIN + `
    login()
    slash("quests items")
    STUB.advance(1)
    local frame = TrailScoutOptionsFrame
    local first = frame.questRows[1]
    assert(first.quest.id == 13, "the quest the database gives an upgrade for leads, got " .. tostring(first.quest.id))
    assert(first.reward:GetText():find("Fine Vest", 1, true) and first.quest.items.fromDB and #first.quest.items == 2)
    -- The game's own answer wins over the database: quest 10 gives the mail vest only.
    local ten
    for _, row in ipairs(frame.questRows) do if row.shown and row.quest.id == 10 then ten = row end end
    assert(not ten.quest.items.fromDB and #ten.quest.items == 1 and not ten.quest.best, "the game's list stands")
    for _, row in ipairs(frame.questRows) do
      if row.shown and row.quest.id == 12 then
        assert(row.reward:GetText():find("?", 1, true), "neither source knows: still unknown")
      end
    end
  `);
});

test("/scout quests without Questie says what is missing", () => {
  withAddon(ONE_ITEM, LOGIN + `
    login()
    slash("quests")
    local frame = TrailScoutOptionsFrame
    assert(frame.shown and frame.page == "quests")
    assert(frame.questsSummary:GetText():find("Questie", 1, true))
    assert(not (frame.questRows[1] and frame.questRows[1].shown))
  `);
});

test("/scout quests: the game's own answer marks each quest, and the ticked ones are copied for an AI", () => {
  withAddon(ONE_ITEM + SURVEY + `
    -- The server knows quests 12 and 10, has no quest 13 and has not answered for 11.
    KNOWN = { [12] = "Into the Depths", [10] = "Gnoll Manes" }
    C_QuestLog.RequestLoadQuestByID = function(id) ASKED = (ASKED or 0) + 1 end
    function C_QuestLog.GetTitleForQuestID(id) return KNOWN[id] end
  `, LOGIN + `
    login()
    slash("quests")
    STUB.fire("QUEST_DATA_LOAD_RESULT", 13, false)
    STUB.fire("QUEST_DATA_LOAD_RESULT", 999, false)   -- not one we asked about
    local frame = TrailScoutOptionsFrame
    frame.refreshQuests()
    local rows = frame.questRows
    assert(rows[1].quest.id == 12 and rows[1].label:GetText():find("ReadyCheck-Ready", 1, true), "known to the game")
    assert(rows[2].quest.id == 11 and rows[2].label:GetText():find("ReadyCheck-Waiting", 1, true), "no answer yet")
    assert(rows[4].quest.id == 13 and rows[4].label:GetText():find("ReadyCheck-NotReady", 1, true), "the game has no such quest")
    assert(ASKED == 4, "each quest is asked once, got " .. tostring(ASKED))

    -- Nothing ticked: the button copies nothing and the window stays.
    STUB.clearChat()
    STUB.click(frame.questsCopy)
    assert(frame.shown and not (TrailScoutCopyFrame and TrailScoutCopyFrame.shown))
    assert(STUB.said("Tick the box at the left of one or more quests first"), "a press with nothing ticked must say why")

    -- Two ticked: they survive a change of order, and go into the summary with the question.
    STUB.click(rows[1].pick)
    STUB.click(rows[4].pick)
    assert(frame.questsCopy:GetText():find("(2)", 1, true), "the button counts the ticked quests")
    STUB.click(frame.questSorts.zone)
    local ticked = 0
    for _, row in ipairs(frame.questRows) do
      if row.shown and row.pick:GetChecked() then
        ticked = ticked + 1
        assert(row.quest.id == 12 or row.quest.id == 13)
      end
    end
    assert(ticked == 2, "ticks follow their quest")
    STUB.click(frame.questsCopy)
    local text = TrailScoutCopyFrame.box.text
    assert(not frame.shown and text:find("TSR1; route name; at 1424", 1, true), "the question asks for a route line")
    assert(text:find("Q12 Into the Depths; level 33 (from 28); 5000 XP; Dungeon; starts at Far Scout, map 1017 10.0 20.0 (The Barrens)", 1, true),
      "a ticked quest with where to pick it up: " .. text)
    assert(text:find("the game knows this quest", 1, true))
    assert(text:find("Q13 A Far Errand", 1, true) and text:find("the game does not know this quest", 1, true))
    assert(not text:find("Q11 ", 1, true) and not text:find("Q10 ", 1, true), "only the ticked quests")
  `);
});
