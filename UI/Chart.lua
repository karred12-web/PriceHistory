-- Price chart: market price as a line over a faint area (or solid bars), the cheapest buyout as
-- ticks, the period median, other auction houses as overlay lines and units listed as a volume
-- strip. It is generic: the caller passes points and fills the hover tooltip.
--
-- chart:SetData(spec)
--   points   { {x, price, low, qty, odd, thin, est, ...} } sorted by x (a day number or an hour index);
--            est: an estimate (an hour filled from its day's value), drawn dimmed
--   from, to x range shown (inclusive)
--   overlays { {label, color, points = { {x, price} }} }
--   style    "line" or "bars";  volume: draw the volume strip
--   gaps     break the line where x values are missing (hourly data with hours unscanned)
--   labelX(x) -> axis label;   onHover(tooltip, x, point, overlayValues, view)
--   message  text shown instead of a chart

local ADDON, ns = ...
local UI = ns.UI
local C = UI.C

local LEFT, RIGHT, TOP, BOTTOM = 46, 10, 6, 18

local function NiceStep(raw)
  if raw <= 0 then return 1 end
  local mag = 10 ^ math.floor(math.log10(raw))
  for _, m in ipairs({ 1, 2, 2.5, 5, 10 }) do
    if raw <= m * mag then return m * mag end
  end
  return 10 * mag
end
UI.NiceStep = NiceStep

-- Axis range fitted to the bulk of the values, so one silly day doesn't flatten the chart.
-- Returns axisMin, axisMax, step, median.
function UI.AxisRange(vals)
  local s = {}
  for i, v in ipairs(vals) do s[i] = v end
  table.sort(s)
  local n = #s
  if n == 0 then return 0, 1, 0.25 end
  local med = n % 2 == 1 and s[(n + 1) / 2] or (s[n / 2] + s[n / 2 + 1]) / 2
  local minP, maxP = s[1], s[n]
  local q90 = s[math.max(1, math.ceil(n * 0.9))]
  local top = math.min(maxP, math.max(q90 * 1.3, med * 1.6))
  if maxP <= top * 1.15 then top = maxP end
  if top <= 0 then top = 1 end
  local base = 0
  if minP > top * 0.45 then base = minP * 0.92 end
  local step = NiceStep((top - base) / 4)
  local lo = math.floor(base / step) * step
  local hi = lo + step * math.max(1, math.ceil((top - lo) / step))
  if hi <= top then hi = hi + step end
  return lo, hi, step, med
end

function UI.Chart(parent)
  local ch = CreateFrame("Frame", nil, parent)
  ch.plot = CreateFrame("Frame", nil, ch)
  ch.vol = CreateFrame("Frame", nil, ch)
  ch.plot.bg = UI.Solid(ch.plot, "BACKGROUND", { 0, 0, 0, 0.25 }); ch.plot.bg:SetAllPoints()
  ch.vol.bg = UI.Solid(ch.vol, "BACKGROUND", { 0, 0, 0, 0.18 }); ch.vol.bg:SetAllPoints()
  ch.base = UI.Solid(ch.plot, "BORDER", { 1, 1, 1, 0.2 })
  ch.base:SetHeight(1); ch.base:SetPoint("BOTTOMLEFT"); ch.base:SetPoint("BOTTOMRIGHT")
  ch.msg = UI.Text(ch, "GameFontDisable", "CENTER")
  ch.msg:SetPoint("CENTER")
  ch.volLabel = UI.Text(ch, "GameFontDisableSmall", "RIGHT")
  ch.volLabel:SetPoint("RIGHT", ch.vol, "LEFT", -6, 0)
  ch.medLab = UI.Text(ch.plot, "GameFontNormalSmall", "RIGHT", C.blue)
  ch.pools = {}

  -- Hover catcher over both areas.
  ch.hit = CreateFrame("Frame", nil, ch)
  ch.hit:SetPoint("TOPLEFT", ch.plot, "TOPLEFT")
  ch.hit:SetPoint("BOTTOMRIGHT", ch.vol, "BOTTOMRIGHT")
  ch.hit:EnableMouse(true)
  ch.cross = UI.Solid(ch.hit, "OVERLAY", { 1, 1, 1, 0.22 })
  ch.cross:SetWidth(1); ch.cross:Hide()
  ch.hdot = UI.Solid(ch.hit, "OVERLAY", C.text)
  ch.hdot:SetSize(5, 5); ch.hdot:Hide()

  local function acquire(name, layer, kind, owner)
    local p = ch.pools[name]
    if not p then p = { n = 0 }; ch.pools[name] = p end
    p.n = p.n + 1
    local o = p[p.n]
    if not o then
      owner = owner or ch.plot
      if kind == "line" then
        o = owner.CreateLine and owner:CreateLine(nil, layer or "ARTWORK") or nil
        if not o then p.n = p.n - 1; return nil end
      elseif kind == "text" then
        o = UI.Text(ch, "GameFontDisableSmall")
      else
        o = owner:CreateTexture(nil, layer or "ARTWORK")
      end
      p[p.n] = o
    end
    o:ClearAllPoints()
    o:Show()
    return o
  end
  local function reset()
    for _, p in pairs(ch.pools) do
      for i = 1, #p do p[i]:Hide() end
      p.n = 0
    end
    ch.msg:Hide(); ch.medLab:Hide(); ch.volLabel:SetText("")
    ch.cross:Hide(); ch.hdot:Hide()
    ch.view = nil
  end

  local function seg(owner, x1, y1, x2, y2, color, thick, a)
    local ln = acquire("lines" .. tostring(owner == ch.vol), "ARTWORK", "line", owner)
    if not ln then return end
    ln:SetThickness(thick or 2)
    ln:SetColorTexture(color[1], color[2], color[3], a or 1)
    ln:SetStartPoint("BOTTOMLEFT", owner, x1, y1)
    ln:SetEndPoint("BOTTOMLEFT", owner, x2, y2)
  end

  function ch:SetData(spec)
    self.spec = spec
    self:Draw()
  end

  function ch:Draw()
    reset()
    local spec = self.spec
    if not spec then return end
    local W = self:GetWidth(); if not W or W <= 0 then W = 420 end
    local H = self:GetHeight(); if not H or H <= 0 then H = 220 end
    local hasVol = false
    if spec.volume then
      for _, e in ipairs(spec.points or {}) do if e.qty then hasVol = true; break end end
    end
    local legendH = (spec.overlays and #spec.overlays > 0) and 14 or 0
    local VH = hasVol and math.max(22, math.floor((H - TOP - BOTTOM) * 0.18)) or 0
    local PW = W - LEFT - RIGHT
    local PH = H - TOP - BOTTOM - legendH - (hasVol and (VH + 4) or 0)
    self.plot:ClearAllPoints()
    self.plot:SetPoint("TOPLEFT", LEFT, -(TOP + legendH))
    self.plot:SetSize(PW, math.max(10, PH))
    self.vol:ClearAllPoints()
    self.vol:SetPoint("TOPLEFT", self.plot, "BOTTOMLEFT", 0, -4)
    self.vol:SetSize(PW, math.max(1, VH))
    self.vol:SetShown(hasVol)

    if spec.message then
      self.msg:SetText(spec.message); self.msg:SetWidth(W - 40); self.msg:Show()
      return
    end
    local pts = spec.points or {}
    local from, to = spec.from, spec.to
    local n = to - from + 1
    if n < 1 or #pts == 0 then
      self.msg:SetText("No data in this period."); self.msg:Show()
      return
    end

    -- Value range from robust main prices plus overlays.
    local vals, mainVals = {}, {}
    for _, e in ipairs(pts) do
      if e.x >= from and e.x <= to and not e.odd then vals[#vals + 1] = e.price; mainVals[#mainVals + 1] = e.price end
    end
    if #vals == 0 then for _, e in ipairs(pts) do vals[#vals + 1] = e.price; mainVals[#mainVals + 1] = e.price end end
    for _, ov in ipairs(spec.overlays or {}) do
      for _, p in ipairs(ov.points) do if p.x >= from and p.x <= to then vals[#vals + 1] = p.price end end
    end
    local lo, hi, step = UI.AxisRange(vals)
    local _, _, _, med = UI.AxisRange(mainVals)
    local span = hi - lo
    local function Y(v) return math.max(0, math.min(PH, (v - lo) / span * PH)) end
    local bw = PW / n
    local function X(x) return (x - from + 0.5) * bw end

    -- Grid and y labels.
    local v = lo
    while v <= hi + step * 0.01 do
      local y = Y(v)
      if v > lo then
        local g = acquire("grid", "BORDER")
        g:SetColorTexture(1, 1, 1, 0.06)
        g:SetHeight(1)
        g:SetPoint("BOTTOMLEFT", self.plot, "BOTTOMLEFT", 0, y); g:SetPoint("BOTTOMRIGHT", self.plot, "BOTTOMRIGHT", 0, y)
      end
      local t = acquire("ylab", nil, "text")
      t:SetPoint("RIGHT", self.plot, "BOTTOMLEFT", -6, y)
      t:SetText(v == 0 and "0" or ns.Short(v))
      v = v + step
    end

    -- Columns / bars, ticks and volume.
    local gap = bw >= 5 and 1 or 0
    local cw = math.max(1, bw - 2 * gap)
    local bars = spec.style == "bars"
    local maxQ = 0
    for _, e in ipairs(pts) do if e.qty and e.qty > maxQ and e.x >= from and e.x <= to then maxQ = e.qty end end
    local byx = {}
    for _, e in ipairs(pts) do
      if e.x >= from and e.x <= to then
        byx[e.x] = e
        local x0 = (e.x - from) * bw + gap
        local col = acquire("cols", "BACKGROUND")
        local h = math.max(1, Y(e.price))
        col:SetPoint("BOTTOMLEFT", self.plot, "BOTTOMLEFT", x0, 0)
        col:SetSize(cw, h)
        local dim = e.est and 0.35 or 1
        if e.odd then col:SetColorTexture(C.odd[1], C.odd[2], C.odd[3], (bars and 0.6 or 0.3) * dim)
        elseif e.price > hi then col:SetColorTexture(1, 0.35, 0.2, (bars and 0.9 or 0.35) * dim)
        else col:SetColorTexture(C.gold[1], C.gold[2], C.gold[3], (bars and 0.85 or 0.13) * dim) end
        if e.low and e.low < e.price * 0.97 then
          local tk = acquire("ticks", "OVERLAY")
          local tw = math.min(cw, 12)
          tk:SetSize(tw, 2)
          tk:SetPoint("CENTER", self.plot, "BOTTOMLEFT", X(e.x), math.max(1, Y(e.low)))
          if e.thin then tk:SetColorTexture(C.orange[1], C.orange[2], C.orange[3], 1) else tk:SetColorTexture(1, 1, 1, 0.75) end
        end
        if hasVol and e.qty and maxQ > 0 then
          local vb = acquire("vbars", "ARTWORK", nil, self.vol)
          vb:SetPoint("BOTTOMLEFT", self.vol, "BOTTOMLEFT", x0, 0)
          vb:SetSize(cw, math.max(1, e.qty / maxQ * VH))
          vb:SetColorTexture(C.volume[1], C.volume[2], C.volume[3], e.est and 0.22 or 0.6)
        end
      end
    end
    if hasVol then self.volLabel:SetText(maxQ >= 10000 and (math.floor(maxQ / 1000) .. "k") or tostring(maxQ)) end

    -- Median line.
    if med then
      local y = Y(med)
      local m = acquire("med", "OVERLAY")
      m:SetColorTexture(C.blue[1], C.blue[2], C.blue[3], 0.7)
      m:SetHeight(1)
      m:SetPoint("BOTTOMLEFT", self.plot, "BOTTOMLEFT", 0, y); m:SetPoint("BOTTOMRIGHT", self.plot, "BOTTOMRIGHT", 0, y)
      self.medLab:ClearAllPoints()
      self.medLab:SetPoint("BOTTOMRIGHT", self.plot, "BOTTOMRIGHT", -4, math.min(PH - 12, y + 2))
      self.medLab:SetText("median " .. ns.Short(med))
      self.medLab:Show()
    end

    -- Overlay lines (other houses), drawn under the main line, with a legend above the plot.
    local lx = 0
    local function legend(label, color)
      local sw = acquire("legend", "OVERLAY", nil, self)
      sw:SetColorTexture(color[1], color[2], color[3], 1)
      sw:SetSize(10, 3)
      sw:SetPoint("TOPLEFT", self, "TOPLEFT", LEFT + lx, -(TOP + 5))
      local lt = acquire("legendText", nil, "text")
      lt:SetPoint("LEFT", sw, "RIGHT", 4, 0)
      lt:SetText(label)
      lx = lx + 14 + (lt:GetStringWidth() or (#label * 6)) + 12
    end
    if legendH > 0 and spec.mainLabel then legend(spec.mainLabel, C.gold) end
    for _, ov in ipairs(spec.overlays or {}) do
      local prev
      for _, p in ipairs(ov.points) do
        if p.x >= from and p.x <= to then
          local cx, cy = X(p.x), Y(p.price)
          if prev then seg(self.plot, prev[1], prev[2], cx, cy, ov.color, 1.5, 0.85) end
          prev = { cx, cy }
        end
      end
      legend(ov.label, ov.color)
    end

    -- Main line and dots.
    local prev
    local dots = bw >= 6 or spec.gaps
    for _, e in ipairs(pts) do
      if e.x >= from and e.x <= to then
        local cx, cy = X(e.x), Y(e.price)
        if not e.odd then
          if prev and not bars and not (spec.gaps and e.x - prev[3] > 1) then
            local est = e.est or prev[4]
            seg(self.plot, prev[1], prev[2], cx, cy, C.gold, est and 1.5 or 2, est and 0.4 or 1)
          end
          prev = { cx, cy, e.x, e.est }
        end
        if ((dots and not bars) or e.odd) and not e.est then
          local d = acquire("dots", "OVERLAY")
          d:SetSize(e.odd and 5 or 4, e.odd and 5 or 4)
          d:SetPoint("CENTER", self.plot, "BOTTOMLEFT", cx, cy)
          if e.odd then d:SetColorTexture(C.odd[1], C.odd[2], C.odd[3], 1) else d:SetColorTexture(C.gold[1], C.gold[2], C.gold[3], 1) end
        end
      end
    end

    -- X labels: up to five, spread evenly.
    local count = math.min(5, n)
    for k = 0, count - 1 do
      local x = from + (count > 1 and math.floor(k * (n - 1) / (count - 1) + 0.5) or 0)
      local t = acquire("xlab", nil, "text")
      local px = X(x)
      if k == 0 then t:SetPoint("TOPLEFT", self.plot, "BOTTOMLEFT", math.max(0, px - 14), -(hasVol and VH + 6 or 2))
      elseif k == count - 1 and count > 1 then t:SetPoint("TOPRIGHT", self.plot, "BOTTOMRIGHT", 0, -(hasVol and VH + 6 or 2))
      else t:SetPoint("TOP", self.plot, "BOTTOMLEFT", px, -(hasVol and VH + 6 or 2)) end
      t:SetText(spec.labelX and spec.labelX(x) or tostring(x))
    end

    self.view = { from = from, to = to, n = n, bw = bw, byx = byx, med = med, Y = Y, X = X, PH = PH, hasVol = hasVol, VH = VH }
  end

  -- Hover: crosshair, a dot on the price and the caller's tooltip.
  ch.hit:SetScript("OnLeave", function(self) ch.cross:Hide(); ch.hdot:Hide(); ch.hover = nil; GameTooltip:Hide() end)
  ch.hit:SetScript("OnUpdate", function(self)
    local v = ch.view
    if not v or not self:IsMouseOver() then return end
    local x = GetCursorPosition() / self:GetEffectiveScale() - (self:GetLeft() or 0)
    local i = math.max(0, math.min(v.n - 1, math.floor(x / v.bw)))
    if i == ch.hover then return end
    ch.hover = i
    local px = v.from + i
    local cx = v.X(px)
    ch.cross:ClearAllPoints()
    ch.cross:SetPoint("TOP", ch.plot, "TOPLEFT", cx, 0)
    ch.cross:SetPoint("BOTTOM", v.hasVol and ch.vol or ch.plot, "BOTTOMLEFT", cx, 0)
    ch.cross:Show()
    local e = v.byx[px]
    if e then
      ch.hdot:ClearAllPoints(); ch.hdot:SetPoint("CENTER", ch.plot, "BOTTOMLEFT", cx, v.Y(e.price)); ch.hdot:Show()
    else
      ch.hdot:Hide()
    end
    local ovs = {}
    for _, ov in ipairs(ch.spec.overlays or {}) do
      for _, p in ipairs(ov.points) do
        if p.x == px then ovs[#ovs + 1] = { label = ov.label, color = ov.color, price = p.price, p = p } end
      end
    end
    GameTooltip:SetOwner(self, "ANCHOR_CURSOR")
    if ch.spec.onHover then ch.spec.onHover(GameTooltip, px, e, ovs, v) end
    GameTooltip:Show()
  end)
  ch:SetScript("OnSizeChanged", function(self) if self.spec then self:Draw() end end)
  return ch
end
