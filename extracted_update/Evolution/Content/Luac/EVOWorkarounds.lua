-- Temporary workarounds for engine/content defects whose root cause is not fixed yet.
-- Each entry names the symptom, the evidence and how to remove it once the cause is fixed.
local W = {}
W.trace = function() end

-- Black 3D lobby (docs/reverse-engineering/FINDINGS.md, "Rendering and minimap fixes").
-- In many emulator sessions rendering into offscreen render targets does nothing from startup on.
-- Re-creating the Android surface by toggling r.MobileContentScaleFactor restores it.
-- Remove when the GL state cause is found and fixed.
function W.renderTargetsWork()
  local K, world = UE4.UKismetRenderingLibrary, Global.g_gameInstance
  local rt = K.CreateRenderTarget2D(world, 16, 16, UE4.ETextureRenderTargetFormat.RTF_RGBA8, UE4.FLinearColor(0, 0, 0, 1), false)
  K.ClearRenderTarget2D(world, rt, UE4.FLinearColor(0, 0, 1, 1))
  return K.ReadRenderTargetPixel(world, rt, 4, 4).B > 200
end

function W.repairRendering(stage, always)
  if W.repairingRender then return true end
  local ok, works = pcall(W.renderTargetsWork)
  W.trace('RENDER ' .. stage .. ' offscreen=' .. tostring(ok and works))
  if not ok or (works and not always) then return false end
  W.repairingRender = true
  local function set(scale)
    UE4.UKismetSystemLibrary.ExecuteConsoleCommand(Global.g_gameInstance, 'r.MobileContentScaleFactor ' .. scale, nil)
  end
  set('0.99')
  Utils.Delay(W, 1.0, function()
    set('1.0')
    Utils.Delay(W, 1.0, function()
      local ok2, works2 = pcall(W.renderTargetsWork)
      W.trace('RENDER ' .. stage .. ' repaired offscreen=' .. tostring(ok2 and works2))
      W.repairingRender = false
    end)
  end)
  return true
end

-- White minimap and full map (docs/reverse-engineering/UNKNOWNS.md, item 5).
-- The base /Game/UI/UI_Mobile/Texture/map package does not resolve under the ru culture; its L10N/en copy does.
-- Remove when base packages with an L10N variant load again (or a ru variant is available).
function W.fixMinimapTexture()
  local localized = '/Game/L10N/en/UI/UI_Mobile/Texture/map.map'
  if not UE4.UObject.Load(MapMgr.mapPath) and UE4.UObject.Load(localized) then
    MapMgr.mapPath = localized
  end
  W.trace('MAP minimap texture ' .. MapMgr.mapPath)
end

-- OnRep_bDead(true) plays the death montage (about 8 s). After a quick rebirth it keeps playing and the
-- character stays in the dying pose; the server cannot stop it (MultStopMontage skips the owner and this
-- UnLua has no Overridden). Stop it on any living character that still plays it.
-- The character Blueprint normally creates its crosshair widget (Hud) for the local player. When the pawn
-- arrives from a remote server it stays nil, and BowWeapon errors on Hud after every arrow, leaving the
-- player stuck aiming (Aim_Released never runs).
W.CROSSHAIR = '/Game/Characters/Common/Blueprints/UI/Crosshair.Crosshair_C'
function W.createCrosshair(character)
  local widget = UE4.UWidgetBlueprintLibrary.Create(character, UE4.UClass.Load(W.CROSSHAIR), character:GetController())
  character.Hud = widget
  widget:AddToViewport()
  character:SetCrossHair()
  W.trace('POSE crosshair widget created for ' .. character:GetName())
end

W.deathMontages = {Man_DieOut_Montage = true, Women_DieOut_Montage = true}
function W.fixRebirthPose()
  if W.poseTicker then return end
  W.poseTicker = {}
  Global.g_Ticker:RegisterTick(W.poseTicker, function()
    local world = Global.BattleWorld and Global.BattleWorld:GetWorldObject()
    if not world then return 500 end
    pcall(function()
      local arr = UE4.TArray(UE4.AActor)
      UE4.UGameplayStatics.GetAllActorsOfClass(world, UE4.ACharacter, arr)
      for i = 1, arr:Length() do
        local c = arr:Get(i)
        if c.BaseFSMSystem and not c.Hud and c:IsSelf() then W.createCrosshair(c) end
        if c.BaseFSMSystem and not c.bDead then
          local anim = c.Mesh and c.Mesh:GetAnimInstance()
          local montage = anim and anim:GetCurrentActiveMontage()
          if montage and W.deathMontages[montage:GetName()] then c:StopAnimMontage(montage) end
        end
      end
    end)
    return 500
  end, 500)
  W.trace('POSE death montage watcher started')
end

-- Buildings that already stand on the server replicate while the battle map is still loading. Their Init
-- creates the shared prototype (BuildUtils.CreatePrototypeBuild) in Global.g_gameInstance:GetWorld(), the
-- outgoing world, which is torn down; every part of that cfg then fails InitSocketInfos ("s not IsValid") and
-- has no sockets, so nothing snaps to it. Remove: when prototypes are created in the battle world.
function W.fixBuildPrototypes(module)
  if module.evoProtoFix then return end
  module.evoProtoFix = true
  local function valid(a) return a and UE4.UKismetSystemLibrary.IsValid(a) end
  local function patchUtils()
    if BuildUtils.evoProtoFix then return end
    BuildUtils.evoProtoFix = true
    function BuildUtils.CreatePrototypeBuild(id)
      if BuildUtils.BuildId2UClass:contains(id) then return end
      local b = Global.g_resMgr:Load(BuildUtils.BuildPath .. BuildPartCfg:Get(id).model)
      BuildUtils.BuildId2UClass:add(id, b)
      local transform = UE4.FTransform()
      transform.Translation = BuildUtils.BuildInitPos
      transform.Scale3D = UE4.FVector(1, 1, 1)
      transform.Rotation = UE4.FQuat(0, 0, 0, 0)
      local world = valid(W.protoWorldOf) and W.protoWorldOf:GetWorld() or Global.g_gameInstance:GetWorld()
      local actor = world:SpawnActor(b, transform, UE4.ESpawnActorCollisionHandlingMethod.AlwaysSpawn, nil, nil)
      if actor then
        actor:Init(id)
        actor:SetActorHiddenInGame(true)
        actor:SetEffectComponentActive(false)
        actor.IsProto = true
        BuildUtils.BuildId2BuildObject:add(id, actor)
      end
    end
  end
  function W.dropStalePrototype(id)
    local proto = BuildUtils.BuildId2BuildObject:get(id)
    if proto ~= nil and not valid(proto) then
      BuildUtils.BuildId2BuildObject:remove(id)
      BuildUtils.BuildId2UClass:remove(id)
      W.trace('BUILD stale prototype ' .. tostring(id) .. ' dropped')
    end
  end
  local init = module.Init
  function module:Init(cfgId)
    patchUtils()
    if cfgId and not self.IsProto then W.dropStalePrototype(cfgId) end
    local outer = W.protoWorldOf
    if not outer and not self.IsProto then W.protoWorldOf = self end
    local ok, err = pcall(init, self, cfgId)
    W.protoWorldOf = outer
    if not ok then error(err, 0) end
  end
end

return W
