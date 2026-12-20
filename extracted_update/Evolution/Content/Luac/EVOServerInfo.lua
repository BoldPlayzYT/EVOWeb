-- Per-server description kept on the host in Res/Config/evo-server-info.json (re-read on every join).
-- The name reaches the client as GameInfo.name, the field the original GS filled in SStartGame. Our GS is
-- the client adapter, so the BS sends it once more in SSelectGame.gameInfo after login; the adapter keeps it
-- per server address for the next SStartGame and shows it on the battle loading screen.
local SI = {}
SI.FILE = 'Config/evo-server-info.json'
SI.DEFAULT = {name = 'Mission EVO', region = '', description = '', maxPlayers = 0}

local json = require('Json.json')

function SI.read()
  local info = {}
  for k, v in pairs(SI.DEFAULT) do info[k] = v end
  local f = io.open(Global._ProjectPersistentDownloadDir .. SI.FILE, 'r')
  if not f then return info end
  local text = f:read('*a')
  f:close()
  local ok, data = pcall(json.decode, text)
  if ok and type(data) == 'table' then
    for k, v in pairs(data) do info[k] = v end
  end
  if type(info.name) ~= 'string' or info.name == '' then info.name = SI.DEFAULT.name end
  return info
end

function SI.send(S, player)
  local info = SI.read()
  local msg = SSelectGame:New()
  msg.mode, msg.regionId = 0, 0
  local game = GameInfo:New()
  game.gameId, game.mode, game.name, game.ip, game.dsPort, game.regionId = 0, 0, info.name, '', 0, 0
  msg.gameInfo = game
  S.send(player.pc, msg)
end

return SI
