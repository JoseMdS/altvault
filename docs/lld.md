---
status: granskad
ägare: JoseMdS
senast_granskad: 2026-11-29
krav: [AV-KRAV-001, AV-KRAV-002, AV-KRAV-003, AV-KRAV-004, AV-KRAV-005, AV-KRAV-006, AV-KRAV-008, AV-KRAV-009]
beslut: [ADR-0001, ADR-0002]
---

# LLD – AltVault

> Hur addonen är byggd, så att den kan ändras säkert. Uppdateras i samma PR som koden (Claude-skill: `lld-update`).
> Beskriver version 1.2.0.

## 1. Syfte och avgränsning
AltVault sparar vad varje karaktär har (väskor, bank, post, utrustning, guld) och gör det sökbart från alla karaktärer, även över två konton med synkskriptet. Addonen läser bara spelets egna API:er. Den flyttar inga föremål och pratar inte med någon server.

## 2. Komponenter och filer

| Del | Fil | Ansvar |
|---|---|---|
| Addon | `AltVault.toc` | Interface 16001 (WoW Forever), `SavedVariables: AltVaultDB` |
| Kärna och UI | `AltVault.lua` | Kompatibilitetshjälpare (`C_Container` eller gamla API:t), realmnamn (`RealmName`), skanning, sökning, tooltip-krokar, valvfönstret (sidopanel per konto, föremålsrutnät, sökruta), slash-kommandon, händelser. Delar hjälpfunktioner med de andra filerna via `ns` |
| Post | `Mail.lua` | Läser postlådan när den är öppen (`ScanMail`) → `mail`, `mailMoney`, `mailUpdated` |
| Minimapknapp | `Minimap.lua` | Knapp vid minimappen som kan dras; läge och synlighet i `AltVaultDB.minimap` |
| Reagenspanel | `Crafting.lua` | Panel bredvid yrkesfönstret med behov, innehav och vilka alts som har mer; av/på i `AltVaultDB.crafting`. Står som standard 40 px till höger om och 24 px under fönstrets övre högra hörn, fritt från stängknappen och flikraden. Kan dras (läget sparas per yrkesfönster i `AltVaultDB.craftingPos`), högerklick återställer. Reagensnamn som inte finns i klientens cache hämtas med `C_Item.GetItemNameByID`/`GetItemInfo`, och panelen ritas om när datan kommer |
| Synk | `sync/altvault-sync.lua` | Slår ihop `AltVaultDB` från alla konton i en WoW-installation |
| Synk (Mac) | `sync/Sync AltVault.command` | Dubbelklickbar start av synkskriptet |

## 3. Flöden

### Skanning i spelet
```mermaid
sequenceDiagram
    participant G as WoW-klienten
    participant A as AltVault.lua
    participant DB as AltVaultDB
    G->>A: PLAYER_LOGIN
    A->>DB: nyckel Namn-Realm (eller Namn om realmen är tom); flytta gammal post "Namn-"
    G->>A: BAG_UPDATE_DELAYED / PLAYER_EQUIPMENT_CHANGED / PLAYER_MONEY
    A->>A: QueueScan (samlar ihop händelser)
    A->>DB: UpdateBasics (klass, nivå, fraktion, guld, tid)
    A->>DB: ScanBags + ScanEquipped → chars[Namn-Realm].bags / equipped
    G->>A: BANKFRAME_OPENED / PLAYERBANKSLOTS_CHANGED
    A->>DB: ScanBank → chars[…].bank, bankUpdated
    G->>A: MAIL_SHOW / MAIL_INBOX_UPDATE (Mail.lua)
    A->>DB: ScanMail → chars[…].mail, mailMoney, mailUpdated
    G->>A: PLAYER_LOGOUT
    G->>DB: klienten skriver SavedVariables till disk
```

### Synk mellan konton (spelet stängt)
```mermaid
flowchart LR
    A[WTF/Account/A/SavedVariables/AltVault.lua] --> M[altvault-sync.lua<br/>slå ihop chars och items<br/>numrera konton]
    B[WTF/Account/B/SavedVariables/AltVault.lua] --> M
    M -->|per del: nyast tidsstämpel vinner| A
    M --> B
```
Skriptet vägrar köra om WoW är igång, eftersom klienten skriver över SavedVariables vid utloggning. Vilket konto som äger en karaktär läses från mappstrukturen `WTF/Account/<konto>/<server>/<Namn-Realm>`; eftersom Forever kan ge addons en tom realm matchas även på enbart namnet.

Ihopslagningen görs per del av karaktärsposten (`MergeChar`), så att ett konto med nyare bank men äldre väskor inte skriver över allt:

| Del | Tidsstämpel | Fält |
|---|---|---|
| Grunddata och väskor | `updated` | `class`, `race`, `sex`, `level`, `faction`, `money`, `bags`, `equipped` |
| Bank | `bankUpdated` | `bank` |
| Post | `mailUpdated` | `mail`, `mailMoney` |

Nycklarna `Namn-` (tom realm, sparad av 1.0/1.1) och `Namn` räknas som samma karaktär, och finns också `Namn-Realm` slås de ihop dit. Skriptet sparar kontolistan i `accounts` (mappordning i `WTF/Account`) och skriver `thisAccount` i varje kontos fil. Varje konto behåller sina egna inställningar (`minimap`, `crafting`); bara `chars` och `items` delas. Den gamla filen sparas som `AltVault.lua.sync-backup`.

