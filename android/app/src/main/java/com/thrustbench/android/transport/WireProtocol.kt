package com.thrustbench.android.transport

import com.thrustbench.android.core.model.CalibrationProfile
import com.thrustbench.android.core.model.DeviceAckMsg
import com.thrustbench.android.core.model.DeviceState
import com.thrustbench.android.core.model.RunMetadata
import com.thrustbench.android.core.model.ThrustSample
import org.json.JSONArray
import org.json.JSONObject

sealed interface DeviceMessage {
    val deviceId: String

    data class Sample(
        override val deviceId: String,
        val seq: Long,
        val deviceMs: Long,
        val raw: Long,
        val thrustG: Double,
        val thrustN: Double,
        val rateHz: Double? = null,
        val tared: Boolean? = null,
    ) : DeviceMessage

    data class Status(
        override val deviceId: String,
        val fwVersion: String? = null,
        val offset: Long? = null,
        val scaleFactor: Double? = null,
        val tared: Boolean? = null,
        val hx711Ready: Boolean? = null,
        val transport: String? = null,
        val rssi: Int? = null,
    ) : DeviceMessage

    data class Ack(
        override val deviceId: String,
        val cmd: String,
        val ok: Boolean,
        val offset: Long? = null,
        val scaleFactor: Double? = null,
        val deviceMs: Long? = null,
        val message: String = "",
    ) : DeviceMessage {
        fun toDeviceAckMsg(): DeviceAckMsg = DeviceAckMsg(
            deviceId = deviceId,
            cmd = cmd,
            ok = ok,
            offset = offset,
            scaleFactor = scaleFactor,
            deviceMs = deviceMs,
            message = message,
        )
    }
}

data class HttpIngestBatch(
    val deviceId: String,
    val samples: List<DeviceMessage.Sample>,
)

sealed interface LiveWsEvent {
    data class Snapshot(
        val activeRun: RunMetadata?,
        val devices: List<DeviceState>,
        val activeCalibration: CalibrationProfile?,
        val recentSamples: List<ThrustSample>,
        val simulatorRunning: Boolean = false,
    ) : LiveWsEvent

    data class Sample(
        val runId: Long?,
        val sample: ThrustSample,
    ) : LiveWsEvent

    data class RunEvent(
        val event: String,
        val run: RunMetadata,
    ) : LiveWsEvent

    data class DeviceEvent(
        val event: String,
        val deviceId: String?,
        val deviceState: DeviceState? = null,
        val ack: DeviceAckMsg? = null,
        val payloadJson: String? = null,
    ) : LiveWsEvent
}

object WireProtocol {
    private const val GF_TO_N = 0.00980665
    private const val MAX_ESP_SAMPLES = 200

    fun parseDeviceMessage(jsonLine: String): DeviceMessage? {
        val trimmed = jsonLine.trim()
        if (!trimmed.startsWith("{")) return null
        return try {
            val obj = JSONObject(trimmed)
            val type = obj.optString("type", "").lowercase()
            val deviceId = obj.optString("device_id", "").ifBlank { return null }
            when (type) {
                "sample" -> parseDeviceSample(obj, deviceId)
                "status" -> DeviceMessage.Status(
                    deviceId = deviceId,
                    fwVersion = obj.optNullableString("fw_version"),
                    offset = obj.optNullableLong("offset"),
                    scaleFactor = obj.optNullableDouble("scale_factor"),
                    tared = obj.optNullableBoolean("tared"),
                    hx711Ready = obj.optNullableBoolean("hx711_ready"),
                    transport = obj.optNullableString("transport"),
                    rssi = obj.optNullableInt("rssi"),
                )
                "ack" -> parseDeviceAck(obj, deviceId)
                else -> null
            }
        } catch (_: Exception) {
            null
        }
    }

    private fun parseDeviceSample(obj: JSONObject, deviceId: String): DeviceMessage.Sample? {
        if (!obj.has("seq") || !obj.has("device_ms") || !obj.has("raw") || !obj.has("thrust_g")) {
            return null
        }
        val thrustG = obj.optDouble("thrust_g", Double.NaN)
        if (!thrustG.isFinite()) return null
        val thrustN = obj.optNullableDouble("thrust_n") ?: (thrustG * GF_TO_N)
        return DeviceMessage.Sample(
            deviceId = deviceId,
            seq = obj.optLong("seq", 0L),
            deviceMs = obj.optLong("device_ms", 0L),
            raw = obj.optLong("raw", 0L),
            thrustG = thrustG,
            thrustN = thrustN,
            rateHz = obj.optNullableDouble("rate_hz"),
            tared = obj.optNullableBoolean("tared"),
        )
    }

