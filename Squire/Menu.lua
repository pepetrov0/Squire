-- Bot actions in the unit menus, under one Squire entry: a bot's own menu acts on it, mine (as
-- leader) on the whole group, and a target's on whichever of the two I pick.
-- Submenus are popups of our own: 3.3.5 unit menus break on a third level.

-- A command is { verb, label, help }. Extra fields:
--   when(context)  whether it is offered
--   confirm        ask first when it goes to the whole group (always, for wipe)
--   choices        { label, ... }: a popup picks one, sent as its number
--   popup(context) opens something else
local function Single(context) return context.guid ~= 0 end

local OpenRange, OpenWait, OpenFocus, OpenSpecs -- defined below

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

-- Used often enough to sit directly in the Squire submenu.
local QUICK = { follow, { "stay", "Hold Position", "Stay where you are now." }, attack }

local CATEGORIES = {
    { "Movement",
        { "flee", "Fall Back", "Stop fighting and follow me, until told to do something else." },
        { "runaway", "Run Away", "Run from danger." },
        { "summon", "Summon to Me", "Teleport to where I am." },
        { "formation", "Formation", "How bots arrange themselves around me.",
            choices = { "Chaos", "Near", "Queue", "Circle", "Line", "Shield", "Arrow", "Melee", "Far" } },
        { "disperse", "Spread Out", "Keep a distance from each other.",
            choices = { "Enable", "Disable", "Further apart", "Closer together" } } },
    { "Combat",
        tankattack, pull, maxdps,
        { "focus", "Focus Heal", "Healers favour one group member.", popup = function(c) OpenFocus(c) end },
        { "range", "Range", "How far away to cast, heal, shoot or flee.", popup = function(c) OpenRange(c) end },
        { "waitattack", "Wait Before Attacking", "Give the tank a head start.", popup = function(c) OpenWait(c) end } },
    { "Activities",
        { "grind", "Hunt Nearby", "Look for nearby enemies and fight them." },
        talk, accept, home },
    { "Items and Talents",
        { "maintenance", "Maintenance", "Restock, repair and catch up on upkeep, if the server allows it." },
        { "upgrade", "Equip Upgrades", "Equip better gear from the bags." },
        sellgray, sellvendor, repair,
        { "specs", "Talent Spec", "Switch to one of the premade specs for its class.", when = Single,
            popup = function(c) OpenSpecs(c) end } },
    { "Recovery",
        { "release", "Release Spirit", "Release after dying." },
        { "revive", "Revive at Healer", "Revive at the spirit healer." },
        { "eat", "Eat", "Eat to recover health." },
        { "drink", "Drink", "Drink to recover mana." },
        { "wipe", "Die", "The bot kills itself, to reset a fight.", confirm = true } },
    { "Group",
        { "ready", "Ready Check", "Report whether you are ready." },
        { "rebuff", "Rebuff", "Cast buffs again." },
        { "invite", "Invite Me", "The bot invites me to its group.",
            when = function(c) return Single(c) and not c.grouped end },
        { "leave", "Leave Group", "Leave the group.", confirm = true,
            when = function(c) return c.grouped end },
        { "giveleader", "Give Me Leader", "Hand group leadership to me. Alt bots only.",
            when = function(c) return Single(c) and c.grouped and not c.leading end },
        { "chat", "Reply Channel", "Where bots answer.", choices = { "Whisper", "Party", "Guild", "Raid" } } },
}

-- What a target's menu offers.
local ENEMY = { attack, tankattack, pull, maxdps }
local FRIEND = { talk, accept, home, sellgray, sellvendor, repair }

-- [verb] = { label, help, whether a character with these flags is listed }
local ROSTER = {
    add = { "Add Alt Bot", "Log in one of my other characters as a bot.", function(flags) return flags == 0 end },
    remove = { "Dismiss Bot", "Log a bot out.", function(flags) return flags >= 2 end },
}

-- [guid] = { flags, name }. Flags: 1 may command, 2 added by me, 0 my offline character.
local bots, incoming = {}, nil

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
        incoming = {}
    elseif message == "bots end" or message == "specs end" then
        if message == "bots end" then
            bots, incoming = incoming or bots, nil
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
        local guid, flags, name = strmatch(message, "^bot (%d+) (%d) (.+)$")
        if guid then incoming[tonumber(guid)] = { tonumber(flags), name } end
    end
