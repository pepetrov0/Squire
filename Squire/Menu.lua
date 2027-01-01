-- Bot actions in the unit menus, under one Squire entry: a bot's own menu acts on it, mine (as
-- leader) on the whole group, and a target's on whichever of the two I pick.
-- 3.3.5 unit menus break on a third level, so every level below the Squire entry is filled and
-- shown here, in the client's own dropdown lists, when the mouse enters their entry.
-- Menus and rosters are rebuilt often, so buttons carry plain values and nothing is built per button.

-- A command is { verb, label, help }. Extra fields:
--   when(guid)     whether it is offered; guid 0 is the whole group
--   npc            in a target's menu, offered only if the NPC has this service for the bot
--   confirm        ask first when it goes to the whole group, or "always"
--   choices        { label, ... }: a submenu picks one, sent as its number
--   helps          the tooltip of each choice
--   fill           fill(level, guid, command) adds the entries of its submenu
--   ask(guid)      asks for more in a dialog
--
-- Strategies are checkboxes: the bot says which it supports, Strategies.lua names and groups them.
local grouped -- whether the bot of the open menu is in my group

local function Single(guid) return guid ~= 0 end
local function InGroup() return GetNumRaidMembers() > 0 or GetNumPartyMembers() > 0 end

local function Leading()
    if GetNumRaidMembers() > 0 then return IsRaidLeader() end
    return IsPartyLeader()
end

local AskWait, FillRange, FillFocus, FillSpecs, FillStrategies, FillList -- defined below

-- [guid] = its "bot" message. Two tables are reused in turn, so a roster allocates next to nothing.
local bots, spare, incoming = {}, {}, nil
local services = {} -- [guid] = what my target offers that bot, see the protocol

-- Flags: 1 may command, 2 added by me, 4 tank, 8 healer, 0 my offline character (or not in the roster).
local function Flags(guid) return bots[guid] and tonumber(strmatch(bots[guid], "^bot %d+ (%d+)")) or 0 end
local function Name(guid) return bots[guid] and strmatch(bots[guid], "(%S+)$") or "" end
local function Has(flags, bit) return flags % (bit * 2) >= bit end

local RAID, PARTY = {}, { "player", "party1", "party2", "party3", "party4" }
for i = 1, 40 do RAID[i] = "raid" .. i end

-- The group's unit ids, and how many of them are in use.
local function Members()
    local raid = GetNumRaidMembers()
    if raid > 0 then return RAID, raid end
    return PARTY, GetNumPartyMembers() + 1
end

local function Guid(unit) return tonumber(strsub(UnitGUID(unit), -8), 16) end

-- A when() for commands only one role obeys; for the group, one bot of that role is enough.
local function Role(bit)
    return function(guid)
        if guid ~= 0 then return Has(Flags(guid), bit) end
        local units, count = Members()
        for i = 1, count do
            local flags = Flags(Guid(units[i]))
            if Has(flags, 1) and Has(flags, bit) then return true end
        end
        return false
    end
end
local Commandable, Tank, Healer = Role(1), Role(4), Role(8)

local follow = { "follow", "Follow Me", "Follow me again." }
local attack = { "attack", "Attack", "Attack my target." }
local tankattack = { "tankattack", "Tank Attack", "Tanks engage.", when = Tank }
local pull = { "pull", "Pull", "The tank pulls my target.", when = Tank }
local maxdps = { "maxdps", "Max DPS", "Damage dealers stop holding back: no threat or mana saving." }
local talk = { "talk", "Talk / Turn In Quests", "Talk to my target and turn in finished quests.", npc = 1 }
local accept = { "accept", "Accept All Quests", "Accept every quest offered by those nearby.", npc = 2 }
local home = { "home", "Set Hearthstone Here", "Make a nearby innkeeper's inn your home.", npc = 16 }
local sellgray = { "sellgray", "Sell Junk", "Sell grey items to a nearby vendor.", npc = 4 }
local sellvendor = { "sellvendor", "Sell Unneeded Items",
    "Sell whatever the bot judges vendor or auction goods. This can include better than grey items.", npc = 4 }
