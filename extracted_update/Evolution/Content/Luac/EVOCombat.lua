-- Firing and hits for the replacement BS. Contract: docs/reverse-engineering/NETWORK.md, "Firing".
local C = {}
C.HEADSHOT_MULTIPLIER = 2

local function first(list)
  if type(list) ~= 'table' then return nil end
  if list.get then return list:size() > 0 and list:get(1) or nil end
  return list[1]
end

function C.heldGun(S, player)
  local weapon = player.pawn.CurGun
  if not UE4.UKismetSystemLibrary.IsValid(weapon) then return nil end
  return weapon, S.inventory.bagOf(player).items[weapon.GunInstanceId]
end

function C.playerByInstance(S, instanceId)
  for _, p in pairs(S.players) do
    if p.instanceId == instanceId then return p end
  end
end

-- The client measures the landing itself (ThirdPersonCharacter:On_Land, Consts_Bs.FallDamageFactor_*) and calls
-- ServerLandDamage; the shipped handler passes it to the role player of the missing server BattleMap.
C.HIT_HIGH_AIR = 5
C.FALL_DAMAGE_CAP = 1000
C.landHooked = {}
C.PAWN_MODULES = {'Player.ThirdPersonCharacter', 'Share.Player.ThirdPersonCharacter'}

function C.fall(S, player, damage)
  local pawn = player.pawn
  if player.offline or not player.loggedIn or pawn.bDead or S.isGod(player) then return end
  if damage ~= damage then return end
  damage = math.floor(math.min(damage, C.FALL_DAMAGE_CAP))
  if damage <= 0 then return end
  pawn.Hp = math.max(0, pawn.Hp - damage)
  local hit = SSelfOnHit:New()
  hit.dir, hit.showDir, hit.hitType, hit.damage = Vector:New(), false, C.HIT_HIGH_AIR, damage
  S.send(player.pc, hit)
  S.trace('SRV fall ' .. player.roleId .. ' for ' .. damage .. ' hp=' .. pawn.Hp)
  if pawn.Hp <= 0 then C.die(S, player, {hitType = C.HIT_HIGH_AIR, itemId = 0}) end
end

local function onLand(self, damage)
  local S = C.S
  local ok, err = pcall(function()
    local player = S.playerForSid(self.RoleID)
    if player then C.fall(S, player, tonumber(damage) or 0) end
  end)
  if not ok then S.trace('SRV fall error ' .. tostring(err)) end
end

function C.hookLanding(module)
  if type(module) ~= 'table' or C.landHooked[module] or not rawget(module, 'ServerLandDamage_RPC') then return end
  C.landHooked[module] = true
  rawset(module, 'ServerLandDamage_RPC', onLand)
  C.S.trace('SRV landing damage hooked')
end

-- UnLua copies a looked-up function into the instance table, so a pawn that landed before the hook keeps the old one.
local function hookPawn(pawn)
  C.hookLanding(getmetatable(pawn))
  local cached = rawget(pawn, 'ServerLandDamage_RPC')
  if cached ~= nil and cached ~= onLand then rawset(pawn, 'ServerLandDamage_RPC', onLand) end
end

