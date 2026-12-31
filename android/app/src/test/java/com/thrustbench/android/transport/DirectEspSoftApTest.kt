package com.thrustbench.android.transport

import com.thrustbench.android.core.model.DeviceAckMsg
import com.thrustbench.android.repository.BenchUiState
import com.thrustbench.android.ui.screens.RigSetupCopy
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.BufferedInputStream
import java.io.EOFException
import java.io.InputStream
import java.io.OutputStream
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.security.MessageDigest
import java.util.Base64
import java.util.concurrent.CopyOnWriteArrayList
import kotlin.concurrent.thread

class DirectEspSoftApTest {

    private var serverSocket: ServerSocket? = null
    private var clientSocket: Socket? = null
    private var espClient: DirectEspWsClient? = null

    @After
    fun tearDown() {
        espClient?.disconnect()
        espClient = null
        runCatching { clientSocket?.close() }
        clientSocket = null
        runCatching { serverSocket?.close() }
        serverSocket = null
    }

    @Test
    fun `default directEspWsUrl targets ESP8266 SoftAP endpoint`() {
        val state = BenchUiState()
        assertEquals("ws://192.168.4.1:81/ws/device", state.directEspWsUrl)
    }

    @Test
    fun `plain-English RigSetupCopy has no developer jargon`() {
        assertEquals("Direct to Board", RigSetupCopy.MODE_DIRECT_TO_BOARD)
        assertEquals("Via Computer", RigSetupCopy.MODE_VIA_COMPUTER)
        assertEquals("ws://192.168.4.1:81/ws/device", RigSetupCopy.SOFTAP_DEFAULT_URL)
        assertTrue(RigSetupCopy.SOFTAP_INSTRUCTIONS.contains("ThrustBench-Rig"))
        assertTrue(RigSetupCopy.VIA_COMPUTER_DESCRIPTION.contains("Mac or PC"))

        val allCopy = listOf(
            RigSetupCopy.MODE_DIRECT_TO_BOARD,
            RigSetupCopy.MODE_VIA_COMPUTER,
            RigSetupCopy.SOFTAP_CARD_TITLE,
            RigSetupCopy.SOFTAP_INSTRUCTIONS,
            RigSetupCopy.SOFTAP_DEFAULT_URL,
            RigSetupCopy.SOFTAP_CONNECT_BUTTON,
            RigSetupCopy.SOFTAP_DISCONNECT_BUTTON,
            RigSetupCopy.USB_SECTION_TITLE,
            RigSetupCopy.USB_DESCRIPTION,
            RigSetupCopy.HOTSPOT_SECTION_TITLE,
            RigSetupCopy.HOTSPOT_DESCRIPTION,
            RigSetupCopy.VIA_COMPUTER_TITLE,
            RigSetupCopy.VIA_COMPUTER_DESCRIPTION,
        )
        allCopy.forEach { text ->
            assertFalse("Unexpected jargon 'Remote FastAPI' in: $text", text.contains("Remote FastAPI", ignoreCase = true))
            assertFalse("Unexpected jargon 'non-MFi' in: $text", text.contains("non-MFi", ignoreCase = true))
        }
    }

    @Test
    fun `DirectEspWsClient connects to SoftAP ws_device, receives status and sample, and round-trips tare and ping`(): Unit =
        runBlocking {
            val ss = ServerSocket(0, 1, InetAddress.getByName("127.0.0.1"))
            serverSocket = ss
            val port = ss.localPort

            val requestedPath = CompletableDeferred<String>()
            val receivedCommands = CopyOnWriteArrayList<String>()
            val connectedDeferred = CompletableDeferred<Boolean>()
            val statusDeferred = CompletableDeferred<DeviceMessage.Status>()
            val sampleDeferred = CompletableDeferred<DeviceMessage.Sample>()

            thread(isDaemon = true, name = "esp-softap-mock") {
                val socket = ss.accept()
                clientSocket = socket
                val input = BufferedInputStream(socket.getInputStream())
                val output = socket.getOutputStream()

                val headers = readHttpHeaders(input)
                val firstLine = headers.lineSequence().firstOrNull().orEmpty()
                val path = firstLine.split(" ").getOrNull(1).orEmpty()
                requestedPath.complete(path)

                val wsKey = headers.lineSequence()
                    .firstOrNull { it.startsWith("Sec-WebSocket-Key:", ignoreCase = true) }
                    ?.substringAfter(":")
                    ?.trim()
                    .orEmpty()

                val accept = computeWsAccept(wsKey)
                val handshake = (
                    "HTTP/1.1 101 Switching Protocols\r\n" +
                        "Upgrade: websocket\r\n" +
                        "Connection: Upgrade\r\n" +
                        "Sec-WebSocket-Accept: $accept\r\n\r\n"
                    ).toByteArray(Charsets.ISO_8859_1)
                output.write(handshake)
                output.flush()

                while (!socket.isClosed) {
                    val frame = readWsFrame(input) ?: break
                    when (frame.opcode) {
                        0x8 -> break // Close
                        0x9 -> writeWsFrame(output, 0xA, frame.payload) // Pong
                        0x1 -> {
                            val text = String(frame.payload, Charsets.UTF_8)
                            val json = JSONObject(text)
                            val cmd = json.optString("cmd")
                            receivedCommands.add(cmd)
                            when (cmd) {
                                "get_status" -> {
                                    writeWsText(
                                        output,
                                        """{"type":"status","device_id":"esp8266-softap","fw_version":"1.2.0","offset":838860,"scale_factor":420.5,"tared":true,"hx711_ready":true,"transport":"wifi"}""",
                                    )
                                    writeWsText(
                                        output,
                                        """{"type":"sample","device_id":"esp8266-softap","seq":1,"device_ms":100,"raw":840000,"thrust_g":75.2,"thrust_n":0.737,"rate_hz":80.0,"tared":true}""",
                                    )
                                }
                                "tare" -> {
                                    writeWsText(
                                        output,
                                        """{"type":"ack","device_id":"esp8266-softap","cmd":"tare","ok":true,"offset":839100,"scale_factor":420.5,"message":"Tare complete"}""",
                                    )
                                }
                                "ping" -> {
                                    writeWsText(
                                        output,
                                        """{"type":"ack","device_id":"esp8266-softap","cmd":"ping","ok":true,"message":"pong"}""",
                                    )
                                }
                            }
                        }
                    }
                }
            }

            val client = DirectEspWsClient(
                onSample = { sample ->
                    if (!sampleDeferred.isCompleted) sampleDeferred.complete(sample)
                },
                onStatus = { status ->
                    if (!statusDeferred.isCompleted) statusDeferred.complete(status)
                },
                onConnectionChanged = { connected, _, _ ->
                    if (connected && !connectedDeferred.isCompleted) {
                        connectedDeferred.complete(true)
                    }
                },
            )
            espClient = client
            client.connect("ws://127.0.0.1:$port/ws/device")

            assertEquals("/ws/device", withTimeout(5000) { requestedPath.await() })
            assertTrue(withTimeout(5000) { connectedDeferred.await() })

            val status = withTimeout(5000) { statusDeferred.await() }
            assertEquals("esp8266-softap", status.deviceId)
            assertEquals(true, status.hx711Ready)

            val sample = withTimeout(5000) { sampleDeferred.await() }
            assertEquals(75.2, sample.thrustG, 0.01)

            val tareAck: DeviceAckMsg? = client.sendCommandAndAwaitAck("tare", samples = 20, timeoutMs = 5000)
            assertNotNull(tareAck)
            assertTrue(tareAck!!.ok)
            assertEquals("tare", tareAck.cmd)
            assertEquals(839100L, tareAck.offset)

            val pingAck: DeviceAckMsg? = client.sendCommandAndAwaitAck("ping", timeoutMs = 5000)
            assertNotNull(pingAck)
            assertTrue(pingAck!!.ok)
            assertEquals("ping", pingAck.cmd)

            assertTrue(receivedCommands.contains("get_status"))
            assertTrue(receivedCommands.contains("tare"))
            assertTrue(receivedCommands.contains("ping"))
        }

