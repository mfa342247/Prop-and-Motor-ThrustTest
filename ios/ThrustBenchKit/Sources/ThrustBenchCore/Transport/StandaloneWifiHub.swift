import CryptoKit
import Darwin
import Foundation
import os

public enum StandaloneWifiHubError: Error, LocalizedError, Sendable {
    case socketCreationFailed(Int32)
    case bindFailed(Int32)
    case listenFailed(Int32)
    case notRunning
    case noConnectedDevices
    case commandTimeout
    case stopped

    public var errorDescription: String? {
        switch self {
        case .socketCreationFailed(let code):
            return "Failed to create hub socket (errno \(code))"
        case .bindFailed(let code):
            return "Failed to bind hub port (errno \(code))"
        case .listenFailed(let code):
            return "Failed to listen on hub socket (errno \(code))"
        case .notRunning:
            return "Standalone Wi-Fi hub is not running"
        case .noConnectedDevices:
            return "No ESP8266 devices connected to Wi-Fi hub"
        case .commandTimeout:
            return "Timed out waiting for device ack"
        case .stopped:
            return "Standalone Wi-Fi hub stopped"
        }
    }
}

private final class ClientSocket: @unchecked Sendable {
    let id = UUID()
    private let fd: Int32
    private let writeLock = OSAllocatedUnfairLock()
    private let closedFlag = OSAllocatedUnfairLock(initialState: false)

    init(fd: Int32) {
        self.fd = fd
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
    }

    var rawFd: Int32 { fd }

    func sendAll(_ data: Data) -> Bool {
        writeLock.withLock {
            if closedFlag.withLock({ $0 }) { return false }
            return data.withUnsafeBytes { rawBuf in
                guard let base = rawBuf.baseAddress else { return true }
                var sent = 0
                let total = rawBuf.count
                while sent < total {
                    let n = Darwin.send(fd, base.advanced(by: sent), total - sent, 0)
                    if n <= 0 {
                        return false
                    }
                    sent += n
                }
                return true
            }
        }
    }

    func sendWebSocketFrame(opcode: UInt8, payload: Data) -> Bool {
        var frame = Data()
        frame.append(0x80 | (opcode & 0x0F))
        let count = payload.count
        if count < 126 {
            frame.append(UInt8(count))
        } else if count <= 65535 {
            frame.append(126)
            var len16 = UInt16(count).bigEndian
            frame.append(Data(bytes: &len16, count: 2))
        } else {
            frame.append(127)
            var len64 = UInt64(count).bigEndian
            frame.append(Data(bytes: &len64, count: 8))
        }
        frame.append(payload)
        return sendAll(frame)
    }

    func sendTextFrame(_ text: String) -> Bool {
        guard let data = text.data(using: .utf8) else { return false }
        return sendWebSocketFrame(opcode: 0x1, payload: data)
    }

    func close() {
        let shouldClose = closedFlag.withLock { closed -> Bool in
            if closed { return false }
            closed = true
            return true
        }
        if shouldClose {
            Darwin.shutdown(fd, SHUT_RDWR)
            Darwin.close(fd)
        }
    }
}

