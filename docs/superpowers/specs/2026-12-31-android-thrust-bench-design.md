# Thrust Bench Android App — Design Specification

**Date:** 2026-12-31  
**Platform:** Android (Native Kotlin + Jetpack Compose Material 3)  
**Seed Reference:** `seed:a1dbd4b6cb59c210` (mode: `operate`)

---

## 1. Intent & Why

Bring full propulsion thrust-bench capability to Android phones and tablets so builders and test engineers can run static motor/propeller load-cell tests directly at the outdoor or workshop stand—without a laptop—while also pairing seamlessly with the existing FastAPI desktop/Raspberry Pi backend over Wi-Fi.

## 2. Goals, Non-Goals & Anti-Goals

### Goals
- **Transport Parity (Standalone + Remote):**
  - **USB-OTG Serial:** Direct `115200` baud 8N1 JSONL connection to ESP8266 (`CP210x`, `CH340/CH341`, `FTDI`, `Espressif`) with `dtr = false` / `rts = false` to prevent NodeMCU/Wemos bootloader resets.
  - **Standalone Phone Wi-Fi Hub:** Embedded RFC 6455 WebSocket + HTTP server on `0.0.0.0:8000` (`WS /ws/device`, `POST /api/v1/ingest`, `GET /api/v1/health`) displaying live phone LAN/Hotspot IPv4 addresses so `firmware/src/main.cpp` connects unmodified. Plus optional **Direct ESP WebSocket Client**.
  - **Remote FastAPI Backend Mode:** `http://<host>:<port>` + `ws://<host>:<port>/ws/live` for live streaming, remote run history, tare/calibrate, profiles, and remote serial/simulator control.
  - **On-Device Bench Simulator:** 50 Hz `step_sweep`, `ramp_hold`, and `manual_throttle` (0–100% slider).
- **Exact Physics & File Format Parity (`frontend/src/core/` & `docs/PROTOCOL.md`):**
  - `G0 = 9.80665 m/s²`, X-axis (`s`, `ms`), Y-axis (`N`, `kgf`, `gf`, `lbf`, `ozf`, `mN`), trapezoidal impulse (`N·s` / `lbf·s`), 25-sample noise ripple, peak-preserving min-max downsampling.
  - Import & export `.csv` (`thrust-bench-csv-v1`), `.thrust.json` (`thrust-bench.run.v1`), `.eng` (RASP), plus visual exports `.svg` (`1200×720`) and `.png` (`2400×1440`) via Android SAF (`OpenDocument` / `CreateDocument`) and `FileProvider` Share sheet.
- **Graph Comparison:** Overlay any saved SQLite run, remote run, or opened file as a dashed neutral trace with live scrub cursor delta (`Δ`) and `Δ Peak`, `Δ Mean`, `Δ Impulse` comparison readout.
- **Native Craft & Motion:** Material You (Material 3 Dynamic Color on Android 12+ with Graphite + Signal Vermilion fallback), `tnum` tabular numerals, edge-to-edge adaptive navigation (`NavigationBar` / `NavigationRail`), 48×48dp touch targets, and Apple-style critically damped spring physics (`stepSpring`, `projectMomentum`, `rubberband`) with `ANIMATOR_DURATION_SCALE` reduced-motion support.

### Non-Goals
- iOS implementation (will be a separate native SwiftUI app in a later milestone).
- Modifying ESP8266 firmware (`firmware/`)—the Android app adapts to the existing wire protocol.

### Anti-Goals
- Shipping a WebView wrapper that ignores Android Back, edge-to-edge insets, and Material 3 ergonomics.
- Dropping 80 Hz thrust spikes during downsampling or drifting from `G0 = 9.80665`.
- Leaving Gradle or ADB daemons running in RAM after builds finish.

---

## 3. Approaches Considered

1. **Native Kotlin + Jetpack Compose (`android/`) — Selected**
   - *Pros:* 100% native Material You M3 dynamic color, adaptive `NavigationBar`/`NavigationRail`, direct `UsbManager` + `usb-serial-for-android`, zero-overhead `ServerSocket` Wi-Fi hub, 60/120 Hz Compose `Canvas` chart with hardware-synced touch velocity & haptics, native `SQLiteOpenHelper` (WAL), and clean separation for a future SwiftUI iOS app.
   - *Cons:* Physics and format codecs (`units.ts`, `formats.ts`, `spring.ts`, `downsample.ts`) are ported to Kotlin with JUnit parity tests.
