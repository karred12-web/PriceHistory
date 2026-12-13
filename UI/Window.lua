-- The shell: the app frame (header, navigation rail, list pane, item page, settings page) and
-- the hosts it lives in: the standalone window, the auction house dock and the auction house tab.

local ADDON, ns = ...
local UI = ns.UI
local C = UI.C

local HEADER_H, ROW_H = 30, 34
local MIN_W, MIN_H, DEF_W, DEF_H = 720, 430, 960, 600
local app, win, header, rail, listPane, detailPane, settingsPane, list
local navButtons, toolbars = {}, {}

-- Layout ----------------------------------------------------------------------------
local function Dims()
  local W = app:GetWidth(); if not W or W <= 0 then W = DEF_W end
  local railW = W >= 900 and 128 or 36
  local listW = W >= 1060 and 290 or (W >= 820 and 250 or 214)
  return W, railW, listW
end

function UI.Layout()
  if not app then return end
  local W, railW, listW = Dims()
  local compact = railW < 100
  UI.compact = compact
  rail:SetWidth(railW)
  for _, b in ipairs(navButtons) do
    b.text:SetShown(not compact)
    b.badge:SetShown(not compact and b.badge:GetText() ~= "")
    b.icon:ClearAllPoints()
    if compact then b.icon:SetPoint("CENTER") else b.icon:SetPoint("LEFT", 9, 0) end
  end
  listPane:SetWidth(listW)
  header.credit:ClearAllPoints()
  if UI.host == "tab" then header.credit:SetPoint("LEFT", 10, 0)
  else header.credit:SetPoint("LEFT", header.title, "RIGHT", 10, 0) end
  header.title:SetShown(UI.host ~= "tab")
  header.logo:SetShown(UI.host ~= "tab")
  header.close:SetShown(UI.host ~= "tab")
  UI.LayoutToolbar()
  if list then list:Layout() end
end

-- Header ----------------------------------------------------------------------------
local function Countdown(secs)
  if secs >= 3600 then return string.format("%dh %02dm", math.floor(secs / 3600), math.floor(secs % 3600 / 60)) end
  if secs >= 60 then return math.floor(secs / 60) .. "m" end
  return secs .. "s"
end
UI.Countdown = Countdown

function UI.ReloadUI()
  if InCombatLockdown and InCombatLockdown() then ns.Print("can't reload in combat"); return end
  if C_UI and C_UI.Reload then C_UI.Reload() else ReloadUI() end
end

local function ReloadTip(tt)
  tt:SetText("Reload for new data", 1, 1, 1)
  if ns.HAS_FEED then
    local nxt, scanned = ns.NextData()
    local D = ns.Data
    tt:AddDoubleLine("Loaded data", "Umbral " .. ns.When(scanned), 0.8, 0.8, 0.8, 1, 1, 1)
    if D.label then tt:AddDoubleLine("Auction house", D.label, 0.8, 0.8, 0.8, 1, 1, 1) end
    if nxt then
      local left = nxt - time()
      tt:AddDoubleLine("Next update", date("%H:%M", nxt) .. (left > 0 and (" (in " .. Countdown(left) .. ")") or " (probably here)"), 0.8, 0.8, 0.8, 1, 1, 1)
    end
    tt:AddLine("The PriceHistory Feed app writes new data on this PC automatically. WoW only reads it when the interface loads, so this reloads the UI.", 0.6, 0.6, 0.6, true)
  else
    tt:AddLine("Reloads the interface.", 0.6, 0.6, 0.6, true)
  end
  tt:AddLine(ns.IsSyncing() and "Archiving Auctionator data..." or (ns.ArchiveCount() .. " items in your Auctionator archive"), 0.5, 0.5, 0.5)
end

local function SourceTip(tt)
  local D = ns.Data
  tt:SetText("Price data source", 1, 1, 1)
  tt:AddLine((ns.UseFeed() and "|cffffd100> |r" or "   ") .. "Umbral Market (preferred)", 1, 1, 1)
  tt:AddLine("   Every auction on " .. (D.label or "your realm") .. ", refreshed hourly. Price = average of the cheapest 15% of units.", 0.6, 0.6, 0.6, true)
  tt:AddLine((ns.UseFeed() and "   " or "|cffffd100> |r") .. "Auctionator", 1, 1, 1)
  tt:AddLine("   Only your own scans. Price = lowest buyout, with one-off cheap listings filtered.", 0.6, 0.6, 0.6, true)
  if not ns.HAS_FEED then tt:AddLine("No external data is loaded right now.", 1, 0.5, 0.3, true) end
