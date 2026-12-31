import Foundation

public enum UnitsAndStats {
    /// Standard gravitational acceleration in m/s² (exact SI definition).
    public static let g0: Double = 9.80665

    /// 1 gram-force in Newtons.
    public static let gfToN: Double = 0.00980665

    /// 1 pound-force in grams-force (exact avoirdupois pound).
    public static let lbfInGf: Double = 453.59237

    /// 1 ounce-force in grams-force (1/16 lbf).
    public static let ozfInGf: Double = 28.349523125

    /// 1 pound-force in Newtons.
    public static let lbfInN: Double = lbfInGf * gfToN

    private static let posixLocale = Locale(identifier: "en_US_POSIX")

    internal static func formatFixed(_ value: Double, decimals: Int) -> String {
        guard value.isFinite else { return "0" }
        let normalized = value == 0 ? 0.0 : value
        return String(format: "%.\(decimals)f", locale: posixLocale, normalized)
    }

    public static func convertTime(_ elapsedS: Double, unit: TimeUnit) -> Double {
        unit == .milliseconds ? elapsedS * 1000.0 : elapsedS
    }

    public static func timeToSeconds(_ value: Double, unit: TimeUnit) -> Double {
        unit == .milliseconds ? value / 1000.0 : value
    }

    public static func convertThrustFromGrams(_ thrustG: Double, unit: ThrustUnit) -> Double {
        switch unit {
        case .newtons:
            thrustG * gfToN
        case .kgf:
            thrustG / 1000.0
        case .gf:
            thrustG
        case .lbf:
            thrustG / lbfInGf
        case .ozf:
            thrustG / ozfInGf
        case .millinewtons:
            thrustG * g0
        }
    }

    public static func thrustToGrams(_ value: Double, unit: ThrustUnit) -> Double {
        switch unit {
        case .newtons:
            value / gfToN
        case .kgf:
            value * 1000.0
        case .gf:
            value
        case .lbf:
            value * lbfInGf
        case .ozf:
            value * ozfInGf
        case .millinewtons:
            value / g0
        }
    }

    public static func formatThrust(_ thrustG: Double, unit: ThrustUnit, includeUnit: Bool = true) -> String {
        let val = convertThrustFromGrams(thrustG, unit: unit)
        let formatted = val.isFinite ? formatFixed(val, decimals: unit.decimals) : "0"
        return includeUnit ? "\(formatted) \(unit.symbol)" : formatted
    }

    public static func formatTime(_ elapsedS: Double, unit: TimeUnit, includeUnit: Bool = true) -> String {
        let val = convertTime(elapsedS, unit: unit)
        let formatted = val.isFinite ? formatFixed(val, decimals: unit.decimals) : "0"
        return includeUnit ? "\(formatted) \(unit.symbol)" : formatted
    }

    public static func formatImpulse(_ impulseNs: Double, unit: ThrustUnit) -> String {
        if unit == .lbf || unit == .ozf {
            return "\(formatFixed(impulseNs / lbfInN, decimals: 2)) lbf·s"
        }
        return "\(formatFixed(impulseNs, decimals: 2)) N·s"
    }

    public static func computeRunStats(_ samples: [ThrustSample]) -> ComputedRunStats {
        let n = samples.count
        guard n > 0 else {
            return ComputedRunStats()
        }

        var peakThrustG = samples[0].thrustG
        var peakElapsedS = samples[0].elapsedS
        var minThrustG = samples[0].thrustG
        var sumG = samples[0].thrustG
        var impulseNs = 0.0

        for i in 1..<n {
            let prev = samples[i - 1]
            let curr = samples[i]
            sumG += curr.thrustG
            if curr.thrustG > peakThrustG {
                peakThrustG = curr.thrustG
                peakElapsedS = curr.elapsedS
            }
            if curr.thrustG < minThrustG {
                minThrustG = curr.thrustG
            }
            let dt = max(0.0, curr.elapsedS - prev.elapsedS)
            let fPrevN = prev.thrustG * gfToN
            let fCurrN = curr.thrustG * gfToN
            impulseNs += 0.5 * (fPrevN + fCurrN) * dt
        }

        let durationS = max(0.0, samples[n - 1].elapsedS - samples[0].elapsedS)
        let windowSize = min(25, n)
        let tailStart = n - windowSize
        var tailMean = 0.0
        for i in tailStart..<n {
            tailMean += samples[i].thrustG
        }
        tailMean /= Double(windowSize)

        var variance = 0.0
        for i in tailStart..<n {
            let d = samples[i].thrustG - tailMean
            variance += d * d
        }
        let stabilityRippleG = sqrt(variance / Double(windowSize))

        return ComputedRunStats(
            sampleCount: n,
            durationS: durationS,
            peakThrustG: peakThrustG,
            peakElapsedS: peakElapsedS,
            minThrustG: minThrustG,
            avgThrustG: sumG / Double(n),
            totalImpulseNs: impulseNs,
            stabilityRippleG: stabilityRippleG
        )
    }

    /// Generates familiar human-readable axis tick values (1, 2, 2.5, 5 × 10^k).
    public static func computeNiceTicks(min: Double, max: Double, targetCount: Int = 6) -> [Double] {
        guard min.isFinite, max.isFinite else {
            return [0]
        }
        if min == max {
            return [min]
        }
        let lo = Swift.min(min, max)
        let hi = Swift.max(min, max)
        let span = hi - lo
        let rawStep = span / Double(Swift.max(2, targetCount - 1))
        let mag = pow(10.0, floor(log10(rawStep)))
        let residual = rawStep / mag

        let niceFactor: Double
        if residual > 5.0 {
            niceFactor = 10.0
        } else if residual > 2.5 {
            niceFactor = 5.0
        } else if residual > 2.0 {
            niceFactor = 2.5
        } else if residual > 1.0 {
            niceFactor = 2.0
        } else {
            niceFactor = 1.0
        }

        let step = niceFactor * mag
        let start = ceil(lo / step - 1e-9) * step
        var ticks: [Double] = []
        var val = start
        while val <= hi + step * 1e-6 {
            let rounded: Double
            if abs(val) < step * 1e-9 {
                rounded = 0.0
            } else {
                let s = String(format: "%.10g", locale: posixLocale, val)
                rounded = Double(s) ?? val
            }
            ticks.append(rounded)
            val += step
        }
        return ticks
    }
}
