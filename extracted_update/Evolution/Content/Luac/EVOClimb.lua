-- Window glass and climbing over walls/windows for the replacement BS.
-- Contract: docs/reverse-engineering/NETWORK.md, "Windows and climbing".
local W = {}
W.RESTORE_SECONDS = 600
W.RESTORE_RETRY_SECONDS = 10
W.RESTORE_CLEARANCE = 200
W.CLIMB_SECONDS = 2
W.DOOR_SECONDS = 3
W.DOOR_RADIUS = 500
W.TICK_MS = 50
W.broken = {}

local function playerNear(S, pos)
  for _, player in pairs(S.players) do
    local pawn = player.pawn
    if pawn and UE4.UKismetSystemLibrary.IsValid(pawn) then
      if UE4.UKismetMathLibrary.Vector_Distance(pawn:K2_GetActorLocation(), pos) < W.RESTORE_CLEARANCE then return true end
    end
  end
end

function W.restore(S, window)
  local entry = W.broken[window]
  if not entry or not UE4.UKismetSystemLibrary.IsValid(window) then
    W.broken[window] = nil
    return
  end
  if playerNear(S, window:K2_GetComponentLocation()) then
    Utils.Delay(entry, W.RESTORE_RETRY_SECONDS, function() W.restore(S, window) end)
    return
  end
  W.broken[window] = nil
  window:SetStaticMesh(entry.mesh)
  window.IsBroken = false
end

function W.hit(S, window)
  if not window or not UE4.UKismetSystemLibrary.IsValid(window) or window.IsBroken or W.broken[window] then return 'ignored' end
  local entry = {mesh = window.originalStaticMesh or window.StaticMesh}
  W.broken[window] = entry
  window.IsBroken = true
  window:SetStaticMesh(nil)
  Utils.Delay(entry, W.RESTORE_SECONDS, function() W.restore(S, window) end)
  return 'broken ' .. window:GetName()
end

local function climbKey(pawn)
  local l, h = pawn.WallLocation, pawn.WallHeight
  if not l or not h then return nil end
  return string.format('%.1f,%.1f,%.1f/%.1f,%.1f,%.1f', l.X, l.Y, l.Z, h.X, h.Y, h.Z)
end

function W.tick(S)
  for _, p in pairs(S.players) do
    local pawn = p.pawn
    if p.loggedIn and not p.offline and UE4.UKismetSystemLibrary.IsValid(pawn) then
      local key = climbKey(pawn)
      if p.climbKey == nil or p.climbPawn ~= pawn then
        p.climbPawn, p.climbKey = pawn, key or false
        pcall(S.doors.hookPawn, pawn)
      elseif key and key ~= p.climbKey then
        p.climbKey = key
        S.trace('SRV climb ' .. tostring(p.roleId) .. ' ' .. key)
        W.relax(S, p, W.CLIMB_SECONDS, true)
      end
    end
  end
end

function W.relax(S, p, seconds, climbing)
  local pawn = p.pawn
  local climb = {}
  p.climb = climb
  pawn:GMSetCheck(false)
  Utils.Delay(climb, seconds, function()
    if p.climb ~= climb then return end
    p.climb = nil
    if not UE4.UKismetSystemLibrary.IsValid(pawn) then return end
    pawn:GMSetCheck(not (p.flying or p.checkOff))
    if climbing then
      pawn.WallLocation = UE4.FVector(0, 0, 0)
      p.climbKey = climbKey(pawn) or false
    end
  end)
end

function W.relaxNear(S, pos, why)
  local n = 0
  for _, p in pairs(S.players) do
    local pawn = p.pawn
    if p.loggedIn and not p.offline and UE4.UKismetSystemLibrary.IsValid(pawn)
      and UE4.UKismetMathLibrary.Vector_Distance(pawn:K2_GetActorLocation(), pos) < W.DOOR_RADIUS then
      W.relax(S, p, W.DOOR_SECONDS, p.climb ~= nil)
      n = n + 1
    end
  end
  if n > 0 then S.trace('SRV door pass ' .. why .. ' players=' .. n) end
end

function W.install(S)
  SystemBuildingMgr = rawget(_G, 'SystemBuildingMgr') or {}
  function SystemBuildingMgr.OnHitWindow(window)
    local ok, res = pcall(W.hit, S, window)
    S.trace('SRV window ' .. tostring(res))
  end
end

function W.startTicks(S)
  Global.g_Ticker:RegisterTick(W, function()
    local ok, err = pcall(W.tick, S)
    if not ok then S.trace('SRV climb error ' .. tostring(err)) end
    return W.TICK_MS
  end, W.TICK_MS)
end

return W
