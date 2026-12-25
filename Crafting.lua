-- AltVault crafting panel: while a profession window is open, a panel beside it lists
-- the selected recipe's reagents with how many you have, what's in your bank/mail,
-- and which alts are holding more.

local ADDON, ns = ...

local panel, lastSig
local PlacePanel
local THROTTLE = 0.25

-- Retail-style, Classic trade skill and Classic enchanting windows (whichever this client has).
local HOSTS = { "ProfessionsFrame", "TradeSkillFrame", "CraftFrame" }

local function VisibleHost()
  for _, name in ipairs(HOSTS) do
    local f = _G[name]
    if f and f.IsShown and f:IsShown() then return f end
  end
end

local function IDFromLink(link) return link and tonumber(link:match("item:(%d+)")) end

-- Returns recipe name and { {id=, need=, name=}, ... } for the selected recipe.
local function SelectedReagents(host)
  local list, title = {}, nil
  if host == TradeSkillFrame and GetTradeSkillSelectionIndex then
    local i = GetTradeSkillSelectionIndex()
    if not i or i == 0 then return end
    title = GetTradeSkillInfo(i)
    for r = 1, (GetTradeSkillNumReagents(i) or 0) do
      local name, _, need = GetTradeSkillReagentInfo(i, r)
      local id = IDFromLink(GetTradeSkillReagentItemLink(i, r))
      if id then table.insert(list, { id = id, need = need or 1, name = name }) end
    end
  elseif host == CraftFrame and GetCraftSelectionIndex then
    local i = GetCraftSelectionIndex()
    if not i or i == 0 then return end
    title = GetCraftInfo(i)
    for r = 1, (GetCraftNumReagents(i) or 0) do
      local name, _, need = GetCraftReagentInfo(i, r)
      local id = IDFromLink(GetCraftReagentItemLink(i, r))
      if id then table.insert(list, { id = id, need = need or 1, name = name }) end
    end
  elseif host == ProfessionsFrame and C_TradeSkillUI and C_TradeSkillUI.GetRecipeSchematic then
    local form = host.CraftingPage and host.CraftingPage.SchematicForm
    local info = form and form.GetRecipeInfo and form:GetRecipeInfo()
    if not info or not info.recipeID then return end
    title = info.name
    local schematic = C_TradeSkillUI.GetRecipeSchematic(info.recipeID, false)
    for _, slot in ipairs(schematic and schematic.reagentSlotSchematics or {}) do
      local reagent = slot.reagents and slot.reagents[1]
      if reagent and reagent.itemID then
        table.insert(list, { id = reagent.itemID, need = slot.quantityRequired or 1 })
      end
    end
  end
  return title, list
end

