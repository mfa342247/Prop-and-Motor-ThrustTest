# Product

<!-- impeccable:product-schema 1 -->

## Platform

adaptive

## Stack

- **Android (`android/`):** Native Kotlin + Jetpack Compose Material 3
- **iOS / iPadOS (`ios/`):** Native Swift 6 + SwiftUI + SwiftPM (`ThrustBenchKit`)

## Users

RC pilots, multirotor/drone builders, aerospace hobbyists, and propulsion test engineers running static thrust bench tests on brushless motors and propellers using an ESP8266 + HX711 load-cell rig—both in the workshop/field (standalone phone with USB-OTG or phone Wi-Fi hotspot) and alongside a PC/Raspberry Pi FastAPI bench server.

## Product Purpose

Thrust Bench for Android brings full real-time load-cell telemetry, run recording, two-step calibration, and thrust-curve comparison to Android phones and tablets, matching the desktop workstation's physics, file formats, and graph analysis capabilities without requiring a laptop at the test stand.

## Positioning

Unlike generic serial monitors or cloud-only telemetry apps, Thrust Bench speaks the exact wire protocol (`docs/PROTOCOL.md`) and physics (`G0 = 9.80665 m/s²`) of the ESP8266 + HX711 Thrust Test Stand, supporting both zero-PC standalone operation (USB-OTG serial + embedded phone Wi-Fi WebSocket/HTTP hub + local SQLite + built-in 50 Hz simulator) and remote FastAPI backend pairing in one native Material 3 app.

## Operating Context

- **Field / Outdoor Test Stand:** Phone connected to ESP8266 via USB-OTG adapter (`115200` baud JSONL) or phone Wi-Fi Hotspot (`ws://<phone-ip>:8000/ws/device` + `POST /api/v1/ingest` fallback), operated one-handed or on a stand under bright daylight or workshop lighting.
- **Workshop / Bench with PC or Pi:** Phone connected over LAN Wi-Fi (`ws://<host>:8000/ws/live` + REST API) as a wireless handheld telemetry monitor, remote record/tare trigger, and run comparator.
- **Post-Run Analysis & Sharing:** Opening, inspecting, zooming, comparing, and exporting `.csv`, `.thrust.json`, `.eng` (RASP), `.svg`, and `2400×1440` `.png` curves.

## Capabilities and Constraints

- **Exact Physics & Units:** Standard gravity `G0 = 9.80665 m/s²`; X-axis time in `s` or `ms`; Y-axis thrust in `N`, `kgf`, `gf`, `lbf`, `ozf`, or `mN`; trapezoidal total impulse (`N·s` / `lbf·s`); 25-sample noise ripple; peak-preserving min-max bucket downsampling for 80 Hz spikes.
- **Hardware Transports:**
  - **Android USB-OTG Serial:** `115200` baud, 8N1 JSONL for CP210x, CH340/CH341, FTDI, Espressif with `dtr = false` / `rts = false` to avoid NodeMCU/Wemos bootloader traps.
  - **iOS / iPadOS Connectivity:** Apple restricts raw non-MFi USB-UART chips (CP2102/CH340) over iPhone USB-C, so iPhone/iPad connects directly over **Standalone Wi-Fi / Personal Hotspot Hub** (`0.0.0.0:8000` RFC 6455 `WS /ws/device`, `POST /api/v1/ingest`, `GET /api/v1/health`) + Direct ESP WebSocket client, or pairs with a **Remote Mac/PC/Pi FastAPI Backend** (`ws://<host>:8000/ws/live`) including remote USB serial port control.
  - **Built-in 50 Hz Bench Simulator:** `step_sweep`, `ramp_hold`, `manual_throttle`.
- **Calibration & Persistence:** Two-step `tare` + `calibrate` (known weight in grams, `samples <= 200` for ESP8266 firmware safety), named calibration profiles, and local SQLite (WAL mode) for standalone runs.
- **Graph Comparison & Formats:** Overlay any saved run or opened file as a dashed comparison trace with live cursor delta and `Δ Peak` / `Δ Mean` / `Δ Impulse` metrics. Full import/export parity for `.csv` (`thrust-bench-csv-v1`), `.thrust.json` (`thrust-bench.run.v1`), `.eng` (RASP), `.svg`, and `2400×1440` `.png`.

## Brand Commitments

- Native Android Material 3 (Material You) design language with Dynamic Color support on Android 12+ fused with an Impeccable visual direction.
- Static fallback palette anchored in Desktop Thrust Bench's **Graphite + Signal Vermilion** (`#c84317` light / `#f26b3a` dark).
- Tabular monospace figures (`tnum`) for all telemetry, axis ticks, and delta tables; zero emoji in chrome; sentence case labels.

## Evidence on Hand

- Wire protocol & REST/WS schemas: `docs/PROTOCOL.md`
- ESP8266 firmware (`WS /ws/device`, `POST /api/v1/ingest`, USB JSONL): `firmware/src/main.cpp`
- Shared desktop physics, units, spring math, downsampling, and file codecs: `frontend/src/core/` (`units.ts`, `formats.ts`, `spring.ts`, `downsample.ts`, `types.ts`, `api.ts`)

## Product Principles

1. **Directness at the Bench:** Connection status, tare state, live thrust, and Record/Stop must be legible at arm's length without hunting through nested menus.
2. **Protocol & Physics Parity:** Every number, unit conversion, impulse integral, and exported file matches the desktop and FastAPI backend to the digit.
3. **Standalone Resilience:** No laptop or internet connection required—USB-OTG, phone Wi-Fi hub, local SQLite, and file sharing work offline.
4. **Fluid Physicality:** Chart pan, pinch-zoom, and scrub loupe respond on pointer-down with 1:1 tracking, rubber-band bounds, and velocity-preserving springs.
