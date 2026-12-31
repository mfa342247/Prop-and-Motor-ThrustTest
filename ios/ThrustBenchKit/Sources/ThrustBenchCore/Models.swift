import Foundation

public enum TimeUnit: String, CaseIterable, Sendable, Codable, Identifiable {
    case seconds = "s"
    case milliseconds = "ms"

    public var id: String { rawValue }
    public var symbol: String { rawValue }
    public var label: String {
        switch self {
        case .seconds: "Seconds"
        case .milliseconds: "Milliseconds"
        }
    }
    public var decimals: Int {
        switch self {
        case .seconds: 2
        case .milliseconds: 0
        }
    }
}

public enum ThrustUnit: String, CaseIterable, Sendable, Codable, Identifiable {
    case newtons = "n"
    case kgf = "kgf"
    case gf = "gf"
    case lbf = "lbf"
    case ozf = "ozf"
    case millinewtons = "mn"

    public var id: String { rawValue }
    public var symbol: String {
        switch self {
        case .newtons: "N"
        case .kgf: "kgf"
        case .gf: "gf"
        case .lbf: "lbf"
        case .ozf: "ozf"
        case .millinewtons: "mN"
        }
    }
    public var label: String {
        switch self {
        case .newtons: "Newtons"
        case .kgf: "Kilograms-force"
        case .gf: "Grams-force"
        case .lbf: "Pounds-force"
        case .ozf: "Ounces-force"
        case .millinewtons: "Millinewtons"
        }
    }
    public var decimals: Int {
        switch self {
        case .newtons: 2
        case .kgf: 3
        case .gf: 1
        case .lbf: 2
        case .ozf: 1
        case .millinewtons: 0
        }
    }
}

public enum ExportFormat: String, CaseIterable, Sendable, Identifiable {
    case csv = "csv"
    case thrustJson = "thrust-json"
    case raspEng = "eng"
    case svg = "svg"
    case png = "png"

    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .csv: "CSV Spreadsheet"
        case .thrustJson: "Thrust Bench JSON"
        case .raspEng: "RASP Thrust Curve"
        case .svg: "Vector Graphic"
        case .png: "HiDPI Image"
        }
    }
    public var fileExtension: String {
        switch self {
        case .csv: "csv"
        case .thrustJson: "thrust.json"
        case .raspEng: "eng"
        case .svg: "svg"
        case .png: "png"
        }
    }
    public var subtitle: String {
        switch self {
        case .csv: "Metadata + 11 columns (Excel, MATLAB, Python)"
        case .thrustJson: "Lossless run + sample archive"
        case .raspEng: "OpenRocket / RockSim propulsion curve"
        case .svg: "1200x720 scalable vector figure"
        case .png: "2400x1440 publication-ready chart"
        }
    }
}

public enum ConnectionMode: String, CaseIterable, Sendable, Identifiable {
    case standalone
    case remoteBackend

    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .standalone: "Standalone iPhone"
        case .remoteBackend: "Remote FastAPI"
        }
    }
}

public enum ChartMode: Sendable, Equatable {
    case live
    case recording
    case review
}

public enum DocumentOrigin: String, Sendable, Codable {
    case live
    case database
    case file
}

public enum SimulatorProfile: String, CaseIterable, Sendable, Codable, Identifiable {
    case stepSweep = "step_sweep"
    case rampHold = "ramp_hold"
    case manualThrottle = "manual_throttle"

    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .stepSweep: "Step sweep"
        case .rampHold: "Ramp & hold"
        case .manualThrottle: "Manual RC throttle"
        }
    }
}

public struct ThrustSample: Sendable, Equatable, Codable, Identifiable {
    public var id: String { "\(deviceId)-\(seq)-\(elapsedS)" }
    public var seq: Int64
    public var deviceId: String
    public var deviceMs: Int64
    public var elapsedS: Double
    public var serverTs: Double
    public var raw: Int64
    public var thrustG: Double
    public var rateHz: Double?
    public var tared: Bool?

