package com.thrustbench.android.repository

import android.content.Context
import com.thrustbench.android.core.formats.GraphFormats
import com.thrustbench.android.core.model.CalibrationProfile
import com.thrustbench.android.core.model.ChartMode
import com.thrustbench.android.core.model.ComputedRunStats
import com.thrustbench.android.core.model.ConnectionMode
import com.thrustbench.android.core.model.DeviceAckMsg
import com.thrustbench.android.core.model.DeviceState
import com.thrustbench.android.core.model.DocumentOrigin
import com.thrustbench.android.core.model.HubStatus
import com.thrustbench.android.core.model.LoadedGraphDocument
import com.thrustbench.android.core.model.RunMetadata
import com.thrustbench.android.core.model.SimulatorProfile
import com.thrustbench.android.core.model.SimulatorStatus
import com.thrustbench.android.core.model.ThrustSample
import com.thrustbench.android.core.model.ThrustUnit
import com.thrustbench.android.core.model.TimeUnit
import com.thrustbench.android.core.model.UsbDeviceSummary
import com.thrustbench.android.core.physics.UnitsAndStats
import com.thrustbench.android.core.storage.ThrustLocalDatabase
import com.thrustbench.android.transport.DeviceMessage
import com.thrustbench.android.transport.DirectEspWsClient
import com.thrustbench.android.transport.LiveWsEvent
import com.thrustbench.android.transport.LocalBenchSimulator
import com.thrustbench.android.transport.NetworkAddressHelper
import com.thrustbench.android.transport.RemoteBackendClient
import com.thrustbench.android.transport.StandaloneWifiHub
import com.thrustbench.android.transport.UsbOtgSerialManager
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import java.time.Instant

data class BenchUiState(
    val connectionMode: ConnectionMode = ConnectionMode.STANDALONE,
    val remoteUrl: String = "http://192.168.1.100:8000",
    val remoteConnected: Boolean = false,
    val remoteError: String? = null,
    val usbDevices: List<UsbDeviceSummary> = emptyList(),
    val usbConnected: Boolean = false,
    val usbConnectedName: String? = null,
    val hubStatus: HubStatus = HubStatus(),
    val directEspConnected: Boolean = false,
    val directEspUrl: String? = null,
    val simulatorStatus: SimulatorStatus = SimulatorStatus(),
    val devices: List<DeviceState> = emptyList(),
    val primaryDevice: DeviceState? = null,
    val activeRun: RunMetadata? = null,
    val isRecording: Boolean = false,
    val runs: List<RunMetadata> = emptyList(),
    val calibrationProfiles: List<CalibrationProfile> = emptyList(),
    val activeCalibration: CalibrationProfile? = null,
    val liveSamples: List<ThrustSample> = emptyList(),
    val recordingSamples: List<ThrustSample> = emptyList(),
    val openedFiles: List<LoadedGraphDocument> = emptyList(),
    val selectedSourceId: String = "live",
    val selectedRunDocument: LoadedGraphDocument? = null,
    val compareSourceId: String? = null,
    val compareDocument: LoadedGraphDocument? = null,
    val displayedSamples: List<ThrustSample> = emptyList(),
    val activeDocument: LoadedGraphDocument? = null,
    val comparisonDocument: LoadedGraphDocument? = null,
    val stats: ComputedRunStats = UnitsAndStats.computeRunStats(emptyList()),
    val chartMode: ChartMode = ChartMode.LIVE,
    val timeUnit: TimeUnit = TimeUnit.SECONDS,
    val thrustUnit: ThrustUnit = ThrustUnit.NEWTONS,
    val liveWindowSec: Double = 30.0,
    val domainStartS: Double? = null,
    val domainEndS: Double? = null,
    val runNameInput: String = "",
    val motorNameInput: String = "",
    val propNameInput: String = "",
    val batteryInfoInput: String = "",
    val notesInput: String = "",
    val useDynamicColor: Boolean = true,
    val busy: Boolean = false,
    val snackbarMessage: String? = null,
    val lastAck: DeviceAckMsg? = null,
) {
    val backendConnected: Boolean
        get() = if (connectionMode == ConnectionMode.REMOTE_BACKEND) {
            remoteConnected
        } else {
            usbConnected || hubStatus.running || directEspConnected || simulatorStatus.running || devices.any { it.connected }
        }
    val usbConnectedDeviceName: String? get() = usbConnectedName
    val directEspWsUrl: String get() = directEspUrl ?: "ws://192.168.4.1:81/ws/device"
    val directEspWsConnected: Boolean get() = directEspConnected
    val profiles: List<CalibrationProfile> get() = calibrationProfiles
    val activeViewKey: String get() = selectedSourceId
    val currentSample: ThrustSample? get() = displayedSamples.lastOrNull()
    val domainS: Pair<Double, Double>?
        get() = if (domainStartS != null && domainEndS != null) domainStartS to domainEndS else null
    val runName: String get() = runNameInput
    val motorName: String get() = motorNameInput
    val propName: String get() = propNameInput
    val batteryInfo: String get() = batteryInfoInput
}

