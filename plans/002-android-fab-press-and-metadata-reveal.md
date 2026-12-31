# 002 — Add FAB press feedback, explicit easing, and reduced-motion gating on BenchScreen

- **Status**: TODO
- **Commit**: 0ad2871
- **Severity**: MEDIUM
- **Category**: Physicality, Easing & Reduced Motion
- **Estimated scope**: 1 file (`android/app/src/main/java/com/thrustbench/android/ui/screens/BenchScreen.kt`), ~25 lines

## Problem

1. In `android/app/src/main/java/com/thrustbench/android/ui/screens/BenchScreen.kt:384`, `AnimatedVisibility(visible = metadataExpanded)` uses Material's default enter/exit spec without checking Android's `ANIMATOR_DURATION_SCALE == 0f` (Remove Animations) setting or applying the repo's `CubicBezierEasing(0.23f, 1f, 0.32f, 1f)` curve.
2. In `android/app/src/main/java/com/thrustbench/android/ui/screens/BenchScreen.kt:448-466`, the Record/Stop `FloatingActionButton` switches container color instantaneously and has no subtle `0.97f` pointer-down press scale.

```kotlin
// android/app/src/main/java/com/thrustbench/android/ui/screens/BenchScreen.kt:384 — current
AnimatedVisibility(visible = metadataExpanded) { ... }

// android/app/src/main/java/com/thrustbench/android/ui/screens/BenchScreen.kt:448 — current
FloatingActionButton(
    onClick = onToggleRecord,
    containerColor = if (isRecording) semanticColors.recordingRed else MaterialTheme.colorScheme.primary,
```

## Target

- Read `ANIMATOR_DURATION_SCALE` once via `Settings.Global.getFloat(context.contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f) == 0f`.
- `AnimatedVisibility`:
  - When `reduceMotion` is `false`: `enter = fadeIn(tween(180, easing = CubicBezierEasing(0.23f, 1f, 0.32f, 1f))) + expandVertically(tween(180, easing = CubicBezierEasing(0.23f, 1f, 0.32f, 1f)))`, `exit = fadeOut(tween(140, easing = CubicBezierEasing(0.23f, 1f, 0.32f, 1f))) + shrinkVertically(tween(140, easing = CubicBezierEasing(0.23f, 1f, 0.32f, 1f)))`.
  - When `reduceMotion` is `true`: `fadeIn(tween(120))` / `fadeOut(tween(120))` only.
- `FloatingActionButton`:
  - `animateColorAsState(targetValue = ..., animationSpec = tween(150, easing = CubicBezierEasing(0.23f, 1f, 0.32f, 1f)))`.
  - `MutableInteractionSource` + `collectIsPressedAsState()` driving `animateFloatAsState(if (pressed && !reduceMotion) 0.97f else 1f, tween(120, easing = CubicBezierEasing(0.23f, 1f, 0.32f, 1f)))` applied via `Modifier.graphicsLayer { scaleX = s; scaleY = s }`.

## Repo conventions to follow

- Reduced-motion detection matches `android/app/src/main/java/com/thrustbench/android/ui/chart/ThrustCurveCanvas.kt:79-85`.

## Steps

1. In `BenchScreen.kt`, read `reduceMotion` from `Settings.Global.ANIMATOR_DURATION_SCALE`.
2. Pass explicit `enter`/`exit` specs to `AnimatedVisibility(visible = metadataExpanded)` at line 384.
3. Add `animateColorAsState` and `graphicsLayer` `0.97f` press scale to the `FloatingActionButton` at line 448.

## Boundaries

- Do NOT touch `ThrustCurveCanvas.kt`, `Repository`, or `Models.kt`.
- Do NOT add new dependencies.

## Verification

- **Mechanical**: `cd android && ./gradlew testDebugUnitTest assembleDebug lintDebug --no-daemon` exits 0.
- **Feel check**: Tap Record/Stop FAB and toggle Run Metadata on device/emulator; verify immediate `0.97f` press response and `150ms` color transition, and confirm vertical expand is replaced by a `120ms` fade when Android "Remove animations" is enabled.
- **Done when**: Build + lint pass with zero warnings.
