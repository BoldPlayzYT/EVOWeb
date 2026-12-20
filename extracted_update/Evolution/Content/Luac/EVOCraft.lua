-- Crafting, blueprints, the workbench tech tree and the research table for the replacement BS.
-- Contract: docs/reverse-engineering/NETWORK.md, "Crafting and blueprints".
local C = {unlocked = {}, keep = {}, bags = {}, sites = {}, viewers = {}, nextCreateId = 1}
C.USE_DISTANCE = 1000
C.TICK_MS = 1000
-- WarChooseMgr.gameInfo.mode the adapter gives the client (GetMaterialsByGameMode picks per-mode prices by it).
C.GAME_MODE = 8
C.WORKBENCH = 5005
C.RESEARCH_TABLE = 5058
C.FUNC_RECYCLE = 51
C.STR = {material = 8, queueFull = 302, unlocked = 400, noBlueprint = 821, bagFull = 5, locked = 982,
  notRecyclable = 555, breakQueueFull = 117}
local POS_BAG, POS_QUICK_USE = 0, 2

local function valid(a) return a and UE4.UKismetSystemLibrary.IsValid(a) end

local function list(v)
  local out = {}
  if v == nil then return out end
  if type(v) == 'table' and v.size and v.get then
    for i = 1, v:size() do out[#out + 1] = v:get(i) end
  else
    for _, x in ipairs(v) do out[#out + 1] = x end
  end
  return out
end

local function mapPairs(m)
  local out = {}
  if m == nil then return out end
  local data = rawget(m, '_data') or m
  for k, v in pairs(data) do
    if type(k) == 'number' then out[k] = v end
  end
  return out
end

local function materialsOf(materials, modeList)
  for _, entry in ipairs(list(modeList)) do
    for _, mode in ipairs(list(entry.modes)) do
      if mode == C.GAME_MODE then return list(entry.materialsDiffType) end
    end
  end
  return list(materials)
end

local function recipeCost(cfg, number)
  local cost = {}
  for _, m in ipairs(materialsOf(cfg.materials, cfg.manufactureModeList)) do
    if m.itemId > 0 and m.number > 0 then cost[m.itemId] = (cost[m.itemId] or 0) + m.number * number end
  end
  return cost
end

local function playerFor(S, roleId)
  for _, p in pairs(S.players) do
    if p.roleId == roleId and not p.offline and p.pc then return p end
  end
end

local function setOf(roleId)
  local set = C.unlocked[roleId]
  if not set then
    set = {}
    C.unlocked[roleId] = set
  end
  return set
end

function C.isUnlocked(roleId, formulaId)
  if not formulaId or formulaId <= 0 then return true end
  local cfg = ManufactureCfg:Get(C.recipeOfFormula(formulaId) or -1)
  if cfg and cfg.unlockLevel == 1 then return true end
  return setOf(roleId)[formulaId] == true
end

function C.recipeOfFormula(formulaId)
  if not C.formulaToRecipe then
    C.formulaToRecipe, C.itemToFormula = {}, {}
    for k, v in pairs(ManufactureCfg) do
      if type(k) == 'number' and v.formulaId and v.formulaId > 0 then
        C.formulaToRecipe[v.formulaId] = k
        C.itemToFormula[v.itemId] = C.itemToFormula[v.itemId] or v.formulaId
      end
    end
  end
  return C.formulaToRecipe[formulaId]
end

function C.formulaOfItem(itemId)
  C.recipeOfFormula(-1)
  return C.itemToFormula[itemId]
end

function C.alert(S, player, stringId)
  S.building.alert(S, player, stringId)
end

local function haveCount(bag, itemId)
  local n = 0
  for _, it in pairs(bag.items) do
    if it.itemId == itemId and (it.posType == POS_BAG or it.posType == POS_QUICK_USE) then n = n + it.number end
  end
  return n
end

local function canPay(S, player, cost)
  local bag = S.inventory.bagOf(player)
  for itemId, n in pairs(cost) do
    if haveCount(bag, itemId) < n then return false end
  end
  return true
end

local function pay(S, player, cost)
  local spent = {}
  for itemId, n in pairs(cost) do
    S.inventory.consume(S, player, itemId, n)
    spent[#spent + 1] = itemId .. 'x' .. n
  end
  table.sort(spent)
  return table.concat(spent, ',')
end

local function canFit(S, player, itemId, n)
  local cfg = ItemCfg:Get(itemId)
  if not cfg then return false end
  local bag = S.inventory.bagOf(player)
  local pile = (cfg.maxPileNum or 0) > 0 and cfg.maxPileNum or 1
  local room = 0
  for _, it in pairs(bag.items) do
    if it.itemId == itemId and (it.posType == POS_BAG or it.posType == POS_QUICK_USE) then room = room + math.max(0, pile - it.number) end
  end
  room = room + math.max(0, bag.capacity - S.inventory.bagCount(bag)) * pile
  if cfg.toQuickUse then
    for index = 0, S.inventory.QUICK_USE_SIZE - 1 do
      if not bag.quickUse[index] then room = room + pile end
    end
  end
  return room >= n
end

-- Refunds go to the bag; what does not fit is dropped at the player's feet.
local function give(S, player, items)
  for _, r in ipairs(items) do
    local state = r.duration and {duration = r.duration, maxDuration = r.maxDuration} or nil
    local added = S.inventory.add(S, player, r.itemId, r.number, state)
    local left = r.number - added
    if left > 0 and valid(player.pawn) then
      local loc = player.pawn:K2_GetActorLocation()
      S.inventory.spawnGround(S, UE4.FVector(loc.X, loc.Y, (S.groundZ(loc.X, loc.Y) or (loc.Z - 90))), r.itemId, left, r.duration, r.maxDuration)
    end
  end
end

local function refundOf(entry)
  if entry.breakItem then
    local it = entry.item or {}
    return {{itemId = entry.cfgId, number = entry.number, duration = it.duration, maxDuration = it.maxDuration}}
  end
  local cfg = ManufactureCfg:Get(entry.cfgId)
  local out = {}
  for itemId, n in pairs(recipeCost(cfg, entry.number)) do
    if entry.item and entry.item.itemId == itemId then
      n = n - 1
      out[#out + 1] = {itemId = itemId, number = 1, duration = entry.item.duration, maxDuration = entry.item.maxDuration}
    end
    if n > 0 then out[#out + 1] = {itemId = itemId, number = n} end
  end
  return out
end

local function infoOf(entry, working)
  local info = BuildingCreateInfo:New()
  info.cfgId, info.number, info.createId = entry.cfgId, entry.number, entry.createId
  info.leftTime, info.isWorking = math.max(0, entry.leftMs), working
  return info
end

-- Building 0 is the bag queue of a player; other ids are buildings with BuildPartCreateCfg.
local function siteOf(id)
  local site = C.sites[id]
  if not site then
    site = {queue = {}, outputs = {}}
    C.sites[id] = site
  end
  return site
end

local function bagQueue(roleId)
  local q = C.bags[roleId]
  if not q then
    q = {}
    C.bags[roleId] = q
  end
  return q
end

local function outputMessage(site)
  local out = CreateOutput:New()
  local items = {}
  for i, o in ipairs(site.outputs) do
    local b = BagItem:New()
    b.posType, b.instanceId, b.itemId, b.number = 0, i, o.itemId, o.number
    local cfg = ItemCfg:Get(o.itemId)
    b.duration, b.maxDuration, b.timeout, b.isBind = cfg and cfg.duration or 0, cfg and cfg.duration or 0, 0, false
    items[#items + 1] = b
  end
  out.outputs = items
  return out
end

local function isAsync(createCfg)
  local ok, v = pcall(function() return createCfg.isAsync end)
  return ok and v == true
end

local function syncInfo(S, player, buildingId, queue, site, createCfg)
  local msg = SSyncCreateInfo:New()
  msg.buildingInstanceId = buildingId
  msg.createOutput = site and outputMessage(site) or CreateOutput:New()
  local map = {}
  for i, entry in ipairs(queue) do map[i] = infoOf(entry, not entry.blocked and (i == 1 or isAsync(createCfg))) end
  msg.createInfo = map
  S.send(player.pc, msg)
end

local function viewersOf(S, buildingId)
  local out = {}
  for roleId in pairs(C.viewers[buildingId] or {}) do
    local p = playerFor(S, roleId)
    if p then out[#out + 1] = p end
  end
  return out
end

local function notify(S, buildingId, roleId, msg)
  if buildingId == 0 then
    local p = playerFor(S, roleId)
    if p then S.send(p.pc, msg) end
    return
  end
  for _, p in ipairs(viewersOf(S, buildingId)) do S.send(p.pc, msg) end
end

local function siteActor(S, buildingId)
  return S.building.actors[buildingId] or (S.containers and S.containers.worldActors[buildingId])
end

local function siteRecord(S, buildingId)
  return S.building.records[buildingId] or (S.containers and S.containers.world[buildingId])
end

local function allowed(S, player, rec)
  return not S.containers or S.containers.canAccess(S, player, rec)
end

local function setHasOutput(S, buildingId, site)
  local actor = siteActor(S, buildingId)
  if valid(actor) then
    pcall(function()
      actor.HasOutput = #site.outputs > 0
      actor:FlushNetDormancy()
    end)
  end
end

local function nearBuilding(S, player, buildingId)
  local actor = siteActor(S, buildingId)
  if not valid(actor) or not valid(player.pawn) then return false end
  return UE4.UKismetMathLibrary.Vector_Distance(actor:K2_GetActorLocation(), player.pawn:K2_GetActorLocation()) <= C.USE_DISTANCE
end

local function buildingCfg(S, buildingId)
  local rec = siteRecord(S, buildingId)
  return rec and BuildPartCfg:Get(rec.cfgId), rec
end

local function contains(v, x)
  for _, y in ipairs(list(v)) do
    if y == x then return true end
  end
  return false
end

-- CStartCreate / CStartResearch: materials are taken when the order is queued; cancelling returns what is left.
function C.start(S, player, cfgId, number, buildingId, chosen)
  local cfg = ManufactureCfg:Get(cfgId)
  if not cfg then return 'unknown recipe ' .. tostring(cfgId) end
  number = math.max(1, math.floor(number or 1))
  local createCfg, queue, site
  if buildingId == 0 then
    if #list(cfg.buildingCfgIds) > 0 then return 'recipe ' .. cfgId .. ' needs a building' end
    createCfg, queue = BuildPartCreateCfg:Get(0), bagQueue(player.roleId)
  else
    local bcfg, rec = buildingCfg(S, buildingId)
    if not bcfg then return 'no building ' .. tostring(buildingId) end
    if not nearBuilding(S, player, buildingId) then return 'too far from ' .. buildingId end
    if not allowed(S, player, rec) then return 'no access to ' .. buildingId end
    if not contains(cfg.buildingCfgIds, rec.cfgId) then return 'recipe ' .. cfgId .. ' not on ' .. rec.cfgId end
    createCfg = BuildPartCreateCfg:Get(rec.cfgId)
    if not createCfg then return 'building ' .. rec.cfgId .. ' does not create' end
    site = siteOf(buildingId)
    queue = site.queue
    C.viewers[buildingId] = C.viewers[buildingId] or {}
    C.viewers[buildingId][player.roleId] = true
  end
  if not C.isUnlocked(player.roleId, cfg.formulaId) then
    C.alert(S, player, C.STR.noBlueprint)
    return 'recipe ' .. cfgId .. ' locked (formula ' .. cfg.formulaId .. ')'
  end
  if #queue >= createCfg.queueLength then
    C.alert(S, player, C.STR.queueFull)
    return 'queue full'
  end
  local cost = recipeCost(cfg, number)
  local bag, it = S.inventory.bagOf(player), nil
  if chosen then
    it = bag.items[chosen]
    if not it or not cost[it.itemId] then return 'research item ' .. tostring(chosen) .. ' not in bag' end
    cost[it.itemId] = cost[it.itemId] - 1
    if cost[it.itemId] <= 0 then cost[it.itemId] = nil end
  end
  if not canPay(S, player, cost) then
    C.alert(S, player, C.STR.material)
    return 'not enough materials for ' .. cfgId .. ' x' .. number
  end
  local item
  if it then
    item = {itemId = it.itemId, duration = it.duration, maxDuration = it.maxDuration}
    it.number = it.number - 1
    local m = SItemNumChanged:New()
    m.instanceId, m.number, m.hideTip = it.instanceId, it.number, true
    S.send(player.pc, m)
    if it.number <= 0 then
      bag.items[chosen] = nil
      for _, slots in ipairs({bag.quickUse, bag.quickGun}) do
        for index, id in pairs(slots) do
          if id == chosen then slots[index] = nil end
        end
      end
      if valid(player.pawn) and player.pawn.CurWeaponInsId == chosen then
        pcall(function() player.pawn:ServerSetCurWeaponInsId_RPC(-1, 0) end)
      end
      S.inventory.syncWeapons(S, player)
    end
  end
  local spent = pay(S, player, cost)
  C.nextCreateId = C.nextCreateId + 1
  local entry = {createId = C.nextCreateId, cfgId = cfgId, number = number, leftMs = cfg.needTime * 1000,
    roleId = player.roleId, item = item}
  queue[#queue + 1] = entry
  local msg = SStartCreate:New()
  msg.cfgId, msg.number, msg.buildingInstanceId = cfgId, number, buildingId
  msg.queueIndex, msg.createId = #queue, entry.createId
  notify(S, buildingId, player.roleId, msg)
  S.persist.save(S, 'craft')
  return string.format('queued %d x%d at %d #%d slot %d for %s%s', cfgId, number, buildingId, entry.createId, #queue,
    spent, item and (' + item ' .. item.itemId) or '')
end

function C.stop(S, player, buildingId, createId)
  local queue
  if buildingId == 0 then
    queue = bagQueue(player.roleId)
  else
    if not nearBuilding(S, player, buildingId) then return 'too far from ' .. tostring(buildingId) end
    queue = siteOf(buildingId).queue
  end
  for i, entry in ipairs(queue) do
    if entry.createId == createId then
      table.remove(queue, i)
      give(S, player, refundOf(entry))
      local msg = SStopCreate:New()
      msg.buildingInstanceId, msg.createId = buildingId, createId
      notify(S, buildingId, player.roleId, msg)
      if i == 1 and #queue > 0 then C.resync(S, buildingId, player.roleId) end
      S.persist.save(S, 'craft')
      return 'cancelled #' .. createId .. ' (' .. entry.cfgId .. ' x' .. entry.number .. ' left)'
    end
  end
  return 'no order #' .. tostring(createId)
end

function C.resync(S, buildingId, roleId)
  if buildingId == 0 then
    local p = playerFor(S, roleId)
    if p then syncInfo(S, p, 0, bagQueue(roleId), nil, BuildPartCreateCfg:Get(0)) end
    return
  end
  local _, rec = buildingCfg(S, buildingId)
  if not rec then return end
  local site = siteOf(buildingId)
  for _, p in ipairs(viewersOf(S, buildingId)) do
    syncInfo(S, p, buildingId, site.queue, site, BuildPartCreateCfg:Get(rec.cfgId))
  end
end

local function placeOutput(site, itemId, n, size)
  local cfg = ItemCfg:Get(itemId)
  local pile = cfg and (cfg.maxPileNum or 0) > 0 and cfg.maxPileNum or 1
  local room = 0
  for _, o in ipairs(site.outputs) do
    if o.itemId == itemId then room = room + math.max(0, pile - o.number) end
  end
  room = room + math.max(0, size - #site.outputs) * pile
  if room < n then return false end
  for _, o in ipairs(site.outputs) do
    if n <= 0 then break end
    if o.itemId == itemId and o.number < pile then
      local k = math.min(pile - o.number, n)
      o.number, n = o.number + k, n - k
    end
  end
  while n > 0 do
    local k = math.min(pile, n)
    site.outputs[#site.outputs + 1] = {itemId = itemId, number = k}
    n = n - k
  end
  return true
end

local function placeAll(site, items, size)
  local copy = {outputs = {}}
  for i, o in ipairs(site.outputs) do copy.outputs[i] = {itemId = o.itemId, number = o.number} end
  for _, m in ipairs(items) do
    if not placeOutput(copy, m.itemId, m.number, size) then return false end
  end
  site.outputs = copy.outputs
  return true
end

local function removeEntry(S, buildingId, entry, queue, createCfg)
  for i, e in ipairs(queue) do
    if e == entry then
      table.remove(queue, i)
      if i == 1 and #queue > 0 and not isAsync(createCfg) then C.resync(S, buildingId, entry.roleId) end
      break
    end
  end
end

-- One recycled unit: BreakItemCfg outputs into the building's output store.
local function finishBreak(S, buildingId, entry, queue, site, createCfg)
  local cfg = BreakItemCfg:Get(entry.cfgId)
  local items = {}
  for _, o in ipairs(list(cfg and cfg.outputs)) do
    if o.itemId > 0 and o.number > 0 then items[#items + 1] = {itemId = o.itemId, number = o.number} end
  end
  if not placeAll(site, items, createCfg.outputSize) then
    entry.blocked = true
    return false
  end
  entry.blocked = nil
  local out = SSyncCreateOutput:New()
  out.buildingInstanceId, out.createOutput = buildingId, outputMessage(site)
  notify(S, buildingId, entry.roleId, out)
  setHasOutput(S, buildingId, site)
  local msg = SFinishBreak:New()
  msg.buildingInstanceId, msg.breakId = buildingId, entry.createId
  notify(S, buildingId, entry.roleId, msg)
  entry.number = entry.number - 1
  S.trace(string.format('SRV recycle done %d at %d for %d (%d left)', entry.cfgId, buildingId, entry.roleId, entry.number))
  if entry.number > 0 then
    entry.leftMs = (cfg and cfg.needTime or 3) * 1000
    return true
  end
  removeEntry(S, buildingId, entry, queue, createCfg)
  return true
end

-- One finished unit of the order: into the bag (bag queue) or the building's output store.
local function finishOne(S, buildingId, entry, queue, site, createCfg)
  if entry.breakItem then return finishBreak(S, buildingId, entry, queue, site, createCfg) end
  local cfg = ManufactureCfg:Get(entry.cfgId)
  local n = cfg.itemCount > 0 and cfg.itemCount or 1
  if buildingId == 0 then
    local player = playerFor(S, entry.roleId)
    if not player then return false end
    if not canFit(S, player, cfg.itemId, n) then
      if not entry.blocked then
        entry.blocked = true
        local msg = SCreateBlocked:New()
        msg.buildingInstanceId = 0
        S.send(player.pc, msg)
        S.trace('SRV craft blocked for ' .. entry.roleId .. ': bag full for ' .. cfg.itemId)
      end
      return false
    end
    entry.blocked = nil
    S.inventory.add(S, player, cfg.itemId, n)
  else
    if not placeOutput(site, cfg.itemId, n, createCfg.outputSize) then
      entry.blocked = true
      return false
    end
    entry.blocked = nil
    local out = SSyncCreateOutput:New()
    out.buildingInstanceId, out.createOutput = buildingId, outputMessage(site)
    notify(S, buildingId, entry.roleId, out)
    setHasOutput(S, buildingId, site)
  end
  local msg = SFinishCreateOne:New()
  msg.buildingInstanceId, msg.createId = buildingId, entry.createId
  notify(S, buildingId, entry.roleId, msg)
  entry.number = entry.number - 1
  S.trace(string.format('SRV craft done %d x%d at %d for %d (%d left)', cfg.itemId, n, buildingId, entry.roleId, entry.number))
  if entry.number > 0 then
    entry.leftMs = cfg.needTime * 1000
    return true
  end
  for i, e in ipairs(queue) do
    if e == entry then
      table.remove(queue, i)
      if i == 1 and #queue > 0 and not isAsync(createCfg) then C.resync(S, buildingId, entry.roleId) end
      break
    end
  end
  return true
end

local function runQueue(S, buildingId, queue, site, createCfg, dt)
  local changed = false
  local async = isAsync(createCfg)
  for _, entry in ipairs({table.unpack(queue)}) do
    entry.leftMs = entry.leftMs - dt
    if entry.leftMs <= 0 then
      entry.leftMs = 0
      if finishOne(S, buildingId, entry, queue, site, createCfg) then changed = true end
    end
    if not async then break end
  end
  return changed
end

function C.tick(S)
  local now = os.time()
  local dt = (now - (C.lastTick or now)) * 1000
  C.lastTick = now
  if dt <= 0 then return end
  local changed = false
  for roleId, queue in pairs(C.bags) do
    local player = #queue > 0 and playerFor(S, roleId)
    if player and player.loggedIn and valid(player.pawn) and not player.pawn.bDead then
      if runQueue(S, 0, queue, nil, BuildPartCreateCfg:Get(0), dt) then changed = true end
    end
  end
  for buildingId, site in pairs(C.sites) do
    local _, rec = buildingCfg(S, buildingId)
    if not rec then
      if S.worldReady and not (S.containers and S.containers.isWorldId(buildingId)) then C.sites[buildingId] = nil end
    elseif #site.queue > 0 then
      if runQueue(S, buildingId, site.queue, site, BuildPartCreateCfg:Get(rec.cfgId), dt) then changed = true end
    end
  end
  if changed then S.persist.save(S, 'craft') end
end

function C.getOutput(S, player, buildingId)
  if buildingId == 0 then
    local queue = bagQueue(player.roleId)
    if queue[1] and queue[1].blocked then
      queue[1].leftMs = 0
      runQueue(S, 0, queue, nil, BuildPartCreateCfg:Get(0), 0)
    end
    return 'bag queue retried'
  end
  if not nearBuilding(S, player, buildingId) then return 'too far from ' .. tostring(buildingId) end
  local _, owner = buildingCfg(S, buildingId)
  if owner and not allowed(S, player, owner) then return 'no access to ' .. buildingId end
  local site = siteOf(buildingId)
  local taken, kept = {}, {}
  for _, o in ipairs(site.outputs) do
    local added = S.inventory.add(S, player, o.itemId, o.number)
    if added > 0 then taken[#taken + 1] = {itemId = o.itemId, number = added} end
    if added < o.number then kept[#kept + 1] = {itemId = o.itemId, number = o.number - added} end
  end
  site.outputs = {}
  local msg = SGetCreateOutput:New()
  msg.buildingInstanceId, msg.createOutput = buildingId, outputMessage({outputs = taken})
  S.send(player.pc, msg)
  site.outputs = kept
  if #kept > 0 then
    local out = SSyncCreateOutput:New()
    out.buildingInstanceId, out.createOutput = buildingId, outputMessage(site)
    S.send(player.pc, out)
  end
  setHasOutput(S, buildingId, site)
  if site.queue[1] and site.queue[1].blocked then
    local _, rec = buildingCfg(S, buildingId)
    if rec then runQueue(S, buildingId, site.queue, site, BuildPartCreateCfg:Get(rec.cfgId), 0) end
  end
  S.persist.save(S, 'craft')
  local parts = {}
  for _, t in ipairs(taken) do parts[#parts + 1] = t.itemId .. 'x' .. t.number end
  return 'took ' .. table.concat(parts, ',') .. (#kept > 0 and (' kept ' .. #kept .. ' stacks') or '')
end

function C.sync(S, player, buildingId)
  if buildingId == 0 then
    syncInfo(S, player, 0, bagQueue(player.roleId), nil, BuildPartCreateCfg:Get(0))
    return 'bag queue ' .. #bagQueue(player.roleId)
  end
  local _, rec = buildingCfg(S, buildingId)
  if not rec then return 'no building ' .. tostring(buildingId) end
  local createCfg = BuildPartCreateCfg:Get(rec.cfgId)
  if not createCfg then return 'building ' .. rec.cfgId .. ' does not create' end
  if not allowed(S, player, rec) then return 'no access to ' .. buildingId end
  C.viewers[buildingId] = C.viewers[buildingId] or {}
  C.viewers[buildingId][player.roleId] = true
  local site = siteOf(buildingId)
  syncInfo(S, player, buildingId, site.queue, site, createCfg)
  return 'opened ' .. rec.cfgId .. ' #' .. buildingId .. ' queue ' .. #site.queue .. ' outputs ' .. #site.outputs
end

-- CStartBreak: the whole chosen stack (or msg.number of it) goes into the recycler queue.
function C.startBreak(S, player, instanceId, number, buildingId)
  local bcfg, rec = buildingCfg(S, buildingId)
  if not bcfg then return 'no building ' .. tostring(buildingId) end
  if bcfg.functionType ~= C.FUNC_RECYCLE then return 'building ' .. rec.cfgId .. ' does not recycle' end
  if not nearBuilding(S, player, buildingId) then return 'too far from ' .. buildingId end
  if not allowed(S, player, rec) then return 'no access to ' .. buildingId end
  local it = S.inventory.bagOf(player).items[instanceId]
  if not it then return 'no item ' .. tostring(instanceId) end
  local cfg = BreakItemCfg:Get(it.itemId)
  if not cfg then
    C.alert(S, player, C.STR.notRecyclable)
    return 'item ' .. it.itemId .. ' cannot be recycled'
  end
  local createCfg = BuildPartCreateCfg:Get(rec.cfgId)
  local site = siteOf(buildingId)
  if #site.queue >= createCfg.queueLength then
    C.alert(S, player, C.STR.breakQueueFull)
    return 'queue full'
  end
  local part = S.inventory.take(S, player, instanceId, number)
  if not part then return 'cannot take ' .. tostring(instanceId) end
  C.viewers[buildingId] = C.viewers[buildingId] or {}
  C.viewers[buildingId][player.roleId] = true
  C.nextCreateId = C.nextCreateId + 1
  local entry = {createId = C.nextCreateId, cfgId = part.itemId, number = part.number, leftMs = cfg.needTime * 1000,
    roleId = player.roleId, breakItem = true, item = {itemId = part.itemId, duration = part.duration, maxDuration = part.maxDuration}}
  site.queue[#site.queue + 1] = entry
  local msg = SStartBreak:New()
  msg.itemId, msg.number, msg.buildingInstanceId = part.itemId, part.number, buildingId
  msg.queueIndex, msg.breakId = #site.queue, entry.createId
  notify(S, buildingId, player.roleId, msg)
  S.persist.save(S, 'craft')
  return string.format('recycling %d x%d at %d #%d', part.itemId, part.number, buildingId, entry.createId)
end

function C.cancelBreak(S, player, buildingId, breakId)
  if not nearBuilding(S, player, buildingId) then return 'too far from ' .. tostring(buildingId) end
  local queue = siteOf(buildingId).queue
  for i, entry in ipairs(queue) do
    if entry.createId == breakId then
      table.remove(queue, i)
      give(S, player, refundOf(entry))
      local msg = SCancelBreak:New()
      msg.buildingInstanceId, msg.breakId = buildingId, breakId
      notify(S, buildingId, player.roleId, msg)
      S.persist.save(S, 'craft')
      return 'recycle cancelled #' .. breakId .. ' (' .. entry.cfgId .. ' x' .. entry.number .. ' back)'
    end
  end
  return 'no recycle order #' .. tostring(breakId)
end

-- A destroyed building: its output store and the unfinished materials of its queue, as item rows.
function C.spill(S, buildingId)
  local site = C.sites[buildingId]
  C.sites[buildingId], C.viewers[buildingId] = nil, nil
  local items = {}
  if not site then return items end
  for _, o in ipairs(site.outputs) do items[#items + 1] = {itemId = o.itemId, number = o.number} end
  for _, entry in ipairs(site.queue) do
    for _, r in ipairs(refundOf(entry)) do items[#items + 1] = r end
  end
  return items
end

function C.unlock(S, player, formulaId, why)
  setOf(player.roleId)[formulaId] = true
  local msg = SUnlockedReceipt:New()
  msg.receiptId, msg.isGs = formulaId, false
  S.send(player.pc, msg)
  S.persist.save(S, 'unlock')
  S.trace('SRV unlocked ' .. formulaId .. ' for ' .. player.roleId .. ' (' .. why .. ')')
end

-- The client's ItemResearch_mPanel:IsItemCanResearch: a node is open when it has no parent, or one of its
-- parents is unlocked and itself open by the same rule.
function C.canResearch(roleId, id, depth)
  depth = depth or 0
  if depth > 200 then return false end
  if not C.parents then
    C.parents = {}
    for k, v in pairs(ItemResearchCfg) do
      if type(k) == 'number' then
        for _, child in ipairs(list(v.nextlevelIds)) do
          C.parents[child] = C.parents[child] or {}
          table.insert(C.parents[child], k)
        end
      end
    end
  end
  local ps = C.parents[id]
  if not ps then return true end
  for _, p in ipairs(ps) do
    if C.isUnlocked(roleId, p) and C.canResearch(roleId, p, depth + 1) then return true end
  end
  return false
end

function C.research(S, player, buildingId, researchId)
  local cfg = ItemResearchCfg:Get(researchId)
  if not cfg then return 'unknown research ' .. tostring(researchId) end
  local bcfg = buildingCfg(S, buildingId)
  if not bcfg or bcfg.protoId ~= C.WORKBENCH then return 'not a workbench ' .. tostring(buildingId) end
  if not nearBuilding(S, player, buildingId) then return 'too far from ' .. buildingId end
  if C.isUnlocked(player.roleId, researchId) then
    C.alert(S, player, C.STR.unlocked)
    return 'already unlocked ' .. researchId
  end
  if cfg.workbenchLv > bcfg.lv then return 'workbench lv ' .. bcfg.lv .. ' < ' .. cfg.workbenchLv end
  if not C.canResearch(player.roleId, researchId) then return 'parent locked for ' .. researchId end
  local cost = {}
  for _, m in ipairs(materialsOf(cfg.materials, cfg.researchModeList)) do
    if m.itemId > 0 and m.number > 0 then cost[m.itemId] = (cost[m.itemId] or 0) + m.number end
  end
  if not canPay(S, player, cost) then
    C.alert(S, player, C.STR.material)
    return 'not enough materials for research ' .. researchId
  end
  local spent = pay(S, player, cost)
  C.unlock(S, player, researchId, 'tech tree')
  return 'researched ' .. researchId .. ' for ' .. spent
end

-- A blueprint item (ItemType.Formula / BuildFormula / VehicleFormula) is used up and its formula unlocked.
function C.useItem(S, player, instanceId)
  local bag = S.inventory.bagOf(player)
  local it = bag.items[instanceId]
  if not it then return 'no item ' .. tostring(instanceId) end
  local cfg = ItemCfg:Get(it.itemId)
  local ct = cfg and cfg.childType
  if ct ~= ItemType.Formula and ct ~= ItemType.BuildFormula and ct ~= ItemType.VehicleFormula then
    return 'not a blueprint ' .. it.itemId
  end
  if not C.recipeOfFormula(it.itemId) then return 'no recipe for blueprint ' .. it.itemId end
  if C.isUnlocked(player.roleId, it.itemId) then
    C.alert(S, player, C.STR.unlocked)
    return 'already unlocked ' .. it.itemId
  end
  S.inventory.consume(S, player, it.itemId, 1)
  C.unlock(S, player, it.itemId, 'blueprint item')
  return 'learned blueprint ' .. it.itemId
end

-- Death: the bag queue is cancelled and its materials go into the bag right before it drops.
function C.cancelBagQueue(S, player)
  local queue = C.bags[player.roleId]
  if not queue or #queue == 0 then return end
  local bag = S.inventory.bagOf(player)
  local capacity = bag.capacity
  bag.capacity = 100000
  for _, entry in ipairs(queue) do
    for _, r in ipairs(refundOf(entry)) do
      local state = r.duration and {duration = r.duration, maxDuration = r.maxDuration} or nil
      S.inventory.add(S, player, r.itemId, r.number, state)
    end
    local msg = SStopCreate:New()
    msg.buildingInstanceId, msg.createId = 0, entry.createId
    S.send(player.pc, msg)
  end
  bag.capacity = capacity
  S.trace('SRV craft queue of ' .. player.roleId .. ' cancelled at death: ' .. #queue .. ' orders')
  C.bags[player.roleId] = {}
end

function C.sendLogin(S, player)
  local ids = {}
  for id in pairs(setOf(player.roleId)) do ids[#ids + 1] = id end
  table.sort(ids)
  local msg = SUnlockedReceiptIds:New()
  msg.receiptIds, msg.isGs = ids, false
  S.send(player.pc, msg)
  local keep = {}
  for id in pairs(C.keep[player.roleId] or {}) do keep[#keep + 1] = id end
  table.sort(keep)
  local k = SAllKeepedRecipes:New()
  k.recipeIds = keep
  S.send(player.pc, k)
  local queue = C.bags[player.roleId]
  if queue and #queue > 0 then
    for _, entry in ipairs(queue) do entry.blocked = nil end
    syncInfo(S, player, 0, queue, nil, BuildPartCreateCfg:Get(0))
  end
end

local function entryToJson(e)
  return {createId = e.createId, cfgId = e.cfgId, number = e.number, leftMs = e.leftMs, roleId = e.roleId, item = e.item,
    breakItem = e.breakItem}
end

function C.collect()
  local out = {unlocked = {}, keep = {}, bags = {}, sites = {}, nextCreateId = C.nextCreateId}
  for roleId, set in pairs(C.unlocked) do
    local ids = {}
    for id in pairs(set) do ids[#ids + 1] = id end
    table.sort(ids)
    out.unlocked[tostring(roleId)] = ids
  end
  for roleId, set in pairs(C.keep) do
    local ids = {}
    for id in pairs(set) do ids[#ids + 1] = id end
    out.keep[tostring(roleId)] = ids
  end
  for roleId, queue in pairs(C.bags) do
    if #queue > 0 then
      local q = {}
      for _, e in ipairs(queue) do q[#q + 1] = entryToJson(e) end
      out.bags[tostring(roleId)] = q
    end
  end
  for id, site in pairs(C.sites) do
    if #site.queue > 0 or #site.outputs > 0 then
      local q = {}
      for _, e in ipairs(site.queue) do q[#q + 1] = entryToJson(e) end
      out.sites[tostring(id)] = {queue = q, outputs = site.outputs}
    end
  end
  return out
end

function C.load(data)
  if not data then return end
  C.nextCreateId = math.max(C.nextCreateId, data.nextCreateId or 0)
  for roleId, ids in pairs(data.unlocked or {}) do
    local set = {}
    for _, id in ipairs(ids) do set[id] = true end
    C.unlocked[tonumber(roleId)] = set
  end
  for roleId, ids in pairs(data.keep or {}) do
    local set = {}
    for _, id in ipairs(ids) do set[id] = true end
    C.keep[tonumber(roleId)] = set
  end
  for roleId, q in pairs(data.bags or {}) do C.bags[tonumber(roleId)] = q end
  for id, site in pairs(data.sites or {}) do
    C.sites[tonumber(id)] = {queue = site.queue or {}, outputs = site.outputs or {}}
  end
end

function C.restoreOutputs(S)
  for id, site in pairs(C.sites) do setHasOutput(S, id, site) end
end

local function handle(S, name, fn)
  S.handlers[name] = function(player, msg)
    if not player then return end
    local ok, result = pcall(fn, player, msg)
    S.trace('SRV ' .. name .. ' by ' .. player.roleId .. ': ' .. tostring(result) .. (ok and '' or ' (error)'))
  end
end

function C.install(S)
  handle(S, 'CStartCreate', function(player, msg)
    return C.start(S, player, msg.cfgId, msg.number, msg.buildingInstanceId or 0)
  end)
  handle(S, 'CStartResearch', function(player, msg)
    local cfg = ManufactureCfg:Get(msg.cfgId)
    if not cfg then return 'unknown recipe ' .. tostring(msg.cfgId) end
    local itemId = materialsOf(cfg.materials, cfg.manufactureModeList)[1].itemId
    local bag = S.inventory.bagOf(player)
    local chosen
    for id in pairs(mapPairs(msg.instanceId2Number)) do
      if bag.items[id] and bag.items[id].itemId == itemId then chosen = id end
    end
    if not chosen then
      C.alert(S, player, C.STR.material)
      return 'research item ' .. itemId .. ' not offered'
    end
    return C.start(S, player, msg.cfgId, 1, msg.buildingInstanceId, chosen)
  end)
  handle(S, 'CStopCreate', function(player, msg) return C.stop(S, player, msg.buildingInstanceId or 0, msg.createId) end)
  handle(S, 'CSyncCreateInfo', function(player, msg) return C.sync(S, player, msg.buildingInstanceId or 0) end)
  handle(S, 'CGetCreateOutput', function(player, msg) return C.getOutput(S, player, msg.buildingInstanceId or 0) end)
  handle(S, 'CResearchReceipt', function(player, msg) return C.research(S, player, msg.buildingInsId, msg.cfgId) end)
  handle(S, 'CUseItem', function(player, msg) return C.useItem(S, player, msg.instanceId) end)
  handle(S, 'CStartBreak', function(player, msg)
    return C.startBreak(S, player, msg.itemInstanceId, msg.number, msg.buildingInstanceId)
  end)
  handle(S, 'CCancelBreak', function(player, msg) return C.cancelBreak(S, player, msg.buildingInstanceId, msg.breakId) end)
  handle(S, 'CKeepRecipe', function(player, msg)
    C.keep[player.roleId] = C.keep[player.roleId] or {}
    C.keep[player.roleId][msg.recipeId] = msg.addOrRemove and true or nil
    local reply = SKeepRecipe:New()
    reply.recipeId, reply.addOrRemove = msg.recipeId, msg.addOrRemove
    S.send(player.pc, reply)
    return 'keep ' .. tostring(msg.recipeId) .. ' ' .. tostring(msg.addOrRemove)
  end)
  local dropBag = S.inventory.dropBag
  S.inventory.dropBag = function(S_, player, location)
    pcall(C.cancelBagQueue, S_, player)
    return dropBag(S_, player, location)
  end
  function S.gm.unlock(player, id)
    id = tonumber(id)
    if not id or not C.recipeOfFormula(id) then return 'usage: unlock <formulaId>' end
    C.unlock(S, player, id, 'gm')
    return 'unlocked ' .. id
  end
  function S.gm.unlockall(player)
    local n = 0
    for k, v in pairs(ManufactureCfg) do
      if type(k) == 'number' and v.formulaId > 0 and v.unlockLevel ~= 1 and not setOf(player.roleId)[v.formulaId] then
        setOf(player.roleId)[v.formulaId] = true
        n = n + 1
      end
    end
    C.sendLogin(S, player)
    S.persist.save(S, 'unlock')
    return 'unlocked ' .. n .. ' recipes'
  end
  function S.gm.lockall(player)
    C.unlocked[player.roleId] = {}
    C.sendLogin(S, player)
    S.persist.save(S, 'unlock')
    return 'recipes locked; the client keeps old ones until it rejoins'
  end
  function S.gm.recipes(player)
    local n = 0
    for _ in pairs(setOf(player.roleId)) do n = n + 1 end
    return n .. ' unlocked recipes, bag queue ' .. #bagQueue(player.roleId)
  end
end

function C.startTicks(S)
  Global.g_Ticker:RegisterTick(C, function()
    local ok, err = pcall(C.tick, S)
    if not ok then S.trace('SRV craft tick error ' .. tostring(err)) end
    return C.TICK_MS
  end, C.TICK_MS)
end

return C
