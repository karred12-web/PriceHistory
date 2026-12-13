-- Interface core: theme, shared state, registries and refresh plumbing.
--
-- The interface is one app frame (UI.app) that lives in one of three hosts:
--   window  a standalone, movable and resizable window (PriceHistoryFrame)
--   dock    the same window pinned to the right edge of the auction house
--   tab     inside the auction house, as a "Price History" tab next to Auctionator's tabs
-- Lists on the left are views (UI.RegisterView), the item page on the right is made of detail
-- tabs (UI.RegisterDetailTab) and the settings page is built from UI.RegisterSetting entries,
-- so a new feature plugs in without touching the shell.
--
-- Load order: UI\Core.lua, Widgets.lua, Chart.lua, Window.lua, Views.lua, Detail.lua,
-- Settings.lua, AuctionHouse.lua, Tooltip.lua, Minimap.lua, Commands.lua, Guild.lua. Files only read
-- each other's functions at runtime.

local ADDON, ns = ...
local UI = {}
ns.UI = UI

-- Theme ---------------------------------------------------------------------
UI.C = {
  bg       = { 0.055, 0.058, 0.07, 0.97 },
  header   = { 0.085, 0.09, 0.11, 1 },
  rail     = { 0.068, 0.072, 0.088, 1 },
  pane     = { 0.075, 0.08, 0.096, 1 },
  card     = { 1, 1, 1, 0.035 },
  field    = { 0, 0, 0, 0.35 },
  border   = { 1, 1, 1, 0.09 },
  hover    = { 1, 1, 1, 0.06 },
  btn      = { 1, 1, 1, 0.06 },
  sel      = { 1, 0.82, 0, 0.15 },
  gold     = { 1, 0.82, 0 },
  text     = { 0.92, 0.92, 0.92 },
  muted    = { 0.6, 0.62, 0.67 },
  faint    = { 0.42, 0.44, 0.48 },
  green    = { 0.38, 0.9, 0.45 },
  red      = { 1, 0.4, 0.4 },
  orange   = { 1, 0.55, 0.15 },
  blue     = { 0.4, 0.7, 1 },
  odd      = { 0.55, 0.55, 0.6 },
  alliance = { 0.35, 0.6, 1 },
  horde    = { 0.95, 0.3, 0.25 },
  neutral  = { 0.45, 0.85, 0.5 },
  volume   = { 0.42, 0.52, 0.72 },
}
local C = UI.C

function UI.Hex(c)
  return string.format("|cff%02x%02x%02x", math.floor(c[1] * 255 + 0.5), math.floor(c[2] * 255 + 0.5), math.floor(c[3] * 255 + 0.5))
end
UI.GOLD, UI.GREY, UI.FAINT = UI.Hex(C.gold), UI.Hex(C.muted), UI.Hex(C.faint)
UI.GREEN, UI.RED, UI.ORANGE, UI.BLUE = UI.Hex(C.green), UI.Hex(C.red), UI.Hex(C.orange), UI.Hex(C.blue)
UI.WHITE = "|cffffffff"

-- Colour for a house's faction, used by the chart and the houses table.
function UI.HouseColor(house)
  local E = ns.Extra
  local h = E and E.houses and E.houses[house]
  local f = h and h.faction
  return C[f or ""] or C.muted
end

UI.CREDIT_LINE = "Data by Umbral Market"
UI.ICON = "Interface\\Icons\\INV_Misc_Coin_02"

-- Shared state ---------------------------------------------------------------
-- key: the item on the item page.  query: the search box text.
UI.state = { key = nil, query = "" }
function UI.DB() return ns.GetDB() end
function UI.Opt(k) local db = ns.GetDB(); return db and db.opts[k] end
function UI.SetOpt(k, v) local db = ns.GetDB(); if db then db.opts[k] = v end end

-- Registries -------------------------------------------------------------------
-- View: a list in the left pane.
--   id, label, icon, order
--   fetch(ctx) -> items, status   items: { key, right, right2, sub, data }; nil items = still loading
--   filters = { control defs }    shown in the list toolbar (see Window.lua, Toolbar)
--   actions = { { text, tip, run(items), shown() } }
--   tip(tt, item)                 extra tooltip lines for a row
--   empty                         text, or function returning text, when there are no items
--   rowMenu(item, add)            extra right-click menu entries
-- An item without a key is a recipe row (an enchant makes no item): it carries
-- nameText, iconTex, title (tooltip heading), recipe (opened on the recipe page) and link() (shift-click).
-- Filter defs: label, width, tip, choices() or kind = "toggle", pick(v) / get() set(v),
-- invalidates (clears the market pass), shown() (hide the control), relayout (re-run shown()).
UI.views, UI.viewById = {}, {}
function UI.RegisterView(def)
  def.order = def.order or 100
  UI.views[#UI.views + 1] = def
  UI.viewById[def.id] = def
  table.sort(UI.views, function(a, b) return a.order < b.order end)
end

-- Detail tab: a page of the item view.
--   id, label, order, build(parent) -> page, update(page, key, ctx), shown(key) optional
UI.detailTabs, UI.detailById = {}, {}
function UI.RegisterDetailTab(def)
  def.order = def.order or 100
  UI.detailTabs[#UI.detailTabs + 1] = def
  UI.detailById[def.id] = def
  table.sort(UI.detailTabs, function(a, b) return a.order < b.order end)
end

-- Setting: one control on the settings page.
--   section, order, kind = "toggle" | "choice" | "button" | "info"
--   label, tip, get(), set(v), choices() -> { {value, text} }, run(), text() for info lines
UI.settings = {}
function UI.RegisterSetting(def)
  def.order = def.order or 100
  UI.settings[#UI.settings + 1] = def
  table.sort(UI.settings, function(a, b)
    if a.section ~= b.section then return (a.sectionOrder or 100) < (b.sectionOrder or 100) end
    return a.order < b.order
  end)
end

-- Refresh plumbing -------------------------------------------------------------
-- Window.lua defines UI.Refresh, UI.RefreshList, UI.RefreshDetail and UI.UpdateHeader.
local pending
function UI.RefreshSoon(delay)
  if pending then return end
  pending = true
  C_Timer.After(delay or 0.5, function() pending = false; if UI.Refresh then UI.Refresh() end end)
end

function UI.IsShown() return UI.app and UI.app:IsVisible() and true or false end

ns.On("SOURCE_CHANGED", function() if UI.Refresh then UI.Refresh() end end)
ns.On("ARCHIVE_SYNCED", function() if UI.IsShown() then UI.Refresh() end end)
ns.On("ITEM_INFO", function() if UI.IsShown() then UI.RefreshSoon(0.5) end end)

-- Formatting helpers used across the interface ---------------------------------
function UI.Change(p)
  if not p then return "" end
  return ns.Pct(p)
end

-- "+12.5g" in green, "-3g" in red.
function UI.Profit(c)
  if not c then return "" end
  if c >= 0 then return UI.GREEN .. "+" .. ns.Short(c) .. "|r" end
  return UI.RED .. "-" .. ns.Short(-c) .. "|r"
end

function UI.ItemName(key)
  return ns.QualityHex(key) .. ns.NameOf(key) .. "|r"
end

function UI.InsertLink(link)
  if not link then return end
  if ChatFrameUtil and ChatFrameUtil.InsertLink then return ChatFrameUtil.InsertLink(link) end
  if ChatEdit_InsertLink then return ChatEdit_InsertLink(link) end
end

-- Whether the auction house is open right now.
function UI.AHOpen()
  local ah = AuctionFrame or AuctionHouseFrame
  return ah and ah:IsShown() and true or false
end