class BenchRepository(context: Context) {
    companion object {
        private const val MAX_LIVE_SAMPLES = 5000
        private const val DB_FLUSH_BATCH_SIZE = 10
    }

    private val appContext = context.applicationContext
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val localDb = ThrustLocalDatabase(appContext)
    private val remoteClient = RemoteBackendClient()

    private val _uiState = MutableStateFlow(BenchUiState())
    val uiState: StateFlow<BenchUiState> = _uiState.asStateFlow()

    private val deviceMap = LinkedHashMap<String, DeviceState>()
    private val liveBuffer = ArrayDeque<ThrustSample>(MAX_LIVE_SAMPLES + 16)
    private val recordingBuffer = ArrayList<ThrustSample>()
    private val pendingDbBatch = ArrayList<ThrustSample>(DB_FLUSH_BATCH_SIZE)

    private var liveT0ServerTs: Double? = null
    private var recT0DeviceMs: Long? = null
    private var recT0ServerTs: Double? = null
    private var recLastDeviceId: String? = null
    private var recLastDeviceMs: Long? = null

    private val usbManager: UsbOtgSerialManager = UsbOtgSerialManager(
        context = appContext,
        onSample = { msg -> ingestStandaloneSample(msg, "serial") },
        onStatus = { msg -> ingestDeviceStatus(msg, "serial") },
        onAck = { ack -> handleAck(ack) },
        onConnectionChanged = { connected, name, error ->
            updateState {
                it.copy(
                    usbConnected = connected,
                    usbConnectedName = name,
                    snackbarMessage = error ?: if (connected) "USB connected: ${name ?: "Device"}" else it.snackbarMessage,
                )
            }
            refreshUsbDevices()
        },
    )

    private val wifiHub: StandaloneWifiHub = StandaloneWifiHub(
        onSample = { msg, transport -> ingestStandaloneSample(msg, transport) },
        onStatus = { msg -> ingestDeviceStatus(msg, "wifi") },
        onAck = { ack -> handleAck(ack) },
        onDeviceCountChanged = { count ->
            updateState { state ->
                state.copy(
                    hubStatus = state.hubStatus.copy(connectedDeviceCount = count),
                )
            }
        },
        activeRunIdProvider = { _uiState.value.activeRun?.id },
    )

    private val directEspClient: DirectEspWsClient = DirectEspWsClient(
        onSample = { msg -> ingestStandaloneSample(msg, "direct-ws") },
        onStatus = { msg -> ingestDeviceStatus(msg, "direct-ws") },
        onAck = { ack -> handleAck(ack) },
        onConnectionChanged = { connected, url, error ->
            updateState {
                it.copy(
                    directEspConnected = connected,
                    directEspUrl = url,
                    snackbarMessage = error ?: if (connected) "Connected to $url" else it.snackbarMessage,
                )
            }
        },
    )

    private val simulator: LocalBenchSimulator = LocalBenchSimulator(
        onSample = { msg -> ingestStandaloneSample(msg, "simulator") },
        onStatus = { msg -> ingestDeviceStatus(msg, "simulator") },
    )

    init {
        refreshLocalLists()
        refreshUsbDevices()
    }

    fun setConnectionMode(mode: ConnectionMode) {
        if (_uiState.value.connectionMode == mode) return
        if (mode == ConnectionMode.STANDALONE) {
            remoteClient.disconnectLiveWs()
            updateState {
                it.copy(
                    connectionMode = mode,
                    remoteConnected = false,
                    remoteError = null,
                    activeRun = null,
                    isRecording = false,
                )
            }
            refreshLocalLists()
        } else {
            simulator.stop()
            updateState {
                it.copy(
                    connectionMode = mode,
                    simulatorStatus = simulator.status(),
                    activeRun = null,
                    isRecording = false,
                )
            }
        }
    }

    fun setRemoteUrl(url: String) {
        updateState { it.copy(remoteUrl = url) }
    }

    fun connectRemoteBackend(url: String) {
        val target = url.trim().ifEmpty { _uiState.value.remoteUrl }
        updateState { it.copy(remoteUrl = target, remoteError = null) }
        remoteClient.connectLiveWs(
            url = target,
            onEvent = ::handleRemoteWsEvent,
            onConnectionChanged = { connected, error ->
                updateState {
                    it.copy(
                        remoteConnected = connected,
                        remoteError = error,
                        snackbarMessage = if (error != null && !connected) "Backend: $error" else it.snackbarMessage,
                    )
                }
                if (connected) {
                    refreshRemoteData()
                }
            },
        )
    }

    fun disconnectRemoteBackend() {
        remoteClient.disconnectLiveWs()
        updateState { it.copy(remoteConnected = false, remoteError = null) }
    }

    fun refreshUsbDevices() {
        val list = usbManager.listDevices()
        updateState { it.copy(usbDevices = list) }
    }

