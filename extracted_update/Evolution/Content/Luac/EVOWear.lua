-- Durability wear and worn armor for the replacement BS. Contract: docs/reverse-engineering/NETWORK.md, "Durability and armor".
local W = {}
local POS_BAG, POS_EQUIP = 0, 1
-- ItemCfg.childType of the armor slots; ArmorCfg.type is Hair 0 / UpCloth 2 / Pants 3, shown through these pawn properties.
W.ARMOR_HEAD, W.ARMOR_CHEST, W.ARMOR_LEGS = 69, 70, 71
W.SLOT_PROPERTY = {[69] = 'HairId', [70] = 'BodyId', [71] = 'LegId'}
-- The real reduction table lived on the server (ArmorCfg.armor and Consts_Bs.PLAYER_DEFAULT_*_ARMOR are ids into it).
-- Own choice: by tier (last digit of the item id: hide, iron, steel, riot).
W.REDUCTION = {0.15, 0.25, 0.35, 0.5}

function W.isBroken(it)
  local cfg = ItemCfg:Get(it.itemId)
  return cfg ~= nil and (cfg.duration or 0) > 0 and (it.duration or 0) <= 0
end

function W.sendDuration(S, player, it)
  if not player.pc or not UE4.UKismetSystemLibrary.IsValid(player.pc) then return end
  local msg = SItemDurationChanged:New()
  msg.instanceId, msg.duration, msg.maxDuration = it.instanceId, it.duration, it.maxDuration
  S.send(player.pc, msg)
end

local function putAway(S, player, it)
  local pawn = player.pawn
  if UE4.UKismetSystemLibrary.IsValid(pawn) and pawn.CurWeaponInsId == it.instanceId then
    pawn:ServerSetCurWeaponInsId_RPC(-1, 0)
  end
end

function W.unequip(S, player, it)
  it.posType = POS_BAG
  local msg = SRemoveEquip:New()
  msg.instanceId = it.instanceId
  if player.pc and UE4.UKismetSystemLibrary.IsValid(player.pc) then S.send(player.pc, msg) end
  W.syncArmor(S, player)
end

function W.wear(S, player, it, amount)
  local cfg = it and ItemCfg:Get(it.itemId)
  if not cfg or (cfg.duration or 0) <= 0 or amount <= 0 or (it.duration or 0) <= 0 then return end
  it.duration = math.max(0, it.duration - amount)
  W.sendDuration(S, player, it)
  if it.duration > 0 then return end
  S.trace('SRV broken ' .. it.itemId .. ' #' .. it.instanceId .. ' of ' .. player.roleId)
  if it.posType == POS_EQUIP then W.unequip(S, player, it) else putAway(S, player, it) end
end

function W.equipped(S, player, childType)
  for _, it in pairs(S.inventory.bagOf(player).items) do
    if it.posType == POS_EQUIP then
      local cfg = ItemCfg:Get(it.itemId)
      if cfg and cfg.childType == childType then return it end
    end
  end
end

function W.syncArmor(S, player)
  local pawn = player.pawn
  if not UE4.UKismetSystemLibrary.IsValid(pawn) or not player.look then return end
  for childType, prop in pairs(W.SLOT_PROPERTY) do
    local it = W.equipped(S, player, childType)
    local id = it and ArmorCfg:Get(it.itemId) and it.itemId or player.look[prop]
    if pawn[prop] ~= id then pawn[prop] = id end
  end
end

function W.partOf(bone)
  bone = tostring(bone or ''):lower()
  if bone:find('head') or bone:find('neck') then return W.ARMOR_HEAD end
  if bone:find('thigh') or bone:find('calf') or bone:find('foot') or bone:find('ball') or bone:find('leg') then return W.ARMOR_LEGS end
  return W.ARMOR_CHEST
end

-- Incoming damage after the armor on the hit part; that armor wears by the damage it took.
function W.absorb(S, target, damage, bone)
  local it = W.equipped(S, target, W.partOf(bone))
  if not it or (it.duration or 0) <= 0 then return damage end
  local reduction = W.REDUCTION[it.itemId % 10 + 1] or 0
  local left = math.max(1, math.floor(damage * (1 - reduction) + 0.5))
  S.trace(string.format('SRV armor %d on %d: %d -> %d (dur %d)', it.itemId, target.roleId, damage, left, it.duration))
  W.wear(S, target, it, damage)
  return left
end

-- SSelfDie.dropDurationEquips: worn armor loses ArmorCfg.reduceDurationWhenDie, comes off and drops with the bag.
function W.onDeath(S, player)
  local hit = {}
  for _, it in pairs(S.inventory.bagOf(player).items) do
    local cfg = it.posType == POS_EQUIP and ArmorCfg:Get(it.itemId)
    if cfg then
      it.duration = math.max(0, (it.duration or 0) - (cfg.reduceDurationWhenDie or 0))
      hit[#hit + 1] = it
    end
  end
  for _, it in ipairs(hit) do
    W.sendDuration(S, player, it)
    W.unequip(S, player, it)
  end
  return hit
end

function W.install(S)
  function S.gm.setdur(player, value)
    value = math.tointeger(tonumber(value))
    if not value or value < 0 then return 'usage: setdur <n> (held item and worn armor)' end
    local n = 0
    for _, it in pairs(S.inventory.bagOf(player).items) do
      if it.posType == POS_EQUIP or it.instanceId == player.pawn.CurWeaponInsId then
        if value == 0 then
          W.wear(S, player, it, it.duration or 0)
        else
          it.duration = math.min(value, it.maxDuration or value)
          W.sendDuration(S, player, it)
        end
        n = n + 1
      end
    end
    return 'durability ' .. value .. ' on ' .. n .. ' items'
  end
end

return W
