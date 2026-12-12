-- Widget kit: flat themed controls built from plain textures, so they look the same in every
-- host and need no XML templates. Every constructor returns a frame with extra methods.

local ADDON, ns = ...
local UI = ns.UI
local C = UI.C

-- Basics ----------------------------------------------------------------------
function UI.Solid(parent, layer, c, sub)
  local t = parent:CreateTexture(nil, layer or "BACKGROUND", nil, sub)
  t:SetColorTexture(c[1], c[2], c[3], c[4] or 1)
  return t
end

-- 1px border inside the frame's edges.
function UI.Border(f, c)
  c = c or C.border
  local function edge(p1, p2, w, h)
    local t = UI.Solid(f, "BORDER", c)
    t:SetPoint(p1); t:SetPoint(p2)
    if w then t:SetWidth(w) end
    if h then t:SetHeight(h) end
    return t
  end
  f.borders = { edge("TOPLEFT", "TOPRIGHT", nil, 1), edge("BOTTOMLEFT", "BOTTOMRIGHT", nil, 1),
    edge("TOPLEFT", "BOTTOMLEFT", 1, nil), edge("TOPRIGHT", "BOTTOMRIGHT", 1, nil) }
  return f
end

function UI.Panel(parent, c, border)
  local f = CreateFrame("Frame", nil, parent)
  f.bg = UI.Solid(f, "BACKGROUND", c or C.pane)
  f.bg:SetAllPoints()
  if border then UI.Border(f, border ~= true and border or nil) end
  return f
end

function UI.Text(parent, font, justify, color)
  local t = parent:CreateFontString(nil, "OVERLAY", font or "GameFontHighlightSmall")
  if justify then t:SetJustifyH(justify) end
  if color then t:SetTextColor(color[1], color[2], color[3]) end
  return t
end

function UI.Divider(parent, vertical)
  local t = UI.Solid(parent, "ARTWORK", C.border)
  if vertical then t:SetWidth(1) else t:SetHeight(1) end
  return t
end

-- Tooltips ----------------------------------------------------------------------
-- tip: a string, or function(tooltip, owner) that fills GameTooltip.
function UI.ShowTip(owner, tip, anchor)
  if not tip then return end
  GameTooltip:SetOwner(owner, anchor or "ANCHOR_RIGHT")
  if type(tip) == "function" then tip(GameTooltip, owner)
  else GameTooltip:SetText(tip, 1, 1, 1, 1, true) end
  GameTooltip:Show()
end

function UI.HideTip() GameTooltip:Hide() end

local function HookTip(f, anchor)
  f:SetScript("OnEnter", function(self) if self.tip then UI.ShowTip(self, self.tip, anchor) end end)
  f:SetScript("OnLeave", UI.HideTip)
end

-- Item tooltip for a key, with extra lines from fn(tt).
function UI.ItemTip(owner, key, extra, anchor)
  if not key then return end
  GameTooltip:SetOwner(owner, anchor or "ANCHOR_RIGHT")
  local link, id = ns.LinkOf(key), ns.KeyID(key)
  if link then GameTooltip:SetHyperlink(link)
  elseif id then GameTooltip:SetHyperlink("item:" .. id)
  else GameTooltip:SetText(ns.NameOf(key)) end
  if extra then extra(GameTooltip) end
  GameTooltip:Show()
end

-- Buttons -----------------------------------------------------------------------
-- Flat button. opts: icon (texture), font, tip, accent (gold underline when selected).
function UI.Button(parent, text, w, h, opts)
  opts = opts or {}
  local b = CreateFrame("Button", nil, parent)
  b:SetSize(w or 80, h or 20)
  b.bg = UI.Solid(b, "BACKGROUND", C.btn); b.bg:SetAllPoints()
  b.hl = UI.Solid(b, "HIGHLIGHT", C.hover); b.hl:SetAllPoints()
  b.text = UI.Text(b, opts.font or "GameFontHighlightSmall")
  if opts.icon then
    b.icon = b:CreateTexture(nil, "ARTWORK")
    local s = (h or 20) - 6
    b.icon:SetSize(s, s)
    b.icon:SetTexture(opts.icon)
    b.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    if text and text ~= "" then
      b.icon:SetPoint("LEFT", 5, 0)
      b.text:SetPoint("LEFT", b.icon, "RIGHT", 5, 0)
      b.text:SetPoint("RIGHT", -4, 0)
      b.text:SetJustifyH("LEFT")
    else
      b.icon:SetPoint("CENTER")
    end
  else
    b.text:SetPoint("CENTER")
  end
  b.text:SetText(text or "")
  b.accent = UI.Solid(b, "ARTWORK", C.gold)
  b.accent:SetHeight(2); b.accent:SetPoint("BOTTOMLEFT"); b.accent:SetPoint("BOTTOMRIGHT"); b.accent:Hide()
  b.tip = opts.tip
  HookTip(b, opts.anchor)
  function b:SetSelected(on)
    self.selected = on and true or false
    if on then
      self.bg:SetColorTexture(C.sel[1], C.sel[2], C.sel[3], C.sel[4]); self.text:SetTextColor(C.gold[1], C.gold[2], C.gold[3])
    else
      self.bg:SetColorTexture(C.btn[1], C.btn[2], C.btn[3], C.btn[4]); self.text:SetTextColor(C.text[1], C.text[2], C.text[3])
    end
    if opts.accent then self.accent:SetShown(on) end
  end
  function b:SetLabel(t) self.text:SetText(t) end
  b:SetSelected(false)
  return b