    fun connectUsbDevice(deviceId: Int? = null) {
        usbManager.connect(deviceId)
    }

    fun disconnectUsbDevice() {
        usbManager.disconnect()
    }

    fun startWifiHub(port: Int = 8000) {
        scope.launch {
            runCatching {
                val actualPort = wifiHub.start(port)
                val urls = NetworkAddressHelper.formatDeviceWsUrls(actualPort)
                updateState {
                    it.copy(
                        hubStatus = HubStatus(
                            running = true,
                            port = actualPort,
                            localUrls = urls,
                            connectedDeviceCount = wifiHub.connectedDeviceCount(),
                            lastError = null,
                        ),
                        snackbarMessage = "Wi-Fi Hub listening on port $actualPort",
                    )
                }
            }.onFailure { err ->
                updateState {
                    it.copy(
                        hubStatus = it.hubStatus.copy(
                            running = false,
                            lastError = err.message ?: "Failed to start hub",
                        ),
                        snackbarMessage = err.message ?: "Failed to start Wi-Fi Hub",
                    )
                }
            }
        }
    }

    fun stopWifiHub() {
        wifiHub.stop()
        updateState {
            it.copy(
                hubStatus = HubStatus(running = false, port = it.hubStatus.port),
                snackbarMessage = "Wi-Fi Hub stopped",
            )
        }
    }

    fun connectDirectEspWs(url: String) {
        directEspClient.connect(url)
    }

    fun disconnectDirectEspWs() {
        directEspClient.disconnect()
    }

    fun startSimulator(
        profile: SimulatorProfile = SimulatorProfile.STEP_SWEEP,
        rateHz: Double = 50.0,
        peakThrustG: Double = 1400.0,
        noiseG: Double = 1.5,
        initialThrottle: Double = 0.0,
    ) {
        simulator.start(profile, rateHz, peakThrustG, noiseG, initialThrottle)
        updateState {
            it.copy(
                simulatorStatus = simulator.status(),
                snackbarMessage = "Simulator started (${profile.label})",
            )
        }
    }

    fun stopSimulator() {
        simulator.stop()
        updateState {
            it.copy(
                simulatorStatus = simulator.status(),
                snackbarMessage = "Simulator stopped",
            )
        }
    }

    fun setSimulatorThrottle(throttle: Double) {
        simulator.setThrottle(throttle)
        updateState { it.copy(simulatorStatus = simulator.status()) }
    }

    fun tareDevice(samples: Int = 20) {
        scope.launch {
            if (_uiState.value.connectionMode == ConnectionMode.REMOTE_BACKEND) {
                remoteClient.tareDevice(samples)
                    .onSuccess { acks ->
                        val first = acks.firstOrNull()
                        updateState {
                            it.copy(
                                lastAck = first ?: it.lastAck,
                                snackbarMessage = first?.message ?: "Tare command sent",
                            )
                        }
                    }
                    .onFailure { err ->
                        showMessage("Tare failed: ${err.message}")
                    }
                return@launch
            }

            val ack = when {
                usbManager.isConnected() -> usbManager.sendCommandAndAwaitAck("tare", samples = samples)
                wifiHub.isRunning && wifiHub.connectedDeviceCount() > 0 ->
                    wifiHub.sendCommandAndAwaitAck("tare", samples = samples)
                directEspClient.isConnected() ->
                    directEspClient.sendCommandAndAwaitAck("tare", samples = samples)
                simulator.status().running -> simulator.tare()
                else -> null
            }

            if (ack != null) {
                handleAck(ack)
                showMessage(ack.message.ifBlank { if (ack.ok) "Tare completed" else "Tare failed" })
            } else {
                showMessage("No connected device to tare (timeout)")
            }
        }
    }

    fun calibrateDevice(knownWeightG: Double, samples: Int = 20) {
        if (!knownWeightG.isFinite() || knownWeightG <= 0.0) {
            showMessage("Known weight must be greater than 0 g")
            return
        }
        scope.launch {
            if (_uiState.value.connectionMode == ConnectionMode.REMOTE_BACKEND) {
                remoteClient.calibrateDevice(knownWeightG, samples)
                    .onSuccess { acks ->
                        val first = acks.firstOrNull()
                        updateState {
                            it.copy(
                                lastAck = first ?: it.lastAck,
                                snackbarMessage = first?.message ?: "Calibration command sent",
                            )
                        }
                    }
                    .onFailure { err ->
                        showMessage("Calibration failed: ${err.message}")
                    }
                return@launch
            }

            val ack = when {
                usbManager.isConnected() -> usbManager.sendCommandAndAwaitAck(
                    cmd = "calibrate",
                    samples = samples,
                    knownWeightG = knownWeightG,
                )
                wifiHub.isRunning && wifiHub.connectedDeviceCount() > 0 ->
                    wifiHub.sendCommandAndAwaitAck(
                        cmd = "calibrate",
                        samples = samples,
                        knownWeightG = knownWeightG,
                    )
                directEspClient.isConnected() ->
                    directEspClient.sendCommandAndAwaitAck(
                        cmd = "calibrate",
                        samples = samples,
                        knownWeightG = knownWeightG,
                    )
                simulator.status().running -> simulator.calibrate(knownWeightG)
                else -> null
            }

            if (ack != null) {
                handleAck(ack)
                showMessage(ack.message.ifBlank { if (ack.ok) "Calibration completed" else "Calibration failed" })
            } else {
                showMessage("No connected device to calibrate (timeout)")
            }
        }
    }

