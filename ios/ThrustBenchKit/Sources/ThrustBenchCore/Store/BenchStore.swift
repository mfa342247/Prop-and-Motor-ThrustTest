import Foundation
import Observation

@MainActor
@Observable
public final class BenchStore {
    // MARK: - Connection & Transport State

    public var connectionMode: ConnectionMode = .standalone
    public var remoteUrl: String = "http://192.168.1.100:8000"
    public var remoteConnected: Bool = false
    public var remoteError: String? = nil

    public var remoteSerialPorts: [SerialPortInfo] = []
    public var remoteSerialConnected: Bool = false
    public var remoteSerialPort: String? = nil

    public var hubStatus: HubStatus = HubStatus()
    public var directEspUrl: String = RigSettingsCopy.defaultBoardWifiUrl
    public var directEspConnected: Bool = false
    public var simulatorStatus: SimulatorStatus = SimulatorStatus()

    // MARK: - Devices, Runs, Calibration

    public var devices: [DeviceState] = []
    public var activeRun: RunMetadata? = nil
    public var isRecording: Bool { activeRun != nil }

    public var runs: [RunMetadata] = []
    public var calibrationProfiles: [CalibrationProfile] = []
    public var openedFiles: [LoadedGraphDocument] = []

    // MARK: - Selection & Display

    public var selectedSourceId: String = "live"
    public var compareSourceId: String? = nil

    public var displayedSamples: [ThrustSample] = []
    public var activeDocument: LoadedGraphDocument? = nil
    public var comparisonDocument: LoadedGraphDocument? = nil
    public var stats: ComputedRunStats = ComputedRunStats()
    public var currentSample: ThrustSample? = nil

    public var chartMode: ChartMode = .live
    public var timeUnit: TimeUnit = .seconds
    public var thrustUnit: ThrustUnit = .newtons
    public var liveWindowSec: Double = 30.0
    public var domainStartS: Double? = nil
    public var domainEndS: Double? = nil

    // MARK: - Run Form & UI Feedback

    public var runNameInput: String = ""
    public var motorNameInput: String = ""
    public var propNameInput: String = ""
    public var batteryInfoInput: String = ""
    public var bannerMessage: String? = nil
    public var busy: Bool = false

    // MARK: - Private Internals

    private let sqliteStore: ThrustSQLiteStore?
    private let wifiHub = StandaloneWifiHub()
    private let directEspClient = DirectEspWsClient()
    private let localSimulator = LocalBenchSimulator()
    private var remoteClient: RemoteBackendClient?

    private var liveBuffer: [ThrustSample] = []
    private var recordingBuffer: [ThrustSample] = []
    private var liveT0ServerTs: Double? = nil

    private var recT0DeviceMs: Int64? = nil
    private var recT0ServerTs: Double? = nil
    private var recDeviceId: String? = nil
    private var recLastDeviceMs: Int64? = nil

    private var loadedRunCache: [Int64: LoadedGraphDocument] = [:]

    public init(sqlitePath: String? = nil) {
        self.sqliteStore = try? ThrustSQLiteStore(path: sqlitePath)
        wireLocalHandlers()
        reloadLocalDatabaseState()
    }

    // MARK: - Mode Switching

    public func setConnectionMode(_ mode: ConnectionMode) {
        guard connectionMode != mode else { return }
        if connectionMode == .remoteBackend {
            disconnectRemoteBackend()
        } else {
            stopWifiHub()
            disconnectDirectEspWs()
            Task { await stopSimulator() }
        }
        connectionMode = mode
        devices = []
        activeRun = nil
        liveBuffer.removeAll()
        recordingBuffer.removeAll()
        liveT0ServerTs = nil
        currentSample = nil
        if mode == .standalone {
            reloadLocalDatabaseState()
        }
        refreshDisplayedData()
    }

    // MARK: - Remote Backend

    public func connectRemoteBackend() async {
        let trimmed = remoteUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            remoteError = "Backend URL is required"
            showBanner("Enter a valid computer address.")
            return
        }
        remoteUrl = trimmed
        disconnectRemoteBackend()
        busy = true
        remoteError = nil
        defer { busy = false }

        let client = RemoteBackendClient(baseUrl: trimmed)
        self.remoteClient = client

