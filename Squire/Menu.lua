-- Bot actions in the unit menus, under one Squire entry: a bot's own menu acts on it, mine (as
-- leader) on the whole group, and a target's on every bot. One flat list, one click per entry, no
-- dialogs. The submenus inside it are Formation, Role, Specialization and
-- the class choices.
-- They are filled and shown here, in the client's own dropdown lists, when the mouse enters their
-- entry; 3.3.5 unit menus break on a third level of their own. Menus and rosters are rebuilt often, so buttons carry plain values and nothing is built
-- per button.
--
-- A command is { playerbots command, label, help }. What a bot is told is decided here, not by the
-- server. Extra fields:
--   when(guid)     whether it is offered; guid 0 is the whole group
--   npc            offered in a target's menu only if the NPC has this service for the bot
--   also           { command, ... } sent after the first
--   run(guid)      does something else than send the command
--   fill           fill(level, guid) adds the entries of its submenu

local function InGroup() return GetNumRaidMembers() > 0 or GetNumPartyMembers() > 0 end

local function Leading()
    if GetNumRaidMembers() > 0 then return IsRaidLeader() end
    return IsPartyLeader()
end

-- [guid] = its "bot" message. Two tables are reused in turn, so a roster allocates next to nothing.
local bots, spare, incoming = {}, {}, nil

-- Flags: 1 may command, 2 added by me, 4 tank, 8 healer, 16 favours someone when healing, 32 times the
-- talent tree (1 to 3), 0 my offline character (or not in the roster).
local function Flags(guid) return bots[guid] and tonumber(strmatch(bots[guid], "^bot %d+ (%d+)")) or 0 end
local function Name(guid) return bots[guid] and strmatch(bots[guid], "(%S+)$") or "" end
local function Has(flags, bit) return flags % (bit * 2) >= bit end

-- The roster message again with other flags, to mark a change before the next roster.
local function SetFlags(guid, flags) bots[guid] = "bot " .. guid .. " " .. flags .. " " .. Name(guid) end

local RAID, PARTY = {}, { "player", "party1", "party2", "party3", "party4" }
for i = 1, 40 do RAID[i] = "raid" .. i end

-- The group's unit ids, and how many of them are in use.
local function Members()
    local raid = GetNumRaidMembers()
    if raid > 0 then return RAID, raid end
    return PARTY, GetNumPartyMembers() + 1
end

-- The low part of the unit's GUID, its last eight hex digits, read without cutting a substring.
local function Guid(unit)
    local guid, value = UnitGUID(unit), 0
    for i = -8, -1 do
        local byte = strbyte(guid, i)
        value = value * 16 + (byte < 58 and byte - 48 or byte % 32 + 9)
    end
    return value
end

local FillFormations, FillSpecs, FillRoles, FillChoices -- defined below
local class, className -- of the bot whose menu is open, such as "PALADIN", "Paladin"

local function Tell(guid, command) SquireSend("cmd " .. guid .. " " .. command) end

-- Calls f for each commandable bot of the group until one call returns true, and says whether one did.
local function EachBot(f)
    local units, count = Members()
    for i = 1, count do
        local bot = Guid(units[i])
        if Has(Flags(bot), 1) and f(bot, units[i]) then return true end
    end
    return false
end

-- A when() for commands only one role obeys; for the group, one bot of that role is enough.
local function Role(bit)
    local function Obeys(guid) return Has(Flags(guid), bit) end
    return function(guid)
        if guid ~= 0 then return Obeys(guid) end
        return EachBot(Obeys)
    end
end
local Commandable, Tank, Healer, Focused = Role(1), Role(4), Role(8), Role(16)

-- A when(): the bot, or for the group any of them, passes the unit test.
local function AnyBot(test)
    return function(guid)
        local units, count = Members()
        for i = 1, count do
            local bot = Guid(units[i])
            if (guid == bot or guid == 0 and Has(Flags(bot), 1)) and test(units[i]) then return true end
        end
        return false
    end
end

local services = {} -- [guid] = what my target offers that bot, see the protocol
local pending = 0 -- replies still expected
local applying -- the guid whose recommended settings wait for the roster

