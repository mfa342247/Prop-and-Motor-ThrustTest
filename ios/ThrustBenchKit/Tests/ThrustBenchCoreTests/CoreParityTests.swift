import Foundation
import Testing
@testable import ThrustBenchCore

@Suite("ThrustBenchCore Parity Tests")
struct CoreParityTests {

    private func makeSample(
        seq: Int64,
        elapsedS: Double,
        thrustG: Double,
        deviceId: String = "bench-1"
    ) -> ThrustSample {
        ThrustSample(
            seq: seq,
            deviceId: deviceId,
            deviceMs: Int64((elapsedS * 1000.0).rounded()),
            elapsedS: elapsedS,
            serverTs: 1_700_000_000.0 + elapsedS,
            raw: Int64((thrustG * 100.0).rounded()),
            thrustG: thrustG,
            rateHz: 80.0,
            tared: true
        )
    }

    private func makeTestDocument() -> LoadedGraphDocument {
        let samples = [
            makeSample(seq: 0, elapsedS: 0.0, thrustG: 0.0),
            makeSample(seq: 1, elapsedS: 0.5, thrustG: 500.0),
            makeSample(seq: 2, elapsedS: 1.0, thrustG: 1000.0),
            makeSample(seq: 3, elapsedS: 1.5, thrustG: 1000.0),
            makeSample(seq: 4, elapsedS: 2.0, thrustG: 0.0),
        ]
        let run = RunMetadata(
            name: "Bench Test, Run 1",
            motorName: "T-Motor F60",
            propName: "5x4.3x3",
            batteryInfo: "6S 1300mAh",
            notes: "Nominal pull"
        )
        return LoadedGraphDocument(
            sourceId: "test:1",
            origin: .file,
            fileName: "test.thrust.json",
            format: GraphFormats.thrustJsonSchema,
            run: run,
            samples: samples
        )
    }

    // MARK: - UnitsAndStats

    @Test("Unit conversions and POSIX formatting")
    func unitConversionsAndFormatting() {
        #expect(abs(UnitsAndStats.g0 - 9.80665) < 1e-12)
        #expect(abs(UnitsAndStats.gfToN - 0.00980665) < 1e-12)
        #expect(abs(UnitsAndStats.convertTime(1.25, unit: .milliseconds) - 1250.0) < 1e-9)
        #expect(abs(UnitsAndStats.timeToSeconds(1250.0, unit: .milliseconds) - 1.25) < 1e-9)

        for unit in ThrustUnit.allCases {
            let converted = UnitsAndStats.convertThrustFromGrams(1000.0, unit: unit)
            let roundTripped = UnitsAndStats.thrustToGrams(converted, unit: unit)
            #expect(abs(roundTripped - 1000.0) < 1e-9)
        }

        #expect(UnitsAndStats.formatThrust(1000.0, unit: .newtons) == "9.81 N")
        #expect(UnitsAndStats.formatThrust(1000.0, unit: .kgf, includeUnit: false) == "1.000")
        #expect(UnitsAndStats.formatTime(1.5, unit: .seconds) == "1.50 s")
        #expect(UnitsAndStats.formatTime(1.5, unit: .milliseconds) == "1500 ms")
        #expect(UnitsAndStats.formatImpulse(12.346, unit: .newtons) == "12.35 N·s")
        #expect(UnitsAndStats.formatImpulse(UnitsAndStats.lbfInN * 2.0, unit: .lbf) == "2.00 lbf·s")
    }

