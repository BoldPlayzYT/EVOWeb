-- Repair at the repair table for the replacement BS. Contract: docs/reverse-engineering/NETWORK.md, "Repair".
local F = {tables = {}, nextTableId = 900000}
F.TABLE_CFG = 5019
F.USE_DISTANCE = 800
-- Own choice (the client has no number): every repair takes 20% of ItemCfg.duration off maxDuration for good.
F.LOSS = 0.2
local POS_BAG, POS_QUICK_USE = 0, 2

function F.spawnTable(S, location, yaw, id)
  if not id then
    F.nextTableId = F.nextTableId + 1
    id = F.nextTableId
  end
  F.nextTableId = math.max(F.nextTableId, id)
  local t = UE4.FTransform()
  t.Translation, t.Scale3D = location, UE4.FVector(1, 1, 1)
  t.Rotation = UE4.FRotator(0, yaw or 0, 0):ToQuat()
  local cls = UE4.UClass.Load(BuildUtils.BuildPath .. BuildPartCfg:Get(F.TABLE_CFG).model)
  local actor = UE4.UGameplayStatics.BeginDeferredActorSpawnFromClass(S.world(), cls, t, UE4.ESpawnActorCollisionHandlingMethod.AlwaysSpawn, nil)
  actor.CfgId, actor.InstanceId, actor.OwnerId = F.TABLE_CFG, id, 0
  UE4.UGameplayStatics.FinishSpawningActor(actor, t)
  F.tables[id] = {actor = actor, pos = {x = location.X, y = location.Y, z = location.Z}, yaw = yaw or 0}
  return id
end

function F.removeTable(id)
  local tbl = F.tables[id]
  if not tbl then return end
  if UE4.UKismetSystemLibrary.IsValid(tbl.actor) then tbl.actor:K2_DestroyActor() end
  F.tables[id] = nil
end

function F.collect()
  local out = {}
  for id, tbl in pairs(F.tables) do out[#out + 1] = {id = id, pos = tbl.pos, yaw = tbl.yaw} end
  return out
end

function F.restore(S, list)
  for _, t in ipairs(list or {}) do F.spawnTable(S, UE4.FVector(t.pos.x, t.pos.y, t.pos.z), t.yaw, t.id) end
end

-- GM tables and repair tables built by players (BuildFunctionType.Fix).
local function nearTable(S, player, id)
  local actor = F.tables[id] and F.tables[id].actor
  if not actor then
    local rec = S.building.records[id]
    local cfg = rec and BuildPartCfg:Get(rec.cfgId)
    actor = cfg and cfg.functionType == BuildFunctionType.Fix and S.building.actors[id]
  end
  if not actor or not UE4.UKismetSystemLibrary.IsValid(actor) or not UE4.UKismetSystemLibrary.IsValid(player.pawn) then return false end
  return UE4.UKismetMathLibrary.Vector_Distance(actor:K2_GetActorLocation(), player.pawn:K2_GetActorLocation()) <= F.USE_DISTANCE
end

local function haveCount(bag, itemId)
  local n = 0
  for _, it in pairs(bag.items) do
    if it.itemId == itemId and (it.posType == POS_BAG or it.posType == POS_QUICK_USE) then n = n + it.number end
  end
  return n
end

function F.fix(S, player, msg)
  local I = S.inventory
  local bag = I.bagOf(player)
  if not nearTable(S, player, msg.buildingInstanceId) then return 'no repair table ' .. tostring(msg.buildingInstanceId) end
  local targets = {bag.items[msg.instanceId]}
  if not targets[1] then return 'no item ' .. tostring(msg.instanceId) end
  if msg.partIds and msg.partIds.size and msg.partIds:size() > 0 then
    for _, partId in HashSet.__pairs(msg.partIds) do
      if bag.items[partId] and partId ~= msg.instanceId then targets[#targets + 1] = bag.items[partId] end
    end
  end
  local cost = {}
  for _, it in ipairs(targets) do
    local fixCfg, cfg = FixItemCfg:Get(it.itemId), ItemCfg:Get(it.itemId)
    if not fixCfg or not fixCfg.canFixInBuilding or not cfg or (cfg.duration or 0) <= 0 then return 'not repairable ' .. it.itemId end
    if not S.craft.isUnlocked(player.roleId, S.craft.formulaOfItem(it.itemId)) then
      S.building.alert(S, player, 982)
      return 'blueprint locked ' .. it.itemId
    end
    if it.duration >= it.maxDuration then return 'full ' .. it.itemId end
    if it.maxDuration - math.floor(cfg.duration * F.LOSS + 0.5) <= 0 then return 'worn out ' .. it.itemId end
    for j = 1, fixCfg.fixInBuildingItems:size() do
      local need = fixCfg.fixInBuildingItems:get(j)
      if need.itemId > 0 and need.number > 0 then cost[need.itemId] = (cost[need.itemId] or 0) + need.number end
    end
  end
  for itemId, n in pairs(cost) do
    if haveCount(bag, itemId) < n then return 'not enough ' .. itemId end
  end
  local spent = {}
  for itemId, n in pairs(cost) do
    I.consume(S, player, itemId, n)
    spent[#spent + 1] = itemId .. 'x' .. n
  end
  local done = {}
  for _, it in ipairs(targets) do
    local full = ItemCfg:Get(it.itemId).duration
    local before = it.duration .. '/' .. it.maxDuration
    it.maxDuration = it.maxDuration - math.floor(full * F.LOSS + 0.5)
    it.duration = it.maxDuration
    S.wear.sendDuration(S, player, it)
    done[#done + 1] = it.itemId .. ' #' .. it.instanceId .. ' ' .. before .. ' -> ' .. it.duration .. '/' .. it.maxDuration
  end
  local reply = SFixItem:New()
  reply.buildingInstanceId = msg.buildingInstanceId
  S.send(player.pc, reply)
  return table.concat(done, ', ') .. ' for ' .. table.concat(spent, ',')
end

function F.install(S)
  function S.handlers.CFixItem(player, msg)
    if not player then return end
    local ok, result = pcall(F.fix, S, player, msg)
    S.trace('SRV fix ' .. tostring(msg.instanceId) .. ' by ' .. player.roleId .. ': ' .. tostring(result) .. (ok and '' or ' (error)'))
  end
  function S.gm.addfix(player)
    local pawn = player.pawn
    local loc, fwd = pawn:K2_GetActorLocation(), pawn:GetActorForwardVector()
    local x, y = loc.X + fwd.X * 300, loc.Y + fwd.Y * 300
    local z = S.groundZ(x, y) or (loc.Z - 90)
    local id = F.spawnTable(S, UE4.FVector(x, y, z), pawn:K2_GetActorRotation().Yaw + 180)
    return string.format('repair table %d at %.0f %.0f %.0f', id, x, y, z)
  end
  function S.gm.delfix(player)
    local best, bestD
    local loc = player.pawn:K2_GetActorLocation()
    for id, tbl in pairs(F.tables) do
      local d = UE4.UKismetSystemLibrary.IsValid(tbl.actor) and UE4.UKismetMathLibrary.Vector_Distance(tbl.actor:K2_GetActorLocation(), loc)
      if d and (not bestD or d < bestD) then best, bestD = id, d end
    end
    if not best then return 'no repair table' end
    F.removeTable(best)
    return 'removed repair table ' .. best
  end
end

return F
