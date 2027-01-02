# Squire protocol

How the addon (`Squire/`) and the module (`mod-squire/`) talk. **Any change to a message, its fields or its rules must update this file in the same change.**

Code: `Squire/Version.lua` (`SquireSend`), `Squire/Trade.lua` (`OnMessage`), `Squire/Menu.lua` and `mod-squire/src/mod_squire.cpp` (`Handle`, `SendInventory`, `UseItem`, `SellItem`, `SendNpc`, `RequestBots`, `SendBots`, `SendStrategies`, `SendSpecs`, `ActiveSpec`, `SendQuests`, `Reset`, `CommandBots`).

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

A verb, then space-separated decimal integers. The only text is the command that ends a `cmd` message, the name or title that ends a `bot`, `spec`, `quest`, `active` or `formation` message, and the state and strategy list of a `has` message.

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
| `specs <guid>` | Reply with `specs <guid> <class>` (the class id, `0` if there are no specs to list), a `spec <n> <name>` for each premade spec of the bot's class, `active <name>` for the one sharing the most talent points with the bot (omitted if none shares any), and `specs end`. No `spec` messages if the player may not command the bot. The addon picks one with `cmd <guid> 0 talents spec <name>`. |
| `quests <guid>` | Reply with `quests <guid>`, a `quest <id> <shareable> <title>` for each quest in the bot's log (`shareable` is `1` or `0`), and `quests end`. No `quest` messages if the player may not command the bot. The addon then sends `cmd <guid> 0 drop <id>` or `share <id>`. |
| `reset <guid>` | What `reset botAI` does: delete the bot's saved settings and restore its default strategies. |
| `add <guid>` | Same as `.playerbots bot add`; playerbots checks that the player may add the character. |
| `remove <guid>` | Same as `.playerbots bot remove`; only bots the player added. `0` means every added bot in the player's group. |

`guid` `0` in the `cmd` and `reset` rows means every bot in the group and is ignored unless the player leads it. Each bot needs `PLAYERBOT_SECURITY_ALLOW_ALL`. Invalid requests are dropped.

The module does not know which commands exist: `cmd` grants nothing a whisper would not, and playerbots applies its own rules to it. Which commands each menu entry sends, and their arguments, are the addon's (`Squire/Menu.lua`), so adding or changing one needs no module or protocol change. The bot answers a command in chat as it normally would.