    @Test("Run stats trapezoidal impulse and 25-sample tail ripple")
    func runStatsComputation() {
        let empty = UnitsAndStats.computeRunStats([])
        #expect(empty.sampleCount == 0)
        #expect(empty.totalImpulseNs == 0.0)

        // 30 samples: first 5 at 0 g, last 25 alternating 990 g and 1010 g? Let's test exact RMS on 25 samples.
        var samples: [ThrustSample] = []
        for i in 0..<30 {
            let thrust: Double
            if i < 5 {
                thrust = 100.0
            } else {
                thrust = (i % 2 == 0) ? 1010.0 : 990.0
            }
            samples.append(makeSample(seq: Int64(i), elapsedS: Double(i) * 0.1, thrustG: thrust))
        }
        let stats = UnitsAndStats.computeRunStats(samples)
        #expect(stats.sampleCount == 30)
        #expect(abs(stats.durationS - 2.9) < 1e-9)
        #expect(stats.peakThrustG == 1010.0)
        #expect(stats.minThrustG == 100.0)
        #expect(stats.totalImpulseNs > 0.0)

        // Tail 25 samples: 12 at 990 and 13 at 1010 -> mean = 1000.4, variance = (12*10.4^2 + 13*9.6^2)/25 = 99.84
        let expectedRipple = sqrt((12.0 * 10.4 * 10.4 + 13.0 * 9.6 * 9.6) / 25.0)
        #expect(abs(stats.stabilityRippleG - expectedRipple) < 1e-9)
    }

    @Test("Nice ticks generation")
    func niceTicks() {
        let ticks = UnitsAndStats.computeNiceTicks(min: 0.0, max: 10.0, targetCount: 6)
        #expect(ticks.first == 0.0)
        #expect(ticks.last == 10.0)
        #expect(ticks == [0.0, 2.0, 4.0, 6.0, 8.0, 10.0])
        #expect(UnitsAndStats.computeNiceTicks(min: 5.0, max: 5.0) == [5.0])
    }

    // MARK: - Downsample

    @Test("Peak-preserving downsampling")
    func downsampling() {
        var samples: [ThrustSample] = []
        for i in 0..<200 {
            var g = sin(Double(i) * 0.1) * 200.0 + 400.0
            if i == 77 { g = 1850.0 }
            if i == 143 { g = -25.0 }
            samples.append(makeSample(seq: Int64(i), elapsedS: Double(i) * 0.01, thrustG: g))
        }

        let passthrough = Downsample.downsampleSamples(samples, maxPoints: 300)
        #expect(passthrough.count == 200)

        let one = Downsample.downsampleSamples(samples, maxPoints: 1)
        #expect(one.count == 1)
        #expect(one[0].thrustG == 1850.0)

        let two = Downsample.downsampleSamples(samples, maxPoints: 2)
        #expect(two.count == 2)

        let three = Downsample.downsampleSamples(samples, maxPoints: 3)
        #expect(three.count == 3)
        #expect(three.contains { $0.thrustG == 1850.0 })

        let down = Downsample.downsampleSamples(samples, maxPoints: 40)
        #expect(down.first?.seq == 0)
        #expect(down.last?.seq == 199)
        #expect(down.contains { $0.thrustG == 1850.0 })
        #expect(down.contains { $0.thrustG == -25.0 })

        // Chronological order preserved
        for i in 1..<down.count {
            #expect(down[i].elapsedS >= down[i - 1].elapsedS)
        }
    }

    // MARK: - SpringPhysics

    @Test("Spring simulation, momentum projection, and rubberband")
    func springPhysics() {
        var state = SpringState(value: 0.0, velocity: 0.0)
        for _ in 0..<240 {
            state = SpringPhysics.stepSpring(state: state, target: 100.0, dt: 1.0 / 60.0)
        }
        #expect(state.value == 100.0)
        #expect(state.velocity == 0.0)

        let proj = SpringPhysics.projectMomentum(initialVelocityPerSec: 1000.0)
        #expect(abs(proj - 499.0) < 1e-6)

        let rb = SpringPhysics.rubberband(overshoot: 50.0, dimension: 200.0)
        #expect(rb > 0.0 && rb < 50.0)
        #expect(SpringPhysics.rubberband(overshoot: 50.0, dimension: 0.0) == 0.0)
    }

    // MARK: - GraphFormats

    @Test("Thrust JSON round-trip")
    func thrustJsonRoundTrip() throws {
        let doc = makeTestDocument()
        let json = try GraphFormats.exportThrustJson(doc: doc, timeUnit: .seconds, thrustUnit: .newtons)
        #expect(json.contains(GraphFormats.thrustJsonSchema))

        let parsed = try GraphFormats.parseAnyGraphFile(fileName: "motor_pull.thrust.json", content: json)
        #expect(parsed.samples.count == doc.samples.count)
        #expect(parsed.run.name == doc.run.name)
        #expect(parsed.run.motorName == doc.run.motorName)
        #expect(abs(parsed.samples[2].thrustG - 1000.0) < 1e-6)
    }

