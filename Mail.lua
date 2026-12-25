-- AltVault mailbox: records items and gold waiting in each character's mailbox.
-- The mailbox can only be read while it's open, so each character's mail shows up
-- after they visit a mailbox (and is refreshed every time they do).

local ADDON, ns = ...

local MAX_ATTACH = ATTACHMENTS_MAX_RECEIVE or 16
local mailOpen = false

local function ScanMail()
  if not mailOpen or not ns.GetDB() then return end
  local num = GetInboxNumItems and GetInboxNumItems() or 0
  local counts, money, letters = {}, 0, {}
  local now = time()
  for i = 1, num do
    local ok, _, _, sender, _, gold, cod, daysLeft, hasItem, _, wasReturned = pcall(GetInboxHeaderInfo, i)
    if ok then
      if gold and (cod or 0) == 0 then money = money + gold end
      -- When each letter with something in it runs out (returned mail is deleted then, other mail bounces)
      if daysLeft and ((gold or 0) > 0 or hasItem) and #letters < 50 then
        table.insert(letters, { t = now + math.floor(daysLeft * 86400), money = gold or 0,
          items = hasItem and (tonumber(hasItem) or 1) or 0, returned = wasReturned and true or false,
          from = sender })
      end
      if hasItem then
        for a = 1, MAX_ATTACH do
          local okItem, name, itemID, _, count = pcall(GetInboxItem, i, a)
          if okItem and name then
            local link = GetInboxItemLink and GetInboxItemLink(i, a)
            itemID = itemID or (link and tonumber(link:match("item:(%d+)")))
            if itemID then
              counts[itemID] = (counts[itemID] or 0) + (count or 1)
              ns.Remember(itemID, link)
            end
          end
        end
      end
    end
  end
  local c = ns.Me()
  c.mail = counts
  c.mailMoney = money
  table.sort(letters, function(a, b) return a.t < b.t end)
  c.mailLetters = letters
  c.mailUpdated = time()
  if ns.Refresh then ns.Refresh() end
end

local pending = false
local function Queue()
  if pending then return end
  pending = true
  C_Timer.After(0.3, function() pending = false; ScanMail() end)
end

local ev = CreateFrame("Frame")
ev:RegisterEvent("MAIL_SHOW")
ev:RegisterEvent("MAIL_CLOSED")
ev:RegisterEvent("MAIL_INBOX_UPDATE")
pcall(ev.RegisterEvent, ev, "PLAYER_INTERACTION_MANAGER_FRAME_HIDE")
local MAILBOX = Enum and Enum.PlayerInteractionType and Enum.PlayerInteractionType.MailInfo
ev:SetScript("OnEvent", function(_, event, arg1)
  if event == "MAIL_SHOW" then
    mailOpen = true
    if CheckInbox then CheckInbox() end
    Queue()
  elseif event == "MAIL_CLOSED" or (event == "PLAYER_INTERACTION_MANAGER_FRAME_HIDE" and MAILBOX and arg1 == MAILBOX) then
    -- One last read: taking items out of the mail fires this after the inbox updates.
    if mailOpen then ScanMail() end
    mailOpen = false
  elseif event == "MAIL_INBOX_UPDATE" then
    Queue()
  end
end)

------------------------------------------------------------------------
-- Expiry warnings
------------------------------------------------------------------------
local WARN_DAYS = 3

-- Letters (with items or gold) on this character that run out within `days`, soonest first
function ns.MailExpiring(c, days)
  local out, limit = {}, time() + (days or WARN_DAYS) * 86400
  for _, l in ipairs(c.mailLetters or {}) do
    if l.t <= limit then table.insert(out, l) end
  end
  return out
end

function ns.DaysLeft(t)
  local d = (t - time()) / 86400
  if d <= 0 then return "now" end
  if d < 1 then return math.max(1, math.floor(d * 24)) .. "h" end
  return math.floor(d) .. "d"
end

local function WarnAtLogin()
  local db = ns.GetDB()
  if not db or db.mailWarnings == false then return end
  for key, c in pairs(db.chars) do
    local soon = ns.MailExpiring(c)
    if #soon > 0 then
      local deleted = 0
      for _, l in ipairs(soon) do if l.returned then deleted = deleted + 1 end end
      print(("|cff33ff99AltVault|r: |cffff6060%s has %d letter%s with items or gold running out %s%s.|r Log in and take them."):format(
        ns.ShortName(key), #soon, #soon == 1 and "" or "s",
        soon[1].t <= time() and "now (some may already be gone)" or ("in " .. ns.DaysLeft(soon[1].t)),
        deleted > 0 and (" (" .. deleted .. " will be deleted, not returned)") or ""))
    end
  end
end

local login = CreateFrame("Frame")
login:RegisterEvent("PLAYER_LOGIN")
login:SetScript("OnEvent", function() C_Timer.After(8, WarnAtLogin) end)
