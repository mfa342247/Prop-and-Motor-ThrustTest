import Foundation
import SQLite3

public enum ThrustSQLiteError: Error, LocalizedError, Sendable {
    case openFailed(String)
    case prepareFailed(String)
    case stepFailed(String)
    case execFailed(String)
    case directoryUnavailable

    public var errorDescription: String? {
        switch self {
        case .openFailed(let msg): "SQLite open failed: \(msg)"
        case .prepareFailed(let msg): "SQLite prepare failed: \(msg)"
        case .stepFailed(let msg): "SQLite step failed: \(msg)"
        case .execFailed(let msg): "SQLite exec failed: \(msg)"
        case .directoryUnavailable: "Application Support directory is unavailable."
        }
    }
}

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public final class ThrustSQLiteStore: @unchecked Sendable {
    private let lock = NSLock()
    private var db: OpaquePointer?

    public init(path: String? = nil) throws {
        let resolvedPath: String
        if let path {
            resolvedPath = path
        } else {
            guard let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
                throw ThrustSQLiteError.directoryUnavailable
            }
            let dir = appSupport.appendingPathComponent("ThrustBench", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            resolvedPath = dir.appendingPathComponent("thrust_bench.sqlite").path
        }

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(resolvedPath, &handle, flags, nil)
        guard rc == SQLITE_OK, let handle else {
            let msg = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "code \(rc)"
            if let handle { sqlite3_close(handle) }
            throw ThrustSQLiteError.openFailed(msg)
        }
        self.db = handle

        try exec("PRAGMA journal_mode=WAL;")
        try exec("PRAGMA foreign_keys=ON;")
        try createSchema()
    }

    deinit {
        if let db {
            sqlite3_close(db)
        }
    }

    // MARK: - Runs

    public func startRun(
        name: String,
        motorName: String,
        propName: String,
        batteryInfo: String,
        notes: String
    ) throws -> RunMetadata {
        try withLock {
            let startedAt = isoNowString()
            let sql = """
            INSERT INTO runs (name, motor_name, prop_name, battery_info, notes, status, started_at)
            VALUES (?, ?, ?, ?, ?, 'recording', ?);
            """
            let stmt = try prepare(sql)
            defer { sqlite3_finalize(stmt) }

            bindText(stmt, index: 1, value: name)
            bindText(stmt, index: 2, value: motorName)
            bindText(stmt, index: 3, value: propName)
            bindText(stmt, index: 4, value: batteryInfo)
            bindText(stmt, index: 5, value: notes)
            bindText(stmt, index: 6, value: startedAt)

            let rc = sqlite3_step(stmt)
            guard rc == SQLITE_DONE else {
                throw ThrustSQLiteError.stepFailed(lastErrorMessage())
            }
            let rowId = sqlite3_last_insert_rowid(db)
            return RunMetadata(
                id: rowId,
                name: name,
                motorName: motorName,
                propName: propName,
                batteryInfo: batteryInfo,
                notes: notes,
                status: "recording",
                startedAt: startedAt
            )
        }
    }

    public func appendSamples(runId: Int64, samples: [ThrustSample]) throws {
        guard !samples.isEmpty else { return }
        try withLock {
            try exec("BEGIN IMMEDIATE;")
            do {
                let sql = """
                INSERT INTO samples (run_id, seq, device_id, device_ms, elapsed_s, server_ts, raw, thrust_g, rate_hz, tared)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
                """
                let stmt = try prepare(sql)
                defer { sqlite3_finalize(stmt) }

                for s in samples {
                    sqlite3_reset(stmt)
                    sqlite3_clear_bindings(stmt)

                    sqlite3_bind_int64(stmt, 1, runId)
                    sqlite3_bind_int64(stmt, 2, s.seq)
                    bindText(stmt, index: 3, value: s.deviceId)
                    sqlite3_bind_int64(stmt, 4, s.deviceMs)
                    sqlite3_bind_double(stmt, 5, s.elapsedS)
                    sqlite3_bind_double(stmt, 6, s.serverTs)
                    sqlite3_bind_int64(stmt, 7, s.raw)
                    sqlite3_bind_double(stmt, 8, s.thrustG)
                    if let rateHz = s.rateHz {
                        sqlite3_bind_double(stmt, 9, rateHz)
                    } else {
                        sqlite3_bind_null(stmt, 9)
                    }
                    if let tared = s.tared {
                        sqlite3_bind_int(stmt, 10, tared ? 1 : 0)
                    } else {
                        sqlite3_bind_null(stmt, 10)
                    }

                    let rc = sqlite3_step(stmt)
                    guard rc == SQLITE_DONE else {
                        throw ThrustSQLiteError.stepFailed(lastErrorMessage())
                    }
                }
                try exec("COMMIT;")
            } catch {
                try? exec("ROLLBACK;")
                throw error
            }
        }
    }

    public func stopRun(runId: Int64) throws -> RunMetadata? {
        try withLock {
            guard var run = try fetchRunLocked(id: runId) else {
                return nil
            }
            let samples = try fetchSamplesLocked(runId: runId)
            let stats = UnitsAndStats.computeRunStats(samples)
            let endedAt = isoNowString()
            let peakN = stats.peakThrustG * UnitsAndStats.gfToN
            let peakKgf = stats.peakThrustG / 1000.0
            let avgN = stats.avgThrustG * UnitsAndStats.gfToN
            let avgKgf = stats.avgThrustG / 1000.0
            let t0DeviceMs = run.t0DeviceMs ?? samples.first?.deviceMs
            let t0ServerTs = run.t0ServerTs ?? samples.first?.serverTs

            let sql = """
            UPDATE runs
            SET status = 'completed',
                ended_at = ?,
                t0_device_ms = ?,
                t0_server_ts = ?,
                sample_count = ?,
                duration_s = ?,
                peak_thrust_g = ?,
                peak_thrust_n = ?,
                peak_thrust_kgf = ?,
                avg_thrust_g = ?,
                avg_thrust_n = ?,
                avg_thrust_kgf = ?,
                total_impulse_ns = ?
            WHERE id = ?;
            """
            let stmt = try prepare(sql)
            defer { sqlite3_finalize(stmt) }

            bindText(stmt, index: 1, value: endedAt)
            if let t0DeviceMs {
                sqlite3_bind_int64(stmt, 2, t0DeviceMs)
            } else {
                sqlite3_bind_null(stmt, 2)
            }
            if let t0ServerTs {
                sqlite3_bind_double(stmt, 3, t0ServerTs)
            } else {
                sqlite3_bind_null(stmt, 3)
            }
            sqlite3_bind_int64(stmt, 4, Int64(stats.sampleCount))
            sqlite3_bind_double(stmt, 5, stats.durationS)
            sqlite3_bind_double(stmt, 6, stats.peakThrustG)
            sqlite3_bind_double(stmt, 7, peakN)
            sqlite3_bind_double(stmt, 8, peakKgf)
            sqlite3_bind_double(stmt, 9, stats.avgThrustG)
            sqlite3_bind_double(stmt, 10, avgN)
            sqlite3_bind_double(stmt, 11, avgKgf)
            sqlite3_bind_double(stmt, 12, stats.totalImpulseNs)
            sqlite3_bind_int64(stmt, 13, runId)

            let rc = sqlite3_step(stmt)
            guard rc == SQLITE_DONE else {
                throw ThrustSQLiteError.stepFailed(lastErrorMessage())
            }

            run.status = "completed"
            run.endedAt = endedAt
            run.t0DeviceMs = t0DeviceMs
            run.t0ServerTs = t0ServerTs
            run.sampleCount = stats.sampleCount
            run.durationS = stats.durationS
            run.peakThrustG = stats.peakThrustG
            run.peakThrustN = peakN
            run.peakThrustKgf = peakKgf
            run.avgThrustG = stats.avgThrustG
            run.avgThrustN = avgN
            run.avgThrustKgf = avgKgf
            run.totalImpulseNs = stats.totalImpulseNs
            return run
        }
    }

    public func listRuns(limit: Int = 200) throws -> [RunMetadata] {
        try withLock {
            let sql = """
            SELECT id, name, motor_name, prop_name, battery_info, notes, status, started_at, ended_at,
                   t0_device_ms, t0_server_ts, sample_count, duration_s,
                   peak_thrust_g, peak_thrust_n, peak_thrust_kgf,
                   avg_thrust_g, avg_thrust_n, avg_thrust_kgf, total_impulse_ns
            FROM runs
            ORDER BY id DESC
            LIMIT ?;
            """
            let stmt = try prepare(sql)
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int64(stmt, 1, Int64(max(1, limit)))

            var results: [RunMetadata] = []
            while true {
                let rc = sqlite3_step(stmt)
                if rc == SQLITE_ROW {
                    results.append(readRunRow(stmt))
                } else if rc == SQLITE_DONE {
                    break
                } else {
                    throw ThrustSQLiteError.stepFailed(lastErrorMessage())
                }
            }
            return results
        }
    }

    public func runDocument(id: Int64) throws -> LoadedGraphDocument? {
        try withLock {
            guard let run = try fetchRunLocked(id: id) else {
                return nil
            }
            let samples = try fetchSamplesLocked(runId: id)
            return LoadedGraphDocument(
                sourceId: "db:\(id)",
                origin: .database,
                fileName: nil,
                format: "sqlite",
                run: run,
                samples: samples
            )
        }
    }

    public func deleteRun(id: Int64) throws -> Bool {
        try withLock {
            let sql = "DELETE FROM runs WHERE id = ?;"
            let stmt = try prepare(sql)
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int64(stmt, 1, id)

            let rc = sqlite3_step(stmt)
            guard rc == SQLITE_DONE else {
                throw ThrustSQLiteError.stepFailed(lastErrorMessage())
            }
            return sqlite3_changes(db) > 0
        }
    }

    // MARK: - Calibration Profiles

    public func listCalibrationProfiles() throws -> [CalibrationProfile] {
        try withLock {
            let sql = """
            SELECT id, name, offset, scale_factor, is_active, created_at
            FROM calibration_profiles
            ORDER BY is_active DESC, id DESC;
            """
            let stmt = try prepare(sql)
            defer { sqlite3_finalize(stmt) }

            var results: [CalibrationProfile] = []
            while true {
                let rc = sqlite3_step(stmt)
                if rc == SQLITE_ROW {
                    results.append(readCalibrationRow(stmt))
                } else if rc == SQLITE_DONE {
                    break
                } else {
                    throw ThrustSQLiteError.stepFailed(lastErrorMessage())
                }
            }
            return results
        }
    }

    public func createCalibrationProfile(
        name: String,
        offset: Int64,
        scaleFactor: Double,
        activate: Bool
    ) throws -> CalibrationProfile {
        try withLock {
            try exec("BEGIN IMMEDIATE;")
            do {
                if activate {
                    try exec("UPDATE calibration_profiles SET is_active = 0;")
                }
                let createdAt = isoNowString()
                let sql = """
                INSERT INTO calibration_profiles (name, offset, scale_factor, is_active, created_at)
                VALUES (?, ?, ?, ?, ?);
                """
                let stmt = try prepare(sql)
                defer { sqlite3_finalize(stmt) }

                bindText(stmt, index: 1, value: name)
                sqlite3_bind_int64(stmt, 2, offset)
                sqlite3_bind_double(stmt, 3, scaleFactor)
                sqlite3_bind_int(stmt, 4, activate ? 1 : 0)
                bindText(stmt, index: 5, value: createdAt)

                let rc = sqlite3_step(stmt)
                guard rc == SQLITE_DONE else {
                    throw ThrustSQLiteError.stepFailed(lastErrorMessage())
                }
                let rowId = sqlite3_last_insert_rowid(db)
                try exec("COMMIT;")
                return CalibrationProfile(
                    id: rowId,
                    name: name,
                    offset: offset,
                    scaleFactor: scaleFactor,
                    isActive: activate,
                    createdAt: createdAt
                )
            } catch {
                try? exec("ROLLBACK;")
                throw error
            }
        }
    }

    public func activateCalibrationProfile(id: Int64) throws -> CalibrationProfile? {
        try withLock {
            try exec("BEGIN IMMEDIATE;")
            do {
                guard let existing = try fetchCalibrationLocked(id: id) else {
                    try exec("ROLLBACK;")
                    return nil
                }
                try exec("UPDATE calibration_profiles SET is_active = 0;")
                let sql = "UPDATE calibration_profiles SET is_active = 1 WHERE id = ?;"
                let stmt = try prepare(sql)
                defer { sqlite3_finalize(stmt) }
                sqlite3_bind_int64(stmt, 1, id)
                let rc = sqlite3_step(stmt)
                guard rc == SQLITE_DONE else {
                    throw ThrustSQLiteError.stepFailed(lastErrorMessage())
                }
                try exec("COMMIT;")
                return CalibrationProfile(
                    id: existing.id,
                    name: existing.name,
                    offset: existing.offset,
                    scaleFactor: existing.scaleFactor,
                    isActive: true,
                    createdAt: existing.createdAt
                )
            } catch {
                try? exec("ROLLBACK;")
                throw error
            }
        }
    }

    // MARK: - Private Helpers

    private func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    private func isoNowString() -> String {
        Date().ISO8601Format(.iso8601.year().month().day().time(includingFractionalSeconds: true))
    }

    private func createSchema() throws {
        try exec("""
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
            duration_s REAL NOT NULL DEFAULT 0,
            peak_thrust_g REAL NOT NULL DEFAULT 0,
            peak_thrust_n REAL NOT NULL DEFAULT 0,
            peak_thrust_kgf REAL NOT NULL DEFAULT 0,
            avg_thrust_g REAL NOT NULL DEFAULT 0,
            avg_thrust_n REAL NOT NULL DEFAULT 0,
            avg_thrust_kgf REAL NOT NULL DEFAULT 0,
            total_impulse_ns REAL NOT NULL DEFAULT 0
        );
        """)

        try exec("""
        CREATE TABLE IF NOT EXISTS samples (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            run_id INTEGER NOT NULL REFERENCES runs(id) ON DELETE CASCADE,
            seq INTEGER NOT NULL,
            device_id TEXT NOT NULL,
            device_ms INTEGER NOT NULL,
            elapsed_s REAL NOT NULL,
            server_ts REAL NOT NULL,
            raw INTEGER NOT NULL,
            thrust_g REAL NOT NULL,
            rate_hz REAL,
            tared INTEGER
        );
        """)

        try exec("CREATE INDEX IF NOT EXISTS idx_samples_run_elapsed ON samples(run_id, elapsed_s);")

        try exec("""
        CREATE TABLE IF NOT EXISTS calibration_profiles (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            name TEXT NOT NULL,
            offset INTEGER NOT NULL,
            scale_factor REAL NOT NULL,
            is_active INTEGER NOT NULL DEFAULT 0,
            created_at TEXT NOT NULL
        );
        """)
    }

    private func exec(_ sql: String) throws {
        var errMsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errMsg)
        if rc != SQLITE_OK {
            let message = errMsg.map { String(cString: $0) } ?? lastErrorMessage()
            if let errMsg { sqlite3_free(errMsg) }
            throw ThrustSQLiteError.execFailed(message)
        }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK, let stmt else {
            throw ThrustSQLiteError.prepareFailed(lastErrorMessage())
        }
        return stmt
    }

    private func lastErrorMessage() -> String {
        guard let db else { return "database closed" }
        return String(cString: sqlite3_errmsg(db))
    }

    private func bindText(_ stmt: OpaquePointer, index: Int32, value: String) {
        sqlite3_bind_text(stmt, index, value, -1, sqliteTransient)
    }

    private func columnText(_ stmt: OpaquePointer, index: Int32) -> String {
        guard let ptr = sqlite3_column_text(stmt, index) else { return "" }
        return String(cString: ptr)
    }

    private func columnOptionalText(_ stmt: OpaquePointer, index: Int32) -> String? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL,
              let ptr = sqlite3_column_text(stmt, index) else {
            return nil
        }
        return String(cString: ptr)
    }

    private func fetchRunLocked(id: Int64) throws -> RunMetadata? {
        let sql = """
        SELECT id, name, motor_name, prop_name, battery_info, notes, status, started_at, ended_at,
               t0_device_ms, t0_server_ts, sample_count, duration_s,
               peak_thrust_g, peak_thrust_n, peak_thrust_kgf,
               avg_thrust_g, avg_thrust_n, avg_thrust_kgf, total_impulse_ns
        FROM runs
        WHERE id = ?
        LIMIT 1;
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, id)

        let rc = sqlite3_step(stmt)
        if rc == SQLITE_ROW {
            return readRunRow(stmt)
        } else if rc == SQLITE_DONE {
            return nil
        } else {
            throw ThrustSQLiteError.stepFailed(lastErrorMessage())
        }
    }

    private func fetchSamplesLocked(runId: Int64) throws -> [ThrustSample] {
        let sql = """
        SELECT seq, device_id, device_ms, elapsed_s, server_ts, raw, thrust_g, rate_hz, tared
        FROM samples
        WHERE run_id = ?
        ORDER BY elapsed_s ASC, id ASC;
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, runId)

        var samples: [ThrustSample] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                let rateHz: Double? = sqlite3_column_type(stmt, 7) == SQLITE_NULL ? nil : sqlite3_column_double(stmt, 7)
                let tared: Bool? = sqlite3_column_type(stmt, 8) == SQLITE_NULL ? nil : (sqlite3_column_int(stmt, 8) != 0)
                samples.append(ThrustSample(
                    seq: sqlite3_column_int64(stmt, 0),
                    deviceId: columnText(stmt, index: 1),
                    deviceMs: sqlite3_column_int64(stmt, 2),
                    elapsedS: sqlite3_column_double(stmt, 3),
                    serverTs: sqlite3_column_double(stmt, 4),
                    raw: sqlite3_column_int64(stmt, 5),
                    thrustG: sqlite3_column_double(stmt, 6),
                    rateHz: rateHz,
                    tared: tared
                ))
            } else if rc == SQLITE_DONE {
                break
            } else {
                throw ThrustSQLiteError.stepFailed(lastErrorMessage())
            }
        }
        return samples
    }

    private func fetchCalibrationLocked(id: Int64) throws -> CalibrationProfile? {
        let sql = """
        SELECT id, name, offset, scale_factor, is_active, created_at
        FROM calibration_profiles
        WHERE id = ?
        LIMIT 1;
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, id)

        let rc = sqlite3_step(stmt)
        if rc == SQLITE_ROW {
            return readCalibrationRow(stmt)
        } else if rc == SQLITE_DONE {
            return nil
        } else {
            throw ThrustSQLiteError.stepFailed(lastErrorMessage())
        }
    }

    private func readRunRow(_ stmt: OpaquePointer) -> RunMetadata {
        let t0DevMs: Int64? = sqlite3_column_type(stmt, 9) == SQLITE_NULL ? nil : sqlite3_column_int64(stmt, 9)
        let t0SrvTs: Double? = sqlite3_column_type(stmt, 10) == SQLITE_NULL ? nil : sqlite3_column_double(stmt, 10)
        return RunMetadata(
            id: sqlite3_column_int64(stmt, 0),
            name: columnText(stmt, index: 1),
            motorName: columnText(stmt, index: 2),
            propName: columnText(stmt, index: 3),
            batteryInfo: columnText(stmt, index: 4),
            notes: columnText(stmt, index: 5),
            status: columnText(stmt, index: 6),
            startedAt: columnText(stmt, index: 7),
            endedAt: columnOptionalText(stmt, index: 8),
            t0DeviceMs: t0DevMs,
            t0ServerTs: t0SrvTs,
            sampleCount: Int(sqlite3_column_int64(stmt, 11)),
            durationS: sqlite3_column_double(stmt, 12),
            peakThrustG: sqlite3_column_double(stmt, 13),
            peakThrustN: sqlite3_column_double(stmt, 14),
            peakThrustKgf: sqlite3_column_double(stmt, 15),
            avgThrustG: sqlite3_column_double(stmt, 16),
            avgThrustN: sqlite3_column_double(stmt, 17),
            avgThrustKgf: sqlite3_column_double(stmt, 18),
            totalImpulseNs: sqlite3_column_double(stmt, 19)
        )
    }

    private func readCalibrationRow(_ stmt: OpaquePointer) -> CalibrationProfile {
        CalibrationProfile(
            id: sqlite3_column_int64(stmt, 0),
            name: columnText(stmt, index: 1),
            offset: sqlite3_column_int64(stmt, 2),
            scaleFactor: sqlite3_column_double(stmt, 3),
            isActive: sqlite3_column_int(stmt, 4) != 0,
            createdAt: columnText(stmt, index: 5)
        )
    }
}
