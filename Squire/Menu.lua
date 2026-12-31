-- Bot actions in the unit menus, under one Squire entry: a bot's own menu acts on it, mine (as
-- leader) on the whole group, and a target's on whichever of the two I pick.
-- Submenus are popups of our own: 3.3.5 unit menus break on a third level.
-- Menus and rosters are rebuilt often, so buttons carry plain values and nothing is built per button.

-- A command is { verb, label, help }. Extra fields:
--   when(guid)     whether it is offered; guid 0 is the whole group
--   confirm        ask first when it goes to the whole group, or "always"
--   choices        { label, ... }: a popup picks one, sent as its number
--   popup(guid)    opens something else
local grouped -- whether the bot of the open menu is in my group

local function Single(guid) return guid ~= 0 end
local function InGroup() return GetNumRaidMembers() > 0 or GetNumPartyMembers() > 0 end

local function Leading()
    if GetNumRaidMembers() > 0 then return IsRaidLeader() end
    return IsPartyLeader()
end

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
        { "focus", "Focus Heal", "Healers favour one group member.", popup = function(guid) OpenFocus(guid) end },
        { "range", "Range", "How far away to cast, heal, shoot or flee.", popup = function(guid) OpenRange(guid) end },
        { "waitattack", "Wait Before Attacking", "Give the tank a head start.", popup = function(guid) OpenWait(guid) end } },
    { "Activities",
        { "grind", "Hunt Nearby", "Look for nearby enemies and fight them." },
        talk, accept, home },
    { "Items and Talents",
        { "maintenance", "Maintenance", "Restock, repair and catch up on upkeep, if the server allows it." },
        { "upgrade", "Equip Upgrades", "Equip better gear from the bags." },
        sellgray, sellvendor, repair,
        { "specs", "Talent Spec", "Switch to one of the premade specs for its class.", when = Single,
            popup = function(guid) OpenSpecs(guid) end } },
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
        { "chat", "Reply Channel", "Where bots answer.", choices = { "Whisper", "Party", "Guild", "Raid" } } },
}

-- What a target's menu offers.
local ENEMY = { attack, tankattack, pull, maxdps }
local FRIEND = { talk, accept, home, sellgray, sellvendor, repair }

-- Button texts, built once.
for _, category in ipairs(CATEGORIES) do
    category.text = category[1] .. "..."
    for i = 2, #category do
        local command = category[i]
        command.text = command[2] .. ((command.popup or command.choices) and "..." or "")
    end
end
for _, command in ipairs(QUICK) do command.text = command[2] end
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

local picker = CreateFrame("Frame", "SquirePicker", UIParent, "UIDropDownMenuTemplate")
picker:Hide()

local function FillPicker()
    Add(1, picker.title)
    added = 0
    picker.fill(picker.first, picker.second)
    if added == 0 then Add(1, "None") end
end

-- fill(first, second) adds the popup's entries.
local function Popup(title, fill, first, second)
    CloseDropDownMenus()
    picker.title, picker.fill, picker.first, picker.second = title, fill, first, second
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

local RANGES = { "Spell", "Heal", "Shoot", "Flee" }

local function AskRange(_, i, guid)
    AskNumber(RANGES[i] .. " range in yards (0 for default)", "range " .. guid .. " " .. i, 100)
end

local function FillRange(guid)
    for i, name in ipairs(RANGES) do Add(1, name, nil, AskRange, i, guid) end
end

function OpenRange(guid) Popup("Range", FillRange, guid) end

function OpenWait(guid)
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

local function FillFocus(guid)
    local message = "focus " .. guid
    Add(1, "Nobody in particular", nil, OnClick, message, 0)
    local units, count = Members()
    for i = 1, count do Add(1, (UnitName(units[i])), nil, OnClick, message, Guid(units[i])) end
end

function OpenFocus(guid) Popup("Focus Heal", FillFocus, guid) end

function OpenSpecs(guid)
    CloseDropDownMenus()
    Request("specs " .. guid)
end

local function FillSpecs(guid, names)
    for i, name in ipairs(names) do Add(1, name, nil, OnClick, "spec " .. guid, i) end
end

function ShowSpecs(guid, names) Popup("Talent Spec", FillSpecs, guid, names) end

local function FillChoices(command, guid)
    local message = command[1] .. " " .. guid
    for i, choice in ipairs(command.choices) do Add(1, choice, command[3], OnClick, message, i) end
end

local function Run(_, command, guid)
    local verb, label = command[1], command[2]
    if command.popup then
        command.popup(guid)
    elseif command.choices then
        Popup(label, FillChoices, command, guid)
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
            Add(level, command.text, command[3], Run, command, guid)
        end
    end
end

local function FillCategory(category, guid) AddCommands(1, category, 2, guid) end

local function OpenCategory(_, category, guid) Popup(category[1], FillCategory, category, guid) end

local sorted = {}
local function ByName(a, b) return Name(a) < Name(b) end

local function RemoveAll() Confirm("Dismiss every bot of yours in the group", "remove 0") end

local function FillRoster(verb)
    local _, help, listed = unpack(ROSTER[verb])
    wipe(sorted)
    for guid in pairs(bots) do
        if listed(Flags(guid)) then sorted[#sorted + 1] = guid end
    end
    table.sort(sorted, ByName)
    if verb == "remove" and #sorted > 0 then
        Add(1, "All in my group", "Log out every bot of mine in the group.", RemoveAll)
    end
    for _, guid in ipairs(sorted) do Add(1, Name(guid), help, OnClick, verb, guid) end
end

local function Pick(_, verb) Popup(ROSTER[verb][1], FillRoster, verb) end

local function FillBot(commands, guid) AddCommands(1, commands, 1, guid) end

local function OpenBot(_, commands, guid) Popup(Name(guid), FillBot, commands, guid) end

local function AddSubmenu(guid)
    AddCommands(2, QUICK, 1, guid)
    for _, category in ipairs(CATEGORIES) do
        Add(2, category.text, nil, OpenCategory, category, guid)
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
            if InGroup() then AddSubmenu(0) end
            Add(2, "Bots")
            Add(2, "Add Alt Bot...", ROSTER.add[2], Pick, "add")
            Add(2, "Dismiss Bot...", ROSTER.remove[2], Pick, "remove")
        end
        return true
    end

    if flags > 0 then
        if fill then
            grouped = UnitInParty(unit) or UnitInRaid(unit)
            if flags % 2 == 1 then AddSubmenu(guid) end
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
            Add(2, Name(bot) .. "...", nil, OpenBot, commands, bot)
        end
    end
    return found
end

UnitPopupMenus["SQUIRE"] = {} -- UnitPopup_ShowMenu needs a list for the submenu

hooksecurefunc("UnitPopup_ShowMenu", function(_, _, unit)
    local level = UIDROPDOWNMENU_MENU_LEVEL
    if level > 2 or (level == 2 and UIDROPDOWNMENU_MENU_VALUE ~= "SQUIRE") then return end

    if level == 2 then
        Offer(unit, true)
        return
    end
    if Offer(unit) then
        wipe(info)
        info.text, info.value, info.hasArrow, info.notCheckable = "Squire", "SQUIRE", 1, 1
        UIDropDownMenu_AddButton(info)
    end
    if unit then Request() end -- for the next time a menu opens
end)