2. **Capacitor + React 19 + TypeScript (`mobile/`)**
   - *Pros:* Directly reuses `frontend/src/core/`.
   - *Cons:* Requires custom Kotlin Capacitor bridges for USB-OTG & Wi-Fi hub, WebView scroll/gesture latency, and non-native Material You M3 / Back gesture feel.
3. **React Native / Expo**
   - *Pros:* Shares TS core.
   - *Cons:* Requires custom dev client + native Kotlin modules for USB-OTG and `ServerSocket`, plus heavier toolchain overhead.

---

## 4. Visual & Motion Direction (`seed:a1dbd4b6cb59c210`)

### Unslop 5-Line Direction
- **Product:** A handheld propulsion thrust-bench instrument and curve comparator for RC/aerospace builders using an ESP8266 + HX711 rig.
- **Character:** Calm, exact, tactile.
- **World:** Precision Vernier & Metrology Card fused with Material You M3—machined neutral tonal surfaces, fine hairline ticks, tabular monospace figures, and one rich live chart canvas.
- **Moments:** The live/review thrust-vs-time `Canvas` (Signal Vermilion primary curve + subtle area fill, dashed neutral comparison trace, peak marker) and the interactive vernier scrub loupe with live `Δ` comparison readout.
- **Signature:** A precision vernier scrub reticle + peak-cross haptic tick that pairs absolute thrust with live `vs` comparison delta at any time coordinate.

### Impeccable Operate-Mode Fusion (with Material You M3)
- **World contributions (4 only):**
  1. **Type:** Clean Material 3 system Sans (`Roboto`) paired with `FontFamily.Monospace` + `fontFeatureSettings = "tnum"` on every telemetry readout, axis tick, and comparison delta.
  2. **Palette:** Material You Dynamic Color on Android 12+ (with Graphite + Signal Vermilion `#c84317` light / `#f26b3a` dark static fallback and user toggle); quiet tonal surface steps instead of heavy drop shadows; semantic green/amber/red only for tare/recording/error states.
  3. **Density:** 4dp rhythm, compact telemetry readout strip above a full-bleed chart card, ≥48×48dp touch targets.
  4. **Signature Move:** Vernier scrub reticle with live `Δ` comparison badge and frame-synced haptic tick when crossing peak thrust.
- **Platform controls:** Standard Material 3 `NavigationBar` (compact) / `NavigationRail` (expanded), `TopAppBar`, `FilterChip` unit selectors, single primary `FloatingActionButton` (Record/Stop), `ModalBottomSheet` for Export/Share, `Snackbar` for feedback, and system Predictive Back.

---

## 5. Architecture & Verification Plan

- **Packages (`com.thrustbench.android`):**
  - `core.model`: Immutable data classes (`ThrustSample`, `RunMetadata`, `LoadedGraphDocument`, `DeviceState`, `CalibrationProfile`, `ConnectionMode`, `TimeUnit`, `ThrustUnit`, `ExportFormat`).
  - `core.physics`: `UnitsAndStats`, `Downsample`.
  - `core.motion`: `SpringPhysics`.
  - `core.formats`: `GraphFormats` (`.csv`, `.thrust.json`, `.eng`, `.svg`), `BitmapChartRenderer` (`2400×1440` `.png`).
  - `core.storage`: `ThrustLocalDatabase` (Android `SQLiteOpenHelper` WAL).
  - `transport`: `WireProtocol`, `UsbOtgSerialManager`, `StandaloneWifiHub`, `DirectEspWsClient`, `LocalBenchSimulator`, `RemoteBackendClient`, `NetworkAddressHelper`.
  - `repository`: `BenchRepository`, `BenchViewModel`.
  - `ui`: `theme/`, `chart/ThrustCurveCanvas`, `screens/` (`BenchScreen`, `RunsCompareScreen`, `RigSetupScreen`), `io/GraphExportShareManager`, `MainActivity`.
- **Verification:**
  - `./gradlew testDebugUnitTest assembleDebug lintDebug --no-daemon`
  - Unit tests covering physics/G0, trapezoidal impulse, peak-preserving downsampling, spring convergence, `.csv`/`.thrust.json`/`.eng`/`.svg` round-trips, wire protocol parsing, and live loopback `StandaloneWifiHub` WebSocket + HTTP `/api/v1/ingest`.
  - `adb` emulator/device capture if a target is attached; otherwise honest build/lint/test report per `android-verify-hardware-honesty`.
  - `improve-animations` motion audit (`plans/README.md` + `plans/001-*.md`) and `DESIGN.md`.
