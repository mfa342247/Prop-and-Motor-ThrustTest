import Foundation

public enum GraphFormatsError: Error, LocalizedError, Sendable {
    case invalidUtf8
    case invalidJson
    case emptySamples
    case invalidSample(Int)
    case missingCsvHeader
    case missingCsvTimeColumn
    case missingCsvThrustColumn
    case emptyCsvRows
    case emptyRaspCurve

    public var errorDescription: String? {
        switch self {
        case .invalidUtf8: "File is not valid UTF-8 text."
        case .invalidJson: "Invalid JSON graph file."
        case .emptySamples: "JSON file contains no sample points."
        case .invalidSample(let idx): "Invalid numeric sample at index \(idx)."
        case .missingCsvHeader: "CSV file has no header row."
        case .missingCsvTimeColumn: "CSV requires a time column (elapsed_s or elapsed_ms)."
        case .missingCsvThrustColumn: "CSV requires a thrust column (thrust_g, thrust_gf, thrust_n, thrust_kgf, or thrust_lbf)."
        case .emptyCsvRows: "CSV contained no valid numeric sample rows."
        case .emptyRaspCurve: "RASP .eng file contained no valid thrust curve points."
        }
    }
}

public enum GraphFormats {
    public static let thrustJsonSchema = "thrust-bench.run.v1"
    public static let thrustCsvFormat = "thrust-bench-csv-v1"

    private static let posixLocale = Locale(identifier: "en_US_POSIX")

    private static func isoNowString() -> String {
        Date().ISO8601Format(.iso8601.year().month().day().time(includingFractionalSeconds: true))
    }

    private static func roundFixed(_ value: Double, decimals: Int) -> Double {
        let factor = pow(10.0, Double(decimals))
        return (value * factor).rounded() / factor
    }

    private static func buildRunMetadataFromSamples(
        _ samples: [ThrustSample],
        partial: RunMetadata? = nil,
        fallbackName: String = "Imported Run"
    ) -> RunMetadata {
        let stats = UnitsAndStats.computeRunStats(samples)
        let peakN = stats.peakThrustG * UnitsAndStats.gfToN
        let avgN = stats.avgThrustG * UnitsAndStats.gfToN
        let now = isoNowString()
        let startedAt = (partial?.startedAt.isEmpty == false) ? partial!.startedAt : now
        let trimmedName = partial?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedName = trimmedName.isEmpty ? fallbackName : trimmedName

        return RunMetadata(
            id: partial?.id,
            name: resolvedName,
            motorName: partial?.motorName ?? "",
            propName: partial?.propName ?? "",
            batteryInfo: partial?.batteryInfo ?? "",
            notes: partial?.notes ?? "",
            status: (partial?.status.isEmpty == false) ? partial!.status : "completed",
            startedAt: startedAt,
            endedAt: partial?.endedAt ?? startedAt,
            t0DeviceMs: partial?.t0DeviceMs ?? samples.first?.deviceMs,
            t0ServerTs: partial?.t0ServerTs ?? samples.first?.serverTs,
            sampleCount: samples.count,
            durationS: (partial != nil && partial!.durationS > 0) ? partial!.durationS : stats.durationS,
            peakThrustG: (partial != nil && partial!.peakThrustG != 0) ? partial!.peakThrustG : stats.peakThrustG,
            peakThrustN: (partial != nil && partial!.peakThrustN != 0) ? partial!.peakThrustN : peakN,
            peakThrustKgf: (partial != nil && partial!.peakThrustKgf != 0) ? partial!.peakThrustKgf : (stats.peakThrustG / 1000.0),
            avgThrustG: (partial != nil && partial!.avgThrustG != 0) ? partial!.avgThrustG : stats.avgThrustG,
            avgThrustN: (partial != nil && partial!.avgThrustN != 0) ? partial!.avgThrustN : avgN,
            avgThrustKgf: (partial != nil && partial!.avgThrustKgf != 0) ? partial!.avgThrustKgf : (stats.avgThrustG / 1000.0),
            totalImpulseNs: (partial != nil && partial!.totalImpulseNs != 0) ? partial!.totalImpulseNs : stats.totalImpulseNs
        )
    }

    // MARK: - Thrust JSON

