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
local pick -- { spell name, spell id } while a spell waits for an item
local from -- whose bags the snapshot now arriving is

-- While a spell waits the pointer stays the casting one wherever it is, and a right click anywhere drops the
-- spell. The client would put its own pointer back, so it is set every frame.
local picker = CreateFrame("Frame")
picker:Hide()
local function SetPick(value)
    if value then
        picker:Show()
    elseif pick then
        picker:Hide()
        ResetCursor()
    end
    pick = value
end
picker:SetScript("OnUpdate", function(self)
    SetCursor("CAST_CURSOR")
    local down = IsMouseButtonDown("RightButton")
    -- On release, which an item button has by then handled itself.
    if self.down and not down then SetPick(nil) end
    self.down = down
end)
local clock -- the server's, sent ahead of each snapshot

-- Captures: itemId, count, enchantId, three gems, randomPropertyId, suffixFactor, offered, openable (1 for a
-- container with loot, 2 for a wrapped gift).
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

-- What using an item does, as the tooltip's word for it, then the sounds it makes, if it has any. "unwrap" is a
-- wrapped gift and "openany" a container with loot; "open" is a clam.
local function Use(item)
    local id, _, _, _, _, _, _, _, _, openable = strmatch(item, ITEM)
    if openable == "2" then return "unwrap", "UnwrapGift" end
    if openable == "1" then return "openany", "UnwrapGift" end
    local slot = select(9, GetItemInfo(ItemString(item)))
    if slot and slot ~= "" then return "equip", ItemSound(item) end
    if CLAMS[tonumber(id)] then return "open", "UnwrapGift" end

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

local HINTS = {
    unwrap = "Trade it to yourself to unwrap it",
    openany = "Right-click to open any openable item", -- playerbots' "open items" takes whichever comes first
}

local function Hint(item)
    local offered = select(9, strmatch(item, ITEM))
    if trading and offered == "1" then return "Cancel the trade to take it back" end
    local verb = trading and "trade" or MerchantFrame:IsShown() and "sell" or Use(item)
    return HINTS[verb] or "Right-click to " .. verb
end

-- What the module has yet to answer for, by slot: the click's sounds, the item id of which every copy is greyed
-- ("open" for every container with loot), and how long to wait at most.
local waiting = {}
local WAIT = 75 -- the module answers within 60 seconds, unless the answer is lost

local buttons = {} -- every item button, Blizzard's look and ElvUI's

local function Key(bag, slot) return bag * 100 + slot end
local function ButtonKey(button) return Key(button:GetParent():GetID(), button:GetID()) end

local function Pending(button, item)
    if not item or not next(waiting) then return false end
    if waiting[ButtonKey(button)] then return true end
    local id, _, _, _, _, _, _, _, _, openable = strmatch(item, ITEM)
    for _, click in pairs(waiting) do
        if click.copies == id or click.copies == "open" and openable == "1" then return true end
    end
    return false
end

local function Paint(button)
    local offered = button.item and select(9, strmatch(button.item, ITEM))
    SetItemButtonDesaturated(button, button.pending or offered == "1", 0.5, 0.5, 0.5)
end

-- Greys what now waits for an answer, and colors what no longer does.
local function Repaint()
    for _, button in ipairs(buttons) do
        local pending = Pending(button, button.item)
        if button.pending ~= pending then
            button.pending = pending
            Paint(button)
        end
    end
end

local function Release(key, done)
    local click = waiting[key]
    if not click then return end
    waiting[key] = nil
    if done then
        if click[1] then PlaySound(click[1]) end
        if click[2] then PlaySound(click[2]) end
    end
    Repaint()
end

-- OnUpdate runs only while shown, which is while something waits.
local expiry = CreateFrame("Frame")
expiry:Hide()
expiry:SetScript("OnUpdate", function(self, elapsed)
    for key, click in pairs(waiting) do
        click.left = click.left - elapsed
        if click.left <= 0 then Release(key) end
    end
    if not next(waiting) then self:Hide() end
end)

