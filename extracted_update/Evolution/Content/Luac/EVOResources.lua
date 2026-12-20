-- World resources for the replacement BS: ore rocks (BP_Mine_*) and loot containers (BP_Trash_*).
-- The original spawn positions, drop mapping and respawn rules were server-side and are lost; the
-- values below are our own. Contract: docs/reverse-engineering/NETWORK.md, "World resources".
local R = {objects = {}, nextId = 700000}
R.MINE_COUNT = 3000
R.RESPAWN_SECONDS = 1200
R.RESOURCE_RESPAWN_SECONDS = 180
-- An opened container keeps its spot and its open look, and is refilled and locked again after this
-- delay (the client closes the lid on OnRep_IsLocked). The original delay is unknown; this one is ours.
R.TRASH_REFILL_SECONDS = 1200
-- Boxes recorded with `markbox <id> room` stand behind a key-card door; refill delay by door colour
-- (DoorCardCfg doorId 1 green, 2 yellow, 3 red). User's numbers.
R.ROOM_REFILL_SECONDS = {[1] = 1800, [2] = 3600, [3] = 5400}
R.MELEE_DISTANCE = 600
R.FIST_DAMAGE = 5
R.PICKAXES = {[2103] = true, [2104] = true, [2105] = true}
R.AXES = {[2100] = true, [2101] = true, [2102] = true, [2190] = true}
R.WRONG_TOOL_FACTOR = 0.3
-- From a video: a steel axe (MeleeWeaponCfg damage 35) fells a 300 hp tree in 4 hits giving 90, 90, 90
-- and 130 wood. So a hit removes about 90 hp, yield equals the hp removed, and felling adds 100.
R.RESOURCE_DAMAGE_FACTOR = 90 / 35
R.BREAK_BONUS = 100
R.TREE_INFO = '/Game/Blueprints/Tree/BP_TreeInfo.BP_TreeInfo_C'
R.TREE_SEARCH_RADIUS = 300
R.WOOD = 1000

-- MineCfg id -> yielded item (stone, saltpeter ore, iron ore). The rare steel flux on iron rock follows
-- players' memories, not data. Oil shale (370005) is not spawned: the original never released it
-- (docs/reverse-engineering/UNRELEASED.md).
R.MINES = {
  {cfgId = 370001, weight = 4, item = 1001},
  {cfgId = 370003, weight = 3, item = 1003},
  {cfgId = 370004, weight = 3, item = 1004, extra = {1510, 1, 0.1}},
}
R.trees = {}

-- Source -> DropItemCfg id, from the client's ItemGetWayCfg (handbook "where to get it" rows, whose id is
-- the DropItemCfg id) matched by source name.
R.TRASH_DROPS = {
  [390001] = 30019, [390101] = 30020, [390201] = 30021,
  [390002] = 30046,
  [390003] = 30013, [390103] = 30014, [390203] = 30015,
  [390004] = 30022, [390104] = 30023, [390204] = 30024,
  [390005] = 30025, [390105] = 30026, [390205] = 30027,
  [390006] = 30010, [390106] = 30011, [390206] = 30012,
  [390007] = 30001, [390107] = 30002, [390207] = 30003,
  [490001] = 30019, [490004] = 30022, [490005] = 30025, [490006] = 30010,
  [503901] = 23901, [503902] = 23902, [503903] = 23903,
}
-- ItemGetWayCfg parameter1 for these rows lists the StrongHold levels a container appears at.
R.TRASH_BY_LEVEL = {
  [1] = {390001, 390003, 390004, 390005, 390006, 390007},
  [2] = {390001, 390003, 390004, 390005, 390006, 390101, 390103, 390104, 390105, 390106, 390107},
  [3] = {390201, 390203, 390204, 390205, 390206, 390207},
}
R.ROAD_CFGS = {390002}
R.ROADS_FILE = 'evo-roads.json'
R.MANUAL_SPOTS_FILE = 'evo-trash-manual.json'
R.NPC_FILE = 'evo-npc-manual.json'
R.BARREL_FILE = 'evo-barrel-manual.json'
-- Location footprint mask (buildings of PVSHelperRegion locations and roadside shops, grown by 20 m) from
-- tools/build_poi_zones.py; mines, plants and roadside monuments stay out of it.
R.POI_FILE = 'evo-poi-zones.json'
R.poiZones = {}
R.AIM_DISTANCE = 10000
-- Wall-hung containers (SM_medicinechest_02: pivot at the bottom centre, 30 cm deep along X, 60 cm tall).
R.WALL_MODELS = {['/Game/Blueprints/Trash/BP_Trash_Medicine.BP_Trash_Medicine_C'] = {depth = 15, height = 30}}
R.WALL_MAX_NORMAL_Z = 0.5
-- The key-card glass cases (SM_props_bolixiang_01_rig) are modelled 90 degrees off the other boxes (long side
-- along X, lid hinge at -Y); recorded yaw is the player's, the turn is added at spawn (user-checked on the bench).
R.MODEL_YAW = {}
for _, m in ipairs({'BP_Trash_lvka', 'BP_Trash_lvka_huangka', 'BP_Trash_hongka'}) do
  R.MODEL_YAW['/Game/Blueprints/Trash/' .. m .. '.' .. m .. '_C'] = 90
end
-- Gas cylinders (BP_SystemGasCylinder, tag SpecialBomb): the client only plays effect 1503 on bBoom; HP,
-- blast radius and damage were server-side and are ours.
R.GAS_FILE = 'evo-gas-manual.json'
R.GAS_BP = '/Game/Blueprints/MechanismDevice/BP_SystemGasCylinder.BP_SystemGasCylinder_C'
R.GAS_HP = 10
R.GAS_RADIUS = 600
R.GAS_DAMAGE = 120
R.GAS_CHAIN_DELAY = 0.15
R.GAS_RESPAWN_SECONDS = 900
-- Electric boxes (BP_SystemElectricBrake, ElectricBrakeCfg 104): the client plays the blast on the
-- PlayBlastEffect multicast, the shock on a player on OnElectricShock(actor), and shows the broken mesh
-- while Status > 0. Radius, damage and cooldown were server-side and are ours.
R.PANEL_FILE = 'evo-panel-manual.json'
R.PANEL_BP = '/Game/Blueprints/MechanismDevice/BP_SystemElectricBrake.BP_SystemElectricBrake_C'
R.PANEL_CFG = 104
R.PANEL_RADIUS = 400
R.PANEL_DAMAGE = 60
R.PANEL_COOLDOWN = 900
R.PANEL_YAW_OFFSET = -90
R.HIT_ELECTRIC_BRAKE, R.HIT_SYSTEM_TRAP = 16, 15
R.HEAPS = {}
-- Composition 10 is left out: its three SM_props_oil_drum_blue drums are part of the mesh and cannot be
-- broken (the user saw fake drums).
for i = 1, 9 do R.HEAPS[i] = string.format('/Game/Blueprints/DustHeap/BP_DustHeap_Child%03d.BP_DustHeap_Child%03d_C', i, i) end
R.HEAP_SETBACK = 300
R.HEAP_FOOTPRINT = 350
R.HEAP_MAX_SLOPE = 0.25
R.HEAP_MAX_BUMP = 40
R.HEAP_SINK = 10
-- DustHeapItemCfg id -> DropItemCfg id (blue/yellow/red oil drum; red holds only crude oil).
R.BARRELS = {
  {cfgId = 391001, drop = 30043},
  {cfgId = 391002, drop = 30044},
  {cfgId = 391003, drop = 30045},
}
R.PLANT_COUNT = 4400
-- PlantCfg id -> {drop, ground}; drop from ItemGetWayCfg "野外采集…" rows.
R.PLANTS = {
  {cfgId = 380001, drop = 11501, ground = 'PM_Grass'},
  {cfgId = 380002, drop = 11503, ground = 'PM_Grass'},
  {cfgId = 380003, drop = 11505, ground = 'PM_Grass'},
  {cfgId = 380004, drop = 11507, ground = 'PM_Loess'},
  {cfgId = 380005, drop = 11509, ground = 'PM_Grass'},
  {cfgId = 380006, drop = 11511, ground = 'PM_Loess'},
  {cfgId = 380007, drop = 11513, ground = 'PM_Loess'},
}

