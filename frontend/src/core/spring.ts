export interface SpringState {
  value: number;
  velocity: number;
}

export interface SpringConfig {
  /** Damping ratio: 1.0 = critically damped (default), < 1.0 = slight overshoot. */
  damping?: number;
  /** Response time in seconds (lower = snappier). */
  response?: number;
}

/**
 * Advances a 1D spring simulation by `dt` seconds while preserving live velocity
 * for interruptible, velocity-continuous motion (Apple WWDC Fluid Interfaces).
 */
export function stepSpring(
  state: SpringState,
  target: number,
  dt: number,
  config: SpringConfig = {},
): SpringState {
  const damping = config.damping ?? 1.0;
  const response = Math.max(0.05, config.response ?? 0.35);
  const clampedDt = Math.min(Math.max(dt, 0), 0.05);

  const omega = (2 * Math.PI) / response;
  const stiffness = omega * omega;
  const dampingCoeff = 2 * damping * omega;

  const displacement = state.value - target;
  const accel = -stiffness * displacement - dampingCoeff * state.velocity;

  const nextVelocity = state.velocity + accel * clampedDt;
  const nextValue = state.value + nextVelocity * clampedDt;

  if (Math.abs(nextValue - target) < 1e-4 && Math.abs(nextVelocity) < 1e-4) {
    return { value: target, velocity: 0 };
  }

  return { value: nextValue, velocity: nextVelocity };
}

/**
 * Exponential-decay momentum projection (Apple WWDC Designing Fluid Interfaces).
 */
export function projectMomentum(initialVelocityPerSec: number, decelerationRate = 0.998): number {
  return ((initialVelocityPerSec / 1000) * decelerationRate) / (1 - decelerationRate);
}

/**
 * Progressive boundary resistance when panning past the data domain.
 */
export function rubberband(overshoot: number, dimension: number, constant = 0.55): number {
  if (dimension <= 0) return 0;
  return (overshoot * dimension * constant) / (dimension + constant * Math.abs(overshoot));
}