    fun saveCalibrationProfile(
        name: String,
        offset: Long? = null,
        scaleFactor: Double? = null,
        activate: Boolean = true,
    ) {
        val primary = _uiState.value.primaryDevice
        val resolvedOffset = offset ?: primary?.offset ?: 838860L
        val resolvedScale = scaleFactor ?: primary?.scaleFactor ?: 420.5
        if (!resolvedScale.isFinite() || resolvedScale == 0.0) {
            showMessage("Scale factor must be non-zero")
            return
        }
        val cleanName = name.trim().ifEmpty { "Profile ${Instant.now()}" }

        scope.launch {
            if (_uiState.value.connectionMode == ConnectionMode.REMOTE_BACKEND) {
                remoteClient.createCalibrationProfile(cleanName, resolvedOffset, resolvedScale, activate)
                    .onSuccess { created ->
                        remoteClient.listCalibrationProfiles().onSuccess { list ->
                            updateState {
                                it.copy(
                                    calibrationProfiles = list,
                                    activeCalibration = if (created.isActive) created else it.activeCalibration,
                                    snackbarMessage = "Saved calibration profile '${created.name}'",
                                )
                            }
                        }
                    }
                    .onFailure { err -> showMessage("Save profile failed: ${err.message}") }
            } else {
                val created = localDb.createCalibrationProfile(cleanName, resolvedOffset, resolvedScale, activate)
                val profiles = localDb.listCalibrationProfiles()
                if (activate) {
                    pushCalibrationToConnectedDevice(created.offset, created.scaleFactor)
                }
                updateState {
                    it.copy(
                        calibrationProfiles = profiles,
                        activeCalibration = profiles.firstOrNull { p -> p.isActive } ?: it.activeCalibration,
                        snackbarMessage = "Saved calibration profile '${created.name}'",
                    )
                }
            }
        }
    }

    fun activateCalibrationProfile(profileId: Long) {
        scope.launch {
            if (_uiState.value.connectionMode == ConnectionMode.REMOTE_BACKEND) {
                remoteClient.activateCalibrationProfile(profileId)
                    .onSuccess { activated ->
                        remoteClient.listCalibrationProfiles().onSuccess { list ->
                            updateState {
                                it.copy(
                                    calibrationProfiles = list,
                                    activeCalibration = activated,
                                    snackbarMessage = "Activated '${activated.name}'",
                                )
                            }
                        }
                    }
                    .onFailure { err -> showMessage("Activate profile failed: ${err.message}") }
            } else {
                val activated = localDb.activateCalibrationProfile(profileId)
                val profiles = localDb.listCalibrationProfiles()
                if (activated != null) {
                    pushCalibrationToConnectedDevice(activated.offset, activated.scaleFactor)
                    updateState {
                        it.copy(
                            calibrationProfiles = profiles,
                            activeCalibration = activated,
                            snackbarMessage = "Activated '${activated.name}'",
                        )
                    }
                }
            }
        }
    }

    private suspend fun pushCalibrationToConnectedDevice(offset: Long, scaleFactor: Double) {
        when {
            usbManager.isConnected() -> usbManager.sendCommandAndAwaitAck(
                cmd = "set_calibration",
                offset = offset,
                scaleFactor = scaleFactor,
                save = true,
            )
            wifiHub.isRunning && wifiHub.connectedDeviceCount() > 0 -> wifiHub.sendCommandAndAwaitAck(
                cmd = "set_calibration",
                offset = offset,
                scaleFactor = scaleFactor,
                save = true,
            )
            directEspClient.isConnected() -> directEspClient.sendCommandAndAwaitAck(
                cmd = "set_calibration",
                offset = offset,
                scaleFactor = scaleFactor,
                save = true,
            )
        }
    }

