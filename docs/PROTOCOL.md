# Thrust Test Wire Protocol & Backend API Reference

This document is the shared developer reference for the ESP8266 firmware, the FastAPI backend, and frontend/analysis clients.

## 1. Transports

The device-to-backend JSON protocol is identical across real-time transports, with an HTTP batch endpoint provided as a fallback:

| Transport | Direction | Endpoint / Parameters | Framing |
| --- | --- | --- | --- |
| USB Serial | Bidirectional | `115200` baud, 8N1 | `\n`-delimited JSON lines (JSONL) |
| Wi-Fi WebSocket (STA) | Bidirectional | `WS /ws/device` | UTF-8 JSON text frames |
| Wi-Fi SoftAP WebSocket | Bidirectional | SSID `ThrustBench-Rig` (`192.168.4.1`), `ws://192.168.4.1:81/ws/device` | UTF-8 JSON text frames |
| HTTP Batch Fallback | Device -> Backend | `POST /api/v1/ingest` | JSON request/response body |
| Built-in Simulator | In-process | Controlled via `/api/v1/sources/simulator/*` | Speaks the same sample/status/ack/command model |
| Frontend Live Stream | Backend -> Client | `WS /ws/live` | UTF-8 JSON text frames |

When Wi-Fi is unreachable or unconfigured, USB Serial streaming and command handling continue independently. When Wi-Fi is connected but `WS /ws/device` is down, the firmware batches up to `HTTP_BATCH_SIZE` (`10`) samples and submits them to `POST /api/v1/ingest`.

---

## 2. Shared Physics, Calibration & Impulse Formulas

All components (firmware, backend, exports, and UI) share these exact constants and formulas:

- **Standard gravity:** `G0 = 9.80665` m/s^2 (`1 g-force = 0.00980665 N`)
- **Grams-force from raw ADC reading:**
  `thrust_g = (raw - offset) / scale_factor` (reject `scale_factor == 0`)
- **Newtons from grams-force:**
  `thrust_n = thrust_g * 0.00980665`
- **Kilograms-force from grams-force:**
  `thrust_kgf = thrust_g / 1000.0`
- **Known-weight calibration:**
  `scale_factor = (mean_raw - offset) / known_weight_g`
  Validation requirements: `known_weight_g > 0` and `mean_raw != offset`.
- **Total impulse of a run (Newton-seconds, N·s):**
  Trapezoidal integration over consecutive samples `i = 1..N-1` using `elapsed_s` (`t`) and `thrust_n` (`F_N`):

  $$I = \sum_{i=1}^{N-1} 0.5 \cdot (F_N[i-1] + F_N[i]) \cdot \max(0,\, t[i] - t[i-1])$$

### Run Timebase (`elapsed_s`)

- For each recorded run, the backend stores the first sample's `t0_device_ms` and `t0_server_ts`.
- When consecutive samples come from the same `device_id`, `elapsed_s` is computed as `(device_ms - t0_device_ms) / 1000.0` (handling `uint32` rollover cleanly).
- If `device_ms` resets mid-run (e.g., device reboot) or switches source device, the backend falls back to `server_ts - t0_server_ts`.

### Downsampling

Graph endpoints (`GET /api/v1/live/recent` and `GET /api/v1/runs/{run_id}/graph`) downsample series when sample count exceeds `max_points` using min-max bucket preservation that strictly preserves global minimum and maximum peak points so short thrust spikes at 80 Hz are never lost.

### Firmware EEPROM Persistence

Calibration values are stored in ESP8266 EEPROM using a deterministic **17-byte little-endian packed layout** (`offset(4) + scale_factor(4) + tared(1) + magic(4) + crc32(4)`, no struct padding ambiguity) with **IEEE 802.3 CRC32** (polynomial `0xEDB88320`):

| Byte Offset | Size | Field | Type / Value |
| --- | --- | --- | --- |
| `0` | 4 | `offset` | `int32_t` (little-endian) |
| `4` | 4 | `scale_factor` | `float` (IEEE-754 little-endian) |
| `8` | 1 | `tared` | `bool` (`0` or `1`) |
| `9` | 4 | `magic` | `uint32_t = 0x54485253` (ASCII `"THRS"`) |
| `13` | 4 | `crc32` | `uint32_t` (IEEE 802.3 CRC32 over bytes `0..12`) |

