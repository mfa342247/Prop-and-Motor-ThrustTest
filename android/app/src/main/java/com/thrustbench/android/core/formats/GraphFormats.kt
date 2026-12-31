package com.thrustbench.android.core.formats

import com.thrustbench.android.core.model.DocumentOrigin
import com.thrustbench.android.core.model.LoadedGraphDocument
import com.thrustbench.android.core.model.RunMetadata
import com.thrustbench.android.core.model.ThrustSample
import com.thrustbench.android.core.model.ThrustUnit
import com.thrustbench.android.core.model.TimeUnit
import com.thrustbench.android.core.physics.Downsample
import com.thrustbench.android.core.physics.UnitsAndStats
import org.json.JSONArray
import org.json.JSONObject
import java.time.Instant
import java.util.Locale
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToLong

object GraphFormats {
    const val THRUST_JSON_SCHEMA = "thrust-bench.run.v1"
    const val THRUST_CSV_FORMAT = "thrust-bench-csv-v1"

    private fun buildRunMetadataFromSamples(
        samples: List<ThrustSample>,
        partial: RunMetadata? = null,
    ): RunMetadata {
        val stats = UnitsAndStats.computeRunStats(samples)
        val peakN = stats.peakThrustG * UnitsAndStats.GF_TO_N
        val avgN = stats.avgThrustG * UnitsAndStats.GF_TO_N
        val startedAt = partial?.startedAt?.takeIf { it.isNotEmpty() } ?: Instant.now().toString()
        val first = samples.firstOrNull()
        return RunMetadata(
            id = partial?.id,
            name = partial?.name?.trim()?.takeIf { it.isNotEmpty() } ?: "Imported Run",
            motorName = partial?.motorName ?: "",
            propName = partial?.propName ?: "",
            batteryInfo = partial?.batteryInfo ?: "",
            notes = partial?.notes ?: "",
            status = partial?.status?.takeIf { it.isNotEmpty() } ?: "completed",
            startedAt = startedAt,
            endedAt = partial?.endedAt ?: startedAt,
            t0DeviceMs = partial?.t0DeviceMs ?: first?.deviceMs,
            t0ServerTs = partial?.t0ServerTs ?: first?.serverTs,
            sampleCount = samples.size,
            durationS = partial?.durationS?.takeIf { it > 0.0 } ?: stats.durationS,
            peakThrustG = partial?.peakThrustG?.takeIf { it != 0.0 } ?: stats.peakThrustG,
            peakThrustN = partial?.peakThrustN?.takeIf { it != 0.0 } ?: peakN,
            peakThrustKgf = partial?.peakThrustKgf?.takeIf { it != 0.0 } ?: (stats.peakThrustG / 1000.0),
            avgThrustG = partial?.avgThrustG?.takeIf { it != 0.0 } ?: stats.avgThrustG,
            avgThrustN = partial?.avgThrustN?.takeIf { it != 0.0 } ?: avgN,
            avgThrustKgf = partial?.avgThrustKgf?.takeIf { it != 0.0 } ?: (stats.avgThrustG / 1000.0),
            totalImpulseNs = partial?.totalImpulseNs?.takeIf { it != 0.0 } ?: stats.totalImpulseNs,
        )
    }

    fun exportThrustJson(
        doc: LoadedGraphDocument,
        timeUnit: TimeUnit,
        thrustUnit: ThrustUnit,
    ): String {
        val run = buildRunMetadataFromSamples(doc.samples, doc.run)
        val runJson = JSONObject().apply {
            if (run.id != null) put("id", run.id)
            put("name", run.name)
            put("motor_name", run.motorName)
            put("prop_name", run.propName)
            put("battery_info", run.batteryInfo)
            put("notes", run.notes)
            put("status", run.status)
            put("started_at", run.startedAt)
            put("ended_at", run.endedAt ?: JSONObject.NULL)
            put("t0_device_ms", run.t0DeviceMs ?: JSONObject.NULL)
            put("t0_server_ts", run.t0ServerTs ?: JSONObject.NULL)
            put("sample_count", run.sampleCount)
            put("duration_s", run.durationS)
            put("peak_thrust_g", run.peakThrustG)
            put("peak_thrust_n", run.peakThrustN)
            put("peak_thrust_kgf", run.peakThrustKgf)
            put("avg_thrust_g", run.avgThrustG)
            put("avg_thrust_n", run.avgThrustN)
            put("avg_thrust_kgf", run.avgThrustKgf)
            put("total_impulse_ns", run.totalImpulseNs)
        }

        val samplesArr = JSONArray()
        for (s in doc.samples) {
            val nRounded = String.format(Locale.US, "%.6f", s.thrustG * UnitsAndStats.GF_TO_N).toDouble()
            val kgfRounded = String.format(Locale.US, "%.6f", s.thrustG / 1000.0).toDouble()
            samplesArr.put(
                JSONObject().apply {
                    put("seq", s.seq)
                    put("device_id", s.deviceId)
                    put("device_ms", s.deviceMs)
                    put("elapsed_s", s.elapsedS)
                    put("server_ts", s.serverTs)
                    put("raw", s.raw)
                    put("thrust_g", s.thrustG)
                    put("thrust_n", nRounded)
                    put("thrust_kgf", kgfRounded)
                },
            )
        }

        val root = JSONObject().apply {
            put("schema", THRUST_JSON_SCHEMA)
            put("g0_m_s2", UnitsAndStats.G0)
            put("exported_at", Instant.now().toString())
            put(
                "preferences",
                JSONObject().apply {
                    put("time_unit", timeUnit.id)
                    put("thrust_unit", thrustUnit.id)
                },
            )
            put("run", runJson)
            put("samples", samplesArr)
        }
        return root.toString(2)
    }