function C.install(S)
  C.S = S
  for _, name in ipairs(C.PAWN_MODULES) do C.hookLanding(package.loaded[name]) end
  local h = S.handlers
  -- The original server's shot check lived in the missing server Lua; the ammo is checked in CShoot.
  if not rawget(BattleMgr, 'PlayerShoot') then
    function BattleMgr.PlayerShoot() return 1 end
  end

  function h.CShoot(player, msg)
    if not player then return end
    local weapon, gun = C.heldGun(S, player)
    if not gun then
      S.trace('SRV shoot rejected: no gun in hand')
      return
    end
    if (gun.bulletNum or 0) <= 0 then
      S.trace('SRV shoot rejected: empty ' .. gun.instanceId)
      return
    end
    if S.wear.isBroken(gun) then
      S.trace('SRV shoot rejected: broken ' .. gun.instanceId)
      return
    end
    local cfg = GunCfg:Get(gun.itemId)
    gun.bulletNum = gun.bulletNum - 1
    S.wear.wear(S, player, gun, cfg.shootReduceDuration or 0)
    local ok, err = pcall(weapon.ServerFire, weapon, msg.startPos, first(msg.directions), msg.seqId, msg.first)
    if not ok then S.trace('SRV shoot ServerFire error ' .. tostring(err)) end
  end

  function h.CReportBulletHit(player, msg)
    if not player then return end
    local _, gun = C.heldGun(S, player)
    local obj = S.resources.objects[msg.instanceId]
    if obj and obj.type == 'gas' and gun then
      S.resources.hitGas(S, player, obj, gun.itemId, GunCfg:Get(gun.itemId).damage)
      return
    end
    if obj and obj.type == 'panel' and gun then
      S.resources.hitPanel(S, player, obj)
      return
    end
    if obj and obj.type == 'npc' and gun then
      if UE4.UKismetSystemLibrary.IsValid(obj.actor) then
        local head = tostring(msg.boneName or ''):lower():find('head') ~= nil
        S.npc.hit(S, player, obj, math.floor(GunCfg:Get(gun.itemId).damage * (head and C.HEADSHOT_MULTIPLIER or 1)), gun.itemId)
      end
      return
    end
    local target = C.playerByInstance(S, msg.instanceId)
    if not gun or not target or target == player then
      S.trace('SRV hit ' .. tostring(msg.instanceId) .. ' bone=' .. tostring(msg.boneName) .. ' (no damage)')
      return
    end
    local head = tostring(msg.boneName or ''):find('head') ~= nil
    local damage = math.floor(GunCfg:Get(gun.itemId).damage * (head and C.HEADSHOT_MULTIPLIER or 1))
    C.damagePlayer(S, player, target, damage, gun.itemId, head, msg.boneName, msg.hitPos)
  end

  function h.CGiveUpLife(player)
    if player and player.pawn.bSecondHp and not player.pawn.bDead then
      C.die(S, player, player.knockCause or {hitType = C.HIT_KILL_SELF, itemId = 0})
    end
  end

  -- Settings "unstuck" button. A knocked player keeps the knocker's credit, as with CGiveUpLife.
  function h.CKillSelf(player)
    if not player or player.offline or not UE4.UKismetSystemLibrary.IsValid(player.pawn) or player.pawn.bDead then return end
    S.trace('SRV kill self ' .. player.roleId)
    local cause = player.pawn.bSecondHp and player.knockCause or {hitType = C.HIT_KILL_SELF, itemId = 0}
    C.die(S, player, cause)
  end

  function h.CRebirth(player, msg)
    if player and player.pawn.bDead then C.rebirth(S, player, msg.type or 0, msg.id or 0) end
  end
end

function C.startTicks(S)
  Global.g_Ticker:RegisterTick(C, function()
    local ok, err = pcall(C.bleed, S)
    if not ok then S.trace('SRV bleed error ' .. tostring(err)) end
    return 1000
  end, 1000)
end

function C.damagePlayer(S, attacker, target, damage, itemId, head, bone, hitPos, how)
  local pawn = target.pawn
  if pawn.bDead or S.isGod(target) then return end
  if attacker ~= target and not S.troop.allowsDamage(attacker, target) then return end
  damage = S.wear.absorb(S, target, damage, bone)
  pawn.Hp = math.max(0, pawn.Hp - damage)
  local num = SShowDamageNumber:New()
  num.instanceId, num.itemId, num.damage, num.type = target.instanceId, itemId, damage, 1
  num.cfgId, num.isHeadShot, num.position = 0, head, hitPos
  S.send(attacker.pc, num)
  local hit = SSelfOnHit:New()
  hit.dir, hit.showDir, hit.hitType, hit.damage = hitPos, false, how and how.hitType or C.HIT_ITEM, damage
  S.send(target.pc, hit)
  S.trace('SRV hit ' .. target.roleId .. ' for ' .. damage .. (head and ' (head)' or '') .. ' hp=' .. pawn.Hp)
  if pawn.Hp <= 0 then
    local cause = {killer = attacker, hitType = C.HIT_ITEM, itemId = itemId, bone = bone}
    if how then
      cause.hitType, cause.itemId, cause.feedHitType = how.hitType, how.itemId, how.feedHitType
      cause.killer = how.killer or attacker
    end
    if pawn.bSecondHp then C.die(S, target, cause) else C.knock(S, target, cause) end
  end
end

-- BattleHitType: ITEM 2 (weapon), KillSelf 3. SKillPlayer.msgType: Die 1, Down 2.
C.HIT_ITEM, C.HIT_KILL_SELF = 2, 3
C.KILL_DIE, C.KILL_DOWN = 1, 2