local repair = { "repair", "Repair", "Repair at a nearby vendor.", npc = 8 }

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
        attack, tankattack, pull,
        { "grind", "Hunt Nearby", "Look for nearby enemies and fight them." },
        maxdps,
        { "focus", "Focus Heal", "Healers favour the group members picked here. Each pick adds one.", when = Healer,
            fill = function(...) FillFocus(...) end },
        { "range", "Range", "How far away to cast, heal, shoot or flee.", fill = function(...) FillRange(...) end },
        { "waitattack", "Wait Before Attacking", "Give the tank a head start.", ask = function(guid) AskWait(guid) end } },
    { "Quests", flat = true, talk, accept },
    { "Character", flat = true,
        { "upgrade", "Equip Upgrades", "Equip better gear from the bags." },
        { "specs", "Talent Spec", "Switch to one of the premade specs for its class.", when = Single,
            fill = function(...) FillSpecs(...) end } },
    { "Town",
        { "maintenance", "Maintenance", "Restock, repair and catch up on upkeep, if the server allows it." },
        sellgray, sellvendor, repair, home },
    { "Rest and Buffs",
        { "eat", "Eat", "Eat to recover health." },
        { "drink", "Drink", "Drink to recover mana." },
        { "rebuff", "Rebuff", "Cast buffs again." } },
    { "Death",
        { "release", "Release Spirit", "Release after dying." },
        { "revive", "Revive at Healer", "Revive at the spirit healer." },
        { "wipe", "Die", "The bot kills itself, to reset a fight.", confirm = "always" } },
    { "Group",
        { "ready", "Ready Check", "Report whether you are ready." },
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

-- One submenu per list, in the module's state order, holding a submenu per category.
local STRATEGIES = {
    { text = "In Combat", key = "c" },
    { text = "Out of Combat", key = "n" },
    { text = "While Dead", key = "d" },
}
local named = {} -- [name] = true if Strategies.lua lists or hides it
for _, name in ipairs(SquireHidden) do named[name] = true end
for state, strategies in ipairs(STRATEGIES) do
    strategies.state, strategies.fill = state, function(...) FillStrategies(...) end
    local titled = {}
    for _, block in ipairs(SquireStrategies) do
        if strfind(block[2], strategies.key) then
            local category = titled[block[1]]
            if not category then
                category = { text = block[1], state = state, fill = function(...) FillList(...) end }
                titled[block[1]] = category
                strategies[#strategies + 1] = category
            end
            for i = 3, #block do
                category[#category + 1] = block[i]
                named[block[i][1]] = true
            end
        end
    end
end

-- Under "Bots" in my own menu, for every bot in the group.
local RESETS = {
    { "unstick", "Unstick", "Clear targets and movement and restart the AI. Settings are kept." },
    { "resetai", "Reset Everything", "Delete saved settings and restore all defaults.", confirm = "always" },
}

-- What a target's menu offers.
local ENEMY = { attack, tankattack, pull }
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
    remove = { "Dismiss Bot", "Log a bot out.", function(flags) return Has(flags, 2) end },
}

local events = CreateFrame("Frame")

local pending = 0 -- replies still expected

local function Request(message)
    if not SquireReady then return end
    pending = pending + 1
    events:RegisterEvent("CHAT_MSG_ADDON")
    SquireSend(message or "bots")
end

-- Only a friendly NPC can offer services, and only a group with bots of mine can use them.
local function AskServices()
    if UnitExists("target") and not UnitPlayerControlled("target") and not UnitCanAttack("player", "target")
        and Commandable(0) then
        Request("npc")
    end
end

-- playerbots names specs like "resto pve"; by class id, as the client has no lookup for it.
local CLASSES = { "Warrior", "Paladin", "Hunter", "Rogue", "Priest", "Death Knight", "Shaman", "Mage", "Warlock",
    [11] = "Druid" }
local WORDS = { affli = "Affliction", as = "Assassination", bm = "Beast Mastery", demo = "Demonology",
    destro = "Destruction", disc = "Discipline", ele = "Elemental", enh = "Enhancement", mm = "Marksmanship",
    prot = "Protection", resto = "Restoration", ret = "Retribution", surv = "Survival" }
local function Word(word) return WORDS[word] or (gsub(word, "^%l", strupper)) end

-- "resto pve" of a druid is "Restoration Druid - PVE".
local function SpecName(name, class)
    local spec, mode = strmatch(name, "^(.-) (pv[ep])$")
    return (gsub(spec or name, "%S+", Word)) .. " " .. (CLASSES[class] or "") .. (mode and " - " .. strupper(mode) or "")
end

local ShowSpecs, ShowStrategies -- defined below
-- [guid] = { has = { [supported name] = bits of the states it is on in } }, until the next unit menu
local replies = {}
local receiving -- the strategy reply being received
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

local function RequestSoon()
    delay.left = 1
    delay:Show()
end
SquireWhenReady(RequestSoon) -- a roster asked for before the handshake finished was dropped

events:RegisterEvent("PLAYER_ENTERING_WORLD")
events:RegisterEvent("PARTY_MEMBERS_CHANGED")
events:RegisterEvent("RAID_ROSTER_UPDATE")
events:RegisterEvent("PLAYER_TARGET_CHANGED")
events:SetScript("OnEvent", function(_, event, prefix, message, _, sender)
    if event == "PLAYER_TARGET_CHANGED" then
        wipe(services)
        AskServices()
    elseif event ~= "CHAT_MSG_ADDON" then
        RequestSoon()
    elseif prefix ~= "SQUIRE" or sender ~= UnitName("player") then
        return
    elseif message == "bots" then
        incoming = wipe(spare)
    elseif message == "npc" then
        wipe(services)
    elseif message == "bots end" or message == "specs end" or message == "npc end" or message == "strats end" then
        if message == "bots end" then
            if incoming then
                local had = Commandable(0)
                bots, spare, incoming = incoming, bots, nil
                if not had then AskServices() end -- a target picked before I had bots
            end
        elseif message == "specs end" and specs then
            ShowSpecs(specs[1], specs[2])
            specs = nil
        elseif message == "strats end" and receiving then
            local guid = receiving.guid
            replies[guid], receiving = receiving, nil
            ShowStrategies(guid)
        end
        pending = pending - 1
        if pending <= 0 then
            pending = 0
            events:UnregisterEvent("CHAT_MSG_ADDON")
        end
    elseif strmatch(message, "^specs %d+ %d+$") then
        local guid, class = strmatch(message, "(%d+) (%d+)")
        specs = { guid, {}, tonumber(class) }
    elseif specs and strmatch(message, "^spec ") then
        local index, name = strmatch(message, "^spec (%d+) (.+)$")
        specs[2][tonumber(index)] = SpecName(name, specs[3])
    elseif strmatch(message, "^strats %d+$") then
        receiving = { guid = tonumber(strmatch(message, "%d+")), has = {} }
    elseif receiving and (strmatch(message, "^has ") or strmatch(message, "^on %d ")) then
        local state, names = strmatch(message, "^on (%d) (.+)$")
        local has, bit = receiving.has, state and 2 ^ (state - 1)
        for name in gmatch(names or strsub(message, 5), "[^,]+") do has[name] = bit and (has[name] or 0) + bit or 0 end
    elseif strmatch(message, "^npc ") then
        local guid, offered = strmatch(message, "^npc (%d+) (%d+)$")
        if guid then services[tonumber(guid)] = tonumber(offered) end
    elseif incoming then
        local guid = strmatch(message, "^bot (%d+) %d+ ")
        if guid then incoming[tonumber(guid)] = message end
    end
end)

local function OnClick(_, message, value)
    SquireSend(value and message .. " " .. value or message)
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

local waiting -- the guid whose submenu says "Loading..."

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

local function AddCheck(level, strategy, checked, func, arg1, arg2)
    wipe(info)
    info.text, info.checked, info.keepShownOnClick = strategy[2], checked, 1
    info.func, info.arg1, info.arg2 = func, arg1, arg2
    local help = strategy[3] .. (strategy[4] and " Replaces others of its kind." or "")
    info.tooltipTitle, info.tooltipText, info.tooltipOnButton = strategy[2], help, 1
    added = added + 1
    UIDropDownMenu_AddButton(info, level)
    local list = _G["DropDownList" .. level]
    _G["DropDownList" .. level .. "Button" .. list.numButtons].exclusive = strategy[4]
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
    OnAccept = function(_, message) SquireSend(message) end,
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
        if number and number >= 0 and number <= data[2] and number % 1 == 0 then SquireSend(data[1] .. " " .. number) end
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

local function Applies(command, guid) return not command.when or command.when(guid) end

local function ToggleStrategy(button, command, name, checked)
    local guid, state = command.guid, command.state
    SquireSend("strat " .. guid .. " " .. state .. " " .. (checked and 1 or 0) .. " " .. name)
    local has, bit = replies[guid] and replies[guid].has, 2 ^ (state - 1)
    if has and has[name] and Has(has[name], bit) ~= (checked and true or false) then
        has[name] = has[name] + (checked and bit or -bit)
    end
    -- It switched another one off; closing is simpler than redrawing, and the next open asks again.
    if button.exclusive then CloseDropDownMenus() end
end

-- The next open asks what is on again.
local function ResetStrategies(_, strategies, guid)
    local message = "stratreset " .. guid .. " " .. strategies.state
    if guid == 0 then
        Confirm("Reset " .. strategies.text .. " strategies (all bots)", message)
    else
        SquireSend(message)
        CloseDropDownMenus()
    end
end

local function AddStrategies(level, guid, category)
    local reply = replies[guid]
    for _, strategy in ipairs(category) do
        local name = strategy[1]
        if reply and reply.has[name] then
            AddCheck(level, strategy, Has(reply.has[name], 2 ^ (category.state - 1)), ToggleStrategy,
                { guid = guid, state = category.state }, name)
        end
    end
end
FillList = AddStrategies

-- What the bot supports that Strategies.lua does not know, such as one a newer playerbots added.
local function Unnamed(reply, state)
    local other = { text = "Other", state = state, fill = AddStrategies }
    for name in pairs(reply.has) do
        if not named[name] then other[#other + 1] = { name, name, "Squire has no description of this one yet." } end
    end
    table.sort(other, function(a, b) return a[1] < b[1] end)
    return other
end

local function Supports(reply, category)
    for _, strategy in ipairs(category) do
        if reply.has[strategy[1]] then return true end
    end
    return false
end

function FillStrategies(level, guid, strategies)
    local reply = replies[guid]
    if not reply then
        waiting = guid
        Add(level, "Loading...")
        Request("strats " .. guid)
        return
    end
    if not next(reply.has) then return end
    -- The dead have one short category, so its checkboxes are listed directly.
    if strategies.key == "d" then
        AddStrategies(level, guid, strategies[1])
    else
        for _, category in ipairs(strategies) do
            if Supports(reply, category) then AddSubmenu(level, category.text, category, guid) end
        end
        local other = Unnamed(reply, strategies.state)
        if #other > 0 then AddSubmenu(level, "Other", other, guid) end
    end
    Add(level, "Reset", "Go back to the default strategies in this list.", ResetStrategies, strategies, guid)
end

-- Refills the submenu if the mouse is still on its entry.
local function Refill(guid)
    local list = DropDownList3 -- Squire, then this
    if waiting ~= guid or not (list and list:IsShown()) then return end
    local _, button = list:GetPoint()
    if button and button.func == Cascade and button.arg2 == guid then Cascade(button) end
end

function ShowSpecs(guid, names)
    guid = tonumber(guid)
    specNames[guid] = names
    Refill(guid)
end
ShowStrategies = Refill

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

-- Whether a target's menu offers the command; for the group, one bot it serves is enough.
local function Serves(command, guid)
    if not command.npc then return Applies(command, guid) end
    if guid ~= 0 then return Has(services[guid] or 0, command.npc) end
    for _, offered in pairs(services) do
        if Has(offered, command.npc) then return true end
    end
    return false
end

local function ServesAny(commands, guid)
    for _, command in ipairs(commands) do
        if Serves(command, guid) then return true end
    end
    return false
end

-- The commands that apply, from the first one on.
local function AddCommands(level, commands, first, guid, offered)
    for i = first, #commands do
        local command = commands[i]
        if (offered or Applies)(command, guid) then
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

local function FillBot(level, guid, commands) AddCommands(level, commands, 1, guid, Serves) end
ENEMY.fill, FRIEND.fill = FillBot, FillBot

local function AddActions(guid)
    for _, category in ipairs(CATEGORIES) do
        if category.flat then
            Add(2, category[1])
            AddCommands(2, category, 2, guid)
        end
    end
    Add(2, "Strategies")
    for _, strategies in ipairs(STRATEGIES) do AddSubmenu(2, strategies.text, strategies, guid) end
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
            if InGroup() then
                for _, command in ipairs(RESETS) do Add(2, command[2], command[3], Run, command, 0) end
            end
        end
        return true
    end

    if flags > 0 then
        if fill then
            grouped = UnitInParty(unit) or UnitInRaid(unit)
            if Has(flags, 1) then AddActions(guid) end
            if Has(flags, 2) then Add(2, ROSTER.remove[1], ROSTER.remove[2], OnClick, "remove", guid) end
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
        if Has(Flags(bot), 1) and ServesAny(commands, bot) then
            if not fill then return true end
            if not found then
                found = true
                if Leading() then
                    Add(2, "All Bots")
                    FillBot(2, 0, commands)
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
    if not SquireReady or UIDROPDOWNMENU_MENU_LEVEL > 1 then return end
    if Offer(unit) then
        AddSubmenu(1, "Squire", SQUIRE, unit)
        MoveToTop()
    end
    wipe(specNames)
    wipe(replies)
    if unit then Request() end -- for the next time a menu opens
    if unit == "target" then AskServices() end
end)
