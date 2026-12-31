-- Bot actions in the unit menus, under one Squire entry: a bot's own menu acts on it, mine (as
-- leader) on the whole group, and a target's on whichever of the two I pick.
-- 3.3.5 unit menus break on a third level, so every level below the Squire entry is filled and
-- shown here, in the client's own dropdown lists, when the mouse enters their entry.
-- Menus and rosters are rebuilt often, so buttons carry plain values and nothing is built per button.

-- A command is { verb, label, help }. Extra fields:
--   when(guid)     whether it is offered; guid 0 is the whole group
--   confirm        ask first when it goes to the whole group, or "always"
--   choices        { label, ... }: a submenu picks one, sent as its number
--   helps          the tooltip of each choice
--   fill           fill(level, guid, command) adds the entries of its submenu
--   ask(guid)      asks for more in a dialog
local grouped -- whether the bot of the open menu is in my group

local function Single(guid) return guid ~= 0 end
local function InGroup() return GetNumRaidMembers() > 0 or GetNumPartyMembers() > 0 end

local function Leading()
    if GetNumRaidMembers() > 0 then return IsRaidLeader() end
    return IsPartyLeader()
end

local AskWait, FillRange, FillFocus, FillSpecs -- defined below

local follow = { "follow", "Follow Me", "Follow me again." }
local attack = { "attack", "Attack", "Attack my target." }
local tankattack = { "tankattack", "Tank Attack", "Tanks engage. Other roles ignore this." }
local pull = { "pull", "Pull", "The tank pulls my target." }
local maxdps = { "maxdps", "Max DPS", "Damage dealers stop holding back: no threat or mana saving." }
local talk = { "talk", "Talk / Turn In Quests", "Talk to my target and turn in finished quests." }
local accept = { "accept", "Accept All Quests", "Accept every quest offered by those nearby." }
local home = { "home", "Set Hearthstone Here", "Make a nearby innkeeper's inn your home." }
local sellgray = { "sellgray", "Sell Junk", "Sell grey items to a nearby vendor." }
local sellvendor = { "sellvendor", "Sell Unneeded Items",
    "Sell whatever the bot judges vendor or auction goods. This can include better than grey items." }
local repair = { "repair", "Repair", "Repair at a nearby vendor." }

-- Flat categories are sections of the Squire submenu; the rest are submenus, so it fits the screen.
local CATEGORIES = {
    { "Movement", flat = true,
        follow, { "stay", "Hold Position", "Stay where you are now." },
        { "flee", "Fall Back", "Stop fighting and follow me, until told to do something else." },
        { "runaway", "Run Away", "Run from danger." },
        { "summon", "Summon to Me", "Teleport to where I am." },
        { "formation", "Formation", "How bots arrange themselves around me.",
            choices = { "Chaos", "Near", "Queue", "Circle", "Line", "Shield", "Arrow", "Melee", "Far" },
            helps = {
                "Loosely around me, shifting every few seconds. The default.",
                "Each holds a set spot close around me.",
                "Follow one another in single file.",
                "Ring their target, or me when they have none.",
                "Side by side in a line with me in the middle.",
                "Tanks in front, everyone else behind.",
                "An arrowhead: tanks first, then melee, ranged and healers.",
                "Follow the group leader.",
                "Hang back, and move only when I get far away.",
            } },
        { "disperse", "Spread Out", "Keep a distance from each other.",
            choices = { "Enable", "Disable", "Further apart", "Closer together" },
            helps = { "Start keeping a distance from each other.", "Stop keeping apart.",
                "Widen the gap between bots.", "Narrow the gap between bots." } } },
    { "Combat", flat = true,
        attack, tankattack, pull, maxdps,
        { "focus", "Focus Heal", "Healers favour the group members picked here. Each pick adds one.", fill = function(...) FillFocus(...) end },
        { "range", "Range", "How far away to cast, heal, shoot or flee.", fill = function(...) FillRange(...) end },
        { "waitattack", "Wait Before Attacking", "Give the tank a head start.", ask = function(guid) AskWait(guid) end } },
    { "Activities", flat = true,
        { "grind", "Hunt Nearby", "Look for nearby enemies and fight them." },
        talk, accept, home },
    { "Items and Talents",
        { "maintenance", "Maintenance", "Restock, repair and catch up on upkeep, if the server allows it." },
        { "upgrade", "Equip Upgrades", "Equip better gear from the bags." },
        sellgray, sellvendor, repair,
        { "specs", "Talent Spec", "Switch to one of the premade specs for its class.", when = Single,
            fill = function(...) FillSpecs(...) end } },
    { "Recovery",
        { "release", "Release Spirit", "Release after dying." },
        { "revive", "Revive at Healer", "Revive at the spirit healer." },
        { "eat", "Eat", "Eat to recover health." },
        { "drink", "Drink", "Drink to recover mana." },
        { "wipe", "Die", "The bot kills itself, to reset a fight.", confirm = "always" } },
    { "Group",
        { "ready", "Ready Check", "Report whether you are ready." },
        { "rebuff", "Rebuff", "Cast buffs again." },
        { "invite", "Invite Me", "The bot invites me to its group.",
            when = function(guid) return Single(guid) and not grouped end },
        { "leave", "Leave Group", "Leave the group.", confirm = true,
            when = function() return grouped end },
        { "giveleader", "Give Me Leader", "Hand group leadership to me. Alt bots only.",
            when = function(guid) return Single(guid) and grouped and not Leading() end },
        { "chat", "Reply Channel", "Where bots answer.", choices = { "Whisper", "Party", "Guild", "Raid" },
            helps = { "Answer me in whispers.", "Answer in party chat.", "Answer in guild chat.",
                "Answer in raid chat." } } },
}