local events = CreateFrame("Frame")

local function Request(message)
    if not SquireReady then return end
    pending = pending + 1
    events:RegisterEvent("CHAT_MSG_ADDON")
    SquireSend(message or "bots")
end

-- Strategies by role, each "<state> <0|1> <name>" as the strat message takes them, applied on top of
-- the defaults. A bot ignores what its class lacks.
local RECOMMENDED = {
    all = { "1 1 avoid aoe", "1 1 potions", "1 1 racials", "2 1 follow", "2 1 food", "2 1 loot", "2 1 quest",
        "3 1 dead" },
    tank = { "1 1 tank assist", "2 1 tank assist" },
    healer = { "1 1 save mana", "2 1 save mana", "1 1 cure", "2 1 cure" },
    dps = { "1 1 dps assist", "2 1 dps assist", "1 1 threat" },
}

local function Apply(guid, list)
    for _, change in ipairs(list) do SquireSend("strat " .. guid .. " " .. change) end
end

local function ApplyRole(bot)
    local flags = Flags(bot)
    Apply(bot, RECOMMENDED[Has(flags, 4) and "tank" or Has(flags, 8) and "healer" or "dps"])
end

-- The reset can change a bot's role, so the rest waits for the roster that follows it.
local function Recommend(guid)
    SquireSend("reset " .. guid)
    applying = guid
    Request()
end

-- shortcut: one message per change, about 100 for a full raid; batch them in the protocol if that lags
local function FinishRecommend()
    local guid = applying
    applying = nil
    Apply(guid, RECOMMENDED.all)
    if guid == 0 then EachBot(ApplyRole) else ApplyRole(guid) end
    SquireLog("applied the recommended settings.")
end

-- The roles of a talent tree, by class and the tree's number. A tree with one role is left out.
local ROLE_SETS = {
    DRUID = { [2] = "feral", [3] = "healer" },
    PALADIN = { [1] = "holy", [3] = "retribution" },
    PRIEST = { [1] = "healer", [2] = "healer" },
    SHAMAN = { [3] = "healer" },
}
local ROLES = {
    healer = { "heal", "healdps" },
    holy = { "heal", "healdps", "offheal" },
    retribution = { "dps", "offheal" },
    feral = { "dps", "offheal", "tank" },
}
local LABELS = {
    heal = { "Heal", "Only heal." },
    healdps = { "Heal + DPS", "Heal, and deal damage when nobody needs healing." },
    dps = { "DPS", "Deal damage." },
    offheal = { "DPS + Heal", "Deal damage, and heal when someone needs it." },
    tank = { "Tank", "Hold the enemies' attention." },
}

local function RoleSet(guid)
    local sets = ROLE_SETS[class]
    return sets and sets[math.floor(Flags(guid) / 32)]
end

local function Strategy(guid, state, on, name) SquireSend("strat " .. guid .. " " .. state .. " " .. on .. " " .. name) end

local function PickRole(_, guid, role)
    local set, tank = RoleSet(guid), role == "tank"
    if set == "holy" and role == "offheal" then
        -- Replaces holy, the two exclude each other.
        Strategy(guid, 1, 0, "healer dps")
        Strategy(guid, 1, 1, "offheal")
    elseif set == "healer" or set == "holy" then
        if set == "holy" then Strategy(guid, 1, 1, "holy") end
        Strategy(guid, 1, role == "healdps" and 1 or 0, "healer dps")
    elseif set == "retribution" then
        Strategy(guid, 1, 1, role == "offheal" and "offheal" or "ret")
    else
        -- A druid's off-healing is an extra on top of cat.
        if role ~= "offheal" then Strategy(guid, 1, 0, "offheal") end
        Strategy(guid, 1, 1, tank and "tank" or "cat")
        if role == "offheal" then Strategy(guid, 1, 1, "offheal") end
        if tank then Strategy(guid, 1, 1, "pull") end
        Strategy(guid, 1, tank and 1 or 0, "pull back")
        Strategy(guid, 1, tank and 1 or 0, "tank face")
        local assist = tank and "tank assist" or "dps assist"
        Strategy(guid, 1, 1, assist)
        Strategy(guid, 2, 1, assist)
        -- The menu shows the last roster, so mark the new role until the next one.
        local flags = Flags(guid)
        flags = flags - (Has(flags, 4) and 4 or 0) + (tank and 4 or 0)
        SetFlags(guid, flags)
    end
    CloseDropDownMenus()
