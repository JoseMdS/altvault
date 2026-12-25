#!/usr/bin/env lua
-- Merge AltVault data between every account in a WoW install so each account
-- sees every character. Run it with the game CLOSED (WoW overwrites
-- SavedVariables when you log out).
--
-- usage: lua altvault-sync.lua ["/Applications/World of Warcraft/_forever_"]

local root = arg[1] or "/Applications/World of Warcraft/_forever_"
local accountDir = root .. "/WTF/Account"

local function sh(cmd)
  local p = io.popen(cmd)
  local out = p:read("*a")
  p:close()
  return out
end

local function q(s) return "'" .. s:gsub("'", "'\\''") .. "'" end

if not os.getenv("ALTVAULT_TEST") and sh("pgrep -x 'World of Warcraft' || true") ~= "" then
  io.stderr:write("WoW is running. Close the game first, then run the sync again.\n")
  os.exit(1)
end

-- Find accounts (folders in WTF/Account other than SavedVariables)
local accounts = {}
for name in sh("ls " .. q(accountDir)):gmatch("[^\n]+") do
  if name ~= "SavedVariables" and sh("test -d " .. q(accountDir .. "/" .. name) .. " && echo y") ~= "" then
    table.insert(accounts, name)
  end
end

-- Which account owns which character (WTF/Account/<ACC>/<server>/<Name-Realm>)
local owner = {}
for _, acc in ipairs(accounts) do
  for path in sh("find " .. q(accountDir .. "/" .. acc) .. " -mindepth 2 -maxdepth 2 -type d"):gmatch("[^\n]+") do
    local char = path:match("([^/]+)$")
    if char:find("-", 1, true) and not path:find("/SavedVariables/", 1, true) then
      owner[char] = acc
      -- Forever can give addons an empty realm, so also match on the name alone.
      owner[(char:match("^([^%-]+)") or char):lower()] = acc
    end
  end
end

local function OwnerOf(key)
  return owner[key] or owner[(key:match("^([^%-]+)") or key):lower()]
end

-- "Name-" (empty realm, saved by 1.0/1.1) and "Name" are the same character.
local function Canon(key) return (key:gsub("%-$", "")) end

-- Each part of a character's record is taken from whichever account saw it most recently.
local PARTS = {
  { ts = "updated", fields = { "updated", "class", "race", "sex", "level", "faction", "money", "bags", "equipped",
                               "xp", "xpMax", "rested", "resting" } },
  { ts = "bankUpdated", fields = { "bankUpdated", "bank" } },
  { ts = "mailUpdated", fields = { "mailUpdated", "mail", "mailMoney", "mailLetters" } },
  { ts = "profUpdated", fields = { "profUpdated", "professions", "recipes" } },
}

local function MergeChar(cur, c)
  if not cur then
    local copy = {}
    for k, v in pairs(c) do copy[k] = v end
    return copy
  end
  local newer = (c.updated or 0) > (cur.updated or 0)
  for _, part in ipairs(PARTS) do
    if (c[part.ts] or 0) > (cur[part.ts] or 0) then
      for _, f in ipairs(part.fields) do cur[f] = c[f] end
    end
  end
  -- Gold history: keep every day either side has; on the same day the newer record wins
  if c.gold then
    local merged = {}
    for d, v in pairs(cur.gold or {}) do merged[d] = v end
    for d, v in pairs(c.gold) do
      if merged[d] == nil or newer then merged[d] = v end
    end
    cur.gold = merged
  end
  return cur
end

local function load(file)
  local env = {}
  local chunk = loadfile(file, "t", env)
  if not chunk then return nil end
  pcall(chunk)
  return env.AltVaultDB
end

local merged = { chars = {}, items = {}, requests = {}, version = 1 }

-- Reagent requests: requests[from][key] = { ..., t, done }; the newest version of each wins,
-- so a request finished on one account stays finished.
local function MergeRequests(src)
  for from, list in pairs(src or {}) do
    merged.requests[from] = merged.requests[from] or {}
    for k, r in pairs(list) do
      local cur = merged.requests[from][k]
      if not cur or (r.t or 0) > (cur.t or 0) or ((r.t or 0) == (cur.t or 0) and r.done) then
        merged.requests[from][k] = r
      end
    end
  end
end
local found, perAccount = {}, {}
for _, acc in ipairs(accounts) do
  local file = accountDir .. "/" .. acc .. "/SavedVariables/AltVault.lua"
  local db = load(file)
  if db then
    found[acc] = file
    perAccount[acc] = db
    for id, link in pairs(db.items or {}) do merged.items[id] = link end
    MergeRequests(db.requests)
    for key, c in pairs(db.chars or {}) do
      local k = Canon(key)
      merged.chars[k] = MergeChar(merged.chars[k], c)
    end
  else
    print(("  %s: no AltVault data yet (log in a character on this account first)"):format(acc))
  end
end

-- If a character exists both as "Name" and "Name-Realm", keep the one with the realm.
for key, c in pairs(merged.chars) do
  if not key:find("-", 1, true) then
    for other, oc in pairs(merged.chars) do
      if other ~= key and other:lower():match("^([^%-]+)%-") == key:lower() then
        merged.chars[other] = MergeChar(oc, c)
        merged.chars[key] = nil
        break
      end
    end
  end
end

for key, c in pairs(merged.chars) do c.account = OwnerOf(key) or c.account end
-- Accounts are shown in game as "Account 1", "Account 2", ... in this order.
merged.accounts = accounts

-- Serializer producing WoW-style SavedVariables
local function ser(v, indent, out)
  local t = type(v)
  if t == "string" then out[#out + 1] = string.format("%q", v):gsub("\\\n", "\\n")
  elseif t == "number" or t == "boolean" then out[#out + 1] = tostring(v)
  elseif t == "table" then
    out[#out + 1] = "{\n"
    local keys = {}
    for k in pairs(v) do keys[#keys + 1] = k end
    table.sort(keys, function(a, b)
      if type(a) == type(b) then return a < b end
      return type(a) == "number"
    end)
    for _, k in ipairs(keys) do
      out[#out + 1] = indent .. "\t["
      out[#out + 1] = type(k) == "string" and string.format("%q", k) or tostring(k)
      out[#out + 1] = "] = "
      ser(v[k], indent .. "\t", out)
      out[#out + 1] = ",\n"
    end
    out[#out + 1] = indent .. "}"
  else out[#out + 1] = "nil" end
end

-- Each account keeps its own settings (minimap button, crafting panel, mail warnings); characters, items
-- and reagent requests are shared.
local function TextFor(acc)
  local db = {}
  for k, v in pairs(perAccount[acc] or {}) do db[k] = v end
  db.chars, db.items, db.version = merged.chars, merged.items, merged.version
  db.requests = merged.requests
  db.accounts, db.thisAccount = merged.accounts, acc
  local out = { "\nAltVaultDB = " }
  ser(db, "", out)
  out[#out + 1] = "\n"
  return table.concat(out)
end

local n = 0
for _ in pairs(merged.chars) do n = n + 1 end

for _, acc in ipairs(accounts) do
  local file = accountDir .. "/" .. acc .. "/SavedVariables/AltVault.lua"
  if found[acc] then os.execute("cp " .. q(file) .. " " .. q(file .. ".sync-backup")) end
  local f = assert(io.open(file, "w"))
  f:write(TextFor(acc))
  f:close()
  print(("  %s: wrote %d characters"):format(acc, n))
end
print("AltVault sync done.")