    private fun parseDeviceAck(obj: JSONObject, deviceId: String): DeviceMessage.Ack? {
        val cmd = obj.optString("cmd", "").ifBlank { return null }
        return DeviceMessage.Ack(
            deviceId = deviceId,
            cmd = cmd,
            ok = obj.optBoolean("ok", false),
            offset = obj.optNullableLong("offset"),
            scaleFactor = obj.optNullableDouble("scale_factor"),
            deviceMs = obj.optNullableLong("device_ms"),
            message = obj.optString("message", ""),
        )
    }

    fun parseHttpIngestRequest(jsonBody: String): HttpIngestBatch? {
        val trimmed = jsonBody.trim()
        if (!trimmed.startsWith("{")) return null
        return try {
            val obj = JSONObject(trimmed)
            val deviceId = obj.optString("device_id", "").ifBlank { return null }
            val arr = obj.optJSONArray("samples") ?: return null
            val samples = ArrayList<DeviceMessage.Sample>(arr.length())
            for (i in 0 until arr.length()) {
                val item = arr.optJSONObject(i) ?: continue
                val sample = parseDeviceSample(item, deviceId) ?: continue
                samples.add(sample)
            }
            HttpIngestBatch(deviceId = deviceId, samples = samples)
        } catch (_: Exception) {
            null
        }
    }

    fun serializeCommand(
        cmd: String,
        samples: Int? = null,
        knownWeightG: Double? = null,
        offset: Long? = null,
        scaleFactor: Double? = null,
        save: Boolean? = null,
    ): String {
        val obj = JSONObject()
        obj.put("cmd", cmd)
        if (samples != null) {
            obj.put("samples", samples.coerceIn(1, MAX_ESP_SAMPLES))
        }
        if (knownWeightG != null) {
            obj.put("known_weight_g", knownWeightG)
        }
        if (offset != null) {
            obj.put("offset", offset)
        }
        if (scaleFactor != null) {
            obj.put("scale_factor", scaleFactor)
        }
        if (save != null) {
            obj.put("save", save)
        }
        return obj.toString()
    }

    fun parseLiveWsEvent(jsonText: String): LiveWsEvent? {
        val trimmed = jsonText.trim()
        if (!trimmed.startsWith("{")) return null
        return try {
            val obj = JSONObject(trimmed)
            when (obj.optString("type", "").lowercase()) {
                "snapshot" -> {
                    val activeRun = obj.optJSONObject("active_run")?.let(::parseRunMetadata)
                    val devices = obj.optJSONArray("devices")?.let(::parseDeviceStateList) ?: emptyList()
                    val activeCal = obj.optJSONObject("active_calibration")?.let(::parseCalibrationProfile)
                    val recent = obj.optJSONArray("recent_samples")?.let { arr ->
                        buildList(arr.length()) {
                            for (i in 0 until arr.length()) {
                                arr.optJSONObject(i)?.let { add(parseThrustSample(it)) }
                            }
                        }
                    } ?: emptyList()
                    val simRunning = obj.optJSONObject("sources")
                        ?.optJSONObject("simulator")
                        ?.optBoolean("running", false)
                        ?: false
                    LiveWsEvent.Snapshot(
                        activeRun = activeRun,
                        devices = devices,
                        activeCalibration = activeCal,
                        recentSamples = recent,
                        simulatorRunning = simRunning,
                    )
                }
                "sample" -> {
                    val sampleObj = obj.optJSONObject("sample") ?: return null
                    LiveWsEvent.Sample(
                        runId = obj.optNullableLong("run_id"),
                        sample = parseThrustSample(sampleObj),
                    )
                }
                "run_event" -> {
                    val event = obj.optString("event", "").ifBlank { return null }
                    val runObj = obj.optJSONObject("run") ?: return null
                    LiveWsEvent.RunEvent(
                        event = event,
                        run = parseRunMetadata(runObj),
                    )
                }
                "device_event" -> {
                    val event = obj.optString("event", "").ifBlank { return null }
                    val deviceId = obj.optNullableString("device_id")
                    val payloadObj = obj.optJSONObject("payload")
                    val ack = if (event == "ack" && payloadObj != null) {
                        DeviceAckMsg(
                            deviceId = payloadObj.optString("device_id", deviceId ?: ""),
                            cmd = payloadObj.optString("cmd", ""),
                            ok = payloadObj.optBoolean("ok", false),
                            offset = payloadObj.optNullableLong("offset"),
                            scaleFactor = payloadObj.optNullableDouble("scale_factor"),
                            deviceMs = payloadObj.optNullableLong("device_ms"),
                            message = payloadObj.optString("message", ""),
                        )
                    } else null
                    val deviceState = if ((event == "connected" || event == "disconnected") && payloadObj != null) {
                        parseDeviceState(payloadObj)
                    } else null
                    LiveWsEvent.DeviceEvent(
                        event = event,
                        deviceId = deviceId,
                        deviceState = deviceState,
                        ack = ack,
                        payloadJson = payloadObj?.toString(),
                    )
                }
                else -> null
            }
        } catch (_: Exception) {
            null
        }
    }

