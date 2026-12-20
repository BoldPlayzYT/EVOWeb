-- Replacement battle server (BS) logic for a client-build host running with ?listen.
-- Contract: docs/reverse-engineering/NETWORK.md, "BS player join contract".
local S = {players = {}, seen = {}, nextInstanceId = 1000}
S.trace = function() end
S.MAP = '/Game/Environmental_Maps/Map_04/World_Map_WP_4'
S.MODE = '/Game/Characters/Common/Blueprints/BP_SelfGameMode.BP_SelfGameMode_C'
S.SPAWN = {x = 0, y = 0}
S.SERVER_ID = 900001
-- World clock: the client advances time itself at Consts_Bs.DAY_NIGHT_SOLAR_SPEED game hours per real second
-- (0.01, so a 24 h day lasts 40 min). SDayNightTime.secondsToZero is game seconds since 00:00.
S.START_HOUR = 8
S.REVIVE_DELAY = 1.5
S.TIME_SYNC_SECONDS = 60
-- Weather zones (WeatherControlCfg) and types (WeatherType). The original change rules are lost;
-- this schedule is our own design.
S.WEATHER_ZONES = {1, 2, 3, 4, 5}
S.WEATHER_CHANGE_SECONDS = 600
S.WEATHER_CHOICES = {[1] = {1, 2, 5}, [2] = {4, 2, 5}, [3] = {1, 2, 3, 5}, [4] = {1, 2, 3}, [5] = {1, 2, 3}}
S.ZONE_TEMPERATURE = {[1] = 35, [2] = -10, [3] = 20, [4] = 18, [5] = 28}
S.schema = require('EVOMsgSchema')
S.byName = {}
for typeId, entry in pairs(S.schema) do S.byName[entry.name] = typeId end

-- Wire format (verified on the client): [int32 BE frame length][int32 BE type id][fields].
-- Verified: 1 bool (1 byte), 2 byte (1 byte, BagItem.posType), 4 int32 BE, 5 int64 BE, 8 string (int32 BE byte length + bytes),
-- 9/10/11 collections start with an int32 BE element count; maps as count + key/value pairs (unverified when non-empty). Unverified: 6, 12.
local encodeFields

