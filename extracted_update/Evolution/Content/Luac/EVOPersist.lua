-- World and player persistence for the replacement BS: one JSON file on the host.
-- Storage is isolated in P.read/P.write so it can move to a database later.
local P = {state = {players = {}, secrets = {}}, SAVE_SECONDS = 30}
P.FILE = 'evo-world.json'

local json = require('Json.json')

function P.path()
  return Global._ProjectPersistentDownloadDir .. P.FILE
end

function P.read()
  local f = io.open(P.path(), 'r')
  if not f then return nil end
  local text = f:read('*a')
  f:close()
  local ok, data = pcall(json.decode, text)
  return ok and data or nil
end

function P.write(data)
  local tmp = P.path() .. '.tmp'
  local f = assert(io.open(tmp, 'w'))
  f:write(json.encode(data))
  f:close()
  os.remove(P.path())
  assert(os.rename(tmp, P.path()))
end

local function vec(v) return {x = v.X, y = v.Y, z = v.Z} end

local function bagToJson(bag)
  local items = {}
  for _, it in pairs(bag.items) do
    items[#items + 1] = {instanceId = it.instanceId, posType = it.posType, itemId = it.itemId, number = it.number,
      duration = it.duration, maxDuration = it.maxDuration, gun = it.gun or false,
      bulletItemId = it.bulletItemId or 0, bulletNum = it.bulletNum or 0, water = it.water}
  end
  local function slots(map)
    local out = {}
    for index, id in pairs(map) do out[#out + 1] = {index = index, id = id} end
    return out
  end
  return {capacity = bag.capacity, items = items, quickUse = slots(bag.quickUse), quickGun = slots(bag.quickGun)}
end

local function bagFromJson(data)
  local bag = {capacity = data.capacity, items = {}, quickUse = {}, quickGun = {}}
  for _, it in ipairs(data.items or {}) do
    bag.items[it.instanceId] = {instanceId = it.instanceId, posType = it.posType, itemId = it.itemId, number = it.number,
      duration = it.duration, maxDuration = it.maxDuration, gun = it.gun,
      bulletItemId = it.bulletItemId ~= 0 and it.bulletItemId or nil, bulletNum = it.bulletNum, water = it.water}
  end
  for _, s in ipairs(data.quickUse or {}) do bag.quickUse[s.index] = s.id end
  for _, s in ipairs(data.quickGun or {}) do bag.quickGun[s.index] = s.id end
  return bag
end

function P.snapshotPlayer(player)
  local pawn = player.pawn
  if not player.loggedIn or not UE4.UKismetSystemLibrary.IsValid(pawn) then return end
  local saved = {nearbyReadyAt = player.nearbyReadyAt or 0, name = player.name, profile = player.profile}
  if not pawn.bDead and not pawn.bSecondHp then
    saved.pos = vec(pawn:K2_GetActorLocation())
    saved.hp, saved.hunger, saved.thirsty = pawn.Hp, pawn.Hunger, pawn.Thirsty
  end
  P.state.players[tostring(player.roleId)] = saved
end

function P.playerState(roleId)
  return P.state.players[tostring(roleId)]
end

function P.collect(S)
  local I = S.inventory
  local bags = {}
  for roleId, bag in pairs(I.bags) do bags[tostring(roleId)] = bagToJson(bag) end
  local ground = {}
  for _, g in pairs(I.ground) do
    if UE4.UKismetSystemLibrary.IsValid(g.actor) then
      local p = vec(g.actor:K2_GetActorLocation())
      ground[#ground + 1] = {itemId = g.itemId, number = g.number, duration = g.duration, maxDuration = g.maxDuration, pos = p,
        createdAt = g.createdAt}
    end
  end
  local boxes = {}
  for _, box in pairs(I.boxes) do
    if UE4.UKismetSystemLibrary.IsValid(box.actor) then
      local items = {}
      for _, it in pairs(box.items) do
        items[#items + 1] = {itemId = it.itemId, number = it.number, duration = it.duration, maxDuration = it.maxDuration}
      end
      boxes[#boxes + 1] = {pos = vec(box.actor:K2_GetActorLocation()), items = items, createdAt = box.createdAt}
    end
  end
  return {version = 1, savedAt = os.time(), worldHours = S.worldHours(), openTime = S.openTime,
    nextInstanceId = I.nextInstanceId, nextGroundId = I.nextGroundId,
    bags = bags, players = P.state.players, secrets = P.state.secrets, ground = ground, boxes = boxes,
    fixTables = S.fix.collect(), buildings = S.building.collect(), nextBuildingId = S.building.nextId,
    crafting = S.craft.collect(), troops = S.troop.collect(), containers = S.containers.collect(),
    territory = S.territory.collect(), levels = S.level.collect()}
end

function P.save(S, reason)
  if P.pending then return end
  for _, player in pairs(S.players) do P.snapshotPlayer(player) end
  local ok, err = pcall(function() P.write(P.collect(S)) end)
  S.trace('SRV save ' .. (reason or 'tick') .. (ok and '' or (' FAILED ' .. tostring(err))))
end

-- Called before the level opens: restores the clock, counters, bags and player states.
function P.load(S)
  local data = P.read()
  if not data then
    S.trace('SRV load: no saved world')
    return
  end
  local I = S.inventory
  S.START_HOUR = data.worldHours or S.START_HOUR
  S.openTime = data.openTime or S.openTime
  I.nextInstanceId = math.max(I.nextInstanceId, data.nextInstanceId or 0)
  I.nextGroundId = math.max(I.nextGroundId, data.nextGroundId or 0)
  for roleId, bag in pairs(data.bags or {}) do I.bags[tonumber(roleId)] = bagFromJson(bag) end
  P.state.players = data.players or {}
  P.state.secrets = data.secrets or {}
  S.craft.load(data.crafting)
  S.troop.load(data.troops)
  S.territory.load(data.territory)
  S.containers.load(data.containers)
  S.level.load(data.levels)
  P.pending = data
  local nb = 0
  for _ in pairs(data.bags or {}) do nb = nb + 1 end
  S.trace(string.format('SRV load: hour %.2f, %d bags, %d ground items, %d boxes', S.START_HOUR, nb, #(data.ground or {}), #(data.boxes or {})))
end

-- Called once the map is up: respawns ground items and death boxes.
function P.restoreWorld(S)
  local data = P.pending
  P.pending = nil
  if not data then return end
  local I = S.inventory
  for _, g in ipairs(data.ground or {}) do
    I.spawnGround(S, UE4.FVector(g.pos.x, g.pos.y, g.pos.z), g.itemId, g.number, g.duration, g.maxDuration, g.createdAt)
  end
  for _, b in ipairs(data.boxes or {}) do
    I.spawnBox(S, UE4.FVector(b.pos.x, b.pos.y, b.pos.z), b.items, b.createdAt)
  end
  S.fix.restore(S, data.fixTables)
  S.building.nextId = math.max(S.building.nextId, data.nextBuildingId or 0)
  S.building.restore(S, data.buildings)
  S.containers.restore(S)
  S.craft.restoreOutputs(S)
  S.trace('SRV world restored')
end

return P
