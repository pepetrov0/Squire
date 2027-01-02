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
#include <atomic>
#include <list>
#include <map>
#include <mutex>
#include <set>
#include <sstream>
#include <tuple>
#include <vector>

namespace
{
std::string const PREFIX = "SQUIRE\t";
uint32 const VERSION = 1013; // of the protocol; the addon refuses any other, so bump both together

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

// A container with loot, which playerbots can open.
bool HasLoot(Item* item)
{
    return item->GetTemplate()->HasFlag(ITEM_FLAG_HAS_LOOT);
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
                item->IsWrapped() ? 2u : uint32(HasLoot(item)), uint32(item->IsSoulBound())));
            AddCooldown(messages, bot, item->GetTemplate(), bag, slot);
        }
    }
    messages.push_back("end");
    return messages;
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

// How the addon is to cast it: 1 not at all, being passive or only opening a profession window, 2 on an item,
// as an enchant or Pick Lock, 4 on a unit or a place.
uint32 SpellFlags(SpellInfo const* spell)
{
    return (spell->IsPassive() || spell->HasEffect(SPELL_EFFECT_TRADE_SKILL) ? 1 : 0) |
        (spell->Targets & (TARGET_FLAG_ITEM | TARGET_FLAG_GAMEOBJECT_ITEM) ? 2 : 0) |
        (spell->NeedsExplicitUnitTarget() || (spell->Targets & TARGET_FLAG_DEST_LOCATION) ? 4 : 0);
}

// What the bot's spellbook shows: each spell, and the name of each skill line they are filed under.
void SendSpells(Player* player, uint32 guid)
{
    Player* bot = ObjectAccessor::FindPlayerByLowGUID(guid);
    Send(player, Acore::StringFormat("spells {}", guid));
    if (CommandableAI(player, bot))
    {
        LocaleConstant const locale = player->GetSession()->GetSessionDbcLocale();
        std::set<uint32> lines;
        for (auto const& [id, spell] : bot->GetSpellMap())
        {
            // Inactive ones are outranked.
            if (spell->State == PLAYERSPELL_REMOVED || !spell->Active || !(spell->specMask & bot->GetActiveSpecMask()))
                continue;

            SpellInfo const* info = sSpellMgr->GetSpellInfo(id);
            // As the client does, leave recipes to the profession window.
            if (!info || info->HasAttribute(SPELL_ATTR0_DO_NOT_DISPLAY) || info->HasAttribute(SPELL_ATTR0_IS_TRADESKILL))
                continue;

            // A lower rank can still be active, so the chain is checked too.
            SpellInfo const* higher = info->GetNextRankSpell();
            while (higher && !bot->HasSpell(higher->Id))
                higher = higher->GetNextRankSpell();
            if (higher)
                continue;

            uint32 line = 0;
            auto const bounds = sSpellMgr->GetSkillLineAbilityMapBounds(id);
            for (auto it = bounds.first; it != bounds.second && !line; ++it)
                if (SkillLineEntry const* skill = sSkillLineStore.LookupEntry(it->second->SkillLine))
                    if (skill->categoryId == SKILL_CATEGORY_CLASS)
                    {
                        line = skill->id;
                        if (lines.insert(line).second)
                        {
                            char const* name = skill->name[locale];
                            Send(player, Acore::StringFormat("tab {} {}", line, name && *name ? name : skill->name[0]));
                        }
                    }

            Send(player, Acore::StringFormat("spell {} {} {}", id, line, SpellFlags(info)));
        }
    }
    Send(player, "spells end");
}

struct SpellCooldown
{
    int64 end; // ms since 1970
    int64 duration;
};

// The stored end of the spell's own cooldown, else of its category's. GetRemainingCooldown only says what is
// left, which reads a few ms differently from one look to the next.
SpellHistory::Clock::time_point CooldownEnd(Player* bot, SpellInfo const* info, uint32 category)
{
    auto const& stored = bot->GetSpellHistory()->GetSpellCooldowns();
    auto const own = stored.find(info->Id);
    if (own != stored.end())
        return own->second.CooldownEnd;

    // The core's own index of these is private: spells of one family share a category, items apart.
    SpellHistory::Clock::time_point end;
    for (auto const& [id, entry] : stored)
        if (!entry.ItemId && entry.CategoryId == category && entry.CategoryEnd > end)
            if (SpellInfo const* other = sSpellMgr->GetSpellInfo(id))
                if (other->SpellFamilyName == info->SpellFamilyName)
                    end = entry.CategoryEnd;

    return end;
}

