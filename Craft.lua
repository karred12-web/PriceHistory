-- Craft estimator: what an enchant or a craft costs at today's prices and at its usual
-- (14-day median) prices, and whether crafting beats buying on the auction house right now.
--
-- Every recipe from DataExtra.lua gets an estimate (K.Estimate):
--   enchants  (no product item) cost their reagents; the price to charge adds your fee
--   crafts    compare the cost of one item with the auction house price: craft and sell, craft
--             it for yourself (cheaper than buying, but no margin after the cut), or buy it
-- History comes from the same day series the chart draws, so it follows the data source toggle.
-- A reagent that a recipe makes for at least 5% less than it costs to buy is flagged (one level).

local ADDON, ns = ...
local K = {}
ns.Craft = K

local CHEAPER = 0.95   -- a crafted reagent must save at least 5% over buying it
local MIN_ROI = 0.1    -- "craft and sell" needs a 10% return after the cut
local CHUNK = 150      -- recipes per frame in the full pass
local ODD_HIGH, ODD_LOW = 3, 0.5 -- a product price this far from its usual one is a one-off listing
local STACKABLE = { consumable = true, reagent = true, tradegoods = true, ammo = true, gem = true }
local FEES = { 0, 0.05, 0.1, 0.15, 0.2, 0.25 }
K.FEES = FEES

local function M() return ns.Market end

-- Prices -------------------------------------------------------------------------------
-- Per-pass memo of reagent and product prices: { now, usual, est } or false (no price).
-- Cleared by K.Invalidate: on a source change, a new Auctionator archive, the auction house
-- closing (new scans) and a fee change. Market filters don't touch these numbers.
local memo, made = {}, {}
local all, running, waiting, gen = nil, false, {}, 0

function K.Invalidate()
  memo, made, all = {}, {}, nil
  gen = gen + 1
end
ns.On("SOURCE_CHANGED", K.Invalidate)
ns.On("ARCHIVE_SYNCED", K.Invalidate)
ns.On("AH_CLOSED", K.Invalidate)

-- Current price (Market.PriceOf: auction house, or a cheaper merchant) and the usual price:
-- the median of the 14 days before the latest one. Vendor prices don't move, so their usual
-- price is today's. nocache: build the series without caching it (bulk passes).
function K.Price(id, nocache)
  if not id then return nil end
  local c = memo[id]
  if c ~= nil then return c or nil end
  local now, est = M().PriceOf(id)
  if not now then memo[id] = false; return nil end
  local usual
  if not est then
    local sum = ns.Summary(ns.Series(tostring(id), nocache))
    usual = sum and sum.med
  end
  c = { now = now, usual = usual or now, est = est, history = usual ~= nil }
  memo[id] = c
  return c
end

-- Cheapest recipe that makes one of this item from bought reagents: { per, recipe } or nil.
local function Made(id, nocache)
  local c = made[id]
  if c ~= nil then return c or nil end
  local E = ns.Extra
  local best
  for _, rc in ipairs(E and E.RecipesFor(id) or {}) do
    local cost, ok = 0, true
    for rid, n in pairs(rc.reagents or {}) do
      local p = rid ~= id and K.Price(rid, nocache)
      if not p then ok = false; break end
      cost = cost + p.now * n
    end
    local q = tonumber(rc.qty) or 1
    if ok and q > 0 and (not best or cost / q < best.per) then best = { per = cost / q, recipe = rc } end
  end
  made[id] = best or false
  return best
end

-- Round a price up to something you'd say in trade chat: whole gold over 10g, 10s over 1g.
function K.Nice(c)
  if not c or c <= 0 then return 0 end
  local step = c >= 100000 and 10000 or c >= 10000 and 1000 or 100
  return math.ceil(c / step) * step
end

function K.Fee()
  local DB = ns.GetDB and ns.GetDB()
  return DB and DB.opts and DB.opts.enchantFee or 0.1
end