On boot, the firmware loads calibration only if both `magic` and `crc32` validate.

---

## 3. Device <-> Backend Wire Protocol

### 3.1 Device -> Backend Messages

#### `sample`

Emitted continuously for each HX711 reading (typically 10 Hz or 80 Hz, or configured simulator rate).

```json
{
  "type": "sample",
  "device_id": "esp8266-thrust-01",
  "seq": 1042,
  "device_ms": 48250,
  "raw": 842150,
  "thrust_g": 412.35,
  "thrust_n": 4.0438,
  "rate_hz": 80.0,
  "tared": true
}
```

| Field | Type | Description |
| --- | --- | --- |
| `type` | string | Always `"sample"` |
| `device_id` | string | Unique device identifier (e.g. `"esp8266-thrust-01"`) |
| `seq` | integer | Monotonically increasing sample sequence number |
| `device_ms` | integer | Device uptime in milliseconds (`millis()`, unsigned 32-bit) |
| `raw` | integer | Filtered raw HX711 24-bit signed ADC reading |
| `thrust_g` | number | Calibrated thrust in grams-force (`gf`) |
| `thrust_n` | number | Calibrated thrust in Newtons (`thrust_g * 0.00980665`) |
| `rate_hz` | number | Estimated sampling rate in Hz |
| `tared` | boolean | Whether the device has completed a tare/calibration |

#### `status`

Sent on USB Serial boot, on `WS /ws/device` connect, and in response to `{"cmd":"get_status"}`.

```json
{
  "type": "status",
  "device_id": "esp8266-thrust-01",
  "fw_version": "1.0.0",
  "offset": 838860,
  "scale_factor": 420.5,
  "tared": true,
  "hx711_ready": true,
  "transport": "wifi",
  "rssi": -58
}
```

| Field | Type | Description |
| --- | --- | --- |
| `type` | string | Always `"status"` |
| `device_id` | string | Device identifier |
| `fw_version` | string | Firmware semver string (e.g. `"1.0.0"`) |
| `offset` | integer | Current zero offset (raw ADC counts) |
| `scale_factor` | number | Current scale factor (raw counts per gram-force) |
| `tared` | boolean | Whether the device is tared |
| `hx711_ready` | boolean | `true` if HX711 is responding |
| `transport` | string | `"wifi"`, `"wifi_ap"`, `"serial"`, `"http"`, or `"simulator"` |
| `rssi` | integer \| null | Wi-Fi signal strength in dBm; omitted or `null` for `"wifi_ap"`, `"serial"`, or `"simulator"` |

#### `ack`

Sent in response to every backend command.

Tare / calibration / status-changing command acknowledgement:

```json
{
  "type": "ack",
  "device_id": "esp8266-thrust-01",
  "cmd": "tare",
  "ok": true,
  "offset": 838860,
  "scale_factor": 420.5,
  "message": "Tare completed"
}
```

Ping acknowledgement (includes optional `device_ms`):

```json
{
  "type": "ack",
  "device_id": "esp8266-thrust-01",
  "cmd": "ping",
  "ok": true,
  "device_ms": 48300,
  "message": "pong"
}
```

| Field | Type | Description |
| --- | --- | --- |
| `type` | string | Always `"ack"` |
| `device_id` | string | Device identifier |
| `cmd` | string | Echoed command name (`"tare"`, `"calibrate"`, `"set_calibration"`, `"get_status"`, `"ping"`) |
| `ok` | boolean | `true` on success, `false` on validation failure or HX711 timeout |
| `offset` | integer \| null | Optional current offset after command execution |
| `scale_factor` | number \| null | Optional current scale factor after command execution |
| `device_ms` | integer \| null | Optional device uptime in ms (included on `ping`) |
| `message` | string | Human-readable result or error detail |

---

### 3.2 HTTP Batch Ingest Fallback (`POST /api/v1/ingest`)

Used when Wi-Fi is connected but `WS /ws/device` is temporarily unavailable. Accepts up to `5000` samples per batch.

**Request:**

```json
{
  "device_id": "esp8266-thrust-01",
  "samples": [
    {
      "seq": 1042,
      "device_ms": 48250,
      "raw": 842150,
      "thrust_g": 412.35,
      "thrust_n": 4.0438,
      "rate_hz": 80.0,
      "tared": true
    }
  ]
}
```

