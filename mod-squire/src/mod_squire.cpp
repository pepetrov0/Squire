#include "AiFactory.h"
#include "AiObjectContext.h"
#include "Bag.h"
#include "Chat.h"
#include "Creature.h"
#include "DatabaseEnv.h"
#include "EventProcessor.h"
#include "GameTime.h"
#include "Group.h"
#include "ObjectAccessor.h"
#include "ObjectMgr.h"
#include "Player.h"
#include "PlayerbotAI.h"
#include "PlayerbotAIConfig.h"
#include "PlayerbotMgr.h"
#include "PlayerbotRepository.h"
#include "ScriptMgr.h"
#include "Strategy.h"
#include "StringFormat.h"
#include "TradeData.h"
#include "WorldSession.h"
#include <map>
#include <set>
#include <sstream>
#include <vector>

namespace
{
std::string const PREFIX = "SQUIRE\t";
uint32 const VERSION = 1006; // of the protocol; the addon refuses any other, so bump both together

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

void SendInventory(Player* player, Player* bot)
{
    Send(player, "money " + std::to_string(bot->GetMoney()));
    TradeData* trade = bot->GetTradeData();
    for (uint32 bag = 0; bag <= 4; ++bag)
    {
        uint32 const size = BagSize(bot, bag);
        if (!size)
            continue;

        Bag* container = bag ? bot->GetBagByPos(INVENTORY_SLOT_BAG_START + bag - 1) : nullptr;
        Send(player, Acore::StringFormat("bag {} {} {}", bag, size, container ? container->GetEntry() : 0));

        for (uint32 slot = 1; slot <= size; ++slot)
        {
            Item* item = ItemAt(bot, bag, slot);
            if (!item)
                continue;

            Send(player, Acore::StringFormat("item {} {} {} {} {} {} {} {} {} {} {} {}", bag, slot, item->GetEntry(),
                item->GetCount(), item->GetEnchantmentId(PERM_ENCHANTMENT_SLOT),
                item->GetEnchantmentId(SOCK_ENCHANTMENT_SLOT), item->GetEnchantmentId(SOCK_ENCHANTMENT_SLOT_2),
                item->GetEnchantmentId(SOCK_ENCHANTMENT_SLOT_3), item->GetItemRandomPropertyId(),
                item->GetItemSuffixFactor(), uint32(trade && trade->HasItem(item->GetGUID())),
                uint32(item->IsSoulBound())));
        }
    }
    Send(player, "end");
}

void ToggleItem(Player* bot, uint32 bag, uint32 slot)
{
    Item* item = ItemAt(bot, bag, slot);
    TradeData* trade = bot->GetTradeData();
    if (!item || !trade)
        return;

    // Items are placed directly, not with "t": it picks by item id, so it could act on another stack.
    TradeSlots const offered = trade->GetTradeSlotForItem(item->GetGUID());
    if (offered != TRADE_SLOT_INVALID)
    {
        WorldPacket packet(CMSG_CLEAR_TRADE_ITEM, 1);
        packet << uint8(offered);
        bot->GetSession()->HandleClearTradeItemOpcode(packet);
        return;
    }

    // Same check as the core, which cancels the trade for a bound item in a traded slot.
    uint8 target = TRADE_SLOT_NONTRADED;
    if (item->CanBeTraded(false, true))
    {
        target = 0;
        while (target < TRADE_SLOT_TRADED_COUNT && trade->GetItem(TradeSlots(target)))
            ++target;

        if (target == TRADE_SLOT_TRADED_COUNT)
            return;
    }

    WorldPacket packet(CMSG_SET_TRADE_ITEM, 3);
    packet << target << uint8(item->GetBagSlot()) << uint8(item->GetSlot());
    bot->GetSession()->HandleSetTradeItemOpcode(packet);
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
        (32 * (AiFactory::GetPlayerSpecTab(botAI->GetBot()) + 1));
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
    Send(player, "specs end");
}

// A save is a blocking transaction and changes come in bursts, so each bot is saved once, on the next update.
// shortcut: a bot that logs out before that update loses the change.
std::set<ObjectGuid> unsaved;

void SaveChanged()
{
    for (ObjectGuid const guid : unsaved)
        if (Player* bot = ObjectAccessor::FindPlayer(guid))
            if (PlayerbotAI* botAI = PlayerbotsMgr::instance().GetPlayerbotAI(bot))
                PlayerbotRepository::instance().Save(botAI);

    unsaved.clear();
}

// "reset" does what "reset botAI" does, and "strat" turns one strategy on or off. These change the
// engine directly, not by chat command, so they take effect in the order they are sent.
void Reset(Player* player, uint32 guid)
{
    for (PlayerbotAI* botAI : Bots(player, guid))
    {
        unsaved.erase(botAI->GetBot()->GetGUID()); // or the pending save would undo this
        PlayerbotRepository::instance().Reset(botAI);
        botAI->ResetStrategies(false);
    }
}

void ChangeStrategy(Player* player, std::istringstream& in)
{
    uint32 guid = 0, state = 0, on = 0;
    std::string name;
    if (!(in >> guid >> state >> on >> std::ws) || state < 1 || state > 3 || on > 1 || !std::getline(in, name))
        return;

    for (PlayerbotAI* botAI : Bots(player, guid))
    {
        // Only a whole, known name: a comma would smuggle in further changes.
        if (!botAI->GetAiObjectContext()->GetSupportedStrategies().count(name))
            continue;

        botAI->ChangeStrategy((on ? "+" : "-") + name, BotState(state - 1));
        unsaved.insert(botAI->GetBot()->GetGUID());
    }
}

// A bot orders commands it receives together as it likes, so they are handed to it this far apart.
Milliseconds const SPACING(100);
EventProcessor delayed; // run on the world thread, where chat is handled too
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

// guid 0 means every bot in the group, which only its leader may ask for.
void CommandBots(Player* player, uint32 guid, std::string const& command)
{
    for (PlayerbotAI* botAI : Bots(player, guid))
        Queue(player, botAI->GetBot(), command);
}

void Handle(Player* player, std::string const& request)
{
    std::istringstream in(request);
    std::string verb;
    in >> verb;

    if (verb == "version")
    {
        Send(player, "version " + std::to_string(VERSION));
        return;
    }

    if (verb == "cmd")
    {
        uint32 guid = 0;
        std::string command;
        if (in >> guid >> std::ws && std::getline(in, command))
            CommandBots(player, guid, command);
        return;
    }

    if (verb == "specs")
    {
        uint32 guid = 0;
        if (in >> guid)
            SendSpecs(player, guid);
        return;
    }

    if (verb == "reset")
    {
        uint32 guid = 0;
        if (in >> guid)
            Reset(player, guid);
        return;
    }

    if (verb == "strat")
    {
        ChangeStrategy(player, in);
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

    // The rest acts on the trade partner only.
    Player* bot = player->GetTrader();
    if (!CommandableAI(player, bot))
        return;

    if (verb == "inv")
        SendInventory(player, bot);
    else if (verb == "item")
    {
        uint32 bag = 0, slot = 0;
        if (in >> bag >> slot)
            ToggleItem(bot, bag, slot);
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
        SaveChanged();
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
    new SquireWorldScript();
}
