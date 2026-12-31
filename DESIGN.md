# Thrust Bench Design System (`DESIGN.md`)

**Direction:** Precision Vernier & Metrology Card fused with Material You M3 (`seed:a1dbd4b6cb59c210`)  
**Platforms:** Desktop (`frontend/` — Electron + React), Android (`android/` — Native Kotlin + Jetpack Compose M3), & iOS/iPadOS (`ios/` — Native Swift 6 + SwiftUI)

---

## 1. Color System

### Android (Material You M3 + Graphite & Signal Vermilion Fallback)
- On Android 12+ (API 31+), `ThrustBenchTheme` uses `dynamicDarkColorScheme` / `dynamicLightColorScheme` by default, with a user toggle in **Rig & Links** to switch to the **Graphite + Signal Vermilion** signature scheme.
- **Static Light Scheme:**
  - Background: `#FAFAFA` · Surface / Card: `#FFFFFF` · Surface Container High: `#EFEFF2`
  - Primary Accent: `#C84317` (Signal Vermilion) · On-Primary: `#FFFFFF`
  - On-Surface: `#141415` · On-Surface Variant: `#4A4A50`
- **Static Dark Scheme:**
  - Background: `#141415` · Surface / Card: `#19191B` · Surface Container High: `#232326`
  - Primary Accent: `#F26B3A` (Signal Vermilion Dark) · On-Primary: `#1C0A04`
  - On-Surface: `#F4F4F5` · On-Surface Variant: `#A1A1AA`
- **Semantic Roles (Meaning Only):**
  - Tared / Connected: `#15803D` (light) / `#4ADE80` (dark)
  - Recording / Error: `#DC2626` (light) / `#EF4444` (dark)
  - Warning / Untared: `#B45309` (light) / `#FBBF24` (dark)
  - Comparison Trace: `#52525B` (light) / `#A1A1AA` (dark), rendered dashed (`14px` dash, `10px` gap)

### iOS / iPadOS (Apple HIG + Signal Vermilion)
- Semantic iOS system surfaces (`Color(.systemBackground)`, `Color(.secondarySystemGroupedBackground)`), `.regularMaterial` floating vernier loupe, and single `AccentColor` tint (`#C84317` light / `#F26B3A` dark).
- Adaptive `TabView` (`Bench`, `Runs`, `Rig` with `.tabViewStyle(.sidebarAdaptable)` on iOS 18+), Large Title `NavigationStack`, inset-grouped `List` & `Form`, `.monospacedDigit()` telemetry, and VoiceOver `charts.md` summaries.

## 2. Typography

- **Interface Voice:** System Sans (`Roboto` on Android, `-apple-system`/`SF Pro` on Desktop) using Material 3 `Typography` roles (`headlineSmall` 24sp, `titleLarge` 20sp, `titleMedium` 16sp, `bodyMedium` 14sp, `labelMedium` 12sp) in `sp` units for Dynamic Type / `font_scale` support.
- **Telemetry & Axis Voice:** `FontFamily.Monospace` with `fontFeatureSettings = "tnum"` (`ThrustTelemetryLargeStyle` 20sp, `ThrustTelemetryStyle` 14sp, `ThrustTelemetrySmallStyle` 12sp) so live thrust, time, impulse, and comparison deltas never jitter horizontally.
- **Copy Rules:** Sentence case everywhere, zero emoji in chrome, zero uppercase tracked eyebrow labels above headings.

## 3. Layout, Density & Touch Targets

- **Spacing Grid:** 4dp base unit (`4dp`, `8dp`, `12dp`, `16dp`, `24dp`).
- **Adaptive Navigation (Android):**
  - Compact width (`< 600dp`): Material 3 `NavigationBar` (`Bench`, `Runs`, `Rig`).
  - Expanded / Landscape (`>= 600dp`): Material 3 `NavigationRail`.
- **Edge-to-Edge:** `enableEdgeToEdge()` with `WindowInsets.safeDrawing` applied on the `Scaffold`.
- **Touch Targets:** Minimum `48 × 48 dp` on all interactive buttons, filter chips, icon buttons, and list actions, with `>= 8 dp` spacing.

## 4. Signature Chart & Motion Grammar

- **Chart Hierarchy:** One full-bleed `ThrustCurveCanvas` (`2.5.dp` primary curve + subtle vertical gradient fill, dashed comparison overlay, `computeNiceTicks` gridlines, peak marker dot & label).
- **Signature Move:** **Vernier Scrub Reticle + Peak-Cross Haptic Tick** — touching or dragging across the chart tracks 1:1 with a hairline vertical reticle, triggers `TextHandleMove` haptic feedback when crossing peak thrust or sample intervals, and displays a floating readout with `Thrust`, `t`, and `vs <Comparison>` delta.
- **Spring Physics (`SpringPhysics.kt` / `spring.ts`):**
  - Critically damped default (`damping = 1.0`, `response = 0.25s`) for zoom/domain settle.
  - Progressive `rubberband()` resistance when panning past data bounds.
  - Exponential-decay `projectMomentum()` handoff on flick release.
  - Honors Android `Settings.Global.ANIMATOR_DURATION_SCALE == 0f` and web `prefers-reduced-motion: reduce`.
