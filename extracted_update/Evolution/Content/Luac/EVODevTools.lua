-- Developer features for local testing: the shipped GM panel and PC keyboard/mouse input.
local D = {}
D.trace = function() end

-- RoleMgr.isGm is normally set by the server (SIsGmChange); the lobby, battle and map panels show WBP_GM_m when it is true.
function D.enableGm()
  RoleMgr.isGm = true
end

-- DefaultInput.ini already binds WASD, mouse look, Space, Shift and others; Android ignores hardware keyboard and mouse unless these are on.
-- Both cvars are read-only at runtime; they are set in config/Evolution/Config/DefaultEngine.ini [ConsoleVariables].
function D.enablePcInput()
  for _, name in ipairs({'Android.EnableHardwareKeyboard', 'Android.EnableMouse'}) do
    local ok, value = pcall(function() return UE4.UKismetSystemLibrary.GetConsoleVariableIntValue(name) end)
    D.trace('DEV ' .. name .. '=' .. tostring(ok and value))
  end
end

-- GM "fly [0|1]": like the shipped dev check-scene mode (ThirdPersonCharacter:BeginCheckScene), the server
-- side turns SyncMove position checks off ("opencheck 0"); its UE "ghost" cheat is compiled out of this
-- build, so the client holds MOVE_Flying itself. Server half: "fly" in experiments/bs-server/EVOServer.lua.
-- Looking up or down while moving climbs or descends.
D.FLY_SPEED = 3000
local flyHolder = {}

local function ownPawn()
  local world = Global.BattleWorld and Global.BattleWorld:GetWorldObject()
  local pc = world and UE4.UGameplayStatics.GetPlayerController(world, 0)
  return pc and pc:K2_GetPawn(), pc
end

function D.setFly(on)
  D.flying = on
  local msg = CGMCommand:New()
  msg.cmd = 'fly ' .. (on and 1 or 0)
  OnlineMgr:SendBs(msg)
  local pawn = ownPawn()
  local move = pawn and pawn:GetCharacterMovement()
  if not on then
    if move then
      move.MaxFlySpeed = pawn.MaxFlySpeed
      if D.flyBraking then move.BrakingDecelerationFlying = D.flyBraking end
      move:SetMovementMode(UE4.EMovementMode.MOVE_Falling)
    end
    return
  end
  if move and not D.flyBraking then D.flyBraking = move.BrakingDecelerationFlying end
  Global.g_Ticker:RegisterTick(flyHolder, function()
    if not D.flying then return 0 end
    local pawn, pc = ownPawn()
    if not pawn or pawn.bDead then return 100 end
    local move = pawn:GetCharacterMovement()
    if move.MovementMode ~= UE4.EMovementMode.MOVE_Flying then move:SetMovementMode(UE4.EMovementMode.MOVE_Flying) end
    move.MaxFlySpeed, move.BrakingDecelerationFlying = D.FLY_SPEED, D.FLY_SPEED * 4
    local accel = move:GetCurrentAcceleration()
    if accel.X * accel.X + accel.Y * accel.Y > 1 then
      local pitch = pc:GetControlRotation().Pitch
      if pitch > 180 then pitch = pitch - 360 end
      pawn:AddMovementInput(UE4.FVector(0, 0, 1), math.sin(math.rad(pitch)) * 1.5, false)
    end
    return 0.001
  end, 0.001)
end

-- Server GM commands typed in the panel carry this client's camera ("@aim x y z pitch yaw"): the server's
-- copy of a remote player's camera is only refreshed by ServerUpdateCamera and can be degrees off, which
-- moved markbox/spawnnpc points far past the crosshair at shallow angles.
local function aimSuffix()
  local _, pc = ownPawn()
  local m = pc and pc.PlayerCameraManager
  if not m then return '' end
  local l, r = m:GetCameraLocation(), m:GetCameraRotation()
  return string.format(' @aim %.1f %.1f %.1f %.3f %.3f', l.X, l.Y, l.Z, r.Pitch, r.Yaw)
end

function D.installGmPanel(panel)
  local onOk = panel.OnOk
  function panel:OnOk()
    local text = tostring(self.m_editGm.Text or '')
    local name = text:match('^(%S+)')
    if name and panel[name] == nil and OnlineMgr.IsInBattle then
      local msg = CGMCommand:New()
      msg.cmd = text .. aimSuffix()
      OnlineMgr:SendBs(msg)
      return
    end
    return onOk(self)
  end
  function panel:fly(on)
    local flag = on == nil and not D.flying or tostring(on) == '1'
    D.setFly(flag)
    D.trace('DEV fly ' .. tostring(flag))
  end
end

return D
