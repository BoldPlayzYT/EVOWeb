-- The server name on the battle loading screen.
local M = {}
local NAMES_FILE = 'Config/evo-server-names.json'
local trace, remoteServer = function() end, function() return nil end
local labels = setmetatable({}, {__mode = 'k'})
local lastPanel

local function readJson(file)
  local f = io.open(Global._ProjectPersistentDownloadDir .. file, 'r')
  if not f then return {} end
  local text = f:read('*a'); f:close()
  local ok, data = pcall(require('Json.json').decode, text)
  return ok and type(data) == 'table' and data or {}
end

local function writeJson(file, data)
  Global.g_luaMgr:CreateDir(Global._ProjectPersistentDownloadDir .. 'Config')
  local f = io.open(Global._ProjectPersistentDownloadDir .. file, 'w')
  if f then f:write(require('Json.json').encode(data)); f:close() end
end

function M.install(traceFn, remoteFn)
  trace, remoteServer = traceFn, remoteFn
end

function M.cachedName()
  local addr = remoteServer()
  return addr and readJson(NAMES_FILE)[addr] or nil
end

-- WBP_BattleLoading_m.txt_chinese is a mainland-only image (shown when not PlatformMgr.IsOverSea(); without the
-- SDK that is always the case here) whose texture is absent, so it drew as a grey plate. The overseas build hid
-- it; we hide it too and put the server name (GameInfo.name from SStartGame) in its place.
local function showName(panel)
  local image = panel.txt_chinese
  if not image then return end
  image:SetVisibility(ESlateVisibility.Collapsed)
  local name = WarChooseMgr.currentGameName
  if not remoteServer() or require('EVOLocalSession').active then name = nil end
  local label = labels[panel]
  if not label then
    label = NewObject(UE4.UTextBlock, panel)
    local slot = image:GetParent():AddChildToCanvas(label)
    local from = image.Slot
    slot:SetAnchors(from:GetAnchors())
    slot:SetPosition(from:GetPosition())
    slot:SetSize(from:GetSize())
    slot:SetAlignment(from:GetAlignment())
    local font = panel.txt_tips.Font
    font.Size = 46
    label:SetFont(font)
    local color = label.ColorAndOpacity
    color.SpecifiedColor, color.ColorUseRule = UE4.FLinearColor(1, 1, 1, 1), UE4.ESlateColorStylingMode.UseColor_Specified
    label:SetColorAndOpacity(color)
    label:SetShadowOffset(UE4.FVector2D(2, 2))
    label:SetShadowColorAndOpacity(UE4.FLinearColor(0, 0, 0, 0.75))
    label:SetJustification(UE4.ETextJustify.Left)
    labels[panel] = label
  end
  label:SetText(name or '')
  label:SetVisibility(name and name ~= '' and ESlateVisibility.HitTestInvisible or ESlateVisibility.Collapsed)
end

function M.patchLoading(module)
  local show = module.OnShow
  function module:OnShow(...)
    show(self, ...)
    lastPanel = self
    local ok, err = pcall(showName, self)
    if not ok then trace('LOADING server name failed: ' .. tostring(err)) end
  end
end

-- The replacement BS repeats its GameInfo in SSelectGame after login; in battle it only carries the name, so the
-- message is taken here before WarChooseMgr:OnSSelectGame (registered at Init) sees it.
local function onServerName(msg)
  local name = msg.gameInfo and msg.gameInfo.name
  if not name or name == '' then return end
  local names = readJson(NAMES_FILE)
  if names[remoteServer()] ~= name then
    names[remoteServer()] = name
    writeJson(NAMES_FILE, names)
  end
  WarChooseMgr.currentGameName = name
  if WarChooseMgr.gameInfo then WarChooseMgr.gameInfo.name = name end
  trace('SERVER name ' .. name)
  if lastPanel and UE4.UKismetSystemLibrary.IsValid(lastPanel) then
    local ok, err = pcall(showName, lastPanel)
    if not ok then trace('LOADING server name failed: ' .. tostring(err)) end
  end
end

function M.patchWarChoose()
  local notify = SSelectGame.Notify
  SSelectGame.Notify = function(sid, msg, ...)
    if OnlineMgr.IsInBattle and remoteServer() and not require('EVOLocalSession').active then
      local ok, err = pcall(onServerName, msg)
      if not ok then trace('SERVER name failed: ' .. tostring(err)) end
      return
    end
    return notify(sid, msg, ...)
  end
end

M.showName = showName

return M