## 4. Gränssnitt
| Kommando | Gör |
|---|---|
| `/vault` (`/altvault`) | Öppnar eller stänger valvfönstret: sidopanel med karaktärer grupperade per konto ("Account 1", "Account 2", … eller "This account" före första synken) med porträtt, nivå och guld; flikarna Bags/Bank/Mail visar vald karaktärs föremål som rutnät |
| `/vault <text>` | Söker föremål i alla karaktärers väskor, bank, post och utrustning |
| `/vault minimap` | Döljer eller visar minimapknappen |
| `/vault crafting` | Slår på eller av reagenspanelen |
| `/vault delete Namn-Realm` | Tar bort en karaktär |
| `/vault help` | Hjälp |
| Tooltip | Rader med antal per karaktär (väskor, bank, post) under varje föremål |
| Minimapknapp | Vänsterklick öppnar fönstret, högerklick visar karaktärer och guld, dra för att flytta |

`lua sync/altvault-sync.lua "<WoW-install>/_forever_"` kör synken.

## 5. Data
`AltVaultDB` (SavedVariables per konto):

```lua
AltVaultDB = {
  version = 2,                               -- addonen sätter 2, synkskriptet 1 (används inte ännu)
  items = { [itemId] = itemLink },           -- för namn och sökning
  chars = {
    ["Namn-Realm"] = {                       -- eller "Namn" när Forever ger tom realm
      class, race, sex, level, faction,      -- grunddata (race/sex för porträtt)
      money, updated,
      bags = { [itemId] = antal },
      equipped = { [itemId] = antal },
      bank = { [itemId] = antal }, bankUpdated,
      mail = { [itemId] = antal }, mailMoney, mailUpdated,
      account,                               -- kontomapp, sätts av synkskriptet
    },
  },
  accounts = { "KONTO_A", "KONTO_B" },       -- synkskriptet; ger "Account 1", "Account 2"
  thisAccount = "KONTO_A",                   -- synkskriptet; vilket konto filen tillhör
  minimap = { angle = 200, hide = false },   -- per konto
  crafting = true,                           -- per konto (false = panelen av)
  craftingPos = { [fönsternamn] = { x, y } }, -- per konto; reagenspanelens läge per yrkesfönster
}
```

## 6. Test och kvalitet
- Manuellt i spelet och med en fejkad WoW-miljö under Lua 5.1 (rökprov av skanning, sökning och kommandon).
- Alla `.lua`-filer kontrolleras med `luac -p` (syntax).
- Synkskriptet provat med Lua 5.4 på två fejkade konton.
- CI: `docs.yml` kontrollerar dokumentationen. Lua-tester i CI finns inte ännu.

## 7. Kända begränsningar och pågående arbete
- Prov i den riktiga spelklienten följs upp i [AV-KRAV-010](https://github.com/JoseMdS/altvault/issues/17).
- Realmnamnsfixen, kontoetiketterna och ihopslagningen per del saknar egna krav-issues.
- Posten syns först när karaktären har öppnat en brevlåda.
- Synken kräver Lua och har bara ett Mac-skript ([AV-KRAV-007](https://github.com/JoseMdS/altvault/issues/11)).
- Banken syns först när karaktären har besökt en bank.

## 8. Spårbarhet
| Krav | Var i koden | Test |
|---|---|---|
| [AV-KRAV-001](https://github.com/JoseMdS/altvault/issues/3) Väskor, bank, utrustning, guld | `AltVault.lua`: `RealmName`, `UpdateBasics`, `ScanBags`, `ScanEquipped`, `ScanBank` | rökprov |
| [AV-KRAV-002](https://github.com/JoseMdS/altvault/issues/4) Postlådan | `Mail.lua`: `ScanMail` | rökprov |
| [AV-KRAV-003](https://github.com/JoseMdS/altvault/issues/6) /vault och sökning | `AltVault.lua`: `Search`, `ShowSearch`, `Grouped`, `RefreshSidebar`, `ShowGrid`, `AccountLabel`, `SlashCmdList.ALTVAULT` | rökprov |
| [AV-KRAV-004](https://github.com/JoseMdS/altvault/issues/7) Antal i tooltips | `AltVault.lua`: `WhoHas`, `AddTooltipLines`, `HookTooltips` | rökprov |
| [AV-KRAV-005](https://github.com/JoseMdS/altvault/issues/9) Synk mellan konton | `sync/altvault-sync.lua`: `OwnerOf`, `Canon`, `MergeChar` | två fejkade konton |
| [AV-KRAV-006](https://github.com/JoseMdS/altvault/issues/10) Egna inställningar per konto | `sync/altvault-sync.lua`: `TextFor` | två fejkade konton |
| [AV-KRAV-008](https://github.com/JoseMdS/altvault/issues/14) Reagenspanel | `Crafting.lua`: `SelectedReagents`, `Line`, `Update`, `PlacePanel`, `SavePosition`, `ns.ToggleCraftingPanel` | rökprov |
| [AV-KRAV-009](https://github.com/JoseMdS/altvault/issues/16) Minimapknapp | `Minimap.lua`: `Create`, `Place`, `ns.ToggleMinimapButton` | rökprov |