-- What a target's menu offers.
local ENEMY = { attack, tankattack, pull, maxdps }
local FRIEND = { talk, accept, home, sellgray, sellvendor, repair }

-- Button texts, built once.
for _, category in ipairs(CATEGORIES) do
    for i = 2, #category do
        local command = category[i]
        command.text = command[2] .. (command.ask and "..." or "")
    end
end
for _, command in ipairs(ENEMY) do command.text = command[2] end
for _, command in ipairs(FRIEND) do command.text = command[2] end

-- [verb] = { label, help, whether a character with these flags is listed }
local ROSTER = {
    add = { "Add Alt Bot", "Log in one of my other characters as a bot.", function(flags) return flags == 0 end },
    remove = { "Dismiss Bot", "Log a bot out.", function(flags) return flags >= 2 end },
}

-- [guid] = its "bot" message. Two tables are reused in turn, so a roster allocates next to nothing.
local bots, spare, incoming = {}, {}, nil

-- Flags: 1 may command, 2 added by me, 0 my offline character (or not in the roster).
local function Flags(guid) return bots[guid] and tonumber(strmatch(bots[guid], "^bot %d+ (%d)")) or 0 end
local function Name(guid) return bots[guid] and strmatch(bots[guid], "(%S+)$") or "" end

local events = CreateFrame("Frame")

local function Send(message)
    SendAddonMessage("SQUIRE", message, "WHISPER", UnitName("player"))
end

local pending = 0 -- replies still expected

local function Request(message)
    pending = pending + 1
    events:RegisterEvent("CHAT_MSG_ADDON")
    Send(message or "bots")
end

local ShowSpecs -- defined below
local specNames = {} -- [guid] = { name, ... }, until the next unit menu
local specs -- the reply being received: { guid, { name, ... } }

-- Roster events come in bursts and each request queries the database, so wait a second.
local delay = CreateFrame("Frame")
delay:Hide()
delay:SetScript("OnUpdate", function(self, elapsed)
    self.left = self.left - elapsed
    if self.left <= 0 then
        self:Hide()
        Request()
    end
end)

events:RegisterEvent("PLAYER_ENTERING_WORLD")
events:RegisterEvent("PARTY_MEMBERS_CHANGED")
events:RegisterEvent("RAID_ROSTER_UPDATE")
events:SetScript("OnEvent", function(_, event, prefix, message, _, sender)
    if event ~= "CHAT_MSG_ADDON" then
        delay.left = 1
        delay:Show()
    elseif prefix ~= "SQUIRE" or sender ~= UnitName("player") then
        return
    elseif message == "bots" then
        incoming = wipe(spare)
    elseif message == "bots end" or message == "specs end" then
        if message == "bots end" then
            if incoming then bots, spare, incoming = incoming, bots, nil end
        elseif specs then
            ShowSpecs(specs[1], specs[2])
            specs = nil
        end
        pending = pending - 1
        if pending <= 0 then
            pending = 0
            events:UnregisterEvent("CHAT_MSG_ADDON")
        end
    elseif strmatch(message, "^specs %d+$") then
        specs = { strmatch(message, "%d+"), {} }
    elseif specs and strmatch(message, "^spec ") then
        local index, name = strmatch(message, "^spec (%d+) (.+)$")
        specs[2][tonumber(index)] = name
    elseif incoming then
        local guid = strmatch(message, "^bot (%d+) %d ")
        if guid then incoming[tonumber(guid)] = message end
    end
end)

