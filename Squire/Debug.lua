-- /squire debug: prints the addon messages to the chat frame as they pass, "<" going out and ">" coming in.
-- It works with the handshake failed too, which is when it is wanted.

local PREFIXES = { SQUIRE = true, DC = true } -- mod-squire's and mod-dungeon-clear's
local on
local events = CreateFrame("Frame")

local function Line(mark, prefix, message)
    -- Links would render, and a tab is how mod-dungeon-clear separates fields.
    message = message:gsub("|", "||"):gsub("\t", " ")
    SquireLog(mark .. " " .. (prefix == "DC" and "DC " or "") .. message)
end

-- Registered only while it is on.
events:SetScript("OnEvent", function(_, _, prefix, message, _, sender)
    if PREFIXES[prefix] and (prefix == "DC" or sender == UnitName("player")) then Line(">", prefix, message) end
end)

hooksecurefunc("SendAddonMessage", function(prefix, message)
    if on and PREFIXES[prefix] then Line("<", prefix, message) end
end)

SLASH_SQUIRE1 = "/squire"
SlashCmdList.SQUIRE = function(argument)
    if argument ~= "debug" then return SquireLog("commands: /squire debug") end
    on = not on
    if on then events:RegisterEvent("CHAT_MSG_ADDON") else events:UnregisterEvent("CHAT_MSG_ADDON") end
    SquireLog("debug is " .. (on and "on" or "off") .. ".")
end
