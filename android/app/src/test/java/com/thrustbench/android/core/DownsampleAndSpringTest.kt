package com.thrustbench.android.core

import com.thrustbench.android.core.model.ThrustSample
import com.thrustbench.android.core.motion.SpringPhysics
import com.thrustbench.android.core.motion.SpringState
import com.thrustbench.android.core.physics.Downsample
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class DownsampleAndSpringTest {

    private fun sample(seq: Int, thrustG: Double) = ThrustSample(
        seq = seq.toLong(),
        deviceId = "sim",
        deviceMs = seq * 20L,
        elapsedS = seq * 0.02,
        serverTs = seq * 0.02,
        raw = 0L,
        thrustG = thrustG,
    )

    @Test
    fun `downsampleSamples returns copy when within maxPoints`() {
        val input = (0 until 10).map { sample(it, it * 10.0) }
        val result = Downsample.downsampleSamples(input, 20)
        assertEquals(input, result)
    }

    @Test
    fun `downsampleSamples preserves global min, max, endpoints, and chronological order`() {
        val input = (0 until 500).map { i ->
            val v = when (i) {
                123 -> 2500.0 // sharp transient peak
                345 -> -50.0  // sharp transient trough
                else -> 500.0 + (i % 7) * 5.0
            }
            sample(i, v)
        }

        val reduced = Downsample.downsampleSamples(input, 40)
        assertTrue(reduced.size <= 42) // 2 endpoints + 19*2 bucket points + at most 2 global extremes
        assertEquals(0L, reduced.first().seq)
        assertEquals(499L, reduced.last().seq)
        assertTrue(reduced.any { it.seq == 123L && it.thrustG == 2500.0 })
        assertTrue(reduced.any { it.seq == 345L && it.thrustG == -50.0 })

        for (i in 1 until reduced.size) {
            assertTrue("Chronological order violated at $i", reduced[i].seq > reduced[i - 1].seq)
        }
    }

    @Test
    fun `downsampleSamples handles small maxPoints 1 2 3`() {
        val input = listOf(sample(0, 10.0), sample(1, 500.0), sample(2, 5.0), sample(3, 50.0))
        assertEquals(listOf(sample(1, 500.0)), Downsample.downsampleSamples(input, 1))
        assertEquals(2, Downsample.downsampleSamples(input, 2).size)
        assertEquals(3, Downsample.downsampleSamples(input, 3).size)
    }

    @Test
    fun `stepSpring converges toward target and preserves velocity`() {
        var state = SpringState(value = 0.0, velocity = 0.0)
        repeat(120) {
            state = SpringPhysics.stepSpring(state, target = 100.0, dt = 1.0 / 60.0)
        }
        assertEquals(100.0, state.value, 1e-3)
        assertEquals(0.0, state.velocity, 1e-3)
    }

    @Test
    fun `projectMomentum and rubberband behave as expected`() {
        val projected = SpringPhysics.projectMomentum(1000.0, 0.998)
        assertEquals(499.0, projected, 1e-6)

        assertEquals(0.0, SpringPhysics.rubberband(50.0, 0.0), 1e-9)
        val damped = SpringPhysics.rubberband(100.0, 200.0)
        assertTrue(damped > 0.0 && damped < 100.0)
        val negDamped = SpringPhysics.rubberband(-100.0, 200.0)
        assertEquals(-damped, negDamped, 1e-9)
    }
}
