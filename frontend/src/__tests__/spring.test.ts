import { describe, expect, it } from 'vitest';
import { projectMomentum, rubberband, stepSpring } from '../core/spring';

describe('fluid spring physics', () => {
  it('converges smoothly toward target while preserving velocity', () => {
    let state = { value: 0, velocity: 120 };
    for (let i = 0; i < 120; i++) {
      state = stepSpring(state, 100, 1 / 60, { damping: 1.0, response: 0.35 });
    }
    expect(state.value).toBeCloseTo(100, 2);
    expect(Math.abs(state.velocity)).toBeLessThan(0.1);
  });

  it('applies progressive rubber-band resistance past boundaries', () => {
    const rSmall = rubberband(20, 400);
    const rLarge = rubberband(400, 400);
    expect(rSmall).toBeGreaterThan(0);
    expect(rSmall).toBeLessThan(20);
    expect(rLarge).toBeLessThan(400);
  });

  it('projects momentum in velocity direction', () => {
    expect(projectMomentum(500)).toBeGreaterThan(0);
    expect(projectMomentum(-500)).toBeLessThan(0);
    expect(projectMomentum(0)).toBe(0);
  });
});
