-- Breath under water for the replacement BS. Contract: docs/reverse-engineering/NETWORK.md, "Swimming and oxygen".
-- The client reports its head going under and back up with CSetInWater; the server owns the replicated Oxygen
-- (OnRep_Oxygen drives the HUD bar, hidden at Consts_Bs.MAX_OXYGEN). Rates are not in the client data (hypothesis).
local O = {}
O.TICK_SECONDS = 0.5
O.DRAIN_PER_SECOND = 5
O.REFILL_PER_SECOND = 25
O.DROWN_DAMAGE_PER_SECOND = 10
O.HIT_DIE_IN_WATER = 7

local function maxOxygen()
  return Consts_Bs.MAX_OXYGEN or 100
end

function O.install(S)
  function S.handlers.CSetInWater(player, msg)
    if player then player.underWater = msg.inWater and true or false end
  end
end

function O.startTicks(S)
  Global.g_Ticker:RegisterTick(O, function()
    local ok, err = pcall(O.tick, S)
    if not ok then S.trace('SRV oxygen error ' .. tostring(err)) end
    return O.TICK_SECONDS * 1000
  end, O.TICK_SECONDS * 1000)
end

function O.tick(S)
  local full, dt = maxOxygen(), O.TICK_SECONDS
  for _, p in pairs(S.players) do
    local pawn = p.pawn
    if p.loggedIn and not p.offline and UE4.UKismetSystemLibrary.IsValid(pawn) then
      if pawn.bDead then
        p.breathing, p.underWater = false, false
        if pawn.Oxygen ~= full then pawn.Oxygen = full end
      elseif not p.breathing then
        p.breathing = true
        pawn.Oxygen = full
      elseif p.underWater then
        if pawn.Oxygen > 0 then
          pawn.Oxygen = math.max(0, pawn.Oxygen - O.DRAIN_PER_SECOND * dt)
        else
          O.drown(S, p, O.DROWN_DAMAGE_PER_SECOND * dt)
        end
      elseif pawn.Oxygen < full then
        pawn.Oxygen = math.min(full, pawn.Oxygen + O.REFILL_PER_SECOND * dt)
      end
    end
  end
end

function O.drown(S, player, damage)
  if S.isGod(player) then return end
  local pawn = player.pawn
  pawn.Hp = math.max(0, pawn.Hp - damage)
  local hit = SSelfOnHit:New()
  hit.dir, hit.showDir, hit.hitType, hit.damage = Vector:New(), false, O.HIT_DIE_IN_WATER, math.floor(damage)
  S.send(player.pc, hit)
  if pawn.Hp <= 0 then
    S.trace('SRV drowned ' .. player.roleId)
    S.combat.die(S, player, {hitType = O.HIT_DIE_IN_WATER, itemId = 0})
  end
end

return O
