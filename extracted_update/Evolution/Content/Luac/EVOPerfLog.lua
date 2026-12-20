-- Battle performance log: one line per window in files/evo-perf.log (frame times, temperatures, clocks, settings, position).
local P = {}
P.trace = function() end
P.PATH = '/sdcard/Android/data/com.ylhy.evoos.and/files/evo-perf.log'
P.WINDOW = 30
P.MAX_BYTES = 4 * 1024 * 1024

local frames, elapsed = {}, 0
local zones

local function readLine(path)
  local f = io.open(path, 'r')
  if not f then return nil end
  local v = f:read('*l'); f:close()
  return v
end

local function readNumber(path)
  return tonumber(readLine(path) or '')
end

local function findZones()
  zones = {cpu = {}, gpu = {}}
  local missing = 0
  for i = 0, 120 do
    local base = '/sys/class/thermal/thermal_zone' .. i
    local kind = readLine(base .. '/type')
    if kind then
      missing = 0
      if kind:find('^cpu%-') then zones.cpu[#zones.cpu + 1] = base .. '/temp'
      elseif kind:find('^gpuss%-') or kind:find('^gpu') then zones.gpu[#zones.gpu + 1] = base .. '/temp'
      elseif kind == 'battery' then zones.bat = base .. '/temp'
      elseif not zones.skin and (kind:find('skin') or kind == 'sys-therm-0' or kind == 'xo-therm') then zones.skin = base .. '/temp'; zones.skinType = kind
      end
    else
      missing = missing + 1
      if missing > 8 then break end
    end
  end
  if #zones.gpu == 0 then zones.gpu[1] = '/sys/class/kgsl/kgsl-3d0/temp' end
end

local function celsius(v)
  if not v then return '-' end
  if v > 1000 then v = v / 1000 end
  return string.format('%.1f', v)
end

local function maxOf(paths)
  local best
  for _, p in ipairs(paths) do
    local v = readNumber(p)
    if v and v > -100000 and (not best or v > best) then best = v end
  end
  return best
end

local function cpuMHz()
  local best = 0
  for i = 0, 7 do
    local v = readNumber('/sys/devices/system/cpu/cpu' .. i .. '/cpufreq/scaling_cur_freq')
    if v and v > best then best = v end
  end
  return best > 0 and math.floor(best / 1000) or '-'
end

local function append(line)
  local f = io.open(P.PATH, 'a')
  if not f then return end
  if f:seek('end') > P.MAX_BYTES then
    f:close(); os.remove(P.PATH .. '.1'); os.rename(P.PATH, P.PATH .. '.1')
    f = io.open(P.PATH, 'a')
    if not f then return end
  end
  f:write(line, '\n'); f:close()
end

local function cvar(name)
  local ok, v = pcall(function() return UE4.UKismetSystemLibrary.GetConsoleVariableFloatValue(name) end)
  return ok and v or -1
end

local function setting(id)
  local ok, v = pcall(function() return SettingMgr:GetMobileSettingByType(id) end)
  return ok and tostring(v) or '-'
end

local function position()
  local ok, s = pcall(function()
    local l = BattleUtils.GetSelfPlayer():K2_GetActorLocation()
    return string.format('%.0f,%.0f,%.0f', l.X, l.Y, l.Z)
  end)
  return ok and s or '-'
end

local function flush()
  local n = #frames
  if n < 2 then frames, elapsed = {}, 0; return end
  if not zones then
    findZones()
    append(string.format('# %s zones cpu=%d gpu=%d bat=%s skin=%s', os.date('%Y-%m-%d %H:%M:%S'), #zones.cpu, #zones.gpu, tostring(zones.bat ~= nil), tostring(zones.skinType)))
  end
  local maxFps = cvar('t.MaxFPS')
  local hitch, idle, worst = 0, 0, 0
  for i = 1, n do
    local dt = frames[i]
    if dt > worst then worst = dt end
    if dt > 0.05 then hitch = hitch + 1 end
    if dt >= 0.026 then idle = idle + 1 end
  end
  table.sort(frames)
  local active, activeSum = n - idle, 0
  for i = 1, active do activeSum = activeSum + frames[i] end
  local tail = math.max(1, math.floor(active / 100))
  local tailSum = 0
  for i = math.max(1, active - tail + 1), active do tailSum = tailSum + frames[i] end
  local gpuBusy = (readLine('/sys/class/kgsl/kgsl-3d0/gpu_busy_percentage') or '-'):gsub('%s*%%', '')
  local gpuClk = readNumber('/sys/class/kgsl/kgsl-3d0/devfreq/cur_freq')
  append(string.format('%s cap=%d fps=%.1f act=%s actLow1=%s maxms=%.1f hitch=%d idle=%d%% cpuC=%s gpuC=%s batC=%s skinC=%s cpuMHz=%s gpuMHz=%s gpu%%=%s batt=%.0f q=%s res=%s fpsSet=%s pos=%s',
    os.date('%H:%M:%S'), maxFps, (n - 1) / elapsed,
    active > 0 and string.format('%.1f', active / activeSum) or '-', active > 0 and string.format('%.1f', tail / tailSum) or '-',
    worst * 1000, hitch, math.floor(idle * 100 / n),
    celsius(maxOf(zones.cpu)), celsius(maxOf(zones.gpu)), celsius(zones.bat and readNumber(zones.bat)), celsius(zones.skin and readNumber(zones.skin)),
    tostring(cpuMHz()), gpuClk and tostring(math.floor(gpuClk / 1e6)) or '-', gpuBusy, (Utils.GetBatteryLevel() or 0) * 100,
    setting(MobileSettingType.PictureQuality), setting(MobileSettingType.ScreenPercentage), setting(MobileSettingType.FrameNumberSetting), position()))
  frames, elapsed = {}, 0
end

function P.tick(deltaTime)
  if not deltaTime or deltaTime <= 0 then return end
  if not OnlineMgr.IsInBattle then
    if elapsed > 0 then frames, elapsed = {}, 0 end
    return
  end
  frames[#frames + 1] = deltaTime
  elapsed = elapsed + deltaTime
  if elapsed >= P.WINDOW then
    local ok, err = pcall(flush)
    if not ok then P.trace('PERF log failed: ' .. tostring(err)); frames, elapsed = {}, 0 end
  end
end

local started = false
function P.patchBattlePanel(module)
  local show = module.OnShow
  function module:OnShow(...)
    if not started then
      started = true
      Global.g_luaMgr:AddToTick(P, function(_, deltaTime) P.tick(deltaTime) end)
    end
    return show(self, ...)
  end
end

return P
