# Prop and Motor Thrust Test Stand

Hardware, firmware, and backend system for measuring propeller and brushless motor thrust using a load cell, HX711 24-bit ADC, and ESP8266 (NodeMCU v2 / Wemos D1 Mini), paired with a FastAPI backend and a standalone cross-platform desktop app (**Thrust Bench**).

## Download & Install (Windows, macOS, Linux)

Pre-built standalone installers (bundling the FastAPI backend—no Python or Node setup required) are published on the [Latest GitHub Release](https://github.com/mfa342247/Prop-and-Motor-ThrustTest/releases/latest):

- **Windows:** Download `Thrust-Bench-Setup-1.2.0.exe` and run the setup wizard to install into `C:\Program Files\Thrust Bench` with Start Menu and Desktop shortcuts.
- **macOS (Apple Silicon):** Download `Thrust-Bench-1.2.0-arm64.dmg`, open it, and drag **Thrust Bench.app** into **Applications**. *(If your browser adds macOS quarantine on an un-notarized build, run `xattr -cr "/Applications/Thrust Bench.app"` once in Terminal.)*
- **Linux:** Download `Thrust-Bench-1.2.0-x86_64.AppImage` (`chmod +x` and run) or `Thrust-Bench-1.2.0-amd64.deb` (`sudo apt install ./Thrust-Bench-1.2.0-amd64.deb`).
- **Android:** Download `Thrust-Bench-1.2.0-android.apk` and install on Android 8.0+ (API 26+) phones or tablets.
- **iOS / iPadOS:** Download `Thrust-Bench-1.2.0-ios-unsigned.ipa` (sideload with AltStore, SideStore, or Sideloadly) or open `ios/ThrustBench.xcodeproj` in Xcode to install directly to your iPhone or iPad.

For complete wire-level schemas, WebSocket events, physics formulas, and REST API request/response payloads, see [docs/PROTOCOL.md](docs/PROTOCOL.md).

## Architecture

```mermaid
flowchart LR
    LC["Load Cell (4-wire Wheatstone bridge)"] --> HX["HX711 ADC (10 Hz or 80 Hz)"]
    HX -->|"DT: D5 (GPIO14), SCK: D6 (GPIO12)"| ESP["ESP8266 (nodemcuv2 / d1_mini)"]

    ESP -->|"USB Serial 115200 JSONL"| SER["Serial Worker (pyserial)"]
    ESP -->|"Wi-Fi WebSocket /ws/device"| WSDEV["WS Device Endpoint"]
    ESP -->|"HTTP Fallback POST /api/v1/ingest"| INGEST["HTTP Batch Ingest"]
    SIM["Built-in Simulator"] --> HUB

    SER --> HUB["FastAPI Ingestion & Broadcast Hub"]
    WSDEV --> HUB
    INGEST --> HUB

    HUB --> BUF["Live Ring Buffer (in-memory)"]
    HUB --> DB["SQLite Database (WAL mode)"]
    HUB -->|"WS /ws/live & REST API"| UI["Frontend / Analysis Client"]
```

## Hardware Wiring

### Load Cell to HX711

Standard 4-wire Wheatstone bridge load cell wiring (always verify wire colors against your specific load cell datasheet):

| Load Cell Wire | HX711 Pin | Signal |
| --- | --- | --- |
| Red | `E+` | Excitation + |
| Black | `E-` | Excitation - |
| White | `A-` | Amplifier Input - |
| Green | `A+` | Amplifier Input + |

- **Sample Rate (`RATE` pin on HX711):** Tie `RATE` **LOW (`GND`)** for **10 Hz** or **HIGH (`VCC`)** for **80 Hz**. On most commercial HX711 breakout PCBs, `RATE` is not exposed on the breadboard header—it is a solder jumper or `0 Ω` resistor on the back of the board (defaulting to **10 Hz** until modified for **80 Hz**).

### HX711 to ESP8266 (NodeMCU v2 / Wemos D1 Mini)

| HX711 Pin | ESP8266 Pin | GPIO | Notes |
| --- | --- | --- | --- |
| `VCC` | `3V3` | - | 3.3 V logic-compatible supply (verify your HX711 breakout supports 3.3 V) |
| `GND` | `GND` | - | Common ground |
| `DT` / `DOUT` | `D5` | `GPIO14` | Safe data input pin |
| `SCK` | `D6` | `GPIO12` | Safe clock output pin |

> **Why boot-strap pins are avoided:**
> - `D3 (GPIO0)` must remain HIGH for normal flash boot (pulling it LOW enters UART bootloader mode).
> - `D4 (GPIO2)` must remain HIGH at boot and is tied to the onboard LED on many ESP8266 boards.
> - `D8 (GPIO15)` must remain LOW at boot (internal/external pull-down conflicts with HX711 signaling).
>
> Using `D5 (GPIO14)` and `D6 (GPIO12)` keeps boot behavior reliable even when the HX711 is powered and driving `DOUT` during reset.

### Breadboard Setup Notes

No extra pull-up resistors or level shifters are needed between the ESP8266 and HX711 on a breadboard, but keep these practical points in mind:

- **Keep load-cell wires (`E+`, `E-`, `A-`, `A+`) off the breadboard:** Insert only the HX711 digital header (`VCC`, `SCK`, `DT`, `GND`) into 4 separate breadboard rows. Solder the load cell's 4 Wheatstone-bridge wires directly to the HX711 pads (or use a soldered header with a crimped connector) — `A+`/`A-` signals are in the microvolt/millivolt range, so loose breadboard contacts cause heavy drift, resistance jumps, and motor/ESC noise.
- **`VCC` vs. `VDD` and Wi-Fi power decoupling:** On standard 4-pin HX711 modules, power `VCC` from ESP8266 `3V3` (never `5V`/`VIN` directly, so `DT` stays at 3.3 V logic). Optionally place a `10 µF`–`100 µF` electrolytic capacitor across the breadboard `3V3` and `GND` rails near the HX711 to smooth ~300 mA ESP8266 Wi-Fi TX bursts. On 5-pin HX711 breakouts with separate `VCC` and `VDD` (e.g., SparkFun), power **both** (`VDD` → `3V3` for digital logic; `VCC` → `3V3` or `5V`/`VIN` for analog excitation).
- **Board width & vibration isolation:** Wemos D1 Mini and narrow NodeMCU v2 (Amica/CP2102, 0.9" width) leave accessible holes on a single breadboard, whereas wide NodeMCU v3 (LoLin/CH340, 1.1" width) spans all 10 holes across and needs two side-by-side breadboards or female-to-male jumpers. Keep the breadboard mechanically isolated from the vibrating motor mount so jumper contacts do not shake during runs.

> **Safety note:** Securely mount the motor and load cell fixture, test indoors only with proper guards or outdoors, and keep hands and cables clear of the propeller arc.

## Repository Layout

```text
.
├── backend/                 # FastAPI server, SQLite storage, serial worker, simulator, pytest suite
│   ├── app/
│   ├── tests/
│   ├── pyproject.toml
│   └── requirements.txt
├── docs/
│   └── PROTOCOL.md          # Full wire protocol, physics formulas, and REST/WS API reference
├── firmware/                # PlatformIO ESP8266 firmware & pure C++17 native-tested core library
│   ├── include/
│   │   ├── config.h
│   │   └── config.local.h.example
│   ├── lib/thrust_core/
│   ├── src/main.cpp
│   ├── test/test_thrust_core/
│   ├── README.md
│   └── platformio.ini
├── .gitignore
└── README.md
```

## Physics & Calibration Formulas

- Standard gravity: `G0 = 9.80665` (`1 g-force = 0.00980665 N`)
- `thrust_g = (raw - offset) / scale_factor` (`scale_factor != 0`)
- `thrust_n = thrust_g * 0.00980665`
- `thrust_kgf = thrust_g / 1000.0`
- Known-weight calibration: `scale_factor = (mean_raw - offset) / known_weight_g` (`known_weight_g > 0` and `mean_raw != offset`)
- Total impulse (Newton-seconds): trapezoidal integration over samples `i = 1..N-1`:
  `sum(0.5 * (F_N[i-1] + F_N[i]) * max(0, t[i] - t[i-1]))` using `elapsed_s` and `thrust_n`.

## Firmware Quickstart (PlatformIO)

This environment uses a dedicated PlatformIO virtualenv at `/home/antigravity/.pio-venv/bin/pio`. On a fresh machine, create it with:

```bash
python3 -m venv /home/antigravity/.pio-venv
/home/antigravity/.pio-venv/bin/pip install -U pip platformio
```

### Optional Wi-Fi & Backend Configuration

Default pins and settings live in `firmware/include/config.h` (`DEVICE_ID = "esp8266-thrust-01"`, `HX711_DOUT_PIN = 14`, `HX711_SCK_PIN = 12`, `BACKEND_PORT = 8000`, `BACKEND_WS_PATH = "/ws/device"`, `BACKEND_HTTP_INGEST_PATH = "/api/v1/ingest"`).

To configure Wi-Fi credentials and backend host without committing secrets, copy `firmware/include/config.local.h.example` to the gitignored `firmware/include/config.local.h` and edit your values:

```cpp
#pragma once
#define WIFI_SSID "your-network-ssid"
#define WIFI_PASSWORD "your-network-password"
#define BACKEND_HOST "192.168.1.50"
#define BACKEND_PORT 8000
```

If Wi-Fi is unconfigured or unreachable, USB Serial streaming and command handling (`115200` baud, 8N1, `\n`-delimited JSON lines) continue uninterrupted.

### Build, Test, and Flash

```bash
# Run pure C++17 unit tests on host (native environment)
/home/antigravity/.pio-venv/bin/pio test -d firmware -e native

# Build firmware for NodeMCU v2
/home/antigravity/.pio-venv/bin/pio run -d firmware -e nodemcuv2

# Build firmware for Wemos D1 Mini
/home/antigravity/.pio-venv/bin/pio run -d firmware -e d1_mini

# Flash NodeMCU v2 and open serial monitor (115200 baud)
/home/antigravity/.pio-venv/bin/pio run -d firmware -e nodemcuv2 -t upload
/home/antigravity/.pio-venv/bin/pio device monitor -d firmware -b 115200

# Flash Wemos D1 Mini
/home/antigravity/.pio-venv/bin/pio run -d firmware -e d1_mini -t upload
```

## Backend Quickstart (FastAPI)

The backend virtualenv lives at `backend/.venv`. On a fresh machine, create it with:

```bash
python3 -m venv backend/.venv
backend/.venv/bin/pip install -r backend/requirements.txt
```

### Start the Server

```bash
# From the repository root (binds to 0.0.0.0:8000)
backend/.venv/bin/uvicorn app.main:app --app-dir backend --host 0.0.0.0 --port 8000
```

Runtime configuration uses environment variables prefixed with `THRUST_`:

| Variable | Default | Description |
| --- | --- | --- |
| `THRUST_DB_PATH` | `backend/data/thrust_test.db` | SQLite database path (WAL mode, auto-initialized) |
| `THRUST_HOST` | `0.0.0.0` | Server bind address |
| `THRUST_PORT` | `8000` | Server bind port |
| `THRUST_SERIAL_PORT` | `None` | Optional USB serial port to connect on startup |
| `THRUST_SERIAL_BAUD` | `115200` | USB serial baud rate |
| `THRUST_LIVE_BUFFER_MAX_SAMPLES` | `5000` | Rolling in-memory ring buffer size for `/ws/live` |
| `THRUST_CORS_ORIGINS` | `["*"]` | Allowed CORS origins |
| `THRUST_SIMULATOR_AUTOSTART` | `false` | Automatically start the built-in simulator on boot |
| `THRUST_COMMAND_ACK_TIMEOUT_S` | `5.0` | Timeout in seconds when waiting for device command acknowledgements |
| `THRUST_DEFAULT_TARE_SAMPLES` | `20` | Default sample count for tare commands |
| `THRUST_DEFAULT_CALIBRATE_SAMPLES` | `20` | Default sample count for calibrate commands |

### Run Backend Tests

```bash
backend/.venv/bin/pytest backend/tests -v
```

### Connect via USB Serial (Optional)

```bash
# List detected serial ports
curl http://127.0.0.1:8000/api/v1/sources/serial/ports

# Connect to an ESP8266 over USB serial
curl -X POST http://127.0.0.1:8000/api/v1/sources/serial/connect \
  -H "Content-Type: application/json" \
  -d '{"port":"/dev/ttyUSB0","baud":115200}'

# Disconnect serial
curl -X POST http://127.0.0.1:8000/api/v1/sources/serial/disconnect
```

## Simulator Quickstart (No Hardware Required)

You can exercise live streaming, run recording, downsampling, and exports without an ESP8266 connected:

```bash
# Start simulator using step_sweep profile (also supports ramp_hold, manual_throttle)
curl -X POST http://127.0.0.1:8000/api/v1/sources/simulator/start \
  -H "Content-Type: application/json" \
  -d '{"profile":"step_sweep","rate_hz":50.0,"peak_thrust_g":1200.0,"noise_g":1.5}'

# Inspect recent live samples (last 30s, max 1000 points, in grams)
curl "http://127.0.0.1:8000/api/v1/live/recent?seconds=30&max_points=1000&unit=g"

# Adjust throttle when running manual_throttle mode (0.0 to 1.0)
curl -X POST http://127.0.0.1:8000/api/v1/sources/simulator/throttle \
  -H "Content-Type: application/json" \
  -d '{"throttle":0.65}'

# Stop simulator
curl -X POST http://127.0.0.1:8000/api/v1/sources/simulator/stop
```

## Calibration Workflow

1. **Zero (tare) the unloaded fixture:**
   ```bash
   curl -X POST http://127.0.0.1:8000/api/v1/device/tare \
     -H "Content-Type: application/json" \
     -d '{"samples":20}'
   ```
2. **Apply a known reference weight and calibrate** (e.g., `500.0` g):
   ```bash
   curl -X POST http://127.0.0.1:8000/api/v1/device/calibrate \
     -H "Content-Type: application/json" \
     -d '{"known_weight_g":500.0,"samples":20}'
   ```
   The ESP8266 computes `scale_factor = (mean_raw - offset) / known_weight_g`, stores it in EEPROM with CRC32 validation, and replies with an `ack` message.
3. **Check device status:**
   ```bash
   curl http://127.0.0.1:8000/api/v1/status
   ```
4. **Save and reuse calibration profiles:**
   ```bash
   # Save a named profile
   curl -X POST http://127.0.0.1:8000/api/v1/calibration/profiles \
     -H "Content-Type: application/json" \
     -d '{"name":"5kg-loadcell-rig","offset":838860,"scale_factor":420.5}'

   # List saved profiles
   curl http://127.0.0.1:8000/api/v1/calibration/profiles

   # Activate profile #1 and push calibration to connected device(s) (returns {"profile", "command_result"})
   curl -X POST http://127.0.0.1:8000/api/v1/calibration/profiles/1/activate
   ```

## Recording Runs, Graph Data & Exports

```bash
# 1. Start recording a run
curl -X POST http://127.0.0.1:8000/api/v1/runs/start \
  -H "Content-Type: application/json" \
  -d '{"name":"2207-1800kv 5x4.3x3","motor_name":"2207 1800KV","prop_name":"5x4.3x3","battery_info":"6S 1300mAh","notes":"Indoor bench check"}'

# 2. Execute throttle sweep (real hardware or simulator), then stop recording
curl -X POST http://127.0.0.1:8000/api/v1/runs/stop
# Or stop a specific run ID:
curl -X POST http://127.0.0.1:8000/api/v1/runs/1/stop

# 3. List runs or inspect summary metrics (peak, average, duration, total impulse N*s)
curl http://127.0.0.1:8000/api/v1/runs
curl http://127.0.0.1:8000/api/v1/runs/1

# 4. Fetch downsampled thrust/time graph series (unit: g | n | kgf)
curl "http://127.0.0.1:8000/api/v1/runs/1/graph?unit=n&max_points=2000"

# 5. Export full run data to CSV or JSON
curl -o thrust_run_1.csv http://127.0.0.1:8000/api/v1/runs/1/export.csv
curl -o thrust_run_1.json http://127.0.0.1:8000/api/v1/runs/1/export.json

# 6. Delete a run
curl -X DELETE http://127.0.0.1:8000/api/v1/runs/1
```

## Documentation

- [docs/PROTOCOL.md](docs/PROTOCOL.md) — Unified device/backend JSON protocol (USB Serial, `WS /ws/device`, `POST /api/v1/ingest`), calibration & impulse math, `WS /ws/live` events, and complete REST endpoint reference.

## Desktop Frontend (`frontend/`)

Cross-platform desktop workstation (macOS, Windows, Linux) built with Electron, Vite, React, and TypeScript. All pure physics, unit conversions (`G0 = 9.80665`), file-format codecs, and API logic live in `frontend/src/core/` for future reuse by separate iOS and Android apps.

### Quickstart

```bash
cd frontend
npm install
npm test
npm run desktop:start
```

For browser-only development against a running FastAPI backend:

```bash
cd frontend
npm run dev:web
```

### Supported Units & Graph File Formats

- **X-axis time**: `s` (seconds) and `ms` (milliseconds) since recording start
- **Y-axis thrust**: `N`, `kgf`, `gf`, `lbf`, `ozf`, and `mN` (computed from `G0 = 9.80665 m/s²`)
- **Direct graph data export & reopen**:
  - `.csv` (`thrust-bench-csv-v1` with metadata comments, compatible with Excel, MATLAB, Python)
  - `.thrust.json` (`thrust-bench.run.v1` lossless run + sample archive)
  - `.eng` (RASP / OpenRocket / RockSim propulsion thrust curve)
- **Visual figure export**: `.svg` (vector) and `.png` (2400×1440 HiDPI)

## Android Mobile App (`android/`)

Native Kotlin + Jetpack Compose Material 3 app (Android 8.0+ / API 26+) with full feature parity to the desktop workstation:

- **Standalone & Remote Connection Modes**:
  - **USB-OTG Serial**: Direct `115200` baud 8N1 JSONL connection to ESP8266 (`CP210x`, `CH340/CH341`, `FTDI`, `Espressif`) with `dtr = false` / `rts = false` so NodeMCU/Wemos boards do not reset into bootloader mode.
  - **Standalone Phone Wi-Fi Hub**: Embedded RFC 6455 WebSocket + HTTP server (`0.0.0.0:8000` exposing `WS /ws/device`, `POST /api/v1/ingest`, `GET /api/v1/health`) displaying live phone LAN/Hotspot IPv4 addresses so `firmware/src/main.cpp` connects with zero PC required, plus optional Direct ESP WebSocket client.
  - **Remote FastAPI Backend**: Connects over Wi-Fi to a PC/Raspberry Pi FastAPI server (`http://<host>:8000` + `ws://<host>:8000/ws/live`).
  - **On-Device Bench Simulator**: 50 Hz `step_sweep`, `ramp_hold`, and `manual_throttle` (0–100% live slider).
- **Local SQLite & Graph Comparison**: Records runs locally (WAL mode), compares any saved run, remote run, or imported file as a dashed overlay with live vernier scrub cursor `Δ` and `Δ Peak` / `Δ Mean` / `Δ Impulse` metrics.
- **Units & Export/Share**: Full parity for `s`/`ms` and `N`/`kgf`/`gf`/`lbf`/`ozf`/`mN` (`G0 = 9.80665`), plus Share (`FileProvider`) and Save (`SAF`) for `.csv`, `.thrust.json`, `.eng`, `.svg`, and `2400×1440` `.png`.

### Build & Test Android

```bash
cd android
./gradlew testDebugUnitTest assembleDebug lintDebug --no-daemon
# Release APK (uses debug signing fallback unless THRUST_KEYSTORE_* env vars are set)
./gradlew assembleRelease --no-daemon
```

## iOS / iPadOS Mobile App (`ios/`)

Native Swift 6 + SwiftUI app (iOS 17.0+ / iPadOS 17.0+) built on `ios/ThrustBenchKit` (SwiftPM) and `ios/ThrustBench.xcodeproj`:

- **Standalone iPhone Wi-Fi / Personal Hotspot Hub**: Embedded HTTP + RFC 6455 WebSocket server (`0.0.0.0:8000` exposing `WS /ws/device`, `POST /api/v1/ingest`, `GET /api/v1/health`) with live Wi-Fi (`en0`) and Personal Hotspot (`bridge100`) IPv4 addresses so `firmware/src/main.cpp` connects directly to your iPhone in the field with zero PC, plus Direct ESP WebSocket client.
- **Remote Mac/PC/Pi Backend & Remote USB Serial**: Connects to `http://<host>:8000` + `ws://<host>:8000/ws/live`, including remote USB serial port listing and connect/disconnect (`/api/v1/sources/serial/*`) to bridge Apple's iOS non-MFi USB-UART restriction.
- **On-Device Simulator, SQLite & Exports**: 50 Hz `step_sweep`, `ramp_hold`, and `manual_throttle` simulator, WAL-mode SQLite3 run storage, dashed graph comparison overlay with live vernier scrub `Δ` and haptic peak-cross tick, and Share/Save for `.csv`, `.thrust.json`, `.eng`, `.svg`, and `2400×1440` `.png`.

### Build & Test iOS

```bash
# Run Swift Testing suite on macOS
swift test --package-path ios/ThrustBenchKit

# Open ios/ThrustBench.xcodeproj in Xcode to run on your iPhone/iPad, or build unsigned .ipa:
xcodebuild -project ios/ThrustBench.xcodeproj -scheme ThrustBench -sdk iphoneos -configuration Release \
  -derivedDataPath ios/build/DerivedData CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" build
```
