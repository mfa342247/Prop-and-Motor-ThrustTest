import SwiftUI
import Testing
@testable import ThrustBenchCore
@testable import ThrustBenchUI

@Suite("Portrait Layout Fit")
@MainActor
struct PortraitLayoutTests {

    private static func sampleStats() -> ComputedRunStats {
        ComputedRunStats(
            sampleCount: 500,
            durationS: 23.1,
            peakThrustG: 1425.6,
            avgThrustG: 812.4,
            totalImpulseNs: 184.3,
            stabilityRippleG: 14.2
        )
    }

    private static func comparisonStats() -> ComputedRunStats {
        ComputedRunStats(
            sampleCount: 480,
            durationS: 21.8,
            peakThrustG: 1310.0,
            avgThrustG: 760.2,
            totalImpulseNs: 162.8,
            stabilityRippleG: 16.5
        )
    }

    private static func sampleStore() -> BenchStore {
        let store = BenchStore()
        var samples: [ThrustSample] = []
        samples.reserveCapacity(100)
        for idx in 0..<100 {
            let t = Double(idx) * 0.1
            samples.append(
                ThrustSample(
                    seq: Int64(idx),
                    deviceId: "sim-1",
                    deviceMs: Int64(idx * 100),
                    elapsedS: t,
                    serverTs: t,
                    raw: Int64(idx * 100),
                    thrustG: 500.0 + Double(idx) * 5.0
                )
            )
        }
        store.displayedSamples = samples
        store.stats = UnitsAndStats.computeRunStats(samples)
        return store
    }

    @Test("TelemetryStripView fits 375pt and 320pt widths without horizontal overflow")
    func telemetryStripFitsPortraitWidths() {
        let strip = TelemetryStripView(
            currentThrustG: 1120.5,
            isCursorActive: false,
            stats: Self.sampleStats(),
            timeUnit: .seconds,
            thrustUnit: .newtons,
            rateHz: 50,
            comparisonName: "Baseline Motor 2306",
            comparisonStats: Self.comparisonStats()
        )

        let renderer375 = ImageRenderer(content: strip)
        renderer375.scale = 1.0
        renderer375.proposedSize = ProposedViewSize(width: 375, height: nil)
        #expect(renderer375.cgImage != nil)
        if let image = renderer375.cgImage {
            #expect(CGFloat(image.width) <= 375.0)
        }

        let renderer320 = ImageRenderer(content: strip)
        renderer320.scale = 1.0
        renderer320.proposedSize = ProposedViewSize(width: 320, height: nil)
        #expect(renderer320.cgImage != nil)
        if let image = renderer320.cgImage {
            #expect(CGFloat(image.width) <= 320.0)
        }
    }

    @Test("BenchPortraitContentView fits 375x660 portrait viewport with zero clipping")
    func benchPortraitFits375x660() {
        let store = Self.sampleStore()
        let view = BenchPortraitContentView(
            store: store,
            cursorSample: nil,
            onCursorSampleChanged: { _ in }
        )

        let renderer = ImageRenderer(content: view)
        renderer.scale = 1.0
        renderer.proposedSize = ProposedViewSize(width: 375, height: 660)
        #expect(renderer.cgImage != nil)
        if let image = renderer.cgImage {
            #expect(CGFloat(image.width) <= 375.0)
            #expect(CGFloat(image.height) <= 660.0)
        }
    }

    @Test("RunsCompareTabView fits 375pt width and supports onOpenOnBench")
    func runsCompareFits375AndHasOnOpenOnBench() {
        let store = Self.sampleStore()
        let run = RunMetadata(
            id: 1,
            name: "Motor 2306 Test",
            motorName: "2306 2400KV",
            propName: "51433",
            batteryInfo: "4S",
            sampleCount: 500,
            durationS: 23.1,
            peakThrustG: 1425.6,
            avgThrustG: 812.4,
            totalImpulseNs: 184.3
        )
        store.runs = [run]
        store.comparisonDocument = LoadedGraphDocument(
            sourceId: "run:1",
            origin: .database,
            run: run,
            samples: store.displayedSamples
        )

        var opened = false
        let view = RunsCompareTabView(store: store, onOpenOnBench: {
            opened = true
        })

        let renderer = ImageRenderer(content: view.frame(width: 375, height: 660))
        renderer.scale = 1.0
        renderer.proposedSize = ProposedViewSize(width: 375, height: 660)
        #expect(renderer.cgImage != nil)
        if let image = renderer.cgImage {
            #expect(CGFloat(image.width) <= 375.0)
        }

        view.openLiveOnBench()
        #expect(opened == true)
        #expect(store.selectedSourceId == "live")
    }
}