private actor HubRegistry {
    struct ClientEntry {
        let socket: ClientSocket
        var deviceId: String?
    }

    struct PendingAckWaiter {
        let id: UUID
        let cmd: String
        let expectedCount: Int
        var acks: [DeviceAckMsg]
        var continuation: CheckedContinuation<[DeviceAckMsg], Error>?
    }

    private var clients: [UUID: ClientEntry] = [:]
    private var deviceStates: [String: DeviceState] = [:]
    private var waiters: [UUID: PendingAckWaiter] = [:]

    func registerClient(_ socket: ClientSocket) {
        clients[socket.id] = ClientEntry(socket: socket, deviceId: nil)
    }

    func associateDevice(clientId: UUID, deviceId: String) {
        clients[clientId]?.deviceId = deviceId
    }

    func unregisterClient(_ clientId: UUID) -> String? {
        let removed = clients.removeValue(forKey: clientId)
        if let devId = removed?.deviceId {
            // Only mark disconnected if no other socket holds this deviceId.
            let stillConnected = clients.values.contains { $0.deviceId == devId }
            if !stillConnected {
                deviceStates[devId]?.connected = false
            }
            return stillConnected ? nil : devId
        }
        return nil
    }

    func updateDeviceFromSample(_ sample: DeviceSampleMsg) {
        let now = Date().timeIntervalSince1970
        var state = deviceStates[sample.deviceId] ?? DeviceState(
            deviceId: sample.deviceId,
            transport: "wifi",
            connected: true
        )
        state.connected = true
        state.transport = "wifi"
        state.lastSeenTs = now
        state.lastSeq = sample.seq
        state.lastRateHz = sample.rateHz
        state.lastThrustG = sample.thrustG
        state.lastThrustN = sample.thrustN
        if let tared = sample.tared {
            state.tared = tared
        }
        deviceStates[sample.deviceId] = state
    }

    func updateDeviceFromStatus(_ status: DeviceStatusMsg) {
        let now = Date().timeIntervalSince1970
        var state = deviceStates[status.deviceId] ?? DeviceState(
            deviceId: status.deviceId,
            transport: status.transport,
            connected: true
        )
        state.connected = true
        state.transport = status.transport
        state.fwVersion = status.fwVersion
        state.offset = status.offset
        state.scaleFactor = status.scaleFactor
        state.tared = status.tared
        state.hx711Ready = status.hx711Ready
        state.rssi = status.rssi
        state.lastSeenTs = now
        deviceStates[status.deviceId] = state
    }

    func updateDeviceFromAck(_ ack: DeviceAckMsg) {
        if var state = deviceStates[ack.deviceId] {
            if let offset = ack.offset { state.offset = offset }
            if let scale = ack.scaleFactor { state.scaleFactor = scale }
            state.lastSeenTs = Date().timeIntervalSince1970
            deviceStates[ack.deviceId] = state
        }
    }

    func connectedDeviceCount() -> Int {
        let identified = Set(clients.values.compactMap(\.deviceId))
        return max(identified.count, clients.count)
    }

    func allDevices() -> [DeviceState] {
        Array(deviceStates.values).sorted { $0.deviceId < $1.deviceId }
    }

    func targetSockets(deviceId: String?) -> [ClientSocket] {
        if let deviceId {
            return clients.values.filter { $0.deviceId == deviceId }.map(\.socket)
        }
        return clients.values.map(\.socket)
    }

    func registerWaiter(
        id: UUID,
        cmd: String,
        expectedCount: Int,
        continuation: CheckedContinuation<[DeviceAckMsg], Error>
    ) {
        waiters[id] = PendingAckWaiter(
            id: id,
            cmd: cmd,
            expectedCount: max(1, expectedCount),
            acks: [],
            continuation: continuation
        )
    }

    func recordAck(_ ack: DeviceAckMsg) {
        updateDeviceFromAck(ack)
        let matchingIds = waiters.values.filter { $0.cmd == ack.cmd }.map(\.id)
        for id in matchingIds {
            guard var waiter = waiters[id] else { continue }
            waiter.acks.append(ack)
            if waiter.acks.count >= waiter.expectedCount {
                let cont = waiter.continuation
                waiter.continuation = nil
                waiters.removeValue(forKey: id)
                cont?.resume(returning: waiter.acks)
            } else {
                waiters[id] = waiter
            }
        }
    }

    func timeoutWaiter(id: UUID) {
        guard var waiter = waiters.removeValue(forKey: id) else { return }
        let cont = waiter.continuation
        waiter.continuation = nil
        if !waiter.acks.isEmpty {
            cont?.resume(returning: waiter.acks)
        } else {
            cont?.resume(throwing: StandaloneWifiHubError.commandTimeout)
        }
    }

    func closeAll() {
        let sockets = clients.values.map(\.socket)
        clients.removeAll()
        for socket in sockets {
            socket.close()
        }
        let pending = waiters.values
        waiters.removeAll()
        for var waiter in pending {
            let cont = waiter.continuation
            waiter.continuation = nil
            cont?.resume(throwing: StandaloneWifiHubError.stopped)
        }
    }
}

