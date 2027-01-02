-- A bot's spellbook, drawn like the client's own. SpellBookFrame itself is left alone: its buttons are secure,
-- and reusing them would taint the casting of my own spells.

local ns = select(2, ...) or {}  -- nil under the tests' dofile
local PER_PAGE = 12

-- The class skill lines that get a tab, and its icon. Spells of any other line are under General.
local ICONS = {
    [26] = "Ability_Rogue_Eviscerate", [256] = "Ability_Warrior_InnerRage", [257] = "Ability_Warrior_DefensiveStance",
    [594] = "Spell_Holy_HolyBolt", [267] = "Spell_Holy_DevotionAura", [184] = "Spell_Holy_AuraOfLight",
    [50] = "Ability_Hunter_BeastTaming", [163] = "Ability_Marksmanship", [51] = "Ability_Hunter_SwiftStrike",
    [253] = "Ability_Rogue_Eviscerate", [38] = "Ability_BackStab", [39] = "Ability_Stealth",
    [613] = "Spell_Holy_WordFortitude", [56] = "Spell_Holy_HolyBolt", [78] = "Spell_Shadow_ShadowWordPain",
    [770] = "Spell_Deathknight_BloodPresence", [771] = "Spell_Deathknight_FrostPresence",
    [772] = "Spell_Deathknight_UnholyPresence",
    [375] = "Spell_Nature_Lightning", [373] = "Spell_Nature_LightningShield", [374] = "Spell_Nature_MagicImmunity",
    [237] = "Spell_Holy_MagicalSentry", [8] = "Spell_Fire_FireBolt02", [6] = "Spell_Frost_FrostBolt02",
    [355] = "Spell_Shadow_DeathCoil", [354] = "Spell_Shadow_Metamorphosis", [593] = "Spell_Shadow_RainOfFire",
    [574] = "Spell_Nature_StarFall", [134] = "Ability_Racial_BearForm", [573] = "Spell_Nature_HealingTouch",
}

local frame, viewing, viewName
local names, lines, incoming = {}, {}, nil -- [line] = tab name, { [line] = spells }, the reply being received
local tabs = {} -- { line or 0, ... } in the order shown
local current, pages = 1, {} -- the tab, and [tab] = its page
local cooldowns, arriving = {}, nil -- [spell] = { start, duration, end }, and the reply being received
local clock -- the server's, sent ahead of the cooldowns
local skin -- ElvUI's skins module, when its spellbook skin is on


-- playerbots' "cast" goes on my target, or on the bot when I have none. "on" names who else.
local function Cast(spell, on)
    SquireSend(format("cmd %d 0 cast %d%s", viewing, spell, on or ""))
end

local function Spell_OnClick(self)
    local spell = self.spell
    if IsModifiedClick("CHATLINK") then
        ChatEdit_InsertLink((GetSpellLink(spell.id)))
        return
    end
    SquirePickItem() -- another spell drops the one waiting
    if spell.passive then return end
    if not spell.item then return Cast(spell.id, not spell.targeted and " on " .. viewName or nil) end
    if SquirePickItem(viewing, viewName, spell.name, spell.id) then
        UIErrorsFrame:AddMessage(format("Click an item in %s's bags.", viewName), 1, 0.82, 0)
    else
        SquireError("Not during a trade.")
    end
end

