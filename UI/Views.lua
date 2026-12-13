-- List views for the left pane: Watchlist, Recent, Flips, Crafting, Enchants, Raid, Market and Bags.
-- Each is a UI.RegisterView entry; see UI\Core.lua for the fields.

local ADDON, ns = ...
local UI = ns.UI
local C = UI.C

local function DB() return ns.GetDB() end
local function LiqText(l)
  if not l then return "" end
  local col = l >= 3 and UI.GREEN or l == 2 and UI.WHITE or l == 1 and UI.ORANGE or UI.RED
  return col .. ns.Market.LIQ_LABEL[l] .. "|r"
end
UI.LiqText = LiqText

-- "Umbral today 23:00" or "Auctionator yesterday 21:10": when the latest data was taken.
function UI.SnapLabel()
  if ns.UseFeed() then
    local _, scanned = ns.NextData()
    return "Umbral " .. ns.When(scanned)
  end
  local t = Auctionator and Auctionator.SavedState and Auctionator.SavedState.TimeOfLastGetAllScan
  return "Auctionator " .. (t and ns.When(t) or ("day " .. (ns.Market.latest or "?")))
end

-- Shared filters ------------------------------------------------------------------
local FLOORS = { 5000, 10000, 50000, 200000, 1000000 }
local PROFITS = { 5000, 10000, 50000, 200000, 1000000 }
local function MoneyChoices(list, opt)
  return function()
    local out = {}
    for _, v in ipairs(list) do out[#out + 1] = { value = v, text = ns.Short(v) .. "+" } end
    return out, UI.Opt(opt)
  end
end

local FILTER_VALUE = {
  label = "Value", width = 92, invalidates = true,
  tip = "Ignore items usually worth less than this",
  choices = MoneyChoices(FLOORS, "floor"), pick = function(v) UI.SetOpt("floor", v) end,
}
local FILTER_PROFIT = {
  label = "Profit", width = 92, invalidates = true,
  tip = "Only show ideas that make at least this much",
  choices = MoneyChoices(PROFITS, "minProfit"), pick = function(v) UI.SetOpt("minProfit", v) end,
}
local FILTER_LIQ = {
  label = "Sells", width = 100, invalidates = true,
  tip = "How easily the item must sell (liquidity)",
  choices = function()
    return { { value = 1, text = "Low+" }, { value = 2, text = "Medium+" }, { value = 3, text = "High" } }, UI.Opt("minLiq")
  end,
  pick = function(v) UI.SetOpt("minLiq", v) end,
}

-- Flip tooltip lines, shared by the Flips list and the item page.
function UI.FlipTip(tt, fl)
  local E = ns.Extra
  tt:AddLine(" ")
  if fl.kind == "arb" then
    tt:AddDoubleLine("Buy on " .. E.HouseName(fl.buyHouse) .. " at or under", ns.Money(fl.buyUnder), 1, 1, 1, 1, 1, 1)
    tt:AddDoubleLine("Sell on " .. E.HouseName(fl.sellHouse) .. " at", ns.Money(fl.sell), 1, 1, 1, 1, 1, 1)
    tt:AddLine(fl.sellHouse == E.NEUTRAL and "The neutral auction house takes a 15% cut; that's already counted."
      or "Buy at a goblin town's neutral auction house, then post here.", 0.6, 0.6, 0.6, true)
  else
    tt:AddDoubleLine("Buy at or under", ns.Money(fl.buyUnder), 1, 1, 1, 1, 1, 1)
    tt:AddDoubleLine(fl.kind == "vendor" and "Vendor pays" or "Repost at", ns.Money(fl.sell), 1, 1, 1, 1, 1, 1)
  end
  tt:AddDoubleLine("Profit per item", UI.GREEN .. ns.Money(fl.profit) .. "|r", 1, 1, 1, 1, 1, 1)
  tt:AddDoubleLine("Liquidity", ns.Market.LIQ_LABEL[fl.liq or 0], 1, 1, 1, 0.8, 0.8, 0.8)
  if fl.trend then tt:AddDoubleLine("Demand", fl.trend, 1, 1, 1, 0.8, 0.8, 0.8) end
  if fl.usage then tt:AddLine(fl.usage, 0.6, 0.8, 1, true) end
  if fl.supplyHigh then tt:AddLine("Supply is twice the usual, so it may take longer to sell.", 1, 0.6, 0.3, true) end
  if fl.thinNote then tt:AddLine(fl.thinNote .. "; they may already be gone.", 1, 0.55, 0.15, true) end
  if ns.UseFeed() then tt:AddLine(UI.CREDIT_LINE, 0.5, 0.5, 0.5) end
end

-- Recipe tooltip lines, shared by the Crafting list and the item page.
function UI.CraftTip(tt, c)
  local E = ns.Extra
  tt:AddLine(" ")
  tt:AddLine(c.recipe.name .. "  (" .. E.ProfName(c.prof) .. (c.skill > 0 and (" " .. c.skill) or "") .. ")", 1, 0.82, 0)
  for _, pt in ipairs(c.parts) do
    tt:AddDoubleLine(pt.n .. "x " .. ns.NameOf(tostring(pt.id)), ns.Money(pt.price * pt.n) .. (pt.est and " (vendor)" or ""), 0.85, 0.85, 0.85, 1, 1, 1)
  end
  tt:AddDoubleLine("Reagents", ns.Money(c.cost), 1, 1, 1, 1, 1, 1)
  tt:AddDoubleLine("Sells for", ns.Money(c.value * c.qty) .. (c.qty ~= 1 and (" (" .. c.qty .. " made)") or ""), 1, 1, 1, 1, 1, 1)
  tt:AddDoubleLine("Profit after cut", UI.GREEN .. ns.Money(c.profit) .. "|r", 1, 1, 1, 1, 1, 1)
  tt:AddDoubleLine("Liquidity", ns.Market.LIQ_LABEL[c.liq or 0], 1, 1, 1, 0.8, 0.8, 0.8)
  local rn = UI.TaughtBy(c.recipe)
  if rn then tt:AddLine("Learned from " .. rn, 0.6, 0.6, 0.6, true) end
  if not c.mine then tt:AddLine("Not in your professions at your skill.", 0.6, 0.6, 0.6) end
  if c.est then tt:AddLine("(vendor) = bought from a vendor.", 0.5, 0.5, 0.5) end
end

-- Recipes and enchants ------------------------------------------------------------------
-- The item that teaches a recipe (rc.taught; rc.recipe is Umbral's recipe number, not an item).
function UI.TaughtBy(rc)
  for _, tid in ipairs(rc and rc.taught or {}) do
    local n = ns.NameOf(tostring(tid))
    if n and not n:find("^Item %d+$") then return n end
  end
end

UI.ENCHANT_ICON = "Interface\\Icons\\Trade_Engraving"
function UI.SpellIcon(spell)
  local f = (C_Spell and C_Spell.GetSpellTexture) or GetSpellTexture
  local ok, tex = false, nil
  if f and spell then ok, tex = pcall(f, spell) end
  return (ok and tex) or UI.ENCHANT_ICON
end
function UI.SpellLink(spell)
  local f = (C_Spell and C_Spell.GetSpellLink) or GetSpellLink
  if not (f and spell) then return nil end
  local ok, link = pcall(f, spell)
  return ok and type(link) == "string" and link or nil
end

-- Estimate lines for a tooltip: reagents now and usually, then the price or the craft-or-buy answer.
function UI.EstimateTip(tt, e)
  local E = ns.Extra
  tt:AddLine(" ")
  if not e.enchant then tt:AddLine(e.name, 1, 0.82, 0) end
  tt:AddLine(E.ProfName(e.prof) .. (e.skill > 0 and (" " .. e.skill) or ""), 0.6, 0.6, 0.6)
  for _, pt in ipairs(e.parts) do
    tt:AddDoubleLine(pt.n .. "x " .. ns.NameOf(tostring(pt.id)),
      pt.now and (ns.Money(pt.now * pt.n) .. (pt.est and " (vendor)" or "")) or "no price", 0.85, 0.85, 0.85, 1, 1, 1)
  end
  if e.cost then
    tt:AddDoubleLine("Reagents now", ns.Money(e.cost), 1, 1, 1, 1, 1, 1)
    if e.usual and e.usual ~= e.cost then tt:AddDoubleLine("Usually (14-day median)", ns.Money(e.usual), 1, 1, 1, 0.8, 0.8, 0.8) end
    if e.best then tt:AddDoubleLine("With crafted reagents", ns.Money(e.best), 0.6, 0.8, 1, 0.6, 0.8, 1) end
  end
  if e.enchant then
    if e.charge then
      tt:AddDoubleLine("Charge with your reagents", ns.Money(e.charge), 1, 0.82, 0, 1, 0.82, 0)
      if e.fee > 0 then tt:AddDoubleLine("They bring the reagents", ns.Money(e.feeOnly), 1, 1, 1, 1, 1, 1) end
    end
  else
    if e.unit then tt:AddDoubleLine("Craft one", ns.Money(e.unit), 1, 1, 1, 1, 1, 1) end
    if e.value then tt:AddDoubleLine(e.vendor and "A vendor sells it for" or (e.odd and "Auction house, usually" or "Auction house"), ns.Money(e.value), 1, 1, 1, 1, 1, 1) end
    if e.profit then tt:AddDoubleLine("Profit after cut", UI.Profit(e.profit), 1, 1, 1, 1, 1, 1) end
  end
  if e.verdict then
    local good = e.kind == "sell" or e.kind == "craft"
    tt:AddLine(e.verdict, good and 0.38 or 1, good and 0.9 or (e.kind == "buy" and 0.55 or 0.8), good and 0.45 or (e.kind == "buy" and 0.15 or 0.8), true)
  end
  local note = ns.Craft.HistoryNote(e)
  if note then tt:AddLine(note, 0.6, 0.6, 0.6, true) end
  local rn = UI.TaughtBy(e.recipe)
  if rn then tt:AddLine("Learned from " .. rn, 0.6, 0.6, 0.6, true) end
  if not ns.Craft.Mine(e, ns.Extra.MyProfessions()) then tt:AddLine("Not in your professions at your skill.", 0.6, 0.6, 0.6) end
  if e.est then tt:AddLine("(vendor) = bought from a vendor.", 0.5, 0.5, 0.5) end
  if ns.UseFeed() then tt:AddLine(UI.CREDIT_LINE, 0.5, 0.5, 0.5) end
end

-- Tooltip for a recipe on its own (the recipe page's icon).
function UI.RecipeTip(owner, rc)
  GameTooltip:SetOwner(owner, "ANCHOR_RIGHT")
  GameTooltip:SetText(rc.name or "?", 1, 0.82, 0)
  UI.EstimateTip(GameTooltip, ns.Craft.Estimate(rc))
  GameTooltip:AddLine("Shift-click to link the enchant", 0.5, 0.5, 0.5)
  GameTooltip:Show()
end

-- Right-click entries for a recipe row: search the reagents, or send them to a shopping list.
local function RecipeMenu(it, add)
  local rc = it.recipe
  if not rc then return end
  add({ text = "Link in chat", disabled = not UI.SpellLink(rc.spell), func = function() UI.InsertLink(UI.SpellLink(rc.spell)) end })
  add({ text = "Search the auction house for the reagents", disabled = not UI.AHOpen(), func = function() UI.SearchReagents(rc) end })
  add({ text = "Reagents to a shopping list", disabled = not UI.CanExport(), func = function()
    local items = {}
    for rid in pairs(rc.reagents or {}) do items[#items + 1] = { key = tostring(rid) } end
    UI.ExportShopping("Price History: " .. (rc.name or "recipe"), items)
  end })
end

-- Watchlist -------------------------------------------------------------------------
UI.RegisterView({
  id = "watch", label = "Watchlist", order = 10,
  icon = "Interface\\Icons\\INV_Misc_Spyglass_02",
  tip = "Items you follow",
  badge = function()
    local n = 0
    for _ in pairs(DB().watch) do n = n + 1 end
    return n > 0 and tostring(n) or ""
  end,
  fetch = function()
    local items = {}
    for k in pairs(DB().watch) do items[#items + 1] = { key = k, name = ns.NameOf(k):lower() } end
    table.sort(items, function(a, b) return a.name < b.name end)
    return items, #items .. " watched"
  end,
  empty = "Your watchlist is empty.\n\nOpen an item and click the star, or right-click it in any list.",
  actions = {
    { text = "Shopping list", tip = "Send your watchlist to an Auctionator shopping list called \"Price History watchlist\"",
      shown = function() return UI.CanExport() end,
      run = function(items) UI.ExportShopping("Price History watchlist", items) end },
  },
})

-- Recent --------------------------------------------------------------------------------
UI.RegisterView({
  id = "recent", label = "Recent", order = 20,
  icon = "Interface\\Icons\\INV_Misc_PocketWatch_01",
  tip = "Items you looked at",
  fetch = function()
    local items = {}
    for _, k in ipairs(DB().recent) do items[#items + 1] = { key = k } end
    return items, #items .. " recent"
  end,
  empty = "Items you look at show up here.",
  actions = {
    { text = "Clear", tip = "Forget the recent items", run = function() wipe(DB().recent); UI.RefreshList() end },
  },
})

-- Flips -----------------------------------------------------------------------------------
local KIND_SUB = {}
function KIND_SUB.flip(r) return "Buy under " .. ns.Short(r.buyUnder) .. "  ·  repost " .. ns.Short(r.sell) end
function KIND_SUB.vendor(r) return "Vendor pays " .. ns.Short(r.sell) .. "  ·  buy under " .. ns.Short(r.buyUnder) end
function KIND_SUB.arb(r)
  local E = ns.Extra
  return E.HouseName(r.buyHouse) .. " to " .. E.HouseName(r.sellHouse) .. "  ·  buy under " .. ns.Short(r.buyUnder)
end
-- Cross-house flips need the neutral house, which is off until it's added in the settings.
local function CrossHouse() local E = ns.Extra; return E and E.NEUTRAL and E.Shown(E.NEUTRAL) or false end
local function FlipKind()
  local k = UI.Opt("flipKind") or "all"
  if k == "arb" and not CrossHouse() then return "all" end
  return k
end

UI.RegisterView({
  id = "flips", label = "Flips", order = 30,
  icon = "Interface\\Icons\\INV_Misc_Coin_01",
  tip = "Buy below the usual price and repost; cross-faction and vendor flips",
  badge = function()
    local ideas = ns.Market.Peek()
    return ideas and tostring(#ideas) or ""
  end,
  filters = {
    { label = "Show", width = 132,
      tip = "Repost flips on your house, cross-house flips between your house and the neutral one, or vendor flips",
      choices = function()
        local out = { { value = "all", text = "All ideas" }, { value = "flip", text = "Repost" } }
        if CrossHouse() then out[#out + 1] = { value = "arb", text = "Cross-house" } end
        out[#out + 1] = { value = "vendor", text = "Vendor" }
        return out, FlipKind()
      end,
      pick = function(v) UI.SetOpt("flipKind", v) end },
    FILTER_VALUE, FILTER_PROFIT, FILTER_LIQ,
  },
  fetch = function(ctx)
    local ideas = ns.Market.Ideas(ctx.refresh)
    if not ideas then return nil, "Analysing the latest scan..." end
    local kind, items = FlipKind(), {}
    for _, r in ipairs(ideas) do
      if kind == "all" or r.kind == kind then
        items[#items + 1] = { key = r.key, data = r, right = UI.Profit(r.profit), right2 = LiqText(r.liq),
          sub = (KIND_SUB[r.kind] or KIND_SUB.flip)(r) }
      end
    end
    return items, #items .. " ideas  ·  " .. UI.SnapLabel()
  end,
  empty = function()
    if not (ns.AucDB() or ns.UseFeed()) then return "No price data loaded yet." end
    return "No flips match your filters.\n\nTry a lower value, profit or liquidity filter."
  end,
  tip = function(tt, it) if it.data then UI.FlipTip(tt, it.data) end end,
  actions = {
    { text = "Shopping list", tip = "Send these ideas to an Auctionator shopping list called \"Price History flips\", each capped at its buy-under price. Cross-house buys on the neutral house are left out.",
      shown = function() return UI.CanExport() end,
      run = function(items)
        UI.ExportShopping("Price History flips", items, function(it)
          -- Cross-house buys happen on the neutral house, so they don't belong in a list for this one.
          local r = it.data
          if r and r.kind == "arb" and r.buyHouse ~= ns.Extra.MAIN then return false end
          return r and r.buyUnder
        end)
      end },
  },
})

-- Crafting ----------------------------------------------------------------------------------
local profList
local function Professions()
  if profList then return profList end
  local seen, out = {}, {}
  for _, rc in ipairs(ns.Extra.Recipes()) do
    if rc.prof and not seen[rc.prof] then seen[rc.prof] = true; out[#out + 1] = rc.prof end
  end
  table.sort(out, function(a, b) return ns.Extra.ProfName(a) < ns.Extra.ProfName(b) end)
  profList = out
  return out
end

local function CraftShow() return UI.Opt("craftShow") or "profit" end
local function ProfitMode() return CraftShow() == "profit" end
local CRAFT_PROFIT = setmetatable({ shown = ProfitMode }, { __index = FILTER_PROFIT })


-- Craft or buy rows: what one costs to craft against the auction house price.
local function CompareItem(e)
  return { key = tostring(e.id), data = e,
    right = UI.Profit(e.save), -- per item: green when crafting saves, red when buying does
    right2 = UI.GREY .. string.format("-%.0f%%", ns.Craft.Edge(e) * 100) .. "|r", -- the cheaper way costs this much less
    sub = ns.Extra.ProfName(e.prof) .. (e.skill > 0 and (" " .. e.skill) or "") .. "  ·  craft " .. ns.Short(e.unit)
      .. (e.est and "*" or "") .. " vs AH " .. ns.Short(e.value) .. (e.odd and "?" or "") }
end

UI.RegisterView({
  id = "craft", label = "Crafting", order = 40,
  icon = "Interface\\Icons\\Trade_BlackSmithing",
  tip = "Profitable recipes, and whether crafting or buying is cheaper right now",
  filters = {
    { label = "Show", width = 140, relayout = true,
      tip = "Profitable: crafts that sell for more than they cost.\nCheaper to craft: crafting one costs less than buying it on the auction house.\nCheaper to buy: the auction house is cheaper than the reagents.\nBoth lists put the most gold saved per item first; the % is how much less the cheaper way costs.",
      choices = function()
        return { { value = "profit", text = "Profitable" }, { value = "craft", text = "Cheaper to craft" }, { value = "buy", text = "Cheaper to buy" } }, CraftShow()
      end,
      pick = function(v) UI.SetOpt("craftShow", v) end },
    { label = "Recipes", width = 120, tip = "Only your professions at your skill, or every recipe",
      choices = function() return { { value = true, text = "Mine only" }, { value = false, text = "All" } }, UI.Opt("craftMine") end,
      pick = function(v) UI.SetOpt("craftMine", v) end },
    { label = "Trade", width = 136, tip = "Limit to one profession",
      choices = function()
        local out = { { value = "all", text = "All" } }
        for _, p in ipairs(Professions()) do out[#out + 1] = { value = p, text = ns.Extra.ProfName(p) } end
        return out, UI.Opt("craftProf")
      end,
      pick = function(v) UI.SetOpt("craftProf", v) end },
    CRAFT_PROFIT, FILTER_LIQ,
  },
  fetch = function(ctx)
    if not (ns.Extra and ns.Extra.has) then return {}, "" end
    local prof, items = UI.Opt("craftProf") or "all", {}
    if not ProfitMode() then
      local list = ns.Craft.CraftOrBuy({ mine = UI.Opt("craftMine"), prof = prof, show = CraftShow(), minLiq = UI.Opt("minLiq") }, ctx.refresh)
      if not list then return nil, "Pricing every recipe..." end
      for _, e in ipairs(list) do items[#items + 1] = CompareItem(e) end
      return items, #items .. " recipes  ·  " .. UI.SnapLabel()
    end
    for _, c in ipairs(ns.Market.Crafts(UI.Opt("craftMine"))) do
      if prof == "all" or c.prof == prof then
        items[#items + 1] = { key = c.key, data = c, right = UI.Profit(c.profit),
          right2 = UI.GREY .. string.format("%+.0f%%", c.roi * 100) .. "|r",
          sub = ns.Extra.ProfName(c.prof) .. (c.skill > 0 and (" " .. c.skill) or "") .. "  ·  " .. ns.Short(c.cost) .. (c.est and "*" or "") .. " > " .. ns.Short(c.value * c.qty) }
      end
    end
    return items, #items .. " recipes  ·  " .. UI.SnapLabel()
  end,
  empty = function()
    if not (ns.Extra and ns.Extra.has) then return "Crafting needs the recipe data in DataExtra.lua from the PriceHistory Feed app." end
    if not ProfitMode() then return "No recipes with prices match these filters." end
    if UI.Opt("craftMine") then return "No profitable crafts in your professions with these filters.\n\nTry All recipes, or lower the profit or liquidity filter." end
    return "No profitable crafts match your filters."
  end,
  tip = function(tt, it)
    if not it.data then return end
    if it.data.parts and it.data.kind then UI.EstimateTip(tt, it.data) else UI.CraftTip(tt, it.data) end
  end,
})

-- Enchants -------------------------------------------------------------------------------------
-- Every enchant with what its reagents cost now and usually, and the price to charge for it.
-- Enchants make no item, so the rows are recipe rows that open the recipe page.
local function EnchantItem(e)
  local slot, what = ns.Craft.SlotOf(e.name)
  local it = { recipe = e.recipe, data = e, title = e.name, iconTex = UI.SpellIcon(e.spell),
    nameText = UI.GOLD .. (slot and (slot .. " - " .. what) or e.name) .. "|r",
    link = function() return UI.SpellLink(e.spell) end }
  if e.cost then
    it.right = ns.Short(e.charge)
    it.right2 = e.trend and math.abs(e.trend) >= 0.03 and ns.Pct(e.trend) or ""
    it.sub = "Reagents " .. ns.Short(e.cost) .. (e.est and "*" or "") .. (e.usual and e.usual ~= e.cost and ("  ·  usually " .. ns.Short(e.usual)) or "")
      .. (e.skill > 0 and ("  ·  skill " .. e.skill) or "")
  else
    it.right, it.right2 = UI.FAINT .. "no price|r", ""
    it.sub = e.missing .. " reagent" .. (e.missing > 1 and "s" or "") .. " without a price"
  end
  return it
end

UI.RegisterView({
  id = "enchant", label = "Enchants", order = 42,
  icon = "Interface\\Icons\\Trade_Engraving",
  tip = "What every enchant costs to make and what to charge for it",
  filters = {
    { label = "Recipes", width = 120, tip = "Only enchants at your Enchanting skill, or every enchant",
      choices = function() return { { value = true, text = "Mine only" }, { value = false, text = "All" } }, UI.Opt("enchantMine") end,
      pick = function(v) UI.SetOpt("enchantMine", v) end },
    { label = "Slot", width = 130, tip = "Limit to one gear slot",
      choices = function()
        local out = { { value = "all", text = "All slots" } }
        for _, sl in ipairs(ns.Craft.Slots()) do out[#out + 1] = { value = sl, text = sl } end
        return out, UI.Opt("enchantSlot") or "all"
      end,
      pick = function(v) UI.SetOpt("enchantSlot", v) end },
    { label = "Sort", width = 130, tip = "By slot and name, or by the cost of the reagents",
      choices = function()
        return { { value = "slot", text = "Slot" }, { value = "cost", text = "Most expensive" }, { value = "cheap", text = "Cheapest" } }, UI.Opt("enchantSort") or "slot"
      end,
      pick = function(v) UI.SetOpt("enchantSort", v) end },
  },
  fetch = function(ctx)
    if not (ns.Extra and ns.Extra.has) then return {}, "" end
    local list = ns.Craft.Enchants({ mine = UI.Opt("enchantMine"), slot = UI.Opt("enchantSlot"), sort = UI.Opt("enchantSort") }, ctx.refresh)
    if not list then return nil, "Pricing every enchant..." end
    local items = {}
    for _, e in ipairs(list) do items[#items + 1] = EnchantItem(e) end
    return items, #items .. " enchants  ·  fee " .. math.floor(ns.Craft.Fee() * 100 + 0.5) .. "%  ·  " .. UI.SnapLabel()
  end,
  empty = function()
    if not (ns.Extra and ns.Extra.has) then return "Enchant prices need the recipe data in DataExtra.lua from the PriceHistory Feed app." end
    if UI.Opt("enchantMine") then return "No enchants at your Enchanting skill.\n\nPick All to see every enchant." end
    return "No enchants match these filters."
  end,
  tip = function(tt, it) if it.data then UI.EstimateTip(tt, it.data) end end,
  rowMenu = RecipeMenu,
})

-- Raid consumables ----------------------------------------------------------------------------------
-- What a spec brings to a raid and what it costs at today's prices. Kits live in Raid.lua.
local function ClassHex(token)
  local c = RAID_CLASS_COLORS and RAID_CLASS_COLORS[token]
  if c and c.colorStr then return "|c" .. c.colorStr end
  if c and c.r then return UI.Hex({ c.r, c.g, c.b }) end
  return UI.WHITE
end

local function RaidClass() return UI.Opt("raidClass") or ns.Raid.PlayerClass() end
local function RaidSpec()
  local s = ns.Raid.specById[UI.Opt("raidSpec") or ""]
  if s and s.class == RaidClass() then return s end
  return ns.Raid.SpecsOf(RaidClass())[1]
end
UI.RaidSpec = RaidSpec

UI.RegisterView({
  id = "raid", label = "Raid", order = 45,
  icon = "Interface\\Icons\\INV_Potion_62",
  tip = "Raid consumables for your spec, priced from the latest scan",
  filters = {
    { label = "Class", width = 118, tip = "Whose kit to show. Starts on your character's class.",
      choices = function()
        local out = {}
        for _, c in ipairs(ns.Raid.CLASSES) do out[#out + 1] = { value = c[1], text = ClassHex(c[1]) .. c[2] .. "|r" } end
        return out, RaidClass()
      end,
      pick = function(v) UI.SetOpt("raidClass", v); UI.SetOpt("raidSpec", nil) end },
    { label = "Spec", width = 150, tip = "The spec's role decides the flask, elixirs, food and potions",
      choices = function()
        local out = {}
        for _, s in ipairs(ns.Raid.SpecsOf(RaidClass())) do out[#out + 1] = { value = s.id, text = s.name } end
        return out, RaidSpec().id
      end,
      pick = function(v) UI.SetOpt("raidSpec", v) end },
    { label = "Raid", width = 150, tip = "Sets how many of each to bring (raid length and bosses) and adds that raid's protection potions",
      choices = function()
        local out = {}
        for _, r in ipairs(ns.Raid.RAIDS) do out[#out + 1] = { value = r.id, text = r.name } end
        return out, UI.Opt("raidId") or ns.Raid.RAIDS[1].id
      end,
      pick = function(v) UI.SetOpt("raidId", v) end },
    { label = "Kit", width = 110, tip = "Essentials: flask, main elixirs, food, weapon buff and the main potion. Full: everything a min-maxing raider brings.",
      choices = function()
        return { { value = "ess", text = "Essentials" }, { value = "full", text = "Full" } }, UI.Opt("raidDepth") or "ess"
      end,
      pick = function(v) UI.SetOpt("raidDepth", v) end },
  },
  fetch = function()
    local spec = RaidSpec()
    local lines, total, missing, raid = ns.Raid.Kit(spec.id, UI.Opt("raidId"), UI.Opt("raidDepth") or "ess")
    local items = {}
    for _, l in ipairs(lines) do
      items[#items + 1] = { key = tostring(l.id), data = l, count = l.n,
        right = l.total and ns.Short(l.total) or UI.FAINT .. "no price|r",
        right2 = UI.GREY .. "x" .. l.n .. "|r",
        sub = l.entry.cat .. "  ·  " .. ns.Raid.UsageText(l.entry) .. (l.unit and ("  ·  " .. ns.Short(l.unit) .. (l.est and "*" or "") .. " each") or "") }
    end
    local hrs = raid.minutes >= 60 and ((raid.minutes / 60) .. "h") or (raid.minutes .. "m")
    return items, "~" .. ns.Short(total) .. (missing > 0 and ("+" .. missing .. "?") or "") .. "  ·  " .. raid.name .. ", " .. hrs .. ", " .. raid.bosses .. (raid.bosses == 1 and " boss" or " bosses")
  end,
  empty = "No kit for this spec.",
  tip = function(tt, it)
    local l = it.data
    if not l then return end
    local spec = RaidSpec()
    tt:AddLine(" ")
    tt:AddLine(spec.name .. " " .. ns.Raid.ROLE_LABEL[spec.role]:lower() .. ": " .. l.entry.note, 1, 0.82, 0, true)
    tt:AddDoubleLine("Bring", l.n .. "  (" .. ns.Raid.UsageText(l.entry) .. ")", 1, 1, 1, 1, 1, 1)
    if l.unit then
      tt:AddDoubleLine("Each", ns.Money(l.unit) .. (l.est and " (vendor)" or ""), 1, 1, 1, 1, 1, 1)
      tt:AddDoubleLine("Total", ns.Money(l.total), 1, 1, 1, 1, 0.82, 0)
    else
      tt:AddLine("No recent price on your auction house.", 1, 0.55, 0.15)
    end
    if l.alts then
      local names = {}
      for _, id in ipairs(l.alts) do if id ~= l.id then names[#names + 1] = ns.NameOf(tostring(id)) end end
      tt:AddLine((l.entry.best and "Best one with a price; the others: " or "Cheapest of the same buff; also works: ")
        .. table.concat(names, ", "), 0.6, 0.6, 0.6, true)
    end
    local c = ns.Extra and ns.Extra.has and ns.Market.CraftFor(l.id)
    if c and c.qty and c.qty > 0 then
      tt:AddDoubleLine("Craft for (" .. ns.Extra.ProfName(c.prof) .. ")", ns.Money(c.cost / c.qty) .. " each" .. (c.est and " *" or ""), 0.6, 0.8, 1, 0.6, 0.8, 1)
    end
    if l.est then tt:AddLine("(vendor) = bought from a vendor.", 0.5, 0.5, 0.5) end
    if ns.UseFeed() then tt:AddLine(UI.CREDIT_LINE, 0.5, 0.5, 0.5) end
  end,
  actions = {
    { text = "Shopping list", tip = "Send this kit to an Auctionator shopping list called \"Price History raid kit\"",
      shown = function() return UI.CanExport() end,
      run = function(items) UI.ExportShopping("Price History raid kit", items) end },
  },
})

-- Market (latest snapshot) -----------------------------------------------------------------------
UI.RegisterView({
  id = "market", label = "Market", order = 50,
  icon = "Interface\\Icons\\INV_Misc_Note_05",
  tip = "The newest scan: biggest moves, risers, fallers, most valuable and most listed",
  filters = {
    { label = "Sort", width = 132, tip = "Moves: biggest change vs the usual price, for items above your value floor that sell",
      choices = function()
        return { { value = "moves", text = "Biggest moves" }, { value = "up", text = "Risers" }, { value = "down", text = "Fallers" },
          { value = "value", text = "Most valuable" }, { value = "supply", text = "Most listed" } }, UI.Opt("snapSort")
      end,
      pick = function(v) UI.SetOpt("snapSort", v) end },
    FILTER_VALUE, FILTER_LIQ,
  },
  fetch = function(ctx)
    local sort = UI.Opt("snapSort") or "moves"
    local list, total = ns.Market.Snapshot(sort, ctx.refresh)
    if not list then return nil, "Reading the latest data..." end
    local items = {}
    for _, r in ipairs(list) do
      local sub
      if sort == "supply" then sub = (r.qtyNow or 0) .. " listed" .. (r.qtyMed and ("  ·  usually " .. math.floor(r.qtyMed + 0.5)) or "")
      else sub = (r.fair and ("usually " .. ns.Short(r.fair)) or "") .. (r.qtyNow and ("  ·  " .. r.qtyNow .. " listed") or "") end
      items[#items + 1] = { key = r.key, data = r, right = ns.Short(r.price), right2 = r.move and UI.Change(r.move) or "", sub = sub }
    end
    return items, (total or 0) .. " items  ·  " .. UI.SnapLabel()
  end,
  empty = "Nothing to show. Try a lower value floor or liquidity filter.",
})

-- Bags -------------------------------------------------------------------------------------------------
-- What your bags are worth at market price, most valuable first. Soulbound items are left out.
local function BagItems()
  local out = {}
  local CC = C_Container
  local numSlots = CC and CC.GetContainerNumSlots or GetContainerNumSlots
  if not numSlots then return out end
  for bag = 0, (NUM_BAG_SLOTS or 4) do
    for slot = 1, numSlots(bag) or 0 do
      local id, count, link, bound
      if CC and CC.GetContainerItemInfo then
        local info = CC.GetContainerItemInfo(bag, slot)
        if info then id, count, link, bound = info.itemID, info.stackCount, info.hyperlink, info.isBound end
      elseif GetContainerItemInfo then
        local _, c, _, _, _, _, l, _, _, i, b = GetContainerItemInfo(bag, slot)
        id, count, link, bound = i, c, l, b
      end
      if id and not bound then out[#out + 1] = { id = id, count = count or 1, link = link } end
    end
  end
  return out
end
UI.BagItems = BagItems

UI.RegisterView({
  id = "bags", label = "Bags", order = 60,
  icon = "Interface\\Icons\\INV_Misc_Bag_08",
  tip = "What the tradeable items in your bags are worth",
  fetch = function()
    local byKey, items, total = {}, {}, 0
    for _, b in ipairs(BagItems()) do
      local key = ns.KeyFor(b.link, b.id)
      if key then
        local it = byKey[key]
        if not it then
          it = { key = key, count = 0 }
          byKey[key] = it
          items[#items + 1] = it
          if b.link then ns.Learn(key, b.link) end
        end
        it.count = it.count + b.count
      end
    end
    for _, it in ipairs(items) do
      local sum = ns.Summary(ns.Series(it.key))
      it.each = sum and not sum.last.odd and sum.last.price or nil
      it.value = it.each and it.each * it.count or 0
      total = total + it.value
      it.right = it.each and ns.Short(it.value) or UI.FAINT .. "no price|r"
      it.right2 = sum and sum.pct and UI.Change(sum.pct) or ""
      it.sub = "x" .. it.count .. (it.each and ("  ·  " .. ns.Short(it.each) .. " each") or "")
    end
    table.sort(items, function(a, b)
      if a.value ~= b.value then return a.value > b.value end
      return a.key < b.key
    end)
    return items, "Worth ~" .. ns.Short(total) .. " at market price"
  end,
  empty = "No tradeable items in your bags.",
})

-- Refresh the Bags view when bags change while it's on screen.
local bagEv = CreateFrame("Frame")
bagEv:RegisterEvent("BAG_UPDATE_DELAYED")
bagEv:SetScript("OnEvent", function()
  if UI.IsShown() and UI.page == "bags" and UI.state.query == "" then UI.RefreshList(true) end
end)
