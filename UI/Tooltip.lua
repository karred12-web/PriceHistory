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
  tt:AddLine(" ")
  tt:AddDoubleLine(UI.GOLD .. "Price History|r", ns.Stamp(last), 1, 1, 1, 0.55, 0.55, 0.55)
  tt:AddDoubleLine("Market", ns.Money(last.price) .. (sum.pct and ("  " .. ns.Pct(sum.pct)) or ""), 1, 1, 1, 1, 1, 1)
  if last.thin and last.low then
    tt:AddDoubleLine("Cheapest", ns.Money(last.low) .. " (a few units)", 1, 1, 1, 1, 0.55, 0.15)
  end
  if last.odd then tt:AddLine("Latest price looks like a one-off; check the auction house.", 0.7, 0.7, 0.75, true) end
  if sum.med then tt:AddDoubleLine("14-day median", ns.Money(sum.med), 1, 1, 1, 0.8, 0.8, 0.8) end
  local extra = {}
  if last.qty then extra[#extra + 1] = last.qty .. " listed" end
  extra[#extra + 1] = #s .. " days of data"
  tt:AddDoubleLine(" ", table.concat(extra, "  ·  "), 1, 1, 1, 0.55, 0.55, 0.55)
  local E, umbral = ns.Extra, last.src == "feed"
  local t = E and E.TSM(ns.KeyID(key))
  if t then
    tt:AddDoubleLine("Sells", "~" .. ns.Market.Count(t.sold) .. "/day in region  ·  " .. math.floor(t.rate * 100 + 0.5) .. "% sell", 1, 1, 1, 0.8, 0.8, 0.8)
    umbral = true
  end
  local others = E and E.OtherHouses(key) or {}
  if #others > 0 then
    local parts = {}
    for _, o in ipairs(others) do parts[#parts + 1] = E.HouseName(o.house) .. " " .. ns.Short(o.mkt) end
    tt:AddDoubleLine("Other houses", table.concat(parts, "  "), 1, 1, 1, 0.8, 0.8, 0.8)
    umbral = true
  end
  local ok, r = pcall(ns.Market.Analyze, key)
  if ok and r then
    local best = r.arb and (not r.flip or r.arb.profit > (r.profit or 0)) and r.arb or r
    if best.flip and best.kind == "arb" then
      tt:AddLine(UI.GREEN .. "Cross-house:|r buy on " .. E.HouseName(best.buyHouse) .. " under " .. ns.Short(best.buyUnder)
        .. ", sell on " .. E.HouseName(best.sellHouse) .. " at " .. ns.Short(best.sell), 1, 1, 1, true)
    elseif best.flip then
      tt:AddLine(UI.GREEN .. "Flip:|r buy under " .. ns.Money(best.buyUnder) .. ", " .. (best.kind == "vendor" and "vendor for " or "repost ") .. ns.Money(best.sell), 1, 1, 1, true)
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