**Response `200 OK`:**

```json
{
  "accepted": 1,
  "active_run_id": null
}
```

When a test run is actively recording, `active_run_id` is its integer run ID instead of `null`.

---

### 3.3 Backend -> Device Commands

Sent as a JSON text frame on `WS /ws/device` or a `\n`-terminated JSON line over USB Serial.

> **Sample count limits:** The ESP8266 firmware (`thrust_core.h`) enforces `samples` in `1..200`, while the backend REST/wire schema (`protocol.py`) accepts `1..500`. Keep `samples <= 200` when targeting real ESP8266 hardware.

#### `tare`

Collects `samples` readings from the unloaded HX711, computes `mean_raw`, updates `offset`, sets `tared = true`, and saves to EEPROM.

```json
{"cmd":"tare","samples":20}
```

#### `calibrate`

Collects `samples` readings with a known weight placed on the fixture, validates `known_weight_g > 0` and `mean_raw != offset`, computes `scale_factor = (mean_raw - offset) / known_weight_g`, and saves to EEPROM.

```json
{"cmd":"calibrate","known_weight_g":500.0,"samples":20}
```

#### `set_calibration`

Directly sets `offset` and `scale_factor` (rejects `scale_factor == 0` or non-finite values). When `save` is `true`, commits to EEPROM.

```json
{"cmd":"set_calibration","offset":838860,"scale_factor":420.5,"save":true}
```

#### `get_status`

Requests an immediate `type: "status"` message from the device.

```json
{"cmd":"get_status"}
```

#### `ping`

Liveness check; device responds with `type: "ack"`, `cmd: "ping"`, `ok: true`, `device_ms`, `message: "pong"`.

```json
{"cmd":"ping"}
```

---

## 4. Frontend Live Stream (`WS /ws/live`)

Connect to `ws://<host>:<port>/ws/live` to receive real-time JSON events. Disconnected or slow/broken client sockets are dropped cleanly without blocking device ingestion.

| Event `type` | When Sent | Envelope Fields |
| --- | --- | --- |
| `snapshot` | Immediately on WebSocket connect | `type`, `active_run`, `devices`, `sources`, `active_calibration`, `recent_samples` (last 200 buffered entries) |
| `sample` | On every ingested thrust sample | `type`, `run_id`, `sample` (nested sample entry object) |
| `run_event` | On run start, stop, or delete | `type`, `event` (`"started"` \| `"stopped"` \| `"deleted"`), `run` (`RunSummary`) |
| `device_event` | On device connect/disconnect, status update, ack, or source change | `type`, `event` (`"connected"` \| `"disconnected"` \| `"status"` \| `"ack"` \| `"source_changed"`), `device_id`, `payload` |

#### `snapshot`

```json
{
  "type": "snapshot",
  "active_run": null,
  "devices": [
    {
      "device_id": "esp8266-thrust-01",
      "transport": "wifi",
      "connected": true,
      "fw_version": "1.0.0",
      "offset": 838860,
      "scale_factor": 420.5,
      "tared": true,
      "hx711_ready": true,
      "rssi": -58,
      "last_seen_ts": 1767107100.12,
      "last_seq": 1042,
      "last_rate_hz": 80.0,
      "last_thrust_g": 412.35,
      "last_thrust_n": 4.0438
    }
  ],
  "sources": {
    "ws_devices": ["esp8266-thrust-01"],
    "serial": {
      "connected": false,
      "port": null,
      "baud": null,
      "lines_received": 0,
      "lines_sent": 0,
      "parse_errors": 0,
      "last_error": null
    },
    "simulator": {
      "running": false,
      "device_id": "sim-thrust-01",
      "profile": "step_sweep",
      "rate_hz": 50.0,
      "peak_thrust_g": 1200.0,
      "noise_g": 1.5,
      "target_throttle": 0.0,
      "actual_throttle": 0.0,
      "offset": 838860,
      "scale_factor": 420.5,
      "tared": true
    }
  },
  "active_calibration": null,
  "recent_samples": []
}
```

#### `sample`

