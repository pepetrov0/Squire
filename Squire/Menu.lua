-- Bot actions in the unit menus, under one Squire entry: a bot's own menu acts on it, mine (as
-- leader) on the whole group, and a target's on every bot. One flat list, one click per entry, a
-- confirmation only before what overwrites a bot's settings or talents. The submenus inside it are Formation, Role, Specialization and
-- the class choices, Quests and Professions.
-- They are filled and shown here, in the client's own dropdown lists, when the mouse enters their
-- entry; 3.3.5 unit menus break on a third level of their own. Menus and rosters are rebuilt often, so buttons carry plain values and nothing is built
-- per button.
--
-- A command is { playerbots command, label, help }. What a bot is told is decided here, not by the
-- server. Extra fields:
--   when(guid)     whether it is offered; guid 0 is the whole group
--   state          the movement strategy it leaves the bot with: checked while that lasts
--   npc            offered in a target's menu only if the NPC has this service for the bot
--   also           { command, ... } sent after the first
--   run(guid)      does something else than send the command
--   confirm        asks this first, %s being the bot's name or "every bot"
--   fill           fill(level, guid) adds the entries of its submenu

local function InGroup() return GetNumRaidMembers() > 0 or GetNumPartyMembers() > 0 end

local function Leading()
    if GetNumRaidMembers() > 0 then return IsRaidLeader() end
    return IsPartyLeader()
end

-- [guid] = its "bot" message. Two tables are reused in turn, so a roster allocates next to nothing.
local bots, spare, incoming = {}, {}, nil
-- [healer guid] = the guid of the only one it heals, 0 for several. Swapped like the roster.
local focus, focusSpare, focusIncoming = {}, {}, nil
-- The roster's "has" and "formation" messages, kept whole and searched only when a menu shows them.
local details, detailsSpare, detailsIncoming = {}, {}, nil
-- [key .. guid] = what was picked since the last roster, which the menu checks meanwhile.
local marks = {}

-- Flags: 1 may command, 2 added by me, 4 tank, 8 healer, 16 favours someone when healing, 32 times the
-- talent tree (1 to 3), 128 saves mana, 0 my offline character (or not in the roster).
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

local FillFormations, FillSpecs, FillRoles, FillChoices, FillHealers, FillQuests, FillProfessions, FillBosses, FillPullModes -- defined below
local class, className -- of the bot whose menu is open, such as "PALADIN", "Paladin"

local function Tell(guid, command) SquireSend("cmd " .. guid .. " 0 " .. command) end

StaticPopupDialogs.SQUIRE_CONFIRM = { text = "%s", button1 = YES, button2 = NO,
    OnAccept = function(_, action) action() end, timeout = 0, whileDead = 1, hideOnEscape = 1 }

local function Confirm(question, action) StaticPopup_Show("SQUIRE_CONFIRM", question, nil, action) end

-- A strategy change ("co", "nc" or "de" and a list), which skips the module's queue. A bot keeps only
-- one pending command of each name, so each list must hold every change to its state.
local function Change(guid, command) SquireSend("cmd " .. guid .. " 1 " .. command) end

-- Calls f for each commandable bot of the group until one call returns true, and says whether one did.
local function EachBot(f)
    local units, count = Members()
    for i = 1, count do
        local bot = Guid(units[i])
        if Has(Flags(bot), 1) and f(bot, units[i]) then return true end
    end
    return false
end

-- Whether the bot's strategies of that state (" co ," or " nc ,") include the name; without a name,
-- whether they are known at all. Strings are made only for the bot's own messages.
local function Strategy(guid, state, name)
    for _, message in ipairs(details) do
        if strfind(message, "^has ") and SquireNumber(message, 5) == guid and strfind(message, state, 1, true)
            and (not name or strfind(message, "," .. name .. ",", 1, true)) then
            return true
        end
    end
    return false
end

local function Is(bot, key, value, read)
    local mark = marks[key] and marks[key][bot]
    if mark then return mark == value end
    return read(bot, value)
end

-- Whether the value is the bot's current one, for the group any bot's. read(bot, value) asks the roster.
local function Current(guid, key, value, read)
    if guid ~= 0 then return Is(guid, key, value, read) end
    local units, count = Members()
    for i = 1, count do
        local bot = Guid(units[i])
        if Has(Flags(bot), 1) and Is(bot, key, value, read) then return true end
    end
    return false
end

local function Pick(guid, key, value)
    marks[key] = marks[key] or {}
    if guid ~= 0 then marks[key][guid] = value return end
    EachBot(function(bot) marks[key][bot] = value end)
end

-- Fleeing is following passively, so that does not count as Follow Me.
local function Moving(bot, name)
    return Strategy(bot, " nc ,", name) and (name ~= "follow" or not Strategy(bot, " nc ,", "passive"))