local function killInfo(player)
  local info = KillPlayerInfo:New()
  if player then
    local ps = player.pc and UE4.UKismetSystemLibrary.IsValid(player.pc) and player.pc.PlayerState
    info.roleId, info.name = player.roleId, ps and ps:GetPlayerName() or player.name or tostring(player.roleId)
    info.level = C.levelOf and C.levelOf(player) or 1
  end
  info.headId, info.frameId, info.clanName = 0, 0, ''
  return info
end

local function vector(v)
  local out = Vector:New()
  out.x, out.y, out.z = v.X, v.Y, v.Z
  return out
end

function C.killFeed(S, victim, cause, msgType)
  local msg = SKillPlayer:New()
  msg.msgType, msg.killerPlayerInfo, msg.diePlayerInfo = msgType, killInfo(cause.killer), killInfo(victim)
  msg.hitType, msg.itemId, msg.killInRow, msg.assistRoleIds, msg.boneName = cause.feedHitType or cause.hitType, cause.itemId or 0, 1, {}, cause.bone or ''
  for _, p in pairs(S.loggedInPlayers()) do S.send(p.pc, msg) end
end

-- Knocked players get a second HP bar that bleeds out (Share AI_Player:Die / AutoReduceHp use the same scheme).
function C.knock(S, player, cause)
  local pawn = player.pawn
  pawn:SetSecondHp_Server(true)
  pawn.Hp = pawn.MaxHp
  player.knockCause = cause
  C.killFeed(S, player, cause, C.KILL_DOWN)
  S.trace('SRV knocked ' .. player.roleId .. ' by ' .. tostring(cause.killer and cause.killer.roleId))
end

function C.bleed(S)
  if C.bleedRate == nil then C.bleedRate = Consts_Bs.OnGroundDropHpSpeed or 1 end
  local rate = C.bleedRate
  for _, p in pairs(S.players) do
    if UE4.UKismetSystemLibrary.IsValid(p.pawn) then pcall(hookPawn, p.pawn) end
  end
  for _, p in pairs(S.players) do
    local pawn = p.pawn
    if p.loggedIn and UE4.UKismetSystemLibrary.IsValid(pawn) and pawn.bSecondHp and not pawn.bDead and not S.isGod(p) then
      pawn.Hp = math.max(0, pawn.Hp - rate)
      if pawn.Hp <= 0 then C.die(S, p, p.knockCause or {hitType = C.HIT_KILL_SELF, itemId = 0}) end
    end
  end
end

-- Rebirth types (CRebirth.type): LastDiePos 0, RebirthPos (bed) 1, Base 2, Random 3.
C.REBIRTH_NEARBY, C.REBIRTH_BED, C.REBIRTH_BASE, C.REBIRTH_RANDOM = 0, 1, 2, 3
-- The radius of the "near the last death" circle is drawn by the client widget; the world radius is a guess.
C.NEARBY_RADIUS = 20000
-- A visibility trace passes through the sea and hits the seabed (-140..-270 m); land sits above this.
C.MIN_LAND_Z = 1000
C.MAP_HALF = 420000
C.STAND_DELAY = 0.5

local function nearbyCooldown(player)
  return math.max(0, (player.nearbyReadyAt or 0) - os.time())
end

-- A hidden actor whose root has collision disabled is not net-relevant to other clients (AActor::IsNetRelevantFor),
-- so bHidden would never reach them. Keep the host capsule's collision on but ignoring everything.
function C.setGhost(player, ghost)
  local capsule = player.pawn.CapsuleComponent
  if ghost then
    player.collisionProfile = player.collisionProfile or capsule:GetCollisionProfileName()
    capsule:SetCollisionResponseToAllChannels(UE4.ECollisionResponse.ECR_Ignore)
  elseif player.collisionProfile then
    capsule:SetCollisionProfileName(player.collisionProfile)
  end
end

