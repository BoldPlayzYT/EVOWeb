-- Storage boxes and the world furnaces/recyclers of the replacement BS.
-- Contract: docs/reverse-engineering/NETWORK.md, "Storage boxes, furnaces and recyclers".
local X = {boxes = {}, viewers = {}, world = {}, worldActors = {}, worldKeys = {}, nextWorldId = 9000000}
X.USE_DISTANCE = 1000
X.FUNC_STORAGE = 41
X.FUNC_STRONGBOX = 56
X.WORLD_ID_BASE = 9000000
X.SCAN_MS = 30000
X.STR = {notInFacility = 1530, full = 249, wrongType = 985}
X.WORLD_CLASSES = {
  [5065] = '/Game/BuildingSystem/Blueprints/BuildingObjects/Base/SystemBuilding/BP_EBS_system_fenjieji.BP_EBS_system_fenjieji_C',
  [5066] = '/Game/BuildingSystem/Blueprints/BuildingObjects/Base/SystemBuilding/BP_EBS_system_lianganglu.BP_EBS_system_lianganglu_C',
  [5067] = '/Game/BuildingSystem/Blueprints/BuildingObjects/Base/SystemBuilding/BP_EBS_system_lianyouji.BP_EBS_system_lianyouji_C',
}
local POS_BAG = 0

local function valid(a) return a and UE4.UKismetSystemLibrary.IsValid(a) end

