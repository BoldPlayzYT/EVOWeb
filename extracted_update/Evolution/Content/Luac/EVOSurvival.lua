-- Hunger, thirst, food, medicine and drinking for the replacement BS. Contract: docs/reverse-engineering/NETWORK.md,
-- "Hunger, thirst, food and medicine". Effects come from RoleFoodCfg/BuffCfg; decay rates are ours (not in the client).
local V = {states = {}, nextBuffId = 1}
local server
V.TICK_SECONDS = 1
V.HUNGER_SECONDS = 18
V.THIRST_SECONDS = 12
V.SPRINT_FACTOR = 1.5
V.SPRINT_SPEED = 500
V.SATED_LEVEL = 80
V.HOT_SECONDS = 5
V.FOOD_SECONDS = 2.9
V.RIVER_WATER = 25
V.SEA_WATER = -10
V.BOTTLE_SIP = 100
V.BOTTLE_WATER = 25
V.HIT_HUNGER, V.HIT_KILL_SELF = 9, 3
V.BUFF_STARVING, V.BUFF_SATED, V.BUFF_DEHYDRATED = 44, 45, 47

V.ITEM_BUFF = {
  [2000] = 18, [2001] = 19, [2002] = 20, [2003] = 21, [2004] = 22, [2005] = 23, [2006] = 24, [2007] = 25,
  [2008] = 26, [2009] = 27, [2010] = 28, [2011] = 29, [2012] = 30, [2013] = 31, [2014] = 32, [2015] = 33,
  [2016] = 34, [2017] = 35, [2018] = 36, [1100] = 37, [1102] = 38, [1103] = 39, [1104] = 40, [1105] = 41,
  [1107] = 42, [2700] = 14, [2701] = 15, [2702] = 16, [2703] = 17,
}

local function now()
  return UE4.UGameplayStatics.GetRealTimeSeconds(server.world())
end

local function valid(obj)
  return obj ~= nil and UE4.UKismetSystemLibrary.IsValid(obj)
end

local function arg(cfg, i)
  local a = cfg and cfg.args
  if not a then return 0 end
  if a.get then return a:get(i) or 0 end
  return a[i] or 0
end

local function maxHunger() return Consts_Bs.MAX_HUNGER or 100 end
local function maxThirst() return Consts_Bs.MAX_THIRSTY or 100 end

function V.stateOf(player)
  local st = V.states[player.roleId]
  if not st then
    st = {hungerAcc = 0, thirstAcc = 0, buffs = {}, status = {}}
    V.states[player.roleId] = st
  end
  return st
end

local function buffInfo(b)
  local info = BuffInfo:New()
  info.buffId, info.buffCfgId = b.id, b.cfgId
  info.leftTime = b.endsAt and math.max(0, math.floor((b.endsAt - now()) * 1000)) or 0
  return info
end

local function addBuff(S, player, cfgId, seconds)
  local st = V.stateOf(player)
  local b = {id = V.nextBuffId, cfgId = cfgId, endsAt = seconds and (now() + seconds) or nil}
  V.nextBuffId = V.nextBuffId + 1
  st.buffs[b.id] = b
  if st.pc == player.pc then
    local msg = SAddBuff:New()
    msg.buff = buffInfo(b)
    S.send(player.pc, msg)
  end
  return b
end

local function removeBuff(S, player, b, silent)
  local st = V.stateOf(player)
  if not st.buffs[b.id] then return end
  st.buffs[b.id] = nil
  if not silent and st.pc == player.pc then
    local msg = SRemoveBuff:New()
    msg.buffId = b.id
    S.send(player.pc, msg)
  end
end

