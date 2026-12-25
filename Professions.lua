-- AltVault professions: each character's profession skill levels, and the recipes they know.
-- Skill levels are read at login and whenever they change. Recipes are read when the character
-- opens that profession's window (the game only lists recipes while it's open), so open each
-- profession once per character. Tooltips then say which of your characters can craft an item.

local ADDON, ns = ...

local PROFESSIONS = {
  Alchemy = true, Blacksmithing = true, Enchanting = true, Engineering = true, Herbalism = true,
  Leatherworking = true, Mining = true, Skinning = true, Tailoring = true, Jewelcrafting = true,
  Inscription = true, Cooking = true, ["First Aid"] = true, Fishing = true,
}
ns.PROFESSIONS = PROFESSIONS

local function IDFromLink(link) return link and tonumber(link:match("item:(%d+)")) end

------------------------------------------------------------------------
-- Skill levels
------------------------------------------------------------------------
local function ScanSkills()
  local db = ns.GetDB()
  if not db or not ns.PlayerKey() then return end
  local found, complete = {}, true
  if GetProfessions and GetProfessionInfo then
    for _, idx in ipairs({ GetProfessions() }) do
      if idx then
        local name, _, rank, maxRank = GetProfessionInfo(idx)
        if name then found[name] = { rank = rank, max = maxRank } end
      end
    end
  end
  if next(found) == nil and GetNumSkillLines and GetSkillLineInfo then
    for i = 1, GetNumSkillLines() do
      local name, isHeader, isExpanded, rank, _, _, maxRank = GetSkillLineInfo(i)
      if isHeader and not isExpanded then complete = false end -- a collapsed section hides skills
      if name and not isHeader and PROFESSIONS[name] then found[name] = { rank = rank, max = maxRank } end
    end
  end
  if next(found) == nil then return end -- skills not readable yet
  local c = ns.Me()
  c.professions = c.professions or {}
  for name, p in pairs(found) do
    local old = c.professions[name] or {}
    old.rank, old.max = p.rank, p.max
    c.professions[name] = old
  end
  -- Dropped professions disappear, with their recipes (only when the whole list was readable)
  for name in pairs(c.professions) do
    if complete and not found[name] then
      c.professions[name] = nil
      if c.recipes then c.recipes[name] = nil end
    end
  end
  c.profUpdated = time()
  ns.InvalidateCrafters()
end

------------------------------------------------------------------------
-- Recipes (while a profession window is open)
------------------------------------------------------------------------
-- Returns profession name, rank, max, { [recipeName] = itemID or 0 }
local function ReadClassicTradeSkill()
  if not GetNumTradeSkills or not GetTradeSkillLine then return end
  local prof, rank, maxRank = GetTradeSkillLine()
  if not prof or prof == "" or prof == "UNKNOWN" then return end
  local list = {}
  for i = 1, GetNumTradeSkills() or 0 do
    local name, kind = GetTradeSkillInfo(i)
    if name and kind ~= "header" and kind ~= "subheader" then
      local id = IDFromLink(GetTradeSkillItemLink and GetTradeSkillItemLink(i))
      if id and ns.Remember then ns.Remember(id, GetTradeSkillItemLink(i)) end
      list[name] = id or 0
    end
  end
  return prof, rank, maxRank, list
end

local function ReadClassicCraft()
  if not GetNumCrafts or not GetCraftDisplaySkillLine then return end
  local prof, rank, maxRank = GetCraftDisplaySkillLine()
  if not prof or prof == "" then return end
  local list = {}
  for i = 1, GetNumCrafts() or 0 do
    local name, _, kind = GetCraftInfo(i)
    if name and kind ~= "header" then list[name] = 0 end
  end
  return prof, rank, maxRank, list
end

local function ReadModern()
  if not C_TradeSkillUI or not C_TradeSkillUI.GetAllRecipeIDs then return end
  local info = C_TradeSkillUI.GetBaseProfessionInfo and C_TradeSkillUI.GetBaseProfessionInfo()
  local prof = info and info.professionName
  if not prof or prof == "" then return end
  local list = {}
  for _, recipeID in ipairs(C_TradeSkillUI.GetAllRecipeIDs() or {}) do
    local r = C_TradeSkillUI.GetRecipeInfo(recipeID)
    if r and r.learned and r.name then
      local out = C_TradeSkillUI.GetRecipeOutputItemData and C_TradeSkillUI.GetRecipeOutputItemData(recipeID)
      local id = out and out.itemID
      if id and out.hyperlink and ns.Remember then ns.Remember(id, out.hyperlink) end
      list[r.name] = id or 0
    end
  end
  return prof, info.skillLevel, info.maxSkillLevel, list
