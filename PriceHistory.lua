-- Price History: long-term auction price history on top of Auctionator.
-- This file is the data core: sources, robust daily prices, names, search, the archive and
-- game events. It has no interface; UI\*.lua builds that and listens through ns.On.
--
-- Data sources, merged per item (min of lows, max of highs per day):
--   1. Auctionator's live price database (Auctionator.Database.db), always current.
--   2. Our own archive (PriceHistoryDB.realms), which keeps days after Auctionator
--      prunes them (Auctionator keeps 21 days by default).
--   3. The shipped seed snapshot in Data.lua.

local ADDON, ns = ...

-- Event bus between the data core and the interface. Listeners never raise into the caller.
local listeners = {}
function ns.On(event, fn)
  listeners[event] = listeners[event] or {}
  table.insert(listeners[event], fn)
end
local function Fire(event, ...)
  for _, fn in ipairs(listeners[event] or {}) do
    local ok, err = pcall(fn, ...)
    if not ok and geterrorhandler then geterrorhandler()(err) end
  end
end
ns.Fire = Fire
local D = PriceHistory_Data or { base = 0, n = 0, d = {}, names = {} }
PriceHistory_Data = nil
-- Credit line from the price feed (Umbral Market requires it wherever its prices show).
local CREDIT = type(D.src) == "string" and D.src or nil

-- Auctionator numbers days from local midnight on 2020-01-01; match it exactly.
local DAY0 = time({ year = 2020, month = 1, day = 1, hour = 0 })
local KEEP_DAILY = 120 -- archive keeps daily points this long, then weekly
local CACHE_SECS = 30
local Y = "|cffffd100"
local GREY = "|cff888888"

local DB -- PriceHistoryDB once loaded
local cache = {}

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
-- "external": the feed app's Umbral Market data in Data.lua, with Auctionator filling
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
-- "today 21:25" alone, for places that don't name the source.
function ns.DataWhen(e) return e and When(DataTime(e), e.day) or "" end

-- Switch the data source: "external" (Umbral feed) or "auctionator". Returns false without a feed.
local function SetSource(src)
  if src == "external" and not HAS_FEED then return false end
  DB.opts.source = src
  wipe(cache)
  if ns.Market then ns.Market.Invalidate() end
  Fire("SOURCE_CHANGED", src)
  return true
end

-- Feed timing: when the next scan should reach this PC, and when the loaded one was taken.
local function NextData()
  local nxt = tonumber(D.next)
  local scanned = tonumber(D.scanned) or tonumber(D.ts)
  if not nxt and scanned then nxt = scanned + (tonumber(D.every) or 3600) end
  return nxt, scanned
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
  if q:match("^%d+$") and #q <= 9 then out[1] = tostring(tonumber(q)) end -- an item ID: digits only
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
      Fire("ARCHIVE_SYNCED", changed, #keys)
    end
  end)
  return true
end

local function ArchiveCount()
  local n = 0
  for _ in pairs(Archive()) do n = n + 1 end
  return n
end

-- Shared with Market.lua and the interface ------------------------------------
ns.DAY0, ns.Today, ns.Series, ns.Summary, ns.Median = DAY0, Today, Series, Summary, Median
ns.Money, ns.Short, ns.Pct, ns.AucDB, ns.KeyID = Money, Short, Pct, AucDB, KeyID
ns.SeedNames = D.names
ns.Data = D
ns.GetDB = function() return DB end
ns.CREDIT, ns.HAS_FEED, ns.KEEP_DAILY = CREDIT, HAS_FEED, KEEP_DAILY
ns.Print, ns.DayDate, ns.When, ns.DataTime, ns.NextData = Print, DayDate, When, DataTime, NextData
ns.NameOf, ns.Learn, ns.QualityHex, ns.IconOf, ns.LinkOf = NameOf, Learn, QualityHex, IconOf, LinkOf
ns.Search, ns.KeyFor, ns.SetSource, ns.Sync, ns.ArchiveCount = Search, KeyFor, SetSource, Sync, ArchiveCount
ns.IsSyncing = function() return syncing and true or false end
ns.ClearCache = function() wipe(cache) end
ns.RealmKey = RealmKey