local function Line(r)
  local _, rows = ns.WhoHas(r.id)
  local me = ns.PlayerKey()
  local mine, alts, altParts = {}, 0, {}
  local perAlt, order = {}, {}
  for _, row in ipairs(rows) do
    if row.key == me then
      table.insert(mine, ns.LocationLabel(row.where) .. " " .. row.count)
    else
      alts = alts + row.count
      if not perAlt[row.key] then perAlt[row.key] = { char = row.char, n = 0 }; table.insert(order, row.key) end
      perAlt[row.key].n = perAlt[row.key].n + row.count
    end
  end
  table.sort(order, function(a, b) return perAlt[a].n > perAlt[b].n end)
  for i, key in ipairs(order) do
    if i > 3 then table.insert(altParts, "...") break end
    table.insert(altParts, ns.ClassColored(perAlt[key].char, ns.ShortName(key)) .. " " .. perAlt[key].n)
  end
  local icon = (C_Item and C_Item.GetItemIconByID or GetItemIcon)(r.id)
  local link = ns.GetDB().items[r.id]
  local name = (link and link:match("%[(.-)%]")) or r.name
    or (C_Item and C_Item.GetItemNameByID and C_Item.GetItemNameByID(r.id))
    or (GetItemInfo and GetItemInfo(r.id))
  if not name then
    -- Not in the client's item cache yet: ask for it and redraw when it arrives.
    if C_Item and C_Item.RequestLoadItemDataByID then C_Item.RequestLoadItemDataByID(r.id) end
    panel.dirty = true
    name = "item " .. r.id
  end
  local text = string.format("%s|cffffffff%s|r |cffaaaaaax%d|r", icon and ("|T" .. icon .. ":14|t ") or "", name, r.need)
  text = text .. "\n      |cff88ccffYou:|r " .. (#mine > 0 and table.concat(mine, ", ") or "|cff888888none|r")
  if alts > 0 then
    text = text .. "\n      |cffffcc66Alts " .. alts .. ":|r " .. table.concat(altParts, ", ")
  end
  return text
end

local function Render(title, list)
  local lines = { "|cff33ff99AltVault|r  " .. (title or "") }
  if #list == 0 then table.insert(lines, "|cff888888No reagents.|r") end
  for _, r in ipairs(list) do table.insert(lines, Line(r)) end
  panel.text:SetText(table.concat(lines, "\n"))
  panel.list = list
  -- "Ask alts" only when you're short of something an alt has
  local canAsk = false
  for _, r in ipairs(list) do
    local total, rows = ns.WhoHas(r.id)
    local mine = 0
    for _, row in ipairs(rows) do if row.key == ns.PlayerKey() then mine = mine + row.count end end
    if mine < r.need and total > mine then canAsk = true break end
  end
  panel.ask:SetShown(canAsk)
  panel:SetHeight(panel.text:GetStringHeight() + 20 + (canAsk and 26 or 0))
end

-- Default spot: clear of the window's close button and the tab strip on its right edge.
local DEFAULT_X, DEFAULT_Y = 40, -24

local function Offsets()
  local db = ns.GetDB()
  db.craftingPos = db.craftingPos or {}
  return db.craftingPos
end

PlacePanel = function()
  local host = panel.host
  if not host then return end
  local pos = Offsets()[host:GetName() or "?"]
  panel:ClearAllPoints()
  panel:SetPoint("TOPLEFT", host, "TOPRIGHT", pos and pos[1] or DEFAULT_X, pos and pos[2] or DEFAULT_Y)
end

local function SavePosition()
  local host = panel.host
  if not host then return end
  local x = panel:GetLeft() - host:GetRight()
  local y = panel:GetTop() - host:GetTop()
  Offsets()[host:GetName() or "?"] = { math.floor(x + 0.5), math.floor(y + 0.5) }
  PlacePanel()
end

local function Update()
  if not ns.GetDB() or ns.GetDB().crafting == false then panel:Hide() return end
  local host = VisibleHost()
  if not host then panel:Hide(); lastSig = nil; return end
  local ok, title, list = pcall(SelectedReagents, host)
  if not ok or not list then panel:Hide(); lastSig = nil; return end
  local sig = tostring(host) .. (title or "")
  for _, r in ipairs(list) do sig = sig .. ":" .. r.id end
  if panel.host ~= host then
    panel.host = host
    PlacePanel()
  end
  panel:Show()
  if sig ~= lastSig or panel.dirty then
    lastSig, panel.dirty = sig, false
    Render(title, list)
  end
end

local function Create()
  panel = CreateFrame("Frame", "AltVaultCraftingPanel", UIParent, "BackdropTemplate")
  panel:SetWidth(250)
  panel:SetFrameStrata("HIGH")
  if panel.SetBackdrop then
    panel:SetBackdrop({
      bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
      edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
      tile = true, tileSize = 16, edgeSize = 14,
      insets = { left = 3, right = 3, top = 3, bottom = 3 },
    })
    panel:SetBackdropColor(0, 0, 0, 0.85)
  end
  panel.text = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  panel.text:SetPoint("TOPLEFT", 10, -10)
  -- Drag to move it (the spot is remembered per profession window); right-click puts it back.
  panel:EnableMouse(true)
  panel:SetMovable(true)
  panel:SetClampedToScreen(true)
  panel:RegisterForDrag("LeftButton")
  panel:SetScript("OnDragStart", panel.StartMoving)
  panel:SetScript("OnDragStop", function(self)
    self:StopMovingOrSizing()
    self:SetUserPlaced(false) -- AltVault keeps the position itself
    SavePosition()
  end)
  panel:SetScript("OnMouseUp", function(self, button)
    if button == "RightButton" and self.host then
      Offsets()[self.host:GetName() or "?"] = nil
      PlacePanel()
    end
  end)
  -- Ask your alts to mail what you're short of (shift-click: enough for 5 crafts)
  panel.ask = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
  panel.ask:SetSize(120, 20)
  panel.ask:SetPoint("BOTTOMLEFT", 8, 8)
  panel.ask:SetText("Ask alts")
  panel.ask:SetScript("OnClick", function()
    local crafts = IsShiftKeyDown() and 5 or 1
    local asked = ns.RequestReagents(panel.list, crafts)
    if #asked == 0 then
      print("|cff33ff99AltVault|r: nothing to ask for: you have enough, or no alt has it.")
      return
    end
    local parts = {}
    for _, a in ipairs(asked) do
      local link = ns.GetDB().items[a.id]
      table.insert(parts, ns.ShortName(a.from) .. " " .. a.count .. "x " .. ((link and link:match("%[(.-)%]")) or ("item " .. a.id)))
    end
    print("|cff33ff99AltVault|r: asked " .. table.concat(parts, ", ")
      .. ". Next time they open a mailbox, AltVault fills in the mail to you.")
  end)
  panel.ask:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:SetText("Ask alts")
    GameTooltip:AddLine("Saves a request for the reagents you're short of. When an alt that has them opens a mailbox, AltVault fills in the mail to you. Shift-click asks for enough for 5 crafts.", 1, 1, 1, true)
    GameTooltip:Show()
  end)
  panel.ask:SetScript("OnLeave", function() GameTooltip:Hide() end)
  panel.ask:Hide()
  panel.text:SetWidth(230)
  panel.text:SetJustifyH("LEFT")
  panel.text:SetSpacing(2)
  panel:Hide()
end

-- A tiny always-on watcher; it does almost nothing while no profession window is open.
local watcher = CreateFrame("Frame")
local elapsed = 0
watcher:SetScript("OnUpdate", function(_, dt)
  elapsed = elapsed + dt
  if elapsed < THROTTLE then return end
  elapsed = 0
  if not ns.GetDB() then return end
  if not panel then
    if not VisibleHost() then return end
    Create()
  end
  Update()
end)

-- Bag changes while crafting: redraw counts.
watcher:RegisterEvent("BAG_UPDATE_DELAYED")
watcher:SetScript("OnEvent", function() if panel then panel.dirty = true end end)

function ns.ToggleCraftingPanel()
  local db = ns.GetDB()
  db.crafting = (db.crafting == false)
  print("|cff33ff99AltVault|r: crafting reagent panel " .. (db.crafting and "on" or "off"))
end
