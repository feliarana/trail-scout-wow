-- Minimal stand-in for the WoW Forever client, enough to load TrailScout.lua in a plain
-- Lua VM and drive it from tests/addon_test.js. Only what the addon touches is modelled.
-- Tests change the STUB table (class, level, bags, target...) and read back what the addon
-- did (chat lines, saved variables).
--
-- The VM is Lua 5.3 (fengari) while the game runs Lua 5.1, so the 5.1 globals the addon
-- relies on are restored here.

unpack = unpack or table.unpack
date, time = os.date, os.time

STUB = {
  locale = "enUS",
  now = 1000,                 -- GetTime()
  chat = {},                  -- every line the addon printed
  frames = {}, timers = {}, tickers = {},
  inCombat = false, inGroup = false, dead = false,
  talentPoints = 0,
  player = { name = "Tester", class = "HUNTER", race = "Troll", faction = "Horde",
             level = 30, xp = 7000, xpMax = 47400, rested = 4000, money = 123456 },
  zone = "Hillsbrad Foothills", subZone = "Tarren Mill", mapID = 1424, x = 0.61, y = 0.20,
  target = nil,               -- { name, hostile, player }
  pet = nil,                  -- { name, level, happiness, dead }
  equipped = {},              -- [slot] = item link
  durability = {},            -- [slot] = { current, max }
  bags = { [0] = {} },        -- [bag] = { size = n, [slot] = { link, count } }
  items = {},                 -- [link] = item definition (see STUB.item)
  quests = {},                -- { id, title, level, complete, objectives }
  questCap = 40,
  completedQuests = { 1, 2, 3 },
}

-- Build an item link and register its data. `suffix` is the random-suffix ID in the link.
function STUB.item(def)
  local link = string.format("|cff1eff00|Hitem:%d:0:0:0:0:0:%d:0|h[%s]|h|r", def.id, def.suffix or 0, def.name)
  def.link = link
  STUB.items[link] = def
  return link
end

function STUB.said(text)
  for _, line in ipairs(STUB.chat) do
    if line:find(text, 1, true) then return true end
  end
  return false
end

function STUB.clearChat()
  STUB.chat = {}
end

----------------------------------------------------------------------------------------
-- Frames: any capitalized method that is not defined below is accepted and does nothing.
----------------------------------------------------------------------------------------

local function noop() end
local Methods = {}
local FrameMT = { __index = function(_, key)
  if type(key) == "string" and key:match("^%u") then return Methods[key] or noop end
end }

local function newObject(name)
  local o = setmetatable({ scripts = {}, events = {}, shown = true }, FrameMT)
  if name then _G[name] = o end
  return o
end

function Methods.SetScript(self, name, fn) self.scripts[name] = fn end
function Methods.HookScript(self, name, fn) self.scripts[name] = fn end
function Methods.RegisterEvent(self, event) self.events[event] = true end
function Methods.RegisterUnitEvent(self, event) self.events[event] = true end
function Methods.UnregisterEvent(self, event) self.events[event] = nil end
function Methods.SetParent(self, parent) self.parent = parent end
function Methods.Show(self) self.shown = true end
function Methods.Hide(self) self.shown = false end
function Methods.SetText(self, text) self.text = text; self.cursor = #tostring(text) end
function Methods.SetCursorPosition(self, position) self.cursor = position end
function Methods.CreateFontString() return newObject() end
function Methods.CreateTexture() return newObject() end
-- Anchors: the last SetPoint is kept so tests can read where a frame was placed.
function Methods.SetPoint(self, point, relativeTo, relativePoint, x, y)
  self.point = { point, relativeTo, relativePoint, x, y }
end
function Methods.GetPoint(self)
  if self.point then return self.point[1], self.point[2], self.point[3], self.point[4], self.point[5] end
end
function Methods.IsShown(self) return self.shown end
function Methods.SetShown(self, shown) self.shown = shown and true or false end
function Methods.SetChecked(self, checked) self.checked = checked and true or false end
function Methods.GetChecked(self) return self.checked end
function Methods.GetText(self) return self.text end
-- Play a click on a button or check box (check boxes flip first, as the game does).
function STUB.click(widget, mouseButton)
  if widget.checked ~= nil then widget.checked = not widget.checked end
  -- A check box may have no script (ticking it is all it does); a button must have one.
  if widget.scripts.OnClick or widget.checked == nil then widget.scripts.OnClick(widget, mouseButton or "LeftButton") end