local function OnClick(_, message, value)
    Send(value and message .. " " .. value or message)
    CloseDropDownMenus()
end

local info, added = {}, 0 -- the client copies info into the button, so one table serves them all

-- An entry without a func is a title.
local function Add(level, text, help, func, arg1, arg2)
    wipe(info)
    info.text, info.notCheckable = text, 1
    if func then
        info.func, info.arg1, info.arg2 = func, arg1, arg2
        if help then info.tooltipTitle, info.tooltipText, info.tooltipOnButton = text, help, 1 end
    else
        info.isTitle = 1
    end
    added = added + 1
    UIDropDownMenu_AddButton(info, level)
end

local waiting -- the guid whose specs submenu says "Loading..."

-- ElvUI skins new lists and buttons only when the next menu opens, so do it now, the way it
-- skinned the first list.
local function Skin(level)
    local model = DropDownList1MenuBackdrop
    if not (ElvUI and model and model.template) then return end
    local name = "DropDownList" .. level
    for _, suffix in ipairs({ "Backdrop", "MenuBackdrop" }) do
        local backdrop = _G[name .. suffix]
        if not backdrop.template then backdrop:SetTemplate(model.template) end
    end
    local skins = ElvUI[1]:GetModule("Skins")
    for i = 1, _G[name].numButtons do skins:HandleButtonHighlight(_G[name .. "Button" .. i .. "Highlight"]) end
end

-- Shows item.fill(level, guid, item) beside the button.
local function Cascade(button)
    local parent = button:GetParent()
    local level = parent:GetID() + 1
    CloseDropDownMenus(level)
    -- The third and fourth lists may not exist yet. Only AddButton creates them securely: calling
    -- UIDropDownMenu_CreateFrames here taints the client's menus and blocks Set Focus. An entry
    -- without text is the one it accepts on a new list.
    wipe(info)
    UIDropDownMenu_AddButton(info, level)
    local name = "DropDownList" .. level
    local list = _G[name]
    list.numButtons, list.maxWidth = 0, 0
    for i = 1, UIDROPDOWNMENU_MAXBUTTONS do _G[name .. "Button" .. i]:Hide() end

    waiting, added = nil, 0
    button.arg1.fill(level, button.arg2, button.arg1)
    if added == 0 then Add(level, "None") end
    Skin(level)

    _G[name .. "Backdrop"]:Hide()
    _G[name .. "MenuBackdrop"]:Show()
    list:SetScale(parent:GetScale())
    list:ClearAllPoints()
    list:SetPoint("TOPLEFT", button, "TOPRIGHT", 0, 14)
    list:Show()
    -- Flip at the screen edges, as the client does.
    local left, up = list:GetRight() > GetScreenWidth(), list:GetBottom() < 0
    if left or up then
        local v, h, other = up and "BOTTOM" or "TOP", left and "RIGHT" or "LEFT", left and "LEFT" or "RIGHT"
        list:ClearAllPoints()
        list:SetPoint(v .. h, button, v .. other, 0, up and -14 or 14)
    end
end

-- The client reuses its buttons, so each is hooked once and checks what it currently is.
local hooked = {}
local function OnEnter(button)
    if button.func == Cascade then Cascade(button) end
end

local function AddSubmenu(level, text, item, guid)
    wipe(info)
    info.text, info.notCheckable, info.keepShownOnClick = text, 1, 1
    info.func, info.arg1, info.arg2 = Cascade, item, guid
    info.icon = "Interface\\ChatFrame\\ChatFrameExpandArrow" -- hasArrow would open Blizzard's submenu
    added = added + 1
    UIDropDownMenu_AddButton(info, level)
    local list = _G["DropDownList" .. level]
    local button = _G["DropDownList" .. level .. "Button" .. list.numButtons]
    if not hooked[button] then
        hooked[button] = true
        button:HookScript("OnEnter", OnEnter)
    end
end

