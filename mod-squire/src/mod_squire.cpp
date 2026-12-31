#include "Bag.h"
#include "Chat.h"
#include "Player.h"
#include "PlayerbotAI.h"
#include "PlayerbotMgr.h"
#include "ScriptMgr.h"
#include "StringFormat.h"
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
