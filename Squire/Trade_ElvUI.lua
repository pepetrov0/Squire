-- Gives the traded bot's bags ElvUI's look: one window left of ElvUI's when its bags are on,
-- otherwise Trade.lua's frames with ElvUI's skin for Blizzard's bags.
local ns = select(2, ...)
if not ElvUI then return end

local E, L = ElvUI[1], ElvUI[2]
local B = E:GetModule("Bags")
local TOP, BOTTOM = 50, 8  -- as ElvUI_ContainerFrame's header and padding
local GAP = 5              -- between the two windows

local window, data
local closed  -- true after its close button, until my bags close

local function Tint(frame, shade)
    local r, g, b = unpack(ns.TINT)
    frame:SetBackdropColor(r * shade, g * shade, b * shade, E.media.backdropfadecolor[4])
end

local function CreateWindow()
    local frame = CreateFrame("Frame", "SquireElvBags", E.UIParent)
    frame:SetTemplate("Transparent")
    frame:SetBackdropBorderColor(unpack(ns.TINT))
    frame:SetToplevel(true)
    frame:EnableMouse(true)

    local close = CreateFrame("Button", "SquireElvBagsCloseButton", frame, "UIPanelCloseButton")
    close:SetPoint("TOPRIGHT", 0, 2)
    close:SetScript("OnClick", function()
        closed = true
        frame:Hide()
    end)
    E:GetModule("Skins"):HandleCloseButton(close)

    -- Header and grid hang off a holder placed with ElvUI's pixel-snapping Point, as in its own window.
    frame.holder = CreateFrame("Frame", nil, frame)
    frame.holder:Point("TOP", frame, "TOP", 0, -TOP)
    frame.holder:Point("BOTTOM", frame, "BOTTOM", 0, BOTTOM)

    frame.money = frame:CreateFontString(nil, "OVERLAY")
    frame.money:FontTemplate()
    frame.money:Point("BOTTOMRIGHT", frame.holder, "TOPRIGHT", -2, 4)

    local click = CreateFrame("Button", nil, frame)
    click:SetAllPoints(frame.money)
    click:RegisterForClicks("RightButtonUp")
    click:SetScript("OnEnter", ns.Money_OnEnter)
    click:SetScript("OnLeave", GameTooltip_Hide)
    click:SetScript("OnClick", function() StaticPopup_Show("SQUIRE_TRADE_GOLD", UnitName("NPC")) end)

    frame.bags, frame.counts = {}, {}
    frame:Hide()
    return frame
end

-- One frame per bag, as the click handler reads the bag from the button's parent.
local function Bag(bag)
    local frame = window.bags[bag]
    if not frame then
        frame = CreateFrame("Frame", "SquireElvBag" .. bag, window)
        frame:SetID(bag)
        frame:SetAllPoints(window)
        frame.buttons = {}
        window.bags[bag] = frame
    end
    return frame
end

local function SkinButton(button, template)
    button:StyleButton()
    button:SetTemplate(template, true)
    button:SetNormalTexture("")
    local icon = _G[button:GetName() .. "IconTexture"]
    icon:SetInside(button)
    icon:SetTexCoord(unpack(E.TexCoords))
end

local function CreateButton(frame, slot)
    local button = ns.CreateButton(frame, slot)
    SkinButton(button, E.db.bags.transparent and "Transparent")

    local count = _G[button:GetName() .. "Count"]
    count:ClearAllPoints()
    count:SetPoint("BOTTOMRIGHT", -1, 3)
    count:FontTemplate(E.Libs.LSM:Fetch("font", E.db.bags.countFont), E.db.bags.countFontSize, E.db.bags.countFontOutline)
    local color = E.db.bags.countFontColor
    count:SetTextColor(color.r, color.g, color.b)
    return button
end

-- The label ElvUI puts on its own slots. A link's tooltip can't tell that an item is already bound,
-- so the server says so in the message's last field.
local function BindText(item)
    if not strmatch(item, " 0$") then return end
    local tooltip = E.ScanTooltip
    tooltip:SetOwner(UIParent, "ANCHOR_NONE")
    tooltip:SetHyperlink(ns.ItemString(item))
    tooltip:Show()
    local text
    for i = 2, GetCVarBool("colorblindmode") and 8 or 7 do
        local line = _G["ElvUI_ScanTooltipTextLeft" .. i]:GetText()
        if line == ITEM_BIND_ON_EQUIP then text = L["BoE"] elseif line == ITEM_BIND_ON_USE then text = L["BoU"] end
        if text then break end
    end
    tooltip:Hide()
    return text
end

-- Colours the border from this quality up: ElvUI's window and its Blizzard skin differ.
local function BorderColor(button, lowest)
    if button.bordered == button.item then return end
    local quality
    if button.item then quality = select(3, GetItemInfo(ns.ItemString(button.item))) end
    -- Ask again next time while the client has not cached the item.
    button.bordered = (quality or not button.item) and button.item
    if quality and quality >= lowest then
        button:SetBackdropBorderColor(GetItemQualityColor(quality))
    else
        button:SetBackdropBorderColor(unpack(E.media.bordercolor))
    end
    if button.bindType then -- only the window's buttons have one
        local text = B.db.showBindType and quality and quality > 1 and BindText(button.item)
        button.bindType:SetText(text or "")
        if text then button.bindType:SetVertexColor(GetItemQualityColor(quality)) end
    end
end

