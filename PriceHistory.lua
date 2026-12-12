-- Price History: long-term auction price history on top of Auctionator.
--
-- Data sources, merged per item (min of lows, max of highs per day):
--   1. Auctionator's live price database (Auctionator.Database.db), always current.
--   2. Our own archive (PriceHistoryDB.realms), which keeps days after Auctionator
--      prunes them (Auctionator keeps 21 days by default).
--   3. The shipped seed snapshot in Data.lua.

local ADDON, ns = ...
local D = PriceHistory_Data or { base = 0, n = 0, d = {}, names = {} }
PriceHistory_Data = nil
-- Credit line from the homeserver price feed (Umbral Market requires it wherever its prices show).
local CREDIT = type(D.src) == "string" and D.src or nil

-- Auctionator numbers days from local midnight on 2020-01-01; match it exactly.
local DAY0 = time({ year = 2020, month = 1, day = 1, hour = 0 })
local KEEP_DAILY = 120 -- archive keeps daily points this long, then weekly
local CACHE_SECS = 30
local Y = "|cffffd100"
local GREY = "|cff888888"

local DB -- PriceHistoryDB once loaded
local cache = {}
local UI = {} -- forward: window functions

local function Today() return math.floor((time() - DAY0) / 86400) end
local function DayDate(day, fmt) return date(fmt or "%d %b %Y", DAY0 + day * 86400 + 43200) end
local function Print(msg) print(Y .. "Price History|r: " .. msg) end

local function Money(c)
  if not c or c <= 0 then return "n/a" end
  c = math.floor(c + 0.5)
  if GetCoinTextureString then return GetCoinTextureString(c) end
  return string.format("%dg %ds %dc", math.floor(c / 10000), math.floor(c % 10000 / 100), c % 100)
end

-- Compact money for axes and lists: 1234g, 12.5g, 35s, 80c
local function Short(c)
  if not c or c <= 0 then return "-" end
  if c >= 1000000 then return string.format("%dg", math.floor(c / 10000 + 0.5)) end
  if c >= 10000 then return (string.format("%.1fg", c / 10000):gsub("%.0g$", "g")) end
  if c >= 100 then return (string.format("%.1fs", c / 100):gsub("%.0s$", "s")) end
  return math.floor(c) .. "c"
end

local function Pct(p)
  if not p then return "" end
  local col = p > 0.03 and "|cffff6060" or (p < -0.03 and "|cff60ff60" or "|cffcccccc")
  return string.format("%s%+.0f%%|r", col, p * 100)
end

local function Median(t)
  local n = #t
  if n == 0 then return nil end
  table.sort(t)
  if n % 2 == 1 then return t[(n + 1) / 2] end
  return (t[n / 2] + t[n / 2 + 1]) / 2
end

local function Ago(age)
  if not age then return "" end
  if age <= 0 then return "scanned today" end
  if age == 1 then return "scanned yesterday" end
  return "scanned " .. age .. " days ago"
end

-- Data access ---------------------------------------------------------------
local function AucDB()
  local db = Auctionator and Auctionator.Database and Auctionator.Database.db
  if type(db) == "table" then return db end
end

local function RealmKey()
  local r = Auctionator and Auctionator.State and Auctionator.State.CurrentRealm
  if r then return r end
  return (GetRealmName and GetRealmName() or "?") .. " " .. (UnitFactionGroup and UnitFactionGroup("player") or "")
end

-- Pass create=true only when writing, so reads never leave empty realm tables behind.
local function Archive(create)
  if not DB then return {} end
  local k = RealmKey()
  if create then DB.realms[k] = DB.realms[k] or {} end
  return DB.realms[k] or {}
end

-- Archive encoding: "day:low[:high],day:low,..." (high omitted when equal to low)
local function Decode(s)
  local m = {}
  if s then
    for d, lo, hi in string.gmatch(s, "(%d+):(%d+):?(%d*)") do
      lo = tonumber(lo)
      m[tonumber(d)] = { lo, tonumber(hi) or lo }
    end
  end
  return m
end