-- The floor under the body, not the first hit from the sky: inside a building that is the roof.
function C.floorBelow(S, pawn, at)
  local hit = UE4.FHitResult()
  local ignore = UE4.TArray(UE4.AActor)
  ignore:Add(pawn)
  UE4.UKismetSystemLibrary.LineTraceSingle(S.world(), UE4.FVector(at.X, at.Y, at.Z + 50), UE4.FVector(at.X, at.Y, at.Z - 3000),
    UE4.ETraceTypeQuery.TraceTypeQuery1, false, ignore, UE4.EDrawDebugTrace.None, hit, true)
  return UE4.FVector(at.X, at.Y, hit.bBlockingHit and hit.ImpactPoint.Z or (at.Z - 90))
end

function C.die(S, player, cause)
  local pawn = player.pawn
  pawn.Hp, pawn.bDead = 0, true
  C.setGhost(player, true)
  player.diedAt = pawn:K2_GetActorLocation()
  C.killFeed(S, player, cause, C.KILL_DIE)
  local worn = {}
  for _, it in ipairs(S.wear.onDeath(S, player)) do worn[#worn + 1] = S.inventory.toBagItem(it) end
  local lost = S.inventory.dropBag(S, player, C.floorBelow(S, pawn, player.diedAt))
  local msg = SSelfDie:New()
  local bagInfo = BagInfo:New()
  bagInfo.bagItems, bagInfo.gunInfos, bagInfo.waterBottleInfos = lost, {}, {}
  local equips = BagInfo:New()
  equips.bagItems, equips.gunInfos, equips.waterBottleInfos = worn, {}, {}
  msg.bagInfo, msg.dropDurationEquips = bagInfo, equips
  msg.pos, msg.hitType, msg.itemId = vector(player.diedAt), cause.hitType, cause.itemId or 0
  msg.killerRoleId = cause.killer and cause.killer.roleId or 0
  msg.killerRoleIconId = 0
  msg.killerName = cause.killer and killInfo(cause.killer).name or ''
  msg.LastDiePosCDTime, msg.BaseCDTime, msg.RandomCDTime = nearbyCooldown(player), C.baseCooldown and C.baseCooldown(player) or 0, 0
  msg.isNow, msg.clanName, msg.isTipNewHand = true, '', false
  player.lastDeath = msg
  if player.offline then
    -- Killed while asleep: the owner gets this death window when they come back (S.finishLogin).
    msg.isNow = false
    player.pendingDeath = msg
  else
    S.send(player.pc, msg)
  end
  local hide = function()
    if UE4.UKismetSystemLibrary.IsValid(pawn) and pawn.bDead then pawn:SetActorHiddenInGame(true) end
  end
  local delay = Consts_Bs.HideDeadPlayTime or 0
  if delay > 0 then Utils.Delay({}, delay, hide) else hide() end
  S.trace('SRV died ' .. player.roleId .. ' by ' .. tostring(cause.killer and cause.killer.roleId))
end

-- Back after dying while away: a fresh body that stays dead and hidden, and the stored death window, so
-- the usual rebirth choice follows.
-- The client's IsDead() is "knocked and out of HP" (bSecondHp and Hp <= 0), so a returning dead player's
-- body is put straight into that state, hidden and without the sleep/wake states.
function C.keepDead(player)
  local pawn = player.pawn
  pawn:SetActorHiddenInGame(true)
  C.setGhost(player, true)
  pawn:GetCharacterMovement():SetMovementMode(UE4.EMovementMode.MOVE_None)
  if player.diedAt then pawn:K2_SetActorLocation(player.diedAt, false, UE4.FHitResult(), true) end
  pawn.bSecondHp, pawn.Hp, pawn.bDead, pawn.bOffline = true, 0, true, false
end

function C.showDeathAfterReturn(S, player)
  local pawn = player.pawn
  if not UE4.UKismetSystemLibrary.IsValid(pawn) then return end
  C.keepDead(player)
  player.diedAt = player.diedAt or pawn:K2_GetActorLocation()
  local msg = player.pendingDeath
  msg.isNow = true
  msg.LastDiePosCDTime = nearbyCooldown(player)
  S.send(player.pc, msg)
  player.pendingDeath, player.lastDeath = nil, msg
  S.trace('SRV role ' .. player.roleId .. ' told it died while away')
end

local function landAt(S, x, y)
  local z = S.groundZ(x, y)
  if z and z > C.MIN_LAND_Z then return UE4.FVector(x, y, z + 120) end
end

-- Rebirth points stay out of locations and off roofs: bare landscape outside the location mask.
C.EDGE_STEP = 2000
C.EDGE_MAX = 60000

local function rebirthAt(S, x, y)
  local R = S.resources
  if R and (R.inLocation(x, y) or not R.onLandscape(S, x, y)) then return nil end
  return landAt(S, x, y)
end

-- Died inside a location: the nearest valid point found ring by ring, i.e. just past its edge.
local function nearestOutside(S, cx, cy)
  for r = C.EDGE_STEP, C.EDGE_MAX, C.EDGE_STEP do
    local a0 = math.random() * 2 * math.pi
    for k = 0, 11 do
      local a = a0 + k * math.pi / 6
      local p = rebirthAt(S, cx + r * math.cos(a), cy + r * math.sin(a))
      if p then return p end
    end
  end
end

function C.randomLand(S, cx, cy, radius)
  if cx and S.resources and S.resources.inLocation(cx, cy) then
    local p = nearestOutside(S, cx, cy)
    if p then return p end
  end
  for _ = 1, 40 do
    local x, y
    if cx then
      local a, r = math.random() * 2 * math.pi, radius * math.sqrt(math.random())
      x, y = cx + r * math.cos(a), cy + r * math.sin(a)
    else
      x, y = math.random(-C.MAP_HALF, C.MAP_HALF), math.random(-C.MAP_HALF, C.MAP_HALF)
    end
    local p = rebirthAt(S, x, y)
    if p then return p end
  end
  if cx then return nearestOutside(S, cx, cy) end
end

function C.rebirth(S, player, rebirthType, id)
  local lastDeath = player.lastDeath
  player.lastDeath = nil
  local pawn = player.pawn
  local target, coolTime
  if rebirthType == C.REBIRTH_NEARBY and player.diedAt then
    if nearbyCooldown(player) > 0 then
      S.trace('SRV rebirth ' .. player.roleId .. ' nearby on cooldown ' .. nearbyCooldown(player))
      return
    end
    local at = player.diedAt
    target = C.randomLand(S, at.X, at.Y, C.NEARBY_RADIUS) or UE4.FVector(at.X, at.Y, at.Z + 120)
    player.nearbyReadyAt = os.time() + (Consts_Bs.NEARBY_REBIRTH_CDTIME or 600)
    coolTime = nearbyCooldown(player)
  elseif (rebirthType == C.REBIRTH_BASE or rebirthType == C.REBIRTH_BED) and C.rebirthPoint then
    local stringId, why
    target, coolTime, stringId, why = C.rebirthPoint(S, player, rebirthType, id)
    if not target then
      player.lastDeath = lastDeath
      if stringId then S.building.alert(S, player, stringId) end
      S.trace('SRV rebirth ' .. player.roleId .. ' type=' .. rebirthType .. ' refused: ' .. tostring(why))
      return
    end
  else
    rebirthType = C.REBIRTH_RANDOM
    target = C.randomLand(S) or landAt(S, S.SPAWN.x, S.SPAWN.y) or UE4.FVector(S.SPAWN.x, S.SPAWN.y, 0)
    coolTime = Consts_Bs.RANDOM_REBIRTH_CDTIME or 0
  end
  pawn.bOffline = true
  pawn:SetSecondHp_Server(false)
  pawn.Hp, pawn.bDead = pawn.MaxHp, false
  C.setGhost(player, false)
  pawn:SetActorHiddenInGame(false)
  pawn.Hunger, pawn.Thirsty, pawn.Strength = Consts_Bs.MAX_HUNGER, Consts_Bs.MAX_THIRSTY, Consts_Bs.MAX_STRENGTH or 100
  pawn:GetCharacterMovement():SetMovementMode(UE4.EMovementMode.MOVE_Falling)
  pawn:K2_TeleportTo(target, pawn:K2_GetActorRotation())
  player.pc:ClientSetLocation(target, player.pc:GetControlRotation())
  player.knockCause = nil
  local msg = SRebirth:New()
  msg.type, msg.id, msg.coolTime = rebirthType, id, coolTime
  S.send(player.pc, msg)
  Utils.Delay({}, C.STAND_DELAY, function()
    if UE4.UKismetSystemLibrary.IsValid(pawn) then pawn:ServerSetOffline(false) end
  end)
  S.trace(string.format('SRV rebirth %d type=%d at %.0f,%.0f,%.0f cd=%d', player.roleId, rebirthType, target.X, target.Y, target.Z, coolTime))
end

return C
