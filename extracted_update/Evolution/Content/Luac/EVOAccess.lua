-- Access keys for closed tests. Enforced only when Res/Config/evo-access-keys.txt exists on the host (one key
-- per line, then an optional label; '#' starts a comment). A key is bound to the first RoleId that joins with
-- it (Res/evo-access.json); RoleIds are already bound to their install secret (S.checkSecret), so a key works
-- on one install only. The file is re-read every CHECK_SECONDS and players whose key is gone are kicked.
-- The client sends the key in the URL portal (#evo-role-<id>-<secret>-key-<KEY>) and shows the original
-- activation-code window (WBP_Activation_Code_m) to enter it; kicks use the original SIsKicked strings.
local A = {}
A.KEYS = 'Config/evo-access-keys.txt'
A.BINDINGS = 'evo-access.json'
A.CHECK_SECONDS = 10
A.KICK_GRACE = 12
A.LOAD_TIMEOUT = 120
A.STR_INVALID = 905
A.STR_USED = 906
A.STR_MISSING = 908
A.bindings = nil
A.pending = {}
A.refused = {}
A.nextTempRole = 2100000000

local json = require('Json.json')

local function dir() return Global._ProjectPersistentDownloadDir end

function A.normalize(key)
  key = tostring(key or ''):upper():gsub('[^%w]', '')
  return key ~= '' and key or nil
end

function A.readKeys()
  local f = io.open(dir() .. A.KEYS, 'r')
  if not f then return nil end
  local keys = {}
  for line in f:lines() do
    local body = line:gsub('#.*$', '')
    local key, label = body:match('^%s*(%S+)%s*(.-)%s*$')
    key = A.normalize(key)
    if key then keys[key] = label ~= '' and label or '?' end
  end
  f:close()
  return keys
end

function A.loadBindings()
  if A.bindings then return A.bindings end
  A.bindings = {}
  local f = io.open(dir() .. A.BINDINGS, 'r')
  if f then
    local ok, data = pcall(json.decode, f:read('*a'))
    f:close()
    if ok and type(data) == 'table' and type(data.keys) == 'table' then A.bindings = data.keys end
  end
  return A.bindings
end

function A.saveBindings()
  local path = dir() .. A.BINDINGS
  local f = io.open(path .. '.tmp', 'w')
  if not f then return end
  f:write(json.encode({keys = A.bindings}))
  f:close()
  os.remove(path)
  os.rename(path .. '.tmp', path)
end

function A.parsePortal(incomingName)
  return A.normalize(tostring(incomingName or ''):match('%-key%-(%w+)'))
end

-- Returns nil when the role may join, else the SIsKicked string id.
function A.check(S, roleId, key)
  local keys = A.readKeys()
  if not keys then return nil end
  if not roleId then return A.STR_MISSING end
  if not key then return A.STR_MISSING end
  if not keys[key] then return A.STR_INVALID end
  local bindings = A.loadBindings()
  local bound = bindings[key]
  if bound and bound.role ~= roleId then return A.STR_USED end
  if not bound then
    bindings[key] = {role = roleId, at = os.time()}
    A.saveBindings()
    S.trace('SRV access key bound to role ' .. roleId .. ' (' .. keys[key] .. ')')
  end
  return nil
end

function A.refuse(S, controller, roleId, reason)
  local name = controller:GetName()
  A.nextTempRole = A.nextTempRole + 1
  A.refused[name] = {pc = controller, reason = reason, at = os.time(), sid = A.nextTempRole}
  controller.RoleId = A.nextTempRole
  S.trace('SRV access refused for ' .. name .. ' role=' .. tostring(roleId) .. ' reason=' .. reason)
end

-- Called from S.findPlayerStart. Returns true when the join is allowed.
function A.admit(S, controller, roleId, incomingName)
  if controller:IsLocalController() then return true end
  local key = A.parsePortal(incomingName)
  local reason = A.check(S, roleId, key)
  if reason then
    A.refuse(S, controller, roleId, reason)
    S.trace('SRV access key length ' .. tostring(key and #key or 0))
    return false
  end
  A.pending[controller:GetName()] = key
  return true
end

function A.attach(player)
  player.accessKey = A.pending[player.pc:GetName()]
  A.pending[player.pc:GetName()] = nil
end

function A.kick(S, pc, reason)
  local msg = SIsKicked:New()
  msg.strId = reason
  S.send(pc, msg)
end

-- CLoadBsFinish from a refused client: it has loaded the map and can show the message.
function A.onLoadFinished(S, sid)
  for _, r in pairs(A.refused) do
    if r.sid == sid and not r.toldAt then
      r.toldAt = os.time()
      A.kick(S, r.pc, r.reason)
      return true
    end
  end
  return false
end

function A.isRefused(pc)
  return A.refused[pc:GetName()] ~= nil
end

function A.drop(S, pc, why)
  if not UE4.UKismetSystemLibrary.IsValid(pc) then return end
  S.trace('SRV access dropping ' .. pc:GetName() .. ' (' .. why .. ')')
  local pawn = pc:K2_GetPawn()
  if pawn and not S.players[pc:GetName()] then
    pc:UnPossess()
    pawn:K2_DestroyActor()
  end
  pc:K2_DestroyActor()
end

-- A connection that never became a player (no portal, or an error before the access check) is dropped.
A.strays = {}
function A.dropStrays(S, now)
  local arr = UE4.TArray(UE4.AActor)
  UE4.UGameplayStatics.GetAllActorsOfClass(S.world(), UE4.APlayerController, arr)
  local alive = {}
  for i = 1, arr:Length() do
    local pc = arr:Get(i)
    local name = pc:GetName()
    if not pc:IsLocalController() and not S.players[name] and not A.refused[name] then
      alive[name] = true
      A.strays[name] = A.strays[name] or now
      if now - A.strays[name] >= A.LOAD_TIMEOUT then A.drop(S, pc, 'never joined') end
    end
  end
  for name in pairs(A.strays) do if not alive[name] then A.strays[name] = nil end end
end

function A.tick(S)
  local now = os.time()
  for name, r in pairs(A.refused) do
    if not UE4.UKismetSystemLibrary.IsValid(r.pc) then
      A.refused[name] = nil
    else
      if not r.hidden then
        r.hidden = true
        local pawn = r.pc:K2_GetPawn()
        if pawn then r.pc:UnPossess(); pawn:K2_DestroyActor() end
      end
      if (r.toldAt and now - r.toldAt >= A.KICK_GRACE) or now - r.at >= A.LOAD_TIMEOUT then
        A.drop(S, r.pc, 'refused')
        A.refused[name] = nil
      end
    end
  end
  if now - (A.lastCheck or 0) >= A.CHECK_SECONDS then
    A.lastCheck = now
    A.keys = A.readKeys()
  end
  if not A.keys then return end
  A.dropStrays(S, now)
  local bindings = A.loadBindings()
  for _, player in pairs(S.players) do
    if not player.offline and not player.gsAuth and UE4.UKismetSystemLibrary.IsValid(player.pc) then
      local key = player.accessKey
      local bound = key and bindings[key]
      local reason
      if not key then reason = A.STR_MISSING
      elseif not A.keys[key] then reason = A.STR_INVALID
      elseif bound and bound.role ~= player.roleId then reason = A.STR_USED end
      if reason and not player.kickedAt then
        player.kickedAt = now
        S.trace('SRV access revoked for role ' .. tostring(player.roleId) .. ' reason=' .. reason)
        A.kick(S, player.pc, reason)
      elseif player.kickedAt and now - player.kickedAt >= A.KICK_GRACE then
        A.drop(S, player.pc, 'revoked')
      end
    end
  end
end

return A
