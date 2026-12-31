-- With ElvUI's bags on, shows the traded bot's bags as one window left of ElvUI's, built like it.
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

local function CreateButton(frame, slot)
    local button = ns.CreateButton(frame, slot)
    button:StyleButton()
    button:SetTemplate(E.db.bags.transparent and "Transparent", true)
    button:SetNormalTexture("")

    local name = button:GetName()
    local icon, count = _G[name .. "IconTexture"], _G[name .. "Count"]
    icon:SetInside(button)
    icon:SetTexCoord(unpack(E.TexCoords))
    count:ClearAllPoints()
    count:SetPoint("BOTTOMRIGHT", -1, 3)
    count:FontTemplate(E.Libs.LSM:Fetch("font", E.db.bags.countFont), E.db.bags.countFontSize, E.db.bags.countFontOutline)
    local color = E.db.bags.countFontColor
    count:SetTextColor(color.r, color.g, color.b)
    return button
end

local function BorderColor(button)
    local quality
    if button.item and E.db.bags.qualityColors then
        quality = select(3, GetItemInfo(ns.ItemString(button.item)))
    end
    if quality and quality > 1 then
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
            BorderColor(button)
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
