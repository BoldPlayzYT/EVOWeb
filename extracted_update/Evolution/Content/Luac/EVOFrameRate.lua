-- «Макс. частота кадров» gets a fifth option «120» (mobileSettings 26 = 4). Values 0..3 keep the original 24/30/45/60.
-- The native UFPSManager applies the target only while the screen is touched and falls back to its Init(30) when idle.
local F = {}
F.trace = function() end
F.VALUE = 4
F.FPS = 120

local function selected()
  return SettingMgr:GetMobileSettingByType(MobileSettingType.FrameNumberSetting) == F.VALUE
end

function F.patchSettingMgr(mgr)
  local recover = mgr.RecoverPlayerSetFps
  function mgr:RecoverPlayerSetFps()
    if selected() then return self:SetMaxFps(F.FPS) end
    return recover(self)
  end
  local need = mgr.NeedInBattleSetting
  function mgr:NeedInBattleSetting(typeId, value)
    if typeId == MobileSettingType.FrameNumberSetting and tonumber(value) == F.VALUE then return self:SetMaxFps(F.FPS) end
    return need(self, typeId, value)
  end
end

local function copySlot(from, to)
  to:SetPadding(from.Padding)
  to:SetHorizontalAlignment(from.HorizontalAlignment)
  to:SetVerticalAlignment(from.VerticalAlignment)
end

function F.buildOption(panel)
  local name = 'ckb_' .. MobileSettingType.FrameNumberSetting
  local src = panel[name .. '_' .. (F.VALUE - 1)]
  if not src or panel[name .. '_' .. F.VALUE] then return end
  local srcBox, srcSize = src:GetParent(), src:GetContent()
  local srcText = srcSize:GetContent()
  local row = srcBox:GetParent()
  local outer = panel.Object or panel
  local box = NewObject(UE4.UHorizontalBox, outer)
  local ckb = NewObject(UE4.UCheckBox, outer)
  local size = NewObject(UE4.USizeBox, outer)
  local text = NewObject(UE4.UTextBlock, outer)
  ckb.WidgetStyle = src.WidgetStyle
  size:SetWidthOverride(srcSize.WidthOverride)
  text:SetFont(srcText.Font)
  text:SetColorAndOpacity(srcText.ColorAndOpacity)
  text:SetShadowOffset(srcText.ShadowOffset)
  text:SetShadowColorAndOpacity(srcText.ShadowColorAndOpacity)
  text:SetText(tostring(F.FPS))
  copySlot(srcText.Slot, size:SetContent(text))
  ckb:SetContent(size)
  local ckbSlot = box:AddChildToHorizontalBox(ckb)
  copySlot(src.Slot, ckbSlot)
  ckbSlot:SetSize(src.Slot.Size)
  local boxSlot = row:AddChildToHorizontalBox(box)
  copySlot(srcBox.Slot, boxSlot)
  boxSlot:SetSize(srcBox.Slot.Size)
  panel[name .. '_' .. F.VALUE] = ckb
  F.trace('FPS option ' .. F.FPS .. ' added')
  return ckb
end

function F.patchSettingPanel(module)
  local init = module.OnInit
  function module:OnInit(...)
    local ok, err = pcall(F.buildOption, self)
    if not ok then F.trace('FPS option failed: ' .. tostring(err)) end
    return init(self, ...)
  end
end

return F