```json
{
  "type": "sample",
  "run_id": 1,
  "sample": {
    "device_id": "esp8266-thrust-01",
    "seq": 1042,
    "device_ms": 48250,
    "live_elapsed_s": 12.45,
    "elapsed_s": 4.2,
    "server_ts": 1767107100.12,
    "raw": 842150,
    "thrust_g": 412.35,
    "thrust_n": 4.0438,
    "thrust_kgf": 0.41235,
    "rate_hz": 80.0,
    "tared": true,
    "transport": "wifi"
  }
}
```

When no run is recording, `run_id` and `sample.elapsed_s` are `null`.

#### `run_event`

`event` is `"started"`, `"stopped"`, or `"deleted"`.

```json
{
  "type": "run_event",
  "event": "started",
  "run": {
    "id": 1,
    "name": "2207-1800kv 5x4.3x3",
    "motor_name": "2207 1800KV",
    "prop_name": "5x4.3x3",
    "battery_info": "6S 1300mAh",
    "notes": "Indoor bench check",
    "status": "recording",
    "started_at": "2026-12-30T15:05:00Z",
    "ended_at": null,
    "t0_device_ms": null,
    "t0_server_ts": null,
    "sample_count": 0,
    "duration_s": 0.0,
    "peak_thrust_g": 0.0,
    "peak_thrust_n": 0.0,
    "peak_thrust_kgf": 0.0,
    "avg_thrust_g": 0.0,
    "avg_thrust_n": 0.0,
    "avg_thrust_kgf": 0.0,
    "total_impulse_ns": 0.0
  }
}
```

#### `device_event`

`event` is one of `"connected"`, `"disconnected"`, `"status"`, `"ack"`, or `"source_changed"`. `device_id` is `string | null` (`null` for serial connect/disconnect `source_changed` events). `payload` holds:
- `DeviceState` for `"connected"` and `"disconnected"`
- `DeviceStatusMsg` for `"status"`
- `DeviceAckMsg` for `"ack"`
- `{"serial": <SerialStatusResponse>}` or `{"simulator": <SimulatorStatusResponse>}` for `"source_changed"`

```json
{
  "type": "device_event",
  "event": "ack",
  "device_id": "esp8266-thrust-01",
  "payload": {
    "type": "ack",
    "device_id": "esp8266-thrust-01",
    "cmd": "tare",
    "ok": true,
    "offset": 838860,
    "scale_factor": 420.5,
    "device_ms": null,
    "message": "Tare completed"
  }
}
```

---

## 5. Backend REST API Reference

Base URL: `http://<host>:<port>`

### 5.1 Health & Status

#### `GET /api/v1/health`

Liveness check for the FastAPI backend.

**Response `200 OK` (`HealthResponse`):**

```json
{
  "status": "ok",
  "active_run_id": null,
  "connected_devices": 1,
  "serial_connected": false,
  "simulator_running": false
}
```

#### `GET /api/v1/status`

Returns combined backend, active run, connected devices, transport sources, active calibration profile, ring buffer count, and live client count.

**Response `200 OK` (`SystemStatusResponse`):**

```json
{
  "active_run": null,
  "devices": [
    {
      "device_id": "esp8266-thrust-01",
      "transport": "wifi",
      "connected": true,
      "fw_version": "1.0.0",
      "offset": 838860,
      "scale_factor": 420.5,
      "tared": true,
      "hx711_ready": true,
      "rssi": -58,
      "last_seen_ts": 1767107100.12,
      "last_seq": 1042,
      "last_rate_hz": 80.0,
      "last_thrust_g": 412.35,
      "last_thrust_n": 4.0438
    }
  ],
  "sources": {
    "ws_devices": ["esp8266-thrust-01"],
    "serial": {
      "connected": false,
      "port": null,
      "baud": null,
      "lines_received": 0,
      "lines_sent": 0,
      "parse_errors": 0,
      "last_error": null
    },
    "simulator": {
      "running": false,
      "device_id": "sim-thrust-01",
      "profile": "step_sweep",
      "rate_hz": 50.0,
      "peak_thrust_g": 1200.0,
      "noise_g": 1.5,
      "target_throttle": 0.0,
      "actual_throttle": 0.0,
      "offset": 838860,
      "scale_factor": 420.5,
      "tared": true
    }
  },
  "active_calibration": null,
  "live_buffer_count": 240,
  "live_clients": 1
}
```