end

-- Marks the healers' roster entries, so the menu offers the way back before the next roster.
local function SetFocused(guid, on)
    EachBot(function(bot)
        local flags = Flags(bot)
        if (guid == 0 or guid == bot) and Has(flags, 8) and Has(flags, 16) ~= on then
            SetFlags(bot, flags + (on and 16 or -16))
        end
    end)
end

local follow = { "follow", "Follow Me", "Follow me again." }
local attack = { "attack", "Attack", "Attack my target." }
local tankattack = { "tank attack", "Tank Attack", "Tanks engage.", when = Tank }
local pull = { "pull", "Pull", "The tank pulls my target.", when = Tank }
local talk = { "talk", "Talk / Turn In Quests", "Talk to my target and turn in finished quests.", npc = 1 }
local accept = { "accept *", "Accept All Quests", "Accept every quest offered by those nearby.", npc = 2 }
local home = { "home", "Set Hearthstone Here", "Make a nearby innkeeper's inn your home.", npc = 16 }
local sellgray = { "s gray", "Sell Junk", "Sell grey items to a nearby vendor.", npc = 4 }
local repair = { "repair", "Repair", "Repair at a nearby vendor.", npc = 8 }

-- What only one class can be told: { class, label, help, states, { name, label }, ... }. The names are
-- playerbots strategies, turned on in those states (1 combat, 2 non-combat), where each replaces the
-- others of its entry. Only what the bot keeps up by itself belongs here.
local CHOICES = {
    { "HUNTER", "Aspect", "Choose the aspect it keeps up.", { 1, 2 },
        { "bdps", "Hawk" }, { "bspeed", "Pack" }, { "rnature", "Wild" } },
    { "MAGE", "Armor", "Choose the armor it keeps up.", { 1, 2 },
        { "bdps", "Molten Armor" }, { "bmana", "Mage Armor" } },
    -- playerbots reads the blessing from the non-combat strategies only.
    { "PALADIN", "Blessing", "Choose the blessing it hands out.", { 2 },
        { "bkings", "Kings" }, { "bmight", "Might" }, { "bwisdom", "Wisdom" }, { "bsanc", "Sanctuary" } },
    { "PALADIN", "Aura", "Choose the aura it keeps up.", { 1, 2 },
        { "barmor", "Devotion" }, { "baoe", "Retribution" }, { "bcast", "Concentration" }, { "bspeed", "Crusader" },
        { "rshadow", "Shadow Resistance" }, { "rfrost", "Frost Resistance" }, { "rfire", "Fire Resistance" } },
    { "SHAMAN", "Earth Totem", "Choose its earth totem.", { 1 },
        { "strength of earth", "Strength of Earth" }, { "stoneskin", "Stoneskin" }, { "tremor", "Tremor" },
        { "earthbind", "Earthbind" } },
    { "SHAMAN", "Fire Totem", "Choose its fire totem.", { 1 },
        { "searing", "Searing" }, { "magma", "Magma" }, { "flametongue", "Flametongue" }, { "wrath", "Wrath" },
        { "frost resistance", "Frost Resistance" } },
    { "SHAMAN", "Water Totem", "Choose its water totem.", { 1 },
        { "healing stream", "Healing Stream" }, { "mana spring", "Mana Spring" }, { "cleansing", "Cleansing" },
        { "fire resistance", "Fire Resistance" } },
    { "SHAMAN", "Air Totem", "Choose its air totem.", { 1 },
        { "windfury", "Windfury" }, { "wrath of air", "Wrath of Air" }, { "grounding", "Grounding" },
        { "nature resistance", "Nature Resistance" } },
    { "WARLOCK", "Soulstone", "Choose who it keeps a soulstone on.", { 2 },
        { "ss self", "Itself" }, { "ss master", "Me" }, { "ss tank", "Tank" }, { "ss healer", "Healer" } },
    { "WARLOCK", "Demon", "Choose the demon it summons.", { 2 },
        { "imp", "Imp" }, { "voidwalker", "Voidwalker" }, { "succubus", "Succubus" },
        { "felhunter", "Felhunter" }, { "felguard", "Felguard" } },
    { "WARLOCK", "Curse", "Choose the curse it uses.", { 1 },
        { "curse of agony", "Agony" }, { "curse of elements", "Elements" }, { "curse of doom", "Doom" },
        { "curse of exhaustion", "Exhaustion" }, { "curse of tongues", "Tongues" },
        { "curse of weakness", "Weakness" } },
    { "WARLOCK", "Weapon Stone", "Choose the stone it puts on its weapon.", { 2 },
        { "spellstone", "Spellstone" }, { "firestone", "Firestone" } },
}

