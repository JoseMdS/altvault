-- AltVault: track bags, bank, mail, equipped items and gold for every character.
-- Data lives in AltVaultDB (per-account SavedVariables). The sync script
-- (AltVault/sync/altvault-sync.lua) merges data between accounts and numbers them
-- ("Account 1", "Account 2", ...).

local ADDON, ns = ...
local DB
local playerKey
local bankOpen = false

------------------------------------------------------------------------
-- Compatibility helpers
------------------------------------------------------------------------
local BI = (Enum and Enum.BagIndex) or {}

local GetNumSlots = (C_Container and C_Container.GetContainerNumSlots) or GetContainerNumSlots

local function GetSlot(bag, slot)
  if C_Container and C_Container.GetContainerItemInfo then
    local info = C_Container.GetContainerItemInfo(bag, slot)
    if info then return info.itemID, info.stackCount, info.hyperlink end
    return nil
  end
  local _, count, _, _, _, _, link, _, _, id = GetContainerItemInfo(bag, slot)
  return id, count, link
end

local GetIcon = (C_Item and C_Item.GetItemIconByID) or GetItemIcon

local BAGS = { BI.Backpack or 0, BI.Bag_1 or 1, BI.Bag_2 or 2, BI.Bag_3 or 3, BI.Bag_4 or 4 }
if BI.ReagentBag then table.insert(BAGS, BI.ReagentBag) end
if BI.Keyring then table.insert(BAGS, BI.Keyring) end

local BANK = {}
if BI.CharacterBankTab_1 then
  for i = 1, 9 do
    local idx = BI["CharacterBankTab_" .. i]
    if idx then table.insert(BANK, idx) end
  end
else
  table.insert(BANK, BANK_CONTAINER or -1)
  for i = 1, (NUM_BANKBAGSLOTS or 7) do table.insert(BANK, (NUM_BAG_SLOTS or 4) + i) end
end

local LOCATIONS = { "bags", "bank", "mail", "equipped" }
local LOCATION_LABEL = { bags = "bags", bank = "bank", mail = "mail", equipped = "worn" }

------------------------------------------------------------------------
-- Formatting
------------------------------------------------------------------------
local function ClassColored(char, text)
  local c = char and char.class and RAID_CLASS_COLORS and RAID_CLASS_COLORS[char.class]
  if not c then return text end
  local hex = c.colorStr or string.format("ff%02x%02x%02x", c.r * 255, c.g * 255, c.b * 255)
  return "|c" .. hex .. text .. "|r"
end

local function Money(copper)
  copper = copper or 0
  local g = math.floor(copper / 10000)
  local s = math.floor((copper % 10000) / 100)
  local c = copper % 100
  return string.format("|cffffd700%dg|r |cffc7c7cf%ds|r |cffeda55f%dc|r", g, s, c)
end

local function Gold(copper)
  return string.format("|cffffd700%dg|r", math.floor((copper or 0) / 10000))
end

local function ShortName(key)
  return (key:match("^(.-)%-") or key)
end

local function Ago(t)
  if not t then return "never" end
  local d = time() - t
  if d < 60 then return "just now" end
  if d < 3600 then return math.floor(d / 60) .. "m ago" end
  if d < 86400 then return math.floor(d / 3600) .. "h ago" end
  return math.floor(d / 86400) .. "d ago"
end

-- Forever can return an empty realm name; try the other APIs before giving up.
local function RealmName()
  local r = GetNormalizedRealmName and GetNormalizedRealmName()
  if not r or r == "" then r = GetRealmName and GetRealmName() end
  if not r or r == "" then
    local _, rr = UnitFullName("player")
    r = rr
  end
  return r or ""
end

------------------------------------------------------------------------
-- Accounts: the sync script stores the account list (DB.accounts) and which
-- account this SavedVariables file belongs to (DB.thisAccount).
------------------------------------------------------------------------
local function AccountOf(char)
  return char.account or DB.thisAccount
end

local function AccountLabel(acc)
  if not acc then return "This account" end
  for i, name in ipairs(DB.accounts or {}) do
    if name == acc then return "Account " .. i end
  end
  return "Account ?"
end

------------------------------------------------------------------------
-- Scanning
------------------------------------------------------------------------
local function Remember(id, link)
  if id and link then DB.items[id] = link end
end

local function ScanContainers(list)
  local counts, slots = {}, 0
  for _, bag in ipairs(list) do
    local n = GetNumSlots(bag) or 0
    slots = slots + n
    for slot = 1, n do
      local id, count, link = GetSlot(bag, slot)
      if id then
        counts[id] = (counts[id] or 0) + (count or 1)
        Remember(id, link)
      end
    end
  end
  return counts, slots
end

local function ScanEquipped()
  local counts = {}
  for slot = 1, 19 do
    local id = GetInventoryItemID("player", slot)
    if id then
      counts[id] = (counts[id] or 0) + 1
      Remember(id, GetInventoryItemLink("player", slot))
    end
  end
  return counts