StaticPopupDialogs["SQUIRE_CONFIRM"] = {
    text = "%s?",
    button1 = YES,
    button2 = NO,
    OnAccept = function(_, message) Send(message) end,
    timeout = 0,
    hideOnEscape = 1,
    whileDead = 1,
}

StaticPopupDialogs["SQUIRE_NUMBER"] = {
    text = "%s",
    button1 = ACCEPT,
    button2 = CANCEL,
    hasEditBox = 1,
    OnShow = function(self) self.editBox:SetText("") end,
    -- data: { message without the number, largest allowed }
    OnAccept = function(self, data)
        local number = tonumber(self.editBox:GetText())
        if number and number >= 0 and number <= data[2] and number % 1 == 0 then Send(data[1] .. " " .. number) end
    end,
    EditBoxOnEnterPressed = function(self) StaticPopup_OnClick(self:GetParent(), 1) end,
    EditBoxOnEscapePressed = function(self) self:GetParent():Hide() end,
    timeout = 0,
    hideOnEscape = 1,
    whileDead = 1,
}

local function AskNumber(text, message, largest)
    CloseDropDownMenus()
    StaticPopup_Show("SQUIRE_NUMBER", text, nil, { message, largest })
end

local function Confirm(text, message)
    CloseDropDownMenus()
    StaticPopup_Show("SQUIRE_CONFIRM", text, nil, message)
end

local RANGES = { "Spell", "Heal", "Shoot", "Flee" }
local RANGE_HELPS = {
    "How far from the target to cast spells.",
    "How far from a group member to heal them.",
    "How far from the target to shoot.",
    "How far to get away when keeping clear of enemies.",
}

local function AskRange(_, i, guid)
    AskNumber(RANGES[i] .. " range in yards (0 for default)", "range " .. guid .. " " .. i, 100)
end

function FillRange(level, guid)
    for i, name in ipairs(RANGES) do Add(level, name, RANGE_HELPS[i], AskRange, i, guid) end
end

function AskWait(guid)
    AskNumber("Seconds to wait before attacking (0 to stop waiting)", "waitattack " .. guid, 99)
end

local RAID, PARTY = {}, { "player", "party1", "party2", "party3", "party4" }
for i = 1, 40 do RAID[i] = "raid" .. i end

-- The group's unit ids, and how many of them are in use.
local function Members()
    local raid = GetNumRaidMembers()
    if raid > 0 then return RAID, raid end
    return PARTY, GetNumPartyMembers() + 1
end

local function Guid(unit) return tonumber(strsub(UnitGUID(unit), -8), 16) end

function FillFocus(level, guid)
    local message = "focus " .. guid
    Add(level, "Nobody in particular", nil, OnClick, message, 0)
    local units, count = Members()
    for i = 1, count do Add(level, (UnitName(units[i])), nil, OnClick, message, Guid(units[i])) end
end

function FillSpecs(level, guid)
    local names = specNames[guid]
    if not names then
        waiting = guid
        Add(level, "Loading...")
        Request("specs " .. guid)
        return
    end
    for i, name in ipairs(names) do Add(level, name, nil, OnClick, "spec " .. guid, i) end
end

-- Refills the submenu if the mouse is still on its entry.
function ShowSpecs(guid, names)
    guid = tonumber(guid)
    specNames[guid] = names
    local list = DropDownList4 -- Squire, Items and Talents, then this
    if waiting ~= guid or not (list and list:IsShown()) then return end
    local _, button = list:GetPoint()
    if button and button.func == Cascade and button.arg2 == guid then Cascade(button) end
end

local function FillChoices(level, guid, command)
    local message = command[1] .. " " .. guid
    for i, choice in ipairs(command.choices) do Add(level, choice, command.helps[i], OnClick, message, i) end
end

for _, category in ipairs(CATEGORIES) do
    for i = 2, #category do
        if category[i].choices then category[i].fill = FillChoices end
    end
end

local function Run(_, command, guid)
    local verb, label = command[1], command[2]
    if command.ask then
        command.ask(guid)
    elseif command.confirm == "always" or command.confirm and guid == 0 then
        Confirm(label .. (guid == 0 and " (all bots)" or ""), verb .. " " .. guid)
    else
        OnClick(nil, verb, guid)
    end
end

-- The commands that apply, from the first one on.
local function AddCommands(level, commands, first, guid)
    for i = first, #commands do
        local command = commands[i]
        if not command.when or command.when(guid) then
            if command.fill then
                AddSubmenu(level, command.text, command, guid)
            else
                Add(level, command.text, command[3], Run, command, guid)
            end
        end
    end
