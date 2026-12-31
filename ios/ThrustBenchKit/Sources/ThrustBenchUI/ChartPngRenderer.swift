import Foundation
import ThrustBenchCore

#if canImport(UIKit)
import UIKit
#endif

public enum ChartPngRenderer {
    private static let width: CGFloat = 2400
    private static let height: CGFloat = 1440

    public static func renderPngData(
        doc: LoadedGraphDocument,
        timeUnit: TimeUnit,
        thrustUnit: ThrustUnit,
        comparisonDoc: LoadedGraphDocument? = nil,
        isDark: Bool = false,
        domainS: (Double, Double)? = nil
    ) -> Data? {
        #if canImport(UIKit)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true

        let renderer = UIGraphicsImageRenderer(
            size: CGSize(width: width, height: height),
            format: format
        )

        return renderer.pngData { context in
            let cg = context.cgContext
            drawChart(
                in: cg,
                doc: doc,
                timeUnit: timeUnit,
                thrustUnit: thrustUnit,
                comparisonDoc: comparisonDoc,
                isDark: isDark,
                domainS: domainS
            )
        }
        #else
        return nil
        #endif
    }

    #if canImport(UIKit)
    private static func drawChart(
        in cg: CGContext,
        doc: LoadedGraphDocument,
        timeUnit: TimeUnit,
        thrustUnit: ThrustUnit,
        comparisonDoc: LoadedGraphDocument?,
        isDark: Bool,
        domainS: (Double, Double)?
    ) {
        let bgColor = isDark
            ? UIColor(red: 0x14 / 255.0, green: 0x14 / 255.0, blue: 0x15 / 255.0, alpha: 1)
            : UIColor(red: 0xFA / 255.0, green: 0xFA / 255.0, blue: 0xFA / 255.0, alpha: 1)
        let cardColor = isDark
            ? UIColor(red: 0x19 / 255.0, green: 0x19 / 255.0, blue: 0x1B / 255.0, alpha: 1)
            : UIColor.white
        let textColor = isDark
            ? UIColor(red: 0xF4 / 255.0, green: 0xF4 / 255.0, blue: 0xF5 / 255.0, alpha: 1)
            : UIColor(red: 0x14 / 255.0, green: 0x14 / 255.0, blue: 0x15 / 255.0, alpha: 1)
        let secondaryColor = isDark
            ? UIColor(red: 0xA1 / 255.0, green: 0xA1 / 255.0, blue: 0xAA / 255.0, alpha: 1)
            : UIColor(red: 0x4A / 255.0, green: 0x4A / 255.0, blue: 0x50 / 255.0, alpha: 1)
        let mutedColor = isDark
            ? UIColor(red: 0x8C / 255.0, green: 0x8C / 255.0, blue: 0x94 / 255.0, alpha: 1)
            : UIColor(red: 0x6B / 255.0, green: 0x6B / 255.0, blue: 0x70 / 255.0, alpha: 1)
        let gridColor = isDark
            ? UIColor(red: 0xED / 255.0, green: 0xED / 255.0, blue: 0xED / 255.0, alpha: 0.09)
            : UIColor(red: 0x17 / 255.0, green: 0x17 / 255.0, blue: 0x17 / 255.0, alpha: 0.08)
        let axisColor = isDark
            ? UIColor(red: 0xED / 255.0, green: 0xED / 255.0, blue: 0xED / 255.0, alpha: 0.22)
            : UIColor(red: 0x17 / 255.0, green: 0x17 / 255.0, blue: 0x17 / 255.0, alpha: 0.22)
        let accentColor = isDark
            ? UIColor(red: 0xF2 / 255.0, green: 0x6B / 255.0, blue: 0x3A / 255.0, alpha: 1)
            : UIColor(red: 0xC8 / 255.0, green: 0x43 / 255.0, blue: 0x17 / 255.0, alpha: 1)
        let accentFillColor = accentColor.withAlphaComponent(isDark ? 0.12 : 0.10)
        let compareColor = isDark
            ? UIColor(red: 0xA1 / 255.0, green: 0xA1 / 255.0, blue: 0xAA / 255.0, alpha: 1)
            : UIColor(red: 0x52 / 255.0, green: 0x52 / 255.0, blue: 0x5B / 255.0, alpha: 1)

        let padLeft: CGFloat = 184
        let padTop: CGFloat = 192
        let padRight: CGFloat = 88
        let padBottom: CGFloat = 176
        let plotW = width - padLeft - padRight
        let plotH = height - padTop - padBottom

        // Background
        cg.setFillColor(bgColor.cgColor)
        cg.fill(CGRect(x: 0, y: 0, width: width, height: height))

        // Card
        let cardRect = CGRect(x: 40, y: 40, width: width - 80, height: height - 80)
        let cardPath = UIBezierPath(roundedRect: cardRect, cornerRadius: 24)
        cg.setFillColor(cardColor.cgColor)
        cg.addPath(cardPath.cgPath)
        cg.fillPath()

        cg.setStrokeColor(gridColor.cgColor)
        cg.setLineWidth(2)
        cg.addPath(cardPath.cgPath)
        cg.strokePath()

        // Header
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 40, weight: .bold),
            .foregroundColor: textColor,
        ]
        (doc.run.name as NSString).draw(at: CGPoint(x: padLeft, y: 66), withAttributes: titleAttrs)

        let subtitleParts = [doc.run.motorName, doc.run.propName, doc.run.batteryInfo]
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let subtitleText = subtitleParts.isEmpty ? "Thrust Test Bench Run" : subtitleParts.joined(separator: " · ")
        let subtitleAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 26, weight: .regular),
            .foregroundColor: secondaryColor,
        ]
        (subtitleText as NSString).draw(at: CGPoint(x: padLeft, y: 120), withAttributes: subtitleAttrs)

        // Series preparation
        let primarySeries = Downsample.downsampleSamples(doc.samples, maxPoints: 1800)
        let compSeries = comparisonDoc.map { Downsample.downsampleSamples($0.samples, maxPoints: 1800) } ?? []

        let minS = domainS?.0 ?? (primarySeries.first?.elapsedS ?? 0.0)
        let defaultMaxS = max(
            minS + 0.1,
            max(primarySeries.last?.elapsedS ?? 1.0, compSeries.last?.elapsedS ?? 0.0)
        )
        let maxS = domainS?.1 ?? defaultMaxS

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

        func mapX(_ s: Double) -> CGFloat {
            let t = UnitsAndStats.convertTime(s, unit: timeUnit)
            let ratio = (t - xMinUnit) / max(1e-9, xMaxUnit - xMinUnit)
            return padLeft + CGFloat(ratio) * plotW
        }

        func mapY(_ g: Double) -> CGFloat {
            let v = UnitsAndStats.convertThrustFromGrams(g, unit: thrustUnit)
            let ratio = (v - yMin) / max(1e-9, yMax - yMin)
            return padTop + plotH - CGFloat(ratio) * plotH
        }

        let tickFont = UIFont.monospacedDigitSystemFont(ofSize: 24, weight: .regular)
        let tickAttrs: [NSAttributedString.Key: Any] = [
            .font: tickFont,
            .foregroundColor: mutedColor,
        ]

        // Horizontal gridlines + Y labels
        cg.setStrokeColor(gridColor.cgColor)
        cg.setLineWidth(2)
        for tick in yTicks {
            let ratio = (tick - yMin) / max(1e-9, yMax - yMin)
            let y = padTop + plotH - CGFloat(ratio) * plotH
            cg.move(to: CGPoint(x: padLeft, y: y))
            cg.addLine(to: CGPoint(x: width - padRight, y: y))
            cg.strokePath()

            let label = String(format: "%.\(thrustUnit.decimals)f", tick) as NSString
            let size = label.size(withAttributes: tickAttrs)
            label.draw(
                at: CGPoint(x: padLeft - 24 - size.width, y: y - size.height / 2),
                withAttributes: tickAttrs
            )
        }

        // Vertical gridlines + X labels
        for tick in xTicks {
            let ratio = (tick - xMinUnit) / max(1e-9, xMaxUnit - xMinUnit)
            let x = padLeft + CGFloat(ratio) * plotW
            cg.move(to: CGPoint(x: x, y: padTop))
            cg.addLine(to: CGPoint(x: x, y: padTop + plotH))
            cg.strokePath()

            let label = String(format: "%.\(timeUnit.decimals)f", tick) as NSString
            let size = label.size(withAttributes: tickAttrs)
            label.draw(
                at: CGPoint(x: x - size.width / 2, y: padTop + plotH + 18),
                withAttributes: tickAttrs
            )
        }

        // Plot frame
        let plotRect = CGRect(x: padLeft, y: padTop, width: plotW, height: plotH)
        cg.setStrokeColor(axisColor.cgColor)
        cg.setLineWidth(2)
        cg.stroke(plotRect)

        // Clipped curves
        cg.saveGState()
        cg.clip(to: plotRect)

        // Area fill under primary curve
        if visiblePrimary.count > 1 {
            let baselineY = mapY(0.0)
            let areaPath = CGMutablePath()
            areaPath.move(to: CGPoint(x: mapX(visiblePrimary[0].elapsedS), y: baselineY))
            for sample in visiblePrimary {
                areaPath.addLine(to: CGPoint(x: mapX(sample.elapsedS), y: mapY(sample.thrustG)))
            }
            areaPath.addLine(to: CGPoint(x: mapX(visiblePrimary[visiblePrimary.count - 1].elapsedS), y: baselineY))
            areaPath.closeSubpath()

            cg.setFillColor(accentFillColor.cgColor)
            cg.addPath(areaPath)
            cg.fillPath()
        }

        // Dashed comparison trace
        if visibleComp.count > 1 {
            let compPath = CGMutablePath()
            compPath.move(to: CGPoint(x: mapX(visibleComp[0].elapsedS), y: mapY(visibleComp[0].thrustG)))
            for idx in 1..<visibleComp.count {
                compPath.addLine(to: CGPoint(x: mapX(visibleComp[idx].elapsedS), y: mapY(visibleComp[idx].thrustG)))
            }
            cg.setStrokeColor(compareColor.cgColor)
            cg.setLineWidth(4)
            cg.setLineDash(phase: 0, lengths: [14, 10])
            cg.addPath(compPath)
            cg.strokePath()
            cg.setLineDash(phase: 0, lengths: [])
        }

        // Primary Signal Vermilion curve
        if visiblePrimary.count > 1 {
            let linePath = CGMutablePath()
            linePath.move(to: CGPoint(x: mapX(visiblePrimary[0].elapsedS), y: mapY(visiblePrimary[0].thrustG)))
            for idx in 1..<visiblePrimary.count {
                linePath.addLine(to: CGPoint(x: mapX(visiblePrimary[idx].elapsedS), y: mapY(visiblePrimary[idx].thrustG)))
            }
            cg.setStrokeColor(accentColor.cgColor)
            cg.setLineWidth(5)
            cg.setLineCap(.round)
            cg.setLineJoin(.round)
            cg.addPath(linePath)
            cg.strokePath()
        }

        cg.restoreGState()

        // Peak marker
        let stats = UnitsAndStats.computeRunStats(doc.samples)
        if !visiblePrimary.isEmpty {
            let peakX = mapX(stats.peakElapsedS)
            let peakY = mapY(stats.peakThrustG)
            let dotRect = CGRect(x: peakX - 9, y: peakY - 9, width: 18, height: 18)

            cg.setFillColor(accentColor.cgColor)
            cg.fillEllipse(in: dotRect)
            cg.setStrokeColor(cardColor.cgColor)
            cg.setLineWidth(4)
            cg.strokeEllipse(in: dotRect)

            let peakLabel = "Peak \(UnitsAndStats.formatThrust(stats.peakThrustG, unit: thrustUnit))" as NSString
            let peakAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedDigitSystemFont(ofSize: 24, weight: .bold),
                .foregroundColor: textColor,
            ]
            let peakSize = peakLabel.size(withAttributes: peakAttrs)
            let labelX = min(width - padRight - peakSize.width - 16, peakX + 18)
            let labelY = max(padTop + 12, peakY - peakSize.height - 10)
            peakLabel.draw(at: CGPoint(x: labelX, y: labelY), withAttributes: peakAttrs)
        }

        // Axis titles
        let axisTitleAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 26, weight: .regular),
            .foregroundColor: secondaryColor,
        ]
        let xTitle = "Time since start (\(timeUnit.symbol))" as NSString
        let xTitleSize = xTitle.size(withAttributes: axisTitleAttrs)
        xTitle.draw(
            at: CGPoint(x: padLeft + (plotW - xTitleSize.width) / 2, y: padTop + plotH + 66),
            withAttributes: axisTitleAttrs
        )

        let yTitle = "Thrust (\(thrustUnit.symbol))" as NSString
        let yTitleSize = yTitle.size(withAttributes: axisTitleAttrs)
        cg.saveGState()
        cg.translateBy(x: 56, y: padTop + plotH / 2)
        cg.rotate(by: -.pi / 2)
        yTitle.draw(
            at: CGPoint(x: -yTitleSize.width / 2, y: -yTitleSize.height / 2),
            withAttributes: axisTitleAttrs
        )
        cg.restoreGState()

        // Summary footer
        let footerText = [
            "Peak \(UnitsAndStats.formatThrust(stats.peakThrustG, unit: thrustUnit)) at \(UnitsAndStats.formatTime(stats.peakElapsedS, unit: timeUnit))",
            "Mean \(UnitsAndStats.formatThrust(stats.avgThrustG, unit: thrustUnit))",
            "Impulse \(UnitsAndStats.formatImpulse(stats.totalImpulseNs, unit: thrustUnit))",
            "Duration \(UnitsAndStats.formatTime(stats.durationS, unit: timeUnit))",
            "G0 = \(UnitsAndStats.g0) m/s²",
        ].joined(separator: "  |  ") as NSString

        let footerAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.monospacedDigitSystemFont(ofSize: 24, weight: .regular),
            .foregroundColor: mutedColor,
        ]
        footerText.draw(at: CGPoint(x: padLeft, y: height - 96), withAttributes: footerAttrs)
    }
    #endif
}
