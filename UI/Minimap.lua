-- Minimap button: left-click toggles the window, right-click opens settings, drag to move.

local ADDON, ns = ...
local UI = ns.UI

local btn

local function Position()
  local a = math.rad((UI.Opt("minimap") or {}).angle or 200)
  local r = ((Minimap:GetWidth() or 140) / 2) + 6
  btn:ClearAllPoints()
  btn:SetPoint("CENTER", Minimap, "CENTER", math.cos(a) * r, math.sin(a) * r)
end

local function Tip(tt)
  tt:SetText("Price History", 1, 0.82, 0)
  tt:AddDoubleLine("Data", ns.UseFeed() and UI.SnapLabel() or "Your Auctionator scans", 0.8, 0.8, 0.8, 1, 1, 1)
  local ideas = ns.Market.Peek()
  if ideas then tt:AddDoubleLine("Flip ideas", tostring(#ideas), 0.8, 0.8, 0.8, 1, 1, 1) end
  local nxt = ns.HAS_FEED and ns.NextData()
  if nxt then
    local left = nxt - time()
    tt:AddDoubleLine("New data", left > 0 and ("in " .. UI.Countdown(left)) or "probably here; /reload", 0.8, 0.8, 0.8, 1, 1, 1)
  end
  tt:AddLine(" ")
  tt:AddLine("Left-click: open or close   Right-click: settings   Drag: move", 0.5, 0.5, 0.5, true)
end

local function Build()
  if btn or not Minimap then return end
  btn = CreateFrame("Button", "PriceHistoryMinimapButton", Minimap)
  btn:SetSize(31, 31)
  btn:SetFrameStrata("MEDIUM")
  btn:SetFrameLevel(8)
  btn:RegisterForClicks("LeftButtonUp", "RightButtonUp")
  btn:RegisterForDrag("LeftButton")
  btn:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")
  local bg = btn:CreateTexture(nil, "BACKGROUND")
  bg:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
  bg:SetSize(20, 20); bg:SetPoint("TOPLEFT", 7, -5)
  local icon = btn:CreateTexture(nil, "ARTWORK")
  icon:SetTexture(UI.ICON)
  icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
  icon:SetSize(18, 18); icon:SetPoint("TOPLEFT", 7, -6)
  local border = btn:CreateTexture(nil, "OVERLAY")
  border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
  border:SetSize(53, 53); border:SetPoint("TOPLEFT")
  btn:SetScript("OnClick", function(_, button)
    if button == "RightButton" then UI.Open(nil, "settings") else UI.Toggle() end
  end)
  btn:SetScript("OnEnter", function(self) UI.ShowTip(self, Tip, "ANCHOR_LEFT") end)
  btn:SetScript("OnLeave", UI.HideTip)
  btn:SetScript("OnDragStart", function(self)
    self:SetScript("OnUpdate", function()
      local mx, my = Minimap:GetCenter()
      local cx, cy = GetCursorPosition()
      local s = Minimap:GetEffectiveScale()
      if not (mx and cx) then return end
      UI.Opt("minimap").angle = math.deg(math.atan2(cy / s - my, cx / s - mx))
      Position()
    end)
  end)
  btn:SetScript("OnDragStop", function(self) self:SetScript("OnUpdate", nil) end)
  Position()
end

function UI.SetMinimap(show)
  local m = UI.Opt("minimap")
  m.hide = not show or nil
  if show then Build(); if btn then btn:Show() end elseif btn then btn:Hide() end
end

ns.On("READY", function()
  if not (UI.Opt("minimap") or {}).hide then Build() end
end)

UI.RegisterSetting({ section = "Window", sectionOrder = 40, kind = "toggle", order = 20, label = "Minimap button",
  get = function() return not UI.Opt("minimap").hide end, set = function(v) UI.SetMinimap(v) end })
