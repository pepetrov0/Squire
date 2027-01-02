-- Shows a bot's bags, traded with or picked in its menu, next to the player's own.
-- The frames copy ContainerFrameTemplate's art; inheriting it would reset and taint ContainerFrame1.bags.

local ns = select(2, ...) or {}  -- nil under the tests' dofile
local TINT = { 0.55, 0.7, 1 }
local COLUMN_WIDTH, ROW_HEIGHT = 42, 41

local frames = {}     -- [bag] = frame
local closed = {}     -- [bag] = true after its close button, until all bags close

-- A snapshot is { money = n, bags = { [bag] = { size, itemId, [slot] = the item's message } } }.
-- Two are reused in turn, and items stay as the received strings, so a new snapshot allocates nothing.
-- A bag without a size is not in the snapshot.
local buffers = { { bags = {} }, { bags = {} } }
local data, incoming  -- the one shown and the one being received, nil when there is none

local trading, partner, partnerName
local viewing, viewName -- the bot whose bags are up outside a trade
local from -- whose bags the snapshot now arriving is
local clock -- the server's, sent ahead of each snapshot

-- Captures: itemId, count, enchantId, three gems, randomPropertyId, suffixFactor, offered, openable.
local ITEM = "^item %d+ %d+ (%d+) (%d+) (%d+) (%d+) (%d+) (%d+) (%-?%d+) (%d+) (%d) (%d)"

-- These open by a "Use:" spell, so the module cannot flag them.
local CLAMS = { [5523] = true, [5524] = true, [7973] = true, [15874] = true, [24476] = true, [36781] = true,
    [43491] = true, [45909] = true }

local function ItemString(message)
    local id, _, enchant, gem1, gem2, gem3, random, factor = strmatch(message, ITEM)
    return format("item:%s:%s:%s:%s:%s:0:%s:%s", id, enchant, gem1, gem2, gem3, random, factor)
end

local Layout

local function Money_OnEnter(self)
    if not trading then return end
    GameTooltip:SetOwner(self, "ANCHOR_LEFT")
    GameTooltip:AddLine("Right-click to trade", 0, 1, 0)
    GameTooltip:Show()
end

-- Sounds go by name through PlaySound, which keeps the volume the client's data gives each. A file would play at
-- full volume.

-- What the client plays when one of my own items is put down, or nil.
local function ItemSound(item)
    local code = strbyte(SquireItemSounds, tonumber((strmatch(item, ITEM))))
    return code and SquireSoundGroups[code - 48]
end

-- What using an item does, as the tooltip's word for it, then the sounds it makes, if it has any.
local function Use(item)
    local slot = select(9, GetItemInfo(ItemString(item)))
    if slot and slot ~= "" then return "equip", ItemSound(item) end
    local id, _, _, _, _, _, _, _, _, openable = strmatch(item, ITEM)
    if openable == "1" or CLAMS[tonumber(id)] then
        return "open", "UnwrapGift"
    end

    local _, _, _, _, _, class, subType = GetItemInfo(ItemString(item))
    if not class or class ~= select(4, GetAuctionItemClasses()) then return "use" end
    local food, potion, elixir, flask = GetAuctionItemSubClasses(4)
    -- Food and drink share a subclass; their spells' names tell them apart in any language: 430 is "Drink",
    -- 58648 "Refreshment", which is both at once.
    local spell = GetItemSpell(ItemString(item))
    if spell and spell == GetSpellInfo(58648) then
        return "eat", "Food", "Drinking"
    elseif subType == potion or subType == elixir or subType == flask or spell == GetSpellInfo(430) then
        return "drink", "Drinking"
    elseif subType == food then
        return "eat", "Food"
    end
    return "use"
end

local function Hint(item)
    local verb = trading and "trade" or MerchantFrame:IsShown() and "sell" or Use(item)
    return "Right-click to " .. verb
end

-- The sounds of clicks, by slot, until the module says it happened.
local waiting = {}

local function Done(bag, slot)
    local click = waiting[bag * 100 + slot]
    if not click then return end
    waiting[bag * 100 + slot] = nil
    PlaySound(click[1])
    if click[2] then PlaySound(click[2]) end
end

-- Does to the bot's item what the click asked for, and greys it until the next snapshot.
local function Act(self, selling)
    local item = self.item
    local sound, second
    -- The client only plays a sound for my own items.
    if trading then
        sound = ItemSound(item) or "igAbilityIconDrop"
    elseif selling then
        sound = "LOOTWINDOWCOINSOUND"
    else
        local _
        _, sound, second = Use(item)
        sound = sound or "igMainMenuOptionCheckBoxOn"
    end
    self.pending = true
    SetItemButtonDesaturated(self, true, 0.5, 0.5, 0.5)
    local bag, slot = self:GetParent():GetID(), self:GetID()
    waiting[bag * 100 + slot] = { sound, second }
    if trading then
        SquireSend(format("item %d %d", bag, slot))
    else
        -- The module sends the bags once the bot has had time to act.
        SquireSend(format("%s %d %d %d %s", selling and "sell" or "use", viewing, bag, slot, strmatch(item, ITEM)))
    end
end

-- A sold bot's item cannot be bought back, so the good ones are asked about.
StaticPopupDialogs["SQUIRE_SELL"] = {
    text = "Sell %s's %s? It can't be bought back.",
    button1 = YES,
    button2 = NO,
    OnAccept = function(_, sale)
        -- The bags, the slot or the vendor may have gone while it was up.
        local item = sale.button.item
        -- The whole message: the same item id can be another copy, with another suffix or enchant.
        if viewing == sale.guid and MerchantFrame:IsShown() and item == sale.item then
            Act(sale.button, true)
        end
    end,
    timeout = 0,
    hideOnEscape = 1,
    whileDead = 1,
}

local function ItemButton_OnClick(self, button)
    local item = self.item
    if not item then return end
    if IsModifiedClick() then
        local _, link = GetItemInfo(ItemString(item))
        if link then HandleModifiedItemClick(link) end
        return
    elseif button ~= "RightButton" then
        return
    end
    if not (trading or viewing) then return end
    local selling = not trading and MerchantFrame:IsShown()
    if selling then
        local _, link, quality = GetItemInfo(ItemString(item))
        -- Rare and up, or not known yet.
        if not quality or quality >= 3 then
            StaticPopup_Show("SQUIRE_SELL", viewName, link or "item",
                { button = self, guid = viewing, item = item })
            return
        end
    end
    Act(self, selling)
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

local CURSORS = "Interface\\Cursor\\"

-- As in my own bags, only a vendor changes the pointer.
local function ItemCursor(item)
    if trading or not MerchantFrame:IsShown() then return end
    return select(11, GetItemInfo(ItemString(item))) == 0 and "UnableBuy" or "Buy"
end

local function ItemButton_OnLeave()
    ResetCursor()
    GameTooltip:Hide()
end

local function ItemButton_OnEnter(self)
    if not self.item then return end
    GameTooltip:SetOwner(self, "ANCHOR_LEFT")
    GameTooltip:SetHyperlink(ItemString(self.item))
    if strmatch(self.item, " 1$") then ShowSoulbound() end
    GameTooltip:AddLine(Hint(self.item), 0, 1, 0)
    GameTooltip:Show()
    local cursor = ItemCursor(self.item)
    if cursor then SetCursor(CURSORS .. cursor) end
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
        if trading then StaticPopup_Show("SQUIRE_TRADE_GOLD", UnitName("NPC")) end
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
    button.pending, button.cd, button.cooldown = false, false, false -- up front, so a snapshot adds no key
    button:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    button:SetScript("OnClick", ItemButton_OnClick)
    button:SetScript("OnEnter", ItemButton_OnEnter)
    button:SetScript("OnLeave", ItemButton_OnLeave)
    frame.buttons[slot] = button
    return button
end

-- cooldown is the slot's "cd" message or false, clock the server's time when it was sent.
local function SetCooldown(button, cooldown, clock)
    if button.cd == cooldown then return end
    button.cd = cooldown
    local frame = button.cooldown
    if not cooldown then
        if frame then frame:Hide() end
        return
    end
    if not frame then
        frame = CreateFrame("Cooldown", button:GetName() .. "Cooldown", button, "CooldownFrameTemplate")
        frame:SetAllPoints(button)
        frame:SetFrameLevel(button:GetFrameLevel() + 1)
        if ElvUI and ElvUI[1].RegisterCooldown then
            frame.CooldownOverride = "bags" -- countdown numbers styled like those in ElvUI's own bags
            ElvUI[1]:RegisterCooldown(frame)
        end
        button.cooldown = frame
    end
    local ends, duration = strmatch(cooldown, "(%d+) (%d+)$")
    local left = (ends - clock) / 1000
    duration = math.max(duration / 1000, left)
    CooldownFrame_SetTimer(frame, GetTime() - (duration - left), duration, 1)
end

local function SetItem(button, item, cooldown, clock)
    SetCooldown(button, cooldown or false, clock)
    if button.item == item and not button.pending then return end -- a refused sale changes nothing else
    button.item, button.pending = item, false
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
        frame.title:SetText(trading and UnitName("NPC") or viewName)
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
        SetItem(frame.buttons[slot], info[slot], info[-slot], data.clock)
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

-- The module's reasons for not selling or using something, and the client's numbers for the ones about gear.
local FAILURES = {
    gone = "%s's bags had changed. Try again.",
    dead = "%s is dead.",
    vendor = "%s can't reach the vendor you have targeted.",
    unsellable = "%s can't sell that item.",
    combat = "%s can't do that in combat.",
    moving = "%s can't do that while moving.",
    cooldown = "%s can't use that yet.",
    locked = "%s can't open that: it's locked.",
    level = "%s needs level %d for that.",
}
local EQUIP_FAILURES = {
    [2] = "%s lacks the skill for that.",
    [8] = "%s isn't trained to use that.",
    [10] = "%s can never use that.",
    [11] = "%s can never use that.",
    [14] = "%s can't dual wield.",
    [38] = FAILURES.dead,
    [50] = "%s's bags are full.",
    [60] = FAILURES.combat,
    [63] = "%s lacks the rank for that.",
    [64] = "%s lacks the reputation for that.",
}

local function Fail(message)
    local reason, number = strmatch(message, "^fail (%a+) ?(%d*)")
    local text
    if reason == "equip" then
        text = EQUIP_FAILURES[tonumber(number)] or "%s can't do that right now."
    else
        text = FAILURES[reason]
    end
    if text then UIErrorsFrame:AddMessage(format(text, viewName, tonumber(number)), 1, 0.1, 0.1) end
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

    if verb == "done" then
        Done(tonumber(a), tonumber(b))
    elseif verb == "fail" then
        if viewing then Fail(message) end
    elseif verb == "bags" then
        from = tonumber(a)
    elseif verb == "clock" then
        clock = tonumber(a)
    elseif verb == "money" then
        -- A reply can arrive after a trade began or another bot was picked.
        local wanted
        if trading then wanted = partner else wanted = viewing end
        if from ~= wanted then
            incoming = nil
            return
        end
        incoming = data == buffers[1] and buffers[2] or buffers[1]
        incoming.money, incoming.clock = tonumber(a), clock
        for _, info in pairs(incoming.bags) do wipe(info) end
    elseif not incoming then
        return
    elseif verb == "bag" then
        local bag = tonumber(a)
        local info = incoming.bags[bag] or {}
        info.size, info.itemId = tonumber(b), tonumber(strmatch(message, "(%d+)$"))
        incoming.bags[bag] = info
    elseif verb == "cd" then
        local info = incoming.bags[tonumber(a)]
        if info and info.size then info[-tonumber(b)] = message end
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
    if not ns.BagsMoved() then SquireSend("inv") end -- a sort already replies with the bags
end)

SquireWhenReady(function() if trading then request:Show() end end)

local events = CreateFrame("Frame")

local function Forget()
    viewing, data, incoming = nil, nil, nil
    StaticPopup_Hide("SQUIRE_SELL")
    wipe(waiting)
    Refresh()
end

local function BagsOpen()
    local shown = ns.ElvUIBagsShown and ns.ElvUIBagsShown()
    if shown ~= nil then return shown end
    return #ContainerFrame1.bags > 0
end

local up -- whether the traded bot's bags are on screen

-- Theirs come and go with mine. A trade sorts them each time they appear; the menu does so itself.
function ns.BagsMoved()
    local open = BagsOpen()
    if trading then
        local sorting = open and not up
        if sorting then SquireSend("sort " .. partner) end
        up = open
        return sorting
    elseif viewing and not open then
        -- At once, or reopening mine quickly would bring theirs back.
        SquireSend("watch 0")
        events:UnregisterEvent("CHAT_MSG_ADDON")
        Forget()
    end
end

-- The module answers with the bags, then sends them again whenever they change.
local function View(guid, name)
    viewing, viewName = guid, name
    events:RegisterEvent("CHAT_MSG_ADDON")
    SquireSend("watch " .. guid)
end

-- The bot menu's "Bags". A trade already shows its partner's.
function SquireOpenBags(guid, name)
    if trading then return end
    Forget()
    wipe(closed)
    if ns.ReopenElvUI then ns.ReopenElvUI() end
    OpenBackpack()
    SquireSend("sort " .. guid) -- only here, not when the bags carry on after a trade
    View(guid, name)
end

events:RegisterEvent("TRADE_SHOW")
events:RegisterEvent("TRADE_CLOSED")
events:RegisterEvent("TRADE_TARGET_ITEM_CHANGED")
events:SetScript("OnEvent", function(_, event, prefix, message, _, sender)
    if event == "CHAT_MSG_ADDON" then
        if prefix == "SQUIRE" and sender == UnitName("player") then OnMessage(message) end
    elseif event == "TRADE_CLOSED" then
        if not trading then return end -- the client can send it twice
        trading = false
        request:Hide()
        StaticPopup_Hide("SQUIRE_TRADE_GOLD")
        -- Bags that are up stay up: the bot is still the one I am dealing with.
        if data and BagsOpen() then
            incoming = nil
            View(partner, partnerName)
        else
            -- Raids send a lot of addon traffic, so listen only while bags are wanted.
            events:UnregisterEvent("CHAT_MSG_ADDON")
            Forget()
        end
    else
        if event == "TRADE_SHOW" then
            partner, partnerName = tonumber(UnitGUID("NPC"):sub(-8), 16), UnitName("NPC")
            -- The same bot's bags stay as they are until the trade's first snapshot.
            up = viewing == partner and BagsOpen() -- already on screen, so not sorted again
            if viewing then SquireSend("watch 0") end -- the trade asks for itself
            if viewing ~= partner then Forget() end
            viewing, incoming = nil, nil
        end
        trading = true
        events:RegisterEvent("CHAT_MSG_ADDON")
        request:Show()
    end
end)

hooksecurefunc("updateContainerFrameAnchors", function()
    ns.BagsMoved()
    Layout(true)
end)
