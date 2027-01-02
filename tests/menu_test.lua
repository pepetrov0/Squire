-- Run from the repo root: lua5.1 tests/menu_test.lua
-- Drives Squire/Menu.lua through the unit menus.
local env = dofile("tests/stubs.lua")

local units = { player = 1, party1 = 2, party2 = 3, target = 99 }
local party, leader = 1, true
env.loadMenu()
local lists = env.lists
UnitName = function(unit) return unit == "party1" and "Botty" or "Me" end
UnitInParty = function(unit) return unit ~= "target" end
UnitExists = function() return true end
UnitCanAttack = function(_, unit) return unit == "target" and units.target == 99 end
UnitIsPlayer = function(unit) return unit ~= "target" end
UnitIsUnit = function(a, b) return a == b end
UnitGUID = function(unit) return format("0x%016X", units[unit]) end
GetNumPartyMembers = function() return party end
IsPartyLeader = function() return leader end

local function deepest()
    for level = #lists, 1, -1 do
        if lists[level].shown then return lists[level] end
    end
end

local function texts()
    local list, out = deepest(), {}
    for i = 1, list and list.numButtons or 0 do out[i] = list.buttons[i].label end
    return table.concat(out, ",")
end

-- A unit menu as the client builds it (title, its own entry, the hook), or a client submenu.
local function show(unit, level, value)
    CloseDropDownMenus(level)
    local list = lists[level]
    list.numButtons, list.shown = 0, true
    if level == 1 then
        UIDropDownMenu_AddButton({ text = "Name" })
        UIDropDownMenu_AddButton({ text = "Cancel" })
    end
    UIDROPDOWNMENU_MENU_LEVEL, UIDROPDOWNMENU_MENU_VALUE = level, value
    env.hook(nil, nil, unit)
    return texts()
end

-- The unit menu gets one entry, right below the title; returns what its submenu holds.
local function find(text)
    for level = #lists, 1, -1 do
        for i = 1, lists[level].shown and lists[level].numButtons or 0 do
            local button = lists[level].buttons[i]
            if button.label == text then return button end
        end
    end
    error("no entry " .. text)
end

local function open(unit)
    CloseDropDownMenus()
    local top = show(unit, 1)
    if top == "Name,Cancel" then return "" end
    assert(top == "Name,Cancel,Squire", top)
    local squire, cancel = lists[1].buttons[3], lists[1].buttons[2]
    assert(squire.y == -31 and cancel.y == -47, "Squire comes first")
    -- hasArrow would have the client open it, tainting UIDROPDOWNMENU_MENU_LEVEL
    assert(not squire.hasArrow, "opened by Squire")
    squire.enter(squire)
    return texts()
end

local function click(text)
    local button = find(text)
    button.func(button, button.arg1, button.arg2)
end

local asked
StaticPopup_Show = function(which, question, _, action) asked = { which, question, action } end
local function accept()
    StaticPopupDialogs[asked[1]].OnAccept(nil, asked[3])
end