// The bot's spells on cooldown.
std::map<uint32, SpellCooldown> Cooldowns(Player* bot)
{
    std::map<uint32, SpellCooldown> cooldowns;
    // Category cooldowns are kept here too, so there is nothing to look for in the spells.
    if (bot->GetSpellHistory()->GetSpellCooldowns().empty())
        return cooldowns;

    int64 const now = EpochMs(GameTime::GetSystemTime());
    for (auto const& [id, spell] : bot->GetSpellMap())
    {
        if (!spell->Active)
            continue;

        SpellInfo const* info = sSpellMgr->GetSpellInfo(id);
        if (!info || !bot->GetSpellHistory()->GetRemainingCooldown(info))
            continue;

        int32 cooldown = 0, categoryCooldown = 0;
        uint32 category = 0;
        SpellHistory::GetCooldownDurations(info, 0, &cooldown, &category, &categoryCooldown);
        int64 const end = EpochMs(CooldownEnd(bot, info, category));
        cooldowns[id] = { end, std::max<int64>(end - now, std::max(cooldown, categoryCooldown)) };
    }

    return cooldowns;
}

// The bot spellbook each player's addon is showing: whose, and the cooldowns last sent for it.
struct SpellWatch
{
    ObjectGuid bot;
    std::map<uint32, SpellCooldown> sent;
};
std::map<ObjectGuid, SpellWatch> spellWatches; // by player

// Whether one began, or ended or moved ahead of time, since they were sent. One that just ran out does not
// count, as the addon sees to that itself.
bool Changed(std::map<uint32, SpellCooldown> const& sent, std::map<uint32, SpellCooldown> const& now)
{
    for (auto const& [id, cooldown] : now)
    {
        auto const old = sent.find(id);
        if (old == sent.end() || old->second.end != cooldown.end)
            return true;
    }

    int64 const time = EpochMs(GameTime::GetSystemTime());
    for (auto const& [id, cooldown] : sent)
        if (cooldown.end > time && !now.count(id))
            return true;

    return false;
}

