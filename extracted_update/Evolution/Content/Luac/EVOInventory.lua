-- Server-side bag for the replacement BS. Contract: docs/reverse-engineering/NETWORK.md, "Inventory messages".
local I = {bags = {}, nextInstanceId = 10000, ground = {}, nextGroundId = 500000}
I.DEFAULT_CAPACITY = 30
I.GROUND_ITEM = '/Game/Blueprints/GroundItem/BP_GroundItem.BP_GroundItem_C'
I.PICK_DISTANCE = 600
I.QUICK_USE_SIZE = 5
local WEAPON_SETTERS = {[0] = 'ServerSetMainWeaponInfo', [1] = 'ServerSetSecondWeaponInfo', [2] = 'ServerSetThirdWeaponInfo'}
local POS_BAG, POS_EQUIP, POS_QUICK_USE, POS_QUICK_GUN = 0, 1, 2, 4

function I.bagOf(player)
  local bag = I.bags[player.roleId]
  if not bag then
    bag = {capacity = I.DEFAULT_CAPACITY, items = {}, quickUse = {}, quickGun = {}}
    I.bags[player.roleId] = bag
  end
  return bag
end

local function sortedIds(bag)
  local ids = {}
  for id in pairs(bag.items) do ids[#ids + 1] = id end
  table.sort(ids)
  return ids
end

function I.bagCount(bag)
  local n = 0
  for _, it in pairs(bag.items) do
    if it.posType == POS_BAG then n = n + 1 end
  end
  return n
end

local function toBagItem(it)
  local b = BagItem:New()
  b.posType, b.instanceId, b.itemId, b.number = it.posType, it.instanceId, it.itemId, it.number
  b.duration, b.timeout, b.isBind, b.maxDuration = it.duration, 0, false, it.maxDuration
  return b
end
I.toBagItem = toBagItem

function I.gunInfo(it)
  local info = GunInfo:New()
  info.bulletItemID, info.bulletNum = it.bulletItemId or 0, it.bulletNum or 0
  return info
end

local function isGun(cfg)
  local ok, gun = pcall(BagMgr.IsGun, BagMgr, cfg)
  return ok and gun
end

function I.itemsMessage(player)
  local bag = I.bagOf(player)
  local msg = SItems:New()
  msg.capacity, msg.lastGunInstanceId = bag.capacity, -1
  local info = BagInfo:New()
  local list, guns, water = {}, {}, {}
  for _, id in ipairs(sortedIds(bag)) do
    local it = bag.items[id]
    list[#list + 1] = toBagItem(it)
    if it.gun then guns[id] = I.gunInfo(it) end
    if it.water then water[id] = it.water end
  end
  info.bagItems, info.gunInfos, info.waterBottleInfos = list, guns, water
  msg.bagInfo = info
  msg.quickIdx2InsId, msg.quickGunIdx2InsId = bag.quickUse, bag.quickGun
  return msg
end

local function sendNum(S, player, it, hideTip)
  local msg = SItemNumChanged:New()
  msg.instanceId, msg.number, msg.hideTip = it.instanceId, it.number, hideTip or false
  S.send(player.pc, msg)
end

local function forget(bag, id)
  bag.items[id] = nil
  for _, slots in ipairs({bag.quickUse, bag.quickGun}) do
    for index, sid in pairs(slots) do
      if sid == id then slots[index] = nil end
    end
  end
end

function I.add(S, player, itemId, num, state)
  local cfg = ItemCfg:Get(itemId)
  if not cfg then return 0, 'unknown item ' .. tostring(itemId) end
  local bag = I.bagOf(player)
  local pile = (cfg.maxPileNum or 0) > 0 and cfg.maxPileNum or 1
  local left = num
  for _, id in ipairs(sortedIds(bag)) do
    local it = bag.items[id]
    if left <= 0 then break end
    if (it.posType == POS_BAG or it.posType == POS_QUICK_USE) and it.itemId == itemId and it.number < pile then
      local n = math.min(pile - it.number, left)
      it.number, left = it.number + n, left - n
      sendNum(S, player, it)
    end
  end
  local function freeQuickSlot()
    if not cfg.toQuickUse then return nil end
    for index = 0, I.QUICK_USE_SIZE - 1 do
      if not bag.quickUse[index] then return index end
    end
  end
  while left > 0 do
    local quick = freeQuickSlot()
    if not quick and I.bagCount(bag) >= bag.capacity then break end
    I.nextInstanceId = I.nextInstanceId + 1
    local n = math.min(pile, left)
    local it = {posType = POS_BAG, instanceId = I.nextInstanceId, itemId = itemId, number = n,
                duration = cfg.duration or 0, maxDuration = cfg.duration or 0, gun = isGun(cfg)}
    if state and state.duration and (cfg.duration or 0) > 0 then
      it.duration, it.maxDuration = state.duration, state.maxDuration or it.maxDuration
    end
    if it.gun and state and (state.bulletNum or 0) > 0 then
      it.bulletItemId, it.bulletNum = state.bulletItemId, state.bulletNum
    end
    bag.items[it.instanceId], left = it, left - n
    if it.gun then
      local gun = SBagAddGunInfo:New()
      gun.instanceId, gun.gunInfo = it.instanceId, I.gunInfo(it)
      S.send(player.pc, gun)
    end
    local msg = SItemChanged:New()
    msg.bagItem, msg.hideTip = toBagItem(it), false
    S.send(player.pc, msg)
    if quick then
      it.posType, bag.quickUse[quick] = POS_QUICK_USE, it.instanceId
      local set = SSetQuickUseItem:New()
      set.instanceId, set.index = it.instanceId, quick
      S.send(player.pc, set)
    end
  end
  return num - left, left > 0 and 'bag full' or nil
end

function I.consume(S, player, itemId, num)
  local bag = I.bagOf(player)
  local left = num
  for _, id in ipairs(sortedIds(bag)) do
    local it = bag.items[id]
    if left <= 0 then break end
    if it.itemId == itemId and (it.posType == POS_BAG or it.posType == POS_QUICK_USE) then
      local n = math.min(it.number, left)
      it.number, left = it.number - n, left - n
      sendNum(S, player, it, true)
      if it.number == 0 then forget(bag, id) end
    end
  end
  return num - left
end

-- Takes n units of one bag stack out of the bag; returns a copy of the taken part with its state.
function I.take(S, player, instanceId, num)
  local bag = I.bagOf(player)
  local it = bag.items[instanceId]
  if not it or it.posType == POS_EQUIP then return nil end
  local n = math.min(it.number, math.max(1, num or it.number))
  it.number = it.number - n
  sendNum(S, player, it, true)
  local part = {itemId = it.itemId, number = n, duration = it.duration, maxDuration = it.maxDuration, gun = it.gun,
    bulletItemId = it.bulletItemId, bulletNum = it.bulletNum}
  if it.number == 0 then
    local wasGun = it.posType == POS_QUICK_GUN
    forget(bag, instanceId)
    if wasGun then I.syncWeapons(S, player) end
    if UE4.UKismetSystemLibrary.IsValid(player.pawn) and player.pawn.CurWeaponInsId == instanceId then
      pcall(function() player.pawn:ServerSetCurWeaponInsId_RPC(-1, 0) end)
    end
  end
  return part
end

function I.setCapacity(S, player, size)
  local bag = I.bagOf(player)
  bag.capacity = size
  local msg = SBagSizeChange:New()
  msg.size = size
  S.send(player.pc, msg)
end

function I.clear(S, player)
  local bag = I.bagOf(player)
  for _, id in ipairs(sortedIds(bag)) do
    local it = bag.items[id]
    if it.posType == POS_BAG then
      it.number = 0
      sendNum(S, player, it, true)
      forget(bag, id)
    end
  end
end

local function echo(S, player, cls, values)
  local msg = cls:New()
  for k, v in pairs(values) do msg[k] = v end
  S.send(player.pc, msg)
end

local function setSlot(bag, slots, posType, id, index)
  local it = bag.items[id]
  if not it then return false end
  local prev = slots[index]
  local oldIndex
  for i, sid in pairs(slots) do
    if sid == id then oldIndex = i end
  end
  if oldIndex then
    slots[oldIndex] = prev
  elseif prev and bag.items[prev] then
    bag.items[prev].posType = POS_BAG
  end
  slots[index] = id
  it.posType = posType
  return true
end

local function slotToBag(bag, slots, index)
  local id = slots[index]
  if not id then return false end
  slots[index] = nil
  if bag.items[id] then bag.items[id].posType = POS_BAG end
  return true
end

-- Quick-gun slot index N is the pawn's EPlayerHoldWeaponType N; the pawn's ServerSet*WeaponInfo spawns
-- the replicated weapon actor that the client's equip montage takes from WeaponsMap.
function I.syncWeapons(S, player)
  local bag, pawn = I.bagOf(player), player.pawn
  if not UE4.UKismetSystemLibrary.IsValid(pawn) then return end
  for index, setter in pairs(WEAPON_SETTERS) do
    local it = bag.quickGun[index] and bag.items[bag.quickGun[index]]
    local ok, err = pcall(pawn[setter], pawn, it and it.instanceId or 0, it and it.itemId or 0)
    if not ok then S.trace('SRV weapon slot ' .. index .. ' error ' .. tostring(err)) end
  end
  S.wear.syncArmor(S, player)
end

local function dropLocation(S, pawn)
  local loc = pawn:K2_GetActorLocation()
  local fwd = pawn:GetActorForwardVector()
  local x, y = loc.X + fwd.X * 100, loc.Y + fwd.Y * 100
  local hit = UE4.FHitResult()
  local ignore = UE4.TArray(UE4.AActor)
  ignore:Add(pawn)
  for _, g in pairs(I.ground) do
    if UE4.UKismetSystemLibrary.IsValid(g.actor) then ignore:Add(g.actor) end
  end
  UE4.UKismetSystemLibrary.LineTraceSingle(S.world(), UE4.FVector(x, y, loc.Z + 100), UE4.FVector(x, y, loc.Z - 1000),
    UE4.ETraceTypeQuery.TraceTypeQuery1, false, ignore, UE4.EDrawDebugTrace.None, hit, true)
  return UE4.FVector(x, y, hit.bBlockingHit and hit.ImpactPoint.Z or loc.Z - 90)
end

function I.durationOf(it)
  if (it.maxDuration or 0) > 0 then return it.duration or 0, it.maxDuration end
  local cfg = ItemCfg:Get(it.itemId)
  local full = cfg and cfg.duration or 0
  return full, full
end

function I.spawnGround(S, location, itemId, number, duration, maxDuration, createdAt)
  local t = UE4.FTransform()
  t.Translation, t.Scale3D = location, UE4.FVector(1, 1, 1)
  local actor = S.world():SpawnActor(UE4.UClass.Load(I.GROUND_ITEM), t, UE4.ESpawnActorCollisionHandlingMethod.AlwaysSpawn)
  I.nextGroundId = I.nextGroundId + 1
  local id = I.nextGroundId
  duration, maxDuration = I.durationOf({itemId = itemId, duration = duration, maxDuration = maxDuration})
  local data = actor.ItemData
  data.ItemId, data.Number, data.InstanceId = itemId, number, id
  data.Duration, data.MaxDuration = duration or 0, maxDuration or 0
  actor.ItemData, actor.InstanceId = data, id
  I.ground[id] = {actor = actor, itemId = itemId, number = number, duration = duration, maxDuration = maxDuration,
                  createdAt = createdAt or os.time()}
  return id
end

function I.pick(S, player, groundId, number)
  local g = I.ground[groundId]
  if not g then return 'no ground item ' .. tostring(groundId) end
  if not UE4.UKismetSystemLibrary.IsValid(g.actor) then
    I.ground[groundId] = nil
    return 'ground item gone'
  end
  local d = UE4.UKismetMathLibrary.Vector_Distance(g.actor:K2_GetActorLocation(), player.pawn:K2_GetActorLocation())
  if d > I.PICK_DISTANCE then return string.format('too far %.0f', d) end
  local want = math.min(math.max(1, number or g.number), g.number)
  local added = I.add(S, player, g.itemId, want, g)
  g.number = g.number - added
  if g.number <= 0 then
    g.actor:K2_DestroyActor()
    I.ground[groundId] = nil
  elseif added > 0 then
    local data = g.actor.ItemData
    data.Number = g.number
    g.actor.ItemData = data
  end
  return 'picked ' .. added .. ' of ' .. g.itemId .. ', left ' .. math.max(0, g.number)
end

-- Death loot: BP_ItemBox (StaticMesh SM_Props_Death_box_01) with a replicated Items array of
-- {ItemId, InstanceId, Number}; the client lists it in «Добыча» and takes items with CPickItemFromBox.
I.ITEM_BOX = '/Game/Blueprints/GroundItem/BP_ItemBox.BP_ItemBox_C'
I.boxes = {}

local function refreshBox(box)
  local ids = {}
  for id in pairs(box.items) do ids[#ids + 1] = id end
  table.sort(ids)
  box.actor.Items:Resize(#ids)
  for i, id in ipairs(ids) do
    local it, ref = box.items[id], box.actor.Items:GetRef(i)
    ref.ItemId, ref.InstanceId, ref.Number = it.itemId, id, it.number
    ref.Duration, ref.MaxDuration = I.durationOf(it)
  end
  return #ids
end

function I.dropBag(S, player, location)
  local bag = I.bagOf(player)
  local lost = {}
  for _, id in ipairs(sortedIds(bag)) do
    local it = bag.items[id]
    lost[#lost + 1] = toBagItem(it)
    it.number = 0
    sendNum(S, player, it, true)
    forget(bag, id)
  end
  I.syncWeapons(S, player)
  if #lost == 0 then return lost end
  local items = {}
  for _, b in ipairs(lost) do
    items[#items + 1] = {itemId = b.itemId, number = b.number, duration = b.duration, maxDuration = b.maxDuration}
  end
  I.spawnBox(S, location, items)
  return lost
end

function I.spawnBox(S, location, items, createdAt)
  local t = UE4.FTransform()
  t.Translation, t.Scale3D = location, UE4.FVector(1, 1, 1)
  local actor = S.world():SpawnActor(UE4.UClass.Load(I.ITEM_BOX), t, UE4.ESpawnActorCollisionHandlingMethod.AlwaysSpawn)
  local box = {actor = actor, items = {}, createdAt = createdAt or os.time()}
  for _, it in ipairs(items) do
    I.nextGroundId = I.nextGroundId + 1
    box.items[I.nextGroundId] = {itemId = it.itemId, number = it.number, duration = it.duration, maxDuration = it.maxDuration}
  end
  I.nextGroundId = I.nextGroundId + 1
  actor.InstanceId = I.nextGroundId
  I.boxes[actor.InstanceId] = box
  refreshBox(box)
  return box
end

-- Map cleanup: ground items and death boxes disappear DESPAWN_SECONDS after they were dropped.
I.DESPAWN_SECONDS = 1800
I.SWEEP_MS = 30000

function I.sweep(S)
  local now = os.time()
  local function expired(entry)
    entry.createdAt = entry.createdAt or now
    return now - entry.createdAt >= I.DESPAWN_SECONDS
  end
  local ground, boxes = 0, 0
  for id, g in pairs(I.ground) do
    if expired(g) or not UE4.UKismetSystemLibrary.IsValid(g.actor) then
      if UE4.UKismetSystemLibrary.IsValid(g.actor) then g.actor:K2_DestroyActor() end
      I.ground[id], ground = nil, ground + 1
    end
  end
  for id, box in pairs(I.boxes) do
    if expired(box) or not UE4.UKismetSystemLibrary.IsValid(box.actor) then
      if UE4.UKismetSystemLibrary.IsValid(box.actor) then box.actor:K2_DestroyActor() end
      I.boxes[id], boxes = nil, boxes + 1
    end
  end
  if ground + boxes > 0 then S.trace('SRV cleanup: ' .. ground .. ' ground items, ' .. boxes .. ' boxes removed') end
end

I.sweeper = I.sweeper or {}
function I.startTicks(S)
  Global.g_Ticker:RegisterTick(I.sweeper, function()
    local ok, err = pcall(I.sweep, S)
    if not ok then S.trace('SRV cleanup error ' .. tostring(err)) end
    return I.SWEEP_MS
  end, I.SWEEP_MS)
end

function I.pickFromBox(S, player, boxId, instanceId, number)
  local box = I.boxes[boxId]
  local it = box and box.items[instanceId]
  if not it then return 'no item ' .. tostring(instanceId) .. ' in box ' .. tostring(boxId) end
  local d = UE4.UKismetMathLibrary.Vector_Distance(box.actor:K2_GetActorLocation(), player.pawn:K2_GetActorLocation())
  if d > I.PICK_DISTANCE then return string.format('too far %.0f', d) end
  local added = I.add(S, player, it.itemId, math.min(math.max(1, number or it.number), it.number), it)
  it.number = it.number - added
  if it.number <= 0 then box.items[instanceId] = nil end
  if refreshBox(box) == 0 then
    box.actor:K2_DestroyActor()
    I.boxes[boxId] = nil
  end
  return 'picked ' .. added .. ' of ' .. it.itemId .. ' from box ' .. boxId
end

function I.install(S)
  local h = S.handlers
  function h.CSetQuickUseItem(player, msg)
    if player and setSlot(I.bagOf(player), I.bagOf(player).quickUse, POS_QUICK_USE, msg.instanceId, msg.index) then
      echo(S, player, SSetQuickUseItem, {instanceId = msg.instanceId, index = msg.index})
    end
  end
  function h.CPutQuickUseToBag(player, msg)
    if player and slotToBag(I.bagOf(player), I.bagOf(player).quickUse, msg.index) then
      echo(S, player, SPutQuickUseToBag, {index = msg.index})
    end
  end
  function h.CSetQuickGun(player, msg)
    if player and setSlot(I.bagOf(player), I.bagOf(player).quickGun, POS_QUICK_GUN, msg.instanceId, msg.index) then
      I.syncWeapons(S, player)
      echo(S, player, SSetQuickGun, {instanceId = msg.instanceId, index = msg.index})
    end
  end
  function h.CPutQuickGunToBag(player, msg)
    if player and slotToBag(I.bagOf(player), I.bagOf(player).quickGun, msg.index) then
      I.syncWeapons(S, player)
      echo(S, player, SPutQuickGunToBag, {index = msg.index})
    end
  end
  function h.CPutToHand(player, msg)
    if not player then return end
    local it = I.bagOf(player).items[msg.instanceId]
    local pawn = player.pawn
    if it and S.wear.isBroken(it) then
      pawn:ServerSetCurWeaponInsId_RPC(-1, 0)
      S.trace('SRV hand ' .. msg.instanceId .. ' refused: broken')
      return
    elseif it then
      pawn:ServerSetCurWeaponInsId_RPC(it.instanceId, it.itemId)
    else
      pawn:ServerSetCurWeaponInsId_RPC(-1, 0)
    end
    S.trace('SRV hand ' .. tostring(msg.instanceId) .. ' item=' .. tostring(it and it.itemId) .. ' cur=' .. tostring(pawn.CurGun))
  end
  function h.CAddGunBullet(player, msg)
    local bag = player and I.bagOf(player)
    local gun, ammo = bag and bag.items[msg.gunInstanceId], bag and bag.items[msg.bulletInstanceId]
    if not gun or not gun.gun or not ammo then return end
    local cfg = GunCfg:Get(gun.itemId)
    local fits = false
    for i = 1, cfg.bulletIds:size() do fits = fits or cfg.bulletIds:get(i) == ammo.itemId end
    if not fits then return end
    if (gun.bulletNum or 0) > 0 and gun.bulletItemId ~= ammo.itemId then
      I.add(S, player, gun.bulletItemId, gun.bulletNum)
      gun.bulletNum = 0
    end
    local n = math.min(msg.number or 0, ammo.number, cfg.bulletNum - (gun.bulletNum or 0))
    if n <= 0 then return end
    gun.bulletItemId, gun.bulletNum = ammo.itemId, (gun.bulletNum or 0) + n
    ammo.number = ammo.number - n
    echo(S, player, SAddGunBullet, {gunInstanceId = gun.instanceId, bulletItemId = ammo.itemId, number = gun.bulletNum})
    sendNum(S, player, ammo, true)
    if ammo.number == 0 then forget(bag, ammo.instanceId) end
  end
  function h.CPickItemFromBox(player, msg)
    if player then S.trace('SRV box pick: ' .. I.pickFromBox(S, player, msg.boxId, msg.instanceId, msg.number)) end
  end
  function h.CPickItem(player, msg)
    if player then S.trace('SRV pick ' .. tostring(msg.instanceId) .. ': ' .. I.pick(S, player, msg.instanceId, msg.number)) end
  end
  function h.CPutEquip(player, msg)
    local it = player and I.bagOf(player).items[msg.instanceId]
    local cfg = it and ItemCfg:Get(it.itemId)
    if not it or it.posType ~= POS_BAG or not ArmorCfg:Get(it.itemId) or S.wear.isBroken(it) then return end
    local old = S.wear.equipped(S, player, cfg.childType)
    if old then
      old.posType = POS_BAG
      echo(S, player, SRemoveEquip, {instanceId = old.instanceId})
    end
    it.posType = POS_EQUIP
    echo(S, player, SPutEquip, {instanceId = msg.instanceId})
    S.wear.syncArmor(S, player)
  end
  function h.CRemoveEquip(player, msg)
    local it = player and I.bagOf(player).items[msg.instanceId]
    if it and it.posType == POS_EQUIP then
      it.posType = POS_BAG
      echo(S, player, SRemoveEquip, {instanceId = msg.instanceId})
      S.wear.syncArmor(S, player)
    end
  end
  function h.CDiscardItem(player, msg)
    local bag = player and I.bagOf(player)
    local it = bag and bag.items[msg.instanceId]
    if not it then return end
    local n = math.min(it.number, math.max(1, msg.number or 1))
    it.number = it.number - n
    sendNum(S, player, it, true)
    if it.number == 0 then
      forget(bag, it.instanceId)
      if it.gun or it.posType == POS_EQUIP then I.syncWeapons(S, player) end
    end
    local id = I.spawnGround(S, dropLocation(S, player.pawn), it.itemId, n, it.duration, it.maxDuration)
    S.trace('SRV drop ' .. it.itemId .. ' x' .. n .. ' as ground ' .. id)
  end
  function h.CPutTogether(player, msg)
    local bag = player and I.bagOf(player)
    local to, from = bag and bag.items[msg.toInstanceId], bag and bag.items[msg.fromInstanceId]
    if not to or not from or to.itemId ~= from.itemId then return end
    local cfg = ItemCfg:Get(to.itemId)
    local pile = cfg and (cfg.maxPileNum or 0) > 0 and cfg.maxPileNum or 1
    local n = math.min(msg.number or from.number, from.number, pile - to.number)
    if n <= 0 then return end
    to.number, from.number = to.number + n, from.number - n
    sendNum(S, player, to, true)
    sendNum(S, player, from, true)
    if from.number == 0 then forget(bag, from.instanceId) end
  end

  function S.gm.additem(player, itemId, num)
    itemId, num = tonumber(itemId), tonumber(num) or 1
    if not itemId or num < 1 then return 'usage: additem <itemId> [num]' end
    local added, err = I.add(S, player, math.tointeger(itemId), math.tointeger(num))
    return 'added ' .. added .. ' of ' .. itemId .. (err and (' (' .. err .. ')') or '')
  end
  function S.gm.setbagsize(player, size)
    size = math.tointeger(tonumber(size))
    if not size or size < 1 then return 'usage: setbagsize <n>' end
    I.setCapacity(S, player, size)
    return 'capacity ' .. size
  end
  function S.gm.dropall(player)
    I.clear(S, player)
    return 'bag cleared'
  end
end

return I
