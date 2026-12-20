local C = {}
C.trace = function() end
C.INTERVAL = 20000
C.PULL_TIMEOUT = 6
C.last = nil

local MOBILE = 'mobileSettings'

local function cloudCount()
  return tonumber(Consts.SET_CLOUD_COUNT) or 5
end

local function roleKey()
  local id = C.roleIdFn and C.roleIdFn()
  if id then return id end
  return RoleMgr._roleInfo and RoleMgr:GetRoleId() or nil
end

function C.snapshot()
  local mobile, layouts = {}, {}
  for id in pairs(MobileDefaultSettingCfg) do
    if type(id) == 'number' then
      local v = Global.g_luaMgr:GetIni(MOBILE, id)
      if v and v ~= '' then mobile[tostring(id)] = v end
    end
  end
  local spacing = SettingMgr.vehicleCloudSpacing or 1000
  for i = 1, cloudCount() do
    for _, id in ipairs({i, spacing + i}) do
      local v = Global.g_luaMgr:GetIni(SettingMgr.LayoutSection, id)
      if v and v ~= '' then layouts['L' .. id] = v end
    end
  end
  local role = roleKey()
  if role then
    local c = Global.g_luaMgr:GetIni(SettingMgr.CloudSection, role)
    local v = Global.g_luaMgr:GetIni(SettingMgr.VehicleCloudSection, role)
    if c and c ~= '' then layouts.C = c end
    if v and v ~= '' then layouts.V = v end
  end
  return {mobile = mobile, layouts = layouts}
end

local function diff(old, new)
  local out, any = {}, false
  for k, v in pairs(new) do
    if old[k] ~= v then out[k] = v; any = true end
  end
  for k in pairs(old) do
    if new[k] == nil then out[k] = ''; any = true end
  end
  return out, any
end

function C.apply(remote)
  local mobile, layouts = remote.mobile or {}, remote.layouts or {}
  for k, v in pairs(mobile) do
    local id = math.tointeger(tonumber(k))
    if id and v ~= '' then Global.g_luaMgr:WriteIni(MOBILE, id, tostring(v)) end
  end
  local role = roleKey()
  for k, v in pairs(layouts) do
    local id = math.tointeger(tonumber(tostring(k):match('^L(%d+)$')))
    if v == '' then
    elseif id then
      Global.g_luaMgr:WriteIni(SettingMgr.LayoutSection, id, tostring(v))
    elseif k == 'C' and role then
      Global.g_luaMgr:WriteIni(SettingMgr.CloudSection, role, tostring(v))
    elseif k == 'V' and role then
      Global.g_luaMgr:WriteIni(SettingMgr.VehicleCloudSection, role, tostring(v))
    end
  end
  pcall(function() SettingMgr:RefreshSetting() end)
  if role then
    local c = tonumber(Global.g_luaMgr:GetIni(SettingMgr.CloudSection, role))
    local v = tonumber(Global.g_luaMgr:GetIni(SettingMgr.VehicleCloudSection, role))
    if c then SettingMgr.cloudId = c end
    if v then SettingMgr.vehicleCloudId = v end
  end
  SettingMgr.oldLayoutInfos = SettingMgr:JsonToLayoutInfo(Global.g_luaMgr:GetIni(SettingMgr.LayoutSection, SettingMgr.cloudId))
  SettingMgr.oldVehicleLayoutInfos = SettingMgr:JsonToLayoutInfo(Global.g_luaMgr:GetIni(SettingMgr.LayoutSection, SettingMgr.vehicleCloudId))
end

function C.pull(account, done)
  C.roleIdFn = account.roleId
  local finished = false
  local function once()
    if finished then return end
    finished = true
    done()
  end
  Utils.Delay(C, C.PULL_TIMEOUT, once)
  account.authed('/v1/settings/get', {}, function(r)
    if finished then return end
    if r.ok and (r.updatedAt or 0) > 0 then
      local ok, err = pcall(C.apply, r)
      C.trace('SETTINGS pulled ' .. tostring(ok) .. (ok and '' or (' ' .. tostring(err))))
    elseif r.ok then
      C.trace('SETTINGS first upload')
    end
    C.last = r.ok and (r.updatedAt or 0) > 0 and C.snapshot() or {mobile = {}, layouts = {}}
    C.start(account)
    once()
  end)
end

function C.push(account)
  if not C.last or C.pushing or not account.session then return end
  local now = C.snapshot()
  local mobile, a = diff(C.last.mobile, now.mobile)
  local layouts, b = diff(C.last.layouts, now.layouts)
  if not a and not b then return end
  C.pushing = true
  account.authed('/v1/settings/put', {mobile = mobile, layouts = layouts}, function(r)
    C.pushing = false
    if r.ok then C.last = now end
  end)
end

function C.start(account)
  if C.started then return end
  C.started = true
  Global.g_Ticker:RegisterTick(C, function()
    local ok, err = pcall(C.push, account)
    if not ok then C.trace('SETTINGS ' .. tostring(err)) end
    return C.INTERVAL
  end, C.INTERVAL)
end

return C
