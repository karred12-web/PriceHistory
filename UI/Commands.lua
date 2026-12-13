-- Slash commands, the keybinding and shift-clicking items into the search box.

local ADDON, ns = ...
local UI = ns.UI

local function HoveredLink()
  if GameTooltip:IsShown() and GameTooltip.GetItem then
    local _, link = GameTooltip:GetItem()
    return link
  end
end

function PriceHistory_Toggle()
  local link = HoveredLink()
  if link then return UI.OpenLink(link) end
  UI.Toggle()
end

BINDING_HEADER_PRICEHISTORY = "Price History"
BINDING_NAME_PRICEHISTORY_TOGGLE = "Toggle window (opens the hovered item)"

-- Shift-clicking an item while the search box has focus opens it.
local function OnInsertLink(link)
  local sb = _G.PriceHistorySearch
  if sb and sb:HasFocus() and type(link) == "string" and link:find("|Hitem:") then
    sb:SetText(""); sb:ClearFocus()
    UI.OpenLink(link)
  end
end
if ChatEdit_InsertLink then hooksecurefunc("ChatEdit_InsertLink", OnInsertLink) end
if ChatFrameUtil and ChatFrameUtil.InsertLink then hooksecurefunc(ChatFrameUtil, "InsertLink", OnInsertLink) end

local PAGES = {
  watch = "watch", watchlist = "watch", recent = "recent", flips = "flips", deals = "flips",
  craft = "craft", crafting = "craft", enchant = "enchant", enchants = "enchant", enchanting = "enchant", latest = "market", market = "market", bags = "bags",
  raid = "raid", kit = "raid", consumables = "raid",
  settings = "settings", options = "settings", config = "settings",
}

local HELP = {
  "/ph   open or close the window, or open the item under your mouse",
  "/ph <name, id or shift-clicked link>   open an item, or search",
  "/ph watch | recent | flips | craft | enchants | raid | market | bags | settings   open a page",
  "/ph source [external|auctionator]   switch the data source",
  "/ph tooltip   tooltip lines on or off.   /ph dock   docking at the auction house on or off",
  "/ph ahtab   the auction house tab on or off (after /reload).   /ph minimap   the minimap button",
  "/ph guild [whisper|guild|off]   how to answer !ph <item> from guild chat (no argument: on or off); /ph guild status",
  "/ph sync   archive Auctionator data now.   /ph reset   reset the window.   /ph reload",
}

SLASH_PRICEHISTORY1, SLASH_PRICEHISTORY2 = "/ph", "/pricehistory"
SlashCmdList["PRICEHISTORY"] = function(msg)
  local DB = ns.GetDB()
  if not DB then return end
  msg = strtrim(msg or "")
  local cmd = msg:lower()
  if cmd == "" then
    local link = HoveredLink()
    if link then return UI.OpenLink(link) end
    return UI.Toggle()
  elseif PAGES[cmd] then
    return UI.Open(nil, PAGES[cmd])
  elseif cmd == "tooltip" then
    DB.opts.tooltip = not DB.opts.tooltip
    ns.Print("tooltip lines " .. (DB.opts.tooltip and "on" or "off"))
    return UI.Refresh()
  elseif cmd == "sync" then
    local started = ns.Sync(function(changed, total)
      ns.Print(string.format("archived %d of %d Auctionator items with new days", changed, total))
    end)
    if not started then ns.Print(ns.AucDB() and "already archiving" or "Auctionator's database isn't loaded") end
    return
  elseif cmd == "source" or cmd == "source external" or cmd == "source auctionator" then
    local want = cmd:match("source (%a+)") or (ns.UseFeed() and "auctionator" or "external")
    if not ns.SetSource(want) then ns.Print("no external data loaded"); return end
    ns.Print("using " .. (ns.UseFeed() and "Umbral Market data" or "your Auctionator scans"))
    return
  elseif cmd == "reload" then
    return UI.ReloadUI()
  elseif cmd == "dock" then
    DB.opts.dock = not DB.opts.dock
    ns.Print("docking at the auction house " .. (DB.opts.dock and "on" or "off"))
    return
  elseif cmd == "ahtab" then
    DB.opts.ahTab = not DB.opts.ahTab
    ns.Print("auction house tab " .. (DB.opts.ahTab and "on" or "off") .. "; it changes after /reload")
    return
  elseif cmd == "guild status" then
    ns.Print("!ph price checks")
    for _, line in ipairs(UI.Guild.Status()) do print("  " .. line) end
    return
  elseif cmd == "guild" or cmd:match("^guild %a+$") then
    local want = cmd:match("^guild (%a+)$")
    if want and want ~= "whisper" and want ~= "guild" and want ~= "off" then
      ns.Print("/ph guild whisper, /ph guild guild or /ph guild off"); return
    end
    DB.opts.guildReply = want or (UI.Guild.Mode() == "off" and "whisper" or "off")
    local mode = UI.Guild.Mode()
    ns.Print("!ph <item> from guild chat: " .. (mode == "whisper" and "answered by whisper" or mode == "guild" and "answered in guild chat" or "not answered"))
    return
  elseif cmd == "minimap" then
    local show = (DB.opts.minimap or {}).hide and true or false
    UI.SetMinimap(show)
    ns.Print("minimap button " .. (show and "shown" or "hidden"))
    return
  elseif cmd == "reset" then
    UI.ResetWindow()
    ns.Print("window position, size and scale reset")
    return
  elseif cmd == "help" then
    ns.Print(HELP[1])
    for i = 2, #HELP do print("  " .. HELP[i]) end
    return
  end
  if msg:find("|Hitem:") then return UI.OpenLink(msg) end
  if msg:match("^%d+$") and #msg <= 9 then return UI.Open(tostring(tonumber(msg))) end
  local hits = ns.Search(msg)
  if #hits == 1 then return UI.Open(hits[1]) end
  UI.Open()
  UI.listPane.search:SetText(msg)
end