local function Encode(m, today)
  local cut, merged, days = today - KEEP_DAILY, {}, {}
  for day, e in pairs(m) do
    local d = day < cut and (day - day % 7) or day
    local x = merged[d]
    if x then
      if e[1] < x[1] then x[1] = e[1] end
      if e[2] > x[2] then x[2] = e[2] end
    else
      merged[d] = { e[1], e[2] }; days[#days + 1] = d
    end
  end
  table.sort(days)
  local parts = {}
  for i, d in ipairs(days) do
    local e = merged[d]
    parts[i] = e[2] > e[1] and (d .. ":" .. e[1] .. ":" .. e[2]) or (d .. ":" .. e[1])
  end
  return table.concat(parts, ",")
end

local function KeyID(key)
  return tonumber(key) or tonumber(string.match(key or "", "^gr?:(%d+)")) or tonumber(string.match(key or "", "^(%d+):"))
end

-- Data sources ---------------------------------------------------------------
-- "external": the homeserver's Umbral Market feed in Data.lua, with Auctionator filling
-- days the feed doesn't have. "auctionator": only your own scans and archive.
-- Sources are never mixed within a day, so one source's odd listing can't leak into another's.
local HAS_FEED = CREDIT ~= nil
local THIN = 0.5 -- cheapest buyout under half the day's price = a few odd units, not the market

local function UseFeed() return HAS_FEED and (not DB or DB.opts.source ~= "auctionator") end
ns.UseFeed = UseFeed

-- One day of data:
--   price  robust market price (feed: avg of cheapest 15%; Auctionator: lowest buyout, or the
--          day's normal low when a one-off cheap listing showed up in only some scans)
--   low    cheapest buyout seen;  med  median listing (feed);  qty  units listed
--   thin   the cheapest few units sat far below the market (still a real listing)
--   odd    the whole day looks like an outlier against its neighbours (Auctionator only);
--          shown, but left out of medians and never used to suggest a flip
--   src    "feed" or "auc"

local function ParseFeed(id, out)
  local raw = id and D.d[id]
  if not raw then return end
  -- "lows;highs[;qty[;med]]"; 0 = no data that day
  local segs = {}
  for seg in string.gmatch(raw .. ";", "([^;]*);") do segs[#segs + 1] = seg end
  local cols = {}
  for k = 1, 4 do
    local t = {}
    for v in string.gmatch(segs[k] or "", "%d+") do t[#t + 1] = tonumber(v) end
    cols[k] = t
  end
  local lows, highs, qtys, meds = cols[1], cols[2], cols[3], cols[4]
  for i = 1, #lows do
    local lo = lows[i]
    if lo and lo > 0 then
      local mk = highs[i] and highs[i] >= lo and highs[i] or lo
      local q, md = qtys[i], meds[i]
      out[D.base + i - 1] = {
        day = D.base + i - 1, price = mk, low = lo, med = md and md > 0 and md or nil,
        qty = q and q > 0 and q or nil, thin = lo < mk * THIN, src = "feed",
      }
    end
  end
end

-- Auctionator days (archive + live database). Its "h" is the highest lowest price across the
-- day's scans, so when "l" is far below "h" the cheap listing was gone in another scan.
local function ParseAuctionator(key, out)
  local m = {}
  local function put(day, lo, hi, qty)
    lo, hi = tonumber(lo), tonumber(hi)
    if not day or not lo or lo <= 0 then return end
    if not hi or hi < lo then hi = lo end
    local e = m[day]
    if e then
      if lo < e.lo then e.lo = lo end
      if hi > e.hi then e.hi = hi end
      if qty and (not e.qty or qty > e.qty) then e.qty = qty end
    else
      m[day] = { lo = lo, hi = hi, qty = qty }
    end
  end
  -- An old two-field Data.lua is an Auctionator snapshot, so it counts as Auctionator data.
  if not HAS_FEED then
    local tmp = {}
    ParseFeed(tonumber(key), tmp)
    for day, e in pairs(tmp) do put(day, e.low, e.price, e.qty) end
  end
  local arch = DB and Archive()[key]
  if arch then for d, e in pairs(Decode(arch)) do put(d, e[1], e[2]) end end
  local adb = AucDB()
  local item = adb and adb[key]
  if type(item) == "table" and type(item.h) == "table" then
    for ds, hi in pairs(item.h) do put(tonumber(ds), item.l and item.l[ds] or hi, hi, item.a and item.a[ds]) end
  end
  for day, e in pairs(m) do
    local thin = e.lo < e.hi * THIN
    out[day] = { day = day, price = thin and e.hi or e.lo, low = e.lo, qty = e.qty, thin = thin, src = "auc" }
  end
end

-- Flag days whose price is far off the median of the surrounding days: under half (a dump that
-- vanished) or over three times (a lone overpriced listing, common when only a unit or two is up).
-- Needs at least 3 neighbours to judge.
local ODD_HIGH = 3
local function FlagOdd(out)
  for i, e in ipairs(out) do
    local nb = {}
    for j = math.max(1, i - 3), math.min(#out, i + 3) do
      if j ~= i and out[j].day >= e.day - 10 and out[j].day <= e.day + 10 then nb[#nb + 1] = out[j].price end
    end
    if #nb >= 3 then
      table.sort(nb)
      local n = #nb
      local med = n % 2 == 1 and nb[(n + 1) / 2] or (nb[n / 2] + nb[n / 2 + 1]) / 2
      if e.price < med * THIN then e.odd = "low"
      elseif e.price > med * ODD_HIGH then e.odd = "high" end
    end
  end
end

-- Returns array of day entries sorted by day. nocache: for one-off bulk passes.
local function Series(key, nocache)
  if not key then return {} end
  local c = cache[key]
  if c and GetTime() - c.t < CACHE_SECS then return c.s end
  if type(key) == "string" and key:find("^%d+:") then -- random-suffix variant from the Umbral feed
    local out = (ns.Extra and UseFeed()) and ns.Extra.VariantDays(key) or {}
    -- The latest scan covers every variant even before daily history exists for it.
    local snap = ns.Extra and ns.Extra.Snap(ns.Extra.MAIN, key)
    if snap and snap.scanned then
      local day = math.floor((snap.scanned - DAY0) / 86400)
      if not out[#out] or out[#out].day < day then
        out[#out + 1] = { day = day, price = snap.mkt, low = snap.minp, med = snap.med, qty = snap.qty }
      end
    end
    for _, e in ipairs(out) do e.src = "feed"; e.thin = e.low < e.price * THIN end
    FlagOdd(out)
    if not nocache then cache[key] = { t = GetTime(), s = out } end
    return out
  end
  local m = {}
  ParseAuctionator(key, m)
  if UseFeed() then ParseFeed(tonumber(key), m) end -- feed days replace Auctionator days
  local out = {}
  for _, e in pairs(m) do out[#out + 1] = e end
  table.sort(out, function(a, b) return a.day < b.day end)
  FlagOdd(out)
  if not nocache then cache[key] = { t = GetTime(), s = out } end
  return out
end

-- Latest price, its age and trend vs the median of the 14 days before it.
local function Summary(s)
  if #s == 0 then return nil end
  local last = s[#s]
  local prev = {}
  for i = #s - 1, 1, -1 do
    if s[i].day < last.day - 14 then break end
    if not s[i].odd then prev[#prev + 1] = s[i].price end
  end
  local med = Median(prev)
  return {
    last = last, age = Today() - last.day, med = med,
    pct = med and med > 0 and not last.odd and (last.price / med - 1) or nil,
  }
end

-- When a day's price was taken: the feed's scan time, or Auctionator's last full scan,
-- if that falls on the same day; otherwise nil (only the day is known).
local function DayOf(t) return math.floor((t - DAY0) / 86400) end
local function DataTime(e)
  if not e then return nil end
  local t
  if e.src == "feed" then t = tonumber(D.scanned) or tonumber(D.ts)
  else t = Auctionator and Auctionator.SavedState and Auctionator.SavedState.TimeOfLastGetAllScan end
  -- Umbral days start at 00:00 UTC, ours at local midnight, so allow one day either way.
  if t and math.abs(DayOf(t) - e.day) <= 1 then return t end
end

local function When(t, day)
  local today = Today()
  if t then
    local d, hm = DayOf(t), date("%H:%M", t)
    if d == today then return "today " .. hm end
    if d == today - 1 then return "yesterday " .. hm end
    return date("%d %b %H:%M", t)
  end
  if day == today then return "today" elseif day == today - 1 then return "yesterday" end
  return day and DayDate(day, "%d %b") or ""
end

-- "Umbral · today 21:25" for the latest entry.
local function Stamp(e)
  if not e then return "" end
  return (e.src == "feed" and "Umbral" or "Auctionator") .. " · " .. When(DataTime(e), e.day)
end
ns.Stamp = Stamp

function UI.SetSource(src)
  DB.opts.source = src
  wipe(cache)
  if ns.Market then ns.Market.Invalidate() end
  if UI.Refresh then UI.Refresh() end
end

-- Names ---------------------------------------------------------------------
local nameIndex, nameIndexDirty

local function NameOf(key)
  local n = DB and DB.names[key]
  if n then return n end
  local id = KeyID(key)
  if id then
    n = D.names[id] or (ns.Extra and ns.Extra.Name(id))
      or (C_Item and C_Item.GetItemNameByID and C_Item.GetItemNameByID(id))
      or (GetItemInfo and GetItemInfo(id))
    if n and not tonumber(key) then
      local sfx = ns.Extra and ns.Extra.SuffixName(key)
      n = n .. " " .. (sfx or "(variant)")
    end
  end
  return n or ("Item " .. tostring(key))
end

local function Learn(key, link)
  if not (DB and key and link) then return end
  local name = string.match(link, "|h%[(.-)%]|h")
  if name and DB.names[key] ~= name and not (tonumber(key) and D.names[tonumber(key)] == name) then
    DB.names[key] = name
    nameIndexDirty = true
  end
  if not tonumber(key) then DB.links[key] = link end
end

local function QualityHex(key)
  local id = KeyID(key)
  local q = id and C_Item and C_Item.GetItemQualityByID and C_Item.GetItemQualityByID(id)
  if not q and id and GetItemInfo then q = select(3, GetItemInfo(id)) end
  if not q and id and ns.Extra then local xi = ns.Extra.Info(id); q = xi and xi.q end
  local c = q and ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[q]
  return (c and c.hex) or "|cffffffff"
end

local function IconOf(key)
  local id = KeyID(key)
  local icon = id and ((C_Item and C_Item.GetItemIconByID and C_Item.GetItemIconByID(id)) or (GetItemIcon and GetItemIcon(id)))
  return icon or (id and ns.Extra and ns.Extra.Icon(id)) or "Interface\\Icons\\INV_Misc_QuestionMark"
end

local function LinkOf(key)
  if DB and DB.links[key] then return DB.links[key] end
  local id = KeyID(key)
  return id and GetItemInfo and select(2, GetItemInfo(id)) or nil
end

local function BuildNameIndex()
  local idx, seen = {}, {}
  local function add(key, name)
    if seen[key] or not name then return end
    seen[key] = true
    idx[#idx + 1] = { key = key, name = name, lname = name:lower() }
  end
  if DB then for key, name in pairs(DB.names) do add(key, name) end end
  for id, name in pairs(D.names) do add(tostring(id), name) end
  if ns.Extra then for id, name in pairs(ns.Extra.Names()) do add(tostring(id), name) end end
  nameIndex, nameIndexDirty = idx, false
end

local function Search(q)
  q = (q or ""):lower()
  if q == "" then return {} end
  if not nameIndex or nameIndexDirty then BuildNameIndex() end
  local pre, sub = {}, {}
  for _, e in ipairs(nameIndex) do
    local p = e.lname:find(q, 1, true)
    if p == 1 then pre[#pre + 1] = e elseif p then sub[#sub + 1] = e end
  end
  local byName = function(a, b) return a.lname < b.lname end
  table.sort(pre, byName); table.sort(sub, byName)
  local out = {}
  if tonumber(q) then out[1] = tostring(tonumber(q)) end
  for _, e in ipairs(pre) do if #out >= 100 then break end out[#out + 1] = e.key end
  for _, e in ipairs(sub) do if #out >= 100 then break end out[#out + 1] = e.key end
  return out
end

-- Auctionator keys for an item link (handles random-suffix "gr:" keys).
local function KeyFor(link, id)
  if link and ns.Extra and UseFeed() then
    local lid = id or tonumber(string.match(link, "item:(%d+)"))
    local base = lid and (D.names[lid] or ns.Extra.Name(lid) or (C_Item and C_Item.GetItemNameByID and C_Item.GetItemNameByID(lid)))
    local vk = ns.Extra.VariantKey(link, lid, base)
    if vk and #Series(vk) > 0 then return vk end
  end
  local keys
  local U = Auctionator and Auctionator.Utilities
  if link and U and U.DBKeyFromLink then
    pcall(U.DBKeyFromLink, link, function(k) keys = k end)
  end
  if type(keys) == "table" then
    for _, k in ipairs(keys) do
      if #Series(k) > 0 then return k end
    end
    if keys[1] then return keys[#keys] end
  end
  id = id or (link and tonumber(string.match(link, "item:(%d+)")))
  return id and tostring(id)
end

-- Archive sync --------------------------------------------------------------
local syncing
local function Sync(onDone)
  local adb = AucDB()
  if not (DB and adb) or syncing then return false end
  syncing = true
  local realm = RealmKey()
  local arch = Archive(true)
  local since = DB.lastSync[realm] or 0
  local today = Today()
  local keys = {}
  for k, v in pairs(adb) do
    if type(v) == "table" and type(v.h) == "table" then keys[#keys + 1] = k end
  end
  local i, changed = 1, 0
  local ticker
  ticker = C_Timer.NewTicker(0, function()
    local stop = math.min(i + 400, #keys)
    for j = i, stop do
      local k = keys[j]
      local v = adb[k]
      if type(v) == "table" and type(v.h) == "table" then
        local m, dirty
        for ds, hi in pairs(v.h) do
          local day = tonumber(ds)
          if day and day >= since then
            m = m or Decode(arch[k])
            local lo = math.floor(tonumber(v.l and v.l[ds] or hi) or 0)
            hi = math.floor(tonumber(hi) or 0)
            if hi < lo then hi = lo end
            if lo > 0 then
              local e = m[day]
              if not e then m[day] = { lo, hi }; dirty = true
              elseif lo < e[1] or hi > e[2] then
                e[1] = math.min(e[1], lo); e[2] = math.max(e[2], hi); dirty = true
              end
            end
          end
        end
        if dirty then arch[k] = Encode(m, today); cache[k] = nil; changed = changed + 1 end
      end
    end
    i = stop + 1
    if i > #keys then
      ticker:Cancel()
      syncing = false
      if ns.Market then ns.Market.Invalidate() end
      DB.lastSync[realm] = today
      if onDone then onDone(changed, #keys) end
      if UI.Refresh then UI.Refresh() end
    end
  end)
  return true
end

-- Shared with Market.lua ----------------------------------------------------
ns.DAY0, ns.Today, ns.Series, ns.Summary, ns.Median = DAY0, Today, Series, Summary, Median
ns.Money, ns.Short, ns.Pct, ns.AucDB, ns.KeyID = Money, Short, Pct, AucDB, KeyID
ns.SeedNames = D.names
ns.Data = D
ns.GetDB = function() return DB end

-- Tooltip -------------------------------------------------------------------
local function AddInfo(tt, link, id)
  if not (DB and DB.opts.tooltip) then return end
  local key = KeyFor(link, id)
  if not key then return end
  local s = Series(key)
  local sum = Summary(s)
  if not sum then return end
  Learn(key, link)
  local last = sum.last
  tt:AddDoubleLine(Y .. "Price History|r", #s .. " days of data", 1, 1, 1, 0.6, 0.6, 0.6)
  tt:AddDoubleLine("Now", Money(last.price) .. (sum.pct and ("  " .. Pct(sum.pct)) or ""), 1, 1, 1, 1, 1, 1)
  tt:AddDoubleLine(" ", Stamp(last) .. (last.qty and ("  ·  " .. last.qty .. " listed") or ""), 1, 1, 1, 0.55, 0.55, 0.55)
  if last.thin and last.low then
    tt:AddDoubleLine("Cheapest", Money(last.low) .. " (a few units)", 1, 1, 1, 1, 0.55, 0.15)
  end
  if last.odd then tt:AddLine("Latest price looks like a one-off; check the auction house.", 0.7, 0.7, 0.75, true) end
  if sum.med then tt:AddDoubleLine("14-day median", Money(sum.med), 1, 1, 1, 0.8, 0.8, 0.8) end
  local E, umbral = ns.Extra, last.src == "feed"
  local t = E and E.TSM(KeyID(key))
  if t then
    tt:AddDoubleLine("Sells", "~" .. ns.Market.Count(t.sold) .. "/day in region  ·  " .. math.floor(t.rate * 100 + 0.5) .. "% sell", 1, 1, 1, 0.8, 0.8, 0.8)
    umbral = true
  end
  local others = E and E.OtherHouses(key) or {}
  if #others > 0 then
    local parts = {}
    for _, o in ipairs(others) do parts[#parts + 1] = E.HouseName(o.house) .. " " .. Short(o.mkt) end
    tt:AddDoubleLine("Other houses", table.concat(parts, "  "), 1, 1, 1, 0.8, 0.8, 0.8)
    umbral = true
  end
  if umbral then tt:AddLine("Data by Umbral Market", 0.5, 0.5, 0.5) end
  local ok, r = pcall(ns.Market.Analyze, key)
  if ok and r then
    if r.flip then
      tt:AddLine("|cff60ff60Flip:|r buy under " .. Money(r.buyUnder) .. ", repost " .. Money(r.sell), 1, 1, 1)
    elseif r.use then
      tt:AddLine(r.usage, 0.6, 0.8, 1, true)
    end
  end
  tt:Show()
end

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

-- Window --------------------------------------------------------------------
local W, H = 760, 550
local GX, GY, GW, GH = 304, -116, 440, 214 -- graph placement inside the window
local ROWS, ROW_H = 17, 22
local RANGES = { { "48H" }, { "7D", 7 }, { "30D", 30 }, { "90D", 90 }, { "1Y", 365 }, { "All" } }
local f

local function Flat(parent, w, h, text)
  local b = CreateFrame("Button", nil, parent)
  b:SetSize(w, h)
  b.bg = b:CreateTexture(nil, "BACKGROUND"); b.bg:SetAllPoints()
  local hl = b:CreateTexture(nil, "HIGHLIGHT"); hl:SetAllPoints(); hl:SetColorTexture(1, 1, 1, 0.08)
  b.text = b:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  b.text:SetPoint("CENTER"); b.text:SetText(text)
  b.SetSelected = function(self, on)
    if on then self.bg:SetColorTexture(1, 0.82, 0, 0.22); self.text:SetTextColor(1, 0.82, 0)
    else self.bg:SetColorTexture(1, 1, 1, 0.06); self.text:SetTextColor(0.75, 0.75, 0.75) end
  end
  b:SetSelected(false)
  return b
end

local function Line(parent, layer, r, g, b, a)
  local t = parent:CreateTexture(nil, layer)
  t:SetColorTexture(r, g, b, a)
  return t
end

local function Text(parent, font, ...)
  local t = parent:CreateFontString(nil, "OVERLAY", font)
  if select("#", ...) > 0 then t:SetPoint(...) end
  return t
end

-- Fit a nice axis maximum and step for 4 gridlines.
local function NiceAxis(top)
  local raw = top / 4
  local mag = 10 ^ math.floor(math.log10(raw))
  local step = mag * 10
  for _, m in ipairs({ 1, 2, 2.5, 5, 10 }) do
    if raw <= m * mag then step = m * mag; break end
  end
  return step * 4, step
end

local function InsertLink(link)
  if ChatFrameUtil and ChatFrameUtil.InsertLink then return ChatFrameUtil.InsertLink(link) end
  if ChatEdit_InsertLink then return ChatEdit_InsertLink(link) end
end

local function SetList(mode)
  DB.opts.list = mode
  UI.Refresh()
end

local function ToggleWatch(key)
  if not key then return end
  DB.watch[key] = not DB.watch[key] or nil
  UI.Refresh()
end

local function Build()
  f = CreateFrame("Frame", "PriceHistoryFrame", UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
  f:SetSize(W, H)
  f:SetFrameStrata("HIGH")
  f:SetClampedToScreen(true)
  f:SetMovable(true); f:EnableMouse(true)
  f:RegisterForDrag("LeftButton")
  f:SetScript("OnDragStart", function(self) UI.docked = false; self:StartMoving() end)
  f:SetScript("OnDragStop", function(self)
    self:StopMovingOrSizing()
    local p, _, rp, x, y = self:GetPoint()
    DB.pos = { p, rp, x, y }
  end)
  if DB.pos then f:SetPoint(DB.pos[1], UIParent, DB.pos[2], DB.pos[3], DB.pos[4]) else f:SetPoint("CENTER") end
  if f.SetBackdrop then
    f:SetBackdrop({ bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
      edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border", tile = true, tileSize = 16, edgeSize = 16,
      insets = { left = 4, right = 4, top = 4, bottom = 4 } })
    f:SetBackdropColor(0.05, 0.05, 0.07, 0.96)
    f:SetBackdropBorderColor(0.4, 0.4, 0.45, 1)
  end
  tinsert(UISpecialFrames, "PriceHistoryFrame")

  local title = Text(f, "GameFontNormal", "TOPLEFT", 14, -12)
  title:SetText("Price History")
  if CREDIT then
    local cr = Text(f, "GameFontDisableSmall", "LEFT", title, "RIGHT", 10, 0)
    cr:SetText(CREDIT .. (D.label and ("  ·  " .. D.label) or ""))
  end
  -- Data source toggle (Umbral feed preferred) and reload button with a countdown to new data.
  f.srcBtn = Flat(f, 104, 18, "")
  f.srcBtn:SetPoint("TOPRIGHT", -142, -10)
  f.srcBtn:SetScript("OnClick", function()
    if not HAS_FEED then Print("no external data loaded; Data.lua isn't the homeserver feed"); return end
    UI.SetSource(UseFeed() and "auctionator" or "external")
  end)
  f.srcBtn:SetScript("OnEnter", function(self) UI.SourceTip(self) end)
  f.srcBtn:SetScript("OnLeave", function() GameTooltip:Hide() end)
  f.reload = Flat(f, 104, 18, "")
  f.reload:SetPoint("TOPRIGHT", -34, -10)
  f.reload:SetScript("OnClick", function()
    if InCombatLockdown and InCombatLockdown() then Print("can't reload in combat"); return end
    if C_UI and C_UI.Reload then C_UI.Reload() else ReloadUI() end
  end)
  f.reload:SetScript("OnEnter", function(self) self.hover = true; UI.ReloadTip(self) end)
  f.reload:SetScript("OnLeave", function(self) self.hover = false; GameTooltip:Hide() end)
  local tick = 0
  f:HookScript("OnUpdate", function(_, elapsed)
    tick = tick + elapsed
    if tick >= 1 then tick = 0; UI.UpdateHeader() end
  end)
  local close = CreateFrame("Button", nil, f, "UIPanelCloseButton")
  close:SetPoint("TOPRIGHT", -2, -2)
  local div = Line(f, "ARTWORK", 1, 1, 1, 0.08)
  div:SetPoint("TOPLEFT", 238, -34); div:SetPoint("BOTTOMLEFT", 238, 10); div:SetWidth(1)

  -- Left: search + list ----------------------------------------------------
  local sb = CreateFrame("EditBox", "PriceHistorySearch", f, "InputBoxTemplate")
  sb:SetSize(206, 20); sb:SetPoint("TOPLEFT", 22, -36)
  sb:SetAutoFocus(false)
  sb.hint = Text(sb, "GameFontDisableSmall", "LEFT", 2, 0)
  sb.hint:SetText("Search items, or shift-click one here")
  sb:SetScript("OnEscapePressed", function(self) self:SetText(""); self:ClearFocus() end)
  sb:SetScript("OnEnterPressed", function(self)
    self:ClearFocus()
    local first = f.items and f.items[1]
    if first and first.key then UI.Show(first.key) end
  end)
  sb:SetScript("OnTextChanged", function(self)
    self.hint:SetShown(self:GetText() == "")
    f.offset = 0
    UI.RefreshList()
  end)
  sb:SetScript("OnEditFocusGained", function(self) self.hint:Hide() end)
  sb:SetScript("OnEditFocusLost", function(self) self.hint:SetShown(self:GetText() == "") end)
  f.search = sb

  f.tabs = {}
  local tabDefs = { { "watch", "Watch" }, { "recent", "Recent" }, { "flips", "Flips" }, { "craft", "Craft" }, { "latest", "Latest" } }
  for i, def in ipairs(tabDefs) do
    local b = Flat(f, 41, 18, def[2])
    b:SetPoint("TOPLEFT", 16 + (i - 1) * 43, -62)
    b:SetScript("OnClick", function() f.search:SetText(""); f.search:ClearFocus(); SetList(def[1]) end)
    b.mode = def[1]
    f.tabs[i] = b
  end

  f.rows = {}
  for i = 1, ROWS do
    local r = CreateFrame("Button", nil, f)
    r:SetSize(214, ROW_H)
    r:SetPoint("TOPLEFT", 16, -86 - (i - 1) * ROW_H)
    r:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    local hl = r:CreateTexture(nil, "HIGHLIGHT"); hl:SetAllPoints(); hl:SetColorTexture(1, 1, 1, 0.07)
    r.sel = Line(r, "BACKGROUND", 1, 0.82, 0, 0.12); r.sel:SetAllPoints()
    r.icon = r:CreateTexture(nil, "ARTWORK"); r.icon:SetSize(18, 18); r.icon:SetPoint("LEFT", 2, 0)
    r.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    r.right = Text(r, "GameFontHighlightSmall", "RIGHT", -2, 0); r.right:SetJustifyH("RIGHT")
    r.name = Text(r, "GameFontHighlightSmall", "LEFT", 24, 0)
    r.name:SetPoint("RIGHT", r.right, "LEFT", -4, 0)
    r.name:SetJustifyH("LEFT"); r.name:SetWordWrap(false)
    r:SetScript("OnClick", function(self, button)
      if not self.key then return end
      if button == "RightButton" then ToggleWatch(self.key)
      elseif IsModifiedClick and IsModifiedClick("CHATLINK") and LinkOf(self.key) then InsertLink(LinkOf(self.key))
      else UI.Show(self.key) end
    end)
    r:SetScript("OnEnter", function(self)
      if not self.key then return end
      GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
      local link = LinkOf(self.key)
      local id = KeyID(self.key)
      if link then GameTooltip:SetHyperlink(link)
      elseif id then GameTooltip:SetHyperlink("item:" .. id)
      else GameTooltip:SetText(NameOf(self.key)) end
      GameTooltip:AddLine(DB.watch[self.key] and "Right-click: remove from watchlist" or "Right-click: add to watchlist", 0.5, 0.5, 0.5)
      if self.flip then
        local fl = self.flip
        GameTooltip:AddLine(" ")
        local E = ns.Extra
        if fl.kind == "arb" then
          GameTooltip:AddDoubleLine("Buy on " .. E.HouseName(fl.buyHouse) .. " at or under", Money(fl.buyUnder), 1, 1, 1, 1, 1, 1)
          GameTooltip:AddDoubleLine("Sell on " .. E.HouseName(fl.sellHouse) .. " at", Money(fl.sell), 1, 1, 1, 1, 1, 1)
          GameTooltip:AddLine(fl.sellHouse == E.NEUTRAL and "The neutral auction house takes a 15% cut; that's already counted."
            or "Buy at a goblin town's neutral auction house, then post here.", 0.6, 0.6, 0.6, true)
        else
          GameTooltip:AddDoubleLine("Buy at or under", Money(fl.buyUnder), 1, 1, 1, 1, 1, 1)
          GameTooltip:AddDoubleLine(fl.kind == "vendor" and "Vendor pays" or "Repost at", Money(fl.sell), 1, 1, 1, 1, 1, 1)
        end
        GameTooltip:AddDoubleLine("Profit per item", "|cff60ff60" .. Money(fl.profit) .. "|r", 1, 1, 1, 1, 1, 1)
        GameTooltip:AddDoubleLine("Liquidity", ns.Market.LIQ_LABEL[fl.liq or 0], 1, 1, 1, 0.8, 0.8, 0.8)
        if fl.trend then GameTooltip:AddDoubleLine("Demand", fl.trend, 1, 1, 1, 0.8, 0.8, 0.8) end
        if fl.usage then GameTooltip:AddLine(fl.usage, 0.6, 0.8, 1, true) end
        if fl.supplyHigh then GameTooltip:AddLine("Supply is twice the usual, so it may take longer to sell.", 1, 0.6, 0.3, true) end
        if fl.thinNote then GameTooltip:AddLine(fl.thinNote .. "; they may already be gone.", 1, 0.55, 0.15, true) end
      end
      if self.craft then
        local c, E = self.craft, ns.Extra
        GameTooltip:AddLine(" ")
        GameTooltip:AddLine(c.recipe.name .. "  (" .. E.ProfName(c.prof) .. (c.skill > 0 and (" " .. c.skill) or "") .. ")", 1, 0.82, 0)
        for _, pt in ipairs(c.parts) do
          GameTooltip:AddDoubleLine(pt.n .. "x " .. NameOf(tostring(pt.id)), Money(pt.price * pt.n) .. (pt.est and " (vendor)" or ""), 0.85, 0.85, 0.85, 1, 1, 1)
        end
        GameTooltip:AddDoubleLine("Reagents", Money(c.cost), 1, 1, 1, 1, 1, 1)
        GameTooltip:AddDoubleLine("Sells for", Money(c.value * c.qty) .. (c.qty ~= 1 and (" (" .. c.qty .. " made)") or ""), 1, 1, 1, 1, 1, 1)
        GameTooltip:AddDoubleLine("Profit after cut", "|cff60ff60" .. Money(c.profit) .. "|r", 1, 1, 1, 1, 1, 1)
        GameTooltip:AddDoubleLine("Liquidity", ns.Market.LIQ_LABEL[c.liq or 0], 1, 1, 1, 0.8, 0.8, 0.8)
        local rn = c.recipe.recipe and NameOf(tostring(c.recipe.recipe))
        if rn and not rn:find("^Item %d+$") then GameTooltip:AddLine("Learned from " .. rn, 0.6, 0.6, 0.6, true) end
        if not c.mine then GameTooltip:AddLine("Not in your professions at your skill.", 0.6, 0.6, 0.6) end
        if c.est then GameTooltip:AddLine("(vendor) = estimated vendor price.", 0.5, 0.5, 0.5) end
      end
      GameTooltip:Show()
    end)
    r:SetScript("OnLeave", function() GameTooltip:Hide() end)
    f.rows[i] = r
  end
  f.empty = Text(f, "GameFontDisableSmall", "TOPLEFT", 22, -96)
  f.empty:SetWidth(200); f.empty:SetJustifyH("LEFT")
  f.offset = 0
  f:EnableMouseWheel(true)
  f:SetScript("OnMouseWheel", function(_, delta)
    if not f.items then return end
    f.offset = math.max(0, math.min(#f.items - ROWS, f.offset - delta * 3))
    UI.RefreshList()
  end)

  -- Flip filters: minimum value, minimum profit, minimum liquidity. Click to cycle.
  local FLOORS = { 5000, 10000, 50000, 200000, 1000000 }
  local PROFITS = { 5000, 10000, 50000, 200000, 1000000 }
  local function cycle(list, cur)
    for i, v in ipairs(list) do if v == cur then return list[i % #list + 1] end end
    return list[1]
  end
  f.filters = {}
  local fdefs = {
    { "floor", function()
        if DB.opts.list == "craft" then return DB.opts.craftMine and "Mine only" or "All profs" end
        return "Value " .. Short(DB.opts.floor) .. "+"
      end,
      function()
        if DB.opts.list == "craft" then DB.opts.craftMine = not DB.opts.craftMine
        else DB.opts.floor = cycle(FLOORS, DB.opts.floor) end
      end, "Flips: ignore items usually worth less than this. Craft: only your professions at your skill, or all" },
    { "profit", function() return "Profit " .. Short(DB.opts.minProfit) .. "+" end,
      function() DB.opts.minProfit = cycle(PROFITS, DB.opts.minProfit) end, "Only show flips that make at least this much" },
    { "liq", function() return "Liquidity " .. (DB.opts.minLiq == 3 and "high" or DB.opts.minLiq == 2 and "med+" or "low+") end,
      function() DB.opts.minLiq = DB.opts.minLiq == 3 and 1 or DB.opts.minLiq + 1 end, "How easily the item must sell" },
  }
  for i, def in ipairs(fdefs) do
    local b = Flat(f, 70, 18, "")
    b:SetPoint("BOTTOMLEFT", 14 + (i - 1) * 72, 38)
    b.refresh = function() b.text:SetText(def[2]()) end
    b:SetScript("OnClick", function()
      def[3](); b.refresh()
      ns.Market.Invalidate(); UI.Refresh()
    end)
    b:SetScript("OnEnter", function(self)
      GameTooltip:SetOwner(self, "ANCHOR_TOP"); GameTooltip:SetText(def[4], 1, 1, 1, 1, true)
      GameTooltip:AddLine("Click to change", 0.6, 0.6, 0.6); GameTooltip:Show()
    end)
    b:SetScript("OnLeave", function() GameTooltip:Hide() end)
    f.filters[i] = b
  end
  f.sorts = {}
  local sdefs = { { "moves", "Moves", "Biggest change vs the usual price (items above your value floor)" },
    { "value", "Value", "Most expensive first" }, { "supply", "Supply", "Most units listed first" } }
  for i, def in ipairs(sdefs) do
    local b = Flat(f, 70, 18, def[2])
    b:SetPoint("BOTTOMLEFT", 14 + (i - 1) * 72, 38)
    b:SetScript("OnClick", function() DB.opts.snapSort = def[1]; f.offset = 0; UI.RefreshList() end)
    b:SetScript("OnEnter", function(self)
      GameTooltip:SetOwner(self, "ANCHOR_TOP"); GameTooltip:SetText(def[3], 1, 1, 1, 1, true); GameTooltip:Show()
    end)
    b:SetScript("OnLeave", function() GameTooltip:Hide() end)
    b.mode = def[1]
    f.sorts[i] = b
  end
  f.snapText = Text(f, "GameFontDisableSmall", "BOTTOMLEFT", 16, 62)
  f.snapText:SetWidth(214); f.snapText:SetJustifyH("LEFT")

  local tip = CreateFrame("CheckButton", nil, f, "UICheckButtonTemplate")
  tip:SetSize(22, 22); tip:SetPoint("BOTTOMLEFT", 12, 10)
  tip:SetScript("OnClick", function(self) DB.opts.tooltip = self:GetChecked() and true or false end)
  Text(f, "GameFontHighlightSmall", "LEFT", tip, "RIGHT", 2, 1):SetText("Show in item tooltips")
  f.tipCheck = tip

  -- Right: header -----------------------------------------------------------
  local iconBtn = CreateFrame("Button", nil, f)
  iconBtn:SetSize(38, 38); iconBtn:SetPoint("TOPLEFT", 252, -38)
  f.icon = iconBtn:CreateTexture(nil, "ARTWORK"); f.icon:SetAllPoints()
  f.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
  iconBtn:SetScript("OnEnter", function(self)
    if not f.key then return end
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    local link, id = LinkOf(f.key), KeyID(f.key)
    if link then GameTooltip:SetHyperlink(link) elseif id then GameTooltip:SetHyperlink("item:" .. id) end
    GameTooltip:Show()
  end)
  iconBtn:SetScript("OnLeave", function() GameTooltip:Hide() end)
  iconBtn:SetScript("OnClick", function()
    local link = f.key and LinkOf(f.key)
    if link and IsModifiedClick and IsModifiedClick("CHATLINK") then InsertLink(link) end
  end)
  f.iconBtn = iconBtn
  f.name = Text(f, "GameFontNormalLarge", "TOPLEFT", iconBtn, "TOPRIGHT", 8, -1)
  f.name:SetWidth(W - 298 - 116); f.name:SetJustifyH("LEFT"); f.name:SetWordWrap(false)
  f.sub = Text(f, "GameFontHighlight", "BOTTOMLEFT", iconBtn, "BOTTOMRIGHT", 8, 1)
  f.watch = Flat(f, 90, 20, "+ Watch")
  f.watch:SetPoint("TOPRIGHT", -14, -40)
  f.watch:SetScript("OnClick", function() ToggleWatch(f.key) end)

  f.ranges = {}
  for i, r in ipairs(RANGES) do
    local b = Flat(f, 40, 18, r[1])
    b:SetPoint("TOPLEFT", GX + (i - 1) * 42, -88)
    b:SetScript("OnClick", function() DB.opts.range = r[1]; UI.Draw() end)
    b.label = r[1]
    f.ranges[i] = b
  end
  f.legend = Text(f, "GameFontDisableSmall", "BOTTOMRIGHT", -16, 16)
  f.legend:SetText("|cffffd100Bars|r market price   |cffffffffTicks|r cheapest buyout   |cffff8c26Orange|r a few odd units   |cff8c8c99Grey|r outlier day   |cff66b3ffLine|r median")

  -- Graph -------------------------------------------------------------------
  local g = CreateFrame("Frame", nil, f)
  g:SetSize(GW, GH); g:SetPoint("TOPLEFT", GX, GY)
  g:EnableMouse(true)
  Line(g, "BACKGROUND", 0, 0, 0, 0.35):SetAllPoints()
  local base = Line(g, "BORDER", 1, 1, 1, 0.25)
  base:SetPoint("BOTTOMLEFT"); base:SetPoint("BOTTOMRIGHT"); base:SetHeight(1)
  g.grid, g.ylab = {}, {}
  for i = 1, 4 do
    local l = Line(g, "BORDER", 1, 1, 1, 0.07)
    l:SetHeight(1)
    g.grid[i] = l
    g.ylab[i] = Text(f, "GameFontDisableSmall")
  end
  g.ylab[0] = Text(f, "GameFontDisableSmall", "RIGHT", g, "BOTTOMLEFT", -6, 0)
  g.ylab[0]:SetText("0")
  g.med = Line(g, "OVERLAY", 0.4, 0.7, 1, 0.9); g.med:SetHeight(1)
  g.medLab = Text(g, "GameFontNormalSmall"); g.medLab:SetTextColor(0.4, 0.7, 1)
  g.col = Line(g, "BACKGROUND", 1, 1, 1, 0.1)
  g.msg = Text(g, "GameFontDisable", "CENTER")
  g.msg:SetWidth(GW - 40)
  g.x1 = Text(f, "GameFontDisableSmall", "TOPLEFT", g, "BOTTOMLEFT", 0, -4)
  g.x2 = Text(f, "GameFontDisableSmall", "TOP", g, "BOTTOM", 0, -4)
  g.x3 = Text(f, "GameFontDisableSmall", "TOPRIGHT", g, "BOTTOMRIGHT", 0, -4)
  g.bars = {}
  g:SetScript("OnLeave", function() g.col:Hide(); g.hover = nil; GameTooltip:Hide() end)
  g:SetScript("OnUpdate", function(self)
    if not self.view or not self:IsMouseOver() then return end
    local v = self.view
    local x = GetCursorPosition() / self:GetEffectiveScale() - self:GetLeft()
    local i = math.max(0, math.min(v.span - 1, math.floor(x / v.bw)))
    if i == self.hover then return end
    self.hover = i
    local day = v.from + i
    self.col:ClearAllPoints()
    self.col:SetPoint("TOPLEFT", i * v.bw, 0); self.col:SetPoint("BOTTOMLEFT", i * v.bw, 0)
    self.col:SetWidth(math.max(1, v.bw)); self.col:Show()
    local e = v.byday[day]
    GameTooltip:SetOwner(self, "ANCHOR_CURSOR")
    if v.hourly then
      GameTooltip:SetText(date("%a %d %b, %H:%M", v.hbase + day * v.hstep))
    else
      local weekly = day < Today() - KEEP_DAILY and day % 7 == 0
      GameTooltip:SetText((weekly and "Week of " or "") .. DayDate(day, "%a %d %b %Y"))
    end
    if e then
      local feed = e.src == "feed"
      GameTooltip:AddDoubleLine(feed and "Market price" or "Lowest buyout", Money(e.price), 1, 1, 1, 1, 1, 1)
      if feed then GameTooltip:AddLine("Average of the cheapest 15% of units", 0.6, 0.6, 0.6) end
      if e.low and e.low < e.price then
        GameTooltip:AddDoubleLine("Cheapest buyout", Money(e.low), 1, 1, 1, e.thin and 1 or 1, e.thin and 0.55 or 1, e.thin and 0.15 or 1)
      end
      if e.med then GameTooltip:AddDoubleLine("Median listing", Money(e.med), 1, 1, 1, 0.8, 0.8, 0.8) end
      if v.med then GameTooltip:AddDoubleLine("vs period median", Pct(e.price / v.med - 1), 1, 1, 1, 1, 1, 1) end
      if e.thin then
        GameTooltip:AddLine(feed and "Only a few units were this cheap; the market didn't follow."
          or "A cheap listing showed up in some scans only; this day uses the normal low.", 1, 0.55, 0.15, true)
      end
      if e.odd then
        GameTooltip:AddLine("Far " .. (e.odd == "high" and "above" or "below") .. " the days around it, so it's left out of medians and flips.", 0.7, 0.7, 0.75, true)
      end
      GameTooltip:AddDoubleLine("Source", feed and "Umbral Market" or "Your Auctionator scans", 0.6, 0.6, 0.6, 0.6, 0.6, 0.6)
      if e.qty then GameTooltip:AddDoubleLine("Listed", tostring(e.qty), 1, 1, 1, 0.8, 0.8, 0.8) end
    else
      GameTooltip:AddLine(v.hourly and "Not listed this hour" or "No scan this day", 0.6, 0.6, 0.6)
    end
    GameTooltip:Show()
  end)
  f.g = g

  -- Stat strip --------------------------------------------------------------
  f.stats = {}
  local labels = { "Lowest", "Median", "Highest", "Listed", "Scan days" }
  for i, l in ipairs(labels) do
    local x = GX + (i - 1) * (GW / 5)
    Text(f, "GameFontDisableSmall", "TOPLEFT", x, GY - GH - 26):SetText(l)
    f.stats[i] = Text(f, "GameFontHighlight", "TOPLEFT", x, GY - GH - 40)
  end

  -- Insight: category, liquidity, demand, who uses it and the flip verdict.
  local ib = Line(f, "BACKGROUND", 1, 1, 1, 0.04)
  ib:SetPoint("TOPLEFT", GX - 8, GY - GH - 62); ib:SetSize(GW + 12, 112)
  f.ins = {}
  for i = 1, 6 do
    local t = Text(f, "GameFontHighlightSmall", "TOPLEFT", GX, GY - GH - 68 - (i - 1) * 17)
    t:SetWidth(GW); t:SetJustifyH("LEFT"); t:SetWordWrap(false)
    f.ins[i] = t
  end

  f:SetScript("OnShow", function() UI.Refresh() end)
end

function UI.RefreshList()
  if not (f and f:IsShown()) then return end
  local q = f.search:GetText()
  local mode = DB.opts.list or "watch"
  local items = {}
  for _, b in ipairs(f.tabs) do b:SetSelected(q == "" and b.mode == mode) end
  if q ~= "" then
    for _, k in ipairs(Search(q)) do items[#items + 1] = { key = k } end
    f.empty:SetText(#items == 0 and "No items match.\n\nNames come from the shipped list and items you have hovered. You can also type an item ID." or "")
  elseif mode == "flips" then
    local ideas = ns.Market.Ideas(UI.RefreshList)
    if not ideas then
      f.empty:SetText("Analyzing your latest scan...")
    else
      for _, r in ipairs(ideas) do items[#items + 1] = { key = r.key, flip = r } end
      f.empty:SetText(#items == 0 and ((AucDB() or UseFeed()) and "No flips match your filters.\n\nTry a lower value, profit or liquidity filter below." or "No price data loaded yet.") or "")
    end
  elseif mode == "craft" then
    if not (ns.Extra and ns.Extra.has) then
      f.empty:SetText("Crafting needs the recipe data in DataExtra.lua from the homeserver feed.")
    else
      for _, c in ipairs(ns.Market.Crafts(DB.opts.craftMine)) do items[#items + 1] = { key = c.key, craft = c } end
      f.empty:SetText(#items == 0 and (DB.opts.craftMine and "No profitable crafts in your professions with these filters.\n\nTry All profs, or lower the profit or liquidity filter."
        or "No profitable crafts match your filters.") or "")
    end
  elseif mode == "latest" then
    local sort = DB.opts.snapSort or "moves"
    local list, total = ns.Market.Snapshot(sort, UI.RefreshList)
    if not list then
      f.empty:SetText("Reading the latest data...")
    else
      for _, r in ipairs(list) do items[#items + 1] = { key = r.key, snap = r, sort = sort } end
      f.empty:SetText(#items == 0 and "Nothing to show. Try a lower value floor on the Flips tab." or "")
      f.snapText:SetText(UI.SnapLabel() .. "  ·  " .. (total or 0) .. " items")
    end
  elseif mode == "recent" then
    for _, k in ipairs(DB.recent) do items[#items + 1] = { key = k } end
    f.empty:SetText(#items == 0 and "Items you look at show up here." or "")
  else
    for k in pairs(DB.watch) do items[#items + 1] = { key = k, name = NameOf(k):lower() } end
    table.sort(items, function(a, b) return a.name < b.name end)
    f.empty:SetText(#items == 0 and "Your watchlist is empty.\n\nOpen an item and click |cffffd100+ Watch|r, or right-click it in any list." or "")
  end
  for _, b in ipairs(f.filters) do b:SetShown(q == "" and (mode == "flips" or mode == "craft")); b.refresh() end
  for _, b in ipairs(f.sorts) do
    b:SetShown(q == "" and mode == "latest"); b:SetSelected(b.mode == (DB.opts.snapSort or "moves"))
  end
  f.snapText:SetShown(q == "" and mode == "latest")
  f.items = items
  f.offset = math.max(0, math.min(f.offset, #items - ROWS))
  for i, r in ipairs(f.rows) do
    local it = items[i + f.offset]
    if it then
      r.key, r.flip, r.craft = it.key, it.flip, it.craft
      r.icon:SetTexture(IconOf(it.key))
      r.name:SetText(QualityHex(it.key) .. NameOf(it.key) .. "|r")
      if it.flip or it.craft then
        r.right:SetText("|cff60ff60+" .. Short((it.flip or it.craft).profit) .. "|r")
      elseif it.snap then
        local sn = it.snap
        if it.sort == "supply" then r.right:SetText((sn.qtyNow or 0) .. " · " .. Short(sn.price))
        else r.right:SetText(Short(sn.price) .. (sn.move and (" " .. Pct(sn.move)) or "")) end
      else
        local sum = Summary(Series(it.key))
        r.right:SetText(Short(sum and sum.last.price) .. (sum and sum.pct and (" " .. Pct(sum.pct)) or ""))
      end
      r.sel:SetShown(it.key == f.key)
      r:Show()
    else
      r.key, r.flip, r.craft = nil, nil, nil
      r:Hide()
    end
  end
end

function UI.Draw()
  if not f then return end
  local g, key = f.g, f.key
  for _, b in ipairs(f.ranges) do b:SetSelected(b.label == DB.opts.range) end
  for _, b in ipairs(g.bars) do b.bar:Hide(); b.tick:Hide() end
  for i = 1, 4 do g.grid[i]:Hide(); g.ylab[i]:Hide() end
  g.med:Hide(); g.medLab:Hide(); g.col:Hide(); g.view = nil; g.hover = nil
  g.x1:SetText(""); g.x2:SetText(""); g.x3:SetText("")
  for i = 1, 5 do f.stats[i]:SetText("-") end
  for i = 1, 6 do f.ins[i]:SetText("") end
  if key then
    local ok, lines = pcall(ns.Market.Insight, key)
    if ok and lines then for i, l in ipairs(lines) do f.ins[i]:SetText(l) end end
  end

  if not key then
    f.iconBtn:Hide(); f.watch:Hide()
    f.name:SetText(""); f.sub:SetText("")
    g.msg:SetText("Pick an item on the left, search for one,\nor hover an item and type |cffffd100/ph|r.")
    g.msg:Show()
    return
  end

  local s = Series(key)
  local sum = Summary(s)
  f.iconBtn:Show(); f.watch:Show()
  f.icon:SetTexture(IconOf(key))
  f.name:SetText(QualityHex(key) .. NameOf(key) .. "|r")
  f.watch.text:SetText(DB.watch[key] and "Watching" or "+ Watch")
  f.watch:SetSelected(DB.watch[key])
  if sum then
    f.sub:SetText(Money(sum.last.price) .. (sum.pct and ("   " .. Pct(sum.pct) .. GREY .. " vs 14-day median|r") or "") .. GREY .. "   " .. Stamp(sum.last) .. "|r")
  else
    f.sub:SetText(GREY .. "No price data yet. Scan the auction house with Auctionator.|r")
  end

  local today = Today()
  local from, to, hmeta
  if DB.opts.range == "48H" then
    local hs
    if tonumber(key) and ns.Extra then hs, hmeta = ns.Extra.Hourly(tonumber(key)) end
    if not (ns.Extra and ns.Extra.Active()) then
      g.msg:SetText("Hourly prices come from the Umbral feed.\nSwitch the data source to Umbral to see them."); g.msg:Show(); return
    end
    if not hmeta or (hmeta.n or 0) == 0 or not hs or #hs == 0 then
      g.msg:SetText("No hourly prices for this item yet.\nThe feed keeps up to 48 hours from its first hourly scan."); g.msg:Show(); return
    end
    s = hs
    from, to = math.max(0, hmeta.n - 48), hmeta.n - 1
  else
    local days
    for _, r in ipairs(RANGES) do if r[1] == DB.opts.range then days = r[2] end end
    from = days and (today - days + 1) or (s[1] and s[1].day or today)
    to = math.max(today, s[#s] and s[#s].day or today)
  end
  local view, prices = {}, {}
  for _, e in ipairs(s) do
    if e.day >= from and e.day <= to then
      view[#view + 1] = e
      if not e.odd then prices[#prices + 1] = e.price end
    end
  end
  if #prices == 0 then for _, e in ipairs(view) do prices[#prices + 1] = e.price end end
  if #view == 0 then
    g.msg:SetText(#s == 0 and "No scans for this item yet." or "No scans in this period. Try a longer range.")
    g.msg:Show()
    return
  end
  g.msg:Hide()

  local sorted = {}
  for i, v in ipairs(prices) do sorted[i] = v end
  local med = Median(sorted) -- sorts in place
  local minP, maxP = sorted[1], sorted[#sorted]
  -- Scale to the bulk of the data so one silly day doesn't flatten the chart.
  local q90 = sorted[math.max(1, math.ceil(#sorted * 0.9))]
  local top = math.min(maxP, math.max(q90 * 1.3, med * 1.6))
  if maxP <= top * 1.15 then top = maxP end
  local axisMax, step = NiceAxis(math.max(top, 1))

  local span = to - from + 1
  local bw = GW / span
  local gap = bw >= 4 and 1 or 0
  local byday = {}
  for k, e in ipairs(view) do
    byday[e.day] = e
    local b = g.bars[k]
    if not b then
      b = { bar = g:CreateTexture(nil, "ARTWORK"), tick = g:CreateTexture(nil, "OVERLAY") }
      g.bars[k] = b
    end
    local x = (e.day - from) * bw + gap
    local w = math.max(1, bw - 2 * gap)
    local clipped = e.price > axisMax
    local h = math.max(1, math.min(e.price, axisMax) / axisMax * GH)
    b.bar:ClearAllPoints(); b.bar:SetPoint("BOTTOMLEFT", x, 0); b.bar:SetSize(w, h)
    if e.odd then b.bar:SetColorTexture(0.55, 0.55, 0.6, 0.6)      -- outlier day, ignored in stats
    elseif clipped then b.bar:SetColorTexture(1, 0.35, 0.2, 0.9)    -- off the chart
    else b.bar:SetColorTexture(1, 0.82, 0, 0.85) end
    b.bar:Show()
    -- Tick: the cheapest buyout when it sat below the day's price; orange when only a few odd units.
    if e.low and e.low < e.price * 0.97 then
      local th = math.max(1, math.min(GH - 2, e.low / axisMax * GH))
      b.tick:ClearAllPoints(); b.tick:SetPoint("BOTTOMLEFT", x, th); b.tick:SetSize(w, 2)
      if e.thin then b.tick:SetColorTexture(1, 0.55, 0.15, 1) else b.tick:SetColorTexture(1, 1, 1, 0.8) end
      b.tick:Show()
    end
  end

  for i = 1, 4 do
    local y = step * i / axisMax * GH
    g.grid[i]:ClearAllPoints()
    g.grid[i]:SetPoint("BOTTOMLEFT", 0, y); g.grid[i]:SetPoint("BOTTOMRIGHT", 0, y); g.grid[i]:Show()
    g.ylab[i]:ClearAllPoints(); g.ylab[i]:SetPoint("RIGHT", g, "BOTTOMLEFT", -6, y)
    g.ylab[i]:SetText(Short(step * i)); g.ylab[i]:Show()
  end
  if med then
    local y = math.min(GH - 1, med / axisMax * GH)
    g.med:ClearAllPoints(); g.med:SetPoint("BOTTOMLEFT", 0, y); g.med:SetPoint("BOTTOMRIGHT", 0, y); g.med:Show()
    g.medLab:ClearAllPoints(); g.medLab:SetPoint("BOTTOMRIGHT", g, "BOTTOMRIGHT", -4, y + 2)
    g.medLab:SetText(Short(med)); g.medLab:Show()
  end

  if hmeta then
    local function hl(i) return date("%H:%M", hmeta.base + i * hmeta.step) end
    g.x1:SetText(hl(from)); g.x2:SetText(span > 2 and hl(from + math.floor(span / 2)) or ""); g.x3:SetText(hl(to))
  else
    g.x1:SetText(DayDate(from, "%d %b"))
    g.x2:SetText(span > 2 and DayDate(from + math.floor(span / 2), "%d %b") or "")
    g.x3:SetText(to == today and "Today" or DayDate(to, "%d %b"))
  end
  g.view = { from = from, span = span, bw = bw, byday = byday, med = med,
    hourly = hmeta and true, hbase = hmeta and hmeta.base, hstep = hmeta and hmeta.step }

  local last = view[#view]
  f.stats[1]:SetText(Money(minP))
  f.stats[2]:SetText(Money(med))
  f.stats[3]:SetText(Money(maxP))
  f.stats[4]:SetText(last.qty and tostring(last.qty) or "-")
  f.stats[5]:SetText(tostring(#view))
end

-- Header: data source, loaded data time and countdown to the next feed update.
local function Countdown(secs)
  if secs >= 3600 then return string.format("%dh %02dm", math.floor(secs / 3600), math.floor(secs % 3600 / 60)) end
  if secs >= 60 then return math.floor(secs / 60) .. "m" end
  return secs .. "s"
end

local function NextData()
  local nxt = tonumber(D.next)
  local scanned = tonumber(D.scanned) or tonumber(D.ts)
  if not nxt and scanned then nxt = scanned + (tonumber(D.every) or 3600) end
  return nxt, scanned
end

function UI.SnapLabel()
  if UseFeed() then
    local _, scanned = NextData()
    return "Umbral " .. When(scanned)
  end
  local t = Auctionator and Auctionator.SavedState and Auctionator.SavedState.TimeOfLastGetAllScan
  return "Auctionator " .. (t and When(t) or ("day " .. (ns.Market.latest or "?")))
end

function UI.UpdateHeader()
  if not f then return end
  f.srcBtn.text:SetText(UseFeed() and "Data: Umbral" or "Data: Auctionator")
  f.srcBtn:SetSelected(UseFeed())
  local nxt = HAS_FEED and NextData()
  if not nxt then
    f.reload.text:SetText("Reload"); f.reload:SetSelected(false)
  else
    local left = nxt - time()
    if left > 0 then
      f.reload.text:SetText("New data " .. Countdown(left)); f.reload:SetSelected(false)
    else
      f.reload.text:SetText("New data · Reload"); f.reload:SetSelected(true)
    end
  end
  if f.reload.hover then UI.ReloadTip(f.reload) end
end

function UI.ReloadTip(self)
  GameTooltip:SetOwner(self, "ANCHOR_BOTTOMLEFT")
  GameTooltip:SetText("Reload for new data", 1, 1, 1)
  if HAS_FEED then
    local nxt, scanned = NextData()
    GameTooltip:AddDoubleLine("Loaded data", "Umbral " .. When(scanned), 0.8, 0.8, 0.8, 1, 1, 1)
    if D.label then GameTooltip:AddDoubleLine("Auction house", D.label, 0.8, 0.8, 0.8, 1, 1, 1) end
    if nxt then
      local left = nxt - time()
      GameTooltip:AddDoubleLine("Next update", date("%H:%M", nxt) .. (left > 0 and (" (in " .. Countdown(left) .. ")") or " (probably here)"),
        0.8, 0.8, 0.8, 1, 1, 1)
    end
    GameTooltip:AddLine("Your homeserver pushes new data to this PC automatically. WoW only reads it when the interface loads, so this reloads the UI.", 0.6, 0.6, 0.6, true)
  else
    GameTooltip:AddLine("Reloads the interface.", 0.6, 0.6, 0.6, true)
  end
  local n = 0
  for _ in pairs(Archive()) do n = n + 1 end
  GameTooltip:AddLine(syncing and "Archiving Auctionator data..." or (n .. " items in your Auctionator archive"), 0.5, 0.5, 0.5)
  GameTooltip:Show()
end

function UI.SourceTip(self)
  GameTooltip:SetOwner(self, "ANCHOR_BOTTOMLEFT")
  GameTooltip:SetText("Price data source", 1, 1, 1)
  GameTooltip:AddLine((UseFeed() and "|cffffd100> |r" or "   ") .. "Umbral Market (preferred)", 1, 1, 1)
  GameTooltip:AddLine("   Every auction on " .. (D.label or "your realm") .. ", refreshed hourly. Price = average of the cheapest 15% of units.", 0.6, 0.6, 0.6, true)
  GameTooltip:AddLine((UseFeed() and "   " or "|cffffd100> |r") .. "Auctionator", 1, 1, 1)
  GameTooltip:AddLine("   Only your own scans. Price = lowest buyout, with one-off cheap listings filtered.", 0.6, 0.6, 0.6, true)
  if not HAS_FEED then GameTooltip:AddLine("No external data is loaded right now.", 1, 0.5, 0.3, true) end
  GameTooltip:AddLine("Click to switch", 0.5, 0.5, 0.5)
  GameTooltip:Show()
end

function UI.Refresh()
  if not (f and f:IsShown()) then return end
  f.tipCheck:SetChecked(DB.opts.tooltip)
  UI.UpdateHeader()
  UI.RefreshList()
  UI.Draw()
end

function UI.Show(key)
  if not DB then return end
  if not f then Build() end
  if key then
    f.key = key
    for i = #DB.recent, 1, -1 do if DB.recent[i] == key then table.remove(DB.recent, i) end end
    table.insert(DB.recent, 1, key)
    while #DB.recent > 30 do DB.recent[#DB.recent] = nil end
  end
  if f:IsShown() then UI.Refresh() else f:Show() end
end

-- Open a link: resolve the right Auctionator key and remember its name.
local function OpenLink(link)
  local key = KeyFor(link)
  if not key then return end
  Learn(key, link)
  UI.Show(key)
end

local function HoveredLink()
  if GameTooltip:IsShown() and GameTooltip.GetItem then
    local _, link = GameTooltip:GetItem()
    return link
  end
end

function PriceHistory_Toggle()
  local link = HoveredLink()
  if link then return OpenLink(link) end
  if f and f:IsShown() then f:Hide() else UI.Show() end
end

BINDING_HEADER_PRICEHISTORY = "Price History"
BINDING_NAME_PRICEHISTORY_TOGGLE = "Toggle window (opens the hovered item)"

-- Shift-clicking an item while the search box has focus opens it.
local function OnInsertLink(link)
  if f and f.search:HasFocus() and type(link) == "string" and link:find("|Hitem:") then
    f.search:SetText(""); f.search:ClearFocus()
    OpenLink(link)
  end
end
if ChatEdit_InsertLink then hooksecurefunc("ChatEdit_InsertLink", OnInsertLink) end
if ChatFrameUtil and ChatFrameUtil.InsertLink then hooksecurefunc(ChatFrameUtil, "InsertLink", OnInsertLink) end

-- Slash command ------------------------------------------------------------
SLASH_PRICEHISTORY1, SLASH_PRICEHISTORY2 = "/ph", "/pricehistory"
SlashCmdList["PRICEHISTORY"] = function(msg)
  msg = strtrim(msg or "")
  local cmd = msg:lower()
  if cmd == "" then
    local link = HoveredLink()
    if link then return OpenLink(link) end
    if f and f:IsShown() then f:Hide() else UI.Show() end
    return
  elseif cmd == "tooltip" then
    DB.opts.tooltip = not DB.opts.tooltip
    Print("tooltip lines " .. (DB.opts.tooltip and "on" or "off"))
    return UI.Refresh()
  elseif cmd == "sync" then
    local started = Sync(function(changed, total)
      Print(string.format("archived %d of %d Auctionator items with new days", changed, total))
    end)
    if not started then Print(AucDB() and "already archiving" or "Auctionator's database isn't loaded") end
    return
  elseif cmd == "source" or cmd == "source external" or cmd == "source auctionator" then
    local want = cmd:match("source (%a+)") or (UseFeed() and "auctionator" or "external")
    if want == "external" and not HAS_FEED then Print("no external data loaded"); return end
    UI.SetSource(want)
    Print("using " .. (UseFeed() and "Umbral Market data" or "your Auctionator scans"))
    return
  elseif cmd == "reload" then
    if C_UI and C_UI.Reload then C_UI.Reload() else ReloadUI() end
    return
  elseif cmd == "craft" then
    UI.Show()
    f.search:SetText(""); DB.opts.list = "craft"
    return UI.Refresh()
  elseif cmd == "latest" then
    UI.Show()
    f.search:SetText(""); DB.opts.list = "latest"
    return UI.Refresh()
  elseif cmd == "dock" then
    DB.opts.dock = not DB.opts.dock
    Print("docking at the auction house " .. (DB.opts.dock and "on" or "off"))
    return
  elseif cmd == "flips" then
    UI.Show()
    f.search:SetText(""); DB.opts.list = "flips"
    return UI.Refresh()
  elseif cmd == "help" then
    Print("/ph opens the window, or the item under your mouse.")
    print("  /ph <name, id or shift-clicked link>   open an item or search")
    print("  /ph flips   buy and repost ideas.  /ph dock   toggle docking at the auction house")
    print("  /ph tooltip   toggle tooltip lines.  /ph sync   archive Auctionator data now")
    print("  /ph latest   latest snapshot.  /ph craft   crafting margins.  /ph source   switch Umbral/Auctionator data.  /ph reload")
    return
  end
  if msg:find("|Hitem:") then return OpenLink(msg) end
  local id = tonumber(msg)
  if id then return UI.Show(tostring(id)) end
  local hits = Search(msg)
  if #hits == 1 then return UI.Show(hits[1]) end
  UI.Show()
  f.search:SetText(msg)
end

-- Auction house -------------------------------------------------------------
-- Dock next to the auction house and follow the item picked in Auctionator.
local function AHFrame() return AuctionFrame or AuctionHouseFrame end

local function Dock()
  local ah = AHFrame()
  if not (DB.opts.dock and ah and ah:IsShown()) then return end
  UI.Show()
  f:ClearAllPoints()
  f:SetPoint("TOPLEFT", ah, "TOPRIGHT", 2, 0)
  UI.docked = true
end

local function Undock()
  if not (UI.docked and f) then return end
  UI.docked = false
  f:Hide()
  f:ClearAllPoints()
  if DB.pos then f:SetPoint(DB.pos[1], UIParent, DB.pos[2], DB.pos[3], DB.pos[4]) else f:SetPoint("CENTER") end
end

local listener = {}
function listener:ReceiveEvent(_, payload)
  pcall(function()
    local link = type(payload) == "table" and payload.itemLink
    if link and f and f:IsShown() then OpenLink(link) end
  end)
end

local hookedEvents
local function HookAuctionatorEvents()
  local A = Auctionator
  if hookedEvents or not (A and A.EventBus) then return end
  local names = {}
  local function add(mod, key)
    if mod and mod.Events and mod.Events[key] then names[#names + 1] = mod.Events[key] end
  end
  add(A.Selling, "BagItemClicked")
  add(A.Buying, "ShowForShopping")
  add(A.Buying, "AuctionFocussed")
  if #names > 0 and pcall(A.EventBus.Register, A.EventBus, listener, names) then hookedEvents = true end
end

-- Events --------------------------------------------------------------------
local function InitDB()
  PriceHistoryDB = PriceHistoryDB or {}
  DB = PriceHistoryDB
  DB.realms = DB.realms or {}
  DB.lastSync = DB.lastSync or {}
  DB.names = DB.names or {}
  DB.links = DB.links or {}
  DB.watch = DB.watch or {}
  DB.recent = DB.recent or {}
  DB.opts = DB.opts or {}
  if DB.opts.tooltip == nil then DB.opts.tooltip = true end
  DB.opts.range = DB.opts.range or "30D"
  DB.opts.list = DB.opts.list or "watch"
  if DB.opts.list == "deals" then DB.opts.list = "flips" end
  DB.opts.floor = DB.opts.floor or 10000      -- ignore items usually worth under 1g
  DB.opts.minProfit = DB.opts.minProfit or 10000
  DB.opts.minLiq = DB.opts.minLiq or 2         -- medium liquidity or better
  if DB.opts.dock == nil then DB.opts.dock = true end
  DB.opts.source = DB.opts.source or "external"
  DB.opts.snapSort = DB.opts.snapSort or "moves"
  if DB.opts.craftMine == nil then DB.opts.craftMine = false end
end

-- v1 recorded prices of hovered items in DB.live; fold them into the archive.
local function MigrateLive()
  if not DB.live then return end
  local arch, today = Archive(true), Today()
  for id, days in pairs(DB.live) do
    local key = tostring(id)
    local m = Decode(arch[key])
    for day, p in pairs(days) do
      local e = m[day]
      if e then e[1] = math.min(e[1], p); e[2] = math.max(e[2], p) else m[day] = { p, p } end
    end
    arch[key] = Encode(m, today)
  end
  DB.live = nil
end

local hookedDB
local function HookAuctionator()
  local adb = Auctionator and Auctionator.Database
  if not adb or hookedDB == adb or type(adb.SetPrice) ~= "function" then return end
  hookedDB = adb
  hooksecurefunc(adb, "SetPrice", function(_, key) cache[key] = nil end)
end

local refreshPending
local ev = CreateFrame("Frame")
ev:RegisterEvent("ADDON_LOADED")
ev:RegisterEvent("PLAYER_LOGIN")
ev:RegisterEvent("AUCTION_HOUSE_CLOSED")
ev:RegisterEvent("AUCTION_HOUSE_SHOW")
ev:RegisterEvent("GET_ITEM_INFO_RECEIVED")
ev:SetScript("OnEvent", function(_, event, arg1)
  if event == "ADDON_LOADED" and arg1 == ADDON then
    InitDB()
    HookTooltips()
  elseif event == "PLAYER_LOGIN" then
    -- Auctionator sets up its database on PLAYER_LOGIN too; give it a moment.
    C_Timer.After(3, function()
      MigrateLive()
      HookAuctionator()
      HookAuctionatorEvents()
      Sync()
    end)
  elseif event == "AUCTION_HOUSE_SHOW" then
    HookAuctionatorEvents()
    C_Timer.After(0.1, Dock)
  elseif event == "AUCTION_HOUSE_CLOSED" then
    Undock()
    wipe(cache)
    if ns.Market then ns.Market.Invalidate() end
    HookAuctionator()
    C_Timer.After(1, function() Sync() end)
  elseif event == "GET_ITEM_INFO_RECEIVED" then
    if f and f:IsShown() and not refreshPending then
      refreshPending = true
      C_Timer.After(0.5, function() refreshPending = false; UI.Refresh() end)
    end
  end
end)