end)

local function OnClick(_, message)
    Send(message)
    CloseDropDownMenus()
end

-- An entry without a func is a title.
local function Add(level, text, help, func, arg)
    local info = UIDropDownMenu_CreateInfo()
    info.text, info.notCheckable = text, 1
    if func then
        info.func, info.arg1 = func, arg
        if help then info.tooltipTitle, info.tooltipText, info.tooltipOnButton = text, help, 1 end
    else
        info.isTitle = 1
    end
    UIDropDownMenu_AddButton(info, level)
end

local picker = CreateFrame("Frame", "SquirePicker", UIParent, "UIDropDownMenuTemplate")
picker:Hide()

-- list: { { text, help, func, arg }, ... }
local function FillPicker()
    Add(1, picker.title)
    for _, entry in ipairs(picker.list) do
        Add(1, entry[1], entry[2], entry[3], entry[4])
    end
    if #picker.list == 0 then Add(1, "None") end
end

local function Popup(title, list)
    CloseDropDownMenus()
    picker.title, picker.list = title, list
    UIDropDownMenu_Initialize(picker, FillPicker, "MENU")
    ToggleDropDownMenu(1, nil, picker, "cursor")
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

function OpenRange(context)
    local list = {}
    for i, name in ipairs({ "Spell", "Heal", "Shoot", "Flee" }) do
        list[i] = { name, nil, function()
            AskNumber(name .. " range in yards (0 for default)", "range " .. context.guid .. " " .. i, 100)
        end }
    end
    Popup("Range", list)
end

function OpenWait(context)
    AskNumber("Seconds to wait before attacking (0 to stop waiting)", "waitattack " .. context.guid, 99)
end