    fun toggleRecord() {
        val current = _uiState.value
        scope.launch {
            if (current.connectionMode == ConnectionMode.REMOTE_BACKEND) {
                if (current.isRecording) {
                    remoteClient.stopRun()
                        .onSuccess { stopped ->
                            updateState {
                                it.copy(
                                    activeRun = null,
                                    isRecording = false,
                                    snackbarMessage = "Stopped run '${stopped.name}'",
                                )
                            }
                            refreshRemoteData()
                        }
                        .onFailure { err -> showMessage("Stop run failed: ${err.message}") }
                } else {
                    remoteClient.startRun(
                        name = current.runNameInput,
                        motorName = current.motorNameInput,
                        propName = current.propNameInput,
                        batteryInfo = current.batteryInfoInput,
                        notes = current.notesInput,
                    ).onSuccess { started ->
                        synchronized(recordingBuffer) {
                            recordingBuffer.clear()
                        }
                        updateState {
                            it.copy(
                                activeRun = started,
                                isRecording = true,
                                recordingSamples = emptyList(),
                                selectedSourceId = "live",
                                snackbarMessage = "Recording '${started.name}'",
                            )
                        }
                    }.onFailure { err -> showMessage("Start run failed: ${err.message}") }
                }
                return@launch
            }

            // Standalone mode
            if (current.isRecording && current.activeRun?.id != null) {
                val runId = current.activeRun.id
                flushPendingDbSamples(runId)
                val stopped = localDb.stopRun(runId)
                val runs = localDb.listRuns()
                val doc = localDb.getRunDocument(runId)
                updateState {
                    it.copy(
                        activeRun = null,
                        isRecording = false,
                        runs = runs,
                        selectedSourceId = if (doc != null) doc.sourceId else "live",
                        selectedRunDocument = doc ?: it.selectedRunDocument,
                        snackbarMessage = "Saved run '${stopped?.name ?: current.activeRun.name}'",
                    )
                }
            } else {
                val started = localDb.startRun(
                    name = current.runNameInput,
                    motorName = current.motorNameInput,
                    propName = current.propNameInput,
                    batteryInfo = current.batteryInfoInput,
                    notes = current.notesInput,
                )
                synchronized(recordingBuffer) {
                    recordingBuffer.clear()
                    pendingDbBatch.clear()
                    recT0DeviceMs = null
                    recT0ServerTs = null
                    recLastDeviceId = null
                    recLastDeviceMs = null
                }
                updateState {
                    it.copy(
                        activeRun = started,
                        isRecording = true,
                        recordingSamples = emptyList(),
                        selectedSourceId = "live",
                        selectedRunDocument = null,
                        snackbarMessage = "Recording '${started.name}'",
                    )
                }
            }
        }
    }

    fun selectLive() {
        updateState {
            it.copy(
                selectedSourceId = "live",
                selectedRunDocument = null,
                domainStartS = null,
                domainEndS = null,
            )
        }
    }

    fun selectRun(runId: Long) {
        scope.launch {
            val doc = if (_uiState.value.connectionMode == ConnectionMode.REMOTE_BACKEND) {
                remoteClient.getRunExportJson(runId).getOrElse { err ->
                    showMessage("Failed to load run #$runId: ${err.message}")
                    return@launch
                }
            } else {
                localDb.getRunDocument(runId) ?: run {
                    showMessage("Run #$runId not found")
                    return@launch
                }
            }
            updateState {
                it.copy(
                    selectedSourceId = doc.sourceId,
                    selectedRunDocument = doc,
                    domainStartS = null,
                    domainEndS = null,
                )
            }
        }
    }

    fun deleteRun(runId: Long) {
        scope.launch {
            if (_uiState.value.connectionMode == ConnectionMode.REMOTE_BACKEND) {
                remoteClient.deleteRun(runId)
                    .onSuccess {
                        refreshRemoteData()
                        clearDeletedRunSelection("run:$runId")
                    }
                    .onFailure { err -> showMessage("Delete failed: ${err.message}") }
            } else {
                val deleted = localDb.deleteRun(runId)
                if (deleted) {
                    val runs = localDb.listRuns()
                    updateState { it.copy(runs = runs) }
                    clearDeletedRunSelection("run:$runId")
                }
            }
        }
    }

    private fun clearDeletedRunSelection(sourceId: String) {
        updateState { state ->
            state.copy(
                selectedSourceId = if (state.selectedSourceId == sourceId) "live" else state.selectedSourceId,
                selectedRunDocument = if (state.selectedSourceId == sourceId) null else state.selectedRunDocument,
                compareSourceId = if (state.compareSourceId == sourceId) null else state.compareSourceId,
                compareDocument = if (state.compareSourceId == sourceId) null else state.compareDocument,
                snackbarMessage = "Run deleted",
            )
        }
    }

    fun toggleCompareRun(runId: Long) {
        val targetId = "run:$runId"
        if (_uiState.value.compareSourceId == targetId) {
            updateState { it.copy(compareSourceId = null, compareDocument = null) }
            return
        }
        scope.launch {
            val doc = if (_uiState.value.connectionMode == ConnectionMode.REMOTE_BACKEND) {
                remoteClient.getRunExportJson(runId).getOrNull()
            } else {
                localDb.getRunDocument(runId)
            }
            if (doc != null) {
                updateState { it.copy(compareSourceId = targetId, compareDocument = doc) }
            }
        }
    }

    fun selectFile(sourceId: String) {
        val exists = _uiState.value.openedFiles.any { it.sourceId == sourceId }
        if (!exists) return
        updateState {
            it.copy(
                selectedSourceId = sourceId,
                domainStartS = null,
                domainEndS = null,
            )
        }
    }