end

local function InFormation(bot, name)
    for _, message in ipairs(details) do
        if strfind(message, "^formation ") and SquireNumber(message, 11) == bot then
            return strfind(message, name, -#name, true) ~= nil
        end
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
local Commandable, Tank, Saving = Role(1), Role(4), Role(128)

-- The roles of a talent tree, by class and the tree's number. A tree with one role is left out.
local ROLE_SETS = {
    DRUID = { [2] = "feral", [3] = "healer" },
    PALADIN = { [1] = "holy", [3] = "retribution" },
    PRIEST = { [1] = "healer", [2] = "healer" },
    SHAMAN = { [3] = "healer" },
}
local function Tree(guid) return math.floor(Flags(guid) / 32) % 4 end

-- Whether the unit is a bot with a healing talent tree, whatever it is doing now.
local function HealSpec(unit)
    local _, unitClass = UnitClass(unit)
    local sets = ROLE_SETS[unitClass]
    local set = sets and sets[Tree(Guid(unit))]
    return set == "healer" or set == "holy"
end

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

-- Save mana goes by talent tree, so a healer spec keeps it while off-healing.
local Spends = AnyBot(function(unit) return HealSpec(unit) and not Saving(Guid(unit)) end)
local Saves = AnyBot(function(unit) return HealSpec(unit) and Saving(Guid(unit)) end)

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

-- Strategies by role, applied on top of the defaults a reset restores. A bot ignores what its class
-- lacks. No "+loot": it is a default, and playerbots refuses a whole list naming it for a random bot.
local RECOMMENDED = {
    tank = { "co +avoid aoe,+potions,+racials,+tank assist", "nc +follow,+food,+quest,+tank assist", "de +dead" },
    healer = { "co +avoid aoe,+potions,+racials,+save mana,+cure", "nc +follow,+food,+quest,+save mana,+cure",
        "de +dead" },
    dps = { "co +avoid aoe,+potions,+racials,+dps assist,+threat", "nc +follow,+food,+quest,+dps assist",
        "de +dead" },
}

local function ApplyRole(bot)
    local flags = Flags(bot)
    for _, command in ipairs(RECOMMENDED[Has(flags, 4) and "tank" or Has(flags, 8) and "healer" or "dps"]) do
        Change(bot, command)
    end
end

-- The reset can change a bot's role, so the rest waits for the roster that follows it.
local function Recommend(guid)
    SquireSend("reset " .. guid)
    applying = guid
    Request()
end

local function FinishRecommend()
    local guid = applying
    applying = nil
    if guid == 0 then EachBot(ApplyRole) else ApplyRole(guid) end
    SquireLog("applied the recommended settings.")
end

-- "reset" drops what the bot is doing, the module's reset its saved settings.
local function Unstuck(guid)
    Tell(guid, "reset")
    SquireSend("reset " .. guid)
    Tell(guid, "summon")
end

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
    return sets and sets[Tree(guid)]
end

local function InRole(bot, role)
    if not Strategy(bot, " co ,") then return false end
    local set, current = RoleSet(bot), "dps"
    if set == "holy" and Strategy(bot, " co ,", "offheal") then
        current = "offheal"
    elseif set == "healer" or set == "holy" then
        current = Strategy(bot, " co ,", "healer dps") and "healdps" or "heal"
    elseif Strategy(bot, " co ,", "offheal") then
        current = "offheal"
    elseif Has(Flags(bot), 4) then
        current = "tank"
    end
    return role == current
end

local function PickRole(_, guid, role)
    Pick(guid, "role", role)
    local set, tank = RoleSet(guid), role == "tank"
    if set == "holy" and role == "offheal" then
        -- Replaces holy, the two exclude each other.
        Change(guid, "co -healer dps,+offheal")
    elseif set == "healer" or set == "holy" then
        Change(guid, "co " .. (set == "holy" and "+holy," or "") .. (role == "healdps" and "+" or "-") .. "healer dps")
    elseif set == "retribution" then
        Change(guid, role == "offheal" and "co +offheal" or "co +ret")
    else
        -- A druid's off-healing is an extra on top of cat.
        local assist = tank and "tank assist" or "dps assist"
        Change(guid, "co " .. (tank and "-offheal,+tank,+pull,+pull back,+tank face,"
            or (role == "offheal" and "+cat,+offheal" or "-offheal,+cat") .. ",-pull back,-tank face,")
            .. "+" .. assist)
        Change(guid, "nc +" .. assist)
        -- The menu shows the last roster, so mark the new role until the next one.
        local flags = Flags(guid)
        flags = flags - (Has(flags, 4) and 4 or 0) + (tank and 4 or 0)
        SetFlags(guid, flags)
    end
    CloseDropDownMenus()
end

-- Marks the roster entries of those the test passes, so the menu offers the way back before the next roster.
local function Mark(guid, bit, on, test)
    EachBot(function(bot, unit)
        local flags = Flags(bot)
        if (guid == 0 or guid == bot) and test(bot, unit) and Has(flags, bit) ~= on then
            SetFlags(bot, flags + (on and bit or -bit))
        end
    end)
end

local function SaveMana(guid, on)
    local change = on and "+save mana" or "-save mana"
    Change(guid, "co " .. change)
    Change(guid, "nc " .. change)
    Mark(guid, 128, on, function(_, unit) return HealSpec(unit) end)
end

-- The unit id of the group member with that guid, 0 being me.
local function Member(guid)
    if guid == 0 then return "player" end
    local units, count = Members()
    for i = 1, count do
        if Guid(units[i]) == guid then return units[i] end
    end
end

local function Healing(bot) return Has(Flags(bot), 8) end
local function AnyHealer() return EachBot(Healing) end

-- Whether some healer does not yet heal only that member.
local function Unfocused(guid)
    local unit = Member(guid)
    if not unit then return false end
    local target = Guid(unit)
    return EachBot(function(bot) return Has(Flags(bot), 8) and focus[bot] ~= target end)
end

-- The healer, or for 0 every healer, drops whoever it healed for this one.
local function HealOnly(guid, healer)
    local unit = Member(guid)
    if not unit then return end
    local target = Guid(unit)
    EachBot(function(bot)
        local flags = Flags(bot)
        if healer ~= 0 and healer ~= bot or not Has(flags, 8) or focus[bot] == target then return end
        if Has(flags, 16) then Tell(bot, "focus heal clear") else SetFlags(bot, flags + 16) end
        Tell(bot, "focus heal +" .. UnitName(unit))
        focus[bot] = target
    end)
end

local function Focuses(bot) return Has(Flags(bot), 8) and Has(Flags(bot), 16) end

local function HealEqually()
    EachBot(function(bot)
        if not Focuses(bot) then return end
        Tell(bot, "focus heal clear")
        SetFlags(bot, Flags(bot) - 16)
        focus[bot] = nil
    end)
end

local function FillHeal(...) FillHealers(...) end
local healMe = { "focus heal", "Heal Me Only", "Choose who heals only me.",
    when = function(guid) return guid == 0 and AnyHealer() end, fill = FillHeal }
local healOnly = { "focus heal", "Heal Only", "Choose who heals only this one.",
    when = function(guid) return guid ~= 0 and AnyHealer() end, fill = FillHeal }
local healEqually = { "focus heal clear", "Heal Everyone Equally", "Healers stop favouring anyone.",
    when = function(guid) return Member(guid) and EachBot(Focuses) end, run = HealEqually }

local follow = { "follow", "Follow Me", "Follow me again.", state = "follow" }
local attack = { "attack", "Attack", "Attack my target." }
local tankattack = { "tank attack", "Tank Attack", "Tanks engage.", when = Tank }
local pull = { "pull", "Pull", "The tank pulls my target.", when = Tank }
local talk = { "talk", "Talk / Turn In Quests", "Talk to my target and turn in finished quests.", npc = 1 }
local accept = { "accept *", "Accept All Quests", "Accept every quest offered by those nearby.", npc = 2 }
local home = { "home", "Set Hearthstone Here", "Make a nearby innkeeper's inn your home.", npc = 16 }
local selljunk = { "s vendor", "Sell Junk", "Sell unneeded items to a nearby vendor.", npc = 4 }
local repair = { "repair", "Repair", "Repair at a nearby vendor.", npc = 8 }

-- What only one class can be told: { class, label, help, states, { name, label }, ... }. The names are
-- playerbots strategies, turned on by those commands ("co" in combat, "nc" out of it), where each replaces the
-- others of its entry. Only what the bot keeps up by itself belongs here.
local CHOICES = {
    { "HUNTER", "Aspect", "Choose the aspect it keeps up.", { "co", "nc" },
        { "bdps", "Hawk" }, { "bspeed", "Pack" }, { "rnature", "Wild" } },
    { "MAGE", "Armor", "Choose the armor it keeps up.", { "co", "nc" },
        { "bdps", "Molten Armor" }, { "bmana", "Mage Armor" } },
    -- playerbots reads the blessing from the non-combat strategies only.
    { "PALADIN", "Blessing", "Choose the blessing it hands out.", { "nc" },
        { "bkings", "Kings" }, { "bmight", "Might" }, { "bwisdom", "Wisdom" }, { "bsanc", "Sanctuary" } },
    { "PALADIN", "Aura", "Choose the aura it keeps up.", { "co", "nc" },
        { "barmor", "Devotion" }, { "baoe", "Retribution" }, { "bcast", "Concentration" }, { "bspeed", "Crusader" },
        { "rshadow", "Shadow Resistance" }, { "rfrost", "Frost Resistance" }, { "rfire", "Fire Resistance" } },
    { "SHAMAN", "Earth Totem", "Choose its earth totem.", { "co" },
        { "strength of earth", "Strength of Earth" }, { "stoneskin", "Stoneskin" }, { "tremor", "Tremor" },
        { "earthbind", "Earthbind" } },
    { "SHAMAN", "Fire Totem", "Choose its fire totem.", { "co" },
        { "searing", "Searing" }, { "magma", "Magma" }, { "flametongue", "Flametongue" }, { "wrath", "Wrath" },
        { "frost resistance", "Frost Resistance" } },
    { "SHAMAN", "Water Totem", "Choose its water totem.", { "co" },
        { "healing stream", "Healing Stream" }, { "mana spring", "Mana Spring" }, { "cleansing", "Cleansing" },
        { "fire resistance", "Fire Resistance" } },
    { "SHAMAN", "Air Totem", "Choose its air totem.", { "co" },
        { "windfury", "Windfury" }, { "wrath of air", "Wrath of Air" }, { "grounding", "Grounding" },
        { "nature resistance", "Nature Resistance" } },
    { "WARLOCK", "Soulstone", "Choose who it keeps a soulstone on.", { "nc" },
        { "ss self", "Itself" }, { "ss master", "Me" }, { "ss tank", "Tank" }, { "ss healer", "Healer" } },
    { "WARLOCK", "Demon", "Choose the demon it summons.", { "nc" },
        { "imp", "Imp" }, { "voidwalker", "Voidwalker" }, { "succubus", "Succubus" },
        { "felhunter", "Felhunter" }, { "felguard", "Felguard" } },
    { "WARLOCK", "Curse", "Choose the curse it uses.", { "co" },
        { "curse of agony", "Agony" }, { "curse of elements", "Elements" }, { "curse of doom", "Doom" },
        { "curse of exhaustion", "Exhaustion" }, { "curse of tongues", "Tongues" },
        { "curse of weakness", "Weakness" } },
    { "WARLOCK", "Weapon Stone", "Choose the stone it puts on its weapon.", { "nc" },
        { "spellstone", "Spellstone" }, { "firestone", "Firestone" } },
}

-- Their menu entries, under a heading named after the class.
local CLASS_ACTIONS = { "Class" }
for _, choice in ipairs(CHOICES) do
    CLASS_ACTIONS[#CLASS_ACTIONS + 1] = { choice[1], choice[2], choice[3],
        when = function(guid) return guid ~= 0 and class == choice[1] end,
        fill = function(level, guid) FillChoices(level, guid, choice) end }
end

-- mod-dungeon-clear, spoken to directly, see the protocol. Its state is the last "STATUS" it sent, and
-- without one, as on a server that lacks it, nothing is offered.
local inDungeon = false
local run = {} -- tank (its name), on, paused, boss (the next one's name), pull (the mode)
local bosses, incomingBosses = {}, nil -- { entry, name, status }

local function Dungeon(command)
    if SquireReady and inDungeon then
        SendAddonMessage("DC", "CMD\t" .. command, GetNumRaidMembers() > 0 and "RAID" or "PARTY")
    end
end

-- "addon" keeps its reply out of the companion addon's chat. It answers in order, so this reads the result.
local function DungeonDo(command)
    Dungeon(command)
    Dungeon("status\taddon")
    CloseDropDownMenus()
end

-- A when(): the menu is of the bot tank leading the clear, in the given state.
local function Clearing(test)
    return function(guid)
        return inDungeon and guid ~= 0 and Name(guid) == run.tank and Has(Flags(guid), 4) and test()
    end
end
local Off = Clearing(function() return not run.on end)
local On = Clearing(function() return run.on end)
local Running = Clearing(function() return run.on and not run.paused end)
local Paused = Clearing(function() return run.on and run.paused end)

local function DungeonMessage(message, sender)
    if strfind(message, "^STATUS\t") then
        if not (UnitInParty(sender) or UnitInRaid(sender)) then return end
        local on, boss, state = strmatch(message, "^STATUS\t(%d)\t%d+\t([^\t]*)\t[^\t]*\t%d+\t([^\t]*)")
        if on then
            run.tank, run.on, run.paused, run.boss = sender, on == "1", state == "paused", boss
            run.pull = tonumber(strmatch(message, "\t(%d)\t%d$"))
        end
    elseif sender ~= run.tank then
        local err = strmatch(message, "^ERROR\t(.+)$")
        if err and sender == UnitName("player") then SquireLog(err) end
    elseif message == "BOSS_START" then
        incomingBosses = {}
    elseif message == "BOSS_END" then
        bosses, incomingBosses = incomingBosses or bosses, nil
    elseif incomingBosses then
        local entry, name, status = strmatch(message, "^BOSS\t(%d+)\t[^\t]*\t([^\t]*)\t(%a+)")
        -- Events and objectives are listed too, but are not bosses to go to.
        if entry and not strfind(name, "^Event: ") and not strfind(name, "^Objective: ") then
            incomingBosses[#incomingBosses + 1] = { entry, name, status }
        end
    end
end

-- A bot's menu and my own: { heading, command, ... }
local ACTIONS = {
    { "Movement",
        follow,
        { "stay", "Hold Position", "Stay where you are now.", state = "stay" },
        { "flee", "Fall Back", "Stop fighting and follow me, until told to do something else.", state = "passive" },
        { "summon", "Summon to Me", "Teleport to where I am." },
        { "formation", "Formation", "Choose where it moves around me.", fill = function(...) FillFormations(...) end },
    },
    CLASS_ACTIONS,
    { "Combat",
        -- A group can get both.
        { "save mana", "Save Mana", "Hold back costly heals when low on mana.",
            when = Spends, run = function(guid) SaveMana(guid, true) end },
        { "save mana off", "Stop Saving Mana", "Use any heal, however low on mana.",
            when = Saves,
            run = function(guid) SaveMana(guid, false) end },
        healMe,
        healOnly,
        healEqually,
        { "role", "Role", "Choose what it does in a fight.",
            when = function(guid) return guid ~= 0 and RoleSet(guid) ~= nil end,
            fill = function(...) FillRoles(...) end },
    },
    { "Recovery",
        { "rebuff", "Rest and Rebuff", "Cast buffs again, then eat and drink.", also = { "eat", "drink" } },
        { "unstuck", "Unstuck", "Stop everything, delete saved settings, then teleport to me.", run = Unstuck,
            confirm = "Unstuck %s? This deletes saved settings." },
        { "release", "Release Spirit", "Release after dying.",
            when = AnyBot(function(unit) return UnitIsDead(unit) and not UnitIsGhost(unit) end) },
        { "revive", "Revive at Healer", "Revive at the spirit healer.", when = AnyBot(function(unit) return UnitIsGhost(unit) end) },
    },
    { "Character",
        { "maintenance", "Maintenance", "Restock, repair and catch up on upkeep, if the server allows it." },
        { "equip upgrade", "Equip Upgrades", "Equip better gear from the bags." },
        { "bags", "Bags", "Open its bags. Right-click there uses, equips or opens, and sells at a vendor.",
            when = function(guid) return guid ~= 0 end, run = function(guid) SquireOpenBags(guid, Name(guid)) end },
        { "spellbook", "Spellbook", "Open its spellbook and cast from it.",
            when = function(guid) return guid ~= 0 end, run = function(guid) SquireOpenSpellbook(guid, Name(guid)) end },
        { "quests", "Quests", "Abandon or share its quests.",
            when = function(guid) return guid ~= 0 end, fill = function(...) FillQuests(...) end },
        { "profs", "Professions", "Not available yet.",
            when = function(guid) return guid ~= 0 end, fill = function(level) FillProfessions(level) end },
        { "specs", "Specialization", "Switch to one of the premade specs for its class.",
            when = function(guid) return guid ~= 0 end, fill = function(...) FillSpecs(...) end },
    },
    { "Dungeon",
        { "dc on", "Start Clearing", "Lead the group through the dungeon.", when = Off,
            run = function() DungeonDo("on") end },
        { "dc off", "Stop Clearing", "Stop clearing the dungeon.", when = On,
            run = function() Confirm("Stop clearing the dungeon?", function() DungeonDo("off") end) end },
        { "dc pause", "Pause Clearing", "Hold here, keeping the progress.", when = Running,
            run = function() DungeonDo("pause\tpause") end },
        { "dc resume", "Resume Clearing", "Carry on with the clear.", when = Paused,
            run = function() DungeonDo("pause\tresume") end },
        { "dc go", "Go to Boss", "Head for a boss.", when = On, fill = function(...) FillBosses(...) end },
        { "dc pull", "Pull Mode", "Choose how the tank takes on each pack.", when = On,
            fill = function(...) FillPullModes(...) end },
        { "dc skip", "Skip Next Boss", "Leave out the next boss or event.", when = On,
            run = function()
                Confirm(format("Skip %s?", run.boss ~= "None" and run.boss or "the next step"),
                    function() DungeonDo("skip") end)
            end },
    },
    { "Manage",
        { "reset botAI", "Use Recommended Settings",
            "Delete saved settings, then set sensible strategies for each bot's role.", run = Recommend,
            confirm = "Use recommended settings for %s? This deletes saved settings." },
    },
}

-- What a target's menu offers.
local ENEMY = { attack, tankattack, pull }
local ERRANDS = { talk, accept, selljunk, repair }
local FRIEND = { talk, accept, selljunk, repair, home }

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

local Refill -- defined below
local specNames = {} -- [guid] = { pve = { playerbots name, ... }, pvp = ... }, until the next unit menu
local specs -- the reply being received: { guid, names }
local questLists = {} -- [guid] = { { id, shareable, title }, ... }, until the next unit menu
local quests -- the reply being received: { guid, list }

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
    if event == "PLAYER_ENTERING_WORLD" then
        -- The tank speaks up on its own, so listen for as long as I am in a dungeon.
        local _, kind = IsInInstance()
        inDungeon = kind == "party" or kind == "raid"
        wipe(run)
        wipe(bosses)
        if inDungeon then
            events:RegisterEvent("CHAT_MSG_ADDON")
        elseif pending == 0 then
            events:UnregisterEvent("CHAT_MSG_ADDON")
        end
        RequestSoon()
    elseif event == "PLAYER_TARGET_CHANGED" then
        wipe(services)
        AskServices()
    elseif event ~= "CHAT_MSG_ADDON" then
        RequestSoon()
    elseif prefix == "DC" then
        if inDungeon then DungeonMessage(message, sender) end
    elseif prefix ~= "SQUIRE" or sender ~= UnitName("player") then
        return
    elseif message == "bots" then
        incoming, focusIncoming, detailsIncoming = wipe(spare), wipe(focusSpare), wipe(detailsSpare)
    elseif message == "npc" then
        wipe(services)
    elseif message == "bots end" or message == "npc end" or message == "specs end" or message == "quests end" then
        if message == "bots end" and incoming then
            local had = Commandable(0)
            bots, spare, incoming = incoming, bots, nil
            focus, focusSpare = focusIncoming, focus
            details, detailsSpare = detailsIncoming, details
            wipe(marks)
            if not had then AskServices() end -- a target picked before I had bots
            if applying then FinishRecommend() end
            if EachBot(Tank) then Dungeon("status\taddon") end
        elseif message == "specs end" and specs then
            specNames[specs[1]] = specs[2]
            Refill(specs[1])
            specs = nil
        elseif message == "quests end" and quests then
            questLists[quests[1]] = quests[2]
            Refill(quests[1])
            quests = nil
        end
        pending = pending - 1
        if pending <= 0 then
            pending = 0
            if not inDungeon then events:UnregisterEvent("CHAT_MSG_ADDON") end
        end
    elseif strmatch(message, "^specs %d+ %d+$") then
        specs = { tonumber(strmatch(message, "%d+")), { pve = {}, pvp = {} } }
    elseif specs and strmatch(message, "^spec ") then
        local name, spec, mode = strmatch(message, "^spec %d+ ((.-) (pv[ep]))$")
        if SPECS[spec] then specs[2][mode][#specs[2][mode] + 1] = name end
    elseif specs and strmatch(message, "^active ") then
        specs[2].active = strsub(message, 8)
    elseif incoming and (strfind(message, "^has %d+ %a+ ") or strfind(message, "^formation %d+ ")) then
        detailsIncoming[#detailsIncoming + 1] = message
    elseif strmatch(message, "^quests %d+$") then
        quests = { tonumber(strmatch(message, "%d+")), {} }
    elseif quests and strmatch(message, "^quest ") then
        local id, shareable, title = strmatch(message, "^quest (%d+) ([01]) (.+)$")
        if id then quests[2][#quests[2] + 1] = { tonumber(id), shareable == "1", title } end
    elseif strmatch(message, "^npc ") then
        local guid, offered = strmatch(message, "^npc (%d+) (%d+)$")
        if guid then services[tonumber(guid)] = tonumber(offered) end
    elseif incoming and strfind(message, "^bot %d+ %d+ ") then
        incoming[SquireNumber(message, 5)] = message
    elseif incoming and strfind(message, "^focus %d+ %d+$") then
        local healer, i = SquireNumber(message, 7)
        focusIncoming[healer] = focusIncoming[healer] and 0 or SquireNumber(message, i)
    end
end)

local info, added = {}, 0 -- the client copies info into the button, so one table serves them all

-- An entry without a func is a title. One given checked as true or false shows a check box.
local function Add(level, text, help, func, arg1, arg2, checked)
    wipe(info)
    info.text, info.checked = text, checked
    if checked == nil then info.notCheckable = 1 end
    if func then
        info.func, info.arg1, info.arg2 = func, arg1, arg2
        if help then info.tooltipTitle, info.tooltipText, info.tooltipOnButton = text, help, 1 end
    else
        info.isTitle = 1
    end
    added = added + 1
    UIDropDownMenu_AddButton(info, level)
end

local function ShowCheckBox(button)
    if button.notCheckable then button.check.backdrop:Hide() else button.check.backdrop:Show() end
end

-- ElvUI's check box, as its dropdown skin makes it.
local function SkinCheck(button, E)
    local check = _G[button:GetName() .. "Check"]
    check:Size(12)
    check:Point("LEFT", 1, 0)
    check:CreateBackdrop()
    check:SetTexture(E.media.normTex)
    check:SetVertexColor(1, 0.82, 0, 0.8)
    button.check = check
    hooksecurefunc(button, "Show", ShowCheckBox)
end

-- ElvUI skins a list made after its first menu only in part, and never its buttons, so do it the way
-- it skinned the first list.
local function Skin(level)
    local model = DropDownList1MenuBackdrop
    if not (ElvUI and model and model.template) then return end
    local name = "DropDownList" .. level
    for _, suffix in ipairs({ "Backdrop", "MenuBackdrop" }) do
        local backdrop = _G[name .. suffix]
        if not backdrop.template then backdrop:SetTemplate(model.template) end
    end
    local E = ElvUI[1]
    local skins = E:GetModule("Skins")
    for i = 1, _G[name].numButtons do
        local button = _G[name .. "Button" .. i]
        if not button.isSkinned then
            skins:HandleButtonHighlight(_G[name .. "Button" .. i .. "Highlight"])
            if E.private.skins.dropdownCheckBoxSkin then SkinCheck(button, E) end
            button.isSkinned = true
        end
        if button.check then ShowCheckBox(button) end -- it was shown before it was skinned
    end
end

local function Do(command, guid)
    if command.state then Pick(guid, "move", command.state) end
    if command.run then
        command.run(guid)
    else
        Tell(guid, command[1])
        if command.also then
            for _, also in ipairs(command.also) do Tell(guid, also) end
        end
    end
end

local function Run(_, command, guid)
    if command.confirm then
        Confirm(format(command.confirm, guid == 0 and "every bot" or Name(guid)), function() Do(command, guid) end)
    else
        Do(command, guid)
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
        listButtons[level] = buttons
    end
    -- The client makes more as longer lists need them.
    for i = #buttons + 1, UIDROPDOWNMENU_MAXBUTTONS do buttons[i] = _G["DropDownList" .. level .. "Button" .. i] end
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
    Pick(guid, "formation", name)
    Tell(guid, "formation " .. name)
    CloseDropDownMenus()
end

function FillFormations(level, guid)
    for _, formation in ipairs(FORMATIONS) do
        Add(level, formation[2], formation[3], PickFormation, guid, formation[1],
            Current(guid, "formation", formation[1], InFormation))
    end
end

function FillRoles(level, guid)
    for _, role in ipairs(ROLES[RoleSet(guid)]) do
        Add(level, LABELS[role][1], LABELS[role][2], PickRole, guid, role, Current(guid, "role", role, InRole))
    end
end

local function PickHealer(_, guid, healer)
    HealOnly(guid, healer)
    CloseDropDownMenus()
end

-- All of them or one, checked if already healing only that member.
function FillHealers(level, guid)
    local unit = Member(guid)
    if not unit then return end
    local target = Guid(unit)
    Add(level, "All Healers", nil, PickHealer, guid, 0, not Unfocused(guid))
    EachBot(function(bot)
        if Healing(bot) then Add(level, Name(bot), nil, PickHealer, guid, bot, focus[bot] == target) end
    end)
end

local function PickChoice(choice, guid, name)
    Pick(guid, choice[2], name)
    for _, state in ipairs(choice[4]) do Change(guid, state .. " +" .. name) end
    CloseDropDownMenus()
end

local function OnChoice(_, pick, name) PickChoice(pick[1], pick[2], name) end

function FillChoices(level, guid, choice)
    local pick = { choice, guid }
    -- The last state: non-combat where the choice has it.
    local function Chosen(bot, name) return Strategy(bot, " " .. choice[4][#choice[4]] .. " ,", name) end
    for i = 5, #choice do
        Add(level, choice[i][2], nil, OnChoice, pick, choice[i][1], Current(guid, choice[2], choice[i][1], Chosen))
    end
end

local function PickSpec(_, guid, name)
    Confirm(format("Switch %s to %s (%s)? This replaces its talents.", Name(guid), SPECS[strsub(name, 1, -5)],
        HEADINGS[strsub(name, -3)]), function() Tell(guid, "talents spec " .. name) end)
    CloseDropDownMenus()
end

local waiting -- the guid whose submenu says "Loading..."

local function DropQuest(guid, id, title)
    Confirm(format("Have %s abandon %s?", Name(guid), title), function() Tell(guid, "drop " .. id) end)
end

local function PickQuest(_, pick, verb)
    local guid, id, title = pick[1], pick[2][1], pick[2][3]
    if verb == "drop" then DropQuest(guid, id, title) else Tell(guid, "share " .. id) end
    CloseDropDownMenus()
end

local function FillQuest(level, pick)
    Add(level, "Abandon", "Remove it from the bot's quest log.", PickQuest, pick, "drop")
    if pick[2][2] then Add(level, "Share", "The bot shares it with the group.", PickQuest, pick, "share") end
end

function FillQuests(level, guid)
    local list = questLists[guid]
    if not list then
        waiting = guid
        Add(level, "Loading...")
        Request("quests " .. guid)
        return
    end
    for _, quest in ipairs(list) do AddSubmenu(level, quest[3], nil, FillQuest, { guid, quest }) end
end

-- A placeholder until professions are built.
function FillProfessions(level) Add(level, "Coming soon") end

local function GoTo(_, entry, name)
    Confirm(format("Head for %s?", name), function() DungeonDo("go\t" .. entry) end)
    CloseDropDownMenus()
end

function FillBosses(level)
    for _, boss in ipairs(bosses) do
        local entry, name, status = boss[1], boss[2], boss[3]
        if status ~= "dead" then
            Add(level, status == "skipped" and name .. " (skipped)" or name, nil, GoTo, entry, name)
        end
    end
end

-- { mod-dungeon-clear's name, label, help }, in the order of its numbers from 0
local PULL_MODES = {
    { "off", "Leeroy", "Walk into each pack and fight where it stands." },
    { "on", "Advanced", "Pull every pack back to a camp." },
    { "dynamic", "Dynamic", "Decide pack by pack." },
}

local function PickPull(_, mode) DungeonDo("pull\t" .. mode) end

function FillPullModes(level)
    for i, mode in ipairs(PULL_MODES) do
        Add(level, mode[2], mode[3], PickPull, mode[1], nil, run.pull == i - 1)
    end
end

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
            Add(level, SPECS[strsub(name, 1, -5)], nil, PickSpec, guid, name, name == names.active)
        end
    end
end

-- Refills the submenu if the mouse is still on its entry.
function Refill(guid)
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
                    local checked
                    if command.state then checked = Current(guid, "move", command.state, Moving) end
                    Add(2, command[2], command[3], Run, command, guid, checked)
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
        if quests or Serves(selljunk, bot) or Serves(repair, bot) then Tell(bot, "equip upgrade") end
        if Serves(selljunk, bot) then Tell(bot, selljunk[1]) end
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

    -- A player in my group who is not a bot can be healed first too.
    if guid and Member(guid) then
        local first, equally = AnyHealer(), healEqually.when(guid)
        if not (first or equally) then return end
        if fill then
            Add(2, "Combat")
            if first then AddSubmenu(2, healOnly[2], healOnly[3], healOnly.fill, guid) end
            if equally then Add(2, healEqually[2], healEqually[3], Run, healEqually, guid) end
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
    wipe(questLists)
    if unit then Request() end -- for the next time a menu opens
    if unit and run.tank and UnitName(unit) == run.tank then
        Dungeon("status\taddon")
        Dungeon("bosses\taddon") -- in before the mouse reaches Go
    end
    if unit == "target" then AskServices() end
end)

-- Abandoning one of my quests offers the same to the bots on it. Who they are is read while the quest
-- is still in my log. "drop" also forgets that a bot completed the quest, so only those on it are told.
local abandoned -- { id, title, guid, ... }

hooksecurefunc("SetAbandonQuest", function()
    local index = GetQuestLogSelection()
    local link = GetQuestLink(index)
    abandoned = link and { tonumber(strmatch(link, "quest:(%d+)")), GetAbandonQuestName() }
    if not abandoned then return end
    EachBot(function(bot, unit)
        if IsUnitOnQuest(index, unit) then abandoned[#abandoned + 1] = bot end
    end)
end)

hooksecurefunc("AbandonQuest", function()
    local quest = abandoned
    abandoned = nil
    if not (quest and quest[3]) then return end
    Confirm(format("Have your bots abandon %s too?", quest[2]), function()
        for i = 3, #quest do Tell(quest[i], "drop " .. quest[1]) end
    end)
end)