-- Their menu entries, under a heading named after the class.
local CLASS_ACTIONS = { "Class" }
for _, choice in ipairs(CHOICES) do
    CLASS_ACTIONS[#CLASS_ACTIONS + 1] = { choice[1], choice[2], choice[3],
        when = function(guid) return guid ~= 0 and class == choice[1] end,
        fill = function(level, guid) FillChoices(level, guid, choice) end }
end

-- A bot's menu and my own: { heading, command, ... }
local ACTIONS = {
    { "Movement",
        follow,
        { "stay", "Hold Position", "Stay where you are now." },
        { "flee", "Fall Back", "Stop fighting and follow me, until told to do something else." },
        { "summon", "Summon to Me", "Teleport to where I am." },
        { "formation", "Formation", "Choose where it moves around me.", fill = function(...) FillFormations(...) end },
    },
    CLASS_ACTIONS,
    { "Combat",
        { "role", "Role", "Choose what it does in a fight.",
            when = function(guid) return guid ~= 0 and RoleSet(guid) ~= nil end,
            fill = function(...) FillRoles(...) end },
        -- One line: only one of these two applies.
        { "focus heal", "Heal Me First", "Healers look after me before others.",
            when = function(guid) return Healer(guid) and not Focused(guid) end,
            run = function(guid)
                Tell(guid, "focus heal +" .. UnitName("player"))
                SetFocused(guid, true)
            end },
        { "focus heal clear", "Heal Everyone Equally", "Healers stop favouring anyone.",
            when = function(guid) return Healer(guid) and Focused(guid) end,
            run = function(guid)
                Tell(guid, "focus heal clear")
                SetFocused(guid, false)
            end },
    },
    { "Recovery",
        { "rebuff", "Rest and Rebuff", "Cast buffs again, then eat and drink.", also = { "eat", "drink" } },
        { "release", "Release Spirit", "Release after dying.",
            when = AnyBot(function(unit) return UnitIsDead(unit) and not UnitIsGhost(unit) end) },
        { "revive", "Revive at Healer", "Revive at the spirit healer.", when = AnyBot(function(unit) return UnitIsGhost(unit) end) },
    },
    { "Character",
        { "equip upgrade", "Equip Upgrades", "Equip better gear from the bags." },
        { "maintenance", "Maintenance", "Restock, repair and catch up on upkeep, if the server allows it." },
        { "specs", "Specialization", "Switch to one of the premade specs for its class.",
            when = function(guid) return guid ~= 0 end, fill = function(...) FillSpecs(...) end },
    },
    { "Manage",
        { "reset botAI", "Use Recommended Settings",
            "Delete saved settings, then set sensible strategies for each bot's role.", run = Recommend },
    },
}

-- What a target's menu offers.
local ENEMY = { attack, tankattack, pull }
local ERRANDS = { talk, accept, sellgray, repair }
local FRIEND = { talk, accept, sellgray, repair, home }

-- [verb] = { label, help }
local ROSTER = {
    add = { "Add ", "Log in one of my other characters as a bot." },
    remove = { "Dismiss ", "Log a bot out." },
}

-- Only a friendly NPC can offer services, and only a group with bots of mine can use them.
local function AskServices()
    if UnitExists("target") and not UnitPlayerControlled("target") and not UnitCanAttack("player", "target")
        and Commandable(0) then
        Request("npc")
    end
