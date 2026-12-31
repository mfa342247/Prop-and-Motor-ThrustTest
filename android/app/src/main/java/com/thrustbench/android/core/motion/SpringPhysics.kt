package com.thrustbench.android.core.motion

import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

data class SpringState(
    val value: Double,
    val velocity: Double,
)

object SpringPhysics {
    /**
     * Advances a 1D spring simulation by [dt] seconds while preserving live velocity
     * for interruptible, velocity-continuous motion (Apple WWDC Fluid Interfaces).
     */
    fun stepSpring(
        state: SpringState,
        target: Double,
        dt: Double,
        damping: Double = 1.0,
        response: Double = 0.35,
    ): SpringState {
        val safeResponse = max(0.05, response)
        val clampedDt = min(max(dt, 0.0), 0.05)

        val omega = (2.0 * PI) / safeResponse
        val stiffness = omega * omega
        val dampingCoeff = 2.0 * damping * omega

        val displacement = state.value - target
        val accel = -stiffness * displacement - dampingCoeff * state.velocity

        val nextVelocity = state.velocity + accel * clampedDt
        val nextValue = state.value + nextVelocity * clampedDt

        if (abs(nextValue - target) < 1e-4 && abs(nextVelocity) < 1e-4) {
            return SpringState(value = target, velocity = 0.0)
        }

        return SpringState(value = nextValue, velocity = nextVelocity)
    }

    /**
     * Exponential-decay momentum projection (Apple WWDC Designing Fluid Interfaces).
     */
    fun projectMomentum(initialVelocityPerSec: Double, decelerationRate: Double = 0.998): Double =
        ((initialVelocityPerSec / 1000.0) * decelerationRate) / (1.0 - decelerationRate)

    /**
     * Progressive boundary resistance when panning past the data domain.
     */
    fun rubberband(overshoot: Double, dimension: Double, constant: Double = 0.55): Double {
        if (dimension <= 0.0) return 0.0
        return (overshoot * dimension * constant) / (dimension + constant * abs(overshoot))
    }
}
