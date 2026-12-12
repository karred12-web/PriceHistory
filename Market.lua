-- Market analysis: item category, liquidity, demand outlook and buy -> repost ideas.
-- Works on Auctionator's price database (lowest price and listed quantity per day).

local ADDON, ns = ...
local M = {}
ns.Market = M

local AH_CUT = 0.05      -- auction house takes 5% of the sale
local MIN_ROI = 0.15     -- a flip must return at least 15% after the cut
local UNDERCUT = 0.99    -- repost just under the fair price

-- Content calendar. WoW Forever raids (Barrow Deeps, Hyjal Summit, Onyxia's Lair)
-- opened 9 Dec 2026 3pm PST, i.e. 10 Dec in Europe.
local RAIDS_OPENED = { year = 2026, month = 12, day = 10, hour = 12 }

local LIQ_LABEL = { [0] = "Dead", "Low", "Medium", "High" }
local LIQ_WEIGHT = { [0] = 0, 0.35, 0.7, 1 }
M.LIQ_LABEL = LIQ_LABEL

-- Item class IDs (stable across clients) mapped to our categories.
local CLASS = {
  [0] = "consumable", [1] = "container", [2] = "gear", [3] = "gem", [4] = "gear",
  [5] = "reagent", [6] = "ammo", [7] = "tradegoods", [9] = "recipe", [11] = "ammo",
  [12] = "quest", [13] = "key", [15] = "misc",
}
local CAT_LABEL = {
  consumable = "Consumable", container = "Bag", gear = "Gear", gem = "Gem", reagent = "Reagent",
  ammo = "Ammo", tradegoods = "Trade goods", recipe = "Recipe", quest = "Quest item", key = "Key",
  misc = "Miscellaneous",
}
local STACKABLE = { consumable = true, reagent = true, tradegoods = true, ammo = true, gem = true }
-- Consumable subclasses raiders burn every week: potion, elixir, flask, food, weapon/armor enhancement.
local RAID_CONSUMABLE = { [1] = true, [2] = true, [3] = true, [5] = true, [6] = true }

local function RaidDay()
  return math.floor((time(RAIDS_OPENED) - ns.DAY0) / 86400)
end

-- True when the client already has the item's data, so lookups won't hit the server.
local function Cached(id)
  if C_Item and C_Item.IsItemDataCachedByID then return C_Item.IsItemDataCachedByID(id) end
  return true
end

-- Category, quality and slot without needing the item cached.
function M.Info(id)
  if not id then return {} end
  local _, _, _, equipLoc, _, classID, subID
  if C_Item and C_Item.GetItemInfoInstant then
    _, _, _, equipLoc, _, classID, subID = C_Item.GetItemInfoInstant(id)
  elseif GetItemInfoInstant then
    _, _, _, equipLoc, _, classID, subID = GetItemInfoInstant(id)
  end
  local quality
  if Cached(id) then
    quality = C_Item and C_Item.GetItemQualityByID and C_Item.GetItemQualityByID(id)
    if not quality and GetItemInfo then quality = select(3, GetItemInfo(id)) end
  end
  local cat = CLASS[classID or -1] or "other"
  return { cat = cat, label = CAT_LABEL[cat] or "Other", sub = subID, quality = quality, slot = equipLoc }
end

function M.VendorPrice(id)
  if not id then return nil end
  local p = Cached(id) and GetItemInfo and select(11, GetItemInfo(id))
  if (not p or p == 0) and Auctionator and Auctionator.API and Auctionator.API.v1 then
    local ok, v = pcall(Auctionator.API.v1.GetVendorPriceByItemID, "PriceHistory", id)
    if ok and type(v) == "number" then p = v end
  end
  return (p and p > 0) and p or nil
end

-- Who uses it, matched by item name against Utility.lua (works for new Forever items).
-- Returns usage = { main = {...}, alt = {...}, weight = main + 0.3 * alt, recipe = bool } and tag.
local usageCache = {}
local RECIPE_PREFIX = { "pattern: ", "plans: ", "schematic: ", "formula: ", "recipe: ", "design: " }
function M.Usage(id)
  if not id then return nil end
  local c = usageCache[id]
  if c then return c.u, c.t end
  local name = ns.SeedNames and ns.SeedNames[id]
  if not name and Cached(id) then
    name = (C_Item and C_Item.GetItemNameByID and C_Item.GetItemNameByID(id)) or (GetItemInfo and GetItemInfo(id))
  end
  if name and name:find("^Item %d+$") then name = nil end
  local known = (ns.PrebisIDs and ns.PrebisIDs[id]) or (ns.TagIDs and ns.TagIDs[id])
  if not name and not known then return nil end -- name not loaded yet; try again later
  local lname = name and name:lower() or known
  local p = ns.PrebisByName[lname] or (known and ns.PrebisByName[known])
  local t = ns.TagsByName[lname] or (known and ns.TagsByName[known])
  local recipe = false
  if not p then
    for _, prefix in ipairs(RECIPE_PREFIX) do
      if lname:sub(1, #prefix) == prefix and ns.PrebisByName[lname:sub(#prefix + 1)] then
        p, recipe = ns.PrebisByName[lname:sub(#prefix + 1)], true
        break
      end
    end
  end
  local u
  if p then u = { main = p.main, alt = p.alt, weight = #p.main + 0.3 * #p.alt, recipe = recipe } end
  usageCache[id] = { u = u, t = t }
  return u, t
end

local function SpecList(list, n)
  local shown = {}
  for i = 1, math.min(n, #list) do shown[i] = list[i] end
  local t = table.concat(shown, ", ")
  if #list > n then t = t .. " +" .. (#list - n) .. " more" end
  return t
end

local function UsageText(u, tag)
  if u then
    local what = u.recipe and "Recipe for gear that is " or ""
    if #u.main > 0 then return what .. "Pre-raid BiS for " .. SpecList(u.main, 3)
      .. (#u.alt > 0 and (" (alternative for " .. #u.alt .. " more)") or "") end
    return what .. "Pre-raid alternative for " .. SpecList(u.alt, 3)
  end
  return tag and tag.note or nil
end

-- Demand outlook: price multiplier for the resale target, label and reason.
local function Outlook(info, u, tag, today)
  local wk = (today - RaidDay()) / 7
  if u then
    local adj = u.recipe and -0.03 or 0 -- crafters buy plans early, so recipes fade first
    if wk < 0 then return 1.05 + adj, "Rising", "players are gearing up for the first raids" end
    if wk < 4 then return 1.0 + adj, "Steady", "raids just opened and most raiders are still gearing" end
    if wk < 10 then return 0.95 + adj, "Softening", "raid drops are starting to replace pre-raid gear" end
    return 0.9 + adj, "Falling", "most raiders have replaced pre-raid gear"
  end
  if tag then return tag.factor or 1.0, tag.trend or "Steady", tag.why or tag.note end
  if info.cat == "consumable" and RAID_CONSUMABLE[info.sub or -1] then
    return 1.03, "Rising", "raid consumable, used up every week now raids are live"
  end
  if info.cat == "tradegoods" or info.cat == "reagent" then return 1.0, "Steady", "crafting material" end
  if info.cat == "container" then return 1.0, "Steady", "bags; the Hardcore launch this winter should add demand" end
  if info.cat == "gear" and (info.quality or 2) <= 2 then return 0.95, "Weak", "common gear with many alternatives" end
  return 1.0, "Steady", nil
end

-- Liquidity 0-3 with the reason for the rating.
local function Liquidity(info, u, d)
  if d.stale then return 0, "price and quantity haven't moved in two weeks" end
  if (info.quality or 1) == 0 or info.cat == "quest" or info.cat == "key" then return 0, "not something players buy" end
  local base = ({ consumable = 3, tradegoods = 3, reagent = 3, ammo = 2, gem = 2, container = 2, recipe = 1, misc = 1 })[info.cat] or 1
  local why = (CAT_LABEL[info.cat] or "Item") .. "s sell steadily"
  if info.cat == "gear" then
    base = (info.quality or 2) >= 3 and 2 or 1
    why = (info.quality or 2) >= 3 and "rare and epic gear sells to players gearing up" or "common gear sells slowly"
  end
  if info.cat == "recipe" then why = "recipes sell slowly to a few crafters" end
  if u and u.weight >= 3 then base = base + 1; why = "wanted by " .. (#u.main + #u.alt) .. " specs"
  elseif u and u.weight >= 1 then base = math.max(base, 2); why = "pre-raid BiS item"
  elseif u then why = why .. "; a pre-raid alternative" end
  if d.presence < 0.6 then base = base - 1; why = "listed on only " .. math.floor(d.presence * 100 + 0.5) .. "% of scans" end
  if STACKABLE[info.cat] and d.qtyMed and d.qtyMed < 5 then base = base - 1; why = "very few units on the market" end
  return math.max(0, math.min(3, base)), why
end

-- Core evaluation. d = { id, price, prev = {lows}, qtyNow, qtyPrev = {qtys}, presence, stale }
function M.Evaluate(d, opts, today)
  local r = { id = d.id, price = d.price, qtyNow = d.qtyNow }
  local info = M.Info(d.id)
  r.info = info
  local u, tag = M.Usage(d.id)
  r.use, r.usage = u, UsageText(u, tag)
  if d.odd then
    local c = {}
    for i, v in ipairs(d.prev) do c[i] = v end
    local usual = ns.Median(c)
    r.verdict = "Latest price looks like a one-off" .. (usual and (", usually " .. ns.Money(usual)) or "")
      .. ". Check the auction house before buying."
    return r
  end
  local vendor = M.VendorPrice(d.id)
  if vendor and d.price < vendor * (1 - AH_CUT) then
    r.kind, r.liq, r.liqWhy = "vendor", 3, "any vendor buys it"
    r.sell = vendor
    r.profit = vendor - d.price
    r.buyUnder = math.floor(vendor * (1 - AH_CUT))
    r.verdict = "Vendor flip: buy and sell to any vendor"
    -- Only the cheapest few units are likely at this price, so count at most five.
    local units = math.min(5, math.max(1, d.qtyNow or 1))
    r.score = r.profit * units
    r.flip = r.profit * units >= opts.minProfit
    return r
  end

  if #d.prev < 4 then r.verdict = "Not enough history yet"; return r end
  local copy = {}
  for i, v in ipairs(d.prev) do copy[i] = v end
  r.fair = ns.Median(copy)
  local qcopy = {}
  for i, v in ipairs(d.qtyPrev or {}) do qcopy[i] = v end
  d.qtyMed = ns.Median(qcopy)
  r.qtyNow, r.qtyMed = d.qtyNow, d.qtyMed

  r.liq, r.liqWhy = Liquidity(info, u, d)
  r.factor, r.trend, r.trendWhy = Outlook(info, u, tag, today)


  if r.fair < opts.floor then r.verdict = "Usually worth less than your " .. ns.Short(opts.floor) .. " value floor"; return r end
  if r.liq < opts.minLiq then r.verdict = "Too illiquid to flip: " .. r.liqWhy; return r end

  local repost = math.floor(r.fair * r.factor * UNDERCUT)
  local proceeds = repost * (1 - AH_CUT)
  r.sell, r.profit = repost, proceeds - d.price
  r.roi = r.profit / d.price
  r.buyUnder = math.floor(math.min(proceeds - opts.minProfit, proceeds / (1 + MIN_ROI)))
  local supplyHigh = d.qtyNow and d.qtyMed and d.qtyMed > 0 and d.qtyNow > d.qtyMed * 2
  r.supplyHigh = supplyHigh
  if d.thin and d.low then r.thinNote = "A few units are listed at " .. ns.Money(d.low) .. ", below the market" end
  if r.profit >= opts.minProfit and r.roi >= MIN_ROI then
    r.flip, r.kind = true, "flip"
    r.verdict = "Flip: buy at or under " .. ns.Money(r.buyUnder) .. ", repost at " .. ns.Money(repost)
    r.score = r.profit * LIQ_WEIGHT[r.liq] * math.min(r.roi, 1) * (supplyHigh and 0.7 or 1)
  elseif d.price > r.fair * 1.15 then
    r.verdict = "Expensive right now, " .. ns.Pct(d.price / r.fair - 1) .. " over its usual price"
  else
    r.verdict = "Fairly priced, no flip margin"
  end
  return r
end

-- Evaluation input from an item's day series (same data the graph shows, so it
-- follows the external/Auctionator toggle). scanDays: days the source had any data.
local function FromSeries(id, s, scanDays)
  local last = s[#s]
  local prev, qtyPrev, seen, expected = {}, {}, 0, 0
  local lastP, lastQ, moved = nil, nil, false
  for day = last.day - 14, last.day - 1 do
    if not scanDays or scanDays[day] then expected = expected + 1 end
  end
  for _, e in ipairs(s) do
    if e.day >= last.day - 14 and e.day < last.day then
      seen = seen + 1
      if not e.odd then prev[#prev + 1] = e.price end
      if e.qty then qtyPrev[#qtyPrev + 1] = e.qty end
      if lastP and (e.price ~= lastP or e.qty ~= lastQ) then moved = true end
      lastP, lastQ = e.price, e.qty
    end
  end
  if expected == 0 then expected = seen end
  return {
    id = id, price = last.price, low = last.low, thin = last.thin, odd = last.odd, day = last.day,
    prev = prev, qtyPrev = qtyPrev, qtyNow = last.qty,
    presence = expected > 0 and math.min(1, seen / expected) or 0, stale = seen >= 6 and not moved,
  }
end

function M.Options()
  local DB = ns.GetDB()
  return { floor = DB.opts.floor or 10000, minProfit = DB.opts.minProfit or 10000, minLiq = DB.opts.minLiq or 2 }
end

-- Days with data in the chosen source, and the latest one.
local function ScanDays()
  local days, latest = {}, 0
  local D = ns.Data
  if ns.UseFeed() and D and D.n then
    for d = D.base, D.base + D.n - 1 do days[d] = true end
    latest = D.base + D.n - 1
  end
  local adb = ns.AucDB()
  if adb then
    for _, v in pairs(adb) do
      if type(v) == "table" and type(v.h) == "table" then
        for ds in pairs(v.h) do
          local d = tonumber(ds)
          if d then days[d] = true; if d > latest then latest = d end end
        end
      end
    end
  end
  return days, latest
end

-- Analysis of one item for the tooltip and detail view.
function M.Analyze(key)
  local id = tonumber(key)
  if not id then return nil end
  local s = ns.Series(key)
  if #s == 0 then return nil end
  local today = ns.Today()
  local r = M.Evaluate(FromSeries(id, s, M.scanDays), M.Options(), today)
  r.age = today - s[#s].day
  return r
end

-- Full market pass over every item the chosen source covers, spread over frames.
-- One pass fills both lists: ideas (flips, best first) and snapshot (every item in the latest data).
local ideas, snapshot, running, waiting = nil, nil, false, {}  -- waiting: set of callbacks
function M.Invalidate() ideas, snapshot = nil, nil end

local function Run(callback)
  if callback then waiting[callback] = true end
  if running then return end
  running = true
  local days, latest = ScanDays()
  M.scanDays, M.latest = days, latest
  local keys, seen = {}, {}
  local D = ns.Data
  if ns.UseFeed() and D and D.d then
    for id in pairs(D.d) do keys[#keys + 1] = tostring(id); seen[tostring(id)] = true end
  end
  local adb = ns.AucDB()
  if adb then
    for k, v in pairs(adb) do
      if tonumber(k) and not seen[k] and type(v) == "table" and type(v.h) == "table" then keys[#keys + 1] = k end
    end
  end
  local out, all, i, opts, today = {}, {}, 1, M.Options(), ns.Today()
  local ticker
  ticker = C_Timer.NewTicker(0, function()
    local stop = math.min(i + 150, #keys)
    for j = i, stop do
      local k = keys[j]
      local s = ns.Series(k, true)
      if #s > 0 and s[#s].day >= latest - 1 then
        local d = FromSeries(tonumber(k), s, days)
        local ok, r = pcall(M.Evaluate, d, opts, today)
        if ok then
          r.key, r.odd, r.thin, r.low = k, d.odd, d.thin, d.low
          if r.fair and r.fair > 0 and not d.odd then r.move = d.price / r.fair - 1 end
          all[#all + 1] = r
          if r.flip then out[#out + 1] = r end
        end
      end
    end
    i = stop + 1
    if i > #keys then
      ticker:Cancel()
      table.sort(out, function(a, b) return (a.score or 0) > (b.score or 0) end)
      while #out > 150 do out[#out] = nil end
      ideas, snapshot, running = out, all, false
      local cbs = waiting
      waiting = {}
      for cb in pairs(cbs) do pcall(cb) end
    end
  end)
end

-- Flip ideas, or nil while the pass runs (callback fires when done).
function M.Ideas(callback)
  if ideas then return ideas end
  Run(callback)
end

-- Latest snapshot sorted by mode: "moves" (biggest change vs the usual price, items worth at least
-- the value floor), "value" (most expensive) or "supply" (most units listed).
function M.Snapshot(mode, callback)
  if not snapshot then Run(callback); return nil end
  local opts = M.Options()
  local floor, minLiq = opts.floor, opts.minLiq
  local list = {}
  for _, r in ipairs(snapshot) do
    if mode == "moves" then
      if r.move and r.fair >= floor and (r.liq or 0) >= minLiq then list[#list + 1] = r end
    elseif mode == "supply" then
      if r.qtyNow then list[#list + 1] = r end
    elseif not r.odd then
      list[#list + 1] = r
    end
  end
  local cmp = {
    moves = function(a, b) return math.abs(a.move) > math.abs(b.move) end,
    supply = function(a, b) return a.qtyNow > b.qtyNow end,
    value = function(a, b) return (a.price or 0) > (b.price or 0) end,
  }
  table.sort(list, cmp[mode] or cmp.value)
  while #list > 200 do list[#list] = nil end
  return list, #snapshot
end

-- Lines for the item tooltip and detail view.
function M.Describe(r)
  if not r then return nil end
  local DB = ns.GetDB()
  local parts = { r.info.label or "Item" }
  if r.liq then parts[#parts + 1] = "liquidity " .. LIQ_LABEL[r.liq]:lower() end
  if r.trend then parts[#parts + 1] = "demand " .. r.trend:lower() end
  local line1 = table.concat(parts, " · ")
  local line2 = r.usage or (r.trendWhy and (r.trendWhy:gsub("^%l", string.upper))) or ""
  local line3 = r.verdict or ""
  if r.flip and r.profit then
    line3 = line3 .. "  |cff60ff60+" .. ns.Short(r.profit) .. (r.kind == "vendor" and " each|r" or " after cut|r")
  end
  return line1, line2, line3
end