-- "Chest", "Greater Stats" from "Enchant Chest - Greater Stats".
function K.SlotOf(name)
  local slot, what = (name or ""):match("^Enchant (.-) %- (.+)$")
  return slot, what
end

-- Estimate ---------------------------------------------------------------------------------
-- e = {
--   recipe, name, prof, skill, spell, enchant (no product item),
--   parts = { { id, n, now, usual, est, craft = { per, recipe } } }, missing (reagents with no price),
--   cost, usual (reagents at today's and the usual prices; nil when a reagent has no price),
--   best (cost with cheaper crafted reagents, when lower), est (a reagent is bought from a vendor),
--   trend (cost / usual - 1),
--   enchants: fee, charge (what to ask with your mats), feeOnly (customer brings the mats)
--   crafts:   id, qty, unit (cost of one), value, valueUsual (one item on the auction house),
--             valueNow and odd (today's price is a one-off, so value is the usual price),
--             proceeds, profit, profitUsual, roi, save (value - unit), liq (0-3),
--             vendor (a merchant sells the product for less than the auction house)
--   kind = "sell" | "craft" | "buy" | "vendor" | "nomarket" | "enchant" | "unknown", verdict
-- }
function K.Estimate(rc, nocache)
  if not rc then return nil end
  local Mk = M()
  local e = { recipe = rc, name = rc.name or "?", prof = rc.prof, skill = rc.skill or rc.yellow or 0,
    spell = rc.spell, enchant = rc.product == nil, parts = {}, missing = 0 }
  local now, usual, best, bestOk = 0, 0, 0, true
  for rid, n in pairs(rc.reagents or {}) do
    local p = K.Price(rid, nocache)
    local part = { id = rid, n = n }
    if p then
      part.now, part.usual, part.est = p.now, p.usual, p.est
      now, usual = now + p.now * n, usual + p.usual * n
      e.est = e.est or p.est
    else
      e.missing = e.missing + 1
    end
    local mk = rid ~= rc.product and Made(rid, nocache)
    if mk and (not p or mk.per < p.now * CHEAPER) then part.craft = mk end
    local unit = part.craft and math.min(part.craft.per, p and p.now or math.huge) or (p and p.now)
    if unit then best = best + unit * n else bestOk = false end
    e.parts[#e.parts + 1] = part
  end
  table.sort(e.parts, function(a, b)
    local x, y = (a.now or 0) * a.n, (b.now or 0) * b.n
    if x ~= y then return x > y end
    return a.id < b.id
  end)
  if e.missing == 0 and #e.parts > 0 then
    e.cost, e.usual = now, usual
    if usual > 0 then e.trend = now / usual - 1 end
  end
  if bestOk and #e.parts > 0 and best < (e.cost or math.huge) * CHEAPER then e.best = best end

  if e.enchant then
    if not e.cost then e.kind, e.verdict = "unknown", "Some reagents have no price, so the cost can't be worked out."; return e end
    e.fee = K.Fee()
    e.charge = K.Nice(e.cost * (1 + e.fee))
    e.feeOnly = K.Nice(e.cost * e.fee)
    e.kind = "enchant"
    e.verdict = "Charge about " .. ns.Money(e.charge) .. " with your reagents"
      .. (e.fee > 0 and (", or " .. ns.Money(e.feeOnly) .. " when they bring their own") or "")
    return e
  end

  e.id, e.qty = rc.product, tonumber(rc.qty) or 1
  if e.cost and e.qty > 0 then e.unit = e.cost / e.qty end
  local v = K.Price(rc.product, nocache)
  if v and v.est then
    -- Market.PriceOf only calls the product a vendor price when a merchant sells it for less than
    -- the auction house, or when there's no auction price at all (then it's a guess).
    local merchant = Mk.MerchantPrice(rc.product)
    if merchant then e.vendor, e.value, e.valueUsual = true, merchant, merchant end
  elseif v then
    e.value, e.valueUsual, e.valueNow = v.now, v.usual, v.now
    -- One source per price: a lone listing far off the usual price doesn't count (like odd days).
    if v.history and (v.now > v.usual * ODD_HIGH or v.now < v.usual * ODD_LOW) then e.odd, e.value = true, v.usual end
  end
  e.liq = Mk.TSMLiquidity(rc.product)
  if not e.liq then e.liq = STACKABLE[Mk.Info(rc.product).cat] and 2 or 1 end
  if not e.unit then e.kind, e.verdict = "unknown", "Some reagents have no price, so the cost can't be worked out."; return e end
  if not e.value then e.kind, e.verdict = "nomarket", "Not on the auction house, so there's nothing to compare with."; return e end
  e.save = e.value - e.unit
  if e.vendor then
    e.kind = e.save > 0 and "craft" or "vendor"
    e.verdict = e.save > 0 and ("Craft it: " .. ns.Money(e.save) .. " less than a vendor charges")
      or ("Buy it from a vendor: " .. ns.Money(-e.save) .. " less than the reagents")
    return e
  end
  local cut = (1 - Mk.AH_CUT) * Mk.UNDERCUT
  e.proceeds = e.value * e.qty * cut
  e.profit = e.proceeds - e.cost
  e.roi = e.cost > 0 and e.profit / e.cost or 0
  if e.usual and e.valueUsual then e.profitUsual = e.valueUsual * e.qty * cut - e.usual end
  local oddNote = e.odd and (" (today's " .. ns.Money(e.valueNow) .. " looks like a one-off; this uses the usual price)") or ""
  if e.profit > 0 and e.roi >= MIN_ROI then
    e.kind = "sell"
    e.verdict = "Craft and sell: " .. ns.Money(e.profit) .. " profit after the cut" .. oddNote
  elseif e.save > 0 then
    e.kind = "craft"
    e.verdict = "Craft it if you need one: " .. ns.Money(e.save) .. " less than buying, but no margin to sell" .. oddNote
  else
    e.kind = "buy"
    e.verdict = "Buy it: the auction house is " .. ns.Money(-e.save) .. " cheaper than the reagents" .. oddNote
  end
  return e
end

-- Whether today's numbers beat the usual ones, as a short line (nil when there's nothing to say).
function K.HistoryNote(e)
  if not e then return nil end
  local t = e.trend
  if e.enchant or not e.profitUsual then
    if not t or math.abs(t) < 0.1 then return nil end
    local pct = string.format("%.0f%%", math.abs(t) * 100)
    if t < 0 then return "Reagents are " .. pct .. " under their usual price: a good time to stock up." end
    return "Reagents are " .. pct .. " over their usual price, so they may come down."
  end
  local diff = (e.profit or 0) - e.profitUsual
  if math.abs(diff) < math.max(1000, math.abs(e.profitUsual) * 0.1) then return "About the usual margin." end
  return (diff > 0 and "Better" or "Worse") .. " than usual: the margin is usually "
    .. (e.profitUsual >= 0 and "+" or "-") .. ns.Money(math.abs(e.profitUsual)) .. "."
end

-- Every recipe that makes this item, cheapest per item first. Unpriced ones sort last.
function K.ForItem(id)
  local E = ns.Extra
  local list = E and E.RecipesFor(id)
  if not list then return {} end
  local out = {}
  for _, rc in ipairs(list) do out[#out + 1] = K.Estimate(rc) end
  table.sort(out, function(a, b)
    if (a.unit ~= nil) ~= (b.unit ~= nil) then return a.unit ~= nil end
    if a.unit and a.unit ~= b.unit then return a.unit < b.unit end
    return a.name < b.name
  end)
  return out
end

-- Whether the player has the profession at the recipe's skill.
local function Mine(e, mine) return mine[e.prof] ~= nil and e.skill <= mine[e.prof] end
K.Mine = Mine

-- Full pass ---------------------------------------------------------------------------------
-- Estimates every recipe, spread over frames. A pass started before an invalidation starts over.
local Run
function Run(callback)
  if callback then waiting[callback] = true end
  if running then return end
  local E = ns.Extra
  local recipes = E and E.Recipes() or {}
  running = true
  local myGen, out, i = gen, {}, 1
  local ticker
  ticker = C_Timer.NewTicker(0, function()
    if myGen ~= gen then ticker:Cancel(); running = false; return Run() end
    local stop = math.min(i + CHUNK - 1, #recipes)
    for j = i, stop do
      local ok, e = pcall(K.Estimate, recipes[j], true)
      if ok and e then out[#out + 1] = e end
    end
    i = stop + 1
    if i > #recipes then
      ticker:Cancel()
      all, running = out, false
      local cbs = waiting
      waiting = {}
      for cb in pairs(cbs) do pcall(cb) end
    end
  end)
end

-- Every estimate, or nil while the pass runs (callback fires when done).
function K.All(callback)
  if all then return all end
  Run(callback)
end

-- Enchants, filtered: opts = { mine = bool, slot = "Chest" | "all", sort = "slot" | "cost" | "cheap" }.
function K.Enchants(opts, callback)
  local list = K.All(callback)
  if not list then return nil end
  opts = opts or {}
  local mine = opts.mine and ns.Extra.MyProfessions() or nil
  local out = {}
  for _, e in ipairs(list) do
    if e.enchant and e.prof == "enchanting" and (not mine or Mine(e, mine))
      and (not opts.slot or opts.slot == "all" or K.SlotOf(e.name) == opts.slot) then out[#out + 1] = e end
  end
  local sort = opts.sort or "slot"
  table.sort(out, function(a, b)
    if (a.cost ~= nil) ~= (b.cost ~= nil) then return a.cost ~= nil end
    if sort ~= "slot" and a.cost and a.cost ~= b.cost then
      if sort == "cheap" then return a.cost < b.cost end
      return a.cost > b.cost
    end
    return a.name < b.name
  end)
  return out
end

-- The enchant slots that have recipes, sorted.
function K.Slots()
  local seen, out = {}, {}
  for _, rc in ipairs(ns.Extra and ns.Extra.Recipes() or {}) do
    local slot = rc.prof == "enchanting" and not rc.product and K.SlotOf(rc.name)
    if slot and not seen[slot] then seen[slot] = true; out[#out + 1] = slot end
  end
  table.sort(out)
  return out
end

-- How much cheaper the cheaper way is, as a share of the dearer one (0.4 = 40% less).
function K.Edge(e)
  if not e.save then return nil end
  return e.save >= 0 and e.save / e.value or -e.save / e.unit
end

-- Craft or buy: every craft whose product and reagents have prices, filtered by
-- opts = { mine = bool, prof = key | "all", show = "craft" (crafting is cheaper) | "buy" | "all",
-- minLiq = 0-3 (how easily the product sells) }, most gold saved per item first, at most 200.
-- Products listed at a one-off price today are left out: neither answer is reliable then.
function K.CraftOrBuy(opts, callback)
  local list = K.All(callback)
  if not list then return nil end
  opts = opts or {}
  local mine = opts.mine and ns.Extra.MyProfessions() or nil
  local out = {}
  for _, e in ipairs(list) do
    if not e.enchant and e.save and not e.vendor and not e.odd and (not mine or Mine(e, mine))
      and (not opts.prof or opts.prof == "all" or e.prof == opts.prof)
      and (opts.show == "all" or (opts.show == "buy") == (e.save < 0))
      and (e.liq or 0) >= (opts.minLiq or 0) then out[#out + 1] = e end
  end
  table.sort(out, function(a, b)
    local x, y = math.abs(a.save), math.abs(b.save)
    if x ~= y then return x > y end
    return a.name < b.name
  end)
  while #out > 200 do out[#out] = nil end
  return out
end
