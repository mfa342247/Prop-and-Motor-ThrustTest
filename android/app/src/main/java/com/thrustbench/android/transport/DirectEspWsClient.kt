package com.thrustbench.android.transport

import com.thrustbench.android.core.model.DeviceAckMsg
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.withTimeoutOrNull
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit

class DirectEspWsClient(
    private val httpClient: OkHttpClient = OkHttpClient.Builder()
        .pingInterval(15, TimeUnit.SECONDS)
        .connectTimeout(5, TimeUnit.SECONDS)
        .build(),
    private val onSample: (DeviceMessage.Sample) -> Unit = {},
    private val onStatus: (DeviceMessage.Status) -> Unit = {},
    private val onAck: (DeviceAckMsg) -> Unit = {},
    private val onConnectionChanged: (connected: Boolean, url: String?, error: String?) -> Unit = { _, _, _ -> },
) {
    private val pendingAcks = ConcurrentHashMap<String, CompletableDeferred<DeviceAckMsg>>()

    @Volatile
    private var webSocket: WebSocket? = null

    @Volatile
    var connectedUrl: String? = null
        private set

    fun connect(url: String) {
        disconnect()
        val normalized = url.trim().let { raw ->
            when {
                raw.startsWith("ws://", ignoreCase = true) || raw.startsWith("wss://", ignoreCase = true) -> raw
                raw.startsWith("http://", ignoreCase = true) -> "ws://" + raw.removePrefix("http://")
                raw.startsWith("https://", ignoreCase = true) -> "wss://" + raw.removePrefix("https://")
                else -> "ws://$raw"
            }
        }

        val request = Request.Builder().url(normalized).build()
        webSocket = httpClient.newWebSocket(
            request,
            object : WebSocketListener() {
                override fun onOpen(webSocket: WebSocket, response: Response) {
                    connectedUrl = normalized
                    onConnectionChanged(true, normalized, null)
                    webSocket.send(WireProtocol.serializeCommand("get_status"))
                }

                override fun onMessage(webSocket: WebSocket, text: String) {
                    when (val msg = WireProtocol.parseDeviceMessage(text)) {
                        is DeviceMessage.Sample -> onSample(msg)
                        is DeviceMessage.Status -> onStatus(msg)
                        is DeviceMessage.Ack -> {
                            val ack = msg.toDeviceAckMsg()
                            pendingAcks.remove(ack.cmd)?.complete(ack)
                            onAck(ack)
                        }
                        null -> Unit
                    }
                }

                override fun onClosing(webSocket: WebSocket, code: Int, reason: String) {
                    webSocket.close(1000, null)
                }

                override fun onClosed(webSocket: WebSocket, code: Int, reason: String) {
                    if (this@DirectEspWsClient.webSocket === webSocket) {
                        this@DirectEspWsClient.webSocket = null
                        connectedUrl = null
                        onConnectionChanged(false, null, null)
                    }
                }

                override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
                    if (this@DirectEspWsClient.webSocket === webSocket) {
                        this@DirectEspWsClient.webSocket = null
                        connectedUrl = null
                        onConnectionChanged(false, null, t.message ?: "Direct WebSocket error")
                    }
                }
            },
        )
    }

    suspend fun sendCommandAndAwaitAck(
        cmd: String,
        samples: Int? = null,
        knownWeightG: Double? = null,
        offset: Long? = null,
        scaleFactor: Double? = null,
        save: Boolean? = null,
        timeoutMs: Long = 5000L,
    ): DeviceAckMsg? {
        val ws = webSocket ?: return null
        val deferred = CompletableDeferred<DeviceAckMsg>()
        pendingAcks[cmd] = deferred
        val json = WireProtocol.serializeCommand(
            cmd = cmd,
            samples = samples,
            knownWeightG = knownWeightG,
            offset = offset,
            scaleFactor = scaleFactor,
            save = save,
        )
        return try {
            if (!ws.send(json)) {
                pendingAcks.remove(cmd, deferred)
                return null
            }
            withTimeoutOrNull(timeoutMs) {
                deferred.await()
            }
        } finally {
            pendingAcks.remove(cmd, deferred)
        }
    }

    fun isConnected(): Boolean = webSocket != null && connectedUrl != null

    fun disconnect() {
        val ws = webSocket
        webSocket = null
        val wasConnected = connectedUrl != null
        connectedUrl = null
        ws?.close(1000, "Client disconnect")
        pendingAcks.values.forEach { it.cancel() }
        pendingAcks.clear()
        if (wasConnected) {
            onConnectionChanged(false, null, null)
        }
    }
}
