-- Auction house integration:
--   * a "Price History" tab next to Auctionator's tabs that hosts the whole interface
--   * docking the window beside the auction house when the tab isn't in use
--   * following the item picked in Auctionator
--   * searching the auction house for an item, and sending lists to Auctionator shopping lists
-- Everything Auctionator is guarded; without it the dock still works.

local ADDON, ns = ...
local UI = ns.UI

local TAB_FRAME = "PriceHistoryAHTab"
local CALLER = "PriceHistory"

local function AH() return AuctionFrame or AuctionHouseFrame end

-- Auctionator builds its tabs the first time the auction house opens, from the tabs registered
-- by then, so this runs at load. The tab frame is plain; the interface moves into it when shown.
local tabRegistered
local function RegisterTab()
  if tabRegistered or not UI.Opt("ahTab") then return end
  local A = Auctionator
  local T = A and A.Tabs
  if not (T and T.Register and T.State and T.State.knownTabs) then return end
  if A.Constants and A.Constants.IsLegacyAH == false then return end -- the modern AH builds tabs differently
  if AuctionatorAHTabsContainer then return end -- already built this session
  tabRegistered = pcall(T.Register, {
    name = "PriceHistory", textLabel = "Price History", tabHeader = "Price History",
    tabFrameName = TAB_FRAME, tabOrder = 50,
  })
end

function UI.EnterTab(host)
  UI.Ensure()
  if UI.docked then UI.Undock() end
  UI.win:Hide()
  UI.SetHost("tab", host)
  UI.Refresh()
end

function UI.LeaveTab()
  if UI.host ~= "tab" then return end
  UI.SetHost("window")
  if UI.AHOpen() and UI.Opt("dock") then UI.Dock(AH()) end
end

local hookedTab
local function HookTab()
  local host = _G[TAB_FRAME]
  if not host or hookedTab then return end
  hookedTab = true
  -- Auctionator's own tab frames get their anchors from XML templates; this plain one fills
  -- the tab's wrapper (the auction house frame minus its edges).
  host:ClearAllPoints()
  host:SetAllPoints(host:GetParent())
  host:HookScript("OnShow", function(self) UI.EnterTab(self) end)
  host:HookScript("OnHide", function() UI.LeaveTab() end)
  if host:IsVisible() then UI.EnterTab(host) end
end

ns.On("READY", RegisterTab)

ns.On("AH_SHOW", function()
  -- Let Auctionator build its tabs first.
  C_Timer.After(0.1, function()
    HookTab()
    if UI.host == "tab" then return end
    if UI.Opt("dock") and UI.AHOpen() then UI.Dock(AH()) end
  end)
end)

ns.On("AH_CLOSED", function()
  if UI.host == "tab" then UI.LeaveTab() end
  if UI.docked then UI.Undock() end
end)

-- Open a link: resolve the right key (variants, Auctionator's random-suffix keys) and show it.
function UI.OpenLink(link)
  local key = ns.KeyFor(link)
  if not key then return end
  ns.Learn(key, link)
  UI.Open(key)
end

ns.On("AUCTIONATOR_ITEM", function(link)
  if UI.Opt("follow") and UI.IsShown() then UI.OpenLink(link) end
end)

-- Search the auction house for an item: Auctionator's Shopping tab when it's there, otherwise
-- the Browse tab.
function UI.SearchAH(key)
  if not key then return end
  if not UI.AHOpen() then ns.Print("open the auction house first"); return end
  local name = ns.NameOf(tostring(ns.KeyID(key)))
  local api = Auctionator and Auctionator.API and Auctionator.API.v1
  if api and api.MultiSearchExact then
    local tab = _G.AuctionatorTabs_Shopping
    if tab and tab.Click then pcall(tab.Click, tab) end
    if pcall(api.MultiSearchExact, CALLER, { name }) then return end
  end
  if AuctionFrameTab1 and BrowseName then
    AuctionFrameTab1:Click()
    BrowseName:SetText(name)
    if AuctionFrameBrowse_Search then AuctionFrameBrowse_Search() end
  end
end

-- Search the auction house for every reagent of a recipe (enchants have no item to search for).
function UI.SearchReagents(rc)
  if not rc then return end
  if not UI.AHOpen() then ns.Print("open the auction house first"); return end
  local names = {}
  for rid in pairs(rc.reagents or {}) do
    local n = ns.NameOf(tostring(rid))
    if n and not n:find("^Item %d+$") then names[#names + 1] = n end
  end
  table.sort(names)
  local api = Auctionator and Auctionator.API and Auctionator.API.v1
  if api and api.MultiSearchExact then
    local tab = _G.AuctionatorTabs_Shopping
    if tab and tab.Click then pcall(tab.Click, tab) end
    if pcall(api.MultiSearchExact, CALLER, names) then return end
  end
  -- Without Auctionator the browse tab searches one name at a time: start with the first reagent.
  local first = next(rc.reagents or {})
  if first then UI.SearchAH(tostring(first)) end
end

function UI.CanExport()
  local api = Auctionator and Auctionator.API and Auctionator.API.v1
  return api and api.CreateShoppingList and api.ConvertToSearchString and true or false
end

-- Replace an Auctionator shopping list with these items (exact names, up to 100).
-- cap(item) -> max price in copper, nil for no cap, or false to leave the item out.
function UI.ExportShopping(listName, items, cap)
  if not UI.CanExport() then ns.Print("shopping lists need Auctionator"); return end
  local api = Auctionator.API.v1
  local terms, seen = {}, {}
  for _, it in ipairs(items or {}) do
    local name = ns.NameOf(tostring(ns.KeyID(it.key)))
    local maxPrice
    if cap then maxPrice = cap(it) end
    if maxPrice ~= false and name and not name:find("^Item %d+$") and not seen[name] then
      seen[name] = true
      local ok, s = pcall(api.ConvertToSearchString, CALLER, { searchString = name, isExact = true, maxPrice = maxPrice })
      if ok and s then terms[#terms + 1] = s end
    end
    if #terms >= 100 then break end
  end
  if #terms == 0 then ns.Print("nothing to send"); return end
  local ok, err = pcall(api.CreateShoppingList, CALLER, listName, terms)
  if ok then ns.Print(string.format("sent %d items to the Auctionator shopping list \"%s\"", #terms, listName))
  else ns.Print("couldn't create the shopping list: " .. tostring(err)) end
end
