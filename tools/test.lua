-- Headless test of the PriceHistory addon under Lua 5.1 with a mocked WoW API.
-- Usage: lua5.1 test.lua <addon dir> <Data.lua>
local ADDON_DIR, DATA, EXTRA = arg[1], arg[2], arg[3]

-- Generic widget: unknown methods are no-ops; a few keep state.
local Obj = {}
local New
Obj.__index = function(t, k)
  local v = rawget(Obj, k)
  if v ~= nil then return v end
  if type(k) == "string" and k:match("^%u") then return function() end end -- widget methods only
end
function Obj:CreateTexture() return New() end
function Obj:CreateFontString() return New() end
function Obj:SetScript(n, fn) self.scripts[n] = fn end
function Obj:HookScript(n, fn) self.scripts[n] = fn end
function Obj:GetScript(n) return self.scripts[n] end
function Obj:SetText(t) self.text_ = t; self.lines = { t } end
function Obj:GetText() return self.text_ or "" end
function Obj:Show() local was = self.shown; self.shown = true; if not was and self.scripts.OnShow then self.scripts.OnShow(self) end end
function Obj:Hide() self.shown = false end
function Obj:IsShown() return self.shown end
function Obj:SetShown(v) self.shown = v and true or false end
function Obj:GetChecked() return self.checked end
function Obj:SetChecked(v) self.checked = v end
function Obj:HasFocus() return false end
function Obj:IsMouseOver() return self.mouse or false end
function Obj:GetLeft() return 0 end
function Obj:GetEffectiveScale() return 1 end
function Obj:GetPoint() return "CENTER", nil, "CENTER", 0, 0 end
function Obj:GetItem() return nil, self.link end
function Obj:SetOwner() self.lines = {} end
function Obj:AddLine(t) self.lines[#self.lines + 1] = t or "" end
function Obj:AddDoubleLine(a, b) self.lines[#self.lines + 1] = (a or "") .. "  ||  " .. (b or "") end
New = function() return setmetatable({ scripts = {}, lines = {}, shown = true }, Obj) end

local frames = {}
CreateFrame = function(_, name)
  local fr = New()
  frames[#frames + 1] = fr
  if name then _G[name] = fr end
  return fr
end
UIParent, GameTooltip, ItemRefTooltip = New(), New(), New()
GameTooltip.shown = false
UISpecialFrames, SlashCmdList = {}, {}
tinsert = table.insert
wipe = function(t) for k in pairs(t) do t[k] = nil end return t end
strtrim = function(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end
hooksecurefunc = function() end
GetTime = os.clock
time, date = os.time, os.date
GetCursorPosition = function() return CURSOR_X or 0, 0 end
GetRealmName = function() return "Test" end
UnitFactionGroup = function() return "Horde" end
InCombatLockdown = function() return false end
BackdropTemplateMixin = {}
Enum = { TooltipDataType = { Item = 0 } }
local tooltipCB
TooltipDataProcessor = { AddTooltipPostCall = function(_, fn) tooltipCB = fn end }
local tickers, afters = {}, {}
C_Timer = {
  NewTicker = function(_, fn) local tk = { dead = false }; function tk:Cancel() self.dead = true end; tickers[#tickers + 1] = { tk, fn }; return tk end,
  After = function(_, fn) afters[#afters + 1] = fn end,
}
local function RunTimers()
  for _ = 1, 100000 do
    local busy = false
    for _, t in ipairs(tickers) do if not t[1].dead then busy = true; t[2]() end end
    local a = afters; afters = {}
    for _, fn in ipairs(a) do busy = true; fn() end
    if not busy then return end
  end
  error("timers never finished")
end

local NAMES = {}
C_Item = {
  GetItemInfoInstant = function(id) return id, "", "", "", 1, 7, 0 end, -- everything is trade goods
  GetItemQualityByID = function() return 1 end,
  IsItemDataCachedByID = function() return true end,
  GetItemNameByID = function(id) return NAMES[id] end,
  GetItemIconByID = function() return 134400 end,
}
GetItemInfo = function(id) return NAMES[id], nil, 1, nil, nil, nil, nil, nil, nil, nil, 0 end
ITEM_QUALITY_COLORS = {}
GetProfessions = function() return 1, 2 end
GetProfessionInfo = function(i) if i == 1 then return "Alchemy", nil, 300 else return "Herbalism", nil, 300 end end

-- Mock Auctionator for Dreamfoil only: a one-off cheap listing in some scans on day 2534
-- (l far below h) and a whole odd day on 2530 (all scans cheap).
local function days(t) local o = {} for k, v in pairs(t) do o[tostring(k)] = v end return o end
Auctionator = {
  State = { CurrentRealm = "EU PvP Horde" },
  SavedState = { TimeOfLastGetAllScan = os.time() - 1800 },
  Database = { db = { ["13463"] = {
    h = days({ [2527] = 4900, [2528] = 4950, [2529] = 4600, [2530] = 1200, [2531] = 4700, [2532] = 5300, [2533] = 6300, [2534] = 6400, [2535] = 7500, [2536] = 6900, [2537] = 7000 }),
    l = days({ [2534] = 1100, [2537] = 6800 }),
    a = days({ [2533] = 6100, [2534] = 13800, [2535] = 13600, [2536] = 19800, [2537] = 10700 }),
    m = 6800,
  } } },
}

local ns = {}
local function load(path)
  local fn = assert(loadfile(path))
  fn("PriceHistory", ns)
end
local t0 = os.clock()
load(DATA)
for id, name in pairs(PriceHistory_Data.names) do NAMES[id] = name end
if EXTRA then load(EXTRA); for id, name in pairs(PriceHistory_Extra.names or {}) do NAMES[id] = NAMES[id] or name end end
print(string.format("data files loaded in %.2fs, Lua memory %.0f MB", os.clock() - t0, collectgarbage("count") / 1024))
load(ADDON_DIR .. "/Utility.lua")
load(ADDON_DIR .. "/PriceHistory.lua")
load(ADDON_DIR .. "/Extra.lua")
load(ADDON_DIR .. "/Market.lua")

local ev
for _, fr in ipairs(frames) do if fr.scripts.OnEvent then ev = fr end end
ev.scripts.OnEvent(ev, "ADDON_LOADED", "PriceHistory")
ev.scripts.OnEvent(ev, "PLAYER_LOGIN")
RunTimers()

local function g(c) return c and string.format("%.2fg", c / 10000) or "-" end
local function dump(s, from)
  for _, e in ipairs(s) do
    if e.day >= from then
      print(string.format("  %s day %d  price %-7s low %-7s med %-7s qty %-6s %s%s%s", os.date("%d %b", ns.DAY0 + e.day * 86400 + 43200), e.day,
        g(e.price), g(e.low), g(e.med), tostring(e.qty or "-"), e.src, e.thin and "  THIN" or "", e.odd and "  ODD" or ""))
    end
  end
end

print("== Dreamfoil, external (Umbral) source")
local s = ns.Series("13463")
dump(s, 2529)
local sum = ns.Summary(s)
print("  latest", g(sum.last.price), "median", g(sum.med), "pct", sum.pct and string.format("%+.0f%%", sum.pct * 100), ns.Stamp(sum.last))

print("== Dreamfoil, Auctionator source")
SlashCmdList.PRICEHISTORY("source auctionator")
s = ns.Series("13463")
dump(s, 2527)
sum = ns.Summary(s)
print("  latest", g(sum.last.price), "median", g(sum.med), ns.Stamp(sum.last))
SlashCmdList.PRICEHISTORY("source external")

print("== Window for Dreamfoil")
SlashCmdList.PRICEHISTORY("13463")
local f = PriceHistoryFrame
print("  sub:", f.sub:GetText())
for i = 1, 3 do print("  insight " .. i .. ":", f.ins[i]:GetText()) end
local st = {}
for i = 1, 5 do st[i] = f.stats[i]:GetText() end
print("  stats:", table.concat(st, " | "))
print("  source button:", f.srcBtn.text:GetText(), " reload button:", f.reload.text:GetText())

print("== Graph hover on 9 Dec")
local v = f.g.view
f.g.mouse = true
CURSOR_X = (2534 - v.from) * v.bw + v.bw / 2
f.g.scripts.OnUpdate(f.g)
for _, l in ipairs(GameTooltip.lines) do print("  " .. l) end

print("== Item tooltip")
GameTooltip.lines = {}
tooltipCB(GameTooltip, { id = 13463 })
for _, l in ipairs(GameTooltip.lines) do print("  " .. l) end

print("== Flips tab")
SlashCmdList.PRICEHISTORY("flips")
RunTimers()
SlashCmdList.PRICEHISTORY("flips")
local ideas = ns.Market.Ideas()
print("  flip ideas:", #ideas)
for i = 1, math.min(8, #ideas) do
  local r = ideas[i]
  print(string.format("  %-32s buy<=%-9s sell %-9s +%-8s liq %s %s", NAMES[r.id] or r.key, g(r.buyUnder), g(r.sell), g(r.profit), ns.Market.LIQ_LABEL[r.liq], r.thinNote and "(thin)" or ""))
end
print("  first row:", f.rows[1].name:GetText(), f.rows[1].right:GetText())

print("== Latest tab")
for _, mode in ipairs({ "moves", "value", "supply" }) do
  local list, total = ns.Market.Snapshot(mode)
  local out = {}
  for i = 1, math.min(4, #list) do
    local r = list[i]
    out[#out + 1] = (NAMES[r.id] or r.key) .. " " .. g(r.price) .. (r.move and string.format(" %+.0f%%", r.move * 100) or "") .. (mode == "supply" and (" x" .. r.qtyNow) or "")
  end
  print("  " .. mode .. " (" .. #list .. " of " .. total .. "): " .. table.concat(out, "; "))
end
SlashCmdList.PRICEHISTORY("latest")
print("  snapshot label:", f.snapText:GetText())
print("  first row:", f.rows[1].name:GetText(), f.rows[1].right:GetText())

print("== Outlier check across all feed items (latest day)")
local thin, odd, n = 0, 0, 0
for id in pairs(ns.Data.d) do
  local ss = ns.Series(tostring(id), true)
  local last = ss[#ss]
  if last then n = n + 1; if last.thin then thin = thin + 1 end; if last.odd then odd = odd + 1 end end
end
print(string.format("  %d items; latest day thin (few cheap units): %d; odd: %d", n, thin, odd))

print("== Insight panel")
for _, key in ipairs({ "13463", "13444", "12360" }) do
  print("  -- " .. (NAMES[tonumber(key)] or key))
  for _, l in ipairs(ns.Market.Insight(key)) do print("    " .. l) end
end

print("== Cross-house flips in the idea list")
local arbs = 0
for _, r in ipairs(ns.Market.Ideas()) do
  if r.kind == "arb" then
    arbs = arbs + 1
    if arbs <= 5 then
      print(string.format("  %-30s buy on %-10s <= %-9s sell on %-10s at %-9s +%s", NAMES[r.id] or r.key,
        ns.Extra.HouseName(r.buyHouse), g(r.buyUnder), ns.Extra.HouseName(r.sellHouse), g(r.sell), g(r.profit)))
    end
  end
end
print("  cross-house ideas:", arbs)

print("== Crafts")
local all, mine = ns.Market.Crafts(false), ns.Market.Crafts(true)
print("  profitable crafts: all " .. #all .. ", mine (Alchemy/Herbalism 300) " .. #mine)
for i = 1, math.min(5, #mine) do
  local c = mine[i]
  print(string.format("  %-30s %-12s cost %-8s sells %-8s +%-8s liq %s%s", c.recipe.name, c.prof, g(c.cost), g(c.value * c.qty), g(c.profit), ns.Market.LIQ_LABEL[c.liq], c.est and " (vendor est)" or ""))
end
SlashCmdList.PRICEHISTORY("craft")
print("  craft tab first row:", f.rows[1].name:GetText(), f.rows[1].right:GetText(), " filter:", f.filters[1].text:GetText())
f.rows[1].scripts.OnEnter(f.rows[1])
for i = math.max(1, #GameTooltip.lines - 9), #GameTooltip.lines do print("    " .. GameTooltip.lines[i]) end

print("== 48H chart for Dreamfoil")
SlashCmdList.PRICEHISTORY("13463")
for _, b in ipairs(f.ranges) do if b.label == "48H" then b.scripts.OnClick(b) end end
print("  graph message:", f.g.msg:IsShown() and f.g.msg:GetText() or "(graph drawn)", " x labels:", f.g.x1:GetText(), f.g.x3:GetText())
for _, b in ipairs(f.ranges) do if b.label == "30D" then b.scripts.OnClick(b) end end

print("== Random-suffix variant from a link")
local vlink = "|cff1eff00|Hitem:10057::::::::60::::1:12718|h[" .. (NAMES[10057] or "Item") .. " of the Eagle]|h|r"
GameTooltip.lines = {}
GameTooltip.link = vlink
tooltipCB(GameTooltip, { id = 10057 })
for _, l in ipairs(GameTooltip.lines) do print("  " .. l) end
GameTooltip.link = nil

print("== Tooltip with sales and other houses (Dreamfoil)")
GameTooltip.lines = {}
tooltipCB(GameTooltip, { id = 13463 })
for _, l in ipairs(GameTooltip.lines) do print("  " .. l) end

print("== Auctionator mode hides external data")
SlashCmdList.PRICEHISTORY("source auctionator")
print("  TSM:", tostring(ns.Extra.TSM(13463)), " other houses:", #ns.Extra.OtherHouses("13463"))
SlashCmdList.PRICEHISTORY("source external")
print(string.format("Lua memory at end %.0f MB", collectgarbage("count") / 1024))
print("OK")