---

### 5.2 Live Buffer

#### `GET /api/v1/live/recent`

Returns recent samples from the in-memory ring buffer (works even when no run is recording).

**Query Parameters:**

| Parameter | Type | Default | Constraints | Description |
| --- | --- | --- | --- | --- |
| `seconds` | number | `30.0` | `> 0.0`, `<= 3600.0` | Lookback window in seconds |
| `max_points` | integer | `1000` | `1..50000` | Maximum returned points (peak-preserving downsampling) |
| `unit` | string | `"g"` | `g` \| `n` \| `kgf` | Output unit for the `thrust` field |

**Response `200 OK` (`LiveRecentResponse`):**

```json
{
  "unit": "g",
  "seconds": 30.0,
  "total_buffered": 240,
  "returned_points": 2,
  "downsampled": true,
  "points": [
    {
      "live_elapsed_s": 10.0,
      "elapsed_s": null,
      "server_ts": 1767107090.0,
      "device_id": "esp8266-thrust-01",
      "seq": 1000,
      "device_ms": 47000,
      "raw": 838910,
      "thrust": 0.12,
      "thrust_g": 0.12,
      "thrust_n": 0.0012,
      "thrust_kgf": 0.00012,
      "rate_hz": 80.0,
      "tared": true
    },
    {
      "live_elapsed_s": 12.45,
      "elapsed_s": null,
      "server_ts": 1767107092.45,
      "device_id": "esp8266-thrust-01",
      "seq": 1042,
      "device_ms": 48250,
      "raw": 842150,
      "thrust": 412.35,
      "thrust_g": 412.35,
      "thrust_n": 4.0438,
      "thrust_kgf": 0.41235,
      "rate_hz": 80.0,
      "tared": true
    }
  ]
}
```

---

### 5.3 Device Commands

All four device command endpoints share optional routing/ack parameters (`device_id`, `wait_ack`, `timeout_s`), return `DeviceCommandResponse`, and respond with `503 Service Unavailable` if no matching device is connected.

Common optional request fields:
- `device_id`: `string | null` (default `null` — targets all connected devices)
- `wait_ack`: `boolean` (default `true`)
- `timeout_s`: `number` (default `5.0`, constraints `> 0.1`, `<= 30.0`)

#### `POST /api/v1/device/tare`

Sends `{"cmd":"tare","samples":...}`. Body is optional (defaults to `samples: 20`). Backend schema accepts `samples` in `1..500`; ESP8266 firmware enforces `1..200`.

**Request:**

```json
{
  "samples": 20,
  "device_id": null,
  "wait_ack": true,
  "timeout_s": 5.0
}
```

**Response `200 OK` (`DeviceCommandResponse`):**

```json
{
  "ok": true,
  "cmd": "tare",
  "sent_to": ["esp8266-thrust-01"],
  "acks": [
    {
      "type": "ack",
      "device_id": "esp8266-thrust-01",
      "cmd": "tare",
      "ok": true,
      "offset": 838860,
      "scale_factor": 420.5,
      "device_ms": null,
      "message": "Tare completed"
    }
  ],
  "message": "OK"
}
```

#### `POST /api/v1/device/calibrate`

Sends `{"cmd":"calibrate","known_weight_g":...,"samples":...}`. Rejects `known_weight_g <= 0`. Backend schema accepts `samples` in `1..500`; ESP8266 firmware enforces `1..200`.

**Request:**

```json
{
  "known_weight_g": 500.0,
  "samples": 20,
  "device_id": null,
  "wait_ack": true,
  "timeout_s": 5.0
}
```

**Response `200 OK` (`DeviceCommandResponse`):**

```json
{
  "ok": true,
  "cmd": "calibrate",
  "sent_to": ["esp8266-thrust-01"],
  "acks": [
    {
      "type": "ack",
      "device_id": "esp8266-thrust-01",
      "cmd": "calibrate",
      "ok": true,
      "offset": 838860,
      "scale_factor": 420.5,
      "device_ms": null,
      "message": "Calibration completed"
    }
  ],
  "message": "OK"
}
```

#### `POST /api/v1/device/set_calibration`

Sends `{"cmd":"set_calibration","offset":...,"scale_factor":...,"save":...}`. Rejects non-finite or zero `scale_factor`.

