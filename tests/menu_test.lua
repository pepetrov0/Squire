-- Run from the repo root: lua5.1 tests/menu_test.lua
-- Drives Squire/Menu.lua through the unit menus.
local env = dofile("tests/stubs.lua")

local units = { player = 1, party1 = 2, party2 = 3, target = 99 }
local party, leader = 1, true
env.loadMenu()
local lists = env.lists
local popup
StaticPopup_Show = function(which, text, _, data) popup = { which = which, text = text, data = data } end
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
local hover -- defined below
local function open(unit)
    CloseDropDownMenus()
    local top = show(unit, 1)
    if top == "Name,Cancel" then return "" end
    assert(top == "Name,Cancel,Squire", top)
    local squire, cancel = lists[1].buttons[3], lists[1].buttons[2]
    assert(squire.y == -31 and cancel.y == -47, "Squire comes first")
    -- hasArrow would have the client open it, tainting UIDROPDOWNMENU_MENU_LEVEL
    assert(not squire.hasArrow, "opened by Squire")
    return hover("Squire")
end

local function find(text)
    for level = #lists, 1, -1 do
        for i = 1, lists[level].shown and lists[level].numButtons or 0 do
            local button = lists[level].buttons[i]
            if button.label == text then return button, level end
        end
    end
    error("no entry " .. text)
end

-- Moving the mouse onto an entry, which closes the submenus below its list first.
function hover(text)
    local button, level = find(text)
    CloseDropDownMenus(level + 1)
    if button.enter then button.enter(button) end
    return texts()
end

local function click(text)
    local button = find(text)
    button.func(button, button.arg1, button.arg2)