function V.sendBuffs(S, player)
  local st = V.stateOf(player)
  local list = {}
  for _, b in pairs(st.buffs) do list[#list + 1] = buffInfo(b) end
  local msg = SBuffInfo:New()
  msg.buffList = list
  S.send(player.pc, msg)
  st.pc = player.pc
end

local function clearAll(S, player, silent)
  local st = V.stateOf(player)
  st.pending = nil
  for _, b in pairs(st.buffs) do removeBuff(S, player, b, silent) end
  st.status = {}
end

local function addHp(pawn, n)
  pawn.Hp = math.min(pawn.MaxHp, pawn.Hp + n)
end

local function addHunger(pawn, n)
  pawn.Hunger = math.max(0, math.min(maxHunger(), pawn.Hunger + n))
end

local function addThirst(pawn, n)
  pawn.Thirsty = math.max(0, math.min(maxThirst(), pawn.Thirsty + n))
end

function V.starve(S, player, damage)
  if S.isGod(player) then return end
  local pawn = player.pawn
  pawn.Hp = math.max(0, pawn.Hp - damage)
  local hit = SSelfOnHit:New()
  hit.dir, hit.showDir, hit.hitType, hit.damage = Vector:New(), false, V.HIT_HUNGER, damage
  S.send(player.pc, hit)
  if pawn.Hp <= 0 then
    S.trace('SRV starved ' .. player.roleId)
    S.combat.die(S, player, {hitType = V.HIT_HUNGER, itemId = 0, feedHitType = V.HIT_KILL_SELF})
  end
end

local STATUS_EFFECTS = {
  [V.BUFF_STARVING] = function(S, player, amount) V.starve(S, player, amount) end,
  [V.BUFF_SATED] = function(S, player, amount) addHp(player.pawn, amount) end,
  [V.BUFF_DEHYDRATED] = function(S, player, amount) addHunger(player.pawn, -amount) end,
}

local function setStatus(S, player, cfgId, on)
  local st = V.stateOf(player)
  local cur = st.status[cfgId]
  if on and not cur then
    st.status[cfgId] = {buff = addBuff(S, player, cfgId), acc = 0}
  elseif not on and cur then
    removeBuff(S, player, cur.buff)
    st.status[cfgId] = nil
  end
end

local function tickStatus(S, player, dt)
  local st = V.stateOf(player)
  for cfgId, s in pairs(st.status) do
    local cfg = BuffCfg:Get(cfgId)
    local every, amount = arg(cfg, 1), arg(cfg, 2)
    if every > 0 then
      s.acc = s.acc + dt
      while s.acc >= every and st.status[cfgId] == s and not player.pawn.bDead do
        s.acc = s.acc - every
        STATUS_EFFECTS[cfgId](S, player, amount)
      end
    end
  end
end

local function tickHots(S, player)
  local st = V.stateOf(player)
  for _, b in pairs(st.buffs) do
    if b.perSecond then
      if b.ticks > 0 then
        addHp(player.pawn, b.perSecond)
        b.ticks = b.ticks - 1
      end
      if b.ticks <= 0 then removeBuff(S, player, b) end
    end
  end
end

local function decay(player, st, dt)
  local pawn = player.pawn
  local v = pawn:GetVelocity()
  local factor = (v.X * v.X + v.Y * v.Y) > V.SPRINT_SPEED * V.SPRINT_SPEED and V.SPRINT_FACTOR or 1
  st.hungerAcc = st.hungerAcc + dt * factor / V.HUNGER_SECONDS
  st.thirstAcc = st.thirstAcc + dt * factor / V.THIRST_SECONDS
  if st.hungerAcc >= 1 then
    local n = math.floor(st.hungerAcc)
    st.hungerAcc = st.hungerAcc - n
    if pawn.Hunger > 0 then addHunger(pawn, -n) end
  end
  if st.thirstAcc >= 1 then
    local n = math.floor(st.thirstAcc)
    st.thirstAcc = st.thirstAcc - n
    if pawn.Thirsty > 0 then addThirst(pawn, -n) end
  end
end

function V.tick(S)
  local dt = V.TICK_SECONDS
  for _, p in pairs(S.players) do
    local pawn = p.pawn
    if p.loggedIn and not p.offline and valid(pawn) and valid(p.pc) then
      local st = V.stateOf(p)
      if st.pc ~= p.pc then V.sendBuffs(S, p) end
      if pawn.bDead then
        if next(st.buffs) or st.pending then clearAll(S, p, true) end
      elseif pawn.bSecondHp then
        if next(st.buffs) or st.pending then clearAll(S, p, false) end
      else
        decay(p, st, dt)
        setStatus(S, p, V.BUFF_STARVING, pawn.Hunger <= (Consts_Bs.LOW_HUNGER or 0))
        setStatus(S, p, V.BUFF_DEHYDRATED, pawn.Thirsty <= (Consts_Bs.LOW_THIRSTY or 0))
        setStatus(S, p, V.BUFF_SATED, pawn.Hunger >= V.SATED_LEVEL and pawn.Thirsty >= V.SATED_LEVEL)
        tickStatus(S, p, dt)
        tickHots(S, p)
      end
    end
  end
end

function V.apply(S, player, itemId)
  local pawn = player.pawn
  local cfg = BuffCfg:Get(V.ITEM_BUFF[itemId] or 0)
  if not cfg then return 'no effect for ' .. itemId end
  if cfg.className == 'Buff_AddHpHungerThirsty' then
    addHp(pawn, arg(cfg, 1))
    addHunger(pawn, arg(cfg, 2))
    addThirst(pawn, arg(cfg, 3))
    return string.format('ate %d: hp=%d hunger=%d thirst=%d', itemId, pawn.Hp, pawn.Hunger, pawn.Thirsty)
  end
  if cfg.className == 'Buff_AddPlayerHp' then
    addHp(pawn, arg(cfg, 1))
    local perSecond = arg(cfg, 2)
    if perSecond > 0 then
      local b = addBuff(S, player, cfg.id, V.HOT_SECONDS)
      b.perSecond, b.ticks = perSecond, V.HOT_SECONDS
    end
    return string.format('healed %d: hp=%d +%d/s', itemId, pawn.Hp, perSecond)
  end
  return 'unknown effect ' .. tostring(cfg.className)
end

function V.use(S, player, instanceId)
  local it = S.inventory.bagOf(player).items[instanceId]
  local food = it and RoleFoodCfg:Get(it.itemId)
  if not food then return nil end
  local pawn = player.pawn
  if not valid(pawn) or pawn.bDead or pawn.bSecondHp then return 'cannot use now' end
  local st = V.stateOf(player)
  local token = {instanceId = instanceId, itemId = it.itemId}
  st.pending = token
  local seconds = food.useTime > 0 and food.useTime or V.FOOD_SECONDS
  Utils.Delay({}, seconds, function()
    if st.pending ~= token then return end
    st.pending = nil
    local ok, result = pcall(function()
      if not valid(player.pawn) or player.pawn.bDead or player.pawn.bSecondHp then return 'interrupted' end
      local cur = S.inventory.bagOf(player).items[instanceId]
      if not cur or cur.itemId ~= token.itemId or cur.number <= 0 then return 'item gone' end
      S.inventory.take(S, player, instanceId, 1)
      return V.apply(S, player, token.itemId)
    end)
    S.trace('SRV use ' .. player.roleId .. ': ' .. tostring(result) .. (ok and '' or ' (error)'))
  end)
  return string.format('using %d for %.1fs', it.itemId, seconds)
end

local function isBottle(it)
  local cfg = it and ItemCfg:Get(it.itemId)
  return cfg and cfg.childType == ItemType.WaterBottle
end

local function sendBottle(S, player, it)
  local msg = SBagWaterBottleChange:New()
  msg.instanceId, msg.water = it.instanceId, it.water or 0
  S.send(player.pc, msg)
end

local function alive(player)
  local pawn = player and player.pawn
  return valid(pawn) and not pawn.bDead and not pawn.bSecondHp
end

function V.install(S)
  server = S
  local h = S.handlers
  local other = h.CUseItem
  h.CUseItem = function(player, msg)
    if not player then return end
    local ok, result = pcall(V.use, S, player, msg.instanceId)
    if ok and result == nil then
      if other then return other(player, msg) end
      return
    end
    S.trace('SRV CUseItem by ' .. player.roleId .. ': ' .. tostring(result) .. (ok and '' or ' (error)'))
  end

  function h.CCancelUseItem(player)
    if not player then return end
    local st = V.stateOf(player)
    if st.pending then
      S.trace('SRV use cancelled ' .. player.roleId .. ' item ' .. st.pending.itemId)
      st.pending = nil
    end
  end

  function h.CDrinkWater(player, msg)
    if not alive(player) then return end
    addThirst(player.pawn, msg.isFreshWater and V.RIVER_WATER or V.SEA_WATER)
    S.trace('SRV drink ' .. player.roleId .. ' fresh=' .. tostring(msg.isFreshWater) .. ' thirst=' .. player.pawn.Thirsty)
  end

  function h.CDrinkFromBottle(player, msg)
    if not alive(player) then return end
    local it = S.inventory.bagOf(player).items[msg.instanceId]
    if not isBottle(it) or (it.water or 0) <= 0 then return end
    local sip = math.min(V.BOTTLE_SIP, it.water)
    it.water = it.water - sip
    addThirst(player.pawn, V.BOTTLE_WATER * sip / V.BOTTLE_SIP)
    sendBottle(S, player, it)
    S.trace('SRV bottle drink ' .. player.roleId .. ' left=' .. it.water .. ' thirst=' .. player.pawn.Thirsty)
  end

  function h.CTakeWater(player, msg)
    if not alive(player) then return end
    local it = S.inventory.bagOf(player).items[msg.instanceId]
    if not isBottle(it) then return end
    local cap = WaterBottleCfg:Get(it.itemId)
    it.water = cap and cap.capacity or 500
    sendBottle(S, player, it)
    S.trace('SRV bottle filled ' .. player.roleId .. ' water=' .. it.water)
  end

  local function setter(field, limit)
    return function(player, value)
      local v = tonumber(value)
      if not v or not alive(player) then return 'usage: <value>' end
      player.pawn[field] = math.max(0, math.min(limit(), v))
      return field .. '=' .. player.pawn[field]
    end
  end
  S.gm.hunger = setter('Hunger', maxHunger)
  S.gm.thirst = setter('Thirsty', maxThirst)
  S.gm.hp = setter('Hp', function() return Consts_Bs.MAX_HP or 100 end)
end

function V.startTicks(S)
  Global.g_Ticker:RegisterTick(V, function()
    local ok, err = pcall(V.tick, S)
    if not ok then S.trace('SRV survival error ' .. tostring(err)) end
    return V.TICK_SECONDS * 1000
  end, V.TICK_SECONDS * 1000)
end

return V