    public static func exportThrustJson(
        doc: LoadedGraphDocument,
        timeUnit: TimeUnit,
        thrustUnit: ThrustUnit
    ) throws -> String {
        let run = buildRunMetadataFromSamples(doc.samples, partial: doc.run)

        var runDict: [String: Any] = [
            "name": run.name,
            "motor_name": run.motorName,
            "prop_name": run.propName,
            "battery_info": run.batteryInfo,
            "notes": run.notes,
            "status": run.status,
            "started_at": run.startedAt,
            "ended_at": run.endedAt ?? NSNull(),
            "t0_device_ms": run.t0DeviceMs.map { NSNumber(value: $0) } ?? NSNull(),
            "t0_server_ts": run.t0ServerTs.map { NSNumber(value: $0) } ?? NSNull(),
            "sample_count": run.sampleCount,
            "duration_s": run.durationS,
            "peak_thrust_g": run.peakThrustG,
            "peak_thrust_n": run.peakThrustN,
            "peak_thrust_kgf": run.peakThrustKgf,
            "avg_thrust_g": run.avgThrustG,
            "avg_thrust_n": run.avgThrustN,
            "avg_thrust_kgf": run.avgThrustKgf,
            "total_impulse_ns": run.totalImpulseNs,
        ]
        if let id = run.id {
            runDict["id"] = id
        }

        let sampleDicts: [[String: Any]] = doc.samples.map { s in
            [
                "seq": s.seq,
                "device_id": s.deviceId,
                "device_ms": s.deviceMs,
                "elapsed_s": s.elapsedS,
                "server_ts": s.serverTs,
                "raw": s.raw,
                "thrust_g": s.thrustG,
                "thrust_n": roundFixed(s.thrustG * UnitsAndStats.gfToN, decimals: 6),
                "thrust_kgf": roundFixed(s.thrustG / 1000.0, decimals: 6),
            ]
        }

        let payload: [String: Any] = [
            "schema": thrustJsonSchema,
            "g0_m_s2": UnitsAndStats.g0,
            "exported_at": isoNowString(),
            "preferences": [
                "time_unit": timeUnit.rawValue,
                "thrust_unit": thrustUnit.rawValue,
            ],
            "run": runDict,
            "samples": sampleDicts,
        ]

        let data = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
        guard let str = String(data: data, encoding: .utf8) else {
            throw GraphFormatsError.invalidUtf8
        }
        return str
    }

    public static func parseThrustJson(
        _ text: String,
        fileName: String = "run.thrust.json"
    ) throws -> LoadedGraphDocument {
        guard let data = text.data(using: .utf8) else {
            throw GraphFormatsError.invalidUtf8
        }
        let obj = try JSONSerialization.jsonObject(with: data)
        guard let parsed = obj as? [String: Any] else {
            throw GraphFormatsError.invalidJson
        }
        guard let rawSamples = parsed["samples"] as? [[String: Any]], !rawSamples.isEmpty else {
            throw GraphFormatsError.emptySamples
        }

        var samples: [ThrustSample] = []
        samples.reserveCapacity(rawSamples.count)

        for (idx, row) in rawSamples.enumerated() {
            let elapsedS: Double
            if let v = numericValue(row["elapsed_s"]) {
                elapsedS = v
            } else if let ms = numericValue(row["elapsed_ms"]) {
                elapsedS = ms / 1000.0
            } else {
                elapsedS = Double(idx) * 0.02
            }

            let thrustG: Double
            if let g = numericValue(row["thrust_g"]) {
                thrustG = g
            } else if let n = numericValue(row["thrust_n"]) {
                thrustG = UnitsAndStats.thrustToGrams(n, unit: .newtons)
            } else if let kgf = numericValue(row["thrust_kgf"]) {
                thrustG = UnitsAndStats.thrustToGrams(kgf, unit: .kgf)
            } else {
                thrustG = 0.0
            }

            guard elapsedS.isFinite, thrustG.isFinite else {
                throw GraphFormatsError.invalidSample(idx)
            }

            let seq = int64Value(row["seq"]) ?? Int64(idx)
            let deviceId = (row["device_id"] as? String) ?? "imported"
            let deviceMs = int64Value(row["device_ms"]) ?? Int64((elapsedS * 1000.0).rounded())
            let serverTs = numericValue(row["server_ts"]) ?? elapsedS
            let raw = int64Value(row["raw"]) ?? 0

            samples.append(ThrustSample(
                seq: seq,
                deviceId: deviceId,
                deviceMs: deviceMs,
                elapsedS: elapsedS,
                serverTs: serverTs,
                raw: raw,
                thrustG: thrustG
            ))
        }

        samples.sort { $0.elapsedS < $1.elapsedS }

        let rawRun = parsed["run"] as? [String: Any] ?? [:]
        let baseName = stripExtension(fileName, patterns: [".thrust.json", ".json"])
        let partialRun = RunMetadata(
            id: int64Value(rawRun["id"]),
            name: (rawRun["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? baseName,
            motorName: (rawRun["motor_name"] as? String) ?? "",
            propName: (rawRun["prop_name"] as? String) ?? "",
            batteryInfo: (rawRun["battery_info"] as? String) ?? "",
            notes: (rawRun["notes"] as? String) ?? "",
            status: "completed",
            startedAt: (rawRun["started_at"] as? String) ?? "",
            endedAt: rawRun["ended_at"] as? String,
            t0DeviceMs: int64Value(rawRun["t0_device_ms"]),
            t0ServerTs: numericValue(rawRun["t0_server_ts"]),
            sampleCount: samples.count,
            durationS: numericValue(rawRun["duration_s"]) ?? 0,
            peakThrustG: numericValue(rawRun["peak_thrust_g"]) ?? 0,
            peakThrustN: numericValue(rawRun["peak_thrust_n"]) ?? 0,
            peakThrustKgf: numericValue(rawRun["peak_thrust_kgf"]) ?? 0,
            avgThrustG: numericValue(rawRun["avg_thrust_g"]) ?? 0,
            avgThrustN: numericValue(rawRun["avg_thrust_n"]) ?? 0,
            avgThrustKgf: numericValue(rawRun["avg_thrust_kgf"]) ?? 0,
            totalImpulseNs: numericValue(rawRun["total_impulse_ns"]) ?? 0
        )

        let run = buildRunMetadataFromSamples(samples, partial: partialRun, fallbackName: baseName)
        let format = (parsed["schema"] as? String) ?? "json"

        return LoadedGraphDocument(
            sourceId: "file:\(fileName):\(Int64(Date().timeIntervalSince1970 * 1000))",
            origin: .file,
            fileName: fileName,
            format: format,
            run: run,
            samples: samples
        )
    }

    // MARK: - CSV

    private static func escapeCsvCell(_ value: String) -> String {
        if value.contains(",") || value.contains("\"") || value.contains("\n") || value.contains("\r") {
            return "\"\(value.replacingOccurrences(of: "\"", with: "\"\""))\""
        }
        return value
    }