end

local function Me()
  local c = DB.chars[playerKey]
  if not c then
    c = {}
    DB.chars[playerKey] = c
  end
  return c
end

local function UpdateBasics()
  local c = Me()
  c.class = select(2, UnitClass("player"))
  c.race = select(2, UnitRace("player"))
  c.sex = UnitSex("player")
  c.level = UnitLevel("player")
  c.faction = UnitFactionGroup("player")
  c.money = GetMoney()
  c.updated = time()
  if DB.thisAccount then c.account = DB.thisAccount end
  -- Rested XP (kept growing while logged out, see RestedNow)
  c.xp, c.xpMax = UnitXP("player"), UnitXPMax("player")
  c.rested = GetXPExhaustion and GetXPExhaustion() or 0
  c.resting = IsResting and IsResting() and true or false
  -- Gold history: the last amount seen each day
  c.gold = c.gold or {}
  c.gold[date("%Y-%m-%d")] = c.money
  local cutoff = date("%Y-%m-%d", time() - 120 * 86400)
  for day in pairs(c.gold) do
    if day < cutoff then c.gold[day] = nil end
  end
end

-- Rested XP now, as a share of a level (0-1.5), counting time since the character logged out:
-- 5% of a level per 8 hours when resting (inn or city), a quarter of that elsewhere, at most 150%.
local MAX_LEVEL = 60
local function RestedNow(c)
  if not c.xpMax or c.xpMax == 0 or (c.level or 0) >= MAX_LEVEL then return nil end
  local rested = c.rested or 0
  if c.updated and c.updated ~= 0 then
    local hours = (time() - c.updated) / 3600
    if (DB.chars[playerKey] ~= c) then
      rested = rested + c.xpMax * 0.05 * (hours / 8) * (c.resting and 1 or 0.25)
    end
  end
  return math.min(rested / c.xpMax, 1.5)
end

local function ScanBags()
  local counts, slots = ScanContainers(BAGS)
  if slots == 0 then return end -- bags not readable (loading screen / logging out): keep the old snapshot
  local c = Me()
  c.bags = counts
  c.equipped = ScanEquipped()
  UpdateBasics()
end

local function ScanBank()
  if not bankOpen then return end
  local counts, slots = ScanContainers(BANK)
  if slots == 0 then return end -- bank not readable, keep the old snapshot
  local c = Me()
  c.bank = counts
  c.bankUpdated = time()
  UpdateBasics()
end

------------------------------------------------------------------------
-- Queries
------------------------------------------------------------------------
-- Returns total, { {key, char, where, count}, ... } for one itemID
local function WhoHas(id)
  local total, rows = 0, {}
  for key, char in pairs(DB.chars) do
    for _, loc in ipairs(LOCATIONS) do
      local n = char[loc] and char[loc][id]
      if n and n > 0 then
        total = total + n
        table.insert(rows, { key = key, char = char, where = loc, count = n })
      end
    end
  end
  table.sort(rows, function(a, b)
    if a.count ~= b.count then return a.count > b.count end
    return a.key < b.key
  end)
  return total, rows
end

local function NameOf(link)
  return link and link:match("%[(.-)%]")
end

local function Search(query)
  query = (query or ""):lower()
  local results = {}
  if query == "" then return results end
  for id, link in pairs(DB.items) do
    local name = NameOf(link)
    if name and name:lower():find(query, 1, true) then
      local total = WhoHas(id)
      if total > 0 then table.insert(results, { id = id, link = link, name = name, total = total }) end
    end
  end
  table.sort(results, function(a, b) return a.name < b.name end)
  return results
end

local function FindChar(name)
  if not name or name == "" then return nil end
  if DB.chars[name] then return name end
  name = (name:match("^([^%-]+)") or name):lower()
  local found
  for key in pairs(DB.chars) do
    if ShortName(key):lower() == name then
      if found then return nil end -- same name on two realms: ambiguous
      found = key
    end
  end
  return found
end

------------------------------------------------------------------------
-- Tooltip
------------------------------------------------------------------------
local function AddCrafterLines(tt, id)
  local list = ns.Crafters and ns.Crafters(id)
  if not list or #list == 0 then return false end
  local parts = {}
  for i, cr in ipairs(list) do
    if i > 4 then table.insert(parts, "...") break end
    table.insert(parts, ClassColored(cr.char, ShortName(cr.key)) .. " |cffaaaaaa(" .. cr.prof .. ")|r")
  end
  tt:AddLine("|cff33ff99AltVault|r can craft: " .. table.concat(parts, ", "), 1, 1, 1, true)
  return true
end

