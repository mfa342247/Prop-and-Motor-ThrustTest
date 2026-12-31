import Foundation
import os

public enum RemoteBackendError: Error, LocalizedError, Sendable {
    case invalidBaseURL(String)
    case httpError(status: Int, detail: String)
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .invalidBaseURL(let url):
            return "Invalid backend URL: \(url)"
        case .httpError(_, let detail):
            return detail
        case .invalidResponse:
            return "Unexpected response from backend"
        }
    }
}

public struct RemoteDeviceCommandResult: Sendable, Equatable {
    public var ok: Bool
    public var cmd: String
    public var sentTo: [String]
    public var acks: [DeviceAckMsg]
    public var message: String
}

public struct RemoteSystemStatus: Sendable, Equatable {
    public var activeRun: RunMetadata?
    public var devices: [DeviceState]
    public var serial: RemoteSerialStatus
    public var simulator: RemoteSimulatorStatus
    public var activeCalibration: CalibrationProfile?
    public var liveBufferCount: Int
    public var liveClients: Int
}

public final class RemoteBackendClient: @unchecked Sendable {
    public typealias LiveEventHandler = @Sendable (LiveWsEvent) async -> Void
    public typealias ConnectionHandler = @Sendable (Bool, String?) async -> Void

    private struct WsState {
        var closedByClient = true
        var socketTask: URLSessionWebSocketTask?
        var loopTask: Task<Void, Never>?
    }

    public let baseUrl: String
    private let session: URLSession
    private let wsLock = OSAllocatedUnfairLock(initialState: WsState())

    public init(baseUrl: String, session: URLSession = .shared) {
        self.baseUrl = baseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/+$", with: "", options: .regularExpression)
        self.session = session
    }

    deinit {
        disconnectLiveWebSocket()
    }

    public func liveWebSocketURL() throws -> URL {
        let wsBase: String
        if baseUrl.lowercased().hasPrefix("https://") {
            wsBase = "wss://" + baseUrl.dropFirst("https://".count)
        } else if baseUrl.lowercased().hasPrefix("http://") {
            wsBase = "ws://" + baseUrl.dropFirst("http://".count)
        } else {
            wsBase = "ws://" + baseUrl
        }
        guard let url = URL(string: "\(wsBase)/ws/live") else {
            throw RemoteBackendError.invalidBaseURL(baseUrl)
        }
        return url
    }

    public func exportURL(runId: Int64, format: ExportFormat) -> URL? {
        let suffix: String
        switch format {
        case .csv: suffix = "export.csv"
        case .thrustJson: suffix = "export.json"
        case .raspEng: suffix = "export.eng"
        case .svg: suffix = "export.svg"
        case .png: suffix = "export.png"
        }
        return URL(string: "\(baseUrl)/api/v1/runs/\(runId)/\(suffix)")
    }

    // MARK: - Live WebSocket