public final class StandaloneWifiHub: @unchecked Sendable {
    public typealias SampleHandler = @Sendable (DeviceSampleMsg) async -> Void
    public typealias StatusHandler = @Sendable (DeviceStatusMsg) async -> Void
    public typealias AckHandler = @Sendable (DeviceAckMsg) async -> Void
    public typealias ConnectionHandler = @Sendable (String, Bool) async -> Void
    public typealias IngestHandler = @Sendable (HttpIngestBatch) async -> (accepted: Int, activeRunId: Int64?)
    public typealias ActiveRunIdProvider = @Sendable () async -> Int64?

    private struct LifecycleState {
        var running = false
        var listenFd: Int32 = -1
        var boundPort: UInt16 = 0
    }

    private let lifecycleLock = OSAllocatedUnfairLock(initialState: LifecycleState())
    private let registry = HubRegistry()
    private let acceptQueue = DispatchQueue(label: "thrustbench.wifihub.accept", qos: .userInitiated)
    private let clientQueue = DispatchQueue(label: "thrustbench.wifihub.clients", qos: .userInitiated, attributes: .concurrent)

    public var onSample: SampleHandler?
    public var onStatus: StatusHandler?
    public var onAck: AckHandler?
    public var onDeviceConnectionChanged: ConnectionHandler?
    public var onIngestBatch: IngestHandler?
    public var activeRunIdProvider: ActiveRunIdProvider?

    public init() {}

    deinit {
        stop()
    }

    public var isRunning: Bool {
        lifecycleLock.withLock { $0.running }
    }

    public var port: UInt16 {
        lifecycleLock.withLock { $0.boundPort }
    }

