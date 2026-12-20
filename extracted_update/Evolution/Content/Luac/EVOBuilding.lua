-- Player buildings for the replacement BS. Contract: docs/reverse-engineering/NETWORK.md, "Building".
local B = {records = {}, actors = {}, nextId = 5000000}
B.REACH = 2500
B.OBSTACLE_RADIUS = 300
B.RESOURCE_CLEARANCE = 800
B.ROAD_SAMPLE = 250
B.WATER_DEPTH = 30
B.GRID = 2000
B.STR = {material = 8, obstacle = 455, location = 888, road = 801, water = 800, place = 345}

local function valid(a) return a and UE4.UKismetSystemLibrary.IsValid(a) end

local function cellKey(x, y) return math.floor(x / B.GRID) .. ':' .. math.floor(y / B.GRID) end

local function index(rec, add)
  local key = cellKey(rec.x, rec.y)
  B.grid = B.grid or {}
  local cell = B.grid[key]
  if add then
    if not cell then cell = {}; B.grid[key] = cell end
    cell[rec.id] = rec
  elseif cell then
    cell[rec.id] = nil
  end
end

-- Any building within radius (2D) of x, y.
function B.near(x, y, radius)
  if not B.grid then return nil end
  local span = math.ceil(radius / B.GRID)
  local cx, cy = math.floor(x / B.GRID), math.floor(y / B.GRID)
  for i = cx - span, cx + span do
    for j = cy - span, cy + span do
      local cell = B.grid[i .. ':' .. j]
      if cell then
        for _, rec in pairs(cell) do
          if (rec.x - x) ^ 2 + (rec.y - y) ^ 2 < radius ^ 2 then return rec end
        end
      end
    end
  end
end

function B.blocksResource(p)
  return B.near(p.X, p.Y, B.RESOURCE_CLEARANCE) ~= nil
end

function B.alert(S, player, stringId, args)
  local msg = SAlert:New()
  local s = StringIdAndArgs:New()
  s.stringId = stringId
  if args then s.args = args end
  msg.stringIdAndArgs = s
  S.send(player.pc, msg)
end

local function isFacility(cfgId)
  local item = ItemCfg:Get(cfgId)
  return item and item.type == ItemType.Facility
end

local function materials(cfg)
  local out = {}
  local list = cfg.buildMaterial
  for i = 1, (list and list:size() or 0) do
    local m = list:get(i)
    if m.itemId > 0 and m.number > 0 then out[m.itemId] = (out[m.itemId] or 0) + m.number end
  end
  return out
end

local function haveCount(bag, itemId)
  local n = 0
  for _, it in pairs(bag.items) do
    if it.itemId == itemId and (it.posType == 0 or it.posType == 2) then n = n + it.number end
  end
  return n
end

local function canPay(S, player, cost)
  local bag = S.inventory.bagOf(player)
  for itemId, n in pairs(cost) do
    if haveCount(bag, itemId) < n then return false end
  end
  return true
end