    private static func parseCsvLine(_ line: String) -> [String] {
        var cells: [String] = []
        var current = ""
        var inQuotes = false
        let chars = Array(line)
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if inQuotes {
                if ch == "\"" && i + 1 < chars.count && chars[i + 1] == "\"" {
                    current.append("\"")
                    i += 1
                } else if ch == "\"" {
                    inQuotes = false
                } else {
                    current.append(ch)
                }
            } else if ch == "\"" {
                inQuotes = true
            } else if ch == "," {
                cells.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else {
                current.append(ch)
            }
            i += 1
        }
        cells.append(current.trimmingCharacters(in: .whitespaces))
        return cells
    }

    public static func exportCsv(doc: LoadedGraphDocument) -> String {
        let run = buildRunMetadataFromSamples(doc.samples, partial: doc.run)
        func clean(_ s: String) -> String {
            s.replacingOccurrences(of: "\r\n", with: " ").replacingOccurrences(of: "\n", with: " ")
        }

        var lines: [String] = [
            "# format: \(thrustCsvFormat)",
            "# g0_m_s2: \(UnitsAndStats.g0)",
            "# name: \(clean(run.name))",
            "# motor_name: \(clean(run.motorName))",
            "# prop_name: \(clean(run.propName))",
            "# battery_info: \(clean(run.batteryInfo))",
            "# notes: \(clean(run.notes))",
            "# started_at: \(run.startedAt)",
            "# ended_at: \(run.endedAt ?? "")",
            "elapsed_s,elapsed_ms,thrust_n,thrust_kgf,thrust_gf,thrust_lbf,thrust_ozf,raw_adc,seq,device_ms,device_id",
        ]

        for s in doc.samples {
            let row = [
                UnitsAndStats.formatFixed(s.elapsedS, decimals: 6),
                UnitsAndStats.formatFixed(s.elapsedS * 1000.0, decimals: 3),
                UnitsAndStats.formatFixed(UnitsAndStats.convertThrustFromGrams(s.thrustG, unit: .newtons), decimals: 6),
                UnitsAndStats.formatFixed(UnitsAndStats.convertThrustFromGrams(s.thrustG, unit: .kgf), decimals: 6),
                UnitsAndStats.formatFixed(s.thrustG, decimals: 4),
                UnitsAndStats.formatFixed(UnitsAndStats.convertThrustFromGrams(s.thrustG, unit: .lbf), decimals: 6),
                UnitsAndStats.formatFixed(UnitsAndStats.convertThrustFromGrams(s.thrustG, unit: .ozf), decimals: 5),
                "\(s.raw)",
                "\(s.seq)",
                "\(s.deviceMs)",
                escapeCsvCell(s.deviceId),
            ].joined(separator: ",")
            lines.append(row)
        }

        return lines.joined(separator: "\n") + "\n"
    }

