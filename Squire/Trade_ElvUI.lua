-- Gives the traded bot's bags ElvUI's look: one window left of ElvUI's when its bags are on,
-- otherwise Trade.lua's frames with ElvUI's skin for Blizzard's bags.
local ns = select(2, ...)
if not ElvUI then return end

local E = ElvUI[1]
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

    frame.bags = {}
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

-- Colours the border from this quality up: ElvUI's window and its Blizzard skin differ.
local function BorderColor(button, lowest)
    local quality
    if button.item then quality = select(3, GetItemInfo(ns.ItemString(button.item))) end
    if quality and quality >= lowest then
        button:SetBackdropBorderColor(GetItemQualityColor(quality))
    else
        button:SetBackdropBorderColor(unpack(E.media.bordercolor))
    end
end

local function Render()
    if not data or closed or not B.BagFrame:IsShown() then
        if window then window:Hide() end
        return
    end
    window = window or CreateWindow()

    local size, spacing, width = B.db.bagSize, E.Border * 2, B.db.bagWidth
    local step = size + spacing
    local columns = math.floor(width / step)
    -- ElvUI's "reverse slots": the first slot is bottom right and the grid fills leftwards and up.
    local reverse = B.db.reverseSlots
    local corner, direction = reverse and "BOTTOMRIGHT" or "TOPLEFT", reverse and -1 or 1

    local total = 0
    for bag = 0, 4 do
        local info = data.bags[bag]
        local count = info and info.size or 0
        local frame = Bag(bag)
        for slot = 1, count do
            local button = frame.buttons[slot] or CreateButton(frame, slot)
            button:Size(size)
            button:ClearAllPoints()
            button:Point(corner, window.holder, corner,
                direction * (total % columns * step), -direction * math.floor(total / columns) * step)
            ns.SetItem(button, info[slot])
            Tint(button, 0.2)
            BorderColor(button, E.db.bags.qualityColors and 2 or math.huge)
            button:Show()
            total = total + 1
        end
        for slot = count + 1, #frame.buttons do frame.buttons[slot]:Hide() end
    end

    window:SetWidth(width)
    window:SetHeight(math.ceil(total / columns) * step - spacing + TOP + BOTTOM)
    window.holder:Width(step * columns - spacing)
    window:ClearAllPoints()
    window:Point("BOTTOMRIGHT", B.BagFrame, "BOTTOMLEFT", -GAP, 0)
    Tint(window, 0.12)
    window:SetFrameStrata(B.BagFrame:GetFrameStrata())
    window.money:SetText(E:FormatMoney(data.money, E.db.bags.moneyFormat, not E.db.bags.moneyCoins))
    local opening = not window:IsShown()
    window:Show()
    if opening then
        window:SetFrameLevel(B.BagFrame:GetFrameLevel())
        window:Raise()  -- takes the buttons' levels with it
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

    for _, texture in pairs(frame.background) do texture:Hide() end
    Tint(frame.backdrop, 0.12)
    frame.backdrop:SetBackdropBorderColor(unpack(ns.TINT))
    if bag == 0 then
        frame.title:SetText(BACKPACK_TOOLTIP)
        frame.icon:SetTexture("Interface\\Buttons\\Button-Backpack-Up")
    else
        frame.icon:SetTexture(GetItemIcon(info.itemId))
    end

    for slot = 1, info.size do
        local button = frame.buttons[slot]
        if not button.skinned then
            button.skinned = true
            SkinButton(button, "Default")
        end
        Tint(button, 0.2)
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
