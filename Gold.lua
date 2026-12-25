-- AltVault gold history: the gold each character had at the end of each day (saved by
-- UpdateBasics in chars[...].gold["YYYY-MM-DD"]), shown as a 30-day chart of the total over all
-- characters plus each character's change.

local ADDON, ns = ...

local DAYS = 30
local CHART_W, CHART_H = 420, 110

local function Day(offset) return date("%Y-%m-%d", time() - offset * 86400) end

-- A character's gold on a day: the last value recorded on or before it (nil before tracking began)
local function GoldOn(c, day)
  local best, bestDay
  for d, v in pairs(c.gold or {}) do
    if d <= day and (not bestDay or d > bestDay) then best, bestDay = v, d end
  end
  return best
end

-- Total over all characters for a day, and whether any character had data then
local function TotalOn(day)
  local total, any = 0, false
  for _, c in pairs(ns.GetDB().chars) do
    local v = GoldOn(c, day)
    if v then total, any = total + v, true end
  end
  return total, any
end

local function Signed(copper)
  local g = math.floor(math.abs(copper) / 10000 + 0.5)
  if copper >= 0 then return "|cff40ff40+" .. g .. "g|r" end
  return "|cffff4040-" .. g .. "g|r"
end

local chart
function ns.HideGoldChart() if chart then chart:Hide() end end

local function Chart()
  local t = ns.Frame().text
  if chart then return chart end
  local c = CreateFrame("Frame", nil, t.child)
  c:SetSize(CHART_W, CHART_H + 16)
  c:SetPoint("TOPLEFT", 4, -4)
  c.bg = c:CreateTexture(nil, "BACKGROUND")
  c.bg:SetPoint("TOPLEFT", 0, 0)
  c.bg:SetSize(CHART_W, CHART_H)
  c.bg:SetColorTexture(1, 1, 1, 0.05)
  c.bars = {}
  local w = CHART_W / DAYS
  for i = 1, DAYS do
    local b = c:CreateTexture(nil, "ARTWORK")
    b:SetColorTexture(1, 0.82, 0, 0.8)
    b:SetWidth(math.max(1, w - 2))
    b:SetPoint("BOTTOMLEFT", c.bg, "BOTTOMLEFT", (i - 1) * w + 1, 0)
    c.bars[i] = b
  end
  c.max = c:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  c.max:SetPoint("TOPLEFT", c.bg, "TOPLEFT", 3, -3)
  c.left = c:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  c.left:SetPoint("TOPLEFT", c.bg, "BOTTOMLEFT", 0, -2)
  c.right = c:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  c.right:SetPoint("TOPRIGHT", c.bg, "BOTTOMRIGHT", 0, -2)
  chart = c
  return c
end

function ns.ShowGoldHistory()
  local f = ns.Frame()
  f.grid:Hide()
  f.text:Show()
  f.header:SetText("Gold history  |cffaaaaaa(all characters, last " .. DAYS .. " days)|r")

  local totals, first = {}, nil
  for i = 1, DAYS do
    local v, any = TotalOn(Day(DAYS - i))
    totals[i] = any and v or nil
    if any and not first then first = i end
  end
  local top = 0
  for i = 1, DAYS do if totals[i] and totals[i] > top then top = totals[i] end end

  Chart()
  for i, b in ipairs(chart.bars) do
    local v = totals[i]
    if v and top > 0 then
      b:SetHeight(math.max(1, v / top * (CHART_H - 16)))
      b:Show()
    else
      b:Hide()
    end
  end
  chart.max:SetText(ns.Gold(top))
  chart.left:SetText(Day(DAYS - 1))
  chart.right:SetText("today")
  chart:Show()

  local now = totals[DAYS] or 0
  local lines = { "All characters now: " .. ns.Money(now) }
  local changes = {}
  for _, span in ipairs({ { 1, "since yesterday" }, { 7, "7 days" }, { 30, "30 days" } }) do
    local v, any = TotalOn(Day(span[1]))
    if any then table.insert(changes, Signed(now - v) .. " " .. span[2]) end
  end
  if #changes > 0 then table.insert(lines, table.concat(changes, "   ")) end
  if not first or first == DAYS then
    table.insert(lines, "|cff888888History starts today: each character's gold is saved once a day when you play it.|r")
  end
  table.insert(lines, " ")
  table.insert(lines, "|cffffd100Per character, change over 7 days|r")
  local rows = {}
  for key, c in pairs(ns.GetDB().chars) do
    local week = GoldOn(c, Day(7))
    table.insert(rows, { key = key, c = c, money = c.money or 0, change = week and ((c.money or 0) - week) })
  end
  table.sort(rows, function(a, b) return a.money > b.money end)
  for _, r in ipairs(rows) do
    table.insert(lines, string.format("   %s  %s  %s", ns.ClassColored(r.c, ns.ShortName(r.key)), ns.Gold(r.money),
      r.change and Signed(r.change) or "|cff888888new|r"))
  end
  ns.SetText(table.concat(lines, "\n"), CHART_H + 28)
  f.status:SetText("|cffaaaaaaGold on hand only (not mail). Characters on your other account update after a sync.|r")
end
