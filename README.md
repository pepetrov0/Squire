<div align="center">

# Squire

**Command your [playerbots](https://github.com/mod-playerbots/mod-playerbots) from the Blizzard UI, not the chat box.**

![WoW 3.3.5a](https://img.shields.io/badge/WoW-3.3.5a-blue?style=flat-square)
![AzerothCore module](https://img.shields.io/badge/AzerothCore-module-red?style=flat-square)

[Features](#features) • [Installation](#installation) • [Usage](#usage) • [Development](#development)

</div>

Squire is a World of Warcraft addon paired with an AzerothCore module. It brings [mod-playerbots](https://github.com/mod-playerbots/mod-playerbots) bot control into the interface you already know, so it feels like a feature Blizzard shipped with the game.

## Features

Squire is at an early stage, and currently covers **bot menus** and **trading with bots**:

- **Command bots from the Squire submenu of the right-click menu:** one flat, role-aware list of one-click actions, including recommended settings, confirming before anything that overwrites a bot's settings or talents. A bot's menu commands that bot, your own commands the whole group when you lead it, and a target's sends every bot at it. See [menus](docs/menus.txt).
- **Run dungeons** with [mod-dungeon-clear](https://github.com/jrad7/mod-dungeon-clear), if the server has it: in a dungeon, the menu of the bot tank leading the clear turns it on and off, pauses, goes to a boss, skips and sets the pull mode.
- **Add and dismiss alt bots** from your own menu.
- **See the bot's bags** next to your own while the trade window is open.
- **Offer items with a right-click**. Soulbound items go to the "will not be traded" slot.
- **Ask for gold** by right-clicking the bot's money and entering an amount.
- **Open a bot's bags** from its menu and right-click to use, equip, open or sell. They're stacked and sorted as you open them.
- **Matches ElvUI**, whether its bag module is on or off.
- **No chat spam.** The addon and the module talk over hidden addon messages.

## Installation

Squire has two parts, and you need both:

| Part | Goes on | What it does |
|------|---------|--------------|
| `Squire/` | Your 3.3.5a client | The interface |
| `mod-squire/` | Your AzerothCore server | Answers the addon's requests |

You need a working AzerothCore server with [mod-playerbots](https://github.com/mod-playerbots/mod-playerbots) already set up. ElvUI is optional.

1. Clone the repository:

   ```sh
   git clone https://github.com/pepetrov0/Squire.git
   cd Squire
   ```

2. Set `WOW_DIR` to your client folder and `AZEROTHCORE_DIR` to your server's source folder, then copy both parts:

   ```sh
   rsync -a --delete Squire/ "$WOW_DIR/Interface/AddOns/Squire/"
   rsync -a --delete mod-squire/ "$AZEROTHCORE_DIR/modules/mod-squire/"
   ```

3. Re-run CMake, rebuild AzerothCore, and restart the server.

> [!IMPORTANT]
> Update the addon and the module together. If their versions differ, Squire says so in the chat and stays off.

## Usage

Right-click a bot's portrait to command it, or your own to command all of them or add an alt. To trade:

1. Open a trade with one of your bots.
2. Open your bags. The bot's bags appear beside them.
3. Right-click an item to add it to the trade. To take one back, cancel the trade and start again.
4. Right-click the bot's money to set how much gold it offers.

To use a bot's items, pick **Squire > Bags** in its menu. A right-click uses or equips the item, or has the bot open one of its containers (whichever it finds first; wrapped gifts have to be traded to you). With a vendor's window open it sells every stack of that item, asking first if there is more than one. Sold items can't be bought back from here. Playerbots picks items by kind, not by slot, so you're asked before acting on copies that differ.

Pick **Squire > Spellbook** to see a bot's spells and click one to have it cast. A spell that needs a target goes on yours. For a spell cast on an item, such as an enchant, click the item in the bot's bags next. The bot answers in chat.

> [!NOTE]
> The bot's bags only appear if the server lets you fully command that bot. The keyring and bank are not shown.

> [!TIP]
> `/squire debug` prints the messages between the addon and the server to your chat: `<` going out, `>` coming in. Type it again to stop.

## Development

The addon tests run outside the game with Lua 5.1, from the repository root:

```sh
lua5.1 tests/trade_test.lua   # trading
lua5.1 tests/menu_test.lua    # unit menus
lua5.1 tests/perf_test.lua    # memory and CPU budgets
lua5.1 tests/version_test.lua # version handshake
```

The module has no tests; it compiles as part of the AzerothCore build.

To learn more:

- [Vision](docs/vision.md): goals, principles and non-goals
- [Protocol](docs/protocol.md): how the addon and module communicate
