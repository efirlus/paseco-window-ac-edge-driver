-- bridge_api.lua — wrappers for the paseco-bridge HTTP API.
local json = require "dkjson"
local http = require "http_client"

local M = {}

-- GET /api/ping  -> true | nil,reason
function M.ping(ip, port)
  local code = http.request("GET", ip, port, "/api/ping", "", nil)
  if code == 200 then return true end
  return nil, "http_" .. tostring(code)
end

-- GET /paseco/state -> table {ok, online, age_ms, data={...}} | nil,reason
function M.get_state(ip, port)
  local code, body = http.request("GET", ip, port, "/paseco/state", "", nil)
  if code ~= 200 then return nil, "http_" .. tostring(code) end
  local obj = json.decode(body)
  if type(obj) ~= "table" then return nil, "bad_json" end
  return obj
end

-- POST /paseco/cmd {field:value,...} -> true | nil,reason
function M.send_cmd(ip, port, tbl)
  local body = json.encode(tbl)
  local code = http.request("POST", ip, port, "/paseco/cmd", body,
    { ["Content-Type"] = "application/json" })
  if code == 200 then return true end
  return nil, "http_" .. tostring(code)
end

return M
