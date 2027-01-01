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
local ACTIONS = "Movement,Follow Me,Hold Position,Fall Back,Summon to Me,Combat,Heal Me First,"
    .. "Recovery,Rest and Rebuff,Manage,Equip Upgrades,Maintenance,Use Recommended Settings"
assert(open("party1") == ACTIONS .. ",Dismiss Bot", texts())
for i = 1, deepest().numButtons do
    local button = deepest().buttons[i]
    assert(not button.func or button.help, button.label) -- headings have neither
end
click("Hold Position")
assert(sent() == "cmd 2 stay")
assert(open("party2") == "", "not a bot")
open("party1")
local count = #env.sent
click("Rest and Rebuff")
assert(since(count) == "cmd 2 rebuff;cmd 2 eat;cmd 2 drink", since(count))

open("party1")
click("Equip Upgrades")
assert(sent() == "cmd 2 equip upgrade")
open("party1")
click("Maintenance")
assert(sent() == "cmd 2 maintenance")

-- The heal entry is one line, showing the way back once used.
open("party1")
click("Heal Me First")
assert(sent() == "cmd 2 focus heal +Me")
assert(open("party1") == ACTIONS:gsub("Heal Me First", "Heal Everyone Equally") .. ",Dismiss Bot", texts())
click("Heal Everyone Equally")
assert(sent() == "cmd 2 focus heal clear")
assert(open("party1") == ACTIONS .. ",Dismiss Bot", texts())
roster("bot 2 31 Botty") -- the server says it favours someone
open("party1")
assert(find("Heal Everyone Equally"))

-- Recommended settings: reset, then the defaults for the role the bot has after it.
roster("bot 2 15 Botty", "bot 4 0 Alt")
open("party1")
count = #env.sent
click("Use Recommended Settings")
assert(since(count) == "reset 2;bots", since(count))
roster("bot 2 11 Botty") -- a healer once reset
local applied = since(count + 2)
assert(applied:find("strat 2 1 1 avoid aoe", 1, true) and applied:find("strat 2 1 1 save mana", 1, true), applied)
assert(not applied:find("tank assist", 1, true), applied)
count = #env.sent
roster("bot 2 15 Botty", "bot 4 0 Alt")
assert(#env.sent == count, "applied once")

-- Mine, as leader: the group, then who to add or dismiss.
assert(open("player") == ACTIONS .. ",Add Alt,Dismiss All", texts())
click("Add Alt")
assert(sent() == "add 4")
open("player")
click("Dismiss All")
assert(sent() == "remove 0")

-- Dead bots get the way back.
UnitIsDead = function(unit) return unit == "party1" end
open("party1")
click("Release Spirit")
assert(sent() == "cmd 2 release")
UnitIsGhost = UnitIsDead
UnitIsDead = function() end
open("player")
assert(not pcall(find, "Release Spirit"))
click("Revive at Healer")
assert(sent() == "cmd 0 revive")
UnitIsGhost = function() end

-- Targets: every bot at once. Tank commands only here.
assert(open("target") == "Attack,Tank Attack,Pull", texts())
click("Attack")
assert(sent() == "cmd 0 attack")
leader = false
open("target")
click("Pull")
assert(sent() == "cmd 2 pull", "not leading: bot by bot")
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
assert(since(count) == "cmd 2 talk;cmd 2 accept *;cmd 2 equip upgrade;cmd 2 s gray;cmd 2 repair", since(count))
open("target")
click("Set Hearthstone Here")
assert(sent() == "cmd 2 home")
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
assert(not pcall(find, "Heal Me First"))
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
ElvUI = { { GetModule = function()
    return { HandleButtonHighlight = function() highlighted = highlighted + 1 end }
end } }
DropDownList1MenuBackdrop = { template = "Transparent" }
for _, suffix in ipairs({ "Backdrop", "MenuBackdrop" }) do
    local name = "DropDownList2" .. suffix
    _G[name].SetTemplate = function(_, template) skinned[name] = template end
    _G[name].template = false
end
open("player")
assert(skinned.DropDownList2MenuBackdrop == "Transparent" and highlighted == lists[2].numButtons)
print("ok")
