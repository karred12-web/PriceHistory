-- The item page: a header (icon, name, price, watch and auction house buttons) above detail
-- tabs. Overview has the chart, stats and advice; Market and Crafting are sheets.

local ADDON, ns = ...
local UI = ns.UI
local C = UI.C

local HOURLY_TIP = "Hourly prices from the Umbral feed, the last %d hours. Hours without hourly data show the day's price, dimmed."
local RANGES = {
  { value = "12H", text = "12H", hours = 12, w = 28, tip = HOURLY_TIP:format(12) },
  { value = "24H", text = "24H", hours = 24, w = 28, tip = HOURLY_TIP:format(24) },
  { value = "48H", text = "48H", hours = 48, w = 28, tip = HOURLY_TIP:format(48) },
  { value = "7D", text = "7D", days = 7, w = 28 }, { value = "30D", text = "30D", days = 30, w = 28 },
  { value = "90D", text = "90D", days = 90, w = 28 }, { value = "1Y", text = "1Y", days = 365, w = 28 },
  { value = "All", text = "All", w = 28 },
}
UI.RANGES = RANGES

-- Item header -------------------------------------------------------------------------------
local function BuildHeader(d)
  local h = CreateFrame("Frame", nil, d)
  h:SetPoint("TOPLEFT", 12, -10); h:SetPoint("TOPRIGHT", -12, -10)
  h:SetHeight(42)
  local ib = CreateFrame("Button", nil, h)
  ib:SetSize(40, 40); ib:SetPoint("LEFT")
  ib.icon = ib:CreateTexture(nil, "ARTWORK"); ib.icon:SetAllPoints()
  ib.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
  UI.Border(ib, { 1, 1, 1, 0.15 })
  ib:SetScript("OnEnter", function(self)
    local rc = not UI.state.key and UI.state.recipe
    if rc then return UI.RecipeTip(self, rc) end
    UI.ItemTip(self, UI.state.key)
  end)
  ib:SetScript("OnLeave", UI.HideTip)
  ib:SetScript("OnClick", function()
    local rc = not UI.state.key and UI.state.recipe
    local link = rc and UI.SpellLink(rc.spell) or (UI.state.key and ns.LinkOf(UI.state.key))
    if link and IsModifiedClick and IsModifiedClick("CHATLINK") then UI.InsertLink(link) end
  end)
  h.iconBtn = ib

  h.watch = UI.Button(h, "Watch", 74, 22, { icon = "Interface\\Common\\ReputationStar",
    tip = "Add to or remove from your watchlist" })
  h.watch.icon:SetTexCoord(0, 0.5, 0, 0.5)
  h.watch:SetPoint("TOPRIGHT", 0, -1)
  h.watch:SetScript("OnClick", function() UI.ToggleWatch(UI.state.key) end)

  h.ah = UI.Button(h, "Search AH", 82, 22, { icon = "Interface\\Icons\\INV_Misc_Spyglass_03",
    tip = "Search the auction house for this item (with Auctionator, in its Shopping tab)" })
  h.ah:SetPoint("RIGHT", h.watch, "LEFT", -4, 0)
  h.ah:SetScript("OnClick", function()
    if UI.state.key then UI.SearchAH(UI.state.key)
    elseif UI.state.recipe then UI.SearchReagents(UI.state.recipe) end
  end)

  h.name = UI.Text(h, "GameFontNormalLarge", "LEFT")
  h.name:SetPoint("TOPLEFT", ib, "TOPRIGHT", 10, -1)
  h.name:SetPoint("RIGHT", h.ah, "LEFT", -8, 0)
  h.name:SetWordWrap(false)
  h.sub = UI.Text(h, "GameFontHighlight", "LEFT")
  h.sub:SetPoint("BOTTOMLEFT", ib, "BOTTOMRIGHT", 10, 1)
  h.sub:SetPoint("RIGHT", h, "RIGHT", 0, 0)
  h.sub:SetWordWrap(false)
  return h
end

-- Overview: chart, stats and advice --------------------------------------------------------------
local function DayLabel(x)
  local today = ns.Today()
  if x == today then return "Today" end
  return ns.DayDate(x, "%d %b")
end