local function Spell_OnEnter(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:SetHyperlink("spell:" .. self.spell.id)
    GameTooltip:Show()
end

local function Show()
    local line = tabs[current]
    local spells = line and lines[line] or {}
    local last = math.max(math.ceil(#spells / PER_PAGE), 1)
    local page = math.min(pages[current] or 1, last)
    pages[current] = page

    for i, button in ipairs(frame.spells) do
        local spell = spells[(page - 1) * PER_PAGE + i]
        button.spell = spell
        if spell then
            button.icon:SetTexture(spell.icon)
            button.name:SetText(spell.name)
            button.rank:SetText(spell.rank)
            if skin then
                button.name:SetTextColor(1, 0.8, 0.1)
                button.rank:SetTextColor(1, 1, 1)
            else
                local color = spell.passive and PASSIVE_SPELL_FONT_COLOR or NORMAL_FONT_COLOR
                button.name:SetTextColor(color.r, color.g, color.b)
            end
            local cooldown = cooldowns[spell.id]
            if cooldown then
                CooldownFrame_SetTimer(button.cooldown, cooldown[1], cooldown[2], 1)
            else
                button.cooldown:Hide()
            end
            button:Show()
        else
            button:Hide()
        end
    end

    for i, tab in ipairs(frame.tabs) do
        local id = tabs[i]
        if id then
            -- General has my own General tab's icon.
            tab:SetNormalTexture(ICONS[id] and "Interface\\Icons\\" .. ICONS[id] or select(2, GetSpellTabInfo(1)))
            if skin then
                local texture = tab:GetNormalTexture()
                texture:SetInside()
                texture:SetTexCoord(unpack(ElvUI[1].TexCoords))
            end
            tab.title = names[id] or GENERAL_SPELLS
            tab:SetChecked(i == current)
            tab:Show()
        else
            tab:Hide()
        end
    end

    frame.page:SetText(PAGE_NUMBER:format(page))
    if page > 1 then frame.previous:Enable() else frame.previous:Disable() end
    if page < last then frame.next:Enable() else frame.next:Disable() end
end

local function Turn(by)
    PlaySound("igAbiliityPageTurn") -- the client's own spelling
    pages[current] = (pages[current] or 1) + by
    Show()
end

local function CreateSpell(i)
    local button = CreateFrame("Button", "SquireSpell" .. i, frame)
    button:SetWidth(37)
    button:SetHeight(37)
    -- Down the left column, then down the right.
    button:SetPoint("TOPLEFT", i > 6 and 191 or 34, -85 - (i - 1) % 6 * 51)

    button.background = button:CreateTexture(nil, "BACKGROUND")
    button.background:SetTexture("Interface\\Spellbook\\UI-Spellbook-SpellBackground")
    button.background:SetWidth(64)
    button.background:SetHeight(64)
    button.background:SetPoint("TOPLEFT", -3, 3)
    button.icon = button:CreateTexture(nil, "BORDER")
    button.icon:SetAllPoints()
    button.name = button:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    button.name:SetWidth(103)
    button.name:SetJustifyH("LEFT")
    button.name:SetPoint("LEFT", button, "RIGHT", 4, 4)
    button.rank = button:CreateFontString(nil, "ARTWORK", "SubSpellFont")
    button.rank:SetPoint("TOPLEFT", button.name, "BOTTOMLEFT", 0, -2)
    button.rank:SetTextColor(0.25, 0.12, 0)

    button:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
    button:SetPushedTexture("Interface\\Buttons\\UI-Quickslot-Depress")
    button.cooldown = CreateFrame("Cooldown", "SquireSpell" .. i .. "Cooldown", button, "CooldownFrameTemplate")
    button.cooldown:SetAllPoints()
    button:SetScript("OnClick", Spell_OnClick)
    button:SetScript("OnEnter", Spell_OnEnter)
    button:SetScript("OnLeave", GameTooltip_Hide)
    return button
end

-- The tabs down the right side.
local function CreateTab(i)
    local tab = CreateFrame("CheckButton", "SquireSpellTab" .. i, frame)
    tab:SetWidth(32)
    tab:SetHeight(32)
    tab:SetPoint("TOPLEFT", frame, "TOPRIGHT", -32, -65 - (i - 1) * 49)
    tab.background = tab:CreateTexture(nil, "BACKGROUND")
    tab.background:SetTexture("Interface\\SpellBook\\SpellBook-SkillLineTab")
    tab.background:SetWidth(64)
    tab.background:SetHeight(64)
    tab.background:SetPoint("TOPLEFT", -3, 11)
    tab:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
    tab:SetCheckedTexture("Interface\\Buttons\\CheckButtonHilight", "ADD")
    tab:SetScript("OnClick", function()
        current = i
        Show()
    end)
    tab:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText(self.title)
    end)
    tab:SetScript("OnLeave", GameTooltip_Hide)
    return tab
end

local function PageButton(kind, x, by)
    local button = CreateFrame("Button", "SquireSpell" .. kind .. "Button", frame)
    button:SetWidth(32)
    button:SetHeight(32)
    button:SetPoint("CENTER", frame, "BOTTOMLEFT", x, 105)
    local art = "Interface\\Buttons\\UI-SpellbookIcon-" .. kind .. "Page-"
    button:SetNormalTexture(art .. "Up")
    button:SetPushedTexture(art .. "Down")
    button:SetDisabledTexture(art .. "Disabled")
    button:SetHighlightTexture("Interface\\Buttons\\UI-Common-MouseHilight", "ADD")
    button:SetScript("OnClick", function() Turn(by) end)
    button.label = button:CreateFontString(nil, "BACKGROUND", "GameFontNormal")
    if by < 0 then
        button.label:SetPoint("LEFT", button, "RIGHT")
        button.label:SetText(PREV)
    else
        button.label:SetPoint("RIGHT", button, "LEFT")
        button.label:SetText(NEXT)
    end
    return button
end

-- What ElvUI does to the client's spellbook.
local function Skin()
    if not ElvUI then return end
    local E = ElvUI[1]
    local blizzard = E.private.skins.blizzard
    if not (blizzard.enable and blizzard.spellbook) then return end
    skin = E:GetModule("Skins")

    for _, texture in ipairs(frame.art) do texture:Hide() end
    frame:CreateBackdrop("Transparent")
    frame.backdrop:Point("TOPLEFT", 11, -12)
    frame.backdrop:Point("BOTTOMRIGHT", -32, 76)
    frame:SetHitRectInsets(11, 32, 12, 76)
    skin:HandleCloseButton(frame.close, frame.backdrop)
    -- The width of the backdrop, given as the frame has no place yet and so measures 0.
    skin:SetUIPanelWindowInfo(frame, "width", 384 - 11 - 32, 31)
    skin:HandleNextPrevButton(frame.previous, nil, nil, true)
    skin:HandleNextPrevButton(frame.next, nil, nil, true)
    frame.page:SetTextColor(1, 1, 1)
    for _, button in ipairs(frame.spells) do
        button.background:Hide()
        button:SetPushedTexture("")
        button:CreateBackdrop("Default", true)
        button:GetHighlightTexture():SetTexture(1, 1, 1, 0.3)
        button.icon:SetTexCoord(unpack(E.TexCoords))
        E:RegisterCooldown(button.cooldown)
    end
    for i, tab in ipairs(frame.tabs) do
        tab.background:Hide()
        tab:StyleButton(nil, true)
        tab:SetTemplate("Default", true)
        if i == 1 then tab:Point("TOPLEFT", frame, "TOPRIGHT", -33, -65) end
    end
end

-- The fonts of my own spellbook, as whatever restyled it left them.
local function CopyFonts()
    local function Copy(mine, theirs) mine:SetFont(theirs:GetFont()) end
    Copy(frame.title, SpellBookTitleText)
    Copy(frame.page, SpellBookPageText)
    for _, button in ipairs(frame.spells) do
        Copy(button.name, SpellButton1SpellName)
        Copy(button.rank, SpellButton1SubSpellName)
    end
end

local events = CreateFrame("Frame")

local function Create()
    frame = CreateFrame("Frame", "SquireSpellbook", UIParent)
    frame:SetWidth(384)
    frame:SetHeight(512)
    frame:SetHitRectInsets(0, 30, 0, 70)
    frame:SetToplevel(true)
    frame:EnableMouse(true)
    frame:Hide()
    -- One of the client's left panels, so it makes room for the others and Escape closes it.
    UIPanelWindows.SquireSpellbook = { area = "left", pushable = 1, whileDead = 1 }

    frame.art = {}
    local function Art(file, point, x, y, width, height)
        local texture = frame:CreateTexture(nil, "BORDER")
        texture:SetTexture("Interface\\Spellbook\\" .. file)
        texture:SetWidth(width)
        texture:SetHeight(height)
        texture:SetPoint(point, x, y)
        tinsert(frame.art, texture)
    end
    Art("Spellbook-Icon", "TOPLEFT", 10, -8, 58, 58)
    Art("UI-SpellbookPanel-TopLeft", "TOPLEFT", 0, 0, 256, 256)
    Art("UI-SpellbookPanel-TopRight", "TOPRIGHT", 0, 0, 128, 256)
    Art("UI-SpellbookPanel-BotLeft", "BOTTOMLEFT", 0, 0, 256, 256)
    Art("UI-SpellbookPanel-BotRight", "BOTTOMRIGHT", 0, 0, 128, 256)
    frame.art[1]:SetDrawLayer("BACKGROUND") -- the panel's ring goes over the icon

    frame.title = frame:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    frame.title:SetPoint("CENTER", 6, 230)
    frame.page = frame:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    frame.page:SetPoint("BOTTOM", -14, 96)
    frame.close = CreateFrame("Button", "SquireSpellbookCloseButton", frame, "UIPanelCloseButton")
    frame.close:SetPoint("CENTER", frame, "TOPRIGHT", -44, -25)
    frame.previous = PageButton("Prev", 50, -1)
    frame.next = PageButton("Next", 314, 1)

    frame.spells, frame.tabs = {}, {}
    for i = 1, PER_PAGE do frame.spells[i] = CreateSpell(i) end
    for i = 1, 4 do frame.tabs[i] = CreateTab(i) end -- General and three talent trees
    Skin()

    frame:SetScript("OnShow", function() PlaySound("igSpellBookOpen") end)
    frame:SetScript("OnHide", function()
        PlaySound("igSpellBookClose")
        SquirePickItem()
        events:UnregisterEvent("CHAT_MSG_ADDON")
        incoming = nil
        SquireSend("cooldowns 0")
    end)
end

local function ByName(a, b) return a.name < b.name end
local function ByTab(a, b) -- General first, then the trees by name, as the client has them
    if a == 0 or b == 0 then return a == 0 end
    return names[a] < names[b]
end

local function OnMessage(message)
    local verb, rest = strmatch(message, "^(%a+) ?(.*)$")
    if verb == "cooldowns" then
        if tonumber(rest) == viewing then
            arriving = {}
        elseif rest == "end" and arriving then
            cooldowns, arriving = arriving, nil
            Show()
        end
    elseif verb == "clock" then
        clock = tonumber(rest)
    elseif verb == "cooldown" and arriving then
        local id, ends, duration = strmatch(rest, "^(%d+) (%d+) (%d+)$")
        id, ends, duration = tonumber(id), tonumber(ends), duration / 1000
        local old = cooldowns[id]
        -- One already running keeps its start; restarting its swirl would make it jump.
        arriving[id] = old and old[3] == ends and old
            or { SquireCooldownStart(ends, duration, clock), duration, ends }
    elseif verb == "spells" then
        if tonumber(rest) == viewing then
            incoming = {}
            wipe(names)
        elseif rest == "end" and incoming then
            lines, incoming = incoming, nil
            wipe(tabs)
            for line, spells in pairs(lines) do
                sort(spells, ByName)
                tinsert(tabs, line)
            end
            sort(tabs, ByTab)
            Show()
        end
    elseif not incoming then
        return
    elseif verb == "tab" then
        local line, name = strmatch(rest, "^(%d+) (.+)$")
        names[tonumber(line)] = name
    elseif verb == "spell" then
        local id, line, flags = strmatch(rest, "^(%d+) (%d+) (%d)$")
        id, line, flags = tonumber(id), tonumber(line), tonumber(flags)
        local name, rank, icon = GetSpellInfo(id)
        if not name then return end
        if not ICONS[line] then line = 0 end
        incoming[line] = incoming[line] or {}
        tinsert(incoming[line], { id = id, name = name, rank = rank, icon = icon,
            passive = flags % 2 == 1, item = flags % 4 >= 2, targeted = flags >= 4 })
    end
end

events:SetScript("OnEvent", function(_, _, prefix, message, _, sender)
    if prefix == "SQUIRE" and sender == UnitName("player") then OnMessage(message) end
end)

-- The bot menu's "Spellbook".
function SquireOpenSpellbook(guid, name)
    if not frame then Create() end
    SquirePickItem()
    if viewing ~= guid then
        viewing, viewName, lines, current = guid, name, {}, 1
        cooldowns, arriving = {}, nil
        wipe(tabs)
        wipe(pages)
    end
    CopyFonts()
    frame.title:SetText(name)
    events:RegisterEvent("CHAT_MSG_ADDON")
    Show()
    ShowUIPanel(frame)
    if ns.Follow then ns.Follow(frame, SpellBookFrame) end -- on my own spellbook's layer
    SquireSend("spells " .. guid)
    SquireSend("cooldowns " .. guid)
end
