-- Market analysis: item category, liquidity, demand outlook and buy -> repost ideas.
-- Works on Auctionator's price database (lowest price and listed quantity per day).

local ADDON, ns = ...
local M = {}
ns.Market = M

local AH_CUT = 0.05      -- auction house takes 5% of the sale
local NEUTRAL_CUT = 0.15 -- the neutral (goblin) auction house takes 15%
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
  local xi = ns.Extra and ns.Extra.Info(id)
  if xi then
    classID = classID or xi.cls
    subID = subID or xi.sub
    quality = quality or xi.q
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
  local name = ns.SeedNames and ns.SeedNames[id] or (ns.Extra and ns.Extra.Name(id))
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

local function Count(n)
  if n >= 100 then return tostring(math.floor(n + 0.5)) end
  if n >= 10 then return string.format("%.0f", n) end
  return (string.format("%.1f", n):gsub("%.0$", ""))
end
M.Count = Count

-- Liquidity from TSM's region sales when available: 0-3 and the reason.
local function TSMLiquidity(id)
  local t = ns.Extra and ns.Extra.TSM(id)
  if not t then return nil end
  local s = t.sold
  local base = s >= 30 and 3 or s >= 3 and 2 or s >= 0.3 and 1 or 0
  if t.rate < 0.1 and base > 0 then base = base - 1 end
  return base, "sells ~" .. Count(s) .. " a day across the region, " .. math.floor(t.rate * 100 + 0.5) .. "% of auctions sell"
end
M.TSMLiquidity = TSMLiquidity

-- Liquidity 0-3 with the reason for the rating.
local function Liquidity(info, u, d)
  if d.stale then return 0, "price and quantity haven't moved in two weeks" end
  if (info.quality or 1) == 0 or info.cat == "quest" or info.cat == "key" then return 0, "not something players buy" end
  local tb, twhy = TSMLiquidity(d.id)
  if tb then return tb, twhy end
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

