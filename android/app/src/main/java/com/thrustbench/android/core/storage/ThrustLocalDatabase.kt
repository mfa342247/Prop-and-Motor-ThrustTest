package com.thrustbench.android.core.storage

import android.content.ContentValues
import android.content.Context
import android.database.Cursor
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteOpenHelper
import com.thrustbench.android.core.model.CalibrationProfile
import com.thrustbench.android.core.model.DocumentOrigin
import com.thrustbench.android.core.model.LoadedGraphDocument
import com.thrustbench.android.core.model.RunMetadata
import com.thrustbench.android.core.model.ThrustSample
import com.thrustbench.android.core.physics.UnitsAndStats
import java.time.Instant

class ThrustLocalDatabase(context: Context) :
    SQLiteOpenHelper(context, "thrust_bench.db", null, 1) {

    init {
        setWriteAheadLoggingEnabled(true)
    }

    override fun onConfigure(db: SQLiteDatabase) {
        super.onConfigure(db)
        db.setForeignKeyConstraintsEnabled(true)
    }

    override fun onCreate(db: SQLiteDatabase) {
        db.execSQL(
            """
            CREATE TABLE IF NOT EXISTS runs (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT NOT NULL,
                motor_name TEXT NOT NULL DEFAULT '',
                prop_name TEXT NOT NULL DEFAULT '',
                battery_info TEXT NOT NULL DEFAULT '',
                notes TEXT NOT NULL DEFAULT '',
                status TEXT NOT NULL DEFAULT 'recording',
                started_at TEXT NOT NULL,
                ended_at TEXT,
                t0_device_ms INTEGER,
                t0_server_ts REAL,
                sample_count INTEGER NOT NULL DEFAULT 0,
                duration_s REAL NOT NULL DEFAULT 0.0,
                peak_thrust_g REAL NOT NULL DEFAULT 0.0,
                peak_thrust_n REAL NOT NULL DEFAULT 0.0,
                peak_thrust_kgf REAL NOT NULL DEFAULT 0.0,
                avg_thrust_g REAL NOT NULL DEFAULT 0.0,
                avg_thrust_n REAL NOT NULL DEFAULT 0.0,
                avg_thrust_kgf REAL NOT NULL DEFAULT 0.0,
                total_impulse_ns REAL NOT NULL DEFAULT 0.0
            )
            """.trimIndent(),
        )

        db.execSQL(
            """
            CREATE TABLE IF NOT EXISTS run_samples (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                run_id INTEGER NOT NULL,
                seq INTEGER NOT NULL,
                device_id TEXT NOT NULL,
                device_ms INTEGER NOT NULL,
                elapsed_s REAL NOT NULL,
                server_ts REAL NOT NULL,
                raw INTEGER NOT NULL,
                thrust_g REAL NOT NULL,
                rate_hz REAL,
                tared INTEGER,
                FOREIGN KEY(run_id) REFERENCES runs(id) ON DELETE CASCADE
            )
            """.trimIndent(),
        )

        db.execSQL(
            "CREATE INDEX IF NOT EXISTS idx_run_samples_run_elapsed ON run_samples(run_id, elapsed_s, seq)",
        )

        db.execSQL(
            """
            CREATE TABLE IF NOT EXISTS calibration_profiles (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT NOT NULL,
                offset INTEGER NOT NULL,
                scale_factor REAL NOT NULL,
                is_active INTEGER NOT NULL DEFAULT 0,
                created_at TEXT NOT NULL
            )
            """.trimIndent(),
        )
    }

    override fun onUpgrade(db: SQLiteDatabase, oldVersion: Int, newVersion: Int) {
        // Schema v1
    }

    fun startRun(
        name: String,
        motorName: String,
        propName: String,
        batteryInfo: String,
        notes: String,
    ): RunMetadata {
        val startedAt = Instant.now().toString()
        val cleanName = name.trim().ifEmpty { "Run $startedAt" }
        val db = writableDatabase
        val values = ContentValues().apply {
            put("name", cleanName)
            put("motor_name", motorName)
            put("prop_name", propName)
            put("battery_info", batteryInfo)
            put("notes", notes)
            put("status", "recording")
            put("started_at", startedAt)
        }
        val id = db.insertOrThrow("runs", null, values)
        return RunMetadata(
            id = id,
            name = cleanName,
            motorName = motorName,
            propName = propName,
            batteryInfo = batteryInfo,
            notes = notes,
            status = "recording",
            startedAt = startedAt,
        )
    }

    fun appendSamples(runId: Long, samples: List<ThrustSample>) {
        if (samples.isEmpty()) return
        val db = writableDatabase
        db.beginTransaction()
        try {
            val stmt = db.compileStatement(
                """
                INSERT INTO run_samples (
                    run_id, seq, device_id, device_ms, elapsed_s, server_ts, raw, thrust_g, rate_hz, tared
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """.trimIndent(),
            )
            for (s in samples) {
                stmt.clearBindings()
                stmt.bindLong(1, runId)
                stmt.bindLong(2, s.seq)
                stmt.bindString(3, s.deviceId)
                stmt.bindLong(4, s.deviceMs)
                stmt.bindDouble(5, s.elapsedS)
                stmt.bindDouble(6, s.serverTs)
                stmt.bindLong(7, s.raw)
                stmt.bindDouble(8, s.thrustG)
                if (s.rateHz != null) stmt.bindDouble(9, s.rateHz) else stmt.bindNull(9)
                if (s.tared != null) stmt.bindLong(10, if (s.tared) 1L else 0L) else stmt.bindNull(10)
                stmt.executeInsert()
            }
            stmt.close()

            db.execSQL(
                "UPDATE runs SET sample_count = sample_count + ? WHERE id = ?",
                arrayOf<Any>(samples.size, runId),
            )
            db.setTransactionSuccessful()
        } finally {
            db.endTransaction()
        }
    }

    fun stopRun(runId: Long): RunMetadata? {
        val db = writableDatabase
        val existing = getRunMetadata(db, runId) ?: return null
        val samples = loadSamplesForRun(db, runId)
        val stats = UnitsAndStats.computeRunStats(samples)
        val endedAt = Instant.now().toString()
        val first = samples.firstOrNull()
        val t0DeviceMs = existing.t0DeviceMs ?: first?.deviceMs
        val t0ServerTs = existing.t0ServerTs ?: first?.serverTs
        val peakN = stats.peakThrustG * UnitsAndStats.GF_TO_N
        val peakKgf = stats.peakThrustG / 1000.0
        val avgN = stats.avgThrustG * UnitsAndStats.GF_TO_N
        val avgKgf = stats.avgThrustG / 1000.0

        val values = ContentValues().apply {
            put("status", "completed")
            put("ended_at", endedAt)
            if (t0DeviceMs != null) put("t0_device_ms", t0DeviceMs) else putNull("t0_device_ms")
            if (t0ServerTs != null) put("t0_server_ts", t0ServerTs) else putNull("t0_server_ts")
            put("sample_count", stats.sampleCount)
            put("duration_s", stats.durationS)
            put("peak_thrust_g", stats.peakThrustG)
            put("peak_thrust_n", peakN)
            put("peak_thrust_kgf", peakKgf)
            put("avg_thrust_g", stats.avgThrustG)
            put("avg_thrust_n", avgN)
            put("avg_thrust_kgf", avgKgf)
            put("total_impulse_ns", stats.totalImpulseNs)
        }
        db.update("runs", values, "id = ?", arrayOf(runId.toString()))
        return getRunMetadata(db, runId)
    }

    fun listRuns(limit: Int = 200): List<RunMetadata> {
        val db = readableDatabase
        val result = mutableListOf<RunMetadata>()
        db.rawQuery(
            "SELECT * FROM runs ORDER BY id DESC LIMIT ?",
            arrayOf(limit.toString()),
        ).use { cursor ->
            while (cursor.moveToNext()) {
                result.add(cursorToRunMetadata(cursor))
            }
        }
        return result
    }

    fun getRunDocument(runId: Long): LoadedGraphDocument? {
        val db = readableDatabase
        val run = getRunMetadata(db, runId) ?: return null
        val samples = loadSamplesForRun(db, runId)
        return LoadedGraphDocument(
            sourceId = "db:$runId",
            origin = DocumentOrigin.DATABASE,
            fileName = null,
            format = "sqlite",
            run = run,
            samples = samples,
        )
    }

    fun deleteRun(runId: Long): Boolean {
        val db = writableDatabase
        val rows = db.delete("runs", "id = ?", arrayOf(runId.toString()))
        return rows > 0
    }

    fun listCalibrationProfiles(): List<CalibrationProfile> {
        val db = readableDatabase
        val result = mutableListOf<CalibrationProfile>()
        db.rawQuery(
            "SELECT * FROM calibration_profiles ORDER BY is_active DESC, id DESC",
            null,
        ).use { cursor ->
            while (cursor.moveToNext()) {
                result.add(cursorToCalibrationProfile(cursor))
            }
        }
        return result
    }

    fun createCalibrationProfile(
        name: String,
        offset: Long,
        scaleFactor: Double,
        activate: Boolean,
    ): CalibrationProfile {
        val db = writableDatabase
        val createdAt = Instant.now().toString()
        val cleanName = name.trim().ifEmpty { "Profile $createdAt" }
        var id = -1L
        db.beginTransaction()
        try {
            if (activate) {
                db.execSQL("UPDATE calibration_profiles SET is_active = 0")
            }
            val values = ContentValues().apply {
                put("name", cleanName)
                put("offset", offset)
                put("scale_factor", scaleFactor)
                put("is_active", if (activate) 1 else 0)
                put("created_at", createdAt)
            }
            id = db.insertOrThrow("calibration_profiles", null, values)
            db.setTransactionSuccessful()
        } finally {
            db.endTransaction()
        }
        return CalibrationProfile(
            id = id,
            name = cleanName,
            offset = offset,
            scaleFactor = scaleFactor,
            isActive = activate,
            createdAt = createdAt,
        )
    }

    fun activateCalibrationProfile(profileId: Long): CalibrationProfile? {
        val db = writableDatabase
        var updated: CalibrationProfile? = null
        db.beginTransaction()
        try {
            db.execSQL("UPDATE calibration_profiles SET is_active = 0")
            val values = ContentValues().apply { put("is_active", 1) }
            val count = db.update("calibration_profiles", values, "id = ?", arrayOf(profileId.toString()))
            if (count > 0) {
                db.rawQuery(
                    "SELECT * FROM calibration_profiles WHERE id = ? LIMIT 1",
                    arrayOf(profileId.toString()),
                ).use { cursor ->
                    if (cursor.moveToFirst()) {
                        updated = cursorToCalibrationProfile(cursor)
                    }
                }
            }
            db.setTransactionSuccessful()
        } finally {
            db.endTransaction()
        }
        return updated
    }

    private fun getRunMetadata(db: SQLiteDatabase, runId: Long): RunMetadata? {
        db.rawQuery(
            "SELECT * FROM runs WHERE id = ? LIMIT 1",
            arrayOf(runId.toString()),
        ).use { cursor ->
            return if (cursor.moveToFirst()) cursorToRunMetadata(cursor) else null
        }
    }

    private fun loadSamplesForRun(db: SQLiteDatabase, runId: Long): List<ThrustSample> {
        val samples = mutableListOf<ThrustSample>()
        db.rawQuery(
            "SELECT * FROM run_samples WHERE run_id = ? ORDER BY elapsed_s ASC, seq ASC",
            arrayOf(runId.toString()),
        ).use { cursor ->
            val idxSeq = cursor.getColumnIndexOrThrow("seq")
            val idxDevId = cursor.getColumnIndexOrThrow("device_id")
            val idxDevMs = cursor.getColumnIndexOrThrow("device_ms")
            val idxElapsedS = cursor.getColumnIndexOrThrow("elapsed_s")
            val idxServerTs = cursor.getColumnIndexOrThrow("server_ts")
            val idxRaw = cursor.getColumnIndexOrThrow("raw")
            val idxThrustG = cursor.getColumnIndexOrThrow("thrust_g")
            val idxRateHz = cursor.getColumnIndexOrThrow("rate_hz")
            val idxTared = cursor.getColumnIndexOrThrow("tared")

            while (cursor.moveToNext()) {
                samples.add(
                    ThrustSample(
                        seq = cursor.getLong(idxSeq),
                        deviceId = cursor.getString(idxDevId),
                        deviceMs = cursor.getLong(idxDevMs),
                        elapsedS = cursor.getDouble(idxElapsedS),
                        serverTs = cursor.getDouble(idxServerTs),
                        raw = cursor.getLong(idxRaw),
                        thrustG = cursor.getDouble(idxThrustG),
                        rateHz = if (cursor.isNull(idxRateHz)) null else cursor.getDouble(idxRateHz),
                        tared = if (cursor.isNull(idxTared)) null else cursor.getInt(idxTared) != 0,
                    ),
                )
            }
        }
        return samples
    }

    private fun cursorToRunMetadata(cursor: Cursor): RunMetadata {
        val idxEnded = cursor.getColumnIndexOrThrow("ended_at")
        val idxT0Dev = cursor.getColumnIndexOrThrow("t0_device_ms")
        val idxT0Srv = cursor.getColumnIndexOrThrow("t0_server_ts")
        return RunMetadata(
            id = cursor.getLong(cursor.getColumnIndexOrThrow("id")),
            name = cursor.getString(cursor.getColumnIndexOrThrow("name")),
            motorName = cursor.getString(cursor.getColumnIndexOrThrow("motor_name")),
            propName = cursor.getString(cursor.getColumnIndexOrThrow("prop_name")),
            batteryInfo = cursor.getString(cursor.getColumnIndexOrThrow("battery_info")),
            notes = cursor.getString(cursor.getColumnIndexOrThrow("notes")),
            status = cursor.getString(cursor.getColumnIndexOrThrow("status")),
            startedAt = cursor.getString(cursor.getColumnIndexOrThrow("started_at")),
            endedAt = if (cursor.isNull(idxEnded)) null else cursor.getString(idxEnded),
            t0DeviceMs = if (cursor.isNull(idxT0Dev)) null else cursor.getLong(idxT0Dev),
            t0ServerTs = if (cursor.isNull(idxT0Srv)) null else cursor.getDouble(idxT0Srv),
            sampleCount = cursor.getInt(cursor.getColumnIndexOrThrow("sample_count")),
            durationS = cursor.getDouble(cursor.getColumnIndexOrThrow("duration_s")),
            peakThrustG = cursor.getDouble(cursor.getColumnIndexOrThrow("peak_thrust_g")),
            peakThrustN = cursor.getDouble(cursor.getColumnIndexOrThrow("peak_thrust_n")),
            peakThrustKgf = cursor.getDouble(cursor.getColumnIndexOrThrow("peak_thrust_kgf")),
            avgThrustG = cursor.getDouble(cursor.getColumnIndexOrThrow("avg_thrust_g")),
            avgThrustN = cursor.getDouble(cursor.getColumnIndexOrThrow("avg_thrust_n")),
            avgThrustKgf = cursor.getDouble(cursor.getColumnIndexOrThrow("avg_thrust_kgf")),
            totalImpulseNs = cursor.getDouble(cursor.getColumnIndexOrThrow("total_impulse_ns")),
        )
    }

    private fun cursorToCalibrationProfile(cursor: Cursor): CalibrationProfile =
        CalibrationProfile(
            id = cursor.getLong(cursor.getColumnIndexOrThrow("id")),
            name = cursor.getString(cursor.getColumnIndexOrThrow("name")),
            offset = cursor.getLong(cursor.getColumnIndexOrThrow("offset")),
            scaleFactor = cursor.getDouble(cursor.getColumnIndexOrThrow("scale_factor")),
            isActive = cursor.getInt(cursor.getColumnIndexOrThrow("is_active")) != 0,
            createdAt = cursor.getString(cursor.getColumnIndexOrThrow("created_at")),
        )
}
