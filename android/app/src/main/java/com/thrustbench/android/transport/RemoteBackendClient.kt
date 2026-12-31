package com.thrustbench.android.transport

import com.thrustbench.android.core.model.CalibrationProfile
import com.thrustbench.android.core.model.DeviceAckMsg
import com.thrustbench.android.core.model.DeviceState
import com.thrustbench.android.core.model.DocumentOrigin
import com.thrustbench.android.core.model.LoadedGraphDocument
import com.thrustbench.android.core.model.RunMetadata
import com.thrustbench.android.core.model.ThrustSample
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import org.json.JSONArray
import org.json.JSONObject
import java.io.IOException
import java.util.concurrent.TimeUnit

data class RemoteSystemStatus(
    val activeRun: RunMetadata?,
    val devices: List<DeviceState>,
    val activeCalibration: CalibrationProfile?,
    val simulatorRunning: Boolean,
)

class RemoteBackendClient(
    private val httpClient: OkHttpClient = OkHttpClient.Builder()
        .connectTimeout(5, TimeUnit.SECONDS)
        .readTimeout(15, TimeUnit.SECONDS)
        .writeTimeout(10, TimeUnit.SECONDS)
        .pingInterval(20, TimeUnit.SECONDS)
        .build(),
) {
    companion object {
        private val JSON_MEDIA = "application/json; charset=utf-8".toMediaType()
        private const val MIN_BACKOFF_MS = 1500L
        private const val MAX_BACKOFF_MS = 8000L
    }

    private val wsScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private var wsReconnectJob: Job? = null
    private var liveSocket: WebSocket? = null

    @Volatile
    private var wsDesiredOpen: Boolean = false

    @Volatile
    private var baseUrl: String = "http://127.0.0.1:8000"

    fun setBaseUrl(url: String) {
        baseUrl = normalizeBaseUrl(url)
    }

    fun getBaseUrl(): String = baseUrl

    fun connectLiveWs(
        url: String,
        onEvent: (LiveWsEvent) -> Unit,
        onConnectionChanged: (connected: Boolean, error: String?) -> Unit,
    ) {
        disconnectLiveWs()
        baseUrl = normalizeBaseUrl(url)
        wsDesiredOpen = true
        openWsWithBackoff(onEvent, onConnectionChanged, MIN_BACKOFF_MS)
    }

    fun disconnectLiveWs() {
        wsDesiredOpen = false
        wsReconnectJob?.cancel()
        wsReconnectJob = null
        liveSocket?.close(1000, "Client disconnect")
        liveSocket = null
    }

    private fun openWsWithBackoff(
        onEvent: (LiveWsEvent) -> Unit,
        onConnectionChanged: (Boolean, String?) -> Unit,
        backoffMs: Long,
    ) {
        if (!wsDesiredOpen) return
        val wsUrl = toWsLiveUrl(baseUrl)
        val request = Request.Builder().url(wsUrl).build()
        liveSocket = httpClient.newWebSocket(
            request,
            object : WebSocketListener() {
                override fun onOpen(webSocket: WebSocket, response: Response) {
                    onConnectionChanged(true, null)
                }

                override fun onMessage(webSocket: WebSocket, text: String) {
                    WireProtocol.parseLiveWsEvent(text)?.let(onEvent)
                }

                override fun onClosing(webSocket: WebSocket, code: Int, reason: String) {
                    webSocket.close(1000, null)
                }

                override fun onClosed(webSocket: WebSocket, code: Int, reason: String) {
                    if (liveSocket === webSocket) {
                        liveSocket = null
                        onConnectionChanged(false, null)
                        scheduleReconnect(onEvent, onConnectionChanged, backoffMs)
                    }
                }

                override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
                    if (liveSocket === webSocket) {
                        liveSocket = null
                        onConnectionChanged(false, t.message ?: "WebSocket connection failed")
                        scheduleReconnect(onEvent, onConnectionChanged, backoffMs)
                    }
                }
            },
        )
    }

    private fun scheduleReconnect(
        onEvent: (LiveWsEvent) -> Unit,
        onConnectionChanged: (Boolean, String?) -> Unit,
        backoffMs: Long,
    ) {
        if (!wsDesiredOpen) return
        wsReconnectJob?.cancel()
        wsReconnectJob = wsScope.launch {
            delay(backoffMs)
            if (isActive && wsDesiredOpen) {
                val nextBackoff = (backoffMs * 2).coerceAtMost(MAX_BACKOFF_MS)
                openWsWithBackoff(onEvent, onConnectionChanged, nextBackoff)
            }
        }
    }

    suspend fun getStatus(): Result<RemoteSystemStatus> = requestJson("GET", "/api/v1/status", null).map { body ->
        val obj = JSONObject(body)
        RemoteSystemStatus(
            activeRun = obj.optJSONObject("active_run")?.let(WireProtocol::parseRunMetadata),
            devices = obj.optJSONArray("devices")?.let(WireProtocol::parseDeviceStateList) ?: emptyList(),
            activeCalibration = obj.optJSONObject("active_calibration")?.let(WireProtocol::parseCalibrationProfile),
            simulatorRunning = obj.optJSONObject("sources")
                ?.optJSONObject("simulator")
                ?.optBoolean("running", false)
                ?: false,
        )
    }

    suspend fun listRuns(limit: Int = 200): Result<List<RunMetadata>> =
        requestJson("GET", "/api/v1/runs?limit=$limit", null).map { body ->
            val arr = JSONArray(body)
            buildList(arr.length()) {
                for (i in 0 until arr.length()) {
                    arr.optJSONObject(i)?.let { add(WireProtocol.parseRunMetadata(it)) }
                }
            }
        }

    suspend fun startRun(
        name: String,
        motorName: String,
        propName: String,
        batteryInfo: String,
        notes: String,
    ): Result<RunMetadata> {
        val payload = JSONObject().apply {
            if (name.isNotBlank()) put("name", name)
            if (motorName.isNotBlank()) put("motor_name", motorName)
            if (propName.isNotBlank()) put("prop_name", propName)
            if (batteryInfo.isNotBlank()) put("battery_info", batteryInfo)
            if (notes.isNotBlank()) put("notes", notes)
        }
        return requestJson("POST", "/api/v1/runs/start", payload.toString()).map {
            WireProtocol.parseRunMetadata(JSONObject(it))
        }
    }

    suspend fun stopRun(): Result<RunMetadata> =
        requestJson("POST", "/api/v1/runs/stop", "{}").map {
            WireProtocol.parseRunMetadata(JSONObject(it))
        }

    suspend fun getRun(runId: Long): Result<RunMetadata> =
        requestJson("GET", "/api/v1/runs/$runId", null).map {
            WireProtocol.parseRunMetadata(JSONObject(it))
        }

    suspend fun getRunExportJson(runId: Long): Result<LoadedGraphDocument> =
        requestJson("GET", "/api/v1/runs/$runId/export.json", null).map { body ->
            val obj = JSONObject(body)
            val run = WireProtocol.parseRunMetadata(obj.getJSONObject("run"))
            val arr = obj.optJSONArray("samples") ?: JSONArray()
            val samples = ArrayList<ThrustSample>(arr.length())
            for (i in 0 until arr.length()) {
                arr.optJSONObject(i)?.let { samples.add(WireProtocol.parseThrustSample(it)) }
            }
            LoadedGraphDocument(
                sourceId = "run:${run.id ?: runId}",
                origin = DocumentOrigin.DATABASE,
                fileName = null,
                format = "remote-json",
                run = run,
                samples = samples,
            )
        }

    suspend fun deleteRun(runId: Long): Result<Boolean> =
        requestJson("DELETE", "/api/v1/runs/$runId", null).map { body ->
            JSONObject(body).optBoolean("deleted", true)
        }

    suspend fun tareDevice(samples: Int = 20): Result<List<DeviceAckMsg>> {
        val payload = JSONObject().apply {
            put("samples", samples.coerceIn(1, 200))
            put("wait_ack", true)
            put("timeout_s", 6.0)
        }
        return requestJson("POST", "/api/v1/device/tare", payload.toString()).map(::parseCommandAcks)
    }

    suspend fun calibrateDevice(knownWeightG: Double, samples: Int = 20): Result<List<DeviceAckMsg>> {
        val payload = JSONObject().apply {
            put("known_weight_g", knownWeightG)
            put("samples", samples.coerceIn(1, 200))
            put("wait_ack", true)
            put("timeout_s", 6.0)
        }
        return requestJson("POST", "/api/v1/device/calibrate", payload.toString()).map(::parseCommandAcks)
    }

    suspend fun listCalibrationProfiles(): Result<List<CalibrationProfile>> =
        requestJson("GET", "/api/v1/calibration/profiles", null).map { body ->
            val arr = JSONArray(body)
            buildList(arr.length()) {
                for (i in 0 until arr.length()) {
                    arr.optJSONObject(i)?.let { add(WireProtocol.parseCalibrationProfile(it)) }
                }
            }
        }

    suspend fun createCalibrationProfile(
        name: String,
        offset: Long,
        scaleFactor: Double,
        activate: Boolean,
    ): Result<CalibrationProfile> {
        val payload = JSONObject().apply {
            put("name", name)
            put("offset", offset)
            put("scale_factor", scaleFactor)
            put("activate", activate)
        }
        return requestJson("POST", "/api/v1/calibration/profiles", payload.toString()).map {
            WireProtocol.parseCalibrationProfile(JSONObject(it))
        }
    }

    suspend fun activateCalibrationProfile(profileId: Long): Result<CalibrationProfile> {
        val payload = JSONObject().apply {
            put("push_to_device", true)
            put("save", true)
        }
        return requestJson("POST", "/api/v1/calibration/profiles/$profileId/activate", payload.toString()).map { body ->
            WireProtocol.parseCalibrationProfile(JSONObject(body).getJSONObject("profile"))
        }
    }

    private fun parseCommandAcks(body: String): List<DeviceAckMsg> {
        val obj = JSONObject(body)
        val arr = obj.optJSONArray("acks") ?: return emptyList()
        return buildList(arr.length()) {
            for (i in 0 until arr.length()) {
                val item = arr.optJSONObject(i) ?: continue
                add(
                    DeviceAckMsg(
                        deviceId = item.optString("device_id", ""),
                        cmd = item.optString("cmd", obj.optString("cmd", "")),
                        ok = item.optBoolean("ok", false),
                        offset = if (item.has("offset") && !item.isNull("offset")) item.optLong("offset") else null,
                        scaleFactor = if (item.has("scale_factor") && !item.isNull("scale_factor")) item.optDouble("scale_factor") else null,
                        deviceMs = if (item.has("device_ms") && !item.isNull("device_ms")) item.optLong("device_ms") else null,
                        message = item.optString("message", ""),
                    ),
                )
            }
        }
    }

    private suspend fun requestJson(method: String, path: String, jsonBody: String?): Result<String> =
        withContext(Dispatchers.IO) {
            runCatching {
                val reqBuilder = Request.Builder().url("$baseUrl$path")
                when (method) {
                    "GET" -> reqBuilder.get()
                    "DELETE" -> reqBuilder.delete()
                    "POST" -> reqBuilder.post((jsonBody ?: "{}").toRequestBody(JSON_MEDIA))
                    else -> reqBuilder.method(method, jsonBody?.toRequestBody(JSON_MEDIA))
                }
                httpClient.newCall(reqBuilder.build()).execute().use { resp ->
                    val text = resp.body?.string().orEmpty()
                    if (!resp.isSuccessful) {
                        val detail = runCatching {
                            JSONObject(text).optString("detail", "")
                        }.getOrNull().orEmpty().ifBlank { "HTTP ${resp.code}" }
                        throw IOException(detail)
                    }
                    text
                }
            }
        }

    private fun normalizeBaseUrl(raw: String): String {
        val trimmed = raw.trim().trimEnd('/')
        return when {
            trimmed.startsWith("http://", ignoreCase = true) ||
                trimmed.startsWith("https://", ignoreCase = true) -> trimmed
            else -> "http://$trimmed"
        }
    }

    private fun toWsLiveUrl(httpBase: String): String {
        val wsBase = when {
            httpBase.startsWith("https://", ignoreCase = true) -> "wss://" + httpBase.substring(8)
            httpBase.startsWith("http://", ignoreCase = true) -> "ws://" + httpBase.substring(7)
            else -> "ws://$httpBase"
        }
        return "$wsBase/ws/live"
    }
}
