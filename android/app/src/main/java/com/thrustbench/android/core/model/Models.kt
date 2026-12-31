package com.thrustbench.android.core.model

enum class TimeUnit(val id: String, val symbol: String, val label: String, val decimals: Int) {
    SECONDS("s", "s", "Seconds", 2),
    MILLISECONDS("ms", "ms", "Milliseconds", 0);

    companion object {
        fun fromId(id: String?): TimeUnit = entries.firstOrNull { it.id == id } ?: SECONDS
    }
}

enum class ThrustUnit(val id: String, val symbol: String, val label: String, val decimals: Int) {
    NEWTONS("n", "N", "Newtons", 2),
    KGF("kgf", "kgf", "Kilograms-force", 3),
    GF("gf", "gf", "Grams-force", 1),
    LBF("lbf", "lbf", "Pounds-force", 2),
    OZF("ozf", "ozf", "Ounces-force", 1),
    MILLINEWTONS("mn", "mN", "Millinewtons", 0);

    companion object {
        fun fromId(id: String?): ThrustUnit = entries.firstOrNull { it.id == id } ?: NEWTONS
    }
}

enum class ExportFormat(
    val id: String,
    val label: String,
    val extension: String,
    val mimeType: String,
    val description: String,
) {
    CSV("csv", "CSV Spreadsheet", "csv", "text/csv", "Metadata + 11 columns (Excel, MATLAB, Python)"),
    THRUST_JSON("thrust-json", "Thrust Bench JSON", "thrust.json", "application/json", "Lossless run + sample archive"),
    RASP_ENG("eng", "RASP Thrust Curve", "eng", "text/plain", "OpenRocket / RockSim propulsion curve"),
    SVG("svg", "Vector Graphic", "svg", "image/svg+xml", "1200×720 scalable figure"),
    PNG("png", "HiDPI Image", "png", "image/png", "2400×1440 publication-ready chart");
}

enum class ConnectionMode {
    STANDALONE,
    REMOTE_BACKEND,
}

enum class ChartMode {
    LIVE,
    RECORDING,
    REVIEW,
}

enum class DocumentOrigin {
    LIVE,
    DATABASE,
    FILE,
}

enum class SimulatorProfile(val id: String, val label: String) {
    STEP_SWEEP("step_sweep", "Step sweep"),
    RAMP_HOLD("ramp_hold", "Ramp & hold"),
    MANUAL_THROTTLE("manual_throttle", "Manual RC throttle");

    companion object {
        fun fromId(id: String?): SimulatorProfile = entries.firstOrNull { it.id == id } ?: STEP_SWEEP
    }
}

data class ThrustSample(
    val seq: Long,
    val deviceId: String,
    val deviceMs: Long,
    val elapsedS: Double,
    val serverTs: Double,
    val raw: Long,
    val thrustG: Double,
    val rateHz: Double? = null,
    val tared: Boolean? = null,
)

data class RunMetadata(
    val id: Long? = null,
    val name: String,
    val motorName: String = "",
    val propName: String = "",
    val batteryInfo: String = "",
    val notes: String = "",
    val status: String = "completed",
    val startedAt: String = "",
    val endedAt: String? = null,
    val t0DeviceMs: Long? = null,
    val t0ServerTs: Double? = null,
    val sampleCount: Int = 0,
    val durationS: Double = 0.0,
    val peakThrustG: Double = 0.0,
    val peakThrustN: Double = 0.0,
    val peakThrustKgf: Double = 0.0,
    val avgThrustG: Double = 0.0,
    val avgThrustN: Double = 0.0,
    val avgThrustKgf: Double = 0.0,
    val totalImpulseNs: Double = 0.0,
)

data class LoadedGraphDocument(
    val sourceId: String,
    val origin: DocumentOrigin,
    val fileName: String? = null,
    val format: String? = null,
    val run: RunMetadata,
    val samples: List<ThrustSample>,
)

data class DeviceState(
    val deviceId: String,
    val transport: String,
    val connected: Boolean,
    val fwVersion: String? = null,
    val offset: Long? = null,
    val scaleFactor: Double? = null,
    val tared: Boolean? = null,
    val hx711Ready: Boolean? = null,
    val rssi: Int? = null,
    val lastSeenTs: Double = 0.0,
    val lastSeq: Long? = null,
    val lastRateHz: Double? = null,
    val lastThrustG: Double? = null,
    val lastThrustN: Double? = null,
)

data class CalibrationProfile(
    val id: Long,
    val name: String,
    val offset: Long,
    val scaleFactor: Double,
    val isActive: Boolean,
    val createdAt: String,
)

data class UsbDeviceSummary(
    val deviceId: Int,
    val deviceName: String,
    val productName: String,
    val vendorId: Int,
    val productId: Int,
    val driverName: String,
    val hasPermission: Boolean,
)

data class HubStatus(
    val running: Boolean = false,
    val port: Int = 8000,
    val localUrls: List<String> = emptyList(),
    val connectedDeviceCount: Int = 0,
    val lastError: String? = null,
)

data class SimulatorStatus(
    val running: Boolean = false,
    val profile: SimulatorProfile = SimulatorProfile.STEP_SWEEP,
    val rateHz: Double = 50.0,
    val peakThrustG: Double = 1400.0,
    val noiseG: Double = 1.5,
    val targetThrottle: Double = 0.0,
    val actualThrottle: Double = 0.0,
)

data class ComputedRunStats(
    val sampleCount: Int,
    val durationS: Double,
    val peakThrustG: Double,
    val peakElapsedS: Double,
    val minThrustG: Double,
    val avgThrustG: Double,
    val totalImpulseNs: Double,
    val stabilityRippleG: Double,
)

data class DeviceAckMsg(
    val deviceId: String,
    val cmd: String,
    val ok: Boolean,
    val offset: Long? = null,
    val scaleFactor: Double? = null,
    val deviceMs: Long? = null,
    val message: String,
)
