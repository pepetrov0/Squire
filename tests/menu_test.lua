-- Run from the repo root: lua5.1 tests/menu_test.lua
-- Drives Squire/Menu.lua through the unit menus.
local env = dofile("tests/stubs.lua")

local menu, units = {}, { player = 1, party1 = 2, party2 = 3, target = 99 }
local hook, party, leader = nil, 1, true
UnitPopupMenus = {}
local popup
StaticPopup_Show = function(which, text, _, data) popup = { which = which, text = text, data = data } end
UnitInParty = function(unit) return unit ~= "target" end
UnitInRaid = function() end
UnitCanAttack = function(_, unit) return unit == "target" and units.target == 99 end
UIDropDownMenu_Initialize = function(frame, f) frame.initialize = f end
ToggleDropDownMenu = function(_, _, frame) menu = {} frame.initialize() end
hooksecurefunc = function(_, f) hook = f end
UIDropDownMenu_CreateInfo = function() return {} end
UIDropDownMenu_AddButton = function(info) menu[#menu + 1] = info end
CloseDropDownMenus = function() end
UnitIsPlayer = function(unit) return unit ~= "target" end
UnitIsUnit = function(a, b) return a == b end
UnitGUID = function(unit) return format("0x%016X", units[unit]) end
GetNumRaidMembers = function() return 0 end
GetNumPartyMembers = function() return party end
IsPartyLeader = function() return leader end
strsub = string.sub
env.load("Squire/Menu.lua")

local function texts()
    local list = {}
    for i, info in ipairs(menu) do list[i] = info.text end
    return table.concat(list, ",")
end

local function hover(unit, level, value)
    menu = {}
    UIDROPDOWNMENU_MENU_LEVEL, UIDROPDOWNMENU_MENU_VALUE = level, value
    hook(nil, nil, unit)
    return texts()
end

-- The unit menu gets one entry; returns what its submenu holds.
local function open(unit)
    local top = hover(unit, 1)
    if top == "" then return "" end
    assert(top == "Squire" and menu[1].hasArrow, top)
    return hover(unit, 2, "SQUIRE")
end

local function click(text)
    for _, info in ipairs(menu) do
        if info.text == text then return info.func(nil, info.arg1) end
    end
    error("no entry " .. text)
end
env.fire("PARTY_MEMBERS_CHANGED")
env.tick() -- 0.02s: still waiting
assert(#env.sent == 0)
for _ = 1, 60 do env.tick() end
assert(#env.sent == 1 and env.sent[1] == "bots")
env.server("bots")
env.server("bot 2 3 Botty")
env.server("bot 4 0 Alt")
env.server("bots end")
assert(not env.events.events.CHAT_MSG_ADDON, "listens only for a reply")

local CATEGORIES = "Follow Me,Hold Position,Attack,Movement...,Combat...,Activities...,Items and Talents...,Recovery...,Group..."
local function sent() return env.sent[#env.sent] end

-- A bot: its categories, each a popup.
assert(open("party1") == CATEGORIES .. ",Dismiss Bot", texts())
click("Hold Position")
assert(sent() == "stay 2")
open("party1")
click("Movement...")
assert(texts() == "Movement,Fall Back,Run Away,Summon to Me,Formation...,Spread Out...", texts())
click("Formation...")
click("Arrow")
assert(sent() == "formation 2 7")
assert(open("party2") == "", "not a bot")

open("party1")
click("Group...")
assert(texts() == "Group,Ready Check,Rebuff,Leave Group,Reply Channel...", texts())
click("Leave Group")
assert(sent() == "leave 2", "one bot leaves without asking")

-- Mine, as leader: the whole group, asking before the drastic ones.
assert(open("player") == CATEGORIES .. ",Bots,Add Alt Bot...,Dismiss Bot...")
click("Recovery...")
click("Die")
assert(popup.which == "SQUIRE_CONFIRM" and popup.data == "wipe 0")
open("player")
click("Items and Talents...")
assert(not texts():find("Talent Spec"), "specs differ by class")

-- Numbers are asked for.
open("player")
click("Combat...")
click("Range...")
click("Heal")
assert(popup.data[1] == "range 0 2" and popup.data[2] == 100)
local dialog = StaticPopupDialogs.SQUIRE_NUMBER
dialog.OnAccept({ editBox = { GetText = function() return "30" end } }, popup.data)
assert(sent() == "range 0 2 30")
local count = #env.sent
dialog.OnAccept({ editBox = { GetText = function() return "101" end } }, popup.data)
assert(#env.sent == count, "out of range")

-- Talent specs come from the server.
open("party1")
click("Items and Talents...")
click("Talent Spec...")
assert(sent() == "specs 2")
env.server("bots end") -- the reply to the request the menu made
env.server("specs 2")
env.server("spec 1 arms pve")
env.server("specs end")
assert(texts() == "Talent Spec,arms pve", texts())
click("arms pve")
assert(sent() == "spec 2 1")

open("player")
click("Add Alt Bot...")
assert(texts() == "Add Alt Bot,Alt")
click("Alt")
assert(sent() == "add 4")
open("player")
click("Dismiss Bot...")
assert(texts() == "Dismiss Bot,All in my group,Botty")

-- Targets: everyone, or one bot.
assert(open("target") == "All Bots,Attack,Tank Attack,Pull,Max DPS,One Bot,Botty...", texts())
click("Attack")
assert(sent() == "attack 0")
click("Botty...")
click("Pull")
assert(sent() == "pull 2")
units.target = 50 -- a friendly NPC
assert(open("target") == "All Bots,Talk / Turn In Quests,Accept All Quests,Set Hearthstone Here,"
    .. "Sell Junk,Sell Unneeded Items,Repair,One Bot,Botty...", texts())
assert(hover("player", 2, "LOOT_METHOD") == "", "another submenu is left alone")

party = 0
assert(open("player") == "Bots,Add Alt Bot...,Dismiss Bot...", "solo: nobody to command")
assert(open("target") == "")
party, leader = 1, false
assert(open("player") == "", "not the leader")
