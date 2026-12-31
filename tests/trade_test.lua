-- Run from the repo root: lua5.1 tests/trade_test.lua
-- Stubs the client API and drives Squire/Trade.lua through a trade.
local function stub()
    local object = { height = 0, shown = false, scripts = {} }
    return setmetatable(object, { __index = function(_, key)
        if key == "Show" then return function(self) self.shown = true end end
        if key == "Hide" then return function(self) self.shown = false end end
        if key == "SetHeight" then return function(self, h) self.height = h end end
        if key == "GetHeight" then return function(self) return self.height end end
        if key == "SetScript" then return function(self, n, f) self.scripts[n] = f end end
        if key == "CreateTexture" or key == "CreateFontString" then return function() return stub() end end
        if key:match("^Get") then return function() return 1 end end
        if key:match("^%u") then return function() end end
    end })
end

local created, sent = {}, {}
CreateFrame = function(_, name, parent)
    local frame = stub()
    frame.GetParent = function() return parent end
    frame.SetID = function(self, id) self.id = id end
    frame.GetID = function(self) return self.id end
    frame.GetName = function() return name end
    created[#created + 1] = frame
    if name then _G[name] = frame end
    return frame
end
UIParent, GameTooltip, StaticPopupDialogs = stub(), stub(), {}
CONTAINER_WIDTH, BACKPACK_HEIGHT = 192, 240
format, strsplit = string.format, function(_, s)
    local a, b = s:match("^(%S+) ?(.*)$")
    return a, b
end
wipe = function(t) for k in pairs(t) do t[k] = nil end end
UnitName = function(unit) return unit == "NPC" and "Bot" or "Me" end
SendAddonMessage = function(_, message) sent[#sent + 1] = message end
GetScreenHeight = function() return 768 end
PlaySound = function() end
GetItemInfo, GetItemIcon = function() end, function() return "icon" end
SetPortraitToTexture, SetItemButtonCount, SetItemButtonDesaturated = function() end, function() end, function() end
SetItemButtonTexture, MoneyFrame_SetType, MoneyFrame_Update = function() end, function() end, function() end
StaticPopup_Hide, IsModifiedClick, hooksecurefunc = function() end, function() end, function() end
ContainerFrame1 = stub()
ContainerFrame1.bags = { "ContainerFrame1" }

dofile("Squire/Trade.lua")
local events = created[1]
local function fire(...) events.scripts.OnEvent(events, ...) end
local function server(message) fire("CHAT_MSG_ADDON", "SQUIRE", message, "WHISPER", "Me") end

fire("TRADE_SHOW")
assert(sent[#sent] == "inv")
server("money 157579")
server("bag 0 16 0")
server("bag 1 36 4500")
server("item 1 2 6948 1 0 -14 7 1")
server("end")

assert(SquireBag0.shown and SquireBag1.shown)
assert(SquireBag0.height == 240)
assert(SquireBag1.height > 390, "36 slots needs two middle textures")
assert(SquireBag1Item2.item.random == -14 and SquireBag1Item2.item.inTrade)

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
print("ok")