local function AddTooltipLines(tt, id)
  if not id or not DB then return end
  local total, rows = WhoHas(id)
  if total == 0 then
    if AddCrafterLines(tt, id) then tt:Show() end
    return
  end
  tt:AddLine(" ")
  tt:AddDoubleLine("|cff33ff99AltVault|r", "Total: " .. total, 1, 1, 1, 1, 1, 1)
  local per = {}
  local order = {}
  for _, r in ipairs(rows) do
    if not per[r.key] then
      per[r.key] = { char = r.char, parts = {}, n = 0 }
      table.insert(order, r.key)
    end
    per[r.key].n = per[r.key].n + r.count
    table.insert(per[r.key].parts, LOCATION_LABEL[r.where] .. " " .. r.count)
  end
  for _, key in ipairs(order) do
    local p = per[key]
    tt:AddDoubleLine(ClassColored(p.char, ShortName(key)), table.concat(p.parts, ", "), 1, 1, 1, 0.8, 0.8, 0.8)
  end
  AddCrafterLines(tt, id)
  tt:Show()
end

local function HookTooltips()
  if TooltipDataProcessor and Enum and Enum.TooltipDataType then
    TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, function(tt, data)
      if tt ~= GameTooltip and tt ~= ItemRefTooltip then return end
      AddTooltipLines(tt, data and data.id)
    end)
  else
    local function hook(tt)
      local _, link = tt:GetItem()
      local id = link and tonumber(link:match("item:(%d+)"))
      AddTooltipLines(tt, id)
    end
    GameTooltip:HookScript("OnTooltipSetItem", hook)
    ItemRefTooltip:HookScript("OnTooltipSetItem", hook)
  end
end

------------------------------------------------------------------------
-- Window: character sidebar grouped by account (left), bags/bank/mail (right)
------------------------------------------------------------------------
local frame
local selectedKey
local selectedTab = "bags"

local TABS = {
  { key = "bags", label = "Bags", icon = "Interface\\Icons\\INV_Misc_Bag_08" },
  { key = "bank", label = "Bank", icon = "Interface\\Icons\\INV_Box_02" },
  { key = "mail", label = "Mail", icon = "Interface\\Icons\\INV_Letter_15" },
  { key = "professions", label = "Professions", icon = "Interface\\Icons\\Trade_BlackSmithing" },
  { key = "gold", label = "Gold history (all characters)", icon = "Interface\\Icons\\INV_Misc_Coin_01" },
}

local CLASS_CIRCLES = "Interface\\TargetingFrame\\UI-Classes-Circles"
local RACE_ATLAS = { Scourge = "undead", NightElf = "nightelf", BloodElf = "bloodelf" }

-- Race/gender head icon when the client has it, otherwise the class icon.
local function SetPortrait(tex, char)
  if char.race and char.sex and C_Texture and C_Texture.GetAtlasInfo then
    local race = RACE_ATLAS[char.race] or char.race:lower()
    local atlas = "raceicon-" .. race .. "-" .. (char.sex == 3 and "female" or "male")
    if C_Texture.GetAtlasInfo(atlas) then
      tex:SetTexCoord(0, 1, 0, 1)
      tex:SetAtlas(atlas)
      return true
    end
  end
  tex:SetTexture(CLASS_CIRCLES)
  local co = CLASS_ICON_TCOORDS and char.class and CLASS_ICON_TCOORDS[char.class]
  if co then tex:SetTexCoord(unpack(co)) else tex:SetTexCoord(0, 1, 0, 1) end
  return false
end

local function SetClassBadge(tex, char, show)
  local co = CLASS_ICON_TCOORDS and char.class and CLASS_ICON_TCOORDS[char.class]
  if show and co then
    tex:SetTexture(CLASS_CIRCLES)
    tex:SetTexCoord(unpack(co))
    tex:Show()
  else
    tex:Hide()
  end
end

-- Characters grouped by account (Account 1, 2, ...), highest level first.
local function Grouped()
  local groups, byAcc = {}, {}
  for key, c in pairs(DB.chars) do
    local acc = AccountOf(c) or false
    if byAcc[acc] == nil then
      byAcc[acc] = { acc = acc or nil, keys = {}, money = 0 }
      table.insert(groups, byAcc[acc])
    end
    local g = byAcc[acc]
    table.insert(g.keys, key)
    g.money = g.money + (c.money or 0) + (c.mailMoney or 0)
  end
  local order = {}
  for i, name in ipairs(DB.accounts or {}) do order[name] = i end
  table.sort(groups, function(a, b) return (order[a.acc] or 99) < (order[b.acc] or 99) end)
  for _, g in ipairs(groups) do
    table.sort(g.keys, function(a, b)
      local la, lb = DB.chars[a].level or 0, DB.chars[b].level or 0
      if la ~= lb then return la > lb end
      return a < b
    end)
  end
  return groups
end

local RefreshContent

local function SelectChar(key)
  selectedKey = key
  frame.box:SetText("")
  frame.box:ClearFocus()
end

