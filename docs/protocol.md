# Squire protocol

How the addon (`Squire/`) and the module (`mod-squire/`) talk. **Any change to a message, its fields or its rules must update this file in the same change.**

Code: `Squire/Version.lua` (`SquireSend`), `Squire/Trade.lua` (`OnMessage`), `Squire/Menu.lua` and `mod-squire/src/mod_squire.cpp` (`Handle`, `SendInventory`, `SendNpc`, `RequestBots`, `SendBots`, `SendSpecs`, `SendQuests`, `Reset`, `CommandBots`).

## Transport

Addon messages only, never visible chat. The prefix is `SQUIRE`. A message travels as `SQUIRE<TAB>payload`.

| Direction | How |
|-----------|-----|
| Addon to module | `SendAddonMessage("SQUIRE", payload, "WHISPER", <own name>)`. The player whispers themselves. |
| Module to addon | A `CHAT_MSG_WHISPER` packet in `LANG_ADDON`, from the player to the player. The client raises `CHAT_MSG_ADDON`. |

- The module consumes every `SQUIRE` self-whisper, so it is never delivered as chat.
- The addon ignores messages whose prefix is not `SQUIRE` or whose sender is not the player.
- A message must fit in 255 bytes, prefix included.
- The addon does nothing else until the versions match, see below.

## Payload format

A verb, then space-separated decimal integers. The only text is the command that ends a `cmd` message and the name or title that ends a `bot`, `spec` or `quest` message.

## Version

On the first `PLAYER_ENTERING_WORLD` of a login or reload the addon sends `version`, and the module replies `version <n>`. The addon sends and shows nothing else unless `n` equals its own protocol version. On a different version, or no reply within 10 seconds, it says so once in the chat frame. A late matching reply still turns it on, and it says that too.

The protocol version is an integer, starting at `1000`, separate from the release version in `Squire.toc`. Every breaking change to the protocol adds one, in both `Squire/Version.lua` (`mine`) and `mod_squire.cpp` (`VERSION`).

## Which bot

The trade messages (`inv`, `item`, `gold`) name no bot. The module always means **the player's current trade partner**. Such a request is dropped without a reply unless:

1. the player is in a trade,
2. the partner is a playerbot, and
3. playerbots security grants the player `PLAYERBOT_SECURITY_ALLOW_ALL` on it.

Invalid or out-of-range requests are also dropped silently. There are no error messages.

## Bot commands and roster

These work outside a trade. `guid` is the low part of a character's GUID.

| Payload | Effect |
|---------|--------|
| `bots` | Reply with the roster. |
| `npc` | Reply with what the player's target offers the group's bots. |
| `cmd <guid> <0\|1> <command>` | Give that bot the rest of the message as a playerbots command, as if whispered. With `0` it is spaced out as [below](#spacing), with `1` handed over immediately. |
| `specs <guid>` | Reply with `specs <guid> <class>` (the class id, `0` if there are no specs to list), a `spec <n> <name>` for each premade spec of the bot's class, and `specs end`. No `spec` messages if the player may not command the bot. The addon picks one with `cmd <guid> 0 talents spec <name>`. |
| `quests <guid>` | Reply with `quests <guid>`, a `quest <id> <shareable> <title>` for each quest in the bot's log (`shareable` is `1` or `0`), and `quests end`. No `quest` messages if the player may not command the bot. The addon then sends `cmd <guid> 0 drop <id>` or `share <id>`. |
| `reset <guid>` | What `reset botAI` does: delete the bot's saved settings and restore its default strategies. |
| `add <guid>` | Same as `.playerbots bot add`; playerbots checks that the player may add the character. |
| `remove <guid>` | Same as `.playerbots bot remove`; only bots the player added. `0` means every added bot in the player's group. |

`guid` `0` in the `cmd` and `reset` rows means every bot in the group and is ignored unless the player leads it. Each bot needs `PLAYERBOT_SECURITY_ALLOW_ALL`. Invalid requests are dropped.

The module does not know which commands exist: `cmd` grants nothing a whisper would not, and playerbots applies its own rules to it. Which commands each menu entry sends, and their arguments, are the addon's (`Squire/Menu.lua`), so adding or changing one needs no module or protocol change. The bot answers a command in chat as it normally would.

The roster reply is `bots`, then `bot <guid> <flags> <name>` per character, then `focus <guid> <target>` for each focus heal target of each commandable bot of the group (both low GUIDs), then `bots end`. `flags` is the sum of `1` (the player may command it: a group member, or a bot they added), `2` (added by the player), `4` (tank), `8` (healer) and `16` (has focus heal targets), taken from the bot's active strategies, plus `32` times the number of its talent tree (1 to 3, in the client's order), plus `128` (saves mana, a combat strategy); only a commandable bot has them. `0` is an offline character on the player's account, listed only if playerbots allows account bots.

The `npc` reply is `npc`, then `npc <guid> <services>` per commandable bot of the group for which the target is of any use, then `npc end`. The target is the player's server-side selection; without a creature or a group the reply is empty. `services` is the sum of:

| Value | The target |
|-------|------------|
| `1` | takes a quest the bot can turn in |
| `2` | has a quest the bot can accept |
| `4` | is a vendor |
| `8` | repairs |
| `16` | is an innkeeper |

The addon sends `npc` when the target changes to a friendly NPC that no player controls while the group has a commandable bot, when the first such bot appears in the roster, and when that target's menu opens. A target's menu offers an NPC command only if the last reply has its service.

The addon asks a second after `PLAYER_ENTERING_WORLD`, `PARTY_MEMBERS_CHANGED` or `RAID_ROSTER_UPDATE`, and when a player's unit menu opens, so a menu shows the last reply. It listens from a `bots`, `specs`, `quests` or `npc` request until the reply ends, so all four are always answered, with an empty list if need be. The roster reply may arrive after the reply to a later request. Recommended settings are a `reset`, a `bots`, and then immediate `cmd` messages once the roster shows the roles the bots have after the reset.

### Spacing

A bot orders commands it receives together as it likes. The module therefore hands each bot its `cmd` commands in the order received, at least 100 ms apart: the first at once if the bot has had none for 100 ms, the rest queued. Permission is checked again when a queued one runs. Other messages are not delayed.

An immediate `cmd` skips the queue and does not delay later ones. The bot still runs it on its next AI update, and keeps only one pending command of each name: of two `co` commands sent together, the first is lost. The addon uses it only for strategy changes, at most one `co`, one `nc` and one `de` per bot at a time, each a comma-separated list such as `co +tank,-offheal`.

`reset` is not a chat command: it takes effect at once, before any `cmd` sent after it, and the bot does not answer it in chat.

## Numbering

| Name | Meaning |
|------|---------|
| `bag` | `0` backpack, `1` to `4` equipped bags (client numbering) |
| `slot` | `1` to the bag's size |

The keyring and bank are not covered. Money is always in copper.

## Trade: addon to module

| Payload | Effect |
|---------|--------|
| `inv` | Reply with the bot's inventory. |
| `item <bag> <slot>` | Toggle that item in the trade, see below. Ignored if the slot is empty. |
| `gold <copper>` | Set the gold the bot offers. Ignored if `0` or more than the bot has. |

`item` acts on exactly the clicked slot, without a playerbots command:

- **Item already offered:** its trade slot is cleared.
- **Tradeable item:** placed in the first free trade slot. Ignored if all six are taken.
- **Bound item:** placed in the "will not be traded" slot, replacing what is there.

`gold` sets the bot's offered gold directly, replacing any earlier amount, without a playerbots command.

## Trade: module to addon

One inventory reply is a sequence, in this order:

1. `money <copper>`, once. Starts a new snapshot.
2. For each bag the bot has, in ascending `bag` order:
   1. `bag <bag> <size> <bagItemId>`
   2. `item ...`, once per occupied slot of that bag
3. `end`, once. The snapshot is complete.

| Message | Fields |
|---------|--------|
| `money <copper>` | The bot's total money, not the amount offered. |
| `bag <bag> <size> <bagItemId>` | `bagItemId` is `0` for the backpack. |
| `item <bag> <slot> <itemId> <count> <enchantId> <gem1> <gem2> <gem3> <randomPropertyId> <suffixFactor> <offered> <bound>` | `gem1` to `gem3` are the socket enchantment ids, `0` if empty. `randomPropertyId` can be negative. `offered` is `1` if the item is in the trade, else `0`. `bound` is `1` if the item is soulbound, else `0`. |
| `end` | |

Empty slots are not sent. The addon builds tooltips from `item:<itemId>:<enchantId>:<gem1>:<gem2>:<gem3>:0:<randomPropertyId>:<suffixFactor>`. For a `bound` item the addon replaces the tooltip's "Binds when ..." line with "Soulbound".

The addon applies a snapshot only when `end` arrives. A new `money` discards an unfinished one, and `bag`, `item` and `end` without a preceding `money` are ignored. It listens only between `TRADE_SHOW` and `TRADE_CLOSED`.

## When the addon asks

| Client event | Action |
|--------------|--------|
| `TRADE_SHOW` | Send `inv` on the next frame. |
| `TRADE_TARGET_ITEM_CHANGED` | Send `inv` on the next frame, once however many changes that frame had. This is how the result of `item` shows up. |
| `TRADE_CLOSED` | Discard the snapshot and hide the bot's bags. |

The module is request and reply only: it never sends anything unprompted. It does not check whether bags are open; showing them is the addon's job.

## Example

The player trades a bot that has 15g 75s 79c and a Hearthstone in its backpack:

```
addon  -> inv
module -> money 157579
module -> bag 0 16 0
module -> item 0 1 6948 1 0 0 0 0 0 0 0 1
module -> end
addon  -> item 0 1
addon  -> inv                        (after TRADE_TARGET_ITEM_CHANGED)
module -> money 157579
module -> bag 0 16 0
module -> item 0 1 6948 1 0 0 0 0 0 0 1 1
module -> end
```

(The Hearthstone is soulbound, so it goes to the "will not be traded" slot.)