    public static func parseCsv(
        _ text: String,
        fileName: String = "run.csv"
    ) throws -> LoadedGraphDocument {
        let lines = text.components(separatedBy: .newlines)
        var meta: [String: String] = [:]
        var headerIdx = -1

        for (i, rawLine) in lines.enumerated() {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            if trimmed.hasPrefix("#") {
                if let colonIdx = trimmed.firstIndex(of: ":"), colonIdx > trimmed.index(after: trimmed.startIndex) {
                    let key = String(trimmed[trimmed.index(after: trimmed.startIndex)..<colonIdx])
                        .trimmingCharacters(in: .whitespaces)
                        .lowercased()
                    let val = String(trimmed[trimmed.index(after: colonIdx)...])
                        .trimmingCharacters(in: .whitespaces)
                    meta[key] = val
                }
                continue
            }
            headerIdx = i
            break
        }

        guard headerIdx != -1 else {
            throw GraphFormatsError.missingCsvHeader
        }

        let headers = parseCsvLine(lines[headerIdx]).map { $0.lowercased() }
        func col(_ names: [String]) -> Int? {
            headers.firstIndex { names.contains($0) }
        }

        let idxElapsedS = col(["elapsed_s", "time_s", "time", "t"])
        let idxElapsedMs = col(["elapsed_ms", "time_ms", "ms"])
        let idxThrustG = col(["thrust_g", "thrust_gf", "gf", "grams"])
        let idxThrustN = col(["thrust_n", "n", "newtons", "force_n", "thrust"])
        let idxThrustKgf = col(["thrust_kgf", "kgf", "kg"])
        let idxThrustLbf = col(["thrust_lbf", "lbf", "lbs"])
        let idxRaw = col(["raw_adc", "raw"])
        let idxSeq = col(["seq", "sample"])
        let idxDevMs = col(["device_ms"])
        let idxDevId = col(["device_id"])
        let idxServerTs = col(["server_ts"])

        guard idxElapsedS != nil || idxElapsedMs != nil else {
            throw GraphFormatsError.missingCsvTimeColumn
        }
        guard idxThrustG != nil || idxThrustN != nil || idxThrustKgf != nil || idxThrustLbf != nil else {
            throw GraphFormatsError.missingCsvThrustColumn
        }

        var samples: [ThrustSample] = []
        for i in (headerIdx + 1)..<lines.count {
            let trimmed = lines[i].trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            let cells = parseCsvLine(trimmed)

            let elapsedS: Double?
            if let idx = idxElapsedS, idx < cells.count {
                elapsedS = Double(cells[idx])
            } else if let idx = idxElapsedMs, idx < cells.count, let ms = Double(cells[idx]) {
                elapsedS = UnitsAndStats.timeToSeconds(ms, unit: .milliseconds)
            } else {
                elapsedS = nil
            }

            var thrustG: Double?
            if let idx = idxThrustG, idx < cells.count, !cells[idx].isEmpty {
                thrustG = Double(cells[idx])
            } else if let idx = idxThrustN, idx < cells.count, !cells[idx].isEmpty, let v = Double(cells[idx]) {
                thrustG = UnitsAndStats.thrustToGrams(v, unit: .newtons)
            } else if let idx = idxThrustKgf, idx < cells.count, !cells[idx].isEmpty, let v = Double(cells[idx]) {
                thrustG = UnitsAndStats.thrustToGrams(v, unit: .kgf)
            } else if let idx = idxThrustLbf, idx < cells.count, !cells[idx].isEmpty, let v = Double(cells[idx]) {
                thrustG = UnitsAndStats.thrustToGrams(v, unit: .lbf)
            }

            guard let t = elapsedS, t.isFinite, let g = thrustG, g.isFinite else {
                continue
            }

            let seq: Int64 = (idxSeq.flatMap { $0 < cells.count ? Int64(cells[$0]) : nil }) ?? Int64(samples.count)
            let devId: String = (idxDevId.flatMap { $0 < cells.count && !cells[$0].isEmpty ? cells[$0] : nil }) ?? "imported-csv"
            let devMs: Int64 = (idxDevMs.flatMap { $0 < cells.count ? Int64(cells[$0]) : nil }) ?? Int64((t * 1000.0).rounded())
            let srvTs: Double = (idxServerTs.flatMap { $0 < cells.count ? Double(cells[$0]) : nil }) ?? t
            let rawAdc: Int64 = (idxRaw.flatMap { $0 < cells.count ? Int64(cells[$0]) : nil }) ?? 0

            samples.append(ThrustSample(
                seq: seq,
                deviceId: devId,
                deviceMs: devMs,
                elapsedS: t,
                serverTs: srvTs,
                raw: rawAdc,
                thrustG: g
            ))
        }

        guard !samples.isEmpty else {
            throw GraphFormatsError.emptyCsvRows
        }
        samples.sort { $0.elapsedS < $1.elapsedS }

        let baseName = stripExtension(fileName, patterns: [".csv", ".tsv"])
        let partial = RunMetadata(
            name: (meta["name"].flatMap { $0.isEmpty ? nil : $0 }) ?? baseName,
            motorName: meta["motor_name"] ?? "",
            propName: meta["prop_name"] ?? "",
            batteryInfo: meta["battery_info"] ?? "",
            notes: meta["notes"] ?? "",
            status: "completed",
            startedAt: meta["started_at"] ?? "",
            endedAt: meta["ended_at"]
        )
        let run = buildRunMetadataFromSamples(samples, partial: partial, fallbackName: baseName)

        return LoadedGraphDocument(
            sourceId: "file:\(fileName):\(Int64(Date().timeIntervalSince1970 * 1000))",
            origin: .file,
            fileName: fileName,
            format: meta["format"] ?? "csv",
            run: run,
            samples: samples
        )
    }