    private fun readHttpHeaders(input: InputStream): String {
        val sb = StringBuilder()
        var state = 0
        while (true) {
            val b = input.read()
            if (b == -1) break
            sb.append(b.toChar())
            state = when (state) {
                0 -> if (b == '\r'.code) 1 else 0
                1 -> if (b == '\n'.code) 2 else if (b == '\r'.code) 1 else 0
                2 -> if (b == '\r'.code) 3 else 0
                3 -> if (b == '\n'.code) break else if (b == '\r'.code) 1 else 0
                else -> 0
            }
        }
        return sb.toString()
    }

    private fun computeWsAccept(key: String): String {
        val concat = key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
        val sha1 = MessageDigest.getInstance("SHA-1").digest(concat.toByteArray(Charsets.ISO_8859_1))
        return Base64.getEncoder().encodeToString(sha1)
    }

    private class WsFrame(val opcode: Int, val payload: ByteArray)

    private fun readWsFrame(input: InputStream): WsFrame? {
        val b0 = input.read()
        if (b0 == -1) return null
        val b1 = input.read()
        if (b1 == -1) return null
        val opcode = b0 and 0x0F
        val masked = (b1 and 0x80) != 0
        var len = (b1 and 0x7F).toLong()
        if (len == 126L) {
            val hi = input.read()
            val lo = input.read()
            if (hi == -1 || lo == -1) return null
            len = ((hi shl 8) or lo).toLong()
        } else if (len == 127L) {
            var v = 0L
            for (i in 0 until 8) {
                val x = input.read()
                if (x == -1) return null
                v = (v shl 8) or x.toLong()
            }
            len = v
        }
        val maskKey = if (masked) ByteArray(4) { readByteOrThrow(input) } else null
        val payload = ByteArray(len.toInt())
        var offset = 0
        while (offset < payload.size) {
            val read = input.read(payload, offset, payload.size - offset)
            if (read == -1) return null
            offset += read
        }
        if (maskKey != null) {
            for (i in payload.indices) {
                payload[i] = (payload[i].toInt() xor maskKey[i % 4].toInt()).toByte()
            }
        }
        return WsFrame(opcode, payload)
    }

    private fun readByteOrThrow(input: InputStream): Byte {
        val b = input.read()
        if (b == -1) throw EOFException("Unexpected EOF")
        return b.toByte()
    }

    private fun writeWsText(output: OutputStream, text: String) {
        writeWsFrame(output, 0x1, text.toByteArray(Charsets.UTF_8))
    }

    private fun writeWsFrame(output: OutputStream, opcode: Int, payload: ByteArray) {
        synchronized(output) {
            output.write(0x80 or (opcode and 0x0F))
            val len = payload.size
            when {
                len < 126 -> output.write(len)
                len <= 65535 -> {
                    output.write(126)
                    output.write((len ushr 8) and 0xFF)
                    output.write(len and 0xFF)
                }
                else -> {
                    output.write(127)
                    for (shift in 56 downTo 0 step 8) {
                        output.write(((len.toLong() ushr shift) and 0xFFL).toInt())
                    }
                }
            }
            output.write(payload)
            output.flush()
        }
    }
}
