-- Guild chat price replies: a guild member types "!ph <item>" (a name, an item ID or a
-- shift-clicked link) and Price History answers in guild chat with the item's price, its usual
-- price, supply and when the data was scanned.
--
-- Several guild members may run the addon. The asker's own client answers at once; everyone
-- else waits a moment and stays quiet if another "[PH]" answer shows up first.

local ADDON, ns = ...
local UI = ns.UI

local G = {}
UI.Guild = G

G.PREFIX = "[PH] "
G.MAX = 255            -- the longest chat message the server takes
G.ITEM_COOLDOWN = 20   -- seconds before the same item is answered again
G.ASKER_COOLDOWN = 3   -- seconds between answers to one guild member

local lastItem, lastAsker, pending = {}, {}, {}

local function Me()
  local n = UnitName and UnitName("player")
  return n
end

-- "Name-Realm" and "Name" are the same guild member.
local function Short(name)
  if not name then return nil end
  if Ambiguate then return Ambiguate(name, "none") end
  return (name:gsub("%-.*$", ""))
end

local function Age(secs)
  if secs < 90 then return "just now" end
  if secs < 3600 then return math.floor(secs / 60 + 0.5) .. "m ago" end
  if secs < 86400 * 2 then return math.floor(secs / 3600 + 0.5) .. "h ago" end
  return math.floor(secs / 86400 + 0.5) .. "d ago"
end

-- When the price was taken, as an absolute time with its age: "13 Dec 21:25 (40m ago)".
-- Only the day is known for Auctionator days without a full scan that day.
function G.Timestamp(e)
  local t = ns.DataTime(e)
  if t then return date("%d %b %H:%M", t) .. " (" .. Age(math.max(0, time() - t)) .. ")" end
  local days = ns.Today() - e.day
  return ns.DayDate(e.day, "%d %b") .. (days > 0 and (" (" .. days .. "d ago)") or "")
end