end

-- Square icon-only button.
function UI.IconButton(parent, texture, size, tip)
  local b = CreateFrame("Button", nil, parent)
  b:SetSize(size, size)
  b.icon = b:CreateTexture(nil, "ARTWORK")
  b.icon:SetAllPoints()
  b.icon:SetTexture(texture)
  b.hl = UI.Solid(b, "HIGHLIGHT", C.hover); b.hl:SetAllPoints()
  b.tip = tip
  HookTip(b)
  return b
end

-- A row of buttons where one is selected. items: { {value, text, tip} }.
function UI.Segmented(parent, items, h, onSelect)
  local f = CreateFrame("Frame", nil, parent)
  f.buttons = {}
  local x = 0
  for i, it in ipairs(items) do
    local w = it.w or math.max(30, ((#it.text) * 7) + 12)
    local b = UI.Button(f, it.text, w, h or 18, { tip = it.tip, accent = true })
    b:SetPoint("LEFT", x, 0)
    b.value = it.value
    b:SetScript("OnClick", function() f:Select(it.value); if onSelect then onSelect(it.value) end end)
    f.buttons[i] = b
    x = x + w + 2
  end
  f:SetSize(math.max(1, x - 2), h or 18)
  function f:Select(v)
    self.value = v
    for _, b in ipairs(self.buttons) do b:SetSelected(b.value == v) end
  end
  return f
end

-- Checkbox with a label. get() -> bool, set(bool).
function UI.Checkbox(parent, label, get, set, tip, w)
  local b = CreateFrame("Button", nil, parent)
  b:SetSize(w or 220, 20)
  local box = UI.Panel(b, C.field, true)
  box:SetSize(14, 14); box:SetPoint("LEFT", 2, 0)
  b.check = box:CreateTexture(nil, "OVERLAY")
  b.check:SetTexture("Interface\\Buttons\\UI-CheckBox-Check")
  b.check:SetSize(20, 20); b.check:SetPoint("CENTER", 1, 0)
  b.text = UI.Text(b, "GameFontHighlightSmall", "LEFT")
  b.text:SetPoint("LEFT", box, "RIGHT", 6, 0); b.text:SetPoint("RIGHT")
  b.text:SetText(label)
  local hl = UI.Solid(b, "HIGHLIGHT", C.hover); hl:SetAllPoints()
  b.tip = tip
  HookTip(b)
  function b:Update() self.check:SetShown(get() and true or false) end
  b:SetScript("OnClick", function(self) set(not get()); self:Update() end)
  b:Update()
  return b
end

-- Pop-up menu --------------------------------------------------------------------
-- One shared menu: UI.OpenMenu(owner, entries). entries: { text, checked, disabled, func, title }.
local menu
local function Menu()
  if menu then return menu end
  menu = CreateFrame("Frame", "PriceHistoryMenu", UIParent)
  menu:SetFrameStrata("FULLSCREEN_DIALOG")
  menu:SetClampedToScreen(true)
  menu.bg = UI.Solid(menu, "BACKGROUND", { 0.08, 0.085, 0.1, 0.98 }); menu.bg:SetAllPoints()
  UI.Border(menu, { 1, 1, 1, 0.18 })
  menu.items = {}
  menu:Hide()
  menu:SetScript("OnUpdate", function(self)
    if self:IsMouseOver() or (self.owner and self.owner:IsMouseOver()) then return end
    if IsMouseButtonDown and (IsMouseButtonDown("LeftButton") or IsMouseButtonDown("RightButton")) then self:Hide() end
  end)
  tinsert(UISpecialFrames, "PriceHistoryMenu")
  return menu
end

function UI.OpenMenu(owner, entries, anchor)
  local m = Menu()
  m.owner = owner
  local w = 120
  for i, e in ipairs(entries) do
    local it = m.items[i]
    if not it then
      it = CreateFrame("Button", nil, m)
      it:SetHeight(18)
      it.hl = UI.Solid(it, "HIGHLIGHT", C.hover); it.hl:SetAllPoints()
      it.check = it:CreateTexture(nil, "ARTWORK")
      it.check:SetTexture("Interface\\Buttons\\UI-CheckBox-Check")
      it.check:SetSize(14, 14); it.check:SetPoint("LEFT", 4, 0)
      it.text = UI.Text(it, "GameFontHighlightSmall", "LEFT")
      it.text:SetPoint("LEFT", 20, 0); it.text:SetPoint("RIGHT", -8, 0)
      m.items[i] = it
    end
    it:ClearAllPoints()
    it:SetPoint("TOPLEFT", 1, -4 - (i - 1) * 18); it:SetPoint("TOPRIGHT", -1, -4 - (i - 1) * 18)
    it.text:SetText(e.text)
    it.check:SetShown(e.checked and true or false)
    if e.title then it.text:SetTextColor(C.gold[1], C.gold[2], C.gold[3])
    elseif e.disabled then it.text:SetTextColor(C.faint[1], C.faint[2], C.faint[3])
    else it.text:SetTextColor(C.text[1], C.text[2], C.text[3]) end
    it:SetEnabled(not (e.title or e.disabled))
    it:SetScript("OnClick", function() m:Hide(); if e.func then e.func() end end)
    it:Show()
    local sw = it.text:GetStringWidth()
    if sw and sw + 34 > w then w = sw + 34 end
  end
  for i = #entries + 1, #m.items do m.items[i]:Hide() end
  m.entries = entries
  m:SetSize(w, #entries * 18 + 8)
  m:ClearAllPoints()
  if anchor == "cursor" then
    local x, y = GetCursorPosition()
    local s = UIParent:GetEffectiveScale()
    m:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", (x or 0) / s, (y or 0) / s)
  else
    m:SetPoint("TOPLEFT", owner, "BOTTOMLEFT", 0, -2)
  end
  m:Show()
  m:Raise()
  return m
end

function UI.CloseMenu() if menu then menu:Hide() end end

-- Dropdown: a button showing "Label: value" that opens a menu of choices.
-- choices() -> { {value, text} }, current value; onPick(value).
function UI.Dropdown(parent, w, label, choices, onPick, tip)
  local b = UI.Button(parent, "", w, 20, { tip = tip })
  b.text:ClearAllPoints(); b.text:SetPoint("LEFT", 6, 0); b.text:SetPoint("RIGHT", -16, 0); b.text:SetJustifyH("LEFT")
  b.arrow = b:CreateTexture(nil, "ARTWORK")
  b.arrow:SetTexture("Interface\\ChatFrame\\ChatFrameExpandArrow")
  b.arrow:SetSize(10, 10); b.arrow:SetPoint("RIGHT", -4, 0)
  b.arrow:SetRotation(-math.pi / 2)
  function b:Update()
    local list, cur = choices()
    local shown = tostring(cur or "")
    for _, c in ipairs(list) do if c.value == cur then shown = c.text end end
    self.text:SetText((label and (UI.GREY .. label .. ":|r ") or "") .. shown)
  end
  b:SetScript("OnClick", function(self)
    local list, cur = choices()
    local entries = {}
    for _, c in ipairs(list) do
      entries[#entries + 1] = { text = c.text, checked = c.value == cur, func = function() onPick(c.value); self:Update() end }
    end
    UI.OpenMenu(self, entries)
  end)
  b:Update()
  return b
end

-- Search box with placeholder and clear button.
function UI.SearchBox(parent, name, placeholder)
  local e = CreateFrame("EditBox", name, parent)
  e:SetHeight(22)
  e:SetAutoFocus(false)
  e:SetFontObject(GameFontHighlight)
  e:SetTextInsets(22, 20, 0, 0)
  e.bg = UI.Solid(e, "BACKGROUND", C.field); e.bg:SetAllPoints()
  UI.Border(e)
  e.icon = e:CreateTexture(nil, "OVERLAY")
  e.icon:SetTexture("Interface\\Common\\UI-Searchbox-Icon")
  e.icon:SetSize(14, 14); e.icon:SetPoint("LEFT", 5, -1)
  e.icon:SetVertexColor(0.6, 0.6, 0.6)
  e.hint = UI.Text(e, "GameFontDisableSmall", "LEFT")
  e.hint:SetPoint("LEFT", 22, 0); e.hint:SetPoint("RIGHT", -20, 0)
  e.hint:SetText(placeholder or "Search")
  e.clear = UI.IconButton(e, "Interface\\FriendsFrame\\ClearBroadcastIcon", 14, "Clear")
  e.clear:SetPoint("RIGHT", -4, 0)
  e.clear:SetScript("OnClick", function() e:SetText(""); e:ClearFocus() end)
  e.clear:Hide()
  e:SetScript("OnEscapePressed", function(self) self:SetText(""); self:ClearFocus() end)
  e:SetScript("OnEditFocusGained", function(self) self.hint:Hide() end)
  e:SetScript("OnEditFocusLost", function(self) self.hint:SetShown(self:GetText() == "") end)
  function e:UpdateHint()
    local empty = self:GetText() == ""
    self.hint:SetShown(empty and not self:HasFocus())
    self.clear:SetShown(not empty)
  end
  return e
end

-- Underlined tab strip. defs: { {id, label} }; onSelect(id).
function UI.TabStrip(parent, defs, onSelect)
  local f = CreateFrame("Frame", nil, parent)
  f:SetHeight(24)
  f.line = UI.Divider(f); f.line:SetPoint("BOTTOMLEFT"); f.line:SetPoint("BOTTOMRIGHT")
  f.tabs = {}
  function f:SetTabs(list)
    for _, t in ipairs(self.tabs) do t:Hide() end
    local x = 0
    for i, d in ipairs(list) do
      local t = self.tabs[i]
      if not t then
        t = CreateFrame("Button", nil, self)
        t:SetHeight(24)
        t.text = UI.Text(t, "GameFontNormalSmall"); t.text:SetPoint("CENTER", 0, 1)
        t.bar = UI.Solid(t, "ARTWORK", C.gold); t.bar:SetHeight(2)
        t.bar:SetPoint("BOTTOMLEFT"); t.bar:SetPoint("BOTTOMRIGHT")
        t.hl = UI.Solid(t, "HIGHLIGHT", C.hover); t.hl:SetAllPoints()
        self.tabs[i] = t
      end
      t.id = d.id
      t.text:SetText(d.label)
      local w = (t.text:GetStringWidth() or (#d.label * 6)) + 22
      t:SetWidth(w)
      t:ClearAllPoints(); t:SetPoint("BOTTOMLEFT", x, 0)
      t:SetScript("OnClick", function() self:Select(d.id); if onSelect then onSelect(d.id) end end)
      t:Show()
      x = x + w
    end
    self:Select(self.value)
  end
  function f:Select(id)
    self.value = id
    for _, t in ipairs(self.tabs) do
      local on = t.id == id
      t.bar:SetShown(on)
      if on then t.text:SetTextColor(C.gold[1], C.gold[2], C.gold[3]) else t.text:SetTextColor(C.muted[1], C.muted[2], C.muted[3]) end
    end
  end
  if defs then f:SetTabs(defs) end
  return f
end

-- Slim scrollbar shared by lists and sheets ---------------------------------------
-- owner provides GetScrollRange() -> value, max, page and SetScrollValue(v).
local function Scrollbar(owner)
  local bar = CreateFrame("Frame", nil, owner)
  bar:SetWidth(6)
  bar:SetPoint("TOPRIGHT", -1, -2); bar:SetPoint("BOTTOMRIGHT", -1, 2)
  bar.track = UI.Solid(bar, "BACKGROUND", { 1, 1, 1, 0.04 }); bar.track:SetAllPoints()
  local thumb = CreateFrame("Button", nil, bar)
  thumb:SetWidth(6)
  thumb.t = UI.Solid(thumb, "ARTWORK", { 1, 1, 1, 0.22 }); thumb.t:SetAllPoints()
  thumb:EnableMouse(true)
  thumb:RegisterForDrag("LeftButton")
  bar.thumb = thumb
  function bar:Update()
    local v, max, page = owner:GetScrollRange()
    if not max or max <= 0 then self:Hide(); return end
    self:Show()
    local h = self:GetHeight() or 100
    local th = math.max(16, h * page / (max + page))
    thumb:SetHeight(th)
    thumb:ClearAllPoints()
    thumb:SetPoint("TOP", 0, -((h - th) * v / max))
  end
  thumb:SetScript("OnDragStart", function(self)
    local _, y = GetCursorPosition()
    self.startY, self.startV = y, select(1, owner:GetScrollRange())
    self:SetScript("OnUpdate", function()
      local _, cy = GetCursorPosition()
      local v, max, page = owner:GetScrollRange()
      local h = bar:GetHeight() or 100
      local th = self:GetHeight() or 16
      local scale = self:GetEffectiveScale()
      local dv = (self.startY - cy) / scale / math.max(1, h - th) * max
      owner:SetScrollValue(self.startV + dv)
    end)
  end)
  thumb:SetScript("OnDragStop", function(self) self:SetScript("OnUpdate", nil) end)
  return bar
end

-- Virtual list --------------------------------------------------------------------
-- Only visible rows exist; makeRow(list) builds one, fillRow(row, item) draws it.
function UI.List(parent, rowH, makeRow, fillRow)
  local l = CreateFrame("Frame", nil, parent)
  l.rows, l.items, l.offset, l.rowH = {}, {}, 0, rowH
  l:EnableMouseWheel(true)
  function l:GetScrollRange()
    local vis = self.visible or 1
    return self.offset, math.max(0, #self.items - vis), vis
  end
  function l:SetScrollValue(v)
    local _, max = self:GetScrollRange()
    local o = math.max(0, math.min(max, math.floor(v + 0.5)))
    if o ~= self.offset then self.offset = o; self:Update() end
  end
  l.bar = Scrollbar(l)
  function l:Layout()
    local h = self:GetHeight()
    if not h or h <= 0 then h = rowH * 12 end
    local n = math.max(1, math.floor(h / rowH))
    for i = #self.rows + 1, n do
      local r = makeRow(self)
      r:SetHeight(rowH)
      r:SetPoint("TOPLEFT", 0, -(i - 1) * rowH)
      r:SetPoint("TOPRIGHT", -8, -(i - 1) * rowH)
      self.rows[i] = r
    end
    self.visible = n
    self:Update()
  end
  function l:SetItems(items, keepOffset)
    self.items = items or {}
    if not keepOffset then self.offset = 0 end
    if not self.visible then self:Layout() else self:Update() end
  end
  function l:Update()
    local _, max = self:GetScrollRange()
    if self.offset > max then self.offset = max end
    for i, r in ipairs(self.rows) do
      local it = i <= (self.visible or 0) and self.items[i + self.offset]
      if it then r.item = it; fillRow(r, it); r:Show() else r.item = nil; r:Hide() end
    end
    self.bar:Update()
  end
  l:SetScript("OnMouseWheel", function(self, delta) self:SetScrollValue(self.offset - delta * 3) end)
  l:SetScript("OnSizeChanged", function(self) self:Layout() end)
  return l
end

-- Sheet: a scrollable page of headings, label/value rows and paragraphs -----------
-- Pages call sheet:Begin(), then Heading/Row/Text/Gap/Meter, then sheet:End().
-- sheet.lines keeps the plain text of every row, for the headless test.
function UI.Sheet(parent)
  local sf = CreateFrame("ScrollFrame", nil, parent)
  local child = CreateFrame("Frame", nil, sf)
  child:SetSize(10, 10)
  sf:SetScrollChild(child)
  sf.child = child
  sf.pool, sf.used, sf.scroll, sf.lines = {}, 0, 0, {}
  sf.texPool, sf.texUsed = {}, 0
  sf:EnableMouseWheel(true)

  function sf:GetScrollRange()
    local h = self:GetHeight() or 100
    return self.scroll, math.max(0, (self.contentH or 0) - h), h
  end
  function sf:SetScrollValue(v)
    local _, max = self:GetScrollRange()
    self.scroll = math.max(0, math.min(max, v))
    self:SetVerticalScroll(self.scroll)
    self.bar:Update()
  end
  sf.bar = Scrollbar(sf)
  sf:SetScript("OnMouseWheel", function(self, delta) self:SetScrollValue(self.scroll - delta * 40) end)
  sf:SetScript("OnSizeChanged", function(self) if self.rebuild then self.rebuild() end end)

  local function fs(font)
    sf.used = sf.used + 1
    local t = sf.pool[sf.used]
    if not t then t = child:CreateFontString(nil, "OVERLAY"); sf.pool[sf.used] = t end
    t:SetFontObject(font or GameFontHighlightSmall)
    t:ClearAllPoints(); t:SetWidth(0); t:SetTextColor(1, 1, 1); t:SetJustifyH("LEFT"); t:SetWordWrap(false)
    t:Show()
    return t
  end
  local function tex()
    sf.texUsed = sf.texUsed + 1
    local t = sf.texPool[sf.texUsed]
    if not t then t = child:CreateTexture(nil, "ARTWORK"); sf.texPool[sf.texUsed] = t end
    t:ClearAllPoints(); t:Show()
    return t
  end

  function sf:Width() local w = self:GetWidth(); return (w and w > 0 and w or 420) - 14 end
  function sf:Begin()
    for i = 1, self.used do self.pool[i]:Hide() end
    for i = 1, self.texUsed do self.texPool[i]:Hide() end
    self.used, self.texUsed, self.y, self.lines = 0, 0, 4, {}
    child:SetWidth(self:Width())
  end
  function sf:Heading(text)
    if self.y > 4 then self.y = self.y + 8 end
    local t = fs(GameFontNormalSmall)
    t:SetPoint("TOPLEFT", 2, -self.y)
    t:SetText(text)
    t:SetTextColor(C.gold[1], C.gold[2], C.gold[3])
    local line = tex()
    line:SetColorTexture(C.border[1], C.border[2], C.border[3], C.border[4])
    line:SetHeight(1)
    line:SetPoint("TOPLEFT", 2, -(self.y + 15)); line:SetPoint("TOPRIGHT", -2, -(self.y + 15))
    self.y = self.y + 20
    self.lines[#self.lines + 1] = "## " .. text
  end
  -- Label on the left, value on the right. color: value colour.
  function sf:Row(label, value, color)
    local l = fs(GameFontHighlightSmall)
    l:SetPoint("TOPLEFT", 6, -self.y)
    l:SetText(label)
    l:SetTextColor(C.muted[1], C.muted[2], C.muted[3])
    local v = fs(GameFontHighlightSmall)
    v:SetPoint("TOPRIGHT", -4, -self.y)
    v:SetPoint("LEFT", l, "RIGHT", 8, 0)
    v:SetJustifyH("RIGHT")
    v:SetText(value or "-")
    if color then v:SetTextColor(color[1], color[2], color[3]) end
    self.y = self.y + 16
    self.lines[#self.lines + 1] = label .. " | " .. tostring(value or "-")
  end
  -- Wrapped paragraph.
  function sf:Text(text, color, font)
    local t = fs(font or GameFontHighlightSmall)
    t:SetPoint("TOPLEFT", 6, -self.y)
    t:SetWidth(self:Width() - 10)
    t:SetWordWrap(true)
    t:SetText(text)
    if color then t:SetTextColor(color[1], color[2], color[3]) end
    local h = t:GetStringHeight()
    self.y = self.y + ((h and h > 0) and h or 14) + 4
    self.lines[#self.lines + 1] = text
  end
  -- Horizontal meter: fraction 0-1, with a label and value.
  function sf:Meter(label, frac, value, color)
    local l = fs(GameFontHighlightSmall)
    l:SetPoint("TOPLEFT", 6, -self.y)
    l:SetText(label)
    l:SetTextColor(C.muted[1], C.muted[2], C.muted[3])
    local v = fs(GameFontHighlightSmall)
    v:SetPoint("TOPRIGHT", -4, -self.y)
    v:SetText(value or "")
    local w = self:Width() * 0.35
    local track = tex()
    track:SetColorTexture(1, 1, 1, 0.07)
    track:SetSize(w, 6)
    track:SetPoint("TOPRIGHT", -90, -(self.y + 4))
    local fill = tex()
    color = color or C.gold
    fill:SetColorTexture(color[1], color[2], color[3], 0.9)
    fill:SetSize(math.max(1, w * math.max(0, math.min(1, frac or 0))), 6)
    fill:SetPoint("TOPLEFT", track, "TOPLEFT")
    self.y = self.y + 16
    self.lines[#self.lines + 1] = label .. " [" .. string.format("%.0f%%", (frac or 0) * 100) .. "] " .. (value or "")
  end
  function sf:Gap(px) self.y = self.y + (px or 6) end
  function sf:End()
    self.contentH = self.y + 6
    child:SetHeight(self.contentH)
    self:SetScrollValue(self.scroll)
  end
  return sf
end
