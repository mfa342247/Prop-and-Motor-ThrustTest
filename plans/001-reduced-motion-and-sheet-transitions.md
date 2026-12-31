# 001 — Preserve reduced-motion opacity feedback and make sheet transitions interruptible

- **Status**: TODO
- **Commit**: 0ad2871
- **Severity**: MEDIUM
- **Category**: Accessibility & Interruptibility
- **Estimated scope**: 2 files (`frontend/src/styles/tokens.css`, `frontend/src/styles/app.css`), small CSS-only edit

## Problem

1. Under `prefers-reduced-motion: reduce` in `frontend/src/styles/tokens.css:117-123`, all duration tokens collapse to `0ms`, removing gentle opacity feedback instead of replacing movement with a short fade.
2. In `frontend/src/styles/app.css:768`, `.sheet-dialog` uses `@keyframes popover-in`, which restarts from zero if rapidly toggled instead of retargeting cleanly from the current state.

```css
/* frontend/src/styles/tokens.css:117-123 — current */
@media (prefers-reduced-motion: reduce) {
  :root {
    --dur-fast: 0ms;
    --dur-menu: 0ms;
    --dur-layout: 0ms;
  }
}

/* frontend/src/styles/app.css:768 — current */
.sheet-dialog {
  animation: popover-in var(--dur-menu) var(--ease-fluid);
}
```

## Target

```css
/* frontend/src/styles/tokens.css */
@media (prefers-reduced-motion: reduce) {
  :root {
    --dur-fast: 120ms;
    --dur-menu: 160ms;
    --dur-layout: 160ms;
  }
}

/* frontend/src/styles/app.css */
.sheet-dialog {
  opacity: 1;
  transform: scale(1);
  transition: transform 180ms cubic-bezier(0.23, 1, 0.32, 1),
    opacity 180ms cubic-bezier(0.23, 1, 0.32, 1);
}

@starting-style {
  .sheet-dialog {
    opacity: 0;
    transform: scale(0.96);
  }
}

@media (prefers-reduced-motion: reduce) {
  @starting-style {
    .sheet-dialog {
      opacity: 0;
      transform: none;
    }
  }
}
```

## Repo conventions to follow

- Motion tokens live in `frontend/src/styles/tokens.css:5-8` (`--ease-fluid`, `--dur-fast`, `--dur-menu`, `--dur-layout`).
- Existing interactive controls use `transform` + `opacity` transitions (e.g., `frontend/src/styles/app.css:154-160`).

## Steps

1. Update `frontend/src/styles/tokens.css:117-123` so `--dur-fast` is `120ms` and `--dur-menu`/`--dur-layout` are `160ms` under `prefers-reduced-motion: reduce`.
2. Replace `animation: popover-in var(--dur-menu) var(--ease-fluid);` in `frontend/src/styles/app.css:768` with the `transition` + `@starting-style` block above.

## Boundaries

- Do NOT touch `frontend/src/core/` or `android/`.
- Do NOT animate `width`, `height`, `top`, `left`, `margin`, or `padding`.
- Do NOT add new dependencies.

## Verification

- **Mechanical**: `cd frontend && npm test && npm run build` exits 0.
- **Feel check**:
  - Open and close Rig & Calibration Setup repeatedly; confirm it scales smoothly from `0.96` without restarting abruptly.
  - Enable `prefers-reduced-motion: reduce` in DevTools Rendering panel and confirm the sheet cross-fades over `160ms` with no scale/position jump.
- **Done when**: Build passes and reduced-motion fade + `@starting-style` entry are verified.