    fun closeFile(sourceId: String) {
        updateState { state ->
            val remaining = state.openedFiles.filterNot { it.sourceId == sourceId }
            val nextSelected = if (state.selectedSourceId == sourceId) "live" else state.selectedSourceId
            val nextCompare = if (state.compareSourceId == sourceId) null else state.compareSourceId
            state.copy(
                openedFiles = remaining,
                selectedSourceId = nextSelected,
                compareSourceId = nextCompare,
                compareDocument = if (nextCompare == null) null else state.compareDocument,
            )
        }
    }

    fun toggleCompareFile(sourceId: String) {
        val current = _uiState.value
        if (current.compareSourceId == sourceId) {
            updateState { it.copy(compareSourceId = null, compareDocument = null) }
            return
        }
        val doc = current.openedFiles.firstOrNull { it.sourceId == sourceId } ?: return
        updateState { it.copy(compareSourceId = sourceId, compareDocument = doc) }
    }

    fun openParsedFile(fileName: String, content: String) {
        scope.launch {
            runCatching {
                GraphFormats.parseAnyGraphFile(fileName, content)
            }.onSuccess { doc ->
                updateState { state ->
                    val filtered = state.openedFiles.filterNot { it.sourceId == doc.sourceId }
                    state.copy(
                        openedFiles = filtered + doc,
                        selectedSourceId = doc.sourceId,
                        domainStartS = null,
                        domainEndS = null,
                        snackbarMessage = "Opened '${doc.fileName ?: doc.run.name}' (${doc.samples.size} samples)",
                    )
                }
            }.onFailure { err ->
                showMessage("Failed to parse '$fileName': ${err.message}")
            }
        }
    }

    fun setTimeUnit(unit: TimeUnit) {
        updateState { it.copy(timeUnit = unit) }
    }

    fun setThrustUnit(unit: ThrustUnit) {
        updateState { it.copy(thrustUnit = unit) }
    }

    fun setLiveWindowSec(seconds: Double) {
        updateState { it.copy(liveWindowSec = seconds.coerceIn(5.0, 3600.0)) }
    }

    fun setDomainS(startS: Double?, endS: Double?) {
        updateState { it.copy(domainStartS = startS, domainEndS = endS) }
    }

    fun updateRunMetadataFields(
        name: String? = null,
        motorName: String? = null,
        propName: String? = null,
        batteryInfo: String? = null,
        notes: String? = null,
    ) {
        updateState {
            it.copy(
                runNameInput = name ?: it.runNameInput,
                motorNameInput = motorName ?: it.motorNameInput,
                propNameInput = propName ?: it.propNameInput,
                batteryInfoInput = batteryInfo ?: it.batteryInfoInput,
                notesInput = notes ?: it.notesInput,
            )
        }
    }

    fun setUseDynamicColor(enabled: Boolean) {
        updateState { it.copy(useDynamicColor = enabled) }
    }

    fun clearSnackbar() {
        updateState { it.copy(snackbarMessage = null) }
    }

    fun showMessage(message: String) {
        updateState { it.copy(snackbarMessage = message) }
    }

    private fun ingestStandaloneSample(msg: DeviceMessage.Sample, transport: String) {
        if (_uiState.value.connectionMode != ConnectionMode.STANDALONE) return
        val nowSec = System.currentTimeMillis() / 1000.0
        val t0Live = liveT0ServerTs ?: nowSec.also { liveT0ServerTs = it }
        val liveElapsedS = (nowSec - t0Live).coerceAtLeast(0.0)

        val liveSample = ThrustSample(
            seq = msg.seq,
            deviceId = msg.deviceId,
            deviceMs = msg.deviceMs,
            elapsedS = liveElapsedS,
            serverTs = nowSec,
            raw = msg.raw,
            thrustG = msg.thrustG,
            rateHz = msg.rateHz,
            tared = msg.tared,
        )

        synchronized(liveBuffer) {
            liveBuffer.addLast(liveSample)
            while (liveBuffer.size > MAX_LIVE_SAMPLES) {
                liveBuffer.removeFirst()
            }
        }

        synchronized(deviceMap) {
            val prev = deviceMap[msg.deviceId]
            deviceMap[msg.deviceId] = (prev ?: DeviceState(
                deviceId = msg.deviceId,
                transport = transport,
                connected = true,
            )).copy(
                transport = transport,
                connected = true,
                tared = msg.tared ?: prev?.tared,
                lastSeenTs = nowSec,
                lastSeq = msg.seq,
                lastRateHz = msg.rateHz,
                lastThrustG = msg.thrustG,
                lastThrustN = msg.thrustN,
            )
        }

        val currentRun = _uiState.value.activeRun
        var recSnapshot: List<ThrustSample>? = null
        if (_uiState.value.isRecording && currentRun?.id != null) {
            val runId = currentRun.id
            val recSample: ThrustSample
            var toFlush: List<ThrustSample>? = null
            synchronized(recordingBuffer) {
                val elapsedS = computeRecordingElapsedS(msg.deviceId, msg.deviceMs, nowSec)
                recSample = liveSample.copy(elapsedS = elapsedS)
                recordingBuffer.add(recSample)
                pendingDbBatch.add(recSample)
                if (pendingDbBatch.size >= DB_FLUSH_BATCH_SIZE) {
                    toFlush = pendingDbBatch.toList()
                    pendingDbBatch.clear()
                }
                recSnapshot = recordingBuffer.toList()
            }
            if (toFlush != null) {
                val batch = toFlush!!
                scope.launch {
                    localDb.appendSamples(runId, batch)
                }
            }
        }

        val liveSnap = synchronized(liveBuffer) { liveBuffer.toList() }
        val devSnap = synchronized(deviceMap) { deviceMap.values.toList() }

        updateState { state ->
            state.copy(
                liveSamples = liveSnap,
                recordingSamples = recSnapshot ?: state.recordingSamples,
                devices = devSnap,
                primaryDevice = devSnap.firstOrNull(),
                simulatorStatus = if (transport == "simulator") simulator.status() else state.simulatorStatus,
            )
        }
    }