end

-- playerbots names specs like "resto pve". Only these are offered, so a server's custom ones are not.
-- Bear and cat share the Feral tree.
local SPECS = { affli = "Affliction", arcane = "Arcane", arms = "Arms", as = "Assassination", balance = "Balance",
    bear = "Feral (Bear)", blood = "Blood", bm = "Beast Mastery", cat = "Feral (Cat)", combat = "Combat",
    demo = "Demonology", destro = "Destruction", disc = "Discipline", ele = "Elemental", enh = "Enhancement",
    fire = "Fire", frost = "Frost", fury = "Fury", holy = "Holy", mm = "Marksmanship", prot = "Protection",
    resto = "Restoration", ret = "Retribution", shadow = "Shadow", subtlety = "Subtlety", surv = "Survival",
    unholy = "Unholy" }
local MODES = { "pve", "pvp" }
local HEADINGS = { pve = "PvE", pvp = "PvP" }

local ShowSpecs -- defined below
local specNames = {} -- [guid] = { pve = { playerbots name, ... }, pvp = ... }, until the next unit menu
local specs -- the reply being received: { guid, names }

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
    elseif message == "bots end" or message == "npc end" or message == "specs end" then
        if message == "bots end" and incoming then
            local had = Commandable(0)
            bots, spare, incoming = incoming, bots, nil
            if not had then AskServices() end -- a target picked before I had bots
            if applying then FinishRecommend() end
        elseif message == "specs end" and specs then
            ShowSpecs(specs[1], specs[2])
            specs = nil
        end
        pending = pending - 1
        if pending <= 0 then
            pending = 0
            events:UnregisterEvent("CHAT_MSG_ADDON")
        end
    elseif strmatch(message, "^specs %d+ %d+$") then
        specs = { tonumber(strmatch(message, "%d+")), { pve = {}, pvp = {} } }
    elseif specs and strmatch(message, "^spec ") then
        local name, spec, mode = strmatch(message, "^spec %d+ ((.-) (pv[ep]))$")
        if SPECS[spec] then specs[2][mode][#specs[2][mode] + 1] = name end
    elseif strmatch(message, "^npc ") then
        local guid, offered = strmatch(message, "^npc (%d+) (%d+)$")
        if guid then services[tonumber(guid)] = tonumber(offered) end
    elseif incoming and strfind(message, "^bot %d+ %d+ ") then
        incoming[SquireNumber(message, 5)] = message
    end
end)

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

local function Run(_, command, guid)
    if command.run then
        command.run(guid)
    else
        Tell(guid, command[1])
        if command.also then
            for _, also in ipairs(command.also) do Tell(guid, also) end
        end
    end
    CloseDropDownMenus()
end

local function Applies(command, guid) return not command.when or command.when(guid) end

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

local listButtons = {} -- [level] = its buttons, looked up once: building their names is garbage

local function Buttons(level)
    local buttons = listButtons[level]
    if not buttons then
        buttons = {}
        for i = 1, UIDROPDOWNMENU_MAXBUTTONS do buttons[i] = _G["DropDownList" .. level .. "Button" .. i] end
        listButtons[level] = buttons
    end
    return buttons
end

-- Shows the entry's fill(level, arg) beside it.
local function Cascade(button)
    local parent = button:GetParent()
    local level = parent:GetID() + 1
    CloseDropDownMenus(level)
    -- The third list may not exist yet. Only AddButton creates it securely: calling
    -- UIDropDownMenu_CreateFrames here taints the client's menus and blocks Set Focus. An entry
    -- without text is the one it accepts on a new list.
    wipe(info)
    UIDropDownMenu_AddButton(info, level)
    local name = "DropDownList" .. level
    local list = _G[name]
    list.numButtons, list.maxWidth = 0, 0
    for _, other in ipairs(Buttons(level)) do other:Hide() end

    added = 0
    button.arg1(level, button.arg2)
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

