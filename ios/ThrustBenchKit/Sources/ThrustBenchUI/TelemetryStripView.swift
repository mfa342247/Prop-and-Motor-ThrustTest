import SwiftUI
import ThrustBenchCore

public struct TelemetryStripView: View {
    public let currentThrustG: Double?
    public let isCursorActive: Bool
    public let stats: ComputedRunStats
    public let timeUnit: TimeUnit
    public let thrustUnit: ThrustUnit
    public let rateHz: Double?
    public let comparisonName: String?
    public let comparisonStats: ComputedRunStats?

    public init(
        currentThrustG: Double?,
        isCursorActive: Bool,
        stats: ComputedRunStats,
        timeUnit: TimeUnit,
        thrustUnit: ThrustUnit,
        rateHz: Double?,
        comparisonName: String? = nil,
        comparisonStats: ComputedRunStats? = nil
    ) {
        self.currentThrustG = currentThrustG
        self.isCursorActive = isCursorActive
        self.stats = stats
        self.timeUnit = timeUnit
        self.thrustUnit = thrustUnit
        self.rateHz = rateHz
        self.comparisonName = comparisonName
        self.comparisonStats = comparisonStats
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            LazyVGrid(
                columns: [
                    GridItem(.flexible(minimum: 72), spacing: 8),
                    GridItem(.flexible(minimum: 72), spacing: 8),
                    GridItem(.flexible(minimum: 72), spacing: 8),
                    GridItem(.flexible(minimum: 72), spacing: 8),
                    GridItem(.flexible(minimum: 72), spacing: 8),
                ],
                alignment: .leading,
                spacing: 8
            ) {
                metricCell(
                    title: isCursorActive ? "Cursor" : "Current",
                    value: currentThrustG.map { UnitsAndStats.formatThrust($0, unit: thrustUnit) } ?? "—",
                    isAccent: isCursorActive
                )
                metricCell(
                    title: "Peak",
                    value: stats.sampleCount > 0 ? UnitsAndStats.formatThrust(stats.peakThrustG, unit: thrustUnit) : "—"
                )
                metricCell(
                    title: "Mean",
                    value: stats.sampleCount > 0 ? UnitsAndStats.formatThrust(stats.avgThrustG, unit: thrustUnit) : "—"
                )
                metricCell(
                    title: "Impulse",
                    value: stats.sampleCount > 0 ? UnitsAndStats.formatImpulse(stats.totalImpulseNs, unit: thrustUnit) : "—"
                )
                metricCell(
                    title: rateHz != nil ? "Rate" : "±Ripple",
                    value: rateOrRippleText
                )
            }

            if let comparisonStats {
                Divider()
                HStack(spacing: 12) {
                    if let comparisonName, !comparisonName.isEmpty {
                        Text("vs \(comparisonName)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    deltaChip(
                        label: "Δ Peak",
                        deltaText: formattedThrustDelta(stats.peakThrustG - comparisonStats.peakThrustG)
                    )
                    deltaChip(
                        label: "Δ Mean",
                        deltaText: formattedThrustDelta(stats.avgThrustG - comparisonStats.avgThrustG)
                    )
                    deltaChip(
                        label: "Δ Impulse",
                        deltaText: formattedImpulseDelta(stats.totalImpulseNs - comparisonStats.totalImpulseNs)
                    )
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(cardBackgroundColor, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var rateOrRippleText: String {
        if let rateHz, rateHz > 0 {
            return String(format: "%.0f Hz", rateHz)
        }
        if stats.sampleCount > 0 {
            return "±\(UnitsAndStats.formatThrust(stats.stabilityRippleG, unit: thrustUnit))"
        }
        return "—"
    }

    private func metricCell(title: String, value: String, isAccent: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(value)
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(isAccent ? Color.accentColor : Color.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .accessibilityElement(children: .combine)
    }

    private func deltaChip(label: String, deltaText: String) -> some View {
        HStack(spacing: 4) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(deltaText)
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(.primary)
        }
        .lineLimit(1)
    }

    private func formattedThrustDelta(_ deltaG: Double) -> String {
        let sign = deltaG >= 0 ? "+" : "-"
        return "\(sign)\(UnitsAndStats.formatThrust(abs(deltaG), unit: thrustUnit))"
    }

    private func formattedImpulseDelta(_ deltaNs: Double) -> String {
        let sign = deltaNs >= 0 ? "+" : "-"
        return "\(sign)\(UnitsAndStats.formatImpulse(abs(deltaNs), unit: thrustUnit))"
    }

    private var cardBackgroundColor: Color {
        #if canImport(UIKit)
        Color(uiColor: .secondarySystemGroupedBackground)
        #else
        Color.secondary.opacity(0.12)
        #endif
    }
}