    private fun computeRecordingElapsedS(deviceId: String, deviceMs: Long, serverTs: Double): Double {
        val t0Srv = recT0ServerTs ?: serverTs.also { recT0ServerTs = it }
        val t0Dev = recT0DeviceMs
        val lastDev = recLastDeviceId
        val lastMs = recLastDeviceMs
        return if (t0Dev == null || lastDev == null) {
            recT0DeviceMs = deviceMs
            recLastDeviceId = deviceId
            recLastDeviceMs = deviceMs
            0.0
        } else if (deviceId == lastDev && (lastMs == null || deviceMs >= lastMs || (lastMs - deviceMs) > 0x80000000L)) {
            recLastDeviceMs = deviceMs
            val deltaMs = (deviceMs - t0Dev) and 0xFFFFFFFFL
            deltaMs / 1000.0
        } else {
            recLastDeviceId = deviceId
            recLastDeviceMs = deviceMs
            (serverTs - t0Srv).coerceAtLeast(0.0)
        }
    }

    private fun ingestDeviceStatus(msg: DeviceMessage.Status, transport: String) {
        val nowSec = System.currentTimeMillis() / 1000.0
        synchronized(deviceMap) {
            val prev = deviceMap[msg.deviceId]
            deviceMap[msg.deviceId] = (prev ?: DeviceState(
                deviceId = msg.deviceId,
                transport = msg.transport ?: transport,
                connected = true,
            )).copy(
                transport = msg.transport ?: transport,
                connected = true,
                fwVersion = msg.fwVersion ?: prev?.fwVersion,
                offset = msg.offset ?: prev?.offset,
                scaleFactor = msg.scaleFactor ?: prev?.scaleFactor,
                tared = msg.tared ?: prev?.tared,
                hx711Ready = msg.hx711Ready ?: prev?.hx711Ready,
                rssi = msg.rssi ?: prev?.rssi,
                lastSeenTs = nowSec,
            )
        }
        val devSnap = synchronized(deviceMap) { deviceMap.values.toList() }
        updateState { it.copy(devices = devSnap, primaryDevice = devSnap.firstOrNull()) }
    }

    private fun handleAck(ack: DeviceAckMsg) {
        synchronized(deviceMap) {
            val prev = deviceMap[ack.deviceId]
            if (prev != null) {
                deviceMap[ack.deviceId] = prev.copy(
                    offset = ack.offset ?: prev.offset,
                    scaleFactor = ack.scaleFactor ?: prev.scaleFactor,
                    tared = if (ack.cmd == "tare" && ack.ok) true else prev.tared,
                )
            }
        }
        val devSnap = synchronized(deviceMap) { deviceMap.values.toList() }
        updateState {
            it.copy(
                lastAck = ack,
                devices = devSnap,
                primaryDevice = devSnap.firstOrNull(),
            )
        }
    }

