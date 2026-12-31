# Thrust Bench iOS & iPadOS App — Design Specification

**Date:** 2026-12-31  
**Platform:** iOS 17+ / iPadOS 17+ (Native Swift 6 + SwiftUI)  
**Seed Reference:** `seed:a1dbd4b6cb59c210` (mode: `operate`)

---

## 1. Intent & Architecture

Bring full propulsion thrust-bench telemetry, run recording, 2-step calibration, graph comparison, and 5-format export/sharing to iPhone and iPad using native Swift 6 + SwiftUI (`ios/ThrustBench.xcodeproj` + local SwiftPM package `ios/ThrustBenchKit`).

### Connectivity (A1)
- **Standalone iPhone Wi-Fi / Personal Hotspot Hub (`StandaloneWifiHub`):** Pure-Swift POSIX `socket`/`bind`/`listen`/`accept` HTTP + RFC 6455 WebSocket server on `0.0.0.0:8000` (`WS /ws/device`, `POST /api/v1/ingest`, `GET /api/v1/health`) with Darwin `getifaddrs` IPv4 enumeration (`en0` Wi-Fi + `bridge100` Personal Hotspot) so `firmware/src/main.cpp` connects directly to the iPhone at the flying field with zero PC.
- **Direct ESP WebSocket Client (`DirectEspWsClient`):** `URLSessionWebSocketTask` client for `ws://<esp-ip>:<port>/...`.
- **Remote Mac/PC/Pi FastAPI Mode (`RemoteBackendClient`):** `URLSession` REST + `WS /ws/live` client with auto-reconnect, including remote USB serial port listing/connect/disconnect (`/api/v1/sources/serial/*`) to bridge Apple's iOS non-MFi USB-UART restriction cleanly.
- **On-Device Bench Simulator (`LocalBenchSimulator`) & Local SQLite (`ThrustSQLiteStore`):** 50 Hz `step_sweep`, `ramp_hold`, `manual_throttle` + WAL-mode SQLite3 persistence.

### Delivery & Packaging (A2)
- **`ios/ThrustBench.xcodeproj`**: Configured with `DEVELOPMENT_TEAM = MQN3DXWHN5`, `CODE_SIGN_STYLE = Automatic`, `PRODUCT_BUNDLE_IDENTIFIER = com.thrustbench.ios`, `IPHONEOS_DEPLOYMENT_TARGET = 17.0` for direct Xcode install to iPhone 15 Pro.
- **GitHub Releases (`.ipa`)**: `.github/workflows/release.yml` builds `Thrust-Bench-1.2.0-ios-unsigned.ipa` (`Payload/ThrustBench.app`) on `macos-latest` for AltStore / SideStore / Sideloadly.

---

## 2. Apple HIG & Craft Rules

- **Navigation:** Native `TabView` (`Bench`, `Runs`, `Rig` with filled SF Symbols and `#available(iOS 18.0, *)` `.tabViewStyle(.sidebarAdaptable)`), `NavigationStack` with Large Titles, inset-grouped `List` & `Form`, and native `.swipeActions`.
- **Typography & Color:** SF Pro + `.monospacedDigit()` on all telemetry, axis ticks, and delta tables; semantic system colors (`systemBackground`, `secondarySystemGroupedBackground`, `.primary`, `.secondary`) + single Signal Vermilion tint (`#C84317` light / `#F26B3A` dark).
- **Chart & Spring Kinematics:** `ThrustCurveChartView` using SwiftUI `Canvas`, `MagnifyGesture` + pan with `SpringPhysics` (`stepSpring`, `projectMomentum`, `rubberband`), vernier scrub reticle with `UISelectionFeedbackGenerator` / `UIImpactFeedbackGenerator` peak-cross haptic tick, VoiceOver `charts.md` summary, and `@Environment(\.accessibilityReduceMotion)` support.