local function SidebarRow(i)
  local side = frame.side
  local row = side.rows[i]
  if row then return row end
  row = CreateFrame("Button", nil, side.child)
  row:SetSize(180, 40)
  row:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
  row.sel = row:CreateTexture(nil, "BACKGROUND")
  row.sel:SetAllPoints()
  row.sel:SetColorTexture(1, 0.82, 0, 0.18)
  row.portrait = row:CreateTexture(nil, "ARTWORK")
  row.portrait:SetSize(34, 34)
  row.portrait:SetPoint("LEFT", 4, 0)
  row.badge = row:CreateTexture(nil, "OVERLAY")
  row.badge:SetSize(15, 15)
  row.badge:SetPoint("BOTTOMRIGHT", row.portrait, "BOTTOMRIGHT", 3, -3)
  row.name = row:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  row.name:SetPoint("TOPLEFT", row.portrait, "TOPRIGHT", 8, -2)
  row.sub = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  row.sub:SetPoint("BOTTOMLEFT", row.portrait, "BOTTOMRIGHT", 8, 2)
  row:SetScript("OnClick", function(self)
    SelectChar(self.key)
    ns.Refresh()
  end)
  -- Hover: how old each part of this character's data is
  row:SetScript("OnEnter", function(self)
    local c = DB.chars[self.key]
    if not c then return end
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:SetText(ClassColored(c, ShortName(self.key)))
    GameTooltip:AddDoubleLine("Bags and gold", Ago(c.updated), 1, 1, 1, 0.8, 0.8, 0.8)
    GameTooltip:AddDoubleLine("Bank", c.bankUpdated and Ago(c.bankUpdated) or "not seen yet", 1, 1, 1, 0.8, 0.8, 0.8)
    GameTooltip:AddDoubleLine("Mail", c.mailUpdated and Ago(c.mailUpdated) or "not checked yet", 1, 1, 1, 0.8, 0.8, 0.8)
    GameTooltip:AddDoubleLine("Professions", c.profUpdated and Ago(c.profUpdated) or "not seen yet", 1, 1, 1, 0.8, 0.8, 0.8)
    local rested = RestedNow(c)
    if rested then
      GameTooltip:AddDoubleLine("Rested XP (estimate)", math.floor(rested * 100) .. "% of a level", 1, 1, 1, 0.6, 0.6, 1)
    end
    local soon = ns.MailExpiring and ns.MailExpiring(c) or {}
    if #soon > 0 then
      GameTooltip:AddLine(#soon .. " letter(s) with items or gold run out in " .. ns.DaysLeft(soon[1].t), 1, 0.4, 0.4, true)
    end
    GameTooltip:Show()
  end)
  row:SetScript("OnLeave", function() GameTooltip:Hide() end)
  side.rows[i] = row
  return row
end

local function RefreshSidebar()
  local side = frame.side
  for _, h in ipairs(side.headers) do h:Hide() end
  for _, r in ipairs(side.rows) do r:Hide() end
  local y, nh, nr, total = -4, 0, 0, 0
  for _, g in ipairs(Grouped()) do
    total = total + g.money
    nh = nh + 1
    local h = side.headers[nh]
    if not h then
      h = side.child:CreateFontString(nil, "OVERLAY", "GameFontNormal")
      h:SetJustifyH("LEFT")
      side.headers[nh] = h
    end
    h:ClearAllPoints()
    h:SetPoint("TOPLEFT", 6, y)
    h:SetText(AccountLabel(g.acc) .. "   " .. Gold(g.money))
    h:Show()
    y = y - 20
    for _, key in ipairs(g.keys) do
      local c = DB.chars[key]
      nr = nr + 1
      local row = SidebarRow(nr)
      row.key = key
      row:ClearAllPoints()
      row:SetPoint("TOPLEFT", 2, y)
      SetClassBadge(row.badge, c, SetPortrait(row.portrait, c))
      row.name:SetText(ClassColored(c, ShortName(key)) .. (key == playerKey and " |cff33ff99(you)|r" or ""))
      local rested = RestedNow(c)
      local soon = ns.MailExpiring and #ns.MailExpiring(c) > 0
      row.sub:SetText("|cffaaaaaa" .. (c.level and ("lvl " .. c.level) or "lvl ?") .. "|r  "
        .. (rested and rested > 0 and ("|cff9999ffR " .. math.floor(rested * 100) .. "%|r  ") or "")
        .. Gold(c.money) .. (soon and "  |cffff4040mail!|r" or ""))
      row.sel:SetShown(key == selectedKey)
      row:Show()
      y = y - 42
    end
    y = y - 8
  end
  side.child:SetHeight(-y + 4)
  frame.total:SetText("All characters: " .. Money(total))
end

-- Item grid -----------------------------------------------------------
local CELL, GAP, COLS = 36, 4, 10

local function QualityRGB(link)
  -- Forever links use "|cnIQ<quality>:" instead of a hex color
  local q = link and tonumber(link:match("|cnIQ(%d+):"))
  local qc = q and ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[q]
  if qc then return qc.r, qc.g, qc.b end
  local hex = link and link:match("|c%x%x(%x%x%x%x%x%x)")
  if not hex then return 0.3, 0.3, 0.3 end
  return tonumber(hex:sub(1, 2), 16) / 255, tonumber(hex:sub(3, 4), 16) / 255, tonumber(hex:sub(5, 6), 16) / 255
end

local function ItemButton(i)
  local grid = frame.grid
  local b = grid.buttons[i]
  if b then return b end
  b = CreateFrame("Button", nil, grid.child)
  b:SetSize(CELL, CELL)
  b.border = b:CreateTexture(nil, "BACKGROUND")
  b.border:SetAllPoints()
  b.icon = b:CreateTexture(nil, "ARTWORK")
  b.icon:SetPoint("TOPLEFT", 2, -2)
  b.icon:SetPoint("BOTTOMRIGHT", -2, 2)
  b.icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)
  b.count = b:CreateFontString(nil, "OVERLAY", "NumberFontNormal")
  b.count:SetPoint("BOTTOMRIGHT", -2, 2)
  b:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
  b:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    if self.link then GameTooltip:SetHyperlink(self.link) else GameTooltip:SetItemByID(self.id) end
    GameTooltip:Show()
  end)
  b:SetScript("OnLeave", function() GameTooltip:Hide() end)
  -- Shift-click links the item in chat, like a normal bag slot.
  b:SetScript("OnClick", function(self)
    if self.link and HandleModifiedItemClick then HandleModifiedItemClick(self.link) end
  end)
  grid.buttons[i] = b
  return b
