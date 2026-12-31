-- Run from the repo root: lua5.1 tests/trade_test.lua
-- Drives Squire/Trade.lua through trades.
local env = dofile("tests/stubs.lua")
env.load()
local fire, server, tick, sent = env.fire, env.server, env.tick, env.sent

local function snapshot(...)
    for i = 1, select("#", ...) do server((select(i, ...))) end
    server("end")
end

fire("TRADE_SHOW")
tick()
assert(sent[#sent] == "inv")
server("money 157579")
server("bag 0 16 0")
server("bag 1 36 4500")
server("item 1 2 6948 1 3 41 42 43 -14 7 1 0")
server("end")

assert(SquireBag0.shown and SquireBag1.shown)
assert(SquireBag0.height == 240)
assert(SquireBag1.height > 390, "36 slots needs two middle textures")
assert(SquireBag1Item2.desaturated and SquireBag1Item2.count == 1 and SquireBag1Item2.icon)
SquireBag1Item2.scripts.OnEnter(SquireBag1Item2)
assert(GameTooltip.link == "item:6948:3:41:42:43:0:-14:7", GameTooltip.link)
assert(GameTooltip.line == "Right-click to trade")

local gold -- the unnamed button over the backpack's money
for _, frame in ipairs(env.frames) do
    if frame.parent == SquireBag0 and not frame.name and frame.scripts.OnEnter then gold = frame end
end
GameTooltip.line = nil
gold.scripts.OnEnter(gold)
assert(GameTooltip.line == "Right-click to trade")

SquireBag1Item2.scripts.OnClick(SquireBag1Item2, "RightButton")
assert(sent[#sent] == "item 1 2", sent[#sent])

ContainerFrame1.bags = {}
fire("TRADE_TARGET_ITEM_CHANGED")
server("money 1")
server("bag 0 16 0")
server("end")
assert(not SquireBag0.shown, "closing my bags hides the bot's")

fire("TRADE_CLOSED")
assert(not SquireBag1.shown)

-- The next trade reuses the frames and snapshot tables: nothing from before may show through.
ContainerFrame1.bags = { "ContainerFrame1" }
fire("TRADE_SHOW")
snapshot("money 5", "bag 0 16 0", "bag 1 8 4500", "item 1 2 6948 3 0 0 0 0 0 0 0 0")
assert(SquireBag1Item2.count == 3 and not SquireBag1Item2.desaturated)
assert(SquireBag1Item8.shown and not SquireBag1Item9.shown, "smaller bag")
snapshot("money 5", "bag 0 16 0", "bag 1 8 4500")
assert(not SquireBag1Item2.item and not SquireBag1Item2.icon and SquireBag1Item2.count == 0, "item left")
snapshot("money 5", "bag 0 16 0")
assert(SquireBag0.shown and not SquireBag1.shown, "bag left")
fire("TRADE_CLOSED")
-- With ElvUI's bags on, one window in its column count replaces the Blizzard-style frames.
local E, B = env.loadElvUI(true)
fire("TRADE_SHOW")
snapshot("money 5", "bag 0 16 0", "bag 1 8 4500", "item 1 2 6948 3 0 0 0 0 0 0 0 0")
assert(SquireElvBags.shown and SquireElvBags.height == 36 * 3 - 2 + 58, "24 slots in 10 columns")
assert(SquireElvBag1Item2.count == 3)
local label
SquireElvBag1Item2.bindType.SetText = function(_, text) label = text end
for bound, expected in pairs({ [0] = "BoE", [1] = "" }) do
    snapshot("money 5", "bag 0 16 0", "bag 1 8 4500", "item 1 2 6948 4 0 0 0 0 0 0 0 " .. bound)
    assert(label == expected, "bind label: " .. tostring(label))
end
-- The last snapshot above may be either one, so send the bound item again.
snapshot("money 5", "bag 0 16 0", "bag 1 8 4500", "item 1 2 6948 5 0 0 0 0 0 0 0 1")
ITEM_SOULBOUND = "Soulbound"
local line = ITEM_BIND_ON_EQUIP
GameTooltipTextLeft2 = { GetText = function() return line end, SetText = function(_, text) line = text end }
SquireElvBag1Item2.scripts.OnEnter(SquireElvBag1Item2)
assert(line == "Soulbound", line)
SquireElvBag1Item2.scripts.OnClick(SquireElvBag1Item2, "RightButton")
assert(sent[#sent] == "item 1 2", sent[#sent])
snapshot("money 5", "bag 0 16 0", "bag 1 36 4500")
assert(SquireElvBags.height == 36 * 6 - 2 + 58 and SquireElvBag1Item36.shown, "bigger bag")
assert(not SquireElvBag1Item2.item, "item left")
fire("TRADE_CLOSED")
assert(not SquireElvBags.shown)

-- A reopened window must not keep the label of an item that has since left the slot.
for _, item in ipairs({ "item 1 2 6948 1 0 0 0 0 0 0 0 0", "" }) do
    fire("TRADE_SHOW")
    snapshot("money 5", "bag 0 16 0", "bag 1 36 4500", item ~= "" and item or "bag 1 36 4500")
    assert(label == (item ~= "" and "BoE" or ""), "stale bind label: " .. tostring(label))
    fire("TRADE_CLOSED")
end

-- With ElvUI's bags off, the Blizzard-style frames get ElvUI's skin instead.
E.private.bags.enable, B.Initialized = false, nil
fire("TRADE_SHOW")
snapshot("money 5", "bag 0 16 0", "bag 1 8 4500")
assert(not SquireElvBags.shown and SquireBag0.shown and SquireBag1.shown)
assert(SquireBag0.backdrop and SquireBag1Item1.skinned)
for _, texture in pairs(SquireBag1.background) do assert(not texture.shown, "Blizzard art left") end
fire("TRADE_CLOSED")
print("ok")