local function GroupMembers()
    local units, raid = {}, GetNumRaidMembers()
    for i = 1, raid do units[#units + 1] = "raid" .. i end
    if raid == 0 then
        units[1] = "player"
        for i = 1, GetNumPartyMembers() do units[#units + 1] = "party" .. i end
    end
    return units
end

local function Guid(unit) return tonumber(strsub(UnitGUID(unit), -8), 16) end

function OpenFocus(context)
    local list = { { "Nobody in particular", nil, OnClick, "focus " .. context.guid .. " 0" } }
    for _, unit in ipairs(GroupMembers()) do
        list[#list + 1] = { (UnitName(unit)), nil, OnClick, "focus " .. context.guid .. " " .. Guid(unit) }
    end
    Popup("Focus Heal", list)
end

function OpenSpecs(context)
    CloseDropDownMenus()
    Request("specs " .. context.guid)
end

function ShowSpecs(guid, names)
    local list = {}
    for i, name in ipairs(names) do list[i] = { name, nil, OnClick, "spec " .. guid .. " " .. i } end
    Popup("Talent Spec", list)
end

local function Run(_, chosen)
    local command, context = chosen[1], chosen[2]
    local verb, label, help = command[1], command[2], command[3]
    local message = verb .. " " .. context.guid
    if command.popup then
        command.popup(context)
    elseif command.choices then
        local list = {}
        for i, choice in ipairs(command.choices) do list[i] = { choice, help, OnClick, message .. " " .. i } end
        Popup(label, list)
    elseif command.confirm and (context.guid == 0 or verb == "wipe") then
        Confirm(label .. (context.guid == 0 and " (all bots)" or ""), message)
    else
        OnClick(nil, message)
    end
end

-- The entries of commands that apply, with "..." on those that open something.
local function Entries(commands, first, context)
    local list = {}
    for i = first, #commands do
        local command = commands[i]
        if not command.when or command.when(context) then
            local more = (command.popup or command.choices) and "..." or ""
            list[#list + 1] = { command[2] .. more, command[3], Run, { command, context } }
        end
    end
    return list
end

local function OpenCategory(_, chosen)
    Popup(chosen[1][1], Entries(chosen[1], 2, chosen[2]))
end

local function Characters(verb)
    local listed, list = ROSTER[verb][3], {}
    for guid, bot in pairs(bots) do
        if listed(bot[1]) then list[#list + 1] = { bot[2], ROSTER[verb][2], OnClick, verb .. " " .. guid } end
    end
    table.sort(list, function(a, b) return a[1] < b[1] end)
    return list
end

local function Pick(_, verb)
    local list = Characters(verb)
    if verb == "remove" and #list > 0 then
        table.insert(list, 1, { "All in my group", "Log out every bot of mine in the group.",
            function() Confirm("Dismiss every bot of yours in the group", "remove 0") end })
    end
    Popup(ROSTER[verb][1], list)
end

-- The group's bots I may command, by name.
local function GroupBots()
    local list = {}
    for _, unit in ipairs(GroupMembers()) do
        local guid = Guid(unit)
        if bots[guid] and bots[guid][1] % 2 == 1 then list[#list + 1] = { bots[guid][2], guid } end
    end
    return list
end

local function OpenBot(_, chosen)
    local commands, context = chosen[1], chosen[2]
    Popup(context.name, Entries(commands, 1, context))
end

local function InGroup() return GetNumRaidMembers() > 0 or GetNumPartyMembers() > 0 end

local function Leading()
    if GetNumRaidMembers() > 0 then return IsRaidLeader() end
    return IsPartyLeader()
end

local function AddEntries(entries)
    for _, entry in ipairs(entries) do Add(2, entry[1], entry[2], entry[3], entry[4]) end
end

local function AddCommands(context)
    AddEntries(Entries(QUICK, 1, context))
    for _, category in ipairs(CATEGORIES) do
        Add(2, category[1] .. "...", nil, OpenCategory, { category, context })
    end
end

-- What fills the unit's Squire submenu, or nil for no Squire entry.
local function Offer(unit)
    if not unit then return end
    local mine = UnitIsUnit(unit, "player")
    local guid = UnitIsPlayer(unit) and Guid(unit)
    local flags = guid and bots[guid] and bots[guid][1] or 0

    if mine then
        if InGroup() and not Leading() then return end
        return function()
            if InGroup() then AddCommands({ guid = 0, grouped = true, leading = true }) end
            Add(2, "Bots")
            for _, verb in ipairs({ "add", "remove" }) do
                Add(2, ROSTER[verb][1] .. "...", ROSTER[verb][2], Pick, verb)
            end
        end
    end

    if flags > 0 then
        local context = { guid = guid, grouped = UnitInParty(unit) or UnitInRaid(unit),
            leading = InGroup() and Leading() }
        return function()
            if flags % 2 == 1 then AddCommands(context) end
            if flags >= 2 then Add(2, ROSTER.remove[1], ROSTER.remove[2], OnClick, "remove " .. guid) end
        end
    end

    -- Anything else I have targeted: enemies to fight, NPCs to deal with.
    if unit ~= "target" then return end
    local commands = UnitCanAttack("player", unit) and ENEMY or not guid and FRIEND
    local members = commands and InGroup() and GroupBots()
    if not members or #members == 0 then return end
    return function()
        if Leading() then
            Add(2, "All Bots")
            AddEntries(Entries(commands, 1, { guid = 0, grouped = true }))
        end
        Add(2, "One Bot")
        for _, bot in ipairs(members) do
            Add(2, bot[1] .. "...", nil, OpenBot, { commands, { guid = bot[2], name = bot[1], grouped = true } })
        end
    end
end

UnitPopupMenus["SQUIRE"] = {} -- UnitPopup_ShowMenu needs a list for the submenu

hooksecurefunc("UnitPopup_ShowMenu", function(_, _, unit)
    local level = UIDROPDOWNMENU_MENU_LEVEL
    if level > 2 or (level == 2 and UIDROPDOWNMENU_MENU_VALUE ~= "SQUIRE") then return end

    local fill = Offer(unit)
    if level == 2 then
        if fill then fill() end
        return
    end
    if fill then
        local info = UIDropDownMenu_CreateInfo()
        info.text, info.value, info.hasArrow, info.notCheckable = "Squire", "SQUIRE", 1, 1
        UIDropDownMenu_AddButton(info)
    end
    if unit then Request() end -- for the next time a menu opens
end)
