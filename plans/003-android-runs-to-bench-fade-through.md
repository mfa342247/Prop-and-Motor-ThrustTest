# 003 — Add 160ms fade-through transition between Bench, Runs & Compare, and Rig & Links

- **Status**: TODO
- **Commit**: 0ad2871
- **Severity**: LOW
- **Category**: Cohesion & Tokens / Spatial Continuity
- **Estimated scope**: 1 file (`android/app/src/main/java/com/thrustbench/android/ui/ThrustBenchApp.kt`), ~15 lines

## Problem

In `android/app/src/main/java/com/thrustbench/android/ui/ThrustBenchApp.kt:219`, switching between `AppDestination.BENCH`, `AppDestination.RUNS`, and `AppDestination.RIG` (and jumping from a selected run in `RunsCompareScreen` back to `BenchScreen`) swaps composables instantaneously with a hard cut.

```kotlin
// android/app/src/main/java/com/thrustbench/android/ui/ThrustBenchApp.kt:219 — current
when (currentDestination) {
    AppDestination.BENCH -> { ... }
    AppDestination.RUNS -> { ... }
    AppDestination.RIG -> { ... }
}
```

## Target

Wrap the destination `when` block in Material 3's `AnimatedContent` using a crisp `160ms` fade-through (`fadeIn(tween(160, easing = CubicBezierEasing(0.23f, 1f, 0.32f, 1f))) togetherWith fadeOut(tween(110, easing = CubicBezierEasing(0.23f, 1f, 0.32f, 1f)))`), snapping to `100ms` fade-only when `ANIMATOR_DURATION_SCALE == 0f`.

## Repo conventions to follow

- Reduced-motion check in `android/app/src/main/java/com/thrustbench/android/ui/chart/ThrustCurveCanvas.kt:79-85`.

## Steps

1. In `ThrustBenchApp.kt`, replace the bare `when (currentDestination)` at line 219 with `AnimatedContent(targetState = currentDestination, modifier = Modifier.weight(1f), transitionSpec = { ... }, label = "destination_fade_through")`.

## Boundaries

- Do NOT touch `MainActivity.kt` or `BenchViewModel.kt`.
- Do NOT use `scale(0)` or slide transitions that conflict with bottom `NavigationBar` lateral switching.

## Verification

- **Mechanical**: `cd android && ./gradlew testDebugUnitTest assembleDebug lintDebug --no-daemon` exits 0.
- **Feel check**: Tap between Bench / Runs / Rig and select a saved run to review; verify a crisp `160ms` fade-through with zero layout jump.
- **Done when**: Build + lint pass cleanly.