end

local function BuildHeader()
  header = UI.Panel(app, C.header)
  header:SetPoint("TOPLEFT"); header:SetPoint("TOPRIGHT")
  header:SetHeight(HEADER_H)
  local line = UI.Divider(header); line:SetPoint("BOTTOMLEFT"); line:SetPoint("BOTTOMRIGHT")
  header:EnableMouse(true)
  header:RegisterForDrag("LeftButton")
  header:SetScript("OnDragStart", function() UI.StartMove() end)
  header:SetScript("OnDragStop", function() UI.StopMove() end)

  header.logo = header:CreateTexture(nil, "ARTWORK")
  header.logo:SetTexture(UI.ICON); header.logo:SetTexCoord(0.08, 0.92, 0.08, 0.92)
  header.logo:SetSize(18, 18); header.logo:SetPoint("LEFT", 8, 0)
  header.title = UI.Text(header, "GameFontNormal", "LEFT")
  header.title:SetPoint("LEFT", header.logo, "RIGHT", 6, 0)
  header.title:SetText("Price History")
  header.credit = UI.Text(header, "GameFontDisableSmall", "LEFT")
  header.credit:SetPoint("LEFT", header.title, "RIGHT", 10, 0)

  header.close = UI.IconButton(header, "Interface\\Buttons\\UI-StopButton", 14, "Close")
  header.close.icon:SetVertexColor(0.8, 0.8, 0.8)
  header.close:SetPoint("RIGHT", -8, 0)
  header.close:SetScript("OnClick", function() UI.Hide() end)

  header.gear = UI.IconButton(header, "Interface\\Buttons\\UI-OptionsButton", 16, "Settings")
  header.gear:SetPoint("RIGHT", header.close, "LEFT", -10, 0)
  header.gear:SetScript("OnClick", function() UI.SetPage(UI.page == "settings" and (UI.Opt("list") or "watch") or "settings") end)

  header.status = UI.Button(header, "", 124, 20, { tip = ReloadTip, anchor = "ANCHOR_BOTTOMLEFT" })
  header.status:SetPoint("RIGHT", header.gear, "LEFT", -10, 0)
  header.status:SetScript("OnClick", UI.ReloadUI)
  header.status:HookScript("OnEnter", function(self) self.hover = true end)
  header.status:HookScript("OnLeave", function(self) self.hover = false end)

  header.source = UI.Segmented(header, {
    { value = "external", text = "Umbral", w = 62, tip = SourceTip },
    { value = "auctionator", text = "Auctionator", w = 78, tip = SourceTip },
  }, 20, function(v)
    if not ns.SetSource(v) then ns.Print("no external data loaded; Data.lua isn't from the feed"); UI.UpdateHeader() end
  end)
  header.source:SetPoint("RIGHT", header.status, "LEFT", -8, 0)

  local tick = 0
  app:SetScript("OnUpdate", function(_, elapsed)
    tick = tick + elapsed
    if tick >= 1 then tick = 0; UI.UpdateHeader() end
  end)
end

-- The Umbral credit stays visible in every layout while Umbral prices are on screen.
local function CreditText()
  if not ns.UseFeed() then return "Your Auctionator scans" end
  local D, W = ns.Data, Dims()
  return UI.CREDIT_LINE .. ((W >= 900 and D.label) and ("  ·  " .. D.label) or "")
end

function UI.UpdateHeader()
  if not header then return end
  header.credit:SetText(CreditText())
  header.source:Select(ns.UseFeed() and "external" or "auctionator")
  local st = header.status
  local nxt = ns.HAS_FEED and ns.NextData()
  if not nxt then
    st:SetLabel("Reload"); st:SetSelected(false)
  else
    local left = nxt - time()
    if left > 0 then st:SetLabel("New data in " .. Countdown(left)); st:SetSelected(false)
    else st:SetLabel("New data · Reload"); st:SetSelected(true) end
  end
  if st.hover then UI.ShowTip(st, ReloadTip, "ANCHOR_BOTTOMLEFT") end
end