end

local function ScanRecipes(which)
  local db = ns.GetDB()
  if not db or not ns.PlayerKey() then return end
  local readers = which == "craft" and { ReadClassicCraft } or { ReadModern, ReadClassicTradeSkill }
  for _, read in ipairs(readers) do
    local ok, prof, rank, maxRank, list = pcall(read)
    if ok and prof and list and next(list) then
      local c = ns.Me()
      c.recipes = c.recipes or {}
      -- Merge, never replace: collapsed headers and search filters hide recipes from the list,
      -- and recipes are only lost by dropping the profession (handled in ScanSkills).
      local known = c.recipes[prof] or {}
      for name, id in pairs(list) do
        if id ~= 0 or not known[name] then known[name] = id end
      end
      c.recipes[prof] = known
      c.professions = c.professions or {}
      local p = c.professions[prof] or {}
      p.rank, p.max, p.recipesSeen = rank or p.rank, maxRank or p.max, time()
      c.professions[prof] = p
      c.profUpdated = time()
      ns.InvalidateCrafters()
      if ns.Refresh then ns.Refresh() end
      return
    end
  end
end

------------------------------------------------------------------------
-- Who can craft an item (index over every character's recipes)
------------------------------------------------------------------------
local crafters
function ns.InvalidateCrafters() crafters = nil end

local function BuildIndex()
  crafters = {}
  for key, c in pairs(ns.GetDB().chars) do
    for prof, list in pairs(c.recipes or {}) do
      for _, id in pairs(list) do
        if id and id ~= 0 then
          crafters[id] = crafters[id] or {}
          table.insert(crafters[id], { key = key, char = c, prof = prof })
        end
      end
    end
  end
end

-- { {key, char, prof}, ... } for an itemID, or nil
function ns.Crafters(id)
  if not id or not ns.GetDB() then return nil end
  if not crafters then BuildIndex() end
  return crafters[id]
end

-- Recipes whose name matches a search: { {key, char, prof, recipe, id}, ... }
function ns.SearchRecipes(query)
  local out = {}
  query = (query or ""):lower()
  if query == "" or not ns.GetDB() then return out end
  for key, c in pairs(ns.GetDB().chars) do
    for prof, list in pairs(c.recipes or {}) do
      for recipe, id in pairs(list) do
        if recipe:lower():find(query, 1, true) then
          table.insert(out, { key = key, char = c, prof = prof, recipe = recipe, id = id ~= 0 and id or nil })
        end
      end
    end
  end
  table.sort(out, function(a, b)
    if a.recipe ~= b.recipe then return a.recipe < b.recipe end
    return a.key < b.key
  end)
  return out
end

------------------------------------------------------------------------
-- Events
------------------------------------------------------------------------
local pending = {}
local function Queue(which)
  if pending[which] then return end
  pending[which] = true
  C_Timer.After(0.5, function()
    pending[which] = false
    if which == "skills" then ScanSkills() else ScanRecipes(which) end
  end)
end

local ev = CreateFrame("Frame")
for _, e in ipairs({ "PLAYER_LOGIN", "SKILL_LINES_CHANGED", "TRADE_SKILL_SHOW", "TRADE_SKILL_UPDATE",
                     "TRADE_SKILL_LIST_UPDATE", "CRAFT_SHOW", "CRAFT_UPDATE", "NEW_RECIPE_LEARNED" }) do
  pcall(ev.RegisterEvent, ev, e)
end
ev:SetScript("OnEvent", function(_, event)
  if event == "PLAYER_LOGIN" then
    C_Timer.After(4, function() Queue("skills") end)
  elseif event == "SKILL_LINES_CHANGED" then
    Queue("skills")
  elseif event == "CRAFT_SHOW" or event == "CRAFT_UPDATE" then
    Queue("craft")
  else
    Queue("trade")
  end
end)
