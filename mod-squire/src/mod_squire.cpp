#include "AiObjectContext.h"
#include "Bag.h"
#include "CharacterCache.h"
#include "Chat.h"
#include "Creature.h"
#include "DatabaseEnv.h"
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
uint32 const VERSION = 1001; // of the protocol; the addon refuses any other, so bump both together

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

// The roster flags for a bot's role: 4 tank, 8 healer.
uint32 Roles(PlayerbotAI* botAI)
{
    return (botAI->ContainsStrategy(STRATEGY_TYPE_TANK) ? 4 : 0) |
        (botAI->ContainsStrategy(STRATEGY_TYPE_HEAL) ? 8 : 0);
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

// What the player's target offers each bot of the group.
void SendNpc(Player* player)
{
    Send(player, "npc");
    Creature* npc = ObjectAccessor::GetCreature(*player, player->GetTarget());
    Group* group = player->GetGroup();
    if (npc && group && (npc->IsQuestGiver() || npc->IsVendor() || npc->IsArmorer() || npc->IsInnkeeper()))
        for (auto const& member : group->GetMemberSlots())
        {
            Player* bot = ObjectAccessor::FindPlayer(member.guid);
            if (!CommandableAI(player, bot))
                continue;

            if (uint32 const services = Services(player, bot, npc))
                Send(player, Acore::StringFormat("npc {} {}", member.guid.GetCounter(), services));
        }
    Send(player, "npc end");
}

// The group's bots, the bots the player added, and the offline characters among those queried.
void SendBots(Player* player, QueryResult characters)
{
    std::map<ObjectGuid, std::pair<uint32, std::string>> bots; // flags, name

    if (Group* group = player->GetGroup())
        for (auto const& member : group->GetMemberSlots())
        {
            Player* bot = ObjectAccessor::FindPlayer(member.guid);
            if (PlayerbotAI* botAI = CommandableAI(player, bot))
                bots[member.guid] = {1 | Roles(botAI), bot->GetName()};
        }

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

// The playerbots command behind each verb that takes no argument.
std::map<std::string, std::string> const COMMANDS = {
    {"follow", "follow"}, {"stay", "stay"}, {"flee", "flee"}, {"runaway", "runaway"}, {"summon", "summon"},
    {"attack", "attack"}, {"tankattack", "tank attack"}, {"pull", "pull"}, {"maxdps", "max dps"},
    {"grind", "grind"}, {"home", "home"}, {"talk", "talk"}, {"accept", "accept *"},
    {"sellgray", "s gray"}, {"sellvendor", "s vendor"}, {"repair", "repair"},
    {"maintenance", "maintenance"}, {"upgrade", "equip upgrade"},
    {"release", "release"}, {"revive", "revive"}, {"eat", "eat"}, {"drink", "drink"}, {"wipe", "wipe"},
    {"ready", "ready"}, {"rebuff", "rebuff"}, {"invite", "invite"}, {"leave", "leave"}, {"giveleader", "give leader"},
    {"unstick", "reset"}, {"resetai", "reset botAI"},
};

// Verbs whose argument picks one of these, counting from 1.
std::map<std::string, std::vector<std::string>> const CHOICES = {
    {"formation", {"chaos", "near", "queue", "circle", "line", "shield", "arrow", "melee", "far"}},
    {"disperse", {"enable", "disable", "increase", "decrease"}},
    {"chat", {"whisper", "party", "guild", "raid"}},
};

std::vector<std::string> const RANGES = {"spell", "heal", "shoot", "flee"};

// The bot guid names, or for 0 every commandable bot of the group the player leads.
std::vector<PlayerbotAI*> Bots(Player* player, uint32 guid)
{
    std::vector<PlayerbotAI*> bots;
    if (guid)
    {
        if (PlayerbotAI* botAI = CommandableAI(player, ObjectAccessor::FindPlayerByLowGUID(guid)))
            bots.push_back(botAI);
    }
    else if (Group* group = player->GetGroup(); group && group->IsLeader(player->GetGUID()))
        for (auto const& member : group->GetMemberSlots())
            if (PlayerbotAI* botAI = CommandableAI(player, ObjectAccessor::FindPlayer(member.guid)))
                bots.push_back(botAI);

    return bots;
}

// Comma-separated, over as many messages as it takes to stay within 255 bytes.
void SendList(Player* player, std::string const& head, std::set<std::string> const& names)
{
    std::string line;
    for (std::string const& name : names)
    {
        if (!line.empty() && head.size() + line.size() + name.size() > 240)
        {
            Send(player, head + line);
            line.clear();
        }
        line += (line.empty() ? "" : ",") + name;
    }
    if (!line.empty())
        Send(player, head + line);
}

// For the group, a strategy is on only if every bot that has it has it on.
void SendStrategies(Player* player, uint32 guid)
{
    std::set<std::string> has, off[3], on[3];
    for (PlayerbotAI* botAI : Bots(player, guid))
        for (std::string const& name : botAI->GetAiObjectContext()->GetSupportedStrategies())
        {
            // A class may know a strategy under another name, such as a priest's "aoe" as "shadow aoe".
            Strategy* strategy = botAI->GetAiObjectContext()->GetStrategy(name);
            if (!strategy)
                continue;

            has.insert(name);
            for (uint32 state = BOT_STATE_COMBAT; state <= BOT_STATE_DEAD; ++state)
                (botAI->HasStrategy(strategy->getName(), BotState(state)) ? on : off)[state].insert(name);
        }

    Send(player, "strats " + std::to_string(guid));
    SendList(player, "has ", has);
    for (uint32 state = 0; state < 3; ++state)
    {
        for (std::string const& name : off[state])
            on[state].erase(name);
        SendList(player, "on " + std::to_string(state + 1) + " ", on[state]);
    }
    Send(player, "strats end");
}

// "strat" turns one strategy on or off, "stratreset" restores a state's defaults. These change the
// engine directly, not by chat command, so they still work on a bot that has stopped listening.
void HandleStrategy(Player* player, std::string const& verb, std::istringstream& in)
{
    uint32 guid = 0, state = 0, on = 0;
    if (!(in >> guid >> state) || state < 1 || state > 3)
        return;

    std::string name;
    if (verb == "strat" && (!(in >> on >> std::ws) || on > 1 || !std::getline(in, name)))
        return;

    BotState const type = BotState(state - 1);
    for (PlayerbotAI* botAI : Bots(player, guid))
    {
        if (verb == "strat")
        {
            // Only a whole, known name: a comma would smuggle in further changes.
            if (!botAI->GetAiObjectContext()->GetSupportedStrategies().count(name))
                continue;

            botAI->ChangeStrategy((on ? "+" : "-") + name, type);
        }
        else if (type == BOT_STATE_DEAD)
            botAI->ChangeStrategy("+dead,+chat,+default,+follow", type); // playerbots has no dead reset
        else
            botAI->SelectiveResetStrategies(type);

        PlayerbotRepository::instance().Save(botAI);
    }
}

// The playerbots commands a request stands for, none if it is not a valid one.
std::vector<std::string> Commands(Player* player, std::string const& verb, std::istringstream& in)
{
    if (auto const it = COMMANDS.find(verb); it != COMMANDS.end())
        return {it->second};

    uint32 value = 0;
    if (!(in >> value))
        return {};

    if (auto const it = CHOICES.find(verb); it != CHOICES.end())
    {
        if (value < 1 || value > it->second.size())
            return {};

        return {verb + " " + it->second[value - 1]};
    }

    if (verb == "range")
    {
        uint32 yards = 0;
        if (value < 1 || value > RANGES.size() || !(in >> yards) || yards > 100)
            return {};

        return {"range " + RANGES[value - 1] + " " + std::to_string(yards)};
    }

    if (verb == "waitattack" && value <= 99)
        // The time only counts while the strategy is on.
        return {"wait for attack time " + std::to_string(value),
            value ? "co +wait for attack" : "co -wait for attack"};

    if (verb == "focus")
    {
        if (!value)
            return {"focus heal clear"};

        ObjectGuid const guid = ObjectGuid::Create<HighGuid::Player>(value);
        std::string name;
        Group* group = player->GetGroup();
        if (group && group->IsMember(guid) && sCharacterCache->GetCharacterNameByGuid(guid, name))
            return {"focus heal +" + name};
    }

    return {};
}

// The premade talent specs of the bot's class, numbered from 1.
std::vector<std::string> Specs(Player* bot)
{
    std::vector<std::string> specs;
    for (uint32 i = 0; i < MAX_SPECNO && !sPlayerbotAIConfig.PremadeSpecName[bot->getClass()][i].empty(); ++i)
        specs.push_back(sPlayerbotAIConfig.PremadeSpecName[bot->getClass()][i]);

    return specs;
}

void HandleSpec(Player* player, std::string const& verb, std::istringstream& in)
{
    uint32 guid = 0, spec = 0;
    if (!(in >> guid))
        return;

    // A bot that cannot be commanded has no specs, so "specs" still gets its reply.
    Player* bot = ObjectAccessor::FindPlayerByLowGUID(guid);
    std::vector<std::string> const specs = CommandableAI(player, bot) ? Specs(bot) : std::vector<std::string>();
    if (verb == "specs")
    {
        // No specs means no class either: it is not this player's to ask about.
        Send(player, Acore::StringFormat("specs {} {}", guid, specs.empty() ? 0 : uint32(bot->getClass())));
        for (std::size_t i = 0; i < specs.size(); ++i)
            Send(player, Acore::StringFormat("spec {} {}", i + 1, specs[i]));
        Send(player, "specs end");
    }
    else if (in >> spec && spec >= 1 && spec <= specs.size())
        Command(player, bot, "talents spec " + specs[spec - 1]);
}

// guid 0 means every bot in the group, which only its leader may ask for.
void CommandBots(Player* player, uint32 guid, std::string const& command)
{
    if (guid)
    {
        Command(player, ObjectAccessor::FindPlayerByLowGUID(guid), command);
        return;
    }

    Group* group = player->GetGroup();
    if (!group || !group->IsLeader(player->GetGUID()))
        return;

    for (auto const& member : group->GetMemberSlots())
        if (member.guid != player->GetGUID())
            Command(player, ObjectAccessor::FindPlayer(member.guid), command);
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

    if (verb == "specs" || verb == "spec")
    {
        HandleSpec(player, verb, in);
        return;
    }

    if (verb == "strat" || verb == "stratreset")
    {
        HandleStrategy(player, verb, in);
        return;
    }

    if (verb == "bots")
    {
        RequestBots(player);
        return;
    }

    if (verb == "strats")
    {
        uint32 guid = 0;
        if (in >> guid)
            SendStrategies(player, guid);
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

    if (verb != "inv" && verb != "item" && verb != "gold")
    {
        uint32 guid = 0;
        if (in >> guid)
            for (std::string const& command : Commands(player, verb, in))
                CommandBots(player, guid, command);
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
}
