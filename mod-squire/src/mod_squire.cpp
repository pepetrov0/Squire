#include "AiFactory.h"
#include "AiObjectContext.h"
#include "Bag.h"
#include "Chat.h"
#include "Creature.h"
#include "DBCStores.h"
#include "DatabaseEnv.h"
#include "EventProcessor.h"
#include "Formations.h"
#include "GameTime.h"
#include "Group.h"
#include "ItemPackets.h"
#include "ObjectAccessor.h"
#include "ObjectMgr.h"
#include "Player.h"
#include "PlayerbotAI.h"
#include "PlayerbotAIConfig.h"
#include "PlayerbotMgr.h"
#include "PlayerbotRepository.h"
#include "ScriptMgr.h"
#include "SpellHistory.h"
#include "SpellInfo.h"
#include "SpellMgr.h"
#include "Strategy.h"
#include "StringFormat.h"
#include "TradeData.h"
#include "WorldSession.h"
#include <list>
#include <map>
#include <sstream>
#include <tuple>
#include <vector>

namespace
{
std::string const PREFIX = "SQUIRE\t";
uint32 const VERSION = 1012; // of the protocol; the addon refuses any other, so bump both together

void Send(Player* player, std::string const& message)
{
    WorldPacket data;
    ChatHandler::BuildChatPacket(data, CHAT_MSG_WHISPER, LANG_ADDON, player, player, PREFIX + message);
    player->SendDirectMessage(&data);
}

// Client numbering: bag 0 is the backpack, 1-4 the equipped bags, slots start at 1.
uint32 BagSize(Player* bot, uint32 bag)
{
    if (bag == 0)
        return INVENTORY_SLOT_ITEM_END - INVENTORY_SLOT_ITEM_START;

    Bag* container = bot->GetBagByPos(INVENTORY_SLOT_BAG_START + bag - 1);
    return container ? container->GetBagSize() : 0;
}

Item* ItemAt(Player* bot, uint32 bag, uint32 slot)
{
    if (bag > 4 || slot < 1 || slot > BagSize(bot, bag))
        return nullptr;

    if (bag == 0)
        return bot->GetItemByPos(INVENTORY_SLOT_BAG_0, INVENTORY_SLOT_ITEM_START + slot - 1);

    return bot->GetItemByPos(INVENTORY_SLOT_BAG_START + bag - 1, slot - 1);
}

int64 EpochMs(SpellHistory::Clock::time_point time)
{
    return std::chrono::duration_cast<std::chrono::milliseconds>(time.time_since_epoch()).count();
}

// When the item's cooldown ends, now or earlier if it has none, and how long it lasts in all.
std::pair<SpellHistory::Clock::time_point, int32> Cooldown(Player* bot, ItemTemplate const* proto)
{
    SpellHistory::Clock::time_point end = GameTime::GetSystemTime();
    int32 duration = 0;
    for (auto const& use : proto->Spells)
    {
        if (use.SpellId <= 0 || use.SpellTrigger != ITEM_SPELLTRIGGER_ON_USE)
            continue;

        SpellInfo const* spellInfo = sSpellMgr->GetSpellInfo(use.SpellId);
        if (!spellInfo)
            continue;

        int32 cooldown = 0, categoryCooldown = 0;
        uint32 category = 0;
        SpellHistory::GetCooldownDurations(spellInfo, proto->ItemId, &cooldown, &category, &categoryCooldown);
        for (auto const& [spell, entry] : bot->GetSpellHistory()->GetSpellCooldowns())
        {
            if (entry.OnHold)
                continue;

            if (spell == uint32(use.SpellId) && entry.CooldownEnd > end)
            {
                end = entry.CooldownEnd;
                duration = cooldown;
            }
            // Items share a category's cooldown, as potions do.
            if (category && entry.ItemId && entry.CategoryId == category && entry.CategoryEnd > end)
            {
                end = entry.CategoryEnd;
                duration = categoryCooldown;
            }
        }
    }

    return { end, duration };
}

// Appends "cd" if the item's use is on cooldown. It names the end, not what remains, so that a running
// cooldown does not make the bags differ from one check to the next.
void AddCooldown(std::vector<std::string>& messages, Player* bot, ItemTemplate const* proto, uint32 bag, uint32 slot)
{
    auto const [end, duration] = Cooldown(bot, proto);
    if (end > GameTime::GetSystemTime())
        messages.push_back(Acore::StringFormat("cd {} {} {} {}", bag, slot, EpochMs(end), std::max(duration, 0)));
}

// The time "cd" ends are measured against. Not part of Inventory, which must not change by itself.
void SendClock(Player* player)
{
    Send(player, "clock " + std::to_string(EpochMs(GameTime::GetSystemTime())));
}

// Whether a right click opens it: a container with loot, or a wrapped gift.
bool Openable(Item* item)
{
    return item->GetTemplate()->HasFlag(ITEM_FLAG_HAS_LOOT) || item->IsWrapped();
}

// The messages of one inventory reply.
std::vector<std::string> Inventory(Player* bot)
{
    std::vector<std::string> messages = {"money " + std::to_string(bot->GetMoney())};
    TradeData* trade = bot->GetTradeData();
    for (uint32 bag = 0; bag <= 4; ++bag)
    {
        uint32 const size = BagSize(bot, bag);
        if (!size)
            continue;

        Bag* container = bag ? bot->GetBagByPos(INVENTORY_SLOT_BAG_START + bag - 1) : nullptr;
        messages.push_back(Acore::StringFormat("bag {} {} {}", bag, size, container ? container->GetEntry() : 0));

        for (uint32 slot = 1; slot <= size; ++slot)
        {
            Item* item = ItemAt(bot, bag, slot);
            if (!item)
                continue;

            messages.push_back(Acore::StringFormat("item {} {} {} {} {} {} {} {} {} {} {} {} {}", bag, slot, item->GetEntry(),
                item->GetCount(), item->GetEnchantmentId(PERM_ENCHANTMENT_SLOT),
                item->GetEnchantmentId(SOCK_ENCHANTMENT_SLOT), item->GetEnchantmentId(SOCK_ENCHANTMENT_SLOT_2),
                item->GetEnchantmentId(SOCK_ENCHANTMENT_SLOT_3), item->GetItemRandomPropertyId(),
                item->GetItemSuffixFactor(), uint32(trade && trade->HasItem(item->GetGUID())),
                uint32(Openable(item)), uint32(item->IsSoulBound())));
            AddCooldown(messages, bot, item->GetTemplate(), bag, slot);
        }
    }
    messages.push_back("end");
    return messages;
}

// Whether the item went into the trade or out of it.
bool ToggleItem(Player* bot, uint32 bag, uint32 slot)
{
    Item* item = ItemAt(bot, bag, slot);
    TradeData* trade = bot->GetTradeData();
    if (!item || !trade)
        return false;

    // Items are placed directly, not with "t": it picks by item id, so it could act on another stack.
    TradeSlots const offered = trade->GetTradeSlotForItem(item->GetGUID());
    if (offered != TRADE_SLOT_INVALID)
    {
        WorldPacket packet(CMSG_CLEAR_TRADE_ITEM, 1);
        packet << uint8(offered);
        bot->GetSession()->HandleClearTradeItemOpcode(packet);
        return true;
    }

    // Same check as the core, which cancels the trade for a bound item in a traded slot.
    uint8 target = TRADE_SLOT_NONTRADED;
    if (item->CanBeTraded(false, true))
    {
        target = 0;
        while (target < TRADE_SLOT_TRADED_COUNT && trade->GetItem(TradeSlots(target)))
            ++target;

        if (target == TRADE_SLOT_TRADED_COUNT)
            return false;
    }

    WorldPacket packet(CMSG_SET_TRADE_ITEM, 3);
    packet << target << uint8(item->GetBagSlot()) << uint8(item->GetSlot());
    bot->GetSession()->HandleSetTradeItemOpcode(packet);
    return trade->GetTradeSlotForItem(item->GetGUID()) != TRADE_SLOT_INVALID;
}

// Sells to the player's target, which is the vendor whose window they have open. The core checks that the
// bot is in reach of it.
void SellItem(Player* player, Player* bot, Item* item)
{
    WorldPacket packet(CMSG_SELL_ITEM);
    packet << player->GetTarget() << item->GetGUID() << uint32(item->GetCount());
    WorldPackets::Item::SellItem sell(std::move(packet));
    sell.Read();
    bot->GetSession()->HandleSellItemOpcode(sell);
}

// Whether any item is in one of the bot's trade slots, the "will not be traded" one included.
bool Offering(Player* bot)
{
    if (TradeData* trade = bot->GetTradeData())
        for (uint8 slot = 0; slot < TRADE_SLOT_COUNT; ++slot)
            if (trade->GetItem(TradeSlots(slot)))
                return true;

    return false;
}

// Merges stacks, then orders the items of the bot's ordinary bags by type, quality and name. Quivers and
// other special bags keep their contents as they are.
void SortBags(PlayerbotAI* botAI)
{
    Player* bot = botAI->GetBot();
    botAI->ConsolidateItems();

    std::vector<std::pair<uint8, uint8>> slots; // in the order they are shown
    for (uint32 bag = 0; bag <= 4; ++bag)
    {
        uint8 const position = bag ? INVENTORY_SLOT_BAG_START + bag - 1 : INVENTORY_SLOT_BAG_0;
        if (bag)
        {
            Bag* container = bot->GetBagByPos(position);
            if (!container || container->GetTemplate()->Class != ITEM_CLASS_CONTAINER ||
                container->GetTemplate()->SubClass != ITEM_SUBCLASS_CONTAINER)
                continue;
        }

        for (uint32 slot = 0; slot < BagSize(bot, bag); ++slot)
            slots.emplace_back(position, bag ? slot : INVENTORY_SLOT_ITEM_START + slot);
    }

    auto const before = [](Item const* a, Item const* b)
    {
        ItemTemplate const* x = a->GetTemplate();
        ItemTemplate const* y = b->GetTemplate();
        // Better quality and bigger stacks come first, so those are swapped between the two sides.
        return std::forward_as_tuple(x->Class, x->SubClass, y->Quality, x->Name1, x->ItemId, b->GetCount()) <
            std::forward_as_tuple(y->Class, y->SubClass, x->Quality, y->Name1, y->ItemId, a->GetCount());
    };

    // The items are looked up afresh each time, as a swap onto a stack of the same item merges them.
    for (std::size_t to = 0; to < slots.size(); ++to)
    {
        Item* best = nullptr;
        for (std::size_t from = to; from < slots.size(); ++from)
            if (Item* item = bot->GetItemByPos(slots[from].first, slots[from].second))
                if (!best || before(item, best))
                    best = item;

        if (!best)
            break;

        uint16 const target = uint16(slots[to].first) << 8 | slots[to].second;
        if (best->GetPos() != target)
            bot->SwapItem(best->GetPos(), target);
    }
}

// The bot's AI if it is a bot the player may fully command, else nullptr.
PlayerbotAI* CommandableAI(Player* player, Player* bot)
{
    PlayerbotAI* botAI = bot ? PlayerbotsMgr::instance().GetPlayerbotAI(bot) : nullptr;
    return botAI && botAI->GetSecurity()->CheckLevelFor(PLAYERBOT_SECURITY_ALLOW_ALL, true, player) ? botAI : nullptr;
}

// The roster flags for what a bot does: 4 tank, 8 healer, 16 favours someone when healing, and 32 times
// its talent tree, counted from 1.
uint32 Roles(PlayerbotAI* botAI)
{
    return (botAI->ContainsStrategy(STRATEGY_TYPE_TANK) ? 4 : 0) |
        (botAI->ContainsStrategy(STRATEGY_TYPE_HEAL) ? 8 : 0) |
        (botAI->HasStrategy("focus heal targets", BOT_STATE_COMBAT) ? 16 : 0) |
        (32 * (AiFactory::GetPlayerSpecTab(botAI->GetBot()) + 1)) |
        (botAI->HasStrategy("save mana", BOT_STATE_COMBAT) ? 128 : 0);
}

// What the NPC can do for the bot: 1 take a turn-in, 2 give a quest, 4 buy, 8 repair, 16 be its home.
uint32 Services(Player* player, Player* bot, Creature* npc)
{
    uint32 services = (npc->IsVendor() ? 4 : 0) | (npc->IsArmorer() ? 8 : 0) | (npc->IsInnkeeper() ? 16 : 0);
    if (!npc->IsQuestGiver())
        return services;

    auto const ends = sObjectMgr->GetCreatureQuestInvolvedRelationBounds(npc->GetEntry());
    for (auto it = ends.first; it != ends.second; ++it)
    {
        QuestStatus const status = bot->GetQuestStatus(it->second);
        // Playerbots may complete the bot's quest from the player's when it talks.
        if (status == QUEST_STATUS_COMPLETE || (sPlayerbotAIConfig.SyncQuestWithPlayer &&
            status == QUEST_STATUS_INCOMPLETE && player->GetQuestStatus(it->second) == QUEST_STATUS_COMPLETE))
        {
            services |= 1;
            break;
        }
    }

    auto const starts = sObjectMgr->GetCreatureQuestRelationBounds(npc->GetEntry());
    for (auto it = starts.first; it != starts.second; ++it)
    {
        Quest const* quest = sObjectMgr->GetQuestTemplate(it->second);
        if (quest && bot->CanTakeQuest(quest, false) && bot->CanAddQuest(quest, false))
        {
            services |= 2;
            break;
        }
    }

    return services;
}

// The bots of the player's group that the player may command.
std::vector<PlayerbotAI*> GroupBots(Player* player)
{
    std::vector<PlayerbotAI*> bots;
    if (Group* group = player->GetGroup())
        for (auto const& member : group->GetMemberSlots())
            if (PlayerbotAI* botAI = CommandableAI(player, ObjectAccessor::FindPlayer(member.guid)))
                bots.push_back(botAI);

    return bots;
}

// What the player's target offers each bot of the group.
void SendNpc(Player* player)
{
    Send(player, "npc");
    Creature* npc = ObjectAccessor::GetCreature(*player, player->GetTarget());
    if (npc && (npc->IsQuestGiver() || npc->IsVendor() || npc->IsArmorer() || npc->IsInnkeeper()))
        for (PlayerbotAI* botAI : GroupBots(player))
        {
            Player* bot = botAI->GetBot();
            if (uint32 const services = Services(player, bot, npc))
                Send(player, Acore::StringFormat("npc {} {}", bot->GetGUID().GetCounter(), services));
        }
    Send(player, "npc end");
}

// A bot's strategies in one state, as ",name,name,", in as many messages as they need.
void SendStrategies(Player* player, uint32 guid, char const* state, std::vector<std::string> const& names)
{
    std::string list = ",";
    for (std::string const& name : names)
    {
        if (list.size() > 1 && list.size() + name.size() > 200) // leaves room for the rest of the 255 bytes
        {
            Send(player, Acore::StringFormat("has {} {} {}", guid, state, list));
            list = ",";
        }
        list += name + ",";
    }
    Send(player, Acore::StringFormat("has {} {} {}", guid, state, list));
}

// The group's bots, the bots the player added, and the offline characters among those queried.
void SendBots(Player* player, QueryResult characters)
{
    std::map<ObjectGuid, std::pair<uint32, std::string>> bots; // flags, name

    for (PlayerbotAI* botAI : GroupBots(player))
        bots[botAI->GetBot()->GetGUID()] = {1 | Roles(botAI), botAI->GetBot()->GetName()};

    if (PlayerbotMgr* mgr = PlayerbotsMgr::instance().GetPlayerbotMgr(player))
        for (auto it = mgr->GetPlayerBotsBegin(); it != mgr->GetPlayerBotsEnd(); ++it)
        {
            auto& entry = bots[it->first];
            PlayerbotAI* botAI = CommandableAI(player, it->second);
            entry.first |= botAI ? 3 | Roles(botAI) : 2;
            entry.second = it->second->GetName();
        }

    if (characters)
        do
        {
            Field* fields = characters->Fetch();
            ObjectGuid const guid = ObjectGuid::Create<HighGuid::Player>(fields[0].Get<uint32>());
            if (!ObjectAccessor::FindConnectedPlayer(guid))
                bots[guid] = {0, fields[1].Get<std::string>()};
        } while (characters->NextRow());

    Send(player, "bots");
    for (auto const& [guid, bot] : bots)
        Send(player, Acore::StringFormat("bot {} {} {}", guid.GetCounter(), bot.first, bot.second));
    for (PlayerbotAI* botAI : GroupBots(player))
        if (botAI->HasStrategy("focus heal targets", BOT_STATE_COMBAT))
            for (ObjectGuid const& target :
                botAI->GetAiObjectContext()->GetValue<std::list<ObjectGuid>>("focus heal targets")->Get())
                Send(player, Acore::StringFormat("focus {} {}", botAI->GetBot()->GetGUID().GetCounter(),
                    target.GetCounter()));
    for (auto const& [guid, bot] : bots)
        if (bot.first & 1)
            if (PlayerbotAI* botAI = CommandableAI(player, ObjectAccessor::FindPlayer(guid)))
            {
                SendStrategies(player, guid.GetCounter(), "co", botAI->GetStrategies(BOT_STATE_COMBAT));
                SendStrategies(player, guid.GetCounter(), "nc", botAI->GetStrategies(BOT_STATE_NON_COMBAT));
                Send(player, Acore::StringFormat("formation {} {}", guid.GetCounter(),
                    botAI->GetAiObjectContext()->GetValue<Formation*>("formation")->Get()->getName()));
            }
    Send(player, "bots end");
}

// The addon asks often, so the account's characters are queried without blocking the server.
void RequestBots(Player* player)
{
    if (!sPlayerbotAIConfig.Enabled || !sPlayerbotAIConfig.AllowAccountBots)
    {
        SendBots(player, nullptr);
        return;
    }

    // The session owns the callback, so it cannot outlive it. The player can.
    WorldSession* session = player->GetSession();
    session->GetQueryProcessor().AddCallback(
        CharacterDatabase.AsyncQuery(Acore::StringFormat("SELECT guid, name FROM characters WHERE account = {}",
            session->GetAccountId()))
        .WithCallback([session](QueryResult characters)
        {
            if (Player* current = session->GetPlayer())
                SendBots(current, characters);
        }));
}

// Queued as if the player had whispered it, so playerbots applies its own rules.
void Command(Player* player, Player* bot, std::string const& command)
{
    if (PlayerbotAI* botAI = CommandableAI(player, bot))
        botAI->HandleCommand(CHAT_MSG_WHISPER, sPlayerbotAIConfig.CommandPrefix + command, player);
}

// The bot guid names, or for 0 every commandable bot of the group the player leads.
std::vector<PlayerbotAI*> Bots(Player* player, uint32 guid)
{
    if (guid)
    {
        if (PlayerbotAI* botAI = CommandableAI(player, ObjectAccessor::FindPlayerByLowGUID(guid)))
            return {botAI};
    }
    else if (Group* group = player->GetGroup(); group && group->IsLeader(player->GetGUID()))
        return GroupBots(player);

    return {};
}

// The premade spec sharing the most talent points with the bot's, or -1 without any.
int32 ActiveSpec(Player* bot, uint32 count)
{
    std::map<std::tuple<uint32, uint32, uint32>, uint32> ranks; // by tree, row and column
    for (auto const& [spell, talent] : bot->GetTalentMap())
    {
        if (!bot->HasTalent(spell, bot->GetActiveSpec()))
            continue;

        TalentSpellPos const* pos = GetTalentSpellPos(spell);
        TalentEntry const* info = pos ? sTalentStore.LookupEntry(pos->talent_id) : nullptr;
        TalentTabEntry const* tab = info ? sTalentTabStore.LookupEntry(info->TalentTab) : nullptr;
        if (tab)
        {
            uint32& rank = ranks[{tab->tabpage, info->Row, info->Col}];
            rank = std::max<uint32>(rank, pos->rank + 1);
        }
    }

    int32 best = -1;
    uint32 most = 0;
    for (uint32 spec = 0; spec < count; ++spec)
    {
        uint32 points = 0;
        for (auto const& talent : sPlayerbotAIConfig.ParsedSpecLinkOrder[bot->getClass()][spec][80])
            if (auto const it = ranks.find({talent[0], talent[1], talent[2]}); it != ranks.end())
                points += std::min(it->second, talent[3]);

        if (points > most)
        {
            best = spec;
            most = points;
        }
    }

    return best;
}

// The premade talent specs of the bot's class, numbered from 1.
void SendSpecs(Player* player, uint32 guid)
{
    // A bot that cannot be commanded has no specs, so "specs" still gets its reply. No specs means no
    // class either: it is not this player's to ask about.
    Player* bot = ObjectAccessor::FindPlayerByLowGUID(guid);
    uint32 count = 0;
    if (CommandableAI(player, bot))
        while (count < MAX_SPECNO && !sPlayerbotAIConfig.PremadeSpecName[bot->getClass()][count].empty())
            ++count;

    Send(player, Acore::StringFormat("specs {} {}", guid, count ? uint32(bot->getClass()) : 0));
    for (uint32 i = 0; i < count; ++i)
        Send(player, Acore::StringFormat("spec {} {}", i + 1, sPlayerbotAIConfig.PremadeSpecName[bot->getClass()][i]));
    if (int32 const active = count ? ActiveSpec(bot, count) : -1; active >= 0)
        Send(player, "active " + sPlayerbotAIConfig.PremadeSpecName[bot->getClass()][active]);
    Send(player, "specs end");
}

// The bot's quest log. A bot that cannot be commanded has none to show.
void SendQuests(Player* player, uint32 guid)
{
    Player* bot = ObjectAccessor::FindPlayerByLowGUID(guid);
    Send(player, Acore::StringFormat("quests {}", guid));
    if (CommandableAI(player, bot))
        for (uint8 slot = 0; slot < MAX_QUEST_LOG_SIZE; ++slot)
            if (Quest const* quest = sObjectMgr->GetQuestTemplate(bot->GetQuestSlotQuestId(slot)))
                Send(player, Acore::StringFormat("quest {} {} {}", quest->GetQuestId(),
                    quest->HasFlag(QUEST_FLAGS_SHARABLE) ? 1 : 0, quest->GetTitle()));
    Send(player, "quests end");
}

// What "reset botAI" does, but at once and without a reply in chat.
void Reset(Player* player, uint32 guid)
{
    for (PlayerbotAI* botAI : Bots(player, guid))
    {
        PlayerbotRepository::instance().Reset(botAI);
        botAI->ResetStrategies(false);
    }
}

EventProcessor delayed; // run on the world thread, where chat is handled too

// A use or a sale the player has not yet been told went through.
struct Action
{
    uint32 bag, slot;
    ObjectGuid item;
    uint32 entry, count;
    bool use;
    SpellHistory::Clock::time_point expires;
};

// The bot bags each player's addon is showing: whose, and the messages last sent for them.
struct Watch
{
    ObjectGuid bot;
    std::vector<std::string> sent;
    std::vector<Action> actions;
};
std::map<ObjectGuid, Watch> watches; // by player
Milliseconds const WATCH_INTERVAL(1000);

// Whether the bot shows that the action happened: the item left its slot, became another (an unwrapped gift) or
// was used up in part, or, used, is now on cooldown or is the bot's ammo.
bool Happened(Player* bot, Action const& action)
{
    Item* item = ItemAt(bot, action.bag, action.slot);
    return !item || item->GetGUID() != action.item || item->GetEntry() != action.entry ||
        item->GetCount() != action.count ||
        (action.use && (Cooldown(bot, item->GetTemplate()).first > GameTime::GetSystemTime() ||
            (item->GetTemplate()->InventoryType == INVTYPE_AMMO &&
                bot->GetUInt32Value(PLAYER_AMMO_ID) == item->GetEntry())));
}

// Says "done" for each action that has happened, and forgets those that took too long to.
void SendDone(Player* player, Player* bot, std::vector<Action>& actions)
{
    for (auto it = actions.begin(); it != actions.end();)
    {
        bool const expired = it->expires < GameTime::GetSystemTime();
        bool const happened = !expired && Happened(bot, *it);
        if (happened)
            Send(player, Acore::StringFormat("done {} {}", it->bag, it->slot));

        if (happened || expired)
            it = actions.erase(it);
        else
            ++it;
    }
}

// The player's watch on this bot, or nullptr.
Watch* Watching(Player* player, Player* bot)
{
    auto const watch = watches.find(player->GetGUID());
    return watch != watches.end() && watch->second.bot == bot->GetGUID() ? &watch->second : nullptr;
}

void SendInventory(Player* player, Player* bot, std::vector<std::string> messages)
{
    Send(player, "bags " + std::to_string(bot->GetGUID().GetCounter()));
    SendClock(player);
    for (std::string const& message : messages)
        Send(player, message);

    if (Watch* watch = Watching(player, bot))
    {
        SendDone(player, bot, watch->actions);
        watch->sent = std::move(messages);
    }
}

// Sends the watched bags that have changed. No core hook covers every change to a bag, so they are compared.
void UpdateWatches()
{
    for (auto it = watches.begin(); it != watches.end();)
    {
        // Connected, not in the world: a loading screen must not end the watch.
        Player* player = ObjectAccessor::FindConnectedPlayer(it->first);
        Player* bot = ObjectAccessor::FindConnectedPlayer(it->second.bot);
        if (!player || !bot)
        {
            it = watches.erase(it);
            continue;
        }

        if (player->IsInWorld() && bot->IsInWorld() && CommandableAI(player, bot))
        {
            std::vector<std::string> messages = Inventory(bot);
            if (messages != it->second.sent)
                SendInventory(player, bot, std::move(messages));
        }
        ++it;
    }
}

// A few ticks, for the bot to have done what a use or sale asked of it.
Milliseconds const ACTION_TIME(500);

// Sent whether or not anything changed: the addon greys the item until then.
void SendInventoryLater(ObjectGuid from, ObjectGuid to)
{
    delayed.AddEventAtOffset([from, to]
    {
        Player* player = ObjectAccessor::FindPlayer(from);
        Player* bot = ObjectAccessor::FindPlayer(to);
        if (player && CommandableAI(player, bot))
            SendInventory(player, bot, Inventory(bot));
    }, ACTION_TIME);
}

// A bot orders commands it receives together as it likes, so they are handed to it this far apart.
Milliseconds const SPACING(100);
std::map<ObjectGuid, Milliseconds> nextCommand; // when each bot may be handed another

void Queue(Player* player, Player* bot, std::string const& command)
{
    Milliseconds const now = GameTime::GetGameTimeMS();
    Milliseconds& next = nextCommand[bot->GetGUID()];
    Milliseconds const wait = next > now ? next - now : Milliseconds(0);
    next = now + wait + SPACING;

    if (wait == Milliseconds(0))
    {
        Command(player, bot, command);
        return;
    }

    // Either may log out or lose permission while it waits, so both are looked up again.
    delayed.AddEventAtOffset([from = player->GetGUID(), to = bot->GetGUID(), command]
    {
        if (Player* sender = ObjectAccessor::FindPlayer(from))
            Command(sender, ObjectAccessor::FindPlayer(to), command);
    }, wait);
}

// guid 0 means every bot in the group, which only its leader may ask for. An immediate command is not
// spaced.
void CommandBots(Player* player, uint32 guid, bool immediate, std::string const& command)
{
    for (PlayerbotAI* botAI : Bots(player, guid))
        if (immediate)
            Command(player, botAI->GetBot(), command);
        else
            Queue(player, botAI->GetBot(), command);
}

// Why the bot would not sell the item to the player's target, or nothing. The client is only told of its own
// failures, so these are found out beforehand.
std::string SellRefusal(Player* player, Player* bot, Item* item)
{
    if (!bot->IsAlive())
        return "dead";

    Creature* vendor = bot->GetNPCIfCanInteractWith(player->GetTarget(), UNIT_NPC_FLAG_VENDOR);
    if (!vendor)
        return "vendor";

    if (!item->GetTemplate()->SellPrice || item->IsNotEmptyBag() || item->IsRefundable() ||
        vendor->HasFlagsExtra(CREATURE_FLAG_EXTRA_NO_SELL_VENDOR))
        return "unsellable";

    return "";
}

// The same for using it.
std::string UseRefusal(Player* bot, Item* item)
{
    ItemTemplate const* proto = item->GetTemplate();
    if (!bot->IsAlive())
        return "dead";

    if (proto->RequiredLevel > bot->GetLevel())
        return "level " + std::to_string(proto->RequiredLevel);

    InventoryResult result = EQUIP_ERR_OK;
    uint16 dest = 0;
    if (proto->InventoryType == INVTYPE_AMMO)
        result = bot->CanUseAmmo(proto->ItemId);
    else if (proto->InventoryType != INVTYPE_NON_EQUIP)
        result = bot->CanEquipItem(NULL_SLOT, dest, item, !item->IsBag());
    else if (Openable(item))
    {
        if (proto->LockID && item->IsLocked())
            return "locked";
    }
    else
    {
        result = bot->CanUseItem(item);
        if (result == EQUIP_ERR_OK && Cooldown(bot, proto).first > GameTime::GetSystemTime())
            return "cooldown";

        // Food and drink are what standing up ends. Playerbots gives up on them in a fight or on the move.
        for (auto const& use : proto->Spells)
        {
            SpellInfo const* spell = use.SpellId > 0 ? sSpellMgr->GetSpellInfo(use.SpellId) : nullptr;
            if (spell && (spell->AuraInterruptFlags & AURA_INTERRUPT_FLAG_NOT_SEATED))
            {
                if (bot->IsInCombat())
                    return "combat";
                if (bot->isMoving())
                    return "moving";
            }
        }
    }

    return result == EQUIP_ERR_OK ? "" : "equip " + std::to_string(result);
}

// What a right click does to an item in one's own bags: equip it, open it or use it.
void UseItem(Player* player, Player* bot, Item* item)
{
    ItemTemplate const* proto = item->GetTemplate();
    if (proto->InventoryType == INVTYPE_AMMO)
        bot->SetAmmo(proto->ItemId);
    else if (proto->InventoryType != INVTYPE_NON_EQUIP)
    {
        WorldPacket packet(CMSG_AUTOEQUIP_ITEM, 2);
        packet << uint8(item->GetBagSlot()) << uint8(item->GetSlot());
        WorldPackets::Item::AutoEquipItem equip(std::move(packet));
        equip.Read();
        bot->GetSession()->HandleAutoEquipItemOpcode(equip);
    }
    else if (Openable(item))
    {
        // Playerbots takes the loot when the window opens.
        WorldPacket packet(CMSG_OPEN_ITEM, 2);
        packet << uint8(item->GetBagSlot()) << uint8(item->GetSlot());
        bot->GetSession()->HandleOpenItemOpcode(packet);
    }
    else
        // Playerbots knows how to eat, drink, pick targets and accept quests. It goes by item id only.
        Command(player, bot, Acore::StringFormat("u |Hitem:{}:0|h", proto->ItemId));
}

void Handle(Player* player, std::string const& request)
{
    std::istringstream in(request);
    std::string verb;
    in >> verb;

    if (verb == "version")
    {
        watches.erase(player->GetGUID()); // a fresh addon shows no bags
        Send(player, "version " + std::to_string(VERSION));
        return;
    }

    if (verb == "cmd")
    {
        uint32 guid = 0, immediate = 0;
        std::string command;
        if (in >> guid >> immediate >> std::ws && immediate <= 1 && std::getline(in, command))
            CommandBots(player, guid, immediate, command);
        return;
    }

    if (verb == "specs")
    {
        uint32 guid = 0;
        if (in >> guid)
            SendSpecs(player, guid);
        return;
    }

    if (verb == "quests")
    {
        uint32 guid = 0;
        if (in >> guid)
            SendQuests(player, guid);
        return;
    }

    if (verb == "reset")
    {
        uint32 guid = 0;
        if (in >> guid)
            Reset(player, guid);
        return;
    }

    if (verb == "bots")
    {
        RequestBots(player);
        return;
    }

    if (verb == "npc")
    {
        SendNpc(player);
        return;
    }

    if (verb == "add" || verb == "remove")
    {
        PlayerbotMgr* mgr = PlayerbotsMgr::instance().GetPlayerbotMgr(player);
        uint32 guid = 0;
        if (!sPlayerbotAIConfig.Enabled || !mgr || !(in >> guid))
            return;

        if (guid)
            // Playerbots checks that the player may add or remove this character.
            mgr->ProcessBotCommand(verb, ObjectGuid::Create<HighGuid::Player>(guid), player->GetGUID(),
                player->CanBeGameMaster(), player->GetSession()->GetAccountId(), player->GetGuildId());
        else if (verb == "remove")
        {
            char args[] = "remove *"; // every bot of the player's in the group; it is tokenised in place
            mgr->HandlePlayerbotCommand(args, player);
        }
        return;
    }

    if (verb == "sort")
    {
        uint32 guid = 0;
        if (!(in >> guid))
            return;

        Player* bot = ObjectAccessor::FindPlayerByLowGUID(guid);
        PlayerbotAI* botAI = CommandableAI(player, bot);
        if (!botAI)
            return;

        Watch* watch = Watching(player, bot);
        // Moving or merging an offered item would change the offer.
        if (!Offering(bot))
        {
            // Sorting moves items, which would look like their actions happening.
            if (watch)
                watch->actions.clear();
            SortBags(botAI);
        }

        // Sorted or not, whoever is looking at the bags gets them.
        if (watch || player->GetTrader() == bot)
            SendInventory(player, bot, Inventory(bot));
        return;
    }

    if (verb == "watch" || verb == "use" || verb == "sell")
    {
        uint32 guid = 0, bag = 0, slot = 0, entry = 0;
        if (!(in >> guid))
            return;

        if (verb == "watch")
            watches.erase(player->GetGUID()); // one at a time, and "watch 0" only ends it

        Player* bot = ObjectAccessor::FindPlayerByLowGUID(guid);
        if (!CommandableAI(player, bot))
            return;

        if (verb == "watch")
        {
            watches[player->GetGUID()].bot = bot->GetGUID();
            SendInventory(player, bot, Inventory(bot));
        }
        else if (in >> bag >> slot >> entry)
        {
            // The item id guards against the slot having changed since the addon saw it.
            Item* item = ItemAt(bot, bag, slot);
            if (!item || item->GetEntry() != entry)
                Send(player, "fail gone");
            else if (!bot->GetTradeData())
            {
                std::string const why = verb == "sell" ? SellRefusal(player, bot, item) : UseRefusal(bot, item);
                if (!why.empty())
                    Send(player, "fail " + why);
                else
                {
                    if (Watch* watch = Watching(player, bot))
                        // Twelve seconds is long enough for a cast, such as a hearthstone's.
                        watch->actions.push_back({ bag, slot, item->GetGUID(), entry, item->GetCount(), verb == "use",
                            GameTime::GetSystemTime() + std::chrono::seconds(12) });

                    if (verb == "sell")
                        SellItem(player, bot, item);
                    else
                        UseItem(player, bot, item);
                }
            }
            SendInventoryLater(player->GetGUID(), bot->GetGUID());
        }
        return;
    }

    // The rest acts on the trade partner only.
    Player* bot = player->GetTrader();
    if (!CommandableAI(player, bot))
        return;

    if (verb == "inv")
        SendInventory(player, bot, Inventory(bot));
    else if (verb == "item")
    {
        uint32 bag = 0, slot = 0;
        if (!(in >> bag >> slot))
            return;

        if (ToggleItem(bot, bag, slot))
            Send(player, Acore::StringFormat("done {} {}", bag, slot));
        else
            // Nothing moved, so no trade event will make the addon ask.
            SendInventory(player, bot, Inventory(bot));
    }
    else if (verb == "gold")
    {
        uint32 copper = 0;
        if (in >> copper && copper && copper <= bot->GetMoney())
        {
            WorldPacket packet(CMSG_SET_TRADE_GOLD, 4);
            packet << copper;
            bot->GetSession()->HandleSetTradeGoldOpcode(packet);
        }
    }
}

class SquireWorldScript : public WorldScript
{
public:
    SquireWorldScript() : WorldScript("SquireWorldScript", {WORLDHOOK_ON_UPDATE}) {}

    void OnUpdate(uint32 diff) override
    {
        delayed.Update(diff);

        _sinceWatch += Milliseconds(diff);
        if (_sinceWatch >= WATCH_INTERVAL)
        {
            _sinceWatch = Milliseconds(0);
            UpdateWatches();
        }
    }

private:
    Milliseconds _sinceWatch{0};
};

class SquirePlayerScript : public PlayerScript
{
public:
    SquirePlayerScript() : PlayerScript("SquirePlayerScript", {PLAYERHOOK_CAN_PLAYER_USE_PRIVATE_CHAT}) {}

    using PlayerScript::OnPlayerCanUseChat;

    // The addon whispers its own player; swallow the message so it is never delivered as chat.
    bool OnPlayerCanUseChat(Player* player, uint32 /*type*/, uint32 language, std::string& msg, Player* receiver) override
    {
        if (language != LANG_ADDON || player != receiver || msg.rfind(PREFIX, 0) != 0)
            return true;

        Handle(player, msg.substr(PREFIX.size()));
        return false;
    }
};
}

void Addmod_squireScripts()
{
    new SquirePlayerScript();
    new SquireWorldScript();
}
