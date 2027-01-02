-- Run from the repo root: lua5.1 tests/spellbook_test.lua
-- Drives Squire/Spellbook.lua, and the item pick it shares with Squire/Trade.lua.
local env = dofile("tests/stubs.lua")
env.load()
tinsert, sort = table.insert, table.sort
UIPanelWindows, PAGE_NUMBER, GENERAL_SPELLS = {}, "Page %d", "General"
ShowUIPanel = function(frame) frame:Show() end
NORMAL_FONT_COLOR = { r = 1, g = 0.8, b = 0 }
PASSIVE_SPELL_FONT_COLOR = NORMAL_FONT_COLOR
local SPELLS = { [133] = "Fireball", [168] = "Frost Armor", [7418] = "Enchant Bracer" }
GetSpellInfo = function(id) return SPELLS[id], "Rank 1", "icon" end
GetSpellTabInfo = function() return "General", "foot" end
local font = { GetFont = function() return "font", 10, "" end }
SpellBookTitleText, SpellBookPageText, SpellButton1SpellName, SpellButton1SubSpellName = font, font, font, font
local swirl
CooldownFrame_SetTimer = function(_, start, duration) swirl = { start, duration } end
GetTime = function() return 100 end
dofile("Squire/Spellbook.lua")
local sent = env.sent

local function server(message)
    for _, frame in ipairs(env.frames) do
        if frame.events.CHAT_MSG_ADDON then
            frame.scripts.OnEvent(frame, "CHAT_MSG_ADDON", "SQUIRE", message, "WHISPER", "Me")
        end
    end
end

SquireOpenSpellbook(2, "Mage")
assert(sent[#sent - 1] == "spells 2" and sent[#sent] == "cooldowns 2")
for _, message in ipairs({ "spells 2", "tab 8 Fire", "spell 133 8 4", "spell 7418 0 2", "spell 168 6 0", "tab 6 Frost",
    "spells end" }) do server(message) end

-- General first: a skill line without an icon of its own, here the enchant's 0, is listed there.
assert(SquireSpell1.spell.id == 7418 and not SquireSpell2.shown)
SquireSpellTab2.scripts.OnClick(SquireSpellTab2)
assert(SquireSpell1.spell.id == 133 and SquireSpellTab2.title == "Fire")
SquireSpell1.scripts.OnClick(SquireSpell1)
assert(sent[#sent] == "cmd 2 0 cast 133", sent[#sent])
-- A spell without a target is for the bot, whatever I have targeted.
SquireSpellTab3.scripts.OnClick(SquireSpellTab3)
SquireSpell1.scripts.OnClick(SquireSpell1)
assert(sent[#sent] == "cmd 2 0 cast 168 on Mage", sent[#sent])

local function cooling(clock)
    for _, message in ipairs({ "cooldowns 2", "clock " .. clock, "cooldown 168 1800000004000 10000",
        "cooldowns end" }) do server(message) end
end
cooling("1800000000000")
assert(swirl[1] == 94 and swirl[2] == 10)
cooling("1800000000300")
assert(swirl[1] == 94, "the same end does not restart the swirl")
SquireSpellbook.scripts.OnHide(SquireSpellbook)
assert(sent[#sent] == "cooldowns 0", sent[#sent])
SquireOpenSpellbook(2, "Mage")

-- An item spell opens the bot's bags and waits for one of them to be clicked.
SquireSpellTab1.scripts.OnClick(SquireSpellTab1)
SquireSpell1.scripts.OnClick(SquireSpell1)
assert(sent[#sent] == "watch 2", sent[#sent])
for _, message in ipairs({ "bags 2", "money 1", "bag 0 16 0", "item 0 3 6948 1 0 0 0 0 0 0 0 0 0", "end" }) do
    server(message)
end
SquireBag0Item3.scripts.OnEnter(SquireBag0Item3)
assert(GameTooltip.line == "Click to cast Enchant Bracer", GameTooltip.line)
SquireBag0Item3.scripts.OnClick(SquireBag0Item3, "LeftButton")
assert(sent[#sent] == "cast 2 0 3 6948 7418", sent[#sent])
assert(SquireBag0Item3.desaturated, "greyed until the module answers")
local count = #sent
SquireBag0Item3.scripts.OnClick(SquireBag0Item3, "LeftButton")
assert(#sent == count, "one click, one cast")

-- A right click drops the waiting spell: on an item, without using it, or anywhere else.
SquireSpell1.scripts.OnClick(SquireSpell1)
SquireBag0Item3.scripts.OnClick(SquireBag0Item3, "RightButton")
assert(#sent == count)
SquireSpell1.scripts.OnClick(SquireSpell1)
local cursor
SetCursor = function(name) cursor = name end
env.tick()
assert(cursor == "CAST_CURSOR")
IsMouseButtonDown = function() return true end
env.tick()
IsMouseButtonDown = function() end
env.tick()
cursor = nil
env.tick()
assert(not cursor, "cancelled")
SquireBag0Item3.scripts.OnClick(SquireBag0Item3, "LeftButton")
assert(#sent == count)

-- Bags arriving during the cast leave it grey; only the answer, or a very long silence, colors it.
for _, message in ipairs({ "bags 2", "money 2", "bag 0 16 0", "item 0 3 6948 1 0 0 0 0 0 0 0 0 0", "end",
    "undone 3 0 3" }) do server(message) end
assert(SquireBag0Item3.desaturated, "neither the bags nor another bot's answer")
server("done 2 0 3")
assert(not SquireBag0Item3.desaturated)
SquireSpell1.scripts.OnClick(SquireSpell1)
SquireBag0Item3.scripts.OnClick(SquireBag0Item3, "LeftButton")
assert(SquireBag0Item3.desaturated)
for _ = 1, 4000 do env.tick() end
assert(not SquireBag0Item3.desaturated, "a lost answer")

print("ok")
