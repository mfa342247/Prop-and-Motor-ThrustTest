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
        VStack(alignment: .leading, spacing: 8) {
            // Tier 1: Current / Cursor reading + Hz/Ripple badge
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(isCursorActive ? "Cursor" : "Current")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(currentThrustG.map { UnitsAndStats.formatThrust($0, unit: thrustUnit) } ?? "—")
                        .font(.title3.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(isCursorActive ? Color.accentColor : Color.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }

                Spacer(minLength: 4)

                HStack(spacing: 4) {
                    Text(rateHz != nil ? "Rate" : "Ripple")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(rateOrRippleText)
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(badgeBackgroundColor, in: Capsule())
            }

            // Tier 2: 3 equal columns (Peak / Average / Impulse)
            LazyVGrid(
                columns: [
                    GridItem(.flexible(minimum: 0), spacing: 8),
                    GridItem(.flexible(minimum: 0), spacing: 8),
                    GridItem(.flexible(minimum: 0), spacing: 8),
                ],
                alignment: .leading,
                spacing: 6
            ) {
                metricCell(
                    title: "Peak",
                    value: stats.sampleCount > 0 ? UnitsAndStats.formatThrust(stats.peakThrustG, unit: thrustUnit) : "—"
                )
                metricCell(
                    title: "Average",
                    value: stats.sampleCount > 0 ? UnitsAndStats.formatThrust(stats.avgThrustG, unit: thrustUnit) : "—"
                )
                metricCell(
                    title: "Impulse",
                    value: stats.sampleCount > 0 ? UnitsAndStats.formatImpulse(stats.totalImpulseNs, unit: thrustUnit) : "—"
                )
            }

            if let comparisonStats {
                Divider()
                VStack(alignment: .leading, spacing: 4) {
                    if let comparisonName, !comparisonName.isEmpty {
                        Text("vs \(comparisonName)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }

                    LazyVGrid(
                        columns: [
                            GridItem(.flexible(minimum: 0), spacing: 6),
                            GridItem(.flexible(minimum: 0), spacing: 6),
                            GridItem(.flexible(minimum: 0), spacing: 6),
                        ],
                        alignment: .leading,
                        spacing: 4
                    ) {
                        deltaChip(
                            label: "Δ Peak",
                            deltaText: formattedThrustDelta(stats.peakThrustG - comparisonStats.peakThrustG)
                        )
                        deltaChip(
                            label: "Δ Avg",
                            deltaText: formattedThrustDelta(stats.avgThrustG - comparisonStats.avgThrustG)
                        )
                        deltaChip(
                            label: "Δ Imp",
                            deltaText: formattedImpulseDelta(stats.totalImpulseNs - comparisonStats.totalImpulseNs)
                        )
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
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

    private func metricCell(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(value)
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func deltaChip(label: String, deltaText: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(deltaText)
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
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

    private var badgeBackgroundColor: Color {
        #if canImport(UIKit)
        Color(uiColor: .tertiarySystemGroupedBackground)
        #else
        Color.secondary.opacity(0.14)
        #endif
    }
}
