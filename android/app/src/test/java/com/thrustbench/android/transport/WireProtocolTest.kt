package com.thrustbench.android.transport

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class WireProtocolTest {

    @Test
    fun `parseDeviceMessage ignores non-JSON boot lines`() {
        assertNull(WireProtocol.parseDeviceMessage("ets Jan  8 2013,rst cause:2"))
        assertNull(WireProtocol.parseDeviceMessage("   "))
        assertNull(WireProtocol.parseDeviceMessage("HX711 ready"))
    }

    @Test
    fun `parseDeviceMessage parses sample status and ack`() {
        val sampleLine = """{"type":"sample","device_id":"esp8266-thrust-01","seq":1042,"device_ms":48250,"raw":842150,"thrust_g":412.35,"thrust_n":4.0438,"rate_hz":80.0,"tared":true}"""
        val sample = WireProtocol.parseDeviceMessage(sampleLine) as? DeviceMessage.Sample
        assertNotNull(sample)
        assertEquals("esp8266-thrust-01", sample!!.deviceId)
        assertEquals(1042L, sample.seq)
        assertEquals(48250L, sample.deviceMs)
        assertEquals(842150L, sample.raw)
        assertEquals(412.35, sample.thrustG, 0.001)
        assertEquals(4.0438, sample.thrustN, 0.0001)
        assertEquals(80.0, sample.rateHz!!, 0.01)
        assertEquals(true, sample.tared)

        val statusLine = """{"type":"status","device_id":"esp8266-thrust-01","fw_version":"1.0.0","offset":838860,"scale_factor":420.5,"tared":true,"hx711_ready":true,"transport":"wifi","rssi":-58}"""
        val status = WireProtocol.parseDeviceMessage(statusLine) as? DeviceMessage.Status
        assertNotNull(status)
        assertEquals("1.0.0", status!!.fwVersion)
        assertEquals(838860L, status.offset)
        assertEquals(420.5, status.scaleFactor!!, 0.001)
        assertEquals(-58, status.rssi)

        val ackLine = """{"type":"ack","device_id":"esp8266-thrust-01","cmd":"tare","ok":true,"offset":838860,"scale_factor":420.5,"message":"Tare completed"}"""
        val ack = WireProtocol.parseDeviceMessage(ackLine) as? DeviceMessage.Ack
        assertNotNull(ack)
        assertEquals("tare", ack!!.cmd)
        assertTrue(ack.ok)
        assertEquals("Tare completed", ack.message)
    }

    @Test
    fun `parseHttpIngestRequest parses batch`() {
        val body = """
            {
              "device_id": "esp8266-thrust-01",
              "samples": [
                {"seq": 1, "device_ms": 100, "raw": 840000, "thrust_g": 10.0, "rate_hz": 80.0, "tared": true},
                {"seq": 2, "device_ms": 112, "raw": 840500, "thrust_g": 20.5}
              ]
            }
        """.trimIndent()
        val batch = WireProtocol.parseHttpIngestRequest(body)
        assertNotNull(batch)
        assertEquals("esp8266-thrust-01", batch!!.deviceId)
        assertEquals(2, batch.samples.size)
        assertEquals(10.0, batch.samples[0].thrustG, 0.001)
        assertEquals(20.5 * 0.00980665, batch.samples[1].thrustN, 0.0001)
    }

    @Test
    fun `serializeCommand clamps samples to 1_200`() {
        val overMax = JSONObject(WireProtocol.serializeCommand("tare", samples = 500))
        assertEquals("tare", overMax.getString("cmd"))
        assertEquals(200, overMax.getInt("samples"))

        val underMin = JSONObject(WireProtocol.serializeCommand("calibrate", samples = 0, knownWeightG = 500.0))
        assertEquals(1, underMin.getInt("samples"))
        assertEquals(500.0, underMin.getDouble("known_weight_g"), 0.001)
    }

    @Test
    fun `parseLiveWsEvent parses snapshot sample run_event and device_event`() {
        val snapshotJson = """
            {
              "type": "snapshot",
              "active_run": null,
              "devices": [{"device_id":"esp8266-thrust-01","transport":"wifi","connected":true,"offset":838860,"scale_factor":420.5}],
              "sources": {"simulator": {"running": true}},
              "active_calibration": null,
              "recent_samples": [{"device_id":"esp8266-thrust-01","seq":1,"device_ms":10,"live_elapsed_s":0.5,"server_ts":1000.0,"raw":840000,"thrust_g":15.0}]
            }
        """.trimIndent()
        val snapshot = WireProtocol.parseLiveWsEvent(snapshotJson) as? LiveWsEvent.Snapshot
        assertNotNull(snapshot)
        assertEquals(1, snapshot!!.devices.size)
        assertTrue(snapshot.simulatorRunning)
        assertEquals(1, snapshot.recentSamples.size)

        val sampleEventJson = """
            {
              "type": "sample",
              "run_id": 7,
              "sample": {"device_id":"esp8266-thrust-01","seq":2,"device_ms":22,"elapsed_s":0.12,"server_ts":1000.12,"raw":841000,"thrust_g":25.0}
            }
        """.trimIndent()
        val sampleEvt = WireProtocol.parseLiveWsEvent(sampleEventJson) as? LiveWsEvent.Sample
        assertNotNull(sampleEvt)
        assertEquals(7L, sampleEvt!!.runId)
        assertEquals(25.0, sampleEvt.sample.thrustG, 0.001)

        val runEventJson = """
            {
              "type": "run_event",
              "event": "started",
              "run": {"id":7,"name":"Test Run","status":"recording","started_at":"2026-12-30T15:05:00Z"}
            }
        """.trimIndent()
        val runEvt = WireProtocol.parseLiveWsEvent(runEventJson) as? LiveWsEvent.RunEvent
        assertNotNull(runEvt)
        assertEquals("started", runEvt!!.event)
        assertEquals(7L, runEvt.run.id)

        val deviceEventJson = """
            {
              "type": "device_event",
              "event": "ack",
              "device_id": "esp8266-thrust-01",
              "payload": {"type":"ack","device_id":"esp8266-thrust-01","cmd":"tare","ok":true,"message":"Done"}
            }
        """.trimIndent()
        val devEvt = WireProtocol.parseLiveWsEvent(deviceEventJson) as? LiveWsEvent.DeviceEvent
        assertNotNull(devEvt)
        assertEquals("ack", devEvt!!.event)
        assertEquals("tare", devEvt.ack?.cmd)
        assertTrue(devEvt.ack?.ok == true)
    }
}
