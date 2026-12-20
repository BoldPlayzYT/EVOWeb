local U = {}
U.trace = function() end
U.STATE = 'Config/evo-update.json'
U.TIMEOUT = 10

local json = require('Json.json')

local function res() return Global._ProjectPersistentDownloadDir end
local function paks() return res() .. 'Paks/' end

local function exists(path)
  local f = io.open(path, 'rb')
  if not f then return false end
  f:close()
  return true
end

local function validName(name)
  return type(name) == 'string' and name:match('^zz_EVO_[%w]+_%d+_P%.pak$') ~= nil
end

function U.readState()
  local f = io.open(res() .. U.STATE, 'r')
  if not f then return {files = {}} end
  local ok, st = pcall(json.decode, f:read('*a'))
  f:close()
  if not ok or type(st) ~= 'table' or type(st.files) ~= 'table' then return {files = {}} end
  return st
end

function U.saveState(st)
  Global.g_luaMgr:CreateDir(res() .. 'Config')
  local f = io.open(res() .. U.STATE .. '.tmp', 'w')
  if not f then return end
  f:write(json.encode(st))
  f:close()
  os.remove(res() .. U.STATE)
  os.rename(res() .. U.STATE .. '.tmp', res() .. U.STATE)
end

function U.reset()
  local st = U.readState()
  for name in pairs(st.files) do
    if validName(name) then os.remove(paks() .. name) end
  end
  os.remove(res() .. U.STATE)
  U.trace('UPDATE reset')
end

local function download(list, st, i, changed, done)
  local f = list[i]
  if not f then return done(changed) end
  local function finished(_, url, ok, path, saved, code)
    EventMgr:RemoveEventListener(f.url, finished)
    if ok then
      st.files[f.name] = f.md5
      U.saveState(st)
      U.trace('UPDATE got ' .. f.name)
      download(list, st, i + 1, true, done)
    else
      U.trace('UPDATE failed ' .. f.name .. ' code=' .. tostring(code))
      done(changed)
    end
  end
  EventMgr:AddEventListener(f.url, finished, U)
  CHttpMgr:DownloadToPath(f.url, paks() .. f.name, 3, tonumber(f.size) or 0, 1, f.md5)
end

function U.check(base, channel, done)
  local finished = false
  local function once(restart)
    if finished then return end
    finished = true
    done(restart)
  end
  Utils.Delay(U, U.TIMEOUT, function()
    if not U.downloading then once(false) end
  end)
  CoroutineMgr.Resume(CoroutineMgr.Create(), function()
    local path = channel and ('/client/' .. channel .. '/manifest.json') or '/client/manifest.json'
    local raw = FLuaHttpRequest.Request(base .. path .. '?t=' .. os.time(), 'GET', '')
    if finished then return end
    local ok, m = pcall(json.decode, raw or '')
    if not ok or type(m) ~= 'table' or type(m.files) ~= 'table' then
      U.trace('UPDATE no manifest')
      return once(false)
    end
    local st = U.readState()
    local wanted, list, changed = {}, {}, false
    for _, f in ipairs(m.files) do
      if validName(f.name) and type(f.md5) == 'string' and type(f.url) == 'string' then
        if not f.url:match('^https?://') then f.url = base .. '/client/' .. f.url end
        wanted[f.name] = true
        if st.files[f.name] ~= f.md5 or not exists(paks() .. f.name) then table.insert(list, f) end
      end
    end
    for name in pairs(st.files) do
      if not wanted[name] then
        if validName(name) then os.remove(paks() .. name) end
        st.files[name] = nil
        changed = true
      end
    end
    if changed then U.saveState(st) end
    U.trace('UPDATE manifest ' .. tostring(m.version) .. ' new=' .. #list)
    if #list == 0 then return once(changed) end
    U.downloading = true
    Global.g_luaMgr:CreateDir(paks())
    download(list, st, 1, changed, function(any)
      U.downloading = false
      once(any)
    end)
  end)
end

function U.restart()
  WidgetMgr:ShowMessageBox({'An update has been installed. The game will restart.'}, WidgetMgr._OK, U, function()
    local ok = pcall(Utils.Restart)
    if not ok then Utils.QuitGame() end
  end)
end

return U