-- The item a request names: a link, an item ID or a name (an exact name first, then the first
-- match with prices). Returns key, link.
function G.Resolve(q)
  -- A whole link, with either colour format: "|cffffffff|H..." or the newer "|cnIQ1:|H...".
  -- A reply only ever echoes a whole link; a partial one could get the message refused.
  local link = q:match("|c[^|]*|Hitem:.-|h%[.-%]|h|r")
  local part = link or q:match("|Hitem:.-|h%[.-%]|h")
  if part then
    local key = ns.KeyFor(part)
    if key then ns.Learn(key, link or part) end
    return key, link
  end
  local id = tonumber(q)
  if id then return tostring(id) end
  local lq = q:lower()
  local hits = ns.Search(q)
  for _, k in ipairs(hits) do
    if ns.NameOf(k):lower() == lq then return k end
  end
  for i = 1, math.min(#hits, 25) do
    if #ns.Series(hits[i]) > 0 then return hits[i] end
  end
  return hits[1]
end

-- The reply text for a request, or nil when the request names nothing.
function G.Answer(q)
  q = strtrim(q or "")
  if q == "" then return nil end
  local key, link = G.Resolve(q)
  if not key then return G.PREFIX .. "no item called \"" .. q:sub(1, 60) .. "\"" end
  local item = link or ns.LinkOf(key) or ("[" .. ns.NameOf(key) .. "]")
  local sum = ns.Summary(ns.Series(key))
  if not sum then return G.PREFIX .. item .. ": no price data yet", key end
  local last = sum.last
  -- Price now, against the usual (14-day median) price.
  local now = ns.Short(last.price)
  if sum.med then
    now = now .. " (usual " .. ns.Short(sum.med)
      .. (sum.pct and math.abs(sum.pct) >= 0.03 and string.format(", %+.0f%%", sum.pct * 100) or "") .. ")"
  end
  local parts = { item .. " " .. now }
  local optional = {}
  if last.odd then optional[#optional + 1] = "latest looks like a one-off"
  elseif last.thin and last.low then optional[#optional + 1] = "a few at " .. ns.Short(last.low) end
  local E = ns.Extra
  local t = E and E.TSM(ns.KeyID(key))
  local supply = {}
  if last.qty then supply[#supply + 1] = last.qty .. " listed" end
  if t then supply[#supply + 1] = "~" .. ns.Market.Count(t.sold) .. " sold/day" end
  if #supply > 0 then optional[#optional + 1] = table.concat(supply, ", ") end
  local umbral = last.src == "feed" or t ~= nil
  local tail = "as of " .. G.Timestamp(last) .. (umbral and " · Data by Umbral Market" or " · Auctionator scans")
  -- The timestamp and credit always go out; drop optional parts that don't fit.
  local msg = G.PREFIX .. table.concat(parts, " · ")
  for _, p in ipairs(optional) do
    if #msg + #p + #tail + 6 <= G.MAX then msg = msg .. " · " .. p end
  end
  return msg .. " · " .. tail, key
end

-- Modern clients (Forever's included) send chat with C_ChatInfo.SendChatMessage and have no
-- global SendChatMessage; older clients have only the global.
local function ChatSender()
  return (C_ChatInfo and C_ChatInfo.SendChatMessage) or SendChatMessage
end

-- Addons can't send chat during chat lockdown (boss encounters and other restricted moments).
function G.Locked()
  local f = C_ChatInfo and C_ChatInfo.InChatMessagingLockdown
  return f and f() and true or false
end

-- Chat text and senders can arrive as secret values that addons can't read.
local function Secret(v) return issecretvalue and issecretvalue(v) and true or false end

local warned
local function Send(msg)
  local send = ChatSender()
  if not send then
    if not warned then warned = true; ns.Print("can't answer !ph: this client has no way for addons to send chat") end
    return false
  end
  if G.Locked() then return false end
  send(msg, "GUILD")
  return true
end

-- A guild chat line: answer "!ph <item>", and stand down when someone else answered first.
function G.OnGuildMessage(msg, author)
  if Secret(msg) or Secret(author) or type(msg) ~= "string" then return end
  local who, me = Short(author), Me()
  if msg:sub(1, #G.PREFIX) == G.PREFIX then
    -- Another member answered: drop our pending answer for the same item.
    if who ~= me then
      for k, p in pairs(pending) do
        if msg:find(p.match, 1, true) then p.cancelled = true; pending[k] = nil end
      end
    end
    return
  end
  if not UI.Opt("guildReply") or G.Locked() then return end
  local q = msg:match("^%s*![Pp][Hh]%s+(.+)$")
  if not q then return end
  local reply, key = G.Answer(q)
  if not reply then return end
  local now = GetTime()
  local id = key or q:lower()
  if lastItem[id] and now - lastItem[id] < G.ITEM_COOLDOWN then return end
  if who and lastAsker[who] and now - lastAsker[who] < G.ASKER_COOLDOWN then return end
  if pending[id] then return end
  local p = { match = key and ("[" .. ns.NameOf(key) .. "]") or ("\"" .. q:sub(1, 60) .. "\"") }
  pending[id] = p
  local function Go()
    if p.cancelled then return end
    pending[id] = nil
    if Send(reply) then lastItem[id], lastAsker[who or ""] = GetTime(), GetTime() end
  end
  if who == me then Go()
  else C_Timer.After(1 + math.random() * 2, Go) end
end

-- Forget cooldowns (the headless test asks the same items again).
function G.Reset() wipe(lastItem); wipe(lastAsker); wipe(pending) end

local ev = CreateFrame("Frame")
ev:RegisterEvent("CHAT_MSG_GUILD")
ev:SetScript("OnEvent", function(_, _, msg, author)
  local ok, err = pcall(G.OnGuildMessage, msg, author)
  if not ok then geterrorhandler()(err) end
end)

UI.RegisterSetting({ section = "Guild chat", sectionOrder = 35, kind = "toggle", order = 10,
  label = "Answer !ph <item> in guild chat with prices",
  tip = "When a guild member types !ph and an item name, ID or link, reply in guild chat with its price, usual price, supply and when it was scanned. If several members run Price History, only one answers.",
  get = function() return UI.Opt("guildReply") end, set = function(v) UI.SetOpt("guildReply", v) end })
