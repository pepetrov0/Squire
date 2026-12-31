# Squire protocol

How the addon (`Squire/`) and the module (`mod-squire/`) talk. **Any change to a message, its fields or its rules must update this file in the same change.**

Code: `Squire/Trade.lua` (`Send`, `OnMessage`), `Squire/Menu.lua` and `mod-squire/src/mod_squire.cpp` (`Handle`, `SendInventory`, `RequestBots`, `SendBots`, `Commands`).

## Transport

Addon messages only, never visible chat. The prefix is `SQUIRE`. A message travels as `SQUIRE<TAB>payload`.

| Direction | How |
|-----------|-----|
| Addon to module | `SendAddonMessage("SQUIRE", payload, "WHISPER", <own name>)`. The player whispers themselves. |
| Module to addon | A `CHAT_MSG_WHISPER` packet in `LANG_ADDON`, from the player to the player. The client raises `CHAT_MSG_ADDON`. |

- The module consumes every `SQUIRE` self-whisper, so it is never delivered as chat.
- The addon ignores messages whose prefix is not `SQUIRE` or whose sender is not the player.
- A message must fit in 255 bytes, prefix included.
- There is no version number or handshake. Deploy addon and module together.

## Payload format

A verb, then space-separated decimal integers. The only text is the name that ends a `bot` or `spec` message.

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
| `<command> <guid>` | Give that bot a playerbots command, as if whispered. See the table below. |
| `formation <guid> <n>`, `disperse <guid> <n>`, `chat <guid> <n>` | The same with choice `n`, counting from 1. |
| `range <guid> <type> <yards>` | `range <name> <yards>`; `type` 1 to 4 is spell, heal, shoot, flee. `yards` up to 100, `0` is the default. |
| `waitattack <guid> <seconds>` | `wait for attack time <seconds>` (up to 99), then `co +wait for attack`, or `co -wait for attack` for `0`. |
| `focus <guid> <target>` | `focus heal +<name>`, which adds that group member to the bot's focus targets, or `focus heal clear` for `0`. |
| `specs <guid>` | Reply with `specs <guid>`, a `spec <n> <name>` for each premade spec of the bot's class, and `specs end`. No `spec` messages if the player may not command the bot. |
| `spec <guid> <n>` | `talents spec <name>` of that spec. |
| `add <guid>` | Same as `.playerbots bot add`; playerbots checks that the player may add the character. |
| `remove <guid>` | Same as `.playerbots bot remove`; only bots the player added. `0` means every added bot in the player's group. |

`guid` `0` in the command rows means every bot in the group and is ignored unless the player leads it. Each bot needs `PLAYERBOT_SECURITY_ALLOW_ALL`. Invalid numbers are dropped.

Choices: `formation` chaos, near, queue, circle, line, shield, arrow, melee, far; `disperse` enable, disable, increase, decrease; `chat` whisper, party, guild, raid.

Commands without an argument, where the playerbots command differs from the verb: `tankattack` (tank attack), `maxdps` (max dps), `accept` (accept *), `sellgray` (s gray), `sellvendor` (s vendor), `upgrade` (equip upgrade), `giveleader` (give leader). The others are sent as named: `follow`, `stay`, `flee`, `runaway`, `summon`, `attack`, `pull`, `grind`, `home`, `talk`, `repair`, `maintenance`, `release`, `revive`, `eat`, `drink`, `wipe`, `ready`, `rebuff`, `invite`, `leave`.

The bot answers a command in chat as it normally would.

The roster reply is `bots`, then `bot <guid> <flags> <name>` per character, then `bots end`. `flags` is the sum of `1` (the player may command it: a group member, or a bot they added) and `2` (added by the player). `0` is an offline character on the player's account, listed only if playerbots allows account bots.

The addon asks a second after `PLAYER_ENTERING_WORLD`, `PARTY_MEMBERS_CHANGED` or `RAID_ROSTER_UPDATE`, and when a player's unit menu opens, so a menu shows the last reply. It listens from a `bots` or `specs` request until the reply ends, so both are always answered, with an empty list if need be. The roster reply may arrive after the reply to a later request.

## Numbering

| Name | Meaning |
|------|---------|
| `bag` | `0` backpack, `1` to `4` equipped bags (client numbering) |
| `slot` | `1` to the bag's size |

The keyring and bank are not covered. Money is always in copper.

## Addon to module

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

## Module to addon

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

The module never sends anything unprompted. It does not check whether bags are open; showing them is the addon's job.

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
