-- Local frontend adapter. Retain shipped bytecode and its widgets/resources.
local M = {}
local LOCAL_GAME_ID = 900001
local function trace(s)
  local f = io.open('/sdcard/Android/data/com.ylhy.evoos.and/files/evo-local-frontend.txt', 'a')
  if f then f:write(tostring(s) .. '\n'); f:close() end
  UnLua.Log('[EVOLocal] ' .. tostring(s))
end

local function profilePath()
  return Global._ProjectPersistentDownloadDir .. 'Config/evo-local-profile.json'
end

local function readConfigLine(name)
  local f = io.open(Global._ProjectPersistentDownloadDir .. 'Config/' .. name, 'r')
  if not f then return nil end
  local line = f:read('*l'); f:close()
  return line and line:match('^%s*(.-)%s*$') or ''
end

local buildConfig = (function()
  local ok, cfg = pcall(require, 'EVOBuildConfig')
  return ok and type(cfg) == 'table' and cfg or {}
end)()

local account = buildConfig.gsUrl and require('EVOAccount') or nil
if account then
  account.url = buildConfig.gsUrl
  account.trace = trace
  account.legacyRoleId = buildConfig.forceRole and buildConfig.roleId or nil
  account.cloud = require('EVOCloudSettings')
  account.cloud.trace = trace
end

-- Battle server address: Res/Config/evo-remote-bs.txt, else the address baked in at build time.
local function remoteServer()
  local line = readConfigLine('evo-remote-bs.txt')
  if line and line ~= '' then return line end
  return buildConfig.remoteBs
end

-- Stable per-install role id. Test devices pin it in evo-role-id.txt; a fresh install picks a random one
-- once and stores it there.
local function roleId()
  if account and account.roleId() then return account.roleId() end
  if buildConfig.forceRole and buildConfig.roleId then return buildConfig.roleId end
  local id = math.tointeger(tonumber(readConfigLine('evo-role-id.txt')))
  if id then return id end
  if buildConfig.roleId then return buildConfig.roleId end
  math.randomseed(os.time() + math.floor(UE4.UGameplayStatics.GetAccurateRealTime() * 1000))
  id = math.random(100000, 2000000000)
  Global.g_luaMgr:CreateDir(Global._ProjectPersistentDownloadDir .. 'Config')
  local f = io.open(Global._ProjectPersistentDownloadDir .. 'Config/evo-role-id.txt', 'w')
  if f then f:write(tostring(id)); f:close() end
  trace('NEW role id ' .. id)
  return id
end

-- Per-install secret sent with the RoleId; the server binds it to the RoleId on the first join.
local function installSecret()
  local secret = readConfigLine('evo-secret.txt')
  if secret and secret:match('^%x+$') then return secret end
  math.randomseed(os.time() + math.floor(UE4.UGameplayStatics.GetAccurateRealTime() * 1000003))
  local parts = {}
  for i = 1, 4 do parts[i] = string.format('%08x', math.random(0, 0x7fffffff)) end
  secret = table.concat(parts)
  Global.g_luaMgr:CreateDir(Global._ProjectPersistentDownloadDir .. 'Config')
  local f = io.open(Global._ProjectPersistentDownloadDir .. 'Config/evo-secret.txt', 'w')
  if f then f:write(secret); f:close() end
  return secret
end

local function readProfile()
  local f = io.open(profilePath(), 'r')
  if not f then return nil end
  local raw = f:read('*a'); f:close()
  return require('Json.json').decode(raw)
end

-- The character's look for the replacement BS (there is no GS to hold roles): -look-<man>-<cfg>-<hair>-<hairColor>-<skin>.
local function lookSuffix()
  local ok, p = pcall(readProfile)
  if not ok or type(p) ~= 'table' or not p.createRoleCfgId then return '' end
  local function n(v) return tostring(math.tointeger(tonumber(v)) or 0) end
  return '-look-' .. (p.modelSex and '1' or '0') .. '-' .. n(p.createRoleCfgId) .. '-' .. n(p.hairStyleId)
    .. '-' .. n(p.hairColorId) .. '-' .. n(p.skinColorId)
end

-- The BS sends a monster killer as its MonsterCfg id; it arrives as a string, which the shipped panels print as is.
local function monsterName(id)
  local cfg = tonumber(id) and MonsterCfg:Get(tonumber(id))
  return cfg and Utils.GetMultLanguageString(cfg.name) or nil
end

