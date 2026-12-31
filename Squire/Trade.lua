-- Shows the traded bot's bags next to the player's own.
-- The frames copy ContainerFrameTemplate's art; inheriting it would reset and taint ContainerFrame1.bags.

local TINT = { 0.55, 0.7, 1 }

local frames = {}     -- [bag] = frame
local closed = {}     -- [bag] = true after its close button, until all bags close
local data, incoming  -- { money = n, bags = { [bag] = { size, itemId, items = { [slot] = item } } } }
local trading = false

local function Send(message)
    SendAddonMessage("SQUIRE", message, "WHISPER", UnitName("player"))
end

local function ItemString(item)
    return format("item:%d:%d:0:0:0:0:%d:%d", item.id, item.enchant, item.random, item.factor)
end

local Layout

local function ItemButton_OnClick(self, button)
    local item = self.item
    if not item then return end
    if IsModifiedClick() then
        local _, link = GetItemInfo(ItemString(item))
        if link then HandleModifiedItemClick(link) end
    elseif button == "RightButton" then
        Send(format("item %d %d", self:GetParent():GetID(), self:GetID()))
    end
end

local function ItemButton_OnEnter(self)
    if not self.item then return end
    GameTooltip:SetOwner(self, "ANCHOR_LEFT")
    GameTooltip:SetHyperlink(ItemString(self.item))
    GameTooltip:Show()
end

StaticPopupDialogs["SQUIRE_TRADE_GOLD"] = {
    text = "How much should %s trade?",
    button1 = ACCEPT,
    button2 = CANCEL,
    hasMoneyInputFrame = 1,
    OnAccept = function(self)
        local copper = math.min(MoneyInputFrame_GetCopper(self.moneyInputFrame), data and data.money or 0)
        if copper > 0 then Send("gold " .. copper) end
    end,
    EditBoxOnEnterPressed = function(self)
        local dialog = self:GetParent():GetParent()
        StaticPopupDialogs["SQUIRE_TRADE_GOLD"].OnAccept(dialog)
        dialog:Hide()
    end,
    EditBoxOnEscapePressed = function(self) self:GetParent():GetParent():Hide() end,
    timeout = 0,
    hideOnEscape = 1,
    whileDead = 1,
}

local function Texture(frame, layer, file)
    local texture = frame:CreateTexture(nil, layer)
    texture:SetTexture(file)
    texture:SetVertexColor(unpack(TINT))
    texture:SetWidth(256)
    return texture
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
    close:SetScript("OnClick", function()
        closed[bag] = true
        Layout()
    end)

    frame.background = {}
    frame.buttons = {}
    frames[bag] = frame
    return frame
end

local function Background(frame, index, file)
    local texture = frame.background[index]
    if not texture then
        texture = Texture(frame, "ARTWORK", file)
        frame.background[index] = texture
    end
    texture:SetTexture(file)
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
        top:SetTexCoord(0, 1, 0, 1)
        frame:SetHeight(BACKPACK_HEIGHT)
        return
    end

    local file = "Interface\\ContainerFrame\\UI-Bag-Components"
    local rows = math.ceil(size / 4)
    local top = Background(frame, 1, file)
    top:SetPoint("TOPRIGHT")
    if size % 4 == 2 then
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
        local part = remaining > 6 and 6 * 41 + 0.353515625 or remaining * 41 - 9
        local middle = Background(frame, index, file)
        middle:SetPoint("TOP", last, "BOTTOM")
        middle:SetHeight(part)
        middle:SetTexCoord(0, 1, 0.353515625, part / 512 + 0.353515625)
        last, height, remaining, index = middle, height + part, remaining - 6, index + 1
    end

    local bottom = Background(frame, index, file)
    bottom:SetPoint("TOP", last, "BOTTOM")
    bottom:SetHeight(10)
    bottom:SetTexCoord(0, 1, 0.330078125, 0.349609375)
    frame:SetHeight(height + 10)
end

local function CreateMoney(frame)
    local money = CreateFrame("Frame", frame:GetName() .. "Money", frame, "SmallMoneyFrameTemplate")
    money:SetPoint("TOPRIGHT", -2, -216)
    MoneyFrame_SetType(money, "STATIC")

    local click = CreateFrame("Button", nil, frame)
    click:SetPoint("BOTTOMLEFT", frame, "TOPLEFT", 16, -234)
    click:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -8, -212)
    click:SetFrameLevel(money:GetFrameLevel() + 5)
    click:RegisterForClicks("RightButtonUp")
    click:SetScript("OnClick", function()
        StaticPopup_Show("SQUIRE_TRADE_GOLD", UnitName("NPC"))
    end)
    frame.money = money
end

