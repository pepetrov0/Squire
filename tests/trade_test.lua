-- Run from the repo root: lua5.1 tests/trade_test.lua
-- Drives Squire/Trade.lua through trades.
local env = dofile("tests/stubs.lua")
local bagsMoved -- the addon's hook on the client placing my bags
hooksecurefunc = function(_, f) bagsMoved = f end
env.load()
dofile("Squire/ItemSounds.lua")
local fire, server, tick, sent = env.fire, env.server, env.tick, env.sent

local function snapshot(...)
    if not strmatch((...), "^bags ") then server("bags 2") end -- the trade partner's
    for i = 1, select("#", ...) do server((select(i, ...))) end
    server("end")
end

fire("TRADE_SHOW")
tick()
assert(sent[#sent] == "sort 2")
server("bags 2")
server("money 157579")
server("bag 0 16 0")
server("bag 1 36 4500")
server("item 1 2 6948 1 3 41 42 43 -14 7 1 0 0")
server("end")

assert(SquireBag0.shown and SquireBag1.shown)
assert(SquireBag0.height == 240)
assert(SquireBag1.height > 390, "36 slots needs two middle textures")
assert(SquireBag1Item2.desaturated and SquireBag1Item2.count == 1 and SquireBag1Item2.icon)
SquireBag1Item2.scripts.OnEnter(SquireBag1Item2)
assert(GameTooltip.link == "item:6948:3:41:42:43:0:-14:7", GameTooltip.link)
assert(GameTooltip.line == "Cancel the trade to take it back", GameTooltip.line)

local gold -- the unnamed button over the backpack's money
for _, frame in ipairs(env.frames) do
    if frame.parent == SquireBag0 and not frame.name and frame.scripts.OnEnter then gold = frame end
end
GameTooltip.line = nil
gold.scripts.OnEnter(gold)
assert(GameTooltip.line == "Right-click to trade")

local offers = #sent
SquireBag1Item2.scripts.OnClick(SquireBag1Item2, "RightButton")
assert(#sent == offers, "playerbots cannot take it back out")

ContainerFrame1.bags = {}
fire("TRADE_TARGET_ITEM_CHANGED")
server("bags 2")
server("money 1")
server("bag 0 16 0")
server("end")
assert(not SquireBag0.shown, "closing my bags hides the bot's")

fire("TRADE_CLOSED")
assert(not SquireBag1.shown)

-- The next trade reuses the frames and snapshot tables: nothing from before may show through.
ContainerFrame1.bags = { "ContainerFrame1" }
fire("TRADE_SHOW")
snapshot("money 5", "bag 0 16 0", "bag 1 8 4500", "item 1 2 6948 3 0 0 0 0 0 0 0 0 0")
assert(SquireBag1Item2.count == 3 and not SquireBag1Item2.desaturated)
assert(SquireBag1Item8.shown and not SquireBag1Item9.shown, "smaller bag")
snapshot("money 5", "bag 0 16 0", "bag 1 8 4500")
assert(not SquireBag1Item2.item and not SquireBag1Item2.icon and SquireBag1Item2.count == 0, "item left")
snapshot("money 5", "bag 0 16 0")
assert(SquireBag0.shown and not SquireBag1.shown, "bag left")
fire("TRADE_CLOSED")

-- Playerbots picks items by id, so every copy is greyed.
SquireOpenBags(2, "Tanky")
for _, id in ipairs({ 6948, 5523, 25 }) do
    GetItemInfo = function() return "Item", "link", 1, 1, 1, "", "", 1, id == 25 and "INVTYPE_WEAPON" or "" end
    local item = "item 0 %d " .. id .. " 1 0 0 0 0 0 0 0 0 0"
    snapshot("bags 2", "money 5", "bag 0 16 0", format(item, 1), format(item, 2))
    SquireBag0Item2.scripts.OnClick(SquireBag0Item2, "RightButton")
    assert(SquireBag0Item2.desaturated and SquireBag0Item1.desaturated, id)
    server("undone 2 0 2")
    assert(not SquireBag0Item2.desaturated and not SquireBag0Item1.desaturated)
end
GetItemInfo = function() end

-- The bot menu's "Bags": the same frames outside a trade, where a right click uses or sells.
SquireOpenBags(2, "Tanky")
assert(sent[#sent - 1] == "sort 2" and sent[#sent] == "watch 2")
snapshot("bags 3", "money 1", "bag 0 16 0")
assert(not SquireBag0.shown, "another bot's late reply")
snapshot("bags 2", "money 5", "bag 0 16 0", "item 0 1 6948 1 0 0 0 0 0 0 0 0 0")
assert(SquireBag0.shown)
SquireBag0Item1.scripts.OnEnter(SquireBag0Item1)
assert(GameTooltip.line == "Right-click to use")
SquireBag0Item1.scripts.OnClick(SquireBag0Item1, "RightButton")
assert(sent[#sent] == "use 2 0 1 6948", sent[#sent])
local used = #sent
SquireBag0Item1.scripts.OnClick(SquireBag0Item1, "RightButton")
assert(#sent == used, "one click, one use")
server("undone 2 0 1")
MerchantFrame.shown = true
local coin, asked, sale, refused, pointer
PlaySound = function(path) coin = path end
SetCursor = function(path) pointer = path end
StaticPopup_Show = function(which, _, _, data) asked, sale = which, data end
UIErrorsFrame.AddMessage = function(_, text) refused = text end
local same = { "bags 2", "money 5", "bag 0 16 0", "item 0 1 6948 1 0 0 0 0 0 0 0 0 0" }
snapshot(unpack(same))
local count = #sent
SquireBag0Item1.scripts.OnEnter(SquireBag0Item1)
assert(pointer == "Interface\\Cursor\\Buy", pointer)
-- An item the client knows nothing of yet might be a good one, so it is asked about.
SquireBag0Item1.scripts.OnClick(SquireBag0Item1, "RightButton")
assert(asked == "SQUIRE_SELL" and #sent == count and not SquireBag0Item1.desaturated)
StaticPopupDialogs.SQUIRE_SELL.OnAccept(nil, sale)
assert(sent[#sent] == "sell 2 0 1 6948", sent[#sent])
assert(SquireBag0Item1.desaturated and not coin, "grey, and silent until it happens")
snapshot(unpack(same))
assert(SquireBag0Item1.desaturated, "the bags alone do not end the wait")
refused = nil
server("undone 3 0 1 dead")
assert(SquireBag0Item1.desaturated and not refused, "another bot's late answer")
server("undone 2 0 1 vendor")
assert(refused == "Tanky has no vendor in reach.", refused)
assert(not SquireBag0Item1.desaturated and not coin, "a refused sale")
for answer, text in pairs({ ["level 20"] = "Tanky needs level 20 for that.",
    ["equip 8"] = "Tanky isn't trained to use that." }) do
    StaticPopupDialogs.SQUIRE_SELL.OnAccept(nil, sale)
    server("undone 2 0 1 " .. answer)
    assert(refused == text, refused)
end
StaticPopupDialogs.SQUIRE_SELL.OnAccept(nil, sale)
snapshot(unpack(same))
assert(not coin, "not done yet")
server("done 2 0 1")
assert(coin == "LOOTWINDOWCOINSOUND", coin)
snapshot("bags 2", "money 5", "bag 0 16 0", "item 0 1 6948 1 0 0 0 0 0 -14 0 0 0 0")
count = #sent
StaticPopupDialogs.SQUIRE_SELL.OnAccept(nil, sale)
assert(#sent == count, "another copy of the item is in the slot")
snapshot("bags 2", "money 9", "bag 0 16 0")
count = #sent
StaticPopupDialogs.SQUIRE_SELL.OnAccept(nil, sale)
assert(#sent == count, "the item has gone")
MerchantFrame.shown = false
snapshot(unpack(same))

-- Copies that differ are asked about before use, and every stack before a sale.
local two = { "bags 2", "money 5", "bag 0 16 0", "item 0 1 25 1 0 0 0 0 0 0 0 0 0", "item 0 2 25 1 7 0 0 0 0 0 0 0 0" }
snapshot(unpack(two))
count, asked = #sent, nil
SquireBag0Item1.scripts.OnClick(SquireBag0Item1, "RightButton")
assert(asked == "SQUIRE_COPY" and #sent == count)
StaticPopupDialogs.SQUIRE_COPY.OnAccept(nil, sale)
assert(sent[#sent] == "use 2 0 1 25", sent[#sent])
server("undone 2 0 1 nothing")
assert(refused == "Tanky didn't do that.", refused)
MerchantFrame.shown = true
local names
StaticPopup_Show = function(which, _, second, data) asked, names, sale = which, second, data end
SquireBag0Item1.scripts.OnClick(SquireBag0Item1, "RightButton")
assert(asked == "SQUIRE_SELL" and names == "2 stacks of item", names)

-- One common stack is sold without asking.
local cached = GetItemInfo
GetItemInfo = function() return "Item", "link", 1, 1, 1, "", "", 1, "" end
snapshot("bags 2", "money 5", "bag 0 16 0", "item 0 3 26 1 0 0 0 0 0 0 0 0 0")
SquireBag0Item3.scripts.OnClick(SquireBag0Item3, "RightButton")
assert(sent[#sent] == "sell 2 0 3 26", sent[#sent])
server("undone 2 0 3")
GetItemInfo = cached
MerchantFrame.shown = false

-- A question left up when a trade opens is dropped, not answered by trading.
snapshot(unpack(two))
SquireBag0Item1.scripts.OnClick(SquireBag0Item1, "RightButton")
assert(asked == "SQUIRE_COPY")
fire("TRADE_SHOW")
count = #sent
StaticPopupDialogs.SQUIRE_COPY.OnAccept(nil, sale)
assert(#sent == count, sent[#sent])
fire("TRADE_CLOSED")
SquireOpenBags(2, "Tanky")

-- Playerbots opens any container, so each is greyed; it cannot unwrap a gift.
snapshot("bags 2", "money 5", "bag 0 16 0", "item 0 1 51999 1 0 0 0 0 0 0 0 1 0", "item 0 2 52000 1 0 0 0 0 0 0 0 1 0",
    "item 0 3 5042 1 0 0 0 0 0 0 0 2 0")
SquireBag0Item1.scripts.OnEnter(SquireBag0Item1)
assert(GameTooltip.line == "Right-click to open any openable item", GameTooltip.line)
SquireBag0Item1.scripts.OnClick(SquireBag0Item1, "RightButton")
assert(SquireBag0Item1.desaturated and SquireBag0Item2.desaturated and not SquireBag0Item3.desaturated)
server("undone 2 0 1")
count = #sent
SquireBag0Item3.scripts.OnClick(SquireBag0Item3, "RightButton")
assert(#sent == count and refused == "Tanky can't unwrap that. Trade it to yourself.", refused)

-- Equipping sounds like the item, and greys it like any other click.
local info, played = GetItemInfo, nil
GetItemInfo = function() return "Helm", "link", 2, 1, 1, "Armor", "Plate", 1, "INVTYPE_HEAD" end
PlaySound = function(path) played = path end
snapshot("bags 2", "money 5", "bag 0 16 0", "item 0 1 12640 1 0 0 0 0 0 0 0 0 0") -- Lionheart Helm
SquireBag0Item1.scripts.OnClick(SquireBag0Item1, "RightButton")
assert(SquireBag0Item1.desaturated and sent[#sent] == "use 2 0 1 12640")
server("done 2 0 1")
assert(played == "PutDownLargeChain", played)

-- A slot on cooldown gets the client's swirl, timed against the server's clock.
local timer
GetTime = function() return 100 end
CooldownFrame_SetTimer = function(_, start, duration) timer = start .. " " .. duration end
snapshot("bags 2", "clock 1800000000000", "money 5", "bag 0 16 0", "item 0 1 6948 1 0 0 0 0 0 0 0 0 1",
    "cd 0 1 1800000600000 1800000")
assert(timer == "-1100 1800", timer)
assert(SquireBag0Item1.cooldown.shown)
snapshot("bags 2", "clock 1800000700000", "money 5", "bag 0 16 0", "item 0 1 6948 1 0 0 0 0 0 0 0 0 1")
assert(not SquireBag0Item1.cooldown.shown, "ready again")

-- Opening, drinking and eating each have their own.
local hint
local function click(id, class, subType)
    GetItemInfo = function() return "Item", "link", 1, 1, 1, class, subType, 1, "" end
    snapshot("bags 2", "money 5", "bag 0 16 0", "item 0 1 " .. id .. " 1 0 0 0 0 0 0 0 " .. (id == 51999 and 1 or 0) .. " 0")
    SquireBag0Item1.scripts.OnEnter(SquireBag0Item1)
    hint = GameTooltip.line:match("%a+$")
    SquireBag0Item1.scripts.OnClick(SquireBag0Item1, "RightButton")
    server("done 2 0 1")
    return played
end
GetAuctionItemClasses = function() return "Weapon", "Armor", "Container", "Consumable" end
GetAuctionItemSubClasses = function() return "Food & Drink", "Potion", "Elixir", "Flask" end
assert(click(51999, "Miscellaneous", "Junk") == "UnwrapGift")
assert(click(5523, "Trade Goods", "Other") == "UnwrapGift" and hint == "open", "a clam")
assert(click(118, "Consumable", "Potion") == "Drinking" and hint == "drink")
GetSpellInfo = function(id) return id == 430 and "Trinken" or id == 58648 and "Erfrischung" or nil end
GetItemSpell = function() return "Essen" end
assert(click(117, "Consumable", "Food & Drink") == "Food")
GetItemSpell = function() return "Trinken" end
assert(click(159, "Consumable", "Food & Drink") == "Drinking")
GetItemSpell = function() return "Erfrischung" end
local both = {}
PlaySound = function(path) played, both[#both + 1] = path, path end
click(43523, "Consumable", "Food & Drink")
assert(hint == "eat", hint)
assert(table.concat(both, " ") == "Food Drinking", table.concat(both, " "))
GetItemInfo = info
count = #sent
for _ = 1, 120 do env.tick() end
assert(#sent == count, "the module sends changes by itself")
ContainerFrame1.bags = {}
bagsMoved()
assert(not SquireBag0.shown and sent[#sent] == "watch 0" and not env.events.events.CHAT_MSG_ADDON, "gone with my bags")
ContainerFrame1.bags = { "ContainerFrame1" }

-- Trading with the bot whose bags are up neither closes them, on the way in or out.
SquireOpenBags(2, "Tanky")
snapshot("bags 2", "money 5", "bag 0 16 0")
fire("TRADE_SHOW")
assert(SquireBag0.shown and sent[#sent] == "watch 0", "stay when the trade opens")
snapshot("money 5", "bag 0 16 0")
fire("TRADE_CLOSED")
fire("TRADE_CLOSED")
assert(SquireBag0.shown and sent[#sent] == "watch 2", "stay when it closes")
ContainerFrame1.bags = {}
bagsMoved()
assert(not SquireBag0.shown)

-- A trade started with my bags closed shows the bot's once I open mine, and they stay after it.
fire("TRADE_SHOW")
snapshot("money 5", "bag 0 16 0")
assert(not SquireBag0.shown)
ContainerFrame1.bags = { "ContainerFrame1" }
fire("TRADE_TARGET_ITEM_CHANGED")
snapshot("money 5", "bag 0 16 0")
assert(SquireBag0.shown)
fire("TRADE_CLOSED")
assert(SquireBag0.shown and sent[#sent] == "watch 2")
ContainerFrame1.bags = {}
bagsMoved()
ContainerFrame1.bags = { "ContainerFrame1" }

-- Reopening my bags at once does not bring the bot's back.
SquireOpenBags(2, "Tanky")
snapshot("bags 2", "money 5", "bag 0 16 0")
ContainerFrame1.bags = {}
bagsMoved()
ContainerFrame1.bags = { "ContainerFrame1" }
bagsMoved()
assert(not SquireBag0.shown and not env.events.events.CHAT_MSG_ADDON)

-- A trade sorts the bot's bags each time they appear, and not while they stay up.
local function sorts()
    local n = 0
    for _, message in ipairs(sent) do
        if message == "sort 2" then n = n + 1 end
    end
    return n
end
local before = sorts()
fire("TRADE_SHOW")
tick()
assert(sorts() == before + 1 and sent[#sent] == "sort 2", "the sort replies with the bags, so no inv")
fire("TRADE_TARGET_ITEM_CHANGED")
tick()
assert(sorts() == before + 1)
ContainerFrame1.bags = {}
bagsMoved()
ContainerFrame1.bags = { "ContainerFrame1" }
bagsMoved()
tick()
assert(sorts() == before + 2, "sorted again on reopening")
fire("TRADE_CLOSED")
ContainerFrame1.bags = {}
bagsMoved()
ContainerFrame1.bags = { "ContainerFrame1" }

-- With ElvUI's bags on, one window in its column count replaces the Blizzard-style frames.
local E, B = env.loadElvUI(true)
fire("TRADE_SHOW")
snapshot("money 5", "bag 0 16 0", "bag 1 8 4500", "item 1 2 6948 3 0 0 0 0 0 0 0 0 0")
assert(SquireElvBags.shown and SquireElvBags.height == 36 * 3 - 2 + 58, "24 slots in 10 columns")
assert(SquireElvBag1Item2.count == 3)
local label
SquireElvBag1Item2.bindType.SetText = function(_, text) label = text end
for bound, expected in pairs({ [0] = "BoE", [1] = "" }) do
    snapshot("money 5", "bag 0 16 0", "bag 1 8 4500", "item 1 2 6948 4 0 0 0 0 0 0 0 " .. bound)
    assert(label == expected, "bind label: " .. tostring(label))
end
-- The last snapshot above may be either one, so send the bound item again.
snapshot("money 5", "bag 0 16 0", "bag 1 8 4500", "item 1 2 6948 5 0 0 0 0 0 0 0 0 1")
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
local function closeWithoutBags()
    B.BagFrame.shown = false
    fire("TRADE_CLOSED")
    B.BagFrame.shown = true
end
closeWithoutBags()
assert(not SquireElvBags.shown)

-- A reopened window must not keep the label of an item that has since left the slot.
for _, item in ipairs({ "item 1 2 6948 1 0 0 0 0 0 0 0 0 0", "" }) do
    fire("TRADE_SHOW")
    snapshot("money 5", "bag 0 16 0", "bag 1 36 4500", item ~= "" and item or "bag 1 36 4500")
    assert(label == (item ~= "" and "BoE" or ""), "stale bind label: " .. tostring(label))
    closeWithoutBags()
end

-- With ElvUI's bags off, the Blizzard-style frames get ElvUI's skin instead.
E.private.bags.enable, B.Initialized = false, nil
fire("TRADE_SHOW")
snapshot("money 5", "bag 0 16 0", "bag 1 8 4500")
assert(not SquireElvBags.shown and SquireBag0.shown and SquireBag1.shown)
assert(SquireBag0.backdrop and SquireBag1Item1.skinned)
for _, texture in pairs(SquireBag1.background) do assert(not texture.shown, "Blizzard art left") end
fire("TRADE_CLOSED")

-- /squire debug shows what goes out and what comes in.
local sending
hooksecurefunc, SlashCmdList = function(_, f) sending = f end, {}
dofile("Squire/Debug.lua")
local lines = {}
SquireLog = function(line) lines[#lines + 1] = line end
local debug = env.frames[#env.frames]
sending("SQUIRE", "inv") -- off
SlashCmdList.SQUIRE("debug")
assert(debug.events.CHAT_MSG_ADDON)
sending("SQUIRE", "cmd 2 1 u |Hitem:6948:0|h")
debug.scripts.OnEvent(debug, "CHAT_MSG_ADDON", "SQUIRE", "end", "WHISPER", "Me")
debug.scripts.OnEvent(debug, "CHAT_MSG_ADDON", "OTHER", "x", "RAID", "Someone")
SlashCmdList.SQUIRE("debug")
sending("SQUIRE", "inv")
assert(not debug.events.CHAT_MSG_ADDON)
assert(table.concat(lines, ";") == "debug is on.;< cmd 2 1 u ||Hitem:6948:0||h;> end;debug is off.", table.concat(lines, ";"))
print("ok")
