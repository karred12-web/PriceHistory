-- Price History lines in item tooltips.

local ADDON, ns = ...
local UI = ns.UI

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
  local W, G, Y = { 1, 1, 1 }, { 0.8, 0.8, 0.8 }, { 0.55, 0.55, 0.55 }
  local function row(l, r, rc) tt:AddDoubleLine(l, r, 1, 1, 1, (rc or W)[1], (rc or W)[2], (rc or W)[3]) end
  tt:AddLine(" ")
  tt:AddDoubleLine(UI.GOLD .. "Price History|r", ns.Stamp(last), 1, 1, 1, Y[1], Y[2], Y[3])
  -- Price now, against the usual (14-day median) price.
  local vs = sum.pct and math.abs(sum.pct) >= 0.03 and ("  " .. ns.Pct(sum.pct)) or ""
  row("Now", ns.Money(last.price) .. vs)
  if sum.med then row("Usual", ns.Money(sum.med), G) end
  if last.thin and last.low then row("A few at", ns.Money(last.low), { 1, 0.55, 0.15 }) end
  if last.odd then tt:AddLine("Latest price looks like a one-off; check the auction house.", 0.7, 0.7, 0.75, true) end
  -- How much is listed and how fast it sells.
  local E, umbral = ns.Extra, last.src == "feed"
  local t = E and E.TSM(ns.KeyID(key))
  local supply = {}
  if last.qty then supply[#supply + 1] = last.qty .. " listed" end
  if t then supply[#supply + 1] = "~" .. ns.Market.Count(t.sold) .. " sold/day"; umbral = true end
  if #supply > 0 then row("Supply", table.concat(supply, ", "), G) end
  local others = E and E.OtherHouses(key) or {}
  if #others > 0 then
    local parts = {}
    for _, o in ipairs(others) do parts[#parts + 1] = E.HouseName(o.house) .. " " .. ns.Short(o.mkt) end
    row("Other houses", table.concat(parts, ", "), G)
    umbral = true
  end
  -- One idea at most: a flip, or who uses it.
  local ok, r = pcall(ns.Market.Analyze, key)
  if ok and r then
    local best = r.arb and (not r.flip or r.arb.profit > (r.profit or 0)) and r.arb or r
    if best.flip and best.kind == "arb" then
      tt:AddLine(UI.GREEN .. "Flip:|r buy on " .. E.HouseName(best.buyHouse) .. " under " .. ns.Short(best.buyUnder)
        .. ", sell on " .. E.HouseName(best.sellHouse) .. " at " .. ns.Short(best.sell), 1, 1, 1, true)
    elseif best.flip and best.kind == "vendor" then
      tt:AddLine(UI.GREEN .. "Flip:|r buy under " .. ns.Short(best.buyUnder) .. ", a vendor pays " .. ns.Short(best.sell), 1, 1, 1, true)
    elseif best.flip then
      tt:AddLine(UI.GREEN .. "Flip:|r buy under " .. ns.Short(best.buyUnder) .. ", repost at " .. ns.Short(best.sell), 1, 1, 1, true)
    elseif r.use then
      tt:AddLine(r.usage, 0.6, 0.8, 1, true)
    end
  end
  if umbral then tt:AddLine(UI.CREDIT_LINE, 0.5, 0.5, 0.5) end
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
