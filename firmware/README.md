# ESP8266 + HX711 Thrust Test Bench Firmware

PlatformIO firmware for measuring propeller/motor thrust using an ESP8266 (`nodemcuv2` or `d1_mini`) and an HX711 load-cell amplifier.

## Wiring (Default Safe Pins)

Default pins avoid ESP8266 boot-strap pins (`GPIO0`, `GPIO2`, `GPIO15`):

| HX711 Pin | ESP8266 GPIO | NodeMCU / D1 Mini |
| --------- | ------------ | ----------------- |
| `VCC`     | `3V3`        | `3V3`             |
| `GND`     | `GND`        | `GND`             |
| `DOUT`    | `GPIO14`     | `D5`              |
| `SCK`     | `GPIO12`     | `D6`              |

Override via build flags (`-DHX711_DOUT_PIN=... -DHX711_SCK_PIN=...`) or by copying `include/config.local.h.example` to `include/config.local.h`.

## Configuration

Copy `include/config.local.h.example` to `include/config.local.h` to configure:
- `DEVICE_ID` (default `"esp8266-thrust-01"`)
- `WIFI_SSID`, `WIFI_PASSWORD` (leave empty for USB Serial / SoftAP-only mode)
- `ENABLE_SOFTAP` (default `true`), `SOFTAP_SSID` (default `"ThrustBench-Rig"`), `SOFTAP_PASSWORD` (default `""` open AP; `>= 8` chars for WPA2), `SOFTAP_WS_PORT` (default `81`)
- `BACKEND_HOST`, `BACKEND_PORT` (default `8000`)
- `BACKEND_WS_PATH` (default `"/ws/device"`)
- `BACKEND_HTTP_INGEST_PATH` (default `"/api/v1/ingest"`)
- `ENABLE_SERIAL_STREAM`, `ENABLE_WIFI_STREAM`, `ENABLE_HTTP_FALLBACK`, `HTTP_BATCH_SIZE`
- `EMA_ALPHA` (default `1.0f`, disabled; set in `(0.0, 1.0)` to smooth after 3-sample median filtering)

## Build, Test & Flash

```bash
# Host C++17 unit tests (no ESP8266 hardware required)
pio test -e native

# Build NodeMCU v2
pio run -e nodemcuv2

# Build Wemos D1 Mini
pio run -e d1_mini

# Flash & monitor (115200 baud)
pio run -e nodemcuv2 -t upload && pio device monitor -b 115200
```

## Architecture

- `lib/thrust_core/`: Pure standard C++17 library (no `<Arduino.h>` dependency) containing:
  - `CalibrationData` with IEEE CRC32 validation and deterministic 17-byte little-endian EEPROM serialization
  - `Median3Filter` (3-sample median spike rejection + optional EMA smoothing)
  - `ThrustCalibrator` (`G0 = 9.80665`, zero-division guards, negative scale factor supported for inverted mounting)
  - `RateEstimator` (wrap-safe `uint32_t` sliding-window sample rate estimator in Hz)
  - `ArduinoJson` v7 serializers (`sample`, `status`, `ack`, HTTP ingest batch) and command parser (`tare`, `calibrate`, `set_calibration`, `get_status`, `ping`)
- `src/main.cpp`: Non-blocking `loop()` supporting simultaneous USB Serial (`115200` baud, `\n`-delimited JSON lines), Wi-Fi STA WebSocket (`WS /ws/device`) + HTTP batch ingest fallback (`POST /api/v1/ingest`), and ESP8266 SoftAP ("Board's own Wi-Fi" `ThrustBench-Rig`, IP `192.168.4.1`, WebSocket server `ws://192.168.4.1:81/ws/device`), WDT-safe non-blocking `tare`/`calibrate` accumulator with HX711 timeout, and CRC32-validated EEPROM persistence.
