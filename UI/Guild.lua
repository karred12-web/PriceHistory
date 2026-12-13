-- !ph price checks: someone types "!ph <item>" (a name, an item ID or a shift-clicked link) and
-- Price History answers with the item's price, its usual price, supply and when the data was
-- scanned (Settings > Price checks):
--   guild chat   answered by whisper or in guild chat (G.Mode), or not at all
--   a whisper    answered by whisper
--   /say         answered by whisper (addons can't speak in /say outside instances)
-- Your own questions are answered in your chat window (or in guild chat, in guild mode).
--
-- Guild chat and /say reach several copies, and whispers can't be seen by the others, so the
-- copies agree over hidden addon messages to the guild (prefix "PriceHistory") on who answers.
-- Players outside your guild don't see the claims, so a nearby one might answer a /say too:
--   * Every copy that will answer sends a claim for the request, "C:0:<request id>", waits
--     G.WAIT seconds for the others' claims, and the claimant whose name sorts first answers.
--   * The asker's own copy answers at once (in the chat frame, or in guild chat) and sends
--     "C:1:<request id>", which makes every other copy stand down. Only a "C:1" from the asker
--     counts, so nobody else can silence the answer to someone's question.
--   * A copy whose claim can't be sent answers anyway after a short random wait, and in guild
--     chat mode stays quiet if another "[PH]" answer for the item shows up first.
-- The request id is a hash of the asker and the request text, the same on every copy.
--
-- Names: WoW Forever's names are "First Surname" with no realm (UnitName("player") returns the
-- first name and the surname there); other clients use "Name-Realm". Senders are used exactly as
-- the game gives them, for whisper targets, ids and claims; a realm is never added.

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
G.BUDGET = 10          -- at most this many answers sent to chat
G.BUDGET_SECS = 60     -- per this many seconds, however many people ask

local seen, lastAsker, claims, sentAt = {}, {}, {}, {}

-- Chat text and senders can arrive as secret values that addons can't read (on Forever, guild
-- senders do during fights).
local function Secret(v) return issecretvalue and issecretvalue(v) and true or false end

local function Sep()
  local c = Constants and Constants.CharacterNameSeparatorConsts
  local s = c and c.CHARACTERNAME_SURNAME_SEPARATOR
  return (type(s) == "string" and s ~= "") and s or " "
end

-- Every form our own name can arrive in as a chat sender.
function G.MyNames()
  local t = {}
  local first, second = UnitName("player")
  if Secret(first) or type(first) ~= "string" or first == "" then return t end
  if not Secret(second) and type(second) == "string" and second ~= "" then
    t[first .. Sep() .. second] = true -- Forever: first name and surname
  else
    t[first] = true
  end
  local realm = GetNormalizedRealmName and GetNormalizedRealmName()
  if not Secret(realm) and type(realm) == "string" and realm ~= "" then
    for n in pairs(t) do t[n .. "-" .. realm] = true end
  end
  return t
end
function G.IsMe(name) return type(name) == "string" and G.MyNames()[name] == true end

-- One player under two spellings: "First Surname" and "First Surname-Realm" (some events add the
-- realm, others don't). Names can't contain "-", so what's before it is the name.
function G.SameName(a, b)
  if a == b then return true end
  if type(a) ~= "string" or type(b) ~= "string" then return false end
  local na, nb = a:match("^[^-]+"), b:match("^[^-]+")
  return na == nb and (na == a or nb == b)
end

-- Our name as the other copies see it in our claims: learned from the echo of our own claim,
-- a best guess until then.
local wireMe
function G.WireName()
  if wireMe then return wireMe end
  local first, second = UnitName("player")
  if Secret(first) or type(first) ~= "string" or first == "" then return "?" end
  if not Secret(second) and type(second) == "string" and second ~= "" then return first .. Sep() .. second end
  local realm = GetNormalizedRealmName and GetNormalizedRealmName()
  return (type(realm) == "string" and realm ~= "") and (first .. "-" .. realm) or first
end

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
-- match with prices). Returns key, link. own: our own request; only then is the link's name
-- learnt. Someone else's link is only echoed when its name is the one we know for the item, so a
-- crafted link can't rename items here or put its text in our replies.
function G.Resolve(q, own)
  -- A whole link, with either colour format: "|cffffffff|H..." or the newer "|cnIQ1:|H...".
  -- A reply only ever echoes a whole link; a partial one could get the message refused.
  local link = q:match("|c[^|]*|Hitem:.-|h%[.-%]|h|r")
  local part = link or q:match("|Hitem:.-|h%[.-%]|h")
  if part then
    local key = ns.KeyFor(part)
    if key and own then ns.Learn(key, link or part) end
    if link and not own and not (key and link:match("|h%[(.-)%]|h") == ns.NameOf(key)) then link = nil end
    return key, link
  end
  -- An item ID is digits only ("inf", "1e5" or "0x10" are names to search for).
  if q:match("^%d+$") and #q <= 9 then return tostring(tonumber(q)) end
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

