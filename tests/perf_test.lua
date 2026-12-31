-- Run from the repo root: lua5.1 tests/perf_test.lua
-- Measures Squire/Trade.lua on the largest inventory (16 slots and four 36 slot bags, all full)
-- and fails when a budget is exceeded. Frames are stubs: this counts the addon's Lua memory,
-- its client API calls and its Lua time, not the client's rendering.
-- Without an argument it runs the Blizzard frames, then both ElvUI modes.
local env = dofile("tests/stubs.lua")
local mode = arg[1]
if mode then env.loadElvUI(mode == "elvui-window") else env.load() end
print("== " .. (mode or "blizzard"))
io.stdout:flush()
local fire, server, tick = env.fire, env.server, env.tick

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

local function receive(messages)
    for i = 1, #messages do server(messages[i]) end
end
local function trade()
    fire("TRADE_SHOW")
    tick()
    receive(same)
    fire("TRADE_CLOSED")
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

if not mode then
    io.stdout:flush()
    for _, other in ipairs({ "elvui-window", "elvui-skin" }) do
        if os.execute(arg[-1] .. " " .. arg[0] .. " " .. other) ~= 0 then failed = true end
    end
end

os.exit(failed and 1 or 0)
