# Motion Improvement Plans

Audit conducted under `improve-animations` (`AUDIT.md` & `PLAN-TEMPLATE.md`) against commit `0ad2871`.

| # | Plan | Severity | Category | Status |
| --- | --- | --- | --- | --- |
| 001 | [Reduced motion & interruptible sheet transitions (Desktop)](./001-reduced-motion-and-sheet-transitions.md) | MEDIUM | Accessibility & Interruptibility | TODO |
| 002 | [Android FAB press feedback & metadata reveal easing](./002-android-fab-press-and-metadata-reveal.md) | MEDIUM | Physicality, Easing & Reduced Motion | TODO |
| 003 | [Android Runs-to-Bench fade-through transition](./003-android-runs-to-bench-fade-through.md) | LOW | Spatial Continuity | TODO |

## Recommended Execution Order

1. `001-reduced-motion-and-sheet-transitions.md` (independent, `frontend/`)
2. `002-android-fab-press-and-metadata-reveal.md` (independent, `android/`)
3. `003-android-runs-to-bench-fade-through.md` (after `002` so Android reduced-motion helper patterns stay consistent)
