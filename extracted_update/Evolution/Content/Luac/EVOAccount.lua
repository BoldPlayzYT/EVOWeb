local A = {}
A.trace = function() end
A.url = nil
A.state = nil
A.session = nil
A.busy = false
A.SESSION = 'Config/evo-session.txt'
A.NATIVE_TIMEOUT = 180
A.WEB_TIMEOUT = 600
A.CANCELLED = '12501'

local json = require('Json.json')

local function res() return Global._ProjectPersistentDownloadDir end
local function filesDir() return res() .. '../' end

local function readLine(path)
  local f = io.open(path, 'r')
  if not f then return nil end
  local line = f:read('*l')
  f:close()
  return line and line:match('^%s*(.-)%s*$') or nil
end

local function writeFile(path, text)
  Global.g_luaMgr:CreateDir(res() .. 'Config')
  local f = io.open(path, 'w')
  if f then f:write(text); f:close() end
end

local function now() return UE4.UGameplayStatics.GetAccurateRealTime() end

local function nonce()
  math.randomseed(os.time() + math.floor(now() * 1000))
  local t = {}
  for i = 1, 16 do t[i] = string.format('%02x', math.random(0, 255)) end
  return table.concat(t)
end

local function message(text, okFn)
  WidgetMgr:ShowMessageBox({text}, WidgetMgr._OK, A, okFn or function() end)
end

local function errorText(r)
  local id = tonumber(r and r.str) or 35
  return Utils.GetString(id)
end

function A.post(path, body, cb)
  CoroutineMgr.Resume(CoroutineMgr.Create(), function()
    local raw = FLuaHttpRequest.Request(A.url .. path, 'POST', json.encode(body or {}))
    local ok, r = pcall(json.decode, raw or '')
    if not ok or type(r) ~= 'table' then r = {ok = false, err = 'net', str = 35} end
    local fine, failure = xpcall(cb, debug.traceback, r)
    if not fine then A.trace(failure) end
  end)
end

function A.authed(path, body, cb)
  body = body or {}
  body.session = A.session
  A.post(path, body, function(r)
    if not r.ok and r.err == 'session' then
      A.session, A.state = nil, nil
      os.remove(res() .. A.SESSION)
    end
    cb(r)
  end)
end

local function spinner(on)
  if on then UIWidgetMgr.ShowTop('WBP_Rotating_loading_m') else UIWidgetMgr.Hide('WBP_Rotating_loading_m') end
end

local function legacyClaim()
  local roleId = A.legacyRoleId or math.tointeger(tonumber(readLine(res() .. 'Config/evo-role-id.txt')))
  local secret = readLine(res() .. 'Config/evo-secret.txt')
  local key = readLine(res() .. 'Config/evo-access-key.txt')
  local profile
  local f = io.open(res() .. 'Config/evo-local-profile.json', 'r')
  if f then
    local ok, p = pcall(json.decode, f:read('*a'))
    f:close()
    if ok and type(p) == 'table' then profile = p end
  end
  if not (roleId and secret) and not key then return nil end
  return {roleId = roleId, secret = secret, key = key, profile = profile, name = profile and profile.name}
end

function A.profile()
  local role = A.state and A.state.role
  if not role or type(role.look) ~= 'table' or not role.look.createRoleCfgId then return nil end
  local look = role.look
  return {name = role.name, modelSex = look.modelSex == true, createRoleCfgId = look.createRoleCfgId,
    hairStyleId = look.hairStyleId, hairColorId = look.hairColorId, skinColorId = look.skinColorId, countryId = role.countryId or 0}
end

function A.roleId()
  return A.state and A.state.role and math.tointeger(A.state.role.roleId) or nil
end

local function keepProfile()
  local p = A.profile()
  if p then writeFile(res() .. 'Config/evo-local-profile.json', json.encode(p)) end
end

function A.handle(r, flow)
  spinner(false)
  A.busy = false
  if not r.ok then
    message(errorText(r))
    return
  end
  A.state = r
  if r.session then
    A.session = r.session
    writeFile(res() .. A.SESSION, r.session)
  end
  if r.banned then
    local text = Utils.GetString(957)
    if r.banned.reason and r.banned.reason ~= '' then text = text .. '\n' .. r.banned.reason end
    if r.banned.ends and r.banned.ends > 0 then text = text .. '\n' .. os.date('%Y-%m-%d %H:%M', math.floor(r.banned.ends)) end
    message(text)
    return
  end
  if not r.role and not A.claimed then
    A.claimed = true
    local claim = legacyClaim()
    if claim then
      A.busy = true
      spinner(true)
      A.authed('/v1/claim', claim, function(c) A.handle(c, flow) end)
      return
    end
  end
  if r.needKey then
    local typed = CLoginMgr.pac_code
    CLoginMgr.pac_code = ''
    if typed and typed ~= '' then
      A.busy = true
      spinner(true)
      A.authed('/v1/key', {key = typed}, function(k)
        if not k.ok then
          spinner(false)
          A.busy = false
          WidgetMgr:ShowAlertBox(errorText(k))
          UIWidgetMgr.ShowChild('WBP_Activation_Code_m')
          return
        end
        A.handle(k, flow)
      end)
      return
    end
    UIWidgetMgr.ShowChild('WBP_Activation_Code_m')
    return
  end
  keepProfile()
  if A.cloud and not A.cloudPulled then
    A.cloudPulled = true
    spinner(true)
    A.cloud.pull(A, function()
      spinner(false)
      flow(A.profile())
    end)
    return
  end
  flow(A.profile())
