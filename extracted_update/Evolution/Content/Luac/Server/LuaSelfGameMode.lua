-- Local adapter for the retained native SelfGameMode/blueprint defaults.
-- The dedicated-server rules are absent; when the replacement BS (EVOServer) runs, it picks player starts.
require('UnLua')
local Mode = Class()

function Mode:FindPlayerStart(Player, IncomingName)
  local server = package.loaded['EVOServer']
  if server and server.running then
    local ok, start = pcall(server.findPlayerStart, self, Player, IncomingName)
    if ok and start then return start end
    if not ok then server.trace('SRV FindPlayerStart error ' .. tostring(start)) end
  end
  return self.Overridden.FindPlayerStart(self, Player, IncomingName)
end

return Mode
