-- GS sign-in on the battle server. The GS signs roleId|exp|look|nameHex with a secret shared through
-- Res/Config/evo-gs.txt ("secret <value>", "legacy 0|1"); the client puts it in the portal as
-- #evo-role-<RoleId>-gs-<exp>-<sig>-look-...-name-.... The GS also writes Config/evo-bans.txt (banned RoleIds,
-- re-read every 10 s; online ones are kicked with string 957) and Config/evo-gm-gs.txt (admin RoleIds).
local G = {}
G.CONFIG = 'Config/evo-gs.txt'
G.BANS = 'Config/evo-bans.txt'
G.GMS = 'Config/evo-gm-gs.txt'
G.CHECK_SECONDS = 10
G.KICK_GRACE = 12
G.CLOCK_SLACK = 60
G.STR_BANNED = 957
G.STR_OUTDATED = 295
G.STR_ERROR = 37
G.pending = {}
G.bans = {}
G.cfg = nil

local K = {
  0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
  0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
  0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
  0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
  0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
  0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
  0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
  0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
}
local M32 = 0xffffffff

local function rr(x, n) return ((x >> n) | (x << (32 - n))) & M32 end

function G.sha256(msg)
  local h0, h1, h2, h3, h4, h5, h6, h7 = 0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19
  local len = #msg
  msg = msg .. '\128' .. string.rep('\0', (55 - len) % 64) .. string.pack('>I8', len * 8)
  local w = {}
  for chunk = 1, #msg, 64 do
    for i = 0, 15 do w[i] = string.unpack('>I4', msg, chunk + i * 4) end
    for i = 16, 63 do
      local x, y = w[i - 15], w[i - 2]
      w[i] = (w[i - 16] + (rr(x, 7) ~ rr(x, 18) ~ (x >> 3)) + w[i - 7] + (rr(y, 17) ~ rr(y, 19) ~ (y >> 10))) & M32
    end
    local a, b, c, d, e, f, g, h = h0, h1, h2, h3, h4, h5, h6, h7
    for i = 0, 63 do
      local t1 = (h + (rr(e, 6) ~ rr(e, 11) ~ rr(e, 25)) + ((e & f) ~ (~e & g & M32)) + K[i + 1] + w[i]) & M32
      local t2 = ((rr(a, 2) ~ rr(a, 13) ~ rr(a, 22)) + ((a & b) ~ (a & c) ~ (b & c))) & M32
      h, g, f, e, d, c, b, a = g, f, e, (d + t1) & M32, c, b, a, (t1 + t2) & M32
    end
    h0, h1, h2, h3 = (h0 + a) & M32, (h1 + b) & M32, (h2 + c) & M32, (h3 + d) & M32
    h4, h5, h6, h7 = (h4 + e) & M32, (h5 + f) & M32, (h6 + g) & M32, (h7 + h) & M32
  end
  return string.pack('>I4I4I4I4I4I4I4I4', h0, h1, h2, h3, h4, h5, h6, h7)
end

function G.hmacHex(key, msg)
  if #key > 64 then key = G.sha256(key) end
  key = key .. string.rep('\0', 64 - #key)
  local ipad = key:gsub('.', function(c) return string.char(c:byte() ~ 0x36) end)
  local opad = key:gsub('.', function(c) return string.char(c:byte() ~ 0x5c) end)
  local digest = G.sha256(opad .. G.sha256(ipad .. msg))
  return (digest:gsub('.', function(c) return string.format('%02x', c:byte()) end))
end

local function dir() return Global._ProjectPersistentDownloadDir end

local function readFile(name)
  local f = io.open(dir() .. name, 'r')
  if not f then return nil end
  local text = f:read('*a')
  f:close()
  return text
end

function G.readConfig()
  local text = readFile(G.CONFIG)
  if not text then return nil end
  local cfg = {legacy = true}
  for line in text:gmatch('[^\r\n]+') do
    local k, v = line:match('^%s*(%w+)%s+(%S+)')
    if k == 'secret' then cfg.secret = v
    elseif k == 'legacy' then cfg.legacy = v ~= '0' end
  end
  return cfg.secret and #cfg.secret >= 32 and cfg or nil
end

local function idSet(text)
  local set = {}
  for id in tostring(text or ''):gmatch('%d+') do set[math.tointeger(tonumber(id))] = true end
  return set
end

function G.reload()
  G.cfg = G.readConfig()
  G.bans = idSet(readFile(G.BANS))
end

function G.isBanned(roleId)
  return roleId ~= nil and G.bans[math.tointeger(roleId)] == true
end

function G.isGm(roleId)
  return idSet(readFile(G.GMS))[math.tointeger(roleId)] == true
end

-- Returns roleId for a valid GS portal; nil, strId to refuse; nil, nil for a legacy portal that may go on.
function G.check(incomingName)
  local portal = tostring(incomingName or '')
  local rid, exp, sig = portal:match('evo%-role%-(%d+)%-gs%-(%d+)%-(%x+)')
  if not rid then
    if G.cfg and not G.cfg.legacy then return nil, G.STR_OUTDATED end
    return nil, nil
  end
  if not G.cfg then return nil, G.STR_ERROR end
  local roleId, expiry = math.tointeger(tonumber(rid)), tonumber(exp)
  if not roleId or not expiry or expiry + G.CLOCK_SLACK < os.time() then return nil, G.STR_ERROR end
  local look = portal:match('%-look%-(%d+%-%d+%-%d+%-%d+%-%d+)') or ''
  local nameHex = portal:match('%-name%-(%x+)') or ''
  if G.hmacHex(G.cfg.secret, rid .. '|' .. exp .. '|' .. look .. '|' .. nameHex) ~= sig:lower() then return nil, G.STR_ERROR end
  if G.isBanned(roleId) then return nil, G.STR_BANNED end
  return roleId, nil
end

function G.tick(S, access)
  local now = os.time()
  if now - (G.lastCheck or 0) < G.CHECK_SECONDS then return end
  G.lastCheck = now
  G.reload()
  for _, player in pairs(S.players) do
    if not player.offline and UE4.UKismetSystemLibrary.IsValid(player.pc) and G.isBanned(player.roleId) then
      if not player.bannedAt then
        player.bannedAt = now
        S.trace('SRV banned role ' .. tostring(player.roleId) .. ' kicked')
        access.kick(S, player.pc, G.STR_BANNED)
      elseif now - player.bannedAt >= G.KICK_GRACE then
        access.drop(S, player.pc, 'banned')
      end
    end
  end
end

return G
