-- Price History lines in item tooltips.

local ADDON, ns = ...
local UI = ns.UI

-- Money the way Auctionator writes it in the same tooltip: digits with coin icons.
local COIN = "|TInterface\\MoneyFrame\\UI-%sIcon:12:12:0:0|t"
local GOLD_I, SILVER_I, COPPER_I = COIN:format("Gold"), COIN:format("Silver"), COIN:format("Copper")
local function Coins(c)
  if not c or c <= 0 then return "n/a" end
  c = math.floor(c + 0.5)
  local g, s, k = math.floor(c / 10000), math.floor(c % 10000 / 100), c % 100
  if g > 0 then return string.format("%d %s %02d %s %02d %s", g, GOLD_I, s, SILVER_I, k, COPPER_I) end
  if s > 0 then return string.format("%d %s %02d %s", s, SILVER_I, k, COPPER_I) end
  return string.format("%d %s", k, COPPER_I)
end
UI.TooltipCoins = Coins

-- Counts with thousands separators: 8,194.
local function Count(n)
  local txt = ns.Market.Count(n)
  if not txt:find("^%d+$") then return txt end
  return (txt:reverse():gsub("(%d%d%d)", "%1,"):reverse():gsub("^,", ""))
end

-- Our lines in the tooltip's normal body font, the one Auctionator's lines use. Tooltip lines are
-- reused, and lines added late can carry a smaller font from an earlier tooltip.
local function BodyFont(tt, from)
  local name, font = tt.GetName and tt:GetName(), GameTooltipText
  local n = tt.NumLines and tt:NumLines()
  if not (name and font and n) then return end
  for i = from, n do
    for _, side in ipairs({ "Left", "Right" }) do
      local fs = _G[name .. "Text" .. side .. i]
      if fs and fs.SetFontObject then fs:SetFontObject(font) end
    end
  end
end

local function AddInfo(tt, link, id)
  local DB = ns.GetDB()
  if not (DB and DB.opts.tooltip) then return end
  local key = ns.KeyFor(link, id)
  if not key then return end
  local s = ns.Series(key)
  local sum = ns.Summary(s)
  if not sum then return end
  ns.Learn(key, link)
  local last = sum.last
  local first = (tt.NumLines and tt:NumLines() or 0) + 1
  -- Labels in the game's yellow and values in white, like Auctionator's Vendor and Auction lines.
  local L, W, N = { 1, 0.82, 0 }, { 1, 1, 1 }, { 0.65, 0.65, 0.65 }
  local function row(l, r, rc)
    rc = rc or W
    tt:AddDoubleLine(l, r, L[1], L[2], L[3], rc[1], rc[2], rc[3])
  end
  local function note(text, c) c = c or N; tt:AddLine(text, c[1], c[2], c[3], true) end
  tt:AddLine(" ")
  -- A feed price is outdated once the next scan should have reached this PC: the game reads the
  -- feed files only when the interface loads, so the newer prices wait for a reload.
  local nxt = last.src == "feed" and ns.NextData()
  local old = nxt and time() >= nxt and (" " .. UI.ORANGE .. "(outdated)|r") or ""
  tt:AddDoubleLine(UI.GOLD .. "Price History|r", "per unit · " .. ns.DataWhen(last) .. old, 1, 1, 1, N[1], N[2], N[3])
  -- The latest day's price: the feed's average of the cheapest 15% of listings, or Auctionator's
  -- lowest buyout. Then the median of the 14 days before it, and how far today is from that.
  row(last.src == "feed" and "Market price (cheapest 15%)" or "Lowest buyout", Coins(last.price))
  if sum.med then row("14-day median", Coins(sum.med)) end
  if sum.pct and math.abs(sum.pct) >= 0.03 then
    local up = sum.pct > 0
    row("Compared with median", string.format("%.0f%% %s", math.abs(sum.pct) * 100, up and "higher" or "lower"),
      up and { 1, 0.38, 0.38 } or { 0.38, 1, 0.38 })
  end
  if last.thin and last.low then row("Cheapest (only a few units)", Coins(last.low), { 1, 0.55, 0.15 }) end
  if last.odd then note("This price is far from the days around it, so it may be a single listing.") end
  -- How much is listed and how fast it sells.
  local E, M = ns.Extra, ns.Market
  if last.qty then row("Units listed", Count(last.qty)) end
  local t = E and E.TSM(ns.KeyID(key))
  if t then row("Sold per day", "~" .. Count(t.sold)) end
  for _, o in ipairs(E and E.OtherHouses(key) or {}) do
    row(E.HouseName(o.house) .. " auction house", Coins(o.mkt))
  end
  -- One idea at most: a flip, or who uses it. Profits are per unit at today's price.
  local ok, r = pcall(M.Analyze, key)
  if ok and r then
    local best = r.arb and (not r.flip or r.arb.profit > (r.profit or 0)) and r.arb or r
    local flip = UI.GREEN .. "Flip:|r "
    local gain = best.profit and best.profit > 0 and (" (+" .. ns.Short(best.profit) .. " each") or nil
    if best.flip and best.kind == "arb" then
      note(flip .. "buy on the " .. E.HouseName(best.buyHouse) .. " auction house at or under " .. ns.Short(best.buyUnder)
        .. ", sell on the " .. E.HouseName(best.sellHouse) .. " one at " .. ns.Short(best.sell)
        .. (gain and (gain .. " after the auction house cut)") or ""), W)
    elseif best.flip and best.kind == "vendor" then
      note(flip .. "buy at or under " .. ns.Short(best.buyUnder) .. ", sell to a vendor for " .. ns.Short(best.sell)
        .. (gain and (gain .. ")") or ""), W)
    elseif best.flip then
      note(flip .. "buy at or under " .. ns.Short(best.buyUnder) .. ", relist at " .. ns.Short(best.sell)
        .. (gain and (gain .. " after the auction house cut)") or ""), W)
    elseif r.use then
      note(r.usage, { 0.6, 0.8, 1 })
    end
  end
  BodyFont(tt, first)
  tt:Show()
end
UI.AddTooltipInfo = AddInfo

local function HookTooltips()
  local ok = pcall(function()
    TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, function(tt, data)
      if tt ~= GameTooltip and tt ~= ItemRefTooltip then return end
      local _, link = tt:GetItem()
      AddInfo(tt, link, data and data.id)
    end)
  end)
  if not ok then
    for _, tt in ipairs({ GameTooltip, ItemRefTooltip }) do
      tt:HookScript("OnTooltipSetItem", function(self)
        local _, link = self:GetItem()
        AddInfo(self, link)
      end)
    end
  end
end

ns.On("READY", HookTooltips)
