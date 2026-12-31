import Foundation
import os

public enum DirectEspWsError: Error, LocalizedError, Sendable {
    case invalidURL(String)
    case notConnected
    case commandTimeout

    public var errorDescription: String? {
        switch self {
        case .invalidURL(let url):
            return "Invalid ESP WebSocket URL: \(url)"
        case .notConnected:
            return "Direct ESP WebSocket is not connected"
        case .commandTimeout:
            return "Timed out waiting for ESP8266 acknowledgement"
        }
    }
}

public final class DirectEspWsClient: @unchecked Sendable {
    public typealias SampleHandler = @Sendable (DeviceSampleMsg) async -> Void
    public typealias StatusHandler = @Sendable (DeviceStatusMsg) async -> Void
    public typealias AckHandler = @Sendable (DeviceAckMsg) async -> Void
    public typealias StateHandler = @Sendable (Bool, String?) async -> Void

    private struct ConnectionState {
        var task: URLSessionWebSocketTask?
        var receiveTask: Task<Void, Never>?
        var connected = false
        var waiters: [UUID: (cmd: String, continuation: CheckedContinuation<DeviceAckMsg, Error>)] = [:]
    }

    private let session: URLSession
    private let stateLock = OSAllocatedUnfairLock(initialState: ConnectionState())

    public var onSample: SampleHandler?
    public var onStatus: StatusHandler?
    public var onAck: AckHandler?
    public var onConnectionStateChanged: StateHandler?

    public init(session: URLSession = .shared) {
        self.session = session
    }

    deinit {
        disconnect()
    }

    public var isConnected: Bool {
        stateLock.withLock { $0.connected }
    }

    public func connect(urlString: String) throws {
        guard let url = URL(string: urlString),
              let scheme = url.scheme?.lowercased(),
              scheme == "ws" || scheme == "wss" else {
            throw DirectEspWsError.invalidURL(urlString)
        }

        disconnect()

        let wsTask = session.webSocketTask(with: url)
        wsTask.resume()

        let receiveLoop = Task<Void, Never> { [weak self] in
            await self?.runReceiveLoop(task: wsTask)
        }

        stateLock.withLock { state in
            state.task = wsTask
            state.receiveTask = receiveLoop
            state.connected = true
        }

        if let handler = onConnectionStateChanged {
            Task { await handler(true, nil) }
        }

        // Request an immediate status frame on connect.
        Task { [weak self] in
            try? await self?.sendRawCommand(cmd: "get_status")
        }
    }

    public func disconnect() {
        let (task, receiveTask, waiters) = stateLock.withLock { state -> (URLSessionWebSocketTask?, Task<Void, Never>?, [UUID: (cmd: String, continuation: CheckedContinuation<DeviceAckMsg, Error>)]) in
            let t = state.task
            let r = state.receiveTask
            let w = state.waiters
            state.task = nil
            state.receiveTask = nil
            state.connected = false
            state.waiters.removeAll()
            return (t, r, w)
        }

        receiveTask?.cancel()
        task?.cancel(with: .normalClosure, reason: nil)
        for (_, entry) in waiters {
            entry.continuation.resume(throwing: DirectEspWsError.notConnected)
        }
        if let handler = onConnectionStateChanged {
            Task { await handler(false, nil) }
        }
    }

    @discardableResult
    public func sendCommand(
        cmd: String,
        samples: Int? = nil,
        knownWeightG: Double? = nil,
        offset: Int64? = nil,
        scaleFactor: Double? = nil,
        save: Bool? = nil,
        timeoutSeconds: Double = 5.0
    ) async throws -> DeviceAckMsg {
        let wsTask = stateLock.withLock { $0.task }
        guard let wsTask else {
            throw DirectEspWsError.notConnected
        }

        let payload = try WireProtocol.serializeCommand(
            cmd: cmd,
            samples: samples,
            knownWeightG: knownWeightG,
            offset: offset,
            scaleFactor: scaleFactor,
            save: save
        )

        let waiterId = UUID()
        return try await withCheckedThrowingContinuation { continuation in
            stateLock.withLock { state in
                state.waiters[waiterId] = (cmd: cmd, continuation: continuation)
            }

            wsTask.send(.string(payload)) { [weak self] error in
                if let error {
                    let removed = self?.stateLock.withLock { $0.waiters.removeValue(forKey: waiterId) }
                    removed?.continuation.resume(throwing: error)
                }
            }

            Task.detached { [weak self] in
                try? await Task.sleep(for: .seconds(max(0.1, timeoutSeconds)))
                guard let self else { return }
                let removed = self.stateLock.withLock { $0.waiters.removeValue(forKey: waiterId) }
                removed?.continuation.resume(throwing: DirectEspWsError.commandTimeout)
            }
        }
    }

    private func sendRawCommand(cmd: String) async throws {
        let wsTask = stateLock.withLock { $0.task }
        guard let wsTask else { throw DirectEspWsError.notConnected }
        let payload = try WireProtocol.serializeCommand(cmd: cmd)
        try await wsTask.send(.string(payload))
    }

    private func runReceiveLoop(task: URLSessionWebSocketTask) async {
        while !Task.isCancelled {
            do {
                let message = try await task.receive()
                let text: String?
                switch message {
                case .string(let str):
                    text = str
                case .data(let data):
                    text = String(data: data, encoding: .utf8)
                @unknown default:
                    text = nil
                }
                if let text, let parsed = try? WireProtocol.parseDeviceMessage(text) {
                    await handleParsedMessage(parsed)
                }
            } catch {
                let wasCurrent = stateLock.withLock { state -> Bool in
                    guard state.task === task else { return false }
                    state.connected = false
                    state.task = nil
                    return true
                }
                if wasCurrent, let handler = onConnectionStateChanged {
                    await handler(false, error.localizedDescription)
                }
                break
            }
        }
    }

    private func handleParsedMessage(_ msg: DeviceMessage) async {
        switch msg {
        case .sample(let sample):
            await onSample?(sample)
        case .status(let status):
            await onStatus?(status)
        case .ack(let ack):
            let matched = stateLock.withLock { state -> [CheckedContinuation<DeviceAckMsg, Error>] in
                let keys = state.waiters.filter { $0.value.cmd == ack.cmd }.map(\.key)
                return keys.compactMap { state.waiters.removeValue(forKey: $0)?.continuation }
            }
            for cont in matched {
                cont.resume(returning: ack)
            }
            await onAck?(ack)
        }
    }
}
