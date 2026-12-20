-- Monsters for the replacement BS: damage, death, respawn and our own AI (the original behaviour trees ran on
-- the lost Server.AI.* Lua). Design and evidence: docs/reverse-engineering/NPC.md.
-- Pawns are moved by the server in small steps along the ground; montages and death go through the BP
-- multicasts of AI_Base (SendAllPlayMontage, MultiRotateTo, MultiDie). Numbers are ours unless noted.
-- SmoothSync's own sender runs on its component tick, which the game keeps at 0.5 s, so every step sends the
-- position itself (docs/reverse-engineering/npc/smoothsync-native.md). Woken pawns keep their actor and component
-- ticks off: clients play the montages and interpolate, and server-side animation measured ~40% of the AI cost.
local N = {}
N.TICK_MS = 200
-- Dormant idle NPCs (no player near enough to wake them) think only every SLEEP_EVERY ticks, staggered by id.
-- Measured on the live server (HOSTING.md, Live test load): 1146 NPCs, 106 awake, fps 21 -> 30.
N.SLEEP_EVERY = 5
N.SLOW_THINK = 0.05
N.SCAN_SECONDS = 0.5
N.RESPAWN_SECONDS = 1200
N.BOSS_RESPAWN_SECONDS = 1800
N.HIT_MONTAGE_COOLDOWN = 1.5
N.HIT_MONSTER = 10
N.FEED_ICON = 15
N.STUCK_SECONDS = 3
-- Closer than this and walkable in a straight line, a chaser always runs straight at its target.
N.CLOSE_DIRECT = 500
-- The boss bar counts bars as Hp / (cfg.maxHp / cfg.bloodBarNum) from the client config, where the banshee has
-- 2 bars. The user remembers 5 (the wiki agrees): an Hp of five bars' worth shows X5 without a client change.
N.MAX_HP = {[110102] = 1500, [310102] = 3000}
N.STEP_UP = 50
N.PROGRESS_SECONDS = 1.5
N.PROGRESS_MIN = 60
N.RETURN_SECONDS = 20
-- House doors (SystemBuildingPart/BuildingDoor components of BP_Public_* houses): Status 0 closed, 1/2 open,
-- 3 broken (the client removes the leaf and plays the break effect). The client keeps no door HP and no repair
-- delay; both are ours.
N.DOOR_CLASS = '/Game/Blueprints/SystemBuildingPart/BuildingDoor.BuildingDoor_C'
N.DOOR_HP = 150
N.DOOR_RESTORE_SECONDS = 300
N.DOOR_BROKEN = 3
-- Player trails: where each player walked in the last TRAIL_SECONDS. A chaser that cannot see its target or is
-- on another floor walks the trail, which leads through the same doors and stairs.
N.TRAIL_STEP = 100
N.TRAIL_SECONDS = 30
N.TRAIL_SAMPLE = 0.4
N.doors = N.doors or {}
N.trails = N.trails or setmetatable({}, {__mode = 'k'})

-- Exploder (AI_ExplodeZombie): the original charged with SetSpeed(600) and the Pounce montage, played the
-- explode montage and killed itself; death always explodes (BattleMgr.MonsterExplosion, effect 61).
N.EXPLODER = {
  sight = 2000, sightHeight = 500, lose = 4000, leash = 6000,
  run = 250, fast = 400, fastFrom = 1500, chargeFrom = 700, charge = 600, chargeAccel = 600,
  fuse = 220, fuseAt = 0.5, returnSpeed = 250,
  explodes = true, blastRadius = 600, blastMax = 80, blastMin = 15, blastEffect = 61,
}
N.EXPLODER.ai = 'exploder'

-- Ordinary infected (AI_Zombie): random Attacks montage, pounce (Pounce + Pounce_Attack montages, damage check at
-- 15% of the attack montage, 5 s cooldown), 20% roar at double rate, look-up montage when the target is 1.5 m
-- above, directional hit montages with a 5 s response cooldown. The walk/run speeds are the BL_ZombieMove
-- blend space samples; the original picked the blend space at random per monster.
N.ZOMBIE = {
  ai = 'melee', sight = 1500, sightHeight = 400, lose = 3000, leash = 4500, alertRadius = 800,
  gaits = {{walk = 120, alert = 200, run = 360}, {walk = 70, alert = 150, run = 320}, {walk = 30, alert = 110, run = 220}},
  reach = 130, hitReach = 170, damage = 15, doorDamage = 15, attackInterval = 2,
  pounceMin = 400, pounceMax = 800, pounceSpeed = 500, pounceReach = 250, pounceDamage = 22, pounceCooldown = 5,
  wanderRadius = 500, wanderMin = 8, wanderMax = 15, wakeRange = 6000,
  hitResponse = 5, drop = 30040,
}
N.ZOMBIE_HARD = setmetatable({damage = 19, pounceDamage = 28}, {__index = N.ZOMBIE})
-- Puker (AcidZombie): no melee. The BP's ProjectileAttacks give the spit montages (Tu_01/Tu_02), the moment the
-- projectile leaves the muzzle_server socket (DelayFire 1.37/1.5 s), a 4 s cooldown, bullet 8001
-- (B_MonsterProjectile_Acid, 20 m/s) and a 60 degree aim limit. The projectile's server hit calls
-- BattleMgr.OnMonsterNearWeaponHitActor, which the host lacks; N.monsterWeaponHit stands in for it. Damage 20 is
-- the wiki's Attack power; ranges and speeds are ours.
N.SPITTER = {}
for key, v in pairs(N.ZOMBIE) do N.SPITTER[key] = v end
N.SPITTER.sight, N.SPITTER.sightHeight, N.SPITTER.lose, N.SPITTER.leash = 2000, 500, 3500, 5000
N.SPITTER.gaits = {{walk = 70, alert = 120, run = 200}}
N.SPITTER.reach, N.SPITTER.doorDamage, N.SPITTER.pounceMin = 0, nil, math.huge
N.SPITTER.spitRange, N.SPITTER.spitHold, N.SPITTER.spitDamage, N.SPITTER.spitLead = 1800, 1200, 20, 0.5
N.SPITTER.drop = 30041
N.SPITTER_HARD = setmetatable({spitDamage = 25}, {__index = N.SPITTER})

-- Melee damage is the wiki's Attack power (Normie 15, Trooper 40, Nurser 30, Puker 20); the pounce hits 1.5x
-- and the 3xxxxx variants 1.25x, both ours.
-- Trooper (AI_Zombie005, armored): own Attacks (ArmyZombie_Attack_01/02) and blend space BL_Zombie005Move_01
-- (walk 70, run 360); the pounce montages are the ordinary ones. The wiki calls it slow for its armor, so it
-- hits less often, runs a bit slower and breaks doors faster.
N.TROOPER = setmetatable({
  gaits = {{walk = 70, alert = 140, run = 300}},
  damage = 40, attackInterval = 2.5, pounceDamage = 60, pounceCooldown = 7, doorDamage = 30, drop = 30041,
}, {__index = N.ZOMBIE})
N.TROOPER_HARD = setmetatable({damage = 50, pounceDamage = 75}, {__index = N.TROOPER})

-- Nurser (AI_Zombie006): own Attacks (NurseZombie_Attack_01/02, 20 degrees, range 10) and blend space
-- BL_Zombie006Move_01 (walk 140, run 500). The wiki stresses speed: it runs nearly half again as fast as a
-- zombie, sees and chases a little farther and swings more often.
N.NURSER = setmetatable({
  sight = 1800, lose = 3500,
  gaits = {{walk = 140, alert = 260, run = 500}},
  damage = 30, attackInterval = 1.5, pounceDamage = 45, pounceSpeed = 650, pounceCooldown = 4, drop = 30041,
}, {__index = N.ZOMBIE})
N.NURSER_HARD = setmetatable({damage = 38, pounceDamage = 56}, {__index = N.NURSER})

-- Banshee (AI_Witch). From the original Lua: sleeps in BL_Sleep and wakes with SleepEndToAttack_Montage when
-- she wakes into a fight; ScreamAttack is a cone from the ScreamAttackSocket toward the target's position at
-- the start, checked every 0.5 s for 8 ticks (skill 108); ScreamNearAttack hits around her every 0.5 s for
-- 3.5 s (skill 115) and is armed by 3 melee hits; Dodge was a lost behaviour-tree task that became ready
-- after a hit. From the user: she sits and cries, closes in with three short teleports, screams with sound
-- waves and hits with her hands. Effects as in AI_Witch.lua: NS_Zombie_Scream from the scream socket toward
-- the target (kept until the scream ends), NS_FX_NPC_017_Scream at the socket for the near scream, and
-- NS_Zombie_Dodge for the teleports. Run speed from BL_WitchMove (walk 140, run 400-700); hands deal the
-- wiki's Attack power 20;
-- respawn 30-40 min from the wiki; the scream numbers, ranges and cooldowns are ours.
N.BANSHEE = setmetatable({
  sight = 1200, sightHeight = 400, lose = 4000, leash = 5000, alertRadius = 0,
  gaits = {{walk = 140, alert = 400, run = 520}},
  reach = 150, hitReach = 200, damage = 20, attackInterval = 1.6, doorDamage = 30, pounceMin = math.huge,
  wanderMin = math.huge, wanderMax = math.huge, hitResponse = 3, drop = 30004,
  sleeps = true, cryRange = 3000, crySound = 560, turnRate = 540,
  blinkMin = 600, blinkMax = 2500, blinkCount = 3, blinkStep = 320, blinkGap = 1.0, blinkCooldown = 9,
  dodgeCooldown = 6, dodgeStep = 260, blinkSound = 566,
  blinkEffect = '/Game/Effects/FX/Scence/Characters/Zombie/NS_Zombie_Dodge.NS_Zombie_Dodge',
  screamMin = 400, screamMax = 1500, screamCooldown = 14, screamTicks = 8, screamAngle = 25, screamRange = 1600,
  screamDamage = 13, screamSound = 568,
  screamEffect = '/Game/Effects/FX/Scence/Characters/Zombie/NS_Zombie_Scream.NS_Zombie_Scream',
  nearEffect = '/Game/VFX/NiagaraSystem/Battle/Role/NPC/NS/NS_FX_NPC_017_Scream.NS_FX_NPC_017_Scream',
  nearHits = 3, nearHitRange = 300, nearRadius = 500, nearDamage = 13, nearSeconds = 3.5,
  respawnMin = 1800, respawnMax = 2400,
}, {__index = N.ZOMBIE})
N.BANSHEE_HARD = setmetatable({damage = 25, screamDamage = 16, nearDamage = 16}, {__index = N.BANSHEE})

-- Vulture (AI_Barnes). From the original Lua: the shotgun is an area check in front of the muzzle whose damage
-- falls from full at 5 m to 20% at 25 m (GetShootDamageFactor); the burning rocket (bullet 8007, crouch
-- montages A/B/C) leaves fire on the ground that burns everyone inside every 0.5 s; the barrage fires 4
-- rockets (ProjectileRocketBulletId 8008) at 30 degrees to random points within 4 m of the target, first 15 s
-- after spawn; Cure_Montage heals CureHp three times, cooldown 40 s; house doors in front break at once.
-- From the user: he walks round the house of a yellow supply room and stops for about 10 s between legs;
-- the shotgun reaches far but rarely kills; the burning rocket is thermite that goes through walls and kills
-- fast; the barrage rockets go up. HP 3000 (the wiki) is the 360000 row. The damage numbers, ranges, the
-- cure threshold, the move speeds and the steeper 60 degree barrage are ours, set on the hard side. The row
-- 360000 has the wiki's 3000 HP but no name in the client's text (the boss bar shows the key), so the spawns
-- stay 160000 (1500 HP, 5 bars, named) and take half damage.
N.VULTURE = setmetatable({
  sight = 2500, sightHeight = 600, lose = 4500, leash = 4500, alertRadius = 0,
  gaits = {{walk = 130, alert = 220, run = 330}},
  reach = 0, doorDamage = 1000, pounceMin = math.huge, hitResponse = math.huge, drop = 30049, damageTaken = 0.5,
  patrol = true, patrolMargin = 500, patrolCount = 20, patrolClear = 100, patrolRest = 10, wanderMin = 10, wanderMax = 10,
  shotRange = 2500, shotAngle = 20, shotDamage = 30, shotNear = 500, shotMin = 0.2, shotInterval = 1.3,
  shotMagazine = 6, shotReload = 2.5, holdRange = 1300,
  burnRange = 1000, burnMin = 150, burnCooldown = 9, burnHit = 30, burnDamage = 14, burnBullet = 8007, burnRadius = 300, burnTime = 4,
  barrageMin = 1000, barrageMax = 3500, barrageCooldown = 12, barrageFirst = 6, barrageCount = 4,
  barrageSpread = 400, barrageAngle = 60, rocketGravity = 1470, boomBullet = 8008, boomRadius = 400, boomDamage = 45, boomMin = 10,
  cureBelow = 0.65, cureCooldown = 40, cureFirst = 20,
  respawnMin = 1800, respawnMax = 2400,
}, {__index = N.ZOMBIE})
N.KINDS = {[110103] = N.EXPLODER, [310103] = N.EXPLODER, [110104] = N.SPITTER, [310104] = N.SPITTER_HARD,
  [110100] = N.TROOPER, [310100] = N.TROOPER_HARD, [110101] = N.NURSER, [310101] = N.NURSER_HARD,
  [110102] = N.BANSHEE, [310102] = N.BANSHEE_HARD, [160000] = N.VULTURE, [360000] = N.VULTURE}
for id = 110001, 110008 do N.KINDS[id] = N.ZOMBIE end

-- Armed humans (AI_Human, AI_MachineGunner, AI_Sniper). From the original Lua: the server fired a MapBullet
-- from the muzzle_server socket toward the target's chest inside a cone that widens with distance
-- (GetShootForward) and sent MultiShoot(bulletCfgId, muzzle, forward), whose ClientShoot spawns the client
-- bullet, the muzzle flash and the MonsterGunCfg sound; bursts of shootNum shots bulletTick apart, a magazine
-- of bulletNum and a reload; the sniper turns its AimLine laser on the target with MultiStartAim while it aims
-- and off with MultiStopAim when it fires. MapBullet and the gun numbers are server-side and lost, so the hit
-- is ours: a chance that falls with distance, with a clear line from the muzzle. From the user: snipers never
-- take a step, see far and show the laser once they see the player; captains and their men either run at the
-- player or walk up slowly aiming; machine gunners are slow but accurate and deadly from afar. Damage per hit
-- is the wiki's Attack power (machine gun bullets a third of it, rifle bullets a half); ranges, bursts,
-- accuracy and speeds are ours.
N.SHOOTER = setmetatable({
  faction = 'human', sight = 3500, sightHeight = 800, lose = 5000, leash = 4500, alertRadius = 2000,
  gaits = {{walk = 150, alert = 230, run = 420}},
  reach = 150, hitReach = 200, damage = 15, attackInterval = 2, doorDamage = 30, pounceMin = math.huge,
  wanderRadius = 400, wanderMin = 10, wanderMax = 20, hitResponse = 4,
  gunRange = 3500, gunNear = 800, gunHitNear = 0.75, gunHitFar = 0.25, burstMin = 3, burstMax = 5,
  bulletTick = 0.12, burstPauseMin = 0.8, burstPauseMax = 1.6, magazine = 30, reload = 2.5,
  rushChance = 0.5, rushHold = 700, walkHold = 1500, missSpread = 120,
  bullet = 8005,
}, {__index = N.ZOMBIE})
N.MOBBER = setmetatable({gunDamage = 6, drop = 30042}, {__index = N.SHOOTER})
N.MOB_CAPTAIN = setmetatable({gunDamage = 8, drop = 30068}, {__index = N.SHOOTER})
N.RAGER = setmetatable({gunDamage = 13, gunHitNear = 0.8, drop = 30042}, {__index = N.SHOOTER})
N.RAGE_CAPTAIN = setmetatable({gunDamage = 15, gunHitNear = 0.8, drop = 30069}, {__index = N.SHOOTER})
N.SICARIO = setmetatable({gunDamage = 20, gunHitNear = 0.85, gunHitFar = 0.35, sight = 4000, drop = 30069},
  {__index = N.SHOOTER})
