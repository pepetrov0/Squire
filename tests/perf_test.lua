-- Run from the repo root: lua5.1 tests/perf_test.lua
-- Measures the whole addon, the trade code on the largest inventory (16 slots and four 36 slot
-- bags, all full) and the menus in a full raid, and fails when a budget is exceeded.
-- Frames are stubs: this counts the addon's Lua memory, its client API calls and its Lua time,
-- not the client's rendering.
-- Without an argument it runs the Blizzard frames, then both ElvUI modes, then the menus.
local env = dofile("tests/stubs.lua")
local mode = arg[1]
if mode == "menu" then
    env.loadMenu()
elseif mode then
    env.loadElvUI(mode == "elvui-window")
else
    env.load()
end
print("== " .. (mode or "blizzard"))
io.stdout:flush()
local fire, server, tick = env.fire, env.server, env.tick

local function receive(messages)
    for i = 1, #messages do server(messages[i]) end
end

local function used()
    collectgarbage("collect")
    collectgarbage("collect")
    return collectgarbage("count")
end

-- KB allocated by f, counting what would later be collected.
local function allocated(f, ...)
    used()
    collectgarbage("stop")
    local before = collectgarbage("count")
    f(...)
    local kb = collectgarbage("count") - before
    collectgarbage("restart")
    return kb
end

local function calls(f, ...)
    local before = env.calls
    f(...)
    return env.calls - before
end

local failed = false
local function check(name, value, budget, unit)
    local ok = value <= budget
    failed = failed or not ok
    print(format("%-4s %-44s %10.2f %-5s (budget %s)", ok and "ok" or "FAIL", name, value, unit, budget))
end