local function UpdateBag(bag, info)
    local frame = frames[bag] or CreateBagFrame(bag)
    local size = info.size
    DrawBackground(frame, bag, size)

    if bag == 0 then
        frame.title:SetText(UnitName("NPC"))
        SetPortraitToTexture(frame.portrait, "Interface\\Buttons\\Button-Backpack-Up")
        if not frame.money then CreateMoney(frame) end
        frame.money.staticMoney = data.money
        MoneyFrame_Update(frame.money:GetName(), data.money)
    else
        frame.title:SetText(GetItemInfo(info.itemId) or "Bag")
        SetPortraitToTexture(frame.portrait, GetItemIcon(info.itemId))
    end

    for slot = 1, math.max(size, #frame.buttons) do
        local button = frame.buttons[slot]
        if not button then
            button = CreateFrame("Button", frame:GetName() .. "Item" .. slot, frame, "ItemButtonTemplate")
            button:SetID(slot)
            button:RegisterForClicks("LeftButtonUp", "RightButtonUp")
            button:SetScript("OnClick", ItemButton_OnClick)
            button:SetScript("OnEnter", ItemButton_OnEnter)
            button:SetScript("OnLeave", function() GameTooltip:Hide() end)
            frame.buttons[slot] = button
        end

        if slot > size then
            button:Hide()
        else
            -- Slot 1 is top left, so place from the bottom right, last slot first.
            local position = size - slot
            local x, y = -12 - (position % 4) * 42, math.floor(position / 4) * 41
            button:ClearAllPoints()
            if bag == 0 then
                button:SetPoint("BOTTOMRIGHT", frame, "TOPRIGHT", x, -208 + y)
            else
                button:SetPoint("BOTTOMRIGHT", x, 9 + y)
            end

            local item = info.items[slot]
            button.item = item
            SetItemButtonTexture(button, item and GetItemIcon(item.id))
            SetItemButtonCount(button, item and item.count or 0)
            SetItemButtonDesaturated(button, item and item.inTrade, 0.5, 0.5, 0.5)
            button:Show()
        end
    end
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
        if trading and previous and not closed[bag] and data and data.bags[bag] then
            local scale = previous:GetScale()
            frame:SetScale(scale)
            frame:ClearAllPoints()
            if previous:GetTop() + frame:GetHeight() <= GetScreenHeight() / scale then
                frame:SetPoint("BOTTOMRIGHT", previous, "TOPRIGHT")
            else
                frame:SetPoint("BOTTOMRIGHT", column, "BOTTOMLEFT")
                column = frame
            end
            frame:SetFrameStrata(previous:GetFrameStrata())
            local opening = not frame:IsShown()
            frame:Show()
            if opening or bagsToggled then frame:Raise() end
            previous = frame
        elseif frame then
            frame:Hide()
        end
    end
end

local function Refresh()
    if data then
        for bag, info in pairs(data.bags) do UpdateBag(bag, info) end
    end
    for bag, frame in pairs(frames) do
        if not (data and data.bags[bag]) then frame:Hide() end
    end
    Layout()
end

local function OnMessage(message)
    local verb, rest = strsplit(" ", message, 2)
    local n = {}
    for number in string.gmatch(rest or "", "-?%d+") do n[#n + 1] = tonumber(number) end

    if verb == "money" then
        incoming = { money = n[1], bags = {} }
    elseif not incoming then
        return
    elseif verb == "bag" then
        incoming.bags[n[1]] = { size = n[2], itemId = n[3], items = {} }
    elseif verb == "item" and incoming.bags[n[1]] then
        incoming.bags[n[1]].items[n[2]] = {
            id = n[3], count = n[4], enchant = n[5], random = n[6], factor = n[7], inTrade = n[8] == 1,
        }
    elseif verb == "end" then
        data, incoming = incoming, nil
        if trading then Refresh() end
    end
end

local events = CreateFrame("Frame")
events:RegisterEvent("TRADE_SHOW")
events:RegisterEvent("TRADE_CLOSED")
events:RegisterEvent("TRADE_TARGET_ITEM_CHANGED")
events:RegisterEvent("CHAT_MSG_ADDON")
events:SetScript("OnEvent", function(_, event, prefix, message, _, sender)
    if event == "CHAT_MSG_ADDON" then
        if prefix == "SQUIRE" and sender == UnitName("player") then OnMessage(message) end
    elseif event == "TRADE_CLOSED" then
        trading, data, incoming = false, nil, nil
        StaticPopup_Hide("SQUIRE_TRADE_GOLD")
        Refresh()
    else
        trading = true
        Send("inv")
    end
end)

hooksecurefunc("updateContainerFrameAnchors", function() Layout(true) end)