local function Await(button, click)
    click.left = WAIT
    waiting[ButtonKey(button)] = click
    expiry:Show()
    Repaint()
end

-- Does to the bot's item what the click asked for. Playerbots picks items by id, so every copy is greyed.
local function Act(self, selling)
    local item = self.item
    local verb, sound, second
    local id = strmatch(item, ITEM)
    -- The client only plays a sound for my own items.
    if trading then
        sound = ItemSound(item) or "igAbilityIconDrop"
    elseif selling then
        sound = "LOOTWINDOWCOINSOUND"
    else
        verb, sound, second = Use(item)
        sound = sound or "igMainMenuOptionCheckBoxOn"
    end
    Await(self, { sound, second, copies = verb == "openany" and "open" or id })
    local bag, slot = self:GetParent():GetID(), self:GetID()
    if trading then
        SquireSend(format("item %d %d", bag, slot))
    else
        SquireSend(format("%s %d %d %d %s", selling and "sell" or "use", viewing, bag, slot, id))
    end
end

local function Target()
    if trading then return partner else return viewing end
end

local function TargetName()
    if trading then return partnerName else return viewName end
end

-- What tells one copy from another: the item string and the bound flag.
local function Kind(item) return ItemString(item) .. item:sub(-1) end

-- How many stacks of the item the bot has, and whether any differs from this one.
local function Copies(item)
    local id, kind, stacks, differ = strmatch(item, ITEM), Kind(item), 0, false
    for _, info in pairs(data.bags) do
        for slot = 1, info.size or 0 do
            local other = info[slot]
            if other and strmatch(other, ITEM) == id then
                stacks = stacks + 1
                differ = differ or Kind(other) ~= kind
            end
        end
    end
    return stacks, differ
end

local function Accept(_, ask)
    -- The bags, the slot or the vendor may have gone while it was up. The whole message is compared: the same
    -- item id can be another copy, with another suffix or enchant.
    local button = ask.button
    if Target() == ask.guid and trading == ask.trading and button.item == ask.item and not button.pending
        and (not ask.selling or MerchantFrame:IsShown()) then
        ask.run(button, ask.selling)
    end
end

local function Ask(which, button, run, selling, first, second)
    StaticPopup_Show(which, first, second,
        { button = button, guid = Target(), trading = trading, item = button.item, run = run, selling = selling })
end

-- Runs at once unless the copies differ, as the one picked may not be the one clicked.
local function Confirm(button, run)
    local _, differ = Copies(button.item)
    if not differ then return run(button) end
    local _, link = GetItemInfo(ItemString(button.item))
    Ask("SQUIRE_COPY", button, run, nil, TargetName(), link or "item")
end

-- A sold bot's item cannot be bought back, so the good ones and whole sets of stacks are asked about.
StaticPopupDialogs["SQUIRE_SELL"] = {
    text = "Sell %s's %s? It can't be bought back.",
    button1 = YES,
    button2 = NO,
    OnAccept = Accept,
    timeout = 0,
    hideOnEscape = 1,
    whileDead = 1,
}