end

function A.createRole(msg, done)
  local body = {}
  for _, k in ipairs({'name', 'modelSex', 'createRoleCfgId', 'hairStyleId', 'hairColorId', 'skinColorId', 'countryId'}) do body[k] = msg[k] end
  spinner(true)
  A.authed('/v1/role', body, function(r)
    spinner(false)
    if not r.ok then
      CreateRoleMgr.isCreateRole = false
      WidgetMgr:ShowAlertBox(errorText(r))
      return
    end
    A.state = r
    keepProfile()
    done(A.profile())
  end)
end

function A.play(done)
  A.authed('/v1/play', {}, function(r)
    if not r.ok then
      message(errorText(r))
      return
    end
    done('#evo-role-' .. math.tointeger(r.roleId) .. '-gs-' .. math.tointeger(r.exp) .. '-' .. r.sig .. '-look-' .. r.look .. '-name-' .. r.nameHex)
  end)
end

local function webLogin(flow)
  spinner(true)
  A.post('/v1/auth/web/start', {}, function(s)
    spinner(false)
    if not s.ok then A.busy = false; message(errorText(s)); return end
    local waiting = {cancelled = false}
    WidgetMgr:ShowMessageBox({'Continue signing in in your browser.\nCode: ' .. s.code}, WidgetMgr._OKCANCEL, A,
      function() UE4.UKismetSystemLibrary.LaunchURL(s.url) end,
      function() waiting.cancelled = true; A.busy = false end)
    UE4.UKismetSystemLibrary.LaunchURL(s.url)
    local started = now()
    Global.g_Ticker:RegisterTick(waiting, function()
      if waiting.cancelled then return 0 end
      if now() - started > A.WEB_TIMEOUT then A.busy = false; return 0 end
      if waiting.inFlight then return 2000 end
      waiting.inFlight = true
      A.post('/v1/auth/web/poll', {loginId = s.loginId, poll = s.poll, device = 'web'}, function(p)
        waiting.inFlight = false
        if waiting.cancelled or waiting.finished then return end
        if p.ok and p.status == 'pending' then return end
        waiting.finished, waiting.cancelled = true, true
        UIWidgetMgr.Hide('WBP_MessageBox_m')
        A.trace('ACCOUNT web sign-in ' .. tostring(p.ok))
        A.handle(p, flow)
      end)
      return 2000
    end, 2000)
  end)
end

local function offerWeb(flow, reason)
  A.trace('ACCOUNT google unavailable: ' .. tostring(reason))
  WidgetMgr:ShowMessageBox({'Google sign-in is not available on this device.\nSign in through the browser?'}, WidgetMgr._OKCANCEL, A,
    function() webLogin(flow) end, function() A.busy = false end)
end

local function nativeLogin(flow, clientId)
  local path = filesDir() .. 'evo-signin.txt'
  os.remove(path)
  local n = nonce()
  local started = now()
  local watch = {}
  UE4.UKismetSystemLibrary.LaunchURL('evosignin://g?c=' .. clientId .. '&n=' .. n .. (A.switchAccount and '&s=1' or ''))
  A.switchAccount = false
  Global.g_Ticker:RegisterTick(watch, function()
    local f = io.open(path, 'r')
    if not f then
      if now() - started > A.NATIVE_TIMEOUT then offerWeb(flow, 'timeout'); return 0 end
      return 500
    end
    local status, got, value = f:read('*l'), f:read('*l'), f:read('*l')
    f:close()
    if got ~= n then return 500 end
    os.remove(path)
    if status == 'ok' and value and value ~= '' then
      spinner(true)
      A.post('/v1/auth/google', {idToken = value, device = 'android'}, function(r)
        A.trace('ACCOUNT google sign-in ' .. tostring(r.ok) .. ' ' .. tostring(r.err or ''))
        A.handle(r, flow)
      end)
    elseif value == A.CANCELLED then
      A.busy = false
    else
      offerWeb(flow, value)
    end
    return 0
  end, 500)
end

function A.signIn(flow)
  spinner(true)
  A.post('/v1/config', {}, function(c)
    spinner(false)
    if not c.ok then A.busy = false; message(errorText(c)); return end
    if c.webClientId and c.webClientId ~= '' then nativeLogin(flow, c.webClientId) else webLogin(flow) end
  end)
end

function A.start(flow)
  if A.busy then return end
  A.busy = true
  if A.state and A.session then
    A.handle(A.state, flow)
    return
  end
  A.session = A.session or readLine(res() .. A.SESSION)
  if A.session and A.session ~= '' then
    spinner(true)
    A.authed('/v1/me', {}, function(r)
      if not r.ok and r.err == 'session' then
        spinner(false)
        A.signIn(flow)
        return
      end
      A.handle(r, flow)
    end)
    return
  end
  A.signIn(flow)
end

function A.install()
  if A.installed or not rawget(_G, 'SIsKicked') then return end
  A.installed = true
  SIsKicked:AddListener(A, function(_, msg)
    if msg.strId == 957 or msg.strId == 37 or msg.strId == 295 then A.state = nil end
  end)
end

function A.signOut()
  if A.session then A.authed('/v1/logout', {}, function() end) end
  A.session, A.state, A.claimed, A.cloudPulled = nil, nil, false, false
  if A.cloud then A.cloud.last = nil end
  A.switchAccount = true
  os.remove(res() .. A.SESSION)
end

return A