local function DailyHover(tt, x, e, ovs, v)
  local weekly = x < ns.Today() - ns.KEEP_DAILY and x % 7 == 0
  tt:SetText((weekly and "Week of " or "") .. ns.DayDate(x, "%a %d %b %Y"))
  if e then
    local feed = e.src == "feed"
    tt:AddDoubleLine(feed and "Market price" or "Lowest buyout", ns.Money(e.price), 1, 1, 1, 1, 1, 1)
    if feed then tt:AddLine("Average of the cheapest 15% of units", 0.6, 0.6, 0.6) end
    if e.low and e.low < e.price then
      tt:AddDoubleLine("Cheapest buyout", ns.Money(e.low), 1, 1, 1, 1, e.thin and 0.55 or 1, e.thin and 0.15 or 1)
    end
    if e.med then tt:AddDoubleLine("Median listing", ns.Money(e.med), 1, 1, 1, 0.8, 0.8, 0.8) end
    if v.med then tt:AddDoubleLine("vs period median", ns.Pct(e.price / v.med - 1), 1, 1, 1, 1, 1, 1) end
    if e.thin then
      tt:AddLine(feed and "Only a few units were this cheap; the market didn't follow."
        or "A cheap listing showed up in some scans only; this day uses the normal low.", 1, 0.55, 0.15, true)
    end
    if e.odd then
      tt:AddLine("Far " .. (e.odd == "high" and "above" or "below") .. " the days around it, so it's left out of medians and flips.", 0.7, 0.7, 0.75, true)
    end
    tt:AddDoubleLine("Source", feed and "Umbral Market" or "Your Auctionator scans", 0.6, 0.6, 0.6, 0.6, 0.6, 0.6)
    if e.qty then tt:AddDoubleLine("Listed", tostring(e.qty), 1, 1, 1, 0.8, 0.8, 0.8) end
  else
    tt:AddLine("No scan this day", 0.6, 0.6, 0.6)
  end
  for _, o in ipairs(ovs) do
    tt:AddDoubleLine(o.label, ns.Money(o.price) .. (e and e.price > 0 and ("  " .. ns.Pct(o.price / e.price - 1)) or ""),
      o.color[1], o.color[2], o.color[3], 1, 1, 1)
  end
  if #ovs > 0 then tt:AddLine(UI.CREDIT_LINE, 0.5, 0.5, 0.5) end
end

-- Hourly chart: the newest `hours` hours of the feed's hourly series. An hour with real data
-- (the feed scanned it, or backfilled this item) is a point or "not listed". Hours without it
-- (the PC was off) show the day's market price and quantity as dimmed estimates (e.est), left
-- out of the stats; only hours without a daily value either stay gaps.
local UMBRAL_DAY0 = 1577836800 -- Umbral days start 00:00 UTC; the feed's day numbers count from 2020-01-01 UTC