        client.connectLiveWebSocket(
            onEvent: { [weak self] event in
                await self?.handleRemoteLiveEvent(event)
            },
            onConnectionChanged: { [weak self] connected, errorMessage in
                await MainActor.run {
                    self?.remoteConnected = connected
                    self?.remoteError = errorMessage
                }
            }
        )

        do {
            async let statusTask = client.getStatus()
            async let runsTask = client.listRuns()
            async let profilesTask = client.listCalibrationProfiles()
            async let recentTask = client.getLiveRecent(seconds: liveWindowSec)
            async let serialTask = client.listSerialPorts()

            let (status, fetchedRuns, fetchedProfiles, recentSamples, ports) = try await (
                statusTask,
                runsTask,
                profilesTask,
                recentTask,
                serialTask
            )

            remoteConnected = true
            remoteError = nil
            activeRun = status.activeRun
            devices = status.devices
            remoteSerialConnected = status.serial.connected
            remoteSerialPort = status.serial.port
            simulatorStatus = SimulatorStatus(
                running: status.simulator.running,
                profile: status.simulator.profile,
                rateHz: status.simulator.rateHz,
                peakThrustG: status.simulator.peakThrustG,
                noiseG: status.simulator.noiseG,
                targetThrottle: status.simulator.targetThrottle,
                actualThrottle: status.simulator.actualThrottle
            )
            runs = fetchedRuns
            calibrationProfiles = fetchedProfiles
            remoteSerialPorts = ports
            liveBuffer = recentSamples
            currentSample = recentSamples.last
            refreshDisplayedData()
        } catch {
            remoteConnected = false
            remoteError = error.localizedDescription
            showBanner("Could not reach computer: \(error.localizedDescription)")
        }
    }

    public func disconnectRemoteBackend() {
        remoteClient?.disconnectLiveWebSocket()
        remoteClient = nil
        remoteConnected = false
        remoteError = nil
        remoteSerialConnected = false
        remoteSerialPort = nil
    }

    public func refreshRemoteSerialPorts() async {
        guard let client = remoteClient else {
            showBanner("Connect to your computer first.")
            return
        }
        do {
            remoteSerialPorts = try await client.listSerialPorts()
        } catch {
            showBanner("Failed to list serial ports: \(error.localizedDescription)")
        }
    }

    public func connectRemoteSerial(port: String, baud: Int = 115200) async {
        guard let client = remoteClient else {
            showBanner("Connect to your computer first.")
            return
        }
        busy = true
        defer { busy = false }
        do {
            let status = try await client.connectSerial(port: port, baud: baud)
            remoteSerialConnected = status.connected
            remoteSerialPort = status.port
            if let err = status.lastError, !err.isEmpty {
                showBanner(err)
            }
        } catch {
            showBanner("Serial connect failed: \(error.localizedDescription)")
        }
    }

    public func disconnectRemoteSerial() async {
        guard let client = remoteClient else { return }
        busy = true
        defer { busy = false }
        do {
            let status = try await client.disconnectSerial()
            remoteSerialConnected = status.connected
            remoteSerialPort = status.port
        } catch {
            showBanner("Serial disconnect failed: \(error.localizedDescription)")
        }
    }

    // MARK: - Standalone Wi-Fi Hub

    public func startWifiHub(port: UInt16 = 8000) {
        do {
            let boundPort = try wifiHub.start(port: port)
            let urls = NetworkInterfaceHelper.deviceWebSocketURLs(port: boundPort)
            hubStatus = HubStatus(
                running: true,
                port: boundPort,
                localUrls: urls,
                connectedDeviceCount: hubStatus.connectedDeviceCount,
                lastError: nil
            )
            if urls.isEmpty {
                showBanner("Home Wi-Fi / Hotspot listening on port \(boundPort) (join Wi-Fi or enable Hotspot to see address).")
            } else {
                showBanner("Home Wi-Fi / Hotspot listening at \(urls[0])")
            }
        } catch {
            hubStatus = HubStatus(
                running: false,
                port: port,
                localUrls: [],
                connectedDeviceCount: 0,
                lastError: error.localizedDescription
            )
            showBanner("Could not start Home Wi-Fi / Hotspot listener: \(error.localizedDescription)")
        }
    }

    public func stopWifiHub() {
        wifiHub.stop()
        hubStatus = HubStatus(
            running: false,
            port: hubStatus.port,
            localUrls: [],
            connectedDeviceCount: 0,
            lastError: nil
        )
    }

    // MARK: - Direct ESP8266 WebSocket

    public func connectDirectEspWs() {
        do {
            try directEspClient.connect(urlString: directEspUrl)
            directEspConnected = true
        } catch {
            directEspConnected = false
            showBanner("Board's Wi-Fi connection failed: \(error.localizedDescription)")
        }
    }

    public func disconnectDirectEspWs() {
        directEspClient.disconnect()
        directEspConnected = false
    }

    // MARK: - Simulator

    public func startSimulator(profile: SimulatorProfile = .stepSweep, peakThrustG: Double = 1400.0) async {
        if connectionMode == .remoteBackend {
            guard let client = remoteClient else {
                showBanner("Connect to your computer first.")
                return
            }
            busy = true
            defer { busy = false }
            do {
                let status = try await client.startSimulator(profile: profile, peakThrustG: peakThrustG)
                applyRemoteSimulatorStatus(status)
            } catch {
                showBanner("Simulator start failed: \(error.localizedDescription)")
            }
        } else {
            let status = await localSimulator.start(profile: profile, peakThrustG: peakThrustG)
            simulatorStatus = status
            let simDev = await localSimulator.currentDeviceState
            upsertDeviceState(simDev)
        }
    }

    public func stopSimulator() async {
        if connectionMode == .remoteBackend {
            guard let client = remoteClient else { return }
            do {
                let status = try await client.stopSimulator()
                applyRemoteSimulatorStatus(status)
            } catch {
                showBanner("Simulator stop failed: \(error.localizedDescription)")
            }
        } else {
            let status = await localSimulator.stop()
            simulatorStatus = status
            let simDev = await localSimulator.currentDeviceState
            upsertDeviceState(simDev)
        }
    }

    public func setSimulatorThrottle(_ throttle: Double) async {
        if connectionMode == .remoteBackend {
            guard let client = remoteClient else { return }
            do {
                let status = try await client.setSimulatorThrottle(throttle)
                applyRemoteSimulatorStatus(status)
            } catch {
                showBanner("Throttle update failed: \(error.localizedDescription)")
            }
        } else {
            simulatorStatus = await localSimulator.setThrottle(throttle)
        }
    }

    // MARK: - Tare, Calibration, Profiles

    public func tareDevice(samples: Int = 20) async {
        busy = true
        defer { busy = false }
        let clamped = min(max(samples, 1), 200)

        if connectionMode == .remoteBackend {
            guard let client = remoteClient else {
                showBanner("Connect to your computer first.")
                return
            }
            do {
                let res = try await client.tareDevice(samples: clamped)
                showBanner(res.ok ? "Tare completed." : res.message)
            } catch {
                showBanner("Tare failed: \(error.localizedDescription)")
            }
            return
        }

        var handled = false
        if await wifiHub.connectedDeviceCount() > 0 {
            do {
                let acks = try await wifiHub.sendCommand(cmd: "tare", samples: clamped)
                if let first = acks.first {
                    showBanner(first.ok ? "Tare completed (\(first.deviceId))." : first.message)
                }
                handled = true
            } catch {
                showBanner("Wi-Fi hub tare failed: \(error.localizedDescription)")
                return
            }
        }
        if directEspConnected {
            do {
                let ack = try await directEspClient.sendCommand(cmd: "tare", samples: clamped)
                showBanner(ack.ok ? "Tare completed." : ack.message)
                handled = true
            } catch {
                showBanner("Direct ESP tare failed: \(error.localizedDescription)")
                return
            }
        }
        if simulatorStatus.running {
            let ack = await localSimulator.tare()
            showBanner(ack.message)
            handled = true
        }
        if !handled {
            showBanner("No connected device or running simulator to tare.")
        }
    }

    public func calibrateDevice(knownWeightG: Double, samples: Int = 20) async {
        guard knownWeightG.isFinite, knownWeightG > 0 else {
            showBanner("Known calibration weight must be greater than 0 g.")
            return
        }
        busy = true
        defer { busy = false }
        let clamped = min(max(samples, 1), 200)

        if connectionMode == .remoteBackend {
            guard let client = remoteClient else {
                showBanner("Connect to your computer first.")
                return
            }
            do {
                let res = try await client.calibrateDevice(knownWeightG: knownWeightG, samples: clamped)
                showBanner(res.ok ? "Calibration completed." : res.message)
            } catch {
                showBanner("Calibration failed: \(error.localizedDescription)")
            }
            return
        }

        var handled = false
        if await wifiHub.connectedDeviceCount() > 0 {
            do {
                let acks = try await wifiHub.sendCommand(cmd: "calibrate", samples: clamped, knownWeightG: knownWeightG)
                if let first = acks.first {
                    showBanner(first.ok ? "Calibration completed." : first.message)
                }
                handled = true
            } catch {
                showBanner("Home Wi-Fi / Hotspot calibration failed: \(error.localizedDescription)")
                return
            }
        }
        if directEspConnected {
            do {
                let ack = try await directEspClient.sendCommand(cmd: "calibrate", samples: clamped, knownWeightG: knownWeightG)
                showBanner(ack.ok ? "Calibration completed." : ack.message)
                handled = true
            } catch {
                showBanner("Board's Wi-Fi calibration failed: \(error.localizedDescription)")
                return
            }
        }
        if simulatorStatus.running {
            let ack = await localSimulator.calibrate(knownWeightG: knownWeightG)
            showBanner(ack.message)
            handled = true
        }
        if !handled {
            showBanner("No connected device or running simulator to calibrate.")
        }
    }

    public func saveCalibrationProfile(name: String) async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            showBanner("Profile name is required.")
            return
        }
        let dev = devices.first(where: { $0.offset != nil && $0.scaleFactor != nil })
        let offset = dev?.offset ?? 838860
        let scaleFactor = dev?.scaleFactor ?? 420.5

        if connectionMode == .remoteBackend {
            guard let client = remoteClient else {
                showBanner("Connect to your computer first.")
                return
            }
            do {
                let profile = try await client.createCalibrationProfile(
                    name: trimmed,
                    offset: offset,
                    scaleFactor: scaleFactor,
                    activate: true
                )
                calibrationProfiles = try await client.listCalibrationProfiles()
                showBanner("Saved calibration profile \"\(profile.name)\".")
            } catch {
                showBanner("Save profile failed: \(error.localizedDescription)")
            }
        } else if let sqliteStore {
            do {
                let profile = try sqliteStore.createCalibrationProfile(
                    name: trimmed,
                    offset: offset,
                    scaleFactor: scaleFactor,
                    activate: true
                )
                calibrationProfiles = try sqliteStore.listCalibrationProfiles()
                showBanner("Saved calibration profile \"\(profile.name)\".")
            } catch {
                showBanner("Save profile failed: \(error.localizedDescription)")
            }
        }
    }

    public func activateCalibrationProfile(id: Int64) async {
        if connectionMode == .remoteBackend {
            guard let client = remoteClient else { return }
            do {
                let profile = try await client.activateCalibrationProfile(profileId: id)
                calibrationProfiles = try await client.listCalibrationProfiles()
                showBanner("Activated \"\(profile.name)\".")
            } catch {
                showBanner("Activate profile failed: \(error.localizedDescription)")
            }
        } else if let sqliteStore {
            do {
                guard let profile = try sqliteStore.activateCalibrationProfile(id: id) else { return }
                calibrationProfiles = try sqliteStore.listCalibrationProfiles()
                await localSimulator.applyCalibration(offset: profile.offset, scaleFactor: profile.scaleFactor)
                if await wifiHub.connectedDeviceCount() > 0 {
                    _ = try? await wifiHub.sendCommand(
                        cmd: "set_calibration",
                        offset: profile.offset,
                        scaleFactor: profile.scaleFactor,
                        save: true
                    )
                }
                if directEspConnected {
                    _ = try? await directEspClient.sendCommand(
                        cmd: "set_calibration",
                        offset: profile.offset,
                        scaleFactor: profile.scaleFactor,
                        save: true
                    )
                }
                showBanner("Activated \"\(profile.name)\".")
            } catch {
                showBanner("Activate profile failed: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Recording

    public func toggleRecord() async {
        busy = true
        defer { busy = false }

        if connectionMode == .remoteBackend {
            guard let client = remoteClient else {
                showBanner("Connect to your computer first.")
                return
            }
            do {
                if isRecording {
                    let stopped = try await client.stopRun()
                    activeRun = nil
                    runs = try await client.listRuns()
                    if let runId = stopped.id {
                        await selectRun(id: runId)
                    }
                } else {
                    let name = resolvedRunName()
                    let started = try await client.startRun(
                        name: name,
                        motorName: motorNameInput,
                        propName: propNameInput,
                        batteryInfo: batteryInfoInput
                    )
                    activeRun = started
                    recordingBuffer.removeAll()
                    selectedSourceId = "live"
                    refreshDisplayedData()
                }
            } catch {
                showBanner("Recording action failed: \(error.localizedDescription)")
            }
            return
        }

        guard let sqliteStore else {
            showBanner("SQLite store unavailable.")
            return
        }

        do {
            if let currentRun = activeRun, let runId = currentRun.id {
                let finalized = try sqliteStore.stopRun(runId: runId)
                activeRun = nil
                resetRecordingTimebase()
                runs = try sqliteStore.listRuns()
                if let finalizedId = finalized?.id {
                    loadedRunCache.removeValue(forKey: finalizedId)
                    await selectRun(id: finalizedId)
                } else {
                    refreshDisplayedData()
                }
            } else {
                let name = resolvedRunName()
                let started = try sqliteStore.startRun(
                    name: name,
                    motorName: motorNameInput,
                    propName: propNameInput,
                    batteryInfo: batteryInfoInput,
                    notes: ""
                )
                activeRun = started
                recordingBuffer.removeAll()
                resetRecordingTimebase()
                selectedSourceId = "live"
                refreshDisplayedData()
            }
        } catch {
            showBanner("Recording failed: \(error.localizedDescription)")
        }
    }

    // MARK: - Selection, Runs, Files, Comparison

    public func selectLive() {
        selectedSourceId = "live"
        resetDomain()
        refreshDisplayedData()
    }

    public func selectRun(id: Int64) async {
        selectedSourceId = "run:\(id)"
        resetDomain()
        if loadedRunCache[id] == nil {
            await loadRunDocument(id: id)
        }
        refreshDisplayedData()
    }

    public func deleteRun(id: Int64) async {
        if connectionMode == .remoteBackend {
            guard let client = remoteClient else { return }
            do {
                try await client.deleteRun(runId: id)
                runs.removeAll { $0.id == id }
                loadedRunCache.removeValue(forKey: id)
            } catch {
                showBanner("Delete run failed: \(error.localizedDescription)")
                return
            }
        } else if let sqliteStore {
            do {
                _ = try sqliteStore.deleteRun(id: id)
                runs.removeAll { $0.id == id }
                loadedRunCache.removeValue(forKey: id)
            } catch {
                showBanner("Delete run failed: \(error.localizedDescription)")
                return
            }
        }

        if selectedSourceId == "run:\(id)" {
            selectedSourceId = "live"
        }
        if compareSourceId == "run:\(id)" {
            compareSourceId = nil
        }
        refreshDisplayedData()
    }

    public func toggleCompareRun(id: Int64) async {
        let source = "run:\(id)"
        if compareSourceId == source {
            compareSourceId = nil
        } else {
            if loadedRunCache[id] == nil {
                await loadRunDocument(id: id)
            }
            compareSourceId = source
        }
        refreshDisplayedData()
    }

    public func selectFile(sourceId: String) {
        selectedSourceId = sourceId
        resetDomain()
        refreshDisplayedData()
    }

    public func closeFile(sourceId: String) {
        openedFiles.removeAll { $0.sourceId == sourceId }
        if selectedSourceId == sourceId {
            selectedSourceId = "live"
        }
        if compareSourceId == sourceId {
            compareSourceId = nil
        }
        refreshDisplayedData()
    }

    public func toggleCompareFile(sourceId: String) {
        if compareSourceId == sourceId {
            compareSourceId = nil
        } else {
            compareSourceId = sourceId
        }
        refreshDisplayedData()
    }

    public func openParsedFile(fileName: String, content: String) {
        do {
            var doc = try GraphFormats.parseAnyGraphFile(fileName: fileName, content: content)
            let uniqueId = "file:\(fileName):\(UUID().uuidString.prefix(6))"
            doc.sourceId = uniqueId
            openedFiles.insert(doc, at: 0)
            selectedSourceId = uniqueId
            resetDomain()
            refreshDisplayedData()
        } catch {
            showBanner("Failed to open \(fileName): \(error.localizedDescription)")
        }
    }

    public func openFileURL(_ url: URL) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }
        do {
            let content = try String(contentsOf: url, encoding: .utf8)
            openParsedFile(fileName: url.lastPathComponent, content: content)
        } catch {
            showBanner("Could not read \(url.lastPathComponent): \(error.localizedDescription)")
        }
    }

    // MARK: - Domain & Banner

    public func setDomain(startS: Double?, endS: Double?) {
        domainStartS = startS
        domainEndS = endS
    }

    public func resetDomain() {
        domainStartS = nil
        domainEndS = nil
    }

    public func clearBanner() {
        bannerMessage = nil
    }

    public func showBanner(_ message: String) {
        bannerMessage = message
    }

    // MARK: - Private Helpers

    private func wireLocalHandlers() {
        wifiHub.onSample = { [weak self] msg in
            await self?.ingestDeviceSample(msg)
        }
        wifiHub.onStatus = { [weak self] status in
            await self?.handleDeviceStatus(status)
        }
        wifiHub.onAck = { [weak self] ack in
            await self?.handleDeviceAck(ack)
        }
        wifiHub.onDeviceConnectionChanged = { [weak self] deviceId, connected in
            await self?.handleDeviceConnection(deviceId: deviceId, connected: connected)
        }
        wifiHub.activeRunIdProvider = { [weak self] in
            await MainActor.run { self?.activeRun?.id }
        }
        wifiHub.onIngestBatch = { [weak self] batch in
            guard let self else { return (0, nil) }
            for sample in batch.samples {
                await self.ingestDeviceSample(sample)
            }
            let runId = await MainActor.run { self.activeRun?.id }
            return (batch.samples.count, runId)
        }

        directEspClient.onSample = { [weak self] msg in
            await self?.ingestDeviceSample(msg)
        }
        directEspClient.onStatus = { [weak self] status in
            await self?.handleDeviceStatus(status)
        }
        directEspClient.onAck = { [weak self] ack in
            await self?.handleDeviceAck(ack)
        }
        directEspClient.onConnectionStateChanged = { [weak self] connected, errorMessage in
            await MainActor.run {
                self?.directEspConnected = connected
                if let errorMessage, !connected {
                    self?.showBanner("Board's Wi-Fi disconnected: \(errorMessage)")
                }
            }
        }

        Task { [weak self] in
            guard let self else { return }
            await self.localSimulator.setHandlers(
                onSample: { [weak self] msg in
                    await self?.ingestDeviceSample(msg)
                },
                onStatusChanged: { [weak self] status in
                    await MainActor.run {
                        self?.simulatorStatus = status
                    }
                }
            )
        }
    }

    private func reloadLocalDatabaseState() {
        guard let sqliteStore else { return }
        runs = (try? sqliteStore.listRuns()) ?? []
        calibrationProfiles = (try? sqliteStore.listCalibrationProfiles()) ?? []
    }

    private func loadRunDocument(id: Int64) async {
        if connectionMode == .remoteBackend {
            guard let client = remoteClient else { return }
            do {
                let doc = try await client.getRunExportJson(runId: id)
                loadedRunCache[id] = doc
            } catch {
                showBanner("Failed to load run #\(id): \(error.localizedDescription)")
            }
        } else if let sqliteStore {
            do {
                if let doc = try sqliteStore.runDocument(id: id) {
                    loadedRunCache[id] = doc
                }
            } catch {
                showBanner("Failed to load run #\(id): \(error.localizedDescription)")
            }
        }
    }

    private func ingestDeviceSample(_ msg: DeviceSampleMsg) {
        let now = Date().timeIntervalSince1970
        if liveT0ServerTs == nil {
            liveT0ServerTs = now
        }
        let liveElapsed = max(0.0, now - (liveT0ServerTs ?? now))

        let liveSample = ThrustSample(
            seq: msg.seq,
            deviceId: msg.deviceId,
            deviceMs: msg.deviceMs,
            elapsedS: liveElapsed,
            serverTs: now,
            raw: msg.raw,
            thrustG: msg.thrustG,
            rateHz: msg.rateHz,
            tared: msg.tared
        )

        liveBuffer.append(liveSample)
        if liveBuffer.count > 5000 {
            liveBuffer.removeFirst(liveBuffer.count - 5000)
        }
        currentSample = liveSample

        var dev = devices.first(where: { $0.deviceId == msg.deviceId }) ?? DeviceState(
            deviceId: msg.deviceId,
            transport: msg.deviceId.hasPrefix("sim") ? "simulator" : "wifi",
            connected: true
        )
        dev.connected = true
        dev.lastSeenTs = now
        dev.lastSeq = msg.seq
        dev.lastRateHz = msg.rateHz
        dev.lastThrustG = msg.thrustG
        dev.lastThrustN = msg.thrustN
        if let tared = msg.tared { dev.tared = tared }
        upsertDeviceState(dev)

        if let run = activeRun, let runId = run.id {
            let recElapsed = computeRecordingElapsed(deviceId: msg.deviceId, deviceMs: msg.deviceMs, serverTs: now)
            var recSample = liveSample
            recSample.elapsedS = recElapsed
            recordingBuffer.append(recSample)
            try? sqliteStore?.appendSamples(runId: runId, samples: [recSample])
        }

        if selectedSourceId == "live" {
            refreshDisplayedData()
        }
    }

    private func computeRecordingElapsed(deviceId: String, deviceMs: Int64, serverTs: Double) -> Double {
        if recT0ServerTs == nil {
            recT0ServerTs = serverTs
            recT0DeviceMs = deviceMs
            recDeviceId = deviceId
            recLastDeviceMs = deviceMs
            return 0.0
        }

        if recDeviceId == deviceId, let t0Ms = recT0DeviceMs, let lastMs = recLastDeviceMs {
            if deviceMs >= lastMs {
                recLastDeviceMs = deviceMs
                return Double(deviceMs - t0Ms) / 1000.0
            }
            // Handle uint32 rollover (~49.7 days) vs reboot
            if lastMs - deviceMs > 0x8000_0000 {
                let unwrapped = deviceMs + 0x1_0000_0000
                recLastDeviceMs = unwrapped
                return Double(unwrapped - t0Ms) / 1000.0
            }
        }

        recDeviceId = nil
        return max(0.0, serverTs - (recT0ServerTs ?? serverTs))
    }

    private func resetRecordingTimebase() {
        recT0DeviceMs = nil
        recT0ServerTs = nil
        recDeviceId = nil
        recLastDeviceMs = nil
    }

    private func handleDeviceStatus(_ status: DeviceStatusMsg) {
        var dev = devices.first(where: { $0.deviceId == status.deviceId }) ?? DeviceState(
            deviceId: status.deviceId,
            transport: status.transport,
            connected: true
        )
        dev.connected = true
        dev.transport = status.transport
        dev.fwVersion = status.fwVersion
        dev.offset = status.offset
        dev.scaleFactor = status.scaleFactor
        dev.tared = status.tared
        dev.hx711Ready = status.hx711Ready
        dev.rssi = status.rssi
        dev.lastSeenTs = Date().timeIntervalSince1970
        upsertDeviceState(dev)
    }

    private func handleDeviceAck(_ ack: DeviceAckMsg) {
        if var dev = devices.first(where: { $0.deviceId == ack.deviceId }) {
            if let offset = ack.offset { dev.offset = offset }
            if let scale = ack.scaleFactor { dev.scaleFactor = scale }
            dev.lastSeenTs = Date().timeIntervalSince1970
            upsertDeviceState(dev)
        }
    }

    private func handleDeviceConnection(deviceId: String, connected: Bool) {
        if var dev = devices.first(where: { $0.deviceId == deviceId }) {
            dev.connected = connected
            upsertDeviceState(dev)
        }
        let connectedCount = devices.filter(\.connected).count
        hubStatus.connectedDeviceCount = connectedCount
    }

    private func upsertDeviceState(_ state: DeviceState) {
        if let idx = devices.firstIndex(where: { $0.deviceId == state.deviceId }) {
            devices[idx] = state
        } else {
            devices.append(state)
            devices.sort { $0.deviceId < $1.deviceId }
        }
    }

    private func handleRemoteLiveEvent(_ event: LiveWsEvent) {
        switch event {
        case .snapshot(let snap):
            activeRun = snap.activeRun
            devices = snap.devices
            if let serial = snap.serial {
                remoteSerialConnected = serial.connected
                remoteSerialPort = serial.port
            }
            if let sim = snap.simulator {
                applyRemoteSimulatorStatus(sim)
            }
            liveBuffer = snap.recentSamples
            currentSample = snap.recentSamples.last
            if selectedSourceId == "live" {
                refreshDisplayedData()
            }

        case .sample(let runId, let sample):
            liveBuffer.append(sample)
            if liveBuffer.count > 5000 {
                liveBuffer.removeFirst(liveBuffer.count - 5000)
            }
            if runId != nil && isRecording {
                recordingBuffer.append(sample)
            }
            currentSample = sample
            if selectedSourceId == "live" {
                refreshDisplayedData()
            }

        case .runEvent(let kind, let run):
            switch kind {
            case "started":
                activeRun = run
                recordingBuffer.removeAll()
                selectedSourceId = "live"
            case "stopped":
                activeRun = nil
                if let idx = runs.firstIndex(where: { $0.id == run.id }) {
                    runs[idx] = run
                } else {
                    runs.insert(run, at: 0)
                }
                if let id = run.id {
                    loadedRunCache.removeValue(forKey: id)
                }
            case "deleted":
                runs.removeAll { $0.id == run.id }
                if let id = run.id {
                    loadedRunCache.removeValue(forKey: id)
                }
            default:
                break
            }
            refreshDisplayedData()

        case .deviceEvent(let kind, let deviceId, let device, let status, let ack, let serial, let sim):
            if let device {
                upsertDeviceState(device)
            } else if kind == "disconnected", let deviceId,
                      var existing = devices.first(where: { $0.deviceId == deviceId }) {
                existing.connected = false
                upsertDeviceState(existing)
            }
            if let status { handleDeviceStatus(status) }
            if let ack { handleDeviceAck(ack) }
            if let serial {
                remoteSerialConnected = serial.connected
                remoteSerialPort = serial.port
            }
            if let sim {
                applyRemoteSimulatorStatus(sim)
            }
        }
    }

    private func applyRemoteSimulatorStatus(_ sim: RemoteSimulatorStatus) {
        simulatorStatus = SimulatorStatus(
            running: sim.running,
            profile: sim.profile,
            rateHz: sim.rateHz,
            peakThrustG: sim.peakThrustG,
            noiseG: sim.noiseG,
            targetThrottle: sim.targetThrottle,
            actualThrottle: sim.actualThrottle
        )
    }

    private func resolvedRunName() -> String {
        let trimmed = runNameInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        let parts = [motorNameInput, propNameInput]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !parts.isEmpty { return parts.joined(separator: " ") }
        return "Run \(Date().formatted(date: .abbreviated, time: .shortened))"
    }

    private func refreshDisplayedData() {
        if selectedSourceId == "live" {
            activeDocument = nil
            if isRecording {
                chartMode = .recording
                displayedSamples = recordingBuffer
            } else {
                chartMode = .live
                let latestTs = liveBuffer.last?.elapsedS ?? 0
                let cutoff = latestTs - liveWindowSec
                displayedSamples = liveBuffer.filter { $0.elapsedS >= cutoff }
            }
        } else if selectedSourceId.hasPrefix("run:"),
                  let id = Int64(selectedSourceId.dropFirst(4)),
                  let doc = loadedRunCache[id] {
            chartMode = .review
            activeDocument = doc
            displayedSamples = doc.samples
        } else if let fileDoc = openedFiles.first(where: { $0.sourceId == selectedSourceId }) {
            chartMode = .review
            activeDocument = fileDoc
            displayedSamples = fileDoc.samples
        } else {
            chartMode = .live
            activeDocument = nil
            displayedSamples = []
        }

        if let cmpId = compareSourceId {
            if cmpId.hasPrefix("run:"), let id = Int64(cmpId.dropFirst(4)) {
                comparisonDocument = loadedRunCache[id]
            } else {
                comparisonDocument = openedFiles.first(where: { $0.sourceId == cmpId })
            }
        } else {
            comparisonDocument = nil
        }

        stats = UnitsAndStats.computeRunStats(displayedSamples)
    }
}