-- An entry with a submenu. Not a hasArrow one: the client's opener would write
-- UIDROPDOWNMENU_MENU_LEVEL tainted, which blocks Set Focus.
local function AddSubmenu(level, text, help, fill, arg)
    wipe(info)
    info.text, info.notCheckable, info.keepShownOnClick = text, 1, 1
    info.func, info.arg1, info.arg2 = Cascade, fill, arg
    if help then info.tooltipTitle, info.tooltipText, info.tooltipOnButton = text, help, 1 end
    info.icon = "Interface\\ChatFrame\\ChatFrameExpandArrow"
    added = added + 1
    UIDropDownMenu_AddButton(info, level)
    local list = _G["DropDownList" .. level]
    local button = _G["DropDownList" .. level .. "Button" .. list.numButtons]
    if not hooked[button] then
        hooked[button] = true
        button:HookScript("OnEnter", OnEnter)
    end
end

-- { playerbots name, label, help }
local FORMATIONS = {
    { "chaos", "Loose", "Keep near me, shifting about. The default." },
    { "near", "Near", "Keep close, each in its own spot." },
    { "melee", "Follow Leader", "Follow the group leader." },
    { "queue", "Queue", "Follow in single file." },
    { "line", "Line", "Stand in a row beside me." },
    { "circle", "Circle", "Ring my target, or me without one." },
    { "arrow", "Arrow", "Tanks in front, the others behind." },
    { "shield", "Shield", "Tanks guard the front, or damage dealers stay behind me if I tank." },
    { "far", "Far", "Keep at a distance." },
}

local function PickFormation(_, guid, name)
    Tell(guid, "formation " .. name)
    CloseDropDownMenus()
end

function FillFormations(level, guid)
    for _, formation in ipairs(FORMATIONS) do Add(level, formation[2], formation[3], PickFormation, guid, formation[1]) end
end

function FillRoles(level, guid)
    for _, role in ipairs(ROLES[RoleSet(guid)]) do Add(level, LABELS[role][1], LABELS[role][2], PickRole, guid, role) end
end

local function PickChoice(choice, guid, name)
    for _, state in ipairs(choice[4]) do Strategy(guid, state, 1, name) end
    CloseDropDownMenus()
end

local function OnChoice(_, pick, name) PickChoice(pick[1], pick[2], name) end

function FillChoices(level, guid, choice)
    local pick = { choice, guid }
    for i = 5, #choice do Add(level, choice[i][2], nil, OnChoice, pick, choice[i][1]) end
end

local function PickSpec(_, guid, name)
    Tell(guid, "talents spec " .. name)
    CloseDropDownMenus()
end

local waiting -- the guid whose submenu says "Loading..."

function FillSpecs(level, guid)
    local names = specNames[guid]
    if not names then
        waiting = guid
        Add(level, "Loading...")
        Request("specs " .. guid)
        return
    end
    for _, mode in ipairs(MODES) do
        if #names[mode] > 0 then Add(level, HEADINGS[mode]) end
        for _, name in ipairs(names[mode]) do
            Add(level, SPECS[strsub(name, 1, -5)], nil, PickSpec, guid, name)
        end
    end
end

-- Refills the submenu if the mouse is still on its entry.
function ShowSpecs(guid, names)
    specNames[guid] = names
    local list = DropDownList3 -- Squire, then this
    if waiting ~= guid or not (list and list:IsShown()) then return end
    local _, button = list:GetPoint()
    if button and button.func == Cascade and button.arg2 == guid then Cascade(button) end
end

local function AddActions(guid)
    for _, group in ipairs(ACTIONS) do
        local titled = false
        for i = 2, #group do
            local command = group[i]
            if Applies(command, guid) then
                if not titled then Add(2, group == CLASS_ACTIONS and className or group[1]) end
                titled = true
                if command.fill then
                    AddSubmenu(2, command[2], command[3], command.fill, guid)
                else
                    Add(2, command[2], command[3], Run, command, guid)
                end
            end
        end
    end
end

-- A target's entries act on every bot of the group, leader or not.
local function ToAll(_, command)
    if Leading() then
        Tell(0, command[1])
    else
        EachBot(function(bot) Tell(bot, command[1]) end)
    end
    CloseDropDownMenus()
end

