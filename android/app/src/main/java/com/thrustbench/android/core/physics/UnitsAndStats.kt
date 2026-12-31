package com.thrustbench.android.core.physics

import com.thrustbench.android.core.model.ComputedRunStats
import com.thrustbench.android.core.model.ThrustSample
import com.thrustbench.android.core.model.ThrustUnit
import com.thrustbench.android.core.model.TimeUnit
import java.math.BigDecimal
import java.math.MathContext
import java.util.Locale
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.log10
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.sqrt

object UnitsAndStats {
    /** Standard gravitational acceleration in m/s² (exact SI definition). */
    const val G0 = 9.80665

    /** 1 gram-force in Newtons. */
    const val GF_TO_N = 0.00980665

    /** 1 pound-force in grams-force (exact avoirdupois pound). */
    const val LBF_IN_GF = 453.59237

    /** 1 ounce-force in grams-force (1/16 lbf). */
    const val OZF_IN_GF = 28.349523125

    /** 1 pound-force in Newtons. */
    const val LBF_IN_N = LBF_IN_GF * GF_TO_N

    fun convertTime(elapsedS: Double, unit: TimeUnit): Double =
        when (unit) {
            TimeUnit.MILLISECONDS -> elapsedS * 1000.0
            TimeUnit.SECONDS -> elapsedS
        }

    fun timeToSeconds(value: Double, unit: TimeUnit): Double =
        when (unit) {
            TimeUnit.MILLISECONDS -> value / 1000.0
            TimeUnit.SECONDS -> value
        }

    fun convertThrustFromGrams(thrustG: Double, unit: ThrustUnit): Double =
        when (unit) {
            ThrustUnit.NEWTONS -> thrustG * GF_TO_N
            ThrustUnit.KGF -> thrustG / 1000.0
            ThrustUnit.GF -> thrustG
            ThrustUnit.LBF -> thrustG / LBF_IN_GF
            ThrustUnit.OZF -> thrustG / OZF_IN_GF
            ThrustUnit.MILLINEWTONS -> thrustG * G0
        }

    fun thrustToGrams(value: Double, unit: ThrustUnit): Double =
        when (unit) {
            ThrustUnit.NEWTONS -> value / GF_TO_N
            ThrustUnit.KGF -> value * 1000.0
            ThrustUnit.GF -> value
            ThrustUnit.LBF -> value * LBF_IN_GF
            ThrustUnit.OZF -> value * OZF_IN_GF
            ThrustUnit.MILLINEWTONS -> value / G0
        }

    fun formatThrust(thrustG: Double, unit: ThrustUnit, includeUnit: Boolean = true): String {
        val converted = convertThrustFromGrams(thrustG, unit)
        val formatted = if (converted.isFinite()) {
            String.format(Locale.US, "%.${unit.decimals}f", converted)
        } else {
            "0"
        }
        return if (includeUnit) "$formatted ${unit.symbol}" else formatted
    }

    fun formatTime(elapsedS: Double, unit: TimeUnit, includeUnit: Boolean = true): String {
        val converted = convertTime(elapsedS, unit)
        val formatted = if (converted.isFinite()) {
            String.format(Locale.US, "%.${unit.decimals}f", converted)
        } else {
            "0"
        }
        return if (includeUnit) "$formatted ${unit.symbol}" else formatted
    }

    fun formatImpulse(impulseNs: Double, unit: ThrustUnit): String {
        val safeNs = if (impulseNs.isFinite()) impulseNs else 0.0
        return if (unit == ThrustUnit.LBF || unit == ThrustUnit.OZF) {
            String.format(Locale.US, "%.2f lbf·s", safeNs / LBF_IN_N)
        } else {
            String.format(Locale.US, "%.2f N·s", safeNs)
        }
    }

    fun computeRunStats(samples: List<ThrustSample>): ComputedRunStats {
        val n = samples.size
        if (n == 0) {
            return ComputedRunStats(
                sampleCount = 0,
                durationS = 0.0,
                peakThrustG = 0.0,
                peakElapsedS = 0.0,
                minThrustG = 0.0,
                avgThrustG = 0.0,
                totalImpulseNs = 0.0,
                stabilityRippleG = 0.0,
            )
        }

        var peakThrustG = samples[0].thrustG
        var peakElapsedS = samples[0].elapsedS
        var minThrustG = samples[0].thrustG
        var sumG = samples[0].thrustG
        var impulseNs = 0.0

        for (i in 1 until n) {
            val prev = samples[i - 1]
            val curr = samples[i]
            sumG += curr.thrustG
            if (curr.thrustG > peakThrustG) {
                peakThrustG = curr.thrustG
                peakElapsedS = curr.elapsedS
            }
            if (curr.thrustG < minThrustG) {
                minThrustG = curr.thrustG
            }
            val dt = max(0.0, curr.elapsedS - prev.elapsedS)
            val fPrevN = prev.thrustG * GF_TO_N
            val fCurrN = curr.thrustG * GF_TO_N
            impulseNs += 0.5 * (fPrevN + fCurrN) * dt
        }

        val durationS = max(0.0, samples[n - 1].elapsedS - samples[0].elapsedS)
        val windowSize = min(25, n)
        val tailStart = n - windowSize
        var tailMean = 0.0
        for (i in tailStart until n) {
            tailMean += samples[i].thrustG
        }
        tailMean /= windowSize
        var variance = 0.0
        for (i in tailStart until n) {
            val d = samples[i].thrustG - tailMean
            variance += d * d
        }
        val stabilityRippleG = sqrt(variance / windowSize)

        return ComputedRunStats(
            sampleCount = n,
            durationS = durationS,
            peakThrustG = peakThrustG,
            peakElapsedS = peakElapsedS,
            minThrustG = minThrustG,
            avgThrustG = sumG / n,
            totalImpulseNs = impulseNs,
            stabilityRippleG = stabilityRippleG,
        )
    }

    /**
     * Generates familiar human-readable axis tick values (1, 2, 2.5, 5 × 10^k).
     */
    fun computeNiceTicks(min: Double, max: Double, targetCount: Int = 6): List<Double> {
        if (!min.isFinite() || !max.isFinite()) {
            return listOf(0.0)
        }
        if (min == max) {
            return listOf(min)
        }
        val lo = min(min, max)
        val hi = max(min, max)
        val span = hi - lo
        val rawStep = span / max(2, targetCount - 1)
        val mag = 10.0.pow(floor(log10(rawStep)))
        val residual = rawStep / mag

        val niceFactor = when {
            residual > 5.0 -> 10.0
            residual > 2.5 -> 5.0
            residual > 2.0 -> 2.5
            residual > 1.0 -> 2.0
            else -> 1.0
        }

        val step = niceFactor * mag
        val start = ceil(lo / step - 1e-9) * step
        val ticks = mutableListOf<Double>()
        var v = start
        while (v <= hi + step * 1e-6) {
            val rounded = if (abs(v) < step * 1e-9) {
                0.0
            } else {
                BigDecimal(v).round(MathContext(10)).toDouble()
            }
            ticks.add(rounded)
            v += step
        }
        return ticks
    }
}