-- Placing and colouring every slot is costly, so only on opening and when the grid changes.
local function Place(size, width, reverse)
    local spacing = E.Border * 2
    local step = size + spacing
    local columns = math.floor(width / step)
    -- ElvUI's "reverse slots": the first slot is bottom right and the grid fills leftwards and up.
    local corner, direction = reverse and "BOTTOMRIGHT" or "TOPLEFT", reverse and -1 or 1

    local total = 0
    for bag = 0, 4 do
        local info = data.bags[bag]
        local count = info and info.size or 0
        local frame = Bag(bag)
        window.counts[bag] = count
        for slot = 1, count do
            local button = frame.buttons[slot]
            if not button then
                button = CreateButton(frame, slot)
                button.bindType = button:CreateFontString(nil, "OVERLAY")
                button.bindType:Point("TOP", 0, -2)
                button.bindType:FontTemplate(E.Libs.LSM:Fetch("font", E.db.bags.itemLevelFont),
                    E.db.bags.itemLevelFontSize, E.db.bags.itemLevelFontOutline)
            end
            button:Size(size)
            button:ClearAllPoints()
            button:Point(corner, window.holder, corner,
                direction * (total % columns * step), -direction * math.floor(total / columns) * step)
            Tint(button, 0.2)
            button.bordered = nil
            button:SetBackdropBorderColor(unpack(E.media.bordercolor))
            button:Show()
            total = total + 1
        end
        for slot = count + 1, #frame.buttons do frame.buttons[slot]:Hide() end
    end

    window.holder:Width(step * columns - spacing)
    window:SetWidth(width)
    window:SetHeight(math.ceil(total / columns) * step - spacing + TOP + BOTTOM)
    window:ClearAllPoints()
    window:Point("BOTTOMRIGHT", B.BagFrame, "BOTTOMLEFT", -GAP, 0)
    Tint(window, 0.12)
    window.size, window.width, window.reverse = size, width, reverse
end

local function Render()
    if not data or closed or not B.BagFrame:IsShown() then
        if window then window:Hide() end
        return
    end
    window = window or CreateWindow()

    local size, width, reverse = B.db.bagSize, B.db.bagWidth, B.db.reverseSlots
    local opening = not window:IsShown()
    local moved = opening or window.size ~= size or window.width ~= width or window.reverse ~= reverse
    for bag = 0, 4 do
        local info = data.bags[bag]
        if window.counts[bag] ~= (info and info.size or 0) then moved = true end
    end
    if moved then Place(size, width, reverse) end

    local lowest = E.db.bags.qualityColors and 2 or math.huge
    for bag = 0, 4 do
        local info = data.bags[bag]
        for slot = 1, info and info.size or 0 do
            local button = window.bags[bag].buttons[slot]
            ns.SetItem(button, info[slot])
            BorderColor(button, lowest)
        end
    end

    if opening or window.copper ~= data.money then
        window.copper = data.money
        window.money:SetText(E:FormatMoney(data.money, E.db.bags.moneyFormat, not E.db.bags.moneyCoins))
    end
    if opening then
        window:Show()
        ns.Follow(window, B.BagFrame)
    elseif moved then
        ns.Follow(window, window) -- bags or slots made while open
    end
end

local function CreateSkin(frame)
    frame:CreateBackdrop("Transparent")
    frame.backdrop:Point("TOPLEFT", 9, -4)
    frame.backdrop:Point("BOTTOMRIGHT", -4, 1)
    E:GetModule("Skins"):HandleCloseButton(frame.close, frame.backdrop)

    -- A square bag icon in place of the round portrait.
    frame.portrait:Hide()
    local holder = CreateFrame("Frame", nil, frame)
    holder:CreateBackdrop()
    holder:Size(32)
    holder:Point("TOPLEFT", 12, -7)
    frame.icon = holder:CreateTexture()
    frame.icon:SetAllPoints()
    frame.icon:SetTexCoord(unpack(E.TexCoords))
end

local anchorsHooked
function ns.SkinBag(frame, bag, info)
    local skins = E.private.skins.blizzard
    if E.private.bags.enable or not (skins.enable and skins.bags) then return end
    if not anchorsHooked then
        anchorsHooked = true
        -- Hooked this late to run after ElvUI, which moves and rescales my bags in its own hook.
        hooksecurefunc("updateContainerFrameAnchors", function() ns.Layout(true) end)
    end
    if not frame.backdrop then CreateSkin(frame) end

    -- Trade.lua names the backpack after the bot on every snapshot.
    if bag == 0 then frame.title:SetText(BACKPACK_TOOLTIP) end

    local icon = bag == 0 and "Interface\\Buttons\\Button-Backpack-Up" or GetItemIcon(info.itemId)
    if frame.iconFile ~= icon then
        frame.iconFile = icon
        frame.icon:SetTexture(icon)
    end

    -- Trade.lua redraws Blizzard's art only when the size changes.
    if frame.skinnedSize ~= info.size then
        frame.skinnedSize = info.size
        for _, texture in pairs(frame.background) do texture:Hide() end
        Tint(frame.backdrop, 0.12)
        frame.backdrop:SetBackdropBorderColor(unpack(ns.TINT))
    end

    for slot = 1, info.size do
        local button = frame.buttons[slot]
        if not button.skinned then
            button.skinned = true
            SkinButton(button, "Default")
            Tint(button, 0.2)
        end
        BorderColor(button, 0)
    end
end

local hooked
function ns.RefreshElvUI(snapshot)
    if not B.Initialized then return end  -- ElvUI's bags are turned off
    data = snapshot
    if not hooked then
        hooked = true
        B.BagFrame:HookScript("OnShow", Render)
        B.BagFrame:HookScript("OnHide", function()
            closed = nil
            if window then window:Hide() end
        end)
    end
    Render()
    return true
end