StaticPopupDialogs["SQUIRE_COPY"] = {
    text = "%s picks items by kind, and the copies of %s differ. Any of them may be used.",
    button1 = OKAY,
    button2 = CANCEL,
    OnAccept = Accept,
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
    elseif pick then
        if button ~= "RightButton" and self.pending then return end
        local spell = pick[2]
        SetPick(nil)
        if button ~= "RightButton" then
            Confirm(self, function(clicked)
                local id = strmatch(clicked.item, ITEM)
                Await(clicked, { copies = id })
                SquireSend(format("cast %d %d %d %s %d", viewing, clicked:GetParent():GetID(), clicked:GetID(),
                    id, spell))
            end)
        end
        return
    elseif button ~= "RightButton" or self.pending then
        return
    end
    if not (trading or viewing) then return end
    local offered = select(9, strmatch(item, ITEM))
    if trading and offered == "1" then return end -- playerbots cannot take it back out
    local selling = not trading and MerchantFrame:IsShown()
    if selling then
        local _, link, quality = GetItemInfo(ItemString(item))
        local stacks = Copies(item)
        link = link or "item"
        -- Playerbots sells every stack. Rare and up, or not known yet, is asked about too.
        if stacks > 1 or not quality or quality >= 3 then
            Ask("SQUIRE_SELL", self, Act, true, viewName,
                stacks > 1 and format("%d stacks of %s", stacks, link) or link)
            return
        end
        return Act(self, true) -- one stack, so there are no copies to differ
    elseif not trading then
        local verb = Use(item)
        if verb == "unwrap" then return SquireError(format("%s can't unwrap that. Trade it to yourself.", viewName)) end
        if verb == "openany" then return Act(self) end -- any container, as the tooltip says
    end
    Confirm(self, Act)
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
    GameTooltip:AddLine(pick and "Click to cast " .. pick[1] or Hint(self.item), 0, 1, 0)
    GameTooltip:Show()
    local cursor = not pick and ItemCursor(self.item)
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
    local strata, level = leader:GetFrameStrata(), leader:GetFrameLevel()
    if leader ~= frame then -- above everything in the leader's window, not only its panel
        local function Top(f)
            for _, child in ipairs({ f:GetChildren() }) do
                if child ~= frame and child:IsShown() and child:GetFrameStrata() == strata then
                    level = math.max(level, child:GetFrameLevel())
                    Top(child)
                end
            end
        end
        Top(leader)
        level = level + 1
    end
    Place(frame, strata, level)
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
    buttons[#buttons + 1] = button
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
    duration = math.max(duration / 1000, (ends - clock) / 1000)
    CooldownFrame_SetTimer(frame, SquireCooldownStart(ends, duration, clock), duration, 1)
end

local function SetItem(button, item, cooldown, clock)
    SetCooldown(button, cooldown or false, clock)
    local pending = Pending(button, item)
    if button.item == item and button.pending == pending then return end
    button.item, button.pending = item, pending
    local id, count, _
    if item then id, count = strmatch(item, ITEM) end
    SetItemButtonTexture(button, id and GetItemIcon(tonumber(id)))
    SetItemButtonCount(button, tonumber(count) or 0)
    Paint(button)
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
    vendor = "%s has no vendor in reach.",
    unsellable = "%s can't sell that item.",
    combat = "%s can't do that in combat.",
    moving = "%s can't do that while moving.",
    cooldown = "%s can't use that yet.",
    locked = "%s can't open that: it's locked.",
    level = "%s needs level %d for that.",
    wrapped = "%s can't unwrap that. Trade it to yourself.",
    nothing = "%s didn't do that.",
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

local function Fail(reason, number)
    local text
    if reason == "equip" then
        text = EQUIP_FAILURES[tonumber(number)] or "%s can't do that right now."
    else
        text = FAILURES[reason]
    end
    if text then SquireError(format(text, TargetName(), tonumber(number))) end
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

    if verb == "done" or verb == "undone" then
        local guid, bag, slot, reason, number = strmatch(message, "^%a+ (%d+) (%d+) (%d+) ?(%a*) ?(%d*)$")
        -- Another bot's late answer must not release the same slot of this one.
        if tonumber(guid) == Target() then
            Release(Key(bag, slot), verb == "done")
            Fail(reason, number)
        end
    elseif verb == "bags" then
        from = tonumber(a)
    elseif verb == "clock" then
        clock = tonumber(a)
    elseif verb == "money" then
        -- A reply can arrive after a trade began or another bot was picked.
        if from ~= Target() then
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
    SetPick(nil)
    StaticPopup_Hide("SQUIRE_SELL")
    StaticPopup_Hide("SQUIRE_COPY")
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

-- The next click on one of the bot's items casts the spell on it, opening its bags if need be. Without a guid, or
-- during a trade, nothing waits.
function SquirePickItem(guid, name, spell, id)
    SetPick(nil)
    if not guid or trading then return end
    if viewing ~= guid then SquireOpenBags(guid, name) end
    picker.down = false
    SetPick({ spell, id })
    return true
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
            SetPick(nil)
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
