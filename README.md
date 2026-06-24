# Paseco Window AC — SmartThings Edge Driver

A SmartThings **Edge driver** (Lua) that brings a **Paseco WiFi window air-conditioner**
(tested on **PWA-3400W**) into the SmartThings app as a native **"창문형에어컨"** device —
controllable for power, target temperature, mode, and fan speed.

> ⚠️ **Unofficial / reverse-engineered.** Paseco provides no public API. This talks to
> Paseco's cloud through a small self-hosted bridge. Not affiliated with or endorsed by
> Paseco or Samsung/SmartThings. Use at your own risk.

## How it works

SmartThings hubs can't reach the internet directly, so this driver calls a small
**companion HTTP bridge** on your LAN, which holds the persistent MQTT(TLS) connection
to the Paseco cloud:

```
SmartThings app ─► Hub/Station ─(Edge driver, this repo)─HTTP─► paseco-bridge ─MQTT/TLS─► Paseco cloud ─► AC
```

The driver itself contains **no credentials** — all account/secret handling lives in the
bridge. This repo is just the SmartThings side.

### Bridge HTTP contract

The driver expects a bridge on the LAN exposing:

| Method | Path | Behaviour |
|---|---|---|
| `GET` | `/paseco/state` | `{"ok":true,"online":<bool>,"age_ms":<n>,"data":{power,temp,roomTemp,op,wind,humidity,...}}` |
| `POST` | `/paseco/cmd` | body e.g. `{"power":1}` / `{"temp":26}` / `{"op":2}` / `{"wind":3}` → forwards the control to the AC |
| `GET` | `/api/ping` | liveness (any 200 is fine) |

Any program that maintains the Paseco connection and serves this tiny contract works.
(The author runs a single-binary Rust bridge; it is intentionally **not** included here.)

## Device protocol reference (from the AC's own status reports)

| field | meaning | values |
|---|---|---|
| `power` | run state | `1`=running, `2`=stopped, `3`=auto-dry-then-off |
| `op` | mode | `1`=cool, `2`=dry, `3`=fanOnly, `4`=sleep |
| `temp` | setpoint °C | e.g. 18–30 |
| `roomTemp` | measured room °C | read-only |
| `wind` | fan speed | `1`–`5` |
| `humidity` | (dry-mode target) % | default 50 |

Turning the unit **off** sends `power=3`, which runs the coil auto-dry cycle and then
stops — matching the physical remote (sending `power=2` is an abrupt stop with no dry).

## Capabilities

`switch`, `airConditionerMode` (cool/dry/fanOnly/sleep), `thermostatCoolingSetpoint`,
`fanSpeed` (1–5), `temperatureMeasurement`, `relativeHumidityMeasurement`, `refresh`,
`healthCheck`.

> Label note: SmartThings localises standard-capability enum labels itself, so e.g. the
> `sleep` mode and the lowest `fanSpeed` step may render with platform wording.

## Install

Requires the [SmartThings CLI](https://github.com/SmartThingsCommunity/smartthings-cli)
and a SmartThings hub/Station.

```bash
smartthings edge:drivers:package .
smartthings edge:channels:assign <driverId>     # assign to a channel
smartthings edge:channels:enroll <hubId>         # enroll your hub (one-time)
smartthings edge:drivers:install <driverId>      # install / update on the hub
```

Then in the app: **Add device → Scan nearby → "Paseco Window AC"** creates the device.
Open its **Settings** and set **Bridge IP** (and Port, default `8080`) to your bridge.

## Preferences

| Pref | Default | Notes |
|---|---|---|
| Bridge IP | *(required)* | LAN IP of the bridge, reachable from the hub |
| Bridge Port | `8080` | bridge HTTP port |
| Poll Interval | `10` s | state poll cadence |
| Enable Debug Log | `false` | verbose driver logs |

## Layout
```
config.yml            driver package metadata
fingerprints.yml      (LAN driver, no zigbee/zwave fingerprints)
profiles/paseco-ac.yaml   device profile (capabilities + prefs)
src/init.lua          lifecycle, capability handlers, polling
src/bridge_api.lua    /paseco/state, /paseco/cmd, /api/ping wrappers
src/http_client.lua   minimal cosock HTTP/1.0 client
src/mdns.lua          optional EdgeBridge mDNS discovery
```

## License
MIT — see [LICENSE](LICENSE).
