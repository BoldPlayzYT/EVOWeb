-- Local character session using the shipped character and controller blueprints.
-- The missing dedicated-server Lua/gameplay backend is not reconstructed here.
local M = {generation=0}
local MAP = '/Game/Environmental_Maps/Map_04/World_Map_WP_4'
local MODE = '/Game/Characters/Common/Blueprints/BP_SelfGameMode.BP_SelfGameMode_C'

function M.preparePlayer(player)
  if not M.active then return end
  local info = RoleMgr:GetRoleInfo()
  local cfg = CreateRoleCfg:Get(info.createRoleCfgId)
  player.RoleID, player.InstanceId = RoleMgr:GetRoleId(), 1
  player.bOffline, player.bMan, player.bTestMan = false, info.basicInfo.modelIsMan, info.basicInfo.modelIsMan
  player.HairId, player.FaceId = info.hairStyleId, cfg.faceId
  player.BodyId, player.LegId, player.ShoeId = cfg.cloth, cfg.pants, cfg.shoes
  player.HairColor, player.SkinColor = info.hairColorId, info.skinColorId
  player.Hp, player.MaxHp, player.Strength = 100, 100, 100
  player.Hunger, player.Thirsty = Consts_Bs.MAX_HUNGER, Consts_Bs.MAX_THIRSTY
  M.player = player
end

function M.start(trace, onReturn)
  if M.starting then return end
  M.starting, M.active = true, true
  M.generation = M.generation + 1
  local generation = M.generation
  M.trace, M.onReturn = trace, onReturn
  BuildUtils.Test = true
  WarChooseMgr.gameInfo = WarChooseMgr.selectGameInfo
  WarChooseMgr.currentGameId, WarChooseMgr.currentGameName = 900001, 'Local server'
  BagMgr.quickGunId = -1
  BattleMgr.protectRestTime, BattleMgr.isInProtection = 0, false
  RoleMgr._bsInfo = SBsRoleInfo:New()
  RoleMgr._bsInfo.level = 1
  WatchMgr.BsInfo = SBsInfo:New()
  WatchMgr.BsInfo.serverId, WatchMgr.BsInfo.roleId = 900001, RoleMgr:GetRoleId()
  WatchMgr.BsInfo.openTime, WatchMgr.BsInfo.currentTime = os.time(), os.time()
  WatchMgr.BsInfo.worldLevelDay, WatchMgr.BsInfo.day = 1, 1
  WatchMgr.BsInfo.worldLevelRefreshTime, WatchMgr.BsInfo.totalBattleTime = 86400, 604800
  trace('LOCAL original character session requested')
  UIWidgetMgr.ShowTop('WBP_Rotating_loading_m')
  local attempts = 0
  Global.g_Ticker:RegisterTick(M, function()
    if generation ~= M.generation or not M.active then return 0 end
    attempts = attempts + 1
    local world = Global.BattleWorld:GetWorldObject()
    if world and world:GetName() == 'World_Map_WP_4' then
      local pc = UE4.UGameplayStatics.GetPlayerController(world, 0)
      local pawn = UE4.UGameplayStatics.GetPlayerPawn(world, 0)
      if pc and pawn then
        local player = pawn:Cast(Utils.PlayerBPName)
        if player then
          M.preparePlayer(player)
          pc.MyPlayer, player.MyPlayerController = player, pc
          BattleUtils.SelfPlayer, OnlineMgr.PlayerController = player, pc
          pc:SetViewTargetWithBlend(player, 0)
          pc.PlayerCameraManager:StopCameraFade()
          player:EnableGravity(false)
          player:GetCharacterMovement():StopMovementImmediately()
          player:K2_SetActorLocation(UE4.FVector(0, 0, 50000), false, UE4.FHitResult(), true)
          local hit = UE4.FHitResult()
          local ignore = TArray(UE4.AActor); ignore:Add(player)
          UE4.UKismetSystemLibrary.LineTraceSingle(world, UE4.FVector(0,0,100000), UE4.FVector(0,0,-100000),
            UE4.ETraceTypeQuery.TraceTypeQuery1, false, ignore, UE4.EDrawDebugTrace.None, hit, true)
          if hit.bBlockingHit then
            player:K2_SetActorLocation(UE4.FVector(0,0,hit.ImpactPoint.Z + player.CapsuleComponent:GetScaledCapsuleHalfHeight() + 5), false, UE4.FHitResult(), true)
            player:EnableGravity(true)
            player:ToggleCharacterMovement(true)
            player.CanDoFallDamage = false
            player:SetActorHiddenInGame(false)
            Global.BattleWorld:Show()
            Global.g_luaMgr:SetWorldTick(world, true)
            UIWidgetMgr.Hide('WBP_Rotating_loading_m')
            BattleMgr.OnBsLoginFinished()
            BattleMgr.needShowBattleInfo = false
            trace('LOCAL original player grounded: ' .. player:GetName() .. ' terrainZ=' .. hit.ImpactPoint.Z .. ' controller=' .. pc:GetName())
            M.starting = false
            return 0
          end
        end
        if attempts == 1 then trace('LOCAL unexpected default pawn: ' .. pawn:GetName()) end
      end
    end
    if attempts >= 160 then
      trace('LOCAL original player spawn timeout')
      M.starting = false
      return 0
    end
    return 250
  end, 250)
  Utils.Delay(M, 0.25, function()
    local ok, err = xpcall(function()
      UIWidgetMgr.HideAll()
      Global.BattleWorld:Show()
      local world = Global.BattleWorld:GetWorldObject()
      Global.g_luaMgr:SetWorldTick(world, true)
      OnlineMgr.IsInBattle = true
      UE4.UGameplayStatics.OpenLevel(world, MAP, true, 'game=' .. MODE)
      trace('LOCAL character OpenLevel returned')
    end, debug.traceback)
    if not ok then trace(err); M.starting, M.active = false, false end
  end)
end
return M
