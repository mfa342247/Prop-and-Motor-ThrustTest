package com.thrustbench.android.repository

import android.app.Application
import androidx.lifecycle.AndroidViewModel
import com.thrustbench.android.core.model.ConnectionMode
import com.thrustbench.android.core.model.SimulatorProfile
import com.thrustbench.android.core.model.ThrustUnit
import com.thrustbench.android.core.model.TimeUnit
import kotlinx.coroutines.flow.StateFlow

class BenchViewModel(application: Application) : AndroidViewModel(application) {
    private val repository = BenchRepository(application)

    val uiState: StateFlow<BenchUiState> = repository.uiState

    fun setConnectionMode(mode: ConnectionMode) = repository.setConnectionMode(mode)

    fun setRemoteUrl(url: String) = repository.setRemoteUrl(url)

    fun connectRemoteBackend(url: String = uiState.value.remoteUrl) =
        repository.connectRemoteBackend(url)

    fun disconnectRemoteBackend() = repository.disconnectRemoteBackend()

    fun refreshUsbDevices() = repository.refreshUsbDevices()

    fun connectUsbDevice(deviceId: Int? = null) = repository.connectUsbDevice(deviceId)

    fun disconnectUsbDevice() = repository.disconnectUsbDevice()

    fun startWifiHub(port: Int = 8000) = repository.startWifiHub(port)

    fun stopWifiHub() = repository.stopWifiHub()

    fun connectDirectEspWs(url: String) = repository.connectDirectEspWs(url)

    fun disconnectDirectEspWs() = repository.disconnectDirectEspWs()

    fun startSimulator(
        profile: SimulatorProfile = SimulatorProfile.STEP_SWEEP,
        rateHz: Double = 50.0,
        peakThrustG: Double = 1400.0,
        noiseG: Double = 1.5,
        initialThrottle: Double = 0.0,
    ) = repository.startSimulator(profile, rateHz, peakThrustG, noiseG, initialThrottle)

    fun stopSimulator() = repository.stopSimulator()

    fun setSimulatorThrottle(throttle: Double) = repository.setSimulatorThrottle(throttle)

    fun tareDevice(samples: Int = 20) = repository.tareDevice(samples)

    fun calibrateDevice(knownWeightG: Double, samples: Int = 20) =
        repository.calibrateDevice(knownWeightG, samples)

    fun saveCalibrationProfile(
        name: String,
        offset: Long? = null,
        scaleFactor: Double? = null,
        activate: Boolean = true,
    ) = repository.saveCalibrationProfile(name, offset, scaleFactor, activate)

    fun activateCalibrationProfile(profileId: Long) =
        repository.activateCalibrationProfile(profileId)

    fun toggleRecord() = repository.toggleRecord()

    fun selectLive() = repository.selectLive()

    fun selectRun(runId: Long) = repository.selectRun(runId)

    fun deleteRun(runId: Long) = repository.deleteRun(runId)

    fun toggleCompareRun(runId: Long) = repository.toggleCompareRun(runId)

    fun selectFile(sourceId: String) = repository.selectFile(sourceId)

    fun closeFile(sourceId: String) = repository.closeFile(sourceId)

    fun toggleCompareFile(sourceId: String) = repository.toggleCompareFile(sourceId)

    fun openParsedFile(fileName: String, content: String) =
        repository.openParsedFile(fileName, content)

    fun setTimeUnit(unit: TimeUnit) = repository.setTimeUnit(unit)

    fun setThrustUnit(unit: ThrustUnit) = repository.setThrustUnit(unit)

    fun setLiveWindowSec(seconds: Double) = repository.setLiveWindowSec(seconds)

    fun setLiveWindowSec(seconds: Int) = repository.setLiveWindowSec(seconds.toDouble())

    fun setDomainS(startS: Double?, endS: Double?) = repository.setDomainS(startS, endS)

    fun setDomainS(domain: Pair<Double, Double>?) = repository.setDomainS(domain?.first, domain?.second)

    fun updateRunMetadataFields(
        name: String? = null,
        motorName: String? = null,
        propName: String? = null,
        batteryInfo: String? = null,
        notes: String? = null,
    ) = repository.updateRunMetadataFields(name, motorName, propName, batteryInfo, notes)

    fun setUseDynamicColor(enabled: Boolean) = repository.setUseDynamicColor(enabled)

    fun clearSnackbar() = repository.clearSnackbar()

    fun showMessage(message: String) = repository.showMessage(message)

    override fun onCleared() {
        super.onCleared()
        repository.release()
    }
}
