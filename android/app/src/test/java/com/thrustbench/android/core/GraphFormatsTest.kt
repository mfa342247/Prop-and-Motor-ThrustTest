package com.thrustbench.android.core

import com.thrustbench.android.core.formats.GraphFormats
import com.thrustbench.android.core.model.DocumentOrigin
import com.thrustbench.android.core.model.LoadedGraphDocument
import com.thrustbench.android.core.model.RunMetadata
import com.thrustbench.android.core.model.ThrustSample
import com.thrustbench.android.core.model.ThrustUnit
import com.thrustbench.android.core.model.TimeUnit
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class GraphFormatsTest {

    private fun sampleDoc(): LoadedGraphDocument {
        val samples = listOf(
            ThrustSample(seq = 0, deviceId = "esp32-1", deviceMs = 1000, elapsedS = 0.0, serverTs = 100.0, raw = 1000, thrustG = 0.0),
            ThrustSample(seq = 1, deviceId = "esp32-1", deviceMs = 1500, elapsedS = 0.5, serverTs = 100.5, raw = 5000, thrustG = 600.0),
            ThrustSample(seq = 2, deviceId = "esp32-1", deviceMs = 2000, elapsedS = 1.0, serverTs = 101.0, raw = 9000, thrustG = 1200.0),
            ThrustSample(seq = 3, deviceId = "esp32-1", deviceMs = 2500, elapsedS = 1.5, serverTs = 101.5, raw = 2000, thrustG = 200.0),
        )
        return LoadedGraphDocument(
            sourceId = "test:1",
            origin = DocumentOrigin.DATABASE,
            run = RunMetadata(
                id = 7,
                name = "2306 2400KV Bench",
                motorName = "T-Motor 2306",
                propName = "5x4.3x3",
                batteryInfo = "4S 1500mAh",
                notes = "Clean static test",
                startedAt = "2026-12-30T10:00:00Z",
            ),
            samples = samples,
        )
    }

    @Test
    fun `thrust json export and parse round-trip preserves metadata and samples`() {
        val doc = sampleDoc()
        val jsonText = GraphFormats.exportThrustJson(doc, TimeUnit.SECONDS, ThrustUnit.NEWTONS)
        val root = JSONObject(jsonText)
        assertEquals(GraphFormats.THRUST_JSON_SCHEMA, root.getString("schema"))
        assertEquals("s", root.getJSONObject("preferences").getString("time_unit"))
        assertEquals("n", root.getJSONObject("preferences").getString("thrust_unit"))

        val parsed = GraphFormats.parseThrustJson(jsonText, "bench.thrust.json")
        assertEquals(DocumentOrigin.FILE, parsed.origin)
        assertEquals(GraphFormats.THRUST_JSON_SCHEMA, parsed.format)
        assertEquals("2306 2400KV Bench", parsed.run.name)
        assertEquals("T-Motor 2306", parsed.run.motorName)
        assertEquals("5x4.3x3", parsed.run.propName)
        assertEquals("4S 1500mAh", parsed.run.batteryInfo)
        assertEquals(doc.samples.size, parsed.samples.size)
        for (i in doc.samples.indices) {
            assertEquals(doc.samples[i].elapsedS, parsed.samples[i].elapsedS, 1e-6)
            assertEquals(doc.samples[i].thrustG, parsed.samples[i].thrustG, 1e-6)
            assertEquals(doc.samples[i].seq, parsed.samples[i].seq)
        }
    }

    @Test
    fun `csv export and parse round-trip preserves metadata and samples`() {
        val doc = sampleDoc()
        val csv = GraphFormats.exportCsv(doc)
        assertTrue(csv.contains("# format: ${GraphFormats.THRUST_CSV_FORMAT}"))
        assertTrue(csv.contains("elapsed_s,elapsed_ms,thrust_n,thrust_kgf,thrust_gf,thrust_lbf,thrust_ozf,raw_adc,seq,device_ms,device_id"))

        val parsed = GraphFormats.parseAnyGraphFile("run.csv", csv)
        assertEquals("2306 2400KV Bench", parsed.run.name)
        assertEquals("T-Motor 2306", parsed.run.motorName)
        assertEquals("5x4.3x3", parsed.run.propName)
        assertEquals(doc.samples.size, parsed.samples.size)
        for (i in doc.samples.indices) {
            assertEquals(doc.samples[i].elapsedS, parsed.samples[i].elapsedS, 1e-5)
            assertEquals(doc.samples[i].thrustG, parsed.samples[i].thrustG, 1e-3)
        }
    }

    @Test
    fun `rasp eng export and parse round-trip preserves curve`() {
        val doc = sampleDoc()
        val eng = GraphFormats.exportRaspEng(doc)
        assertTrue(eng.contains("; Thrust Bench RASP (.eng) Export"))
        assertTrue(eng.trimEnd().endsWith(";"))

        val parsed = GraphFormats.parseAnyGraphFile("motor.eng", eng)
        assertEquals("2306 2400KV Bench", parsed.run.name)
        assertEquals("T-Motor 2306", parsed.run.motorName)
        assertEquals(doc.samples.size, parsed.samples.size)
        assertEquals(1200.0, parsed.samples[2].thrustG, 0.2)
    }

    @Test
    fun `buildChartSvg produces valid 1200x720 SVG with curve and peak annotation`() {
        val doc = sampleDoc()
        val svg = GraphFormats.buildChartSvg(
            doc = doc,
            timeUnit = TimeUnit.SECONDS,
            thrustUnit = ThrustUnit.NEWTONS,
            comparisonDoc = doc,
            isDark = true,
        )
        assertTrue(svg.startsWith("<?xml version=\"1.0\""))
        assertTrue(svg.contains("viewBox=\"0 0 1200 720\""))
        assertTrue(svg.contains("2306 2400KV Bench"))
        assertTrue(svg.contains("Peak 11.77 N"))
        assertTrue(svg.contains("stroke-dasharray=\"6 4\""))
    }
}
