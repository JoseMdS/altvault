# AltVault

A World of Warcraft (WoW Forever) addon to search bags, bank and gold across all your characters — and across two accounts with the sync script.

## Features

- Tracks bags, bank, equipped items and gold for every character you log in.
- `/vault` opens the vault window:
  - **Sidebar:** your characters grouped by account ("Account 1", "Account 2", ...), each with a race/gender portrait (class icon as fallback), level and gold. Click one to select it.
  - **Bags / Bank / Mail icons:** show the selected character's bags, bank or mailbox as an item grid. Hover an item for its tooltip, shift-click to link it in chat.
  - **Search box:** searches every character on every account.
- Item tooltips show how many of that item each character holds.
- Mailbox contents: items and gold waiting in each character's mail are recorded whenever they open a mailbox, and count in searches, tooltips and gold totals.
- Minimap button: left-click opens search, right-click shows characters and gold, drag to move it. `/vault minimap` hides or shows it.
- Crafting panel: when a profession window is open, a panel beside it lists the selected recipe's reagents with how many you have (bags, bank, mail) and which alts hold more. `/vault crafting` turns it off or on.

## Install

Copy this folder to `Interface/AddOns/AltVault` in your WoW install (e.g. `/Applications/World of Warcraft/_forever_/Interface/AddOns/AltVault`), then log in to each character once so it gets recorded.

## Syncing two accounts

SavedVariables are per account, so each account only sees its own characters. The sync script merges AltVault data between all accounts in the install so every account sees every character. Each account keeps its own settings (minimap button position, crafting panel on/off). The sync also numbers the accounts (alphabetical folder order in `WTF/Account`) so the window can show "Account 1", "Account 2"; before the first sync every character is listed under "This account".

**Run it with the game closed** (WoW overwrites SavedVariables when you log out).

- Double-click `sync/Sync AltVault.command`, or
- run `lua sync/altvault-sync.lua "/Applications/World of Warcraft/_forever_"`

Requires `lua` (e.g. `brew install lua`).

## Dokumentation

Design (LLD), beslut (ADR) och krav finns i [`docs/`](docs/index.md) och i [issues](https://github.com/JoseMdS/altvault/issues). Arbetssättet beskrivs i [dev-portal](https://github.com/JoseMdS/dev-portal).