    @Test("CSV export and parse round-trip")
    func csvRoundTrip() throws {
        let doc = makeTestDocument()
        let csv = GraphFormats.exportCsv(doc: doc)
        #expect(csv.contains("# format: \(GraphFormats.thrustCsvFormat)"))

        let parsed = try GraphFormats.parseAnyGraphFile(fileName: "motor_pull.csv", content: csv)
        #expect(parsed.samples.count == doc.samples.count)
        #expect(parsed.run.name == doc.run.name)
        #expect(parsed.run.propName == doc.run.propName)
        #expect(abs(parsed.samples[2].thrustG - 1000.0) < 1e-3)
    }

    @Test("RASP .eng export and parse round-trip")
    func raspEngRoundTrip() throws {
        let doc = makeTestDocument()
        let eng = GraphFormats.exportRaspEng(doc: doc)
        #expect(eng.contains("T-Motor_F60"))

        let parsed = try GraphFormats.parseAnyGraphFile(fileName: "curve.eng", content: eng)
        #expect(parsed.samples.count == doc.samples.count)
        #expect(parsed.run.motorName == "T-Motor F60")
        #expect(abs(parsed.samples[2].thrustG - 1000.0) < 0.2)
    }

    @Test("SVG chart export")
    func svgChartExport() {
        let doc = makeTestDocument()
        let svg = GraphFormats.buildChartSvg(
            doc: doc,
            timeUnit: .seconds,
            thrustUnit: .newtons,
            comparisonDoc: doc,
            isDark: true
        )
        #expect(svg.contains("<svg"))
        #expect(svg.contains("Bench Test, Run 1"))
        #expect(svg.contains("Peak 9.81 N"))
        #expect(svg.contains("</svg>"))
    }

    // MARK: - ThrustSQLiteStore

    @Test("SQLite store runs, samples, stats, deletion, and calibration profiles")
    func sqliteStoreLifecycle() throws {
        let store = try ThrustSQLiteStore(path: ":memory:")

        let started = try store.startRun(
            name: "Bench Run A",
            motorName: "2306 1950KV",
            propName: "51466",
            batteryInfo: "6S",
            notes: "Indoor"
        )
        let runId = try #require(started.id)
        #expect(started.status == "recording")

        let samples = [
            makeSample(seq: 0, elapsedS: 0.0, thrustG: 0.0),
            makeSample(seq: 1, elapsedS: 1.0, thrustG: 1000.0),
            makeSample(seq: 2, elapsedS: 2.0, thrustG: 0.0),
        ]
        try store.appendSamples(runId: runId, samples: samples)

        let stopped = try #require(try store.stopRun(runId: runId))
        #expect(stopped.status == "completed")
        #expect(stopped.sampleCount == 3)
        #expect(abs(stopped.peakThrustG - 1000.0) < 1e-6)
        #expect(abs(stopped.totalImpulseNs - (1000.0 * UnitsAndStats.gfToN)) < 1e-6)

        let runs = try store.listRuns()
        #expect(runs.count == 1)
        #expect(runs[0].id == runId)

        let doc = try #require(try store.runDocument(id: runId))
        #expect(doc.origin == .database)
        #expect(doc.samples.count == 3)

        let cal1 = try store.createCalibrationProfile(name: "5kg Cell", offset: 12345, scaleFactor: 420.5, activate: true)
        let cal2 = try store.createCalibrationProfile(name: "20kg Cell", offset: -500, scaleFactor: 105.2, activate: false)
        #expect(cal1.isActive)
        #expect(!cal2.isActive)

        let activated = try #require(try store.activateCalibrationProfile(id: cal2.id))
        #expect(activated.isActive)

        let profiles = try store.listCalibrationProfiles()
        #expect(profiles.count == 2)
        #expect(profiles.first?.id == cal2.id)
        #expect(profiles.first?.isActive == true)

        #expect(try store.deleteRun(id: runId) == true)
        #expect(try store.deleteRun(id: runId) == false)
        #expect(try store.runDocument(id: runId) == nil)
    }
}
