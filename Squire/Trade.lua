-- Shows the traded bot's bags next to the player's own.
-- The frames copy ContainerFrameTemplate's art; inheriting it would reset and taint ContainerFrame1.bags.

local ns = select(2, ...) or {}  -- nil under the tests' dofile
local TINT = { 0.55, 0.7, 1 }
local COLUMN_WIDTH, ROW_HEIGHT = 42, 41
local HINT = "Right-click to trade"

local frames = {}     -- [bag] = frame
local closed = {}     -- [bag] = true after its close button, until all bags close

-- A snapshot is { money = n, bags = { [bag] = { size, itemId, [slot] = the item's message } } }.
-- Two are reused in turn, and items stay as the received strings, so a new snapshot allocates nothing.
-- A bag without a size is not in the snapshot.
local buffers = { { bags = {} }, { bags = {} } }
local data, incoming  -- the one shown and the one being received, nil when there is none

-- Captures: itemId, count, enchantId, three gems, randomPropertyId, suffixFactor, offered.
local ITEM = "^item %d+ %d+ (%d+) (%d+) (%d+) (%d+) (%d+) (%d+) (%-?%d+) (%d+) (%d)"

local function ItemString(message)
    local id, _, enchant, gem1, gem2, gem3, random, factor = strmatch(message, ITEM)
    return format("item:%s:%s:%s:%s:%s:0:%s:%s", id, enchant, gem1, gem2, gem3, random, factor)
end

local Layout

local function Money_OnEnter(self)
    GameTooltip:SetOwner(self, "ANCHOR_LEFT")
    GameTooltip:AddLine(HINT, 0, 1, 0)
    GameTooltip:Show()
end

local function ItemButton_OnClick(self, button)
    local item = self.item
    if not item then return end
    if IsModifiedClick() then
        local _, link = GetItemInfo(ItemString(item))
        if link then HandleModifiedItemClick(link) end
    elseif button == "RightButton" then
        PlaySound("igAbilityIconDrop") -- the client only plays a sound for my own items
        SquireSend(format("item %d %d", self:GetParent():GetID(), self:GetID()))
    end
end

-- A link's tooltip shows how a fresh copy binds, even when this one is already bound.
local function ShowSoulbound()
    for i = 2, 8 do
        local line = _G["GameTooltipTextLeft" .. i]
        local text = line and line:GetText()
        if text == ITEM_BIND_ON_EQUIP or text == ITEM_BIND_ON_USE or text == ITEM_BIND_ON_PICKUP then
            return line:SetText(ITEM_SOULBOUND)
        end
    end
end

local function ItemButton_OnEnter(self)
    if not self.item then return end
    GameTooltip:SetOwner(self, "ANCHOR_LEFT")
    GameTooltip:SetHyperlink(ItemString(self.item))
    if strmatch(self.item, " 1$") then ShowSoulbound() end
    GameTooltip:AddLine(HINT, 0, 1, 0)
    GameTooltip:Show()
end

StaticPopupDialogs["SQUIRE_TRADE_GOLD"] = {
    text = "How much should %s trade?",
    button1 = ACCEPT,
    button2 = CANCEL,
    hasMoneyInputFrame = 1,
    OnAccept = function(self)
        local copper = math.min(MoneyInputFrame_GetCopper(self.moneyInputFrame), data and data.money or 0)
        if copper > 0 then SquireSend("gold " .. copper) end
    end,
    EditBoxOnEnterPressed = function(self)
        StaticPopup_OnClick(self:GetParent():GetParent(), 1)
    end,
    EditBoxOnEscapePressed = function(self) self:GetParent():GetParent():Hide() end,
    timeout = 0,
    hideOnEscape = 1,
    whileDead = 1,
}

-- The invisible button over a money display: right-click asks how much the bot should trade.
local function MoneyButton(parent)
    local click = CreateFrame("Button", nil, parent)
    click:RegisterForClicks("RightButtonUp")
    click:SetScript("OnEnter", Money_OnEnter)
    click:SetScript("OnLeave", GameTooltip_Hide)
    click:SetScript("OnClick", function()
        StaticPopup_Show("SQUIRE_TRADE_GOLD", UnitName("NPC"))
    end)
    return click
end

local function CreateMoney(frame)
    local money = CreateFrame("Frame", frame:GetName() .. "Money", frame, "SmallMoneyFrameTemplate")
    money:SetPoint("TOPRIGHT", -2, -216)
    MoneyFrame_SetType(money, "STATIC")

    local click = MoneyButton(frame)
    click:SetPoint("BOTTOMLEFT", frame, "TOPLEFT", 16, -234)
    click:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -8, -212)
    click:SetFrameLevel(money:GetFrameLevel() + 5)
    frame.money = money
end

-- 3.3.5 can leave children beneath their parent: take the leader's strata and level (one up
-- if it is the parent) and restack them all. leader == frame restacks in place.
function ns.Follow(frame, leader)
    local function Place(f, strata, level)
        local old, children, offsets = f:GetFrameLevel(), { f:GetChildren() }, {}
        for i, child in ipairs(children) do -- read before moving anything
            offsets[i] = child:GetFrameLevel() - old
            -- backdrops (ElvUI's, or marked .below) belong underneath
            if child ~= f.backdrop and not child.below then offsets[i] = math.max(offsets[i], 1) end
        end
        f:SetFrameStrata(strata)
        f:SetFrameLevel(level)
        for i, child in ipairs(children) do Place(child, strata, math.max(level + offsets[i], 0)) end
    end
    Place(frame, leader:GetFrameStrata(), leader:GetFrameLevel() + (frame:GetParent() == leader and 1 or 0))
end

local function CreateBagFrame(bag)
    local name = "SquireBag" .. bag
    local frame = CreateFrame("Frame", name, UIParent)
    frame:SetID(bag)
    frame:SetWidth(CONTAINER_WIDTH)
    frame:SetFrameStrata("MEDIUM")
    frame:SetToplevel(true)
    frame:EnableMouse(true)
    frame:Hide()
    -- After the first Hide, so creating a frame makes no sound.
    frame:SetScript("OnShow", function() PlaySound("igBackPackOpen") end)
    frame:SetScript("OnHide", function() PlaySound("igBackPackClose") end)

    frame.portrait = frame:CreateTexture(name .. "Portrait", "BACKGROUND")
    frame.portrait:SetWidth(40)
    frame.portrait:SetHeight(40)
    frame.portrait:SetPoint("TOPLEFT", 7, -5)

    frame.title = frame:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
    frame.title:SetWidth(112)
    frame.title:SetHeight(12)
    frame.title:SetPoint("TOPLEFT", 47, -10)

    local close = CreateFrame("Button", nil, frame, "UIPanelCloseButton")
    close:SetPoint("TOPRIGHT", 0, -1)
    frame.close = close
    close:SetScript("OnClick", function()
        closed[bag] = true
        Layout()
    end)

    if bag == 0 then
        SetPortraitToTexture(frame.portrait, "Interface\\Buttons\\Button-Backpack-Up")
        CreateMoney(frame)
    end

    frame.background = {}
    frame.buttons = {}
    frames[bag] = frame
    return frame
end

local function Background(frame, index, file)
    local texture = frame.background[index]
    if not texture then
        texture = frame:CreateTexture(nil, "ARTWORK")
        texture:SetTexture(file)
        texture:SetVertexColor(unpack(TINT))
        texture:SetWidth(256)
        frame.background[index] = texture
    end
    texture:ClearAllPoints()
    texture:Show()
    return texture
end

-- Same geometry as ContainerFrame_GenerateFrame.
local function DrawBackground(frame, bag, size)
    for _, texture in pairs(frame.background) do texture:Hide() end

    if bag == 0 then
        local top = Background(frame, 1, "Interface\\ContainerFrame\\UI-BackpackBackground")
        top:SetPoint("TOPRIGHT")
        top:SetHeight(256)
        frame:SetHeight(BACKPACK_HEIGHT)
        return
    end

    local file = "Interface\\ContainerFrame\\UI-Bag-Components"
    local rows = math.ceil(size / NUM_CONTAINER_COLUMNS)
    local top = Background(frame, 1, file)
    top:SetPoint("TOPRIGHT")
    if size % NUM_CONTAINER_COLUMNS == 2 then
        top:SetTexCoord(0, 1, 0.189453125, 0.330078125)
        top:SetHeight(72)
    elseif rows == 1 then
        top:SetTexCoord(0, 1, 0.00390625, 0.16796875)
        top:SetHeight(86)
    else
        top:SetTexCoord(0, 1, 0.00390625, 0.18359375)
        top:SetHeight(94)
    end

    local last, height, remaining, index = top, top:GetHeight(), rows - 1, 2
    while remaining > 0 do
        local part = remaining > ROWS_IN_BG_TEXTURE and ROWS_IN_BG_TEXTURE * ROW_HEIGHT + 0.353515625 or remaining * ROW_HEIGHT - 9
        local middle = Background(frame, index, file)
        middle:SetPoint("TOP", last, "BOTTOM")
        middle:SetHeight(part)
        middle:SetTexCoord(0, 1, 0.353515625, part / BG_TEXTURE_HEIGHT + 0.353515625)
        last, height, remaining, index = middle, height + part, remaining - ROWS_IN_BG_TEXTURE, index + 1
    end

    local bottom = Background(frame, index, file)
    bottom:SetPoint("TOP", last, "BOTTOM")
    bottom:SetHeight(10)
    bottom:SetTexCoord(0, 1, 0.330078125, 0.349609375)
    frame:SetHeight(height + 10)
end

local function CreateButton(frame, slot)
    local button = CreateFrame("Button", frame:GetName() .. "Item" .. slot, frame, "ItemButtonTemplate")
    button:SetID(slot)
    button:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    button:SetScript("OnClick", ItemButton_OnClick)
    button:SetScript("OnEnter", ItemButton_OnEnter)
    button:SetScript("OnLeave", GameTooltip_Hide)
    frame.buttons[slot] = button
    return button
end

local function SetItem(button, item)
    if button.item == item then return end
    button.item = item
    local id, count, offered, _
    if item then id, count, _, _, _, _, _, _, offered = strmatch(item, ITEM) end
    SetItemButtonTexture(button, id and GetItemIcon(tonumber(id)))
    SetItemButtonCount(button, tonumber(count) or 0)
    SetItemButtonDesaturated(button, offered == "1", 0.5, 0.5, 0.5)
end

local function Resize(frame, bag, size)
    frame.size = size
    DrawBackground(frame, bag, size)

    -- The backpack's grid ends 208 below its top, to leave room for the money.
    local bottom = bag == 0 and BACKPACK_HEIGHT - 208 or 9
    for slot = 1, size do
        local button = frame.buttons[slot] or CreateButton(frame, slot)
        -- Slot 1 is top left, so place from the bottom right, last slot first.
        local position = size - slot
        local x = -12 - (position % NUM_CONTAINER_COLUMNS) * COLUMN_WIDTH
        local y = bottom + math.floor(position / NUM_CONTAINER_COLUMNS) * ROW_HEIGHT
        button:ClearAllPoints()
        button:SetPoint("BOTTOMRIGHT", x, y)
        button:Show()
    end
    for slot = size + 1, #frame.buttons do frame.buttons[slot]:Hide() end
end

-- Only what changed since the last snapshot is touched.
local function UpdateBag(bag, info)
    local frame = frames[bag] or CreateBagFrame(bag)
    if frame.size ~= info.size then
        Resize(frame, bag, info.size)
        ns.Follow(frame, frame) -- new slots
    end

    if bag == 0 then
        frame.title:SetText(UnitName("NPC"))
        if frame.money.staticMoney ~= data.money then
            frame.money.staticMoney = data.money
            MoneyFrame_Update(frame.money:GetName(), data.money)
        end
    else
        -- Set every time: the name is missing until the client has the item cached.
        frame.title:SetText(GetItemInfo(info.itemId) or "Bag")
        if frame.itemId ~= info.itemId then
            frame.itemId = info.itemId
            SetPortraitToTexture(frame.portrait, GetItemIcon(info.itemId))
        end
    end

    for slot = 1, info.size do
        SetItem(frame.buttons[slot], info[slot])
    end
    if ns.SkinBag then ns.SkinBag(frame, bag, info) end
end

-- Continues Blizzard's bag stack: upwards, then a new column to the left, like bank bags.
function Layout(bagsToggled)
    local mine = ContainerFrame1.bags
    if #mine == 0 then wipe(closed) end

    local column, previous
    for _, name in ipairs(mine) do
        previous = _G[name]
        if not column or previous:GetRight() < column:GetRight() - 1 then column = previous end
    end

    for bag = 0, 4 do
        local frame = frames[bag]
        local info = data and data.bags[bag]
        if previous and not closed[bag] and info and info.size then
            local scale = previous:GetScale()
            frame:SetScale(scale)
            frame:ClearAllPoints()
            if previous:GetTop() + frame:GetHeight() <= GetScreenHeight() / scale then
                frame:SetPoint("BOTTOMRIGHT", previous, "TOPRIGHT")
            else
                frame:SetPoint("BOTTOMRIGHT", column, "BOTTOMLEFT")
                column = frame
            end
            local opening = not frame:IsShown()
            frame:Show()
            if opening or bagsToggled then ns.Follow(frame, _G[mine[1]]) end
            previous = frame
        elseif frame then
            frame:Hide()
        end
    end
end

-- What Trade_ElvUI.lua shares with the windows above.
ns.TINT, ns.CreateButton, ns.SetItem, ns.ItemString, ns.MoneyButton = TINT, CreateButton, SetItem, ItemString, MoneyButton

ns.Layout = Layout

local function Refresh()
    -- True when ElvUI's bags are on: it draws them itself.
    if ns.RefreshElvUI and ns.RefreshElvUI(data) then return end
    if data then
        for bag, info in pairs(data.bags) do
            if info.size then UpdateBag(bag, info) end
        end
    end
    Layout()
end

local function OnMessage(message)
    -- Items are nearly all of a snapshot, so they are read without captures.
    if incoming and strfind(message, "^item %d+ %d+ ") then
        local bag, at = SquireNumber(message, 6)
        local info = incoming.bags[bag]
        if info and info.size then info[SquireNumber(message, at)] = message end
        return
    end
    local verb, a, b = strmatch(message, "^(%a+) ?(%d*) ?(%d*)")

    if verb == "money" then
        incoming = data == buffers[1] and buffers[2] or buffers[1]
        incoming.money = tonumber(a)
        for _, info in pairs(incoming.bags) do wipe(info) end
    elseif not incoming then
        return
    elseif verb == "bag" then
        local bag = tonumber(a)
        local info = incoming.bags[bag] or {}
        info.size, info.itemId = tonumber(b), tonumber(strmatch(message, "(%d+)$"))
        incoming.bags[bag] = info
    elseif verb == "end" then
        data, incoming = incoming, nil
        Refresh()
    end
end

-- Several trade slots can change in one frame; ask once. OnUpdate runs only while shown.
local request = CreateFrame("Frame")
request:Hide()
request:SetScript("OnUpdate", function(self)
    self:Hide()
    SquireSend("inv")
end)

local trading
SquireWhenReady(function() if trading then request:Show() end end)

local events = CreateFrame("Frame")
events:RegisterEvent("TRADE_SHOW")
events:RegisterEvent("TRADE_CLOSED")
events:RegisterEvent("TRADE_TARGET_ITEM_CHANGED")
events:SetScript("OnEvent", function(_, event, prefix, message, _, sender)
    if event == "CHAT_MSG_ADDON" then
        if prefix == "SQUIRE" and sender == UnitName("player") then OnMessage(message) end
    elseif event == "TRADE_CLOSED" then
        -- Raids send a lot of addon traffic, so listen only during a trade.
        events:UnregisterEvent("CHAT_MSG_ADDON")
        trading, data, incoming = false, nil, nil
        request:Hide()
        StaticPopup_Hide("SQUIRE_TRADE_GOLD")
        Refresh()
    else
        trading = true
        events:RegisterEvent("CHAT_MSG_ADDON")
        request:Show()
    end
end)

hooksecurefunc("updateContainerFrameAnchors", function() Layout(true) end)