end

local function ShowGrid(counts)
  local grid = frame.grid
  local list = {}
  for id, n in pairs(counts or {}) do
    local link = DB.items[id]
    table.insert(list, { id = id, n = n, link = link, name = NameOf(link) or ("item " .. id) })
  end
  table.sort(list, function(a, b) return a.name < b.name end)
  for i, it in ipairs(list) do
    local b = ItemButton(i)
    b.id, b.link = it.id, it.link
    b.icon:SetTexture(GetIcon(it.id) or "Interface\\Icons\\INV_Misc_QuestionMark")
    b.border:SetColorTexture(QualityRGB(it.link))
    b.count:SetText(it.n > 1 and it.n or "")
    b:ClearAllPoints()
    local col, row = (i - 1) % COLS, math.floor((i - 1) / COLS)
    b:SetPoint("TOPLEFT", 4 + col * (CELL + GAP), -4 - row * (CELL + GAP))
    b:Show()
  end
  for i = #list + 1, #grid.buttons do grid.buttons[i]:Hide() end
  grid.child:SetHeight(math.ceil(#list / COLS) * (CELL + GAP) + 8)
  grid:SetVerticalScroll(0)
  return #list
end

local function SetText(text, top)
  local t = frame.text
  top = top or 0
  t.body:ClearAllPoints()
  t.body:SetPoint("TOPLEFT", 4, -4 - top)
  t.body:SetText(text)
  t.child:SetHeight(t.body:GetStringHeight() + 20 + top)
  t:SetVerticalScroll(0)
  if top == 0 and ns.HideGoldChart then ns.HideGoldChart() end
end

local function ShowSearch(query)
  frame.grid:Hide()
  frame.text:Show()
  frame.header:SetText("Search: |cffffffff" .. query .. "|r")
  frame.status:SetText("")
  local results = Search(query)
  local recipes = ns.SearchRecipes and ns.SearchRecipes(query) or {}
  if #results == 0 and #recipes == 0 then
    SetText("|cff888888No matches for '" .. query .. "'.|r")
    return
  end
  local lines = {}
  if #recipes > 0 then
    table.insert(lines, "|cff33ff99Recipes|r")
    for i, rc in ipairs(recipes) do
      if i > 20 then table.insert(lines, "      |cff888888... " .. (#recipes - 20) .. " more|r") break end
      local link = rc.id and DB.items[rc.id]
      table.insert(lines, string.format("   %s  |cffaaaaaa%s:|r %s", link or ("|cffffffff" .. rc.recipe .. "|r"),
        rc.prof, ClassColored(rc.char, ShortName(rc.key))))
    end
    if #results > 0 then table.insert(lines, " ") table.insert(lines, "|cff33ff99Items|r") end
  end
  for i, r in ipairs(results) do
    if i > 60 then
      table.insert(lines, "|cff888888... " .. (#results - 60) .. " more, refine your search.|r")
      break
    end
    local icon = GetIcon(r.id)
    table.insert(lines, (icon and ("|T" .. icon .. ":16|t ") or "") .. r.link .. "  |cffffffffx" .. r.total .. "|r")
    local _, rows = WhoHas(r.id)
    for _, row in ipairs(rows) do
      table.insert(lines, string.format("      %s  |cffaaaaaa%s, %s|r  %d",
        ClassColored(row.char, ShortName(row.key)), AccountLabel(AccountOf(row.char)),
        LOCATION_LABEL[row.where], row.count))
    end
  end
  SetText(table.concat(lines, "\n"))
end

RefreshContent = function()
  for _, t in ipairs(frame.tabs) do t.sel:SetShown(t.key == selectedTab) end
  local query = frame.box:GetText()
  if query and query ~= "" then return ShowSearch(query) end

  frame.text:Hide()
  frame.grid:Show()
  local c = selectedKey and DB.chars[selectedKey]
  if not c then
    frame.header:SetText("")
    frame.status:SetText("|cff888888Pick a character on the left.|r")
    ShowGrid({})
    return
  end
  if selectedTab == "gold" then return ns.ShowGoldHistory() end
  local className = c.class and LOCALIZED_CLASS_NAMES_MALE and LOCALIZED_CLASS_NAMES_MALE[c.class] or ""
  frame.header:SetText(string.format("%s  |cffaaaaaalvl %s %s  -  %s|r   %s",
    ClassColored(c, ShortName(selectedKey)), c.level or "?", className,
    AccountLabel(AccountOf(c)), Money(c.money)))

  if selectedTab == "professions" then
    frame.grid:Hide()
    frame.text:Show()
    local lines, names = {}, {}
    for name in pairs(c.professions or {}) do table.insert(names, name) end
    table.sort(names)
    for _, name in ipairs(names) do
      local p = c.professions[name]
      local list, recipes = (c.recipes or {})[name], {}
      for recipe, id in pairs(list or {}) do table.insert(recipes, { name = recipe, id = id }) end
      table.sort(recipes, function(a, b) return a.name < b.name end)
      table.insert(lines, string.format("|cffffd100%s|r  |cffffffff%s/%s|r  |cffaaaaaa%s|r", name, p.rank or "?", p.max or "?",
        list and (#recipes .. " recipes") or "open the profession window once to record recipes"))
      for _, rc in ipairs(recipes) do
        local link = rc.id ~= 0 and DB.items[rc.id]
        table.insert(lines, "      " .. (link or ("|cffffffff" .. rc.name .. "|r")))
      end
      table.insert(lines, " ")
    end
    SetText(#lines > 0 and table.concat(lines, "\n")
      or "|cff888888No professions recorded yet: log in on this character.|r")
    frame.status:SetText("|cffaaaaaaProfessions " .. (c.profUpdated and ("updated " .. Ago(c.profUpdated)) or "not seen yet")
      .. ". Tooltips show who can craft an item.|r")
    return
  end
  local n = ShowGrid(c[selectedTab])
  local status
  if selectedTab == "bags" then
    status = n .. " different items, updated " .. Ago(c.updated)
  elseif selectedTab == "bank" then
    status = c.bankUpdated and (n .. " different items, bank seen " .. Ago(c.bankUpdated))
      or "Bank not seen yet: visit a banker on this character."
  elseif c.mailUpdated then
    status = n .. " different items + " .. Money(c.mailMoney) .. " in mail, checked " .. Ago(c.mailUpdated)
    local first = c.mailLetters and c.mailLetters[1]
    if first and first.t then
      local soon = first.t - time() < 3 * 86400
      status = status .. (soon and "|r  |cffff4040" or ", ") .. "first letter runs out in " .. ns.DaysLeft(first.t)
        .. (first.returned and " (deleted, not returned)" or "")
    end
  else
    status = "Mailbox not checked yet: open a mailbox on this character."
  end
  frame.status:SetText("|cffaaaaaa" .. status .. "|r")
end

local function CreateWindow()
  frame = CreateFrame("Frame", "AltVaultFrame", UIParent, "BasicFrameTemplateWithInset")
  frame:SetSize(720, 500)
  frame:SetPoint("CENTER")
  frame:SetMovable(true)
  frame:EnableMouse(true)
  frame:RegisterForDrag("LeftButton")
  frame:SetScript("OnDragStart", frame.StartMoving)
  frame:SetScript("OnDragStop", frame.StopMovingOrSizing)
  frame:SetFrameStrata("HIGH")
  frame:Hide()
  table.insert(UISpecialFrames, "AltVaultFrame")

  local title = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
  title:SetPoint("TOP", 0, -5)
  title:SetText("AltVault")

  -- Sidebar: characters by account
  local side = CreateFrame("ScrollFrame", nil, frame, "UIPanelScrollFrameTemplate")
  side:SetPoint("TOPLEFT", 10, -30)
  side:SetPoint("BOTTOMLEFT", 10, 30)
  side:SetWidth(186)
  side.child = CreateFrame("Frame", nil, side)
  side.child:SetSize(186, 10)
  side:SetScrollChild(side.child)
  side.headers, side.rows = {}, {}
  frame.side = side

  local divider = frame:CreateTexture(nil, "ARTWORK")
  divider:SetColorTexture(1, 1, 1, 0.12)
  divider:SetWidth(1)
  divider:SetPoint("TOPLEFT", 222, -30)
  divider:SetPoint("BOTTOMLEFT", 222, 10)

  frame.total = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  frame.total:SetPoint("BOTTOMLEFT", 14, 12)

  -- Right side: Bags / Bank / Mail icons, search box, header, content
  frame.tabs = {}
  for i, def in ipairs(TABS) do
    local t = CreateFrame("Button", nil, frame)
    t:SetSize(36, 36)
    t:SetPoint("TOPLEFT", 236 + (i - 1) * 46, -30)
    t.key = def.key
    local icon = t:CreateTexture(nil, "ARTWORK")
    icon:SetAllPoints()
    icon:SetTexture(def.icon)
    t:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
    t.sel = t:CreateTexture(nil, "OVERLAY")
    t.sel:SetPoint("TOPLEFT", -6, 6)
    t.sel:SetPoint("BOTTOMRIGHT", 6, -6)
    t.sel:SetTexture("Interface\\Buttons\\CheckButtonHilight")
    t.sel:SetBlendMode("ADD")
    t:SetScript("OnClick", function(self)
      selectedTab = self.key
      frame.box:SetText("")
      frame.box:ClearFocus()
      RefreshContent()
    end)
    t:SetScript("OnEnter", function(self)
      GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
      GameTooltip:SetText(def.label)
      GameTooltip:Show()
    end)
    t:SetScript("OnLeave", function() GameTooltip:Hide() end)
    frame.tabs[i] = t
  end

  local box = CreateFrame("EditBox", nil, frame, "InputBoxTemplate")
  box:SetSize(200, 22)
  box:SetPoint("TOPRIGHT", -18, -36)
  box:SetAutoFocus(false)
  local hint = box:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  hint:SetPoint("LEFT", 2, 0)
  hint:SetText("Search all characters")
  box:SetScript("OnTextChanged", function(self)
    hint:SetShown(self:GetText() == "")
    RefreshContent()
  end)
  box:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
  box:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
  frame.box = box

  frame.header = frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  frame.header:SetPoint("TOPLEFT", 236, -76)
  frame.header:SetPoint("RIGHT", -16, 0)
  frame.header:SetJustifyH("LEFT")

  frame.status = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  frame.status:SetPoint("BOTTOMLEFT", 236, 12)
  frame.status:SetPoint("RIGHT", -16, 0)
  frame.status:SetJustifyH("LEFT")

  local grid = CreateFrame("ScrollFrame", nil, frame, "UIPanelScrollFrameTemplate")
  grid:SetPoint("TOPLEFT", 232, -96)
  grid:SetPoint("BOTTOMRIGHT", -32, 30)
  grid.child = CreateFrame("Frame", nil, grid)
  grid.child:SetSize(COLS * (CELL + GAP) + 8, 10)
  grid:SetScrollChild(grid.child)
  grid.buttons = {}
  frame.grid = grid

  local text = CreateFrame("ScrollFrame", nil, frame, "UIPanelScrollFrameTemplate")
  text:SetPoint("TOPLEFT", 232, -96)
  text:SetPoint("BOTTOMRIGHT", -32, 30)
  text.child = CreateFrame("Frame", nil, text)
  text.child:SetSize(440, 10)
  text:SetScrollChild(text.child)
  text.body = text.child:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  text.body:SetPoint("TOPLEFT", 4, -4)
  text.body:SetWidth(430)
  text.body:SetJustifyH("LEFT")
  text.body:SetSpacing(3)
  text:Hide()
  frame.text = text
end

-- query: search text. noFocus: open without putting the cursor in the search box.
local function OpenWindow(query, noFocus)
  if not frame then CreateWindow() end
  if not (selectedKey and DB.chars[selectedKey]) then selectedKey = playerKey end
  frame:Show()
  frame.box:SetText(query or "")
  RefreshSidebar()
  RefreshContent()
  if (not query or query == "") and not noFocus then frame.box:SetFocus() end
end

-- Shared with Mail.lua, Minimap.lua and Crafting.lua
ns.GetDB = function() return DB end
ns.PlayerKey = function() return playerKey end
ns.Me = Me
ns.Remember = Remember
ns.WhoHas = WhoHas
ns.Money = Money
ns.ClassColored = ClassColored
ns.ShortName = ShortName
ns.Ago = Ago
ns.Gold = Gold
ns.SetText = function(text, top) SetText(text, top) end
ns.Frame = function() return frame end
ns.RestedNow = function(c) return RestedNow(c) end
ns.LocationLabel = function(where) return LOCATION_LABEL[where] or where end
ns.OpenWindow = OpenWindow
ns.ToggleWindow = function()
  if frame and frame:IsShown() then frame:Hide() else OpenWindow("") end
end
ns.Refresh = function()
  if frame and frame:IsShown() then
    RefreshSidebar()
    RefreshContent()
  end
end

------------------------------------------------------------------------
-- Slash commands
------------------------------------------------------------------------
SLASH_ALTVAULT1 = "/vault"
SLASH_ALTVAULT2 = "/altvault"
SlashCmdList.ALTVAULT = function(msg)
  msg = strtrim(msg or "")
  local cmd, rest = msg:match("^(%S+)%s*(.-)$")
  cmd = cmd and cmd:lower()
  if cmd == "delete" and rest ~= "" then
    local key = FindChar(rest)
    if key then
      DB.chars[key] = nil
      print("|cff33ff99AltVault|r: removed " .. key)
      ns.Refresh()
    else
      print("|cff33ff99AltVault|r: no character named '" .. rest .. "'")
    end
  elseif cmd == "minimap" and rest == "" then
    ns.ToggleMinimapButton()
  elseif cmd == "crafting" and rest == "" then
    ns.ToggleCraftingPanel()
  elseif cmd == "mailwarn" and rest == "" then
    DB.mailWarnings = (DB.mailWarnings == false)
    print("|cff33ff99AltVault|r: mail expiry warnings at login " .. (DB.mailWarnings and "on" or "off"))
  elseif cmd == "help" then
    print("|cff33ff99AltVault|r: /vault - open window | /vault <item or recipe> - search | /vault delete <name>")
    print("|cff33ff99AltVault|r: /vault minimap - hide/show minimap button | /vault crafting - reagent panel on/off")
    print("|cff33ff99AltVault|r: /vault mailwarn - mail expiry warnings at login on/off")
  elseif frame and frame:IsShown() and msg == "" then
    frame:Hide()
  else
    OpenWindow(msg)
  end
end

------------------------------------------------------------------------
-- Events
------------------------------------------------------------------------
local ev = CreateFrame("Frame")
ev:RegisterEvent("ADDON_LOADED")
ev:RegisterEvent("PLAYER_LOGIN")
ev:RegisterEvent("BAG_UPDATE_DELAYED")
ev:RegisterEvent("PLAYER_EQUIPMENT_CHANGED")
ev:RegisterEvent("BANKFRAME_OPENED")
ev:RegisterEvent("BANKFRAME_CLOSED")
ev:RegisterEvent("PLAYERBANKSLOTS_CHANGED")
ev:RegisterEvent("PLAYER_MONEY")
ev:RegisterEvent("PLAYER_LOGOUT")
pcall(ev.RegisterEvent, ev, "PLAYER_XP_UPDATE")
pcall(ev.RegisterEvent, ev, "UPDATE_EXHAUSTION")
pcall(ev.RegisterEvent, ev, "PLAYER_UPDATE_RESTING")
pcall(ev.RegisterEvent, ev, "PLAYER_LEVEL_UP")

local pending = false
local function QueueScan()
  if pending then return end
  pending = true
  C_Timer.After(0.5, function()
    pending = false
    ScanBags()
    ScanBank()
    ns.Refresh()
  end)
end

ev:SetScript("OnEvent", function(_, event, arg1)
  if event == "ADDON_LOADED" then
    if arg1 ~= ADDON then return end
    AltVaultDB = AltVaultDB or {}
    DB = AltVaultDB
    DB.chars = DB.chars or {}
    DB.items = DB.items or {}
    DB.version = 2
  elseif event == "PLAYER_LOGIN" then
    local name, realm = UnitName("player"), RealmName()
    playerKey = realm ~= "" and (name .. "-" .. realm) or name
    -- 1.0/1.1 saved "Name-" when Forever returned an empty realm: move that data to the new key.
    for _, old in ipairs({ name .. "-", name }) do
      if old ~= playerKey and DB.chars[old] then
        if not DB.chars[playerKey] then DB.chars[playerKey] = DB.chars[old] end
        DB.chars[old] = nil
      end
    end
    HookTooltips()
    ns.UpdateMinimapButton()
    C_Timer.After(3, function() ScanBags() ns.Refresh() end)
  elseif not playerKey then
    return
  elseif event == "BANKFRAME_OPENED" then
    bankOpen = true
    C_Timer.After(0.5, function() ScanBank() ns.Refresh() end)
  elseif event == "BANKFRAME_CLOSED" then
    bankOpen = false
  elseif event == "PLAYER_MONEY" or event == "PLAYER_XP_UPDATE" or event == "UPDATE_EXHAUSTION"
      or event == "PLAYER_UPDATE_RESTING" or event == "PLAYER_LEVEL_UP" then
    UpdateBasics()
    ns.Refresh()
  elseif event == "PLAYER_LOGOUT" then
    -- No scan here: while logging out the game reports empty bags and 0 gold,
    -- which used to wipe the snapshot. Bags are already saved on every change.
  else
    QueueScan()
  end
end)
