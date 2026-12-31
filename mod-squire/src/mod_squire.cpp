#include "Bag.h"
#include "Chat.h"
#include "Player.h"
#include "PlayerbotAI.h"
#include "PlayerbotAIConfig.h"
#include "PlayerbotMgr.h"
#include "ScriptMgr.h"
#include "TradeData.h"
#include "WorldSession.h"
#include <sstream>

namespace
{
std::string const PREFIX = "SQUIRE\t";

void Send(Player* player, std::string const& message)
{
    WorldPacket data;
    ChatHandler::BuildChatPacket(data, CHAT_MSG_WHISPER, LANG_ADDON, player, player, PREFIX + message);
    player->GetSession()->SendPacket(&data);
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
    for (uint32 bag = 0; bag <= 4; ++bag)
    {
        uint32 const size = BagSize(bot, bag);
        if (!size)
            continue;

        Item* container = bag ? bot->GetItemByPos(INVENTORY_SLOT_BAG_0, INVENTORY_SLOT_BAG_START + bag - 1) : nullptr;
        std::ostringstream out;
        out << "bag " << bag << ' ' << size << ' ' << (container ? container->GetEntry() : 0);
        Send(player, out.str());

        for (uint32 slot = 1; slot <= size; ++slot)
        {
            Item* item = ItemAt(bot, bag, slot);
            if (!item)
                continue;

            std::ostringstream line;
            line << "item " << bag << ' ' << slot << ' ' << item->GetEntry() << ' ' << item->GetCount() << ' '
                 << item->GetEnchantmentId(PERM_ENCHANTMENT_SLOT) << ' ' << item->GetItemRandomPropertyId() << ' '
                 << item->GetItemSuffixFactor() << ' '
                 << uint32(bot->GetTradeData() && bot->GetTradeData()->HasItem(item->GetGUID()));
            Send(player, line.str());
        }
    }
    Send(player, "end");
}

void Handle(Player* player, std::string const& request)
{
    // The only bot a request can reach is the one the sender is trading with.
    Player* bot = player->GetTrader();
    if (!bot)
        return;

    PlayerbotAI* botAI = PlayerbotsMgr::instance().GetPlayerbotAI(bot);
    if (!botAI || !botAI->GetSecurity()->CheckLevelFor(PLAYERBOT_SECURITY_ALLOW_ALL, true, player))
        return;

    std::istringstream in(request);
    std::string verb;
    in >> verb;

    // Commands are built here from numbers only, so the client cannot inject bot commands.
    std::string command;
    if (verb == "inv")
        SendInventory(player, bot);
    else if (verb == "item")
    {
        uint32 bag = 0, slot = 0;
        if (in >> bag >> slot)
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
    }
    else if (verb == "gold")
    {
        uint32 copper = 0;
        if (in >> copper && copper && copper <= bot->GetMoney())
            command = "t " + std::to_string(copper) + "c";
    }

    if (!command.empty())
        botAI->HandleCommand(CHAT_MSG_WHISPER, sPlayerbotAIConfig.CommandPrefix + command, player);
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
