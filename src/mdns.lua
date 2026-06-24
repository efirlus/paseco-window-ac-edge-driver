-- mdns.lua
--
-- mDNS-based auto-discovery for an EdgeBridge / AndroidEdgeBridge instance
-- on the local network.
--
-- Both bridge variants advertise the same service type and an instance name
-- containing "EdgeBridge", so a single discovery routine works for either
-- bridge implementation:
--
--   * Original EdgeBridge by Todd Austin (Python, runs on a host PC)
--   * AndroidEdgeBridge (Android reimplementation)
--
-- Uses the SmartThings SDK's built-in `st.mdns` library — the same platform
-- mDNS stack used for Chromecast and other native discovery flows. No raw
-- UDP socket handling required.
--
-- Returned ip/port can then be passed to bridge_api.lua. If discovery fails,
-- the driver falls back to manual `bridgeIp` / `bridgePort` preferences.

local cosock  = require "cosock"
local st_mdns = require "st.mdns"
local log     = require "log"

local M = {}

local SERVICE_TYPE  = "_edgebridge._tcp"
local DOMAIN        = "local"
local INSTANCE_NAME = "EdgeBridge"
local DEFAULT_PORT  = 8088

-- Some mDNS responses carry the SRV record port in `additional` rather than
-- `host_info.port`. Look it up by instance name as a fallback.
local function find_port_from_records(responses, inst_name)
  for _, answer in pairs(responses.answers or {}) do
    if answer.kind and answer.kind.SrvRecord and answer.name then
      if answer.name:find(inst_name, 1, true) then
        return answer.kind.SrvRecord.port
      end
    end
  end
  for _, add in pairs(responses.additional or {}) do
    if add.kind and add.kind.SrvRecord and add.name then
      if add.name:find(inst_name, 1, true) then
        return add.kind.SrvRecord.port
      end
    end
  end
  return nil
end

-- Synchronous discovery. Returns (ip, port) of the first reachable bridge,
-- or (nil, nil) if nothing answers within the SDK's discover() timeout.
function M.find_bridge()
  log.info("[edgebridge][mdns] discover " .. SERVICE_TYPE .. "." .. DOMAIN)
  local responses = st_mdns.discover(SERVICE_TYPE, DOMAIN) or {}

  local candidates = {}
  for _, found in pairs(responses.found or {}) do
    local svc  = found.service_info or {}
    local host = found.host_info    or {}
    if svc.service_type == SERVICE_TYPE then
      local inst = svc.name or ""
      if inst:find(INSTANCE_NAME, 1, true) then
        local ip   = host.address
        local port = host.port
                  or find_port_from_records(responses, inst)
                  or DEFAULT_PORT
        if ip then
          candidates[#candidates + 1] = { ip = ip, port = port, inst = inst }
        end
      end
    end
  end

  -- Verify each candidate is actually reachable on the advertised port.
  -- (mDNS records can be stale after a bridge moves networks.)
  for _, c in ipairs(candidates) do
    local s = cosock.socket.tcp()
    s:settimeout(2)
    local ok = s:connect(c.ip, c.port)
    s:close()
    if ok then
      log.info(string.format("[edgebridge][mdns] reachable: %s -> %s:%d",
        c.inst, c.ip, c.port))
      return c.ip, c.port
    end
  end

  log.warn("[edgebridge][mdns] no reachable bridge found")
  return nil, nil
end

-- Async wrapper for use from lifecycle handlers (avoids blocking init).
function M.find_bridge_async(callback)
  cosock.spawn(function()
    local ip, port = M.find_bridge()
    callback(ip, port)
  end, "edgebridge-discovery")
end

return M