-- Cross-house flips between your house and the neutral house, from the latest scans.
-- Neutral sales pay a 15% cut; the score is shaded a little for the trip to a goblin town.
function M.Arbitrage(d, r, opts)
  local E = ns.Extra
  if not (E and E.Active() and E.NEUTRAL and E.MAIN and r.fair and not d.odd) or r.fair < opts.floor then return nil end
  local nsnap = E.Snap(E.NEUTRAL, d.id)
  if not nsnap then return nil end
  local best
  -- Buy on the neutral house, sell here.
  if (r.liq or 0) >= opts.minLiq then
    local repost = math.floor(r.fair * (r.factor or 1) * UNDERCUT)
    local proceeds = repost * (1 - AH_CUT)
    local profit = proceeds - nsnap.mkt
    if profit >= opts.minProfit and profit / nsnap.mkt >= MIN_ROI then
      best = { buyHouse = E.NEUTRAL, sellHouse = E.MAIN, buyAt = nsnap.mkt, sell = repost, profit = profit,
        buyUnder = math.floor(math.min(proceeds - opts.minProfit, proceeds / (1 + MIN_ROI))) }
    end
  end
  -- Buy here, sell on the neutral house. Umbral's prices there are what's listed, not what sold,
  -- and few people shop there, so only when the item visibly trades: listed on at least 7 of the
  -- last 14 days, several auctions up now, and the quantity dropping (units bought or expired) on
  -- at least 3 of the last 7 days. The target is the median cheapest buyout you'd have to undercut.
  local ndays = E.HouseDays(E.NEUTRAL, d.id)
  local nfair
  if #ndays > 0 and (nsnap.n or 0) >= 3 then
    local lastDay, recent, drops, lows = ndays[#ndays].day, 0, 0, {}
    for i, e in ipairs(ndays) do
      if e.day > lastDay - 14 then recent = recent + 1; lows[#lows + 1] = e.low end
      local p = ndays[i - 1]
      if p and e.day > lastDay - 7 and e.qty and p.qty and e.qty < p.qty then drops = drops + 1 end
    end
    if recent >= 7 and drops >= 3 then nfair = ns.Median(lows) end
  end
  if nfair and (r.liq or 0) >= opts.minLiq then
    local repost = math.floor(nfair * UNDERCUT)
    local proceeds = repost * (1 - NEUTRAL_CUT)
    local profit = proceeds - d.price
    if profit >= opts.minProfit and profit / d.price >= MIN_ROI and (not best or profit > best.profit) then
      best = { buyHouse = E.MAIN, sellHouse = E.NEUTRAL, buyAt = d.price, sell = repost, profit = profit,
        buyUnder = math.floor(math.min(proceeds - opts.minProfit, proceeds / (1 + MIN_ROI))) }
    end
  end
  if not best then return nil end
  best.kind, best.flip, best.id, best.price = "arb", true, d.id, best.buyAt
  best.roi = best.profit / best.buyAt
  best.liq, best.trend, best.usage, best.info, best.qtyNow = r.liq, r.trend, r.usage, r.info, r.qtyNow
  -- Shade for the trip, and more when selling on the thinner neutral house.
  best.score = best.profit * LIQ_WEIGHT[r.liq or 1] * math.min(best.roi, 1) * (best.sellHouse == E.NEUTRAL and 0.6 or 0.8)
  best.verdict = "Buy on " .. E.HouseName(best.buyHouse) .. " at or under " .. ns.Money(best.buyUnder)
    .. ", sell on " .. E.HouseName(best.sellHouse) .. " at " .. ns.Money(best.sell)
  return best
end

-- Crafting ---------------------------------------------------------------------
-- Current price of an item on your house, and whether it's only a vendor estimate.
-- Vendors usually charge about four times what they pay, so vendor reagents use that
-- when it's cheaper than the auction house.
function M.PriceOf(id)
  local E, ah = ns.Extra, nil
  if E and E.Active() then
    local s = E.Snap(E.MAIN, id)
    ah = s and s.mkt
  else
    local s = ns.Series(tostring(id))
    local last = s[#s]
    if last and last.day >= ns.Today() - 3 and not last.odd then ah = last.price end
  end
  local v = M.VendorPrice(id)
  local vendorBuy = v and v * 4
  if ah and (not vendorBuy or ah <= vendorBuy) then return ah, false end
  if vendorBuy then return vendorBuy, true end
  return nil
end

local function CraftEntry(rc, mine)
  local cost, est, parts = 0, false, {}
  for rid, cnt in pairs(rc.reagents or {}) do
    local p, e = M.PriceOf(rid)
    if not p then return nil end
    cost = cost + p * cnt
    est = est or e
    parts[#parts + 1] = { id = rid, n = cnt, price = p, est = e }
  end
  local value, vest = M.PriceOf(rc.product)
  if not value or vest then return nil end
  local qty = tonumber(rc.qty) or 1
  local proceeds = value * qty * UNDERCUT * (1 - AH_CUT)
  local liq = TSMLiquidity(rc.product)
  if not liq then
    local info = M.Info(rc.product)
    liq = (STACKABLE[info.cat] and 2) or 1
  end
  local skill = rc.skill or rc.yellow or 0
  return {
    key = tostring(rc.product), id = rc.product, recipe = rc, prof = rc.prof, skill = skill, parts = parts,
    cost = cost, value = value, qty = qty, profit = proceeds - cost, roi = cost > 0 and (proceeds - cost) / cost or 0,
    est = est, liq = liq, mine = mine and mine[rc.prof] ~= nil and skill <= mine[rc.prof],
  }
end

local crafts
-- Profitable crafts, best first. mineOnly: only your professions at your skill.
function M.Crafts(mineOnly)
  local E = ns.Extra
  if not E then return {} end
  if not crafts then
    crafts = {}
    local mine = E.MyProfessions()
    for _, rc in ipairs(E.Recipes()) do
      if rc.product then
        local c = CraftEntry(rc, mine)
        if c then crafts[#crafts + 1] = c end
      end
    end
    table.sort(crafts, function(a, b) return a.profit * LIQ_WEIGHT[a.liq] > b.profit * LIQ_WEIGHT[b.liq] end)
  end
  local opts, out = M.Options(), {}
  for _, c in ipairs(crafts) do
    if c.profit >= opts.minProfit and c.roi >= 0.1 and c.liq >= opts.minLiq and (not mineOnly or c.mine) then
      out[#out + 1] = c
      if #out >= 150 then break end
    end
  end
  return out
end

-- Best recipe that makes this item, for the detail view.
function M.CraftFor(id)
  local E = ns.Extra
  local list = E and E.RecipesFor(id)
  if not list then return nil end
  local best
  for _, rc in ipairs(list) do
    local c = CraftEntry(rc, nil)
    if c and (not best or c.profit > best.profit) then best = c end
  end
  return best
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
  local d = FromSeries(id, s, M.scanDays)
  local opts = M.Options()
  local r = M.Evaluate(d, opts, today)
  r.age = today - s[#s].day
  r.arb = M.Arbitrage(d, r, opts)
  return r
end

-- Full market pass over every item the chosen source covers, spread over frames.
-- One pass fills both lists: ideas (flips, best first) and snapshot (every item in the latest data).
local ideas, snapshot, running, waiting = nil, nil, false, {}  -- waiting: set of callbacks
function M.Invalidate() ideas, snapshot, crafts = nil, nil, nil end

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
          local ok2, a = pcall(M.Arbitrage, d, r, opts)
          if ok2 and a then a.key = k end
          -- One idea per item: the better of the normal flip and the cross-house flip.
          local pick = r.flip and r or nil
          if ok2 and a and (not pick or (a.score or 0) > (pick.score or 0)) then pick = a end
          if pick then out[#out + 1] = pick end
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

-- Up to six lines for the detail view: what it is, who uses it, how it sells,
-- other houses, crafting, and the verdict.
local GREY, BLUE = "|cff888888", "|cff99ccff"
function M.Insight(key)
  local E = ns.Extra
  local id = ns.KeyID(key)
  local lines = {}
  local r = tonumber(key) and M.Analyze(key) or nil
  if r then
    local l1, l2 = M.Describe(r)
    lines[#lines + 1] = GREY .. l1 .. "|r"
    local use = r.usage
    local used = not use and E and E.UsedIn(id)
    if used then
      local names = {}
      for i = 1, math.min(3, #used) do names[i] = used[i].name end
      use = "Reagent in " .. #used .. " recipe" .. (#used > 1 and "s" or "") .. ": " .. table.concat(names, ", ") .. (#used > 3 and ", ..." or "")
    end
    if use then lines[#lines + 1] = BLUE .. use .. "|r"
    elseif l2 ~= "" then lines[#lines + 1] = BLUE .. l2 .. "|r" end
  end
  local t = E and E.TSM(id)
  if t then
    lines[#lines + 1] = "Sells ~" .. Count(t.sold) .. " a day across the region (TSM)  ·  " .. math.floor(t.rate * 100 + 0.5)
      .. "% of auctions sell" .. (t.avg and ("  ·  avg " .. ns.Short(t.avg)) or "")
  end
  local others = E and E.OtherHouses(key) or {}
  if #others > 0 then
    local here = E.Snap(E.MAIN, key)
    local cur = here and here.mkt or (r and r.price)
    local parts = {}
    for _, o in ipairs(others) do
      parts[#parts + 1] = E.HouseName(o.house) .. " " .. ns.Short(o.mkt) .. (cur and cur > 0 and (" " .. ns.Pct(o.mkt / cur - 1)) or "")
    end
    lines[#lines + 1] = "Other houses: " .. table.concat(parts, "   ")
  end
  local c = id and M.CraftFor(id)
  if c then
    lines[#lines + 1] = "Craft (" .. (E.ProfName(c.prof) or "?") .. (c.skill > 0 and (" " .. c.skill) or "") .. "): reagents "
      .. ns.Short(c.cost) .. (c.est and "*" or "") .. ", sells " .. ns.Short(c.value * c.qty) .. "  "
      .. (c.profit >= 0 and ("|cff60ff60+" .. ns.Short(c.profit)) or ("|cffff6060-" .. ns.Short(-c.profit))) .. "|r"
  end
  if r then
    local best = r.arb and (not r.flip or r.arb.profit > (r.profit or 0)) and r.arb or r
    local v = best.verdict or ""
    if best.flip and best.profit then v = v .. "  |cff60ff60+" .. ns.Short(best.profit) .. "|r" end
    lines[#lines + 1] = (best.flip and "|cff60ff60" or "|cffcccccc") .. v .. "|r"
  end
  while #lines > 6 do table.remove(lines, #lines - 1) end -- keep the verdict last
  return lines
end