-- Navigation rail ---------------------------------------------------------------------
local function NavButton(parent, icon, label, tip)
  local b = CreateFrame("Button", nil, parent)
  b:SetHeight(30)
  b.sel = UI.Solid(b, "BACKGROUND", C.sel); b.sel:SetAllPoints(); b.sel:Hide()
  b.bar = UI.Solid(b, "ARTWORK", C.gold); b.bar:SetWidth(2); b.bar:SetPoint("TOPLEFT"); b.bar:SetPoint("BOTTOMLEFT"); b.bar:Hide()
  b.hl = UI.Solid(b, "HIGHLIGHT", C.hover); b.hl:SetAllPoints()
  b.icon = b:CreateTexture(nil, "ARTWORK")
  b.icon:SetTexture(icon); b.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
  b.icon:SetSize(18, 18); b.icon:SetPoint("LEFT", 9, 0)
  b.text = UI.Text(b, "GameFontHighlightSmall", "LEFT")
  b.text:SetPoint("LEFT", 34, 0); b.text:SetPoint("RIGHT", -26, 0)
  b.text:SetText(label)
  b.badge = UI.Text(b, "GameFontDisableSmall", "RIGHT")
  b.badge:SetPoint("RIGHT", -6, 0)
  b.badge:SetText("")
  b.tip = tip
  b:SetScript("OnEnter", function(self)
    if UI.compact then UI.ShowTip(self, function(tt) tt:SetText(label, 1, 1, 1); if tip then tt:AddLine(tip, 0.7, 0.7, 0.7, true) end end) end
  end)
  b:SetScript("OnLeave", UI.HideTip)
  function b:SetSelected(on)
    self.sel:SetShown(on); self.bar:SetShown(on)
    if on then self.text:SetTextColor(C.gold[1], C.gold[2], C.gold[3]) else self.text:SetTextColor(C.text[1], C.text[2], C.text[3]) end
  end
  return b
end

