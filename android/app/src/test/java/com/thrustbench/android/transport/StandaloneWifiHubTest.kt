package com.thrustbench.android.transport

import com.thrustbench.android.core.model.DeviceAckMsg
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.TimeUnit

class StandaloneWifiHubTest {

    private var hub: StandaloneWifiHub? = null

    @After
    fun tearDown() {
        hub?.stop()
        hub = null
    }

    @Test
    fun `http ingest and health endpoints work on loopback`() {
        val receivedSamples = CopyOnWriteArrayList<DeviceMessage.Sample>()
        val server = StandaloneWifiHub(
            onSample = { sample, _ -> receivedSamples.add(sample) },
            activeRunIdProvider = { 42L },
        )
        hub = server
        val port = server.start(port = 0)
        assertTrue(port > 0)

        val client = OkHttpClient.Builder()
            .connectTimeout(5, TimeUnit.SECONDS)
            .build()

        // 1. GET /api/v1/health
        val healthReq = Request.Builder()
            .url("http://127.0.0.1:$port/api/v1/health")
            .get()
            .build()
        client.newCall(healthReq).execute().use { resp ->
            assertEquals(200, resp.code)
            val json = JSONObject(resp.body!!.string())
            assertEquals("ok", json.getString("status"))
            assertEquals(42L, json.getLong("active_run_id"))
        }

        // 2. POST /api/v1/ingest
        val ingestBody = """
            {
              "device_id": "esp8266-test",
              "samples": [
                {"seq": 10, "device_ms": 1000, "raw": 840000, "thrust_g": 123.4, "rate_hz": 80.0, "tared": true},
                {"seq": 11, "device_ms": 1012, "raw": 840500, "thrust_g": 145.6, "rate_hz": 80.0, "tared": true}
              ]
            }
        """.trimIndent().toRequestBody("application/json".toMediaType())

        val ingestReq = Request.Builder()
            .url("http://127.0.0.1:$port/api/v1/ingest")
            .post(ingestBody)
            .build()
        client.newCall(ingestReq).execute().use { resp ->
            assertEquals(200, resp.code)
            val json = JSONObject(resp.body!!.string())
            assertEquals(2, json.getInt("accepted"))
            assertEquals(42L, json.getLong("active_run_id"))
        }

        assertEquals(2, receivedSamples.size)
        assertEquals(123.4, receivedSamples[0].thrustG, 0.01)
    }

    @Test
    fun `websocket device exchanges status sample tare and ack`(): Unit = runBlocking {
        val receivedSamples = CopyOnWriteArrayList<DeviceMessage.Sample>()
        val receivedStatus = CompletableDeferred<DeviceMessage.Status>()
        val server = StandaloneWifiHub(
            onSample = { sample, _ -> receivedSamples.add(sample) },
            onStatus = { status -> receivedStatus.complete(status) },
        )
        hub = server
        val port = server.start(port = 0)

        val client = OkHttpClient.Builder()
            .connectTimeout(5, TimeUnit.SECONDS)
            .build()

        val wsOpened = CompletableDeferred<WebSocket>()
        val receivedCmd = CompletableDeferred<String>()

        val ws = client.newWebSocket(
            Request.Builder().url("ws://127.0.0.1:$port/ws/device").build(),
            object : WebSocketListener() {
                override fun onOpen(webSocket: WebSocket, response: Response) {
                    wsOpened.complete(webSocket)
                }

                override fun onMessage(webSocket: WebSocket, text: String) {
                    receivedCmd.complete(text)
                    val cmd = JSONObject(text).optString("cmd")
                    if (cmd == "tare") {
                        webSocket.send(
                            """{"type":"ack","device_id":"esp8266-test","cmd":"tare","ok":true,"offset":839000,"scale_factor":420.5,"message":"Tare completed"}""",
                        )
                    }
                }
            },
        )

        val socket = withTimeout(5000) { wsOpened.await() }
        socket.send("""{"type":"status","device_id":"esp8266-test","fw_version":"1.0.0","offset":838860,"scale_factor":420.5,"tared":true,"hx711_ready":true,"transport":"wifi"}""")
        socket.send("""{"type":"sample","device_id":"esp8266-test","seq":1,"device_ms":500,"raw":840000,"thrust_g":55.5,"thrust_n":0.544,"rate_hz":80.0,"tared":true}""")

        val status = withTimeout(5000) { receivedStatus.await() }
        assertEquals("esp8266-test", status.deviceId)

        val ack: DeviceAckMsg? = server.sendCommandAndAwaitAck("tare", samples = 20, timeoutMs = 5000)
        assertNotNull(ack)
        assertTrue(ack!!.ok)
        assertEquals("tare", ack.cmd)
        assertEquals(839000L, ack.offset)

        val cmdJson = JSONObject(withTimeout(5000) { receivedCmd.await() })
        assertEquals("tare", cmdJson.getString("cmd"))
        assertEquals(20, cmdJson.getInt("samples"))
        assertEquals(1, receivedSamples.size)

        ws.close(1000, "done")
    }
}
