-- Access key for closed tests, kept in Res/Config/evo-access-key.txt. It is entered in the original
-- activation-code window (WBP_Activation_Code_m) and sent to the battle server in the travel URL portal
-- (experiments/bs-server/EVOAccess.lua). The server refuses or kicks with the original SIsKicked strings
-- 905/906/908; those clear the stored key so the window opens again on the next start.
local K = {}
K.FILE = 'Config/evo-access-key.txt'
K.RESET_STRINGS = {[905] = true, [906] = true, [908] = true}
K.trace = function() end

local function path() return Global._ProjectPersistentDownloadDir .. K.FILE end

local LOOKALIKE = {}
for cyr, lat in pairs({['А'] = 'A', ['В'] = 'B', ['Е'] = 'E', ['К'] = 'K', ['М'] = 'M', ['Н'] = 'H', ['О'] = 'O',
    ['Р'] = 'P', ['С'] = 'C', ['Т'] = 'T', ['У'] = 'Y', ['Х'] = 'X', ['а'] = 'A', ['в'] = 'B', ['е'] = 'E',
    ['к'] = 'K', ['м'] = 'M', ['н'] = 'H', ['о'] = 'O', ['р'] = 'P', ['с'] = 'C', ['т'] = 'T', ['у'] = 'Y',
    ['х'] = 'X', ['З'] = '3', ['з'] = '3'}) do
  LOOKALIKE[cyr] = lat
end

function K.normalize(key)
  key = tostring(key or ''):gsub(utf8.charpattern, function(c) return LOOKALIKE[c] or c end)
  key = key:upper():gsub('[^%w]', '')
  return key ~= '' and key or nil
end

function K.read()
  local f = io.open(path(), 'r')
  if not f then return nil end
  local line = f:read('*l')
  f:close()
  return K.normalize(line)
end

function K.save(key)
  Global.g_luaMgr:CreateDir(Global._ProjectPersistentDownloadDir .. 'Config')
  local f = io.open(path(), 'w')
  if f then f:write(key); f:close() end
end

function K.clear()
  os.remove(path())
end

function K.portalSuffix()
  local key = K.read()
  return key and ('-key-' .. key) or ''
end

-- Login_mPanel:OnStart. Returns true when the start may go on; otherwise the key window is shown.
function K.ensure()
  local typed = CLoginMgr.pac_code
  CLoginMgr.pac_code = ''
  if typed and typed ~= '' then
    local key = K.normalize(typed)
    if not key then
      WidgetMgr:ShowAlertBox(Utils.GetString(905))
    else
      K.save(key)
      K.trace('ACCESS key saved')
    end
  end
  if K.read() then return true end
  UIWidgetMgr.ShowChild('WBP_Activation_Code_m')
  return false
end

function K.install()
  if K.installed or not rawget(_G, 'SIsKicked') then return end
  K.installed = true
  SIsKicked:AddListener(K, function(_, msg)
    K.trace('ACCESS kicked strId=' .. tostring(msg.strId))
    if K.RESET_STRINGS[msg.strId] then K.clear() end
  end)
end

return K
