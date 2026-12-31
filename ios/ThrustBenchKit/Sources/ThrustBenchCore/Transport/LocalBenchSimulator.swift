import Foundation

public actor LocalBenchSimulator {
    public typealias SampleHandler = @Sendable (DeviceSampleMsg) async -> Void
    public typealias StatusHandler = @Sendable (SimulatorStatus) async -> Void

    public let deviceId: String
    private let rateHz: Double = 50.0
    private var profile: SimulatorProfile = .stepSweep
    private var peakThrustG: Double = 1400.0
    private var noiseG: Double = 1.5
    private var targetThrottle: Double = 0.0
    private var actualThrottle: Double = 0.0

    private var offset: Int64 = 838860
    private var scaleFactor: Double = 420.5
    private var tared: Bool = true

    private var running: Bool = false
    private var seq: Int64 = 0
    private var startTime: Date = Date()
    private var loopTask: Task<Void, Never>?

    private var onSample: SampleHandler?
    private var onStatusChanged: StatusHandler?

    public init(deviceId: String = "sim-thrust-01") {
        self.deviceId = deviceId
    }

    public func setHandlers(
        onSample: SampleHandler?,
        onStatusChanged: StatusHandler?
    ) {
        self.onSample = onSample
        self.onStatusChanged = onStatusChanged
    }

    public var currentStatus: SimulatorStatus {
        SimulatorStatus(
            running: running,
            profile: profile,
            rateHz: rateHz,
            peakThrustG: peakThrustG,
            noiseG: noiseG,
            targetThrottle: targetThrottle,
            actualThrottle: actualThrottle
        )
    }

    public var currentDeviceState: DeviceState {
        let thrustG = currentThrustGrams(noise: 0.0)
        return DeviceState(
            deviceId: deviceId,
            transport: "simulator",
            connected: running,
            fwVersion: "sim-1.0.0",
            offset: offset,
            scaleFactor: scaleFactor,
            tared: tared,
            hx711Ready: true,
            rssi: nil,
            lastSeenTs: Date().timeIntervalSince1970,
            lastSeq: seq,
            lastRateHz: rateHz,
            lastThrustG: thrustG,
            lastThrustN: thrustG * 0.00980665
        )
    }

    public func start(
        profile: SimulatorProfile = .stepSweep,
        peakThrustG: Double = 1400.0,
        noiseG: Double = 1.5,
        initialThrottle: Double = 0.0
    ) async -> SimulatorStatus {
        loopTask?.cancel()
        self.profile = profile
        self.peakThrustG = max(100.0, peakThrustG)
        self.noiseG = max(0.0, noiseG)
        self.targetThrottle = min(max(initialThrottle, 0.0), 1.0)
        self.actualThrottle = self.targetThrottle
        self.running = true
        self.startTime = Date()

        let task = Task<Void, Never> { [weak self] in
            await self?.runLoop()
        }
        self.loopTask = task

        let snapshot = currentStatus
        await onStatusChanged?(snapshot)
        return snapshot
    }

    public func stop() async -> SimulatorStatus {
        loopTask?.cancel()
        loopTask = nil
        running = false
        targetThrottle = 0.0
        actualThrottle = 0.0
        let snapshot = currentStatus
        await onStatusChanged?(snapshot)
        return snapshot
    }

    public func setThrottle(_ throttle: Double) async -> SimulatorStatus {
        targetThrottle = min(max(throttle, 0.0), 1.0)
        let snapshot = currentStatus
        await onStatusChanged?(snapshot)
        return snapshot
    }

    public func tare() async -> DeviceAckMsg {
        let currentLoadG = currentThrustGrams(noise: 0.0)
        let currentRaw = offset + Int64((currentLoadG * scaleFactor).rounded())
        offset = currentRaw
        tared = true
        return DeviceAckMsg(
            deviceId: deviceId,
            cmd: "tare",
            ok: true,
            offset: offset,
            scaleFactor: scaleFactor,
            message: "Simulator tare completed"
        )
    }

    public func calibrate(knownWeightG: Double) async -> DeviceAckMsg {
        guard knownWeightG.isFinite, knownWeightG > 0 else {
            return DeviceAckMsg(
                deviceId: deviceId,
                cmd: "calibrate",
                ok: false,
                offset: offset,
                scaleFactor: scaleFactor,
                message: "known_weight_g must be > 0"
            )
        }
        let simulatedRawDelta = Int64((knownWeightG * scaleFactor).rounded())
        let meanRaw = offset + max(1, simulatedRawDelta)
        scaleFactor = Double(meanRaw - offset) / knownWeightG
        tared = true
        return DeviceAckMsg(
            deviceId: deviceId,
            cmd: "calibrate",
            ok: true,
            offset: offset,
            scaleFactor: scaleFactor,
            message: "Simulator calibration completed"
        )
    }

    public func applyCalibration(offset: Int64, scaleFactor: Double) {
        guard scaleFactor.isFinite, scaleFactor != 0 else { return }
        self.offset = offset
        self.scaleFactor = scaleFactor
        self.tared = true
    }

    // MARK: - 50 Hz Loop

    private func runLoop() async {
        let intervalNs = UInt64(1_000_000_000.0 / rateHz)
        while !Task.isCancelled && running {
            let elapsed = Date().timeIntervalSince(startTime)
            targetThrottle = computeTargetThrottle(elapsed: elapsed)

            // First-order motor/ESC spool dynamics
            let alpha = 0.14
            actualThrottle += (targetThrottle - actualThrottle) * alpha

            seq += 1
            let noise = Double.random(in: -noiseG...noiseG)
            let thrustG = currentThrustGrams(noise: noise)
            let thrustN = thrustG * 0.00980665
            let raw = offset + Int64((thrustG * scaleFactor).rounded())
            let deviceMs = Int64((elapsed * 1000.0).rounded())

            let msg = DeviceSampleMsg(
                deviceId: deviceId,
                seq: seq,
                deviceMs: deviceMs,
                raw: raw,
                thrustG: thrustG,
                thrustN: thrustN,
                rateHz: rateHz,
                tared: tared
            )
            await onSample?(msg)
            await onStatusChanged?(currentStatus)

            try? await Task.sleep(nanoseconds: intervalNs)
        }
    }

    private func computeTargetThrottle(elapsed: Double) -> Double {
        switch profile {
        case .manualThrottle:
            return targetThrottle
        case .stepSweep:
            let cycle = elapsed.truncatingRemainder(dividingBy: 14.0)
            switch cycle {
            case 0..<2.0: return 0.0
            case 2.0..<4.0: return 0.25
            case 4.0..<6.0: return 0.50
            case 6.0..<8.0: return 0.75
            case 8.0..<10.5: return 1.00
            default: return 0.0
            }
        case .rampHold:
            let cycle = elapsed.truncatingRemainder(dividingBy: 12.0)
            switch cycle {
            case 0..<1.0: return 0.0
            case 1.0..<4.0: return (cycle - 1.0) / 3.0
            case 4.0..<7.0: return 1.0
            case 7.0..<10.0: return max(0.0, 1.0 - (cycle - 7.0) / 3.0)
            default: return 0.0
            }
        }
    }

    private func currentThrustGrams(noise: Double) -> Double {
        // Quadratic-ish prop thrust curve: T ~ throttle^1.8
        let normalized = pow(max(0.0, actualThrottle), 1.8)
        return max(-10.0, normalized * peakThrustG + noise)
    }
}