-- The nickname for the BS, hex UTF-8 so any characters survive the URL: -name-<hex>.
local function nameSuffix()
  local name = RoleMgr._roleInfo and RoleMgr._roleInfo.basicInfo.name
  if type(name) ~= 'string' or name == '' then return '' end
  return '-name-' .. name:sub(1, 64):gsub('.', function(c) return string.format('%02x', c:byte()) end)
end

local function coverRestoration()
  local parent = UIWidgetMgr.GetWidgetCanvasParent()
  local image = NewObject(UE4.UImage, parent)
  image:SetColorAndOpacity(UE4.FLinearColor(0, 0, 0, 1))
  local slot = parent.m_parent:AddChildToCanvas(image)
  local anchors = slot:GetAnchors()
  anchors.Minimum, anchors.Maximum = UE4.FVector2D(0, 0), UE4.FVector2D(1, 1)
  slot:SetAnchors(anchors); slot:SetOffsets(UE4.FMargin()); slot:SetZOrder(900)
  local text = NewObject(UE4.UTextBlock, parent)
  Utils.SetTextBlockText(text, 'Загрузка лобби…')
  local textSlot = parent.m_parent:AddChildToCanvas(text)
  local center = textSlot:GetAnchors()
  center.Minimum, center.Maximum = UE4.FVector2D(0.5, 0.5), UE4.FVector2D(0.5, 0.5)
  textSlot:SetAnchors(center); textSlot:SetAlignment(UE4.FVector2D(0.5, 0.5))
  textSlot:SetAutoSize(true); textSlot:SetZOrder(901)
  M.restorationCover = {image, text}
end

local function uncoverRestoration()
  if not M.restorationCover then return end
  for _, widget in ipairs(M.restorationCover) do widget:RemoveFromParent() end
  M.restorationCover = nil
end

local workarounds = require('EVOWorkarounds')
workarounds.trace = trace
-- Public builds (make_local_frontend.py --public) ship without EVODevTools, the debug-Lua channel and server mode.
local public = buildConfig.public == true
local devTools = not public and require('EVODevTools') or nil
if devTools then devTools.trace = trace end
local accessKey = require('EVOAccessKey')
accessKey.trace = trace
local frameRate = require('EVOFrameRate')
frameRate.trace = trace
local perfLog = require('EVOPerfLog')
perfLog.trace = trace
local serverName = require('EVOServerName')
serverName.install(trace, remoteServer)
local function localName()
  return serverName.cachedName() or 'Local server'
end