local function sent() return env.sent[#env.sent] end
local function since(count) return table.concat(env.sent, ";", count + 1) end
local function roster(...)
    env.server("bots")
    for i = 1, select("#", ...) do env.server((select(i, ...))) end
    env.server("bots end")
end

env.fire("PARTY_MEMBERS_CHANGED")
env.tick() -- 0.02s: still waiting
assert(#env.sent == 0)
for _ = 1, 60 do env.tick() end
assert(#env.sent == 1 and env.sent[1] == "bots")
roster("bot 2 15 Botty", "bot 4 0 Alt") -- tank and healer
assert(not env.events.events.CHAT_MSG_ADDON, "listens only for a reply")

-- A bot: one flat list, each entry explained.
local ACTIONS = "Movement,Follow Me,Hold Position,Fall Back,Summon to Me,Formation,Combat,Heal Only,"
    .. "Recovery,Rest and Rebuff,Unstuck,Character,Maintenance,Equip Upgrades,Bags,Spellbook,Quests,Professions,Specialization,Manage,"
    .. "Use Recommended Settings"
assert(open("party1") == ACTIONS .. ",Dismiss Bot", texts())
for i = 1, deepest().numButtons do
    local button = deepest().buttons[i]
    assert(not button.func or button.help, button.label) -- headings have neither
end
click("Hold Position")
assert(sent() == "cmd 2 0 stay")
assert(open("party2") == "", "not a bot")
open("party1")
local count = #env.sent
click("Rest and Rebuff")
assert(since(count) == "cmd 2 0 rebuff;cmd 2 0 eat;cmd 2 0 drink", since(count))

open("party1")
count = #env.sent
click("Unstuck")
assert(#env.sent == count and asked[2]:find("Botty"), "asks first")
accept()
assert(since(count) == "cmd 2 0 reset;reset 2;cmd 2 0 summon", since(count))

open("party1")
click("Equip Upgrades")
assert(sent() == "cmd 2 0 equip upgrade")
open("party1")
click("Maintenance")
assert(sent() == "cmd 2 0 maintenance")

-- Formations, for one bot or the group.
for unit, guid in pairs({ party1 = 2, player = 0 }) do
    open(unit)
    local formation = find("Formation")
    formation.enter(formation)
    assert(texts() == "Loose,Near,Follow Leader,Queue,Line,Circle,Arrow,Shield,Far", texts())
    click("Arrow")
    assert(sent() == "cmd " .. guid .. " 0 formation arrow", sent())
end

-- Talent specs come from the server, in the one submenu.
open("party1")
local spec = find("Specialization")
spec.enter(spec)
assert(sent() == "specs 2" and texts() == "Loading...", texts())
env.server("bots end") -- the reply to the request the menu made
env.server("specs 2 11")
for i, name in ipairs({ "bear pve", "resto pve", "double aura blood pve", "frostfire pve", "cat pvp" }) do
    env.server("spec " .. i .. " " .. name)
end
env.server("specs end")
assert(texts() == "PvE,Feral (Bear),Restoration,PvP,Feral (Cat)", texts())
count = #env.sent
click("Restoration")
assert(#env.sent == count and asked[2]:find("Restoration (PvE)", 1, true), asked[2])
accept()
assert(sent() == "cmd 2 0 talents spec resto pve", sent())

local function hover(text)
    local button = find(text)
    button.enter(button)
    return texts()
end

local function heal(entry, who)
    local button = find(entry or "Heal Only")
    button.enter(button)
    click(who or "All Healers")
end

-- Heal Only sends every healer to one member, then adds Heal Everyone Equally.
local EQUAL = ACTIONS:gsub("Heal Only", "Heal Only,Heal Everyone Equally") .. ",Dismiss Bot"
open("party1")
heal()
assert(sent() == "cmd 2 0 focus heal +Botty", sent())
assert(open("party1") == EQUAL, texts())
click("Heal Everyone Equally")
assert(sent() == "cmd 2 0 focus heal clear")
assert(open("party1") == ACTIONS .. ",Dismiss Bot", texts())
roster("bot 2 31 Botty", "focus 2 1") -- the server says it heals me
open("party1")
assert(find("Heal Only") and find("Heal Everyone Equally"), "someone else is the target")
open("player")
hover("Heal Me Only")
assert(find("All Healers").checked and find("Botty").checked, "already the target")
assert(find("Heal Everyone Equally"))
open("party1")
local before = #env.sent
heal()
assert(since(before) == "cmd 2 0 focus heal clear;cmd 2 0 focus heal +Botty", since(before))
roster("bot 2 31 Botty", "focus 2 2", "focus 2 1") -- several targets: none is the only one
open("party1")
assert(find("Heal Only"))
-- One healer by name; the others are left alone.
UnitClass = function() end
party = 2
roster("bot 2 11 Botty", "bot 3 11 Mender")
open("party1")
local entry = find("Heal Only")
entry.enter(entry)
assert(texts() == "All Healers,Botty,Mender", texts())
before = #env.sent
click("Mender")
assert(since(before) == "cmd 3 0 focus heal +Botty", since(before))
open("party1")
entry = find("Heal Only")
entry.enter(entry)
assert(texts() == "All Healers,Botty,Mender", texts())
assert(find("Mender").checked and not find("Botty").checked and not find("All Healers").checked)
party = 1
-- A player in the group who is not a bot.
party = 2
roster("bot 2 15 Botty")
assert(open("party2") == "Combat,Heal Only", texts())
heal()
assert(sent() == "cmd 2 0 focus heal +Me", sent())
assert(open("party2") == "Combat,Heal Only,Heal Everyone Equally", texts())
click("Heal Everyone Equally")
assert(sent() == "cmd 2 0 focus heal clear")
roster("bot 2 3 Botty")
assert(open("party2") == "", "no healer")
party = 1
roster("bot 2 15 Botty")

-- Save mana goes by talent tree: a holy paladin off-healing (no healer flag) has it, protection does not.
UnitClass = function() return "Paladin", "PALADIN" end
roster("bot 2 " .. 3 + 64 .. " Botty")
open("party1")
assert(not pcall(find, "Save Mana"), "protection")
roster("bot 2 " .. 3 + 32 .. " Botty")
for _, unit in ipairs({ "player", "party1" }) do
    open(unit)
    count = #env.sent
    click("Save Mana")
    assert(since(count):find("co %+save mana;cmd %d 1 nc %+save mana"), since(count))
    open(unit)
    assert(not pcall(find, "Save Mana"), "marked before the next roster")
    count = #env.sent
    click("Stop Saving Mana")
    assert(since(count):find("co %-save mana;cmd %d 1 nc %-save mana"), since(count))
end
UnitClass = function() end
roster("bot 2 15 Botty", "bot 4 0 Alt")

-- Recommended settings: reset, then the defaults for the role the bot has after it.
roster("bot 2 15 Botty", "bot 4 0 Alt")
open("party1")
count = #env.sent
click("Use Recommended Settings")
assert(#env.sent == count, "asks first")
accept()
assert(since(count) == "reset 2;bots", since(count))
roster("bot 2 11 Botty") -- a healer once reset
local applied = since(count + 2)
assert(applied == "cmd 2 1 co +avoid aoe,+potions,+racials,+save mana,+cure;"
    .. "cmd 2 1 nc +follow,+food,+quest,+save mana,+cure;cmd 2 1 de +dead", applied)
count = #env.sent
roster("bot 2 15 Botty", "bot 4 0 Alt")
assert(#env.sent == count, "applied once")

-- Roles, by talent tree: nothing to pick for a tree with one role.
local function roles(class, tree, flags)
    UnitClass = function() return class, class end
    roster("bot 2 " .. (flags or 3) + 32 * tree .. " Botty", "bot 4 0 Alt")
    open("party1")
    local ok, role = pcall(find, "Role")
    if not ok then return "" end
    role.enter(role)
    return texts()
end
local function strats(pick)
    local count = #env.sent
    click(pick)
    return since(count)
end
assert(roles("PALADIN", 2, 7) == "", "protection only tanks")
assert(roles("WARRIOR", 3, 7) == "" and roles("DEATHKNIGHT", 1, 7) == "" and roles("MAGE", 1) == "")
assert(roles("DRUID", 1) == "" and roles("PRIEST", 3) == "" and roles("SHAMAN", 2) == "")
assert(roles("PRIEST", 2, 11) == "Heal,Heal + DPS", texts())
assert(strats("Heal + DPS") == "cmd 2 1 co +healer dps")
assert(roles("PRIEST", 2, 11 + 128) == "Heal,Heal + DPS", texts())
assert(roles("PALADIN", 1, 11) == "Heal,Heal + DPS,DPS + Heal", texts())
assert(strats("DPS + Heal") == "cmd 2 1 co -healer dps,+offheal")
roles("PALADIN", 1, 3)
assert(strats("Heal") == "cmd 2 1 co +holy,-healer dps")
assert(roles("PALADIN", 3) == "DPS,DPS + Heal", texts())
assert(strats("DPS + Heal") == "cmd 2 1 co +offheal")
assert(roles("DRUID", 2, 7) == "DPS,DPS + Heal,Tank", texts())
local picked = strats("DPS")
assert(picked == "cmd 2 1 co -offheal,+cat,-pull back,-tank face,+dps assist;cmd 2 1 nc +dps assist", picked)
open("party1")
assert(not pcall(find, "Heal Only"))
roster("bot 2 15 Botty", "bot 4 0 Alt")
-- Class choices: under the class's name, above Combat, each a submenu.
local function choose(class, entry, pick)
    UnitClass = function() return "Name of " .. class, class end
    local top = open("party1")
    assert(top:find("Formation,Name of " .. class .. ",", 1, true) and top:find(entry .. ".-,Combat,"), top)
    local button = find(entry)
    button.enter(button)
    local count = #env.sent
    click(pick)
    return since(count)
end
assert(choose("PALADIN", "Blessing", "Kings") == "cmd 2 1 nc +bkings")
assert(choose("PALADIN", "Aura", "Devotion") == "cmd 2 1 co +barmor;cmd 2 1 nc +barmor")
assert(choose("WARLOCK", "Soulstone", "Healer") == "cmd 2 1 nc +ss healer")
assert(not open("player"):find("Soulstone"), "one bot only")
UnitClass = function() end
roster("bot 2 15 Botty", "bot 4 0 Alt")

-- Mine, as leader: the group, then who to add or dismiss.
assert(open("player") == ACTIONS:gsub("Bags,Spellbook,Quests,Professions,", ""):gsub("Specialization,", ""):gsub("Heal Only", "Heal Me Only") .. ",Add Alt,Dismiss All", texts())
click("Add Alt")
assert(sent() == "add 4")
open("player")
click("Dismiss All")
assert(sent() == "remove 0")

-- Dead bots get the way back.
UnitIsDead = function(unit) return unit == "party1" end
open("party1")
click("Release Spirit")
assert(sent() == "cmd 2 0 release")
UnitIsGhost = UnitIsDead
UnitIsDead = function() end
open("player")
assert(not pcall(find, "Release Spirit"))
click("Revive at Healer")
assert(sent() == "cmd 0 0 revive")
UnitIsGhost = function() end

-- Targets: every bot at once. Tank commands only here.
assert(open("target") == "Attack,Tank Attack,Pull", texts())
click("Attack")
assert(sent() == "cmd 0 0 attack")
leader = false
open("target")
click("Pull")
assert(sent() == "cmd 2 0 pull", "not leading: bot by bot")
leader = true

units.target = 50 -- a friendly NPC
env.fire("PLAYER_TARGET_CHANGED")
assert(sent() == "npc")
local function npc(services)
    env.server("npc")
    if services then env.server("npc 2 " .. services) end
    env.server("npc end")
end
npc()
assert(open("target") == "", "nothing to do with this NPC")
npc(31)
assert(open("target") == "Run Errands,Set Hearthstone Here", texts())
count = #env.sent
click("Run Errands")
assert(since(count) == "cmd 2 0 talk;cmd 2 0 accept *;cmd 2 0 equip upgrade;cmd 2 0 s vendor;cmd 2 0 repair", since(count))
open("target")
click("Set Hearthstone Here")
assert(sent() == "cmd 2 0 home")
npc(12)
assert(open("target") == "Run Errands", texts())
env.fire("PLAYER_TARGET_CHANGED")
assert(open("target") == "", "the last NPC's services are forgotten")

-- The NPC is asked about only with a bot to command, and again when the first one appears.
roster()
count = #env.sent
env.fire("PLAYER_TARGET_CHANGED")
assert(#env.sent == count, "no bots, nothing to ask")
open("party1")
roster("bot 2 3 Botty")
assert(sent() == "npc")
npc()

-- Healer entries show only for healers.
open("party1")
assert(not pcall(find, "Heal Only"))
assert(not pcall(find, "Combat"), "no empty heading")
assert(find("Dismiss Bot"))
CloseDropDownMenus()
assert(show("player", 2, "LOOT_METHOD") == "", "another submenu is left alone")

party = 0
assert(open("player") == "Manage,Dismiss Botty", texts())
click("Dismiss Botty")
assert(sent() == "remove 2")
assert(open("target") == "")
party, leader = 1, false
assert(open("player") == "", "not the leader")

-- With ElvUI skinning dropdowns, the submenu is skinned as it opens.
leader = true
local skinned, highlighted = {}, 0
ElvUI = { { private = { skins = {} }, GetModule = function()
    return { HandleButtonHighlight = function() highlighted = highlighted + 1 end }
end } }
DropDownList1MenuBackdrop = { template = "Transparent" }
for _, suffix in ipairs({ "Backdrop", "MenuBackdrop" }) do
    local name = "DropDownList2" .. suffix
    _G[name].SetTemplate = function(_, template) skinned[name] = template end
    _G[name].template = false
end
for _, suffix in ipairs({ "Backdrop", "MenuBackdrop" }) do
    local name = "DropDownList3" .. suffix
    _G[name].SetTemplate = function(_, template) skinned[name] = template end
    _G[name].template = false
end
open("player")
assert(skinned.DropDownList2MenuBackdrop == "Transparent" and highlighted == lists[2].numButtons)
roster("bot 2 15 Botty")
open("party1")
spec = find("Specialization")
spec.enter(spec)
assert(skinned.DropDownList3MenuBackdrop == "Transparent")
-- GUIDs are hex: letters count too.
CloseDropDownMenus()
units.party2 = 0xABCDEF
roster("bot 11259375 3 Hexa")
open("party2")
click("Hold Position")
assert(sent() == "cmd 11259375 0 stay", sent())
-- A bot's quests, from the server, each with its own submenu.
CloseDropDownMenus()
units.party1 = 2
roster("bot 2 3 Botty")
open("party1")
assert(hover("Quests") == "Loading...")
assert(sent() == "quests 2", sent())
env.server("bots end") -- the reply to the request the menu made
env.server("quests 2")
env.server("quest 7 1 Kobold Camp Cleanup")
env.server("quest 9 0 The Fargodeep Mine")
env.server("quests end")
assert(texts() == "Kobold Camp Cleanup,The Fargodeep Mine", texts())
assert(hover("The Fargodeep Mine") == "Abandon", texts())
assert(hover("Kobold Camp Cleanup") == "Abandon,Share", texts())
click("Share")
assert(sent() == "cmd 2 0 share 7", sent())
open("party1")
hover("Quests")
env.server("quests 2")
env.server("quest 7 1 Kobold Camp Cleanup")
env.server("quests end")
hover("Kobold Camp Cleanup")
local count = #env.sent
click("Abandon")
assert(#env.sent == count and asked[2]:find("Kobold", 1, true), "asks first")
accept()
assert(sent() == "cmd 2 0 drop 7", sent())

-- Abandoning my own quest offers it to the bots on it, and only those.
local on = true
GetQuestLogSelection = function() return 1 end
GetQuestLink = function() return "|cffffff00|Hquest:7:5|h[Kobold Camp Cleanup]|h|r" end
GetAbandonQuestName = function() return "Kobold Camp Cleanup" end
IsUnitOnQuest = function(_, unit) return on and unit == "party1" end
asked, count = nil, #env.sent
env.hooks.SetAbandonQuest()
assert(not asked, "not before I confirm")
env.hooks.AbandonQuest()
assert(asked[2]:find("Kobold", 1, true) and #env.sent == count)
accept()
assert(since(count) == "cmd 2 0 drop 7", since(count))
asked, on = nil, false
env.hooks.SetAbandonQuest()
env.hooks.AbandonQuest()
assert(not asked, "no bot is on it")

-- The active choice is checked, from the roster's state or from what was just picked.
UnitClass = function() return "Paladin", "PALADIN" end
party = 2
units.party2 = 3
local function state()
    roster("bot 2 35 Botty", "bot 3 35 Mender",
        "has 2 co ,barmor,cat,", "has 2 nc ,follow,", "has 2 nc ,bkings,barmor,", "formation 2 arrow",
        "has 3 co ,offheal,", "has 3 nc ,stay,bmight,", "formation 3 near")
end
local function checked(...)
    local out = {}
    for i = 1, deepest().numButtons do
        local button = deepest().buttons[i]
        if button.checked then out[#out + 1] = button.label end
    end
    return table.concat(out, ",")
end
local function submenu(unit, text)
    open(unit)
    hover(text)
    return checked()
end
state()
open("party1")
assert(checked() == "Follow Me", checked())
assert(submenu("party1", "Blessing") == "Kings", checked())
assert(submenu("party1", "Aura") == "Devotion", checked())
assert(submenu("party1", "Formation") == "Arrow", checked())
assert(submenu("party1", "Role") == "Heal", checked())
-- The group: whatever any bot has.
open("player")
assert(checked() == "Follow Me,Hold Position", checked())
assert(submenu("player", "Formation") == "Near,Arrow", checked())
-- A pick is checked before the next roster, which then wins; picking it again sends it again.
click("Line")
assert(submenu("player", "Formation") == "Line", checked())
assert(submenu("party1", "Blessing") == "Kings")
click("Might")
assert(submenu("party1", "Blessing") == "Might", checked())
click("Might")
assert(sent() == "cmd 2 1 nc +bmight")
open("party1")
click("Hold Position")
open("party1")
assert(checked() == "Hold Position", checked())
state()
assert(submenu("party1", "Formation") == "Arrow", checked())
-- The spec that fits.
open("party1")
hover("Specialization")
env.server("bots end")
env.server("specs 2 2")
env.server("spec 1 holy pve")
env.server("spec 2 ret pve")
env.server("active ret pve")
env.server("specs end")
assert(checked() == "Retribution", checked())
-- Fleeing bots follow too, but only Fall Back is checked.
roster("bot 2 35 Botty", "has 2 nc ,follow,passive,")
open("party1")
assert(checked() == "Fall Back", checked())
click("Follow Me")
open("party1")
assert(checked() == "Follow Me", checked())
click("Fall Back")
open("party1")
assert(checked() == "Fall Back", checked())
-- Dungeon: only on the bot tank that reports a run, and only in a dungeon.
local function dc(message, sender) env.fire("CHAT_MSG_ADDON", "DC", message, "PARTY", sender or "Botty") end
local function has(text) return ("," .. open("party1") .. ","):find("," .. text .. ",", 1, true) ~= nil end
local function status(on, state) dc("STATUS\t" .. on .. "\t7\tRend\t\t0\t" .. state .. "\t\t0\t0") end
roster("bot 2 39 Botty")
status(1, "moving")
assert(not has("Dungeon"), "not in a dungeon")
IsInInstance = function() return 1, "party" end
env.fire("PLAYER_ENTERING_WORLD")
assert(not has("Dungeon"), "no status yet")
status(0, "off")
assert(has("Dungeon") and has("Start Clearing") and not has("Stop Clearing") and not has("Pause Clearing") and not has("Go to Boss") and not has("Skip Next Boss") and not has("Pull Mode"))
click("Start Clearing")
assert(env.sent[#env.sent - 1] == "CMD\ton" and sent() == "CMD\tstatus\taddon")
status(1, "moving")
assert(has("Stop Clearing") and has("Pause Clearing") and has("Skip Next Boss") and not has("Start Clearing") and not has("Resume Clearing"))
click("Pause Clearing")
assert(env.sent[#env.sent - 1] == "CMD\tpause\tpause")
status(1, "paused")
assert(has("Resume Clearing") and not has("Pause Clearing"))
open("party1")
local count = #env.sent
click("Stop Clearing")
assert(asked[2] == "Stop clearing the dungeon?" and #env.sent == count, "off waits for the confirmation")
accept()
assert(env.sent[#env.sent - 1] == "CMD\toff")
open("party1")
assert(sent() ~= "CMD\tskip")
click("Skip Next Boss")
local before = #env.sent
dc("BOSS_START")
dc("BOSS\t7\t0\tRend\talive\t1\t2\t3\t\t")
dc("BOSS\t8\t1\tGyth\tdead\t1\t2\t3\t\t")
dc("BOSS\t9\t2\tDrak\tskipped\t1\t2\t3\t\t")
dc("BOSS\t10\t99\tEvent: Gong\talive\t0\t0\t0\t")
dc("BOSS_END")
assert(#env.sent == before, "skip waits for the confirmation")
open("party1")
hover("Go to Boss")
assert(texts() == "Rend,Drak (skipped)", texts())
before = #env.sent
click("Drak (skipped)")
assert(asked[2] == "Head for Drak?" and #env.sent == before, "go waits for the confirmation")
accept()
assert(env.sent[#env.sent - 1] == "CMD\tgo\t9")
status(1, "moving")
open("party1")
hover("Pull Mode")
assert(texts() == "Leeroy,Advanced,Dynamic" and checked() == "Leeroy", texts())
click("Dynamic")
assert(env.sent[#env.sent - 1] == "CMD\tpull\tdynamic")
dc("STATUS\t1\t7\tRend\t\t0\tmoving\t\t2\t0")
open("party1")
hover("Pull Mode")
assert(checked() == "Dynamic", checked())
roster("bot 2 35 Botty", "has 2 nc ,follow,passive,")
IsInInstance = function() end
env.fire("PLAYER_ENTERING_WORLD")

-- With ElvUI, the third list gets its check boxes, which ElvUI itself leaves out.
local nop, boxes = function() end, 0
local function check()
    local backdrop = { Show = function(self) self.shown = true end, Hide = function(self) self.shown = false end }
    return { Size = nop, Point = nop, SetTexture = nop, SetVertexColor = nop,
        CreateBackdrop = function(self) self.backdrop, boxes = backdrop, boxes + 1 end }
end
for i = 1, UIDROPDOWNMENU_MAXBUTTONS do
    _G["DropDownList3Button" .. i .. "Check"], DropDownList3.buttons[i].isSkinned = check(), nil
end
hooksecurefunc = nop
DropDownList1MenuBackdrop.template = "Transparent"
DropDownList3Backdrop.template, DropDownList3MenuBackdrop.template = "Transparent", "Transparent"
ElvUI = { { media = {}, private = { skins = { dropdownCheckBoxSkin = true } },
    GetModule = function() return { HandleButtonHighlight = nop } end } }
submenu("party1", "Formation")
assert(boxes == 9 and DropDownList3Button1.check.backdrop.shown, boxes)
submenu("party1", "Formation")
assert(boxes == 9, "skinned once")

print("ok")
