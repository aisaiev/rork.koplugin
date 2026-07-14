local dkjson = require("dkjson")

local Auth = {}
Auth.__index = Auth

local API_BASE = "https://api.researcher.cloud"
local OBFUSCATION_KEY = "rork:koreader"

local bxor
local ok, bit = pcall(require, "bit")
if ok then
  bxor = bit.bxor
else
  function bxor(a, b)
    local r, m = 0, 1
    while a > 0 or b > 0 do
      local ab, bb = a % 2, b % 2
      if ab ~= bb then r = r + m end
      a, b = math.floor(a / 2), math.floor(b / 2)
      m = m * 2
    end
    return r
  end
end

local function obfuscate(str)
  if not str then return nil end
  local result = {}
  for i = 1, #str do
    local byte = string.byte(str, i)
    local key_byte = string.byte(OBFUSCATION_KEY, ((i - 1) % #OBFUSCATION_KEY) + 1)
    table.insert(result, string.format("%02x", bxor(byte, key_byte)))
  end
  return table.concat(result)
end

local function deobfuscate(hex_str)
  if not hex_str or #hex_str == 0 then return nil end
  local result = {}
  for i = 1, #hex_str, 2 do
    local byte = tonumber(string.sub(hex_str, i, i + 1), 16)
    local key_byte = string.byte(OBFUSCATION_KEY, (((i - 1) / 2) % #OBFUSCATION_KEY) + 1)
    table.insert(result, string.char(bxor(byte, key_byte)))
  end
  return table.concat(result)
end

function Auth.create(http_client, settings)
  local self = setmetatable({
    http_client = http_client,
    settings = settings,
  }, Auth)
  return self
end

function Auth:login(email, password)
  local url = API_BASE .. "/login/"
  local headers = { ["Content-Type"] = "application/json" }
  local body = dkjson.encode({ email = email, password = password })

  local status, response_body = self.http_client:request("POST", url, headers, body)
  if status ~= 200 then
    return nil, "Login failed: HTTP " .. tostring(status)
  end

  local ok, parsed = pcall(dkjson.decode, response_body)
  if not ok or not parsed then
    return nil, "Failed to parse login response"
  end

  if not parsed.token then
    return nil, parsed.error or "Login failed: unauthorized"
  end

  self:store_credentials(email, password, parsed.token)
  return true, parsed
end

function Auth:reauthenticate()
  local email = self.settings:readSetting("rork_email")
  local encrypted = self.settings:readSetting("rork_password_encrypted")
  if not email or not encrypted then
    return nil, "No stored credentials for re-authentication"
  end

  local password = deobfuscate(encrypted)
  if not password then
    return nil, "Failed to decrypt stored password"
  end

  local url = API_BASE .. "/reauthenticate/"
  local headers = { ["Content-Type"] = "application/json" }
  local body = dkjson.encode({ email = email, password = password })

  local status, response_body = self.http_client:request("POST", url, headers, body)
  if status ~= 200 then
    return nil, "Re-authentication failed: HTTP " .. tostring(status)
  end

  local ok, parsed = pcall(dkjson.decode, response_body)
  if not ok or not parsed then
    return nil, "Failed to parse re-authentication response"
  end

  self.settings:saveSetting("rork_token", parsed.token)
  return true, parsed
end

function Auth:store_credentials(email, password, token)
  self.settings:saveSetting("rork_email", email)
  self.settings:saveSetting("rork_password_encrypted", obfuscate(password))
  self.settings:saveSetting("rork_token", token)
end

function Auth:get_token()
  return self.settings:readSetting("rork_token")
end

function Auth:get_email()
  return self.settings:readSetting("rork_email")
end

function Auth:is_authenticated()
  return self:get_token() ~= nil
end

function Auth:clear()
  self.settings:clearSetting("rork_token")
  self.settings:clearSetting("rork_email")
  self.settings:clearSetting("rork_password_encrypted")
end

return Auth
