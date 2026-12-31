package com.thrustbench.android.transport

import com.thrustbench.android.core.model.DeviceAckMsg
import com.thrustbench.android.core.model.SimulatorProfile
import com.thrustbench.android.core.model.SimulatorStatus
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.pow
import kotlin.math.roundToLong
import kotlin.math.sin
import kotlin.random.Random

class LocalBenchSimulator(
    private val onSample: (DeviceMessage.Sample) -> Unit = {},
    private val onStatus: (DeviceMessage.Status) -> Unit = {},
) {
    companion object {
        private const val DEVICE_ID = "sim-thrust-01"
        private const val GF_TO_N = 0.00980665
        private const val DEFAULT_RATE_HZ = 50.0
    }

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private var loopJob: Job? = null

    @Volatile
    private var running: Boolean = false

    @Volatile
    private var profile: SimulatorProfile = SimulatorProfile.STEP_SWEEP

    @Volatile
    private var rateHz: Double = DEFAULT_RATE_HZ

    @Volatile
    private var peakThrustG: Double = 1400.0

    @Volatile
    private var noiseG: Double = 1.5

    @Volatile
    private var targetThrottle: Double = 0.0

    @Volatile
    private var actualThrottle: Double = 0.0

    @Volatile
    private var offset: Long = 838860L

    @Volatile
    private var scaleFactor: Double = 420.5

    @Volatile
    private var tared: Boolean = true

    @Volatile
    private var tareBiasG: Double = 0.0

    private var seq: Long = 0L
    private var simStartMs: Long = 0L

    fun start(
        profile: SimulatorProfile = SimulatorProfile.STEP_SWEEP,
        rateHz: Double = DEFAULT_RATE_HZ,
        peakThrustG: Double = 1400.0,
        noiseG: Double = 1.5,
        initialThrottle: Double = 0.0,
    ) {
        stop()
        this.profile = profile
        this.rateHz = rateHz.coerceIn(5.0, 200.0)
        this.peakThrustG = peakThrustG.coerceAtLeast(50.0)
        this.noiseG = noiseG.coerceAtLeast(0.0)
        this.targetThrottle = initialThrottle.coerceIn(0.0, 1.0)
        this.actualThrottle = this.targetThrottle
        this.running = true
        this.simStartMs = System.currentTimeMillis()

        onStatus(currentStatusMsg())

        val periodMs = (1000.0 / this.rateHz).roundToLong().coerceAtLeast(5L)
        loopJob = scope.launch {
            while (isActive && running) {
                val nowMs = System.currentTimeMillis()
                val elapsedS = (nowMs - simStartMs) / 1000.0

                targetThrottle = when (this@LocalBenchSimulator.profile) {
                    SimulatorProfile.STEP_SWEEP -> computeStepSweep(elapsedS)
                    SimulatorProfile.RAMP_HOLD -> computeRampHold(elapsedS)
                    SimulatorProfile.MANUAL_THROTTLE -> this@LocalBenchSimulator.targetThrottle
                }

                // First-order motor/ESC spool dynamics
                val dt = periodMs / 1000.0
                val tau = 0.22
                val alpha = (dt / (tau + dt)).coerceIn(0.02, 0.95)
                actualThrottle += (targetThrottle - actualThrottle) * alpha

                val idealThrustG = actualThrottle.coerceIn(0.0, 1.0).pow(1.65) * this@LocalBenchSimulator.peakThrustG
                val gaussianNoise = nextGaussian() * this@LocalBenchSimulator.noiseG
                val thrustG = max(-20.0, idealThrustG + gaussianNoise - tareBiasG)
                val thrustN = thrustG * GF_TO_N
                val raw = offset + (thrustG * scaleFactor).roundToLong()

                seq += 1L
                onSample(
                    DeviceMessage.Sample(
                        deviceId = DEVICE_ID,
                        seq = seq,
                        deviceMs = nowMs - simStartMs,
                        raw = raw,
                        thrustG = thrustG,
                        thrustN = thrustN,
                        rateHz = this@LocalBenchSimulator.rateHz,
                        tared = tared,
                    ),
                )
                delay(periodMs)
            }
        }
    }

    fun stop() {
        running = false
        loopJob?.cancel()
        loopJob = null
    }

    fun setThrottle(throttle: Double) {
        targetThrottle = throttle.coerceIn(0.0, 1.0)
    }

    fun tare(): DeviceAckMsg {
        val currentThrustG = actualThrottle.coerceIn(0.0, 1.0).pow(1.65) * peakThrustG
        offset += (currentThrustG * scaleFactor).roundToLong()
        tareBiasG = currentThrustG
        tared = true
        onStatus(currentStatusMsg())
        return DeviceAckMsg(
            deviceId = DEVICE_ID,
            cmd = "tare",
            ok = true,
            offset = offset,
            scaleFactor = scaleFactor,
            message = "Simulator tare completed",
        )
    }

    fun calibrate(knownWeightG: Double): DeviceAckMsg {
        if (!knownWeightG.isFinite() || knownWeightG <= 0.0) {
            return DeviceAckMsg(
                deviceId = DEVICE_ID,
                cmd = "calibrate",
                ok = false,
                offset = offset,
                scaleFactor = scaleFactor,
                message = "known_weight_g must be > 0",
            )
        }
        tared = true
        onStatus(currentStatusMsg())
        return DeviceAckMsg(
            deviceId = DEVICE_ID,
            cmd = "calibrate",
            ok = true,
            offset = offset,
            scaleFactor = scaleFactor,
            message = "Simulator calibrated at ${knownWeightG}g",
        )
    }

    fun status(): SimulatorStatus = SimulatorStatus(
        running = running,
        profile = profile,
        rateHz = rateHz,
        peakThrustG = peakThrustG,
        noiseG = noiseG,
        targetThrottle = targetThrottle,
        actualThrottle = actualThrottle,
    )

    private fun currentStatusMsg(): DeviceMessage.Status = DeviceMessage.Status(
        deviceId = DEVICE_ID,
        fwVersion = "sim-1.0.0",
        offset = offset,
        scaleFactor = scaleFactor,
        tared = tared,
        hx711Ready = true,
        transport = "simulator",
        rssi = null,
    )

    private fun computeStepSweep(elapsedS: Double): Double {
        val t = elapsedS % 18.0
        return when {
            t < 2.0 -> 0.0
            t < 5.0 -> 0.25
            t < 8.0 -> 0.50
            t < 11.0 -> 0.75
            t < 14.0 -> 1.00
            else -> 0.0
        }
    }

    private fun computeRampHold(elapsedS: Double): Double {
        val t = elapsedS % 16.0
        return when {
            t < 1.5 -> 0.0
            t < 6.5 -> (t - 1.5) / 5.0
            t < 10.5 -> 1.0
            t < 14.0 -> 1.0 - (t - 10.5) / 3.5
            else -> 0.0
        }
    }

    private fun nextGaussian(): Double {
        val u1 = Random.nextDouble(1e-6, 1.0)
        val u2 = Random.nextDouble(0.0, 1.0)
        return kotlin.math.sqrt(-2.0 * kotlin.math.ln(u1)) * cos(2.0 * PI * u2)
    }
}
