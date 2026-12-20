-- Key-card doors of the supply rooms (CardDoor_C components inside BP_Public_*CardHouse* actors) for the replacement BS.
-- Contract: docs/reverse-engineering/NETWORK.md, "Key-card doors".
local D = {}
D.CARD_DOOR = '/Game/Blueprints/SystemBuildingPart/CardDoor.CardDoor_C'
D.USE_DISTANCE = 500
D.CLOSE_SECONDS = 15
D.ROOM_SEARCH = 3000
D.CLOSED = 0
D.SEND_DELAY = 0.1
D.SETTLE_SECONDS = 0.6
D.SLEEP_SECONDS = 2
D.CLOSE_RETRY_SECONDS = 3
D.doors = nil

function D.scan(S)
  if D.doors then return D.doors end
  local doors = {}
  local cls = UE4.UClass.Load(D.CARD_DOOR)
  local arr = UE4.TArray(UE4.AActor)
  UE4.UGameplayStatics.GetAllActorsOfClass(S.world(), UE4.AActor, arr)
  for i = 1, arr:Length() do
    local a = arr:Get(i)
    if UE4.UKismetSystemLibrary.GetClassDisplayName(a:GetClass()):find('CardHouse') then
      local comps = a:K2_GetComponentsByClass(cls)
      for j = 1, comps:Length() do
        local c = comps:Get(j)
        doors[#doors + 1] = {comp = c, owner = a, cfgId = c.CfgId, pos = c:K2_GetComponentLocation()}
      end
    end
  end
  D.doors = doors
  S.trace('SRV card doors: ' .. #doors)
  return doors
end

function D.nearest(S, p, radius)
  local best, bestD
  for _, d in ipairs(D.scan(S)) do
    local dist = (d.pos.X - p.X) ^ 2 + (d.pos.Y - p.Y) ^ 2 + (d.pos.Z - p.Z) ^ 2
    if not bestD or dist < bestD then best, bestD = d, dist end
  end
  if best and bestD <= radius ^ 2 then return best, math.sqrt(bestD) end
end

local function recordOf(S, comp)
  for _, d in ipairs(D.scan(S)) do
    if d.comp == comp then return d end
  end
end

local function spend(S, player, it, amount)
  it.duration = math.max(0, (it.duration or 0) - amount)
  S.wear.sendDuration(S, player, it)
  if it.duration > 0 then return end
  local bag = S.inventory.bagOf(player)
  bag.items[it.instanceId] = nil
  for _, slots in ipairs({bag.quickUse, bag.quickGun}) do
    for index, sid in pairs(slots) do
      if sid == it.instanceId then slots[index] = nil end
    end
  end
  local msg = SItemNumChanged:New()
  msg.instanceId, msg.number, msg.hideTip = it.instanceId, 0, true
  S.send(player.pc, msg)
end

local function setDormancy(d, mode)
  pcall(function() d.owner:SetNetDormancy(mode) end)
  d.owner:FlushNetDormancy()
end

local function broadcast(d, status)
  d.sync = (d.sync or 0) + 1
  local sync = d.sync
  setDormancy(d, UE4.ENetDormancy.DORM_Awake)
  Utils.Delay({}, D.SEND_DELAY, function()
    if d.sync ~= sync or not UE4.UKismetSystemLibrary.IsValid(d.comp) then return end
    d.comp:OpenDoorMulticast(status or d.comp.Status)
  end)
  Utils.Delay({}, D.SEND_DELAY + D.SETTLE_SECONDS, function()
    if d.sync == sync and UE4.UKismetSystemLibrary.IsValid(d.owner) then d.owner:FlushNetDormancy() end
  end)
  Utils.Delay({}, D.SLEEP_SECONDS, function()
    if d.sync == sync and UE4.UKismetSystemLibrary.IsValid(d.owner) then setDormancy(d, UE4.ENetDormancy.DORM_DormantAll) end
  end)
end

local function setStatus(d, status)
  d.comp.Status = status
  d.token = (d.token or 0) + 1
  broadcast(d)
  if status == D.CLOSED then pcall(D.S.climb.relaxNear, D.S, d.pos, 'card ' .. tostring(d.cfgId)) end
end

local function freeStatus(d, order)
  for _, status in ipairs(order) do
    local ok, blocked = pcall(function() return d.comp:IsFinalPosOverlapWithDynamicActors(status) end)
    if not ok or not blocked then return status end
  end
end

function D.open(S, pawn, comp, cardInsId)
  local player = S.playerForSid(pawn.RoleID)
  local d = comp and recordOf(S, comp)
  if not player or not d then return 'no player or door' end
  if (d.comp.Status or 0) > D.CLOSED then
    broadcast(d)
    return 'already open, resent'
  end
  local at = pawn:K2_GetActorLocation()
  if UE4.UKismetMathLibrary.Vector_Distance(at, d.pos) > D.USE_DISTANCE then return 'too far' end
  local inside = d.comp:GetOpenDirection(at)
  if not inside then
    local it = S.inventory.bagOf(player).items[cardInsId or 0]
    local cfg = it and DoorCardCfg:Get(it.itemId)
    if not cfg or cfg.doorId ~= d.cfgId then return 'no card for door ' .. tostring(d.cfgId) end
    if (it.duration or 0) < (cfg.consumeDuration or 1) then return 'card worn out' end
    spend(S, player, it, cfg.consumeDuration or 1)
  end
  local status = freeStatus(d, inside and {1, 2} or {2, 1})
  if not status then
    S.building.alert(S, player, 1147)
    return 'blocked'
  end
  setStatus(d, status)
  local token = d.token
  local function autoClose()
    if d.token ~= token or not UE4.UKismetSystemLibrary.IsValid(d.comp) then return end
    if not freeStatus(d, {D.CLOSED}) then
      Utils.Delay({}, D.CLOSE_RETRY_SECONDS, autoClose)
      return
    end
    setStatus(d, D.CLOSED)
  end
  Utils.Delay({}, D.CLOSE_SECONDS, autoClose)
  return 'opened door ' .. d.cfgId .. ' status ' .. status .. (inside and ' from inside' or ' with card #' .. tostring(cardInsId))
end

function D.close(S, pawn, comp)
  local d = comp and recordOf(S, comp)
  if not d then return 'no door' end
  if (d.comp.Status or 0) <= D.CLOSED then
    broadcast(d)
    return 'not open, resent'
  end
  if UE4.UKismetMathLibrary.Vector_Distance(pawn:K2_GetActorLocation(), d.pos) > D.USE_DISTANCE then return 'too far' end
  if not freeStatus(d, {D.CLOSED}) then
    local player = S.playerForSid(pawn.RoleID)
    if player then S.building.alert(S, player, 1147) end
    return 'blocked'
  end
  setStatus(d, D.CLOSED)
  return 'closed door ' .. d.cfgId
end

D.systemDoors = setmetatable({}, {__mode = 'k'})
D.sysHooked = {}

function D.openSystem(S, pawn, comp, direction)
  if not UE4.UKismetSystemLibrary.IsValid(comp) then return 'no door' end
  local order = direction == 1 and {1, 2} or direction == 2 and {2, 1} or {D.CLOSED}
  local status
  for _, s in ipairs(order) do
    if comp:IsFinalPosOverlapWithDynamicActors(s) == false then
      status = s
      break
    end
  end
  local player = S.playerForSid(pawn.RoleID)
  if not status then
    if player then S.building.alert(S, player, 1147) end
    return 'blocked'
  end
  comp:OpenDoor(status)
  local d = D.systemDoors[comp]
  if not d then
    d = {comp = comp, owner = comp:GetOwner()}
    D.systemDoors[comp] = d
  end
  if UE4.UKismetSystemLibrary.IsValid(d.owner) then broadcast(d, status) end
  if status == D.CLOSED then S.climb.relaxNear(S, comp:K2_GetComponentLocation(), 'house') end
  return 'status ' .. status
end

local function onSystemDoor(self, comp, direction)
  local S = D.S
  local ok, res = pcall(D.openSystem, S, self, comp, direction)
  S.trace('SRV system door ' .. tostring(self.RoleID) .. ' dir ' .. tostring(direction) .. ': ' .. tostring(res))
end

function D.hookModule(module)
  if type(module) ~= 'table' or D.sysHooked[module] or not rawget(module, 'OpenSystemDoor_RPC') then return end
  D.sysHooked[module] = true
  rawset(module, 'OpenSystemDoor_RPC', onSystemDoor)
  D.S.trace('SRV system doors hooked')
end

function D.hookPawn(pawn)
  D.hookModule(getmetatable(pawn))
  local cached = rawget(pawn, 'OpenSystemDoor_RPC')
  if cached ~= nil and cached ~= onSystemDoor then rawset(pawn, 'OpenSystemDoor_RPC', onSystemDoor) end
end

function D.wrapBuildingDoors(S)
  local B = S.building
  local setDoor = B.setDoor
  function B.setDoor(S_, player, id, state)
    local res = setDoor(S_, player, id, state)
    local actor = B.actors[id]
    if state == 0 and type(res) == 'string' and res:find('^closed') and UE4.UKismetSystemLibrary.IsValid(actor) then
      pcall(S.climb.relaxNear, S, actor:K2_GetActorLocation(), 'built ' .. tostring(id))
    end
    return res
  end
end

function D.install(S)
  D.S = S
  for _, name in ipairs(S.combat.PAWN_MODULES) do D.hookModule(package.loaded[name]) end
  D.wrapBuildingDoors(S)
  if not rawget(BattleMgr, 'AddBattleTick') then
    function BattleMgr.AddBattleTick(obj, fn, ms)
      local function step()
        if fn(obj) ~= -1 then Utils.Delay({}, ms / 1000, step) end
      end
      Utils.Delay({}, ms / 1000, step)
    end
  end
  function BattleMgr.OpenCardDoor(pawn, comp, cardInsId)
    local ok, res = pcall(D.open, S, pawn, comp, cardInsId)
    S.trace('SRV card door open ' .. tostring(pawn and pawn.RoleID) .. ': ' .. tostring(res))
  end
  function BattleMgr.CloseCardDoor(pawn, comp)
    local ok, res = pcall(D.close, S, pawn, comp)
    S.trace('SRV card door close ' .. tostring(pawn and pawn.RoleID) .. ': ' .. tostring(res))
  end
  function S.gm.doors(player)
    local d, dist = D.nearest(S, player.pawn:K2_GetActorLocation(), 1e9)
    if not d then return 'no card doors' end
    return string.format('%d card doors; nearest cfg %d status %s at %.0f %.0f %.0f (%.0f m)', #D.scan(S), d.cfgId, tostring(d.comp.Status), d.pos.X, d.pos.Y, d.pos.Z, dist / 100)
  end
end

return D