end

local function FillCategory(level, guid, category) AddCommands(level, category, 2, guid) end
for _, category in ipairs(CATEGORIES) do category.fill = FillCategory end

local sorted = {}
local function ByName(a, b) return Name(a) < Name(b) end

local function RemoveAll() Confirm("Dismiss every bot of yours in the group", "remove 0") end

local function FillRoster(level, _, roster)
    local verb, help, listed = roster.verb, roster[2], roster[3]
    wipe(sorted)
    for guid in pairs(bots) do
        if listed(Flags(guid)) then sorted[#sorted + 1] = guid end
    end
    table.sort(sorted, ByName)
    if verb == "remove" and #sorted > 0 and InGroup() then
        Add(level, "All in my group", "Log out every bot of mine in the group.", RemoveAll)
    end
    for _, guid in ipairs(sorted) do Add(level, Name(guid), help, OnClick, verb, guid) end
end
for verb, roster in pairs(ROSTER) do roster.verb, roster.fill = verb, FillRoster end

local function FillBot(level, guid, commands) AddCommands(level, commands, 1, guid) end
ENEMY.fill, FRIEND.fill = FillBot, FillBot

local function AddActions(guid)
    for _, category in ipairs(CATEGORIES) do
        if category.flat then
            Add(2, category[1])
            AddCommands(2, category, 2, guid)
        end
    end
    Add(2, "More")
    for _, category in ipairs(CATEGORIES) do
        if not category.flat then AddSubmenu(2, category[1], category, guid) end
    end
end

-- Whether the unit's menu gets a Squire entry; with fill, also adds its submenu.
local function Offer(unit, fill)
    if not unit then return end
    local mine = UnitIsUnit(unit, "player")
    local guid = UnitIsPlayer(unit) and Guid(unit)
    local flags = guid and Flags(guid) or 0

    if mine then
        if InGroup() and not Leading() then return end
        if fill then
            grouped = true
            if InGroup() then AddActions(0) end
            Add(2, "Bots")
            AddSubmenu(2, ROSTER.add[1], ROSTER.add)
            AddSubmenu(2, ROSTER.remove[1], ROSTER.remove)
        end
        return true
    end

    if flags > 0 then
        if fill then
            grouped = UnitInParty(unit) or UnitInRaid(unit)
            if flags % 2 == 1 then AddActions(guid) end
            if flags >= 2 then Add(2, ROSTER.remove[1], ROSTER.remove[2], OnClick, "remove", guid) end
        end
        return true
    end

    -- Anything else I have targeted: enemies to fight, NPCs to deal with.
    if unit ~= "target" then return end
    local commands = UnitCanAttack("player", unit) and ENEMY or not guid and FRIEND
    if not commands or not InGroup() then return end
    local units, count, found = Members()
    for i = 1, count do
        local bot = Guid(units[i])
        if Flags(bot) % 2 == 1 then
            if not fill then return true end
            if not found then
                found = true
                if Leading() then
                    Add(2, "All Bots")
                    AddCommands(2, commands, 1, 0)
                end
                Add(2, "One Bot")
            end
            AddSubmenu(2, Name(bot), commands, bot)
        end
    end
    return found
end

-- Moves the last entry of the unit menu to just below the title. Only positions change: the
-- client finds its buttons by index.
local function MoveToTop()
    local count = DropDownList1.numButtons
    for i = 2, count do
        local button = _G["DropDownList1Button" .. i]
        local point, relative, relativePoint, x, y = button:GetPoint()
        local rows = i == count and count - 2 or -1
        button:SetPoint(point, relative, relativePoint, x, y + rows * UIDROPDOWNMENU_BUTTON_HEIGHT)
    end
end

-- The entry is one of Squire's own submenus, not a hasArrow one: the client's opener would write
-- UIDROPDOWNMENU_MENU_LEVEL tainted, which blocks Set Focus.
local SQUIRE = { fill = function(_, unit) Offer(unit, true) end }

hooksecurefunc("UnitPopup_ShowMenu", function(_, _, unit)
    if UIDROPDOWNMENU_MENU_LEVEL > 1 then return end
    if Offer(unit) then
        AddSubmenu(1, "Squire", SQUIRE, unit)
        MoveToTop()
    end
    wipe(specNames)
    if unit then Request() end -- for the next time a menu opens
end)
