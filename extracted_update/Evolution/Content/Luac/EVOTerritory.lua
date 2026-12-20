-- Territories (BP_BaseCenter + Ember Chest), team building rights and raid damage for the replacement BS.
-- Contract: docs/reverse-engineering/NETWORK.md, "Territory, rights and raids".
local T = {bases = {}, actors = {}, nextId = 0, auth = {}}
T.CENTER_CLASS = '/Game/Blueprints/Base/BP_BaseCenter.BP_BaseCenter_C'
T.CHEST = 5014
T.MAX_TEMP = 5
T.TICK_MS = 10000
T.STR = {territory = 1738, near = 6, count = 7, outside = 11, noRight = 819, tempForbidden = 739, limit = 1350, noAccess = 268,
  attacked = 1058, material = 8, expired = 926, workbench = 1389}
T.LIMIT_BASE, T.LIMIT_ROLE, T.LIMIT_TEMP = 0, 1, 2
T.BUILDING_DAMAGE = {[2900] = 150, [2911] = 150, [2901] = 400, [2910] = 400, [2409] = 400}
T.LIVING_DAMAGE = {[2800] = 150, [2900] = 150, [2911] = 150, [2901] = 400, [2910] = 400, [2409] = 400}
T.FEED_ITEM = {[2911] = 2900, [2910] = 2901, [2409] = 2315}
T.SPLASH_SHARE = 0.5
T.ROCKET_SPLASH_MIN = 0.5
T.LIVING_EDGE = 0.3
T.ROCKET_GUN = 2315
T.ROCKET_AMMO = 2409
T.ROCKET_RANGE = 30000
T.REEQUIP_SECONDS = 1.2
T.KINDS = {build = 'build', door = 'door', box = 'box', sell = 'sell'}

local S, B

local function valid(a) return a and UE4.UKismetSystemLibrary.IsValid(a) end
local function now() return os.time() end

local function constant(name, default)
  local ok, v = pcall(function() return Consts_Bs[name] end)
  return ok and tonumber(v) or default
end

function T.radiusOf(base) return base.temp and T.TEMP_RADIUS or T.RADIUS end

local function dist2(base, x, y) return (base.x - x) ^ 2 + (base.y - y) ^ 2 end

function T.baseAt(x, y)
  local best, bestD
  for _, base in pairs(T.bases) do
    local d = dist2(base, x, y)
    if d < T.radiusOf(base) ^ 2 and (not bestD or d < bestD) then best, bestD = base, d end
  end
  return best
end

