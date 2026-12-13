-- Extra Umbral Market data from DataExtra.lua (the feed app): the other auction houses,
-- latest scans, TSM region sales, item info, random-suffix variants, hourly prices and recipes.
-- Everything returns nil or {} when DataExtra.lua is missing, so the addon works without it.
-- Price data shown from here must carry the "Data by Umbral Market" credit.

local ADDON, ns = ...
local X = type(PriceHistory_Extra) == "table" and PriceHistory_Extra or nil
PriceHistory_Extra = nil

local E = { has = X ~= nil }
ns.Extra = E
X = X or {}

E.houses = X.houses or {}
E.MAIN = X.main
for h, v in pairs(E.houses) do
  if v.faction == "neutral" then E.NEUTRAL = h elseif v.faction == "alliance" then E.ALLY = h end
end

-- Price data from here is only used while the Umbral source is selected.
function E.Active() return E.has and ns.UseFeed and ns.UseFeed() end

-- Your own house is always shown. The other factions' houses (and Blackwater) are off until you
-- add them in the settings (opts.houses[faction] = true). Every price read from another house
-- goes through E.Snap or E.HouseDays, which check this, so tooltips, chart lines, the Market tab
-- and cross-house flips all follow it.
function E.Shown(h)
  if h == nil then return false end
  if h == E.MAIN then return true end
  local v = E.houses[h]
  local DB = ns.GetDB and ns.GetDB()
  return v and DB and DB.opts and DB.opts.houses and DB.opts.houses[v.faction] and true or false
end
function E.SetShown(h, on)
  local v = E.houses[h]
  local DB = ns.GetDB and ns.GetDB()
  if not (v and DB and h ~= E.MAIN) then return end
  DB.opts.houses = DB.opts.houses or {}
  DB.opts.houses[v.faction] = on and true or nil
  if ns.Market then ns.Market.Invalidate() end