-- The reply text for a request, or nil when the request names nothing. own: our own request.
-- The request text is never repeated: in guild mode that would let anyone post through us.
G.NO_ITEM = "no item matches that name, ID or link"
function G.Answer(q, own)
  q = strtrim(q or "")
  if q == "" then return nil end
  local key, link = G.Resolve(q, own)
  if not key then return G.PREFIX .. G.NO_ITEM end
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
  -- No Umbral credit in chat answers (the owner's call; AGENTS.md, Invariants). Prices from your
  -- own scans say so.
  local tail = "as of " .. G.Timestamp(last) .. (last.src == "feed" and "" or " · Auctionator scans")
  -- The timestamp always goes out; drop optional parts that don't fit.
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

-- Answers sent in the last G.BUDGET_SECS seconds, oldest first: a cap on how much chat others can
-- make us send, however many names they ask from.
local function OverBudget(now)
  while sentAt[1] and now - sentAt[1] >= G.BUDGET_SECS do table.remove(sentAt, 1) end
  return #sentAt >= G.BUDGET
end

local warned, budgetWarned
local function Send(msg, chan, target)
  local send = ChatSender()
  if not send then
    if not warned then warned = true; ns.Print("can't answer !ph: this client has no way for addons to send chat") end
    return false
  end
  if G.Locked() then return false end
  local now = GetTime()
  if OverBudget(now) then
    if not budgetWarned or now - budgetWarned >= G.BUDGET_SECS then
      budgetWarned = now
      ns.Print(string.format("!ph: more than %d price checks in %d seconds; the rest go unanswered for now", G.BUDGET, G.BUDGET_SECS))
    end
    return false
  end
  sentAt[#sentAt + 1] = now
  send(msg, chan, nil, target)
  return true
end

-- Tell the other copies we'll answer this request. True when the claim went out. Forever sets
-- AreOutgoingAddonChatMessagesRestricted while guild addon messages still work, so the claim is
-- tried and its result read rather than the flag.
local function Claim(id, asker)
  local C = C_ChatInfo
  if not (C and C.SendAddonMessage) then return false end
  if IsInGuild and not IsInGuild() then return false end
  local ok, res = pcall(C.SendAddonMessage, G.COMM, "C:" .. (asker and "1" or "0") .. ":" .. id, "GUILD")
  if not ok then return false end
  -- Modern clients return a result code (0 is sent); older ones return nothing, or true/false.
  return Secret(res) or res == nil or res == true or res == 0
end

local function Claims(id)
  local now = GetTime()
  for k, c in pairs(claims) do if now - c.t > 30 then claims[k] = nil end end
  local c = claims[id]
  if not c then c = { t = now, names = {}, askers = {} }; claims[id] = c end
  return c
end

-- Whether the asker's own copy said it answered ("C:1" from the asker; from anyone else it's ignored).
local function AskerAnswered(c)
  if not c.author then return false end
  for name in pairs(c.askers) do if G.SameName(name, c.author) then return true end end
  return false
end

-- The claimant that answers: the asker's own copy, else the first "Name-Realm".
function G.Winner(c)
  if c.cancelled or AskerAnswered(c) then return nil end
  local best
  for name in pairs(c.names) do if not best or name < best then best = name end end
  return best
end

-- chan: "GUILD" or "WHISPER" (own questions shown here instead of whispering ourselves).
local function Deliver(reply, asker, own, chan)
  if chan == "GUILD" then return Send(reply, "GUILD") end
  if own then -- our own question: show the answer here instead of whispering ourselves
    local f = DEFAULT_CHAT_FRAME
    if f and f.AddMessage then f:AddMessage(reply) else print(reply) end
    return true
  end
  return Send(reply, "WHISPER", asker)
end

-- A "!ph <item>" line. source: "guild", "say" or "whisper". Guild and /say lines reach other
-- copies, so this copy answers only if it wins the claim; a whisper came to us alone.
function G.OnRequest(source, msg, author)
  if Secret(msg) or Secret(author) or type(msg) ~= "string" or type(author) ~= "string" or author == "" then return end
  local own = G.IsMe(author)
  if source == "guild" and msg:sub(1, #G.PREFIX) == G.PREFIX then
    -- Someone else's copy answered in guild chat: drop our pending answer for that item.
    if not own then
      for _, c in pairs(claims) do
        if c.match and msg:find(c.match, 1, true) then c.cancelled = true end
      end
    end
    return
  end
  local chan
  if source == "guild" then
    local mode = G.Mode()
    if mode == "off" then return end
    chan = mode == "guild" and "GUILD" or "WHISPER"
  elseif source == "say" then
    if not UI.Opt("sayReply") then return end
    chan = "WHISPER"
  elseif source == "whisper" then
    if not UI.Opt("whisperReply") then return end
    chan = "WHISPER"
  else
    return
  end
  if G.Locked() then return end
  local q = msg:match("^%s*![Pp][Hh]%s+(.+)$")
  if not q then return end
  local id, now = G.ReqID(author, q), GetTime()
  -- Forget cooldowns that have run out, so the tables don't grow with every name that asks.
  for k, t in pairs(seen) do if now - t >= G.ITEM_COOLDOWN then seen[k] = nil end end
  for k, t in pairs(lastAsker) do if now - t >= G.ASKER_COOLDOWN then lastAsker[k] = nil end end
  if seen[id] and now - seen[id] < G.ITEM_COOLDOWN then return end
  if lastAsker[author] and now - lastAsker[author] < G.ASKER_COOLDOWN then return end
  seen[id], lastAsker[author] = now, now
  local reply, key = G.Answer(q, own)
  if not reply then return end
  if source == "whisper" then return Deliver(reply, author, own, chan) end
  if own then
    Claim(id, true)
    Deliver(reply, author, true, chan)
    return
  end
  local c = Claims(id)
  c.author = author
  if AskerAnswered(c) then return end
  -- What another copy's guild answer to this request contains ("no item" also matches older
  -- copies, which quoted the request).
  c.match = key and ("[" .. ns.NameOf(key) .. "]") or (G.PREFIX .. "no item")
  local wait = G.WAIT
  if Claim(id, false) then
    c.me = G.WireName()
    c.names[c.me] = true
  else
    -- No claim could go out: answer anyway, after a random wait so copies rarely collide.
    c.alone = true
    wait = 0.5 + math.random() * 2
  end
  C_Timer.After(wait, function()
    if c.alone then
      if not (c.cancelled or AskerAnswered(c)) then Deliver(reply, author, false, chan) end
    elseif G.Winner(c) == c.me then
      Deliver(reply, author, false, chan)
    end
    if claims[id] == c then claims[id] = nil end
  end)
end
function G.OnGuildMessage(msg, author) return G.OnRequest("guild", msg, author) end

-- A claim: another copy's, or the echo of our own (which shows how others see our name).
function G.OnAddonMessage(prefix, text, _, sender)
  if prefix ~= G.COMM or Secret(text) or Secret(sender) or type(text) ~= "string" then return end
  local flag, id = text:match("^C:([01]):(%x+)$")
  if not id or type(sender) ~= "string" or sender == "" then return end
  local c = Claims(id)
  if G.IsMe(sender) then
    wireMe = sender
    if flag == "0" and c.me and c.me ~= sender then c.names[c.me] = nil; c.names[sender] = true; c.me = sender end
    return
  end
  if flag == "1" then c.askers[sender] = true else c.names[sender] = true end
end

-- What the price checks can do right now, for /ph guild status.
function G.Status()
  local C = C_ChatInfo
  local function flag(f) if not f then return "n/a" end local ok, v = pcall(f); if not ok or Secret(v) then return "?" end return v and "yes" or "no" end
  local names = {}
  for n in pairs(G.MyNames()) do names[#names + 1] = n end
  table.sort(names)
  return {
    "guild chat: " .. G.Mode() .. ", whispers: " .. (UI.Opt("whisperReply") and "on" or "off") .. ", /say: " .. (UI.Opt("sayReply") and "on" or "off"),
    "your name as a sender: " .. table.concat(names, " or ") .. "; in claims: " .. tostring(G.WireName()) .. (wireMe and " (seen)" or " (guess)"),
    "chat lockdown: " .. flag(C and C.InChatMessagingLockdown) .. ", addon messages restricted flag: " .. flag(C and C.AreOutgoingAddonChatMessagesRestricted)
      .. ", in a guild: " .. flag(IsInGuild),
    "can send chat: " .. (((C and C.SendChatMessage) or SendChatMessage) and "yes" or "no"),
  }
end

-- How many requests and askers are on cooldown (for the headless test).
function G.Tracked()
  local a, b = 0, 0
  for _ in pairs(seen) do a = a + 1 end
  for _ in pairs(lastAsker) do b = b + 1 end
  return a, b
end

-- Forget cooldowns and claims (the headless test asks the same items again).
function G.Reset() wipe(seen); wipe(lastAsker); wipe(claims); wipe(sentAt); wireMe, budgetWarned = nil, nil end

if C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix then C_ChatInfo.RegisterAddonMessagePrefix(G.COMM) end
local ev = CreateFrame("Frame")
local SOURCES = { CHAT_MSG_GUILD = "guild", CHAT_MSG_SAY = "say", CHAT_MSG_WHISPER = "whisper" }
for event in pairs(SOURCES) do ev:RegisterEvent(event) end
ev:RegisterEvent("CHAT_MSG_ADDON")
ev:SetScript("OnEvent", function(_, event, ...)
  local ok, err
  if event == "CHAT_MSG_ADDON" then ok, err = pcall(G.OnAddonMessage, ...)
  else ok, err = pcall(G.OnRequest, SOURCES[event], ...) end
  if not ok then geterrorhandler()(err) end
end)

G.MODES = { { value = "whisper", text = "By whisper" }, { value = "guild", text = "In guild chat" }, { value = "off", text = "Off" } }
local SECTION = "Price checks (!ph)"
UI.RegisterSetting({ section = SECTION, sectionOrder = 35, kind = "choice", order = 10, label = "From guild chat", width = 150,
  tip = "When a guild member types !ph and an item name, ID or link in guild chat, answer with its price, usual price, supply and when it was scanned: by whisper to them, or in guild chat. Your own questions are answered in your chat window (by whisper) or in guild chat. If several members run Price History, only one answers.",
  choices = function() return G.MODES, G.Mode() end,
  set = function(v) UI.SetOpt("guildReply", v) end })
UI.RegisterSetting({ section = SECTION, sectionOrder = 35, kind = "toggle", order = 20, label = "Answer !ph <item> whispered to you",
  tip = "Someone whispers you !ph and an item; Price History whispers the price back.",
  get = function() return UI.Opt("whisperReply") end, set = function(v) UI.SetOpt("whisperReply", v) end })
UI.RegisterSetting({ section = SECTION, sectionOrder = 35, kind = "toggle", order = 30, label = "Answer !ph <item> said near you, by whisper",
  tip = "Someone near you types !ph and an item in /say; Price History whispers them the price (addons can't speak in /say outside instances). Guild members' copies agree so only one answers; a nearby player outside your guild with Price History might answer too.",
  get = function() return UI.Opt("sayReply") end, set = function(v) UI.SetOpt("sayReply", v) end })
