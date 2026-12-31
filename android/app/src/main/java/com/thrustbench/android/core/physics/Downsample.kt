package com.thrustbench.android.core.physics

import com.thrustbench.android.core.model.ThrustSample

/**
 * Peak-preserving min-max bucket downsampling keeping chronological order.
 * Mirrors desktop `downsampleSamples` so short 80 Hz thrust transients are never lost.
 */
object Downsample {
    fun downsampleSamples(samples: List<ThrustSample>, maxPoints: Int): List<ThrustSample> {
        require(maxPoints >= 1) { "maxPoints must be >= 1" }
        val n = samples.size
        if (n <= maxPoints) {
            return samples.toList()
        }

        var globalMinIdx = 0
        var globalMaxIdx = 0
        var globalMinVal = samples[0].thrustG
        var globalMaxVal = samples[0].thrustG

        for (i in 1 until n) {
            val v = samples[i].thrustG
            if (v < globalMinVal) {
                globalMinVal = v
                globalMinIdx = i
            }
            if (v > globalMaxVal) {
                globalMaxVal = v
                globalMaxIdx = i
            }
        }

        if (maxPoints == 1) {
            return listOf(samples[globalMaxIdx])
        }
        if (maxPoints == 2) {
            val second = if (globalMaxIdx == 0) n - 1 else 0
            return listOf(globalMaxIdx, second).sorted().map { samples[it] }
        }
        if (maxPoints == 3) {
            val set = linkedSetOf(0, n - 1, globalMaxIdx)
            if (set.size < 3) set.add(globalMinIdx)
            return set.sorted().map { samples[it] }
        }

        val selected = linkedSetOf(0, n - 1)
        val interiorCount = n - 2
        val bucketCount = (maxPoints - 2) / 2

        for (b in 0 until bucketCount) {
            val start = 1 + (b * interiorCount) / bucketCount
            val end = 1 + ((b + 1) * interiorCount) / bucketCount
            if (start >= end) continue
            var minIdx = start
            var maxIdx = start
            var minVal = samples[start].thrustG
            var maxVal = samples[start].thrustG
            for (i in (start + 1) until end) {
                val v = samples[i].thrustG
                if (v < minVal) {
                    minVal = v
                    minIdx = i
                }
                if (v > maxVal) {
                    maxVal = v
                    maxIdx = i
                }
            }
            selected.add(minIdx)
            selected.add(maxIdx)
        }

        selected.add(globalMinIdx)
        selected.add(globalMaxIdx)

        return selected.sorted().map { samples[it] }
    }
}