local function listItems(value)
  local items = {}
  if value == nil then return items end
  if type(value) == 'table' and value.size and value.get then
    for i = 1, value:size() do items[#items + 1] = value:get(i) end
  elseif type(value) == 'table' then
    for _, v in ipairs(value) do items[#items + 1] = v end
  end
  return items
end

local function encodeValue(code, value, tokens, pos)
  local c = tonumber(code)
  if c == 1 then return string.pack('>I1', value and 1 or 0), pos end
  if c == 2 then return string.pack('>i1', value or 0), pos end
  if c == 4 then return string.pack('>i4', math.tointeger(value or 0) or 0), pos end
  if c == 5 then return string.pack('>i8', math.tointeger(value or 0) or 0), pos end
  if c == 6 then return string.pack('>f', value or 0), pos end
  if c == 8 or c == 12 then
    local s = tostring(value or '')
    return string.pack('>i4', #s) .. s, pos
  end
  if c == 9 or c == 10 then
    local elem = tokens[pos]
    local items = listItems(value)
    local out = {string.pack('>i4', #items)}
    for _, item in ipairs(items) do out[#out + 1] = (encodeValue(elem, item, tokens, pos + 1)) end
    return table.concat(out), pos + 1
  end
  if c == 11 then
    if value ~= nil and value.size then
      local plain = {}
      for k, v in pairs(value) do plain[k] = v end
      value = plain
    end
    local keys = {}
    for k in pairs(value or {}) do keys[#keys + 1] = k end
    table.sort(keys)
    local out = {string.pack('>i4', #keys)}
    for _, k in ipairs(keys) do
      out[#out + 1] = (encodeValue(tokens[pos], k, tokens, pos))
      out[#out + 1] = (encodeValue(tokens[pos + 1], value[k], tokens, pos + 1))
    end
    return table.concat(out), pos + 2
  end
  local bean = S.schema[c]
  if not bean then error('unknown field code ' .. tostring(code)) end
  return encodeFields(bean, value or {}), pos
end

encodeFields = function(entry, msg)
  local tokens = {}
  for t in entry.sig:gmatch('[^,]+') do tokens[#tokens + 1] = t end
  local out, pos = {}, 1
  for index = 1, #entry.fields do
    local code = tokens[pos]
    local bytes
    bytes, pos = encodeValue(code, rawget(msg, index), tokens, pos + 1)
    out[#out + 1] = bytes
  end
  return table.concat(out)
end

function S.pack(msg)
  local typeId = msg:GetTypeId()
  local entry = S.schema[typeId]
  local payload = encodeFields(entry, msg)
  local frame = string.pack('>i4i4', 8 + #payload, typeId) .. payload
  local bytes = {}
  for i = 1, #frame do bytes[i] = frame:byte(i) end
  return bytes
end

function S.send(pc, msg)
  if not pc or not UE4.UKismetSystemLibrary.IsValid(pc) then return end
  local ok, err = pcall(function() pc:SendToClient(S.pack(msg)) end)
  local name = S.schema[msg:GetTypeId()] and S.schema[msg:GetTypeId()].name or tostring(msg:GetTypeId())
  S.trace('SRV send ' .. name .. ' to ' .. pc:GetName() .. (ok and '' or (' FAILED ' .. tostring(err))))
end

function S.world()
  return Global.BattleWorld:GetWorldObject()
end

local function fields(msg)
  local out = {}
  for i = 1, 16 do
    local v = rawget(msg, i)
    if v == nil then break end
    out[#out + 1] = tostring(v)
  end
  return table.concat(out, ',')
end

function S.logClientMessages()
  local count = 0
  for name, cls in pairs(_G) do
    if type(name) == 'string' and name:match('^C%u') and type(cls) == 'table'
        and rawget(cls, 'AddListener') and rawget(cls, 'GetTypeId') then
      cls:AddListener(S, function(_, msg, _, sid)
        if S.logRecv ~= false then
          S.trace('SRV recv ' .. name .. '(' .. tostring(cls:GetTypeId()) .. ') [' .. fields(msg) .. '] sid=' .. tostring(sid))
        end
        if name == 'CLoadBsFinish' then S.onLoadFinished(sid)
        elseif S.handlers[name] then S.handlers[name](S.playerForSid(sid), msg, sid) end
      end)
      count = count + 1
    end
  end
  S.trace('SRV listening to ' .. count .. ' client message types')
end

-- Interim role store until a GS exists: the look the client sent in the travel portal (-look-...), else the one
-- saved for the role, else this host's local profile.
function S.loadRole(roleId, look)
  local saved = S.persist.playerState(roleId)
  local p = look or (saved and saved.profile)
  if not p then
    p = {}
    local f = io.open(Global._ProjectPersistentDownloadDir .. 'Config/evo-local-profile.json', 'r')
    if f then
      p = require('Json.json').decode(f:read('*a')) or {}
      f:close()
    end
  end
  p.roleId = roleId
  return p
end

S.pendingLooks = {}
S.pendingNames = {}
-- The client's nickname, hex UTF-8 in the portal (-name-<hex>); the PlayerState name otherwise stays the
-- OnlineSubsystem default (localhost-...) until the client's ServerChangeName arrives after login.
function S.parseName(incomingName)
  local hex = tostring(incomingName or ''):match('%-name%-(%x+)')
  if not hex or #hex % 2 == 1 or #hex > 128 then return nil end
  local name = hex:gsub('%x%x', function(h) return string.char(tonumber(h, 16)) end)
  name = name:gsub('[%c]', '')
  return name ~= '' and utf8.len(name) and name or nil
end
function S.parseLook(incomingName)
  local sex, cfg, hair, hairColor, skin = tostring(incomingName or ''):match('%-look%-(%d)%-(%d+)%-(%d+)%-(%d+)%-(%d+)')
  cfg = math.tointeger(tonumber(cfg))
  if not sex or not cfg or not CreateRoleCfg:Get(cfg) then return nil end
  return {modelSex = sex == '1', createRoleCfgId = cfg, hairStyleId = math.tointeger(tonumber(hair)),
    hairColorId = math.tointeger(tonumber(hairColor)), skinColorId = math.tointeger(tonumber(skin))}
end

-- The original BS read RoleId from the travel URL in server-only native code that client builds lack.
-- The client appends the URL portal #evo-role-<RoleId>; UE passes the portal to GameMode FindPlayerStart.
S.KNOCK_REAPPLY_DELAY = 0.6
S.pendingRoles = {}
function S.roleIdOf(pc)
  return S.pendingRoles[pc:GetName()]
end

-- The portal is #evo-role-<RoleId>-<secret>. The secret is random per install; the first one seen for a
-- RoleId is kept, and a later join with another secret is refused, so a RoleId cannot be taken over.
function S.checkSecret(roleId, secret)
  local secrets = S.persist.state.secrets
  local key = tostring(roleId)
  if secrets[key] then return secrets[key] == secret end
  if secret and secret ~= '' then
    secrets[key] = secret
    S.trace('SRV bound secret to role ' .. key)
  end
  return true
end

function S.findPlayerStart(gameMode, controller, incomingName)
  local rid, secret = tostring(incomingName or ''):match('evo%-role%-(%d+)%-?(%x*)')
  local roleId = tonumber(rid)
  local name = controller:GetName()
  local gsRole, gsRefuse
  if not controller:IsLocalController() then gsRole, gsRefuse = S.gs.check(incomingName) end
  if S.access.isRefused(controller) then
    roleId = nil
  elseif gsRole then
    roleId = gsRole
    S.gs.pending[name] = true
  elseif gsRefuse then
    S.access.refuse(S, controller, roleId, gsRefuse)
    roleId = nil
  elseif roleId and S.gs.isBanned(roleId) then
    S.access.refuse(S, controller, roleId, S.gs.STR_BANNED)
    roleId = nil
  elseif roleId and not S.checkSecret(roleId, secret) then
    S.trace('SRV refused role ' .. roleId .. ': wrong secret')
    S.access.refuse(S, controller, roleId, S.access.STR_USED)
    roleId = nil
  elseif (roleId or not S.pendingRoles[name]) and not S.access.admit(S, controller, roleId, incomingName) then
    roleId = nil
  end
  if S.access.isRefused(controller) then
    local t = UE4.FTransform()
    t.Translation, t.Scale3D = UE4.FVector(S.combat.MAP_HALF - 2000, S.combat.MAP_HALF - 2000, 150000), UE4.FVector(1, 1, 1)
    return S.world():SpawnActor(UE4.APlayerStart, t, UE4.ESpawnActorCollisionHandlingMethod.AlwaysSpawn)
  end
  if not roleId then roleId = S.pendingRoles[name] end
  if roleId then
    S.pendingRoles[controller:GetName()] = roleId
    S.pendingLooks[name] = S.parseLook(incomingName) or S.pendingLooks[name]
    S.pendingNames[name] = S.parseName(incomingName) or S.pendingNames[name]
    controller.RoleId = roleId
  end
  -- A role that still has a sleeping body or comes back dead gets a throwaway pawn out of everyone's view;
  -- S.onJoin then destroys it (waking in the old body) or hides it at the death spot.
  for _, p in pairs(S.players) do
    if roleId and p.roleId == roleId and (p.offline or p.pendingDeath or p.lastDeath) then
      local t = UE4.FTransform()
      t.Translation, t.Scale3D = UE4.FVector(S.combat.MAP_HALF - 2000, S.combat.MAP_HALF - 2000, 150000), UE4.FVector(1, 1, 1)
      S.trace('SRV FindPlayerStart ' .. controller:GetName() .. ' role=' .. roleId .. ' -> out of view (returning)')
      return S.world():SpawnActor(UE4.APlayerStart, t, UE4.ESpawnActorCollisionHandlingMethod.AlwaysSpawn)
    end
  end
  local saved = roleId and S.persist.playerState(roleId)
  local spawn = saved and saved.pos
  if not spawn and roleId then
    -- First join of a role: a random land point outside locations and water, as the random rebirth picks.
    S.firstSpawns = S.firstSpawns or {}
    local p = S.firstSpawns[name] or S.combat.randomLand(S)
    if p then S.firstSpawns[name], spawn = p, {x = p.X, y = p.Y} end
  end
  spawn = spawn or {x = S.SPAWN.x, y = S.SPAWN.y}
  local z = S.groundZ(spawn.x, spawn.y)
  if saved and saved.pos and z and saved.pos.z > z then z = saved.pos.z - 120 end
  S.trace('SRV FindPlayerStart ' .. controller:GetName() .. ' portal=' .. tostring(incomingName):gsub('(evo%-role%-%d+)%-.*$', '%1-***') .. ' role=' .. tostring(roleId) .. ' groundZ=' .. tostring(z) .. (saved and saved.pos and ' (saved)' or ''))
  local transform = UE4.FTransform()
  transform.Translation = z and UE4.FVector(spawn.x, spawn.y, z + 120) or UE4.FVector(0, 0, 0)
  transform.Scale3D = UE4.FVector(1, 1, 1)
  return S.world():SpawnActor(UE4.APlayerStart, transform, UE4.ESpawnActorCollisionHandlingMethod.AlwaysSpawn)
end

function S.groundZ(x, y)
  local hit = UE4.FHitResult()
  UE4.UKismetSystemLibrary.LineTraceSingle(S.world(), UE4.FVector(x, y, 100000), UE4.FVector(x, y, -100000),
    UE4.ETraceTypeQuery.TraceTypeQuery1, false, UE4.TArray(UE4.AActor), UE4.EDrawDebugTrace.None, hit, true)
  return hit.bBlockingHit and hit.ImpactPoint.Z or nil
end

function S.applyRole(player, pawn, role)
  local cfg = CreateRoleCfg:Get(role.createRoleCfgId or 1) or {}
  if player.pc then player.pc.RoleId = role.roleId end
  pawn.RoleID, pawn.InstanceId = role.roleId, player.instanceId
  pawn.bMan = role.modelSex and true or false
  pawn.HairId, pawn.FaceId = role.hairStyleId or 0, cfg.faceId or 0
  pawn.BodyId, pawn.LegId, pawn.ShoeId = cfg.cloth or 0, cfg.pants or 0, cfg.shoes or 0
  player.look = {HairId = pawn.HairId, BodyId = pawn.BodyId, LegId = pawn.LegId}
  pawn.HairColor, pawn.SkinColor = role.hairColorId or 0, role.skinColorId or 0
  pawn.Hp, pawn.MaxHp, pawn.Strength = 100, 100, 100
  pawn.Hunger, pawn.Thirsty = Consts_Bs.MAX_HUNGER, Consts_Bs.MAX_THIRSTY
  local saved = S.persist.playerState(role.roleId)
  if saved then
    pawn.Hp = saved.hp or pawn.Hp
    pawn.Hunger, pawn.Thirsty = saved.hunger or pawn.Hunger, saved.thirsty or pawn.Thirsty
    player.nearbyReadyAt = saved.nearbyReadyAt
  end
  S.level.applyMaxHp(player, pawn, not (saved and saved.hp))
end

-- The client's FSM states (SwimState, VehicleState, BuildState, HoldMeleeState, DoActionState) subscribe to
-- own-pawn events in Init only when IsSelf() holds at BeginPlay. The pawn a client gets at join never passes
-- that (players walked under water until they rejoined), while a body it is moved into later does, as when
-- waking in a sleeping body. So the join pawn stays a hidden roleless stand-in and the client gets a new body.
function S.swapFreshBody(player)
  local old, pc = player.pawn, player.pc
  local t = UE4.FTransform()
  t.Translation, t.Scale3D = old:K2_GetActorLocation(), UE4.FVector(1, 1, 1)
  pc:UnPossess()
  old:K2_DestroyActor()
  local pawn = S.world():SpawnActor(UE4.UClass.Load(S.PLAYER_CLASS), t,
    UE4.ESpawnActorCollisionHandlingMethod.AdjustIfPossibleButAlwaysSpawn)
  player.pawn = pawn
  S.applyRole(player, pawn, player.profile)
  pawn.bDead, pawn.bOffline = true, true
  pc:Possess(pawn)
  player.freshBody = nil
  S.trace('SRV role ' .. player.roleId .. ' moved into new body ' .. pawn:GetName())
end

function S.onJoin(pc)
  local pawn = pc:K2_GetPawn()
  local roleId = S.roleIdOf(pc)
  if not pawn or not roleId then return false end
  local previous
  for name, old in pairs(S.players) do
    if old.roleId == roleId and old.pc ~= pc then
      -- A reconnect of the same role (or the role's sleeping body): the old record would otherwise catch
      -- this client's messages.
      if not old.offline then S.persist.snapshotPlayer(old) end
      S.players[name] = nil
      previous = old
    end
  end
  local body = previous and previous.pawn
  local bodyDead = UE4.UKismetSystemLibrary.IsValid(body) and body.bDead
  local sleeping = previous and previous.loggedIn and UE4.UKismetSystemLibrary.IsValid(body) and not bodyDead
  if sleeping then
    pc:UnPossess()
    pawn:K2_DestroyActor()
    pc:Possess(body)
    pawn = body
    S.trace('SRV role ' .. roleId .. ' wakes in its ' .. (previous.offline and 'sleeping' or 'previous') .. ' body')
  elseif UE4.UKismetSystemLibrary.IsValid(body) then
    body:K2_DestroyActor()
    if previous.offline or previous.pendingDeath then S.trace('SRV role ' .. roleId .. ' died while away') end
  end
  if previous then S.trace('SRV replaced ' .. (previous.offline and 'sleeper' or 'stale') .. ' role=' .. roleId) end
  S.nextInstanceId = S.nextInstanceId + 1
  local player = {pc = pc, pawn = pawn, roleId = roleId, instanceId = sleeping and previous.instanceId or S.nextInstanceId,
    loaded = false, loggedIn = false}
  if previous and not sleeping and (previous.pendingDeath or bodyDead) then
    player.pendingDeath = previous.pendingDeath or previous.lastDeath
    player.diedAt, player.nearbyReadyAt = previous.diedAt, previous.nearbyReadyAt
  end
  S.players[pc:GetName()] = player
  S.access.attach(player)
  player.gsAuth = S.gs.pending[pc:GetName()]
  S.gs.pending[pc:GetName()] = nil
  local nickname = S.pendingNames[pc:GetName()]
  if nickname then
    player.name = nickname
    pcall(function() UE4.UGameplayStatics.GetGameMode(S.world()):ChangeName(pc, nickname, false) end)
  end
  if sleeping then
    player.knockCause, player.name, player.collisionProfile = previous.knockCause, S.pendingNames[pc:GetName()] or previous.name, previous.collisionProfile
    player.profile = previous.profile or S.loadRole(roleId, S.pendingLooks[pc:GetName()])
    player.nearbyReadyAt, player.diedAt = previous.nearbyReadyAt, previous.diedAt
    player.look = previous.look
    player.pc.RoleId = roleId
  else
    player.profile = S.loadRole(roleId, S.pendingLooks[pc:GetName()])
    player.freshBody = true
    pawn:SetActorHiddenInGame(true)
  end
  -- Until the client has loaded, the pawn is kept dead/offline; reviving it later fires the client's
  -- OnRep_bDead(false) (gravity, input, crosshair) and OnRep_bOffline(false) (Stand state). Hypothesis:
  -- the original BS used the same transition; no other client path enables gravity and Stand together.
  if player.pendingDeath then
    S.combat.keepDead(player)
  elseif sleeping then
    pawn.bOffline = true
  else
    pawn.bDead, pawn.bOffline = true, true
  end
  S.trace('SRV joined ' .. pc:GetName() .. ' role=' .. roleId .. ' instance=' .. player.instanceId .. ' pawn=' .. pawn:GetName())
  return true
end

-- The native receive path passes the sending PlayerController's RoleId as the message sid.
function S.playerForSid(sid)
  for _, player in pairs(S.players) do
    if player.roleId == sid and not player.offline then return player end
  end
end

S.handlers = {}
function S.handlers.CGetRankInfo(player)
  if player then S.send(player.pc, SGetRankInfo:New()) end
end

S.gm = {}

-- GM fly: trust the owning client's position like the shipped LadderState does; FSM state changes reset
-- these flags, so they are re-applied while flying. The client half is EVODevTools.setFly.
function S.gm.fly(player, on)
  player.flying = tostring(on) ~= '0'
  local holder = {}
  player.flyHolder = holder
  Global.g_Ticker:RegisterTick(holder, function()
    if player.flyHolder ~= holder or not UE4.UKismetSystemLibrary.IsValid(player.pawn) then return 0 end
    local move = player.pawn:GetCharacterMovement()
    move.bServerAcceptClientAuthoritativePosition = player.flying
    move.bIgnoreClientMovementErrorChecksAndCorrection = player.flying
    pcall(function() player.pawn.CharacterCheatChecker:SetComponentTickEnabled(not player.flying) end)
    pcall(function() player.pawn:GMSetCheck(not player.flying) end)
    if not player.flying then
      player.pawn:SetCheckMaxSpeed(player.pawn.SprintSpeed)
      move.MaxFlySpeed = player.pawn.MaxFlySpeed
      move:SetMovementMode(UE4.EMovementMode.MOVE_Falling)
      return 0
    end
    player.pawn:SetCheckMaxSpeed(20000)
    if move.MovementMode ~= UE4.EMovementMode.MOVE_Flying then move:SetMovementMode(UE4.EMovementMode.MOVE_Flying) end
    move.MaxFlySpeed = 2500
    return 0.001
  end, 0.001)
  return 'fly ' .. tostring(player.flying)
end

-- The shipped dev check-scene mode sends "opencheck 0|1" (ThirdPersonCharacter:BeginCheckScene).
function S.gm.opencheck(player, on)
  player.checkOff = tostring(on) == '0'
  player.pawn:GMSetCheck(tostring(on) ~= '0')
  return 'SyncMove check ' .. tostring(tostring(on) ~= '0')
end

-- God mode is kept per role for the server's lifetime: no damage of any kind, and monsters ignore the player.
S.godRoles = S.godRoles or {}

function S.isGod(player)
  return player ~= nil and S.godRoles[player.roleId] == true
end

function S.gm.godmode(player, on)
  local enable
  if on == nil then enable = not S.isGod(player) else enable = on ~= false and tostring(on) ~= '0' and tostring(on) ~= 'off' end
  S.godRoles[player.roleId] = enable or nil
  local pawn = player.pawn
  if enable and UE4.UKismetSystemLibrary.IsValid(pawn) and not pawn.bDead and not pawn.bSecondHp then
    pawn.Hp = pawn.MaxHp
  end
  return 'godmode ' .. tostring(enable)
end

function S.gm.topos(player, x, y)
  x, y = tonumber(x), tonumber(y)
  if not x or not y then return 'usage: topos <x> <y> (meters)' end
  x, y = x * 100, y * 100
  local pawn = player.pawn
  local z = S.groundZ(x, y)
  local target = UE4.FVector(x, y, z and z + 120 or pawn:K2_GetActorLocation().Z)
  local ok = pawn:K2_TeleportTo(target, pawn:K2_GetActorRotation())
  if ok then player.pc:ClientSetLocation(target, player.pc:GetControlRotation()) end
  return string.format('teleport to %.0f %.0f %.0f groundZ=%s ok=%s', target.X, target.Y, target.Z, tostring(z), tostring(ok))
end

-- GM commands run only for RoleIds listed in Res/Config/evo-gm.txt on the host (re-read on every command).
function S.isGm(player)
  if S.gs.isGm(player.roleId) then return true end
  local f = io.open(Global._ProjectPersistentDownloadDir .. 'Config/evo-gm.txt', 'r')
  if not f then return false end
  local text = f:read('*a')
  f:close()
  for id in text:gmatch('%d+') do
    if tonumber(id) == player.roleId then return true end
  end
  return false
end

-- The camera a GM command aims with: the one the client appends to the command (EVODevTools, "@aim"), else
-- the server's PlayerCameraManager, which for remote players holds the last ServerUpdateCamera and can be
-- several degrees stale.
function S.aimOf(player)
  if player.aim then return player.aim.loc, player.aim.rot end
  local m = player.pc.PlayerCameraManager
  return m:GetCameraLocation(), m:GetCameraRotation()
end

function S.handlers.CGMCommand(player, msg)
  if not player then return end
  if not S.isGm(player) then
    S.trace('SRV gm refused for role ' .. tostring(player.roleId) .. ': ' .. tostring(msg.cmd))
    return
  end
  local args, aim = {}, nil
  for word in tostring(msg.cmd or ''):gmatch('%S+') do
    if aim and #aim < 5 then aim[#aim + 1] = tonumber(word) or 0
    elseif word == '@aim' then aim = {}
    else args[#args + 1] = word end
  end
  player.aim = aim and #aim == 5 and {loc = UE4.FVector(aim[1], aim[2], aim[3]), rot = UE4.FRotator(aim[4], aim[5], 0)} or nil
  local name = table.remove(args, 1)
  local fn = name and S.gm[name:lower()]
  if not fn then
    S.trace('SRV gm unsupported: ' .. tostring(msg.cmd))
    return
  end
  local ok, result = pcall(fn, player, table.unpack(args))
  player.aim = nil
  S.trace('SRV gm ' .. name .. ': ' .. tostring(result) .. (ok and '' or ' (error)'))
end

-- Share code on the authority side spawns weapons, gun parts and grenades through BattleMgr's actor pool,
-- which lived in the missing server Lua. No pooling here: spawn and destroy.
-- BattleMap was a server-only Lua module (role players, map objects) that is missing. Shared code only asks
-- it for records and skips the work when it gets nil (e.g. ServerChangePos, used when a sleeper is knocked),
-- so every lookup answers nil instead of raising on a nil global.
function S.installBattleMap()
  if rawget(_G, 'BattleMap') then return end
  _G.BattleMap = setmetatable({}, {__index = function() return function() return nil end end})
end

function S.installActorPool()
  if rawget(BattleMgr, 'SpawnActorFromPool') then return end
  function BattleMgr.SpawnActorFromPool(path, location, rotation)
    local t = UE4.FTransform()
    t.Translation = location or UE4.FVector(0, 0, 0)
    t.Rotation = (rotation or UE4.FRotator(0, 0, 0)):ToQuat()
    t.Scale3D = UE4.FVector(1, 1, 1)
    return S.world():SpawnActor(UE4.UClass.Load(path), t, UE4.ESpawnActorCollisionHandlingMethod.AlwaysSpawn)
  end
  function BattleMgr.ReturnActorToPool(actor, recycle)
    if not UE4.UKismetSystemLibrary.IsValid(actor) then return end
    if recycle then pcall(recycle, actor) end
    actor:K2_DestroyActor()
  end
end

S.wear = require('EVOWear')
S.wear.install(S)
S.inventory = require('EVOInventory')
S.inventory.install(S)
S.combat = require('EVOCombat')
S.combat.install(S)
S.fix = require('EVOFix')
S.fix.install(S)
S.building = require('EVOBuilding')
S.building.install(S)
S.craft = require('EVOCraft')
S.craft.install(S)
S.containers = require('EVOContainers')
S.containers.install(S)
S.persist = require('EVOPersist')
S.doors = require('EVODoors')
S.doors.install(S)
S.resources = require('EVOResources')
S.resources.install(S)
S.npc = require('EVONpc')
S.npc.install(S)
S.oxygen = require('EVOOxygen')
S.oxygen.install(S)
S.survival = require('EVOSurvival')
S.survival.install(S)
S.climb = require('EVOClimb')
S.climb.install(S)
S.perf = require('EVOServerPerf')
S.troop = require('EVOTroop')
S.troop.install(S)
S.territory = require('EVOTerritory')
S.territory.install(S)
S.level = require('EVOLevel')
S.level.install(S)
S.serverInfo = require('EVOServerInfo')
S.access = require('EVOAccess')
S.gs = require('EVOGsAuth')
S.gs.reload()

function S.finishLogin(player)
  if player.loggedIn then return end
  if player.freshBody then S.swapFreshBody(player) end
  player.loggedIn = true
  local info = SBsInfo:New()
  info.serverId, info.roleId = S.SERVER_ID, player.roleId
  info.openTime, info.currentTime = S.openTime, os.time()
  info.totalBattleTime, info.worldLevelDay, info.worldLevelRefreshTime, info.day = 604800, 1, 86400, 1
  S.send(player.pc, info)
  local gm = SIsGmChange:New()
  gm.isGM = S.isGm(player)
  S.send(player.pc, gm)
  S.serverInfo.send(S, player)
  local role = SBsRoleInfo:New()
  role.level, role.exp = S.level.info(player)
  S.send(player.pc, role)
  S.send(player.pc, S.inventory.itemsMessage(player))
  S.craft.sendLogin(S, player)
  local protect = SProtectInfo:New()
  protect.isInProtection, protect.time = false, 0
  S.send(player.pc, protect)
  S.sendTime(player)
  S.sendWeather(player)
  local ps = player.pc.PlayerState
  player.name = ps and ps:GetPlayerName() or player.name
  Utils.Delay({}, S.REVIVE_DELAY, function()
    local ok, err = pcall(S.troop.onLogin, player)
    if not ok then S.trace('SRV troop login error ' .. tostring(err)) end
  end)
  if player.pendingDeath then
    -- SSelfDie isNow=true: MapMgr:OnSSelfDie shows WBP_DeathInfo_m now, or defers it to Battle_mPanel:OnShow
    -- when the battle UI is not loaded yet.
    S.combat.showDeathAfterReturn(S, player)
    S.send(player.pc, SBsLoginFinished:New())
    return
  end
  S.send(player.pc, SBsLoginFinished:New())
  Utils.Delay({}, S.REVIVE_DELAY, function() S.revive(player) end)
end

function S.revive(player)
  local pawn = player.pawn
  if not UE4.UKismetSystemLibrary.IsValid(pawn) then return end
  -- Knocked while asleep (KnockDownState handles offline players): wake up still knocked. The client only
  -- enters KnockDown when bSecondHp changes, and waking puts it in Stand, so the flag is cleared before
  -- waking and set again shortly after.
  local knocked, hp = pawn.bSecondHp, pawn.Hp
  if knocked then pawn.bSecondHp = false end
  pawn.bDead = false
  pawn:ServerSetOffline(false)
  if knocked then
    Utils.Delay({}, S.KNOCK_REAPPLY_DELAY, function()
      if not UE4.UKismetSystemLibrary.IsValid(pawn) or pawn.bDead then return end
      pawn:SetSecondHp_Server(true)
      pawn.Hp = hp
    end)
  end
  S.inventory.syncWeapons(S, player)
  S.trace('SRV revived ' .. pawn:GetName() .. ' role=' .. player.roleId)
end

function S.worldHours()
  return (S.START_HOUR + (os.time() - S.startedAt) * (Consts_Bs.DAY_NIGHT_SOLAR_SPEED or 0.01)) % 24
end

function S.worldSeconds()
  return math.floor(S.worldHours() * 3600)
end

function S.sendTime(player)
  local msg = SDayNightTime:New()
  msg.secondsToZero = S.worldSeconds()
  S.send(player.pc, msg)
end

local function weatherInfo(zoneId)
  local state = S.weather[zoneId]
  local info = WeatherInfo:New()
  info.zoneId, info.weatherId, info.weight, info.temperature = zoneId, state.weatherId, 1.0, state.temperature
  return info
end

function S.pickWeather(zoneId)
  local choices = S.WEATHER_CHOICES[zoneId] or {1}
  S.weather[zoneId] = {weatherId = choices[math.random(#choices)], temperature = S.ZONE_TEMPERATURE[zoneId] or 20}
end

function S.sendWeather(player)
  local msg = SWeatherInfo:New()
  for _, zoneId in ipairs(S.WEATHER_ZONES) do msg.infos:add(weatherInfo(zoneId)) end
  S.send(player.pc, msg)
end

function S.loggedInPlayers()
  local list = {}
  for _, player in pairs(S.players) do
    if player.loggedIn and UE4.UKismetSystemLibrary.IsValid(player.pc) then list[#list + 1] = player end
  end
  return list
end

function S.worldTick()
  local now = os.time()
  if now - S.lastTimeSync >= S.TIME_SYNC_SECONDS then
    S.lastTimeSync = now
    for _, player in ipairs(S.loggedInPlayers()) do S.sendTime(player) end
  end
  if now - S.lastWeatherChange >= S.WEATHER_CHANGE_SECONDS then
    S.lastWeatherChange = now
    local zoneId = S.WEATHER_ZONES[math.random(#S.WEATHER_ZONES)]
    S.pickWeather(zoneId)
    S.trace('SRV weather zone ' .. zoneId .. ' -> ' .. S.weather[zoneId].weatherId)
    for _, player in ipairs(S.loggedInPlayers()) do
      local msg = SWeatherChange:New()
      msg.info = weatherInfo(zoneId)
      S.send(player.pc, msg)
    end
  end
end

function S.pingPlayers()
  local left = {}
  for key, player in pairs(S.players) do
    if player.offline then
      if not UE4.UKismetSystemLibrary.IsValid(player.pawn) then S.players[key] = nil end
    elseif not UE4.UKismetSystemLibrary.IsValid(player.pc) then
      S.trace('SRV left ' .. key .. ' role=' .. tostring(player.roleId))
      S.players[key] = nil
      left[#left + 1] = player
    elseif player.loggedIn then
      S.persist.snapshotPlayer(player)
      local ping = Ping_Bs_Client:New()
      ping.time = os.time()
      pcall(function() player.pc:SendToClient(S.pack(ping)) end)
    end
  end
  for _, player in ipairs(left) do S.sleep(player) end
  if #left > 0 then
    S.persist.save(S, 'leave')
    S.troop.onLeave()
  end
end

-- A player who leaves keeps their body in the world asleep (ServerSetOffline(true) -> Lie state), as the
-- original did; it can be killed, and the owner wakes in it on the next join (see S.onJoin).
function S.sleep(player)
  local pawn = player.pawn
  if not UE4.UKismetSystemLibrary.IsValid(pawn) or not player.loggedIn then
    if UE4.UKismetSystemLibrary.IsValid(pawn) and not pawn.bDead then pawn:K2_DestroyActor() end
    return
  end
  if not pawn.bDead then
    S.persist.snapshotPlayer(player)
    pcall(function() pawn:ServerSetOffline(true) end)
  end
  player.offline, player.pc = true, nil
  S.players['sleeper-' .. player.roleId] = player
  S.trace('SRV role ' .. player.roleId .. (pawn.bDead and ' left while dead' or ' fell asleep'))
end

-- After a host restart, saved players who were alive and are not online lie down again where they were.
S.PLAYER_CLASS = '/Game/Characters/Common/Blueprints/ThirdPersonCharacter.ThirdPersonCharacter_C'
function S.spawnSleepers()
  local online = {}
  for _, p in pairs(S.players) do online[p.roleId] = true end
  for key, saved in pairs(S.persist.state.players) do
    local roleId = tonumber(key)
    if roleId and saved.pos and not online[roleId] then
      local t = UE4.FTransform()
      t.Translation, t.Scale3D = UE4.FVector(saved.pos.x, saved.pos.y, saved.pos.z + 20), UE4.FVector(1, 1, 1)
      local pawn = S.world():SpawnActor(UE4.UClass.Load(S.PLAYER_CLASS), t,
        UE4.ESpawnActorCollisionHandlingMethod.AdjustIfPossibleButAlwaysSpawn)
      if pawn then
        S.nextInstanceId = S.nextInstanceId + 1
        local player = {pawn = pawn, roleId = roleId, instanceId = S.nextInstanceId, name = saved.name,
          loaded = true, loggedIn = true, offline = true}
        player.profile = S.loadRole(roleId)
        S.applyRole(player, pawn, player.profile)
        S.inventory.syncWeapons(S, player)
        pcall(function() pawn:ServerSetOffline(true) end)
        S.players['sleeper-' .. roleId] = player
        S.trace('SRV restored sleeper role=' .. roleId .. ' instance=' .. player.instanceId .. ' pawn=' .. pawn:GetName())
      end
    end
  end
end

-- Bodies without a controller or a record (left over from earlier sessions) are removed.
function S.removeOrphanBodies()
  local arr = UE4.TArray(UE4.AActor)
  UE4.UGameplayStatics.GetAllActorsOfClass(S.world(), UE4.ACharacter, arr)
  local known = {}
  for _, p in pairs(S.players) do if p.pawn then known[p.pawn] = true end end
  for i = 1, arr:Length() do
    local a = arr:Get(i)
    local isPlayer = UE4.UKismetSystemLibrary.GetClassDisplayName(a:GetClass()) == 'ThirdPersonCharacter_C'
    if isPlayer and not a:GetController() and not known[a] then
      S.trace('SRV removed orphan body ' .. a:GetName() .. ' role=' .. tostring(a.RoleID))
      a:K2_DestroyActor()
    end
  end
end

S.pendingLoads = {}
function S.onLoadFinished(sid)
  if S.access.onLoadFinished(S, sid) then return end
  local player = S.playerForSid(sid)
  if not player then
    S.pendingLoads[sid] = true
    return
  end
  if player.loaded then return end
  player.loaded = true
  Utils.Delay({}, 0.5, function() S.finishLogin(player) end)
end

function S.scanPlayers()
  local arr = UE4.TArray(UE4.AActor)
  UE4.UGameplayStatics.GetAllActorsOfClass(S.world(), UE4.APlayerController, arr)
  for i = 1, arr:Length() do
    local pc = arr:Get(i)
    local key = pc:GetName()
    if not S.seen[key] then
      S.seen[key] = true
      S.trace('SRV controller ' .. key .. ' local=' .. tostring(pc:IsLocalController())
        .. ' player=' .. tostring(pc.PlayerState and pc.PlayerState:GetPlayerName()))
    end
    if not pc:IsLocalController() and not S.players[key] and S.onJoin(pc) then
      local roleId = S.players[key].roleId
      if S.pendingLoads[roleId] then
        S.pendingLoads[roleId] = nil
        S.onLoadFinished(roleId)
      end
    end
  end
end

function S.start(trace)
  S.trace = trace or S.trace
  S.running = true
  S.installActorPool()
  S.installBattleMap()
  S.startedAt, S.lastTimeSync, S.lastWeatherChange = os.time(), os.time(), os.time()
  S.openTime = os.time()
  S.persist.load(S)
  math.randomseed(os.time())
  S.weather = {}
  for _, zoneId in ipairs(S.WEATHER_ZONES) do S.pickWeather(zoneId) end
  Global.bServer = true
  BuildUtils.Test = false
  S.logClientMessages()
  S.perf.apply(S)
  S.trace('SRV opening ' .. S.MAP)
  UE4.UGameplayStatics.OpenLevel(S.world(), S.MAP, true, 'listen?game=' .. S.MODE)
  Global.g_Ticker:RegisterTick(S.persist, function()
    S.persist.save(S)
    return S.persist.SAVE_SECONDS * 1000
  end, S.persist.SAVE_SECONDS * 1000)
  Global.g_Ticker:RegisterTick(S, function()
    if not S.worldReady and UE4.UGameplayStatics.GetCurrentLevelName(S.world(), true) == S.MAP:match('[^/]+$') then
      S.worldReady = true
      S.perf.apply(S)
      local ok, err = pcall(S.persist.restoreWorld, S)
      if not ok then S.trace('SRV restore error ' .. tostring(err)) end
      ok, err = pcall(S.spawnSleepers)
      if not ok then S.trace('SRV sleepers error ' .. tostring(err)) end
      ok, err = pcall(S.resources.populate, S)
      if not ok then S.trace('SRV resources error ' .. tostring(err)) end
    end
    local ok, err = pcall(S.scanPlayers)
    if not ok then S.trace('SRV scan error ' .. tostring(err)) end
    return 500
  end, 500)
  Global.g_Ticker:RegisterTick(S.handlers, function()
    local ok, err = pcall(S.pingPlayers)
    if ok then ok, err = pcall(S.worldTick) end
    if ok then ok, err = pcall(S.removeOrphanBodies) end
    if ok then ok, err = pcall(S.access.tick, S) end
    if ok then ok, err = pcall(S.gs.tick, S, S.access) end
    if not ok then S.trace('SRV ping error ' .. tostring(err)) end
    return 2000
  end, 2000)
  S.combat.startTicks(S)
  S.inventory.startTicks(S)
  S.oxygen.startTicks(S)
  S.survival.startTicks(S)
  S.npc.startTicks(S)
  S.climb.startTicks(S)
  S.craft.startTicks(S)
  S.containers.startTicks(S)
  S.troop.startTicks()
  S.territory.startTicks()
end

return S
