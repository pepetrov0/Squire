-- Client API stubs shared by the tests. They allocate nothing after frame creation,
-- so perf_test.lua measures only the addon.
local env = { calls = 0, sent = {}, frames = {} }

local function counted(f)
    return function(...)
        env.calls = env.calls + 1
        return f(...)
    end
end
local nop = counted(function() end)
local one = counted(function() return 1 end)

local methods = {
    Show = counted(function(self) self.shown = true end),
    Hide = counted(function(self) self.shown = false end),
    IsShown = counted(function(self) return self.shown end),
    SetHeight = counted(function(self, h) self.height = h end),
    GetHeight = counted(function(self) return self.height end),
    SetScript = counted(function(self, name, f) self.scripts[name] = f end),
    SetID = counted(function(self, id) self.id = id end),
    GetID = counted(function(self) return self.id end),
    GetName = counted(function(self) return self.name end),
    GetParent = counted(function(self) return self.parent end),
    RegisterEvent = counted(function(self, event) self.events[event] = true end),
    UnregisterEvent = counted(function(self, event) self.events[event] = nil end),
    SetHyperlink = counted(function(self, link) self.link = link end),
    SetOwner = counted(function(self) self.line = nil end),
    AddLine = counted(function(self, line) self.line = line end),
    GetChildren = nop,
}

local function stub(name, parent)
    local object = { name = name, parent = parent, height = 0, shown = true, scripts = {}, events = {} }
    return setmetatable(object, { __index = function(self, key)
        local method = methods[key]
        if not method and key:match("^Create") then method = counted(function() return stub() end) end
        if not method and key:match("^Get") then method = one end
        if not method and key:match("^%u") then method = nop end
        rawset(self, key, method)
        return method
    end })
end

