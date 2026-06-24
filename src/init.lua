-- init.lua — Paseco window-AC SmartThings Edge driver.
--
-- Talks to `paseco-bridge` over LAN HTTP:
--   GET  /paseco/state  -> current AC state
--   POST /paseco/cmd    -> control (power/temp/op/wind)
-- The bridge holds the persistent MQTT(TLS) connection to the Paseco cloud.

local Driver       = require "st.driver"
local capabilities = require "st.capabilities"
local cosock       = require "cosock"
local log          = require "log"
local api          = require "bridge_api"

local DEFAULT_PORT = 8080
local DEFAULT_POLL = 10

local cap = capabilities

----------------------------------------------------------------------------
-- enum maps  (op=1=cool CONFIRMED; others are best-guess -> TODO calibrate)
----------------------------------------------------------------------------
-- confirmed from device crs reports: 1=cool 2=dry 3=fanOnly 4=sleep
local OP_TO_MODE = { [1] = "cool", [2] = "dry", [3] = "fanOnly", [4] = "sleep" }
local MODE_TO_OP = { cool = 1, dry = 2, fanOnly = 3, sleep = 4 }
-- wind/fan: device supports 1..5 (exposed via fanSpeed capability)
local FAN_MIN, FAN_MAX = 1, 5
-- power: 1=running(on), 2=stopped(force-off), 3=auto-dry-then-off (proper off)
local POWER_ON  = 1
local POWER_OFF = 3  -- proper off: device runs the auto-dry cycle then stops

local SUPPORTED_MODES = { "cool", "dry", "fanOnly", "sleep" }

----------------------------------------------------------------------------
-- helpers
----------------------------------------------------------------------------
local function bridge(device)
  local p = device.preferences or {}
  local ip = (p.bridgeIp and p.bridgeIp ~= "") and p.bridgeIp
    or device:get_field("bridge_ip")
  local port = tonumber(p.bridgePort) or device:get_field("bridge_port") or DEFAULT_PORT
  return ip, port
end

local function debug_on(device)
  return (device.preferences or {}).enableDebugLog == true
end

local function emit_state(device, data)
  if type(data) ~= "table" then return end
  if data.power ~= nil then
    -- 1=running(on); 2=stopped, 3=auto-drying -> show off
    if data.power == 1 then
      device:emit_event(cap.switch.switch.on())
    else
      device:emit_event(cap.switch.switch.off())
    end
  end
  if type(data.temp) == "number" then
    device:emit_event(cap.thermostatCoolingSetpoint.coolingSetpoint({ value = data.temp, unit = "C" }))
  end
  if type(data.roomTemp) == "number" then
    device:emit_event(cap.temperatureMeasurement.temperature({ value = data.roomTemp, unit = "C" }))
  end
  if type(data.humidity) == "number" then
    device:emit_event(cap.relativeHumidityMeasurement.humidity(data.humidity))
  end
  if data.op ~= nil and OP_TO_MODE[data.op] then
    device:emit_event(cap.airConditionerMode.airConditionerMode(OP_TO_MODE[data.op]))
  end
  if type(data.wind) == "number" then
    device:emit_event(cap.fanSpeed.fanSpeed(data.wind))
  end
end

local function poll(device)
  local ip, port = bridge(device)
  if not ip or ip == "" then
    device:emit_event(cap.healthCheck.healthStatus("offline"))
    return
  end
  cosock.spawn(function()
    local st, err = api.get_state(ip, port)
    if st then
      device:emit_event(cap.healthCheck.healthStatus(st.online and "online" or "offline"))
      if st.data then emit_state(device, st.data) end
      if debug_on(device) then log.info("[paseco] state ok online=" .. tostring(st.online)) end
    else
      device:emit_event(cap.healthCheck.healthStatus("offline"))
      if debug_on(device) then log.warn("[paseco] poll err: " .. tostring(err)) end
    end
  end, "paseco-poll")
end

-- send a command, then re-poll shortly after so the tile reflects the result
local function send(device, tbl)
  local ip, port = bridge(device)
  if not ip or ip == "" then return end
  cosock.spawn(function()
    local ok, err = api.send_cmd(ip, port, tbl)
    if debug_on(device) then log.info("[paseco] cmd " .. tostring(ok) .. " " .. tostring(err)) end
    cosock.socket.sleep(2)
    poll(device)
  end, "paseco-cmd")
