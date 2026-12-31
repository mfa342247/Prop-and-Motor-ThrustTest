import Foundation

public struct DeviceSampleMsg: Sendable, Equatable, Codable {
    public var deviceId: String
    public var seq: Int64
    public var deviceMs: Int64
    public var raw: Int64
    public var thrustG: Double
    public var thrustN: Double
    public var rateHz: Double?
    public var tared: Bool?

    public init(
        deviceId: String,
        seq: Int64,
        deviceMs: Int64,
        raw: Int64,
        thrustG: Double,
        thrustN: Double,
        rateHz: Double? = nil,
        tared: Bool? = nil
    ) {
        self.deviceId = deviceId
        self.seq = seq
        self.deviceMs = deviceMs
        self.raw = raw
        self.thrustG = thrustG
        self.thrustN = thrustN
        self.rateHz = rateHz
        self.tared = tared
    }
}

public struct DeviceStatusMsg: Sendable, Equatable, Codable {
    public var deviceId: String
    public var fwVersion: String
    public var offset: Int64
    public var scaleFactor: Double
    public var tared: Bool
    public var hx711Ready: Bool
    public var transport: String
    public var rssi: Int?

    public init(
        deviceId: String,
        fwVersion: String,
        offset: Int64,
        scaleFactor: Double,
        tared: Bool,
        hx711Ready: Bool,
        transport: String,
        rssi: Int? = nil
    ) {
        self.deviceId = deviceId
        self.fwVersion = fwVersion
        self.offset = offset
        self.scaleFactor = scaleFactor
        self.tared = tared
        self.hx711Ready = hx711Ready
        self.transport = transport
        self.rssi = rssi
    }
}

public enum DeviceMessage: Sendable, Equatable {
    case sample(DeviceSampleMsg)
    case status(DeviceStatusMsg)
    case ack(DeviceAckMsg)
}

public struct HttpIngestBatch: Sendable, Equatable {
    public var deviceId: String
    public var samples: [DeviceSampleMsg]

    public init(deviceId: String, samples: [DeviceSampleMsg]) {
        self.deviceId = deviceId
        self.samples = samples
    }
}

public struct RemoteSerialStatus: Sendable, Equatable {
    public var connected: Bool
    public var port: String?
    public var baud: Int?
    public var linesReceived: Int
    public var linesSent: Int
    public var parseErrors: Int
    public var lastError: String?

    public init(
        connected: Bool = false,
        port: String? = nil,
        baud: Int? = nil,
        linesReceived: Int = 0,
        linesSent: Int = 0,
        parseErrors: Int = 0,
        lastError: String? = nil
    ) {
        self.connected = connected
        self.port = port
        self.baud = baud
        self.linesReceived = linesReceived
        self.linesSent = linesSent
        self.parseErrors = parseErrors
        self.lastError = lastError
    }
}

public struct RemoteSimulatorStatus: Sendable, Equatable {
    public var running: Bool
    public var deviceId: String
    public var profile: SimulatorProfile
    public var rateHz: Double
    public var peakThrustG: Double
    public var noiseG: Double
    public var targetThrottle: Double
    public var actualThrottle: Double
    public var offset: Int64
    public var scaleFactor: Double
    public var tared: Bool

    public init(
        running: Bool = false,
        deviceId: String = "sim-thrust-01",
        profile: SimulatorProfile = .stepSweep,
        rateHz: Double = 50.0,
        peakThrustG: Double = 1200.0,
        noiseG: Double = 1.5,
        targetThrottle: Double = 0.0,
        actualThrottle: Double = 0.0,
        offset: Int64 = 838860,
        scaleFactor: Double = 420.5,
        tared: Bool = true
    ) {
        self.running = running
        self.deviceId = deviceId
        self.profile = profile
        self.rateHz = rateHz
        self.peakThrustG = peakThrustG
        self.noiseG = noiseG
        self.targetThrottle = targetThrottle
        self.actualThrottle = actualThrottle
        self.offset = offset
        self.scaleFactor = scaleFactor
        self.tared = tared
    }
}

public struct LiveSnapshotPayload: Sendable, Equatable {
    public var activeRun: RunMetadata?
    public var devices: [DeviceState]
    public var serial: RemoteSerialStatus?
    public var simulator: RemoteSimulatorStatus?
    public var activeCalibration: CalibrationProfile?
    public var recentSamples: [ThrustSample]

