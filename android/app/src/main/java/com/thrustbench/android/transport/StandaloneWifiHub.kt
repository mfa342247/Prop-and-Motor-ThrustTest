package com.thrustbench.android.transport

import com.thrustbench.android.core.model.DeviceAckMsg
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONObject
import java.io.BufferedInputStream
import java.io.EOFException
import java.io.InputStream
import java.io.OutputStream
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.security.MessageDigest
import java.util.Base64
import java.util.Collections
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CopyOnWriteArrayList

class StandaloneWifiHub(
    private val onSample: (DeviceMessage.Sample, transport: String) -> Unit = { _, _ -> },
    private val onStatus: (DeviceMessage.Status) -> Unit = {},
    private val onAck: (DeviceAckMsg) -> Unit = {},
    private val onDeviceCountChanged: (Int) -> Unit = {},
    private val activeRunIdProvider: () -> Long? = { null },
) {
    companion object {
        private const val WS_MAGIC_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
        private const val ACK_TIMEOUT_MS = 5000L
    }

    private class WsClientSession(
        val socket: Socket,
        val output: OutputStream,
    ) {
        val writeLock = Any()
        @Volatile
        var deviceId: String? = null
    }

    private var scope: CoroutineScope? = null
    private var acceptJob: Job? = null
    private var serverSocket: ServerSocket? = null
    private val allClientSockets = Collections.synchronizedSet(mutableSetOf<Socket>())
    private val wsSessions = CopyOnWriteArrayList<WsClientSession>()
    private val pendingAcks = ConcurrentHashMap<String, CompletableDeferred<DeviceAckMsg>>()

    @Volatile
    var actualPort: Int = 0
        private set

    @Volatile
    var isRunning: Boolean = false
        private set

    fun start(port: Int = 8000): Int {
        if (isRunning) return actualPort
        val ss = ServerSocket(port, 50, InetAddress.getByName("0.0.0.0"))
        serverSocket = ss
        actualPort = ss.localPort
        isRunning = true
        val newScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
        scope = newScope
        acceptJob = newScope.launch {
            while (isActive && !ss.isClosed) {
                val client = try {
                    ss.accept()
                } catch (_: Exception) {
                    break
                }
                allClientSockets.add(client)
                newScope.launch {
                    handleClient(client)
                }
            }
        }
        return actualPort
    }

    fun stop() {
        isRunning = false
        acceptJob?.cancel()
        acceptJob = null
        runCatching { serverSocket?.close() }
        serverSocket = null
        wsSessions.clear()
        synchronized(allClientSockets) {
            allClientSockets.forEach { runCatching { it.close() } }
            allClientSockets.clear()
        }
        pendingAcks.values.forEach { it.cancel() }
        pendingAcks.clear()
        scope?.cancel()
        scope = null
        actualPort = 0
        onDeviceCountChanged(0)
    }

    fun connectedDeviceCount(): Int = wsSessions.size

    private fun handleClient(socket: Socket) {
        try {
            socket.tcpNoDelay = true
            val input = BufferedInputStream(socket.getInputStream())
            val output = socket.getOutputStream()

            val headerBytes = readUntilHeaderEnd(input) ?: return
            val headerText = String(headerBytes, Charsets.ISO_8859_1)
            val lines = headerText.split("\r\n")
            if (lines.isEmpty()) return

            val requestParts = lines[0].split(" ")
            if (requestParts.size < 2) return
            val method = requestParts[0].uppercase()
            val rawPath = requestParts[1].substringBefore("?")

            val headers = HashMap<String, String>()
            for (i in 1 until lines.size) {
                val line = lines[i]
                val colon = line.indexOf(':')
                if (colon > 0) {
                    headers[line.substring(0, colon).trim().lowercase()] =
                        line.substring(colon + 1).trim()
                }
            }

            when {
                method == "GET" && rawPath == "/api/v1/health" -> {
                    val body = JSONObject().apply {
                        put("status", "ok")
                        put("active_run_id", activeRunIdProvider() ?: JSONObject.NULL)
                        put("connected_devices", wsSessions.size)
                        put("serial_connected", false)
                        put("simulator_running", false)
                    }.toString()
                    writeHttpResponse(output, 200, "OK", "application/json", body)
                }

                method == "POST" && rawPath == "/api/v1/ingest" -> {
                    val contentLength = headers["content-length"]?.toIntOrNull() ?: 0
                    if (contentLength <= 0 || contentLength > 4 * 1024 * 1024) {
                        writeHttpResponse(
                            output,
                            400,
                            "Bad Request",
                            "application/json",
                            """{"detail":"Invalid Content-Length"}""",
                        )
                        return
                    }
                    val bodyBytes = readExact(input, contentLength)
                    val batch = WireProtocol.parseHttpIngestRequest(String(bodyBytes, Charsets.UTF_8))
                    if (batch == null) {
                        writeHttpResponse(
                            output,
                            400,
                            "Bad Request",
                            "application/json",
                            """{"detail":"Invalid ingest payload"}""",
                        )
                        return
                    }
                    batch.samples.forEach { sample ->
                        onSample(sample, "http")
                    }
                    val resp = JSONObject().apply {
                        put("accepted", batch.samples.size)
                        put("active_run_id", activeRunIdProvider() ?: JSONObject.NULL)
                    }.toString()
                    writeHttpResponse(output, 200, "OK", "application/json", resp)
                }

                method == "GET" && rawPath == "/ws/device" &&
                    headers["upgrade"]?.equals("websocket", ignoreCase = true) == true -> {
                    val wsKey = headers["sec-websocket-key"]
                    if (wsKey.isNullOrBlank()) {
                        writeHttpResponse(output, 400, "Bad Request", "text/plain", "Missing Sec-WebSocket-Key")
                        return
                    }
                    val accept = computeWsAccept(wsKey)
                    val handshake = buildString {
                        append("HTTP/1.1 101 Switching Protocols\r\n")
                        append("Upgrade: websocket\r\n")
                        append("Connection: Upgrade\r\n")
                        append("Sec-WebSocket-Accept: $accept\r\n")
                        append("\r\n")
                    }
                    output.write(handshake.toByteArray(Charsets.ISO_8859_1))
                    output.flush()

                    val session = WsClientSession(socket, output)
                    wsSessions.add(session)
                    onDeviceCountChanged(wsSessions.size)
                    try {
                        runWsLoop(session, input)
                    } finally {
                        wsSessions.remove(session)
                        onDeviceCountChanged(wsSessions.size)
                    }
                }

                else -> {
                    writeHttpResponse(output, 404, "Not Found", "application/json", """{"detail":"Not found"}""")
                }
            }
        } catch (_: Exception) {
            // Client disconnected or malformed request
        } finally {
            allClientSockets.remove(socket)
            runCatching { socket.close() }
        }
    }

    private fun runWsLoop(session: WsClientSession, input: InputStream) {
        val fragmented = StringBuilder()
        while (isRunning && !session.socket.isClosed) {
            val b0 = input.read()
            if (b0 == -1) break
            val b1 = input.read()
            if (b1 == -1) break

            val fin = (b0 and 0x80) != 0
            val opcode = b0 and 0x0F
            val masked = (b1 and 0x80) != 0
            var payloadLen = (b1 and 0x7F).toLong()

            if (payloadLen == 126L) {
                val lenBytes = readExact(input, 2)
                payloadLen = (((lenBytes[0].toInt() and 0xFF) shl 8) or (lenBytes[1].toInt() and 0xFF)).toLong()
            } else if (payloadLen == 127L) {
                val lenBytes = readExact(input, 8)
                var len = 0L
                for (i in 0 until 8) {
                    len = (len shl 8) or (lenBytes[i].toLong() and 0xFFL)
                }
                payloadLen = len
            }

            if (payloadLen < 0 || payloadLen > 4 * 1024 * 1024) break

            val maskKey = if (masked) readExact(input, 4) else null
            val payload = readExact(input, payloadLen.toInt())
            if (maskKey != null) {
                for (i in payload.indices) {
                    payload[i] = (payload[i].toInt() xor maskKey[i % 4].toInt()).toByte()
                }
            }

            when (opcode) {
                0x8 -> {
                    // Close frame
                    sendWsFrame(session, 0x8, ByteArray(0))
                    break
                }
                0x9 -> {
                    // Ping -> Pong
                    sendWsFrame(session, 0xA, payload)
                }
                0xA -> {
                    // Pong -> ignore
                }
                0x1, 0x0 -> {
                    fragmented.append(String(payload, Charsets.UTF_8))
                    if (fin) {
                        val text = fragmented.toString()
                        fragmented.setLength(0)
                        handleWsText(session, text)
                    }
                }
            }
        }
    }

    private fun handleWsText(session: WsClientSession, text: String) {
        when (val msg = WireProtocol.parseDeviceMessage(text)) {
            is DeviceMessage.Sample -> {
                session.deviceId = msg.deviceId
                onSample(msg, "wifi")
            }
            is DeviceMessage.Status -> {
                session.deviceId = msg.deviceId
                onStatus(msg)
            }
            is DeviceMessage.Ack -> {
                session.deviceId = msg.deviceId
                val ack = msg.toDeviceAckMsg()
                pendingAcks.remove("${msg.deviceId}:${ack.cmd}")?.complete(ack)
                pendingAcks.remove("*:${ack.cmd}")?.complete(ack)
                onAck(ack)
            }
            null -> Unit
        }
    }

    suspend fun sendCommandAndAwaitAck(
        cmd: String,
        samples: Int? = null,
        knownWeightG: Double? = null,
        offset: Long? = null,
        scaleFactor: Double? = null,
        save: Boolean? = null,
        deviceId: String? = null,
        timeoutMs: Long = ACK_TIMEOUT_MS,
    ): DeviceAckMsg? {
        val targets = if (deviceId != null) {
            wsSessions.filter { it.deviceId == deviceId }
        } else {
            wsSessions.toList()
        }
        if (targets.isEmpty()) return null

        val key = "${deviceId ?: "*"}:$cmd"
        val deferred = CompletableDeferred<DeviceAckMsg>()
        pendingAcks[key] = deferred

        val payload = WireProtocol.serializeCommand(
            cmd = cmd,
            samples = samples,
            knownWeightG = knownWeightG,
            offset = offset,
            scaleFactor = scaleFactor,
            save = save,
        ).toByteArray(Charsets.UTF_8)

        return try {
            targets.forEach { session ->
                runCatching { sendWsFrame(session, 0x1, payload) }
            }
            withTimeoutOrNull(timeoutMs) {
                deferred.await()
            }
        } finally {
            pendingAcks.remove(key, deferred)
        }
    }

    private fun sendWsFrame(session: WsClientSession, opcode: Int, payload: ByteArray) {
        val len = payload.size
        synchronized(session.writeLock) {
            val out = session.output
            out.write(0x80 or (opcode and 0x0F))
            when {
                len <= 125 -> out.write(len)
                len <= 65535 -> {
                    out.write(126)
                    out.write((len ushr 8) and 0xFF)
                    out.write(len and 0xFF)
                }
                else -> {
                    out.write(127)
                    val longLen = len.toLong()
                    for (shift in 56 downTo 0 step 8) {
                        out.write(((longLen ushr shift) and 0xFFL).toInt())
                    }
                }
            }
            if (len > 0) {
                out.write(payload)
            }
            out.flush()
        }
    }

    private fun computeWsAccept(key: String): String {
        val digest = MessageDigest.getInstance("SHA-1")
            .digest((key + WS_MAGIC_GUID).toByteArray(Charsets.UTF_8))
        return Base64.getEncoder().encodeToString(digest)
    }

    private fun writeHttpResponse(
        output: OutputStream,
        status: Int,
        reason: String,
        contentType: String,
        body: String,
    ) {
        val bodyBytes = body.toByteArray(Charsets.UTF_8)
        val headers = buildString {
            append("HTTP/1.1 $status $reason\r\n")
            append("Content-Type: $contentType; charset=utf-8\r\n")
            append("Content-Length: ${bodyBytes.size}\r\n")
            append("Connection: close\r\n")
            append("\r\n")
        }
        output.write(headers.toByteArray(Charsets.ISO_8859_1))
        output.write(bodyBytes)
        output.flush()
    }

    private fun readUntilHeaderEnd(input: InputStream): ByteArray? {
        val buf = ArrayList<Byte>(512)
        var state = 0
        while (buf.size < 16384) {
            val b = input.read()
            if (b == -1) return null
            buf.add(b.toByte())
            state = when {
                state == 0 && b == '\r'.code -> 1
                state == 1 && b == '\n'.code -> 2
                state == 2 && b == '\r'.code -> 3
                state == 3 && b == '\n'.code -> return buf.toByteArray()
                b == '\r'.code -> 1
                else -> 0
            }
        }
        return null
    }

    private fun readExact(input: InputStream, count: Int): ByteArray {
        val out = ByteArray(count)
        var offset = 0
        while (offset < count) {
            val read = input.read(out, offset, count - offset)
            if (read == -1) throw EOFException("Unexpected EOF")
            offset += read
        }
        return out
    }
}