-- Auctionator item selection ------------------------------------------------
-- Selling, Buying and Shopping views fire the picked item's link; the interface decides what to do.
local listener = {}
function listener:ReceiveEvent(_, payload)
  pcall(function()
    local link = type(payload) == "table" and payload.itemLink
    if link then ns.Fire("AUCTIONATOR_ITEM", link) end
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

-- Saved variables ------------------------------------------------------------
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
  local o = DB.opts
  if o.tooltip == nil then o.tooltip = true end
  o.range = o.range or "30D"
  o.list = o.list or "watch"
  if o.list == "deals" then o.list = "flips" end
  if o.list == "latest" then o.list = "market" end
  o.floor = o.floor or 10000      -- ignore items usually worth under 1g
  o.minProfit = o.minProfit or 10000
  o.minLiq = o.minLiq or 2         -- medium liquidity or better
  if o.dock == nil then o.dock = true end
  o.source = o.source or "external"
  o.houses = o.houses or {}        -- other factions' auction houses shown, by faction; none by default
  o.snapSort = o.snapSort or "moves"
  if o.craftMine == nil then o.craftMine = false end
  -- Interface (5.0)
  if o.ahTab == nil then o.ahTab = true end       -- "Price History" tab inside the auction house
  if o.follow == nil then o.follow = true end     -- follow the item picked in Auctionator
  if o.showVolume == nil then o.showVolume = true end
  if o.showHouses == nil then o.showHouses = true end
  o.chart = o.chart or "line"
  o.scale = o.scale or 1
  o.flipKind = o.flipKind or "all"
  o.craftProf = o.craftProf or "all"
  -- Crafting and enchants (5.8)
  o.craftShow = o.craftShow or "profit"   -- Crafting list: "profit", "craft" (cheaper to craft) or "buy"
  if o.enchantMine == nil then o.enchantMine = false end
  o.enchantSlot = o.enchantSlot or "all"
  o.enchantSort = o.enchantSort or "slot"
  o.enchantFee = o.enchantFee or 0.1     -- added to the reagents in the price to charge for an enchant
  o.detailTab = o.detailTab or "overview"
  o.minimap = o.minimap or { angle = 200 }
  -- answer "!ph <item>" from guild chat: "whisper", "guild" or "off" (5.5 stored true or false)
  if o.guildReply == nil or o.guildReply == true then o.guildReply = "whisper" end
  if o.guildReply == false then o.guildReply = "off" end
  if o.whisperReply == nil then o.whisperReply = true end -- answer "!ph <item>" whispered to you
  if o.sayReply == nil then o.sayReply = true end         -- answer "!ph <item>" in /say, by whisper
  DB.pos = DB.pos -- { point, relPoint, x, y } of the standalone window
  DB.size = DB.size -- { w, h }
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

-- Events ----------------------------------------------------------------------
-- The interface (UI\*.lua) listens with ns.On:
--   READY            saved variables are loaded (ADDON_LOADED)
--   LOGIN            Auctionator is set up, a few seconds after login
--   SOURCE_CHANGED   the data source toggle changed
--   ARCHIVE_SYNCED   (changed, total) the Auctionator archive pass finished
--   AH_SHOW, AH_CLOSED
--   AUCTIONATOR_ITEM (link) an item was picked in Auctionator
--   ITEM_INFO        item data arrived from the server (bursty; throttle it)
local ev = CreateFrame("Frame")
ev:RegisterEvent("ADDON_LOADED")
ev:RegisterEvent("PLAYER_LOGIN")
ev:RegisterEvent("AUCTION_HOUSE_CLOSED")
ev:RegisterEvent("AUCTION_HOUSE_SHOW")
ev:RegisterEvent("GET_ITEM_INFO_RECEIVED")
ev:SetScript("OnEvent", function(_, event, arg1)
  if event == "ADDON_LOADED" and arg1 == ADDON then
    InitDB()
    Fire("READY")
  elseif event == "PLAYER_LOGIN" then
    -- Auctionator sets up its database on PLAYER_LOGIN too; give it a moment.
    C_Timer.After(3, function()
      MigrateLive()
      HookAuctionator()
      HookAuctionatorEvents()
      Sync()
      Fire("LOGIN")
    end)
  elseif event == "AUCTION_HOUSE_SHOW" then
    HookAuctionatorEvents()
    Fire("AH_SHOW")
  elseif event == "AUCTION_HOUSE_CLOSED" then
    wipe(cache)
    if ns.Market then ns.Market.Invalidate() end
    HookAuctionator()
    Fire("AH_CLOSED")
    C_Timer.After(1, function() Sync() end)
  elseif event == "GET_ITEM_INFO_RECEIVED" then
    Fire("ITEM_INFO", arg1)
  end
end)