    public init(
        activeRun: RunMetadata? = nil,
        devices: [DeviceState] = [],
        serial: RemoteSerialStatus? = nil,
        simulator: RemoteSimulatorStatus? = nil,
        activeCalibration: CalibrationProfile? = nil,
        recentSamples: [ThrustSample] = []
    ) {
        self.activeRun = activeRun
        self.devices = devices
        self.serial = serial
        self.simulator = simulator
        self.activeCalibration = activeCalibration
        self.recentSamples = recentSamples
    }
}

public enum LiveWsEvent: Sendable, Equatable {
    case snapshot(LiveSnapshotPayload)
    case sample(runId: Int64?, sample: ThrustSample)
    case runEvent(event: String, run: RunMetadata)
    case deviceEvent(
        event: String,
        deviceId: String?,
        device: DeviceState?,
        status: DeviceStatusMsg?,
        ack: DeviceAckMsg?,
        serial: RemoteSerialStatus?,
        simulator: RemoteSimulatorStatus?
    )
}

public enum WireProtocolError: Error, LocalizedError, Sendable {
    case invalidEncoding
    case invalidJSON
    case missingField(String)
    case unknownMessageType(String)
    case invalidValue(String)

    public var errorDescription: String? {
        switch self {
        case .invalidEncoding:
            return "Invalid UTF-8 payload"
        case .invalidJSON:
            return "Malformed JSON object"
        case .missingField(let field):
            return "Missing required field: \(field)"
        case .unknownMessageType(let type):
            return "Unknown message type: \(type)"
        case .invalidValue(let detail):
            return "Invalid value: \(detail)"
        }
    }
}

public enum WireProtocol {
    public static func parseDeviceMessage(_ text: String) throws -> DeviceMessage {
        guard let data = text.data(using: .utf8) else {
            throw WireProtocolError.invalidEncoding
        }
        return try parseDeviceMessage(data)
    }

    public static func parseDeviceMessage(_ data: Data) throws -> DeviceMessage {
        let obj = try parseDictionary(data)
        let type = try requireString(obj, "type")
        switch type {
        case "sample":
            let deviceId = try requireString(obj, "device_id")
            return .sample(try parseDeviceSample(obj, defaultDeviceId: deviceId))
        case "status":
            return .status(try parseDeviceStatus(obj))
        case "ack":
            return .ack(try parseDeviceAck(obj))
        default:
            throw WireProtocolError.unknownMessageType(type)
        }
    }

    public static func parseHttpIngestRequest(_ data: Data) throws -> HttpIngestBatch {
        let obj = try parseDictionary(data)
        let deviceId = try requireString(obj, "device_id")
        guard let rawSamples = obj["samples"] as? [[String: Any]] else {
            throw WireProtocolError.missingField("samples")
        }
        if rawSamples.count > 5000 {
            throw WireProtocolError.invalidValue("Batch exceeds 5000 samples")
        }
        let samples = try rawSamples.map { try parseDeviceSample($0, defaultDeviceId: deviceId) }
        return HttpIngestBatch(deviceId: deviceId, samples: samples)
    }