end
-- The other houses of this ruleset, sorted by id.
function E.OtherHouseIDs()
  local out = {}
  for h in pairs(E.houses) do if h ~= E.MAIN then out[#out + 1] = h end end
  table.sort(out)
  return out
end

local function split(s)
  local t = {}
  for v in string.gmatch(s .. ",", "([^,]*),") do t[#t + 1] = v end
  return t
end

local function HouseName(h)
  local v = E.houses[h]
  if not v then return "?" end
  if v.faction == "neutral" then return (v.label or ""):match("(%S+)$") or "Neutral" end
  return v.faction:sub(1, 1):upper() .. v.faction:sub(2)
end
E.HouseName = HouseName

-- Item metadata (no price data, so it's used in either mode) -----------------
function E.Info(id)
  local raw = id and X.info and X.info[id]
  if not raw then return nil end
  local t = split(raw)
  return { q = tonumber(t[1]), ilvl = tonumber(t[2]), req = tonumber(t[3]), cls = tonumber(t[4]),
    sub = tonumber(t[5]), inv = tonumber(t[6]), icon = t[7] ~= "" and t[7] or nil }
end

function E.Icon(id)
  local i = E.Info(id)
  return i and i.icon and ("Interface\\Icons\\" .. i.icon) or nil
end

function E.Name(id) return id and X.names and X.names[id] or nil end
function E.Names() return X.names or {} end

-- TSM region sales: sold per day (whole region), share of auctions that sell, average sale price.
local tsmCache = {}
function E.TSM(id)
  if not (id and E.Active()) then return nil end
  local c = tsmCache[id]
  if c ~= nil then return c or nil end
  local raw = X.tsm and X.tsm[id]
  if not raw then tsmCache[id] = false; return nil end
  local t = split(raw)
  c = { sold = tonumber(t[1]) or 0, rate = tonumber(t[2]) or 0, avg = tonumber(t[3]) }
  tsmCache[id] = c
  return c
end

-- Latest scan of a house: key is an item id or "id:bkey" for a variant.
function E.Snap(house, key)
  if not (house and E.Active() and E.Shown(house)) then return nil end
  local hs = X.snap and X.snap[house]
  if not hs then return nil end
  local raw = hs[key]
  if not raw and type(key) == "string" and tonumber(key) then raw = hs[tonumber(key)] end
  if not raw then return nil end
  local t = split(raw)
  local minp, mkt = tonumber(t[1]), tonumber(t[2])
  if not minp or minp <= 0 then return nil end
  return { minp = minp, mkt = (mkt and mkt >= minp) and mkt or minp, med = tonumber(t[3]), qty = tonumber(t[4]),
    n = tonumber(t[5]), chg = tonumber(t[6]), house = house, scanned = E.houses[house] and E.houses[house].scanned }
end

-- Daily history of another house: "lows;mkt;qty;med" per day, same base/n as Data.lua.
local function ParseDays(raw, base)
  local segs, out = {}, {}
  for seg in string.gmatch(raw .. ";", "([^;]*);") do segs[#segs + 1] = seg end
  local cols = {}
  for k = 1, 4 do
    local t = {}
    for v in string.gmatch(segs[k] or "", "%d+") do t[#t + 1] = tonumber(v) end
    cols[k] = t
  end
  for i = 1, #cols[1] do
    local lo = cols[1][i]
    if lo and lo > 0 then
      local mk = cols[2][i] and cols[2][i] >= lo and cols[2][i] or lo
      out[#out + 1] = { day = base + i - 1, price = mk, low = lo, qty = cols[3][i] ~= 0 and cols[3][i] or nil }
    end
  end
  return out
end

function E.HouseDays(house, id)
  if not (E.Active() and E.Shown(house)) then return {} end
  local raw = X.hd and X.hd[house] and X.hd[house][id]
  return raw and ParseDays(raw, X.base) or {}
end

-- Usual price on a house: median market price over the last 14 days of data.
function E.HouseFair(house, id)
  local days = E.HouseDays(house, id)
  if #days == 0 then return nil end
  local last, t = days[#days].day, {}
  for _, e in ipairs(days) do if e.day > last - 14 then t[#t + 1] = e.price end end
  return ns.Median(t)
end

-- Every other house's current price (the ones shown) for the tooltip and detail view.
function E.OtherHouses(key)
  local out = {}
  for h in pairs(E.houses) do
    if h ~= E.MAIN then
      local s = E.Snap(h, key)
      if s then out[#out + 1] = s end
    end
  end
  table.sort(out, function(a, b) return a.house < b.house end)
  return out
end

-- Random-suffix variants -------------------------------------------------------
-- The bonus IDs in an item link name the variant exactly; fall back to the name suffix.
local sfxByName
function E.VariantKey(link, id, baseName)
  if not (link and X.sfx) then return nil end
  local itemString = link:match("|H(item:[^|]+)|h") or link:match("^(item:[%-%d:]+)")
  if itemString then
    local parts = {}
    for v in (itemString .. ":"):gmatch("([^:]*):") do parts[#parts + 1] = v end
    id = id or tonumber(parts[2])
    local nb = tonumber(parts[14])
    if id and nb then
      for i = 1, nb do
        local b = parts[14 + i]
        if b and X.sfx[b] then return id .. ":" .. b end
      end
    end
  end
  local full = link:match("|h%[(.-)%]|h")
  if not (id and full and baseName) or full == baseName or full:sub(1, #baseName + 1) ~= baseName .. " " then return nil end
  if not sfxByName then
    sfxByName = {}
    for bk, nm in pairs(X.sfx) do
      sfxByName[nm] = sfxByName[nm] or {}
      table.insert(sfxByName[nm], bk)
    end
  end
  local cands = sfxByName[full:sub(#baseName + 2)]
  if not cands then return nil end
  for _, bk in ipairs(cands) do
    local k = id .. ":" .. bk
    if (X.vd and X.vd[k]) or (X.snap and X.snap[E.MAIN] and X.snap[E.MAIN][k]) then return k end
  end
  return id .. ":" .. cands[1]
end

function E.SuffixName(key)
  local bk = type(key) == "string" and key:match("^%d+:(.+)$")
  return bk and X.sfx and X.sfx[bk] or nil
end

-- Daily variant values on the main house: "day:lows:mkt:qty,..."
function E.VariantDays(key)
  if not E.Active() then return {} end
  local raw = X.vd and X.vd[key]
  if not raw then return {} end
  local out = {}
  for d, lo, mk, q in string.gmatch(raw, "(%d+):(%d+):(%d+):(%d+)") do
    lo, mk = tonumber(lo), tonumber(mk)
    if lo > 0 then
      out[#out + 1] = { day = tonumber(d), price = mk >= lo and mk or lo, low = lo, qty = tonumber(q) > 0 and tonumber(q) or nil }
    end
  end
  table.sort(out, function(a, b) return a.day < b.day end)
  return out
end

-- Hourly prices (main house, up to 48 hours) ------------------------------------
-- The feed scans hourly while the PC runs. For hours it missed it backfills a few items the
-- addon asks for (E.SaveHourlyWant) from Umbral's hourly history; the chart fills the rest from
-- the day's values. It writes 0 both for "not listed" and "no data". hours lists the hours it
-- scanned; older feed files lack it, and there hours where none of a few hundred items has a
-- price had no scan. Returns { [hour index] = true }, worked out once.
local scanned
local function ScannedHours(H)
  if scanned then return scanned end
  scanned = {}
  if type(H.hours) == "string" then
    for v in string.gmatch(H.hours, "%d+") do scanned[tonumber(v)] = true end
    return scanned
  end
  local seen = 0
  for k, raw in pairs(H) do
    if type(k) == "number" and type(raw) == "string" then
      local i = 0
      for v in string.gmatch(raw:match("^[^;]*") or "", "%d+") do
        if v ~= "0" then scanned[i] = true end
        i = i + 1
      end
      seen = seen + 1
      if seen >= 300 then break end
    end
  end
  return scanned
end

-- Points { day = hour index, t, price, low, qty, thin } and meta { base, step, n, scans,
-- scanned = { [hour index] = true }, known = hour index up to which this item was backfilled }.
-- meta.Known(x): whether hour x has real data for this item (listed or not).
function E.Hourly(id)
  local H = X.hourly
  if not (H and id and E.Active()) then return {}, nil end
  local raw = H[id]
  local meta = { base = H.base, step = H.step or 3600, n = H.n or 0, scans = H.scans, scanned = ScannedHours(H),
    known = type(H.fill) == "table" and H.fill[id] or nil }
  meta.Known = function(x) return meta.scanned[x] or (meta.known ~= nil and x <= meta.known) end
  if not raw then return {}, meta end
  local segs = {}
  for seg in string.gmatch(raw .. ";", "([^;]*);") do segs[#segs + 1] = seg end
  local cols = {}
  for k = 1, 3 do
    local t = {}
    for v in string.gmatch(segs[k] or "", "%d+") do t[#t + 1] = tonumber(v) end
    cols[k] = t
  end
  local out = {}
  for i = 1, #cols[1] do
    local mk, q, lo = cols[1][i], cols[2][i], cols[3][i]
    if mk and mk > 0 then
      out[#out + 1] = { day = i - 1, t = meta.base + (i - 1) * meta.step, price = mk, low = lo and lo > 0 and lo or mk,
        qty = q and q > 0 and q or nil, src = "feed", thin = lo and lo > 0 and lo < mk * 0.5 }
    end
  end
  return out, meta
end

-- The items whose missed hours the feed app backfills, saved at logout as
-- PriceHistoryDB.hourlyWant = "id,id,...": watchlist, recent items, then the top flip ideas
-- (only if the flips pass already ran). Base items only, at most 60; the app reads them from
-- the SavedVariables file.
local WANT_MAX = 60
function E.HourlyWant()
  local DB = ns.GetDB()
  local out, seen = {}, {}
  local function add(key)
    local id = tonumber(key)
    if id and not seen[id] and #out < WANT_MAX then seen[id] = true; out[#out + 1] = id end
  end
  local watch = {}
  for k in pairs(DB.watch or {}) do watch[#watch + 1] = k end
  table.sort(watch)
  for _, k in ipairs(watch) do add(k) end
  for _, k in ipairs(DB.recent or {}) do add(k) end
  local ideas = ns.Market and ns.Market.Peek and ns.Market.Peek()
  for _, r in ipairs(ideas or {}) do add(r.key) end
  return table.concat(out, ",")
end
function E.SaveHourlyWant()
  local ok, want = pcall(E.HourlyWant)
  if ok then ns.GetDB().hourlyWant = want end
end
local logout = CreateFrame("Frame")
logout:RegisterEvent("PLAYER_LOGOUT")
logout:SetScript("OnEvent", E.SaveHourlyWant)

-- Recipes -----------------------------------------------------------------------
local byProduct, byReagent
local function Index()
  if byProduct then return end
  byProduct, byReagent = {}, {}
  for _, r in ipairs(X.recipes or {}) do
    if r.product then
      byProduct[r.product] = byProduct[r.product] or {}
      table.insert(byProduct[r.product], r)
    end
    for rid in pairs(r.reagents or {}) do
      byReagent[rid] = byReagent[rid] or {}
      table.insert(byReagent[rid], r)
    end
  end
end

function E.Recipes() return X.recipes or {} end
function E.RecipesFor(id) Index(); return id and byProduct[id] or nil end
function E.UsedIn(id) Index(); return id and byReagent[id] or nil end
function E.ProfName(key) return X.professions and X.professions[key] or key end

-- Your professions and skill: { ["alchemy"] = 285, ... } keyed like the recipes' prof field.
function E.MyProfessions()
  local byName = {}
  if GetProfessions and GetProfessionInfo then
    local p = { GetProfessions() }
    for i = 1, 6 do
      if p[i] then
        local name, _, rank = GetProfessionInfo(p[i])
        if name then byName[name:lower()] = rank or 0 end
      end
    end
  end
  if next(byName) == nil and GetNumSkillLines and GetSkillLineInfo then
    for i = 1, GetNumSkillLines() do
      local name, header, _, rank = GetSkillLineInfo(i)
      if name and not header then byName[name:lower()] = rank or 0 end
    end
  end
  local out = {}
  for key, display in pairs(X.professions or {}) do
    local rank = byName[display:lower()]
    if rank then out[key] = rank end
  end
  return out
end

E.src = X.src
E.base, E.n = X.base, X.n
