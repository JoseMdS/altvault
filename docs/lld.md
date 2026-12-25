---
status: granskad
ägare: JoseMdS
senast_granskad: 2026-12-25
krav: [AV-KRAV-001, AV-KRAV-002, AV-KRAV-003, AV-KRAV-004, AV-KRAV-005, AV-KRAV-006, AV-KRAV-008, AV-KRAV-009, AV-KRAV-011, AV-KRAV-012, AV-KRAV-013, AV-KRAV-014, AV-KRAV-015]
beslut: [ADR-0001, ADR-0002]
---

# LLD – AltVault

> Hur addonen är byggd, så att den kan ändras säkert. Uppdateras i samma PR som koden (Claude-skill: `lld-update`).
> Beskriver version 1.3.0.

## 1. Syfte och avgränsning
AltVault sparar vad varje karaktär har (väskor, bank, post, utrustning, guld, yrken och recept) och gör det sökbart från alla karaktärer, även över två konton med synkskriptet. Addonen läser bara spelets egna API:er och pratar inte med någon server. Det enda den flyttar är bilagor till ett brev, och bara när spelaren klickar "Fill in mail".

## 2. Komponenter och filer

| Del | Fil | Ansvar |
|---|---|---|
| Addon | `AltVault.toc` | Interface 16001 (WoW Forever), `SavedVariables: AltVaultDB` |
| Kärna och UI | `AltVault.lua` | Kompatibilitetshjälpare (`C_Container` eller gamla API:t), realmnamn (`RealmName`), skanning, rested XP och guld per dag (`UpdateBasics`, `RestedNow`), sökning (föremål och recept), tooltip-krokar (antal och "can craft"), valvfönstret (sidopanel per konto med rested XP, `mail!` och ålder i tooltip; flikarna Bags/Bank/Mail/Professions/Gold history; sökruta), slash-kommandon, händelser. Delar hjälpfunktioner med de andra filerna via `ns` |
| Post | `Mail.lua` | Läser postlådan när den är öppen (`ScanMail`) → `mail`, `mailMoney`, `mailLetters` (när varje brev med innehåll går ut), `mailUpdated`. `ns.MailExpiring`, varning vid inloggning (3 dagar) |
| Yrken | `Professions.lua` | Nivåer vid inloggning och `SKILL_LINES_CHANGED` (`GetProfessions` eller `GetSkillLineInfo`), recept när yrkesfönstret är öppet (`C_TradeSkillUI` eller Classic `GetTradeSkillInfo`/`GetCraftInfo`), slås ihop med tidigare. Index föremål → vem som kan tillverka (`ns.Crafters`), `ns.SearchRecipes` |
| Guldhistorik | `Gold.lua` | Fliken Gold history: 30-dagars diagram (texturer) över totalen och förändring per karaktär från `chars[…].gold` |
| Reagensbegäran | `Requests.lua` | `ns.RequestReagents` (från reagenspanelens "Ask alts"), panel bredvid postfönstret med "Fill in mail" (mottagare, ämne, text, bilagor via `PickupContainerItem`/`SplitContainerItem` + `ClickSendMailItemButton`) och "Skip"; `MAIL_SEND_SUCCESS` stänger begäran |
| Minimapknapp | `Minimap.lua` | Knapp vid minimappen som kan dras; läge och synlighet i `AltVaultDB.minimap` |
| Reagenspanel | `Crafting.lua` | Panel bredvid yrkesfönstret med behov, innehav och vilka alts som har mer, och knappen "Ask alts" när du saknar något en alt har; av/på i `AltVaultDB.crafting`. Står som standard 40 px till höger om och 24 px under fönstrets övre högra hörn, fritt från stängknappen och flikraden. Kan dras (läget sparas per yrkesfönster i `AltVaultDB.craftingPos`), högerklick återställer. Reagensnamn som inte finns i klientens cache hämtas med `C_Item.GetItemNameByID`/`GetItemInfo`, och panelen ritas om när datan kommer |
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
| Grunddata och väskor | `updated` | `class`, `race`, `sex`, `level`, `faction`, `money`, `bags`, `equipped`, `xp`, `xpMax`, `rested`, `resting` |
| Bank | `bankUpdated` | `bank` |
| Post | `mailUpdated` | `mail`, `mailMoney`, `mailLetters` |
| Yrken | `profUpdated` | `professions`, `recipes` |
| Guldhistorik | – | `gold`: alla dagar från båda sidor; samma dag tar posten med nyast `updated` |

Nycklarna `Namn-` (tom realm, sparad av 1.0/1.1) och `Namn` räknas som samma karaktär, och finns också `Namn-Realm` slås de ihop dit. Skriptet sparar kontolistan i `accounts` (mappordning i `WTF/Account`) och skriver `thisAccount` i varje kontos fil. Reagensbegäran (`requests`) slås ihop per nyckel, nyast `t` vinner, så en klar begäran (`done`) inte kommer tillbaka. Varje konto behåller sina egna inställningar (`minimap`, `crafting`, `craftingPos`, `mailWarnings`); `chars`, `items` och `requests` delas. Den gamla filen sparas som `AltVault.lua.sync-backup`.