local function trades()
    -- Built up front: the client creates message strings, not the addon.
    local function snapshot(offered)
        local messages = { "money 1234567", "bag 0 16 0" }
        for bag = 0, 4 do
            if bag > 0 then messages[#messages + 1] = "bag " .. bag .. " 36 4500" end
            for slot = 1, bag == 0 and 16 or 36 do
                messages[#messages + 1] = format("item %d %d %d 20 0 0 0 0 -14 7 %d 0",
                    bag, slot, 6000 + bag * 100 + slot, (bag == 1 and slot == 1) and offered or 0)
            end
        end
        messages[#messages + 1] = "end"
        return messages
    end
    local same, toggled = snapshot(0), snapshot(1)

    local function trade()
        fire("TRADE_SHOW")
        tick()
        receive(same)
        fire("TRADE_CLOSED")
    end

    trade() -- creates the frames
    trade()

    fire("TRADE_SHOW")
    tick()
    receive(same)
    local one = used()
    receive(same) -- fills the second buffer
    check("retained: one snapshot of 160 items", used() - one, 16, "KB")
    -- Not zero: Lua 5.1 recreates the short strings captured from bag and slot numbers, and may
    -- resize its own string table after the forced collection.
    check("allocated: unchanged snapshot", allocated(receive, same), 4, "KB")
    receive(same)
    check("allocated: one item changed", allocated(receive, toggled), 4, "KB")
    check("API calls: unchanged snapshot", calls(receive, toggled), 100, "")
    check("API calls: one item changed", calls(receive, same), 105, "")

    local sent = #env.sent
    for _ = 1, 6 do fire("TRADE_TARGET_ITEM_CHANGED") end
    tick()
    check("requests: six item changes in one frame", #env.sent - sent, 1, "")

    local start = os.clock()
    for i = 1, 500 do receive(i % 2 == 0 and same or toggled) end
    check("CPU time per snapshot", (os.clock() - start) * 1000 / 500, 1, "ms")
    fire("TRADE_CLOSED")

    check("allocated: 100 CHAT_MSG_ADDON outside a trade", allocated(function()
        for _ = 1, 100 do fire("CHAT_MSG_ADDON", "OTHER", "x", "RAID", "Someone") end
    end), 0.1, "KB")
    check("handlers run outside a trade", env.events.events.CHAT_MSG_ADDON and 1 or 0, 0, "")

    env.sent = {} -- the stubs' own log must not count as growth
    local before = used()
    for _ = 1, 200 do trade() end
    env.sent = {}
    check("growth over 200 trades", used() - before, 1, "KB")
end

local function menus()
    -- A full raid I lead: 39 bots, plus 10 offline characters of mine.
    local units, names, guids = { player = 1, target = 99 }, {}, {}
    for i = 1, 40 do units["raid" .. i] = i end
    for unit, guid in pairs(units) do
        guids[unit], names[unit] = format("0x%016X", guid), unit == "player" and "Me" or "Unit" .. guid
    end
    UnitName = function(unit) return names[unit] end
    UnitGUID = function(unit) return guids[unit] end
    UnitIsUnit = function(a, b) return units[a] == units[b] end
    UnitIsPlayer = function(unit) return unit ~= "target" end
    UnitCanAttack = function(_, unit) return unit == "target" end
    UnitInRaid = function(unit) return unit ~= "target" end
    UnitInParty = UnitInRaid
    GetNumRaidMembers = function() return 40 end
    GetNumPartyMembers = function() return 4 end
    IsRaidLeader = function() return true end

    local roster = { "bots" }
    for guid = 2, 50 do
        roster[#roster + 1] = format("bot %d %d Unit%d", guid, guid <= 40 and 15 or 0, guid)
    end
    roster[#roster + 1] = "bots end"

    local lists = env.lists
    local function open(unit, level)
        CloseDropDownMenus(level)
        lists[level].numButtons, lists[level].shown = 0, true
        if level == 1 then UIDropDownMenu_AddButton(env.title) end
        if level == 2 then
            local squire = lists[1].buttons[2]
            squire.arg2 = unit -- as if that unit's menu had just opened
            return squire.enter(squire)
        end
        UIDROPDOWNMENU_MENU_LEVEL = level
        env.hook(nil, nil, unit)
    end
    env.title = { text = "Name" }
    -- { name, the unit whose submenu opens it, the entries to hover }
    local popups = {
        { "category", "player", "Death" },
        { "choices", "player", "Formation" },
        { "focus target", "player", "Focus Heal" },
        { "alt bot", "player", "Add Alt Bot" },
        { "dismiss", "player", "Dismiss Bot" },
        { "one bot", "target", "Unit2" },
    }

    local function visit()
        for _, unit in ipairs({ "player", "raid2", "target" }) do
            open(unit, 1)
            receive(roster)
            open(unit, 2)
        end
    end
    local function listening() return env.events.events.CHAT_MSG_ADDON and 1 or 0 end

    local empty = used()
    visit()
    visit()
    env.sent = {}
    check("retained: menus and a roster of 49", used() - empty, 16, "KB")
    check("allocated: unchanged roster reply", allocated(function() open("player", 1) receive(roster) end), 4, "KB")
    for _, case in ipairs({ { "own", "player" }, { "bot's", "raid2" }, { "target's", "target" } }) do
        check("allocated: " .. case[1] .. " Squire submenu", allocated(open, case[2], 2), 4, "KB")
    end
    local function hover(text)
        for level = #lists, 2, -1 do
            for i = 1, lists[level].shown and lists[level].numButtons or 0 do
                local button = lists[level].buttons[i]
                if button.label == text then return button.enter(button) end
            end
        end
        error("no entry " .. text)
    end
    local function popup(case)
        open(case[2], 2)
        for i = 3, #case do hover(case[i]) end
    end

    for _, case in ipairs(popups) do
        popup(case) -- hooks the buttons on a first visit
        check("allocated: " .. case[1] .. " submenu", allocated(popup, case), 4, "KB")
        local start = os.clock()
        for _ = 1, 500 do popup(case) end
        check("CPU time: " .. case[1] .. " submenu", (os.clock() - start) * 1000 / 500, 1, "ms")
    end
    -- The largest strategy reply: every listed strategy supported, and on in all three states.
    local names, seen = {}, {}
    for _, block in ipairs(SquireStrategies) do
        for i = 3, #block do
            local name = block[i][1]
            if not seen[name] then seen[name], names[#names + 1] = true, name end
        end
    end
    local reply = { "strats 0" }
    for _, head in ipairs({ "has ", "on 1 ", "on 2 ", "on 3 " }) do
        for i = 1, #names, 12 do
            reply[#reply + 1] = head .. table.concat(names, ",", i, math.min(i + 11, #names))
        end
    end
    reply[#reply + 1] = "strats end"

    popup({ "", "player", "In Combat" }) -- asks; the reply fills it
    local before = used()
    check("allocated: strategy reply", allocated(receive, reply), 32, "KB")
    check("retained: one strategy reply", used() - before, 16, "KB")
    for _, case in ipairs({
        { "strategy list", "player", "In Combat" },
        { "largest strategy category", "player", "In Combat", "Class Abilities" },
    }) do
        popup(case)
        check("allocated: " .. case[1], allocated(popup, case), 8, "KB")
        local start = os.clock()
        for _ = 1, 500 do popup(case) end
        check("CPU time: " .. case[1], (os.clock() - start) * 1000 / 500, 1, "ms")
    end
    local spent = 0
    for _ = 1, 200 do
        open("player", 1) -- a new menu forgets the last reply
        receive(roster)
        popup({ "", "player", "In Combat" }) -- so this asks again
        local start = os.clock()
        receive(reply)
        spent = spent + os.clock() - start
    end
    check("CPU time: strategy reply", spent * 1000 / 200, 1, "ms")

    receive(roster)
    check("allocated: another addon's submenu", allocated(function()
        UIDROPDOWNMENU_MENU_LEVEL, UIDROPDOWNMENU_MENU_VALUE = 2, "OTHER"
        env.hook(nil, nil, "player")
    end), 0.1, "KB")

    local sent = #env.sent
    for _ = 1, 6 do fire("RAID_ROSTER_UPDATE") end
    for _ = 1, 60 do tick() end
    check("requests: six roster events in a burst", #env.sent - sent, 1, "")
    receive(roster)

    local start = os.clock()
    for _ = 1, 500 do visit() end
    check("CPU time per menu open and reply", (os.clock() - start) * 1000 / 1500, 1, "ms")

    check("allocated: 100 CHAT_MSG_ADDON while idle", allocated(function()
        for _ = 1, 100 do fire("CHAT_MSG_ADDON", "OTHER", "x", "RAID", "Someone") end
    end), 0.1, "KB")
    check("handlers run while idle", listening(), 0, "")

    env.sent = {}
    local before = used()
    for _ = 1, 200 do visit() end
    env.sent = {}
    check("growth over 600 menu opens", used() - before, 1, "KB")
end

if mode == "menu" then menus() else trades() end

if not mode then
    io.stdout:flush()
    for _, other in ipairs({ "elvui-window", "elvui-skin", "menu" }) do
        if os.execute(arg[-1] .. " " .. arg[0] .. " " .. other) ~= 0 then failed = true end
    end
end

os.exit(failed and 1 or 0)