**Request:**

```json
{
  "offset": 838860,
  "scale_factor": 420.5,
  "save": true,
  "device_id": null,
  "wait_ack": true,
  "timeout_s": 5.0
}
```

**Response `200 OK` (`DeviceCommandResponse`):** Same envelope as above (`cmd: "set_calibration"`).

#### `POST /api/v1/device/ping`

Sends `{"cmd":"ping"}`. Body is optional.

**Request:**

```json
{
  "device_id": null,
  "wait_ack": true,
  "timeout_s": 5.0
}
```

**Response `200 OK` (`DeviceCommandResponse`):**

```json
{
  "ok": true,
  "cmd": "ping",
  "sent_to": ["esp8266-thrust-01"],
  "acks": [
    {
      "type": "ack",
      "device_id": "esp8266-thrust-01",
      "cmd": "ping",
      "ok": true,
      "offset": null,
      "scale_factor": null,
      "device_ms": 48300,
      "message": "pong"
    }
  ],
  "message": "OK"
}
```

---

### 5.4 Calibration Profiles

#### `GET /api/v1/calibration/profiles`

Lists all stored calibration profiles in SQLite.

**Response `200 OK`:**

```json
[
  {
    "id": 1,
    "name": "5kg-loadcell-rig",
    "offset": 838860,
    "scale_factor": 420.5,
    "is_active": true,
    "created_at": "2026-12-30T15:00:00Z"
  }
]
```

#### `POST /api/v1/calibration/profiles`

Creates a new calibration profile (rejects zero or non-finite `scale_factor`). When `activate` is `true` and a device is connected, dispatches `set_calibration` (`save: true`) without waiting for ack.

**Request:**

```json
{
  "name": "5kg-loadcell-rig",
  "offset": 838860,
  "scale_factor": 420.5,
  "activate": false
}
```

**Response `201 Created` (`CalibrationProfile`):**

```json
{
  "id": 1,
  "name": "5kg-loadcell-rig",
  "offset": 838860,
  "scale_factor": 420.5,
  "is_active": false,
  "created_at": "2026-12-30T15:00:00Z"
}
```

#### `POST /api/v1/calibration/profiles/{profile_id}/activate`

Marks the specified profile as active in SQLite and (by default) pushes `set_calibration` to connected device(s) waiting for ack. Request body is optional.

**Request:**

```json
{
  "push_to_device": true,
  "save": true,
  "device_id": null
}
```

**Response `200 OK` (`CalibrationProfileActivateResponse`):**

```json
{
  "profile": {
    "id": 1,
    "name": "5kg-loadcell-rig",
    "offset": 838860,
    "scale_factor": 420.5,
    "is_active": true,
    "created_at": "2026-12-30T15:00:00Z"
  },
  "command_result": {
    "ok": true,
    "cmd": "set_calibration",
    "sent_to": ["esp8266-thrust-01"],
    "acks": [
      {
        "type": "ack",
        "device_id": "esp8266-thrust-01",
        "cmd": "set_calibration",
        "ok": true,
        "offset": 838860,
        "scale_factor": 420.5,
        "device_ms": null,
        "message": "Calibration updated"
      }
    ],
    "message": "OK"
  }
}
```

When `push_to_device` is `false` or no device is connected, `command_result` is `null`.

---

### 5.5 Test Runs

#### `POST /api/v1/runs/start`

Starts recording a new test run in SQLite. Incoming samples from any connected source are persisted until stopped. Returns `409 Conflict` if another run is already recording. Request body is optional.

**Request:**

```json
{
  "name": "2207-1800kv 5x4.3x3",
  "motor_name": "2207 1800KV",
  "prop_name": "5x4.3x3",
  "battery_info": "6S 1300mAh",
  "notes": "Indoor bench check"
}
```

**Response `201 Created` (`RunSummary`):**

```json
{
  "id": 1,
  "name": "2207-1800kv 5x4.3x3",
  "motor_name": "2207 1800KV",
  "prop_name": "5x4.3x3",
  "battery_info": "6S 1300mAh",
  "notes": "Indoor bench check",
  "status": "recording",
  "started_at": "2026-12-30T15:05:00Z",
  "ended_at": null,
  "t0_device_ms": null,
  "t0_server_ts": null,
  "sample_count": 0,
  "duration_s": 0.0,
  "peak_thrust_g": 0.0,
  "peak_thrust_n": 0.0,
  "peak_thrust_kgf": 0.0,
  "avg_thrust_g": 0.0,
  "avg_thrust_n": 0.0,
  "avg_thrust_kgf": 0.0,
  "total_impulse_ns": 0.0
}
```