    fun parseThrustJson(text: String, fileName: String = "run.thrust.json"): LoadedGraphDocument {
        val parsed = JSONObject(text)
        val rawSamples = parsed.optJSONArray("samples")
            ?: throw IllegalArgumentException("JSON file contains no sample points")
        if (rawSamples.length() == 0) {
            throw IllegalArgumentException("JSON file contains no sample points")
        }

        val samples = ArrayList<ThrustSample>(rawSamples.length())
        for (idx in 0 until rawSamples.length()) {
            val row = rawSamples.optJSONObject(idx)
                ?: throw IllegalArgumentException("Invalid sample object at index $idx")
            val elapsedS = when {
                row.has("elapsed_s") && !row.isNull("elapsed_s") -> row.optDouble("elapsed_s", Double.NaN)
                row.has("elapsed_ms") && !row.isNull("elapsed_ms") -> row.optDouble("elapsed_ms", Double.NaN) / 1000.0
                else -> idx * 0.02
            }
            val thrustG = when {
                row.has("thrust_g") && !row.isNull("thrust_g") -> row.optDouble("thrust_g", Double.NaN)
                row.has("thrust_n") && !row.isNull("thrust_n") ->
                    UnitsAndStats.thrustToGrams(row.optDouble("thrust_n", Double.NaN), ThrustUnit.NEWTONS)
                row.has("thrust_kgf") && !row.isNull("thrust_kgf") ->
                    UnitsAndStats.thrustToGrams(row.optDouble("thrust_kgf", Double.NaN), ThrustUnit.KGF)
                else -> 0.0
            }
            if (!elapsedS.isFinite() || !thrustG.isFinite()) {
                throw IllegalArgumentException("Invalid numeric sample at index $idx")
            }

            val seq = if (row.has("seq") && !row.isNull("seq")) row.optLong("seq", idx.toLong()) else idx.toLong()
            val deviceId = row.optString("device_id", "").ifEmpty { "imported" }
            val deviceMs = if (row.has("device_ms") && !row.isNull("device_ms")) {
                row.optLong("device_ms", (elapsedS * 1000.0).roundToLong())
            } else {
                (elapsedS * 1000.0).roundToLong()
            }
            val serverTs = if (row.has("server_ts") && !row.isNull("server_ts")) {
                row.optDouble("server_ts", elapsedS).let { if (it.isFinite()) it else elapsedS }
            } else {
                elapsedS
            }
            val raw = if (row.has("raw") && !row.isNull("raw")) row.optLong("raw", 0L) else 0L

            samples.add(
                ThrustSample(
                    seq = seq,
                    deviceId = deviceId,
                    deviceMs = deviceMs,
                    elapsedS = elapsedS,
                    serverTs = serverTs,
                    raw = raw,
                    thrustG = thrustG,
                ),
            )
        }

        samples.sortBy { it.elapsedS }
        val rawRun = parsed.optJSONObject("run")
        val baseName = fileName.replace(Regex("\\.(thrust\\.json|json)$", RegexOption.IGNORE_CASE), "")
        val partialRun = RunMetadata(
            id = if (rawRun != null && rawRun.has("id") && !rawRun.isNull("id")) rawRun.optLong("id") else null,
            name = rawRun?.optString("name", "")?.takeIf { it.isNotBlank() } ?: baseName,
            motorName = rawRun?.optString("motor_name", "") ?: "",
            propName = rawRun?.optString("prop_name", "") ?: "",
            batteryInfo = rawRun?.optString("battery_info", "") ?: "",
            notes = rawRun?.optString("notes", "") ?: "",
            status = "completed",
            startedAt = rawRun?.optString("started_at", "") ?: "",
            endedAt = rawRun?.optString("ended_at", "")?.takeIf { it.isNotEmpty() },
            t0DeviceMs = if (rawRun != null && rawRun.has("t0_device_ms") && !rawRun.isNull("t0_device_ms")) {
                rawRun.optLong("t0_device_ms")
            } else null,
            t0ServerTs = if (rawRun != null && rawRun.has("t0_server_ts") && !rawRun.isNull("t0_server_ts")) {
                rawRun.optDouble("t0_server_ts").takeIf { it.isFinite() }
            } else null,
        )
        val run = buildRunMetadataFromSamples(samples, partialRun)

        return LoadedGraphDocument(
            sourceId = "file:$fileName:${System.currentTimeMillis()}",
            origin = DocumentOrigin.FILE,
            fileName = fileName,
            format = parsed.optString("schema", "").ifEmpty { "json" },
            run = run,
            samples = samples,
        )
    }

