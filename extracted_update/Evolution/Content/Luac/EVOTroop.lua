-- Troops (squads), map marks, teammates on the map, rescue and chat for the replacement BS.
-- Contract: docs/reverse-engineering/NETWORK.md, "Troops and map marks".
local T = {troops = {}, roleTroop = {}, marks = {}, invites = {}, applies = {}, rescues = {}, states = {},
  nextTroopId = 1, nextPersonalMarkId = 1}
T.SYNC_MS = 1000
T.INVITE_SECONDS = 300
T.RESCUE_HP = 30
T.RESCUE_SLACK = 150
T.FRIENDLY_FIRE = false

-- STeamMateStateChange states.
T.NORMAL, T.DEAD, T.OFFLINE, T.FALL_DOWN = 0, 3, 4, 7
-- STroopOperateCMD types.
T.LEAVE, T.KICK, T.UP_LEADER = 1, 2, 3

local S

local function valid(obj) return obj and UE4.UKismetSystemLibrary.IsValid(obj) end

local function zhanjuId() return S.SERVER_ID end

function T.limit() return Consts.TROOP_NUM_LIMIT or 4 end

function T.record(roleId)
  local found
  for _, p in pairs(S.players) do
    if p.roleId == roleId then
      if not p.offline then return p end
      found = p
    end
  end
  return found
end

function T.online(roleId)
  local p = T.record(roleId)
  if p and not p.offline and p.loggedIn and valid(p.pc) then return p end
end

function T.troopOf(roleId)
  local id = T.roleTroop[roleId]
  return id and T.troops[id]
end

function T.sameTeam(a, b)
  return a ~= b and T.roleTroop[a] ~= nil and T.roleTroop[a] == T.roleTroop[b]
end

function T.allowsDamage(attacker, target)
  if T.FRIENDLY_FIRE or not attacker or not target then return true end
  return not T.sameTeam(attacker.roleId, target.roleId)
end

local function nameOf(roleId)
  local p = T.record(roleId)
  local ps = p and valid(p.pc) and p.pc.PlayerState
  local name = ps and ps:GetPlayerName() or (p and p.name)
  if p and name then p.name = name end
  if not name then
    local saved = S.persist.playerState(roleId)
    name = saved and saved.name
  end
  return name or tostring(roleId)
end

local autoAvatar, autoFrame
local function personalise()
  if autoAvatar then return end
  autoAvatar, autoFrame = 0, 0
  for id, cfg in pairs(PersonaliseCfg) do
    if type(id) == 'number' and cfg.isAutoUnlock then
      if cfg.type == ItemType.HeadPortrait and (autoAvatar == 0 or id < autoAvatar) then autoAvatar = id end
      if cfg.type == ItemType.HeadFrame and (autoFrame == 0 or id < autoFrame) then autoFrame = id end
    end
  end
end

function T.basicInfo(roleId)
  personalise()
  local p = T.record(roleId)
  local man = not (p and valid(p.pawn) and not p.pawn.bMan)
  local info = BasicRoleInfo:New()
  info.userId, info.roleId, info.name = '', roleId, nameOf(roleId)
  info.sex, info.modelIsMan = man and SexType.Man or SexType.Woman, man
  info.avatarId, info.avatarUrl, info.frameId = autoAvatar, '', autoFrame
  info.rankLevel, info.level, info.countryId = 0, 1, 0
  info.roleTitle = RoleTitle:New()
  info.achieveLevel, info.duration = 0, 0
  return info
end

local function stateOf(roleId)
  local p = T.record(roleId)
  if not p or not valid(p.pawn) then return T.OFFLINE end
  if p.pawn.bDead then return T.DEAD end
  if p.offline then return T.OFFLINE end
  if p.pawn.bSecondHp then return T.FALL_DOWN end
  return T.NORMAL
end

