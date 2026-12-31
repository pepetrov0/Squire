# Squire: Vision

Squire is a companion to [mod-playerbots](https://github.com/mod-playerbots/mod-playerbots): bot control, neatly and seamlessly integrated into the Blizzard UI we all love.

## The problem

Playerbots are mostly driven by typed chat commands. You have to remember them, and their replies arrive as chat text.

## The goal

Commanding bots should feel like a feature Blizzard shipped with the game.

## Principles

- **Native first.** Build into the frames, menus and visual language players already know.
- **Seamless.** Common actions need no typed commands.
- **Chatless.** Addon and module talk over addon messages, never through visible chat.
- **A companion, not a replacement.** mod-playerbots provides the bots; Squire is how you work with them.

## Parts

- **Squire** (addon): the interface in the 3.3.5a client.
- **mod-squire** (module): the server side. The addon requires it.

## Non-goals

- Changing how bots think or fight.
- Replacing the Blizzard UI with a custom one.

## Open questions

- Which bot actions come first?