    fun parseRunMetadata(obj: JSONObject): RunMetadata = RunMetadata(
        id = obj.optNullableLong("id"),
        name = obj.optString("name", "Untitled Run"),
        motorName = obj.optString("motor_name", ""),
        propName = obj.optString("prop_name", ""),
        batteryInfo = obj.optString("battery_info", ""),
        notes = obj.optString("notes", ""),
        status = obj.optString("status", "completed"),
        startedAt = obj.optString("started_at", ""),
        endedAt = obj.optNullableString("ended_at"),
        t0DeviceMs = obj.optNullableLong("t0_device_ms"),
        t0ServerTs = obj.optNullableDouble("t0_server_ts"),
        sampleCount = obj.optInt("sample_count", 0),
        durationS = obj.optDouble("duration_s", 0.0),
        peakThrustG = obj.optDouble("peak_thrust_g", 0.0),
        peakThrustN = obj.optDouble("peak_thrust_n", 0.0),
        peakThrustKgf = obj.optDouble("peak_thrust_kgf", 0.0),
        avgThrustG = obj.optDouble("avg_thrust_g", 0.0),
        avgThrustN = obj.optDouble("avg_thrust_n", 0.0),
        avgThrustKgf = obj.optDouble("avg_thrust_kgf", 0.0),
        totalImpulseNs = obj.optDouble("total_impulse_ns", 0.0),
    )

    fun parseDeviceStateList(arr: JSONArray): List<DeviceState> = buildList(arr.length()) {
        for (i in 0 until arr.length()) {
            arr.optJSONObject(i)?.let { add(parseDeviceState(it)) }
        }
    }

    fun parseDeviceState(obj: JSONObject): DeviceState = DeviceState(
        deviceId = obj.optString("device_id", "unknown"),
        transport = obj.optString("transport", "wifi"),
        connected = obj.optBoolean("connected", false),
        fwVersion = obj.optNullableString("fw_version"),
        offset = obj.optNullableLong("offset"),
        scaleFactor = obj.optNullableDouble("scale_factor"),
        tared = obj.optNullableBoolean("tared"),
        hx711Ready = obj.optNullableBoolean("hx711_ready"),
        rssi = obj.optNullableInt("rssi"),
        lastSeenTs = obj.optDouble("last_seen_ts", 0.0),
        lastSeq = obj.optNullableLong("last_seq"),
        lastRateHz = obj.optNullableDouble("last_rate_hz"),
        lastThrustG = obj.optNullableDouble("last_thrust_g"),
        lastThrustN = obj.optNullableDouble("last_thrust_n"),
    )

    fun parseCalibrationProfile(obj: JSONObject): CalibrationProfile = CalibrationProfile(
        id = obj.optLong("id", 0L),
        name = obj.optString("name", ""),
        offset = obj.optLong("offset", 0L),
        scaleFactor = obj.optDouble("scale_factor", 1.0),
        isActive = obj.optBoolean("is_active", false),
        createdAt = obj.optString("created_at", ""),
    )

    fun parseThrustSample(obj: JSONObject): ThrustSample {
        val elapsedS = obj.optNullableDouble("elapsed_s")
            ?: obj.optNullableDouble("live_elapsed_s")
            ?: 0.0
        return ThrustSample(
            seq = obj.optLong("seq", 0L),
            deviceId = obj.optString("device_id", "unknown"),
            deviceMs = obj.optLong("device_ms", 0L),
            elapsedS = elapsedS,
            serverTs = obj.optDouble("server_ts", 0.0),
            raw = obj.optLong("raw", 0L),
            thrustG = obj.optDouble("thrust_g", 0.0),
            rateHz = obj.optNullableDouble("rate_hz"),
            tared = obj.optNullableBoolean("tared"),
        )
    }

    private fun JSONObject.optNullableString(key: String): String? =
        if (has(key) && !isNull(key)) optString(key) else null

    private fun JSONObject.optNullableLong(key: String): Long? =
        if (has(key) && !isNull(key)) optLong(key) else null

    private fun JSONObject.optNullableInt(key: String): Int? =
        if (has(key) && !isNull(key)) optInt(key) else null

    private fun JSONObject.optNullableDouble(key: String): Double? {
        if (!has(key) || isNull(key)) return null
        val v = optDouble(key, Double.NaN)
        return if (v.isFinite()) v else null
    }

    private fun JSONObject.optNullableBoolean(key: String): Boolean? =
        if (has(key) && !isNull(key)) optBoolean(key) else null
}