    public init(
        seq: Int64,
        deviceId: String,
        deviceMs: Int64,
        elapsedS: Double,
        serverTs: Double,
        raw: Int64,
        thrustG: Double,
        rateHz: Double? = nil,
        tared: Bool? = nil
    ) {
        self.seq = seq
        self.deviceId = deviceId
        self.deviceMs = deviceMs
        self.elapsedS = elapsedS
        self.serverTs = serverTs
        self.raw = raw
        self.thrustG = thrustG
        self.rateHz = rateHz
        self.tared = tared
    }
}

public struct RunMetadata: Sendable, Equatable, Codable, Identifiable {
    public var id: Int64?
    public var name: String
    public var motorName: String
    public var propName: String
    public var batteryInfo: String
    public var notes: String
    public var status: String
    public var startedAt: String
    public var endedAt: String?
    public var t0DeviceMs: Int64?
    public var t0ServerTs: Double?
    public var sampleCount: Int
    public var durationS: Double
    public var peakThrustG: Double
    public var peakThrustN: Double
    public var peakThrustKgf: Double
    public var avgThrustG: Double
    public var avgThrustN: Double
    public var avgThrustKgf: Double
    public var totalImpulseNs: Double

    public init(
        id: Int64? = nil,
        name: String,
        motorName: String = "",
        propName: String = "",
        batteryInfo: String = "",
        notes: String = "",
        status: String = "completed",
        startedAt: String = "",
        endedAt: String? = nil,
        t0DeviceMs: Int64? = nil,
        t0ServerTs: Double? = nil,
        sampleCount: Int = 0,
        durationS: Double = 0,
        peakThrustG: Double = 0,
        peakThrustN: Double = 0,
        peakThrustKgf: Double = 0,
        avgThrustG: Double = 0,
        avgThrustN: Double = 0,
        avgThrustKgf: Double = 0,
        totalImpulseNs: Double = 0
    ) {
        self.id = id
        self.name = name
        self.motorName = motorName
        self.propName = propName
        self.batteryInfo = batteryInfo
        self.notes = notes
        self.status = status
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.t0DeviceMs = t0DeviceMs
        self.t0ServerTs = t0ServerTs
        self.sampleCount = sampleCount
        self.durationS = durationS
        self.peakThrustG = peakThrustG
        self.peakThrustN = peakThrustN
        self.peakThrustKgf = peakThrustKgf
        self.avgThrustG = avgThrustG
        self.avgThrustN = avgThrustN
        self.avgThrustKgf = avgThrustKgf
        self.totalImpulseNs = totalImpulseNs
    }
}

public struct LoadedGraphDocument: Sendable, Equatable, Identifiable {
    public var id: String { sourceId }
    public var sourceId: String
    public var origin: DocumentOrigin
    public var fileName: String?
    public var format: String?
    public var run: RunMetadata
    public var samples: [ThrustSample]

    public init(
        sourceId: String,
        origin: DocumentOrigin,
        fileName: String? = nil,
        format: String? = nil,
        run: RunMetadata,
        samples: [ThrustSample]
    ) {
        self.sourceId = sourceId
        self.origin = origin
        self.fileName = fileName
        self.format = format
        self.run = run
        self.samples = samples
    }
}

public struct DeviceState: Sendable, Equatable, Identifiable {
    public var id: String { deviceId }
    public var deviceId: String
    public var transport: String
    public var connected: Bool
    public var fwVersion: String?
    public var offset: Int64?
    public var scaleFactor: Double?
    public var tared: Bool?
    public var hx711Ready: Bool?
    public var rssi: Int?
    public var lastSeenTs: Double
    public var lastSeq: Int64?
    public var lastRateHz: Double?
    public var lastThrustG: Double?
    public var lastThrustN: Double?

    public init(
        deviceId: String,
        transport: String,
        connected: Bool,
        fwVersion: String? = nil,
        offset: Int64? = nil,
        scaleFactor: Double? = nil,
        tared: Bool? = nil,
        hx711Ready: Bool? = nil,
        rssi: Int? = nil,
        lastSeenTs: Double = 0,
        lastSeq: Int64? = nil,
        lastRateHz: Double? = nil,
        lastThrustG: Double? = nil,
        lastThrustN: Double? = nil
    ) {
        self.deviceId = deviceId
        self.transport = transport
        self.connected = connected
        self.fwVersion = fwVersion
        self.offset = offset
        self.scaleFactor = scaleFactor
        self.tared = tared
        self.hx711Ready = hx711Ready
        self.rssi = rssi
        self.lastSeenTs = lastSeenTs
        self.lastSeq = lastSeq
        self.lastRateHz = lastRateHz
        self.lastThrustG = lastThrustG
        self.lastThrustN = lastThrustN
    }
}

