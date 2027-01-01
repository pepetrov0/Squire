-- Run from the repo root: lua5.1 tests/version_test.lua
-- The handshake of Squire/Version.lua, and that the addon and module protocol versions agree.
local function read(path) return assert(io.open(path)):read("*a") end
local version = assert(read("Squire/Version.lua"):match("local mine = (%d+)"))
assert(read("mod-squire/src/mod_squire.cpp"):match("VERSION = (%d+)") == version, "module version differs")
assert(read("Squire/Squire.toc"):find("Version.lua\nTrade.lua", 1, true), "Version.lua loads first")

local env = dofile("tests/stubs.lua")
local log = {}
DEFAULT_CHAT_FRAME = { AddMessage = function(_, message) log[#log + 1] = message end }

local asked -- whether the menus were told to ask for the roster

local function login()
    log, env.frames, env.sent, asked = {}, {}, {}, false
    env.load("Squire/Version.lua")
    SquireWhenReady(function() asked = true end)
    env.fire("PLAYER_ENTERING_WORLD")
    assert(env.sent[1] == "version" and not SquireReady)
    env.server("version") -- my own message, as without the module
end

local function wait() for _ = 1, 600 do env.tick() end end

login()
env.server("version " .. version)
wait()
assert(SquireReady and #log == 0 and asked)

login()
wait()
env.server("version " .. version)
assert(SquireReady and #log == 2 and asked, "a late reply turns it on and says so")

login()
env.server("version 999")
wait()
assert(not SquireReady and not asked and #log == 1 and log[1]:find("999", 1, true))

login()
wait()
assert(not SquireReady and #log == 1 and log[1]:find("no answer", 1, true))
-- A trade opened before the reply still gets its inventory.
login()
local handshake = env.events
dofile("Squire/Trade.lua")
local trade
for _, frame in ipairs(env.frames) do
    if frame.scripts.OnEvent then trade = frame end
end
env.events = trade
env.fire("TRADE_SHOW")
env.tick()
assert(env.sent[#env.sent] == "version")
env.events = handshake
env.server("version " .. version)
env.tick()
assert(env.sent[#env.sent] == "inv")
print("ok")