    private fun handleRemoteWsEvent(event: LiveWsEvent) {
        when (event) {
            is LiveWsEvent.Snapshot -> {
                synchronized(liveBuffer) {
                    liveBuffer.clear()
                    event.recentSamples.takeLast(MAX_LIVE_SAMPLES).forEach { liveBuffer.addLast(it) }
                }
                val liveSnap = synchronized(liveBuffer) { liveBuffer.toList() }
                updateState { state ->
                    state.copy(
                        activeRun = event.activeRun,
                        isRecording = event.activeRun?.status == "recording",
                        devices = event.devices,
                        primaryDevice = event.devices.firstOrNull(),
                        activeCalibration = event.activeCalibration,
                        liveSamples = liveSnap,
                        simulatorStatus = state.simulatorStatus.copy(running = event.simulatorRunning),
                    )
                }
            }
            is LiveWsEvent.Sample -> {
                synchronized(liveBuffer) {
                    liveBuffer.addLast(event.sample)
                    while (liveBuffer.size > MAX_LIVE_SAMPLES) {
                        liveBuffer.removeFirst()
                    }
                }
                var recSnap: List<ThrustSample>? = null
                if (event.runId != null && _uiState.value.isRecording) {
                    synchronized(recordingBuffer) {
                        recordingBuffer.add(event.sample)
                        recSnap = recordingBuffer.toList()
                    }
                }
                val liveSnap = synchronized(liveBuffer) { liveBuffer.toList() }
                updateState { state ->
                    state.copy(
                        liveSamples = liveSnap,
                        recordingSamples = recSnap ?: state.recordingSamples,
                    )
                }
            }
            is LiveWsEvent.RunEvent -> {
                when (event.event) {
                    "started" -> {
                        synchronized(recordingBuffer) { recordingBuffer.clear() }
                        updateState {
                            it.copy(
                                activeRun = event.run,
                                isRecording = true,
                                recordingSamples = emptyList(),
                            )
                        }
                    }
                    "stopped" -> {
                        updateState {
                            it.copy(
                                activeRun = null,
                                isRecording = false,
                            )
                        }
                        refreshRemoteData()
                    }
                    "deleted" -> {
                        refreshRemoteData()
                    }
                }
            }
            is LiveWsEvent.DeviceEvent -> {
                if (event.ack != null) {
                    updateState { it.copy(lastAck = event.ack) }
                }
                refreshRemoteData()
            }
        }
    }

    private fun refreshLocalLists() {
        scope.launch {
            val runs = localDb.listRuns()
            val profiles = localDb.listCalibrationProfiles()
            updateState {
                it.copy(
                    runs = runs,
                    calibrationProfiles = profiles,
                    activeCalibration = profiles.firstOrNull { p -> p.isActive },
                )
            }
        }
    }

    private fun refreshRemoteData() {
        scope.launch {
            remoteClient.listRuns().onSuccess { runs ->
                updateState { it.copy(runs = runs) }
            }
            remoteClient.listCalibrationProfiles().onSuccess { profiles ->
                updateState {
                    it.copy(
                        calibrationProfiles = profiles,
                        activeCalibration = profiles.firstOrNull { p -> p.isActive },
                    )
                }
            }
            remoteClient.getStatus().onSuccess { status ->
                updateState {
                    it.copy(
                        activeRun = status.activeRun,
                        isRecording = status.activeRun?.status == "recording",
                        devices = status.devices,
                        primaryDevice = status.devices.firstOrNull(),
                        activeCalibration = status.activeCalibration ?: it.activeCalibration,
                        simulatorStatus = it.simulatorStatus.copy(running = status.simulatorRunning),
                    )
                }
            }
        }
    }

    private fun flushPendingDbSamples(runId: Long) {
        val batch = synchronized(recordingBuffer) {
            val copy = pendingDbBatch.toList()
            pendingDbBatch.clear()
            copy
        }
        if (batch.isNotEmpty()) {
            localDb.appendSamples(runId, batch)
        }
    }

    private fun updateState(transform: (BenchUiState) -> BenchUiState) {
        _uiState.update { prev ->
            recomputeDerived(transform(prev))
        }
    }

    private fun recomputeDerived(state: BenchUiState): BenchUiState {
        val chartMode = when {
            state.selectedSourceId != "live" -> ChartMode.REVIEW
            state.isRecording -> ChartMode.RECORDING
            else -> ChartMode.LIVE
        }

        val activeDoc: LoadedGraphDocument? = when {
            state.selectedSourceId == "live" -> {
                val samples = if (state.isRecording) state.recordingSamples else state.liveSamples
                val runMeta = state.activeRun ?: RunMetadata(
                    name = if (state.isRecording) "Recording" else "Live Stream",
                    status = if (state.isRecording) "recording" else "live",
                )
                LoadedGraphDocument(
                    sourceId = "live",
                    origin = DocumentOrigin.LIVE,
                    run = runMeta,
                    samples = samples,
                )
            }
            state.selectedSourceId.startsWith("run:") -> state.selectedRunDocument
            else -> state.openedFiles.firstOrNull { it.sourceId == state.selectedSourceId }
        }

        val displayed = when (chartMode) {
            ChartMode.LIVE -> {
                val all = state.liveSamples
                val latest = all.lastOrNull()?.elapsedS ?: 0.0
                val minT = (latest - state.liveWindowSec).coerceAtLeast(0.0)
                all.filter { it.elapsedS >= minT }
            }
            ChartMode.RECORDING -> state.recordingSamples
            ChartMode.REVIEW -> activeDoc?.samples ?: emptyList()
        }

        val stats = UnitsAndStats.computeRunStats(displayed)

        return state.copy(
            chartMode = chartMode,
            displayedSamples = displayed,
            activeDocument = activeDoc,
            comparisonDocument = state.compareDocument,
            stats = stats,
        )
    }

    fun release() {
        usbManager.release()
        wifiHub.stop()
        directEspClient.disconnect()
        simulator.stop()
        remoteClient.disconnectLiveWs()
        localDb.close()
        scope.cancel()
    }
}