N.GUNNER = setmetatable({
  sight = 4500, lose = 5500, gaits = {{walk = 80, alert = 110, run = 170}},
  gunRange = 4500, gunNear = 1500, gunHitNear = 0.8, gunHitFar = 0.4, burstMin = 15, burstMax = 25,
  bulletTick = 0.1, burstPauseMin = 1.2, burstPauseMax = 2, magazine = 100, reload = 4,
  rushChance = 0, walkHold = 2500, hitResponse = math.huge,
}, {__index = N.SHOOTER})
N.DOZER = setmetatable({gunDamage = 5, drop = 30068}, {__index = N.GUNNER})
N.PANZER = setmetatable({gunDamage = 10, drop = 30069}, {__index = N.GUNNER})
N.ZED = setmetatable({gunDamage = 10, gunHitNear = 0.85, gunHitFar = 0.45, drop = 30069}, {__index = N.GUNNER})
N.SNIPER = setmetatable({
  static = true, drop = false, sight = 12000, sightHeight = 3000, lose = 13000, alertRadius = 0, wanderMin = math.huge,
  wanderMax = math.huge, hitResponse = math.huge, reach = 0, doorDamage = nil,
  gunRange = 12000, aimTime = 2.5, reload = 3, gunHitNear = 0.95, gunHitFar = 0.7, gunNear = 2000,
}, {__index = N.SHOOTER})
N.SCOPER = setmetatable({gunDamage = 45}, {__index = N.SNIPER})
N.ELITE_SCOPER = setmetatable({gunDamage = 55, aimTime = 2.2}, {__index = N.SNIPER})
N.MAMMON = setmetatable({gunDamage = 100, aimTime = 2, gunHitFar = 0.8}, {__index = N.SNIPER})
for id, k in pairs({[120020] = N.MOBBER, [120025] = N.MOBBER, [320020] = N.MOBBER, [320025] = N.MOBBER,
  [120022] = N.MOB_CAPTAIN, [120027] = N.MOB_CAPTAIN, [320022] = N.MOB_CAPTAIN, [320027] = N.MOB_CAPTAIN,
  [120021] = N.RAGER, [120024] = N.RAGER, [120026] = N.RAGER, [320021] = N.RAGER, [320024] = N.RAGER, [320026] = N.RAGER,
  [120023] = N.RAGE_CAPTAIN, [120028] = N.RAGE_CAPTAIN, [320023] = N.RAGE_CAPTAIN, [320028] = N.RAGE_CAPTAIN,
  [140022] = N.SICARIO, [120030] = N.DOZER, [320030] = N.DOZER, [120033] = N.PANZER, [320033] = N.PANZER,
  [140021] = N.ZED, [140023] = N.ZED, [120031] = N.SCOPER, [320031] = N.SCOPER, [120032] = N.ELITE_SCOPER,
  [320032] = N.ELITE_SCOPER, [140024] = N.MAMMON}) do N.KINDS[id] = k end
for id = 310001, 310008 do N.KINDS[id] = N.ZOMBIE_HARD end

N.npcs = N.npcs or {}

local function valid(a) return a and UE4.UKismetSystemLibrary.IsValid(a) end

local function dist2d(a, b) return math.sqrt((a.X - b.X) ^ 2 + (a.Y - b.Y) ^ 2) end

local function now() return UE4.UGameplayStatics.GetRealTimeSeconds(N.S.world()) end

function N.install(S)
  N.S = S
  local R = S.resources
  if BattleMgr and not BattleMgr.DoMonsterBoomExplosion then
    function BattleMgr.DoMonsterBoomExplosion(_, monsterCfg, at)
      local k = monsterCfg and N.KINDS[monsterCfg.id]
      if k and k.boomDamage then pcall(N.rocketBoom, S, k, at) end
    end
  end
  if BattleMgr and not BattleMgr.OnMonsterNearWeaponHitActor then
    function BattleMgr.OnMonsterNearWeaponHitActor(...)
      local ok, err = pcall(N.monsterWeaponHit, S, ...)
      if not ok then S.trace('SRV npc weapon hit error ' .. tostring(err)) end
    end
  end
  local spawn = R.spawnNpc
  function R.spawnNpc(S2, n)
    local actor = spawn(S2, n)
    if actor then N.register(S2, n, actor) end
    return actor
  end
end