-- A fresh install has no Config/evo-original-logo.png; the adapter carries it as base64 (EVOLogoData).
local function ensureLogoFile(path)
  local f = io.open(path, 'rb')
  if f then f:close(); return end
  local chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'
  local index = {}
  for i = 1, #chars do index[chars:byte(i)] = i - 1 end
  local data, out, bits, count = require('EVOLogoData'), {}, 0, 0
  for i = 1, #data do
    local v = index[data:byte(i)]
    if v then
      bits, count = ((bits << 6) | v) & 0xFFFFFF, count + 6
      if count >= 8 then
        count = count - 8
        out[#out + 1] = string.char((bits >> count) & 0xFF)
      end
    end
  end
  Global.g_luaMgr:CreateDir(Global._ProjectPersistentDownloadDir .. 'Config')
  f = io.open(path, 'wb')
  if f then f:write(table.concat(out)); f:close(); trace('WROTE original logo from adapter data') end
end

local function restoreLogo(panel)
  local ok, failure = pcall(function()
    ensureLogoFile(Global._ProjectPersistentDownloadDir .. 'Config/evo-original-logo.png')
    local texture = UE4.UKismetRenderingLibrary.ImportFileAsTexture2D(Global.g_gameInstance,
      Global._ProjectPersistentDownloadDir .. 'Config/evo-original-logo.png')
    assert(texture, 'Original logo PNG could not be imported')
    local function walk(widget)
      if not widget then return false end
      local name = widget:GetName()
      if name:find('ImageGlobal', 1, true) then
        widget:SetBrushFromTexture(texture, false)
        panel._localLogoTexture = texture
        trace('RESTORED original logo in ' .. name)
        return true
      end
      local container = widget:Cast(UE4.UPanelWidget)
      if container then
        local children = container:GetAllChildren()
        for i = 1, children:Length() do if walk(children:Get(i)) then return true end end
      end
      return false
    end
    assert(walk(panel.Object.WidgetTree.RootWidget), 'Logo widget not found')
  end)
  if not ok then trace('Logo restore: ' .. tostring(failure)) end
end

local function enterLobby(p)
  trace('BEGIN local profile restore: ' .. p.name)
  local info = SRoleInfo:New()
  info.basicInfo.userId, info.basicInfo.roleId = 'local', roleId()
  info.basicInfo.name = p.name
  info.basicInfo.modelIsMan = p.modelSex
  info.basicInfo.sex = p.modelSex and SexType.Man or SexType.Woman
  info.basicInfo.level, info.level = 1, 1
  info.basicInfo.countryId = p.countryId
  info.createRoleCfgId, info.curRoleId = p.createRoleCfgId, p.createRoleCfgId
  info.hairStyleId, info.hairColorId, info.skinColorId = p.hairStyleId, p.hairColorId, p.skinColorId
  local cfg = CreateRoleCfg:Get(p.createRoleCfgId)
  for _, id in ipairs({cfg.faceId, cfg.cloth, cfg.pants, cfg.shoes, p.hairStyleId}) do
    if id and id > 0 then info.clothIds:add(id); info.curClothIds:add(id) end
  end
  for id, cfg1 in pairs(PersonaliseCfg) do
    if type(id) == 'number' and cfg1.isAutoUnlock then
      if cfg1.type == ItemType.HeadPortrait and (info.basicInfo.avatarId == 0 or id < info.basicInfo.avatarId) then info.basicInfo.avatarId = id end
      if cfg1.type == ItemType.HeadFrame and (info.basicInfo.frameId == 0 or id < info.basicInfo.frameId) then info.basicInfo.frameId = id end
    end
  end
  RoleMgr._roleInfo = info
  if devTools then devTools.enableGm() end
  RoleMgr:InitClothMap()
  local serverInfo = SGsServerInfo:New()
  serverInfo.serverId, serverInfo.time, serverInfo.serverOpenTime = 1, os.time(), os.time()
  ShopMgr:OnServerInfo(0, serverInfo)
  ChargeMgr.chargeInfo = SChargeInfo:New()
  local ladder = SLadderInfo:New()
  ladder.ladderInfo.season, ladder.ladderInfo.level = 1, 1
  BattlePassMgr:OnLadderInfo(0, ladder)
  CreateRoleMgr.isCreateRole = false
  OnlineMgr.m_bConnectGs, OnlineMgr.IsLogin = true, false
  trace('SHOW original lobby')
  UIWidgetMgr.Hide('WBP_Rotating_loading_m')
  Global.HallWorld:Show()
  Utils.Delay(M, 0.25, function() UIWidgetMgr.JumpTo('WBP_Main_m', 1) end)
end

local unknownRequests = {}
local function localGame(request)
  local info = GamePlayInfo:New()
  local mode = Consts.NOVICE_DEFAULT_MODE
  for id, cfg in pairs(ZhanjuModeCfg) do
    if type(id) == 'number' and cfg.modeJoinType == ZhanJuJoinType.modeStandard
      and (not request or (cfg.modeType == request.modeType and cfg.teamType == request.teamType)) then
      mode = id; break
    end
  end
  info.gameInfo.gameId, info.gameInfo.mode = LOCAL_GAME_ID, mode
  info.gameInfo.name, info.gameInfo.ip = localName(), '127.0.0.1'
  info.gameInfo.dsPort, info.gameInfo.regionId = 0, WarChooseMgr.selectRegion
  info.gameEndTime, info.maxPlayerNum, info.onlinePlayerNum = os.time() + 604800, 1, 0
  return info
end

-- Troop, friend and troop-chat requests were GS messages; with no GS they go to the replacement BS while
-- in a remote battle (experiments/bs-server/EVOTroop.lua).
local BS_FORWARD = {'CCreateTroop', 'CInviteRole', 'CHandleTroopInvite', 'CApplyToTroop', 'CHandleRoleApply',
  'CRefuseAllTroop', 'CTroopOperateCMD', 'CGetRoleTroopStatus', 'CGetFriendByIds', 'CChatMsg'}
local bsForward
local function forwardToBs(id)
  if not bsForward then
    bsForward = {}
    for _, name in ipairs(BS_FORWARD) do
      local cls = rawget(_G, name)
      if cls then bsForward[cls:GetTypeId()] = name end
    end
  end
  return bsForward[id] and OnlineMgr.IsInBattle and remoteServer() and not require('EVOLocalSession').active
end

local function localSend(msg)
  local id = msg:GetTypeId()
  if forwardToBs(id) then
    OnlineMgr:SendBs(msg)
  elseif id == Ping_Pong:GetTypeId() then
    Utils.Delay(M, 0.01, function() Ping_Pong.Notify(0, Ping_Pong:New()) end)
  elseif id == CGetServerList:GetTypeId() then
    local response = SGetServerList:New()
    response.games:add(localGame(msg))
    response.totalPageNum, response.pageIndex = 1, 1
    Utils.Delay(M, 0.01, function()
      WarChooseMgr:OnSGetServerList(0, response)
      trace('LOCAL game server list delivered')
    end)
  elseif id == CGetRecommendRoomGame:GetTypeId() then
    local response = SGetRecommendRoomGame:New()
    response.game = localGame(msg)
    Utils.Delay(M, 0.01, function() WarChooseMgr:OnSGetRecommendRoomGame(0, response) end)
  elseif (id == CStartGame:GetTypeId() or id == CStartRoomGame:GetTypeId()) and remoteServer() and account and not M.gsPortal then
    account.play(function(portal)
      M.gsPortal = portal
      local ok, failure = xpcall(localSend, debug.traceback, msg)
      if not ok then trace(failure) end
      M.gsPortal = nil
    end)
  elseif (id == CStartGame:GetTypeId() or id == CStartRoomGame:GetTypeId()) and remoteServer() then
    local host, port = remoteServer():match('^([^:]+):(%d+)$')
    local response = SStartGame:New()
    response.code = SStartGame.Success
    response.gameInfo = localGame(msg).gameInfo
    response.gameInfo.ip, response.gameInfo.dsPort = host, tonumber(port)
    response.enterCode = 'local'
    CLoginMgr.m_sessionKey = CLoginMgr.m_sessionKey or 'local'
    trace('REMOTE battle server ' .. tostring(host) .. ':' .. tostring(port))
    local world = Global.BattleWorld
    if not rawget(world, 'OpenLevel') then
      -- The replacement BS reads the role from the UE URL portal; see experiments/bs-server/EVOServer.lua.
      local open = world.OpenLevel
      world.OpenLevel = function(self, url)
        if url:find('?RoleId=', 1, true) and not url:find('#', 1, true) then
          if M.travelPortal then
            url = url .. M.travelPortal
          else
            url = url .. '#evo-role-' .. tostring(RoleMgr:GetRoleId()) .. '-' .. installSecret() .. accessKey.portalSuffix() .. lookSuffix() .. nameSuffix()
          end
        end
        trace('REMOTE travel ' .. url:gsub('(#evo%-role%-%d+)%-.*$', '%1-***'))
        return open(self, url)
      end
    end
    local portal = M.gsPortal
    Utils.Delay(M, 0.01, function()
      M.travelPortal = portal
      WarChooseMgr:OnSStartGame(0, response)
    end)
  elseif id == CChangeSetLayoutInfo:GetTypeId() then
    Utils.Delay(M, 0.01, function() SChangeSetLayoutInfo.Notify(0, SChangeSetLayoutInfo:New()) end)
  elseif id == CGetCloudVersionId:GetTypeId() then
    local response = SGetCloudVersionId:New()
    response.versionId = SettingMgr:JsonToLayoutInfo(Global.g_luaMgr:GetIni(SettingMgr.LayoutSection, msg.cloudId)).versionId
    Utils.Delay(M, 0.01, function() SGetCloudVersionId.Notify(0, response) end)
  elseif id == CCreateRole:GetTypeId() and account then
    account.createRole(msg, function(p)
      trace('SAVED account character')
      Utils.Delay(M, 0.1, function()
        local ok, failure = xpcall(function() enterLobby(p) end, debug.traceback)
        if not ok then trace(failure) end
      end)
    end)
  elseif id == CCreateRole:GetTypeId() then
    local p = {}
    for _, key in ipairs({'name','modelSex','createRoleCfgId','hairStyleId','hairColorId','skinColorId','countryId'}) do p[key] = msg[key] end
    Global.g_luaMgr:CreateDir(Global._ProjectPersistentDownloadDir .. 'Config')
    local f, err = io.open(profilePath(), 'w')
    assert(f, err)
    f:write(require('Json.json').encode(p)); f:close()
    trace('SAVED local character: ' .. p.name)
    Utils.Delay(M, 0.1, function()
      local ok, failure = xpcall(function() enterLobby(p) end, debug.traceback)
      if not ok then trace(failure) end
    end)
  else
    if not unknownRequests[id] then
      unknownRequests[id] = true
      local label = tostring(id)
      for key, value in pairs(_G) do
        if value == getmetatable(msg) then label = tostring(key) .. ' (' .. label .. ')'; break end
      end
      trace('UNHANDLED local request ' .. label)
    end
  end
end

function M.loaded(module, name)
  trace('LOADED ' .. name)
  if name == 'Update.Update' then
    function CUpdate:Update()
      if self._localStarted then return end
      self._localStarted = true
      self.m_shouldUpdateSize, self.m_hadFinishPaksSize = 0, 0
      self.m_bStartApp, self.CheckVersionError = false, false
      local json = require('Json.json')
      self.m_saveVersion = json.decode(Global.g_luaMgr:GetFileContent(Global._LuaSrcPath .. 'Client/Version/version.txt', true))
      PlatformMgr.m_bHasSdk = false
      trace('LOCAL resource check complete: ' .. self.m_saveVersion.version)
      local function finish()
        Utils.Delay(self, 0.1, function()
          EventMgr:TriggerEvent(CUpdate.FinishEventKey, true)
        end)
      end
      if not account then return finish() end
      local updater = require('EVOUpdate')
      updater.trace = trace
      updater.check(buildConfig.gsUrl, buildConfig.updateChannel, function(restart)
        if restart then updater.restart() else finish() end
      end)
    end
    do
      function CUpdate.Repair()
        local updater = require('EVOUpdate')
        updater.trace = trace
        updater.reset()
      end
    end
  elseif name == 'Setting.SettingMgr' then
    frameRate.patchSettingMgr(SettingMgr)
  elseif name == 'Setting.UI.setting_mPanel' then
    frameRate.patchSettingPanel(module)
    if account then
      local init = module.OnInit
      function module:OnInit(...)
        local result = init(self, ...)
        local panel = self
        pcall(function() panel.btn_logout.OnClicked:Clear() end)
        panel.btn_logout.OnClicked:Add(panel, function()
          WidgetMgr:ShowMessageBox({Utils.GetString(828)}, WidgetMgr._OKCANCEL, panel, function()
            account.signOut()
            Utils.Delay(M, 0.5, function()
              if not pcall(Utils.Restart) then Utils.QuitGame() end
            end)
          end)
        end)
        return result
      end
    end
  elseif name == 'Login.UI.Loading_mPanel' then
    local tick = module.Tick
    function module:Tick(dt)
      if not self._localBegin then
        self._localBegin = true
        self.IsInitSdking = 2
        CUpdate:Update()
      end
      return tick(self, dt)
    end
    function module:UpdateFinish(success)
      if self._localLoaded then return end
      self._localLoaded = true
      trace('BEGIN LoadLuaFileOnLoading')
      Global.g_luaMgr:LoadLuaFileOnLoading()
      trace('END LoadLuaFileOnLoading')
      Utils.SetBPName()
      self.m_bUpdateing = false
    end
    local finish = module.Finish
    function module:Finish()
      trace('BEGIN original Loading.Finish')
      local ok, err = xpcall(function() finish(self) end, debug.traceback)
      trace(ok and 'END original Loading.Finish' or err)
      if public then return end
      -- Development-only, local ADB diagnostics; never downloaded from a server.
      local previous
      Global.g_Ticker:RegisterTick(M, function()
        local f = io.open('/sdcard/Android/data/com.ylhy.evoos.and/files/evo-local-debug.lua', 'r')
        if f then
          local raw = f:read('*a'); f:close()
          if raw ~= previous then
            previous = raw
            local fn, failure = load(raw, '@evo-local-debug', 't', _G)
            if fn then
              local succeeded, result = xpcall(fn, debug.traceback, trace)
              if not succeeded then trace(result) end
            else trace(failure) end
          end
        end
        return 500
      end, 500)
      if readConfigLine('evo-server.txt') then
        trace('SERVER mode requested')
        require('EVOServer').start(trace)
      end
    end
  elseif name == 'Map.UI.DeathInfo_mPanel' then
    -- The Russian kill lines read "{1} из {0} убил(а)…" with {0} the killer's clan; without a clan the
    -- dangling "из" is dropped.
    local getDes = module.GetDeathDes
    function module:GetDeathDes(info)
      local des = getDes(self, info)
      if type(des) == 'table' and des[2] == '' and type(des[1]) == 'string' then
        local text = Utils.GetMultLanguageString(des[1])
        local fixed = text:gsub(' из <span color="#FF8C00">{0}</>', '')
        if fixed ~= text then des[1] = fixed end
      end
      if type(des) == 'table' and info and info.hitType == BattleHitType.Monster and monsterName(info.killerName) then
        des[2] = monsterName(info.killerName)
      end
      return des
    end
  elseif name == 'Map.UI.Death_mPanel' then
    local getDes = module.GetDeathDes
    function module:GetDeathDes(info)
      local text = info and info.hitType == BattleHitType.Monster and monsterName(info.killerName)
      if not text then return getDes(self, info) end
      local id = info.killerName
      info.killerName = text
      local ok, des = pcall(getDes, self, info)
      info.killerName = id
      if not ok then error(des) end
      return des
    end
  elseif name == 'Battle.UI.Battle_kill_tips_mListEntry' then
    local fill = module.FillCell
    module.FillCell = function(panel, entry, msg)
      local id = msg and msg.hitType == BattleHitType.Monster and tonumber(msg.killerPlayerInfo.name)
      if id and MonsterCfg:Get(id) then msg.killerPlayerInfo.name = id end
      return fill(panel, entry, msg)
    end
  elseif name == 'Gm.UI.GM_mPanel' then
    if devTools then devTools.installGmPanel(module) end
  elseif name == 'Config.Regions' then
    CRegions = {{id=1, name='Local server', serverId=1, state=0,
      gsList={{gsUrl='127.0.0.1', gsPort=9010, state=0}}}}
    CRegionsUrl = {asUrl='http://127.0.0.1:9010/login'}
  elseif name == 'Login.LoginMgr' then
    function CLoginMgr:Init()
      SLoginError:AddListener(self, CLoginMgr.OnLoginError)
      SLoginFinished:AddListener(self, CLoginMgr.OnLoginFinish)
      CLoginMgr.GetRegions()
      self.country = 'LOCAL'
      trace('LOCAL login manager initialized')
    end
  elseif name == 'Sdk.VoiceSdk' then
    -- VoiceSdk.Init only creates local collections and message listeners.
    -- Keep it intact so offline menus retain their normal state.
  elseif name == 'Map.MapMgr' then
    workarounds.fixMinimapTexture()
  elseif name == 'Charge.ChargeMgr' then
    ChargeMgr.OnGetQueryGoodsInfo = function() trace('LOCAL goods query omitted') end
  elseif name == 'Online.OnlineMgr' then
    OnlineMgr.SendGs = function(self, msg) return localSend(msg) end
    function OnlineMgr:RefreshPingTime()
      self.pingTime = UE4.UGameplayStatics.GetAccurateRealTime()
      self.m_bConnectGs, self.isDisConnect = true, false
      return 1000
    end
    function OnlineMgr:Start()
      self.SessionMgr = {Tick=function() end, Stop=function() end}
      trace('LOCAL session started')
    end
  elseif name == 'Battle.BattleMgr' then
    -- BattleEffectAudioCfg lists SM_Public_Window_glass_1/2 but not the SM_Props_ copies used in the same
    -- buildings, so breaking those windows had no sound or effect.
    local meshAlias = {SM_Props_Public_Window_glass_1 = 'SM_Public_Window_glass_1', SM_Props_Public_Window_glass_2 = 'SM_Public_Window_glass_2'}
    for _, fn in ipairs({'GetAudioIdByMeshName', 'GetEffectIdByMeshName'}) do
      local orig = BattleMgr[fn]
      BattleMgr[fn] = function(self, meshName) return orig(self, meshAlias[meshName] or meshName) end
    end
    -- The UE player name is the OnlineSubsystem nickname (localhost-...); give the server the profile name.
    local loginFinished = rawget(_G, 'SBsLoginFinished')
    if loginFinished then loginFinished:AddListener(M, function()
      if not remoteServer() or require('EVOLocalSession').active then return end
      local ok, err = pcall(function()
        local pc = UE4.UGameplayStatics.GetPlayerController(Global.BattleWorld:GetWorldObject(), 0)
        pc:ServerChangeName(RoleMgr._roleInfo.basicInfo.name)
      end)
      trace('BATTLE name sent' .. (ok and '' or (' failed: ' .. tostring(err))))
    end) end
    local refresh = BattleMgr.RefreshPingTime
    function BattleMgr:RefreshPingTime()
      if require('EVOLocalSession').active then
        self.pingTime = Utils.GetBsSeverTime()
        return 1000
      end
      return refresh(self)
    end
    -- The shipped check (BattleMgr:StartDisconnectCheck) only starts from one BattleLoading branch that our
    -- join path can miss, so a dead connection (e.g. after the app was in the background) never showed
    -- "server not responding". Run the same check once a second while in battle; it re-arms on a new ping.
    local watch = {fired = false, ping = nil, armed = false, inBattle = false}
    Global.g_Ticker:RegisterTick(watch, function()
      local inBattle = OnlineMgr.IsInBattle and not require('EVOLocalSession').active
      if inBattle ~= watch.inBattle then
        watch.inBattle, watch.armed, watch.ping = inBattle, false, BattleMgr.pingTime
      end
      if not inBattle or not BattleMgr.pingTime then return 1000 end
      if BattleMgr.pingTime ~= watch.ping then watch.ping, watch.fired, watch.armed = BattleMgr.pingTime, false, true end
      if watch.armed and not watch.fired and refresh(BattleMgr) == 0 then
        watch.fired = true
        trace('BATTLE server not responding, last ping ' .. tostring(Utils.GetBsSeverTime() - BattleMgr.pingTime) .. ' s ago')
      end
      return 1000
    end, 1000)
  elseif name == 'Building.BuildObject' or name == 'Share.Building.BuildObject' then
    workarounds.fixBuildPrototypes(module)
  elseif name == 'Player.ThirdPersonCharacter' or name == 'Share.Player.ThirdPersonCharacter' then
    workarounds.fixRebirthPose()
    local begin = module.LuaBeginPlay
    function module:LuaBeginPlay(...)
      local session = require('EVOLocalSession')
      if session.active then
        session.preparePlayer(self)
        self:K2_SetActorLocation(UE4.FVector(0,0,50000), false, UE4.FHitResult(), true)
      end
      local result = begin(self, ...)
      if session.active then self:EnableGravity(false) end
      return result
    end
    local testSkin = module.TestModeRunTimeChangeMan
    local serverJump = module.Server_Jump
    function module:Server_Jump()
      if require('EVOLocalSession').active then
        -- Keep the original jump multicast; the missing server callback tracks
        -- game rules and is not needed for local character movement.
        self:MultJump()
      else return serverJump(self) end
    end
    function module:TestModeRunTimeChangeMan(force)
      if require('EVOLocalSession').active then
        self.ChangeSkin:SetIsMan(self.bMan)
        self:PutOnAll()
      else
        return testSkin(self, force)
      end
    end
  elseif name == 'Battle.UI.BattleLoading_mPanel' then
    serverName.patchLoading(module)
  elseif name == 'Battle.UI.Battle_mPanel' then
    perfLog.patchBattlePanel(module)
    local show = module.OnShow
    function module:OnShow(...)
      show(self, ...)
      if require('EVOLocalSession').active then
        -- No online base-protection schedule exists in this local session.
        self.m_protect_tip:SetVisibility(ESlateVisibility.Collapsed)
      end
    end
  elseif name == 'Main.UI.Main_mPanel' then
    local prepare = module.OnClickPrepare
    function module:OnClickPrepare()
      if remoteServer() then
        trace('START remote battle from lobby button')
        OnlineMgr:SendGs(CStartGame:New())
        return
      end
      if WarChooseMgr.selectGameInfo and WarChooseMgr.selectGameInfo.gameId == LOCAL_GAME_ID and not remoteServer() then
        trace('START local world from selected playlist server')
        require('EVOLocalSession').start(trace, function()
          OnlineMgr.IsInBattle = false
          Global.g_luaMgr:SetWorldTick(Global.HallWorld:GetWorldObject(), true)
          Global.HallWorld:Show()
          UIWidgetMgr.JumpTo('WBP_Main_m', 1)
        end)
      else
        prepare(self)
      end
    end
    local show = module.OnShow
    function module:OnShow(...)
      show(self, ...)
      local attempts = 0
      Global.g_Ticker:RegisterTick(self, function()
        attempts = attempts + 1
        Global.HallWorld:Show()
        MainModelMgr:ChangeSceneCameraLocation('Loading_PC_Camera', 0)
        local world = Global.HallWorld:GetWorldObject()
        Global.g_luaMgr:SetWorldTick(world, true)
        local pc = UE4.UGameplayStatics.GetPlayerController(world, 0)
        local target = pc:GetViewTarget()
        pc.PlayerCameraManager:StopCameraFade()
        local ready = MainModelMgr.ownModel and MainModelMgr.ownModel:WasRecentlyRendered(0.3)
        if ready or attempts >= 60 then
          if workarounds.repairRendering('lobby') then return 250 end
          uncoverRestoration()
          trace('LOBBY view target=' .. tostring(target and target:GetName()) .. ' rendered=' .. tostring(ready) .. ' attempts=' .. attempts)
          return 0
        end
        return 100
      end, 250)
    end
  elseif name == 'CreateRole.UI.Creating_a_Role_mPanel' then
    local show = module.OnShow
    function module:OnShow(...)
      show(self, ...)
      if M.pendingProfile then
        local p = M.pendingProfile
        M.pendingProfile = nil
        trace('WARM local scene through original create-role initialization')
        Global.g_luaMgr:SetWorldTick(Global.UIWorld:GetWorldObject(), true)
        local attempts = 0
        Global.g_Ticker:RegisterTick(self, function()
          attempts = attempts + 1
          local ready = self.showPlayer and self.showPlayer:WasRecentlyRendered(0.3)
          if (ready and attempts >= 5) or attempts >= 60 then
            trace('WARM scene rendered=' .. tostring(ready) .. ' attempts=' .. attempts)
            Utils.Delay(M, 0.01, function() enterLobby(p) end)
            return 0
          end
          return 100
        end, 100)
      end
    end
  elseif name == 'WarChoic.WarChooseMgr' then
    local getName, parameters = WarChooseMgr.GetModeName, WarChooseMgr.GetModeNameParameters
    function WarChooseMgr:GetModeName(info)
      if info.gameInfo.gameId == LOCAL_GAME_ID then return localName() end
      return getName(self, info)
    end
    function WarChooseMgr:GetModeNameParameters(mode, text)
      if text == localName() then return text end
      return parameters(self, mode, text)
    end
    serverName.patchWarChoose()
  elseif name == 'WarChoic.UI.select_battle_mPanel' then
    local fill = module.FillCell_Battle
    function module:FillCell_Battle(entry, item)
      fill(self, entry, item)
      local info = WarChooseMgr.roomGameList:get(item.index)
      if info.gameInfo.gameId == LOCAL_GAME_ID then
        entry.txt_name:SetText(localName())
        entry.txt_name_community:SetText(localName())
      end
    end
  elseif name == 'Login.UI.Login_mPanel' then
    function module:OnShow()
      trace('SHOW local server frontend')
      local hidden = {'m_regions','m_accountPanel','m_overseas','m_overseas_protocol',
        'm_guonei','m_moreLogin','m_history','m_user_protocol','m_ageGate'}
      for _, key in ipairs(hidden) do
        if self[key] then self[key]:SetVisibility(ESlateVisibility.Collapsed) end
      end
      self.m_startPanel:SetVisibility(ESlateVisibility.SelfHitTestInvisible)
      self.btn_change_region:SetVisibility(ESlateVisibility.Visible)
      self.btn_usercenter:GetParent():SetVisibility(ESlateVisibility.Collapsed)
      Utils.SetTextBlockText(self.txt_region, 'Local server')
      Utils.SetTextBlockText(self.txt_version, CUpdate.m_saveVersion.version .. ' Local')
      CLoginMgr.AccountIsLogining = true
      ClientAudioMgr:Play2D(46)
      restoreLogo(self)
      workarounds.repairRendering('login', true)
      if devTools then devTools.enablePcInput() end
      accessKey.install()
      if account then account.install() end
    end
    if account then
      local showRegions = module.ShowRegions
      function module:ShowRegions(...)
        local email = account.state and account.state.email
        if not email then return showRegions(self, ...) end
        WidgetMgr:ShowMessageBox({email .. '\nSign out of this account?'}, WidgetMgr._OKCANCEL, M, function() account.signOut() end)
      end
    end
    function module:OnStart()
      if account then
        local panel = self
        account.start(function(p)
          if p then
            M.pendingProfile = p
            coverRestoration()
          else
            trace('PLAY account character creation')
          end
          panel:OnNoRoleMsg(0, {})
        end)
        return
      end
      if remoteServer() and not accessKey.ensure() then return end
      local p = readProfile()
      if p then
        M.pendingProfile = p
        coverRestoration()
        self:OnNoRoleMsg(0, {})
      else
        trace('PLAY local character creation')
        self:OnNoRoleMsg(0, {})
      end
    end
  end
end

return M