    private fun escapeCsvCell(value: String): String {
        return if (value.any { it == ',' || it == '"' || it == '\n' || it == '\r' }) {
            "\"${value.replace("\"", "\"\"")}\""
        } else {
            value
        }
    }

    private fun parseCsvLine(line: String): List<String> {
        val cells = mutableListOf<String>()
        val current = StringBuilder()
        var inQuotes = false
        var i = 0
        while (i < line.length) {
            val ch = line[i]
            if (inQuotes) {
                if (ch == '"' && i + 1 < line.length && line[i + 1] == '"') {
                    current.append('"')
                    i++
                } else if (ch == '"') {
                    inQuotes = false
                } else {
                    current.append(ch)
                }
            } else {
                when (ch) {
                    '"' -> inQuotes = true
                    ',' -> {
                        cells.add(current.toString().trim())
                        current.clear()
                    }
                    else -> current.append(ch)
                }
            }
            i++
        }
        cells.add(current.toString().trim())
        return cells
    }

    fun exportCsv(doc: LoadedGraphDocument): String {
        val run = buildRunMetadataFromSamples(doc.samples, doc.run)
        val lines = mutableListOf(
            "# format: $THRUST_CSV_FORMAT",
            "# g0_m_s2: ${UnitsAndStats.G0}",
            "# name: ${run.name.replace(Regex("\\r?\\n"), " ")}",
            "# motor_name: ${run.motorName.replace(Regex("\\r?\\n"), " ")}",
            "# prop_name: ${run.propName.replace(Regex("\\r?\\n"), " ")}",
            "# battery_info: ${run.batteryInfo.replace(Regex("\\r?\\n"), " ")}",
            "# notes: ${run.notes.replace(Regex("\\r?\\n"), " ")}",
            "# started_at: ${run.startedAt}",
            "# ended_at: ${run.endedAt ?: ""}",
            "elapsed_s,elapsed_ms,thrust_n,thrust_kgf,thrust_gf,thrust_lbf,thrust_ozf,raw_adc,seq,device_ms,device_id",
        )

        for (s in doc.samples) {
            lines.add(
                listOf(
                    String.format(Locale.US, "%.6f", s.elapsedS),
                    String.format(Locale.US, "%.3f", s.elapsedS * 1000.0),
                    String.format(Locale.US, "%.6f", UnitsAndStats.convertThrustFromGrams(s.thrustG, ThrustUnit.NEWTONS)),
                    String.format(Locale.US, "%.6f", UnitsAndStats.convertThrustFromGrams(s.thrustG, ThrustUnit.KGF)),
                    String.format(Locale.US, "%.4f", s.thrustG),
                    String.format(Locale.US, "%.6f", UnitsAndStats.convertThrustFromGrams(s.thrustG, ThrustUnit.LBF)),
                    String.format(Locale.US, "%.5f", UnitsAndStats.convertThrustFromGrams(s.thrustG, ThrustUnit.OZF)),
                    s.raw.toString(),
                    s.seq.toString(),
                    s.deviceMs.toString(),
                    escapeCsvCell(s.deviceId),
                ).joinToString(","),
            )
        }
        return "${lines.joinToString("\n")}\n"
    }

    fun parseCsv(text: String, fileName: String = "run.csv"): LoadedGraphDocument {
        val lines = text.split(Regex("\\r?\\n"))
        val meta = mutableMapOf<String, String>()
        var headerIdx = -1

        for (i in lines.indices) {
            val trimmed = lines[i].trim()
            if (trimmed.isEmpty()) continue
            if (trimmed.startsWith("#")) {
                val colonIdx = trimmed.indexOf(':')
                if (colonIdx > 1) {
                    val key = trimmed.substring(1, colonIdx).trim().lowercase(Locale.US)
                    val value = trimmed.substring(colonIdx + 1).trim()
                    meta[key] = value
                }
                continue
            }
            headerIdx = i
            break
        }

        if (headerIdx == -1) {
            throw IllegalArgumentException("CSV file has no header row")
        }

        val headers = parseCsvLine(lines[headerIdx]).map { it.lowercase(Locale.US) }
        fun col(vararg names: String): Int = headers.indexOfFirst { it in names }

        val idxElapsedS = col("elapsed_s", "time_s", "time", "t")
        val idxElapsedMs = col("elapsed_ms", "time_ms", "ms")
        val idxThrustG = col("thrust_g", "thrust_gf", "gf", "grams")
        val idxThrustN = col("thrust_n", "n", "newtons", "force_n", "thrust")
        val idxThrustKgf = col("thrust_kgf", "kgf", "kg")
        val idxThrustLbf = col("thrust_lbf", "lbf", "lbs")
        val idxRaw = col("raw_adc", "raw")
        val idxSeq = col("seq", "sample")
        val idxDevMs = col("device_ms")
        val idxDevId = col("device_id")
        val idxServerTs = col("server_ts")

        if (idxElapsedS == -1 && idxElapsedMs == -1) {
            throw IllegalArgumentException("CSV requires a time column (elapsed_s or elapsed_ms)")
        }
        if (idxThrustG == -1 && idxThrustN == -1 && idxThrustKgf == -1 && idxThrustLbf == -1) {
            throw IllegalArgumentException("CSV requires a thrust column (thrust_g, thrust_gf, thrust_n, thrust_kgf, or thrust_lbf)")
        }

        val samples = mutableListOf<ThrustSample>()
        for (i in (headerIdx + 1) until lines.size) {
            val trimmed = lines[i].trim()
            if (trimmed.isEmpty() || trimmed.startsWith("#")) continue
            val cells = parseCsvLine(trimmed)
            val elapsedS = if (idxElapsedS != -1) {
                cells.getOrNull(idxElapsedS)?.toDoubleOrNull() ?: Double.NaN
            } else {
                val ms = cells.getOrNull(idxElapsedMs)?.toDoubleOrNull() ?: Double.NaN
                UnitsAndStats.timeToSeconds(ms, TimeUnit.MILLISECONDS)
            }

            var thrustG = Double.NaN
            if (idxThrustG != -1 && !cells.getOrNull(idxThrustG).isNullOrEmpty()) {
                thrustG = cells[idxThrustG].toDoubleOrNull() ?: Double.NaN
            } else if (idxThrustN != -1 && !cells.getOrNull(idxThrustN).isNullOrEmpty()) {
                thrustG = UnitsAndStats.thrustToGrams(
                    cells[idxThrustN].toDoubleOrNull() ?: Double.NaN,
                    ThrustUnit.NEWTONS,
                )
            } else if (idxThrustKgf != -1 && !cells.getOrNull(idxThrustKgf).isNullOrEmpty()) {
                thrustG = UnitsAndStats.thrustToGrams(
                    cells[idxThrustKgf].toDoubleOrNull() ?: Double.NaN,
                    ThrustUnit.KGF,
                )
            } else if (idxThrustLbf != -1 && !cells.getOrNull(idxThrustLbf).isNullOrEmpty()) {
                thrustG = UnitsAndStats.thrustToGrams(
                    cells[idxThrustLbf].toDoubleOrNull() ?: Double.NaN,
                    ThrustUnit.LBF,
                )
            }

            if (!elapsedS.isFinite() || !thrustG.isFinite()) continue

            val seqVal = if (idxSeq != -1) cells.getOrNull(idxSeq)?.toLongOrNull() else null
            val devIdVal = if (idxDevId != -1) cells.getOrNull(idxDevId)?.takeIf { it.isNotEmpty() } else null
            val devMsVal = if (idxDevMs != -1) cells.getOrNull(idxDevMs)?.toLongOrNull() else null
            val serverTsVal = if (idxServerTs != -1) cells.getOrNull(idxServerTs)?.toDoubleOrNull() else null
            val rawVal = if (idxRaw != -1) cells.getOrNull(idxRaw)?.toLongOrNull() else null

            samples.add(
                ThrustSample(
                    seq = seqVal ?: samples.size.toLong(),
                    deviceId = devIdVal ?: "imported-csv",
                    deviceMs = devMsVal ?: (elapsedS * 1000.0).roundToLong(),
                    elapsedS = elapsedS,
                    serverTs = serverTsVal?.takeIf { it.isFinite() } ?: elapsedS,
                    raw = rawVal ?: 0L,
                    thrustG = thrustG,
                ),
            )
        }

        if (samples.isEmpty()) {
            throw IllegalArgumentException("CSV contained no valid numeric sample rows")
        }
        samples.sortBy { it.elapsedS }

        val baseName = fileName.replace(Regex("\\.(csv|tsv)$", RegexOption.IGNORE_CASE), "")
        val run = buildRunMetadataFromSamples(
            samples,
            RunMetadata(
                name = meta["name"]?.takeIf { it.isNotBlank() } ?: baseName,
                motorName = meta["motor_name"] ?: "",
                propName = meta["prop_name"] ?: "",
                batteryInfo = meta["battery_info"] ?: "",
                notes = meta["notes"] ?: "",
                startedAt = meta["started_at"] ?: "",
                endedAt = meta["ended_at"]?.takeIf { it.isNotEmpty() },
                status = "completed",
            ),
        )

        return LoadedGraphDocument(
            sourceId = "file:$fileName:${System.currentTimeMillis()}",
            origin = DocumentOrigin.FILE,
            fileName = fileName,
            format = meta["format"]?.takeIf { it.isNotEmpty() } ?: "csv",
            run = run,
            samples = samples,
        )
    }

    /**
     * Exports industry-standard RASP (.eng) propulsion thrust curve format.
     */
    fun exportRaspEng(doc: LoadedGraphDocument): String {
        val run = buildRunMetadataFromSamples(doc.samples, doc.run)
        val safeToken = (run.motorName.ifBlank { run.name }.ifBlank { "ThrustMotor" })
            .trim()
            .replace(Regex("\\s+"), "_")
            .replace(Regex("[^a-zA-Z0-9._-]"), "")
            .take(32)
            .ifEmpty { "ThrustMotor" }

        val lines = mutableListOf(
            "; Thrust Bench RASP (.eng) Export",
            "; Name: ${run.name}",
            "; Motor: ${run.motorName.ifBlank { "N/A" }} | Prop: ${run.propName.ifBlank { "N/A" }} | Battery: ${run.batteryInfo.ifBlank { "N/A" }}",
            String.format(
                Locale.US,
                "; G0 = %s m/s^2 | Peak = %.3f N | Impulse = %.3f N*s",
                UnitsAndStats.G0.toString(),
                run.peakThrustN,
                run.totalImpulseNs,
            ),
            "$safeToken 30 30 0 0.050 0.100 ThrustBench",
        )

        var prevT = -1.0
        for (s in doc.samples) {
            val t = max(0.0001, s.elapsedS)
            val monoT = if (t <= prevT) prevT + 0.0001 else t
            prevT = monoT
            val forceN = max(0.0, UnitsAndStats.convertThrustFromGrams(s.thrustG, ThrustUnit.NEWTONS))
            lines.add(String.format(Locale.US, "%.4f %.4f", monoT, forceN))
        }
        return "${lines.joinToString("\n")}\n;\n"
    }

    fun parseRaspEng(text: String, fileName: String = "curve.eng"): LoadedGraphDocument {
        val lines = text.split(Regex("\\r?\\n"))
        val commentMeta = mutableMapOf<String, String>()
        var headerLine: String? = null
        val samples = mutableListOf<ThrustSample>()

        val nameRegex = Regex("^;\\s*Name:\\s*(.+)$", RegexOption.IGNORE_CASE)
        val detailsRegex = Regex("^;\\s*Motor:\\s*([^|]+)\\|\\s*Prop:\\s*([^|]+)\\|\\s*Battery:\\s*(.+)$", RegexOption.IGNORE_CASE)

        for (rawLine in lines) {
            val line = rawLine.trim()
            if (line.isEmpty()) continue
            if (line.startsWith(";")) {
                nameRegex.matchEntire(line)?.let { m ->
                    commentMeta["name"] = m.groupValues[1].trim()
                }
                detailsRegex.matchEntire(line)?.let { m ->
                    val motor = m.groupValues[1].trim()
                    val prop = m.groupValues[2].trim()
                    val battery = m.groupValues[3].trim()
                    commentMeta["motor_name"] = if (motor == "N/A") "" else motor
                    commentMeta["prop_name"] = if (prop == "N/A") "" else prop
                    commentMeta["battery_info"] = if (battery == "N/A") "" else battery
                }
                continue
            }
            if (headerLine == null) {
                headerLine = line
                continue
            }
            val parts = line.split(Regex("\\s+"))
            if (parts.size >= 2) {
                val t = parts[0].toDoubleOrNull()
                val forceN = parts[1].toDoubleOrNull()
                if (t != null && forceN != null && t.isFinite() && forceN.isFinite()) {
                    samples.add(
                        ThrustSample(
                            seq = samples.size.toLong(),
                            deviceId = "imported-eng",
                            deviceMs = (t * 1000.0).roundToLong(),
                            elapsedS = t,
                            serverTs = t,
                            raw = 0L,
                            thrustG = UnitsAndStats.thrustToGrams(forceN, ThrustUnit.NEWTONS),
                        ),
                    )
                }
            }
        }

        if (samples.isEmpty()) {
            throw IllegalArgumentException("RASP .eng file contained no valid thrust curve points")
        }
        samples.sortBy { it.elapsedS }

        val headerName = headerLine?.split(Regex("\\s+"))?.firstOrNull() ?: ""
        val baseName = fileName.replace(Regex("\\.eng$", RegexOption.IGNORE_CASE), "")
        val run = buildRunMetadataFromSamples(
            samples,
            RunMetadata(
                name = commentMeta["name"]?.takeIf { it.isNotBlank() } ?: headerName.ifBlank { baseName },
                motorName = commentMeta["motor_name"] ?: headerName,
                propName = commentMeta["prop_name"] ?: "",
                batteryInfo = commentMeta["battery_info"] ?: "",
                status = "completed",
            ),
        )

        return LoadedGraphDocument(
            sourceId = "file:$fileName:${System.currentTimeMillis()}",
            origin = DocumentOrigin.FILE,
            fileName = fileName,
            format = "rasp-eng",
            run = run,
            samples = samples,
        )
    }

    fun parseAnyGraphFile(fileName: String, content: String): LoadedGraphDocument {
        val lower = fileName.lowercase(Locale.US)
        return when {
            lower.endsWith(".json") -> parseThrustJson(content, fileName)
            lower.endsWith(".eng") -> parseRaspEng(content, fileName)
            lower.endsWith(".csv") || lower.endsWith(".tsv") -> parseCsv(content, fileName)
            else -> {
                val trimmed = content.trimStart()
                when {
                    trimmed.startsWith("{") -> parseThrustJson(content, fileName)
                    trimmed.startsWith(";") -> parseRaspEng(content, fileName)
                    else -> parseCsv(content, fileName)
                }
            }
        }
    }

    private fun escapeXml(value: String): String =
        value
            .replace("&", "&amp;")
            .replace("<", "&lt;")
            .replace(">", "&gt;")
            .replace("\"", "&quot;")
            .replace("'", "&apos;")

    fun buildChartSvg(
        doc: LoadedGraphDocument,
        timeUnit: TimeUnit,
        thrustUnit: ThrustUnit,
        comparisonDoc: LoadedGraphDocument? = null,
        isDark: Boolean = false,
        domainS: Pair<Double, Double>? = null,
    ): String {
        val w = 1200
        val h = 720
        val padTop = 96
        val padRight = 44
        val padBottom = 88
        val padLeft = 92
        val plotW = w - padLeft - padRight
        val plotH = h - padTop - padBottom

        val bg = if (isDark) "#141415" else "#fafafa"
        val card = if (isDark) "#19191b" else "#ffffff"
        val text = if (isDark) "#ededed" else "#171717"
        val secondary = if (isDark) "#a1a1a6" else "#525252"
        val muted = if (isDark) "#8c8c94" else "#6b6b70"
        val grid = if (isDark) "rgba(237,237,237,0.09)" else "rgba(23,23,23,0.08)"
        val axis = if (isDark) "rgba(237,237,237,0.22)" else "rgba(23,23,23,0.22)"
        val accent = if (isDark) "#f26b3a" else "#c84317"
        val accentFill = if (isDark) "rgba(242,107,58,0.12)" else "rgba(200,67,23,0.10)"
        val compare = if (isDark) "#9898a0" else "#6b6b70"

        val primarySeries = Downsample.downsampleSamples(doc.samples, 1800)
        val compSeries = comparisonDoc?.let { Downsample.downsampleSamples(it.samples, 1800) } ?: emptyList()

        val minS = domainS?.first ?: (primarySeries.firstOrNull()?.elapsedS ?: 0.0)
        val maxS = domainS?.second ?: max(
            minS + 0.1,
            max(
                primarySeries.lastOrNull()?.elapsedS ?: 1.0,
                compSeries.lastOrNull()?.elapsedS ?: 0.0,
            ),
        )

        val visiblePrimary = primarySeries.filter { it.elapsedS in minS..maxS }
        val visibleComp = compSeries.filter { it.elapsedS in minS..maxS }

        val allThrusts = (visiblePrimary + visibleComp).map {
            UnitsAndStats.convertThrustFromGrams(it.thrustG, thrustUnit)
        }
        val rawMinY = if (allThrusts.isNotEmpty()) min(0.0, allThrusts.min()) else 0.0
        val rawMaxY = if (allThrusts.isNotEmpty()) max(1.0, allThrusts.max()) else 10.0
        val ySpan = max(1e-6, rawMaxY - rawMinY)
        val yMin = if (rawMinY < 0.0) rawMinY - ySpan * 0.08 else 0.0
        val yMax = rawMaxY + ySpan * 0.12

        val xMinUnit = UnitsAndStats.convertTime(minS, timeUnit)
        val xMaxUnit = UnitsAndStats.convertTime(maxS, timeUnit)
        val xTicks = UnitsAndStats.computeNiceTicks(xMinUnit, xMaxUnit, 7)
        val yTicks = UnitsAndStats.computeNiceTicks(yMin, yMax, 6)

        fun mapX(s: Double): Double {
            val t = UnitsAndStats.convertTime(s, timeUnit)
            return padLeft + ((t - xMinUnit) / max(1e-9, xMaxUnit - xMinUnit)) * plotW
        }

        fun mapY(g: Double): Double {
            val v = UnitsAndStats.convertThrustFromGrams(g, thrustUnit)
            return padTop + plotH - ((v - yMin) / max(1e-9, yMax - yMin)) * plotH
        }

        fun toPolyline(pts: List<ThrustSample>): String =
            pts.joinToString(" ") {
                String.format(Locale.US, "%.2f,%.2f", mapX(it.elapsedS), mapY(it.thrustG))
            }

        val primaryPoints = toPolyline(visiblePrimary)
        val baselineY = mapY(0.0)
        val areaPath = if (visiblePrimary.size > 1) {
            val mid = visiblePrimary.joinToString(" L ") {
                String.format(Locale.US, "%.2f,%.2f", mapX(it.elapsedS), mapY(it.thrustG))
            }
            String.format(
                Locale.US,
                "M %.2f,%.2f L %s L %.2f,%.2f Z",
                mapX(visiblePrimary.first().elapsedS),
                baselineY,
                mid,
                mapX(visiblePrimary.last().elapsedS),
                baselineY,
            )
        } else {
            ""
        }

        val stats = UnitsAndStats.computeRunStats(doc.samples)
        val peakX = mapX(stats.peakElapsedS)
        val peakY = mapY(stats.peakThrustG)

        val subtitleParts = listOf(doc.run.motorName, doc.run.propName, doc.run.batteryInfo)
            .filter { it.isNotBlank() }

        val gridLinesSvg = buildString {
            for (tick in yTicks) {
                val y = padTop + plotH - ((tick - yMin) / max(1e-9, yMax - yMin)) * plotH
                append(
                    String.format(
                        Locale.US,
                        "<line x1=\"%d\" y1=\"%.2f\" x2=\"%d\" y2=\"%.2f\" stroke=\"%s\" stroke-width=\"1\"/>\n",
                        padLeft,
                        y,
                        w - padRight,
                        y,
                        grid,
                    ),
                )
                append(
                    String.format(
                        Locale.US,
                        "<text x=\"%d\" y=\"%.2f\" text-anchor=\"end\" fill=\"%s\" font-size=\"12\" font-family=\"ui-monospace, SFMono-Regular, Menlo, monospace\">%.${thrustUnit.decimals}f</text>\n",
                        padLeft - 12,
                        y + 4.0,
                        muted,
                        tick,
                    ),
                )
            }
            for (tick in xTicks) {
                val x = padLeft + ((tick - xMinUnit) / max(1e-9, xMaxUnit - xMinUnit)) * plotW
                append(
                    String.format(
                        Locale.US,
                        "<line x1=\"%.2f\" y1=\"%d\" x2=\"%.2f\" y2=\"%d\" stroke=\"%s\" stroke-width=\"1\"/>\n",
                        x,
                        padTop,
                        x,
                        padTop + plotH,
                        grid,
                    ),
                )
                append(
                    String.format(
                        Locale.US,
                        "<text x=\"%.2f\" y=\"%d\" text-anchor=\"middle\" fill=\"%s\" font-size=\"12\" font-family=\"ui-monospace, SFMono-Regular, Menlo, monospace\">%.${timeUnit.decimals}f</text>\n",
                        x,
                        padTop + plotH + 22,
                        muted,
                        tick,
                    ),
                )
            }
        }

        val compSvg = if (visibleComp.size > 1) {
            "<polyline fill=\"none\" stroke=\"$compare\" stroke-width=\"2\" stroke-dasharray=\"6 4\" points=\"${toPolyline(visibleComp)}\" />"
        } else {
            ""
        }

        val summaryText =
            "Peak ${UnitsAndStats.formatThrust(stats.peakThrustG, thrustUnit)} at ${UnitsAndStats.formatTime(stats.peakElapsedS, timeUnit)}  |  Mean ${UnitsAndStats.formatThrust(stats.avgThrustG, thrustUnit)}  |  Impulse ${UnitsAndStats.formatImpulse(stats.totalImpulseNs, thrustUnit)}  |  Duration ${UnitsAndStats.formatTime(stats.durationS, timeUnit)}  |  G0 = ${UnitsAndStats.G0} m/s²"

        val peakSvg = if (visiblePrimary.isNotEmpty()) {
            String.format(
                Locale.US,
                "<circle cx=\"%.2f\" cy=\"%.2f\" r=\"4.5\" fill=\"%s\" stroke=\"%s\" stroke-width=\"2\" />\n" +
                    "<text x=\"%.2f\" y=\"%.2f\" fill=\"%s\" font-size=\"12\" font-weight=\"500\" font-family=\"ui-monospace, SFMono-Regular, Menlo, monospace\">Peak %s</text>",
                peakX,
                peakY,
                accent,
                card,
                min((w - padRight - 8).toDouble(), peakX + 10.0),
                max((padTop + 16).toDouble(), peakY - 8.0),
                text,
                escapeXml(UnitsAndStats.formatThrust(stats.peakThrustG, thrustUnit)),
            )
        } else {
            ""
        }

        return """<?xml version="1.0" encoding="UTF-8"?>
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 $w $h" width="$w" height="$h">
  <rect width="$w" height="$h" fill="$bg" />
  <rect x="20" y="20" width="${w - 40}" height="${h - 40}" rx="12" fill="$card" stroke="$grid" />
  <text x="$padLeft" y="52" fill="$text" font-size="20" font-weight="600" font-family="-apple-system, BlinkMacSystemFont, 'Segoe UI', sans-serif">${escapeXml(doc.run.name)}</text>
  <text x="$padLeft" y="74" fill="$secondary" font-size="13" font-family="-apple-system, BlinkMacSystemFont, 'Segoe UI', sans-serif">${escapeXml(subtitleParts.joinToString(" · ").ifEmpty { "Thrust Test Bench Run" })}</text>
  $gridLinesSvg
  <rect x="$padLeft" y="$padTop" width="$plotW" height="$plotH" fill="none" stroke="$axis" stroke-width="1" />
  ${if (areaPath.isNotEmpty()) "<path d=\"$areaPath\" fill=\"$accentFill\" />" else ""}
  $compSvg
  ${if (primaryPoints.isNotEmpty()) "<polyline fill=\"none\" stroke=\"$accent\" stroke-width=\"2.5\" stroke-linejoin=\"round\" stroke-linecap=\"round\" points=\"$primaryPoints\" />" else ""}
  $peakSvg
  <text x="${padLeft + plotW / 2}" y="${padTop + plotH + 46}" text-anchor="middle" fill="$secondary" font-size="13" font-family="-apple-system, BlinkMacSystemFont, 'Segoe UI', sans-serif">Time since start (${escapeXml(timeUnit.symbol)})</text>
  <text x="28" y="${padTop + plotH / 2}" text-anchor="middle" transform="rotate(-90 28 ${padTop + plotH / 2})" fill="$secondary" font-size="13" font-family="-apple-system, BlinkMacSystemFont, 'Segoe UI', sans-serif">Thrust (${escapeXml(thrustUnit.symbol)})</text>
  <text x="$padLeft" y="${h - 34}" fill="$muted" font-size="12" font-family="ui-monospace, SFMono-Regular, Menlo, monospace">${escapeXml(summaryText)}</text>
</svg>"""
    }
}