function T.troopInfo(troop)
  local info = TroopInfo:New()
  info.troopId, info.leaderId = troop.troopId, troop.leaderId
  local players = {}
  for i, roleId in ipairs(troop.members) do
    local tp = TroopPlayer:New()
    tp.info, tp.bsLevel, tp.state = T.basicInfo(roleId), 1, stateOf(roleId)
    players[i] = tp
  end
  info.players = players
  return info
end

local function sendTo(roleId, msg)
  local p = T.online(roleId)
  if p then S.send(p.pc, msg) end
end

local function sendTeam(troop, msg, except)
  for _, roleId in ipairs(troop.members) do
    if roleId ~= except then sendTo(roleId, msg) end
  end
end

local function stateMsg(roleId, state)
  local msg = STeamMateStateChange:New()
  msg.playerId, msg.state = roleId, state
  return msg
end

function T.syncTroop(troop, created)
  local info = T.troopInfo(troop)
  for _, roleId in ipairs(troop.members) do
    if T.online(roleId) then
      for _, other in ipairs(troop.members) do sendTo(roleId, stateMsg(other, stateOf(other))) end
      if created then
        local msg = SCreateTroop:New()
        msg.zhanjuId, msg.info = zhanjuId(), info
        sendTo(roleId, msg)
      end
      local msg = SSyncTroopInfo:New()
      msg.zhanjuId, msg.isZhanju, msg.info = zhanjuId(), false, info
      sendTo(roleId, msg)
    end
  end
  T.sendTeammates(troop)
  T.pushFriends()
end

function T.create(leaderId)
  local troop = {troopId = T.nextTroopId, leaderId = leaderId, members = {leaderId}}
  T.nextTroopId = T.nextTroopId + 1
  T.troops[troop.troopId] = troop
  T.roleTroop[leaderId] = troop.troopId
  S.trace('SRV troop ' .. troop.troopId .. ' created by ' .. leaderId)
  return troop
end

local function operate(roleId, troop, kind, otherId)
  local msg = STroopOperateCMD:New()
  msg.troopId, msg.otherId, msg.operateType, msg.zhanjuId = troop.troopId, otherId, kind, zhanjuId()
  sendTo(roleId, msg)
end

local function leaveMsg(roleId)
  local msg = STeammateLeave:New()
  msg.roleId = roleId
  return msg
end

function T.removeMember(troop, roleId, kind)
  for i, id in ipairs(troop.members) do
    if id == roleId then table.remove(troop.members, i); break end
  end
  T.roleTroop[roleId] = nil
  T.rescues[roleId] = nil
  operate(roleId, troop, kind, roleId)
  for _, other in ipairs(troop.members) do sendTo(roleId, leaveMsg(other)) end
  sendTeam(troop, leaveMsg(roleId))
  S.trace('SRV troop ' .. troop.troopId .. ' lost ' .. roleId .. (kind == T.KICK and ' (kicked)' or ''))
  if #troop.members == 0 then
    T.troops[troop.troopId] = nil
    T.pushFriends()
    return
  end
  if troop.leaderId == roleId then
    troop.leaderId = troop.members[1]
    operate(troop.leaderId, troop, T.UP_LEADER, troop.leaderId)
  end
  T.syncTroop(troop)
end