-- Each bot is told only what the NPC offers it: quests first, then to equip its upgrades, then to
-- sell and repair. The module hands them over in this order, a moment apart.
local function RunErrands()
    EachBot(function(bot)
        local quests = Serves(talk, bot) or Serves(accept, bot)
        if Serves(talk, bot) then Tell(bot, talk[1]) end
        if Serves(accept, bot) then Tell(bot, accept[1]) end
        if quests or Serves(sellgray, bot) or Serves(repair, bot) then Tell(bot, "equip upgrade") end
        if Serves(sellgray, bot) then Tell(bot, sellgray[1]) end
        if Serves(repair, bot) then Tell(bot, repair[1]) end
    end)
    CloseDropDownMenus()
end

local function SetHome()
    EachBot(function(bot)
        if Serves(home, bot) then Tell(bot, home[1]) end
    end)
    CloseDropDownMenus()
end

local function AddTarget(commands)
    if commands == ENEMY then
        for _, command in ipairs(ENEMY) do
            if Applies(command, 0) then Add(2, command[2], command[3], ToAll, command) end
        end
        return
    end
    if ServesAny(ERRANDS, 0) then
        Add(2, "Run Errands", "Turn in and accept quests, equip upgrades, then sell junk and repair: whatever this NPC offers.", RunErrands)
    end
    if Serves(home, 0) then Add(2, home[2], home[3], SetHome) end
end

local function OnRoster(_, verb, guid)
    SquireSend(verb .. " " .. guid)
    CloseDropDownMenus()
end

local sorted = {}
local function ByName(a, b) return Name(a) < Name(b) end

-- My own menu: every character to add, and dismissal.
local function AddRoster()
    wipe(sorted)
    -- Only those listed below: every name sorted is a string made.
    for guid in pairs(bots) do
        local flags = Flags(guid)
        if flags == 0 or Has(flags, 2) and not InGroup() then sorted[#sorted + 1] = guid end
    end
    table.sort(sorted, ByName)
    if not InGroup() then Add(2, "Manage") end -- in a group, it follows the actions under that heading
    for _, guid in ipairs(sorted) do
        local flags = Flags(guid)
        if flags == 0 then
            Add(2, ROSTER.add[1] .. Name(guid), ROSTER.add[2], OnRoster, "add", guid)
        elseif Has(flags, 2) and not InGroup() then
            Add(2, ROSTER.remove[1] .. Name(guid), ROSTER.remove[2], OnRoster, "remove", guid)
        end
    end
    if InGroup() then Add(2, "Dismiss All", "Log out every bot of mine in the group.", OnRoster, "remove", 0) end
end

-- Whether the unit's menu gets a Squire entry; with fill, also adds its submenu.
local function Offer(unit, fill)
    if not unit then return end
    local guid = UnitIsPlayer(unit) and Guid(unit)
    local flags = guid and Flags(guid) or 0

    if UnitIsUnit(unit, "player") then
        if InGroup() and not Leading() then return end
        if fill then
            if InGroup() then AddActions(0) end
            AddRoster()
        end
        return true
    end

    if flags > 0 then
        if fill then
            className, class = UnitClass(unit)
            if Has(flags, 1) then AddActions(guid) end
            if Has(flags, 2) then Add(2, "Dismiss Bot", ROSTER.remove[2], OnRoster, "remove", guid) end
        end
        return true
    end

    -- Anything else I have targeted: enemies to fight, NPCs to deal with.
    if unit ~= "target" then return end
    local commands = UnitCanAttack("player", unit) and ENEMY or not guid and FRIEND
    if not commands or not InGroup() then return end
    if EachBot(function(bot) return ServesAny(commands, bot) end) then
        if fill then AddTarget(commands) end
        return true
    end
end

local function FillSquire(_, unit) Offer(unit, true) end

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

hooksecurefunc("UnitPopup_ShowMenu", function(_, _, unit)
    if not SquireReady or UIDROPDOWNMENU_MENU_LEVEL > 1 then return end
    if Offer(unit) then
        AddSubmenu(1, "Squire", nil, FillSquire, unit)
        MoveToTop()
    end
    wipe(specNames)
    if unit then Request() end -- for the next time a menu opens
    if unit == "target" then AskServices() end
end)