local function pickWeighted(list)
  local total = 0
  for _, e in ipairs(list) do total = total + (e.weight or 1) end
  local roll = math.random() * total
  for _, e in ipairs(list) do
    roll = roll - (e.weight or 1)
    if roll <= 0 then return e end
  end
  return list[#list]
end

local function newId()
  R.nextId = R.nextId + 1
  return R.nextId
end

-- Thousands of world objects: no ticking on the server, and net dormancy so they are only considered for
-- replication after a change (flush).
local function spawnActor(S, path, location, rotation)
  local t = UE4.FTransform()
  t.Translation, t.Scale3D = location, UE4.FVector(1, 1, 1)
  t.Rotation = (rotation or UE4.FRotator(0, math.random(0, 359), 0)):ToQuat()
  local actor = S.world():SpawnActor(UE4.UClass.Load(path), t, UE4.ESpawnActorCollisionHandlingMethod.AlwaysSpawn)
  actor:SetActorTickEnabled(false)
  local comps = actor:K2_GetComponentsByClass(UE4.UActorComponent)
  for i = 1, comps:Length() do comps:Get(i):SetComponentTickEnabled(false) end
  actor:SetNetDormancy(UE4.ENetDormancy.DORM_DormantAll)
  return actor
end

local function flush(actor)
  if UE4.UKismetSystemLibrary.IsValid(actor) then actor:FlushNetDormancy() end
end

local function groundAt(S, x, y)
  local z = S.groundZ(x, y)
  if z and z > S.combat.MIN_LAND_Z then return UE4.FVector(x, y, z) end
end

function R.inLocation(x, y)
  local z = R.poiZones
  if not z.rows then return false end
  local i, j = math.floor((x + z.half) / z.cell), math.floor((y + z.half) / z.cell)
  local row = z.rows[tostring(i)] or z.rows[i]
  if row then
    for _, r in ipairs(row) do
      if j >= r[1] and j <= r[2] then return true end
    end
  end
  return false
end

-- Free-standing world objects go on bare landscape only: the trace down must hit the landscape (not a road
-- mesh, bridge, rock or building) under the point and MINE_CLEARANCE around it.
R.MINE_CLEARANCE = 300
local function onLandscape(S, x, y)
  local hit = UE4.FHitResult()
  UE4.UKismetSystemLibrary.LineTraceSingle(S.world(), UE4.FVector(x, y, 100000), UE4.FVector(x, y, -100000),
    UE4.ETraceTypeQuery.TraceTypeQuery1, false, UE4.TArray(UE4.AActor), UE4.EDrawDebugTrace.None, hit, true)
  if not hit.bBlockingHit then return false end
  local ok, name = pcall(function() return UE4.UKismetSystemLibrary.GetClassDisplayName(hit.Component:GetClass()) end)
  return ok and name == 'LandscapeHeightfieldCollisionComponent'
end

R.onLandscape = onLandscape

local function clearLand(S, x, y)
  local d = R.MINE_CLEARANCE
  return onLandscape(S, x, y) and onLandscape(S, x + d, y) and onLandscape(S, x - d, y)
    and onLandscape(S, x, y + d) and onLandscape(S, x, y - d)
end

local function randomPoint(S, cx, cy, radius)
  for _ = 1, 30 do
    local x, y
    if cx then
      local a, r = math.random() * 2 * math.pi, radius * math.sqrt(math.random())
      x, y = cx + r * math.cos(a), cy + r * math.sin(a)
    else
      repeat
        x, y = math.random(-S.combat.MAP_HALF, S.combat.MAP_HALF), math.random(-S.combat.MAP_HALF, S.combat.MAP_HALF)
      until not R.inLocation(x, y)
    end
    local p = groundAt(S, x, y)
    if p and not S.building.blocksResource(p) and (cx or clearLand(S, x, y)) then return p end
  end
end

-- Mines --------------------------------------------------------------------------------------------

function R.spawnMine(S, location, kind)
  kind = kind or pickWeighted(R.MINES)
  local cfg = MineCfg:Get(kind.cfgId)
  local actor = spawnActor(S, cfg.model, location)
  local id = newId()
  actor.InstanceId, actor.CfgId, actor.Hp = id, kind.cfgId, cfg.hp
  R.objects[id] = {type = 'mine', actor = actor, kind = kind, hp = cfg.hp, location = location}
  return id
end

local function resourceDamage(damage, rightTool)
  return math.max(1, math.floor(damage * R.RESOURCE_DAMAGE_FACTOR * (rightTool and 1 or R.WRONG_TOOL_FACTOR) + 0.5))
end

local function gather(S, player, state, damage, item)
  local done = math.min(state.hp, damage)
  state.hp = state.hp - done
  local amount = done + (state.hp <= 0 and R.BREAK_BONUS or 0)
  S.inventory.add(S, player, item, amount)
  return done, amount
end

function R.hitMine(S, player, obj, itemId, damage)
  local done, amount = gather(S, player, obj, resourceDamage(damage, R.PICKAXES[itemId]), obj.kind.item)
  obj.actor.Hp = obj.hp
  flush(obj.actor)
  local extra = obj.kind.extra
  if extra and math.random() < extra[3] then S.inventory.add(S, player, extra[1], extra[2]) end
  if obj.hp <= 0 then R.remove(S, obj, function() R.spawnMine(S, randomPoint(S) or obj.location) end, R.RESOURCE_RESPAWN_SECONDS) end
  return done, amount
end

-- Trees are placed StaticMeshActors (TreeCfg.model is the mesh name). A hit on one arrives without an
-- instance id; the server finds the tree at the impact point and spawns a replicated BP_TreeInfo there,
-- which the client binds to the nearest tree mesh (FoliageMgr.FindTree) for the blood bar and felling.
function R.treeModels()
  if not R.models then
    R.models = {}
    for id, cfg in pairs(TreeCfg) do
      if type(id) == 'number' then R.models[string.lower(cfg.model)] = cfg end
    end
  end
  return R.models
end

function R.findTree(S, point)
  local types = UE4.TArray(UE4.EObjectTypeQuery)
  types:Add(UE4.EObjectTypeQuery.WorldStatic)
  local actors = UE4.TArray(UE4.AStaticMeshActor)
  UE4.UKismetSystemLibrary.SphereOverlapActors(S.world(), point, R.TREE_SEARCH_RADIUS, types, UE4.AStaticMeshActor, nil, actors)
  local best, bestCfg, bestDist
  for i = 1, actors:Length() do
    local actor = actors:Get(i)
    local comp = actor:GetComponentByClass(UE4.UStaticMeshComponent)
    local cfg = comp and comp.StaticMesh and R.treeModels()[string.lower(comp.StaticMesh:GetName())]
    if cfg then
      local d = UE4.UKismetMathLibrary.Vector_Distance(point, actor:K2_GetActorLocation())
      if not best or d < bestDist then best, bestCfg, bestDist = actor, cfg, d end
    end
  end
  return best, bestCfg
end

function R.hitTree(S, player, point, itemId, damage)
  local actor, cfg = R.findTree(S, point)
  if not actor then return end
  local key = actor:GetName()
  local tree = R.trees[key]
  if not tree then
    tree = {actor = actor, cfg = cfg, hp = cfg.hp}
    R.trees[key] = tree
  end
  if tree.hp <= 0 then return end
  if not tree.info or not UE4.UKismetSystemLibrary.IsValid(tree.info) then
    tree.info = spawnActor(S, R.TREE_INFO, actor:K2_GetActorLocation())
    tree.info.CfgId, tree.info.Hp = cfg.id, tree.hp
  end
  local done, amount = gather(S, player, tree, resourceDamage(damage, R.AXES[itemId]), R.WOOD)
  tree.info.Hp = tree.hp
  flush(tree.info)
  if tree.hp <= 0 then
    actor:SetActorEnableCollision(false)
    actor:SetActorHiddenInGame(true)
    Utils.Delay({}, R.RESOURCE_RESPAWN_SECONDS, function()
      if UE4.UKismetSystemLibrary.IsValid(tree.info) then tree.info:K2_DestroyActor() end
      actor:SetActorEnableCollision(true)
      actor:SetActorHiddenInGame(false)
      R.trees[key] = nil
    end)
  end
  S.trace(string.format('SRV tree %s by %d: -%d hp, +%d wood, hp=%d', key, player.roleId, done, amount, tree.hp))
  return true
end

-- Trash containers ---------------------------------------------------------------------------------

-- Rolls a DropItemCfg row. fixDrops are always given. In a dropSetList entry with relation=false every
-- detail rolls on its own (probability per 10000); with relation=true exactly one detail is picked by
-- weight. A detail then gives one of its subItems picked by weight. The client never rolls drops, so
-- this rule is our reading of the data, not recovered code.
local function list(v)
  local out = {}
  if v == nil then return out end
  local ok, n = pcall(function() return v:size() end)
  if not ok then return out end
  for i = 1, n do out[i] = v:get(i) end
  return out
end

local function weighted(entries, weightOf)
  local total = 0
  for _, e in ipairs(entries) do total = total + weightOf(e) end
  if total <= 0 then return nil end
  local roll = math.random() * total
  for _, e in ipairs(entries) do
    roll = roll - weightOf(e)
    if roll <= 0 then return e end
  end
  return entries[#entries]
end

local function rollDrop(dropId)
  local totals = {}
  local function give(itemId, number)
    if itemId and itemId > 0 and number and number > 0 then totals[itemId] = (totals[itemId] or 0) + number end
  end
  local function detail(detailId)
    local d = DropItemDetailCfg:Get(detailId)
    local sub = d and weighted(list(d.subItems), function(s) return s.probability or 0 end)
    if sub and sub.dropType == 3 then give(sub.value, sub.num) end
  end
  local cfg = dropId and DropItemCfg:Get(dropId)
  if not cfg then return {} end
  for _ = 1, math.max(1, cfg.dropNum or 1) do
    for _, f in ipairs(list(cfg.fixDrops)) do
      if f.dropType == 3 then give(f.id, f.value) end
    end
    for _, set in ipairs(list(cfg.dropSetList)) do
      local details = list(set.detailIds)
      if set.relation then
        local pick = weighted(details, function(x) return x.probability or 0 end)
        if pick then detail(pick.dropDetailId) end
      else
        for _, x in ipairs(details) do
          if math.random(10000) <= (x.probability or 0) then detail(x.dropDetailId) end
        end
      end
    end
  end
  local items = {}
  for itemId, number in pairs(totals) do items[#items + 1] = {itemId = itemId, number = number} end
  return items
end
R.rollDrop = rollDrop

local function refreshItems(obj)
  local ids = {}
  for id in pairs(obj.items) do ids[#ids + 1] = id end
  table.sort(ids)
  obj.actor.Items:Resize(#ids)
  for i, id in ipairs(ids) do
    local it, ref = obj.items[id], obj.actor.Items:GetRef(i)
    ref.ItemId, ref.InstanceId, ref.Number = it.itemId, id, it.number
    local cfg = ItemCfg:Get(it.itemId)
    ref.Duration = it.duration or (cfg and cfg.duration or 0)
    ref.MaxDuration = it.maxDuration or (cfg and cfg.duration or 0)
  end
  flush(obj.actor)
  return #ids
end

function R.spawnTrash(S, location, home, cfgs)
  cfgs = cfgs or (home and home.cfgs) or R.TRASH_BY_LEVEL[1]
  local cfgId = home and home.cfgId or cfgs[math.random(#cfgs)]
  local cfg = TrashCfg:Get(cfgId)
  local actor = spawnActor(S, cfg.model, location, home and home.yaw and UE4.FRotator(0, home.yaw + (R.MODEL_YAW[cfg.model] or 0), 0))
  local id = newId()
  actor.InstanceId, actor.CfgId, actor.Hp = id, cfgId, cfg.hp
  actor.IsLocked = cfg.type == 2
  local obj = {type = 'trash', actor = actor, cfg = cfg, hp = cfg.hp, items = {}, home = home, location = location}
  for _, it in ipairs(rollDrop(R.TRASH_DROPS[cfgId])) do obj.items[newId()] = it end
  refreshItems(obj)
  R.objects[id] = obj
  return id
end

local function refillTrash(obj)
  obj.refilling = nil
  if obj.removed or not UE4.UKismetSystemLibrary.IsValid(obj.actor) then return end
  obj.items = {}
  for _, it in ipairs(rollDrop(R.TRASH_DROPS[obj.actor.CfgId])) do obj.items[newId()] = it end
  obj.actor.IsLocked = obj.cfg.type == 2
  refreshItems(obj)
end

function R.unlock(S, player, obj)
  if not obj.actor.IsLocked or obj.unlocking then return end
  obj.unlocking = true
  Utils.Delay({}, obj.cfg.unlockTime or 1, function()
    obj.unlocking = false
    if UE4.UKismetSystemLibrary.IsValid(obj.actor) then obj.actor.IsLocked = false; flush(obj.actor) end
    if not obj.refilling then
      obj.refilling = true
      local room = obj.home and obj.home.room
      Utils.Delay({}, room and R.ROOM_REFILL_SECONDS[room] or R.TRASH_REFILL_SECONDS, function() refillTrash(obj) end)
    end
  end)
end

function R.take(S, player, obj, instanceId, number)
  local it = obj.items[instanceId]
  if not it or obj.actor.IsLocked then return 'nothing to take' end
  local added = S.inventory.add(S, player, it.itemId, math.min(math.max(1, number or it.number), it.number))
  it.number = it.number - added
  if it.number <= 0 then obj.items[instanceId] = nil end
  refreshItems(obj)
  return 'took ' .. added .. ' of ' .. it.itemId
end

-- Shared -------------------------------------------------------------------------------------------

function R.remove(S, obj, respawn, delay)
  if obj.removed then return end
  obj.removed = true
  R.objects[obj.actor.InstanceId] = nil
  if UE4.UKismetSystemLibrary.IsValid(obj.actor) then obj.actor:K2_DestroyActor() end
  if respawn then
    Utils.Delay({}, delay or R.RESPAWN_SECONDS, function()
      local ok, err = pcall(respawn)
      if not ok then S.trace('SRV respawn error ' .. tostring(err)) end
    end)
  end
end

local function heldItem(S, player)
  local id = player.pawn.CurWeaponInsId
  local it = id and S.inventory.bagOf(player).items[id]
  if not it or S.wear.isBroken(it) then return nil, 0 end
  return it, it.itemId
end

local function vector(v)
  local out = Vector:New()
  out.x, out.y, out.z = v.X, v.Y, v.Z
  return out
end

-- Called by the shared ThirdPersonCharacter:NearWeaponHit on the host for every melee hit
-- (the original lived in the missing server Lua).
function R.onMeleeHit(S, roleId, instanceId, point, bone)
  local player = S.playerForSid(roleId)
  if not player or player.pawn.bDead or player.pawn.bSecondHp then return end
  local held, itemId = heldItem(S, player)
  local cfg = itemId ~= 0 and MeleeWeaponCfg:Get(itemId)
  local damage = cfg and cfg.damage or R.FIST_DAMAGE
  local obj = R.objects[instanceId]
  if obj and obj.type == 'trash' then return end
  local hit = false
  if obj and obj.type ~= 'plant' and UE4.UKismetSystemLibrary.IsValid(obj.actor) then
    if UE4.UKismetMathLibrary.Vector_Distance(obj.actor:K2_GetActorLocation(), player.pawn:K2_GetActorLocation()) > R.MELEE_DISTANCE then return end
    local done
    if obj.type == 'mine' then done = R.hitMine(S, player, obj, itemId, damage)
    elseif obj.type == 'gas' then done = R.hitGas(S, player, obj, itemId, damage)
    elseif obj.type == 'panel' then done = R.hitPanel(S, player, obj)
    elseif obj.type == 'npc' then done = S.npc.hit(S, player, obj, damage, itemId)
    else done = R.hitBarrel(S, player, obj, itemId, damage) end
    S.trace(string.format('SRV melee %s %d by %d for %d hp=%d', obj.type, instanceId, roleId, done, obj.hp))
    hit = true
  else
    local target = instanceId and S.combat.playerByInstance(S, instanceId)
    if target and target ~= player then
      S.combat.damagePlayer(S, player, target, damage, itemId, tostring(bone or ''):lower():find('head') ~= nil, bone, vector(point))
      hit = true
    elseif point then
      hit = R.hitTree(S, player, point, itemId, damage) ~= nil
    end
  end
  if hit and cfg then S.wear.wear(S, player, held, cfg.reduceDuration or 0) end
end

local function surfaceAt(S, x, y)
  local hit = UE4.FHitResult()
  UE4.UKismetSystemLibrary.LineTraceSingle(S.world(), UE4.FVector(x, y, 200000), UE4.FVector(x, y, -200000),
    UE4.ETraceTypeQuery.TraceTypeQuery1, true, UE4.TArray(UE4.AActor), UE4.EDrawDebugTrace.None, hit, true)
  if not hit.bBlockingHit then return nil end
  local pm = '-'
  pcall(function() pm = hit.PhysMaterial:GetName() end)
  return hit.ImpactPoint, pm
end

-- Plants --------------------------------------------------------------------------------------------

function R.spawnPlant(S, location, kind)
  local cfg = PlantCfg:Get(kind.cfgId)
  local actor = spawnActor(S, cfg.model, location)
  local id = newId()
  actor.InstanceId, actor.CfgId = id, kind.cfgId
  R.objects[id] = {type = 'plant', actor = actor, kind = kind}
  return id
end

function R.harvest(S, player, obj)
  if UE4.UKismetMathLibrary.Vector_Distance(obj.actor:K2_GetActorLocation(), player.pawn:K2_GetActorLocation()) > R.MELEE_DISTANCE then return end
  for _, it in ipairs(rollDrop(obj.kind.drop)) do S.inventory.add(S, player, it.itemId, it.number) end
  R.remove(S, obj, function() R.spawnPlantSomewhere(S, obj.kind) end, R.RESOURCE_RESPAWN_SECONDS)
end

function R.spawnPlantSomewhere(S, kind)
  for _ = 1, 100 do
    local x, y = math.random(-S.combat.MAP_HALF, S.combat.MAP_HALF), math.random(-S.combat.MAP_HALF, S.combat.MAP_HALF)
    local p, pm = surfaceAt(S, x, y)
    if p and pm == kind.ground and p.Z > S.combat.MIN_LAND_Z and not R.inLocation(x, y)
      and not S.building.blocksResource(p) then return R.spawnPlant(S, p, kind) end
  end
end

-- Roads --------------------------------------------------------------------------------------------
-- Asphalt roads are concrete static meshes, dirt roads and paths are thin loess strips of the landscape.
-- Monument spots are precomputed offline from a surface raster (tools/build_road_spots.py).

local function dataPath(file)
  return Global._ProjectPersistentDownloadDir .. file
end

local function loadJson(file)
  local f = io.open(dataPath(file), 'r')
  if not f then return nil end
  local ok, data = pcall(require('Json.json').decode, f:read('*a'))
  f:close()
  return ok and data or nil
end

local function saveJson(file, data)
  local f = io.open(dataPath(file), 'w')
  if f then f:write(require('Json.json').encode(data)); f:close() end
end

function R.roadsPath() return dataPath(R.ROADS_FILE) end
function R.loadRoads() return loadJson(R.ROADS_FILE) end

-- Barrels (BP_DustItem, DustHeapItemCfg) -----------------------------------------------------------

function R.spawnBarrel(S, location, home)
  local kind = R.BARRELS[home and home.kind or math.random(#R.BARRELS)]
  local cfg = DustHeapItemCfg:Get(kind.cfgId)
  local actor = spawnActor(S, cfg.bpPath, location, home and home.yaw and UE4.FRotator(0, home.yaw, 0))
  local id = newId()
  actor.InstanceId, actor.CfgId, actor.Hp = id, kind.cfgId, cfg.hp
  local obj = {type = 'barrel', actor = actor, hp = cfg.hp, kind = kind, home = home}
  R.objects[id] = obj
  if home then home.obj = obj end
  return id
end

function R.hitBarrel(S, player, obj, itemId, damage)
  obj.hp = math.max(0, obj.hp - damage)
  obj.actor.Hp = obj.hp
  flush(obj.actor)
  if obj.hp <= 0 then
    local l = obj.actor:K2_GetActorLocation()
    for _, it in ipairs(rollDrop(obj.kind.drop)) do S.inventory.spawnGround(S, l, it.itemId, it.number, 0, 0) end
    local h = obj.home
    R.remove(S, obj, function()
      if not h.deleted then R.spawnBarrel(S, UE4.FVector(h.x, h.y, h.z), h) end
    end)
  end
  return damage
end

-- Roadside monuments: a BP_DustHeap scene composition on the verge. Compositions 1-9 carry 3-4 empty
-- static-mesh slots at ground level; one slot gets a container, the others breakable barrels.
-- Composition 10 has decorative drums and a BP_Trash_Wood child actor, replaced by a real container.
-- Spots come from tools/build_road_spots.py (Res/evo-roads.json).

local function traceDown(S, x, y, fromZ, toZ)
  local hit = UE4.FHitResult()
  UE4.UKismetSystemLibrary.LineTraceSingle(S.world(), UE4.FVector(x, y, fromZ), UE4.FVector(x, y, toZ),
    UE4.ETraceTypeQuery.TraceTypeQuery1, false, UE4.TArray(UE4.AActor), UE4.EDrawDebugTrace.None, hit, true)
  if hit.bBlockingHit then return hit.ImpactPoint end
end

-- A composition is about 7 m across and rigid: it follows the ground plane fitted from five samples,
-- and spots on steep or bumpy ground are skipped.
local function fitGround(S, x, y)
  local r = R.HEAP_FOOTPRINT
  local function z(dx, dy)
    local g = groundAt(S, x + dx, y + dy)
    return g and g.Z
  end
  local c, x0, x1, y0, y1 = z(0, 0), z(-r, 0), z(r, 0), z(0, -r), z(0, r)
  if not (c and x0 and x1 and y0 and y1) then return nil end
  local gx, gy = (x1 - x0) / (2 * r), (y1 - y0) / (2 * r)
  if gx * gx + gy * gy > R.HEAP_MAX_SLOPE ^ 2 then return nil end
  if math.abs(c - (x0 + x1 + y0 + y1) / 4) > R.HEAP_MAX_BUMP then return nil end
  return UE4.FVector(x, y, c - R.HEAP_SINK), gx, gy
end

local function heapSlots(heap)
  local slots, trash = {}, nil
  local comps = heap:K2_GetComponentsByClass(UE4.USceneComponent)
  local origin = heap:K2_GetActorLocation()
  for j = 1, comps:Length() do
    local c = comps:Get(j)
    local l = c:K2_GetComponentLocation()
    local moved = math.abs(l.X - origin.X) + math.abs(l.Y - origin.Y) > 1
    if c:IsA(UE4.UStaticMeshComponent) and not c.StaticMesh and moved then
      slots[#slots + 1] = l
    elseif c:IsA(UE4.UChildActorComponent) and moved then
      trash = l
      if c.ChildActor then c.ChildActor:K2_DestroyActor() end
    end
  end
  return slots, trash
end

-- A monument stays: its container is refilled in place and each broken barrel comes back on its slot
-- after RESPAWN_SECONDS.
local function roadsideMonument(S, p)
  local nx, ny = p.x - (p.roadX or p.x), p.y - (p.roadY or p.y)
  local len = math.sqrt(nx * nx + ny * ny)
  if len < 1 then nx, ny, len = 1, 0, 1 end
  nx, ny = nx / len, ny / len
  local base, gx, gy
  for _, shift in ipairs({0, 500, -500, 1000, -1000}) do
    base, gx, gy = fitGround(S, p.x + nx * R.HEAP_SETBACK - ny * shift, p.y + ny * R.HEAP_SETBACK + nx * shift)
    if base and R.inLocation(base.X, base.Y) then base = nil end
    if base then break end
  end
  if not base then return 0 end
  local yaw = math.random() * 2 * math.pi
  local forward = UE4.FVector(math.cos(yaw), math.sin(yaw), gx * math.cos(yaw) + gy * math.sin(yaw))
  local rotation = UE4.UKismetMathLibrary.MakeRotFromZX(UE4.FVector(-gx, -gy, 1), forward)
  local heap = spawnActor(S, R.HEAPS[math.random(#R.HEAPS)], base, rotation)
  local slots, trashAt = heapSlots(heap)
  if not trashAt and #slots > 0 then trashAt = table.remove(slots, math.random(#slots)) end
  local group = {heap = heap, spot = p, alive = 0}
  local function place(l)
    return traceDown(S, l.X, l.Y, l.Z + 30, l.Z - 400) or l
  end
  local function join(id)
    R.objects[id].group = group
    group.alive = group.alive + 1
  end
  if trashAt then
    local at = place(trashAt)
    join(R.spawnTrash(S, at, {x = at.X, y = at.Y, z = at.Z, cfgs = R.ROAD_CFGS}))
  end
  for _, l in ipairs(slots) do
    local at = place(l)
    join(R.spawnBarrel(S, at, {x = at.X, y = at.Y, z = at.Z}))
  end
  if group.alive == 0 then heap:K2_DestroyActor() end
  return group.alive
end
R.spawnMonument = roadsideMonument

function R.populateRoads(S, all)
  local points = {}
  for _, p in ipairs(all) do
    if not R.inLocation(p.x, p.y) then points[#points + 1] = p end
  end
  R.roadSpots = points
  local count = 0
  for _, p in ipairs(points) do
    local ok, n = pcall(roadsideMonument, S, p)
    if ok then count = count + n else S.trace('SRV monument error ' .. tostring(n)) end
  end
  S.trace('SRV roadside monuments: ' .. #points .. ' spots, ' .. count .. ' barrels and containers')
end

-- NPC placement markers. Monster AI (behaviour trees, patrols, server Lua) was server-side and is lost,
-- so these are idle bodies used to record where monsters stood; the server keeps them in NPC_FILE.
function R.spawnGas(S, home)
  local actor = spawnActor(S, R.GAS_BP, UE4.FVector(home.x, home.y, home.z), UE4.FRotator(0, home.yaw or 0, 0))
  local id = newId()
  actor.InstanceId, actor.CfgId, actor.bBoom = id, 40001, false
  flush(actor)
  local obj = {type = 'gas', actor = actor, hp = R.GAS_HP, home = home}
  R.objects[id] = obj
  home.obj = obj
  return obj
end

function R.hitGas(S, player, obj, itemId, damage)
  if obj.exploded then return 0 end
  obj.hp = obj.hp - damage
  if obj.hp <= 0 then R.explodeGas(S, obj, player, itemId) end
  return damage
end

-- Blast: players in GAS_RADIUS take up to GAS_DAMAGE (linear falloff), credited to whoever set it off;
-- other cylinders in range go off a moment later. The cylinder comes back on its spot after GAS_RESPAWN_SECONDS.
function R.explodeGas(S, obj, player, itemId)
  if obj.exploded then return end
  obj.exploded = true
  local actor = obj.actor
  local at = actor:K2_GetActorLocation()
  actor.bBoom = true
  flush(actor)
  Utils.Delay({}, 0.2, function()
    if UE4.UKismetSystemLibrary.IsValid(actor) then actor:SetActorHiddenInGame(true); flush(actor) end
  end)
  local hitPos = Vector:New()
  hitPos.x, hitPos.y, hitPos.z = at.X, at.Y, at.Z
  for _, p in pairs(S.players) do
    if p.loggedIn and UE4.UKismetSystemLibrary.IsValid(p.pawn) and not p.pawn.bDead then
      local d = UE4.UKismetMathLibrary.Vector_Distance(at, p.pawn:K2_GetActorLocation())
      if d < R.GAS_RADIUS then
        local damage = math.floor(R.GAS_DAMAGE * (1 - d / R.GAS_RADIUS)) + 1
        S.combat.damagePlayer(S, player or p, p, damage, itemId or 0, false, 'spine', hitPos)
      end
    end
  end
  for _, other in pairs(R.objects) do
    if other.type == 'gas' and other ~= obj and not other.exploded
      and UE4.UKismetMathLibrary.Vector_Distance(at, other.actor:K2_GetActorLocation()) < R.GAS_RADIUS then
      Utils.Delay({}, R.GAS_CHAIN_DELAY, function() R.explodeGas(S, other, player, itemId) end)
    end
  end
  S.trace(string.format('SRV gas %d exploded by %s', actor.InstanceId, tostring(player and player.roleId)))
  local home = obj.home
  Utils.Delay({}, 2, function()
    R.remove(S, obj, function() if not home.deleted then R.spawnGas(S, home) end end, R.GAS_RESPAWN_SECONDS)
  end)
end

function R.spawnPanel(S, home)
  local actor = spawnActor(S, R.PANEL_BP, UE4.FVector(home.x, home.y, home.z), UE4.FRotator(0, (home.yaw or 0) + R.PANEL_YAW_OFFSET, 0))
  local id = newId()
  actor.InstanceId, actor.CfgId, actor.Status = id, R.PANEL_CFG, 0
  flush(actor)
  local obj = {type = 'panel', actor = actor, hp = 1, home = home}
  R.objects[id] = obj
  home.obj = obj
  return obj
end

function R.hitPanel(S, player, obj)
  if obj.broken then return 0 end
  R.shockPanel(S, obj, player)
  return R.PANEL_DAMAGE
end

-- A hit shocks every player (sleepers too) within PANEL_RADIUS for PANEL_DAMAGE; the box then stays
-- broken (Status 1) for PANEL_COOLDOWN seconds and comes back live on the same actor.
function R.shockPanel(S, obj, player)
  obj.broken, obj.hp = true, 0
  local actor = obj.actor
  local at = actor:K2_GetActorLocation()
  actor:PlayBlastEffect()
  local hitPos = Vector:New()
  hitPos.x, hitPos.y, hitPos.z = at.X, at.Y, at.Z
  local cause = {hitType = R.HIT_ELECTRIC_BRAKE, itemId = R.PANEL_CFG, feedHitType = R.HIT_SYSTEM_TRAP}
  local shocked = 0
  for _, p in pairs(S.players) do
    if p.loggedIn and UE4.UKismetSystemLibrary.IsValid(p.pawn) and not p.pawn.bDead
      and UE4.UKismetMathLibrary.Vector_Distance(at, p.pawn:K2_GetActorLocation()) < R.PANEL_RADIUS then
      actor:OnElectricShock(p.pawn)
      S.combat.damagePlayer(S, player or p, p, R.PANEL_DAMAGE, R.PANEL_CFG, false, 'spine', hitPos, cause)
      shocked = shocked + 1
    end
  end
  actor.Status = 1
  flush(actor)
  S.trace(string.format('SRV panel %d shocked %d by %s', actor.InstanceId, shocked, tostring(player and player.roleId)))
  Utils.Delay({}, R.PANEL_COOLDOWN, function()
    if obj.removed or not UE4.UKismetSystemLibrary.IsValid(actor) then return end
    obj.broken, obj.hp = false, 1
    actor.Status = 0
    flush(actor)
  end)
end

function R.spawnNpc(S, n)
  local cfg = MonsterCfg:Get(n.cfgId)
  if not cfg or not cfg.bpName or cfg.bpName == '' then return nil end
  local ok, actor = pcall(spawnActor, S, cfg.bpName, UE4.FVector(n.x, n.y, n.z + 100), UE4.FRotator(0, n.yaw or 0, 0))
  if not ok or not actor then
    S.trace('SRV npc ' .. n.cfgId .. ' spawn failed: ' .. tostring(actor))
    return nil
  end
  pcall(function()
    actor.CfgId, actor.InstanceId, actor.Hp = n.cfgId, newId(), cfg.maxHp
    actor.HasBorn = true
    actor.Mesh:SetVisibility(true, true)
    actor:SetActorEnableCollision(true)
  end)
  flush(actor)
  n.actor = actor
  return actor
end

function R.populate(S)
  R.poiZones = loadJson(R.POI_FILE) or {}
  local rows = 0
  for _ in pairs(R.poiZones.rows or {}) do rows = rows + 1 end
  S.trace('SRV location zones: ' .. rows .. ' rows')
  local roads = R.loadRoads()
  if roads then R.populateRoads(S, roads) else S.trace('SRV no ' .. R.ROADS_FILE .. ', roadside monuments skipped') end
  local mines, trash = 0, 0
  for _ = 1, R.MINE_COUNT do
    local p = randomPoint(S)
    if p then R.spawnMine(S, p); mines = mines + 1 end
  end
  R.gases = loadJson(R.GAS_FILE) or {}
  for _, home in ipairs(R.gases) do R.spawnGas(S, home) end
  if #R.gases > 0 then S.trace('SRV recorded gas cylinders placed: ' .. #R.gases) end
  R.panels = loadJson(R.PANEL_FILE) or {}
  for _, home in ipairs(R.panels) do R.spawnPanel(S, home) end
  if #R.panels > 0 then S.trace('SRV recorded electric boxes placed: ' .. #R.panels) end
  R.barrels = loadJson(R.BARREL_FILE) or {}
  for _, home in ipairs(R.barrels) do R.spawnBarrel(S, UE4.FVector(home.x, home.y, home.z), home) end
  if #R.barrels > 0 then S.trace('SRV recorded barrels placed: ' .. #R.barrels) end
  R.npcs = loadJson(R.NPC_FILE) or {}
  local npcs = 0
  for _, n in ipairs(R.npcs) do
    if R.spawnNpc(S, n) then npcs = npcs + 1 end
  end
  if npcs > 0 then S.trace('SRV recorded NPC placed: ' .. npcs) end
  R.manualSpots = loadJson(R.MANUAL_SPOTS_FILE) or {}
  for _, home in ipairs(R.manualSpots) do
    R.spawnTrash(S, UE4.FVector(home.x, home.y, home.z), home)
    trash = trash + 1
  end
  local plants = 0
  for i = 1, R.PLANT_COUNT do
    if R.spawnPlantSomewhere(S, R.PLANTS[(i - 1) % #R.PLANTS + 1]) then plants = plants + 1 end
  end
  S.trace('SRV resources: ' .. mines .. ' mines, ' .. trash .. ' containers, ' .. plants .. ' plants')
end

function R.install(S)
  function BattleMgr.OnPlayerNearWeaponHitActor(roleId, instanceId, point, bone)
    local ok, err = pcall(R.onMeleeHit, S, roleId, instanceId, point, bone)
    if not ok then S.trace('SRV melee error ' .. tostring(err)) end
  end
  -- The StrongHold a recorded box belongs to (only a label in the record: StrongHoldCfg centres do not
  -- match the map).
  local function nearestStronghold(x, y)
    local best, bestD
    for id, sh in pairs(StrongHoldCfg) do
      if type(id) == 'number' and sh.centerX > -440000 then
        local d = (x - sh.centerX) ^ 2 + (y - sh.centerY) ^ 2
        if d < ((sh.radius or 20000) + 5000) ^ 2 and (not bestD or d < bestD) then best, bestD = id, d end
      end
    end
    return best, bestD and math.sqrt(bestD) / 100
  end

  -- Placement point for GM spawns: where the player's camera looks (up to AIM_DISTANCE), else under them.
  local function aimedHit(player)
    local ok, point, normal = pcall(function()
      local cam, rot = S.aimOf(player)
      local dir = UE4.UKismetMathLibrary.GetForwardVector(rot)
      local hit = UE4.FHitResult()
      local ignored = UE4.TArray(UE4.AActor)
      ignored:Add(player.pawn)
      local finish = UE4.FVector(cam.X + dir.X * R.AIM_DISTANCE, cam.Y + dir.Y * R.AIM_DISTANCE, cam.Z + dir.Z * R.AIM_DISTANCE)
      UE4.UKismetSystemLibrary.LineTraceSingle(S.world(), cam, finish,
        UE4.ETraceTypeQuery.TraceTypeQuery1, false, ignored, UE4.EDrawDebugTrace.None, hit, true)
      if hit.bBlockingHit then return hit.ImpactPoint, hit.ImpactNormal end
    end)
    if ok and point then return point, normal end
  end

  local function aimedFloor(player)
    local hit = aimedHit(player)
    local point = hit and traceDown(S, hit.X, hit.Y, hit.Z + 50, hit.Z - 300)
    if point then return point end
    local l = player.pawn:K2_GetActorLocation()
    return traceDown(S, l.X, l.Y, l.Z, l.Z - 500)
  end

  local function aimedPoint(player)
    return aimedHit(player) or aimedFloor(player) or player.pawn:K2_GetActorLocation()
  end

  local function wallSpot(player, wall)
    local hit, normal = aimedHit(player)
    if not hit or math.abs(normal.Z) > R.WALL_MAX_NORMAL_Z then return nil end
    local len = math.sqrt(normal.X ^ 2 + normal.Y ^ 2)
    local nx, ny = normal.X / len, normal.Y / len
    return UE4.FVector(hit.X + nx * wall.depth, hit.Y + ny * wall.depth, hit.Z - wall.height), math.deg(math.atan(ny, nx))
  end

  local function facing(player, point)
    local l = player.pawn:K2_GetActorLocation()
    return math.floor(math.deg(math.atan(l.Y - point.Y, l.X - point.X)))
  end

  local function roomAt(p)
    local d, dist = S.doors.nearest(S, UE4.FVector(p.X or p.x, p.Y or p.y, p.Z or p.z), S.doors.ROOM_SEARCH)
    return d and d.cfgId, dist
  end

  function S.gm.markbox(player, cfgId, flag)
    cfgId = math.tointeger(tonumber(cfgId))
    local cfg = cfgId and TrashCfg:Get(cfgId)
    if not cfg or (flag and flag ~= 'room') then return 'usage: markbox <TrashCfg id> [room], e.g. 390001' end
    local wall = R.WALL_MODELS[cfg.model]
    local ground, yaw
    if wall then ground, yaw = wallSpot(player, wall) end
    local onWall = ground ~= nil
    if not onWall then
      ground, yaw = aimedFloor(player), math.floor(player.pawn:K2_GetActorRotation().Yaw)
    end
    if not ground then return 'no floor where the player looks' end
    local room
    if flag then
      room = roomAt(ground)
      if not room then return 'no key-card door within ' .. S.doors.ROOM_SEARCH / 100 .. ' m' end
    end
    local sh, dist = nearestStronghold(ground.X, ground.Y)
    local home = {x = ground.X, y = ground.Y, z = ground.Z, cfgId = cfgId, stronghold = sh, yaw = yaw, wall = onWall or nil, room = room}
    R.manualSpots[#R.manualSpots + 1] = home
    saveJson(R.MANUAL_SPOTS_FILE, R.manualSpots)
    R.spawnTrash(S, ground, home)
    return string.format('box %d #%d at %.0f %.0f %.0f yaw %.0f%s%s, stronghold %s (%.0f m)', cfgId, #R.manualSpots, ground.X, ground.Y, ground.Z, yaw, home.wall and ' on wall' or '', room and (' in room ' .. room) or '', tostring(sh), dist or -1)
  end

  function S.gm.roombox(player, flag)
    local l = aimedPoint(player)
    local best, bestD
    for i, home in ipairs(R.manualSpots) do
      local d = (home.x - l.X) ^ 2 + (home.y - l.Y) ^ 2 + (home.z - l.Z) ^ 2
      if not bestD or d < bestD then best, bestD = i, d end
    end
    if not best or bestD > 500 ^ 2 then return 'no recorded box within 5 m of the aim point' end
    local home = R.manualSpots[best]
    if flag == 'off' then
      home.room = nil
    else
      home.room = roomAt(home)
      if not home.room then return 'no key-card door within ' .. S.doors.ROOM_SEARCH / 100 .. ' m' end
    end
    saveJson(R.MANUAL_SPOTS_FILE, R.manualSpots)
    return 'box ' .. home.cfgId .. ' #' .. best .. ' room ' .. tostring(home.room)
  end

  function S.gm.delbox(player)
    local l = aimedPoint(player)
    local best, bestD
    for i, home in ipairs(R.manualSpots) do
      local d = (home.x - l.X) ^ 2 + (home.y - l.Y) ^ 2 + (home.z - l.Z) ^ 2
      if not bestD or d < bestD then best, bestD = i, d end
    end
    if not best or bestD > 500 ^ 2 then return 'no recorded box within 5 m of the aim point' end
    local home = table.remove(R.manualSpots, best)
    home.deleted = true
    saveJson(R.MANUAL_SPOTS_FILE, R.manualSpots)
    for _, obj in pairs(R.objects) do
      if obj.home == home then R.remove(S, obj) end
    end
    return 'removed box ' .. home.cfgId .. ', ' .. #R.manualSpots .. ' left'
  end

  function S.gm.boxes(player)
    local l = player.pawn:K2_GetActorLocation()
    local sh = nearestStronghold(l.X, l.Y)
    local here = 0
    for _, home in ipairs(R.manualSpots) do
      if home.stronghold == sh then here = here + 1 end
    end
    return string.format('%d recorded boxes, %d in stronghold %s', #R.manualSpots, here, tostring(sh))
  end

  local function npcRecord(n)
    return {cfgId = n.cfgId, x = n.x, y = n.y, z = n.z, yaw = n.yaw}
  end
  local function saveNpcs()
    local out = {}
    for _, n in ipairs(R.npcs) do out[#out + 1] = npcRecord(n) end
    saveJson(R.NPC_FILE, out)
  end

  function S.gm.spawnnpc(player, cfgId)
    cfgId = math.tointeger(tonumber(cfgId))
    local cfg = cfgId and MonsterCfg:Get(cfgId)
    if not cfg then return 'usage: spawnnpc <MonsterCfg id>, e.g. 110001' end
    local ground = aimedFloor(player)
    if not ground then return 'no floor where the player looks' end
    local n = {cfgId = cfgId, x = ground.X, y = ground.Y, z = ground.Z, yaw = facing(player, ground)}
    if not R.spawnNpc(S, n) then return 'could not spawn ' .. cfgId end
    R.npcs[#R.npcs + 1] = n
    saveNpcs()
    return string.format('npc %d #%d at %.0f %.0f %.0f', cfgId, #R.npcs, n.x, n.y, n.z)
  end

  function S.gm.delnpc(player)
    local l = aimedFloor(player) or player.pawn:K2_GetActorLocation()
    local best, bestD
    for i, n in ipairs(R.npcs) do
      local d = (n.x - l.X) ^ 2 + (n.y - l.Y) ^ 2 + (n.z - l.Z) ^ 2
      if not bestD or d < bestD then best, bestD = i, d end
    end
    if not best or bestD > 500 ^ 2 then return 'no recorded npc within 5 m of the aim point' end
    local n = table.remove(R.npcs, best)
    if UE4.UKismetSystemLibrary.IsValid(n.actor) then n.actor:K2_DestroyActor() end
    saveNpcs()
    return 'removed npc ' .. n.cfgId .. ', ' .. #R.npcs .. ' left'
  end

  function S.gm.npcs(player)
    return #R.npcs .. ' recorded npcs'
  end

  local function saveGases()
    local out = {}
    for _, g in ipairs(R.gases) do out[#out + 1] = {x = g.x, y = g.y, z = g.z, yaw = g.yaw} end
    saveJson(R.GAS_FILE, out)
  end

  function S.gm.markgas(player)
    local ground = aimedFloor(player)
    if not ground then return 'no floor where the player looks' end
    local home = {x = ground.X, y = ground.Y, z = ground.Z, yaw = facing(player, ground)}
    R.gases[#R.gases + 1] = home
    saveGases()
    R.spawnGas(S, home)
    return string.format('gas #%d at %.0f %.0f %.0f', #R.gases, home.x, home.y, home.z)
  end

  function S.gm.delgas(player)
    local l = aimedFloor(player) or player.pawn:K2_GetActorLocation()
    local best, bestD
    for i, g in ipairs(R.gases) do
      local d = (g.x - l.X) ^ 2 + (g.y - l.Y) ^ 2 + (g.z - l.Z) ^ 2
      if not bestD or d < bestD then best, bestD = i, d end
    end
    if not best or bestD > 500 ^ 2 then return 'no recorded gas cylinder within 5 m of the aim point' end
    local home = table.remove(R.gases, best)
    home.deleted = true
    if home.obj then R.remove(S, home.obj) end
    saveGases()
    return 'removed gas cylinder, ' .. #R.gases .. ' left'
  end

  function S.gm.gases(player)
    return #R.gases .. ' recorded gas cylinders'
  end

  local function savePanels()
    local out = {}
    for _, g in ipairs(R.panels) do out[#out + 1] = {x = g.x, y = g.y, z = g.z, yaw = g.yaw} end
    saveJson(R.PANEL_FILE, out)
  end

  function S.gm.markpanel(player)
    local ground = aimedFloor(player)
    if not ground then return 'no floor where the player looks' end
    local home = {x = ground.X, y = ground.Y, z = ground.Z, yaw = facing(player, ground)}
    R.panels[#R.panels + 1] = home
    savePanels()
    R.spawnPanel(S, home)
    return string.format('electric box #%d at %.0f %.0f %.0f', #R.panels, home.x, home.y, home.z)
  end

  function S.gm.delpanel(player)
    local l = aimedFloor(player) or player.pawn:K2_GetActorLocation()
    local best, bestD
    for i, g in ipairs(R.panels) do
      local d = (g.x - l.X) ^ 2 + (g.y - l.Y) ^ 2 + (g.z - l.Z) ^ 2
      if not bestD or d < bestD then best, bestD = i, d end
    end
    if not best or bestD > 500 ^ 2 then return 'no recorded electric box within 5 m of the aim point' end
    local home = table.remove(R.panels, best)
    home.deleted = true
    if home.obj then R.remove(S, home.obj) end
    savePanels()
    return 'removed electric box, ' .. #R.panels .. ' left'
  end

  function S.gm.panels(player)
    return #R.panels .. ' recorded electric boxes'
  end

  local function saveBarrels()
    local out = {}
    for _, b in ipairs(R.barrels) do out[#out + 1] = {x = b.x, y = b.y, z = b.z, yaw = b.yaw, kind = b.kind} end
    saveJson(R.BARREL_FILE, out)
  end

  function S.gm.markbarrel(player, kind)
    kind = math.tointeger(tonumber(kind or 3))
    if not kind or not R.BARRELS[kind] then return 'usage: markbarrel [1 blue|2 yellow|3 red], default 3' end
    local ground = aimedFloor(player)
    if not ground then return 'no floor where the player looks' end
    local home = {x = ground.X, y = ground.Y, z = ground.Z, yaw = facing(player, ground), kind = kind}
    R.barrels[#R.barrels + 1] = home
    saveBarrels()
    R.spawnBarrel(S, ground, home)
    return string.format('barrel %d #%d at %.0f %.0f %.0f', R.BARRELS[kind].cfgId, #R.barrels, home.x, home.y, home.z)
  end

  function S.gm.delbarrel(player)
    local l = aimedPoint(player)
    local best, bestD
    for i, b in ipairs(R.barrels) do
      local d = (b.x - l.X) ^ 2 + (b.y - l.Y) ^ 2 + (b.z - l.Z) ^ 2
      if not bestD or d < bestD then best, bestD = i, d end
    end
    if not best or bestD > 500 ^ 2 then return 'no recorded barrel within 5 m of the aim point' end
    local home = table.remove(R.barrels, best)
    home.deleted = true
    if home.obj then R.remove(S, home.obj) end
    saveBarrels()
    return 'removed barrel ' .. R.BARRELS[home.kind].cfgId .. ', ' .. #R.barrels .. ' left'
  end

  function S.gm.barrels(player)
    local n = {0, 0, 0}
    for _, b in ipairs(R.barrels) do n[b.kind] = (n[b.kind] or 0) + 1 end
    return string.format('%d recorded barrels: %d blue, %d yellow, %d red', #R.barrels, n[1], n[2], n[3])
  end

  function S.gm.tomonument(player, kind)
    local here = player.pawn:K2_GetActorLocation()
    local best, bestD
    for _, p in ipairs(R.roadSpots or {}) do
      local d = (p.x - here.X) ^ 2 + (p.y - here.Y) ^ 2
      if (not kind or p.kind == kind) and d > 5000 ^ 2 and (not bestD or d < bestD) then best, bestD = p, d end
    end
    if not best then return 'no monument spots' end
    return best.kind .. ' monument ' .. math.floor(math.sqrt(bestD) / 100) .. ' m away: ' .. S.gm.topos(player, best.x / 100, best.y / 100)
  end
  local h = S.handlers
  function h.CHarvest(player, msg)
    local obj = player and R.objects[msg.instanceId]
    if obj and obj.type == 'plant' then R.harvest(S, player, obj) end
  end
  function h.CUnlockTrash(player, msg)
    local obj = player and R.objects[msg.instanceId]
    if obj and obj.type == 'trash' then R.unlock(S, player, obj) end
  end
  function h.CPickupTrash(player, msg)
    local obj = player and R.objects[msg.instanceId]
    if obj and obj.type == 'trash' then R.unlock(S, player, obj) end
  end
  function h.CTakeItemFromTrash(player, msg)
    local obj = player and R.objects[msg.trashId]
    if obj and obj.type == 'trash' then S.trace('SRV trash ' .. msg.trashId .. ': ' .. R.take(S, player, obj, msg.instanceId, msg.number)) end
  end
end

return R