    // MARK: - RASP (.eng)

    public static func exportRaspEng(doc: LoadedGraphDocument) -> String {
        let run = buildRunMetadataFromSamples(doc.samples, partial: doc.run)
        let rawSource = !run.motorName.isEmpty ? run.motorName : (!run.name.isEmpty ? run.name : "ThrustMotor")
        let safeChars = rawSource
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\s+", with: "_", options: .regularExpression)
            .replacingOccurrences(of: "[^a-zA-Z0-9._-]", with: "", options: .regularExpression)
        let safeToken = safeChars.isEmpty ? "ThrustMotor" : String(safeChars.prefix(32))

        var lines: [String] = [
            "; Thrust Bench RASP (.eng) Export",
            "; Name: \(run.name)",
            "; Motor: \(run.motorName.isEmpty ? "N/A" : run.motorName) | Prop: \(run.propName.isEmpty ? "N/A" : run.propName) | Battery: \(run.batteryInfo.isEmpty ? "N/A" : run.batteryInfo)",
            "; G0 = \(UnitsAndStats.g0) m/s^2 | Peak = \(UnitsAndStats.formatFixed(run.peakThrustN, decimals: 3)) N | Impulse = \(UnitsAndStats.formatFixed(run.totalImpulseNs, decimals: 3)) N*s",
            "\(safeToken) 30 30 0 0.050 0.100 ThrustBench",
        ]

        var prevT = -1.0
        for s in doc.samples {
            let t = max(0.0001, s.elapsedS)
            let monoT = t <= prevT ? prevT + 0.0001 : t
            prevT = monoT
            let forceN = max(0.0, UnitsAndStats.convertThrustFromGrams(s.thrustG, unit: .newtons))
            lines.append("\(UnitsAndStats.formatFixed(monoT, decimals: 4)) \(UnitsAndStats.formatFixed(forceN, decimals: 4))")
        }

        return lines.joined(separator: "\n") + "\n;\n"
    }

    public static func parseRaspEng(
        _ text: String,
        fileName: String = "curve.eng"
    ) throws -> LoadedGraphDocument {
        let lines = text.components(separatedBy: .newlines)
        var metaName: String?
        var metaMotor: String?
        var metaProp: String?
        var metaBattery: String?
        var headerLine: String?
        var samples: [ThrustSample] = []

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            if line.hasPrefix(";") {
                let body = String(line.dropFirst()).trimmingCharacters(in: .whitespaces)
                if body.lowercased().hasPrefix("name:") {
                    metaName = String(body.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                } else if body.lowercased().hasPrefix("motor:") {
                    let parts = body.components(separatedBy: "|")
                    if parts.count == 3 {
                        let m = parts[0].replacingOccurrences(of: "(?i)^motor:\\s*", with: "", options: .regularExpression).trimmingCharacters(in: .whitespaces)
                        let p = parts[1].replacingOccurrences(of: "(?i)^\\s*prop:\\s*", with: "", options: .regularExpression).trimmingCharacters(in: .whitespaces)
                        let b = parts[2].replacingOccurrences(of: "(?i)^\\s*battery:\\s*", with: "", options: .regularExpression).trimmingCharacters(in: .whitespaces)
                        metaMotor = (m == "N/A") ? "" : m
                        metaProp = (p == "N/A") ? "" : p
                        metaBattery = (b == "N/A") ? "" : b
                    }
                }
                continue
            }
            if headerLine == nil {
                headerLine = line
                continue
            }
            let parts = line.split(whereSeparator: { $0.isWhitespace })
            if parts.count >= 2, let t = Double(parts[0]), let forceN = Double(parts[1]), t.isFinite, forceN.isFinite {
                samples.append(ThrustSample(
                    seq: Int64(samples.count),
                    deviceId: "imported-eng",
                    deviceMs: Int64((t * 1000.0).rounded()),
                    elapsedS: t,
                    serverTs: t,
                    raw: 0,
                    thrustG: UnitsAndStats.thrustToGrams(forceN, unit: .newtons)
                ))
            }
        }

        guard !samples.isEmpty else {
            throw GraphFormatsError.emptyRaspCurve
        }
        samples.sort { $0.elapsedS < $1.elapsedS }

        let headerName = headerLine?.split(whereSeparator: { $0.isWhitespace }).first.map(String.init) ?? ""
        let baseName = stripExtension(fileName, patterns: [".eng"])
        let partial = RunMetadata(
            name: (metaName?.isEmpty == false ? metaName! : nil) ?? (!headerName.isEmpty ? headerName : baseName),
            motorName: metaMotor ?? headerName,
            propName: metaProp ?? "",
            batteryInfo: metaBattery ?? "",
            status: "completed"
        )
        let run = buildRunMetadataFromSamples(samples, partial: partial, fallbackName: baseName)

        return LoadedGraphDocument(
            sourceId: "file:\(fileName):\(Int64(Date().timeIntervalSince1970 * 1000))",
            origin: .file,
            fileName: fileName,
            format: "rasp-eng",
            run: run,
            samples: samples
        )
    }