local function BuildRail()
  rail = UI.Panel(app, C.rail)
  rail:SetPoint("TOPLEFT", header, "BOTTOMLEFT")
  rail:SetPoint("BOTTOMLEFT")
  local line = UI.Divider(rail, true); line:SetPoint("TOPRIGHT"); line:SetPoint("BOTTOMRIGHT")
  local y = -6
  for _, v in ipairs(UI.views) do
    local b = NavButton(rail, v.icon, v.label, v.tip)
    b:SetPoint("TOPLEFT", 0, y); b:SetPoint("TOPRIGHT", -1, y)
    b.id = v.id
    b:SetScript("OnClick", function() UI.SetPage(v.id) end)
    navButtons[#navButtons + 1] = b
    y = y - 30
  end
  local s = NavButton(rail, "Interface\\Icons\\INV_Misc_Gear_01", "Settings", "Data source, tooltips, auction house and chart options")
  s:SetPoint("BOTTOMLEFT", 0, 6); s:SetPoint("BOTTOMRIGHT", -1, 6)
  s.id = "settings"
  s:SetScript("OnClick", function() UI.SetPage("settings") end)
  navButtons[#navButtons + 1] = s
end

function UI.RefreshNav()
  for _, b in ipairs(navButtons) do
    b:SetSelected(UI.page == b.id and UI.state.query == "")
    local v = UI.viewById[b.id]
    local badge = v and v.badge and v.badge() or ""
    b.badge:SetText(badge)
    b.badge:SetShown(not UI.compact and badge ~= "")
  end
end

-- List pane --------------------------------------------------------------------------------
function UI.ToggleWatch(key)
  local DB = ns.GetDB()
  if not (key and DB) then return end
  DB.watch[key] = not DB.watch[key] or nil
  UI.Refresh()
end

local function RowMenu(row)
  local it = row.item
  if not it then return end
  local key, DB = it.key, ns.GetDB()
  local v = UI.CurrentView()
  if not key then -- a recipe row (an enchant): no item to watch, link or search
    if not it.recipe then return end
    local entries = {
      { text = it.title or "?", title = true },
      { text = "Open", func = function() UI.SelectRecipe(it.recipe) end },
    }
    if v and v.rowMenu and UI.state.query == "" then v.rowMenu(it, function(e) entries[#entries + 1] = e end) end
    UI.OpenMenu(row, entries, "cursor")
    return
  end
  local entries = {
    { text = ns.NameOf(key), title = true },
    { text = "Open", func = function() UI.Select(key) end },
    { text = DB.watch[key] and "Remove from watchlist" or "Add to watchlist", func = function() UI.ToggleWatch(key) end },
    { text = "Link in chat", disabled = not ns.LinkOf(key), func = function() UI.InsertLink(ns.LinkOf(key)) end },
    { text = "Search the auction house", disabled = not UI.AHOpen(), func = function() UI.SearchAH(key) end },
  }
  if v and v.rowMenu and UI.state.query == "" then v.rowMenu(it, function(e) entries[#entries + 1] = e end) end
  UI.OpenMenu(row, entries, "cursor")
end

local function MakeRow(l)
  local r = CreateFrame("Button", nil, l)
  r:RegisterForClicks("LeftButtonUp", "RightButtonUp")
  r.sel = UI.Solid(r, "BACKGROUND", C.sel); r.sel:SetAllPoints(); r.sel:Hide()
  r.hl = UI.Solid(r, "HIGHLIGHT", C.hover); r.hl:SetAllPoints()
  r.icon = r:CreateTexture(nil, "ARTWORK")
  r.icon:SetSize(24, 24); r.icon:SetPoint("LEFT", 6, 0)
  r.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
  r.watch = r:CreateTexture(nil, "OVERLAY")
  r.watch:SetTexture("Interface\\Common\\ReputationStar")
  r.watch:SetTexCoord(0, 0.5, 0, 0.5)
  r.watch:SetSize(11, 11); r.watch:SetPoint("BOTTOMRIGHT", r.icon, "BOTTOMRIGHT", 3, -3)
  r.right = UI.Text(r, "GameFontHighlightSmall", "RIGHT"); r.right:SetPoint("TOPRIGHT", -6, -5)
  r.right2 = UI.Text(r, "GameFontDisableSmall", "RIGHT"); r.right2:SetPoint("BOTTOMRIGHT", -6, 5)
  r.name = UI.Text(r, "GameFontHighlightSmall", "LEFT")
  r.name:SetPoint("TOPLEFT", r.icon, "TOPRIGHT", 7, -1); r.name:SetPoint("RIGHT", r.right, "LEFT", -6, 0)
  r.name:SetWordWrap(false)
  r.sub = UI.Text(r, "GameFontDisableSmall", "LEFT")
  r.sub:SetPoint("BOTTOMLEFT", r.icon, "BOTTOMRIGHT", 7, 0); r.sub:SetPoint("RIGHT", r.right2, "LEFT", -6, 0)
  r.sub:SetWordWrap(false)
  local sep = UI.Solid(r, "BORDER", { 1, 1, 1, 0.035 }); sep:SetHeight(1); sep:SetPoint("BOTTOMLEFT"); sep:SetPoint("BOTTOMRIGHT")
  r:SetScript("OnClick", function(self, button)
    if not self.item then return end
    local it = self.item
    if button == "RightButton" then RowMenu(self)
    elseif not it.key then -- a recipe row: open its page, or shift-click to link the enchant
      if IsModifiedClick and IsModifiedClick("CHATLINK") and it.link then UI.InsertLink(it.link())
      elseif it.recipe then UI.SelectRecipe(it.recipe) end
    elseif IsModifiedClick and IsModifiedClick("CHATLINK") and ns.LinkOf(it.key) then UI.InsertLink(ns.LinkOf(it.key))
    else UI.Select(it.key) end
  end)
  r:SetScript("OnEnter", function(self)
    local it = self.item
    if not it then return end
    local v = UI.CurrentView()
    local function extra(tt)
      if v and v.tip and UI.state.query == "" then v.tip(tt, it) end
      tt:AddLine("Right-click for options", 0.5, 0.5, 0.5)
    end
    if it.key then return UI.ItemTip(self, it.key, extra) end
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:SetText(it.title or "?", 1, 0.82, 0)
    extra(GameTooltip)
    GameTooltip:Show()
  end)
  r:SetScript("OnLeave", UI.HideTip)
  return r
end

-- Default right-hand values: current price and change vs the 14-day median.
local function Decorate(it)
  if it.right or not it.key then return end
  local s = ns.Series(it.key)
  local sum = ns.Summary(s)
  it.right = sum and ns.Short(sum.last.price) or UI.FAINT .. "no data|r"
  it.right2 = sum and sum.pct and UI.Change(sum.pct) or ""
  it.sub = it.sub or (sum and ns.Stamp(sum.last) or "")
end

local function FillRow(r, it)
  Decorate(it)
  -- Rows without an item key (enchants) carry their own icon and name, and select a recipe.
  r.icon:SetTexture(it.iconTex or ns.IconOf(it.key))
  r.name:SetText(it.nameText or UI.ItemName(it.key))
  r.sub:SetText(it.sub or "")
  r.right:SetText(it.right or "")
  r.right2:SetText(it.right2 or "")
  if it.key then r.sel:SetShown(it.key == UI.state.key)
  else r.sel:SetShown(it.recipe ~= nil and it.recipe == UI.state.recipe) end
  local DB = ns.GetDB()
  r.watch:SetShown(it.key and DB and DB.watch[it.key] and true or false)
end

-- Toolbar of the current view: filter dropdowns and toggles, flowing onto extra rows.
local function Toolbar(view)
  local tb = toolbars[view.id]
  if tb then return tb end
  tb = CreateFrame("Frame", nil, listPane)
  tb.controls = {}
  for _, def in ipairs(view.filters or {}) do
    local c
    local function changed()
      if def.invalidates and ns.Market then ns.Market.Invalidate() end
      for _, o in ipairs(tb.controls) do if o.Update then o:Update() end end
      if def.relayout then UI.LayoutToolbar() end -- other filters' shown() depend on this one
      UI.RefreshList()
    end
    if def.kind == "toggle" then
      c = UI.Checkbox(tb, def.label, def.get, function(v) def.set(v); changed() end, def.tip, def.width or 100)
    else
      c = UI.Dropdown(tb, def.width or 112, def.label, def.choices, function(v) def.pick(v); changed() end, def.tip)
    end
    c.def = def
    tb.controls[#tb.controls + 1] = c
  end
  toolbars[view.id] = tb
  return tb
end

function UI.LayoutToolbar()
  if not listPane then return end
  for _, tb in pairs(toolbars) do tb:Hide() end
  local view = UI.CurrentView()
  local h = 0
  if view and UI.state.query == "" and view.filters and #view.filters > 0 then
    local tb = Toolbar(view)
    local W = (listPane:GetWidth() or 250) - 12
    local x, y, rowH = 0, 0, 22
    for _, c in ipairs(tb.controls) do
      if c.def.shown and not c.def.shown() then c:Hide()
      else
        local w = c:GetWidth() or 100
        if x > 0 and x + w > W then x, y = 0, y + rowH end
        c:ClearAllPoints(); c:SetPoint("TOPLEFT", x, -y); c:Show()
        if c.Update then c:Update() end
        x = x + w + 4
      end
    end
    h = y + rowH
    tb:ClearAllPoints()
    tb:SetPoint("TOPLEFT", listPane.search, "BOTTOMLEFT", 0, -6)
    tb:SetPoint("TOPRIGHT", listPane.search, "BOTTOMRIGHT", 0, -6)
    tb:SetHeight(h)
    tb:Show()
  end
  list:ClearAllPoints()
  list:SetPoint("TOPLEFT", listPane.search, "BOTTOMLEFT", -6, -(h > 0 and h + 10 or 6))
  list:SetPoint("BOTTOMRIGHT", listPane.footer, "TOPRIGHT", 0, 2)
end

local function BuildList()
  listPane = UI.Panel(app, C.pane)
  listPane:SetPoint("TOPLEFT", rail, "TOPRIGHT")
  listPane:SetPoint("BOTTOMLEFT", rail, "BOTTOMRIGHT")
  local line = UI.Divider(listPane, true); line:SetPoint("TOPRIGHT"); line:SetPoint("BOTTOMRIGHT")

  local sb = UI.SearchBox(listPane, "PriceHistorySearch", "Search items, or shift-click one")
  sb:SetPoint("TOPLEFT", 8, -8); sb:SetPoint("TOPRIGHT", -8, -8)
  sb:SetScript("OnTextChanged", function(self)
    self:UpdateHint()
    UI.state.query = self:GetText() or ""
    UI.LayoutToolbar()
    UI.RefreshList()
    UI.RefreshNav()
  end)
  sb:SetScript("OnEnterPressed", function(self)
    self:ClearFocus()
    local first = list.items[1]
    if first and first.key then UI.Select(first.key) end
  end)
  listPane.search = sb

  listPane.footer = CreateFrame("Frame", nil, listPane)
  listPane.footer:SetHeight(24)
  listPane.footer:SetPoint("BOTTOMLEFT", 6, 4); listPane.footer:SetPoint("BOTTOMRIGHT", -6, 4)
  local fl = UI.Divider(listPane.footer); fl:SetPoint("TOPLEFT", -6, 2); fl:SetPoint("TOPRIGHT", 6, 2)
  listPane.status = UI.Text(listPane.footer, "GameFontDisableSmall", "LEFT")
  listPane.status:SetPoint("LEFT", 2, 0)
  listPane.status:SetWordWrap(false)
  listPane.actions = {}

  list = UI.List(listPane, ROW_H, MakeRow, FillRow)
  listPane.empty = UI.Text(listPane, "GameFontDisableSmall", "CENTER")
  listPane.empty:SetPoint("TOPLEFT", list, "TOPLEFT", 14, -30)
  listPane.empty:SetPoint("TOPRIGHT", list, "TOPRIGHT", -14, -30)
  listPane.empty:SetWordWrap(true)
  UI.list = list
end

function UI.CurrentView()
  local id = UI.page ~= "settings" and UI.page or UI.Opt("list")
  return UI.viewById[id or ""] or UI.views[1]
end

local function SetActions(view)
  for _, b in ipairs(listPane.actions) do b:Hide() end
  local x = 0
  if view and UI.state.query == "" then
    for i, a in ipairs(view.actions or {}) do
      local b = listPane.actions[i]
      if not b then b = UI.Button(listPane.footer, "", 60, 18); listPane.actions[i] = b end
      if not a.shown or a.shown() then
        b:SetLabel(a.text); b.tip = a.tip
        b:SetWidth((b.text:GetStringWidth() or (#a.text * 6)) + 16)
        b:ClearAllPoints(); b:SetPoint("RIGHT", -x, 0)
        b:SetScript("OnClick", function() a.run(list.items) end)
        b:Show()
        x = x + (b:GetWidth() or 60) + 4
      end
    end
  end
  listPane.status:SetPoint("RIGHT", -(x + 4), 0)
end

function UI.RefreshList(keepOffset)
  if not list then return end
  local q = UI.state.query
  local view = UI.CurrentView()
  local items, status, empty
  if q ~= "" then
    items = {}
    for _, k in ipairs(ns.Search(q)) do items[#items + 1] = { key = k } end
    status = #items .. (#items == 1 and " match" or " matches")
    empty = "No items match.\n\nNames come from the feed, the shipped list and items you have hovered. You can also type an item ID."
  elseif view then
    local ok, a, b = pcall(view.fetch, { refresh = function() if UI.CurrentView() == view then UI.RefreshList(true) end end })
    if not ok then
      if geterrorhandler then geterrorhandler()(a) end
      a, b = {}, "Error: " .. tostring(a)
    end
    items, status = a, b
    empty = type(view.empty) == "function" and view.empty() or view.empty
    if items == nil then empty = status or "Working..."; status = "" end
  end
  items = items or {}
  list:SetItems(items, keepOffset or listPane.lastView == view)
  listPane.lastView = view
  listPane.empty:SetText(#items == 0 and (empty or "") or "")
  listPane.empty:SetShown(#items == 0)
  listPane.status:SetText(status or "")
  SetActions(view)
end

-- Pages ----------------------------------------------------------------------------------------
-- UI.page is a view id or "settings".
function UI.SetPage(id)
  local DB = ns.GetDB()
  if not DB then return end
  UI.Ensure()
  if id ~= "settings" then
    if not UI.viewById[id] then id = UI.views[1].id end
    DB.opts.list = id
    if UI.state.query ~= "" then listPane.search:SetText("") end
  end
  UI.page = id
  local settings = id == "settings"
  listPane:SetShown(not settings)
  detailPane:SetShown(not settings)
  settingsPane:SetShown(settings)
  UI.LayoutToolbar()
  UI.Refresh()
end

function UI.RefreshDetail()
  if UI.page == "settings" then
    if settingsPane.Update then settingsPane:Update() end
  elseif detailPane.Update then
    detailPane:Update()
  end
end

function UI.Refresh()
  if not (app and app:IsVisible()) then return end
  UI.UpdateHeader()
  UI.RefreshNav()
  UI.RefreshList(true)
  UI.RefreshDetail()
end

-- Select an item for the item page and remember it in Recent.
function UI.Select(key)
  local DB = ns.GetDB()
  if not (key and DB) then return end
  UI.state.key, UI.state.recipe = key, nil
  for i = #DB.recent, 1, -1 do if DB.recent[i] == key then table.remove(DB.recent, i) end end
  table.insert(DB.recent, 1, key)
  while #DB.recent > 40 do DB.recent[#DB.recent] = nil end
  if UI.page == "settings" then UI.SetPage(DB.opts.list) return end
  list:Update()
  UI.RefreshDetail()
  UI.RefreshNav()
end

-- Select a recipe (an enchant, which makes no item) for the recipe page.
function UI.SelectRecipe(rc)
  local DB = ns.GetDB()
  if not (rc and DB) then return end
  UI.state.key, UI.state.recipe = nil, rc
  if UI.page == "settings" then UI.SetPage(DB.opts.list) return end
  list:Update()
  UI.RefreshDetail()
  UI.RefreshNav()
end

-- Hosts ------------------------------------------------------------------------------------------
local function RestoreWindow()
  local DB = ns.GetDB()
  win:ClearAllPoints()
  local w, h = DEF_W, DEF_H
  if DB.size then w, h = math.max(MIN_W, DB.size[1] or DEF_W), math.max(MIN_H, DB.size[2] or DEF_H) end
  win:SetSize(w, h)
  if DB.pos then win:SetPoint(DB.pos[1], UIParent, DB.pos[2], DB.pos[3], DB.pos[4]) else win:SetPoint("CENTER") end
end
UI.RestoreWindow = RestoreWindow

local function BuildWindow()
  win = CreateFrame("Frame", "PriceHistoryFrame", UIParent)
  win:SetFrameStrata("HIGH")
  win:SetToplevel(true)
  win:SetClampedToScreen(true)
  win:SetMovable(true)
  win:SetResizable(true)
  win:EnableMouse(true)
  if win.SetResizeBounds then win:SetResizeBounds(MIN_W, MIN_H, 1800, 1200)
  elseif win.SetMinResize then win:SetMinResize(MIN_W, MIN_H) end
  win.bg = UI.Solid(win, "BACKGROUND", C.bg); win.bg:SetAllPoints()
  UI.Border(win, { 0, 0, 0, 0.9 })
  -- Soft shadow around the window.
  local sh = UI.Solid(win, "BACKGROUND", { 0, 0, 0, 0.35 }, -8)
  sh:SetPoint("TOPLEFT", -3, 3); sh:SetPoint("BOTTOMRIGHT", 3, -3)
  win:SetScale(UI.Opt("scale") or 1)

  local grip = CreateFrame("Button", nil, win)
  grip:SetSize(16, 16); grip:SetPoint("BOTTOMRIGHT", -2, 2)
  grip:SetNormalTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
  grip:SetHighlightTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Highlight")
  grip:SetPushedTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Down")
  grip:SetFrameLevel(win:GetFrameLevel() + 20)
  grip:SetScript("OnMouseDown", function()
    if UI.docked then UI.Undock(true) end
    win:StartSizing("BOTTOMRIGHT")
  end)
  grip:SetScript("OnMouseUp", function()
    win:StopMovingOrSizing()
    local DB = ns.GetDB()
    DB.size = { math.floor(win:GetWidth() + 0.5), math.floor(win:GetHeight() + 0.5) }
    local p, _, rp, x, y = win:GetPoint()
    DB.pos = { p, rp, x, y }
  end)
  win.grip = grip
  win:SetScript("OnShow", function() if UI.host ~= "tab" then UI.Refresh() end end)
  win:SetScript("OnHide", function() UI.CloseMenu() end)
  win:SetScript("OnSizeChanged", function() UI.Layout() end)
  tinsert(UISpecialFrames, "PriceHistoryFrame")
  win:Hide()
  RestoreWindow()
end

function UI.StartMove()
  if UI.host == "tab" then return end
  if UI.docked then UI.Undock(true) end
  win:StartMoving()
end

function UI.StopMove()
  if UI.host == "tab" then return end
  win:StopMovingOrSizing()
  local p, _, rp, x, y = win:GetPoint()
  ns.GetDB().pos = { p, rp, x, y }
end

-- Put the app into a host: "window" (also used docked) or "tab" with its parent frame.
function UI.SetHost(kind, parent)
  UI.Ensure()
  UI.host = kind
  app:SetParent(kind == "tab" and parent or win)
  app:ClearAllPoints()
  if kind == "tab" then
    -- Below the auction house title and portrait, above its bottom tabs.
    app:SetPoint("TOPLEFT", parent, "TOPLEFT", 58, -38)
    app:SetPoint("BOTTOMRIGHT", parent, "BOTTOMRIGHT", -8, 22)
    app:SetFrameLevel(parent:GetFrameLevel() + 5)
  else
    app:SetPoint("TOPLEFT", win, "TOPLEFT", 1, -1)
    app:SetPoint("BOTTOMRIGHT", win, "BOTTOMRIGHT", -1, 1)
  end
  app:Show()
  UI.Layout()
end

-- Pin the window to the auction house's right edge, matching its height.
function UI.Dock(ah)
  UI.Ensure()
  if UI.host == "tab" then return end
  UI.SetHost("window")
  win:ClearAllPoints()
  win:SetPoint("TOPLEFT", ah, "TOPRIGHT", 2, -12)
  win:SetPoint("BOTTOMLEFT", ah, "BOTTOMRIGHT", 2, 10)
  win:SetWidth(math.max(MIN_W, UI.Opt("dockW") or 760))
  UI.docked = true
  win:Show()
  UI.Refresh()
end

-- keepOpen: the player dragged or resized the docked window, so it stays as a normal window.
function UI.Undock(keepOpen)
  if not (UI.docked and win) then return end
  UI.docked = false
  if not keepOpen then win:Hide() end
  if keepOpen then
    -- Keep it where it is on screen, at the docked size.
    local l, t = win:GetLeft(), win:GetTop()
    local w, h = win:GetWidth(), win:GetHeight()
    win:ClearAllPoints()
    if l and t then win:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", l, t) end
    if w and h then win:SetSize(w, h) end
  else
    RestoreWindow()
  end
end

-- Build everything on first use.
function UI.Ensure()
  if app then return app end
  BuildWindow()
  app = CreateFrame("Frame", nil, win)
  UI.app = app
  app.bg = UI.Solid(app, "BACKGROUND", C.bg); app.bg:SetAllPoints()
  BuildHeader()
  BuildRail()
  BuildList()
  detailPane = UI.Panel(app, { 0, 0, 0, 0 })
  detailPane:SetPoint("TOPLEFT", listPane, "TOPRIGHT")
  detailPane:SetPoint("BOTTOMRIGHT")
  UI.BuildDetail(detailPane)
  settingsPane = UI.Panel(app, { 0, 0, 0, 0 })
  settingsPane:SetPoint("TOPLEFT", rail, "TOPRIGHT")
  settingsPane:SetPoint("BOTTOMRIGHT")
  UI.BuildSettings(settingsPane)
  settingsPane:Hide()
  UI.detailPane, UI.settingsPane, UI.listPane, UI.header, UI.win = detailPane, settingsPane, listPane, header, win
  app:SetScript("OnSizeChanged", function() UI.Layout() end)
  app:SetScript("OnShow", function() UI.Refresh() end)
  UI.SetHost("window")
  UI.page = UI.viewById[UI.Opt("list") or ""] and UI.Opt("list") or UI.views[1].id
  UI.SetPage(UI.page)
  return app
end

-- Open, close, toggle ----------------------------------------------------------------------------
-- Open the interface, on an item when key is given. At the auction house it docks.
function UI.Open(key, page)
  if not ns.GetDB() then return end
  UI.Ensure()
  if page then UI.SetPage(page) end
  if key then UI.Select(key) end
  if UI.host == "tab" and app:IsVisible() then UI.Refresh(); return end
  local ah = AuctionFrame or AuctionHouseFrame
  if UI.AHOpen() and UI.Opt("dock") and not UI.docked and not win:IsShown() then UI.Dock(ah); return end
  if win:IsShown() then UI.Refresh() else win:Show() end
end

function UI.Hide()
  if win then win:Hide() end
end

function UI.Toggle()
  if UI.IsShown() and UI.host ~= "tab" then UI.Hide() else UI.Open() end
end

function UI.SetScale(s)
  UI.SetOpt("scale", s)
  if win then win:SetScale(s) end
end

function UI.ResetWindow()
  local DB = ns.GetDB()
  DB.pos, DB.size = nil, nil
  UI.SetScale(1)
  if win and not UI.docked then RestoreWindow() end
end