end
function Methods.AddMessage(_, text) STUB.chat[#STUB.chat + 1] = text end

function CreateFrame(_, name)
  local frame = newObject(name)
  STUB.frames[#STUB.frames + 1] = frame
  return frame
end

UIParent = newObject("UIParent")
Minimap = newObject("Minimap")
UISpecialFrames = {}
DEFAULT_CHAT_FRAME = newObject("DEFAULT_CHAT_FRAME")
SlashCmdList = {}

-- Deliver a game event to every frame that registered it.
function STUB.fire(event, ...)
  for _, frame in ipairs(STUB.frames) do
    if frame.events[event] and frame.scripts.OnEvent then frame.scripts.OnEvent(frame, event, ...) end
  end
end

----------------------------------------------------------------------------------------
-- Clock and timers
----------------------------------------------------------------------------------------

function GetTime() return STUB.now end

-- Lua errors: the client's handler, which an addon may wrap. STUB.raise(message) plays an
-- error of some addon; STUB.shownErrors collects what the client's own handler was given.
STUB.shownErrors = {}
local errorHandler = function(message) STUB.shownErrors[#STUB.shownErrors + 1] = message end
function geterrorhandler() return errorHandler end
function seterrorhandler(fn) errorHandler = fn end
function STUB.raise(message) return errorHandler(message) end

C_Timer = {}
function C_Timer.After(seconds, fn)
  STUB.timers[#STUB.timers + 1] = { at = STUB.now + seconds, fn = fn }
end
function C_Timer.NewTicker(seconds, fn)
  local ticker = { every = seconds, next = STUB.now + seconds, fn = fn }
  function ticker:Cancel() self.cancelled = true end
  STUB.tickers[#STUB.tickers + 1] = ticker
  return ticker
end

-- Move the clock forward one second at a time, running due timers and tickers.
function STUB.advance(seconds)
  for _ = 1, seconds do
    STUB.now = STUB.now + 1
    local due, rest = {}, {}
    for _, t in ipairs(STUB.timers) do
      if t.at <= STUB.now then due[#due + 1] = t else rest[#rest + 1] = t end
    end
    STUB.timers = rest
    for _, t in ipairs(due) do t.fn() end
    for _, ticker in ipairs(STUB.tickers) do
      if not ticker.cancelled and ticker.next <= STUB.now then
        ticker.next = ticker.next + ticker.every
        ticker.fn()
      end
    end
  end
end

----------------------------------------------------------------------------------------
-- Units
----------------------------------------------------------------------------------------

function GetLocale() return STUB.locale end
function GetRealmName() return "Test Realm" end

-- Other units (enemy nameplates, the pet's target): STUB.units[token] = { name, level,
-- classification, hp, hostile, player, id, targets = "player" | "pet" }. A target can carry
-- the same fields. STUB.nameplates lists the tokens with a nameplate on screen.
STUB.units, STUB.nameplates = {}, {}
local function other(unit)
  if unit == "target" then return STUB.target end
  return STUB.units[unit]
end
C_NamePlate = {}
function C_NamePlate.GetNamePlates()
  local plates = {}
  for i, token in ipairs(STUB.nameplates) do plates[i] = { namePlateUnitToken = token } end
  return plates
end
function UnitIsUnit(a, b)
  local owner = a:match("^(.+)target$")
  if owner and other(owner) then return other(owner).targets == b end
  return a == b
end
function UnitAffectingCombat() return STUB.inCombat end

function UnitExists(unit)
  if STUB.units[unit] then return true end
  if unit == "player" then return true end
  if unit == "target" then return STUB.target ~= nil end
  if unit == "pet" then return STUB.pet ~= nil end
  if unit == "npc" then return STUB.npc ~= nil end
  return false
end
-- STUB.npc = { name, id } is the unit of an open quest, trainer or vendor window.
function UnitGUID(unit)
  -- Server and spawn parts are obfuscated on Forever: not plain numbers.
  if unit == "npc" and STUB.npc then return "Creature-0-a1B2c3-0-55-" .. STUB.npc.id .. "-x9Yz00ABCD" end
  if other(unit) and other(unit).id then
    return "Creature-0-a1B2c3-0-55-" .. other(unit).id .. "-x9Yz00ABCD"
  end
end
function UnitName(unit)
  if unit == "player" then return STUB.player.name end
  if unit == "target" then return STUB.target and STUB.target.name end
  if unit == "pet" then return STUB.pet and STUB.pet.name end
  if unit == "npc" then return STUB.npc and STUB.npc.name end
  return STUB.units[unit] and STUB.units[unit].name
end
function UnitClass(unit) if unit == "player" then return STUB.player.class, STUB.player.class end end
function UnitRace(unit)
  if unit and STUB.units[unit] and STUB.units[unit].race then return STUB.units[unit].race, STUB.units[unit].race end
  return STUB.player.race, STUB.player.race
end
function UnitFactionGroup() return STUB.player.faction end
function UnitLevel(unit)
  if unit == "pet" then return STUB.pet and STUB.pet.level end
  if other(unit) and other(unit).level then return other(unit).level end
  return STUB.player.level
end
function UnitXP() return STUB.player.xp end
function UnitXPMax() return STUB.player.xpMax end
function GetXPExhaustion() return STUB.player.rested end
function GetMoney() return STUB.player.money end
function UnitHealthMax(unit) return other(unit) and other(unit).hp or 2000 end
function UnitIsPVP() return true end
function UnitCanAttack(_, unit) return other(unit) ~= nil and other(unit).hostile or false end
function UnitIsPlayer(unit) return other(unit) ~= nil and other(unit).player or false end
function UnitIsDeadOrGhost() return STUB.dead end

-- The game's death recap, not there by default. STUB.installRecap() adds it; a test then sets
-- STUB.recap = { id = n, events = { { sourceName, sourceGUID, spellName, amount, timestamp } } },
-- newest hit first.
function STUB.installRecap()
  C_DeathRecap = {}
  function C_DeathRecap.GetRecapLink() return STUB.recap and ("|Hdeath:" .. STUB.recap.id .. "|h[You died.]|h") or nil end
  function C_DeathRecap.GetRecapEvents() return STUB.recap and STUB.recap.events or {} end
end
function UnitIsDead(unit) return unit == "pet" and STUB.pet ~= nil and STUB.pet.dead or false end
function UnitClassification(unit) return other(unit) and other(unit).classification or "normal" end
function UnitCharacterPoints() return 0 end
function InCombatLockdown() return STUB.inCombat end

-- Macros: STUB.macros is the list the game would show, STUB.macroCap how many fit.
STUB.macros, STUB.macroCap, STUB.macroEdits = {}, 18, 0
function GetMacroIndexByName(name)
  for index, macro in ipairs(STUB.macros) do
    if macro.name == name then return index end
  end
  return 0
end
function CreateMacro(name, icon, body, perCharacter)
  assert(not STUB.inCombat, "macro created in combat")
  if #STUB.macros >= STUB.macroCap then return nil end
  STUB.macros[#STUB.macros + 1] = { name = name, icon = icon, body = body, perCharacter = perCharacter }
  return #STUB.macros
end
function EditMacro(index, name, icon, body)
  assert(not STUB.inCombat, "macro edited in combat")
  STUB.macros[index].body = body
  STUB.macroEdits = STUB.macroEdits + 1
  return index
end
function IsInGroup() return STUB.inGroup end
function IsInRaid() return false end
-- Group messages: STUB.addonSent / STUB.chatSent collect what the addon sent;
-- STUB.partyQuests[unit][questID] = true marks a party member as being on a quest.
STUB.addonSent, STUB.chatSent, STUB.partyQuests, STUB.prefixes = {}, {}, {}, {}
C_ChatInfo = {}
function C_ChatInfo.RegisterAddonMessagePrefix(prefix) STUB.prefixes[prefix] = true end
function C_ChatInfo.SendAddonMessage(prefix, text, channel)
  assert(#text <= 255, "addon message too long: " .. #text)
  STUB.addonSent[#STUB.addonSent + 1] = { prefix = prefix, text = text, channel = channel }
end
function SendChatMessage(text, channel) STUB.chatSent[#STUB.chatSent + 1] = { text = text, channel = channel } end
function IsInInstance() return false, "none" end
function IsInGuild() return false end
function IsResting() return false end
function IsMounted() return false end
function GetPetHappiness() return STUB.pet and STUB.pet.happiness end
function GetPetExperience() return 10, 100 end

----------------------------------------------------------------------------------------
-- Location
----------------------------------------------------------------------------------------

function GetZoneText() return STUB.zone end
function GetRealZoneText() return STUB.zone end
function GetSubZoneText() return STUB.subZone end
function GetBindLocation() return "Splintertree Post" end

-- Reputation pane, classic API: a header, two factions and a collapsed header.
STUB.factions = {
  { "Horde", "", 4, 0, 3000, 0, false, false, true, false, false, false, false, 67 },
  { "Darkspear Trolls", "", 6, 9000, 21000, 12500, false, false, false, false, true, false, true, 530 },
  { "Orgrimmar", "", 5, 3000, 9000, 4200, false, false, false, false, true, false, true, 76 },
  { "Steamwheedle Cartel", "", 4, 0, 3000, 0, false, false, true, true, false, false, false, 169 },
}
function GetNumFactions() return #STUB.factions end
function GetFactionInfo(index) return unpack(STUB.factions[index] or {}) end

C_Map = {}
function C_Map.GetBestMapForUnit() return STUB.mapID end
-- STUB.zoneMaps[uiMapID] = { width, height } in yards: the zones the client knows.
STUB.zoneMaps = { [1424] = { 3200, 2133 }, [1413] = { 10133, 6756 } }
function C_Map.GetMapInfo(mapID)
  if mapID == nil or mapID == STUB.mapID or STUB.zoneMaps[mapID] then
    return { name = STUB.zone, mapType = STUB.zoneMaps[mapID or STUB.mapID] and 3 or 0 }
  end
end
function CreateVector2D(x, y)
  return { x = x, y = y, GetXY = function(self) return self.x, self.y end }
end
-- World position of a map position: (top, left) grow towards the map's top-left corner.
function C_Map.GetWorldPosFromMapPos(mapID, position)
  local size = STUB.zoneMaps[mapID]
  if not size then return nil end
  return 1, CreateVector2D(5000 - position.y * size[2], 8000 - position.x * size[1])
end
function C_Map.GetPlayerMapPosition()
  return { GetXY = function() return STUB.x, STUB.y end }
end

----------------------------------------------------------------------------------------
-- Items, equipment and bags
----------------------------------------------------------------------------------------

-- An item is asked for by its link, or by "item:<id>" as for a quest reward not seen yet.
local function itemDef(link)
  local def = STUB.items[link]
  local id = not def and type(link) == "string" and tonumber(link:match("^item:(%d+)$"))
  if id then
    for _, other in pairs(STUB.items) do
      if other.id == id then return other end
    end
  end
  return def
end
function GetItemInfo(link)
  local def = itemDef(link)
  if not def then return nil end
  return def.name, link, def.quality or 2, def.ilvl or 30, def.reqLevel or 1, def.type or "Armor",
    def.subType or "Leather", 1, def.equipLoc or "", nil, def.sell or 100, def.classID, def.subClassID
end
function GetItemStats(link)
  local def = itemDef(link)
  return def and def.stats or nil
end
function GetItemInfoInstant(id)
  for _, def in pairs(STUB.items) do
    if def.id == id then return id, def.type, def.subType, def.equipLoc, nil, def.classID, def.subClassID end
  end
end
function GetInventoryItemLink(_, slot) return STUB.equipped[slot] end
function GetInventoryItemID(_, slot)
  local def = STUB.items[STUB.equipped[slot] or false]
  return def and def.id
end
function GetInventoryItemDurability(slot)
  local d = STUB.durability[slot]
  if d then return d[1], d[2] end
end
function GetItemCooldown() return 0, 0 end

-- A vendor window: STUB.merchant = { { link, price }, ... }. A quest reward window:
-- STUB.questChoices = { link, ... }. Both empty until a test fills them.
STUB.merchant, STUB.questChoices = {}, {}
function GetMerchantNumItems() return #STUB.merchant end
function GetMerchantItemLink(index) return STUB.merchant[index] and STUB.merchant[index][1] end
function GetMerchantItemInfo(index)
  local entry = STUB.merchant[index]
  if entry then return "item", nil, entry[2], 5 end
end
function GetNumQuestChoices() return #STUB.questChoices end
function GetNumQuestRewards() return 0 end
function GetQuestItemLink(kind, index) return kind == "choice" and STUB.questChoices[index] or nil end
function GetPetFoodTypes() return unpack(STUB.pet and STUB.pet.foods or {}) end
function GetQuestGreenRange() return STUB.greenRange or 7 end

C_Container = {}
function C_Container.GetContainerNumSlots(bag)
  return STUB.bags[bag] and STUB.bags[bag].size or 0
end
function C_Container.GetContainerNumFreeSlots(bag)
  local contents = STUB.bags[bag]
  if not contents then return 0 end
  local used = 0
  for slot = 1, contents.size or 0 do
    if contents[slot] then used = used + 1 end
  end
  return (contents.size or 0) - used
end
function C_Container.GetContainerItemInfo(bag, slot)
  local entry = STUB.bags[bag] and STUB.bags[bag][slot]
  if not entry then return nil end
  local def = STUB.items[entry[1]]
  return { hyperlink = entry[1], stackCount = entry[2] or 1, itemID = def and def.id }
end

----------------------------------------------------------------------------------------
-- Quests
----------------------------------------------------------------------------------------

C_QuestLog = {}
function C_QuestLog.GetNumQuestLogEntries() return #STUB.quests, #STUB.quests end
function C_QuestLog.GetInfo(index)
  local q = STUB.quests[index]
  return q and { questID = q.id, title = q.title, level = q.level, isHeader = false }
end
function C_QuestLog.GetQuestObjectives(id)
  for _, q in ipairs(STUB.quests) do
    if q.id == id then return q.objectives or {} end
  end
  return {}
end
function C_QuestLog.ReadyForTurnIn(id)
  for _, q in ipairs(STUB.quests) do
    if q.id == id then return q.complete or false end
  end
  return false
end
function C_QuestLog.IsFailed() return false end
function C_QuestLog.IsUnitOnQuest(unit, id)
  return STUB.partyQuests[unit] ~= nil and STUB.partyQuests[unit][id] == true
end
function C_QuestLog.GetAllCompletedQuestIDs() return STUB.completedQuests end
-- Sharing a quest: STUB.selectedQuest is the quest the log has selected.
function C_QuestLog.GetSelectedQuest() return STUB.selectedQuest end
function QuestLogPushQuest() end
function hooksecurefunc(name, hook)
  local original = _G[name]
  _G[name] = function(...)
    local result = { original(...) }
    hook(...)
    return unpack(result)
  end
end
function C_QuestLog.GetMaxNumQuestsCanAccept() return STUB.questCap end
-- Per-quest client facts, set on the STUB.quests entries: xp, waypoint = { mapID, x, y }.
function GetQuestLogRewardXP(id)
  for _, q in ipairs(STUB.quests) do
    if q.id == id then return q.xp or 0 end
  end
  return 0
end
function C_QuestLog.GetNextWaypoint(id)
  for _, q in ipairs(STUB.quests) do
    if q.id == id and q.waypoint then return q.waypoint[1], q.waypoint[2], q.waypoint[3] end
  end
end

----------------------------------------------------------------------------------------
-- Talents (trait system): one tree, one node, points held as the tree currency
----------------------------------------------------------------------------------------

C_ClassTalents = {}
function C_ClassTalents.GetActiveConfigID() return 1 end

-- Config 1 is the class tree (tree 10, one node). STUB.legacy adds a second trait system
-- (system 7, config 2, tree 20) with its own points, like the Legacy perk trees.
-- STUB.spellText[spellID] is the talent description; nil means "not loaded yet".
STUB.spellText = { [900] = "Increases the Health of your pet by 15%." }
STUB.legacy = nil  -- { points = n }

local NODES = {
  [100] = { tree = 10, name = "Endurance Training", spell = 900, rank = 3, max = 5 },
  [200] = { tree = 20, name = "Well Rested", spell = 901, rank = 0, max = 5 },
  [201] = { tree = 20, name = "Skilled Skinner", spell = 902, rank = 2, max = 3 },
  -- Two perks the game has not released yet (same name, same text), listed only with
  -- STUB.legacy.placeholders.
  [202] = { tree = 20, name = "Unknown", spell = 903, rank = 0, max = 1, placeholder = true },
  [203] = { tree = 20, name = "Unknown", spell = 903, rank = 0, max = 1, placeholder = true },
}

C_Traits = {}
function C_Traits.GetConfigIDBySystemID(systemID)
  if systemID == 7 and STUB.legacy then return 2 end
end
function C_Traits.GetConfigInfo(configID)
  if configID == 1 then return { treeIDs = { 10 } } end
  if configID == 2 and STUB.legacy then return { name = "Legacy", treeIDs = { 20 } } end
end
function C_Traits.GetTreeCurrencyInfo(configID)
  if configID == 2 then
    return { { traitCurrencyID = 2, spent = 2, quantity = STUB.legacy.points, maxQuantity = 16 } }
  end
  return { { traitCurrencyID = 1, spent = 20, quantity = STUB.talentPoints, maxQuantity = 21 } }
end
function C_Traits.GetTreeNodes(treeID)
  local ids = {}
  for id, node in pairs(NODES) do
    local hidden = node.placeholder and not (STUB.legacy and STUB.legacy.placeholders)
    if node.tree == treeID and not hidden then ids[#ids + 1] = id end
  end
  table.sort(ids)
  return ids
end
function C_Traits.GetNodeInfo(configID, nodeID)
  local node = NODES[nodeID]
  local points = configID == 2 and STUB.legacy.points or STUB.talentPoints
  return { ID = nodeID, activeRank = node.rank, maxRanks = node.max, posX = 10, posY = nodeID, entryIDs = { nodeID },
           isAvailable = true, canPurchaseRank = points > 0 and node.rank < node.max }
end
function C_Traits.GetEntryInfo(_, entryID) return { definitionID = entryID } end
function C_Traits.GetDefinitionInfo(definitionID)
  local node = NODES[definitionID]
  return { overrideName = node.name, spellID = node.spell }
end
C_Spell = {}
-- Spells and auras: STUB.spellNames[id] = name (what the client calls a spell),
-- STUB.knownSpells = { names in the spellbook }, STUB.auras = { names of buffs on the player },
-- STUB.imbue = true | false (main hand weapon enchant; nil = API absent).
STUB.spellNames, STUB.knownSpells, STUB.auras = {}, {}, {}
function C_Spell.GetSpellName(id) return STUB.spellNames[id] end
C_SpellBook = {}
function C_SpellBook.GetNumSpellBookSkillLines() return 1 end
function C_SpellBook.GetSpellBookSkillLineInfo() return { name = "Class", itemIndexOffset = 0, numSpellBookItems = #STUB.knownSpells } end
function C_SpellBook.GetSpellBookItemInfo(index, bank)
  if bank == 1 then  -- the pet's page: STUB.pet.abilities = { { "Bite", "Rank 4" }, { "Follow", "", true } }; every entry is a pet action, as in the client
    local known = STUB.pet and STUB.pet.abilities and STUB.pet.abilities[index]
    return known and { name = known[1], subName = known[2], itemType = 2 }
  end
  return STUB.knownSpells[index] and { name = STUB.knownSpells[index] }
end
function C_SpellBook.HasPetSpells() return STUB.pet and STUB.pet.abilities and #STUB.pet.abilities or nil end
function GetPetTrainingPoints()
  if STUB.pet and STUB.pet.training then return STUB.pet.training[1], STUB.pet.training[2] end
end
C_UnitAuras = {}
function C_UnitAuras.GetAuraDataByIndex(unit, index, filter)
  if unit ~= "player" or filter ~= "HELPFUL" then return nil end
  return STUB.auras[index] and { name = STUB.auras[index] }
end
function GetWeaponEnchantInfo() return STUB.imbue end
function C_Spell.GetSpellDescription(spellID) return STUB.spellText[spellID] end
function GetNumUnspentTalents() return 0 end

----------------------------------------------------------------------------------------
-- TomTom: not loaded by default. STUB.installTomTom() adds a stand-in that records
-- waypoints in STUB.waypoints (uid -> { map, x, y, title, crazy }) and the arrow target.
----------------------------------------------------------------------------------------

function STUB.installTomTom()
  STUB.waypoints, STUB.arrow = {}, nil
  local nextUid = 0
  TomTom = {}
  function TomTom:AddWaypoint(map, x, y, options)
    nextUid = nextUid + 1
    local uid = { id = nextUid }
    STUB.waypoints[uid] = { map = map, x = x, y = y, title = options.title, crazy = options.crazy,
                             cleardistance = options.cleardistance }
    if options.crazy then STUB.arrow = options.title end
    return uid
  end
  function TomTom:RemoveWaypoint(uid)
    if STUB.waypoints[uid] and STUB.arrow == STUB.waypoints[uid].title then STUB.arrow = nil end
    STUB.waypoints[uid] = nil
  end
end

function STUB.waypointCount()
  local count = 0
  for _ in pairs(STUB.waypoints or {}) do count = count + 1 end
  return count
end

----------------------------------------------------------------------------------------
-- Questie, world map and chat links: not loaded by default.
-- STUB.installQuestie() adds a tiny Questie database: STUB.questie.npcs / .objects are
-- { [id] = { name, zone, x, y, dist } } with one spawn each (dist in yards from the player).
-- Quest and item data for route imports go in STUB.questie.quests / .items.
-- STUB.clickLink(link) plays a click on an "addon:" chat hyperlink.
----------------------------------------------------------------------------------------

function STUB.installQuestie()
  STUB.questie = { npcs = {}, objects = {} }
  local function single(tableName)
    return function(id, field)
      local e = STUB.questie[tableName][id]
      if not e then return nil end
      if field == "name" then return e.name end
      if field == "spawns" then return { [e.zone] = { { e.x, e.y, dist = e.dist } } } end
    end
  end
  -- Quests and items are plain field tables: STUB.questie.quests[id] = { name = ...,
  -- objectives = { creatures, objects, items }, finishedBy = { npcs, objects } } and
  -- for the survey of open quests: questLevel, requiredLevel, startedBy, zoneOrSort, plus
  -- doable = false (a chain or a class keeps it closed), tag (Questie's quest tag id),
  -- repeatable and xp (what Questie says it pays at the player's level).
  -- STUB.questie.dungeons[areaId] = true marks a zone as a dungeon. An NPC's rank is 1 for
  -- an elite. Also:
  -- STUB.questie.items[id] = { name = ..., npcDrops = { ids }, objectDrops = { ids } }.
  STUB.questie.quests, STUB.questie.items = {}, {}
  local function fields(tableName)
    return function(id, field)
      local e = STUB.questie[tableName][id]
      return e and e[field]
    end
  end
  local db = { NPCPointers = STUB.questie.npcs, ObjectPointers = STUB.questie.objects,
               QueryNPCSingle = single("npcs"), QueryObjectSingle = single("objects"),
               QueryQuestSingle = fields("quests"), QueryItemSingle = fields("items"),
               ItemPointers = STUB.questie.items }
  local npcSingle = db.QueryNPCSingle
  function db.QueryNPCSingle(id, field)
    if field == "rank" then return STUB.questie.npcs[id] and STUB.questie.npcs[id].rank or 0 end
    return npcSingle(id, field)
  end
  db.QuestPointers = STUB.questie.quests
  function db.IsDoable(id) return STUB.questie.quests[id] ~= nil and STUB.questie.quests[id].doable ~= false end
  function db.IsRepeatable(id) return STUB.questie.quests[id].repeatable == true end
  function db.GetQuestTagInfo(id) return STUB.questie.quests[id].tag end
  local questXP = {}
  function questXP:GetQuestLogRewardXP(id) return STUB.questie.quests[id] and STUB.questie.quests[id].xp or 0 end
  STUB.questie.dungeons = {}
  local distance = {}
  function distance.GetNearestSpawn(spawns)
    for zone, list in pairs(spawns) do return list[1], zone, list[1].dist end
  end
  local zones = {}
  function zones:GetUiMapIdByAreaId(area) return area + 1000 end
  function zones.IsDungeonZone(area) return STUB.questie.dungeons[area] == true end
  local modules = { QuestieDB = db, DistanceUtils = distance, ZoneDB = zones, QuestXP = questXP }
  QuestieLoader = {}
  function QuestieLoader:ImportModule(name) return modules[name] end
end

STUB.mapOpened = nil  -- uiMapID last passed to OpenWorldMap
function OpenWorldMap(mapID) STUB.mapOpened = mapID end

local itemRefCallbacks = {}
EventRegistry = {}
function EventRegistry:RegisterCallback(event, fn, owner)
  if event == "SetItemRef" then itemRefCallbacks[#itemRefCallbacks + 1] = { fn = fn, owner = owner } end
end
function STUB.clickLink(link)
  for _, callback in ipairs(itemRefCallbacks) do
    callback.fn(callback.owner, link, "[text]", "LeftButton", DEFAULT_CHAT_FRAME)
  end
end

----------------------------------------------------------------------------------------
-- Forever-style pet and profession APIs: not present by default (tests opt in).
-- STUB.installPetInfo() serves pet happiness through C_PetInfo instead of the old global.
-- STUB.installTradeSkills() serves STUB.recipeIDs = { [id] = { name, profession, difficulty } }
-- as the recipes of whichever profession window "opens"; STUB.openProfession is its name.
----------------------------------------------------------------------------------------

function STUB.installPetInfo()
  GetPetHappiness = nil
  C_PetInfo = {}
  function C_PetInfo.GetPetHappiness()
    if STUB.pet then return STUB.pet.happiness, STUB.pet.happiness == 1 and 75 or 100, 0 end
  end
  function C_PetInfo.GetPetFoodTypes() return STUB.pet and STUB.pet.foods or {} end
end

function STUB.installTradeSkills()
  STUB.recipeIDs, STUB.openProfession = {}, nil
  C_TradeSkillUI = {}
  function C_TradeSkillUI.GetBaseProfessionInfo() return { professionName = STUB.openProfession } end
  function C_TradeSkillUI.GetAllRecipeIDs()
    local ids = {}
    for id in pairs(STUB.recipeIDs) do ids[#ids + 1] = id end
    table.sort(ids)
    return ids
  end
  function C_TradeSkillUI.GetRecipeInfo(id)
    local r = STUB.recipeIDs[id]
    return { name = r.name, learned = true, relativeDifficulty = r.difficulty }
  end
  function C_TradeSkillUI.GetProfessionInfoByRecipeID(id)
    return { professionName = STUB.recipeIDs[id].profession }
  end
  -- A recipe may carry makes = itemID, count and reagents = { { id, n, name } }. They are
  -- served as a schematic, or with STUB.oldReagentApi through the older per-reagent calls.
  function C_TradeSkillUI.GetRecipeSchematic(id)
    local r = STUB.recipeIDs[id]
    if STUB.oldReagentApi or not r.reagents then return nil end
    local slots = {}
    for _, reagent in ipairs(r.reagents) do
      slots[#slots + 1] = { reagents = { { itemID = reagent.id } }, quantityRequired = reagent.n,
                            required = not reagent.optional, reagentType = 1 }
    end
    return { outputItemID = r.makes, quantityMin = r.count, reagentSlotSchematics = slots }
  end
  function C_TradeSkillUI.GetRecipeNumReagents(id) return #(STUB.recipeIDs[id].reagents or {}) end
  function C_TradeSkillUI.GetRecipeReagentInfo(id, j)
    local reagent = STUB.recipeIDs[id].reagents[j]
    return reagent.name, nil, reagent.n, 0
  end
  function C_TradeSkillUI.GetRecipeReagentItemLink(id, j)
    return "|Hitem:" .. STUB.recipeIDs[id].reagents[j].id .. "::|h[x]|h"
  end
  function C_TradeSkillUI.GetRecipeItemLink(id) return "|Hitem:" .. tostring(STUB.recipeIDs[id].makes) .. "::|h[x]|h" end
  function C_TradeSkillUI.GetRecipeNumItemsProduced(id) return STUB.recipeIDs[id].count end
end

-- STUB.installPetTrainer(rows) opens Beast Training as Forever does: a trainer window of
-- type Pet. rows = { { name, rank, status, points, levelReq }, ... }; STUB.trainerType can be
-- set to another value for a class trainer. The answers come in Forever's order (name,
-- state, icon; points first, the rank on the spell); STUB.trainerClassic = true gives
-- Classic's (name, rank, state; points second).
function STUB.installPetTrainer(rows)
  STUB.trainerRows = rows
  Enum = Enum or {}
  Enum.TrainerType = { Class = 0, Mount = 1, Tradeskill = 2, Pet = 3 }
  STUB.trainerType = Enum.TrainerType.Pet
  C_Trainer = { GetTrainerType = function() return STUB.trainerType end }
  function GetNumTrainerServices() return #STUB.trainerRows end
  function GetTrainerServiceInfo(i)
    local r = STUB.trainerRows[i]
    if STUB.trainerClassic then return r[1], r[2], r[3] end
    return r[1], r[3], 136094
  end
  function GetTrainerServiceCost(i)
    if STUB.trainerClassic then return 0, STUB.trainerRows[i][4] or 0, 0 end
    return STUB.trainerRows[i][4] or 0, 0, 0
  end
  function GetSpellSubtext(id) local r = STUB.trainerRows[id - 1000] return r and r[2] end
  function GetTrainerServiceLevelReq(i) return STUB.trainerRows[i][5] end
  C_TooltipInfo = C_TooltipInfo or {}
  function C_TooltipInfo.GetTrainerService(i)
    return { id = 1000 + i, lines = { { leftText = STUB.trainerRows[i][1] }, { leftText = "" } } }
  end
end