function N.register(S, rec, actor)
  local cfg = MonsterCfg:Get(rec.cfgId)
  local npc = {type = 'npc', actor = actor, rec = rec, cfg = cfg, hp = N.MAX_HP[rec.cfgId] or cfg.maxHp, kind = N.KINDS[rec.cfgId],
    state = 'idle', nextScan = 0, hitMontageAt = 0}
  npc.halfHeight = actor.CapsuleComponent:GetScaledCapsuleHalfHeight()
  if N.MAX_HP[rec.cfgId] then actor.Hp = npc.hp end
  if npc.kind and npc.kind.gaits then
    local count = math.min(#npc.kind.gaits, actor.BL_Moves:Length())
    npc.gaitIndex = count > 0 and math.random(1, count) or 1
    npc.gait = npc.kind.gaits[npc.gaitIndex]
    npc.nextWander = npc.kind.wanderMin == math.huge and math.huge or 0
    npc.breaksDoors = npc.kind.doorDamage ~= nil
    pcall(function()
      actor.MoveBlendSpace = actor.BL_Moves:Get(npc.gaitIndex)
      actor:FlushNetDormancy()
    end)
  end
  if npc.kind and not npc.kind.gaits then
    pcall(function()
      actor.MoveBlendSpace = actor.BL_Moves:Get(1)
      actor:FlushNetDormancy()
    end)
  end
  if npc.kind and npc.kind.sleeps then
    npc.sleeping = true
    npc.nextWander = math.huge
    pcall(function()
      actor.MoveBlendSpace = actor.BL_Sleep
      actor:FlushNetDormancy()
    end)
  end
  S.resources.objects[actor.InstanceId] = npc
  N.npcs[actor.InstanceId] = npc
  return npc
end

function N.startTicks(S)
  Global.g_Ticker:RegisterTick(N, function()
    local ok, err = pcall(N.tick, S)
    if not ok then S.trace('SRV npc tick error ' .. tostring(err)) end
    return N.TICK_MS
  end, N.TICK_MS)
end

local function wake(npc)
  if npc.awake then return end
  local a = npc.actor
  a:SetNetDormancy(UE4.ENetDormancy.DORM_Awake)
  pcall(function() a.MoveBlendSpace = a.BL_Moves:Get(npc.gaitIndex or 1) end)
  npc.awake = true
end

local function sleep(npc)
  if not npc.awake then return end
  local a = npc.actor
  a:SetActorTickEnabled(false)
  a:FlushNetDormancy()
  a:SetNetDormancy(UE4.ENetDormancy.DORM_DormantAll)
  npc.awake = false
end

local function setSpeed(npc, speed)
  if npc.speed and math.abs(npc.speed - speed) < 20 then return end
  npc.speed = speed
  pcall(function() npc.actor:SetSpeed(speed) end)
end

local function montage(npc, m, rate)
  if not m then return 0 end
  npc.actor:SendAllPlayMontage(m, rate or 1, 0)
  return m:GetPlayLength() / (rate or 1)
end

local function count(list) return list and list:Length() or 0 end

local hit = UE4.FHitResult()
local function blocked(S, from, to, ignore)
  local ignored = UE4.TArray(UE4.AActor)
  for _, a in ipairs(ignore) do ignored:Add(a) end
  UE4.UKismetSystemLibrary.LineTraceSingle(S.world(), from, to, UE4.ETraceTypeQuery.TraceTypeQuery1, false,
    ignored, UE4.EDrawDebugTrace.None, hit, true)
  return hit.bBlockingHit
end

local function groundZ(S, x, y, z, actor)
  local ignored = UE4.TArray(UE4.AActor)
  ignored:Add(actor)
  for _ = 1, 3 do
    UE4.UKismetSystemLibrary.LineTraceSingle(S.world(), UE4.FVector(x, y, z + 150), UE4.FVector(x, y, z - 600),
      UE4.ETraceTypeQuery.TraceTypeQuery1, false, ignored, UE4.EDrawDebugTrace.None, hit, true)
    if not hit.bBlockingHit then return end
    local other = hit.Actor
    if not (other and other:IsA(UE4.APawn)) then return hit.ImpactPoint.Z end
    ignored:Add(other)
  end
end

-- One step toward the goal: straight, else turned up to 135 degrees; the foot must find ground no more than a
-- step up or a drop down. Once a side is taken the chaser keeps to it for SIDE_SECONDS, so it follows the edge
-- of a car or a fence round instead of swinging back and forth in front of it. Returns the 2D distance left,
-- or nil when no way was found.
N.SIDE_SECONDS = 3
N.SIDE_PROBE = 500
local TURNS = {45, 90, 135}
local function detours(npc, t)
  local side = (npc.sideUntil and t < npc.sideUntil) and npc.side or nil
  local list = {0}
  for _, d in ipairs(TURNS) do
    if side then
      list[#list + 1] = d * side
    else
      list[#list + 1] = d
      list[#list + 1] = -d
    end
  end
  if side then
    for _, d in ipairs(TURNS) do list[#list + 1] = -d * side end
  end
  return list
end
function N.step(S, npc, goal, speed, dt, stopAt)
  local a = npc.actor
  local me = a:K2_GetActorLocation()
  local dx, dy = goal.X - me.X, goal.Y - me.Y
  local dist = math.sqrt(dx * dx + dy * dy)
  if dist <= stopAt then return dist end
  local len = math.min(speed * dt, dist - stopAt)
  local foot = me.Z - npc.halfHeight
  local base = math.atan(dy, dx)
  npc.door = nil
  local t = now()
  if not (npc.sideUntil and t < npc.sideUntil) then
    local z = foot + 60
    local straight = UE4.FVector(me.X + math.cos(base) * (len + 60), me.Y + math.sin(base) * (len + 60), z)
    if blocked(S, UE4.FVector(me.X, me.Y, z), straight, {a, npc.target and npc.target.pawn}) then
      local room = {}
      for _, sd in ipairs({1, -1}) do
        local ang = base + math.rad(45 * sd)
        blocked(S, UE4.FVector(me.X, me.Y, z), UE4.FVector(me.X + math.cos(ang) * N.SIDE_PROBE, me.Y + math.sin(ang) * N.SIDE_PROBE, z), {a, npc.target and npc.target.pawn})
        room[sd] = hit.bBlockingHit and hit.Distance or N.SIDE_PROBE
      end
      npc.side, npc.sideUntil = room[1] >= room[-1] and 1 or -1, t + N.SIDE_SECONDS
    end
  end
  for _, d in ipairs(detours(npc, t)) do
    local ang = base + math.rad(d)
    local nx, ny = me.X + math.cos(ang) * len, me.Y + math.sin(ang) * len
    local knee = UE4.FVector(me.X, me.Y, foot + 60)
    local ahead = UE4.FVector(me.X + math.cos(ang) * (len + 60), me.Y + math.sin(ang) * (len + 60), foot + 60)
    local isBlocked = blocked(S, knee, ahead, {a, npc.target and npc.target.pawn})
    if isBlocked and d == 0 and npc.breaksDoors and npc.state == 'chase' then
      local door = N.closedDoor(hit.Component)
      if door then
        npc.door = door
        return nil
      end
    end
    local gz
    if isBlocked then
      gz = groundZ(S, nx, ny, foot, a)
      if gz and gz - foot > 5 and gz - foot < N.STEP_UP then
        local ignore = {a, npc.target and npc.target.pawn}
        local up, head = gz + 50, gz + npc.halfHeight * 2 - 10
        isBlocked = blocked(S, UE4.FVector(me.X, me.Y, up), UE4.FVector(ahead.X, ahead.Y, up), ignore)
          or blocked(S, UE4.FVector(me.X, me.Y, head), UE4.FVector(ahead.X, ahead.Y, head), ignore)
      end
    end
    if not isBlocked then
      gz = gz or groundZ(S, nx, ny, foot, a)
      if gz and math.abs(gz - foot) < 80 then
        local pos = UE4.FVector(nx, ny, gz + npc.halfHeight)
        local want = math.deg(ang)
        local yaw = want
        local rate = npc.kind and npc.kind.turnRate
        if rate and npc.yaw then
          local diff = (want - npc.yaw + 180) % 360 - 180
          local turn = rate * dt
          yaw = math.abs(diff) > turn and npc.yaw + (diff > 0 and turn or -turn) or want
        end
        npc.yaw = yaw
        a:K2_SetActorLocationAndRotation(pos, UE4.FRotator(0, yaw, 0), false, nil, false)
        a.SmoothSyncComponent:ServerSendPosToEveryone(pos, true)
        npc.stuckSince = nil
        if d ~= 0 then npc.side, npc.sideUntil = d > 0 and 1 or -1, t + N.SIDE_SECONDS end
        N.rememberPath(npc, pos)
        return dist - len
      end
    end
  end
  npc.stuckSince = npc.stuckSince or now()
  return nil
end

local function canTarget(S, p)
  return p and p.loggedIn and not p.offline and valid(p.pawn) and not p.pawn.bDead and not S.isGod(p)
end

local function sees(S, npc, p, range, height)
  local me = npc.actor:K2_GetActorLocation()
  local there = p.pawn:K2_GetActorLocation()
  if math.abs(there.Z - me.Z) > height or dist2d(me, there) > range then return false end
  local eye = UE4.FVector(me.X, me.Y, me.Z + npc.halfHeight * 0.7)
  local head = UE4.FVector(there.X, there.Y, there.Z + 60)
  return not blocked(S, eye, head, {npc.actor, p.pawn})
end

function N.tick(S)
  local t = now()
  local dt = math.min(0.3, t - (N.lastTick or t - N.TICK_MS / 1000))
  N.lastTick = t
  N.recordTrails(S, t)
  N.tickNo = (N.tickNo or 0) + 1
  for id, npc in pairs(N.npcs) do
    if not valid(npc.actor) then
      N.npcs[id] = nil
    elseif npc.kind and not npc.dead then
      local idle = not npc.awake and (npc.state == 'idle' or npc.state == 'wander')
      if not idle or (N.tickNo + id) % N.SLEEP_EVERY == 0 then
        local t0 = os.clock()
        local ok, err = pcall(function()
          if npc.cfg and npc.cfg.type == 1 then N.markTick(S, npc, t) end
          N.think(S, npc, t, idle and dt * N.SLEEP_EVERY or dt)
        end)
        if not ok then N.report(S, 'error', npc, err) end
        local spent = os.clock() - t0
        if spent > N.SLOW_THINK then N.report(S, 'slow', npc, string.format('%.0f ms', spent * 1000)) end
      end
    end
  end
end

-- One line per kind of problem and NPC kind a minute, so a failing or slow NPC is visible without flooding.
N.reported = N.reported or {}
function N.report(S, what, npc, detail)
  local key = what .. (npc.rec and npc.rec.cfgId or 0)
  local t = now()
  if t < (N.reported[key] or 0) then return end
  N.reported[key] = t + 60
  S.trace(string.format('SRV npc %s %d (%s) state=%s: %s', what, npc.actor.InstanceId, tostring(npc.rec and npc.rec.cfgId), tostring(npc.state), tostring(detail)))
end

function N.think(S, npc, t, dt)
  if npc.kind.ai == 'melee' then return N.thinkMelee(S, npc, t, dt) end
  local k = npc.kind
  local a = npc.actor
  if npc.state == 'idle' then
    if t < npc.nextScan then return end
    npc.nextScan = t + N.SCAN_SECONDS
    for _, p in pairs(S.loggedInPlayers()) do
      if canTarget(S, p) and sees(S, npc, p, k.sight, k.sightHeight) then
        N.aggro(S, npc, p)
        return
      end
    end
  elseif npc.state == 'roar' then
    if t >= npc.until_ then npc.state = 'chase' end
  elseif npc.state == 'chase' then
    local p = npc.target
    if not canTarget(S, p) then return N.goHome(S, npc) end
    local me, there = a:K2_GetActorLocation(), p.pawn:K2_GetActorLocation()
    local home = UE4.FVector(npc.rec.x, npc.rec.y, npc.rec.z)
    local dist = dist2d(me, there)
    if dist > k.lose or dist2d(me, home) > k.leash then return N.goHome(S, npc) end
    if dist <= k.fuse then return N.fuse(S, npc) end
    local speed
    if dist <= k.chargeFrom then
      if not npc.charging then
        npc.charging, npc.chargeSpeed, npc.loopAt = true, k.fast, 0
      end
      npc.chargeSpeed = math.min(k.charge, npc.chargeSpeed + k.chargeAccel * dt)
      speed = npc.chargeSpeed
      if t >= npc.loopAt then npc.loopAt = t + montage(npc, a.Pounce_Montage) * 0.9 end
    else
      npc.charging = false
      local f = math.max(0, math.min(1, (k.fastFrom - dist) / (k.fastFrom - k.chargeFrom)))
      speed = k.run + (k.fast - k.run) * f
    end
    setSpeed(npc, speed)
    N.step(S, npc, there, speed, dt, k.fuse - 20)
    if npc.stuckSince and t - npc.stuckSince > N.STUCK_SECONDS then N.goHome(S, npc) end
  elseif npc.state == 'fuse' then
    if t >= npc.until_ then N.die(S, npc, npc.lastAttacker) end
  elseif npc.state == 'home' then
    local home = UE4.FVector(npc.rec.x, npc.rec.y, npc.rec.z)
    local left = N.step(S, npc, home, k.returnSpeed, dt, 80)
    if (left and left <= 80) or t - npc.homeSince > N.RETURN_SECONDS then
      local pos = UE4.FVector(home.X, home.Y, home.Z + 100)
      a:K2_SetActorLocationAndRotation(pos, UE4.FRotator(0, npc.rec.yaw or 0, 0), false, nil, true)
      a.SmoothSyncComponent:ServerSendResetPosToEveryone(pos, false)
      setSpeed(npc, 0)
      npc.state, npc.target, npc.nextScan = 'idle', nil, t + 2
      sleep(npc)
    end
  end
end


-- The way back: a chaser records where it walked and returns along it in reverse, so it leaves a house through
-- the door it came in by.
N.PATH_STEP = 100
N.PATH_MAX = 400
function N.rememberPath(npc, pos)
  if npc.retrace or (npc.state ~= 'chase' and npc.state ~= 'pounce') then return end
  local path = npc.path
  if not path then
    path = {}
    npc.path = path
  end
  local last = path[#path]
  if not last or (last.X - pos.X) ^ 2 + (last.Y - pos.Y) ^ 2 + (last.Z - pos.Z) ^ 2 > N.PATH_STEP ^ 2 then
    if #path >= N.PATH_MAX then table.remove(path, 1) end
    path[#path + 1] = {X = pos.X, Y = pos.Y, Z = pos.Z}
  end
end

-- Doors ---------------------------------------------------------------------------------------------------

function N.closedDoor(comp)
  if not comp then return nil end
  N.doorClass = N.doorClass or UE4.UClass.Load(N.DOOR_CLASS)
  local ok, isDoor = pcall(function() return comp:IsA(N.doorClass) end)
  if ok and isDoor and comp.Status == 0 then return comp end
end

local function flushDoor(comp)
  pcall(function() local o = comp:GetOwner() o:FlushNetDormancy() o:ForceNetUpdate() end)
end

function N.hitDoor(S, comp, damage)
  if not valid(comp) or comp.Status ~= 0 then return end
  local d = N.doors[comp]
  if not d then
    d = {hp = N.DOOR_HP}
    N.doors[comp] = d
  end
  d.hp = d.hp - damage
  if d.hp > 0 then return end
  comp.Status = N.DOOR_BROKEN
  comp:SetCollisionEnabled(UE4.ECollisionEnabled.NoCollision)
  flushDoor(comp)
  S.trace('SRV door broken by monsters')
  Utils.Delay({}, N.DOOR_RESTORE_SECONDS, function()
    N.doors[comp] = nil
    if valid(comp) and comp.Status == N.DOOR_BROKEN then
      comp.Status = 0
      comp:SetCollisionEnabled(UE4.ECollisionEnabled.QueryAndPhysics)
      flushDoor(comp)
    end
  end)
end

-- Trails --------------------------------------------------------------------------------------------------

function N.recordTrails(S, t)
  if t < (N.trailAt or 0) then return end
  N.trailAt = t + N.TRAIL_SAMPLE
  for _, p in pairs(S.loggedInPlayers()) do
    if valid(p.pawn) and not p.pawn.bDead then
      local trail = N.trails[p]
      if not trail then
        trail = {}
        N.trails[p] = trail
      end
      local l = p.pawn:K2_GetActorLocation()
      local last = trail[#trail]
      if not last or (last.X - l.X) ^ 2 + (last.Y - l.Y) ^ 2 + (last.Z - l.Z) ^ 2 > N.TRAIL_STEP ^ 2 then
        trail[#trail + 1] = {X = l.X, Y = l.Y, Z = l.Z, t = t}
      end
      while #trail > 0 and t - trail[1].t > N.TRAIL_SECONDS do table.remove(trail, 1) end
    end
  end
end

-- Where to run: straight at the target while it has been seen on the same floor for a second, else along its
-- trail. Trail points are followed by time (the oldest ones are dropped, so indices would shift); at the end
-- of the trail the chaser runs straight at the target. When the trail leaves the floor in a way the chaser
-- cannot walk (the player vaulted a railing), the chaser retraces its own path until it is on the target's
-- floor, then picks the newest trail point it can see there. When it makes no headway on the same floor (the
-- player left through a window), it retraces its path (out through the door it came in by) until it can walk
-- straight to the target.
function N.chaseGoal(S, npc, p, t)
  local a = npc.actor
  local me, there = a:K2_GetActorLocation(), p.pawn:K2_GetActorLocation()
  if dist2d(me, there) < N.CLOSE_DIRECT and math.abs(there.Z - me.Z) < 150 and t >= (npc.closeAt or 0) then
    npc.closeAt = t + 0.3
    npc.closeWalk = N.walkable(S, npc, p)
  end
  if npc.closeWalk and dist2d(me, there) < N.CLOSE_DIRECT then
    npc.trailT, npc.retrace, npc.route, npc.progress = nil, false, nil, nil
    npc.directSince = npc.directSince or t - 1
    return there
  end
  npc.closeWalk = nil
  if t >= (npc.losAt or 0) then
    npc.losAt = t + 0.5
    if t >= (npc.noDirectUntil or 0) and math.abs(there.Z - me.Z) < 150 and sees(S, npc, p, npc.kind.lose, 150) then
      npc.directSince = npc.directSince or t
    else
      npc.directSince = nil
    end
  end
  if npc.route then
    local r = npc.route
    while r.i <= #r and dist2d(me, r[r.i]) < 80 do r.i = r.i + 1 end
    if r.i > #r or t > r.until_ then
      N.dropRoute(S, npc, r.i > #r and 'done' or 'timeout')
      if N.walkable(S, npc, p) then npc.directSince = t - 1 end
    else
      return r[r.i]
    end
  end
  if npc.retrace then
    local path = npc.path
    while path and #path > 0 and dist2d(me, path[#path]) < 80 do path[#path] = nil end
    local done = not path or #path == 0
    if not done and npc.retraceMode == 'floor' then
      done = math.abs(there.Z - me.Z) < 150
    elseif not done and t >= (npc.clearAt or 0) then
      npc.clearAt = t + 0.5
      local resume
      if N.walkable(S, npc, p) then
        done, npc.directSince = true, t - 1
      else
        resume = N.reachableTrail(S, npc, p, npc.stallT or 0)
        done = resume ~= nil
      end
      npc.resumeT = resume
    end
    if done then
      npc.retrace, npc.trailT, npc.progress, npc.resumeT = false, npc.resumeT, nil, nil
    else
      local q = path[#path]
      return UE4.FVector(q.X, q.Y, q.Z)
    end
  end
  local trail = N.trails[p]
  if npc.trailT then
    if npc.directSince and t - npc.directSince >= 1 then npc.trailT = nil end
  elseif not npc.directSince and trail and #trail > 0 then
    npc.trailT = N.pickTrail(S, npc, trail, me)
  end
  if not npc.trailT or not trail then return there end
  local foot = me.Z - npc.halfHeight
  for _, q in ipairs(trail) do
    if q.t > npc.trailT then
      if dist2d(me, q) < 80 and math.abs(q.Z - foot - 90) < 200 then
        npc.trailT = q.t
      else
        return UE4.FVector(q.X, q.Y, q.Z)
      end
    end
  end
  return there
end

-- Headway check every PROGRESS_SECONDS: along a trail the followed point must change, straight at the target
-- the distance must shrink by PROGRESS_MIN, unless the target can be walked to.
function N.noProgress(S, npc, goal, trailing, t)
  local mark = trailing and npc.trailT or dist2d(npc.actor:K2_GetActorLocation(), goal)
  local pr = npc.progress
  if not pr or t - pr.t >= N.PROGRESS_SECONDS + 1 then
    npc.progress = {t = t, mark = mark}
    return false
  end
  if t - pr.t < N.PROGRESS_SECONDS then return false end
  npc.progress = {t = t, mark = mark}
  if trailing then return mark == pr.mark end
  if pr.mark - mark < N.PROGRESS_MIN and mark > npc.kind.reach + 50 and not N.walkable(S, npc, npc.target) then return 'direct' end
end

-- Seen but out of reach (through a window): stop running straight at the target for a while and follow its
-- trail from the nearest point, which leads round through the way it went.
N.TRAIL_AROUND_SECONDS = 6
function N.trailAround(S, npc, t)
  local trail = N.trails[npc.target]
  if not trail or #trail == 0 then return end
  local me = npc.actor:K2_GetActorLocation()
  local best, bd
  for i = #trail, 1, -1 do
    local q = trail[i]
    local d = (q.X - me.X) ^ 2 + (q.Y - me.Y) ^ 2 + ((q.Z - me.Z) * 2) ^ 2
    if not bd or d < bd then best, bd = q, d end
  end
  npc.trailT, npc.directSince, npc.noDirectUntil, npc.progress = best.t - 0.001, nil, t + N.TRAIL_AROUND_SECONDS, nil
  S.trace(string.format('SRV npc %d trail around from %.0f cm', npc.actor.InstanceId, math.sqrt(bd)))
end

function N.startRetrace(S, npc, mode)
  npc.retrace, npc.retraceMode, npc.stuckSince, npc.progress, npc.clearAt = true, mode, nil, nil, now() + 1
  npc.stallT, npc.resumeT = npc.trailT, nil
  S.trace(string.format('SRV npc %d retrace %s path=%d', npc.actor.InstanceId, mode, #npc.path))
end

-- A trail point newer than the one the chaser got stuck on that it can walk to straight; checks the newest few.
function N.reachableTrail(S, npc, p, after)
  local trail = N.trails[p]
  if not trail then return end
  local me = npc.actor:K2_GetActorLocation()
  local z = me.Z - npc.halfHeight + 40
  local checks = 0
  for i = #trail, 1, -1 do
    local q = trail[i]
    if q.t <= after or checks >= 4 then return end
    if math.abs(q.Z - me.Z) < 60 then
      checks = checks + 1
      if not blocked(S, UE4.FVector(me.X, me.Y, z), UE4.FVector(q.X, q.Y, q.Z - 50), {npc.actor, p.pawn}) then return q.t - 0.001 end
    end
  end
end

-- Doors as a way round: when the target is under a roof and cannot be walked to straight (seen through a
-- window, or its trail leads through one), the chaser goes to the door of that house nearest to itself, breaks
-- it if closed and goes in; when the chaser is the one inside, it leaves through the nearest door of its house.
N.ROUTE_SECONDS = 40
N.ROUTE_HOUSE = 1500
N.CUTOFF_RANGE = 1000
N.CUTOFF_SECONDS = 0.8
N.BAD_DOOR_SECONDS = 30
N.ROUTE_COOLDOWN = 2
N.DOOR_JOIN = 220
N.ROUTE_MOVE_MIN = 150

function N.allDoors(S)
  if N.doorList then return N.doorList end
  local list = {}
  N.doorClass = N.doorClass or UE4.UClass.Load(N.DOOR_CLASS)
  local arr = UE4.TArray(UE4.AActor)
  UE4.UGameplayStatics.GetAllActorsOfClass(S.world(), UE4.AActor, arr)
  for i = 1, arr:Length() do
    local comps = arr:Get(i):K2_GetComponentsByClass(N.doorClass)
    for j = 1, comps:Length() do
      local c = comps:Get(j)
      local l = c:K2_GetComponentLocation()
      list[#list + 1] = {comp = c, owner = arr:Get(i), X = l.X, Y = l.Y, Z = l.Z}
    end
  end
  N.doorList = list
  S.trace('SRV npc doors indexed ' .. #list)
  return list
end

-- How closed in a spot is: the number of eight knee-height directions (below the window sills) that hit a wall
-- within ENCLOSED_RANGE. Inside a house is under a roof with at least ENCLOSED_MIN walls; broken doors and
-- doorways leave a room partly open, a porch has a roof but fewer walls.
N.ENCLOSED_RANGE = 2000
N.ENCLOSED_MIN = 6
local function walls(S, at, ignore)
  local n = 0
  local from = UE4.FVector(at.X, at.Y, at.Z - 50)
  for i = 0, 7 do
    local ang = i * math.pi / 4
    local to = UE4.FVector(at.X + math.cos(ang) * N.ENCLOSED_RANGE, at.Y + math.sin(ang) * N.ENCLOSED_RANGE, at.Z - 50)
    if blocked(S, from, to, ignore) then n = n + 1 end
  end
  return n
end

local function enclosed(S, at, ignore)
  return blocked(S, UE4.FVector(at.X, at.Y, at.Z + 100), UE4.FVector(at.X, at.Y, at.Z + 1500), ignore)
    and walls(S, at, ignore) >= N.ENCLOSED_MIN
end

local function nearestDoor(S, at, maxDist)
  local best, bd
  for _, d in ipairs(N.allDoors(S)) do
    local dd = (d.X - at.X) ^ 2 + (d.Y - at.Y) ^ 2 + ((d.Z - at.Z) * 2) ^ 2
    if dd < maxDist ^ 2 and (not bd or dd < bd) then best, bd = d, dd end
  end
  return best
end

-- The two standing points on either side of a door, on the axis that passes through it (the other axis runs
-- into the wall).
function N.doorSides(S, d, actor)
  if d.sides then return d.sides end
  local c = d.comp
  local base = d.Z
  local z = base + 60
  local axes = {c:GetForwardVector(), c:GetRightVector()}
  for _, v in ipairs(axes) do
    local a = UE4.FVector(d.X + v.X * 110, d.Y + v.Y * 110, z)
    local b = UE4.FVector(d.X - v.X * 110, d.Y - v.Y * 110, z)
    local ignore = {actor}
    local free = not blocked(S, a, b, ignore) or hit.Component == c
    if free then
      local ga, gb = groundZ(S, a.X, a.Y, base, actor), groundZ(S, b.X, b.Y, base, actor)
      if ga and gb then
        local sa, sb = UE4.FVector(a.X, a.Y, ga + 90), UE4.FVector(b.X, b.Y, gb + 90)
        local wa, wb = walls(S, sa, {actor}), walls(S, sb, {actor})
        d.sides = {sa, sb, inner = wa > wb and 1 or wb > wa and 2 or nil}
        return d.sides
      end
    end
  end
end

function N.startRoute(S, npc, p, t)
  local me, there = npc.actor:K2_GetActorLocation(), p.pawn:K2_GetActorLocation()
  if t < (npc.routeReady or 0) then return false end
  local inside = enclosed(S, there, {p.pawn, npc.actor})
  local selfInside = enclosed(S, me, {p.pawn, npc.actor})
  if inside == selfInside then
    npc.routeReady = t + 1
    return false
  end
  local anchor = inside and there or me
  local home = nearestDoor(S, anchor, N.ROUTE_HOUSE)
  if not home then return false end
  npc.badDoors = npc.badDoors or {}
  local best, bs, bsides
  for _, d in ipairs(N.allDoors(S)) do
    if d.owner == home.owner and t >= (npc.badDoors[d.comp] or 0) and math.abs(d.Z - anchor.Z) < 250 then
      local sides = N.doorSides(S, d, npc.actor)
      if sides then
        local score = dist2d(me, d) + (inside and 0 or dist2d(d, there))
        if not bs or score < bs then best, bs, bsides = d, score, sides end
      end
    end
  end
  if not best then return false end
  local near, far = bsides[1], bsides[2]
  if bsides.inner then
    local innerSide, outerSide = bsides[bsides.inner], bsides[3 - bsides.inner]
    if inside then near, far = outerSide, innerSide else near, far = innerSide, outerSide end
  elseif dist2d(me, far) < dist2d(me, near) then
    near, far = far, near
  end
  npc.route = {near, far, i = 1, door = best.comp, until_ = t + N.ROUTE_SECONDS}
  npc.trailT, npc.directSince, npc.progress, npc.unwalkSince, npc.retrace = nil, nil, nil, nil, false
  S.trace(string.format('SRV npc %d door route %s %.0f cm away (%s)', npc.actor.InstanceId, best.comp:GetName(), dist2d(me, best), inside and 'target inside' or 'self inside'))
  return true
end

function N.dropRoute(S, npc, why)
  local r = npc.route
  if not r then return end
  if why ~= 'done' then
    npc.badDoors = npc.badDoors or {}
    npc.badDoors[r.door] = now() + N.BAD_DOOR_SECONDS
  end
  npc.route, npc.trailT, npc.progress, npc.unwalkSince = nil, nil, nil, nil
  npc.routeReady = now() + N.ROUTE_COOLDOWN
  S.trace(string.format('SRV npc %d door route %s', npc.actor.InstanceId, why))
end

N.ROUTE_STALL_SECONDS = 5
function N.routeStalled(npc, left, t)
  local r = npc.route
  local here = npc.actor:K2_GetActorLocation()
  if not r.best or r.leg ~= r.i or left < 120 then
    r.best, r.bestAt, r.leg = here, t, r.i
    return false
  end
  if t - r.bestAt < N.ROUTE_STALL_SECONDS then return false end
  local moved = dist2d(here, r.best)
  r.best, r.bestAt = here, t
  return moved < N.ROUTE_MOVE_MIN
end

-- Running straight at a target it sees but cannot walk to (a wall or a window sill between them).
function N.cutOff(S, npc, p, dist, t)
  if t < (npc.cutAt or 0) then return false end
  npc.cutAt = t + 0.4
  if dist > N.CUTOFF_RANGE or N.walkable(S, npc, p) then
    npc.unwalkSince = nil
    return false
  end
  npc.unwalkSince = npc.unwalkSince or t
  return t - npc.unwalkSince >= N.CUTOFF_SECONDS
end

-- The target is on this floor and nothing blocks a straight walk at knee height.
function N.walkable(S, npc, p)
  local me, there = npc.actor:K2_GetActorLocation(), p.pawn:K2_GetActorLocation()
  if math.abs(there.Z - me.Z) >= 150 then return false end
  local foot = me.Z - npc.halfHeight
  local z = foot + 40
  return not blocked(S, UE4.FVector(me.X, me.Y, z), UE4.FVector(there.X, there.Y, there.Z - 50), {npc.actor, p.pawn})
end

-- The newest trail point on the chaser's floor that it can see; else the nearest one.
function N.pickTrail(S, npc, trail, me)
  local eye = UE4.FVector(me.X, me.Y, me.Z + npc.halfHeight * 0.5)
  local checks = 0
  for i = #trail, 1, -1 do
    local q = trail[i]
    if math.abs(q.Z - me.Z) < 150 then
      checks = checks + 1
      if not blocked(S, eye, UE4.FVector(q.X, q.Y, q.Z + 30), {npc.actor, npc.target and npc.target.pawn}) then
        return q.t - 0.001
      end
      if checks >= 6 then break end
    end
  end
  local best, bd
  for i = #trail, 1, -1 do
    local q = trail[i]
    local d = (q.X - me.X) ^ 2 + (q.Y - me.Y) ^ 2 + ((q.Z - me.Z) * 2) ^ 2
    if not bd or d < bd then best, bd = q, d end
  end
  return best.t - 0.001
end

local function home(npc) return UE4.FVector(npc.rec.x, npc.rec.y, npc.rec.z) end

-- A patroller is leashed to its patrol points (AI_Barnes:IsOutChaseRange), others to their home.
function N.leashed(npc, me)
  local leash = npc.kind.leash
  if npc.patrolPts then
    for _, q in ipairs(npc.patrolPts) do
      if dist2d(me, q) < leash then return false end
    end
    return true
  end
  return dist2d(me, home(npc)) > leash
end

local function nearestPlayer(S, at)
  local best, bd
  for _, p in pairs(S.loggedInPlayers()) do
    if valid(p.pawn) then
      local d = dist2d(at, p.pawn:K2_GetActorLocation())
      if not bd or d < bd then best, bd = p, d end
    end
  end
  return best, bd
end

local function face(npc, there)
  local a = npc.actor
  local me = a:K2_GetActorLocation()
  npc.yaw = math.deg(math.atan(there.Y - me.Y, there.X - me.X))
  a:K2_SetActorRotation(UE4.FRotator(0, npc.yaw, 0), false)
  a:MultiRotateTo(there)
end

local function inFront(npc, there, reach, angle)
  local a = npc.actor
  local me = a:K2_GetActorLocation()
  if dist2d(me, there) > reach or math.abs(there.Z - me.Z) > 150 then return false end
  local f = a:GetActorForwardVector()
  local dx, dy = there.X - me.X, there.Y - me.Y
  local len = math.sqrt(dx * dx + dy * dy)
  if len < 1 then return true end
  local cos = (f.X * dx + f.Y * dy) / (math.sqrt(f.X * f.X + f.Y * f.Y) * len)
  return cos >= math.cos(math.rad(angle))
end

local function strike(S, npc, p, damage)
  local at = npc.actor:K2_GetActorLocation()
  local hitPos = Vector:New()
  hitPos.x, hitPos.y, hitPos.z = at.X, at.Y, at.Z
  S.combat.damagePlayer(S, p, p, damage, 0, false, 'spine', hitPos, N.monsterCause(npc))
end

-- States: idle / wander (near home, only while a player is within wakeRange), roar, chase, attack, pounce,
-- pounceAttack, lookup, stun (hit montage), home.
function N.thinkMelee(S, npc, t, dt)
  local k, a, g = npc.kind, npc.actor, npc.gait
  if npc.sleeping then N.cry(S, npc, t) end
  if npc.fires then N.burnTick(S, npc, t) end
  local state = npc.state
  if state == 'idle' or state == 'wander' then
    if t >= npc.nextScan then
      npc.nextScan = t + N.SCAN_SECONDS
      for _, p in pairs(S.loggedInPlayers()) do
        if canTarget(S, p) and sees(S, npc, p, k.sight, k.sightHeight) then return N.aggro(S, npc, p) end
      end
      local _, near = nearestPlayer(S, a:K2_GetActorLocation())
      if not near or near > k.wakeRange then
        if state == 'wander' then
          npc.state = 'idle'
          setSpeed(npc, 0)
        end
        sleep(npc)
        return
      end
    end
    if state == 'idle' and t >= npc.nextWander then
      npc.nextWander = t + k.wanderMin + math.random() * (k.wanderMax - k.wanderMin)
      if k.patrol then
        npc.wanderGoal = N.nextPatrol(S, npc)
      else
        local ang, r = math.random() * 2 * math.pi, k.wanderRadius * math.sqrt(math.random())
        local h = home(npc)
        npc.wanderGoal = UE4.FVector(h.X + math.cos(ang) * r, h.Y + math.sin(ang) * r, h.Z)
      end
      wake(npc)
      setSpeed(npc, g.walk)
      npc.state, npc.until_, npc.stuckSince, npc.legBest = 'wander', t + (k.patrol and 60 or 10), nil, nil
    elseif state == 'wander' then
      local left = N.step(S, npc, npc.wanderGoal, g.walk, dt, 60)
      local stalled = false
      if k.patrol and left then
        if not npc.legBest or left < npc.legBest - 50 then npc.legBest, npc.legBestAt = left, t end
        stalled = t - npc.legBestAt > 4
      end
      if (left and left <= 60) or npc.stuckSince or stalled or t >= npc.until_ then
        npc.legBest = nil
        setSpeed(npc, 0)
        npc.state, npc.stuckSince = 'idle', nil
        if k.patrol then npc.nextWander = t + k.patrolRest end
        local n = count(a.LookRoundMontages)
        if n > 0 and math.random() < 0.4 then montage(npc, a.LookRoundMontages:Get(math.random(1, n))) end
      end
    end
  elseif state == 'roar' or state == 'stun' or state == 'lookup' then
    if t >= npc.until_ then npc.state = 'chase' end
  elseif state == 'chase' then
    local p = npc.target
    if not canTarget(S, p) then return N.goHome(S, npc) end
    local me, there = a:K2_GetActorLocation(), p.pawn:K2_GetActorLocation()
    local dist = dist2d(me, there)
    if dist > k.lose or N.leashed(npc, me) then return N.goHome(S, npc) end
    local dz = there.Z - me.Z
    local goal = N.chaseGoal(S, npc, p, t)
    local trailing = goal ~= there
    if not trailing and dist <= k.reach + 60 and dz > 150 then
      setSpeed(npc, 0)
      face(npc, there)
      local n = count(a.Look_Up_Montages)
      npc.state, npc.until_ = 'lookup', t + (n > 0 and montage(npc, a.Look_Up_Montages:Get(math.random(1, n))) or 1)
      return
    elseif not trailing and dist <= k.reach + 60 and dz < -200 then
      setSpeed(npc, 0)
      npc.state, npc.until_ = 'stun', t + 1
      return
    end
    if k.spitRange and N.spitDecision(S, npc, p, there, dist, dz, t) then return end
    if k.blinkCount and N.bansheeSkills(S, npc, p, there, dist, dz, t) then return end
    if k.shotRange and N.vultureSkills(S, npc, p, there, dist, dz, t) then return end
    if k.gunRange and N.shooterSkills(S, npc, p, there, dist, dz, t) then return end
    if dist <= k.reach and math.abs(dz) <= 150 and count(a.Attacks) > 0 then
      if t >= (npc.attackReady or 0) then return N.meleeAttack(S, npc, p, t) end
      setSpeed(npc, 0)
      if t >= (npc.faceAt or 0) then
        npc.faceAt = t + 0.5
        face(npc, there)
      end
      return
    end
    if not trailing and dist >= k.pounceMin and dist <= k.pounceMax and math.abs(dz) < 100 and t >= (npc.pounceReady or 0)
      and a.Pounce_Montage and sees(S, npc, p, k.pounceMax + 50, 150) then
      setSpeed(npc, k.pounceSpeed)
      face(npc, there)
      montage(npc, a.Pounce_Montage)
      npc.state, npc.until_, npc.stuckSince = 'pounce', t + 1.5, nil
      return
    end
    local speed = math.min(g.run, g.alert + (g.run - g.alert) * math.min(1, (t - (npc.chaseSince or t)) / 1.5))
    if npc.speedCap then speed = math.min(speed, npc.speedCap) end
    setSpeed(npc, speed)
    N.step(S, npc, goal, speed, dt, trailing and 0 or k.reach - 20)
    if npc.door then return N.startDoor(S, npc, t) end
    if npc.route and npc.breaksDoors then
      local door = N.closedDoor(npc.route.door)
      if door and dist2d(me, door:K2_GetComponentLocation()) < N.DOOR_JOIN then
        npc.door = door
        return N.startDoor(S, npc, t)
      end
    end
    if npc.route then
      if N.routeStalled(npc, dist2d(me, goal), t) then N.dropRoute(S, npc, 'stalled') end
    elseif not npc.retrace then
      local stuckFor = npc.stuckSince and t - npc.stuckSince or 0
      local hasPath = npc.path and #npc.path > 0
      local ledge = trailing and goal.Z - 90 < me.Z - npc.halfHeight - 80
      if ledge and stuckFor > 0.6 and hasPath then
        N.startRetrace(S, npc, 'floor')
      else
        local stalled = N.noProgress(S, npc, goal, trailing, t) or (trailing and stuckFor > 1.5)
        if not stalled and not trailing and N.cutOff(S, npc, p, dist, t) then stalled = 'direct' end
        if stalled and not N.startRoute(S, npc, p, t) then
          if stalled == 'direct' then
            N.trailAround(S, npc, t)
          elseif hasPath then
            N.startRetrace(S, npc, 'clear')
          end
        end
      end
    end
    if npc.stuckSince and t - npc.stuckSince > N.STUCK_SECONDS then N.goHome(S, npc) end
  elseif state == 'door' then
    local p = npc.target
    if not canTarget(S, p) or dist2d(a:K2_GetActorLocation(), p.pawn:K2_GetActorLocation()) > k.lose then return N.goHome(S, npc) end
    if not npc.struck and t >= npc.checkAt then
      npc.struck = true
      N.hitDoor(S, npc.doorComp, k.doorDamage)
    end
    if t >= npc.until_ then
      if valid(npc.doorComp) and npc.doorComp.Status == 0 then
        N.startDoor(S, npc, t)
      else
        npc.state, npc.doorComp, npc.stuckSince = 'chase', nil, nil
        if npc.route then npc.route.best = nil end
      end
    end
  elseif state == 'pounce' then
    local p = npc.target
    if not canTarget(S, p) then return N.goHome(S, npc) end
    local there = p.pawn:K2_GetActorLocation()
    local left = N.step(S, npc, there, k.pounceSpeed, dt, k.pounceReach - 60)
    if (left and left <= k.pounceReach) or npc.stuckSince or t >= npc.until_ then
      setSpeed(npc, 0)
      face(npc, there)
      local len = montage(npc, a.Pounce_Attack_Montage)
      npc.state, npc.until_, npc.checkAt, npc.pounceHit = 'pounceAttack', t + math.max(0.3, len - 0.3), t + len * 0.15, false
      npc.stuckSince = nil
    end
  elseif state == 'blink' then
    if t >= npc.until_ then N.blinkStep(S, npc, t) end
  elseif state == 'scream' or state == 'nearScream' then
    N.screamTick(S, npc, t)
  elseif state == 'cure' or state == 'burn' or state == 'barrage' then
    N.vultureSkillTick(S, npc, t)
  elseif state == 'spit' then
    local p = npc.target
    if not npc.spitFired then
      if t >= npc.spitAt then
        npc.spitFired = true
        if canTarget(S, p) then N.fireSpit(S, npc, p) end
      elseif canTarget(S, p) and t >= (npc.faceAt or 0) then
        npc.faceAt = t + 0.3
        face(npc, p.pawn:K2_GetActorLocation())
      end
    end
    if t >= npc.until_ then npc.state, npc.chaseSince = 'chase', t end
  elseif state == 'pounceAttack' then
    if not npc.pounceHit and t >= npc.checkAt then
      npc.pounceHit = true
      local p = npc.target
      if canTarget(S, p) and inFront(npc, p.pawn:K2_GetActorLocation(), k.pounceReach, 60) then strike(S, npc, p, k.pounceDamage) end
    end
    if t >= npc.until_ then
      npc.pounceReady = t + k.pounceCooldown
      npc.state, npc.chaseSince = 'chase', t
    end
  elseif state == 'attack' then
    if not npc.struck and t >= npc.checkAt then
      npc.struck = true
      local p = npc.target
      if canTarget(S, p) and inFront(npc, p.pawn:K2_GetActorLocation(), k.hitReach, (npc.attackAngle or 30) + 15) then
        strike(S, npc, p, k.damage)
      end
    end
    if t >= npc.until_ then npc.state = 'chase' end
  elseif state == 'home' and k.static then
    setSpeed(npc, 0)
    if k.gunRange then N.shooterCalm(npc) end
    npc.state, npc.target, npc.nextScan, npc.path = 'idle', nil, t + 2, nil
  elseif state == 'home' then
    local h = home(npc)
    local path = npc.path
    if path and #path > 0 then
      local q = path[#path]
      local goal = UE4.FVector(q.X, q.Y, q.Z)
      local left = N.step(S, npc, goal, g.alert, dt, 40)
      if (left and left <= 60) or npc.stuckSince then
        path[#path] = nil
        npc.stuckSince = nil
      end
      if t - npc.homeSince <= N.RETURN_SECONDS * 3 then return end
    end
    local left = N.step(S, npc, h, g.alert, dt, 80)
    local arrived = left and left <= 80
    if arrived or t - npc.homeSince > N.RETURN_SECONDS then
      if not arrived then
        local pos = UE4.FVector(h.X, h.Y, h.Z + 100)
        a:K2_SetActorLocationAndRotation(pos, UE4.FRotator(0, npc.rec.yaw or 0, 0), false, nil, true)
        a.SmoothSyncComponent:ServerSendResetPosToEveryone(pos, false)
      end
      setSpeed(npc, 0)
      npc.state, npc.target, npc.nextScan, npc.nextWander, npc.stuckSince, npc.path = 'idle', nil, t + 2, t + k.wanderMin, nil, nil
      if k.shotRange then N.vultureCalm(npc) end
      if k.gunRange then N.shooterCalm(npc) end
      if k.sleeps then
        npc.sleeping, npc.crying, npc.cryAt = true, false, t + 1
        a.MoveBlendSpace = a.BL_Sleep
        a:FlushNetDormancy()
      end
    end
  end
end

-- Breaking a door: BlockDoorMontages, the hit lands at half the montage (AI_Base:BlockDoor / BlockDoorCheck).
function N.startDoor(S, npc, t)
  local a = npc.actor
  local door = npc.door or npc.doorComp
  npc.door, npc.doorComp, npc.stuckSince = nil, door, nil
  setSpeed(npc, 0)
  face(npc, door:K2_GetComponentLocation())
  local n = count(a.BlockDoorMontages)
  local len = n > 0 and montage(npc, a.BlockDoorMontages:Get(math.random(1, n))) or 1
  npc.struck, npc.checkAt = false, t + len * 0.5
  npc.state, npc.until_ = 'door', t + math.max(0.5, len)
end

-- In range and in sight: spit when the cooldown allows, else hold position facing the target while it is
-- within spitHold; farther out the spitter keeps walking up.
function N.spitDecision(S, npc, p, there, dist, dz, t)
  local k = npc.kind
  if dist > k.spitRange or math.abs(dz) > 300 then return false end
  if t >= (npc.spitLosAt or 0) then
    npc.spitLosAt = t + 0.5
    npc.spitClear = sees(S, npc, p, k.spitRange + 50, 300)
  end
  if not npc.spitClear then return false end
  if t >= (npc.spitReady or 0) and N.startSpit(S, npc, p, t) then return true end
  if dist > k.spitHold then return false end
  setSpeed(npc, 0)
  if t >= (npc.faceAt or 0) then
    npc.faceAt = t + 0.5
    face(npc, there)
  end
  return true
end

function N.startSpit(S, npc, p, t)
  local a = npc.actor
  local list = a.ProjectileAttacks
  local n = list and list:Length() or 0
  if n == 0 then return false end
  local atk = list:Get(math.random(1, n))
  setSpeed(npc, 0)
  face(npc, p.pawn:K2_GetActorLocation())
  local rate = atk.MontageRate > 0 and atk.MontageRate or 1
  local len = montage(npc, atk.Montage, rate)
  npc.spitAt, npc.spitFired, npc.spitBullet = t + atk.DelayFire / rate, false, atk.BulletID
  npc.spitReady = t + atk.CD
  npc.state, npc.until_ = 'spit', t + math.max(atk.DelayFire / rate + 0.2, len)
  return true
end

-- The projectile is spawned like BattleUtils.SpawnBullet does for monsters, but without its pool: the
-- projectile destroys itself after a hit, which would leave a dead actor in the pool.
function N.fireSpit(S, npc, p)
  local a = npc.actor
  local muzzle = a.Mesh:GetSocketLocation('muzzle_server')
  local there = p.pawn:K2_GetActorLocation()
  local row = BulletCfg:Get(npc.spitBullet)
  local speed = (row and row.speed or 20) * 100
  local flight = math.sqrt((there.X - muzzle.X) ^ 2 + (there.Y - muzzle.Y) ^ 2 + (there.Z - muzzle.Z) ^ 2) / speed
  local vel = p.pawn:GetVelocity()
  local lead = flight * npc.kind.spitLead
  local aim = UE4.FVector(there.X + vel.X * lead - muzzle.X, there.Y + vel.Y * lead - muzzle.Y, there.Z - muzzle.Z)
  local dir = UE4.UKismetMathLibrary.Normal(aim)
  N.bulletClass = N.bulletClass or {}
  local path = row and (row.otherPath ~= '' and row.otherPath or row.path)
  local cls = N.bulletClass[path] or UE4.UClass.Load(path)
  N.bulletClass[path] = cls
  local tf = UE4.FTransform()
  tf.Translation = muzzle
  tf.Rotation = UE4.UKismetMathLibrary.Conv_VectorToRotator(dir):ToQuat()
  tf.Scale3D = UE4.FVector(1, 1, 1)
  local b = UE4.UGameplayStatics.BeginDeferredActorSpawnFromClass(S.world(), cls, tf, UE4.ESpawnActorCollisionHandlingMethod.AlwaysSpawn, a)
  b.CfgId, b.Instigator = npc.spitBullet, a
  UE4.UGameplayStatics.FinishSpawningActor(b, tf)
  b:SetReplicateMovement(true)
  b.NetUpdateFrequency = 30
  b:FromPoolInit()
  b:SetLifeSpan(6)
end

-- Stand-in for the lost server BattleMgr.OnMonsterNearWeaponHitActor, called by monster projectiles on a hit.
function N.monsterWeaponHit(S, cfgId, source, _, target, rate, instanceId)
  local npc = N.npcs[instanceId]
  local k = npc and npc.kind
  if k and k.boomDamage and valid(source) and source.CfgId == k.boomBullet then
    if not npc.dead then N.rocketBoom(S, k, source:K2_GetActorLocation(), npc) end
    return
  end
  if not k or not k.spitDamage or npc.dead then return end
  for _, p in pairs(S.loggedInPlayers()) do
    if p.pawn == target then
      if canTarget(S, p) then strike(S, npc, p, k.spitDamage * (rate or 1)) end
      return
    end
  end
end

-- Vulture ---------------------------------------------------------------------------------------------

-- Patrol: points on a rectangle round the bounds of the nearest supply-room house, as far out as the spawn
-- point (which the user placed on open ground), moved out up to 12 m (never across a wall or fence) until nothing stands within patrolClear.
-- Only points with open sky above and legs that can be walked (knee and chest height clear, no step over 60 cm
-- every metre) are kept; up to four last points are dropped to close the ring, else it is walked back and
-- forth.
local function openAt(S, x, y, z, ignored)
  UE4.UKismetSystemLibrary.LineTraceSingle(S.world(), UE4.FVector(x, y, z + 2000), UE4.FVector(x, y, z - 1500),
    UE4.ETraceTypeQuery.TraceTypeQuery1, false, ignored, UE4.EDrawDebugTrace.None, hit, true)
  if not hit.bBlockingHit or math.abs(hit.ImpactPoint.Z - z) > 400 then return end
  local gz = hit.ImpactPoint.Z
  UE4.UKismetSystemLibrary.LineTraceSingle(S.world(), UE4.FVector(x, y, gz + 40), UE4.FVector(x, y, gz + 250),
    UE4.ETraceTypeQuery.TraceTypeQuery1, false, ignored, UE4.EDrawDebugTrace.None, hit, true)
  if hit.bBlockingHit then return end
  return gz
end

function N.clearAround(S, npc, x, y, gz)
  local c = npc.kind.patrolClear
  for i = 0, 7 do
    local ang = i * math.pi / 4
    if blocked(S, UE4.FVector(x, y, gz + 60), UE4.FVector(x + math.cos(ang) * c, y + math.sin(ang) * c, gz + 60), {npc.actor}) then return false end
  end
  return true
end

function N.walkLeg(S, npc, p, q)
  local d = dist2d(p, q)
  local n = math.max(1, math.ceil(d / 100))
  local ignored = UE4.TArray(UE4.AActor)
  ignored:Add(npc.actor)
  local prevX, prevY, prevZ = p.X, p.Y, groundZ(S, p.X, p.Y, p.Z, npc.actor)
  if not prevZ then return false end
  for i = 1, n do
    local x, y = p.X + (q.X - p.X) * i / n, p.Y + (q.Y - p.Y) * i / n
    local gz = groundZ(S, x, y, prevZ, npc.actor)
    if not gz or math.abs(gz - prevZ) > 60 then return false end
    if blocked(S, UE4.FVector(prevX, prevY, prevZ + 60), UE4.FVector(x, y, gz + 60), {npc.actor})
      or blocked(S, UE4.FVector(prevX, prevY, prevZ + 150), UE4.FVector(x, y, gz + 150), {npc.actor}) then return false end
    prevX, prevY, prevZ = x, y, gz
  end
  return true
end

function N.patrolPoints(S, npc)
  if npc.patrolPts then return npc.patrolPts end
  local h = home(npc)
  local pts = {UE4.FVector(h.X, h.Y, h.Z)}
  local d = S.doors and S.doors.nearest(S, h, 10000)
  local ok, o, e = false, nil, nil
  if d and valid(d.owner) then ok, o, e = pcall(function() return d.owner:GetActorBounds(false) end) end
  local loop = false
  if ok and o and e then
    local m = math.max(math.abs(h.X - o.X) - e.X, math.abs(h.Y - o.Y) - e.Y)
    m = math.max(npc.kind.patrolMargin, math.min(2500, m))
    local ex, ey = e.X + m, e.Y + m
    local per = 4 * (ex + ey)
    local start = 0
    local hx, hy = math.max(-ex, math.min(ex, h.X - o.X)), math.max(-ey, math.min(ey, h.Y - o.Y))
    if math.abs(hy + ey) < 1 then start = hx + ex
    elseif math.abs(hx - ex) < 1 then start = 2 * ex + hy + ey
    elseif math.abs(hy - ey) < 1 then start = 2 * ex + 2 * ey + ex - hx
    else start = 4 * ex + 2 * ey + ey - hy end
    local ignored = UE4.TArray(UE4.AActor)
    ignored:Add(npc.actor)
    local cands = {}
    local count = npc.kind.patrolCount
    for i = 0, count - 1 do
      local s = (start + per * i / count) % per
      local x, y
      if s < 2 * ex then x, y = -ex + s, -ey
      elseif s < 2 * ex + 2 * ey then x, y = ex, -ey + (s - 2 * ex)
      elseif s < 4 * ex + 2 * ey then x, y = ex - (s - 2 * ex - 2 * ey), ey
      else x, y = -ex, ey - (s - 4 * ex - 2 * ey) end
      local len = math.sqrt(x * x + y * y)
      local options = {}
      local bx, by = o.X + x, o.Y + y
      local bz = openAt(S, bx, by, h.Z - npc.halfHeight, ignored)
      for _, push in ipairs({0, 250, 500, 800, 1200}) do
        local px, py = bx + x / len * push, by + y / len * push
        local gz = openAt(S, px, py, h.Z - npc.halfHeight, ignored)
        local sameSide = push == 0 or (bz and not blocked(S, UE4.FVector(bx, by, bz + 60), UE4.FVector(px, py, gz and gz + 60 or bz + 60), {npc.actor})
          and not blocked(S, UE4.FVector(bx, by, bz + 150), UE4.FVector(px, py, gz and gz + 150 or bz + 150), {npc.actor}))
        if gz and sameSide and N.clearAround(S, npc, px, py, gz) then options[#options + 1] = UE4.FVector(px, py, gz + npc.halfHeight) end
      end
      if #options > 0 then cands[#cands + 1] = options end
    end
    local ring = {}
    for _, options in ipairs(cands) do
      for _, c in ipairs(options) do
        if N.walkLeg(S, npc, #ring > 0 and ring[#ring] or pts[1], c) then
          ring[#ring + 1] = c
          break
        end
      end
    end
    for _ = 1, 4 do
      if #ring < 3 then break end
      if N.walkLeg(S, npc, ring[#ring], ring[1]) then
        loop = true
        break
      end
      ring[#ring] = nil
    end
    if #ring >= 2 then pts = ring end
  end
  npc.patrolPts, npc.patrolLoop, npc.patrolDir = pts, loop, 1
  S.trace(string.format('SRV npc %d patrol %d points, %s', npc.actor.InstanceId, #pts, loop and 'ring' or 'back and forth'))
  return pts
end

function N.nextPatrol(S, npc)
  local pts = N.patrolPoints(S, npc)
  local n = #pts
  if n < 2 then return pts[1] end
  if not npc.patrolIndex then
    local me, bd = npc.actor:K2_GetActorLocation(), nil
    for i, q in ipairs(pts) do
      local d = dist2d(me, q)
      if not bd or d < bd then npc.patrolIndex, bd = i, d end
    end
  elseif npc.patrolLoop then
    npc.patrolIndex = npc.patrolIndex % n + 1
  else
    local i = npc.patrolIndex + npc.patrolDir
    if i < 1 or i > n then
      npc.patrolDir = -npc.patrolDir
      i = npc.patrolIndex + npc.patrolDir
    end
    npc.patrolIndex = i
  end
  return pts[npc.patrolIndex]
end

-- Boss marks (Battle_mPanel:OnMonsterAlert): SMonsterAlert Alert (1) shows the boss icon over it through
-- walls, Attack (2) the attack icon, Disappear (0) removes it. The original sent them from the lost server
-- by distance and fight state; the range is ours.
N.MARK_RANGE = 6000
function N.markTick(S, npc, t)
  if t < (npc.markAt or 0) then return end
  npc.markAt = t + 0.5
  npc.marks = npc.marks or {}
  local resend = t >= (npc.markResend or 0)
  local me = npc.actor:K2_GetActorLocation()
  for _, p in pairs(S.loggedInPlayers()) do
    if valid(p.pawn) then
      local want = 0
      if not npc.dead and dist2d(me, p.pawn:K2_GetActorLocation()) <= N.MARK_RANGE then
        want = (npc.target == p) and 2 or 1
      end
      local key = tostring(p.pc)
      if (npc.marks[key] or 0) ~= want or (want ~= 0 and resend) then
        npc.marks[key] = want
        local msg = SMonsterAlert:New()
        msg.instanceId, msg.alert = npc.actor.InstanceId, want
        pcall(S.send, p.pc, msg)
      end
    end
  end
  if resend then npc.markResend = t + 3 end
end

function N.vultureAlert(S, npc, p)
  local a, t, k = npc.actor, now(), npc.kind
  pcall(function() a.MoveBlendSpace = a.ShootBlendSpace end)
  montage(npc, a.ShootStartMontage)
  npc.shotReady = math.max(npc.shotReady or 0, t + 1)
  npc.burnReady = math.max(npc.burnReady or 0, t + 2)
  npc.barrageReady = math.max(npc.barrageReady or 0, t + k.barrageFirst)
  npc.cureReady = math.max(npc.cureReady or 0, t + k.cureFirst)
  npc.shotsLeft = npc.shotsLeft or k.shotMagazine
end

function N.vultureCalm(npc)
  local a = npc.actor
  pcall(function() a.MoveBlendSpace = a.BL_Moves:Get(1) end)
  pcall(function() a.Pitch = 0 end)
  montage(npc, a.ShootEndMontage)
  npc.patrolIndex = nil
end

local function aimPitch(npc, there)
  local a = npc.actor
  if dist2d(a:K2_GetActorLocation(), there) < 300 then return end
  local r = UE4.UKismetMathLibrary.FindLookAtRotation(a.Mesh:GetSocketLocation('muzzle_server'), UE4.FVector(there.X, there.Y, there.Z + 20))
  pcall(function() a.Pitch = r.Pitch end)
end

-- The fight: heal when hurt, burn a target that comes close, shell one farther out, and fire the shotgun at
-- anyone in range and in sight in between. Within holdRange he stands and shoots; farther out he walks up.
function N.vultureSkills(S, npc, p, there, dist, dz, t)
  local k = npc.kind
  local max = npc.cfg and npc.cfg.maxHp or 3000
  if npc.hp < max * k.cureBelow and t >= npc.cureReady then return N.startCure(S, npc, t) end
  if t >= (npc.gunLosAt or 0) then
    npc.gunLosAt = t + 0.4
    npc.los = sees(S, npc, p, k.shotRange + 100, 600)
  end
  if dist <= k.burnRange and dist >= k.burnMin and npc.los and math.abs(dz) < 400 and t >= npc.burnReady then
    return N.startBurn(S, npc, p, t)
  end
  if dist >= k.barrageMin and dist <= k.barrageMax and math.abs(dz) < 1000 and t >= npc.barrageReady then
    return N.startBarrage(S, npc, p, t)
  end
  if npc.los and dist <= k.shotRange and t >= npc.shotReady then N.shoot(S, npc, p, t) end
  if dist > k.holdRange or not npc.los then return false end
  setSpeed(npc, 0)
  if t >= (npc.faceAt or 0) then
    npc.faceAt = t + 0.3
    face(npc, there)
    aimPitch(npc, there)
  end
  return true
end

function N.shotFactor(k, d)
  if d <= k.shotNear then return 1 end
  return math.max(k.shotMin, 1 - (1 - k.shotMin) * (d - k.shotNear) / (k.shotRange - k.shotNear))
end

function N.shoot(S, npc, p, t)
  local k, a = npc.kind, npc.actor
  local there = p.pawn:K2_GetActorLocation()
  face(npc, there)
  aimPitch(npc, there)
  montage(npc, a.ShootMontage)
  npc.shotsLeft = (npc.shotsLeft or k.shotMagazine) - 1
  if npc.shotsLeft <= 0 then
    npc.shotsLeft = k.shotMagazine
    npc.shotReady = t + k.shotReload
  else
    npc.shotReady = t + k.shotInterval
  end
  local muzzle = a.Mesh:GetSocketLocation('muzzle_server')
  local me = a:K2_GetActorLocation()
  local dir = math.atan(there.Y - me.Y, there.X - me.X)
  for _, q in pairs(S.loggedInPlayers()) do
    if canTarget(S, q) then
      local l = q.pawn:K2_GetActorLocation()
      local d = dist2d(me, l)
      if d <= k.shotRange and math.abs(l.Z - me.Z) < 600 then
        local off = (math.deg(math.atan(l.Y - me.Y, l.X - me.X) - dir) + 180) % 360 - 180
        if math.abs(off) <= k.shotAngle and not blocked(S, muzzle, UE4.FVector(l.X, l.Y, l.Z + 40), {a, q.pawn}) then
          strike(S, npc, q, math.floor(k.shotDamage * N.shotFactor(k, d) + 0.5))
        end
      end
    end
  end
end

function N.startCure(S, npc, t)
  local a = npc.actor
  setSpeed(npc, 0)
  local len = montage(npc, a.Cure_Montage)
  npc.cureLeft, npc.cureNext, npc.cureStep = 3, t + len * 0.2, len * 0.25
  npc.cureReady = t + npc.kind.cureCooldown
  npc.state, npc.until_ = 'cure', t + math.max(1, len)
  return true
end

function N.startBurn(S, npc, p, t)
  local a = npc.actor
  setSpeed(npc, 0)
  face(npc, p.pawn:K2_GetActorLocation())
  npc.skillTarget, npc.phase = p, 'aim'
  npc.burnReady = t + npc.kind.burnCooldown
  npc.state, npc.until_ = 'burn', t + montage(npc, a.BurningRocket_Montage_A)
  return true
end

function N.startBarrage(S, npc, p, t)
  local a = npc.actor
  setSpeed(npc, 0)
  face(npc, p.pawn:K2_GetActorLocation())
  npc.skillTarget, npc.phase, npc.rocketsLeft = p, 'aim', npc.kind.barrageCount
  npc.barrageReady = t + npc.kind.barrageCooldown
  npc.state, npc.until_ = 'barrage', t + montage(npc, a.ProjectileRocket_Montage_A)
  return true
end

function N.vultureSkillTick(S, npc, t)
  local a, state = npc.actor, npc.state
  local p = npc.skillTarget
  if state == 'cure' then
    if npc.cureLeft > 0 and t >= npc.cureNext then
      npc.cureLeft, npc.cureNext = npc.cureLeft - 1, t + npc.cureStep
      local max = npc.cfg and npc.cfg.maxHp or 3000
      npc.hp = math.min(max, npc.hp + (a.CureHp or 150))
      a.Hp = npc.hp
      a:FlushNetDormancy()
    end
    if t >= npc.until_ then npc.state, npc.chaseSince = 'chase', t end
    return
  end
  if npc.phase == 'aim' then
    if canTarget(S, p) and t >= (npc.faceAt or 0) then
      npc.faceAt = t + 0.3
      face(npc, p.pawn:K2_GetActorLocation())
    end
    if t < npc.until_ then return end
    if state == 'burn' then
      local len = montage(npc, a.BurningRocket_Montage_B)
      if canTarget(S, p) then N.fireBurn(S, npc, p) end
      npc.phase, npc.until_ = 'fire', t + len
    else
      local len = montage(npc, a.ProjectileRocket_Montage_B)
      npc.phase, npc.until_, npc.rocketAt, npc.rocketStep = 'fire', t + len, t, len * 0.18
    end
    return
  end
  if state == 'barrage' and npc.phase == 'fire' and npc.rocketsLeft > 0 and t >= npc.rocketAt then
    npc.rocketsLeft, npc.rocketAt = npc.rocketsLeft - 1, t + npc.rocketStep
    if canTarget(S, p) then N.fireRocket(S, npc, p) end
  end
  if t < npc.until_ then return end
  if state == 'burn' and npc.phase == 'fire' then
    npc.phase, npc.until_ = 'end', t + montage(npc, a.BurningRocket_Montage_C)
    return
  end
  npc.state, npc.chaseSince, npc.phase, npc.skillTarget = 'chase', t, nil, nil
end

function N.spawnBullet(S, npc, id, from, dir, life)
  local a = npc.actor
  local row = BulletCfg:Get(id)
  N.bulletClass = N.bulletClass or {}
  local path = row and (row.otherPath ~= '' and row.otherPath or row.path)
  local cls = N.bulletClass[path] or UE4.UClass.Load(path)
  N.bulletClass[path] = cls
  local tf = UE4.FTransform()
  tf.Translation = from
  tf.Rotation = UE4.UKismetMathLibrary.Conv_VectorToRotator(dir):ToQuat()
  tf.Scale3D = UE4.FVector(1, 1, 1)
  local b = UE4.UGameplayStatics.BeginDeferredActorSpawnFromClass(S.world(), cls, tf, UE4.ESpawnActorCollisionHandlingMethod.AlwaysSpawn, a)
  b.CfgId, b.Instigator = id, a
  UE4.UGameplayStatics.FinishSpawningActor(b, tf)
  b:SetReplicateMovement(true)
  b.NetUpdateFrequency = 30
  b:FromPoolInit()
  b:SetLifeSpan(life)
  return b
end

-- On the host the rocket and thermite projectiles stop after their first movement tick (their velocity is
-- zeroed; the acid projectile flies), so the server flies them itself: the server copy has no collision and
-- is moved along its path every FLIGHT_MS; clients see it through replicated movement. On arrival it is
-- removed and a short drop of the same projectile is spawned just above the point, so the client's own copy
-- hits the ground and plays its explosion or lights its flames there. The damage is ours.
N.FLIGHT_MS = 33
N.flights = N.flights or {}
function N.fly(S, npc, id, from, vel, gravity, duration, onLand)
  local dir = UE4.UKismetMathLibrary.Normal(vel)
  local b = N.spawnBullet(S, npc, id, from, dir, duration + 2)
  b:SetActorEnableCollision(false)
  pcall(function() b.ProjectileMovement:Deactivate() end)
  N.flights[#N.flights + 1] = {b = b, id = id, npc = npc, from = from, vel = vel, g = gravity, t0 = now(), T = duration, onLand = onLand}
  if not N.flightTick then
    N.flightTick = true
    Global.g_Ticker:RegisterTick(N.flights, function()
      local ok, err = pcall(N.stepFlights, S)
      if not ok then S.trace('SRV npc flight error ' .. tostring(err)) end
      return N.FLIGHT_MS
    end, N.FLIGHT_MS)
  end
  return b
end

function N.stepFlights(S)
  local t = now()
  for i = #N.flights, 1, -1 do
    local f = N.flights[i]
    local dt = math.min(t - f.t0, f.T)
    local pos = UE4.FVector(f.from.X + f.vel.X * dt, f.from.Y + f.vel.Y * dt, f.from.Z + f.vel.Z * dt - 0.5 * f.g * dt * dt)
    if dt >= f.T then
      table.remove(N.flights, i)
      if valid(f.b) then f.b:K2_DestroyActor() end
      if not f.npc.dead and valid(f.npc.actor) then
        local drop = N.spawnBullet(S, f.npc, f.id, UE4.FVector(pos.X, pos.Y, pos.Z + 60), UE4.FVector(0, 0, -1), 1)
        drop:SetActorEnableCollision(false)
        f.onLand(pos)
      end
    elseif valid(f.b) then
      local v = UE4.FVector(f.vel.X, f.vel.Y, f.vel.Z - f.g * dt)
      f.b:K2_SetActorLocationAndRotation(pos, UE4.UKismetMathLibrary.Conv_VectorToRotator(v), false, nil, true)
    end
  end
end

-- Thermite (the burning rocket): the user remembers it going through walls, so it flies straight to the
-- ground at the target; the fire there burns for the projectile's FireTime.
function N.fireBurn(S, npc, p)
  local k, a = npc.kind, npc.actor
  local from = a.Mesh:GetSocketLocation('rocket_server_crouch')
  local there = p.pawn:K2_GetActorLocation()
  local gz = groundZ(S, there.X, there.Y, there.Z - 90, p.pawn) or (there.Z - 90)
  local ground = UE4.FVector(there.X, there.Y, gz)
  local speed = ((BulletCfg:Get(k.burnBullet) or {}).speed or 55) * 100
  local dist = math.max(UE4.UKismetMathLibrary.Vector_Distance(from, ground), 1)
  local T = dist / speed
  local vel = UE4.FVector((ground.X - from.X) / T, (ground.Y - from.Y) / T, (ground.Z - from.Z) / T)
  N.fly(S, npc, k.burnBullet, from, vel, 0, T, function(at)
    npc.fires = npc.fires or {}
    npc.fires[#npc.fires + 1] = {at = at, to = now() + k.burnTime, next = now(), direct = true}
  end)
  S.trace(string.format('SRV npc %d thermite %.0f m', a.InstanceId, dist / 100))
end

function N.burnTick(S, npc, t)
  local k = npc.kind
  for i = #npc.fires, 1, -1 do
    local f = npc.fires[i]
    if t >= f.to or npc.dead then
      table.remove(npc.fires, i)
    elseif t >= f.next then
      f.next = t + 0.5
      for _, q in pairs(S.loggedInPlayers()) do
        if canTarget(S, q) then
          local l = q.pawn:K2_GetActorLocation()
          if dist2d(f.at, l) <= k.burnRadius and math.abs(l.Z - 90 - f.at.Z) < 250 then
            strike(S, npc, q, f.direct and k.burnHit or k.burnDamage)
          end
        end
      end
      f.direct = false
    end
  end
  if #npc.fires == 0 then npc.fires = nil end
end

-- A barrage rocket: launched at barrageAngle to a random point within barrageSpread of the target, with the
-- speed that lands it there (AI_Barnes:ProjectileRocketFireOnce, AIMgr.ProjectileGetSpeedByAngle).
function N.fireRocket(S, npc, p)
  local k, a = npc.kind, npc.actor
  local from = a.Mesh:GetSocketLocation('rocket_server')
  local there = p.pawn:K2_GetActorLocation()
  local r, ang = math.random() * k.barrageSpread, math.random() * 2 * math.pi
  local tx, ty = there.X + math.cos(ang) * r, there.Y + math.sin(ang) * r
  local gz = groundZ(S, tx, ty, there.Z - 90, p.pawn) or (there.Z - 90)
  local target = UE4.FVector(tx, ty, gz)
  a:MultiRotateTo(target)
  local d = math.max(dist2d(from, target), 1)
  local th = math.rad(k.barrageAngle)
  local g = k.rocketGravity
  local den = 2 * math.cos(th) ^ 2 * (d * math.tan(th) - (target.Z - from.Z))
  local speed = math.min(6000, den > 0 and math.sqrt(g * d * d / den) or 6000)
  local h = speed * math.cos(th)
  local vel = UE4.FVector((tx - from.X) / d * h, (ty - from.Y) / d * h, speed * math.sin(th))
  local id = (a.ProjectileRocketBulletId or 0) > 0 and a.ProjectileRocketBulletId or k.boomBullet
  N.fly(S, npc, id, from, vel, g, d / h, function(at) N.rocketBoom(S, k, at, npc) end)
  pcall(function() a:MultiRocketAim(target, speed) end)
end

function N.rocketBoom(S, k, at, npc)
  local hitPos = Vector:New()
  hitPos.x, hitPos.y, hitPos.z = at.X, at.Y, at.Z
  for _, p in pairs(S.loggedInPlayers()) do
    if canTarget(S, p) then
      local d = UE4.UKismetMathLibrary.Vector_Distance(at, p.pawn:K2_GetActorLocation())
      if d < k.boomRadius then
        local damage = math.floor(k.boomMin + (k.boomDamage - k.boomMin) * (1 - d / k.boomRadius))
        local cause = npc and N.monsterCause(npc) or {hitType = N.HIT_MONSTER, itemId = N.FEED_ICON, killer = {roleId = 0, name = 360000}}
        S.combat.damagePlayer(S, p, p, damage, 0, false, 'spine', hitPos, cause)
      end
    end
  end
end

-- Shooters --------------------------------------------------------------------------------------------

function N.shooterAlert(S, npc, p)
  local a, k, t = npc.actor, npc.kind, now()
  pcall(function() a.MoveBlendSpace = a.ShootBlendSpace or a.MoveBlendSpace end)
  if not k.static then montage(npc, a.ShootStartMontage) end
  npc.rush = math.random() < k.rushChance
  npc.hold = npc.rush and k.rushHold or k.walkHold
  npc.shotReady = math.max(npc.shotReady or 0, t + 0.6)
  npc.ammo = npc.ammo or k.magazine
  if not npc.bulletId then
    local ok, id = pcall(function() return MonsterGunCfg:Get(npc.rec.cfgId).bulletCfgId end)
    npc.bulletId = (ok and id and id > 0) and id or k.bullet
  end
end

function N.shooterCalm(npc)
  local a = npc.actor
  if npc.aimTarget then N.stopAim(npc) end
  pcall(function() a.MoveBlendSpace = a.BL_Moves:Get(npc.gaitIndex or 1) end)
  pcall(function() a.Pitch = 0 end)
  if not npc.kind.static then montage(npc, a.ShootEndMontage) end
  npc.speedCap = nil
end

function N.stopAim(npc)
  npc.aimTarget, npc.aimUntil = nil, nil
  pcall(function() npc.actor:MultiStopAim() end)
end

local function shooterSees(S, npc, p, t)
  if t >= (npc.gunLosAt or 0) then
    npc.gunLosAt = t + 0.4
    local k = npc.kind
    npc.los = sees(S, npc, p, k.gunRange + 100, k.sightHeight)
  end
  return npc.los
end

-- Within hold distance and in sight the shooter stands and fires; farther out it closes in, at a walk while
-- it can shoot unless it is rushing. Bursts of burstMin..burstMax shots, a pause between bursts, a reload.
function N.shooterSkills(S, npc, p, there, dist, dz, t)
  local k = npc.kind
  if k.static then return N.sniperSkills(S, npc, p, there, dist, t) end
  local los = shooterSees(S, npc, p, t)
  npc.speedCap = (los and not npc.rush) and npc.gait.alert or nil
  if los and dist <= k.gunRange and t >= npc.shotReady then
    if not npc.burstLeft or npc.burstLeft <= 0 then npc.burstLeft = math.random(k.burstMin, k.burstMax) end
    N.gunShot(S, npc, p, there, dist, t)
    npc.burstLeft, npc.ammo = npc.burstLeft - 1, npc.ammo - 1
    if npc.ammo <= 0 then
      npc.ammo, npc.burstLeft, npc.shotReady = k.magazine, 0, t + k.reload
    elseif npc.burstLeft <= 0 then
      npc.shotReady = t + k.burstPauseMin + math.random() * (k.burstPauseMax - k.burstPauseMin)
    else
      npc.shotReady = t + k.bulletTick
    end
  end
  if not los or dist > npc.hold then return false end
  setSpeed(npc, 0)
  if t >= (npc.faceAt or 0) then
    npc.faceAt = t + 0.3
    face(npc, there)
    aimPitch(npc, there)
  end
  return true
end

-- The sniper never moves: once it sees its target it aims with the laser for aimTime and fires one shot,
-- then reloads; the laser goes off when it fires or loses sight.
function N.sniperSkills(S, npc, p, there, dist, t)
  local k = npc.kind
  setSpeed(npc, 0)
  local los = shooterSees(S, npc, p, t)
  if not los or dist > k.gunRange then
    if npc.aimTarget then N.stopAim(npc) end
    return true
  end
  if t >= (npc.faceAt or 0) then
    npc.faceAt = t + 0.3
    face(npc, there)
    aimPitch(npc, there)
  end
  if npc.aimTarget ~= p and t >= npc.shotReady then
    npc.aimTarget, npc.aimUntil, npc.aimSent = p, t + k.aimTime, 0
  end
  if npc.aimTarget == p then
    if t >= npc.aimSent then
      npc.aimSent = t + 1
      pcall(function() npc.actor:MultiStartAim(p.pawn) end)
    end
    if t >= npc.aimUntil then
      N.gunShot(S, npc, p, there, dist, t)
      N.stopAim(npc)
      npc.shotReady, npc.reloadAnimAt = t + k.reload, t + 0.6
    end
  end
  if npc.reloadAnimAt and t >= npc.reloadAnimAt then
    npc.reloadAnimAt = nil
    montage(npc, npc.actor.ReloadMontage)
  end
  return true
end

function N.gunShot(S, npc, p, there, dist, t)
  local k, a = npc.kind, npc.actor
  local muzzle = a.Mesh:GetSocketLocation('muzzle_server')
  local chest = UE4.FVector(there.X, there.Y, there.Z + 40)
  local f = math.max(0, math.min(1, (dist - k.gunNear) / math.max(1, k.gunRange - k.gunNear)))
  local chance = k.gunHitNear + (k.gunHitFar - k.gunHitNear) * f
  local v = p.pawn:GetVelocity()
  if v.X * v.X + v.Y * v.Y > 300 * 300 then chance = chance * 0.8 end
  local clear = not blocked(S, muzzle, chest, {a, p.pawn})
  local hitIt = clear and math.random() < chance
  local aim = chest
  if not hitIt then
    local r = k.missSpread * math.max(1, dist / 1000)
    local ang = math.random() * 2 * math.pi
    aim = UE4.FVector(chest.X + math.cos(ang) * r, chest.Y + math.sin(ang) * r, chest.Z + (math.random() - 0.5) * r)
  end
  local dir = UE4.UKismetMathLibrary.Normal(UE4.FVector(aim.X - muzzle.X, aim.Y - muzzle.Y, aim.Z - muzzle.Z))
  if k.static or t >= (npc.shotAnim or 0) then npc.shotAnim = t + montage(npc, a.ShootMontage) * 0.9 end
  pcall(function() a:MultiShoot(npc.bulletId or k.bullet, muzzle, dir, a) end)
  if hitIt then strike(S, npc, p, k.gunDamage) end
end

-- Banshee ---------------------------------------------------------------------------------------------

-- Sleeping and crying: the crying loop plays while a player is within cryRange; the actor is woken from
-- dormancy for it so the multicast reaches the clients.
function N.cry(S, npc, t)
  if t < (npc.cryAt or 0) then return end
  npc.cryAt = t + 2
  local k, a = npc.kind, npc.actor
  local _, near = nearestPlayer(S, a:K2_GetActorLocation())
  local want = near and near <= k.cryRange and near > k.sight
  if want and not npc.crying then
    a:SetNetDormancy(UE4.ENetDormancy.DORM_Awake)
    a.MoveBlendSpace = a.BL_Sleep
    a:MultiPlaySound(k.crySound)
    npc.crying = true
  elseif not want and npc.crying then
    pcall(function() a:MultiStopSound(k.crySound) end)
    a:FlushNetDormancy()
    a:SetNetDormancy(UE4.ENetDormancy.DORM_DormantAll)
    npc.crying = false
  end
end

function N.wakeBanshee(S, npc, p)
  local a, t = npc.actor, now()
  npc.sleeping = false
  if npc.crying then
    pcall(function() a:MultiStopSound(npc.kind.crySound) end)
    Utils.Delay({}, 1.5, function() if valid(a) then pcall(function() a:MultiStopSound(npc.kind.crySound) end) end end)
  end
  npc.crying = false
  wake(npc)
  setSpeed(npc, 0)
  a:MultiRotateTo(p.pawn:K2_GetActorLocation())
  local len = montage(npc, a.SleepEndToAttack_Montage or a.SleepEnd_Montage, 1.3)
  npc.charging, npc.stuckSince, npc.chaseSince, npc.trailT, npc.directSince, npc.retrace, npc.progress, npc.route = false, nil, t, nil, nil, false, nil, nil
  npc.state, npc.until_ = 'roar', t + math.max(0.5, len)
  npc.blinkReady, npc.screamReady = t + len + 1, t + len + 3
  S.trace(string.format('SRV npc %d (%d) woke for %s', a.InstanceId, npc.rec.cfgId, tostring(p.roleId)))
end

function N.bansheeSkills(S, npc, p, there, dist, dz, t)
  local k = npc.kind
  if npc.nearPending and dist <= k.nearRadius + 100 then
    npc.nearPending = false
    return N.startScream(S, npc, p, t, true)
  end
  if math.abs(dz) > 300 then return false end
  if t >= (npc.screamReady or 0) and dist >= k.screamMin and dist <= k.screamMax and sees(S, npc, p, k.screamMax + 100, 300) then
    return N.startScream(S, npc, p, t, false)
  end
  if t >= (npc.blinkReady or 0) and dist >= k.blinkMin and dist <= k.blinkMax and math.abs(dz) < 200 then
    return N.startBlink(S, npc, p, t, k.blinkCount, false)
  end
  return false
end

-- A run of short teleports: toward the target, or one sidestep when dodging a hit. Each hop needs a clear
-- line and ground within a step; a blocked hop ends the run.
function N.startBlink(S, npc, p, t, count, side)
  npc.blinkLeft, npc.blinkSide, npc.blinkTarget = count, side, p
  npc.state, npc.until_ = 'blink', t
  setSpeed(npc, 0)
  N.blinkStep(S, npc, t)
  return true
end

function N.blinkStep(S, npc, t)
  local k, a, p = npc.kind, npc.actor, npc.blinkTarget
  if npc.blinkLeft <= 0 or not canTarget(S, p) then
    if not npc.blinkSide then npc.blinkReady = t + k.blinkCooldown end
    npc.state, npc.chaseSince, npc.stuckSince, npc.trailT, npc.directSince = 'chase', t, nil, nil, nil
    return
  end
  npc.blinkLeft = npc.blinkLeft - 1
  local me, there = a:K2_GetActorLocation(), p.pawn:K2_GetActorLocation()
  local ang = math.atan(there.Y - me.Y, there.X - me.X)
  local step
  if npc.blinkSide then
    ang = ang + (math.random() < 0.5 and 1 or -1) * math.pi / 2
    step = k.dodgeStep
  else
    ang = ang + math.rad(math.random(-25, 25))
    step = math.min(k.blinkStep, dist2d(me, there) - k.reach)
  end
  if step < 80 then
    npc.blinkLeft = 0
    return N.blinkStep(S, npc, t)
  end
  local nx, ny = me.X + math.cos(ang) * step, me.Y + math.sin(ang) * step
  local foot = me.Z - npc.halfHeight
  local gz = groundZ(S, nx, ny, foot, a)
  if not gz or math.abs(gz - foot) > 120 or blocked(S, UE4.FVector(me.X, me.Y, me.Z), UE4.FVector(nx, ny, gz + npc.halfHeight), {a, p.pawn}) then
    npc.blinkLeft = 0
    return N.blinkStep(S, npc, t)
  end
  local pos = UE4.FVector(nx, ny, gz + npc.halfHeight)
  local look = math.deg(math.atan(there.Y - ny, there.X - nx))
  a:MultiPlayEffect(k.blinkEffect, UE4.FVector(me.X, me.Y, foot), UE4.FRotator(0, 0, 0), false)
  a:K2_SetActorLocationAndRotation(pos, UE4.FRotator(0, look, 0), false, nil, true)
  a.SmoothSyncComponent:ServerSendResetPosToEveryone(pos, false)
  a:MultiPlayEffect(k.blinkEffect, UE4.FVector(nx, ny, gz), UE4.FRotator(0, 0, 0), false)
  a:MultiPlaySound(k.blinkSound)
  N.rememberPath(npc, pos)
  npc.until_ = t + k.blinkGap
end

-- Scream: the cone locks the direction to the target at the start; the near scream hits all around.
function N.startScream(S, npc, p, t, near)
  local k, a = npc.kind, npc.actor
  setSpeed(npc, 0)
  local there = p.pawn:K2_GetActorLocation()
  face(npc, there)
  local center = a.Mesh:GetSocketLocation('ScreamAttackSocket')
  local len = montage(npc, near and a.Scream_Near_Montage or a.Scream_Montage)
  npc.screamCenter, npc.screamDir = center, math.atan(there.Y - center.Y, there.X - center.X)
  npc.screamNext, npc.screamLeft = t + 0.5, near and math.floor(k.nearSeconds / 0.5) or k.screamTicks
  npc.state, npc.until_ = near and 'nearScream' or 'scream', t + math.max(len, 1)
  if not near then npc.screamReady = t + k.screamCooldown end
  if near then
    a:MultiPlayEffect(k.nearEffect, center, UE4.FRotator(0, 0, 0), false)
  else
    local r = UE4.UKismetMathLibrary.FindLookAtRotation(center, there)
    a:MultiPlayEffect(k.screamEffect, center, UE4.FRotator(-r.Roll, r.Yaw - 90, -r.Pitch), true)
  end
  a:MultiPlaySound(k.screamSound)
  return true
end

function N.screamTick(S, npc, t)
  local k, a = npc.kind, npc.actor
  local near = npc.state == 'nearScream'
  if npc.screamLeft > 0 and t >= npc.screamNext then
    npc.screamLeft = npc.screamLeft - 1
    npc.screamNext = t + 0.5
    local c = npc.screamCenter
    for _, p in pairs(S.loggedInPlayers()) do
      if canTarget(S, p) then
        local l = p.pawn:K2_GetActorLocation()
        local d = dist2d(c, l)
        local hit
        if near then
          hit = d <= k.nearRadius and math.abs(l.Z - c.Z) < 300
        elseif d <= k.screamRange and math.abs(l.Z - c.Z) < 400 then
          local off = math.deg(math.atan(l.Y - c.Y, l.X - c.X) - npc.screamDir)
          off = (off + 180) % 360 - 180
          hit = math.abs(off) <= k.screamAngle and not blocked(S, c, UE4.FVector(l.X, l.Y, l.Z + 40), {a, p.pawn})
        end
        if hit then strike(S, npc, p, near and k.nearDamage or k.screamDamage) end
      end
    end
  end
  if t >= npc.until_ then
    pcall(function() a:MultiStopSound(k.screamSound) end)
    if not near then pcall(function() a:MultiStopEffect(k.screamEffect) end) end
    npc.state, npc.chaseSince, npc.stuckSince = 'chase', t, nil
  end
end

function N.meleeAttack(S, npc, p, t)
  local a = npc.actor
  setSpeed(npc, 0)
  face(npc, p.pawn:K2_GetActorLocation())
  local atk = a.Attacks:Get(math.random(1, a.Attacks:Length()))
  local len = montage(npc, atk.Montage, atk.MontageRate)
  npc.attackAngle, npc.struck = atk.Angle, false
  npc.attackReady = t + (npc.kind.attackInterval or 0)
  npc.checkAt = t + (atk.BeforeAttackTime or 0) + len * (atk.DamageDelay or 0.4)
  npc.state, npc.until_ = 'attack', t + math.max(0.4, (atk.BeforeAttackTime or 0) + len + (atk.AfterAttackTime or 0))
end

-- A noticed or hit infected raises the idle ones around it (the original NotifyNearAttack).
function N.alertNeighbours(S, npc, p)
  local me = npc.actor:K2_GetActorLocation()
  for _, other in pairs(N.npcs) do
    if other ~= npc and other.kind and other.kind.ai == 'melee' and other.kind.faction == npc.kind.faction and not other.dead
      and (other.state == 'idle' or other.state == 'wander') and valid(other.actor)
      and dist2d(me, other.actor:K2_GetActorLocation()) <= npc.kind.alertRadius then
      N.aggro(S, other, p, true)
    end
  end
end

function N.aggro(S, npc, p, quiet)
  if npc.dead or npc.state == 'fuse' then return end
  local first = npc.state == 'idle' or npc.state == 'home'
  first = first or npc.state == 'wander'
  npc.target = p
  if not first then return end
  if npc.sleeping then return N.wakeBanshee(S, npc, p) end
  wake(npc)
  local a = npc.actor
  a:MultiRotateTo(p.pawn:K2_GetActorLocation())
  npc.charging, npc.stuckSince, npc.chaseSince, npc.trailT, npc.directSince, npc.retrace, npc.progress, npc.route = false, nil, now(), nil, nil, false, nil, nil
  local melee = npc.kind.ai == 'melee'
  if npc.kind.shotRange then N.vultureAlert(S, npc, p) end
  if npc.kind.gunRange then N.shooterAlert(S, npc, p) end
  if not quiet and npc.state ~= 'home' and math.random() < 0.2 and count(a.Roar_Montages) > 0 then
    setSpeed(npc, 0)
    local n = a.Roar_Montages:Length()
    npc.state, npc.until_ = 'roar', now() + montage(npc, a.Roar_Montages:Get(math.random(1, n)), melee and 2 or 1)
  else
    npc.state = 'chase'
  end
  if melee and not quiet then N.alertNeighbours(S, npc, p) end
  S.trace(string.format('SRV npc %d (%d) noticed %s', npc.actor.InstanceId, npc.rec.cfgId, tostring(p.roleId)))
end

function N.goHome(S, npc)
  npc.state, npc.homeSince, npc.target, npc.charging, npc.trailT, npc.retrace, npc.route = 'home', now(), nil, false, nil, false, nil
  setSpeed(npc, npc.gait and npc.gait.alert or npc.kind.returnSpeed)
end

function N.fuse(S, npc)
  local a = npc.actor
  setSpeed(npc, 0)
  if npc.target then a:MultiRotateTo(npc.target.pawn:K2_GetActorLocation()) end
  a:MultiStopAllMontage()
  npc.state, npc.until_ = 'fuse', now() + montage(npc, a.Pounce_Attack_Montage) * npc.kind.fuseAt
end

-- Damage from players (bullets and melee). Hp is replicated: the client redraws the bar from MonsterCfg.
function N.hit(S, player, npc, damage, itemId)
  if npc.dead then return 0 end
  local a = npc.actor
  if npc.kind and npc.kind.damageTaken then damage = math.max(1, math.floor(damage * npc.kind.damageTaken + 0.5)) end
  npc.hp = math.max(0, npc.hp - damage)
  npc.lastAttacker = player
  a.Hp = npc.hp
  a:FlushNetDormancy()
  local num = SShowDamageNumber:New()
  num.instanceId, num.itemId, num.damage, num.type = a.InstanceId, itemId or 0, damage, SShowDamageNumber.Monster or 2
  num.cfgId, num.isHeadShot, num.position = npc.rec.cfgId, false, Vector:New()
  pcall(S.send, player.pc, num)
  if npc.hp <= 0 then
    N.die(S, npc, player)
    return damage
  end
  if npc.kind then N.aggro(S, npc, player) end
  local t = now()
  local busy = npc.state == 'fuse' or npc.state == 'attack' or npc.state == 'pounce' or npc.state == 'pounceAttack'
    or npc.state == 'blink' or npc.state == 'scream' or npc.state == 'nearScream' or npc.state == 'roar'
  local k = npc.kind
  if k and k.nearHits and valid(player.pawn) and dist2d(a:K2_GetActorLocation(), player.pawn:K2_GetActorLocation()) <= k.nearHitRange then
    npc.nearHitCount = (npc.nearHitCount or 0) + 1
    if npc.nearHitCount >= k.nearHits then npc.nearHitCount, npc.nearPending = 0, true end
  end
  if k and k.dodgeCooldown and npc.state == 'chase' and t >= (npc.dodgeReady or 0) then
    npc.dodgeReady = t + k.dodgeCooldown
    N.startBlink(S, npc, player, t, 1, true)
    return damage
  end
  if not busy and t >= npc.hitMontageAt then
    local m = N.hitMontage(npc, player)
    if m then
      if not npc.awake then a:FlushNetDormancy() end
      local len = montage(npc, m)
      npc.hitMontageAt = t + (npc.kind and npc.kind.hitResponse or N.HIT_MONTAGE_COOLDOWN)
      if npc.kind and npc.kind.ai == 'melee' and npc.state == 'chase' then
        setSpeed(npc, 0)
        npc.state, npc.until_ = 'stun', t + len
      end
    end
  end
  return damage
end

-- AI_Zombie:PlayHitMontage picks Hit_Montage_F/R/L/B by the side the hit came from.
function N.hitMontage(npc, player)
  local a = npc.actor
  if a.Hit_Montage_F and valid(player.pawn) then
    local me, there = a:K2_GetActorLocation(), player.pawn:K2_GetActorLocation()
    local f = a:GetActorForwardVector()
    local ang = math.deg(math.atan(there.Y - me.Y, there.X - me.X) - math.atan(f.Y, f.X))
    ang = (ang + 180) % 360 - 180
    if ang >= -45 and ang < 45 then return a.Hit_Montage_F
    elseif ang >= 45 and ang < 135 then return a.Hit_Montage_R or a.Hit_Montage_F
    elseif ang >= -135 and ang < -45 then return a.Hit_Montage_L or a.Hit_Montage_F
    else return a.Hit_Montage_B or a.Hit_Montage_F end
  end
  local n = count(a.HitMontages)
  if n > 0 then return a.HitMontages:Get(math.random(1, n)) end
end

function N.die(S, npc, killer)
  if npc.dead then return end
  npc.dead = true
  local a = npc.actor
  npc.hp, a.Hp = 0, 0
  setSpeed(npc, 0)
  a:FlushNetDormancy()
  a:SetNetDormancy(UE4.ENetDormancy.DORM_Awake)
  a:MultiStopAllMontage()
  if npc.kind and npc.kind.crySound then pcall(function() a:MultiStopSound(npc.kind.crySound) a:MultiStopSound(npc.kind.screamSound) end) end
  local exploder = npc.kind and npc.kind.explodes
  if exploder then N.explode(S, npc) end
  a:MultiDie()
  a:MultiSetCollisionEnable(false)
  a.HasBorn = false
  local len = 0
  local count = a.DieMontages:Length()
  if count > 0 then len = montage(npc, a.DieMontages:Get(math.random(1, count))) end
  if exploder then len = 0.2 end
  if npc.kind and npc.kind.drop then
    local at = a:K2_GetActorLocation()
    local ground = UE4.FVector(at.X, at.Y, at.Z - npc.halfHeight)
    for _, it in ipairs(S.resources.rollDrop(npc.kind.drop)) do S.inventory.spawnGround(S, ground, it.itemId, it.number, 0, 0) end
  end
  S.trace(string.format('SRV npc %d (%d) died, killer %s', a.InstanceId, npc.rec.cfgId, tostring(killer and killer.roleId)))
  local rec = npc.rec
  Utils.Delay({}, len, function()
    S.resources.objects[a.InstanceId] = nil
    N.npcs[a.InstanceId] = nil
    if valid(a) then a:K2_DestroyActor() end
    local delay = (npc.cfg and npc.cfg.type == 1) and N.BOSS_RESPAWN_SECONDS or N.RESPAWN_SECONDS
    if npc.kind and npc.kind.respawnMin then delay = npc.kind.respawnMin + math.random() * (npc.kind.respawnMax - npc.kind.respawnMin) end
    Utils.Delay({}, delay, function()
      if not rec.deleted then S.resources.spawnNpc(S, rec) end
    end)
  end)
end

function N.explode(S, npc)
  local k = npc.kind
  local a = npc.actor
  local at = a:K2_GetActorLocation()
  pcall(function() a:MultiPlayEffectById(k.blastEffect, at, UE4.FRotator(0, 0, 0), false) end)
  local hitPos = Vector:New()
  hitPos.x, hitPos.y, hitPos.z = at.X, at.Y, at.Z
  local hurt = 0
  for _, p in pairs(S.loggedInPlayers()) do
    if valid(p.pawn) and not p.pawn.bDead then
      local d = UE4.UKismetMathLibrary.Vector_Distance(at, p.pawn:K2_GetActorLocation())
      if d < k.blastRadius then
        local damage = math.floor(k.blastMin + (k.blastMax - k.blastMin) * (1 - d / k.blastRadius))
        S.combat.damagePlayer(S, p, p, damage, 0, false, 'spine', hitPos, N.monsterCause(npc))
        hurt = hurt + 1
      end
    end
  end
  S.trace(string.format('SRV npc %d exploded, %d players in range', a.InstanceId, hurt))
end

-- Kill feed and death screen: BattleHitType.Monster with the MonsterCfg id as the killer name makes the client
-- show the monster's name; KillTypeCfg has no monster rows, so the feed icon is the trap icon (15).
function N.monsterCause(npc)
  return {hitType = N.HIT_MONSTER, itemId = N.FEED_ICON, killer = {roleId = 0, name = npc.rec.cfgId}}
end

return N
