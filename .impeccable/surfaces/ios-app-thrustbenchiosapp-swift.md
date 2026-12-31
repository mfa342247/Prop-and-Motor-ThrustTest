---
version: 1
slug: "ios-app-thrustbenchiosapp-swift"
primary_target: "ios/App/ThrustBenchiOSApp.swift"
related_targets: []
---

# Surface Brief: Thrust Bench iOS & iPadOS

- **Mode:** operate
- **Target:** ios/App/ThrustBenchiOSApp.swift
- **Platform:** ios (Native Swift 6 + SwiftUI)

## Direction contract

THESIS: A native iPhone and iPad propulsion thrust-bench instrument built on Apple's TabView, inset-grouped Lists, and SwiftUI Canvas, refusing web-ported chrome or skeuomorphic gauge bezels.
OWN-WORLD: Semantic iOS system surfaces, single Signal Vermilion tint (`#C84317` light / `#F26B3A` dark), SF Pro + `.monospacedDigit()` telemetry, and one full-bleed Canvas chart.
STORY: Engineers connect via Standalone iPhone Wi-Fi/Hotspot Hub (`:8000/ws/device`) or Remote FastAPI (with remote USB serial control), tare/calibrate, record runs, compare dashed overlays, and share 5 formats via native iOS Share Sheet.
FIRST VIEWPORT: 3-tab `TabView` (`Bench`, `Runs`, `Rig` with `.sidebarAdaptable` on iOS 18+), Large Title navigation bar with unit menus, `.monospacedDigit()` telemetry strip, `ThrustCurveChartView` with vernier scrub reticle + haptic peak tick, and prominent Record/Stop control.
FORM: Precision Vernier & Metrology Card adapted to Apple HIG (`seed:a1dbd4b6cb59c210`).
FINISH: unreviewed and undocumented is unfinished; this build ends with the finish review, the verdict, DESIGN.md, and every shipping raster carrying its provenance
