# AGENTS.md

Squire is a WoW addon plus an AzerothCore module that brings [mod-playerbots](https://github.com/mod-playerbots/mod-playerbots) bot control into the default Blizzard UI. Read [docs/vision.md](docs/vision.md) before designing or building anything.

## Layout

| Path | Contents |
|------|----------|
| `Squire/` | Client addon (Lua/XML), for the 3.3.5a client |
| `mod-squire/` | AzerothCore server module (C++) |
| `docs/` | Project docs |
| `tools/` | `item_data.py` generates `Squire/ItemSounds.lua`; don't edit it by hand |

Test the addon from the repo root with `lua5.1 tests/trade_test.lua`, `lua5.1 tests/menu_test.lua`, `lua5.1 tests/version_test.lua`, `lua5.1 tests/spellbook_test.lua` and `lua5.1 tests/perf_test.lua` (memory and CPU budgets). The module has no tests; it compiles as part of the AzerothCore build.

Deploy by copying, never symlinking:

```sh
rsync -a --delete Squire/ "$WOW_DIR/Interface/AddOns/Squire/"
rsync -a --delete mod-squire/ "$AZEROTHCORE_DIR/modules/mod-squire/"
```

## Rules

- Extend the Blizzard UI. Add a standalone window only when no existing frame can reasonably hold the feature.
- The module is request/reply, except that it sends a watched bot's bags and cooldowns when they change: it reports server data and passes commands through. Decisions about what to send and show belong in the addon.
- mod-playerbots owns bot behaviour. Squire controls it; it does not reimplement it.
- Don't patch AzerothCore core or mod-playerbots from this repo.
- Check the 3.3.5a API before using a Lua function or frame: most online docs describe newer clients.
- Addon and module communicate only through addon messages, never visible chat.
- [docs/protocol.md](docs/protocol.md) is the detailed reference for that communication. Read it before touching either side, and update it in the same change as any protocol change.
- A breaking protocol change bumps the integer protocol version on both sides, see [docs/protocol.md](docs/protocol.md#version).
- The addon requires mod-squire. Don't add chat-command fallbacks for servers without it.
- The server validates every request from the addon, including that the sender may command that bot.