The roster reply is `bots`, then `bot <guid> <flags> <name>` per character, then `focus <guid> <target>` for each focus heal target of each commandable bot of the group (both low GUIDs), then the [state](#state) of each commandable bot, then `bots end`. `flags` is the sum of `1` (the player may command it: a group member, or a bot they added), `2` (added by the player), `4` (tank), `8` (healer) and `16` (has focus heal targets), taken from the bot's active strategies, plus `32` times the number of its talent tree (1 to 3, in the client's order), plus `128` (saves mana, a combat strategy); only a commandable bot has them. `0` is an offline character on the player's account, listed only if playerbots allows account bots.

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

### State

For each commandable bot in the roster that is online:

| Message | Meaning |
|---------|---------|
| `has <guid> <co\|nc> <list>` | Its active combat or non-combat strategies, as `,name,name,`. A long list is split over several messages, each in that form. |
| `formation <guid> <name>` | Its formation, by playerbots name. |

The addon reads from these which menu entries to check.

### Spacing

A bot orders commands it receives together as it likes. The module therefore hands each bot its `cmd` commands in the order received, at least 100 ms apart: the first at once if the bot has had none for 100 ms, the rest queued. Permission is checked again when a queued one runs. Other messages are not delayed.

An immediate `cmd` skips the queue and does not delay later ones. The bot still runs it on its next AI update, and keeps only one pending command of each name: of two `co` commands sent together, the first is lost. The addon uses it only for strategy changes, at most one `co`, one `nc` and one `de` per bot at a time, each a comma-separated list such as `co +tank,-offheal`.

`reset` is not a chat command: it takes effect at once, before any `cmd` sent after it, and the bot does not answer it in chat.

## Bot bags

These work outside a trade, on a bot the player may command, named by `guid`. `bag` and `slot` are [numbered](#numbering) as below.

| Payload | Effect |
|---------|--------|
| `sort <guid>` | Merge the bot's partial stacks and order the items in its backpack and ordinary bags by type, quality and name. Quivers and other special bags are left alone. It can be sent at any time: nothing is moved while the bot has an item in a trade slot. Sorted or not, the module then sends the bags, as an [inventory reply](#trade-module-to-addon), if the player is watching that bot or trading with it. The addon sends it just before `watch` when "Bags" is picked, and each time a trade partner's bags appear. |
| `watch <guid>` | Show the player that bot's bags: reply at once with an [inventory reply](#trade-module-to-addon), then send it again, checked once a second, whenever they have changed. Replaces any earlier watch. `watch 0` ends it. |
| `use <guid> <bag> <slot> <itemId>` | What a right click does in one's own bags: ammo is set, equippable items (bags included) are equipped, containers and gifts are opened, anything else gets `u <item>` as a playerbots command. |
| `sell <guid> <bag> <slot> <itemId>` | Sell that stack to the player's target, which must be a vendor the bot is in reach of. |

`use` and `sell` do nothing if the slot no longer holds `itemId` or the bot is trading. Neither is acknowledged: half a second later the module sends the bags, changed or not, and the addon colors its greyed items again. A bot slower than that shows its change with a later check.

A watch also ends with a `version` message, or when the player or the bot logs out.

The addon sends `watch` when the bot menu's "Bags" is picked, and `watch 0` when the player's own bags close or a trade starts. After a trade it watches the partner if the player's own bags are open. It sends `sell` instead of `use` while the merchant window is open. A snapshot is ignored unless its `bags <guid>` names the bot being viewed, or in a trade the partner.

## mod-dungeon-clear

Optional. The addon talks to [mod-dungeon-clear](https://github.com/jrad7/mod-dungeon-clear) itself, over that module's own addon messages (prefix `DC`); mod-squire is not involved and the Squire protocol version does not cover them. The module checks who may command its tank.

The addon sends `CMD<TAB>command` on `RAID` in a raid and `PARTY` otherwise, only in a dungeon or raid:

| Command | Effect |
|---------|--------|
| `status<TAB>addon` | The tank leading the clear sends `STATUS`. |
| `bosses<TAB>addon` | It sends `BOSS_START`, a `BOSS` per row, `BOSS_END`. |
| `on`, `off`, `skip` | Start, stop, leave out the next boss or event. |
| `pause<TAB>pause`, `pause<TAB>resume` | Hold, carry on. |
| `go<TAB>entry` | Head for that boss. |
| `pull<TAB>off\|on\|dynamic` | Pull mode: Leeroy, Advanced, Dynamic. |

`addon` keeps the reply free of the chat lines meant for the module's companion addon. The addon follows every command but the first two with `status`.

What it reads, sent by the tank (`ERROR` by the player), fields separated by tabs:

| Message | Fields used |
|---------|-------------|
| `STATUS enabled entry boss stall skipped state detail pull decision` | `enabled` (`1` or `0`), `boss` (the next one, or `None`), `state` (`paused` or anything else), `pull` (`0` to `2`, in the order above). |
| `BOSS entry order name status ...` | `status` is `alive`, `dead`, `skipped` or `missing`. Rows named `Event: ...` or `Objective: ...` are left out. |
| `ERROR text` | Printed to chat. |

The addon asks for `status` when the roster arrives with a tank in it, and asks for both when that tank's menu opens. The module also sends them on its own as the run changes. Without any `STATUS`, nothing is offered.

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
| `item <bag> <slot>` | Toggle that item in the trade, see below. If nothing moves, an empty slot included, reply with the bot's inventory. |
| `gold <copper>` | Set the gold the bot offers. Ignored if `0` or more than the bot has. |

`item` acts on exactly the clicked slot, without a playerbots command:

- **Item already offered:** its trade slot is cleared.
- **Tradeable item:** placed in the first free trade slot. Nothing moves if all six are taken.
- **Bound item:** placed in the "will not be traded" slot, replacing what is there.

`gold` sets the bot's offered gold directly, replacing any earlier amount, without a playerbots command.

## Trade: module to addon

One inventory reply is a sequence, in this order:

0. `bags <guid>`, once: whose inventory follows.
0. `clock <ms>`, once: the server's time in milliseconds since 1970.
1. `money <copper>`, once. Starts a new snapshot.
2. For each bag the bot has, in ascending `bag` order:
   1. `bag <bag> <size> <bagItemId>`
   2. `item ...`, once per occupied slot of that bag, followed by `cd ...` if its use is on cooldown
3. `end`, once. The snapshot is complete.

| Message | Fields |
|---------|--------|
| `bags <guid>` | The bot's low GUID. |
| `money <copper>` | The bot's total money, not the amount offered. |
| `bag <bag> <size> <bagItemId>` | `bagItemId` is `0` for the backpack. |
| `item <bag> <slot> <itemId> <count> <enchantId> <gem1> <gem2> <gem3> <randomPropertyId> <suffixFactor> <offered> <openable> <bound>` | `gem1` to `gem3` are the socket enchantment ids, `0` if empty. `randomPropertyId` can be negative. `offered` is `1` if the item is in the trade, else `0`. `openable` is `1` if a right click opens it (a container with loot, or a wrapped gift), else `0`; clams open by a spell, so the addon lists those itself. `bound` is `1` if the item is soulbound, else `0`. |
| `done <bag> <slot>` | What was asked of the item in that slot has happened: a `use` or `sell` (within 12 seconds the item left the slot, became another item as a gift does, lost count, went on cooldown or was set as ammo), or an `item` that moved into or out of the trade. The addon plays the click's sound then, so nothing is heard for what did not happen. |
| `fail <reason> [<number>]` | A `use` or `sell` was refused; the bags still follow. Reasons: `gone` (the slot no longer holds that item), `dead`, `vendor` (the player's target is no vendor the bot can reach), `unsellable`, `combat`, `moving`, `cooldown`, `locked`, `level <required>`, `equip <InventoryResult>`. The addon words them and shows them as an error. |
| `cd <bag> <slot> <end> <duration>` | The cooldown ends at `end`, on the `clock` scale, and lasts `duration` milliseconds in all. An ending that has not moved is sent unchanged, so a running cooldown does not count as a change to the bags. |
| `end` | |

Empty slots are not sent. The addon builds tooltips from `item:<itemId>:<enchantId>:<gem1>:<gem2>:<gem3>:0:<randomPropertyId>:<suffixFactor>`. For a `bound` item the addon replaces the tooltip's "Binds when ..." line with "Soulbound".

The addon applies a snapshot only when `end` arrives. A new `money` discards an unfinished one, and `bag`, `item` and `end` without a preceding `money` are ignored. It listens only between `TRADE_SHOW` and `TRADE_CLOSED`, or while [a bot's bags](#bot-bags) are open.

## When the addon asks

| Client event | Action |
|--------------|--------|
| `TRADE_SHOW` | Send `sort` on the next frame if the bags are appearing, else `inv`. |
| The player's bags open during a trade | Send `sort`. |
| Right-click on a bot's item | Send `item`. |
| `TRADE_TARGET_ITEM_CHANGED` | Send `inv` on the next frame, once however many changes that frame had. This is how the result of `item` shows up. |
| `TRADE_CLOSED` | With the player's bags open, keep showing the partner's and [`watch`](#bot-bags) it. Otherwise discard the snapshot. |

The module sends nothing unprompted except a watched bot's changed [bags](#bot-bags). It does not check whether bags are open; showing them is the addon's job.

## Example

One session using every message. The player (GUID 1) leads a group with two bots they added, Tanky (2, a protection paladin) and Mender (3, a holy priest), and has an offline character, Alt (4). Strategy lists are shortened, and `--` starts a comment.

```
-- Login
addon  -> version
module -> version 1012

-- Roster
addon  -> bots
module -> bots
module -> bot 2 71 Tanky             (1 command + 2 added + 4 tank + 32 * tree 2)
module -> bot 3 219 Mender           (1 + 2 + 8 healer + 16 focus + 32 * tree 2 + 128 saves mana)
module -> bot 4 0 Alt
module -> focus 3 2                  (Mender heals only Tanky)
module -> has 2 co ,tank,tank assist,barmor,
module -> has 2 nc ,follow,food,bkings,barmor,
module -> formation 2 near
module -> has 3 co ,heal,save mana,focus heal targets,
module -> has 3 nc ,follow,food,save mana,
module -> formation 3 chaos
module -> bots end

-- Commands: queued (0), immediate (1), and to every bot (guid 0)
addon  -> cmd 2 0 formation arrow
addon  -> cmd 2 1 nc +bmight
addon  -> cmd 0 0 stay

-- The target is a vendor who repairs, takes Tanky's quest and has one for Mender
addon  -> npc
module -> npc
module -> npc 2 13                   (1 turn-in + 4 vendor + 8 repair)
module -> npc 3 14                   (2 accept + 4 vendor + 8 repair)
module -> npc end

-- Specialization menu
addon  -> specs 3
module -> specs 3 5                  (class 5, priest)
module -> spec 1 disc pve
module -> spec 2 holy pve
module -> spec 3 shadow pve
module -> active holy pve
module -> specs end
addon  -> cmd 3 0 talents spec disc pve

-- Quests menu
addon  -> quests 2
module -> quests 2
module -> quest 783 0 A Threat Within
module -> quest 5261 1 Eagan Peltskinner
module -> quests end
addon  -> cmd 2 0 share 5261
addon  -> cmd 2 0 drop 783

-- Recommended settings: reset, read the roles again, then apply (roster and commands shortened)
addon  -> reset 2
addon  -> bots
module -> bots
module -> ...
module -> bots end
addon  -> cmd 2 1 co +avoid aoe,+potions,+racials,+tank assist

-- Dismiss and add: no reply, the next roster shows the result
addon  -> remove 3
addon  -> add 4
addon  -> remove 0                   (every added bot in the group)

-- Tanky's bags: the Hearthstone is used, then something sold at a vendor
addon  -> sort 2
addon  -> watch 2
module -> bags 2
module -> clock 1800000000000
module -> money 157579
module -> bag 0 16 0
module -> item 0 1 6948 1 0 0 0 0 0 0 0 0 1
module -> cd 0 1 1800000600000 1800000   (10 of its 30 minutes left)
module -> end
addon  -> use 2 0 1 6948
module -> bags 2                     (half a second later; the same messages follow)
addon  -> sell 2 0 2 2589
module -> bags 2
addon  -> watch 0

-- Trade with Tanky, who has 15g 75s 79c and a Hearthstone
addon  -> inv
module -> bags 2
module -> clock 1800000000000
module -> money 157579
module -> bag 0 16 0
module -> item 0 1 6948 1 0 0 0 0 0 0 0 0 1
module -> end
addon  -> item 0 1
addon  -> inv                        (after TRADE_TARGET_ITEM_CHANGED)
module -> bags 2
module -> clock 1800000000000
module -> money 157579
module -> bag 0 16 0
module -> item 0 1 6948 1 0 0 0 0 0 0 1 0 1
module -> end                        (soulbound, so in the "will not be traded" slot)
addon  -> gold 10000                 (Tanky offers 1g)
```