public struct CalibrationProfile: Sendable, Equatable, Identifiable {
    public var id: Int64
    public var name: String
    public var offset: Int64
    public var scaleFactor: Double
    public var isActive: Bool
    public var createdAt: String

    public init(
        id: Int64,
        name: String,
        offset: Int64,
        scaleFactor: Double,
        isActive: Bool,
        createdAt: String
    ) {
        self.id = id
        self.name = name
        self.offset = offset
        self.scaleFactor = scaleFactor
        self.isActive = isActive
        self.createdAt = createdAt
    }
}

public struct SerialPortInfo: Sendable, Equatable, Identifiable {
    public var id: String { device }
    public var device: String
    public var description: String
    public var hwid: String

    public init(device: String, description: String, hwid: String) {
        self.device = device
        self.description = description
        self.hwid = hwid
    }
}

public struct HubStatus: Sendable, Equatable {
    public var running: Bool
    public var port: UInt16
    public var localUrls: [String]
    public var connectedDeviceCount: Int
    public var lastError: String?

    public init(
        running: Bool = false,
        port: UInt16 = 8000,
        localUrls: [String] = [],
        connectedDeviceCount: Int = 0,
        lastError: String? = nil
    ) {
        self.running = running
        self.port = port
        self.localUrls = localUrls
        self.connectedDeviceCount = connectedDeviceCount
        self.lastError = lastError
    }
}

public struct SimulatorStatus: Sendable, Equatable {
    public var running: Bool
    public var profile: SimulatorProfile
    public var rateHz: Double
    public var peakThrustG: Double
    public var noiseG: Double
    public var targetThrottle: Double
    public var actualThrottle: Double

    public init(
        running: Bool = false,
        profile: SimulatorProfile = .stepSweep,
        rateHz: Double = 50.0,
        peakThrustG: Double = 1400.0,
        noiseG: Double = 1.5,
        targetThrottle: Double = 0.0,
        actualThrottle: Double = 0.0
    ) {
        self.running = running
        self.profile = profile
        self.rateHz = rateHz
        self.peakThrustG = peakThrustG
        self.noiseG = noiseG
        self.targetThrottle = targetThrottle
        self.actualThrottle = actualThrottle
    }
}

public struct ComputedRunStats: Sendable, Equatable {
    public var sampleCount: Int
    public var durationS: Double
    public var peakThrustG: Double
    public var peakElapsedS: Double
    public var minThrustG: Double
    public var avgThrustG: Double
    public var totalImpulseNs: Double
    public var stabilityRippleG: Double

    public init(
        sampleCount: Int = 0,
        durationS: Double = 0,
        peakThrustG: Double = 0,
        peakElapsedS: Double = 0,
        minThrustG: Double = 0,
        avgThrustG: Double = 0,
        totalImpulseNs: Double = 0,
        stabilityRippleG: Double = 0
    ) {
        self.sampleCount = sampleCount
        self.durationS = durationS
        self.peakThrustG = peakThrustG
        self.peakElapsedS = peakElapsedS
        self.minThrustG = minThrustG
        self.avgThrustG = avgThrustG
        self.totalImpulseNs = totalImpulseNs
        self.stabilityRippleG = stabilityRippleG
    }
}

public struct DeviceAckMsg: Sendable, Equatable {
    public var deviceId: String
    public var cmd: String
    public var ok: Bool
    public var offset: Int64?
    public var scaleFactor: Double?
    public var deviceMs: Int64?
    public var message: String

    public init(
        deviceId: String,
        cmd: String,
        ok: Bool,
        offset: Int64? = nil,
        scaleFactor: Double? = nil,
        deviceMs: Int64? = nil,
        message: String
    ) {
        self.deviceId = deviceId
        self.cmd = cmd
        self.ok = ok
        self.offset = offset
        self.scaleFactor = scaleFactor
        self.deviceMs = deviceMs
        self.message = message
    }
}
