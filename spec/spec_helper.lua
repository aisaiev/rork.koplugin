local dkjson = require("dkjson")

local FIXTURE_DIR = "./fixtures"

local function make_mock_http(routes)
  routes = routes or {}
  local history = {}
  return {
    history = history,
    request = function(_, method, url, headers, body)
      table.insert(history, { method = method, url = url, headers = headers, body = body })
      for _, route in ipairs(routes) do
        if route.match(method, url) then
          return route.status, route.body
        end
      end
      return 0, "no route matched"
    end,
  }
end

local function make_mock_settings(overrides)
  overrides = overrides or {}
  local store = {}
  for k, v in pairs(overrides) do
    store[k] = v
  end
  return {
    readSetting = function(_, key) return store[key] end,
    saveSetting = function(_, key, value) store[key] = value end,
    clearSetting = function(_, key) store[key] = nil end,
  }
end

local function parse_fixture_json(filename)
  local path = FIXTURE_DIR .. "/" .. filename
  local f = io.open(path, "r")
  if not f then return nil end
  local content = f:read("*all")
  f:close()
  local ok, parsed = pcall(dkjson.decode, content)
  if ok then return parsed end
  return nil
end

return {
  make_mock_http = make_mock_http,
  make_mock_settings = make_mock_settings,
  parse_fixture_json = parse_fixture_json,
}
