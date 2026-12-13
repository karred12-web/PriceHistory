-- Guild chat price replies: a guild member types "!ph <item>" (a name, an item ID or a
-- shift-clicked link) and Price History answers with the item's price, its usual price, supply
-- and when the data was scanned, by whisper or in guild chat (Settings > Guild chat).
--
-- Several guild members may run the addon, and whispers can't be seen by the others, so the
-- copies agree over hidden addon messages (prefix "PriceHistory") on who answers:
--   * Every copy that will answer sends a claim for the request, "C:0:<request id>", waits
--     G.WAIT seconds for the others' claims, and the claimant whose "Name-Realm" sorts first
--     answers.
--   * The asker's own copy answers at once (in the chat frame, or in guild chat) and sends
--     "C:1:<request id>", which makes every other copy stand down.
-- The request id is a hash of the asker and the request text, the same on every copy.

local ADDON, ns = ...
local UI = ns.UI

local G = {}
UI.Guild = G

G.PREFIX = "[PH] "
G.COMM = "PriceHistory" -- addon message prefix for claims
G.MAX = 255            -- the longest chat message the server takes
G.WAIT = 1.5           -- seconds to collect claims before the winner answers
G.ITEM_COOLDOWN = 20   -- seconds before one member's same request is answered again
G.ASKER_COOLDOWN = 3   -- seconds between answers to one guild member

local seen, lastAsker, claims = {}, {}, {}

local function Realm()
  local r = GetNormalizedRealmName and GetNormalizedRealmName()
  if not r and GetRealmName then r = (GetRealmName() or ""):gsub("[%s%-]", "") end
  return r or ""
end

-- "Name" and "Name-Realm" are the same guild member: always compare "Name-Realm".
local function Full(name)
  if type(name) ~= "string" or name == "" then return nil end
  if name:find("-", 1, true) then return name end
  return name .. "-" .. Realm()
end
local function Me() return Full(UnitName and UnitName("player")) end
G.Full, G.Me = Full, Me

-- Where answers go: "whisper", "guild" or "off".
function G.Mode()
  local v = UI.Opt("guildReply")
  if v == true or v == "whisper" then return "whisper" end
  if v == "guild" then return "guild" end
  return "off"
end

-- The same short id on every copy for one member's request.
function G.ReqID(asker, q)
  local h = 5381
  local str = tostring(asker) .. "\n" .. strtrim(q or ""):lower()
  for i = 1, #str do h = (h * 33 + str:byte(i)) % 4294967296 end
  return string.format("%08x", h)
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
local function Send(msg, chan, target)
  local send = ChatSender()
  if not send then
    if not warned then warned = true; ns.Print("can't answer !ph: this client has no way for addons to send chat") end
    return false
  end
  if G.Locked() then return false end
  send(msg, chan, nil, target)
  return true
end

-- Tell the other copies we'll answer this request. False when addon messages can't be sent,
-- so we can't agree with the others and stay quiet instead of answering twice.
local function Claim(id, asker)
  local C = C_ChatInfo
  if not (C and C.SendAddonMessage) then return false end
  local f = C.AreOutgoingAddonChatMessagesRestricted
  if f then
    local ok, v = pcall(f)
    if ok and not Secret(v) and v == true then return false end
  end
  C.SendAddonMessage(G.COMM, "C:" .. (asker and "1" or "0") .. ":" .. id, "GUILD")
  return true
end

local function Claims(id)
  local now = GetTime()
  for k, c in pairs(claims) do if now - c.t > 30 then claims[k] = nil end end
  local c = claims[id]
  if not c then c = { t = now, names = {} }; claims[id] = c end
  return c
end

-- The claimant that answers: the asker's own copy, else the first "Name-Realm".
function G.Winner(c)
  if c.asker then return nil end
  local best
  for name in pairs(c.names) do if not best or name < best then best = name end end
  return best
end

local function Deliver(reply, asker, own)
  if G.Mode() == "guild" then return Send(reply, "GUILD") end
  if own then -- our own question: show the answer here instead of whispering ourselves
    local f = DEFAULT_CHAT_FRAME
    if f and f.AddMessage then f:AddMessage(reply) else print(reply) end
    return true
  end
  return Send(reply, "WHISPER", asker)
end

-- A guild chat line: answer "!ph <item>" if this copy wins the claim.
function G.OnGuildMessage(msg, author)
  if Secret(msg) or Secret(author) or type(msg) ~= "string" then return end
  if G.Mode() == "off" or G.Locked() then return end
  local q = msg:match("^%s*![Pp][Hh]%s+(.+)$")
  local asker, me = Full(author), Me()
  if not (q and asker) then return end
  local id, now = G.ReqID(asker, q), GetTime()
  if seen[id] and now - seen[id] < G.ITEM_COOLDOWN then return end
  if lastAsker[asker] and now - lastAsker[asker] < G.ASKER_COOLDOWN then return end
  seen[id], lastAsker[asker] = now, now
  local reply = G.Answer(q)
  if not reply then return end
  if asker == me then
    Claim(id, true)
    Deliver(reply, asker, true)
    return
  end
  local c = Claims(id)
  if c.asker then return end
  if not Claim(id, false) then return end
  c.names[me] = true
  C_Timer.After(G.WAIT, function()
    if G.Winner(c) == me then Deliver(reply, asker, false) end
    if claims[id] == c then claims[id] = nil end
  end)
end

-- Another copy's claim.
function G.OnAddonMessage(prefix, text, _, sender)
  if prefix ~= G.COMM or Secret(text) or Secret(sender) or type(text) ~= "string" then return end
  local flag, id = text:match("^C:([01]):(%x+)$")
  local who = Full(sender)
  if not id or not who or who == Me() then return end
  local c = Claims(id)
  if flag == "1" then c.asker = true else c.names[who] = true end
end

-- Forget cooldowns and claims (the headless test asks the same items again).
function G.Reset() wipe(seen); wipe(lastAsker); wipe(claims) end

if C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix then C_ChatInfo.RegisterAddonMessagePrefix(G.COMM) end
local ev = CreateFrame("Frame")
ev:RegisterEvent("CHAT_MSG_GUILD")
ev:RegisterEvent("CHAT_MSG_ADDON")
ev:SetScript("OnEvent", function(_, event, ...)
  local ok, err = pcall(event == "CHAT_MSG_ADDON" and G.OnAddonMessage or G.OnGuildMessage, ...)
  if not ok then geterrorhandler()(err) end
end)

G.MODES = { { value = "whisper", text = "By whisper" }, { value = "guild", text = "In guild chat" }, { value = "off", text = "Off" } }
UI.RegisterSetting({ section = "Guild chat", sectionOrder = 35, kind = "choice", order = 10, label = "Answer !ph <item>", width = 150,
  tip = "When a guild member types !ph and an item name, ID or link, answer with its price, usual price, supply and when it was scanned: by whisper to them, or in guild chat. Your own questions are answered in your chat window (by whisper) or in guild chat. If several members run Price History, only one answers.",
  choices = function() return G.MODES, G.Mode() end,
  set = function(v) UI.SetOpt("guildReply", v) end })
