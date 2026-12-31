import Foundation

public enum Downsample {
    /// Peak-preserving min-max bucket downsampling keeping chronological order.
    public static func downsampleSamples(_ samples: [ThrustSample], maxPoints: Int) -> [ThrustSample] {
        guard maxPoints >= 1 else {
            return []
        }
        let n = samples.count
        if n <= maxPoints {
            return samples
        }

        var globalMinIdx = 0
        var globalMaxIdx = 0
        var globalMinVal = samples[0].thrustG
        var globalMaxVal = samples[0].thrustG

        for i in 1..<n {
            let v = samples[i].thrustG
            if v < globalMinVal {
                globalMinVal = v
                globalMinIdx = i
            }
            if v > globalMaxVal {
                globalMaxVal = v
                globalMaxIdx = i
            }
        }

        if maxPoints == 1 {
            return [samples[globalMaxIdx]]
        }
        if maxPoints == 2 {
            let second = globalMaxIdx == 0 ? n - 1 : 0
            return [globalMaxIdx, second].sorted().map { samples[$0] }
        }
        if maxPoints == 3 {
            var set: Set<Int> = [0, n - 1, globalMaxIdx]
            if set.count < 3 {
                set.insert(globalMinIdx)
            }
            return set.sorted().map { samples[$0] }
        }

        var selected: Set<Int> = [0, n - 1]
        let interiorCount = n - 2
        let bucketCount = (maxPoints - 2) / 2

        for b in 0..<bucketCount {
            let start = 1 + (b * interiorCount) / bucketCount
            let end = 1 + ((b + 1) * interiorCount) / bucketCount
            if start >= end {
                continue
            }
            var minIdx = start
            var maxIdx = start
            var minVal = samples[start].thrustG
            var maxVal = samples[start].thrustG
            for i in (start + 1)..<end {
                let v = samples[i].thrustG
                if v < minVal {
                    minVal = v
                    minIdx = i
                }
                if v > maxVal {
                    maxVal = v
                    maxIdx = i
                }
            }
            selected.insert(minIdx)
            selected.insert(maxIdx)
        }

        selected.insert(globalMinIdx)
        selected.insert(globalMaxIdx)

        return selected.sorted().map { samples[$0] }
    }
}
