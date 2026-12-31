# AGENTS.md

Squire is a WoW addon plus an AzerothCore module that brings [mod-playerbots](https://github.com/mod-playerbots/mod-playerbots) bot control into the default Blizzard UI. Read [docs/vision.md](docs/vision.md) before designing or building anything.

## Layout

| Path | Contents |
|------|----------|
| `Squire/` | Client addon (Lua/XML), for the 3.3.5a client |
| `mod-squire/` | AzerothCore server module (C++) |
| `docs/` | Project docs and the task backlog |

Both code directories are still empty. There is no build, test or lint setup yet; document it here when it exists.

## Rules

- Extend the Blizzard UI. Add a standalone window only when no existing frame can reasonably hold the feature.
- mod-playerbots owns bot behaviour. Squire controls it; it does not reimplement it.
- Don't patch AzerothCore core or mod-playerbots from this repo.
- Check the 3.3.5a API before using a Lua function or frame: most online docs describe newer clients.
- Addon and module communicate only through addon messages, never visible chat.
- The addon requires mod-squire. Don't add chat-command fallbacks for servers without it.
- The server validates every request from the addon, including that the sender may command that bot.

## Tasks

Record tasks in [docs/tasks.md](docs/tasks.md), each as its own `##` section with a description. When a task is done, remove its section.
