-- Squire stays off until mod-squire answers with the addon's own protocol version.
local TAG = "|cff33ff99Squire|r"
local WAIT = 10 -- seconds for a reply

SquireReady = false -- the other files send nothing and add nothing to menus until it is true

-- Bumped on every breaking protocol change, together with the module's.
local mine = 1013

function SquireLog(msg) DEFAULT_CHAT_FRAME:AddMessage(TAG .. " " .. msg) end
function SquireError(text) UIErrorsFrame:AddMessage(text, 1, 0.1, 0.1) end
-- The GetTime() a cooldown began: `ends` and `clock` are the server's milliseconds, `duration` is in seconds.
function SquireCooldownStart(ends, duration, clock) return GetTime() - (duration - (ends - clock) / 1000) end

local waiting = {}

-- Runs f once the versions match, to redo what was dropped before that.
function SquireWhenReady(f) waiting[#waiting + 1] = f end

-- The way to reach mod-squire for everything but the handshake itself.
function SquireSend(message)
    if SquireReady then SendAddonMessage("SQUIRE", message, "WHISPER", UnitName("player")) end
end

-- The number at position i and where the one after it starts. A capture would make a string of it,
-- garbage in replies that run to a hundred messages and more.
function SquireNumber(message, i)
    local value, byte = 0, strbyte(message, i)
    while byte and byte >= 48 and byte <= 57 do
        value, i = value * 10 + byte - 48, i + 1
        byte = strbyte(message, i)
    end
    return value, i + 1
end

local events = CreateFrame("Frame")

-- OnUpdate runs only while shown.
local timeout = CreateFrame("Frame")
timeout:Hide()
timeout:SetScript("OnUpdate", function(self, elapsed)
    self.left = self.left - elapsed
    if self.left <= 0 then
        self:Hide()
        SquireLog("is off: no answer from mod-squire. The server needs version " .. mine .. ".")
    end
end)

events:RegisterEvent("PLAYER_ENTERING_WORLD")
events:SetScript("OnEvent", function(_, event, prefix, message, _, sender)
    if event == "PLAYER_ENTERING_WORLD" then
        events:UnregisterEvent(event) -- once per login or reload
        events:RegisterEvent("CHAT_MSG_ADDON")
        timeout.left = WAIT
        timeout:Show()
        SendAddonMessage("SQUIRE", "version", "WHISPER", UnitName("player"))
        return
    end
    if prefix ~= "SQUIRE" or sender ~= UnitName("player") then return end
    -- Without the module my own "version" comes back, which has no number.
    local theirs = tonumber(strmatch(message, "^version (%d+)$"))
    if not theirs then return end
    events:UnregisterEvent("CHAT_MSG_ADDON")
    timeout:Hide()
    SquireReady = theirs == mine
    if not SquireReady then
        SquireLog("is off: the addon is version " .. mine .. " but mod-squire is " .. theirs .. ". Update both to match.")
        return
    end
    if timeout.left <= 0 then SquireLog("is on: mod-squire answered late.") end
    for _, f in ipairs(waiting) do f() end
end)