// When each ends, on the "clock" scale, and how long it lasts in all, in milliseconds.
void SendCooldowns(Player* player, uint32 guid, std::map<uint32, SpellCooldown> const& cooldowns)
{
    Send(player, Acore::StringFormat("cooldowns {}", guid));
    SendClock(player);
    for (auto const& [id, cooldown] : cooldowns)
        Send(player, Acore::StringFormat("cooldown {} {} {}", id, cooldown.end, cooldown.duration));
    Send(player, "cooldowns end");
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

// Something done to a bot's item that the addon keeps greyed. Each is answered once, with "done" or "undone".
struct Action
{
    ObjectGuid bot;
    uint32 bag, slot;
    uint32 entry; // 0: "open items", which opens whichever comes first
    bool use = false;           // a cooldown, or being set as ammo, shows that it happened
    bool castOnly = false;      // a spell cast on the item, which need not change it
    std::set<std::tuple<ObjectGuid, uint32, bool>> before; // the stacks it may act on, see Holdings
    std::vector<uint32> spells; // the casts that do it
    Milliseconds startBy{}, deadline{};
    bool started = false, finished = false, cancelled = false;
};
std::map<ObjectGuid, std::vector<Action>> actions; // by player

// The bot bags each player's addon is showing: whose, and the messages last sent for them.
struct Watch
{
    ObjectGuid bot;
    std::vector<std::string> sent;
};
std::map<ObjectGuid, Watch> watches; // by player
Milliseconds const WATCH_INTERVAL(1000);

// How often actions are looked at, and how long one has to show once the bot is free to take the command.
Milliseconds const ACTION_TIME(500);
Milliseconds const COMMAND_WINDOW(3000);

// What the spell hooks saw. They run on the map threads, so it is only noted there and read on the world one.
enum class CastEvent { Started, Finished, Cancelled };
struct CastNote
{
    ObjectGuid caster;
    uint32 spell;
    CastEvent event;
};
std::mutex castLock;
std::vector<CastNote> castNotes;
std::atomic<bool> awaiting{false}; // whether there is an action, so that other casts cost nothing

void Note(Unit* caster, SpellInfo const* spell, CastEvent event)
{
    if (!awaiting || !caster || !caster->IsPlayer())
        return;

    std::lock_guard<std::mutex> lock(castLock);
    castNotes.push_back({ caster->GetGUID(), spell->Id, event });
}

// Each stack of the item the bot has, or with entry 0 of every container with loot: which, how many, and
// whether it is offered. Playerbots picks items by id, so any of them may be the one it acts on.
std::set<std::tuple<ObjectGuid, uint32, bool>> Holdings(Player* bot, uint32 entry)
{
    std::set<std::tuple<ObjectGuid, uint32, bool>> holdings;
    TradeData* trade = bot->GetTradeData();
    for (uint32 bag = 0; bag <= 4; ++bag)
        for (uint32 slot = 1; slot <= BagSize(bot, bag); ++slot)
            if (Item* item = ItemAt(bot, bag, slot))
                if (entry ? item->GetEntry() == entry : HasLoot(item))
                    holdings.emplace(item->GetGUID(), item->GetCount(), trade && trade->HasItem(item->GetGUID()));

    return holdings;
}

// Whether the bot shows that the action happened: a stack left, changed or was offered, or, used, the item is
// now on cooldown or is the bot's ammo.
bool Happened(Player* bot, Action const& action)
{
    if (Holdings(bot, action.entry) != action.before)
        return true;

    ItemTemplate const* proto = sObjectMgr->GetItemTemplate(action.entry);
    return action.use && proto &&
        // Gear can be cooling down before it is equipped, so only for the rest does a cooldown show anything.
        ((proto->InventoryType == INVTYPE_NON_EQUIP && Cooldown(bot, proto).first > GameTime::GetSystemTime()) ||
            (proto->InventoryType == INVTYPE_AMMO && bot->GetUInt32Value(PLAYER_AMMO_ID) == action.entry));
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
        watch->sent = std::move(messages);
}

// The end of an action: the addon colors the item again, and on "done" plays the click's sound.
void Answer(Player* player, uint32 guid, uint32 bag, uint32 slot, bool done, std::string const& why = "")
{
    std::string answer = Acore::StringFormat("{} {} {} {}", done ? "done" : "undone", guid, bag, slot);
    if (!why.empty())
        answer += " " + why;
    Send(player, answer);
}

// Remembers what to answer for. One already waiting on that slot is replaced.
void Await(Player* player, Action action)
{
    Milliseconds const now = GameTime::GetGameTimeMS();
    action.startBy = now + COMMAND_WINDOW;
    action.deadline = now + Milliseconds(60000);
    if (!action.castOnly)
        if (Player* bot = ObjectAccessor::FindPlayer(action.bot))
            action.before = Holdings(bot, action.entry);

    auto& list = actions[player->GetGUID()];
    std::erase_if(list, [&](Action const& other)
        { return other.bot == action.bot && other.bag == action.bag && other.slot == action.slot; });
    list.push_back(std::move(action));
    awaiting = true;
}

// Whether it is over, and then whether it was done.
std::optional<bool> Outcome(Player* bot, Action& action)
{
    bool const casting = std::any_of(action.spells.begin(), action.spells.end(),
        [&](uint32 spell) { return bot->FindCurrentSpellBySpellId(spell) != nullptr; });
    action.started = action.started || casting;

    auto const done = [&] { return action.finished || (!action.castOnly && Happened(bot, action)); };
    Milliseconds const now = GameTime::GetGameTimeMS();
    if (now >= action.deadline)
        return done();

    // The bot takes a command once it is done casting, or eating and drinking, which it sits for.
    if (!action.started && (bot->IsNonMeleeSpellCast(false) || bot->IsSitState()))
        action.startBy = std::max(action.startBy, now + COMMAND_WINDOW);

    // Opening, milling and the like are over once the loot has been taken, which playerbots does a little later.
    if (casting || bot->GetLootGUID())
        return std::nullopt;

    if (done())
        return true;

    // A cast that fails as it ends calls no hook: it started, and now is neither going on nor finished.
    if (action.cancelled || action.started || now >= action.startBy)
        return false;

    return std::nullopt;
}

// Answers the actions that are over, after the bags as they are then.
void UpdateActions()
{
    std::vector<CastNote> notes;
    {
        std::lock_guard<std::mutex> lock(castLock);
        notes.swap(castNotes);
    }

    for (auto it = actions.begin(); it != actions.end();)
    {
        Player* player = ObjectAccessor::FindConnectedPlayer(it->first);
        if (!player)
        {
            it = actions.erase(it);
            continue;
        }

        std::vector<std::pair<Action, bool>> over;
        std::erase_if(it->second, [&](Action& action)
        {
            for (CastNote const& note : notes)
                if (note.caster == action.bot &&
                    std::find(action.spells.begin(), action.spells.end(), note.spell) != action.spells.end())
                {
                    action.started = true;
                    action.finished = action.finished || note.event == CastEvent::Finished;
                    action.cancelled = action.cancelled || note.event == CastEvent::Cancelled;
                }

            // A loading screen, the player's or the bot's, only puts the answer off.
            if (!player->IsInWorld())
                return false;

            Player* bot = ObjectAccessor::FindConnectedPlayer(action.bot);
            std::optional<bool> done;
            if (!bot || !CommandableAI(player, bot))
                done = false;
            else if (bot->IsInWorld())
                done = Outcome(bot, action);

            if (done)
                over.emplace_back(std::move(action), *done);
            return done.has_value();
        });

        std::set<ObjectGuid> sent;
        for (auto const& [action, done] : over)
        {
            Player* bot = ObjectAccessor::FindPlayer(action.bot);
            if (bot && CommandableAI(player, bot) && sent.insert(action.bot).second)
                SendInventory(player, bot, Inventory(bot));
            // Playerbots reports no result, so the addon is told that nothing showed.
            Answer(player, action.bot.GetCounter(), action.bag, action.slot, done, done ? "" : "nothing");
        }

        it = it->second.empty() ? actions.erase(it) : std::next(it);
    }

    awaiting = !actions.empty();
}

// Runs update for each watch whose player can see its bot now, and forgets those where either has logged out.
template <class T, class F>
void ForEachWatch(std::map<ObjectGuid, T>& all, F update)
{
    for (auto it = all.begin(); it != all.end();)
    {
        // Connected, not in the world: a loading screen must not end the watch.
        Player* player = ObjectAccessor::FindConnectedPlayer(it->first);
        Player* bot = ObjectAccessor::FindConnectedPlayer(it->second.bot);
        if (!player || !bot)
        {
            it = all.erase(it);
            continue;
        }

        if (player->IsInWorld() && bot->IsInWorld() && CommandableAI(player, bot))
            update(player, bot, it->second);
        ++it;
    }
}

// Sends the watched bags that have changed. No core hook covers every change to a bag, so they are compared.
void UpdateWatches()
{
    ForEachWatch(watches, [](Player* player, Player* bot, Watch& watch)
    {
        std::vector<std::string> messages = Inventory(bot);
        if (messages != watch.sent)
            SendInventory(player, bot, std::move(messages));
    });
}

// The same for the watched cooldowns.
void UpdateSpellWatches()
{
    ForEachWatch(spellWatches, [](Player* player, Player* bot, SpellWatch& watch)
    {
        std::map<uint32, SpellCooldown> cooldowns = Cooldowns(bot);
        if (Changed(watch.sent, cooldowns))
        {
            SendCooldowns(player, bot->GetGUID().GetCounter(), cooldowns);
            watch.sent = std::move(cooldowns);
        }
    });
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

// Why the bot would not sell the item, or nothing. The client is only told of its own failures, so these are
// found out beforehand. Playerbots sells to any vendor in the bot's reach, not only the player's target.
std::string SellRefusal(Player* bot, PlayerbotAI* botAI, Item* item)
{
    if (!bot->IsAlive())
        return "dead";

    Creature* vendor = nullptr;
    for (ObjectGuid guid : botAI->GetAiObjectContext()->GetValue<GuidVector>("nearest npcs")->Get())
        if ((vendor = bot->GetNPCIfCanInteractWith(guid, UNIT_NPC_FLAG_VENDOR)))
            break;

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

    // Playerbots has no command that unwraps.
    if (item->IsWrapped())
        return "wrapped";

    if (proto->RequiredLevel > bot->GetLevel())
        return "level " + std::to_string(proto->RequiredLevel);

    InventoryResult result = EQUIP_ERR_OK;
    uint16 dest = 0;
    if (proto->InventoryType == INVTYPE_AMMO)
        result = bot->CanUseAmmo(proto->ItemId);
    else if (proto->InventoryType != INVTYPE_NON_EQUIP)
        result = bot->CanEquipItem(NULL_SLOT, dest, item, !item->IsBag());
    else if (HasLoot(item))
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

// How playerbots is told which item.
std::string ItemLink(uint32 entry)
{
    return Acore::StringFormat("|Hitem:{}:0|h", entry);
}

// The bags as they are, then that nothing was done, and why if there is something to say.
void Refuse(Player* player, Player* bot, uint32 bag, uint32 slot, std::string const& why = "")
{
    SendInventory(player, bot, Inventory(bot));
    Answer(player, bot->GetGUID().GetCounter(), bag, slot, false, why);
}

// The playerbots command for a right click on an item in one's own bags: equip it, open it or use it.
// For "open items", which takes any container, entry is set to 0.
std::string UseCommand(Item* item, uint32& entry)
{
    ItemTemplate const* proto = item->GetTemplate();
    if (proto->InventoryType != INVTYPE_NON_EQUIP) // ammo included
        return "e " + ItemLink(proto->ItemId);

    if (HasLoot(item))
    {
        entry = 0;
        return "open items";
    }

    // Playerbots knows how to eat, drink, pick targets and accept quests.
    return "u " + ItemLink(proto->ItemId);
}

void Handle(Player* player, std::string const& request)
{
    std::istringstream in(request);
    std::string verb;
    in >> verb;

    if (verb == "version")
    {
        watches.erase(player->GetGUID()); // a fresh addon shows no bags
        actions.erase(player->GetGUID());
        spellWatches.erase(player->GetGUID());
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

    if (verb == "spells")
    {
        uint32 guid = 0;
        if (in >> guid)
            SendSpells(player, guid);
        return;
    }

    if (verb == "cooldowns")
    {
        uint32 guid = 0;
        if (!(in >> guid))
            return;

        spellWatches.erase(player->GetGUID()); // one at a time, and "cooldowns 0" only ends it
        Player* bot = ObjectAccessor::FindPlayerByLowGUID(guid);
        if (!CommandableAI(player, bot))
            return;

        SpellWatch& watch = spellWatches[player->GetGUID()];
        watch = { bot->GetGUID(), Cooldowns(bot) };
        SendCooldowns(player, guid, watch.sent);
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

        // Moving or merging an offered item would change the offer.
        if (!Offering(bot))
        {
            // Sorting moves items, which would look like their actions happening.
            std::erase_if(actions[player->GetGUID()], [&](Action const& action)
            {
                if (action.bot != bot->GetGUID())
                    return false;

                Answer(player, guid, action.bag, action.slot, false);
                return true;
            });
            SortBags(botAI);
        }

        // Sorted or not, whoever is looking at the bags gets them.
        if (Watching(player, bot) || player->GetTrader() == bot)
            SendInventory(player, bot, Inventory(bot));
        return;
    }

    if (verb == "watch")
    {
        uint32 guid = 0;
        if (!(in >> guid))
            return;

        watches.erase(player->GetGUID()); // one at a time, and "watch 0" only ends it
        Player* bot = ObjectAccessor::FindPlayerByLowGUID(guid);
        if (!CommandableAI(player, bot))
            return;

        watches[player->GetGUID()].bot = bot->GetGUID();
        SendInventory(player, bot, Inventory(bot));
        return;
    }

    if (verb == "use" || verb == "sell" || verb == "cast")
    {
        uint32 guid = 0, bag = 0, slot = 0, entry = 0, spell = 0;
        if (!(in >> guid >> bag >> slot >> entry) || (verb == "cast" && !(in >> spell)))
            return;

        Player* bot = ObjectAccessor::FindPlayerByLowGUID(guid);
        PlayerbotAI* botAI = CommandableAI(player, bot);
        if (!botAI)
        {
            Answer(player, guid, bag, slot, false);
            return;
        }

        // The item id guards against the slot having changed since the addon saw it.
        Item* item = ItemAt(bot, bag, slot);
        if (!item || item->GetEntry() != entry)
            return Refuse(player, bot, bag, slot, "gone");
        if (bot->GetTradeData())
            return Refuse(player, bot, bag, slot);

        Action action{ bot->GetGUID(), bag, slot, entry };
        std::string command;
        if (verb == "cast")
        {
            SpellInfo const* info = sSpellMgr->GetSpellInfo(spell);
            if (!info || !bot->HasActiveSpell(spell) || (SpellFlags(info) & 3) != 2)
                return Refuse(player, bot, bag, slot);

            action.castOnly = true;
            action.spells = { spell };
            command = Acore::StringFormat("cast {} {}", spell, ItemLink(entry));
        }
        else
        {
            std::string const why = verb == "sell" ? SellRefusal(bot, botAI, item) : UseRefusal(bot, item);
            if (!why.empty())
                return Refuse(player, bot, bag, slot, why);

            if (verb == "sell")
                command = "s " + ItemLink(entry);
            else
            {
                command = UseCommand(item, action.entry);
                action.use = true;
                for (auto const& use : item->GetTemplate()->Spells)
                    if (use.SpellId > 0 && use.SpellTrigger == ITEM_SPELLTRIGGER_ON_USE)
                        action.spells.push_back(use.SpellId);
            }
        }

        Await(player, std::move(action));
        Command(player, bot, command);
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

        // Playerbots offers items, and has no command that takes one back out.
        Item* item = ItemAt(bot, bag, slot);
        TradeData* trade = bot->GetTradeData();
        if (!item || !trade || trade->HasItem(item->GetGUID()))
            return Refuse(player, bot, bag, slot);

        Action action{ bot->GetGUID(), bag, slot, item->GetEntry() };
        Await(player, std::move(action));
        Command(player, bot, "t " + ItemLink(item->GetEntry()));
    }
    else if (verb == "gold")
    {
        uint32 copper = 0;
        if (in >> copper && copper && copper <= bot->GetMoney())
        {
            // Without spaces: playerbots reads only up to the first.
            Command(player, bot, Acore::StringFormat("t {}g{}s{}c", copper / 10000, copper / 100 % 100, copper % 100));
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

        _sinceActions += Milliseconds(diff);
        if (_sinceActions >= ACTION_TIME)
        {
            _sinceActions = Milliseconds(0);
            UpdateActions();
        }

        _sinceWatch += Milliseconds(diff);
        if (_sinceWatch >= WATCH_INTERVAL)
        {
            _sinceWatch = Milliseconds(0);
            UpdateWatches();
            UpdateSpellWatches();
        }
    }

private:
    Milliseconds _sinceWatch{0};
    Milliseconds _sinceActions{0};
};

class SquireSpellScript : public AllSpellScript
{
public:
    SquireSpellScript() : AllSpellScript("SquireSpellScript",
        {ALLSPELLHOOK_ON_PREPARE, ALLSPELLHOOK_ON_CAST, ALLSPELLHOOK_ON_CAST_CANCEL}) {}

    void OnSpellPrepare(Spell* /*spell*/, Unit* caster, SpellInfo const* info) override
    {
        Note(caster, info, CastEvent::Started);
    }

    void OnSpellCast(Spell* /*spell*/, Unit* caster, SpellInfo const* info, bool /*skipCheck*/) override
    {
        Note(caster, info, CastEvent::Finished);
    }

    void OnSpellCastCancel(Spell* /*spell*/, Unit* caster, SpellInfo const* info, bool /*bySelf*/) override
    {
        Note(caster, info, CastEvent::Cancelled);
    }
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
    new SquireSpellScript();
    new SquireWorldScript();
}