#### `POST /api/v1/runs/stop`

Stops the currently active recording run, finalizes summary statistics, and broadcasts a `run_event` (`event: "stopped"`). Returns `409 Conflict` if no run is actively recording.

#### `POST /api/v1/runs/{run_id}/stop`

Stops the specified run ID and returns its finalized `RunSummary` (`404` if not found; idempotently returns the summary if already `"completed"`).

**Response `200 OK` (`RunSummary`):**

```json
{
  "id": 1,
  "name": "2207-1800kv 5x4.3x3",
  "motor_name": "2207 1800KV",
  "prop_name": "5x4.3x3",
  "battery_info": "6S 1300mAh",
  "notes": "Indoor bench check",
  "status": "completed",
  "started_at": "2026-12-30T15:05:00Z",
  "ended_at": "2026-12-30T15:05:15Z",
  "t0_device_ms": 48250,
  "t0_server_ts": 1767107100.12,
  "sample_count": 750,
  "duration_s": 14.98,
  "peak_thrust_g": 1245.6,
  "peak_thrust_n": 12.2152,
  "peak_thrust_kgf": 1.2456,
  "avg_thrust_g": 612.4,
  "avg_thrust_n": 6.0056,
  "avg_thrust_kgf": 0.6124,
  "total_impulse_ns": 89.96
}
```

#### `GET /api/v1/runs`

Lists recorded test runs (newest first) with metadata and summary statistics.

**Query Parameters:**

| Parameter | Type | Default | Constraints | Description |
| --- | --- | --- | --- | --- |
| `limit` | integer | `200` | `1..1000` | Maximum number of runs to return |
| `offset` | integer | `0` | `>= 0` | Pagination offset |

#### `GET /api/v1/runs/{run_id}`

Returns metadata and summary statistics (`RunSummary`) for a single run (`404` if not found).

#### `DELETE /api/v1/runs/{run_id}`

Deletes a test run and all associated `thrust_samples` rows, broadcasting a `run_event` (`event: "deleted"`).

**Response `200 OK`:**

```json
{
  "deleted": true,
  "id": 1
}
```

#### `GET /api/v1/runs/{run_id}/graph`

Returns thrust-vs-time series for charting, with peak-preserving downsampling.

**Query Parameters:**

| Parameter | Type | Default | Constraints | Description |
| --- | --- | --- | --- | --- |
| `unit` | string | `"g"` | `g` \| `n` \| `kgf` | Output unit for the `thrust` field |
| `max_points` | integer | `2000` | `1..50000` | Maximum points returned; preserves global min/max peaks |

**Response `200 OK` (`RunGraphResponse`):**

```json
{
  "run": {
    "id": 1,
    "name": "2207-1800kv 5x4.3x3",
    "motor_name": "2207 1800KV",
    "prop_name": "5x4.3x3",
    "battery_info": "6S 1300mAh",
    "notes": "Indoor bench check",
    "status": "completed",
    "started_at": "2026-12-30T15:05:00Z",
    "ended_at": "2026-12-30T15:05:15Z",
    "t0_device_ms": 48250,
    "t0_server_ts": 1767107100.12,
    "sample_count": 750,
    "duration_s": 14.98,
    "peak_thrust_g": 1245.6,
    "peak_thrust_n": 12.2152,
    "peak_thrust_kgf": 1.2456,
    "avg_thrust_g": 612.4,
    "avg_thrust_n": 6.0056,
    "avg_thrust_kgf": 0.6124,
    "total_impulse_ns": 89.96
  },
  "unit": "n",
  "total_samples": 750,
  "returned_points": 2,
  "downsampled": true,
  "points": [
    {
      "elapsed_s": 0.0,
      "thrust": 0.0012,
      "thrust_g": 0.12,
      "thrust_n": 0.0012,
      "thrust_kgf": 0.00012,
      "raw": 838910,
      "seq": 1000,
      "device_ms": 48250
    },
    {
      "elapsed_s": 7.42,
      "thrust": 12.2152,
      "thrust_g": 1245.6,
      "thrust_n": 12.2152,
      "thrust_kgf": 1.2456,
      "raw": 1362635,
      "seq": 1371,
      "device_ms": 55670
    }
  ]
}
```