function T.join(troop, roleId)
  local old = T.troopOf(roleId)
  if old == troop then return true end
  if #troop.members >= T.limit() then
    S.trace('SRV troop ' .. troop.troopId .. ' full, ' .. roleId .. ' not added')
    return false
  end
  if old then T.removeMember(old, roleId, T.LEAVE) end
  troop.members[#troop.members + 1] = roleId
  T.roleTroop[roleId] = troop.troopId
  T.invites[roleId], T.applies[roleId] = nil, nil
  S.trace('SRV troop ' .. troop.troopId .. ' joined by ' .. roleId)
  T.syncTroop(troop)
  return true
end

local function inviteInfo(fromId, isInvite)
  local troop = T.troopOf(fromId)
  local info = InviteInfo:New()
  info.basicRoleInfo, info.zhanjuId, info.isInvite = T.basicInfo(fromId), zhanjuId(), isInvite
  info.troopMateNum = troop and #troop.members or 0
  info.battleInfo = RoleBattleInfo:New()
  return info
end

local function fresh(list, key)
  local at = list and list[key]
  return at and os.time() - at <= T.INVITE_SECONDS
end

-- Teammates on the map: TeammateInfo per teammate, own entry left out (the client keeps its own mark in
-- MapMgr.SelfMarkPoint and its own arrow separately).
local function vector(v)
  local out = Vector:New()
  out.x, out.y, out.z = v.X, v.Y, v.Z
  return out
end

local function markVector(m)
  local out = Vector:New()
  out.x, out.y, out.z = m.x, m.y, m.z or 0
  return out
end

function T.teammateInfo(roleId)
  local p = T.record(roleId)
  local info = TeammateInfo:New()
  info.roleId = roleId
  local pawn = p and p.pawn
  if valid(pawn) then
    info.isDead, info.hp, info.maxHp = pawn.bDead and true or false, math.floor(pawn.Hp or 0), math.floor(pawn.MaxHp or 100)
    info.position = vector(pawn:K2_GetActorLocation())
    local r = Rotator:New()
    local rot = pawn:K2_GetActorRotation()
    r.pitch, r.yaw, r.roll = rot.Pitch, rot.Yaw, rot.Roll
    info.rotator = r
  else
    info.isDead, info.hp, info.maxHp = true, 0, 100
    info.position, info.rotator = Vector:New(), Rotator:New()
  end
  local mark = T.marks[roleId]
  info.hasMark = mark ~= nil
  info.markPos = mark and markVector(mark) or Vector:New()
  return info
end

function T.sendTeammates(troop)
  local infos = {}
  for _, roleId in ipairs(troop.members) do infos[roleId] = T.teammateInfo(roleId) end
  for _, roleId in ipairs(troop.members) do
    if T.online(roleId) then
      local msg = STeammateInfos:New()
      local list = {}
      for _, other in ipairs(troop.members) do
        if other ~= roleId then list[#list + 1] = infos[other] end
      end
      msg.teammates = list
      sendTo(roleId, msg)
    end
  end
end

T.names = {}
function T.tick()
  local renamed = false
  for _, p in ipairs(S.loggedInPlayers()) do
    local ps = not p.offline and p.pc.PlayerState
    local name = ps and ps:GetPlayerName()
    if name and T.names[p.roleId] ~= name then
      local changed = T.names[p.roleId] ~= nil
      T.names[p.roleId], p.name = name, name
      local troop = T.troopOf(p.roleId)
      if changed then
        renamed = true
        if troop then T.syncTroop(troop) end
      end
    end
  end
  if renamed then T.pushFriends() end
  for _, troop in pairs(T.troops) do
    for _, roleId in ipairs(troop.members) do
      local state = stateOf(roleId)
      if T.states[roleId] ~= state then
        T.states[roleId] = state
        sendTeam(troop, stateMsg(roleId, state))
      end
    end
    if #troop.members > 1 then T.sendTeammates(troop) end
  end
  T.tickRescues()
end

-- "Friends in this session": until a GS with real friend lists exists, every player on this server is
-- listed as a friend, online ones with this battle in battleIdList (recruit_gs_mPanel:SetFriendInviteList).
function T.friendInfo(roleId)
  local p = T.online(roleId)
  local troop = T.troopOf(roleId)
  local role = RoleInfo:New()
  role.info, role.isOnline, role.isInBattle = T.basicInfo(roleId), p ~= nil, p ~= nil
  role.offlineTime, role.level = p and 0 or os.time(), 1
  role.troopStatus = troop and #troop.members or 0
  role.currentBattleId = p and zhanjuId() or 0
  role.battleIdList = p and {zhanjuId()} or {}
  role.language, role.achieveId, role.timeZone, role.modePreference = 0, 0, 0, 0
  role.isRecent, role.recentTime, role.battleInfo = false, 0, RoleBattleInfo:New()
  local friend = FriendRoleInfo:New()
  friend.friendRole, friend.intimacyValue, friend.intimacyType = role, 0, 0
  friend.buildTime, friend.clanId, friend.roleTitle = 0, 0, RoleTitle:New()
  return friend
end

function T.sendFriends(player)
  local seen, list = {}, {}
  for _, p in pairs(S.players) do
    if p.roleId ~= player.roleId and not seen[p.roleId] and p.loggedIn then
      seen[p.roleId] = true
      list[#list + 1] = T.friendInfo(p.roleId)
    end
  end
  local msg = SGetFriendByIds:New()
  msg.roleInfos = list
  S.send(player.pc, msg)
end

function T.pushFriends()
  for _, p in ipairs(S.loggedInPlayers()) do
    if not p.offline then T.sendFriends(p) end
  end
end

local function sendMark(toId, roleId)
  local mark = T.marks[roleId]
  local msg
  if mark then
    msg = SMakeMark:New()
    msg.roleId, msg.position = roleId, markVector(mark)
  else
    msg = SRemoveMark:New()
    msg.roleId = roleId
  end
  sendTo(toId, msg)
end

local function markAudience(roleId)
  local troop = T.troopOf(roleId)
  return troop and troop.members or {roleId}
end

function T.onLogin(player)
  local roleId = player.roleId
  if T.marks[roleId] then sendMark(roleId, roleId) end
  local troop = T.troopOf(roleId)
  if troop then
    T.states[roleId] = nil
    T.syncTroop(troop)
    for _, other in ipairs(troop.members) do
      if other ~= roleId and T.marks[other] then sendMark(roleId, other) end
    end
  else
    T.pushFriends()
  end
end

function T.onLeave()
  T.pushFriends()
end

-- Rescue of a knocked teammate (SavePeopleState): CStartSavePeople, then Consts_Bs.SAVE_PLAYER_NEED_TIME ms.
function T.tickRescues()
  local need = (Consts_Bs.SAVE_PLAYER_NEED_TIME or 10000) / 1000
  for targetId, r in pairs(T.rescues) do
    local target, rescuer = T.record(targetId), T.online(r.rescuerId)
    local pawn = target and target.pawn
    if not valid(pawn) or not pawn.bSecondHp or pawn.bDead or not rescuer or not T.sameTeam(targetId, r.rescuerId) then
      T.stopRescue(targetId)
    elseif os.time() - r.startedAt >= need then
      T.rescues[targetId] = nil
      pawn:SetSecondHp_Server(false)
      pawn.Hp = T.RESCUE_HP
      target.knockCause = nil
      T.broadcastRescue(targetId, r.rescuerId, SStopBeRescue)
      S.trace('SRV role ' .. targetId .. ' rescued by ' .. r.rescuerId)
    end
  end
end

function T.broadcastRescue(targetId, rescuerId, cls)
  local msg = cls:New()
  msg.roleId, msg.beSaveRoleId = rescuerId, targetId
  local troop = T.troopOf(targetId)
  if troop then sendTeam(troop, msg) else sendTo(targetId, msg) end
end

function T.stopRescue(targetId)
  local r = T.rescues[targetId]
  if not r then return end
  T.rescues[targetId] = nil
  T.broadcastRescue(targetId, r.rescuerId, SStopBeRescue)
end

function T.collect()
  local troops = {}
  for _, troop in pairs(T.troops) do
    troops[#troops + 1] = {troopId = troop.troopId, leaderId = troop.leaderId, members = troop.members}
  end
  local marks = {}
  for roleId, m in pairs(T.marks) do marks[#marks + 1] = {roleId = roleId, x = m.x, y = m.y, z = m.z} end
  return {troops = troops, marks = marks, nextTroopId = T.nextTroopId}
end

function T.load(data)
  if not data then return end
  T.nextTroopId = math.max(T.nextTroopId, data.nextTroopId or 1)
  for _, t in ipairs(data.troops or {}) do
    local troop = {troopId = t.troopId, leaderId = t.leaderId, members = {}}
    for _, id in ipairs(t.members or {}) do
      troop.members[#troop.members + 1] = id
      T.roleTroop[id] = troop.troopId
    end
    if #troop.members > 0 then T.troops[troop.troopId] = troop end
  end
  for _, m in ipairs(data.marks or {}) do T.marks[m.roleId] = {x = m.x, y = m.y, z = m.z} end
end

function T.install(server)
  S = server
  local h = S.handlers

  function h.CMakeMark(player, msg)
    if not player or not msg.position then return end
    T.marks[player.roleId] = {x = msg.position.x or 0, y = msg.position.y or 0, z = msg.position.z or 0}
    for _, roleId in ipairs(markAudience(player.roleId)) do sendMark(roleId, player.roleId) end
  end

  function h.CRemoveMark(player)
    if not player then return end
    T.marks[player.roleId] = nil
    for _, roleId in ipairs(markAudience(player.roleId)) do sendMark(roleId, player.roleId) end
  end

  function h.CMakePersonalMark(player, msg)
    if not player then return end
    local out = SMakePersonalMark:New()
    out.pos, out.typeId, out.insId = msg.pos, msg.typeId, T.nextPersonalMarkId
    T.nextPersonalMarkId = T.nextPersonalMarkId + 1
    for _, roleId in ipairs(markAudience(player.roleId)) do sendTo(roleId, out) end
  end

  function h.CCreateTroop(player)
    if not player or T.troopOf(player.roleId) then return end
    T.syncTroop(T.create(player.roleId), true)
  end

  function h.CInviteRole(player, msg)
    if not player then return end
    local otherId = msg.otherId
    local troop = T.troopOf(player.roleId)
    if not troop then
      troop = T.create(player.roleId)
      T.syncTroop(troop, true)
    end
    if T.troopOf(otherId) == troop or not T.online(otherId) then return end
    if #troop.members >= T.limit() then return end
    T.invites[otherId] = T.invites[otherId] or {}
    T.invites[otherId][player.roleId] = os.time()
    local out = STroopInvite:New()
    out.info = inviteInfo(player.roleId, true)
    sendTo(otherId, out)
    S.trace('SRV troop invite ' .. player.roleId .. ' -> ' .. otherId)
  end

  function h.CHandleTroopInvite(player, msg)
    if not player then return end
    local inviterId = msg.otherId
    local ok = fresh(T.invites[player.roleId], inviterId)
    if T.invites[player.roleId] then T.invites[player.roleId][inviterId] = nil end
    if not msg.accept then
      S.trace('SRV troop invite from ' .. inviterId .. ' refused by ' .. player.roleId)
      return
    end
    local troop = T.troopOf(inviterId)
    if not ok or not troop then
      S.trace('SRV troop invite from ' .. inviterId .. ' to ' .. player.roleId .. ' expired')
      return
    end
    T.join(troop, player.roleId)
  end

  function h.CApplyToTroop(player, msg)
    if not player then return end
    local target = msg.otherId
    local troop = T.troopOf(target)
    local leaderId = troop and troop.leaderId or target
    if troop == T.troopOf(player.roleId) and troop then return end
    T.applies[leaderId] = T.applies[leaderId] or {}
    T.applies[leaderId][player.roleId] = os.time()
    local out = SRoleApplyTroop:New()
    out.info = inviteInfo(player.roleId, false)
    sendTo(leaderId, out)
    S.trace('SRV troop apply ' .. player.roleId .. ' -> leader ' .. leaderId)
  end

  function h.CHandleRoleApply(player, msg)
    if not player then return end
    local applicant = msg.otherId
    local ok = fresh(T.applies[player.roleId], applicant)
    if T.applies[player.roleId] then T.applies[player.roleId][applicant] = nil end
    if not msg.agree or not ok then return end
    local troop = T.troopOf(player.roleId)
    if not troop then
      troop = T.create(player.roleId)
      T.syncTroop(troop, true)
    end
    if troop.leaderId ~= player.roleId then return end
    T.join(troop, applicant)
  end

  function h.CRefuseAllTroop(player)
    if player then T.invites[player.roleId], T.applies[player.roleId] = nil, nil end
  end

  function h.CTroopOperateCMD(player, msg)
    if not player then return end
    local troop = T.troopOf(player.roleId)
    if not troop then return end
    if msg.operateType == T.LEAVE then
      T.removeMember(troop, player.roleId, T.LEAVE)
    elseif troop.leaderId ~= player.roleId or not T.sameTeam(player.roleId, msg.otherId) then
      S.trace('SRV troop op ' .. tostring(msg.operateType) .. ' refused for ' .. player.roleId)
    elseif msg.operateType == T.KICK then
      T.removeMember(troop, msg.otherId, T.KICK)
    elseif msg.operateType == T.UP_LEADER then
      troop.leaderId = msg.otherId
      operate(msg.otherId, troop, T.UP_LEADER, msg.otherId)
      T.syncTroop(troop)
    end
  end

  function h.CGetRoleTroopStatus(player, msg)
    if not player then return end
    local troop = T.troopOf(msg.roleId)
    local out = SGetRoleTroopStatus:New()
    out.troopStatus = troop and #troop.members or 0
    S.send(player.pc, out)
  end

  function h.CGetFriendByIds(player)
    if player then T.sendFriends(player) end
  end

  function h.CStartSavePeople(player, msg)
    if not player then return end
    local targetId = msg.otherId
    local target = T.record(targetId)
    local pawn = target and target.pawn
    if not T.sameTeam(player.roleId, targetId) or not valid(pawn) or not pawn.bSecondHp or pawn.bDead then return end
    local dist = UE4.UKismetMathLibrary.Vector_Distance(player.pawn:K2_GetActorLocation(), pawn:K2_GetActorLocation())
    if dist > (Consts_Bs.RESCUE_TWOPERSON_DIS or 250) + T.RESCUE_SLACK then
      S.trace('SRV rescue of ' .. targetId .. ' refused: ' .. math.floor(dist) .. ' cm away')
      return
    end
    T.rescues[targetId] = {rescuerId = player.roleId, startedAt = os.time()}
    T.broadcastRescue(targetId, player.roleId, SBeRescue)
    S.trace('SRV rescue of ' .. targetId .. ' started by ' .. player.roleId)
  end

  function h.CStopSavePeople(player)
    if not player then return end
    for targetId, r in pairs(T.rescues) do
      if r.rescuerId == player.roleId then T.stopRescue(targetId) end
    end
  end

  function h.CChatMsg(player, msg)
    if not player or not msg.message then return end
    local m = msg.message
    local bean = MsgBean:New()
    bean.chatType, bean.msgType, bean.content, bean.channel = m.chatType, m.msgType, m.content, m.channel
    bean.bubbleId = PersonaliseCfg:Get(m.bubbleId or 0) and m.bubbleId or Consts.CHAT_BUBBLE_AUTO
    local out = SChatMsg:New()
    out.receiverId, out.role, out.zhanjuId, out.message = 0, T.basicInfo(player.roleId), zhanjuId(), bean
    if msg.message.chatType == ChatType.TROOP then
      local troop = T.troopOf(player.roleId)
      if troop then sendTeam(troop, out) end
    elseif msg.message.chatType == ChatType.BATTLE then
      for _, p in ipairs(S.loggedInPlayers()) do
        if not p.offline then S.send(p.pc, out) end
      end
    end
  end
end

function T.startTicks()
  Global.g_Ticker:RegisterTick(T, function()
    local ok, err = pcall(T.tick)
    if not ok then S.trace('SRV troop tick error ' .. tostring(err)) end
    return T.SYNC_MS
  end, T.SYNC_MS)
end

return T
