import Foundation

public struct SpringState: Sendable, Equatable {
    public var value: Double
    public var velocity: Double

    public init(value: Double, velocity: Double) {
        self.value = value
        self.velocity = velocity
    }
}

public enum SpringPhysics {
    /// Advances a 1D spring simulation by `dt` seconds while preserving live velocity.
    public static func stepSpring(
        state: SpringState,
        target: Double,
        dt: Double,
        damping: Double = 1.0,
        response: Double = 0.35
    ) -> SpringState {
        let clampedResponse = max(0.05, response)
        let clampedDt = min(max(dt, 0.0), 0.05)

        let omega = (2.0 * Double.pi) / clampedResponse
        let stiffness = omega * omega
        let dampingCoeff = 2.0 * damping * omega

        let displacement = state.value - target
        let accel = -stiffness * displacement - dampingCoeff * state.velocity

        let nextVelocity = state.velocity + accel * clampedDt
        let nextValue = state.value + nextVelocity * clampedDt

        if abs(nextValue - target) < 1e-4 && abs(nextVelocity) < 1e-4 {
            return SpringState(value: target, velocity: 0.0)
        }

        return SpringState(value: nextValue, velocity: nextVelocity)
    }

    /// Exponential-decay momentum projection.
    public static func projectMomentum(initialVelocityPerSec: Double, decelerationRate: Double = 0.998) -> Double {
        ((initialVelocityPerSec / 1000.0) * decelerationRate) / (1.0 - decelerationRate)
    }

    /// Progressive boundary resistance when panning past the data domain.
    public static func rubberband(overshoot: Double, dimension: Double, constant: Double = 0.55) -> Double {
        guard dimension > 0 else { return 0.0 }
        return (overshoot * dimension * constant) / (dimension + constant * abs(overshoot))
    }
}