#### `GET /api/v1/runs/{run_id}/export.csv`

Downloads all recorded samples for `run_id` as `text/csv; charset=utf-8` (`Content-Disposition: attachment; filename="thrust_run_{run_id}.csv"`, full resolution, not downsampled).

Exact CSV header and column order:

```text
elapsed_s,device_ms,seq,device_id,server_ts,raw,thrust_g,thrust_n,thrust_kgf
```

#### `GET /api/v1/runs/{run_id}/export.json`

Downloads `{"run": <RunSummary>, "samples": [...]}` as JSON (`Content-Disposition: attachment; filename="thrust_run_{run_id}.json"`, full resolution). Each element in `samples` contains `id`, `run_id`, `seq`, `device_id`, `device_ms`, `elapsed_s`, `server_ts`, `raw`, `thrust_g`, `thrust_n`, and `thrust_kgf`.

---

### 5.6 USB Serial Source

#### `GET /api/v1/sources/serial/ports`

Lists available serial ports detected via `pyserial`.

**Response `200 OK` (`list[SerialPortInfo]`):**

```json
[
  {
    "device": "/dev/ttyUSB0",
    "description": "CP2102 USB to UART Bridge Controller",
    "hwid": "USB VID:PID=10C4:EA60 SER=0001"
  }
]
```

#### `POST /api/v1/sources/serial/connect`

Opens the serial port at the requested baud rate (default `115200`, `1200..2000000`, 8N1) and starts reading/writing `\n`-delimited JSON lines.

**Request:**

```json
{
  "port": "/dev/ttyUSB0",
  "baud": 115200
}
```

**Response `200 OK` (`SerialStatusResponse`):**

```json
{
  "connected": true,
  "port": "/dev/ttyUSB0",
  "baud": 115200,
  "lines_received": 0,
  "lines_sent": 1,
  "parse_errors": 0,
  "last_error": null
}
```

#### `POST /api/v1/sources/serial/disconnect`

Closes the active USB serial connection.

**Response `200 OK` (`SerialStatusResponse`):**

```json
{
  "connected": false,
  "port": null,
  "baud": null,
  "lines_received": 0,
  "lines_sent": 0,
  "parse_errors": 0,
  "last_error": null
}
```

---

### 5.7 Built-in Simulator Source

#### `POST /api/v1/sources/simulator/start`

Starts the in-process motor/propeller thrust stand simulator with realistic first-order spool dynamics and configurable noise. Request body is optional.

Supported `profile` values:
- `step_sweep` (default): `idle -> 25% -> 50% -> 75% -> 100% -> spin-down`
- `ramp_hold`: smooth ramp to peak thrust, hold, and ramp down
- `manual_throttle`: tracks the value set via `POST /api/v1/sources/simulator/throttle`

**Request (`SimulatorStartRequest`, showing defaults):**

```json
{
  "profile": "step_sweep",
  "rate_hz": 50.0,
  "peak_thrust_g": 1200.0,
  "noise_g": 1.5,
  "initial_throttle": 0.0,
  "device_id": "sim-thrust-01",
  "offset": 838860,
  "scale_factor": 420.5
}
```

**Response `200 OK` (`SimulatorStatusResponse`):**

```json
{
  "running": true,
  "device_id": "sim-thrust-01",
  "profile": "step_sweep",
  "rate_hz": 50.0,
  "peak_thrust_g": 1200.0,
  "noise_g": 1.5,
  "target_throttle": 0.0,
  "actual_throttle": 0.0,
  "offset": 838860,
  "scale_factor": 420.5,
  "tared": true
}
```

#### `POST /api/v1/sources/simulator/stop`

Stops the running simulator and returns `SimulatorStatusResponse` (`running: false`).

#### `POST /api/v1/sources/simulator/throttle`

Updates target throttle (`0.0` to `1.0`) when running in `manual_throttle` mode and returns `SimulatorStatusResponse`.

**Request:**

```json
{
  "throttle": 0.65
}
```