CreateFrame = function(_, name, parent)
    local frame = stub(name, parent)
    env.frames[#env.frames + 1] = frame
    if name then _G[name] = frame end
    return frame
end
UIParent, GameTooltip, StaticPopupDialogs = stub(), stub(), {}
OKAY, CANCEL = "Okay", "Cancel"
CONTAINER_WIDTH, BACKPACK_HEIGHT = 192, 240
NUM_CONTAINER_COLUMNS, ROWS_IN_BG_TEXTURE, BG_TEXTURE_HEIGHT = 4, 6, 512
format, strmatch, strfind, strbyte = string.format, string.match, string.find, string.byte
strsplit = function(_, s)
    local a, b = s:match("^(%S+) ?(.*)$")
    return a, b
end
wipe = function(t) for k in pairs(t) do t[k] = nil end return t end
UnitName = function(unit) return unit == "NPC" and "Bot" or "Me" end
UnitGUID = function() return "0x0000000000000002" end
SendAddonMessage = function(_, message) env.sent[#env.sent + 1] = message end
GetScreenHeight = function() return 768 end
PlaySound, GetItemInfo = nop, nop
GetItemSpell, GetAuctionItemClasses, GetAuctionItemSubClasses = nop, nop, nop
GetSpellInfo = nop
GetItemIcon = counted(function(id) assert(type(id) == "number") return "icon" end)
SetPortraitToTexture, MoneyFrame_SetType, MoneyFrame_Update = nop, nop, nop
SetItemButtonTexture = counted(function(button, texture) button.icon = texture end)
SetItemButtonCount = counted(function(button, count) button.count = count end)
SetItemButtonDesaturated = counted(function(button, desaturated) button.desaturated = desaturated end)
StaticPopup_Hide, IsModifiedClick, hooksecurefunc = nop, nop, nop
SetCursor, ResetCursor, StaticPopup_Show = nop, nop, nop
IsMouseButtonDown = nop
UIErrorsFrame = { AddMessage = nop }
ContainerFrame1 = stub()
MerchantFrame = stub()
MerchantFrame.shown = false
OpenBackpack = nop
ContainerFrame1.bags = { "ContainerFrame1" }

function env.load(path)
    if path ~= "Squire/Version.lua" then dofile("Squire/Version.lua") end -- SquireSend
    SquireReady = true -- the handshake is done; Version.lua resets it
    dofile(path or "Squire/Trade.lua")
    for _, frame in ipairs(env.frames) do
        if frame.scripts.OnEvent then env.events = frame end
    end
end

-- Delivers an event only if the addon registered it, as the client does.
function env.fire(event, ...)
    if env.events.events[event] then env.events.scripts.OnEvent(env.events, event, ...) end
end

function env.server(message) env.fire("CHAT_MSG_ADDON", "SQUIRE", message, "WHISPER", "Me") end

-- One rendered frame: shown frames get OnUpdate.
function env.tick()
    for i = 1, #env.frames do
        local frame = env.frames[i]
        if frame.shown and frame.scripts.OnUpdate then frame.scripts.OnUpdate(frame, 0.02) end
    end
end

-- Loads Menu.lua with the unit menu API, for a party unless a test says otherwise. The stubs
-- allocate nothing, like the ones above; env.hook is the addon's UnitPopup_ShowMenu hook.
function env.loadMenu()
    UnitPopupMenus = {}
    env.hooks = {}
    hooksecurefunc = function(name, f)
        env.hooks[name] = f
        if name == "UnitPopup_ShowMenu" then env.hook = f end
    end
    UnitInRaid, UnitClass = nop, nop
    StaticPopupDialogs, YES, NO = {}, "Yes", "No"
    UnitIsDead, UnitIsGhost = nop, nop
    DEFAULT_CHAT_FRAME = { AddMessage = nop }
    UnitExists, UnitCanAttack, UnitPlayerControlled = nop, nop, nop
    IsInInstance = nop
    -- The client's dropdown lists, reduced to what the menus touch.
    UIDROPDOWNMENU_MAXBUTTONS, UIDROPDOWNMENU_BUTTON_HEIGHT = 60, 16
    GetScreenWidth = function() return 1024 end
    env.lists = {}
    for level = 1, 4 do
        local name = "DropDownList" .. level
        local list = stub(name)
        list.id, list.shown, list.numButtons, list.buttons = level, false, 0, {}
        list.SetPoint = function(self, _, anchor) self.anchor = anchor end
        list.GetPoint = function(self) return "TOPLEFT", self.anchor end
        env.lists[level] = list
        _G[name] = level <= 2 and list or nil -- the client creates the others on demand
        _G[name .. "Backdrop"], _G[name .. "MenuBackdrop"] = stub(), stub()
        for i = 1, UIDROPDOWNMENU_MAXBUTTONS do
            local button = stub(name .. "Button" .. i, list)
            button.shown = false
            -- Present up front, so the stub never grows a table while perf_test measures.
            for _, key in ipairs({ "label", "func", "arg1", "arg2", "hasArrow", "help", "x", "y", "enter", "checked", "exclusive" }) do button[key] = false end
            button.Hide, button.GetParent = button.Hide, button.GetParent
            button.HookScript = function(self, _, f) self.enter = f end
            button.SetPoint = function(self, _, _, _, x, y) self.x, self.y = x, y end
            button.GetPoint = function(self) return "TOPLEFT", list, "TOPLEFT", self.x, self.y end
            list.buttons[i], _G[button.name] = button, button
        end
    end
    CloseDropDownMenus = function(level)
        for i = level or 1, #env.lists do env.lists[i].shown = false end
    end
    UIDropDownMenu_AddButton = function(info, level)
        local list = env.lists[level or 1]
        _G[list.name] = list
        list.numButtons = list.numButtons + 1
        local button = list.buttons[list.numButtons]
        button.label, button.func, button.arg1, button.arg2 = info.text, info.func, info.arg1, info.arg2
        button.hasArrow, button.shown, button.help = info.hasArrow, true, info.tooltipText
        button.checked = info.checked
        button.x, button.y = 15, -(list.numButtons - 1) * 16 - 15
    end
    GetNumRaidMembers = function() return 0 end
    strsub, strupper, gsub, gmatch = string.sub, string.upper, string.gsub, string.gmatch
    env.load("Squire/Menu.lua")
end

-- Loads the addon with ElvUI present: its all-in-one bags, or only its skin for Blizzard's.
function env.loadElvUI(allInOne)
    local create = CreateFrame
    CreateFrame = function(kind, name, parent, template)
        local frame = create(kind, name, parent)
        frame.CreateBackdrop = function(self) self.backdrop = create() end
        if template == "ItemButtonTemplate" then -- the client's template creates these
            _G[name .. "IconTexture"], _G[name .. "Count"] = create(), create()
        end
        return frame
    end
    local B = { Initialized = allInOne, BagFrame = create("Frame"),
        db = { bagSize = 34, bagWidth = 360, reverseSlots = true, showBindType = true } }
    local skins = { HandleCloseButton = nop }
    local E = { Border = 1, UIParent = UIParent, TexCoords = { 0, 1, 0, 1 }, Libs = { LSM = { Fetch = nop } },
        media = { backdropfadecolor = { 0, 0, 0, 0.8 }, bordercolor = { 0, 0, 0 } },
        private = { bags = { enable = allInOne }, skins = { blizzard = { enable = true, bags = true } } },
        db = { bags = { countFontColor = { r = 1, g = 1, b = 1 }, qualityColors = true } },
        FormatMoney = function(_, money) return money .. "c" end,
        GetModule = function(_, name) return name == "Bags" and B or skins end }
    env.elvBags = B.BagFrame
    ElvUI, BACKPACK_TOOLTIP = { E, { BoE = "BoE", BoU = "BoU" } }, "Backpack"
    E.ScanTooltip = create()
    ITEM_BIND_ON_EQUIP, ITEM_BIND_ON_USE = "Binds when equipped", "Binds when used"
    GetCVarBool = nop
    ElvUI_ScanTooltipTextLeft2 = { GetText = counted(function() return ITEM_BIND_ON_EQUIP end) }
    for i = 3, 8 do _G["ElvUI_ScanTooltipTextLeft" .. i] = { GetText = nop } end
    -- A cached item; without a quality the border is looked up again on every snapshot.
    GetItemInfo = counted(function() return "Item", "link", 2 end)
    GetItemQualityColor = counted(function() return 0, 1, 0 end)

    dofile("Squire/Version.lua")
    SquireReady = true
    local ns = {}
    assert(loadfile("Squire/Trade.lua"))("Squire", ns)
    assert(loadfile("Squire/Trade_ElvUI.lua"))("Squire", ns)
    for _, frame in ipairs(env.frames) do
        if frame.scripts.OnEvent then env.events = frame end
    end
    return E, B
end

return env