## 4. Gränssnitt
| Kommando | Gör |
|---|---|
| `/vault` (`/altvault`) | Öppnar eller stänger valvfönstret: sidopanel med karaktärer grupperade per konto ("Account 1", "Account 2", … eller "This account" före första synken) med porträtt, nivå och guld; flikarna Bags/Bank/Mail visar vald karaktärs föremål som rutnät |
| `/vault <text>` | Söker föremål i alla karaktärers väskor, bank, post och utrustning, och recept |
| `/vault mailwarn` | Slår på eller av varningen vid inloggning för post som går ut |
| `/vault minimap` | Döljer eller visar minimapknappen |
| `/vault crafting` | Slår på eller av reagenspanelen |
| `/vault delete Namn-Realm` | Tar bort en karaktär |
| `/vault help` | Hjälp |
| Tooltip | Rader med antal per karaktär (väskor, bank, post) under varje föremål, och vilka karaktärer som kan tillverka det |
| Reagenspanel | "Ask alts" (shift: 5 tillverkningar) |
| Postfönstret | Panel med begäran till den här karaktären: "Fill in mail", "Skip" |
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
      mailLetters = { { t, items, money, returned, from } }, -- brev med innehåll, när de går ut (max 50)
      xp, xpMax, rested, resting,            -- för uppskattad rested XP (RestedNow)
      gold = { ["YYYY-MM-DD"] = koppar },    -- senaste guld varje dag, 120 dagar
      professions = { [yrke] = { rank, max, recipesSeen } }, profUpdated,
      recipes = { [yrke] = { [receptnamn] = itemId eller 0 } },
      account,                               -- kontomapp, sätts av synkskriptet
    },
  },
  accounts = { "KONTO_A", "KONTO_B" },       -- synkskriptet; ger "Account 1", "Account 2"
  thisAccount = "KONTO_A",                   -- synkskriptet; vilket konto filen tillhör
  minimap = { angle = 200, hide = false },   -- per konto
  crafting = true,                           -- per konto (false = panelen av)
  craftingPos = { [fönsternamn] = { x, y } }, -- per konto; reagenspanelens läge per yrkesfönster
  mailWarnings = true,                       -- per konto (false = ingen varning vid inloggning)
  requests = {                               -- delas av synken
    ["FrånNamn-Realm"] = { ["TillNamn-Realm|itemId"] = { to, id, count, t, done } },
  },
}
```

## 6. Test och kvalitet
- Manuellt i spelet och med en fejkad WoW-miljö under Lua 5.1 (rökprov av skanning, sökning och kommandon).
- Alla `.lua`-filer kontrolleras med `luac -p` (syntax).
- Synkskriptet provat med Lua 5.4 på två fejkade konton.
- CI: `docs.yml` kontrollerar dokumentationen. Lua-tester i CI finns inte ännu.

## 7. Kända begränsningar och pågående arbete
- 1.3.0 är inte provad i den riktiga spelklienten ännu (yrkes-API:t och bilagor i posten är mest osäkra).
- Recept syns först när karaktären har öppnat yrkesfönstret. Enchanting i Classic (`CraftFrame`) ger inget föremål, så de recepten syns i listan men inte i tooltips.
- Rested XP är en uppskattning (5 % av en nivå per 8 timmar vilande, en fjärdedel annars, högst 150 %).
- Guldhistoriken börjar när 1.3.0 installeras; andra kontots karaktärer uppdateras vid synk.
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
| [AV-KRAV-011](https://github.com/JoseMdS/altvault/issues/21) Yrken och recept | `Professions.lua`; `AltVault.lua`: `AddCrafterLines`, fliken Professions, receptsökning | rökprov, synk |
| [AV-KRAV-012](https://github.com/JoseMdS/altvault/issues/22) Be alts om reagenser | `Requests.lua`; `Crafting.lua`: "Ask alts"; synk: `MergeRequests` | rökprov, synk |
| [AV-KRAV-013](https://github.com/JoseMdS/altvault/issues/23) Rested XP och dataålder | `AltVault.lua`: `UpdateBasics`, `RestedNow`, sidopanelens tooltip | rökprov |
| [AV-KRAV-014](https://github.com/JoseMdS/altvault/issues/24) Post som går ut | `Mail.lua`: `ScanMail`, `ns.MailExpiring`, `WarnAtLogin` | rökprov |
| [AV-KRAV-015](https://github.com/JoseMdS/altvault/issues/25) Guldhistorik | `AltVault.lua`: `UpdateBasics`; `Gold.lua` | rökprov, synk |
