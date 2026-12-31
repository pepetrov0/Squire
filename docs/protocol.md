# Squire protocol

How the addon (`Squire/`) and the module (`mod-squire/`) talk. **Any change to a message, its fields or its rules must update this file in the same change.**

Code: `Squire/Trade.lua` (`Send`, `OnMessage`) and `mod-squire/src/mod_squire.cpp` (`Handle`, `SendInventory`).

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

A verb, then space-separated decimal integers. No message carries names, links or free text.

## Which bot

No message names a bot. The module always means **the player's current trade partner**. A request is dropped without a reply unless:

1. the player is in a trade,
2. the partner is a playerbot, and
3. playerbots security grants the player `PLAYERBOT_SECURITY_ALLOW_ALL` on it.

Invalid or out-of-range requests are also dropped silently. There are no error messages.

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
