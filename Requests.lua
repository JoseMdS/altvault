-- AltVault reagent requests: from the crafting panel, ask your alts for the reagents you're short of.
-- The request is saved (and shared with your other account by the sync script). When an alt that
-- was asked opens a mailbox, a panel beside the mail window lists what to send, and one click fills
-- in the recipient, subject and attachments. Sending the mail clears the request.
--
-- DB.requests[fromKey]["toKey|itemID"] = { to, id, count, t, done }
-- (done = true is kept for a while so the sync doesn't bring a finished request back)

local ADDON, ns = ...

local KEEP_DONE = 30 * 86400
local SUBJECT = "AltVault: reagents"

local function Requests()
  local db = ns.GetDB()
  db.requests = db.requests or {}
  return db.requests
end

local function ItemName(id)
  local link = ns.GetDB().items[id]
  return (link and link:match("%[(.-)%]"))
    or (C_Item and C_Item.GetItemNameByID and C_Item.GetItemNameByID(id))
    or (GetItemInfo and GetItemInfo(id)) or ("item " .. id)
end

-- How many of an item a character holds, per place
local function Holding(key, id)
  local c = ns.GetDB().chars[key]
  if not c then return 0, 0 end
  local bags = (c.bags and c.bags[id] or 0)
  return bags, bags + (c.bank and c.bank[id] or 0) + (c.mail and c.mail[id] or 0)
end

-- reagents: { {id, need}, ... } for one craft. crafts: how many crafts to ask for.
-- Returns a list of { from, id, count } that was requested.
function ns.RequestReagents(reagents, crafts)
  local me = ns.PlayerKey()
  local asked = {}
  for _, r in ipairs(reagents or {}) do
    local _, mine = Holding(me, r.id)
    local short = r.need * (crafts or 1) - mine
    if short > 0 then
      local _, rows = ns.WhoHas(r.id)
      local perAlt, order = {}, {}
      for _, row in ipairs(rows) do
        if row.key ~= me and row.where ~= "equipped" then
          if not perAlt[row.key] then perAlt[row.key] = 0 table.insert(order, row.key) end
          perAlt[row.key] = perAlt[row.key] + row.count
        end
      end
      table.sort(order, function(a, b) return perAlt[a] > perAlt[b] end)
      for _, from in ipairs(order) do
        if short <= 0 then break end
        local n = math.min(short, perAlt[from])
        local list = Requests()[from] or {}
        Requests()[from] = list
        local k = me .. "|" .. r.id
        local cur = list[k]
        local count = (cur and not cur.done) and math.max(cur.count, n) or n
        list[k] = { to = me, id = r.id, count = count, t = time() }
        table.insert(asked, { from = from, id = r.id, count = n })
        short = short - n
      end
    end
  end
  return asked
end

-- Open requests to send from this character: { [toKey] = { {id, count, k}, ... } }
local function OpenFor(from)
  local out = {}
  for k, r in pairs(Requests()[from] or {}) do
    if not r.done then
      out[r.to] = out[r.to] or {}
      table.insert(out[r.to], { id = r.id, count = r.count, k = k })
    end
  end
  return out
end
ns.OpenRequestsFor = OpenFor

local function Cleanup()
  local now = time()
  for from, list in pairs(Requests()) do
    for k, r in pairs(list) do
      if r.done and now - (r.t or 0) > KEEP_DONE then list[k] = nil end
    end
    if next(list) == nil then Requests()[from] = nil end
  end
end

------------------------------------------------------------------------
-- Filling in the send-mail form
------------------------------------------------------------------------
local GetNumSlots = C_Container and C_Container.GetContainerNumSlots or GetContainerNumSlots
local function SlotInfo(bag, slot)
  if C_Container and C_Container.GetContainerItemInfo then
    local info = C_Container.GetContainerItemInfo(bag, slot)
    if info then return info.itemID, info.stackCount, info.isLocked end
    return nil
  end
  local _, count, locked, _, _, _, _, _, _, id = GetContainerItemInfo(bag, slot)
  return id, count, locked
end
local Pickup = C_Container and C_Container.PickupContainerItem or PickupContainerItem
local Split = C_Container and C_Container.SplitContainerItem or SplitContainerItem

local function FreeAttachSlot()
  for i = 1, (ATTACHMENTS_MAX_SEND or 12) do
    if not GetSendMailItem(i) then return i end
  end
end

-- Attach `count` of an item from the bags (whole stacks, splitting the last one). Returns how many.
local function Attach(id, count)
  local left = count
  for bag = 0, 4 do
    for slot = 1, (GetNumSlots(bag) or 0) do
      if left <= 0 then return count end
      local itemID, stack, locked = SlotInfo(bag, slot)
      if itemID == id and not locked then
        local free = FreeAttachSlot()
        if not free then return count - left end
        if stack <= left then
          Pickup(bag, slot)
          left = left - stack
        else
          Split(bag, slot, left)
          left = 0
        end
        ClickSendMailItemButton(free)
        if CursorHasItem and CursorHasItem() then ClearCursor() return count - left end
      end
    end
  end
  return count - left
end

local function ShowSendTab()
  if MailFrameTab2 and MailFrameTab_OnClick then
    MailFrameTab_OnClick(MailFrameTab2, 2)
  elseif MailFrameTab2 then
    MailFrameTab2:Click()
  end
end

local lastFill, sentTo
if hooksecurefunc and SendMail then
  hooksecurefunc("SendMail", function(name) sentTo = name and name:lower() end)
end
local function Fill(to, items)
  ShowSendTab()
  if not SendMailNameEditBox then return end
  SendMailNameEditBox:SetText(ns.ShortName(to))
  if SendMailSubjectEditBox then SendMailSubjectEditBox:SetText(SUBJECT) end
  local lines, short = {}, {}
  for _, it in ipairs(items) do
    local bags = Holding(ns.PlayerKey(), it.id)
    local n = math.min(it.count, bags)
    local ok, done = true, 0
    if n > 0 then ok, done = pcall(Attach, it.id, n) end
    if not ok then done = 0 end
    table.insert(lines, it.count .. "x " .. ItemName(it.id))
    if done < it.count then
      table.insert(short, (it.count - done) .. "x " .. ItemName(it.id))
    end
  end
  local body = SendMailBodyEditBox
  if body and body.SetText then body:SetText("Requested from AltVault:\n" .. table.concat(lines, "\n")) end
  lastFill = { to = to, items = items }
  if #short > 0 then
    print("|cff33ff99AltVault|r: couldn't attach " .. table.concat(short, ", ")
      .. " (not in your bags, or the mail is full). Get them from the bank and click again, or attach them yourself.")
  end
end

------------------------------------------------------------------------
-- Panel beside the mail window
------------------------------------------------------------------------
local panel
local function Create()
  panel = CreateFrame("Frame", "AltVaultRequestsPanel", UIParent, "BackdropTemplate")
  panel:SetWidth(240)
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
  panel.title = panel:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  panel.title:SetPoint("TOPLEFT", 10, -10)
  panel.title:SetText("|cff33ff99AltVault|r  Your alts asked for")
  panel.rows = {}
  panel:Hide()
end

local function Row(i)
  local row = panel.rows[i]
  if row then return row end
  row = CreateFrame("Frame", nil, panel)
  row:SetWidth(220)
  row.text = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  row.text:SetPoint("TOPLEFT", 0, 0)
  row.text:SetWidth(220)
  row.text:SetJustifyH("LEFT")
  row.fill = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
  row.fill:SetSize(110, 20)
  row.fill:SetText("Fill in mail")
  row.clear = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
  row.clear:SetSize(70, 20)
  row.clear:SetText("Skip")
  panel.rows[i] = row
  return row
end

local function Render()
  if not panel then Create() end
  local open = OpenFor(ns.PlayerKey())
  local y, i = -30, 0
  for to, items in pairs(open) do
    i = i + 1
    local row = Row(i)
    local lines = { "|cffffcc66To " .. ns.ClassColored(ns.GetDB().chars[to], ns.ShortName(to)) .. ":|r" }
    for _, it in ipairs(items) do
      local bags, all = Holding(ns.PlayerKey(), it.id)
      local where = bags >= it.count and "" or (all >= it.count and " |cffff9900(some in bank/mail)|r"
        or " |cffff6060(you have " .. all .. ")|r")
      table.insert(lines, "  " .. it.count .. "x " .. ItemName(it.id) .. where)
    end
    row.text:SetText(table.concat(lines, "\n"))
    local h = row.text:GetStringHeight()
    row.fill:ClearAllPoints()
    row.fill:SetPoint("TOPLEFT", row, "TOPLEFT", 0, -h - 4)
    row.clear:ClearAllPoints()
    row.clear:SetPoint("LEFT", row.fill, "RIGHT", 4, 0)
    row.fill:SetScript("OnClick", function() Fill(to, items) end)
    row.clear:SetScript("OnClick", function()
      for _, it in ipairs(items) do
        local r = Requests()[ns.PlayerKey()][it.k]
        if r then r.done, r.t = true, time() end
      end
      Render()
    end)
    row:SetHeight(h + 28)
    row:ClearAllPoints()
    row:SetPoint("TOPLEFT", 10, y)
    row:Show()
    y = y - h - 34
  end
  for j = i + 1, #panel.rows do panel.rows[j]:Hide() end
  if i == 0 then panel:Hide() return end
  panel:SetHeight(-y + 4)
  panel:ClearAllPoints()
  if MailFrame then panel:SetPoint("TOPLEFT", MailFrame, "TOPRIGHT", 8, -24) else panel:SetPoint("CENTER") end
  panel:Show()
end

------------------------------------------------------------------------
-- Events
------------------------------------------------------------------------
local ev = CreateFrame("Frame")
for _, e in ipairs({ "PLAYER_LOGIN", "MAIL_SHOW", "MAIL_CLOSED", "MAIL_SEND_SUCCESS",
                     "PLAYER_INTERACTION_MANAGER_FRAME_HIDE" }) do
  pcall(ev.RegisterEvent, ev, e)
end
local MAILBOX = Enum and Enum.PlayerInteractionType and Enum.PlayerInteractionType.MailInfo
ev:SetScript("OnEvent", function(_, event, arg1)
  if not ns.GetDB() then return end
  if event == "PLAYER_LOGIN" then
    Cleanup()
    C_Timer.After(9, function()
      local n = 0
      for _ in pairs(OpenFor(ns.PlayerKey())) do n = n + 1 end
      if n > 0 then
        print("|cff33ff99AltVault|r: " .. n .. " of your characters asked this one for reagents. Open a mailbox to send them.")
      end
    end)
  elseif event == "MAIL_SHOW" then
    C_Timer.After(0.2, function() pcall(Render) end)
  elseif event == "MAIL_CLOSED" or (event == "PLAYER_INTERACTION_MANAGER_FRAME_HIDE" and MAILBOX and arg1 == MAILBOX) then
    if panel then panel:Hide() end
  elseif event == "MAIL_SEND_SUCCESS" then
    -- The mail we filled in went out: those requests are done
    if lastFill and (not sentTo or sentTo:match("^[^%-]+") == ns.ShortName(lastFill.to):lower()) then
      local list = Requests()[ns.PlayerKey()] or {}
      for _, it in ipairs(lastFill.items) do
        if list[it.k] then list[it.k].done, list[it.k].t = true, time() end
      end
      lastFill = nil
      pcall(Render)
    end
  end
end)