    // MARK: - Unified Parser

    public static func parseAnyGraphFile(fileName: String, content: String) throws -> LoadedGraphDocument {
        let lower = fileName.lowercased()
        if lower.hasSuffix(".json") {
            return try parseThrustJson(content, fileName: fileName)
        }
        if lower.hasSuffix(".eng") {
            return try parseRaspEng(content, fileName: fileName)
        }
        if lower.hasSuffix(".csv") || lower.hasSuffix(".tsv") {
            return try parseCsv(content, fileName: fileName)
        }

        let trimmed = content.drop(while: { $0.isWhitespace || $0.isNewline })
        if trimmed.hasPrefix("{") {
            return try parseThrustJson(content, fileName: fileName)
        }
        if trimmed.hasPrefix(";") {
            return try parseRaspEng(content, fileName: fileName)
        }
        return try parseCsv(content, fileName: fileName)
    }

    // MARK: - SVG Export

    public static func buildChartSvg(
        doc: LoadedGraphDocument,
        timeUnit: TimeUnit,
        thrustUnit: ThrustUnit,
        comparisonDoc: LoadedGraphDocument? = nil,
        isDark: Bool = false,
        domainS: (Double, Double)? = nil
    ) -> String {
        let w = 1200.0
        let h = 720.0
        let padTop = 96.0
        let padRight = 44.0
        let padBottom = 88.0
        let padLeft = 92.0
        let plotW = w - padLeft - padRight
        let plotH = h - padTop - padBottom

        let bg = isDark ? "#141415" : "#fafafa"
        let card = isDark ? "#19191b" : "#ffffff"
        let text = isDark ? "#ededed" : "#171717"
        let secondary = isDark ? "#a1a1a6" : "#525252"
        let muted = isDark ? "#8c8c94" : "#6b6b70"
        let grid = isDark ? "rgba(237,237,237,0.09)" : "rgba(23,23,23,0.08)"
        let axis = isDark ? "rgba(237,237,237,0.22)" : "rgba(23,23,23,0.22)"
        let accent = isDark ? "#f26b3a" : "#c84317"
        let accentFill = isDark ? "rgba(242,107,58,0.12)" : "rgba(200,67,23,0.10)"
        let compare = isDark ? "#9898a0" : "#6b6b70"

        let primarySeries = Downsample.downsampleSamples(doc.samples, maxPoints: 1800)
        let compSeries = comparisonDoc.map { Downsample.downsampleSamples($0.samples, maxPoints: 1800) } ?? []

        let minS = domainS?.0 ?? (primarySeries.first?.elapsedS ?? 0.0)
        let maxS = domainS?.1 ?? max(
            minS + 0.1,
            max(primarySeries.last?.elapsedS ?? 1.0, compSeries.last?.elapsedS ?? 0.0)
        )

        let visiblePrimary = primarySeries.filter { $0.elapsedS >= minS && $0.elapsedS <= maxS }
        let visibleComp = compSeries.filter { $0.elapsedS >= minS && $0.elapsedS <= maxS }

        let allThrusts = (visiblePrimary + visibleComp).map {
            UnitsAndStats.convertThrustFromGrams($0.thrustG, unit: thrustUnit)
        }
        let rawMinY = allThrusts.isEmpty ? 0.0 : min(0.0, allThrusts.min() ?? 0.0)
        let rawMaxY = allThrusts.isEmpty ? 10.0 : max(1.0, allThrusts.max() ?? 10.0)
        let ySpan = max(1e-6, rawMaxY - rawMinY)
        let yMin = rawMinY < 0.0 ? rawMinY - ySpan * 0.08 : 0.0
        let yMax = rawMaxY + ySpan * 0.12

        let xMinUnit = UnitsAndStats.convertTime(minS, unit: timeUnit)
        let xMaxUnit = UnitsAndStats.convertTime(maxS, unit: timeUnit)
        let xTicks = UnitsAndStats.computeNiceTicks(min: xMinUnit, max: xMaxUnit, targetCount: 7)
        let yTicks = UnitsAndStats.computeNiceTicks(min: yMin, max: yMax, targetCount: 6)

        func mapX(_ s: Double) -> Double {
            let t = UnitsAndStats.convertTime(s, unit: timeUnit)
            return padLeft + ((t - xMinUnit) / max(1e-9, xMaxUnit - xMinUnit)) * plotW
        }

        func mapY(_ g: Double) -> Double {
            let v = UnitsAndStats.convertThrustFromGrams(g, unit: thrustUnit)
            return padTop + plotH - ((v - yMin) / max(1e-9, yMax - yMin)) * plotH
        }

        func toPolyline(_ pts: [ThrustSample]) -> String {
            pts.map { s in
                "\(UnitsAndStats.formatFixed(mapX(s.elapsedS), decimals: 2)),\(UnitsAndStats.formatFixed(mapY(s.thrustG), decimals: 2))"
            }.joined(separator: " ")
        }

        let primaryPoints = toPolyline(visiblePrimary)
        let baselineY = mapY(0.0)
        let areaPath: String
        if visiblePrimary.count > 1 {
            let startX = UnitsAndStats.formatFixed(mapX(visiblePrimary[0].elapsedS), decimals: 2)
            let baseYStr = UnitsAndStats.formatFixed(baselineY, decimals: 2)
            let mid = visiblePrimary.map { s in
                "\(UnitsAndStats.formatFixed(mapX(s.elapsedS), decimals: 2)),\(UnitsAndStats.formatFixed(mapY(s.thrustG), decimals: 2))"
            }.joined(separator: " L ")
            let endX = UnitsAndStats.formatFixed(mapX(visiblePrimary[visiblePrimary.count - 1].elapsedS), decimals: 2)
            areaPath = "M \(startX),\(baseYStr) L \(mid) L \(endX),\(baseYStr) Z"
        } else {
            areaPath = ""
        }

        let stats = UnitsAndStats.computeRunStats(doc.samples)
        let peakX = mapX(stats.peakElapsedS)
        let peakY = mapY(stats.peakThrustG)

        let subtitleParts = [doc.run.motorName, doc.run.propName, doc.run.batteryInfo].filter { !$0.isEmpty }
        let subtitle = subtitleParts.isEmpty ? "Thrust Test Bench Run" : subtitleParts.joined(separator: " · ")

        var gridLines: [String] = []
        for tick in yTicks {
            let y = padTop + plotH - ((tick - yMin) / max(1e-9, yMax - yMin)) * plotH
            let yStr = UnitsAndStats.formatFixed(y, decimals: 2)
            let labelYStr = UnitsAndStats.formatFixed(y + 4.0, decimals: 2)
            let tickLabel = UnitsAndStats.formatFixed(tick, decimals: thrustUnit.decimals)
            gridLines.append(
                "<line x1=\"\(Int(padLeft))\" y1=\"\(yStr)\" x2=\"\(Int(w - padRight))\" y2=\"\(yStr)\" stroke=\"\(grid)\" stroke-width=\"1\"/>\n" +
                "      <text x=\"\(Int(padLeft) - 12)\" y=\"\(labelYStr)\" text-anchor=\"end\" fill=\"\(muted)\" font-size=\"12\" font-family=\"ui-monospace, SFMono-Regular, Menlo, monospace\">\(tickLabel)</text>"
            )
        }
        for tick in xTicks {
            let x = padLeft + ((tick - xMinUnit) / max(1e-9, xMaxUnit - xMinUnit)) * plotW
            let xStr = UnitsAndStats.formatFixed(x, decimals: 2)
            let tickLabel = UnitsAndStats.formatFixed(tick, decimals: timeUnit.decimals)
            gridLines.append(
                "<line x1=\"\(xStr)\" y1=\"\(Int(padTop))\" x2=\"\(xStr)\" y2=\"\(Int(padTop + plotH))\" stroke=\"\(grid)\" stroke-width=\"1\"/>\n" +
                "      <text x=\"\(xStr)\" y=\"\(Int(padTop + plotH) + 22)\" text-anchor=\"middle\" fill=\"\(muted)\" font-size=\"12\" font-family=\"ui-monospace, SFMono-Regular, Menlo, monospace\">\(tickLabel)</text>"
            )
        }
        let gridLinesSvg = gridLines.joined(separator: "\n")

        let compSvg = visibleComp.count > 1
            ? "<polyline fill=\"none\" stroke=\"\(compare)\" stroke-width=\"2\" stroke-dasharray=\"6 4\" points=\"\(toPolyline(visibleComp))\" />"
            : ""

        let peakMarkerSvg: String
        if !visiblePrimary.isEmpty {
            let pxStr = UnitsAndStats.formatFixed(peakX, decimals: 2)
            let pyStr = UnitsAndStats.formatFixed(peakY, decimals: 2)
            let labelXStr = UnitsAndStats.formatFixed(min(w - padRight - 8.0, peakX + 10.0), decimals: 2)
            let labelYStr = UnitsAndStats.formatFixed(max(padTop + 16.0, peakY - 8.0), decimals: 2)
            let peakText = escapeXml("Peak \(UnitsAndStats.formatThrust(stats.peakThrustG, unit: thrustUnit))")
            peakMarkerSvg = "<circle cx=\"\(pxStr)\" cy=\"\(pyStr)\" r=\"4.5\" fill=\"\(accent)\" stroke=\"\(card)\" stroke-width=\"2\" />\n         <text x=\"\(labelXStr)\" y=\"\(labelYStr)\" fill=\"\(text)\" font-size=\"12\" font-weight=\"500\" font-family=\"ui-monospace, SFMono-Regular, Menlo, monospace\">\(peakText)</text>"
        } else {
            peakMarkerSvg = ""
        }

        let summaryText = "Peak \(UnitsAndStats.formatThrust(stats.peakThrustG, unit: thrustUnit)) at \(UnitsAndStats.formatTime(stats.peakElapsedS, unit: timeUnit))  |  Mean \(UnitsAndStats.formatThrust(stats.avgThrustG, unit: thrustUnit))  |  Impulse \(UnitsAndStats.formatImpulse(stats.totalImpulseNs, unit: thrustUnit))  |  Duration \(UnitsAndStats.formatTime(stats.durationS, unit: timeUnit))  |  G0 = \(UnitsAndStats.g0) m/s²"

        let areaSvg = areaPath.isEmpty ? "" : "<path d=\"\(areaPath)\" fill=\"\(accentFill)\" />"
        let primarySvg = primaryPoints.isEmpty ? "" : "<polyline fill=\"none\" stroke=\"\(accent)\" stroke-width=\"2.5\" stroke-linejoin=\"round\" stroke-linecap=\"round\" points=\"\(primaryPoints)\" />"

        return """
<?xml version="1.0" encoding="UTF-8"?>
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 \(Int(w)) \(Int(h))" width="\(Int(w))" height="\(Int(h))">
  <rect width="\(Int(w))" height="\(Int(h))" fill="\(bg)" />
  <rect x="20" y="20" width="\(Int(w) - 40)" height="\(Int(h) - 40)" rx="12" fill="\(card)" stroke="\(grid)" />
  <text x="\(Int(padLeft))" y="52" fill="\(text)" font-size="20" font-weight="600" font-family="-apple-system, BlinkMacSystemFont, 'Segoe UI', sans-serif">\(escapeXml(doc.run.name))</text>
  <text x="\(Int(padLeft))" y="74" fill="\(secondary)" font-size="13" font-family="-apple-system, BlinkMacSystemFont, 'Segoe UI', sans-serif">\(escapeXml(subtitle))</text>
  \(gridLinesSvg)
  <rect x="\(Int(padLeft))" y="\(Int(padTop))" width="\(Int(plotW))" height="\(Int(plotH))" fill="none" stroke="\(axis)" stroke-width="1" />
  \(areaSvg)
  \(compSvg)
  \(primarySvg)
  \(peakMarkerSvg)
  <text x="\(UnitsAndStats.formatFixed(padLeft + plotW / 2.0, decimals: 1))" y="\(Int(padTop + plotH) + 46)" text-anchor="middle" fill="\(secondary)" font-size="13" font-family="-apple-system, BlinkMacSystemFont, 'Segoe UI', sans-serif">Time since start (\(escapeXml(timeUnit.symbol)))</text>
  <text x="28" y="\(UnitsAndStats.formatFixed(padTop + plotH / 2.0, decimals: 1))" text-anchor="middle" transform="rotate(-90 28 \(UnitsAndStats.formatFixed(padTop + plotH / 2.0, decimals: 1)))" fill="\(secondary)" font-size="13" font-family="-apple-system, BlinkMacSystemFont, 'Segoe UI', sans-serif">Thrust (\(escapeXml(thrustUnit.symbol)))</text>
  <text x="\(Int(padLeft))" y="\(Int(h) - 34)" fill="\(muted)" font-size="12" font-family="ui-monospace, SFMono-Regular, Menlo, monospace">\(escapeXml(summaryText))</text>
</svg>
"""
    }

    // MARK: - Helpers

    private static func escapeXml(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }

    private static func stripExtension(_ fileName: String, patterns: [String]) -> String {
        let lower = fileName.lowercased()
        for pat in patterns {
            if lower.hasSuffix(pat) {
                return String(fileName.dropLast(pat.count))
            }
        }
        return fileName
    }

    private static func numericValue(_ value: Any?) -> Double? {
        if let num = value as? NSNumber {
            return num.doubleValue
        }
        if let str = value as? String {
            return Double(str)
        }
        return nil
    }

    private static func int64Value(_ value: Any?) -> Int64? {
        if let num = value as? NSNumber {
            return num.int64Value
        }
        if let str = value as? String {
            return Int64(str)
        }
        return nil
    }
}