    public func connectLiveWebSocket(
        onEvent: @escaping LiveEventHandler,
        onConnectionChanged: ConnectionHandler? = nil
    ) {
        disconnectLiveWebSocket()

        let loop = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                let isClosed = self.wsLock.withLock { $0.closedByClient }
                if isClosed { break }

                do {
                    let url = try self.liveWebSocketURL()
                    let task = self.session.webSocketTask(with: url)
                    self.wsLock.withLock { $0.socketTask = task }
                    task.resume()
                    await onConnectionChanged?(true, nil)

                    while !Task.isCancelled {
                        let msg = try await task.receive()
                        let text: String?
                        switch msg {
                        case .string(let s): text = s
                        case .data(let d): text = String(data: d, encoding: .utf8)
                        @unknown default: text = nil
                        }
                        if let text, let event = try? WireProtocol.parseLiveWsEvent(text) {
                            await onEvent(event)
                        }
                    }
                } catch {
                    if Task.isCancelled || self.wsLock.withLock({ $0.closedByClient }) {
                        break
                    }
                    await onConnectionChanged?(false, error.localizedDescription)
                    try? await Task.sleep(for: .milliseconds(1800))
                }
            }
        }

        wsLock.withLock { state in
            state.closedByClient = false
            state.loopTask = loop
        }
    }

    public func disconnectLiveWebSocket() {
        let (task, loop) = wsLock.withLock { state -> (URLSessionWebSocketTask?, Task<Void, Never>?) in
            state.closedByClient = true
            let t = state.socketTask
            let l = state.loopTask
            state.socketTask = nil
            state.loopTask = nil
            return (t, l)
        }
        loop?.cancel()
        task?.cancel(with: .normalClosure, reason: nil)
    }

    // MARK: - Status & Live Buffer

    public func getStatus() async throws -> RemoteSystemStatus {
        let obj = try await requestJSONObject("/api/v1/status")
        let activeRun = (obj["active_run"] as? [String: Any]).flatMap(WireProtocol.parseRunMetadata)
        let devices = (obj["devices"] as? [[String: Any]] ?? []).compactMap(WireProtocol.parseDeviceState)
        let sources = obj["sources"] as? [String: Any] ?? [:]
        let serial = WireProtocol.parseSerialStatus(sources["serial"] as? [String: Any] ?? [:])
        let simulator = WireProtocol.parseSimulatorStatus(sources["simulator"] as? [String: Any] ?? [:])
        let activeCal = (obj["active_calibration"] as? [String: Any]).flatMap(WireProtocol.parseCalibrationProfile)
        let liveBufferCount = WireProtocol.parseInt(obj["live_buffer_count"]) ?? 0
        let liveClients = WireProtocol.parseInt(obj["live_clients"]) ?? 0
        return RemoteSystemStatus(
            activeRun: activeRun,
            devices: devices,
            serial: serial,
            simulator: simulator,
            activeCalibration: activeCal,
            liveBufferCount: liveBufferCount,
            liveClients: liveClients
        )
    }

    public func getLiveRecent(seconds: Double = 30.0, maxPoints: Int = 2000) async throws -> [ThrustSample] {
        let obj = try await requestJSONObject("/api/v1/live/recent?seconds=\(seconds)&max_points=\(maxPoints)&unit=g")
        let points = obj["points"] as? [[String: Any]] ?? []
        return points.compactMap(WireProtocol.parseLiveSample)
    }

    // MARK: - Runs

    public func listRuns(limit: Int = 200) async throws -> [RunMetadata] {
        let raw = try await requestJSON("/api/v1/runs?limit=\(limit)")
        guard let arr = raw as? [[String: Any]] else {
            throw RemoteBackendError.invalidResponse
        }
        return arr.compactMap(WireProtocol.parseRunMetadata)
    }

    public func getRunExportJson(runId: Int64) async throws -> LoadedGraphDocument {
        let obj = try await requestJSONObject("/api/v1/runs/\(runId)/export.json")
        guard let runObj = obj["run"] as? [String: Any],
              let run = WireProtocol.parseRunMetadata(runObj) else {
            throw RemoteBackendError.invalidResponse
        }
        let sampleObjs = obj["samples"] as? [[String: Any]] ?? []
        let samples = sampleObjs.compactMap(WireProtocol.parseLiveSample)
        return LoadedGraphDocument(
            sourceId: "run:\(runId)",
            origin: .database,
            run: run,
            samples: samples
        )
    }

    public func startRun(
        name: String,
        motorName: String,
        propName: String,
        batteryInfo: String,
        notes: String = ""
    ) async throws -> RunMetadata {
        let body: [String: Any] = [
            "name": name,
            "motor_name": motorName,
            "prop_name": propName,
            "battery_info": batteryInfo,
            "notes": notes,
        ]
        let obj = try await requestJSONObject("/api/v1/runs/start", method: "POST", body: body)
        guard let run = WireProtocol.parseRunMetadata(obj) else {
            throw RemoteBackendError.invalidResponse
        }
        return run
    }

    public func stopRun() async throws -> RunMetadata {
        let obj = try await requestJSONObject("/api/v1/runs/stop", method: "POST")
        guard let run = WireProtocol.parseRunMetadata(obj) else {
            throw RemoteBackendError.invalidResponse
        }
        return run
    }

    public func deleteRun(runId: Int64) async throws {
        _ = try await requestJSON("/api/v1/runs/\(runId)", method: "DELETE")
    }

    // MARK: - Device Commands

    public func tareDevice(samples: Int = 20) async throws -> RemoteDeviceCommandResult {
        let clamped = min(max(samples, 1), 200)
        let obj = try await requestJSONObject(
            "/api/v1/device/tare",
            method: "POST",
            body: ["samples": clamped, "wait_ack": true, "timeout_s": 6.0]
        )
        return parseCommandResult(obj)
    }

    public func calibrateDevice(knownWeightG: Double, samples: Int = 20) async throws -> RemoteDeviceCommandResult {
        let clamped = min(max(samples, 1), 200)
        let obj = try await requestJSONObject(
            "/api/v1/device/calibrate",
            method: "POST",
            body: ["known_weight_g": knownWeightG, "samples": clamped, "wait_ack": true, "timeout_s": 6.0]
        )
        return parseCommandResult(obj)
    }

    public func pingDevice() async throws -> RemoteDeviceCommandResult {
        let obj = try await requestJSONObject(
            "/api/v1/device/ping",
            method: "POST",
            body: ["wait_ack": true, "timeout_s": 4.0]
        )
        return parseCommandResult(obj)
    }

    // MARK: - Calibration Profiles

    public func listCalibrationProfiles() async throws -> [CalibrationProfile] {
        let raw = try await requestJSON("/api/v1/calibration/profiles")
        guard let arr = raw as? [[String: Any]] else {
            throw RemoteBackendError.invalidResponse
        }
        return arr.compactMap(WireProtocol.parseCalibrationProfile)
    }

    public func createCalibrationProfile(
        name: String,
        offset: Int64,
        scaleFactor: Double,
        activate: Bool = true
    ) async throws -> CalibrationProfile {
        let body: [String: Any] = [
            "name": name,
            "offset": offset,
            "scale_factor": scaleFactor,
            "activate": activate,
        ]
        let obj = try await requestJSONObject("/api/v1/calibration/profiles", method: "POST", body: body)
        guard let profile = WireProtocol.parseCalibrationProfile(obj) else {
            throw RemoteBackendError.invalidResponse
        }
        return profile
    }

    public func activateCalibrationProfile(profileId: Int64) async throws -> CalibrationProfile {
        let obj = try await requestJSONObject(
            "/api/v1/calibration/profiles/\(profileId)/activate",
            method: "POST",
            body: ["push_to_device": true, "save": true]
        )
        guard let profileObj = obj["profile"] as? [String: Any],
              let profile = WireProtocol.parseCalibrationProfile(profileObj) else {
            throw RemoteBackendError.invalidResponse
        }
        return profile
    }

    // MARK: - Remote USB Serial

    public func listSerialPorts() async throws -> [SerialPortInfo] {
        let raw = try await requestJSON("/api/v1/sources/serial/ports")
        guard let arr = raw as? [[String: Any]] else {
            throw RemoteBackendError.invalidResponse
        }
        return arr.compactMap(WireProtocol.parseSerialPortInfo)
    }

    public func connectSerial(port: String, baud: Int = 115200) async throws -> RemoteSerialStatus {
        let obj = try await requestJSONObject(
            "/api/v1/sources/serial/connect",
            method: "POST",
            body: ["port": port, "baud": baud]
        )
        return WireProtocol.parseSerialStatus(obj)
    }

    public func disconnectSerial() async throws -> RemoteSerialStatus {
        let obj = try await requestJSONObject("/api/v1/sources/serial/disconnect", method: "POST")
        return WireProtocol.parseSerialStatus(obj)
    }

    // MARK: - Remote Simulator

    public func startSimulator(
        profile: SimulatorProfile,
        rateHz: Double = 50.0,
        peakThrustG: Double = 1400.0,
        noiseG: Double = 1.5
    ) async throws -> RemoteSimulatorStatus {
        let body: [String: Any] = [
            "profile": profile.rawValue,
            "rate_hz": rateHz,
            "peak_thrust_g": peakThrustG,
            "noise_g": noiseG,
        ]
        let obj = try await requestJSONObject("/api/v1/sources/simulator/start", method: "POST", body: body)
        return WireProtocol.parseSimulatorStatus(obj)
    }

    public func stopSimulator() async throws -> RemoteSimulatorStatus {
        let obj = try await requestJSONObject("/api/v1/sources/simulator/stop", method: "POST")
        return WireProtocol.parseSimulatorStatus(obj)
    }

    public func setSimulatorThrottle(_ throttle: Double) async throws -> RemoteSimulatorStatus {
        let clamped = min(max(throttle, 0.0), 1.0)
        let obj = try await requestJSONObject(
            "/api/v1/sources/simulator/throttle",
            method: "POST",
            body: ["throttle": clamped]
        )
        return WireProtocol.parseSimulatorStatus(obj)
    }

    // MARK: - HTTP Helpers

    private func requestJSONObject(
        _ path: String,
        method: String = "GET",
        body: [String: Any]? = nil
    ) async throws -> [String: Any] {
        let raw = try await requestJSON(path, method: method, body: body)
        guard let dict = raw as? [String: Any] else {
            throw RemoteBackendError.invalidResponse
        }
        return dict
    }

    private func requestJSON(
        _ path: String,
        method: String = "GET",
        body: [String: Any]? = nil
    ) async throws -> Any {
        guard let url = URL(string: "\(baseUrl)\(path)") else {
            throw RemoteBackendError.invalidBaseURL("\(baseUrl)\(path)")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 10.0
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw RemoteBackendError.invalidResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            var detail = "HTTP \(http.statusCode)"
            if let errObj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let msg = errObj["detail"] as? String {
                detail = msg
            }
            throw RemoteBackendError.httpError(status: http.statusCode, detail: detail)
        }
        return try JSONSerialization.jsonObject(with: data)
    }

    private func parseCommandResult(_ obj: [String: Any]) -> RemoteDeviceCommandResult {
        let ok = (obj["ok"] as? Bool) ?? false
        let cmd = (obj["cmd"] as? String) ?? ""
        let sentTo = obj["sent_to"] as? [String] ?? []
        let ackObjs = obj["acks"] as? [[String: Any]] ?? []
        let acks = ackObjs.compactMap { try? WireProtocol.parseDeviceAck($0) }
        let message = (obj["message"] as? String) ?? ""
        return RemoteDeviceCommandResult(ok: ok, cmd: cmd, sentTo: sentTo, acks: acks, message: message)
    }
}