local function HourlySpec(key, hours, spec, view)
  local E = ns.Extra
  if not (E and E.Active()) then
    spec.message = "Hourly prices come from the Umbral feed.\nSwitch the data source to Umbral to see them."
    return spec, view
  end
  local hs, meta = E.Hourly(ns.KeyID(key))
  if not tonumber(key) then
    spec.message = "Hourly prices are kept for base items only.\nUse a daily range for this variant."
    return spec, view
  end
  if not meta or (meta.n or 0) == 0 then
    spec.message = "No hourly prices yet.\nThe feed builds them from its own hourly scans."
    return spec, view
  end
  -- The window always spans `hours` hours up to the newest scan, even before the feed's first.
  spec.from, spec.to = meta.n - hours, meta.n - 1
  local nKnown = 0
  for x = spec.from, spec.to do if meta.Known(x) then nKnown = nKnown + 1 end end
  local byx = {}
  for _, e in ipairs(hs) do
    e.x = e.day
    if e.x >= spec.from then byx[e.x] = e; view[#view + 1] = e end
  end
  -- Daily values by day number, for the hours without hourly data.
  local daily = {}
  for _, d in ipairs(ns.Series(key)) do if not d.odd and d.price and d.price > 0 then daily[d.day] = d end end
  local nEst = 0
  spec.points, spec.gaps = {}, true
  for x = spec.from, spec.to do
    local e = byx[x]
    if not e and not meta.Known(x) then
      local t = meta.base + x * meta.step
      local day = math.floor((t - UMBRAL_DAY0) / 86400)
      local d = daily[day] or daily[day - 1] or daily[day + 1]
      if d then
        e = { x = x, day = x, t = t, price = d.price, qty = d.qty, est = true, estDay = d.day, src = "feed" }
        nEst = nEst + 1
      end
    end
    if e then spec.points[#spec.points + 1] = e end
  end
  if #spec.points == 0 then
    spec.message = "Not listed in the last " .. hours .. " hours"
      .. (nKnown < hours and (" (" .. nKnown .. " of them scanned).") or ".")
    return spec, view
  end
  local fmt = hours > 24 and "%a %H:%M" or "%H:%M"
  spec.labelX = function(x) return date(fmt, meta.base + x * meta.step) end
  spec.onHover = function(tt, x, e, ovs, v)
    tt:SetText(date("%a %d %b, %H:%M", meta.base + x * meta.step))
    if e and e.est then
      tt:AddDoubleLine("Day's market price", ns.Money(e.price), 1, 1, 1, 0.8, 0.8, 0.8)
      if e.qty then tt:AddDoubleLine("Day's average listed", tostring(e.qty), 1, 1, 1, 0.8, 0.8, 0.8) end
      tt:AddLine("No hourly data for this hour (the feed wasn't running): the day's value, " .. ns.DayDate(e.estDay, "%d %b") .. ".", 0.6, 0.6, 0.6, true)
      tt:AddLine(UI.CREDIT_LINE, 0.5, 0.5, 0.5)
    elseif e then
      tt:AddDoubleLine("Market price", ns.Money(e.price), 1, 1, 1, 1, 1, 1)
      if e.low and e.low < e.price then tt:AddDoubleLine("Cheapest buyout", ns.Money(e.low), 1, 1, 1, 1, e.thin and 0.55 or 1, e.thin and 0.15 or 1) end
      if v.med then tt:AddDoubleLine("vs period median", ns.Pct(e.price / v.med - 1), 1, 1, 1, 1, 1, 1) end
      if e.qty then tt:AddDoubleLine("Listed", tostring(e.qty), 1, 1, 1, 0.8, 0.8, 0.8) end
      tt:AddLine(UI.CREDIT_LINE, 0.5, 0.5, 0.5)
    elseif meta.Known(x) then
      tt:AddLine("Not listed this hour", 0.6, 0.6, 0.6)
    else
      tt:AddLine("No data this hour: the feed wasn't running and there's no daily price", 0.6, 0.6, 0.6, true)
    end
  end
  spec.hourly = meta
  spec.countText = #view .. " of " .. hours .. "h" .. (nEst > 0 and (", " .. nEst .. " daily") or "")
  return spec, view
end

-- Chart input for an item and range. Returns spec, the points in view.
function UI.ChartSpec(key, range)
  local opts = ns.GetDB().opts
  local spec = { style = opts.chart, volume = opts.showVolume }
  local view = {}
  local days
  for _, r in ipairs(RANGES) do
    if r.value == range then
      if r.hours then return HourlySpec(key, r.hours, spec, view) end
      days = r.days
    end
  end
  local s = ns.Series(key)
  local today = ns.Today()
  spec.from = days and (today - days + 1) or (s[1] and s[1].day or today)
  spec.to = math.max(today, s[#s] and s[#s].day or today)
  spec.points = {}
  for _, e in ipairs(s) do
    e.x = e.day
    spec.points[#spec.points + 1] = e
    if e.day >= spec.from and e.day <= spec.to then view[#view + 1] = e end
  end
  if #s == 0 then spec.message = "No price data yet.\nScan the auction house with Auctionator, or load the Umbral feed."
  elseif #view == 0 then spec.message = "No scans in this period. Try a longer range." end
  local E, id = ns.Extra, tonumber(key)
  if opts.showHouses and E and E.Active() and id and E.MAIN then
    local houses = {}
    for _, h in ipairs(E.OtherHouseIDs()) do if E.Shown(h) then houses[#houses + 1] = h end end
    spec.overlays = {}
    for _, h in ipairs(houses) do
      local pts = {}
      for _, e in ipairs(E.HouseDays(h, id)) do pts[#pts + 1] = { x = e.day, price = e.price, low = e.low, qty = e.qty } end
      if #pts > 0 then spec.overlays[#spec.overlays + 1] = { label = E.HouseName(h), color = UI.HouseColor(h), points = pts } end
    end
    spec.mainLabel = E.HouseName(E.MAIN)
  end
  spec.labelX = DayLabel
  spec.onHover = DailyHover
  return spec, view
end

local STAT_LABELS = { "Now", "Median", "Low", "High", "Listed", "Data points" }

local function BuildOverview(parent)
  local p = CreateFrame("Frame", nil, parent)
  p.ranges = UI.Segmented(p, RANGES, 18, function(v) UI.SetOpt("range", v); p:Update(UI.state.key) end)
  p.ranges:SetPoint("TOPLEFT", 0, -6)

  local function opt(label, key, tip)
    local b = UI.Button(p, label, 58, 18, { tip = tip, accent = true })
    b:SetScript("OnClick", function() UI.SetOpt(key, not UI.Opt(key)); p:Update(UI.state.key) end)
    b.key = key
    return b
  end
  p.style = UI.Button(p, "", 50, 18, { tip = "Line chart or bars" })
  p.style:SetPoint("TOPRIGHT", 0, -6)
  p.style:SetScript("OnClick", function() UI.SetOpt("chart", UI.Opt("chart") == "bars" and "line" or "bars"); p:Update(UI.state.key) end)
  p.vol = opt("Volume", "showVolume", "Units listed, under the chart")
  p.vol:SetPoint("RIGHT", p.style, "LEFT", -4, 0)
  p.houses = opt("Houses", "showHouses", "Other auction houses' prices as lines (Umbral feed)")
  p.houses:SetPoint("RIGHT", p.vol, "LEFT", -4, 0)

  p.chart = UI.Chart(p)
  p.chart:SetPoint("TOPLEFT", 0, -30)
  p.chart:SetPoint("BOTTOMRIGHT", 0, 96)

  -- Stats strip.
  p.stats = CreateFrame("Frame", nil, p)
  p.stats:SetPoint("BOTTOMLEFT", 0, 54); p.stats:SetPoint("BOTTOMRIGHT", 0, 54)
  p.stats:SetHeight(36)
  p.stats.bg = UI.Solid(p.stats, "BACKGROUND", C.card); p.stats.bg:SetAllPoints()
  p.cells = {}
  for i, l in ipairs(STAT_LABELS) do
    local cell = CreateFrame("Frame", nil, p.stats)
    cell.label = UI.Text(cell, "GameFontDisableSmall", "LEFT"); cell.label:SetPoint("TOPLEFT", 8, -5)
    cell.label:SetText(l)
    cell.value = UI.Text(cell, "GameFontHighlightSmall", "LEFT"); cell.value:SetPoint("BOTTOMLEFT", 8, 5)
    cell.value:SetPoint("RIGHT", -2, 0); cell.value:SetWordWrap(false)
    p.cells[i] = cell
  end
  p.stats:SetScript("OnSizeChanged", function(self)
    local w = (self:GetWidth() or 480) / #p.cells
    for i, cell in ipairs(p.cells) do
      cell:ClearAllPoints(); cell:SetPoint("TOPLEFT", (i - 1) * w, 0); cell:SetSize(w, 36)
    end
  end)
  p.stats:GetScript("OnSizeChanged")(p.stats)

  -- Advice: the verdict and auction house prices.
  p.advice = CreateFrame("Frame", nil, p)
  p.advice:SetPoint("BOTTOMLEFT", 0, 6); p.advice:SetPoint("BOTTOMRIGHT", 0, 6)
  p.advice:SetHeight(42)
  p.advice.bg = UI.Solid(p.advice, "BACKGROUND", C.card); p.advice.bg:SetAllPoints()
  p.advice.bar = UI.Solid(p.advice, "ARTWORK", C.muted)
  p.advice.bar:SetWidth(3); p.advice.bar:SetPoint("TOPLEFT"); p.advice.bar:SetPoint("BOTTOMLEFT")
  p.advice.line1 = UI.Text(p.advice, "GameFontHighlightSmall", "LEFT")
  p.advice.line1:SetPoint("TOPLEFT", 12, -7); p.advice.line1:SetPoint("RIGHT", -8, 0); p.advice.line1:SetWordWrap(false)
  p.advice.line2 = UI.Text(p.advice, "GameFontDisableSmall", "LEFT")
  p.advice.line2:SetPoint("BOTTOMLEFT", 12, 7); p.advice.line2:SetPoint("RIGHT", -8, 0); p.advice.line2:SetWordWrap(false)
  p.advice:EnableMouse(true)
  p.advice:SetScript("OnEnter", function(self)
    UI.ShowTip(self, function(tt)
      tt:SetText("Advice", 1, 1, 1)
      local adv = self.adv
      if adv then
        tt:AddDoubleLine("Post at", ns.Money(adv.post), 1, 1, 1, 1, 1, 1)
        tt:AddLine("Just under today's market price (the usual price when today's looks like a one-off).", 0.6, 0.6, 0.6, true)
        tt:AddDoubleLine("You get after the 5% cut", ns.Money(adv.proceeds), 1, 1, 1, 0.8, 0.8, 0.8)
        if adv.fair then tt:AddDoubleLine("Usual price (14-day median)", ns.Money(adv.fair), 1, 1, 1, 0.8, 0.8, 0.8) end
        if adv.buyUnder then
          tt:AddDoubleLine("Buy to resell at or under", ns.Money(adv.buyUnder), 1, 1, 1, 1, 1, 1)
          tt:AddLine("Leaves your minimum profit and a 15% return when reposted at the usual price.", 0.6, 0.6, 0.6, true)
        end
        if adv.vendor then tt:AddDoubleLine("A vendor pays", ns.Money(adv.vendor), 1, 1, 1, 0.8, 0.8, 0.8) end
      end
      if self.flip then UI.FlipTip(tt, self.flip) end
    end, "ANCHOR_TOP")
  end)
  p.advice:SetScript("OnLeave", UI.HideTip)

  function p:Update(key)
    local opts = ns.GetDB().opts
    self.ranges:Select(opts.range)
    self.style:SetLabel(opts.chart == "bars" and "Bars" or "Line")
    self.vol:SetSelected(opts.showVolume)
    self.houses:SetSelected(opts.showHouses)
    local anyOther = false
    for _, h in ipairs(ns.Extra and ns.Extra.has and ns.Extra.OtherHouseIDs() or {}) do anyOther = anyOther or ns.Extra.Shown(h) end
    self.houses:SetShown(anyOther)
    local spec, view = UI.ChartSpec(key, opts.range)
    self.chart:SetData(spec)

    -- Stats from the points in view, outliers left out.
    local prices = {}
    for _, e in ipairs(view) do if not e.odd then prices[#prices + 1] = e.price end end
    local vals = { "-", "-", "-", "-", "-", spec.countText or tostring(#view) }
    if #prices > 0 then
      local sorted = {}
      for i, v in ipairs(prices) do sorted[i] = v end
      local med = ns.Median(sorted)
      local last = view[#view]
      vals[1] = ns.Money(last.price)
      vals[2] = ns.Money(med)
      vals[3] = ns.Money(sorted[1])
      vals[4] = ns.Money(sorted[#sorted])
      vals[5] = last.qty and tostring(last.qty) or "-"
    end
    for i, cell in ipairs(self.cells) do cell.value:SetText(vals[i]) end
    self.statText = table.concat(vals, " | ")

    -- Advice.
    local a = self.advice
    local ok, r = pcall(ns.Market.Analyze, key)
    r = ok and r or nil
    local best = r and (r.arb and (not r.flip or r.arb.profit > (r.profit or 0)) and r.arb or r)
    local l1, color = "", C.muted
    if best then
      l1 = best.verdict or ""
      if best.flip and best.profit then l1 = l1 .. "  " .. UI.GREEN .. "+" .. ns.Short(best.profit) .. (best.kind == "vendor" and " each" or " after cut") .. "|r"; color = C.green
      elseif best.verdict and best.verdict:find("^Expensive") then color = C.orange end
    elseif tonumber(key) then
      l1 = "Not enough price history to judge this item yet."
    else
      l1 = "Variant prices: see the chart and the Market tab."
    end
    a.flip = best and best.flip and best or nil
    a.line1:SetText(l1)
    a.bar:SetColorTexture(color[1], color[2], color[3], 1)
    local adv = ns.Market.Advice(key)
    local parts = {}
    if adv then
      parts[#parts + 1] = "Post at " .. UI.WHITE .. ns.Short(adv.post) .. "|r"
      if adv.buyUnder then parts[#parts + 1] = "buy under " .. UI.WHITE .. ns.Short(adv.buyUnder) .. "|r" end
      if adv.fair then parts[#parts + 1] = "usual " .. ns.Short(adv.fair) end
      if adv.wait then parts[#parts + 1] = UI.ORANGE .. "below usual; selling later may pay more|r" end
      if adv.vendor then parts[#parts + 1] = "vendor " .. ns.Short(adv.vendor) end
    end
    a.adv = adv
    local sum = ns.Summary(ns.Series(key))
    if sum and sum.last.thin and sum.last.low then parts[#parts + 1] = UI.ORANGE .. "a few at " .. ns.Short(sum.last.low) .. "|r" end
    a.line2:SetText(table.concat(parts, "  ·  "))
  end
  return p
end

-- Market sheet ----------------------------------------------------------------------------------
local function MarketSheet(sh, key)
  local E, M = ns.Extra, ns.Market
  local id = ns.KeyID(key)
  local r = tonumber(key) and M.Analyze(key) or nil
  local umbral = false

  sh:Heading("Item")
  local info = r and r.info or M.Info(id)
  sh:Row("Category", info.label or "Other")
  if r and r.liq then
    sh:Meter("Liquidity", r.liq / 3, M.LIQ_LABEL[r.liq], r.liq >= 2 and C.green or C.orange)
    if r.liqWhy then sh:Text((r.liqWhy:gsub("^%l", string.upper)), C.muted) end
  end
  if r and r.trend then
    sh:Row("Demand outlook", r.trend, r.trend == "Rising" and C.green or ((r.trend == "Falling" or r.trend == "Weak") and C.orange or nil))
    if r.trendWhy then sh:Text((r.trendWhy:gsub("^%l", string.upper)), C.muted) end
  end

  local used = E and E.UsedIn(id)
  if (r and r.usage) or used then
    sh:Heading("Who uses it")
    if r and r.usage then sh:Text(r.usage, C.blue) end
    if r and r.use then
      if #r.use.main > 0 then sh:Text("BiS: " .. table.concat(r.use.main, ", "), C.text) end
      if #r.use.alt > 0 then sh:Text("Alternative: " .. table.concat(r.use.alt, ", "), C.muted) end
    end
    if used then
      sh:Row("Reagent in", #used .. " recipe" .. (#used > 1 and "s" or ""))
      for i = 1, math.min(6, #used) do
        local rc = used[i]
        sh:Row("   " .. (rc.name or "?"), E.ProfName(rc.prof) .. ((rc.skill or 0) > 0 and (" " .. rc.skill) or "") .. "  ·  x" .. (rc.reagents[id] or 1))
      end
      if #used > 6 then sh:Text("...and " .. (#used - 6) .. " more (Crafting tab)", C.faint) end
    end
  end

  local t = E and E.TSM(id)
  if t then
    umbral = true
    sh:Heading("Sales (TSM, whole region)")
    sh:Row("Sold per day", "~" .. M.Count(t.sold))
    sh:Meter("Auctions that sell", t.rate, math.floor(t.rate * 100 + 0.5) .. "%", t.rate >= 0.3 and C.green or C.orange)
    if t.avg then sh:Row("Average sale price", ns.Money(t.avg)) end
  end

  if E and E.Active() and E.MAIN then
    local here = E.Snap(E.MAIN, key)
    local others = E.OtherHouses(key)
    if here or #others > 0 then
      umbral = true
      sh:Heading("Auction houses (latest scan)")
      local cur = here and here.mkt or (r and r.price)
      local function row(s, mine)
        local fair = tonumber(key) and (mine and r and r.fair or E.HouseFair(s.house, id))
        local v = ns.Short(s.mkt)
        if not mine and cur and cur > 0 then v = v .. " " .. ns.Pct(s.mkt / cur - 1) end
        v = v .. UI.GREY .. "  ·  " .. (s.qty or 0) .. " listed" .. (fair and ("  ·  usually " .. ns.Short(fair)) or "") .. "|r"
        sh:Row(E.HouseName(s.house) .. (mine and " (yours)" or ""), v, UI.HouseColor(s.house))
      end
      if here then row(here, true) end
      for _, o in ipairs(others) do row(o, false) end
      if here and here.chg then sh:Row("Change over 24 hours", ns.Pct(here.chg / 100)) end
    end
  end

  if r and r.fair then
    sh:Heading("Flip analysis")
    sh:Row("Usual price (14-day median)", ns.Money(r.fair))
    if r.price then sh:Row("Price now", ns.Money(r.price) .. "  " .. ns.Pct(r.price / r.fair - 1)) end
    if r.sell then sh:Row(r.kind == "vendor" and "Vendor pays" or "Repost at", ns.Money(r.sell)) end
    if r.buyUnder and r.buyUnder > 0 then sh:Row("Buy at or under", ns.Money(r.buyUnder)) end
    if r.profit then sh:Row("Profit after cut", UI.Profit(r.profit) .. (r.roi and (UI.GREY .. string.format("  (%+.0f%%)", r.roi * 100) .. "|r") or "")) end
    if r.qtyNow and r.qtyMed then sh:Row("Listed now / usually", r.qtyNow .. " / " .. math.floor(r.qtyMed + 0.5)) end
    sh:Text(r.verdict or "", r.flip and C.green or C.text)
    if r.supplyHigh then sh:Text("Supply is twice the usual, so it may take longer to sell.", C.orange) end
    if r.thinNote then sh:Text(r.thinNote .. "; they may already be gone.", C.orange) end
    if r.arb then sh:Text(r.arb.verdict .. "  " .. UI.Profit(r.arb.profit), C.green) end
  elseif r and r.verdict then
    sh:Heading("Flip analysis")
    sh:Text(r.verdict, C.text)
  end

  if not r and not t and not tonumber(key) then
    sh:Heading("Variant")
    sh:Text("Random-suffix variants have prices but no flip analysis.", C.muted)
  end
  if umbral then sh:Gap(4); sh:Text(UI.CREDIT_LINE, C.faint) end
end

-- Crafting sheet ----------------------------------------------------------------------------------
-- Shared by the item page's Crafting tab and the recipe page (enchants).
local function ProfLine(e)
  local E = ns.Extra
  local mine = E.MyProfessions()
  return E.ProfName(e.prof) .. (e.skill > 0 and (" " .. e.skill) or "")
    .. (ns.Craft.Mine(e, mine) and "" or UI.GREY .. "  (not yours at your skill)|r")
end

local function Usually(now, usual)
  if not (usual and now) or math.abs(usual - now) <= now * 0.03 then return "" end
  return UI.GREY .. "  ·  usually " .. ns.Short(usual) .. "|r"
end

-- Reagent rows with today's and the usual cost, crafted-reagent hints and the totals.
local function ReagentRows(sh, e)
  local E = ns.Extra
  for _, pt in ipairs(e.parts) do
    local label = pt.n .. "x " .. ns.NameOf(tostring(pt.id))
    if pt.now then
      sh:Row(label, ns.Money(pt.now * pt.n) .. (pt.est and UI.GREY .. " (vendor)|r" or "") .. Usually(pt.now * pt.n, pt.usual and pt.usual * pt.n))
    else
      sh:Row(label, UI.ORANGE .. "no price|r")
    end
    if pt.craft then
      sh:Text("   Craftable for " .. ns.Money(pt.craft.per) .. " each (" .. (pt.craft.recipe.name or "?") .. ", "
        .. E.ProfName(pt.craft.recipe.prof) .. ")" .. (pt.now and (", " .. string.format("%.0f%%", (1 - pt.craft.per / pt.now) * 100) .. " less than buying") or ""), C.blue)
    end
  end
  if e.cost then
    sh:Row("Reagents now", ns.Money(e.cost))
    if e.usual then sh:Row("Reagents usually (14-day median)", ns.Money(e.usual) .. (e.trend and ("  " .. ns.Pct(e.trend)) or "")) end
    if e.best then sh:Row("With the cheaper crafted reagents", ns.Money(e.best), C.blue) end
  else
    sh:Text(e.missing .. " reagent" .. (e.missing > 1 and "s have" or " has") .. " no price, so the total can't be worked out.", C.orange)
  end
end

-- The item that teaches the recipe, and what it costs.
local function LearnedFrom(sh, rc)
  for _, tid in ipairs(rc.taught or {}) do
    local n = ns.NameOf(tostring(tid))
    if n and not n:find("^Item %d+$") then
      local p = ns.Market.PriceOf(tid)
      sh:Row("Learned from", n .. (p and (UI.GREY .. "  ·  " .. ns.Short(p) .. "|r") or ""))
      return
    end
  end
end

local function VendorNote(sh, e)
  if e.est then sh:Text("(vendor) = bought from a vendor: the price Auctionator saw at a merchant, or about four times what a vendor pays when it isn't on the auction house.", C.faint) end
end

-- The estimate for an enchant: what to charge, then the reagents.
function UI.EnchantSheet(sh, e)
  local K = ns.Craft
  sh:Heading("Price to charge")
  if e.charge then
    sh:Row("With your reagents", UI.GOLD .. ns.Money(e.charge) .. "|r" .. UI.GREY .. "  ·  reagents + " .. math.floor(e.fee * 100 + 0.5) .. "% fee|r")
    if e.fee > 0 then sh:Row("They bring the reagents", ns.Money(e.feeOnly)) end
    if e.usual and e.usual ~= e.cost then sh:Row("At the usual reagent prices", ns.Money(K.Nice(e.usual * (1 + e.fee)))) end
    local note = K.HistoryNote(e)
    if note then sh:Text(note, e.trend and e.trend < 0 and C.green or C.orange) end
    sh:Text("The fee is set in Settings, under Crafting.", C.faint)
  else
    sh:Text(e.verdict or "", C.orange)
  end
  sh:Heading("Reagents")
  ReagentRows(sh, e)
  sh:Heading("Recipe")
  local slot, what = K.SlotOf(e.name)
  if slot then sh:Row("Slot", slot .. UI.GREY .. "  ·  " .. what .. "|r") end
  sh:Row("Profession", ProfLine(e))
  LearnedFrom(sh, e.recipe)
  VendorNote(sh, e)
end

-- Craft or buy for an item, from its cheapest recipe.
local function M_Count(n) return ns.Market.Count(n) end
local KIND_COLOR = { sell = C.green, craft = C.green, buy = C.orange, vendor = C.orange }
local function CompareRows(sh, e)
  local K = ns.Craft
  sh:Heading("Craft or buy")
  sh:Text(e.verdict or "", KIND_COLOR[e.kind] or C.muted)
  if e.unit then sh:Row("Craft one", ns.Money(e.unit) .. (e.qty ~= 1 and (UI.GREY .. "  ·  " .. M_Count(e.qty) .. " made a craft|r") or "")) end
  if e.value then
    sh:Row(e.vendor and "Buy one from a vendor" or "Buy one on the auction house", ns.Money(e.value) .. Usually(e.value, e.valueUsual))
    if e.odd then sh:Row("Listed today", UI.ORANGE .. ns.Money(e.valueNow) .. "|r" .. UI.GREY .. "  ·  a one-off, so the usual price is used|r") end
  end
  if e.save then sh:Row(e.save >= 0 and "Crafting saves" or "Crafting costs more by", (e.save >= 0 and UI.GREEN or UI.RED) .. ns.Money(math.abs(e.save)) .. "|r a piece") end
  if e.profit then
    sh:Row("Profit after cut" .. (e.qty ~= 1 and (" (" .. M_Count(e.qty) .. " made)") or ""), UI.Profit(e.profit) .. UI.GREY .. string.format("  (%+.0f%%)", (e.roi or 0) * 100) .. "|r"
      .. (e.profitUsual and (UI.GREY .. "  ·  usually |r" .. UI.Profit(e.profitUsual)) or ""))
  end
  if e.liq then sh:Row("Liquidity", ns.Market.LIQ_LABEL[e.liq]) end
  local note = K.HistoryNote(e)
  if note then sh:Text(note, C.muted) end
end

local function CraftSheet(sh, key)
  local E, M, K = ns.Extra, ns.Market, ns.Craft
  local id = ns.KeyID(key)
  local made = id and K.ForItem(id) or {}
  local e = made[1]
  if e then
    CompareRows(sh, e)
    sh:Heading("Made by " .. e.name)
    sh:Row("Profession", ProfLine(e))
    ReagentRows(sh, e)
    LearnedFrom(sh, e.recipe)
    VendorNote(sh, e)
    if #made > 1 then
      sh:Heading("Other recipes")
      for i = 2, #made do
        local o = made[i]
        sh:Row(o.name, E.ProfName(o.prof) .. "  ·  " .. (o.unit and (ns.Short(o.unit) .. " each") or UI.ORANGE .. "no price|r"))
      end
    end
  end
  local used = E and E.UsedIn(id)
  if used then
    sh:Heading("Used in " .. #used .. " recipe" .. (#used > 1 and "s" or ""))
    for i = 1, math.min(20, #used) do
      local rc = used[i]
      local prod = rc.product and M.PriceOf(rc.product)
      sh:Row((rc.reagents[id] or 1) .. "x in " .. (rc.name or "?"),
        E.ProfName(rc.prof) .. ((rc.skill or 0) > 0 and (" " .. rc.skill) or "") .. (prod and (UI.GREY .. "  ·  makes " .. ns.Short(prod) .. "|r") or ""))
    end
    if #used > 20 then sh:Text("...and " .. (#used - 20) .. " more.", C.faint) end
  end
  if not e and not used then sh:Text("No known recipe makes or uses this item.", C.muted) end
  if ns.UseFeed() then sh:Gap(4); sh:Text(UI.CREDIT_LINE, C.faint) end
end

local function SheetTab(fill)
  return function(parent)
    local p = CreateFrame("Frame", nil, parent)
    p.sheet = UI.Sheet(p)
    p.sheet:SetPoint("TOPLEFT", 0, -6); p.sheet:SetPoint("BOTTOMRIGHT", 0, 4)
    function p:Update(key)
      local sh = self.sheet
      sh.rebuild = function() self:Update(self.key) end
      if self.key ~= key then sh.scroll, self.key = 0, key end
      sh:Begin()
      local ok, err = pcall(fill, sh, key)
      if not ok then sh:Text("Error: " .. tostring(err), C.red); if geterrorhandler then geterrorhandler()(err) end end
      sh:End()
    end
    return p
  end
end

UI.RegisterDetailTab({ id = "overview", label = "Overview", order = 10, build = BuildOverview })
UI.RegisterDetailTab({ id = "market", label = "Market", order = 20, build = SheetTab(MarketSheet) })
UI.RegisterDetailTab({ id = "craft", label = "Crafting", order = 30, build = SheetTab(CraftSheet),
  shown = function() return ns.Extra and ns.Extra.has end })

-- The recipe page: an enchant (no item to show), with its price estimate.
local function RecipeSheet(sh, rc)
  local e = ns.Craft.Estimate(rc)
  if e.enchant then UI.EnchantSheet(sh, e)
  else
    CompareRows(sh, e)
    sh:Heading("Reagents")
    ReagentRows(sh, e)
    sh:Heading("Recipe")
    sh:Row("Profession", ProfLine(e))
    LearnedFrom(sh, rc)
    VendorNote(sh, e)
  end
  if ns.UseFeed() then sh:Gap(4); sh:Text(UI.CREDIT_LINE, C.faint) end
end
local BuildRecipePage = SheetTab(RecipeSheet)

-- The page ------------------------------------------------------------------------------------------
function UI.BuildDetail(d)
  d.header = BuildHeader(d)
  d.tabs = UI.TabStrip(d, nil, function(id) UI.SetOpt("detailTab", id); d:Update() end)
  d.tabs:SetPoint("TOPLEFT", d.header, "BOTTOMLEFT", 0, -8)
  d.tabs:SetPoint("TOPRIGHT", d.header, "BOTTOMRIGHT", 0, -8)
  d.body = CreateFrame("Frame", nil, d)
  d.body:SetPoint("TOPLEFT", d.tabs, "BOTTOMLEFT", 0, 0)
  d.body:SetPoint("BOTTOMRIGHT", -12, 4)
  d.pages = {}
  d.empty = UI.Text(d, "GameFontDisable", "CENTER")
  d.empty:SetPoint("CENTER", 0, 20)
  d.empty:SetWidth(360)
  d.empty:SetText("Pick an item on the left, search for one,\nor hover an item and type " .. UI.GOLD .. "/ph|r.\n\n"
    .. UI.FAINT .. "At the auction house, items you pick in Auctionator open here.|r")

  local function Visible()
    local out = {}
    for _, t in ipairs(UI.detailTabs) do
      if not t.shown or t.shown(UI.state.key) then out[#out + 1] = t end
    end
    return out
  end

  -- A recipe instead of an item: the header shows the enchant, the body its estimate.
  function d:ShowRecipe(rc)
    local h = self.header
    h:Show(); self.tabs:Hide(); self.body:Show(); self.empty:Hide()
    for _, pg in pairs(self.pages) do pg:Hide() end
    h.iconBtn.icon:SetTexture(UI.SpellIcon(rc.spell))
    h.name:SetText(UI.GOLD .. (rc.name or "?") .. "|r")
    h.watch:Hide()
    h.ah:SetShown(UI.AHOpen())
    h.ah.tip = "Search the auction house for the reagents (with Auctionator, in its Shopping tab)"
    local e = ns.Craft.Estimate(rc)
    if e.cost then
      h.sub:SetText(ns.Money(e.cost) .. UI.GREY .. " in reagents" .. (e.charge and ("  ·  charge about " .. ns.Short(e.charge)) or "")
        .. (e.trend and ("  ·  " .. "|r" .. ns.Pct(e.trend) .. UI.GREY .. " vs usual") or "") .. "|r")
    else
      h.sub:SetText(UI.GREY .. "Some reagents have no price yet.|r")
    end
    if not self.recipePage then
      self.recipePage = BuildRecipePage(self.body)
      self.recipePage:SetAllPoints(self.body)
    end
    self.recipePage:Show()
    self.recipePage:Update(rc)
    self.current = self.recipePage
  end

  function d:Update()
    local key = UI.state.key
    local h = self.header
    if self.recipePage then self.recipePage:Hide() end
    if not key and UI.state.recipe then return self:ShowRecipe(UI.state.recipe) end
    if not key then
      h:Hide(); self.tabs:Hide(); self.body:Hide(); self.empty:Show()
      return
    end
    h:Show(); self.tabs:Show(); self.body:Show(); self.empty:Hide()
    h.watch:Show()
    h.ah.tip = "Search the auction house for this item (with Auctionator, in its Shopping tab)"
    local DB = ns.GetDB()
    h.iconBtn.icon:SetTexture(ns.IconOf(key))
    h.name:SetText(UI.ItemName(key))
    local watched = DB.watch[key]
    h.watch:SetLabel(watched and "Watching" or "Watch")
    h.watch:SetSelected(watched)
    h.watch.icon:SetDesaturated(not watched)
    h.ah:SetShown(UI.AHOpen())
    local sum = ns.Summary(ns.Series(key))
    if sum then
      h.sub:SetText(ns.Money(sum.last.price) .. (sum.pct and ("   " .. ns.Pct(sum.pct) .. UI.GREY .. " vs 14-day median|r") or "")
        .. UI.GREY .. "   " .. ns.Stamp(sum.last) .. (sum.last.qty and ("  ·  " .. sum.last.qty .. " listed") or "") .. "|r")
    else
      h.sub:SetText(UI.GREY .. "No price data yet. Scan the auction house with Auctionator.|r")
    end

    local vis = Visible()
    local cur = DB.opts.detailTab
    local found
    for _, t in ipairs(vis) do if t.id == cur then found = true end end
    if not found then cur = vis[1].id end
    self.tabs:SetTabs(vis)
    self.tabs:Select(cur)
    for id, pg in pairs(self.pages) do pg:SetShown(id == cur) end
    local page = self.pages[cur]
    if not page then
      page = UI.detailById[cur].build(self.body)
      page:SetAllPoints(self.body)
      self.pages[cur] = page
    end
    page:Show()
    page:Update(key)
    self.current = page
  end
end
