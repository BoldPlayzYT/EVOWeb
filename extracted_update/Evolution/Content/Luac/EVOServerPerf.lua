-- Host-only performance settings. Applied by EVOServer at start and again once the map is loaded.
-- Res/Config/evo-server-perf.txt overrides the defaults: one console command per line, '#' comments,
-- plus "recvlog 0|1" to switch the per-message "SRV recv" log off/on.
-- The original dedicated server ran at FixedFrameRate=10 (Config/LinuxServer/LinuxEngine.ini).
local P = {}
P.FILE = 'Config/evo-server-perf.txt'
P.DEFAULTS = {'t.MaxFPS 10'}

function P.read()
  local f = io.open(Global._ProjectPersistentDownloadDir .. P.FILE, 'r')
  if not f then return P.DEFAULTS end
  local lines = {}
  for line in f:lines() do
    line = line:gsub('#.*$', ''):match('^%s*(.-)%s*$')
    if line ~= '' then lines[#lines + 1] = line end
  end
  f:close()
  return lines
end

function P.apply(S)
  local applied = {}
  for _, line in ipairs(P.read()) do
    local recv = line:match('^recvlog%s+(%d)$')
    if recv then
      S.logRecv = recv ~= '0'
    else
      UE4.UKismetSystemLibrary.ExecuteConsoleCommand(Global.g_gameInstance, line, nil)
    end
    applied[#applied + 1] = line
  end
  S.trace('SRV perf ' .. table.concat(applied, '; '))
end

return P