local function basesOf(roleId)
  local main, temps = nil, {}
  for _, base in pairs(T.bases) do
    if base.owner == roleId then
      if base.temp then temps[#temps + 1] = base else main = base end
    end
  end
  return main, temps
end

local function leftTime(base)
  if not base.temp then return 0 end
  return math.max(0, T.TEMP_SECONDS - (now() - base.createdAt))
end

-- Rights: auth[ownerId][memberId] = {build, door, box, sell}; they count only while both are in one troop.
function T.can(roleId, ownerId, kind)
  if not ownerId or ownerId == 0 or roleId == ownerId then return true end
  if not S.troop.sameTeam(roleId, ownerId) then return false end
  local granted = T.auth[ownerId] and T.auth[ownerId][roleId]
  return granted ~= nil and granted[kind] == true
end

function T.canUse(player, rec, kind)
  if not player or not rec then return false end
  if S.isGm(player) and (S.isGod(player) or player.gmFreeBuild) then return true end
  return T.can(player.roleId, rec.owner, kind or 'build')
end

local function sendTo(roleId, msg)
  local p = S.troop.online(roleId)
  if p then S.send(p.pc, msg) end
end

local function alert(player, stringId, args)
  local msg = SAlert:New()
  local s = StringIdAndArgs:New()
  s.stringId, s.args = stringId, args or {}
  msg.stringIdAndArgs = s
  S.send(player.pc, msg)
end

function T.sendHaveAuthority(roleId)
  local msg = SDsHaveAuthority:New()
  local lists = {build = {}, door = {}, box = {}, sell = {}}
  for ownerId, members in pairs(T.auth) do
    local g = members[roleId]
    if g and S.troop.sameTeam(roleId, ownerId) then
      for kind, list in pairs(lists) do
        if g[kind] then list[#list + 1] = ownerId end
      end
    end
  end
  msg.buildRoleIds, msg.doorRoleIds, msg.boxRoleIds, msg.sellRoleIds = lists.build, lists.door, lists.box, lists.sell
  sendTo(roleId, msg)
end

function T.sendGetAuthority(ownerId)
  local msg = SGetDsAuthority:New()
  local lists = {build = {}, door = {}, box = {}, sell = {}}
  for memberId, g in pairs(T.auth[ownerId] or {}) do
    if S.troop.sameTeam(ownerId, memberId) then
      for kind, list in pairs(lists) do
        if g[kind] then list[#list + 1] = memberId end
      end
    end
  end
  msg.buildAuthorities, msg.doorAuthorities, msg.boxAuthorities, msg.sellAuthorities = lists.build, lists.door, lists.box, lists.sell
  sendTo(ownerId, msg)
end

local function plain(map)
  if type(map) ~= 'table' then return {} end
  if rawget(map, '_data') then return map._data end
  return map
end

function T.changeAuthority(player, auths)
  local ownerId = player.roleId
  local changed = {}
  T.auth[ownerId] = T.auth[ownerId] or {}
  for memberId, info in pairs(plain(auths)) do
    memberId = math.tointeger(memberId) or memberId
    if memberId ~= ownerId and S.troop.sameTeam(ownerId, memberId) then
      local g = {build = info.buildEnabled == true, door = info.doorEnabled == true,
        box = info.boxEnabled == true, sell = info.sellEnabled == true}
      T.auth[ownerId][memberId] = (g.build or g.door or g.box or g.sell) and g or nil
      changed[#changed + 1] = memberId .. ':' .. (g.build and 'B' or '-') .. (g.door and 'D' or '-') .. (g.box and 'X' or '-') .. (g.sell and 'S' or '-')
      T.sendHaveAuthority(memberId)
    end
  end
  T.sendGetAuthority(ownerId)
  S.persist.save(S, 'authority')
  return 'rights ' .. table.concat(changed, ' ')
end

-- Rights act only while both players are in one troop (T.can); leaving or being kicked stops them at once,
-- and they come back if the player rejoins the same troop. The clients are told the new lists.
function T.dropRights(roleId, others)
  T.sendHaveAuthority(roleId)
  for _, other in ipairs(others or {}) do T.sendHaveAuthority(other) end
  return true
end

local function centerInfo(base)
  local c = RoleBaseCenter:New()
  c.roleId, c.centerId, c.name = base.owner, base.id, base.name or ''
  c.giveUpLeftTime = base.giveUpAt and math.max(0, base.giveUpAt - now()) or 0
  local v = Vector:New()
  v.x, v.y, v.z = base.x, base.y, base.z
  c.pos, c.isTemp, c.baseLeftTime = v, base.temp == true, leftTime(base)
  return c
end

function T.sendCenters(roleId)
  local msg = SRoleBaseCenters:New()
  local list = {}
  for _, base in pairs(T.bases) do
    if base.owner == roleId then list[#list + 1] = centerInfo(base) end
  end
  table.sort(list, function(a, b) return a.centerId < b.centerId end)
  msg.centers = list
  sendTo(roleId, msg)
end

function T.spawnCenter(base)
  local t = UE4.FTransform()
  t.Translation, t.Scale3D = UE4.FVector(base.x, base.y, base.z), UE4.FVector(1, 1, 1)
  local actor = UE4.UGameplayStatics.BeginDeferredActorSpawnFromClass(S.world(), UE4.UClass.Load(T.CENTER_CLASS), t,
    UE4.ESpawnActorCollisionHandlingMethod.AlwaysSpawn, nil)
  actor.BaseId, actor.RoleId, actor.IsTemp, actor.CreateTime, actor.BaseLevel = base.id, base.owner, base.temp == true, base.createdAt, 1
  UE4.UGameplayStatics.FinishSpawningActor(actor, t)
  T.actors[base.id] = actor
  T.nextId = math.max(T.nextId, base.id)
  return actor
end

local function foundationTop(rec)
  local actor = B.actors[rec.id]
  if not valid(actor) then return rec.z end
  local o, e = UE4.FVector(), UE4.FVector()
  actor:GetActorBounds(true, o, e)
  return o.Z + e.Z
end

function T.placeChest(base, foundation)
  B.nextId = B.nextId + 1
  local rec = {id = B.nextId, cfgId = T.CHEST, owner = base.owner, x = foundation.x, y = foundation.y, z = foundationTop(foundation),
    pitch = 0, yaw = foundation.yaw or 0, roll = 0, parent = foundation.id, base = base.id, createdAt = now()}
  B.spawn(S, rec)
  base.chestId = rec.id
  return rec
end

function T.createBase(player, foundation, temp)
  T.nextId = T.nextId + 1
  local base = {id = T.nextId, owner = player.roleId, x = foundation.x, y = foundation.y, z = foundation.z,
    temp = temp, createdAt = now(), name = ''}
  T.bases[base.id] = base
  T.spawnCenter(base)
  foundation.base = base.id
  if not temp then T.placeChest(base, foundation) end
  local msg = SAddBaseCenter:New()
  msg.center = centerInfo(base)
  S.send(player.pc, msg)
  S.trace(string.format('SRV territory %d %s for %d at %.0f %.0f', base.id, temp and 'temp' or 'main', player.roleId, base.x, base.y))
  return base
end

function T.removeBase(base, reason)
  if not T.bases[base.id] then return end
  T.bases[base.id] = nil
  local actor = T.actors[base.id]
  if valid(actor) then actor:K2_DestroyActor() end
  T.actors[base.id] = nil
  for _, rec in pairs(B.records) do
    if rec.base == base.id then rec.base = nil end
  end
  local msg = SRemoveBaseCenter:New()
  msg.roleId, msg.centerId = base.owner, base.id
  sendTo(base.owner, msg)
  S.trace('SRV territory ' .. base.id .. ' removed: ' .. reason)
end

local function limitOf(cfgId, limitType)
  local out = {}
  for id, row in pairs(BuildLimitCfg) do
    if type(id) == 'number' and row.limitType == limitType then
      local ids = row.buildCfgIds
      for i = 1, (ids and ids:size() or 0) do
        if ids:get(i) == cfgId then out[#out + 1] = row end
      end
    end
  end
  return out
end

local function countIn(row, pred)
  local n, ids = 0, {}
  for i = 1, row.buildCfgIds:size() do ids[row.buildCfgIds:get(i)] = true end
  for _, rec in pairs(B.records) do
    if ids[rec.cfgId] and pred(rec) then n = n + 1 end
  end
  return n
end

local function overLimit(cfgId, base, roleId)
  if base then
    for _, row in ipairs(limitOf(cfgId, base.temp and T.LIMIT_TEMP or T.LIMIT_BASE)) do
      if row.number > 0 and countIn(row, function(r) return r.base == base.id end) >= row.number then return row end
    end
  end
  for _, row in ipairs(limitOf(cfgId, T.LIMIT_ROLE)) do
    if row.number > 0 and countIn(row, function(r) return r.owner == roleId end) >= row.number then return row end
  end
end

local function roleLimited(cfgId) return #limitOf(cfgId, T.LIMIT_ROLE) > 0 end

local function nearOther(x, y, radius, roleId)
  for _, base in pairs(T.bases) do
    local reach = T.radiusOf(base) + radius + T.GAP
    if dist2(base, x, y) < reach ^ 2 then return base end
  end
end

-- B.checkPlace: refusal string id (+ args) and a reason, or nil and the placement context.
function T.checkPlace(S_, player, cfg, pos, parent)
  if S.isGm(player) and player.gmFreeBuild then return nil, nil, {} end
  local roleId = player.roleId
  local base = T.baseAt(pos.X, pos.Y)
  if cfg.id == T.CHEST then return T.STR.noAccess, nil, 'ember chest is placed by the server' end
  if base then
    if not T.can(roleId, base.owner, 'build') then return T.STR.noRight, nil, 'territory ' .. base.id .. ' of ' .. base.owner end
    if base.temp and not cfg.canBuildOnTempBase then return T.STR.tempForbidden, {tostring(cfg.id)}, 'not on a temporary territory' end
    local row = overLimit(cfg.id, base, roleId)
    if row then return T.STR.limit, nil, 'limit ' .. row.id end
    return nil, nil, {base = base.id}
  end
  local parentRec = parent and parent > 0 and B.records[parent]
  if parentRec and not parentRec.base and T.can(roleId, parentRec.owner, 'build') then return nil, nil, {} end
  if cfg.type ~= BuildPartType.Foundation then
    if roleLimited(cfg.id) then
      local row = overLimit(cfg.id, nil, roleId)
      if row then return T.STR.limit, nil, 'limit ' .. row.id end
      return nil, nil, {}
    end
    if cfg.functionType == BuildFunctionType.WorkBench then return T.STR.workbench, nil, 'workbench outside a territory' end
    return T.STR.outside, nil, 'outside any territory'
  end
  local main, temps = basesOf(roleId)
  local temp = main ~= nil
  local other = nearOther(pos.X, pos.Y, temp and T.TEMP_RADIUS or T.RADIUS, roleId)
  if other then
    if other.owner == roleId then return T.STR.outside, nil, 'next to own territory ' .. other.id end
    return T.STR.near, nil, 'too close to territory ' .. other.id .. ' of ' .. other.owner
  end
  if temp and #temps >= T.MAX_TEMP then return T.STR.count, nil, 'temporary territory limit' end
  return nil, nil, {create = temp and 'temp' or 'main'}
end

function T.afterPlace(S_, player, rec, ctx)
  pcall(T.onBedPlaced, rec)
  if not ctx then return end
  if ctx.create then
    T.createBase(player, rec, ctx.create == 'temp')
  elseif ctx.base then
    rec.base = ctx.base
  end
end

-- Extra wood per part from BuildExtraSpendCfg by the territory's structure count (BuildUtils.GetWoodBuildMaterial).
local function spendLevel(base)
  local count, row = 0, BuildLimitCfg:Get(base.temp and 2001 or 1001)
  if row then count = countIn(row, function(r) return r.base == base.id end) end
  local level = 1
  for id, cfg in pairs(BuildExtraSpendCfg) do
    if type(id) == 'number' and cfg.buildNumLevel <= count + 1 and id > level then level = id end
  end
  return level
end

function T.adjustCost(S_, player, cfg, pos, cost)
  local base = T.baseAt(pos.X, pos.Y)
  local first = cfg.buildMaterial and cfg.buildMaterial:size() > 0 and cfg.buildMaterial:get(1)
  if not base or not first or not cost[first.itemId] or cfg.id == first.itemId then return cost end
  local extra = BuildExtraSpendCfg:Get(spendLevel(base))
  local add = extra and extra.extraList:size() > 0 and extra.extraList:get(1).buildNumber or 0
  if add > 0 then cost[first.itemId] = cost[first.itemId] + add end
  return cost
end

function T.onRemoved(S_, rec)
  pcall(T.onBedRemoved, rec)
  for _, base in pairs(T.bases) do
    if base.chestId == rec.id then
      T.removeBase(base, 'ember chest removed')
    elseif base.temp and rec.base == base.id then
      local left = false
      for _, r in pairs(B.records) do
        if r.base == base.id then left = true; break end
      end
      if not left then T.removeBase(base, 'no parts left') end
    end
  end
end

function T.expire()
  local t = now()
  for _, base in pairs(T.bases) do
    if base.temp and t - base.createdAt >= T.TEMP_SECONDS then
      local roots = {}
      for id, rec in pairs(B.records) do
        if rec.base == base.id then roots[#roots + 1] = id end
      end
      local removed = 0
      for _, id in ipairs(roots) do
        if B.records[id] then removed = removed + #B.removeTree(S, id) end
      end
      local owner = S.troop.online(base.owner)
      if owner then alert(owner, T.STR.expired, {''}) end
      T.removeBase(base, 'expired, ' .. removed .. ' parts removed')
      S.persist.save(S, 'territory expired')
    end
  end
end

-- Damage and repair. Hp 0 is the original "broken" state (BuildingObject:DoBreak), not removal.
function T.damage(rec, amount, attacker, cause)
  local actor = B.actors[rec.id]
  if not valid(actor) then return 0 end
  local cfg = BuildPartCfg:Get(rec.cfgId)
  local hp = actor.Hp
  if hp == nil or hp < 0 then hp = cfg.hp end
  if hp <= 0 then return 0 end
  local left = math.max(0, hp - amount)
  actor.Hp = left
  rec.hp, rec.hitAt = left, now()
  if left <= 0 then
    pcall(function() actor:DoBreak() end)
    if rec.cfgId == T.CHEST then pcall(T.dropEmbers, rec) end
    if rec.cfgId ~= T.CHEST and S.containers and S.containers.onRemoved then
      local ok, err = pcall(S.containers.onRemoved, S, rec)
      if not ok then S.trace("SRV broken container drop error " .. tostring(err)) end
    end
  end
  S.trace(string.format('SRV building #%d (%d) %s for %d: %d -> %d by %s', rec.id, rec.cfgId, cause or 'hit', amount, hp, left,
    tostring(attacker and attacker.roleId)))
  return hp - left
end

local function partsNear(at, radius)
  local out = {}
  local o, e = UE4.FVector(), UE4.FVector()
  for id, rec in pairs(B.records) do
    if (rec.x - at.X) ^ 2 + (rec.y - at.Y) ^ 2 < (radius + 1000) ^ 2 then
      local actor = B.actors[id]
      if valid(actor) then
        actor:GetActorBounds(true, o, e)
        local dx = math.max(0, math.abs(at.X - o.X) - e.X)
        local dy = math.max(0, math.abs(at.Y - o.Y) - e.Y)
        local dz = math.max(0, math.abs(at.Z - o.Z) - e.Z)
        local d = math.sqrt(dx * dx + dy * dy + dz * dz)
        if d <= radius then out[#out + 1] = {rec = rec, d = d} end
      end
    end
  end
  table.sort(out, function(a, b) return a.d < b.d end)
  return out
end

-- A building part between the blast and the target shields it. The trace runs from the target to the blast, so a
-- charge stuck on the far side of a wall meets that wall; a hit within SHIELD_SLACK of the blast is the surface
-- the charge sits on.
T.SHIELD_SLACK = 40

local function blocked(at, target, self)
  local hit = UE4.FHitResult()
  local ignore = UE4.TArray(UE4.AActor)
  if self then ignore:Add(self) end
  UE4.UKismetSystemLibrary.LineTraceSingle(S.world(), target, at, UE4.ETraceTypeQuery.TraceTypeQuery1, false, ignore,
    UE4.EDrawDebugTrace.None, hit, true)
  if not hit.bBlockingHit then return false end
  local actor = hit.HitObjectHandle and hit.HitObjectHandle.Actor
  if actor == nil or actor:Cast(UE4.ABP_EBS_BuildingObject_C) == nil then return false end
  return UE4.UKismetMathLibrary.Vector_Distance(hit.ImpactPoint, at) > T.SHIELD_SLACK
end

local function partCenter(rec)
  local actor = B.actors[rec.id]
  local o, e = UE4.FVector(), UE4.FVector()
  actor:GetActorBounds(true, o, e)
  return o, actor
end

local function vector(v)
  local out = Vector:New()
  out.x, out.y, out.z = v.X, v.Y, v.Z
  return out
end

-- Players and NPCs inside the blast radius, not behind a building part: full damage at the centre, LIVING_EDGE at the edge.
local function hurtLiving(at, radius, damage, attacker, itemId, out)
  local lift = UE4.FVector(at.X, at.Y, at.Z + 10)
  for _, p in pairs(S.players) do
    local pawn = p.pawn
    if p.loggedIn and not p.offline and valid(pawn) and not pawn.bDead then
      local loc = pawn:K2_GetActorLocation()
      local d = math.max(0, UE4.UKismetMathLibrary.Vector_Distance(at, loc) - 50)
      if d <= radius and not blocked(lift, loc, pawn) then
        local amount = math.floor(damage * (1 - (1 - T.LIVING_EDGE) * d / radius))
        local ok, err = pcall(S.combat.damagePlayer, S, attacker or p, p, amount, itemId, false, '', vector(loc))
        out[#out + 1] = 'p' .. p.roleId .. ':' .. amount .. (ok and '' or ('!' .. tostring(err)))
      end
    end
  end
  if not attacker then return end
  for _, obj in pairs(S.resources.objects) do
    if obj.type == 'npc' and not obj.dead and valid(obj.actor) then
      local loc = obj.actor:K2_GetActorLocation()
      local d = math.max(0, UE4.UKismetMathLibrary.Vector_Distance(at, loc) - 50)
      if d <= radius and not blocked(lift, loc, obj.actor) then
        local amount = math.floor(damage * (1 - (1 - T.LIVING_EDGE) * d / radius))
        pcall(S.npc.hit, S, attacker, obj, amount, itemId)
        out[#out + 1] = 'n' .. tostring(obj.actor.InstanceId) .. ':' .. amount
      end
    end
  end
end

-- Thrown charges: the stuck part takes the full charge, other parts in the radius SPLASH_SHARE with linear falloff.
-- Rockets: every part in the radius takes the full hit at the centre, down to ROCKET_SPLASH_MIN at the edge.
function T.blast(cfgId, at, attacker, stuckId, rocket)
  local cfg = LongRangeWeaponCfg:Get(cfgId)
  local radius = cfg and cfg.radius or 200
  local hits = {}
  local damage = T.BUILDING_DAMAGE[cfgId]
  local changed = false
  if damage then
    local main = stuckId and B.records[stuckId]
    local parts = partsNear(at, radius)
    if not main and parts[1] then main = parts[1].rec end
    for _, p in ipairs(parts) do
      local amount
      local center, actor = partCenter(p.rec)
      if p.rec ~= main and blocked(at, center, actor) then
        amount = 0
      elseif rocket then
        amount = math.floor(damage * (1 - (1 - T.ROCKET_SPLASH_MIN) * p.d / radius))
      else
        amount = p.rec == main and damage or math.floor(damage * T.SPLASH_SHARE * (1 - p.d / radius))
      end
      if amount > 0 then
        local done = T.damage(p.rec, amount, attacker, 'explosive ' .. cfgId)
        if done > 0 then changed = true; hits[#hits + 1] = p.rec.id .. ':' .. done end
      end
    end
    if main and not hits[1] then
      local done = T.damage(main, damage, attacker, 'explosive ' .. cfgId)
      if done > 0 then changed = true; hits[#hits + 1] = main.id .. ':' .. done end
    end
  end
  local living = T.LIVING_DAMAGE[cfgId]
  if living then hurtLiving(at, radius, living, attacker, T.FEED_ITEM[cfgId] or cfgId, hits) end
  if changed then S.persist.save(S, 'raid') end
  return string.format('boom %d at %.0f %.0f %.0f stuck=%s hits %s', cfgId, at.X, at.Y, at.Z, tostring(stuckId), table.concat(hits, ' '))
end

-- Ember Chest: the ember cell (COpenTinderBox / CPutTinderBox / COutTinderBox, only ItemType.Tinder) is stored here;
-- the safe is an ordinary EVOContainers box (COpenBox / CPutBox / COutBox, SavaBoxCfg 5014). A broken chest drops
-- its embers; the safe keeps its contents. Ember ranking, conversion and levels are not implemented.
T.embers = {}

local function chestRec(player, id)
  local rec = B.records[id]
  if not rec or rec.cfgId ~= T.CHEST then return nil, 'not an ember chest ' .. tostring(id) end
  local actor = B.actors[id]
  if not valid(actor) or not valid(player.pawn) then return nil, 'no chest ' .. id end
  if UE4.UKismetMathLibrary.Vector_Distance(actor:K2_GetActorLocation(), player.pawn:K2_GetActorLocation()) > 1000 then
    return nil, 'too far from chest ' .. id
  end
  if not T.canOpen(player, rec, 'box') then return nil, 'no access to chest ' .. id end
  return rec
end

local function emberStore(id)
  local store = T.embers[id]
  if not store then store = {}; T.embers[id] = store end
  return store
end

local function emberBagInfo(id)
  local info = BagInfo:New()
  local items = {}
  local ids = {}
  for k in pairs(emberStore(id)) do ids[#ids + 1] = k end
  table.sort(ids)
  for _, k in ipairs(ids) do
    local it = emberStore(id)[k]
    items[#items + 1] = S.inventory.toBagItem({posType = 0, instanceId = k, itemId = it.itemId, number = it.number,
      duration = 0, maxDuration = 0})
  end
  info.bagItems, info.gunInfos, info.waterBottleInfos = items, {}, {}
  return info
end

function T.openEmbers(player, id)
  local rec, why = chestRec(player, id)
  if not rec then return why end
  local msg = SOpenTinderBox:New()
  msg.boxId, msg.bagInfo, msg.score, msg.timeLeft = id, emberBagInfo(id), 0, 0
  S.send(player.pc, msg)
  local ev = SGetTinderBoxEvent:New()
  ev.instanceId, ev.events, ev.isRead = id, {}, true
  S.send(player.pc, ev)
  return 'opened ember cell #' .. id
end

function T.putEmbers(player, id, instanceId, number)
  local rec, why = chestRec(player, id)
  if not rec then return why end
  local it = S.inventory.bagOf(player).items[instanceId]
  local cfg = it and ItemCfg:Get(it.itemId)
  if not cfg or cfg.childType ~= ItemType.Tinder then return 'not an ember ' .. tostring(instanceId) end
  local part = S.inventory.take(S, player, instanceId, number)
  if not part then return 'cannot take ' .. instanceId end
  local store = emberStore(id)
  local key
  for k, e in pairs(store) do
    if e.itemId == part.itemId then key = k end
  end
  if key then
    store[key].number = store[key].number + part.number
    local m = STinderBoxItemNumberChanged:New()
    m.boxId, m.instanceId, m.number = id, key, store[key].number
    S.send(player.pc, m)
  else
    S.inventory.nextInstanceId = S.inventory.nextInstanceId + 1
    key = S.inventory.nextInstanceId
    store[key] = {itemId = part.itemId, number = part.number}
    local m = STinderBoxItemChanged:New()
    m.boxId, m.bagItem = id, S.inventory.toBagItem({posType = 0, instanceId = key, itemId = part.itemId, number = part.number,
      duration = 0, maxDuration = 0})
    S.send(player.pc, m)
  end
  S.persist.save(S, 'embers')
  return 'put ' .. part.itemId .. ' x' .. part.number .. ' into ember cell #' .. id
end

function T.outEmbers(player, id, instanceId, number)
  local rec, why = chestRec(player, id)
  if not rec then return why end
  local store = emberStore(id)
  local e = store[instanceId]
  if not e then return 'no embers ' .. tostring(instanceId) .. ' in #' .. id end
  local want = math.min(e.number, math.max(1, number or e.number))
  local added = S.inventory.add(S, player, e.itemId, want)
  if added <= 0 then
    alert(player, 28)
    return 'bag full'
  end
  e.number = e.number - added
  if e.number <= 0 then store[instanceId] = nil end
  local m = STinderBoxItemNumberChanged:New()
  m.boxId, m.instanceId, m.number = id, instanceId, math.max(0, e.number)
  S.send(player.pc, m)
  S.persist.save(S, 'embers')
  return 'took ' .. e.itemId .. ' x' .. added .. ' from ember cell #' .. id
end

function T.dropEmbers(rec)
  local store = T.embers[rec.id]
  if not store then return 0 end
  local n = 0
  local i = 0
  for _, e in pairs(store) do
    i = i + 1
    local a = i * 1.3
    S.inventory.spawnGround(S, UE4.FVector(rec.x + 60 * math.cos(a), rec.y + 60 * math.sin(a), rec.z + 30), e.itemId, e.number, 0, 0)
    n = n + e.number
  end
  T.embers[rec.id] = nil
  S.trace('SRV ember chest #' .. rec.id .. ' dropped ' .. n .. ' embers')
  return n
end

-- Facilities (BuildPartType.FreeMove: boxes, beds, workbenches, furnaces, the Ember Chest) take melee and gun damage;
-- structure parts only take explosives.
local function isFacility(rec)
  local cfg = rec and BuildPartCfg:Get(rec.cfgId)
  return cfg ~= nil and cfg.type == BuildPartType.FreeMove and (cfg.hp or 0) > 0
end

T.MELEE_REACH = 600

function T.meleeFacility(player, rec)
  if not valid(player.pawn) or player.pawn.bDead or player.pawn.bSecondHp then return false end
  local actor = B.actors[rec.id]
  if not valid(actor) then return false end
  if UE4.UKismetMathLibrary.Vector_Distance(actor:K2_GetActorLocation(), player.pawn:K2_GetActorLocation()) > T.MELEE_REACH then return true end
  local id = player.pawn.CurWeaponInsId
  local held = id and S.inventory.bagOf(player).items[id]
  if not held or S.wear.isBroken(held) then return true end
  local cfg = MeleeWeaponCfg:Get(held.itemId)
  if not cfg then return true end
  local done = T.damage(rec, cfg.damage or 0, player, 'melee ' .. held.itemId)
  S.wear.wear(S, player, held, cfg.reduceDuration or 0)
  if done > 0 then S.persist.save(S, 'facility hit') end
  return true
end

function T.shootFacility(player, rec, gun)
  local cfg = GunCfg:Get(gun.itemId)
  local done = T.damage(rec, cfg and cfg.damage or 0, player, 'gun ' .. gun.itemId)
  if done > 0 then S.persist.save(S, 'facility hit') end
end

-- Thrown charges: the client plays the pin/fuse sound only for the thrower; everyone near hears it here.
T.SOUND_RANGE = 5000
T.SMOKE_SECONDS = 25

local function soundAt(soundId, at, except)
  if not soundId or soundId <= 0 then return end
  local msg = SPlaySoundAtLocation:New()
  msg.soundId, msg.pos = soundId, vector(at)
  for _, p in ipairs(S.loggedInPlayers()) do
    if p ~= except and valid(p.pawn) and UE4.UKismetMathLibrary.Vector_Distance(p.pawn:K2_GetActorLocation(), at) < T.SOUND_RANGE then
      S.send(p.pc, msg)
    end
  end
end

function T.onThrown(player, actor, cfgId)
  local cfg = LongRangeWeaponCfg:Get(cfgId)
  if not cfg then return end
  soundAt(cfg.pullingSoundId, actor:K2_GetActorLocation(), player)
  soundAt(cfg.throwSoundId, actor:K2_GetActorLocation(), player)
  if cfgId == 2802 then
    local duration = tonumber(actor.SmokeBurstDuration) or T.SMOKE_SECONDS
    Utils.Delay({}, (cfg.explosionDelay or 5) + duration + 2, function()
      if valid(actor) then BattleMgr.ReturnActorToPool(actor, actor.RecycleFunction) end
    end)
  end
end

function T.explode(grenade)
  return T.blast(grenade.CfgId, grenade:K2_GetActorLocation(), S.playerForSid(grenade.OwnerRoleId), grenade.snapInsId, false)
end

local function fixCost(cfg)
  local out = {}
  local list = cfg.fixMaterials
  for i = 1, (list and list:size() or 0) do
    local m = list:get(i)
    if m.itemId > 0 and m.number > 0 then out[m.itemId] = (out[m.itemId] or 0) + m.number end
  end
  return out
end

function T.repair(player, id)
  local rec, actor = B.records[id], B.actors[id]
  if not rec or not valid(actor) then return 'no building ' .. tostring(id) end
  if not T.canUse(player, rec, 'build') then
    alert(player, T.STR.noAccess)
    return 'no right to repair #' .. id
  end
  local cfg = BuildPartCfg:Get(rec.cfgId)
  if not cfg.canFix then return 'cannot repair ' .. rec.cfgId end
  local hp = actor.Hp
  if hp ~= nil and hp >= cfg.hp then return 'already full #' .. id end
  if rec.hitAt and now() - rec.hitAt < T.WAR_SECONDS then
    alert(player, T.STR.attacked)
    return 'under attack #' .. id
  end
  local cost = fixCost(cfg)
  local bag = S.inventory.bagOf(player)
  for itemId, n in pairs(cost) do
    local have = 0
    for _, it in pairs(bag.items) do
      if it.itemId == itemId and (it.posType == 0 or it.posType == 2) then have = have + it.number end
    end
    if have < n then
      alert(player, T.STR.material)
      return 'not enough materials to repair #' .. id
    end
  end
  local spent = {}
  for itemId, n in pairs(cost) do
    S.inventory.consume(S, player, itemId, n)
    spent[#spent + 1] = itemId .. 'x' .. n
  end
  local wasBroken = hp ~= nil and hp <= 0
  actor.Hp = cfg.hp
  rec.hp = nil
  if wasBroken then pcall(function() actor:UnDoBreak() end) end
  local msg = SFixBuilding:New()
  msg.instanceId = id
  S.send(player.pc, msg)
  S.persist.save(S, 'repair')
  return 'repaired #' .. id .. ' for ' .. table.concat(spent, ',')
end

function T.buildingInfo(player, id)
  local rec, actor = B.records[id], B.actors[id]
  if not rec then return end
  local cfg = BuildPartCfg:Get(rec.cfgId)
  local base = rec.base and T.bases[rec.base]
  local msg = SGetBuildingInfo:New()
  msg.instanceId, msg.armor, msg.maxHp = id, cfg.armor or 0, cfg.hp
  msg.hp = valid(actor) and actor.Hp or rec.hp or cfg.hp
  msg.leftTime = base and leftTime(base) or 0
  msg.isInBase = base ~= nil
  local fragile = rec.hitAt and T.WAR_SECONDS - (now() - rec.hitAt) or 0
  msg.fragileTime = fragile > 0 and fragile or 0
  S.send(player.pc, msg)
end

function T.buildingNum(player, centerId)
  local msg = SGetBuildingNum:New()
  local counts = {}
  for _, rec in pairs(B.records) do
    if rec.base == centerId then counts[rec.cfgId] = (counts[rec.cfgId] or 0) + 1 end
  end
  msg.cfgId2Number = counts
  S.send(player.pc, msg)
end

-- Old saves have buildings without territories: the earliest foundation of each owner becomes the main one.
function T.migrate()
  local firsts = {}
  for _, rec in pairs(B.records) do
    local cfg = BuildPartCfg:Get(rec.cfgId)
    if not rec.base and cfg and cfg.type == BuildPartType.Foundation and not basesOf(rec.owner) then
      if not firsts[rec.owner] or rec.id < firsts[rec.owner].id then firsts[rec.owner] = rec end
    end
  end
  for owner, rec in pairs(firsts) do
    T.nextId = T.nextId + 1
    local base = {id = T.nextId, owner = owner, x = rec.x, y = rec.y, z = rec.z, temp = false, createdAt = now(), name = ''}
    T.bases[base.id] = base
    T.spawnCenter(base)
    T.placeChest(base, rec)
    for _, r in pairs(B.records) do
      if not r.base and r.owner == owner and dist2(base, r.x, r.y) < T.RADIUS ^ 2 then r.base = base.id end
    end
    S.trace('SRV territory ' .. base.id .. ' created for old buildings of ' .. owner)
  end
  return next(firsts) ~= nil
end

function T.collect()
  local bases = {}
  for _, base in pairs(T.bases) do
    bases[#bases + 1] = {id = base.id, owner = base.owner, x = base.x, y = base.y, z = base.z, temp = base.temp,
      createdAt = base.createdAt, name = base.name, chestId = base.chestId}
  end
  table.sort(bases, function(a, b) return a.id < b.id end)
  local auth = {}
  for ownerId, members in pairs(T.auth) do
    for memberId, g in pairs(members) do
      auth[#auth + 1] = {owner = ownerId, member = memberId, build = g.build, door = g.door, box = g.box, sell = g.sell}
    end
  end
  local embers = {}
  for id, store in pairs(T.embers) do
    for k, e in pairs(store) do embers[#embers + 1] = {chest = id, key = k, itemId = e.itemId, number = e.number} end
  end
  local parts = {}
  for id, rec in pairs(B.records) do
    if rec.base or rec.hitAt or rec.rebirthReadyAt then
      parts[#parts + 1] = {id = id, base = rec.base, hitAt = rec.hitAt, rebirthReadyAt = rec.rebirthReadyAt}
    end
  end
  return {bases = bases, nextId = T.nextId, auth = auth, parts = parts, embers = embers}
end

function T.load(data)
  T.pending = data
  if not data then return end
  T.nextId = math.max(T.nextId, data.nextId or 0)
  for _, e in ipairs(data.embers or {}) do
    T.embers[e.chest] = T.embers[e.chest] or {}
    T.embers[e.chest][e.key] = {itemId = e.itemId, number = e.number}
  end
  for _, a in ipairs(data.auth or {}) do
    T.auth[a.owner] = T.auth[a.owner] or {}
    T.auth[a.owner][a.member] = {build = a.build, door = a.door, box = a.box, sell = a.sell}
  end
end

-- After the buildings are back: territories, their links and the broken state of parts at 0 hp.
function T.restore()
  local data = T.pending or {}
  T.pending = nil
  for _, b in ipairs(data.bases or {}) do
    T.bases[b.id] = {id = b.id, owner = b.owner, x = b.x, y = b.y, z = b.z, temp = b.temp, createdAt = b.createdAt,
      name = b.name or '', chestId = b.chestId}
    local ok, err = pcall(T.spawnCenter, T.bases[b.id])
    if not ok then S.trace('SRV territory restore error ' .. b.id .. ': ' .. tostring(err)) end
  end
  for _, p in ipairs(data.parts or {}) do
    local rec = B.records[p.id]
    if rec then rec.base, rec.hitAt, rec.rebirthReadyAt = p.base, p.hitAt, p.rebirthReadyAt end
  end
  pcall(T.markBeds)
  local broken = 0
  for id, rec in pairs(B.records) do
    local actor = B.actors[id]
    if rec.hp and rec.hp <= 0 and valid(actor) then
      pcall(function() actor:DoBreak() end)
      broken = broken + 1
    end
  end
  local n = 0
  for _ in pairs(T.bases) do n = n + 1 end
  S.trace('SRV territories restored: ' .. n .. ', broken parts ' .. broken)
  if T.migrate() then S.persist.save(S, 'territory migration') end
  T.expire()
end

-- After a throw the client drops the hand (CPutToHand -1); the next charge of the stack goes back into the hand.
function T.reequip(player, cfgId, insId)
  Utils.Delay({}, T.REEQUIP_SECONDS, function()
    local pawn = player.pawn
    if player.offline or not valid(pawn) or pawn.bDead or pawn.bSecondHp then return end
    if (pawn.CurWeaponInsId or 0) > 0 or valid(pawn.CurGun) then return end
    local bag = S.inventory.bagOf(player)
    local it = insId and bag.items[insId]
    if not it or it.itemId ~= cfgId or it.number <= 0 then
      it = nil
      for _, id in pairs(bag.quickUse) do
        local q = bag.items[id]
        if q and q.itemId == cfgId and q.number > 0 then it = q; break end
      end
    end
    if not it then return end
    local ok, err = pcall(function() pawn:ServerSetCurWeaponInsId_RPC(it.instanceId, it.itemId) end)
    S.trace('SRV throw re-equip ' .. it.instanceId .. ' (' .. cfgId .. ')' .. (ok and '' or (' error ' .. tostring(err))))
  end)
end

local function installRaid()
  local function patch(mod)
    if not mod or mod.evoRaid then return end
    mod.evoRaid = true
    local boom = mod.Boom
    function mod:Boom()
      if Global.bServer and not self.evoBoomed then
        self.evoBoomed = true
        local ok, res = pcall(T.explode, self)
        S.trace('SRV ' .. tostring(res) .. (ok and '' or ' (error)'))
      end
      return boom(self)
    end
  end
  for _, name in ipairs({'Share.Weapon.BoomGrenade', 'Weapon.BoomGrenade'}) do
    local ok, mod = pcall(require, name)
    if ok and type(mod) == 'table' and mod.Boom then patch(mod) end
  end
  function BattleMgr.PlayerThrowGrenade(roleId, actor, speed)
    local player = S.playerForSid(roleId)
    local cfgId = valid(actor) and actor.CfgId
    if not player or not cfgId then return end
    local insId = valid(player.pawn) and player.pawn.CurWeaponInsId
    local ok = pcall(S.inventory.consume, S, player, cfgId, 1)
    S.trace('SRV throw ' .. tostring(cfgId) .. ' by ' .. tostring(roleId) .. (ok and '' or ' (consume failed)'))
    pcall(function() player.pawn:ServerSetCurWeaponInsId_RPC(-1, 0) end)
    T.reequip(player, cfgId, insId)
    pcall(T.onThrown, player, actor, cfgId)
  end
  local h = S.handlers
  local shoot, report = h.CShoot, h.CReportBulletHit
  function h.CShoot(player, msg)
    local gun = player and select(2, S.combat.heldGun(S, player))
    local before = gun and gun.itemId == T.ROCKET_GUN and gun.bulletNum or nil
    shoot(player, msg)
    if before and (gun.bulletNum or 0) < before then player.rocketsInFlight = (player.rocketsInFlight or 0) + 1 end
  end
  function h.CReportBulletHit(player, msg)
    local gun = player and select(2, S.combat.heldGun(S, player))
    local rec = msg and B.records[msg.instanceId]
    if gun and gun.itemId ~= T.ROCKET_GUN and isFacility(rec) then return T.shootFacility(player, rec, gun) end
    if not gun or gun.itemId ~= T.ROCKET_GUN then return report(player, msg) end
    if (player.rocketsInFlight or 0) <= 0 or not msg.hitPos then
      S.trace('SRV rocket hit without a shot by ' .. player.roleId)
      return
    end
    player.rocketsInFlight = player.rocketsInFlight - 1
    local at = UE4.FVector(msg.hitPos.x, msg.hitPos.y, msg.hitPos.z)
    if UE4.UKismetMathLibrary.Vector_Distance(at, player.pawn:K2_GetActorLocation()) > T.ROCKET_RANGE then
      S.trace('SRV rocket hit too far by ' .. player.roleId)
      return
    end
    local stuck = B.records[msg.instanceId] and msg.instanceId or nil
    local ok, res = pcall(T.blast, T.ROCKET_AMMO, at, player, stuck, true)
    S.trace('SRV rocket ' .. tostring(res) .. (ok and '' or ' (error)'))
  end
end

-- Rebirth on the main territory and on beds / sleeping bags (CRebirth Base 2 id -1, RebirthPos 1 id = bed instance).
T.BED_FUNCTION = 5
T.BASE_TRIES = 60

local function isBed(rec)
  local cfg = rec and BuildPartCfg:Get(rec.cfgId)
  return cfg ~= nil and cfg.functionType == T.BED_FUNCTION
end

local function bedCooldownTotal(cfgId)
  if cfgId == 5000 then return constant('Fleabag_COOL_TIME', 300) end
  return constant('BED_COOL_TIME', 480)
end

local function bedsOf(roleId)
  local out = {}
  for id, rec in pairs(B.records) do
    if rec.owner == roleId and isBed(rec) then out[#out + 1] = rec end
  end
  table.sort(out, function(a, b) return a.id < b.id end)
  return out
end

local function bedInfo(rec)
  local info = BedInfo:New()
  local index = 0
  for i, r in ipairs(bedsOf(rec.owner)) do
    if r.cfgId == rec.cfgId then index = index + 1 end
    if r.id == rec.id then break end
  end
  local v = Vector:New()
  v.x, v.y, v.z = rec.x, rec.y, rec.z
  info.bedId, info.cfgId, info.index, info.bedName, info.roleId = rec.id, rec.cfgId, index, '', rec.owner
  info.coolTime, info.giveUpLeftTime, info.pos = math.max(0, (rec.rebirthReadyAt or 0) - now()), 0, v
  return info
end

local function markBedActor(rec)
  local actor = B.actors[rec.id]
  if valid(actor) then pcall(function() actor.CreateRoleId = rec.owner end) end
end

function T.sendBeds(roleId)
  local msg = SAllBeds:New()
  local list = {}
  for _, rec in ipairs(bedsOf(roleId)) do
    markBedActor(rec)
    list[#list + 1] = bedInfo(rec)
  end
  msg.beds = list
  sendTo(roleId, msg)
end

function T.onBedPlaced(rec)
  if not isBed(rec) then return end
  markBedActor(rec)
  local msg = SAddBed:New()
  msg.bed = bedInfo(rec)
  sendTo(rec.owner, msg)
end

function T.onBedRemoved(rec)
  if not isBed(rec) then return end
  local msg = SRemoveBed:New()
  msg.bed = bedInfo(rec)
  sendTo(rec.owner, msg)
end

function T.baseCooldown(player)
  return math.max(0, (player.baseReadyAt or 0) - now())
end

-- The first thing a trace from the sky meets: landscape or a building roof/floor, never a room inside a house.
local function openSky(x, y)
  local hit = UE4.FHitResult()
  UE4.UKismetSystemLibrary.LineTraceSingle(S.world(), UE4.FVector(x, y, 200000), UE4.FVector(x, y, -200000),
    UE4.ETraceTypeQuery.TraceTypeQuery1, true, UE4.TArray(UE4.AActor), UE4.EDrawDebugTrace.None, hit, true)
  if not hit.bBlockingHit then return nil end
  local actor = hit.HitObjectHandle and hit.HitObjectHandle.Actor
  local p = hit.ImpactPoint
  if actor and actor:Cast(UE4.ABP_EBS_BuildingObject_C) then
    if actor.Hp ~= nil and actor.Hp == 0 then return nil end
    return UE4.FVector(p.X, p.Y, p.Z + 120)
  end
  local land = false
  pcall(function() land = UE4.UKismetSystemLibrary.GetClassDisplayName(hit.Component:GetClass()) == 'LandscapeHeightfieldCollisionComponent' end)
  if not land then return nil end
  local waterZ = BattleUtils.GetWaterLevel(UE4.FVector(p.X, p.Y, p.Z))
  if waterZ > p.Z - 4900 and waterZ - p.Z > 30 then return nil end
  return UE4.FVector(p.X, p.Y, p.Z + 120)
end

function T.basePoint(base)
  local r = T.radiusOf(base) - 200
  for i = 1, T.BASE_TRIES do
    local a, d = math.random() * 2 * math.pi, r * math.sqrt(math.random())
    local p = openSky(base.x + d * math.cos(a), base.y + d * math.sin(a))
    if p then return p end
  end
end

-- A standing player must fit: spheres of CAPSULE_RADIUS at the feet, waist and head above the floor point must not
-- touch any building part. Rings of 8 directions at growing distances around the bed are tried, then open sky near it.
T.CAPSULE_RADIUS = 45
T.CAPSULE_HEIGHTS = {50, 100, 150}
T.BED_RINGS = {140, 200, 260, 340}

local function standsFree(x, y, floorZ)
  for _, h in ipairs(T.CAPSULE_HEIGHTS) do
    local found = UE4.TArray(UE4.AActor)
    UE4.UKismetSystemLibrary.SphereOverlapActors(S.world(), UE4.FVector(x, y, floorZ + h), T.CAPSULE_RADIUS, nil,
      UE4.ABP_EBS_BuildingObject_C, UE4.TArray(UE4.AActor), found)
    for i = 1, found:Length() do
      local a = found:Get(i)
      if valid(a) and a.Hp ~= 0 then return false end
    end
  end
  return true
end

local function bedPoint(rec)
  local yaw = math.rad(rec.yaw or 0)
  local actor = B.actors[rec.id]
  local ignore = UE4.TArray(UE4.AActor)
  if valid(actor) then ignore:Add(actor) end
  for _, r in ipairs(T.BED_RINGS) do
    for k = 0, 7 do
      local a = yaw + k * math.pi / 4
      local x, y = rec.x + r * math.cos(a), rec.y + r * math.sin(a)
      local hit = UE4.FHitResult()
      UE4.UKismetSystemLibrary.LineTraceSingle(S.world(), UE4.FVector(x, y, rec.z + 150), UE4.FVector(x, y, rec.z - 400),
        UE4.ETraceTypeQuery.TraceTypeQuery1, true, ignore, UE4.EDrawDebugTrace.None, hit, true)
      if hit.bBlockingHit and hit.ImpactPoint.Z < rec.z + 120 and standsFree(x, y, hit.ImpactPoint.Z) then
        return UE4.FVector(x, y, hit.ImpactPoint.Z + 100)
      end
    end
  end
  for _ = 1, 20 do
    local a, d = math.random() * 2 * math.pi, 300 + math.random() * 700
    local p = openSky(rec.x + d * math.cos(a), rec.y + d * math.sin(a))
    if p and standsFree(p.X, p.Y, p.Z - 120) then return p end
  end
  return UE4.FVector(rec.x, rec.y, rec.z + 150)
end

-- C.rebirth asks here for Base and RebirthPos: the point and the cooldown to report, or nil and a refusal string.
function T.rebirthPoint(S_, player, rebirthType, id)
  if rebirthType == S.combat.REBIRTH_BASE then
    local main = basesOf(player.roleId)
    if not main then return nil, nil, 451, 'no main territory' end
    if T.baseCooldown(player) > 0 then return nil, nil, 560, 'base on cooldown ' .. T.baseCooldown(player) end
    local p = T.basePoint(main)
    if not p then return nil, nil, 560, 'no open spot on territory ' .. main.id end
    player.baseReadyAt = now() + constant('BASE_REBIRTH_CDTIME', 600)
    return p, T.baseCooldown(player)
  end
  local rec = B.records[id]
  if not rec or rec.owner ~= player.roleId or not isBed(rec) then return nil, nil, 236, 'no bed ' .. tostring(id) end
  local actor = B.actors[rec.id]
  if valid(actor) and actor.Hp == 0 then return nil, nil, 236, 'bed ' .. id .. ' is broken' end
  local left = (rec.rebirthReadyAt or 0) - now()
  if left > 0 then return nil, nil, 236, 'bed ' .. id .. ' on cooldown ' .. left end
  rec.rebirthReadyAt = now() + bedCooldownTotal(rec.cfgId)
  return bedPoint(rec), bedCooldownTotal(rec.cfgId)
end

-- Access without code locks (the live game dropped them): doors and boxes open only for the owner and for
-- teammates with the door/box right; a refusal shows 1738, at most once per DENY_SECONDS per player.
T.DENY_SECONDS = 2

function T.deny(player)
  local t = UE4.UGameplayStatics.GetRealTimeSeconds(S.world())
  if player.lastDenyAt and t - player.lastDenyAt < T.DENY_SECONDS then return end
  player.lastDenyAt = t
  alert(player, T.STR.territory)
end

function T.canOpen(player, rec, kind)
  if T.canUse(player, rec, kind) then return true end
  T.deny(player)
  return false
end

function T.markBeds()
  for _, rec in pairs(B.records) do
    if isBed(rec) then markBedActor(rec) end
  end
end

-- Giving a territory up from the map: CDestroyCenter starts Consts_Bs.GIVEUP_BASE_CONFIRM_TIME (30 s, the client counts
-- it down itself), CCancelDestroyCenter stops it (SCancelDestroyCenter); at the end every part of the territory goes
-- (string 463) and SRemoveBaseCenter is sent.
function T.clearBase(base, reason)
  local roots = {}
  for id, rec in pairs(B.records) do
    if rec.base == base.id then roots[#roots + 1] = id end
  end
  local removed = 0
  for _, id in ipairs(roots) do
    if B.records[id] then removed = removed + #B.removeTree(S, id) end
  end
  T.removeBase(base, reason .. ', ' .. removed .. ' parts removed')
  S.persist.save(S, 'territory cleared')
  return removed
end

function T.giveUp(player, centerId)
  local base = T.bases[centerId]
  if not base then return 'no territory ' .. tostring(centerId) end
  if base.owner ~= player.roleId and not S.isGm(player) then return 'not owner of territory ' .. centerId end
  if base.giveUpAt then return 'territory ' .. centerId .. ' already being given up' end
  local token = {}
  base.giveUpAt, base.giveUpToken = now() + constant('GIVEUP_BASE_CONFIRM_TIME', 30), token
  Utils.Delay({}, constant('GIVEUP_BASE_CONFIRM_TIME', 30), function()
    if T.bases[centerId] == base and base.giveUpToken == token then
      local ok, err = pcall(T.clearBase, base, 'given up from the map')
      if not ok then S.trace('SRV territory give up error ' .. tostring(err)) end
    end
  end)
  return 'giving up territory ' .. centerId
end

function T.cancelGiveUp(player, centerId)
  local base = T.bases[centerId]
  if not base or not base.giveUpAt then return 'nothing to cancel for ' .. tostring(centerId) end
  if base.owner ~= player.roleId and not S.isGm(player) then return 'not owner of territory ' .. centerId end
  base.giveUpAt, base.giveUpToken = nil, nil
  local msg = SCancelDestroyCenter:New()
  msg.centerId = centerId
  sendTo(base.owner, msg)
  return 'give up of territory ' .. centerId .. ' cancelled'
end

function T.install(server)
  S, B = server, server.building
  T.RADIUS = constant('BASE_RADIUS', 3000)
  T.TEMP_RADIUS = constant('TEMP_BASE_RADIUS', 1000)
  T.GAP = constant('GAP_NOT_BUILDABLE', 500)
  T.TEMP_SECONDS = constant('TEMP_BASE_TIME', 7200)
  T.WAR_SECONDS = math.floor(constant('WAR_BUILDING_RECOVERY_TIME', 20000) / 1000)
  B.checkPlace, B.afterPlace, B.adjustCost = T.checkPlace, T.afterPlace, T.adjustCost
  B.noRefund = {[T.CHEST] = true}
  function B.canManage(S_, player, rec) return T.canUse(player, rec, 'build') end
  local removed = B.onRemove
  B.onRemove = function(S_, rec)
    if removed then removed(S_, rec) end
    local ok, err = pcall(T.onRemoved, S_, rec)
    if not ok then S.trace('SRV territory remove error ' .. tostring(err)) end
  end
  S.combat.rebirthPoint, S.combat.baseCooldown = T.rebirthPoint, T.baseCooldown
  local restore = B.restore
  function B.restore(S_, list)
    restore(S_, list)
    local ok, err = pcall(T.restore)
    if not ok then S.trace('SRV territory restore error ' .. tostring(err)) end
  end
  if S.containers then
    S.containers.accessCheck = function(S_, player, rec) return T.canOpen(player, rec, 'box') end
  end
  local troop = S.troop
  local removeMember = troop.removeMember
  function troop.removeMember(t, roleId, kind)
    local others = {}
    for _, id in ipairs(t.members) do if id ~= roleId then others[#others + 1] = id end end
    removeMember(t, roleId, kind)
    pcall(T.dropRights, roleId, others)
  end
  local onLogin = troop.onLogin
  function troop.onLogin(player)
    onLogin(player)
    pcall(T.sendCenters, player.roleId)
    pcall(T.sendHaveAuthority, player.roleId)
    pcall(T.sendBeds, player.roleId)
  end
  installRaid()
  local h = S.handlers
  local function handle(name, fn)
    h[name] = function(player, msg)
      if not player then return end
      local ok, result = pcall(fn, player, msg)
      if result ~= nil or not ok then S.trace('SRV ' .. name .. ' by ' .. player.roleId .. ': ' .. tostring(result) .. (ok and '' or ' (error)')) end
    end
  end
  handle('CGetDsAuthority', function(player) T.sendGetAuthority(player.roleId) end)
  handle('CChangeDsAuthority', function(player, msg) return T.changeAuthority(player, msg.auths) end)
  handle('CFixBuilding', function(player, msg) return T.repair(player, msg.instanceId) end)
  handle('COpenTinderBox', function(player, msg) return T.openEmbers(player, msg.boxId) end)
  handle('CPutTinderBox', function(player, msg) return T.putEmbers(player, msg.boxId, msg.instanceId, msg.number) end)
  handle('COutTinderBox', function(player, msg) return T.outEmbers(player, msg.boxId, msg.instanceId, msg.number) end)
  handle('CGetTinderBoxEvent', function(player, msg)
    local ev = SGetTinderBoxEvent:New()
    ev.instanceId, ev.events, ev.isRead = msg.instanceId, {}, true
    S.send(player.pc, ev)
  end)
  local melee = S.resources.onMeleeHit
  function S.resources.onMeleeHit(S_, roleId, instanceId, point, bone)
    local rec = B.records[instanceId]
    if isFacility(rec) then
      local player = S.playerForSid(roleId)
      if player then return T.meleeFacility(player, rec) end
      return
    end
    return melee(S_, roleId, instanceId, point, bone)
  end
  handle('CDestroyCenter', function(player, msg) return T.giveUp(player, msg.centerId) end)
  handle('CCancelDestroyCenter', function(player, msg) return T.cancelGiveUp(player, msg.centerId) end)
  handle('CGetBuildingInfo', function(player, msg) T.buildingInfo(player, msg.instanceId) end)
  handle('CGetBuildingNum', function(player, msg) T.buildingNum(player, msg.centerId) end)
  handle('CBaseCenterLV', function(player, msg)
    local base = T.bases[msg.centerId]
    if not base then return end
    local out = SBaseCenterLV:New()
    out.centerId, out.lv = base.id, spendLevel(base)
    S.send(player.pc, out)
  end)
  function S.gm.territory(player, arg)
    local p = player.pawn:K2_GetActorLocation()
    if arg == 'free' then
      player.gmFreeBuild = not player.gmFreeBuild
      return 'free build ' .. tostring(player.gmFreeBuild)
    end
    if arg == 'expire' then
      for _, base in pairs(T.bases) do
        if base.temp and base.owner == player.roleId then base.createdAt = now() - T.TEMP_SECONDS end
      end
      T.expire()
      return 'expired own temporary territories'
    end
    local lines = {}
    for _, base in pairs(T.bases) do
      lines[#lines + 1] = string.format('%d:%s:%d:%.0fm', base.id, base.temp and ('temp' .. leftTime(base) .. 's') or 'main', base.owner,
        math.sqrt(dist2(base, p.X, p.Y)) / 100)
    end
    local here = T.baseAt(p.X, p.Y)
    return #lines .. ' territories ' .. table.concat(lines, ' ') .. ' here=' .. tostring(here and here.id)
  end
  function S.gm.hitbuild(player, amount)
    local p = player.pawn:K2_GetActorLocation()
    local best, bestD
    for id, rec in pairs(B.records) do
      local d = (rec.x - p.X) ^ 2 + (rec.y - p.Y) ^ 2 + (rec.z - p.Z) ^ 2
      if not bestD or d < bestD then best, bestD = rec, d end
    end
    if not best then return 'no buildings' end
    local done = T.damage(best, tonumber(amount) or 400, player, 'gm')
    S.persist.save(S, 'gm hit')
    return 'hit #' .. best.id .. ' (' .. best.cfgId .. ') for ' .. done
  end
end

function T.startTicks()
  Global.g_Ticker:RegisterTick(T, function()
    local ok, err = pcall(T.expire)
    if not ok then S.trace('SRV territory tick error ' .. tostring(err)) end
    return T.TICK_MS
  end, T.TICK_MS)
end

return T
