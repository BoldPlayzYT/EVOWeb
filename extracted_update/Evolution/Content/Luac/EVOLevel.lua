-- Player level and experience for the replacement BS. Contract: docs/reverse-engineering/NETWORK.md, "Player level and experience".
-- Levels, required experience and max HP come from PlayerLevelCfg; the experience per action is ours (no client data).
local L = {state = {}}
L.MAX_LEVEL = 50
L.EXP = {mineHit = 2, treeHit = 2, plant = 10, barrel = 10}
L.MONSTER_EXP_PER_HP, L.MONSTER_EXP_MIN, L.MONSTER_EXP_MAX = 0.1, 5, 500
-- BuffCfg 1001: at or above the world level a player gets 90% of the experience.
L.WORLD_LEVEL_RATE = 0.9

local function cfg(level)
  return PlayerLevelCfg:Get(level)
end

function L.load(data)
  L.state = type(data) == 'table' and data or {}
end

function L.collect()
  return L.state
end

function L.of(roleId)
  local key = tostring(roleId)
  local rec = L.state[key]
  if not rec then
    rec = {level = 1, exp = 0}
    L.state[key] = rec
  end
  return rec
end

function L.levelOf(player)
  local roleId = player and tonumber(player.roleId)
  if not roleId or roleId <= 0 then return 1 end
  local rec = L.state[tostring(roleId)]
  return rec and rec.level or 1
end

function L.maxHp(level)
  local row = cfg(level)
  return row and row.hp or ((Consts_Bs.MAX_HP or 100) + level - 1)
end

function L.worldLevel(S)
  local row = WorldLevelCfg:Get(S.WORLD_LEVEL_DAY or 1)
  return row and row.maxLevel or L.MAX_LEVEL
end

-- Sets MaxHp from the level; fill gives a full bar, otherwise HP is only cut down to the new cap.
function L.applyMaxHp(player, pawn, fill)
  local max = L.maxHp(L.of(player.roleId).level)
  pawn.MaxHp = max
  if fill or pawn.Hp > max then pawn.Hp = max end
end

function L.info(player)
  local rec = L.of(player.roleId)
  return rec.level, rec.exp
end

local function sendChange(S, player)
  if player.offline or not player.pc then return end
  local msg = SLevelAndExpChange:New()
  msg.level, msg.exp = L.info(player)
  S.send(player.pc, msg)
end

function L.gain(S, player, amount)
  if not player or not player.roleId or not amount or amount <= 0 then return end
  local rec = L.of(player.roleId)
  if rec.level >= L.MAX_LEVEL then return end
  if rec.level >= L.worldLevel(S) then amount = amount * L.WORLD_LEVEL_RATE end
  rec.carry = (rec.carry or 0) + amount
  local whole = math.floor(rec.carry)
  rec.carry = rec.carry - whole
  if whole <= 0 then return end
  local before = rec.level
  rec.exp = rec.exp + whole
  while rec.level < L.MAX_LEVEL and rec.exp >= cfg(rec.level).upExp do
    rec.exp = rec.exp - cfg(rec.level).upExp
    rec.level = rec.level + 1
  end
  if rec.level >= L.MAX_LEVEL then rec.exp, rec.carry = cfg(L.MAX_LEVEL).upExp, 0 end
  if rec.level ~= before then L.onLevelUp(S, player, before) end
  sendChange(S, player)
end

function L.onLevelUp(S, player, before)
  local pawn = player.pawn
  local rec = L.of(player.roleId)
  S.trace('SRV level ' .. player.roleId .. ' ' .. before .. ' -> ' .. rec.level)
  if not UE4.UKismetSystemLibrary.IsValid(pawn) then return end
  local added = L.maxHp(rec.level) - L.maxHp(before)
  pawn.MaxHp = L.maxHp(rec.level)
  if not pawn.bDead and not pawn.bSecondHp and added > 0 then pawn.Hp = math.min(pawn.MaxHp, pawn.Hp + added) end
end

function L.set(S, player, level, exp)
  local rec = L.of(player.roleId)
  rec.level = math.max(1, math.min(L.MAX_LEVEL, level))
  rec.exp = math.max(0, math.min(exp or 0, cfg(rec.level).upExp - 1))
  if rec.level >= L.MAX_LEVEL then rec.exp = cfg(L.MAX_LEVEL).upExp end
  rec.carry = 0
  if UE4.UKismetSystemLibrary.IsValid(player.pawn) then L.applyMaxHp(player, player.pawn, false) end
  sendChange(S, player)
end

function L.monsterExp(npc)
  local hp = npc.cfg and npc.cfg.maxHp or 100
  return math.max(L.MONSTER_EXP_MIN, math.min(L.MONSTER_EXP_MAX, math.floor(hp * L.MONSTER_EXP_PER_HP)))
end

-- The resource and NPC modules are wrapped here so their code stays unaware of experience.
function L.install(S)
  local R, N = S.resources, S.npc
  S.combat.levelOf = L.levelOf

  local hitMine = R.hitMine
  function R.hitMine(S_, player, obj, ...)
    local done, amount = hitMine(S_, player, obj, ...)
    if (done or 0) > 0 then L.gain(S_, player, L.EXP.mineHit) end
    return done, amount
  end

  local hitTree = R.hitTree
  function R.hitTree(S_, player, ...)
    local hit = hitTree(S_, player, ...)
    if hit then L.gain(S_, player, L.EXP.treeHit) end
    return hit
  end

  local harvest = R.harvest
  function R.harvest(S_, player, obj, ...)
    local was = obj.removed
    local result = harvest(S_, player, obj, ...)
    if not was and obj.removed then L.gain(S_, player, L.EXP.plant) end
    return result
  end

  local hitBarrel = R.hitBarrel
  function R.hitBarrel(S_, player, obj, ...)
    local alive = (obj.hp or 0) > 0
    local result = hitBarrel(S_, player, obj, ...)
    if alive and (obj.hp or 0) <= 0 then L.gain(S_, player, L.EXP.barrel) end
    return result
  end

  local die = N.die
  function N.die(S_, npc, killer, ...)
    local was = npc.dead
    local result = die(S_, npc, killer, ...)
    if not was and npc.dead and type(killer) == 'table' and killer.pawn then L.gain(S_, killer, L.monsterExp(npc)) end
    return result
  end

  function S.gm.setlevel(player, level, exp)
    local lv = tonumber(level)
    if not lv then return 'usage: <level> [exp]' end
    L.set(S, player, math.floor(lv), math.floor(tonumber(exp) or 0))
    return 'level=' .. L.of(player.roleId).level .. ' exp=' .. L.of(player.roleId).exp
  end

  function S.gm.addexp(player, amount)
    local n = tonumber(amount)
    if not n then return 'usage: <exp>' end
    L.gain(S, player, n)
    return 'level=' .. L.of(player.roleId).level .. ' exp=' .. L.of(player.roleId).exp
  end
end

return L