end

----------------------------------------------------------------------------
-- capability handlers
----------------------------------------------------------------------------
local function h_switch(_, device, cmd)
  local on = (cmd.command == "on")
  send(device, { power = on and POWER_ON or POWER_OFF })
  device:emit_event(on and cap.switch.switch.on() or cap.switch.switch.off())
end

local function h_setpoint(_, device, cmd)
  local t = math.floor(tonumber(cmd.args.setpoint) + 0.5)
  send(device, { temp = t })
  device:emit_event(cap.thermostatCoolingSetpoint.coolingSetpoint({ value = t, unit = "C" }))
end

local function h_acmode(_, device, cmd)
  local m = cmd.args.mode
  local op = MODE_TO_OP[m]
  if op then send(device, { op = op }) end
  device:emit_event(cap.airConditionerMode.airConditionerMode(m))
end

local function h_fanspeed(_, device, cmd)
  local w = math.floor(tonumber(cmd.args.speed) or FAN_MIN)
  if w < FAN_MIN then w = FAN_MIN elseif w > FAN_MAX then w = FAN_MAX end
  send(device, { wind = w })
  device:emit_event(cap.fanSpeed.fanSpeed(w))
end

local function h_refresh(_, device, _)
  poll(device)
end

----------------------------------------------------------------------------
-- lifecycle
----------------------------------------------------------------------------
local function cache_bridge_pref(device)
  local p = device.preferences or {}
  if p.bridgeIp and p.bridgeIp ~= "" then
    device:set_field("bridge_ip", p.bridgeIp, { persist = true })
    device:set_field("bridge_port", tonumber(p.bridgePort) or DEFAULT_PORT, { persist = true })
  end
end

local function device_init(driver, device)
  log.info("[paseco] device_init " .. device.device_network_id)
  cache_bridge_pref(device)
  -- advertise supported lists (so the AC tile renders mode/fan pickers)
  device:emit_event(cap.airConditionerMode.supportedAcModes(SUPPORTED_MODES))
  poll(device)
  local interval = tonumber((device.preferences or {}).pollInterval) or DEFAULT_POLL
  device.thread:call_on_schedule(interval, function() poll(device) end, "paseco-poll-timer")
end

local function info_changed(_, device, _, _)
  cache_bridge_pref(device)
  poll(device)
end

local function discovery_handler(driver, _, should_continue)
  if #driver:get_devices() > 0 then
    log.info("[paseco] device already exists; skipping discovery")
    return
  end
  local metadata = {
    type = "LAN",
    device_network_id = "paseco-ac-" .. tostring(os.time()),
    label = "창문형에어컨",
    profile = "paseco-ac",
    manufacturer = "Paseco",
    model = "PWA-3400W",
    vendor_provided_label = "Paseco Window AC",
  }
  driver:try_create_device(metadata)
end

----------------------------------------------------------------------------
-- driver
----------------------------------------------------------------------------
local driver = Driver("Paseco Window AC", {
  discovery = discovery_handler,
  lifecycle_handlers = {
    init        = device_init,
    infoChanged = info_changed,
  },
  capability_handlers = {
    [cap.switch.ID] = {
      [cap.switch.commands.on.NAME]  = h_switch,
      [cap.switch.commands.off.NAME] = h_switch,
    },
    [cap.thermostatCoolingSetpoint.ID] = {
      [cap.thermostatCoolingSetpoint.commands.setCoolingSetpoint.NAME] = h_setpoint,
    },
    [cap.airConditionerMode.ID] = {
      [cap.airConditionerMode.commands.setAirConditionerMode.NAME] = h_acmode,
    },
    [cap.fanSpeed.ID] = {
      [cap.fanSpeed.commands.setFanSpeed.NAME] = h_fanspeed,
    },
    [cap.refresh.ID] = {
      [cap.refresh.commands.refresh.NAME] = h_refresh,
    },
  },
})

log.info("[paseco] Paseco Window AC driver starting")
driver:run()