    public func start(port: UInt16 = 8000) throws -> UInt16 {
        let alreadyRunning = lifecycleLock.withLock { state -> UInt16? in
            state.running ? state.boundPort : nil
        }
        if let alreadyRunning {
            return alreadyRunning
        }

        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw StandaloneWifiHubError.socketCreationFailed(errno)
        }

        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: INADDR_ANY.bigEndian)

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            let err = errno
            Darwin.close(fd)
            throw StandaloneWifiHubError.bindFailed(err)
        }

        guard Darwin.listen(fd, 16) == 0 else {
            let err = errno
            Darwin.close(fd)
            throw StandaloneWifiHubError.listenFailed(err)
        }

        var boundAddr = sockaddr_in()
        var addrLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        let actualPort: UInt16
        if withUnsafeMutablePointer(to: &boundAddr, { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.getsockname(fd, sockPtr, &addrLen)
            }
        }) == 0 {
            actualPort = UInt16(bigEndian: boundAddr.sin_port)
        } else {
            actualPort = port
        }

        lifecycleLock.withLock { state in
            state.running = true
            state.listenFd = fd
            state.boundPort = actualPort
        }

        acceptQueue.async { [weak self] in
            self?.runAcceptLoop(listenFd: fd)
        }

        return actualPort
    }

    public func stop() {
        let fdToClose = lifecycleLock.withLock { state -> Int32 in
            let fd = state.listenFd
            state.running = false
            state.listenFd = -1
            return fd
        }
        if fdToClose >= 0 {
            Darwin.shutdown(fdToClose, SHUT_RDWR)
            Darwin.close(fdToClose)
        }
        let reg = self.registry
        Task {
            await reg.closeAll()
        }
    }

    public func connectedDeviceCount() async -> Int {
        await registry.connectedDeviceCount()
    }

    public func connectedDevices() async -> [DeviceState] {
        await registry.allDevices()
    }

    @discardableResult
    public func sendCommand(
        cmd: String,
        samples: Int? = nil,
        knownWeightG: Double? = nil,
        offset: Int64? = nil,
        scaleFactor: Double? = nil,
        save: Bool? = nil,
        deviceId: String? = nil,
        timeoutSeconds: Double = 5.0
    ) async throws -> [DeviceAckMsg] {
        guard isRunning else {
            throw StandaloneWifiHubError.notRunning
        }
        let json = try WireProtocol.serializeCommand(
            cmd: cmd,
            samples: samples,
            knownWeightG: knownWeightG,
            offset: offset,
            scaleFactor: scaleFactor,
            save: save
        )
        let sockets = await registry.targetSockets(deviceId: deviceId)
        guard !sockets.isEmpty else {
            throw StandaloneWifiHubError.noConnectedDevices
        }

        let waiterId = UUID()
        return try await withCheckedThrowingContinuation { continuation in
            Task { [self] in
                await registry.registerWaiter(
                    id: waiterId,
                    cmd: cmd,
                    expectedCount: sockets.count,
                    continuation: continuation
                )
                var sentCount = 0
                for socket in sockets {
                    if socket.sendTextFrame(json) {
                        sentCount += 1
                    }
                }
                if sentCount == 0 {
                    await registry.timeoutWaiter(id: waiterId)
                    return
                }
                Task.detached { [weak self] in
                    try? await Task.sleep(for: .seconds(max(0.1, timeoutSeconds)))
                    await self?.registry.timeoutWaiter(id: waiterId)
                }
            }
        }
    }

    // MARK: - Accept & Connection Handling

    private func runAcceptLoop(listenFd: Int32) {
        while isRunning {
            var clientAddr = sockaddr_in()
            var clientLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let clientFd = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    Darwin.accept(listenFd, sockPtr, &clientLen)
                }
            }
            if clientFd < 0 {
                if errno == EINTR { continue }
                break
            }
            let clientSocket = ClientSocket(fd: clientFd)
            clientQueue.async { [weak self] in
                self?.handleClient(clientSocket)
            }
        }
    }

    private func handleClient(_ socket: ClientSocket) {
        defer { socket.close() }

        guard let (requestData, leftover) = readHTTPHeader(fd: socket.rawFd) else {
            return
        }
        guard let headerText = String(data: requestData, encoding: .utf8) else {
            sendHTTPResponse(socket, status: "400 Bad Request", body: Data("{\"detail\":\"Invalid UTF-8\"}".utf8))
            return
        }

        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return }
        let parts = requestLine.split(separator: " ", maxSplits: 2)
        guard parts.count >= 2 else {
            sendHTTPResponse(socket, status: "400 Bad Request", body: Data())
            return
        }

        let method = String(parts[0]).uppercased()
        let rawTarget = String(parts[1])
        let path = rawTarget.split(separator: "?", maxSplits: 1).first.map(String.init) ?? rawTarget

        var headers: [String: String] = [:]
        for line in lines.dropFirst() where !line.isEmpty {
            if let colon = line.firstIndex(of: ":") {
                let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                headers[key] = value
            }
        }

        if method == "GET",
           path == "/ws/device",
           headers["upgrade"]?.lowercased() == "websocket",
           let wsKey = headers["sec-websocket-key"] {
            let acceptKey = computeWebSocketAccept(wsKey)
            let response =
                "HTTP/1.1 101 Switching Protocols\r\n" +
                "Upgrade: websocket\r\n" +
                "Connection: Upgrade\r\n" +
                "Sec-WebSocket-Accept: \(acceptKey)\r\n\r\n"
            guard socket.sendAll(Data(response.utf8)) else { return }
            runWebSocketLoop(socket: socket, initialBuffer: leftover)
            return
        }

        let contentLength = Int(headers["content-length"] ?? "0") ?? 0
        let body = readHTTPBody(fd: socket.rawFd, initial: leftover, contentLength: contentLength)

        switch (method, path) {
        case ("GET", "/api/v1/health"):
            let payload = runBlockingSync { [self] () -> Data in
                let count = await self.registry.connectedDeviceCount()
                let activeRunId = await self.activeRunIdProvider?()
                let dict: [String: Any] = [
                    "status": "ok",
                    "active_run_id": activeRunId as Any,
                    "connected_devices": count,
                    "serial_connected": false,
                    "simulator_running": false,
                ]
                return (try? JSONSerialization.data(withJSONObject: dict)) ?? Data("{\"status\":\"ok\"}".utf8)
            }
            sendHTTPResponse(socket, status: "200 OK", body: payload)

        case ("POST", "/api/v1/ingest"):
            do {
                let batch = try WireProtocol.parseHttpIngestRequest(body)
                let result = runBlockingSync { [self] () -> (Int, Int64?) in
                    if let handler = self.onIngestBatch {
                        return await handler(batch)
                    }
                    for sample in batch.samples {
                        await self.registry.updateDeviceFromSample(sample)
                        await self.onSample?(sample)
                    }
                    let runId = await self.activeRunIdProvider?()
                    return (batch.samples.count, runId)
                }
                let dict: [String: Any] = [
                    "accepted": result.0,
                    "active_run_id": result.1 as Any,
                ]
                let respData = (try? JSONSerialization.data(withJSONObject: dict)) ?? Data("{\"accepted\":0}".utf8)
                sendHTTPResponse(socket, status: "200 OK", body: respData)
            } catch {
                let errDict: [String: Any] = ["detail": error.localizedDescription]
                let errData = (try? JSONSerialization.data(withJSONObject: errDict)) ?? Data()
                sendHTTPResponse(socket, status: "400 Bad Request", body: errData)
            }

        default:
            sendHTTPResponse(socket, status: "404 Not Found", body: Data("{\"detail\":\"Not found\"}".utf8))
        }
    }

    private func runWebSocketLoop(socket: ClientSocket, initialBuffer: Data) {
        runBlockingSync {
            await self.registry.registerClient(socket)
        }
        defer {
            let disconnectedId = runBlockingSync {
                await self.registry.unregisterClient(socket.id)
            }
            if let disconnectedId, let handler = onDeviceConnectionChanged {
                Task { await handler(disconnectedId, false) }
            }
        }

        var buffer = initialBuffer
        var fragmentedOpcode: UInt8?
        var fragmentedData = Data()

        while isRunning {
            guard let frame = readNextWebSocketFrame(fd: socket.rawFd, buffer: &buffer) else {
                break
            }

            switch frame.opcode {
            case 0x8: // Close
                _ = socket.sendWebSocketFrame(opcode: 0x8, payload: Data())
                return
            case 0x9: // Ping
                _ = socket.sendWebSocketFrame(opcode: 0xA, payload: frame.payload)
            case 0xA: // Pong
                continue
            case 0x1, 0x2, 0x0:
                if frame.opcode != 0x0 {
                    fragmentedOpcode = frame.opcode
                    fragmentedData = frame.payload
                } else {
                    fragmentedData.append(frame.payload)
                }

                if frame.fin {
                    let messageOpcode = fragmentedOpcode ?? frame.opcode
                    let fullPayload = fragmentedData
                    fragmentedOpcode = nil
                    fragmentedData.removeAll(keepingCapacity: false)

                    if messageOpcode == 0x1,
                       let text = String(data: fullPayload, encoding: .utf8) {
                        handleDeviceTextMessage(text, socket: socket)
                    }
                }
            default:
                continue
            }
        }
    }

    private func handleDeviceTextMessage(_ text: String, socket: ClientSocket) {
        guard let msg = try? WireProtocol.parseDeviceMessage(text) else {
            return
        }
        Task {
            switch msg {
            case .sample(let sample):
                await registry.associateDevice(clientId: socket.id, deviceId: sample.deviceId)
                await registry.updateDeviceFromSample(sample)
                await onSample?(sample)

            case .status(let status):
                await registry.associateDevice(clientId: socket.id, deviceId: status.deviceId)
                await registry.updateDeviceFromStatus(status)
                await onStatus?(status)
                await onDeviceConnectionChanged?(status.deviceId, true)

            case .ack(let ack):
                await registry.associateDevice(clientId: socket.id, deviceId: ack.deviceId)
                await registry.recordAck(ack)
                await onAck?(ack)
            }
        }
    }

    // MARK: - Low-Level HTTP & WebSocket Framing

    private func readHTTPHeader(fd: Int32) -> (Data, Data)? {
        var buffer = Data()
        let delimiter = Data("\r\n\r\n".utf8)
        var chunk = [UInt8](repeating: 0, count: 4096)

        while buffer.count < 65536 {
            let n = Darwin.recv(fd, &chunk, chunk.count, 0)
            if n <= 0 { return nil }
            buffer.append(contentsOf: chunk[0..<n])
            if let range = buffer.range(of: delimiter) {
                let headerData = buffer[..<range.lowerBound]
                let leftover = buffer[range.upperBound...]
                return (Data(headerData), Data(leftover))
            }
        }
        return nil
    }

    private func readHTTPBody(fd: Int32, initial: Data, contentLength: Int) -> Data {
        guard contentLength > 0 else { return Data() }
        var body = initial
        var chunk = [UInt8](repeating: 0, count: 4096)
        while body.count < contentLength {
            let remaining = min(chunk.count, contentLength - body.count)
            let n = Darwin.recv(fd, &chunk, remaining, 0)
            if n <= 0 { break }
            body.append(contentsOf: chunk[0..<n])
        }
        if body.count > contentLength {
            return Data(body.prefix(contentLength))
        }
        return body
    }

    private func sendHTTPResponse(_ socket: ClientSocket, status: String, body: Data) {
        let header =
            "HTTP/1.1 \(status)\r\n" +
            "Content-Type: application/json\r\n" +
            "Content-Length: \(body.count)\r\n" +
            "Connection: close\r\n\r\n"
        var full = Data(header.utf8)
        full.append(body)
        _ = socket.sendAll(full)
    }

    private func computeWebSocketAccept(_ key: String) -> String {
        let magic = key.trimmingCharacters(in: .whitespacesAndNewlines) + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
        let digest = Insecure.SHA1.hash(data: Data(magic.utf8))
        return Data(digest).base64EncodedString()
    }

    private struct WSFrame {
        let fin: Bool
        let opcode: UInt8
        let payload: Data
    }

    private func readNextWebSocketFrame(fd: Int32, buffer: inout Data) -> WSFrame? {
        func ensureBytes(_ count: Int) -> Bool {
            var chunk = [UInt8](repeating: 0, count: 4096)
            while buffer.count < count {
                let n = Darwin.recv(fd, &chunk, chunk.count, 0)
                if n <= 0 { return false }
                buffer.append(contentsOf: chunk[0..<n])
            }
            return true
        }

        guard ensureBytes(2) else { return nil }
        let b0 = buffer[buffer.startIndex]
        let b1 = buffer[buffer.index(after: buffer.startIndex)]
        buffer.removeFirst(2)

        let fin = (b0 & 0x80) != 0
        let opcode = b0 & 0x0F
        let masked = (b1 & 0x80) != 0
        let len7 = UInt64(b1 & 0x7F)

        var payloadLen: UInt64 = len7
        if len7 == 126 {
            guard ensureBytes(2) else { return nil }
            let hi = UInt64(buffer[buffer.startIndex])
            let lo = UInt64(buffer[buffer.index(after: buffer.startIndex)])
            buffer.removeFirst(2)
            payloadLen = (hi << 8) | lo
        } else if len7 == 127 {
            guard ensureBytes(8) else { return nil }
            var val: UInt64 = 0
            for byte in buffer.prefix(8) {
                val = (val << 8) | UInt64(byte)
            }
            buffer.removeFirst(8)
            payloadLen = val
        }

        guard payloadLen <= 16 * 1024 * 1024 else { return nil }
        let lengthInt = Int(payloadLen)

        var maskKey = [UInt8](repeating: 0, count: 4)
        if masked {
            guard ensureBytes(4) else { return nil }
            maskKey = Array(buffer.prefix(4))
            buffer.removeFirst(4)
        }

        guard ensureBytes(lengthInt) else { return nil }
        var payload = Data(buffer.prefix(lengthInt))
        buffer.removeFirst(lengthInt)

        if masked && lengthInt > 0 {
            payload.withUnsafeMutableBytes { rawBuf in
                guard let bytes = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return }
                for i in 0..<lengthInt {
                    bytes[i] ^= maskKey[i & 3]
                }
            }
        }

        return WSFrame(fin: fin, opcode: opcode, payload: payload)
    }

    private func runBlockingSync<T: Sendable>(_ work: @escaping @Sendable () async -> T) -> T {
        let semaphore = DispatchSemaphore(value: 0)
        let box = OSAllocatedUnfairLock<T?>(initialState: nil)
        Task.detached {
            let value = await work()
            box.withLock { $0 = value }
            semaphore.signal()
        }
        semaphore.wait()
        return box.withLock { $0! }
    }
}