    public static func serializeCommand(
        cmd: String,
        samples: Int? = nil,
        knownWeightG: Double? = nil,
        offset: Int64? = nil,
        scaleFactor: Double? = nil,
        save: Bool? = nil
    ) throws -> String {
        var dict: [String: Any] = ["cmd": cmd]
        if let samples {
            let clamped = min(max(samples, 1), 200)
            dict["samples"] = clamped
        }
        if let knownWeightG {
            guard knownWeightG.isFinite, knownWeightG > 0 else {
                throw WireProtocolError.invalidValue("known_weight_g must be > 0")
            }
            dict["known_weight_g"] = knownWeightG
        }
        if let offset {
            dict["offset"] = offset
        }
        if let scaleFactor {
            guard scaleFactor.isFinite, scaleFactor != 0 else {
                throw WireProtocolError.invalidValue("scale_factor must be finite and non-zero")
            }
            dict["scale_factor"] = scaleFactor
        }
        if let save {
            dict["save"] = save
        }
        let data = try JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys])
        guard let json = String(data: data, encoding: .utf8) else {
            throw WireProtocolError.invalidEncoding
        }
        return json
    }

    public static func parseLiveWsEvent(_ text: String) throws -> LiveWsEvent {
        guard let data = text.data(using: .utf8) else {
            throw WireProtocolError.invalidEncoding
        }
        return try parseLiveWsEvent(data)
    }

    public static func parseLiveWsEvent(_ data: Data) throws -> LiveWsEvent {
        let obj = try parseDictionary(data)
        let type = try requireString(obj, "type")
        switch type {
        case "snapshot":
            let activeRun = (obj["active_run"] as? [String: Any]).flatMap(parseRunMetadata)
            let devices = (obj["devices"] as? [[String: Any]] ?? []).compactMap(parseDeviceState)
            let sources = obj["sources"] as? [String: Any]
            let serial = (sources?["serial"] as? [String: Any]).map(parseSerialStatus)
            let simulator = (sources?["simulator"] as? [String: Any]).map(parseSimulatorStatus)
            let activeCal = (obj["active_calibration"] as? [String: Any]).flatMap(parseCalibrationProfile)
            let recent = (obj["recent_samples"] as? [[String: Any]] ?? []).compactMap(parseLiveSample)
            return .snapshot(
                LiveSnapshotPayload(
                    activeRun: activeRun,
                    devices: devices,
                    serial: serial,
                    simulator: simulator,
                    activeCalibration: activeCal,
                    recentSamples: recent
                )
            )

        case "sample":
            let runId = parseInt64(obj["run_id"])
            guard let sampleObj = obj["sample"] as? [String: Any],
                  let sample = parseLiveSample(sampleObj) else {
                throw WireProtocolError.missingField("sample")
            }
            return .sample(runId: runId, sample: sample)

        case "run_event":
            let event = try requireString(obj, "event")
            guard let runObj = obj["run"] as? [String: Any],
                  let run = parseRunMetadata(runObj) else {
                throw WireProtocolError.missingField("run")
            }
            return .runEvent(event: event, run: run)

        case "device_event":
            let event = try requireString(obj, "event")
            let deviceId = obj["device_id"] as? String
            let payload = obj["payload"] as? [String: Any] ?? [:]
            var device: DeviceState?
            var status: DeviceStatusMsg?
            var ack: DeviceAckMsg?
            var serial: RemoteSerialStatus?
            var simulator: RemoteSimulatorStatus?

            switch event {
            case "connected", "disconnected":
                device = parseDeviceState(payload)
            case "status":
                status = try? parseDeviceStatus(payload)
            case "ack":
                ack = try? parseDeviceAck(payload)
            case "source_changed":
                if let serialDict = payload["serial"] as? [String: Any] {
                    serial = parseSerialStatus(serialDict)
                }
                if let simDict = payload["simulator"] as? [String: Any] {
                    simulator = parseSimulatorStatus(simDict)
                }
            default:
                break
            }

            return .deviceEvent(
                event: event,
                deviceId: deviceId,
                device: device,
                status: status,
                ack: ack,
                serial: serial,
                simulator: simulator
            )

        default:
            throw WireProtocolError.unknownMessageType(type)
        }
    }

    // MARK: - Internal JSON Parsing Helpers

    static func parseDictionary(_ data: Data) throws -> [String: Any] {
        let raw = try JSONSerialization.jsonObject(with: data, options: [])
        guard let dict = raw as? [String: Any] else {
            throw WireProtocolError.invalidJSON
        }
        return dict
    }

    static func parseDeviceSample(_ obj: [String: Any], defaultDeviceId: String) throws -> DeviceSampleMsg {
        let deviceId = (obj["device_id"] as? String) ?? defaultDeviceId
        let seq = try requireInt64(obj, "seq")
        let deviceMs = try requireInt64(obj, "device_ms")
        let raw = try requireInt64(obj, "raw")
        let thrustG = try requireDouble(obj, "thrust_g")
        let thrustN = parseDouble(obj["thrust_n"]) ?? (thrustG * 0.00980665)
        let rateHz = parseDouble(obj["rate_hz"])
        let tared = obj["tared"] as? Bool
        return DeviceSampleMsg(
            deviceId: deviceId,
            seq: seq,
            deviceMs: deviceMs,
            raw: raw,
            thrustG: thrustG,
            thrustN: thrustN,
            rateHz: rateHz,
            tared: tared
        )
    }

    static func parseDeviceStatus(_ obj: [String: Any]) throws -> DeviceStatusMsg {
        let deviceId = try requireString(obj, "device_id")
        let fwVersion = (obj["fw_version"] as? String) ?? "1.0.0"
        let offset = parseInt64(obj["offset"]) ?? 0
        let scaleFactor = parseDouble(obj["scale_factor"]) ?? 1.0
        let tared = (obj["tared"] as? Bool) ?? false
        let hx711Ready = (obj["hx711_ready"] as? Bool) ?? true
        let transport = (obj["transport"] as? String) ?? "wifi"
        let rssi = parseInt(obj["rssi"])
        return DeviceStatusMsg(
            deviceId: deviceId,
            fwVersion: fwVersion,
            offset: offset,
            scaleFactor: scaleFactor,
            tared: tared,
            hx711Ready: hx711Ready,
            transport: transport,
            rssi: rssi
        )
    }

    static func parseDeviceAck(_ obj: [String: Any]) throws -> DeviceAckMsg {
        let deviceId = try requireString(obj, "device_id")
        let cmd = try requireString(obj, "cmd")
        let ok = (obj["ok"] as? Bool) ?? false
        let offset = parseInt64(obj["offset"])
        let scaleFactor = parseDouble(obj["scale_factor"])
        let deviceMs = parseInt64(obj["device_ms"])
        let message = (obj["message"] as? String) ?? ""
        return DeviceAckMsg(
            deviceId: deviceId,
            cmd: cmd,
            ok: ok,
            offset: offset,
            scaleFactor: scaleFactor,
            deviceMs: deviceMs,
            message: message
        )
    }

    static func parseLiveSample(_ obj: [String: Any]) -> ThrustSample? {
        guard let deviceId = obj["device_id"] as? String,
              let seq = parseInt64(obj["seq"]),
              let deviceMs = parseInt64(obj["device_ms"]),
              let raw = parseInt64(obj["raw"]),
              let thrustG = parseDouble(obj["thrust_g"]) else {
            return nil
        }
        let elapsedS = parseDouble(obj["elapsed_s"]) ?? parseDouble(obj["live_elapsed_s"]) ?? 0.0
        let serverTs = parseDouble(obj["server_ts"]) ?? Date().timeIntervalSince1970
        let rateHz = parseDouble(obj["rate_hz"])
        let tared = obj["tared"] as? Bool
        return ThrustSample(
            seq: seq,
            deviceId: deviceId,
            deviceMs: deviceMs,
            elapsedS: elapsedS,
            serverTs: serverTs,
            raw: raw,
            thrustG: thrustG,
            rateHz: rateHz,
            tared: tared
        )
    }

    static func parseDeviceState(_ obj: [String: Any]) -> DeviceState? {
        guard let deviceId = obj["device_id"] as? String else { return nil }
        return DeviceState(
            deviceId: deviceId,
            transport: (obj["transport"] as? String) ?? "wifi",
            connected: (obj["connected"] as? Bool) ?? false,
            fwVersion: obj["fw_version"] as? String,
            offset: parseInt64(obj["offset"]),
            scaleFactor: parseDouble(obj["scale_factor"]),
            tared: obj["tared"] as? Bool,
            hx711Ready: obj["hx711_ready"] as? Bool,
            rssi: parseInt(obj["rssi"]),
            lastSeenTs: parseDouble(obj["last_seen_ts"]) ?? 0.0,
            lastSeq: parseInt64(obj["last_seq"]),
            lastRateHz: parseDouble(obj["last_rate_hz"]),
            lastThrustG: parseDouble(obj["last_thrust_g"]),
            lastThrustN: parseDouble(obj["last_thrust_n"])
        )
    }

    static func parseRunMetadata(_ obj: [String: Any]) -> RunMetadata? {
        guard let name = obj["name"] as? String else { return nil }
        return RunMetadata(
            id: parseInt64(obj["id"]),
            name: name,
            motorName: (obj["motor_name"] as? String) ?? "",
            propName: (obj["prop_name"] as? String) ?? "",
            batteryInfo: (obj["battery_info"] as? String) ?? "",
            notes: (obj["notes"] as? String) ?? "",
            status: (obj["status"] as? String) ?? "completed",
            startedAt: (obj["started_at"] as? String) ?? "",
            endedAt: obj["ended_at"] as? String,
            t0DeviceMs: parseInt64(obj["t0_device_ms"]),
            t0ServerTs: parseDouble(obj["t0_server_ts"]),
            sampleCount: parseInt(obj["sample_count"]) ?? 0,
            durationS: parseDouble(obj["duration_s"]) ?? 0.0,
            peakThrustG: parseDouble(obj["peak_thrust_g"]) ?? 0.0,
            peakThrustN: parseDouble(obj["peak_thrust_n"]) ?? 0.0,
            peakThrustKgf: parseDouble(obj["peak_thrust_kgf"]) ?? 0.0,
            avgThrustG: parseDouble(obj["avg_thrust_g"]) ?? 0.0,
            avgThrustN: parseDouble(obj["avg_thrust_n"]) ?? 0.0,
            avgThrustKgf: parseDouble(obj["avg_thrust_kgf"]) ?? 0.0,
            totalImpulseNs: parseDouble(obj["total_impulse_ns"]) ?? 0.0
        )
    }

    static func parseCalibrationProfile(_ obj: [String: Any]) -> CalibrationProfile? {
        guard let id = parseInt64(obj["id"]),
              let name = obj["name"] as? String,
              let offset = parseInt64(obj["offset"]),
              let scaleFactor = parseDouble(obj["scale_factor"]) else {
            return nil
        }
        return CalibrationProfile(
            id: id,
            name: name,
            offset: offset,
            scaleFactor: scaleFactor,
            isActive: (obj["is_active"] as? Bool) ?? false,
            createdAt: (obj["created_at"] as? String) ?? ""
        )
    }

    static func parseSerialStatus(_ obj: [String: Any]) -> RemoteSerialStatus {
        RemoteSerialStatus(
            connected: (obj["connected"] as? Bool) ?? false,
            port: obj["port"] as? String,
            baud: parseInt(obj["baud"]),
            linesReceived: parseInt(obj["lines_received"]) ?? 0,
            linesSent: parseInt(obj["lines_sent"]) ?? 0,
            parseErrors: parseInt(obj["parse_errors"]) ?? 0,
            lastError: obj["last_error"] as? String
        )
    }

    static func parseSimulatorStatus(_ obj: [String: Any]) -> RemoteSimulatorStatus {
        let profileRaw = (obj["profile"] as? String) ?? SimulatorProfile.stepSweep.rawValue
        let profile = SimulatorProfile(rawValue: profileRaw) ?? .stepSweep
        return RemoteSimulatorStatus(
            running: (obj["running"] as? Bool) ?? false,
            deviceId: (obj["device_id"] as? String) ?? "sim-thrust-01",
            profile: profile,
            rateHz: parseDouble(obj["rate_hz"]) ?? 50.0,
            peakThrustG: parseDouble(obj["peak_thrust_g"]) ?? 1200.0,
            noiseG: parseDouble(obj["noise_g"]) ?? 1.5,
            targetThrottle: parseDouble(obj["target_throttle"]) ?? 0.0,
            actualThrottle: parseDouble(obj["actual_throttle"]) ?? 0.0,
            offset: parseInt64(obj["offset"]) ?? 838860,
            scaleFactor: parseDouble(obj["scale_factor"]) ?? 420.5,
            tared: (obj["tared"] as? Bool) ?? true
        )
    }

    static func parseSerialPortInfo(_ obj: [String: Any]) -> SerialPortInfo? {
        guard let device = obj["device"] as? String else { return nil }
        return SerialPortInfo(
            device: device,
            description: (obj["description"] as? String) ?? "",
            hwid: (obj["hwid"] as? String) ?? ""
        )
    }

    static func requireString(_ obj: [String: Any], _ key: String) throws -> String {
        guard let val = obj[key] as? String else {
            throw WireProtocolError.missingField(key)
        }
        return val
    }

    static func requireInt64(_ obj: [String: Any], _ key: String) throws -> Int64 {
        guard let val = parseInt64(obj[key]) else {
            throw WireProtocolError.missingField(key)
        }
        return val
    }

    static func requireDouble(_ obj: [String: Any], _ key: String) throws -> Double {
        guard let val = parseDouble(obj[key]) else {
            throw WireProtocolError.missingField(key)
        }
        return val
    }

    static func parseInt(_ raw: Any?) -> Int? {
        if let num = raw as? NSNumber { return num.intValue }
        return nil
    }

    static func parseInt64(_ raw: Any?) -> Int64? {
        if let num = raw as? NSNumber { return num.int64Value }
        return nil
    }

    static func parseDouble(_ raw: Any?) -> Double? {
        if let num = raw as? NSNumber { return num.doubleValue }
        return nil
    }
}