end
env.fire("PARTY_MEMBERS_CHANGED")
env.tick() -- 0.02s: still waiting
assert(#env.sent == 0)
for _ = 1, 60 do env.tick() end
assert(#env.sent == 1 and env.sent[1] == "bots")
env.server("bots")
env.server("bot 2 15 Botty") -- tank and healer, so every command shows
env.server("bot 4 0 Alt")
env.server("bots end")
assert(not env.events.events.CHAT_MSG_ADDON, "listens only for a reply")

local CATEGORIES = "Movement,Follow Me,Hold Position,Fall Back,Run Away,Summon to Me,Formation,Spread Out,"
    .. "Combat,Attack,Tank Attack,Pull,Hunt Nearby,Max DPS,Focus Heal,Range,Wait Before Attacking...,"
    .. "Quests,Talk / Turn In Quests,Accept All Quests,Character,Equip Upgrades,Talent Spec,"
    .. "Strategies,In Combat,Out of Combat,While Dead,More,Town,Rest and Buffs,Death,Group"
local function sent() return env.sent[#env.sent] end

-- A bot: its categories, each a popup.
assert(open("party1") == CATEGORIES .. ",Dismiss Bot", texts())
click("Hold Position")
assert(sent() == "stay 2")
open("party1")
hover("Formation")
-- every option explains itself
for _, submenu in ipairs({ "Formation", "Spread Out", "Range" }) do
    hover(submenu)
    local list, seen = deepest(), {}
    for i = 1, list.numButtons do
        local help = list.buttons[i].help
        assert(help and not seen[help], submenu .. " " .. list.buttons[i].label)
        seen[help] = true
    end
end
hover("Formation")
click("Arrow")
assert(sent() == "formation 2 7")
assert(open("party2") == "", "not a bot")

open("party1")
hover("Group")
assert(texts() == "Ready Check,Leave Group,Reply Channel", texts())
click("Leave Group")
assert(sent() == "leave 2", "one bot leaves without asking")

-- Mine, as leader: the whole group, asking before the drastic ones.
assert(open("player") == CATEGORIES:gsub("Talent Spec,", "") .. ",Bots,Add Alt Bot,Dismiss Bot,Unstick,Reset Everything")
hover("Death")
click("Die")
assert(popup.which == "SQUIRE_CONFIRM" and popup.data == "wipe 0")
open("player")
assert(not pcall(find, "Talent Spec"), "specs differ by class")

-- The resets go to every bot; the drastic one asks first.
open("player")
click("Unstick")
assert(sent() == "unstick 0")
open("player")
click("Reset Everything")
assert(popup.data == "resetai 0" and sent() == "bots", "nothing is sent before I confirm")

-- Numbers are asked for.
open("player")
hover("Range")
click("Heal")
assert(popup.data[1] == "range 0 2" and popup.data[2] == 100)
local dialog = StaticPopupDialogs.SQUIRE_NUMBER
dialog.OnAccept({ editBox = { GetText = function() return "30" end } }, popup.data)
assert(sent() == "range 0 2 30")
local count = #env.sent
dialog.OnAccept({ editBox = { GetText = function() return "101" end } }, popup.data)
assert(#env.sent == count, "out of range")

-- Strategies are checkboxes for what the bot says it supports, by category.
open("party1")
hover("In Combat")
assert(sent() == "strats 2" and texts() == "Loading...")
env.server("bots end") -- the reply to the request the menu made
local function reply()
    for _, message in ipairs({ "strats 2", "has threat,food,dps assist,dead,chat,naxx,ret", "has new one",
        "on 1 threat", "on 2 food", "strats end" }) do env.server(message) end
end
reply()
assert(texts() == "Fighting,Other,Reset", texts())
assert(hover("Fighting") == "Watch Threat,Assist on Target", texts())
local threat = find("Watch Threat")
assert(threat.checked and not find("Assist on Target").checked and threat.help)
threat.func(threat, threat.arg1, threat.arg2, false) -- the client passes the new state
assert(sent() == "strat 2 1 0 threat")
hover("Out of Combat")
assert(texts() == "Fighting,Everyday,Other,Reset", texts())
hover("Everyday")
assert(find("Eat and Drink").checked)
hover("While Dead")
assert(texts() == "Recover by Itself,Reset", texts())
hover("In Combat")
assert(hover("Other") == "new one", texts())
hover("Fighting")
assert(not find("Watch Threat").checked, "remembers the click")
local assist = find("Assist on Target")
assist.func(assist, assist.arg1, assist.arg2, true)
assert(sent() == "strat 2 1 1 dps assist" and not lists[3].shown, "one that replaces others closes the menu")
open("party1")
hover("In Combat")
reply() -- a new menu asked again
hover("In Combat")
click("Reset")
assert(sent() == "stratreset 2 1" and not lists[2].shown)

-- Every strategy has one label and help per list.
for _, block in ipairs(SquireStrategies) do
    for i = 3, #block do assert(#block[i][2] > 0 and #block[i][3] > 0, block[i][1]) end
end

-- Talent specs come from the server.
open("party1")
hover("Talent Spec")
assert(sent() == "specs 2" and texts() == "Loading...")
env.server("bots end") -- the reply to the request the menu made
env.server("specs 2 11")
hover("Talent Spec")
env.server("spec 1 resto pve")
env.server("specs end")
assert(texts() == "Restoration Druid - PVE", texts())
click("Restoration Druid - PVE")
assert(sent() == "spec 2 1")

open("player")
hover("Add Alt Bot")
assert(texts() == "Alt")
click("Alt")
assert(sent() == "add 4")
open("player")
hover("Dismiss Bot")
assert(texts() == "All in my group,Botty")

-- Targets: everyone, or one bot.
assert(open("target") == "All Bots,Attack,Tank Attack,Pull,One Bot,Botty", texts())
click("Attack")
assert(sent() == "attack 0")
open("target") -- a click closes the menu
hover("Botty")
click("Pull")
assert(sent() == "pull 2")
units.target = 50 -- a friendly NPC
env.fire("PLAYER_TARGET_CHANGED")
assert(sent() == "npc")
env.server("npc")
env.server("npc end")
assert(open("target") == "", "nothing to do with this NPC")
local function npc(services)
    env.server("npc")
    env.server("npc 2 " .. services)
    env.server("npc end")
end
npc(31)
assert(open("target") == "All Bots,Talk / Turn In Quests,Accept All Quests,Set Hearthstone Here,"
    .. "Sell Junk,Sell Unneeded Items,Repair,One Bot,Botty", texts())
npc(12) -- a vendor who repairs
assert(open("target") == "All Bots,Sell Junk,Sell Unneeded Items,Repair,One Bot,Botty", texts())
assert(hover("Botty") == "Sell Junk,Sell Unneeded Items,Repair", texts())
env.fire("PLAYER_TARGET_CHANGED")
assert(open("target") == "", "the last NPC's services are forgotten")

-- The NPC is asked about only with a bot to command, and again when the first one appears.
env.server("bots")
env.server("bots end")
env.sent = {}
env.fire("PLAYER_TARGET_CHANGED")
assert(#env.sent == 0, "no bots, nothing to ask")
open("party1")
env.sent = {}
env.server("bots")
env.server("bot 2 3 Botty")
env.server("bots end")
assert(sent() == "npc")
env.server("npc")
env.server("npc end")

-- Role commands show only for bots with that role.
env.server("bots")
env.server("bot 2 3 Botty")
env.server("bots end")
open("party1")
for _, text in ipairs({ "Tank Attack", "Pull", "Focus Heal" }) do assert(not pcall(find, text), text) end
open("player")
for _, text in ipairs({ "Tank Attack", "Pull", "Focus Heal" }) do assert(not pcall(find, text), text) end
assert(find("Dismiss Bot"))
CloseDropDownMenus()
assert(show("player", 2, "LOOT_METHOD") == "", "another submenu is left alone")

party = 0
assert(open("player") == "Bots,Add Alt Bot,Dismiss Bot", "solo: nobody to command")
assert(hover("Dismiss Bot") == "Botty", "no group to dismiss from")
assert(open("target") == "")
party, leader = 1, false
assert(open("player") == "", "not the leader")

-- With ElvUI skinning dropdowns, a new submenu is skinned as it opens.
leader = true
local skinned, highlighted = {}, 0
ElvUI = { { GetModule = function()
    return { HandleButtonHighlight = function() highlighted = highlighted + 1 end }
end } }
DropDownList1MenuBackdrop = { template = "Transparent" }
for level = 2, 3 do
    for _, suffix in ipairs({ "Backdrop", "MenuBackdrop" }) do
        local name = "DropDownList" .. level .. suffix
        _G[name].SetTemplate = function(_, template) skinned[name] = template end
        _G[name].template = false
    end
end
open("player")
local rows = lists[2].numButtons
assert(skinned.DropDownList2MenuBackdrop == "Transparent" and highlighted == rows)
hover("Add Alt Bot")
assert(skinned.DropDownList3MenuBackdrop == "Transparent" and highlighted == rows + 1)