local function pay(S, player, cost)
  local spent = {}
  for itemId, n in pairs(cost) do
    S.inventory.consume(S, player, itemId, n)
    spent[#spent + 1] = itemId .. 'x' .. n
  end
  return table.concat(spent, ',')
end

-- The shared client check (BuildingObject:CheckBuildStatus) on the hidden prototype, as BuildUtils.Build does.
function B.clientCheck(cfgId, pos, rot)
  BuildUtils.GetBuild(cfgId)
  local proto = BuildUtils.GetBuildObject(cfgId)
  if not valid(proto) then return true, 'no prototype' end
  proto:K2_SetActorLocationAndRotation(pos, rot, false, nil, false)
  proto.BuildFailReason = nil
  local ok, res = pcall(function() return proto:CheckBuildStatus() end)
  local reason = proto.BuildFailReason
  proto:K2_SetActorLocation(BuildUtils.BuildInitPos)
  if not ok then return true, 'check error ' .. tostring(res) end
  return res, reason
end

local function isBuilding(actor)
  return valid(actor) and actor:Cast(UE4.ABP_EBS_BuildingObject_C) ~= nil
end

local function traceDown(S, x, y, top, bottom)
  local hit = UE4.FHitResult()
  UE4.UKismetSystemLibrary.LineTraceSingle(S.world(), UE4.FVector(x, y, top), UE4.FVector(x, y, bottom),
    UE4.ETraceTypeQuery.TraceTypeQuery1, true, UE4.TArray(UE4.AActor), UE4.EDrawDebugTrace.None, hit, true)
  return hit.bBlockingHit and hit or nil
end

-- Asphalt is a concrete static mesh, not landscape (the road raster uses the same test).
local function asphaltAt(S, x, y, z)
  local hit = traceDown(S, x, y, z + 1000, z - 1500)
  if not hit or isBuilding(hit.HitObjectHandle.Actor) then return false end
  local pm, land = '-', false
  pcall(function() pm = hit.PhysMaterial:GetName() end)
  pcall(function() land = UE4.UKismetSystemLibrary.GetClassDisplayName(hit.Component:GetClass()) == 'LandscapeHeightfieldCollisionComponent' end)
  return pm == 'PM_Concrete' and not land
end

function B.onRoad(S, pos)
  if asphaltAt(S, pos.X, pos.Y, pos.Z) then return true end
  for i = 0, 7 do
    local a = i * math.pi / 4
    if asphaltAt(S, pos.X + B.ROAD_SAMPLE * math.cos(a), pos.Y + B.ROAD_SAMPLE * math.sin(a), pos.Z) then return true end
  end
  return false
end

function B.inWater(S, pos)
  local ground = traceDown(S, pos.X, pos.Y, pos.Z + 1000, pos.Z - 3000)
  if not ground then return false end
  local g = ground.ImpactPoint
  local waterZ = BattleUtils.GetWaterLevel(UE4.FVector(g.X, g.Y, g.Z))
  return waterZ > g.Z - 4900 and waterZ - g.Z > B.WATER_DEPTH
end

local function obstacle(S, pos)
  local R = S.resources
  for _, o in pairs(R.objects) do
    if (o.type == 'mine' or o.type == 'plant') and valid(o.actor) then
      local l = o.actor:K2_GetActorLocation()
      if (l.X - pos.X) ^ 2 + (l.Y - pos.Y) ^ 2 < B.OBSTACLE_RADIUS ^ 2 and math.abs(l.Z - pos.Z) < 1000 then return o end
    end
  end
end

-- Our placement rules (the original server rules are lost): returns a refusal string id and a reason.
function B.refusal(S, player, cfg, pos, rot, onGround)
  local loc = player.pawn:K2_GetActorLocation()
  if UE4.UKismetMathLibrary.Vector_Distance(loc, pos) > B.REACH then return B.STR.place, 'too far' end
  if S.resources.inLocation(pos.X, pos.Y) then return B.STR.location, 'location zone' end
  if onGround or cfg.type == BuildPartType.Foundation then
    if B.onRoad(S, pos) then return B.STR.road, 'road' end
    if B.inWater(S, pos) then return B.STR.water, 'water' end
    if cfg.type == BuildPartType.Foundation then
      local o = obstacle(S, pos)
      if o then return B.STR.obstacle, 'over ' .. o.type .. ' ' .. o.actor.InstanceId end
    end
  end
  local ok, reason = B.clientCheck(cfg.id, pos, rot)
  if not ok then
    if onGround then return B.STR.obstacle, 'client check ' .. tostring(reason) end
    S.trace('SRV build check (ignored for a child part): ' .. tostring(reason))
  end
end

function B.spawn(S, rec)
  local cfg = BuildPartCfg:Get(rec.cfgId)
  local cls = BuildUtils.GetBuild(rec.cfgId)
  local t = UE4.FTransform()
  t.Translation, t.Scale3D = UE4.FVector(rec.x, rec.y, rec.z), UE4.FVector(1, 1, 1)
  t.Rotation = UE4.FRotator(rec.pitch or 0, rec.yaw or 0, rec.roll or 0):ToQuat()
  local actor = UE4.UGameplayStatics.BeginDeferredActorSpawnFromClass(S.world(), cls, t, UE4.ESpawnActorCollisionHandlingMethod.AlwaysSpawn, nil)
  actor.CfgId, actor.InstanceId, actor.OwnerId = rec.cfgId, rec.id, rec.owner
  actor.Hp = rec.hp or cfg.hp
  UE4.UGameplayStatics.FinishSpawningActor(actor, t)
  pcall(function() actor:BuildFinish() end)
  B.records[rec.id] = rec
  B.actors[rec.id] = actor
  index(rec, true)
  B.nextId = math.max(B.nextId, rec.id)
  return actor
end

local function vec(v)
  return UE4.FVector(v.x, v.y, v.z)
end

local function place(S, player, cfgId, pos, rot, parent, bagInstanceId, onGround)
  if not player or not valid(player.pawn) or player.pawn.bDead then return 'no player' end
  local cfg = BuildPartCfg:Get(cfgId)
  if not cfg then return 'unknown cfg ' .. tostring(cfgId) end
  if (cfg.hp or 0) <= 0 then return 'unsupported cfg ' .. cfgId end
  local strId, why = B.refusal(S, player, cfg, pos, rot, onGround)
  if strId then
    B.alert(S, player, strId)
    return 'refused ' .. cfgId .. ': ' .. why
  end
  local ctx
  if B.checkPlace then
    local args
    strId, args, ctx = B.checkPlace(S, player, cfg, pos, parent)
    if strId then
      B.alert(S, player, strId, args)
      return 'refused ' .. cfgId .. ': ' .. tostring(ctx)
    end
  end
  local cost
  if bagInstanceId and bagInstanceId > 0 or isFacility(cfgId) then
    cost = {[cfgId] = 1}
  else
    cost = materials(cfg)
    if B.adjustCost then cost = B.adjustCost(S, player, cfg, pos, cost) end
  end
  if not canPay(S, player, cost) then
    B.alert(S, player, B.STR.material)
    return 'not enough materials for ' .. cfgId
  end
  local spent = pay(S, player, cost)
  B.nextId = B.nextId + 1
  local rec = {id = B.nextId, cfgId = cfgId, owner = player.roleId, x = pos.X, y = pos.Y, z = pos.Z,
    pitch = rot.Pitch, yaw = rot.Yaw, roll = rot.Roll, parent = parent or -1, createdAt = os.time()}
  B.spawn(S, rec)
  if B.afterPlace then B.afterPlace(S, player, rec, ctx) end
  local msg = SBuildPart:New()
  msg.roleId, msg.instanceId, msg.cfgId = player.roleId, rec.id, cfgId
  msg.pos.x, msg.pos.y, msg.pos.z = pos.X, pos.Y, pos.Z
  msg.rotator.pitch, msg.rotator.yaw, msg.rotator.roll = rot.Pitch, rot.Yaw, rot.Roll
  S.send(player.pc, msg)
  S.persist.save(S, 'build')
  return string.format('built %d #%d at %.0f %.0f %.0f parent %s for %s', cfgId, rec.id, pos.X, pos.Y, pos.Z, tostring(parent), spent)
end

local function remove(S, id, out)
  local rec = B.records[id]
  if not rec then return end
  for childId, child in pairs(B.records) do
    if child.parent == id then remove(S, childId, out) end
  end
  local actor = B.actors[id]
  if valid(actor) then actor:K2_DestroyActor() end
  B.records[id], B.actors[id] = nil, nil
  index(rec, false)
  if B.onRemove then B.onRemove(S, rec) end
  out[#out + 1] = rec
end

function B.removeTree(S, id)
  local out = {}
  remove(S, id, out)
  return out
end

function B.canManage(S, player, rec)
  return rec.owner == player.roleId or S.isGm(player)
end

function B.destroy(S, player, id)
  local rec = B.records[id]
  if not rec then return 'no building ' .. tostring(id) end
  if not B.canManage(S, player, rec) then return 'no right to dismantle ' .. id end
  local removed = {}
  remove(S, id, removed)
  local refunds = {}
  for _, r in ipairs(removed) do
    local msg = SDestroyBuilding:New()
    msg.buildingId, msg.cfgId = r.id, r.cfgId
    S.send(player.pc, msg)
    if isFacility(r.cfgId) and r.owner == player.roleId and not (B.noRefund and B.noRefund[r.cfgId]) then
      S.inventory.add(S, player, r.cfgId, 1)
      refunds[#refunds + 1] = r.cfgId
    end
  end
  S.persist.save(S, 'destroy')
  return 'destroyed ' .. #removed .. ' parts from #' .. id .. (#refunds > 0 and (', returned ' .. table.concat(refunds, ',')) or '')
end

function B.upgrade(S, player, id)
  local rec, actor = B.records[id], B.actors[id]
  if not rec or not valid(actor) then return 'no building ' .. tostring(id) end
  if not B.canManage(S, player, rec) then return 'no right to upgrade ' .. id end
  local cfg = BuildPartCfg:Get(rec.cfgId)
  local nextCfg = cfg and cfg.nextId ~= -1 and BuildPartCfg:Get(cfg.nextId)
  if not nextCfg then return 'no upgrade for ' .. rec.cfgId end
  local cost = materials(nextCfg)
  if not canPay(S, player, cost) then
    B.alert(S, player, B.STR.material)
    return 'not enough materials to upgrade ' .. id
  end
  local spent = pay(S, player, cost)
  BuildUtils.GetBuild(nextCfg.id)
  local ok = pcall(function() actor:MulticastUpdate() end)
  if not ok or actor.CfgId ~= nextCfg.id then actor.CfgId = nextCfg.id end
  actor.Hp = nextCfg.hp
  rec.cfgId, rec.hp = nextCfg.id, nil
  local msg = SUpGradeBuilding:New()
  msg.buildingId = id
  S.send(player.pc, msg)
  S.persist.save(S, 'upgrade')
  return 'upgraded #' .. id .. ' to ' .. nextCfg.id .. ' for ' .. spent
end

function B.collect()
  local out = {}
  for id, rec in pairs(B.records) do
    local actor = B.actors[id]
    local hp = valid(actor) and actor.Hp or rec.hp
    out[#out + 1] = {id = id, cfgId = rec.cfgId, owner = rec.owner, x = rec.x, y = rec.y, z = rec.z,
      pitch = rec.pitch, yaw = rec.yaw, roll = rec.roll, parent = rec.parent, hp = hp, createdAt = rec.createdAt}
  end
  table.sort(out, function(a, b) return a.id < b.id end)
  return out
end

function B.restore(S, list)
  local n = 0
  for _, rec in ipairs(list or {}) do
    if BuildPartCfg:Get(rec.cfgId) then
      local ok, err = pcall(B.spawn, S, rec)
      if ok then n = n + 1 else S.trace('SRV building restore error #' .. tostring(rec.id) .. ': ' .. tostring(err)) end
    end
  end
  S.trace('SRV buildings restored: ' .. n)
end

B.DOOR_REACH = 800

local function canOpenDoor(S, player, actor, rec)
  return S.territory.canUse(player, rec, 'door')
end

-- BuildingState: 0 closed, 1 opened outward, 2 inward. BP_BuildingDoor.OpenDoor(BuildingState) is the event that
-- reaches clients and calls OpenTheDoor there; OpenTheDoor itself is Lua-overridden and stays local.
function B.setDoor(S, player, id, state)
  local rec, actor = B.records[id], B.actors[id]
  if not rec or not valid(actor) then return 'no door ' .. tostring(id) end
  local cfg = BuildPartCfg:Get(rec.cfgId)
  if not cfg or cfg.functionType ~= BuildFunctionType.Door then return 'not a door ' .. tostring(id) end
  if UE4.UKismetMathLibrary.Vector_Distance(actor:K2_GetActorLocation(), player.pawn:K2_GetActorLocation()) > B.DOOR_REACH then
    return 'door ' .. id .. ' too far'
  end
  if state ~= 0 and not canOpenDoor(S, player, actor, rec) then
    S.territory.deny(player)
    return 'door ' .. id .. ' locked for ' .. player.roleId
  end
  actor.BuildingState = state
  local ok, err = pcall(function() actor:OpenDoor(state) end)
  pcall(function() actor:FlushNetDormancy() end)
  return (state == 0 and 'closed' or 'opened') .. ' door ' .. id .. ' state ' .. state .. (ok and '' or (' (' .. tostring(err) .. ')'))
end

local function handle(S, name, fn)
  S.handlers[name] = function(player, msg)
    if not player then return end
    local ok, result = pcall(fn, player, msg)
    S.trace('SRV ' .. name .. ' by ' .. player.roleId .. ': ' .. tostring(result) .. (ok and '' or ' (error)'))
  end
end

local function rotOf(r) return UE4.FRotator(r.pitch, r.yaw, r.roll) end

function B.install(S)
  handle(S, 'CBuildPart', function(player, msg)
    return place(S, player, msg.id, vec(msg.pos), rotOf(msg.rotator), -1, msg.instanceId, true)
  end)
  handle(S, 'CBuildChildPart', function(player, msg)
    local parent = B.records[msg.parentInsId] and msg.parentInsId or -1
    return place(S, player, msg.typeId, vec(msg.pos), rotOf(msg.rotator), parent, msg.instanceId, parent == -1)
  end)
  handle(S, 'CBuildJiaju', function(player, msg)
    local parent = B.records[msg.parentInsId] and msg.parentInsId or -1
    return place(S, player, msg.typeId, vec(msg.pos), rotOf(msg.rotator), parent, msg.instanceId, parent == -1)
  end)
  handle(S, 'CDestroyBuilding', function(player, msg) return B.destroy(S, player, msg.buildingId) end)
  handle(S, 'CConfirmDestroyBuilding', function(player, msg) return B.destroy(S, player, msg.instanceId) end)
  handle(S, 'CUpGradeBuilding', function(player, msg) return B.upgrade(S, player, msg.buildingId) end)
  handle(S, 'COpenDoor', function(player, msg) return B.setDoor(S, player, msg.buildingInstanceId, msg.isOutOpen and 1 or 2) end)
  handle(S, 'CCloseDoor', function(player, msg) return B.setDoor(S, player, msg.buildingInstanceId, 0) end)
  function S.gm.buildings()
    local n, owners = 0, {}
    for _, rec in pairs(B.records) do
      n = n + 1
      owners[rec.owner] = (owners[rec.owner] or 0) + 1
    end
    local parts = {}
    for owner, c in pairs(owners) do parts[#parts + 1] = owner .. ':' .. c end
    return n .. ' buildings ' .. table.concat(parts, ' ')
  end
end

return B
