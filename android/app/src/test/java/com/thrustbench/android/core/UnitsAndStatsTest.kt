package com.thrustbench.android.core

import com.thrustbench.android.core.model.ThrustSample
import com.thrustbench.android.core.model.ThrustUnit
import com.thrustbench.android.core.model.TimeUnit
import com.thrustbench.android.core.physics.UnitsAndStats
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class UnitsAndStatsTest {

    private fun sample(seq: Long, elapsedS: Double, thrustG: Double) = ThrustSample(
        seq = seq,
        deviceId = "test-dev",
        deviceMs = (elapsedS * 1000.0).toLong(),
        elapsedS = elapsedS,
        serverTs = elapsedS,
        raw = 0L,
        thrustG = thrustG,
    )

    @Test
    fun `time unit conversions round-trip accurately`() {
        assertEquals(2.5, UnitsAndStats.convertTime(2.5, TimeUnit.SECONDS), 1e-9)
        assertEquals(2500.0, UnitsAndStats.convertTime(2.5, TimeUnit.MILLISECONDS), 1e-9)
        assertEquals(2.5, UnitsAndStats.timeToSeconds(2500.0, TimeUnit.MILLISECONDS), 1e-9)
        assertEquals(2.5, UnitsAndStats.timeToSeconds(2.5, TimeUnit.SECONDS), 1e-9)
    }

    @Test
    fun `thrust unit conversions round-trip across all six units`() {
        val grams = 1234.5
        for (unit in ThrustUnit.entries) {
            val converted = UnitsAndStats.convertThrustFromGrams(grams, unit)
            val roundTrip = UnitsAndStats.thrustToGrams(converted, unit)
            assertEquals("Round-trip failed for $unit", grams, roundTrip, 1e-6)
        }
        assertEquals(1.0 * UnitsAndStats.G0, UnitsAndStats.convertThrustFromGrams(1000.0, ThrustUnit.NEWTONS), 1e-6)
        assertEquals(1.0, UnitsAndStats.convertThrustFromGrams(1000.0, ThrustUnit.KGF), 1e-9)
        assertEquals(1.0, UnitsAndStats.convertThrustFromGrams(UnitsAndStats.LBF_IN_GF, ThrustUnit.LBF), 1e-9)
        assertEquals(16.0, UnitsAndStats.convertThrustFromGrams(UnitsAndStats.LBF_IN_GF, ThrustUnit.OZF), 1e-9)
        assertEquals(9806.65, UnitsAndStats.convertThrustFromGrams(1000.0, ThrustUnit.MILLINEWTONS), 1e-6)
    }

    @Test
    fun `formatting uses US decimal dots and expected units`() {
        assertEquals("9.81 N", UnitsAndStats.formatThrust(1000.0, ThrustUnit.NEWTONS))
        assertEquals("9.81", UnitsAndStats.formatThrust(1000.0, ThrustUnit.NEWTONS, includeUnit = false))
        assertEquals("1.000 kgf", UnitsAndStats.formatThrust(1000.0, ThrustUnit.KGF))
        assertEquals("250.0 gf", UnitsAndStats.formatThrust(250.0, ThrustUnit.GF))
        assertEquals("1.50 s", UnitsAndStats.formatTime(1.5, TimeUnit.SECONDS))
        assertEquals("1500 ms", UnitsAndStats.formatTime(1.5, TimeUnit.MILLISECONDS))
        assertEquals("10.00 N·s", UnitsAndStats.formatImpulse(10.0, ThrustUnit.NEWTONS))
        assertEquals("1.00 lbf·s", UnitsAndStats.formatImpulse(UnitsAndStats.LBF_IN_N, ThrustUnit.LBF))
        assertEquals("1.00 lbf·s", UnitsAndStats.formatImpulse(UnitsAndStats.LBF_IN_N, ThrustUnit.OZF))
    }

    @Test
    fun `computeRunStats handles empty list`() {
        val stats = UnitsAndStats.computeRunStats(emptyList())
        assertEquals(0, stats.sampleCount)
        assertEquals(0.0, stats.durationS, 1e-9)
        assertEquals(0.0, stats.peakThrustG, 1e-9)
        assertEquals(0.0, stats.totalImpulseNs, 1e-9)
        assertEquals(0.0, stats.stabilityRippleG, 1e-9)
    }

    @Test
    fun `computeRunStats integrates trapezoidal impulse and computes tail RMS ripple`() {
        // Linear ramp from 0 gf at t=0s to 1000 gf at t=2s (avg 500 gf = 4.903325 N, impulse = 9.80665 N*s)
        val samples = listOf(
            sample(0, 0.0, 0.0),
            sample(1, 1.0, 500.0),
            sample(2, 2.0, 1000.0),
        )
        val stats = UnitsAndStats.computeRunStats(samples)
        assertEquals(3, stats.sampleCount)
        assertEquals(2.0, stats.durationS, 1e-9)
        assertEquals(1000.0, stats.peakThrustG, 1e-9)
        assertEquals(2.0, stats.peakElapsedS, 1e-9)
        assertEquals(0.0, stats.minThrustG, 1e-9)
        assertEquals(500.0, stats.avgThrustG, 1e-9)
        assertEquals(UnitsAndStats.G0, stats.totalImpulseNs, 1e-6)

        // Tail RMS of 30 samples where last 25 alternate +/-10 gf around 500 gf -> RMS = 10.0 gf
        val rippleSamples = (0 until 30).map { i ->
            val thrust = if (i < 5) 0.0 else 500.0 + if (i % 2 == 0) 10.0 else -10.0
            sample(i.toLong(), i * 0.02, thrust)
        }
        val rippleStats = UnitsAndStats.computeRunStats(rippleSamples)
        // Last 25 samples: indices 5..29 -> 13 odd (-10), 12 even (+10)
        // Mean = 500 - 10/25 = 499.6, variance = (12*(10.4)^2 + 13*(-9.6)^2)/25 = 99.84
        assertEquals(kotlin.math.sqrt(99.84), rippleStats.stabilityRippleG, 1e-6)
    }

    @Test
    fun `computeNiceTicks produces clean 1-2-2_5-5 ticks`() {
        val ticks = UnitsAndStats.computeNiceTicks(0.0, 10.0, 6)
        assertTrue(ticks.isNotEmpty())
        assertEquals(0.0, ticks.first(), 1e-9)
        assertEquals(10.0, ticks.last(), 1e-9)
        assertEquals(listOf(0.0, 2.0, 4.0, 6.0, 8.0, 10.0), ticks)

        assertEquals(listOf(5.0), UnitsAndStats.computeNiceTicks(5.0, 5.0))
        assertEquals(listOf(0.0), UnitsAndStats.computeNiceTicks(Double.NaN, 5.0))
    }
}