local function list(v)
  local out = {}
  if v == nil then return out end
  if type(v) == 'table' and v.size and v.get then
    for i = 1, v:size() do out[#out + 1] = v:get(i) end
  else
    for _, x in ipairs(v) do out[#out + 1] = x end
  end
  return out
end

-- Territory and team rights are decided by the territory module; until it sets this, everyone may open.
function X.canAccess(S, player, rec)
  if X.accessCheck then return X.accessCheck(S, player, rec) end
  return true
end

function X.isWorldId(id)
  return type(id) == 'number' and id > X.WORLD_ID_BASE and id < X.WORLD_ID_BASE + 1000000
end

local function recordOf(S, id)
  return S.building.records[id] or X.world[id]
end

local function actorOf(S, id)
  return S.building.actors[id] or X.worldActors[id]
end

local function boxCfgOf(rec)
  local cfg = rec and BuildPartCfg:Get(rec.cfgId)
  if not cfg or (cfg.functionType ~= X.FUNC_STORAGE and cfg.functionType ~= X.FUNC_STRONGBOX) then return nil end
  return SavaBoxCfg:Get(rec.cfgId)
end

local function boxOf(id)
  local box = X.boxes[id]
  if not box then
    box = {items = {}}
    X.boxes[id] = box
  end
  return box
end

local function near(S, player, id)
  local actor = actorOf(S, id)
  if not valid(actor) or not valid(player.pawn) then return false end
  return UE4.UKismetMathLibrary.Vector_Distance(actor:K2_GetActorLocation(), player.pawn:K2_GetActorLocation()) <= X.USE_DISTANCE
end

local function sortedIds(box)
  local ids = {}
  for id in pairs(box.items) do ids[#ids + 1] = id end
  table.sort(ids)
  return ids
end

local function slotsUsed(box)
  local n = 0
  for _ in pairs(box.items) do n = n + 1 end
  return n
end

local function bagItemOf(id, it)
  return X.inv.toBagItem({posType = POS_BAG, instanceId = id, itemId = it.itemId, number = it.number,
    duration = it.duration or 0, maxDuration = it.maxDuration or 0})
end

local function bagInfoOf(box)
  local info = BagInfo:New()
  local items, guns = {}, {}
  for _, id in ipairs(sortedIds(box)) do
    local it = box.items[id]
    items[#items + 1] = bagItemOf(id, it)
    if it.gun then guns[id] = X.inv.gunInfo(it) end
  end
  info.bagItems, info.gunInfos, info.waterBottleInfos = items, guns, {}
  return info
end

local function viewersOf(S, id)
  local out = {}
  for roleId in pairs(X.viewers[id] or {}) do
    local p
    for _, q in pairs(S.players) do
      if q.roleId == roleId and not q.offline and q.pc then p = q end
    end
    if p and near(S, p, id) then out[#out + 1] = p else X.viewers[id][roleId] = nil end
  end
  return out
end

local function sendViewers(S, id, msg)
  for _, p in ipairs(viewersOf(S, id)) do S.send(p.pc, msg) end
end

local function sendNumber(S, boxId, instanceId, number)
  local msg = SBoxItemNumberChanged:New()
  msg.boxId, msg.instanceId, msg.number = boxId, instanceId, number
  sendViewers(S, boxId, msg)
end

local function sendNew(S, boxId, instanceId, it)
  local msg = SBoxItemChanged:New()
  msg.boxId, msg.bagItem = boxId, bagItemOf(instanceId, it)
  sendViewers(S, boxId, msg)
  if it.gun then
    local g = SBoxAddGunInfo:New()
    g.boxId, g.instanceId, g.gunInfo = boxId, instanceId, X.inv.gunInfo(it)
    sendViewers(S, boxId, g)
  end
end

function X.open(S, player, id)
  local rec = recordOf(S, id)
  local boxCfg = boxCfgOf(rec)
  if not boxCfg then return 'not a storage box ' .. tostring(id) end
  if not near(S, player, id) then return 'too far from ' .. id end
  if not X.canAccess(S, player, rec) then return 'no access to ' .. id end
  X.viewers[id] = X.viewers[id] or {}
  X.viewers[id][player.roleId] = true
  local box = boxOf(id)
  local msg = SOpenBox:New()
  msg.boxId, msg.bagInfo = id, bagInfoOf(box)
  S.send(player.pc, msg)
  return 'opened box ' .. rec.cfgId .. ' #' .. id .. ' ' .. slotsUsed(box) .. '/' .. boxCfg.size
end

local function allowedType(boxCfg, itemCfg)
  local types = list(boxCfg.itemTypes)
  if #types == 0 then return true end
  for _, t in ipairs(types) do
    if t == itemCfg.childType then return true end
  end
  return false
end

-- How many of n units of itemId fit: free room in same-item stacks, then free slots.
local function room(box, size, itemId, pile, n)
  local free = 0
  if pile > 1 then
    for _, it in pairs(box.items) do
      if it.itemId == itemId and not it.gun then free = free + math.max(0, pile - it.number) end
    end
  end
  free = free + math.max(0, size - slotsUsed(box)) * pile
  return math.min(n, free)
end

function X.put(S, player, id, instanceId, number)
  local rec = recordOf(S, id)
  local boxCfg = boxCfgOf(rec)
  if not boxCfg then return 'not a storage box ' .. tostring(id) end
  if not near(S, player, id) then return 'too far from ' .. id end
  if not X.canAccess(S, player, rec) then return 'no access to ' .. id end
  local it = S.inventory.bagOf(player).items[instanceId]
  if not it or it.posType == 1 then return 'no bag item ' .. tostring(instanceId) end
  local itemCfg = ItemCfg:Get(it.itemId)
  if not itemCfg then return 'unknown item ' .. it.itemId end
  if not itemCfg.putInFacility then
    S.building.alert(S, player, X.STR.notInFacility)
    return 'item ' .. it.itemId .. ' not allowed in facilities'
  end
  if not allowedType(boxCfg, itemCfg) then
    S.building.alert(S, player, X.STR.wrongType)
    return 'item type ' .. tostring(itemCfg.childType) .. ' not allowed in ' .. rec.cfgId
  end
  local pile = (itemCfg.maxPileNum or 0) > 0 and itemCfg.maxPileNum or 1
  if it.gun then pile = 1 end
  local box = boxOf(id)
  local want = math.min(it.number, math.max(1, number or it.number))
  local n = room(box, boxCfg.size, it.itemId, pile, want)
  if n <= 0 then
    S.building.alert(S, player, X.STR.full)
    return 'box ' .. id .. ' full'
  end
  local part = S.inventory.take(S, player, instanceId, n)
  if not part then return 'cannot take ' .. instanceId end
  local left = part.number
  if pile > 1 then
    for _, bid in ipairs(sortedIds(box)) do
      local b = box.items[bid]
      if left <= 0 then break end
      if b.itemId == part.itemId and not b.gun and b.number < pile then
        local k = math.min(pile - b.number, left)
        b.number, left = b.number + k, left - k
        sendNumber(S, id, bid, b.number)
      end
    end
  end
  while left > 0 do
    local k = math.min(pile, left)
    S.inventory.nextInstanceId = S.inventory.nextInstanceId + 1
    local bid = S.inventory.nextInstanceId
    box.items[bid] = {itemId = part.itemId, number = k, duration = part.duration, maxDuration = part.maxDuration,
      gun = part.gun, bulletItemId = part.bulletItemId, bulletNum = part.bulletNum}
    left = left - k
    sendNew(S, id, bid, box.items[bid])
  end
  S.persist.save(S, 'box')
  return 'put ' .. part.itemId .. ' x' .. n .. ' into #' .. id .. ' (' .. slotsUsed(box) .. '/' .. boxCfg.size .. ')'
end

function X.out(S, player, id, instanceId, number)
  local rec = recordOf(S, id)
  if not boxCfgOf(rec) then return 'not a storage box ' .. tostring(id) end
  if not near(S, player, id) then return 'too far from ' .. id end
  if not X.canAccess(S, player, rec) then return 'no access to ' .. id end
  local box = boxOf(id)
  local it = box.items[instanceId]
  if not it then return 'no item ' .. tostring(instanceId) .. ' in box ' .. id end
  local want = math.min(it.number, math.max(1, number or it.number))
  local added = S.inventory.add(S, player, it.itemId, want, it)
  if added <= 0 then
    S.building.alert(S, player, 28)
    return 'bag full'
  end
  it.number = it.number - added
  if it.number <= 0 then box.items[instanceId] = nil end
  sendNumber(S, id, instanceId, math.max(0, it.number))
  S.persist.save(S, 'box')
  return 'took ' .. it.itemId .. ' x' .. added .. ' from #' .. id
end

X.DROP_RADIUS = 70

local function dropPoint(S, rec, i, n, ignore)
  local a = (i - 1) * 2 * math.pi / math.max(n, 1)
  local r = n > 1 and X.DROP_RADIUS or 0
  local x, y = rec.x + r * math.cos(a), rec.y + r * math.sin(a)
  local hit = UE4.FHitResult()
  UE4.UKismetSystemLibrary.LineTraceSingle(S.world(), UE4.FVector(x, y, rec.z + 100), UE4.FVector(x, y, rec.z - 400),
    UE4.ETraceTypeQuery.TraceTypeQuery1, false, ignore, UE4.EDrawDebugTrace.None, hit, true)
  return UE4.FVector(x, y, hit.bBlockingHit and hit.ImpactPoint.Z or rec.z)
end

-- A removed or raid-broken building: box contents, furnace outputs and unfinished materials drop as
-- ground items (one per stack) around where it stood.
function X.onRemoved(S, rec)
  local items = {}
  local box = X.boxes[rec.id]
  if box then
    for _, bid in ipairs(sortedIds(box)) do
      local it = box.items[bid]
      items[#items + 1] = {itemId = it.itemId, number = it.number, duration = it.duration, maxDuration = it.maxDuration}
    end
  end
  X.boxes[rec.id], X.viewers[rec.id] = nil, nil
  for _, r in ipairs(S.craft.spill(S, rec.id)) do items[#items + 1] = r end
  if #items == 0 then return end
  local ignore = UE4.TArray(UE4.AActor)
  local actor = actorOf(S, rec.id)
  if valid(actor) then ignore:Add(actor) end
  for i, it in ipairs(items) do
    S.inventory.spawnGround(S, dropPoint(S, rec, i, #items, ignore), it.itemId, it.number, it.duration, it.maxDuration)
  end
  S.trace('SRV building #' .. rec.id .. ' (' .. rec.cfgId .. ') dropped ' .. #items .. ' stacks')
end

local function worldKey(cfgId, l)
  return string.format('%d:%d:%d', cfgId, math.floor(l.X / 100 + 0.5), math.floor(l.Y / 100 + 0.5))
end

-- Furnaces and recyclers placed in the level carry CfgId and InstanceId, but recycler ids repeat; each gets
-- its own stable id (kept in the world file by position) so the client can address it.
function X.scanWorld(S)
  local w, n, added = S.world(), 0, 0
  for cfgId, path in pairs(X.WORLD_CLASSES) do
    local cls = UE4.UClass.Load(path)
    local arr = UE4.TArray(UE4.AActor)
    if cls then UE4.UGameplayStatics.GetAllActorsOfClass(w, cls, arr) end
    for i = 1, arr:Length() do
      local a = arr:Get(i)
      local l = a:K2_GetActorLocation()
      if l.Z > -100000 then
        local key = worldKey(cfgId, l)
        local id = X.worldKeys[key]
        if not id then
          X.nextWorldId = X.nextWorldId + 1
          id = X.nextWorldId
          X.worldKeys[key] = id
          added = added + 1
        end
        if a.InstanceId ~= id then
          a.InstanceId = id
          pcall(function() a:FlushNetDormancy() end)
        end
        X.world[id] = {id = id, cfgId = cfgId, owner = 0, x = l.X, y = l.Y, z = l.Z, world = true}
        X.worldActors[id] = a
        n = n + 1
      end
    end
  end
  if added > 0 then
    S.trace('SRV world facilities: ' .. n .. ' (' .. added .. ' new ids)')
    S.persist.save(S, 'facilities')
  end
  return n
end

function X.collect()
  local boxes = {}
  for id, box in pairs(X.boxes) do
    local items = {}
    for _, bid in ipairs(sortedIds(box)) do
      local it = box.items[bid]
      items[#items + 1] = {instanceId = bid, itemId = it.itemId, number = it.number, duration = it.duration,
        maxDuration = it.maxDuration, gun = it.gun or false, bulletItemId = it.bulletItemId or 0, bulletNum = it.bulletNum or 0}
    end
    if #items > 0 then boxes[tostring(id)] = items end
  end
  return {boxes = boxes, worldKeys = X.worldKeys, nextWorldId = X.nextWorldId}
end

function X.load(data)
  if not data then return end
  for id, items in pairs(data.boxes or {}) do
    local box = {items = {}}
    for _, it in ipairs(items) do
      box.items[it.instanceId] = {itemId = it.itemId, number = it.number, duration = it.duration, maxDuration = it.maxDuration,
        gun = it.gun or nil, bulletItemId = it.bulletItemId ~= 0 and it.bulletItemId or nil, bulletNum = it.bulletNum}
    end
    X.boxes[tonumber(id)] = box
  end
  for key, id in pairs(data.worldKeys or {}) do X.worldKeys[key] = id end
  X.nextWorldId = math.max(X.nextWorldId, data.nextWorldId or 0)
end

-- After the buildings are back: forget contents of boxes whose building is gone.
function X.restore(S)
  local n, dropped = 0, 0
  for id in pairs(X.boxes) do
    if S.building.records[id] then n = n + 1 else X.boxes[id], dropped = nil, dropped + 1 end
  end
  pcall(X.scanWorld, S)
  S.trace('SRV storage boxes restored: ' .. n .. (dropped > 0 and (', ' .. dropped .. ' orphaned') or ''))
end

local function handle(S, name, fn)
  S.handlers[name] = function(player, msg)
    if not player then return end
    local ok, result = pcall(fn, player, msg)
    S.trace('SRV ' .. name .. ' by ' .. player.roleId .. ': ' .. tostring(result) .. (ok and '' or ' (error)'))
  end
end

function X.install(S)
  X.inv = S.inventory
  handle(S, 'COpenBox', function(player, msg) return X.open(S, player, msg.boxId) end)
  handle(S, 'CPutBox', function(player, msg) return X.put(S, player, msg.boxId, msg.instanceId, msg.number) end)
  handle(S, 'COutBox', function(player, msg) return X.out(S, player, msg.boxId, msg.instanceId, msg.number) end)
  S.building.onRemove = function(S_, rec) pcall(X.onRemoved, S_, rec) end
  function S.gm.facilities(player)
    local counts = {}
    for _, rec in pairs(X.world) do counts[rec.cfgId] = (counts[rec.cfgId] or 0) + 1 end
    local best, bestD
    if valid(player.pawn) then
      local l = player.pawn:K2_GetActorLocation()
      for id, rec in pairs(X.world) do
        local d = math.sqrt((rec.x - l.X) ^ 2 + (rec.y - l.Y) ^ 2)
        if not bestD or d < bestD then best, bestD = id, d end
      end
    end
    local parts = {}
    for cfgId, c in pairs(counts) do parts[#parts + 1] = cfgId .. ':' .. c end
    table.sort(parts)
    return table.concat(parts, ' ') .. (best and string.format(' nearest #%d %d at %.0f m', best, X.world[best].cfgId, bestD / 100) or '')
  end
  function S.gm.tofacility(player, cfgId)
    cfgId = tonumber(cfgId)
    if not valid(player.pawn) then return 'no pawn' end
    local l = player.pawn:K2_GetActorLocation()
    local best, bestD
    for id, rec in pairs(X.world) do
      local d = (rec.x - l.X) ^ 2 + (rec.y - l.Y) ^ 2
      if (not cfgId or rec.cfgId == cfgId) and d > 250000 and (not bestD or d < bestD) then best, bestD = rec, d end
    end
    if not best then return 'usage: tofacility [5065|5066|5067]' end
    return S.gm.topos(player, tostring((best.x + 200) / 100), tostring(best.y / 100)) .. ' #' .. best.id
  end
end

function X.startTicks(S)
  Global.g_Ticker:RegisterTick(X, function()
    if S.worldReady then
      local ok, err = pcall(X.scanWorld, S)
      if not ok then S.trace('SRV facilities scan error ' .. tostring(err)) end
    end
    return X.SCAN_MS
  end, X.SCAN_MS)
end

return X
