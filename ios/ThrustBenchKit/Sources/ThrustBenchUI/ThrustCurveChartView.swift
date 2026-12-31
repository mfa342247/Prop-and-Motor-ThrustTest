import SwiftUI
import ThrustBenchCore

#if canImport(UIKit)
import UIKit
#endif

public struct ThrustCurveChartView: View {
    public let samples: [ThrustSample]
    public let comparisonDoc: LoadedGraphDocument?
    public let chartMode: ChartMode
    public let timeUnit: TimeUnit
    public let thrustUnit: ThrustUnit
    public let liveWindowSec: Double
    public let domainStartS: Double?
    public let domainEndS: Double?
    public let onDomainChange: ((Double?, Double?) -> Void)?
    public let onCursorSampleChanged: ((ThrustSample?) -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum ReviewDragMode: String, CaseIterable {
        case scrub = "Scrub"
        case pan = "Pan"
    }

    @State private var reviewDragMode: ReviewDragMode = .scrub
    @State private var cursorTimeS: Double?
    @State private var lastScrubIndex: Int?
    @State private var wasAtPeak = false

    // Pinch-zoom & pan state
    @State private var pinchBaselineDomain: (Double, Double)?
    @State private var panBaselineDomain: (Double, Double)?
    @State private var lastDragSample: (x: CGFloat, time: Date)?
    @State private var dragVelocityPxPerSec: Double = 0

    // Spring settle state
    @State private var isSettling = false
    @State private var startSpring = SpringState(value: 0, velocity: 0)
    @State private var endSpring = SpringState(value: 1, velocity: 0)
    @State private var targetDomain: (Double, Double) = (0, 1)
    @State private var lastFrameDate: Date?

    public init(
        samples: [ThrustSample],
        comparisonDoc: LoadedGraphDocument? = nil,
        chartMode: ChartMode,
        timeUnit: TimeUnit,
        thrustUnit: ThrustUnit,
        liveWindowSec: Double,
        domainStartS: Double? = nil,
        domainEndS: Double? = nil,
        onDomainChange: ((Double?, Double?) -> Void)? = nil,
        onCursorSampleChanged: ((ThrustSample?) -> Void)? = nil
    ) {
        self.samples = samples
        self.comparisonDoc = comparisonDoc
        self.chartMode = chartMode
        self.timeUnit = timeUnit
        self.thrustUnit = thrustUnit
        self.liveWindowSec = liveWindowSec
        self.domainStartS = domainStartS
        self.domainEndS = domainEndS
        self.onDomainChange = onDomainChange
        self.onCursorSampleChanged = onCursorSampleChanged
    }

    private var dataBounds: (minS: Double, maxS: Double) {
        let primaryFirst = samples.first?.elapsedS ?? 0.0
        let primaryLast = samples.last?.elapsedS ?? 0.0
        let compFirst = comparisonDoc?.samples.first?.elapsedS
        let compLast = comparisonDoc?.samples.last?.elapsedS

        let minS = min(primaryFirst, compFirst ?? primaryFirst)
        let maxS = max(minS + 0.25, max(primaryLast, compLast ?? primaryLast))
        return (minS, maxS)
    }

    private var effectiveDomain: (minS: Double, maxS: Double) {
        if chartMode == .live || chartMode == .recording {
            let latestS = samples.last?.elapsedS ?? 0.0
            let maxS = max(liveWindowSec, latestS)
            let minS = max(0.0, maxS - liveWindowSec)
            return (minS, maxS)
        }
        if let start = domainStartS, let end = domainEndS, end > start {
            return (start, end)
        }
        return dataBounds
    }

    private var isZoomedOrPanned: Bool {
        guard chartMode == .review, let start = domainStartS, let end = domainEndS else {
            return false
        }
        let bounds = dataBounds
        return abs(start - bounds.minS) > 0.01 || abs(end - bounds.maxS) > 0.01
    }

    public var body: some View {
        let stats = UnitsAndStats.computeRunStats(samples)
        let domain = effectiveDomain
        let primarySeries = Downsample.downsampleSamples(samples, maxPoints: 1200)
        let compSeries = comparisonDoc.map { Downsample.downsampleSamples($0.samples, maxPoints: 1200) } ?? []

        VStack(spacing: 8) {
            GeometryReader { geo in
                let padLeft: CGFloat = 54
                let padRight: CGFloat = 14
                let padTop: CGFloat = 16
                let padBottom: CGFloat = 28
                let plotRect = CGRect(
                    x: padLeft,
                    y: padTop,
                    width: max(40, geo.size.width - padLeft - padRight),
                    height: max(40, geo.size.height - padTop - padBottom)
                )

                ZStack(alignment: .topLeading) {
                    chartCanvas(
                        size: geo.size,
                        plotRect: plotRect,
                        domain: domain,
                        primarySeries: primarySeries,
                        compSeries: compSeries,
                        stats: stats
                    )

                    if let cursorS = cursorTimeS,
                       let nearest = nearestSample(to: cursorS, in: samples) {
                        loupeOverlay(
                            sample: nearest,
                            compSample: comparisonDoc.flatMap { nearestSample(to: nearest.elapsedS, in: $0.samples) },
                            comparisonName: comparisonDoc?.run.name,
                            plotRect: plotRect,
                            domain: domain
                        )
                    }

                    if chartMode == .review && !samples.isEmpty {
                        reviewControlsOverlay
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                            .padding(8)
                    }

                    if samples.isEmpty && compSeries.isEmpty {
                        emptyStateOverlay
                    }
                }
                .contentShape(Rectangle())
                .gesture(dragGesture(plotRect: plotRect, domain: domain, stats: stats))
                .simultaneousGesture(magnifyGesture(domain: domain))
                .onTapGesture(count: 2) {
                    if chartMode == .review {
                        resetZoom()
                    }
                }
            }
            .frame(minHeight: 240)
            .background(cardBackgroundColor, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: 1)
            )

            if isSettling {
                TimelineView(.animation(paused: !isSettling)) { timeline in
                    Color.clear
                        .frame(width: 0, height: 0)
                        .onChange(of: timeline.date) { _, newDate in
                            stepDomainSpring(at: newDate)
                        }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Thrust curve chart")
        .accessibilityValue(accessibilitySummary(stats: stats))
    }

    private func chartCanvas(
        size: CGSize,
        plotRect: CGRect,
        domain: (minS: Double, maxS: Double),
        primarySeries: [ThrustSample],
        compSeries: [ThrustSample],
        stats: ComputedRunStats
    ) -> some View {
        let visiblePrimary = primarySeries.filter { $0.elapsedS >= domain.minS && $0.elapsedS <= domain.maxS }
        let visibleComp = compSeries.filter { $0.elapsedS >= domain.minS && $0.elapsedS <= domain.maxS }

        let allThrusts = (visiblePrimary + visibleComp).map {
            UnitsAndStats.convertThrustFromGrams($0.thrustG, unit: thrustUnit)
        }
        let rawMinY = allThrusts.isEmpty ? 0.0 : min(0.0, allThrusts.min() ?? 0.0)
        let rawMaxY = allThrusts.isEmpty ? 10.0 : max(1.0, allThrusts.max() ?? 10.0)
        let ySpan = max(1e-6, rawMaxY - rawMinY)
        let yMin = rawMinY < 0.0 ? rawMinY - ySpan * 0.08 : 0.0
        let yMax = rawMaxY + ySpan * 0.12

        let xMinUnit = UnitsAndStats.convertTime(domain.minS, unit: timeUnit)
        let xMaxUnit = UnitsAndStats.convertTime(domain.maxS, unit: timeUnit)
        let xTicks = UnitsAndStats.computeNiceTicks(min: xMinUnit, max: xMaxUnit, targetCount: 6)
        let yTicks = UnitsAndStats.computeNiceTicks(min: yMin, max: yMax, targetCount: 5)

        let isDark = colorScheme == .dark
        let accentColor = isDark
            ? Color(red: 0xF2 / 255.0, green: 0x6B / 255.0, blue: 0x3A / 255.0)
            : Color(red: 0xC8 / 255.0, green: 0x43 / 255.0, blue: 0x17 / 255.0)
        let compareColor = isDark
            ? Color(red: 0xA1 / 255.0, green: 0xA1 / 255.0, blue: 0xAA / 255.0)
            : Color(red: 0x52 / 255.0, green: 0x52 / 255.0, blue: 0x5B / 255.0)

        return Canvas { context, _ in
            func mapX(_ elapsedS: Double) -> CGFloat {
                let t = UnitsAndStats.convertTime(elapsedS, unit: timeUnit)
                let ratio = (t - xMinUnit) / max(1e-9, xMaxUnit - xMinUnit)
                return plotRect.minX + CGFloat(ratio) * plotRect.width
            }

            func mapY(_ thrustG: Double) -> CGFloat {
                let v = UnitsAndStats.convertThrustFromGrams(thrustG, unit: thrustUnit)
                let ratio = (v - yMin) / max(1e-9, yMax - yMin)
                return plotRect.maxY - CGFloat(ratio) * plotRect.height
            }

            // Grid & Y-axis labels
            for tick in yTicks {
                let ratio = (tick - yMin) / max(1e-9, yMax - yMin)
                let y = plotRect.maxY - CGFloat(ratio) * plotRect.height
                var gridPath = Path()
                gridPath.move(to: CGPoint(x: plotRect.minX, y: y))
                gridPath.addLine(to: CGPoint(x: plotRect.maxX, y: y))
                context.stroke(gridPath, with: .color(.primary.opacity(0.08)), lineWidth: 1)

                let labelText = Text(String(format: "%.\(thrustUnit.decimals)f", tick))
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                context.draw(
                    context.resolve(labelText),
                    at: CGPoint(x: plotRect.minX - 6, y: y),
                    anchor: .trailing
                )
            }

            // Grid & X-axis labels
            for tick in xTicks {
                let ratio = (tick - xMinUnit) / max(1e-9, xMaxUnit - xMinUnit)
                let x = plotRect.minX + CGFloat(ratio) * plotRect.width
                var gridPath = Path()
                gridPath.move(to: CGPoint(x: x, y: plotRect.minY))
                gridPath.addLine(to: CGPoint(x: x, y: plotRect.maxY))
                context.stroke(gridPath, with: .color(.primary.opacity(0.08)), lineWidth: 1)

                let labelText = Text(String(format: "%.\(timeUnit.decimals)f", tick))
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                context.draw(
                    context.resolve(labelText),
                    at: CGPoint(x: x, y: plotRect.maxY + 12),
                    anchor: .top
                )
            }

            // Plot border
            context.stroke(
                Path(plotRect),
                with: .color(.primary.opacity(0.18)),
                lineWidth: 1
            )

            // Clipped curves
            context.drawLayer { layer in
                layer.clip(to: Path(plotRect))

                if visiblePrimary.count > 1 {
                    let baselineY = mapY(0.0)
                    var areaPath = Path()
                    areaPath.move(to: CGPoint(x: mapX(visiblePrimary[0].elapsedS), y: baselineY))
                    for sample in visiblePrimary {
                        areaPath.addLine(to: CGPoint(x: mapX(sample.elapsedS), y: mapY(sample.thrustG)))
                    }
                    areaPath.addLine(to: CGPoint(x: mapX(visiblePrimary[visiblePrimary.count - 1].elapsedS), y: baselineY))
                    areaPath.closeSubpath()

                    layer.fill(
                        areaPath,
                        with: .linearGradient(
                            Gradient(colors: [accentColor.opacity(0.18), accentColor.opacity(0.02)]),
                            startPoint: CGPoint(x: plotRect.midX, y: plotRect.minY),
                            endPoint: CGPoint(x: plotRect.midX, y: plotRect.maxY)
                        )
                    )
                }

                if visibleComp.count > 1 {
                    var compPath = Path()
                    compPath.move(to: CGPoint(x: mapX(visibleComp[0].elapsedS), y: mapY(visibleComp[0].thrustG)))
                    for idx in 1..<visibleComp.count {
                        compPath.addLine(to: CGPoint(x: mapX(visibleComp[idx].elapsedS), y: mapY(visibleComp[idx].thrustG)))
                    }
                    layer.stroke(
                        compPath,
                        with: .color(compareColor),
                        style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round, dash: [7, 5])
                    )
                }

                if visiblePrimary.count > 1 {
                    var linePath = Path()
                    linePath.move(to: CGPoint(x: mapX(visiblePrimary[0].elapsedS), y: mapY(visiblePrimary[0].thrustG)))
                    for idx in 1..<visiblePrimary.count {
                        linePath.addLine(to: CGPoint(x: mapX(visiblePrimary[idx].elapsedS), y: mapY(visiblePrimary[idx].thrustG)))
                    }
                    layer.stroke(
                        linePath,
                        with: .color(accentColor),
                        style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round)
                    )
                }
            }

            // Peak dot & label
            if stats.sampleCount > 0,
               stats.peakElapsedS >= domain.minS,
               stats.peakElapsedS <= domain.maxS {
                let peakX = mapX(stats.peakElapsedS)
                let peakY = mapY(stats.peakThrustG)
                let dotRect = CGRect(x: peakX - 4.5, y: peakY - 4.5, width: 9, height: 9)
                context.fill(Path(ellipseIn: dotRect), with: .color(accentColor))
                context.stroke(Path(ellipseIn: dotRect), with: .color(cardBackgroundColor), lineWidth: 2)

                let peakText = Text("Peak \(UnitsAndStats.formatThrust(stats.peakThrustG, unit: thrustUnit))")
                    .font(.caption2.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.primary)
                let anchor: UnitPoint = peakX > plotRect.maxX - 95 ? .bottomTrailing : .bottomLeading
                let xOffset: CGFloat = anchor == .bottomTrailing ? -6 : 6
                context.draw(
                    context.resolve(peakText),
                    at: CGPoint(x: peakX + xOffset, y: max(plotRect.minY + 14, peakY - 6)),
                    anchor: anchor
                )
            }

            // Vernier scrub reticle
            if let cursorS = cursorTimeS,
               cursorS >= domain.minS,
               cursorS <= domain.maxS,
               let nearest = nearestSample(to: cursorS, in: samples) {
                let x = mapX(nearest.elapsedS)
                let y = mapY(nearest.thrustG)
                var reticle = Path()
                reticle.move(to: CGPoint(x: x, y: plotRect.minY))
                reticle.addLine(to: CGPoint(x: x, y: plotRect.maxY))
                context.stroke(reticle, with: .color(.primary.opacity(0.45)), lineWidth: 1)

                let dotRect = CGRect(x: x - 5, y: y - 5, width: 10, height: 10)
                context.fill(Path(ellipseIn: dotRect), with: .color(.primary))
                context.stroke(Path(ellipseIn: dotRect), with: .color(cardBackgroundColor), lineWidth: 2)
            }
        }
    }

    private func loupeOverlay(
        sample: ThrustSample,
        compSample: ThrustSample?,
        comparisonName: String?,
        plotRect: CGRect,
        domain: (minS: Double, maxS: Double)
    ) -> some View {
        let ratio = (sample.elapsedS - domain.minS) / max(1e-9, domain.maxS - domain.minS)
        let xPos = plotRect.minX + CGFloat(ratio) * plotRect.width
        let showOnLeft = xPos > plotRect.midX

        return VStack(alignment: .leading, spacing: 2) {
            Text(UnitsAndStats.formatThrust(sample.thrustG, unit: thrustUnit))
                .font(.caption.weight(.semibold))
                .monospacedDigit()
            Text("t = \(UnitsAndStats.formatTime(sample.elapsedS, unit: timeUnit))")
                .font(.caption2)
                .monospacedDigit()
                .foregroundStyle(.secondary)
            if let compSample {
                let deltaG = sample.thrustG - compSample.thrustG
                let sign = deltaG >= 0 ? "+" : "-"
                let label = comparisonName.map { "vs \($0)" } ?? "vs Comparison"
                Text("\(label): \(sign)\(UnitsAndStats.formatThrust(abs(deltaG), unit: thrustUnit))")
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .position(
            x: showOnLeft ? max(plotRect.minX + 76, xPos - 76) : min(plotRect.maxX - 76, xPos + 76),
            y: plotRect.minY + 34
        )
        .allowsHitTesting(false)
    }

    private var reviewControlsOverlay: some View {
        HStack(spacing: 6) {
            Button {
                reviewDragMode = reviewDragMode == .scrub ? .pan : .scrub
                cursorTimeS = nil
                onCursorSampleChanged?(nil)
            } label: {
                Label(
                    reviewDragMode == .scrub ? "Scrub" : "Pan",
                    systemImage: reviewDragMode == .scrub ? "scope" : "hand.draw"
                )
                .font(.caption.weight(.medium))
                .padding(.horizontal, 10)
                .frame(minWidth: 44, minHeight: 44)
                .background(.regularMaterial, in: Capsule())
            }
            .buttonStyle(.plain)

            if isZoomedOrPanned {
                Button {
                    resetZoom()
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.caption.weight(.semibold))
                        .frame(width: 44, height: 44)
                        .background(.regularMaterial, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Reset chart zoom")
            }
        }
    }

    private var emptyStateOverlay: some View {
        VStack(spacing: 6) {
            Image(systemName: "waveform.path.ecg")
                .font(.title2)
                .foregroundStyle(.secondary)
            Text(chartMode == .review ? "No samples in this run" : "Waiting for thrust telemetry")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
    }

    // MARK: - Gestures & Spring Physics

    private func dragGesture(
        plotRect: CGRect,
        domain: (minS: Double, maxS: Double),
        stats: ComputedRunStats
    ) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if chartMode == .review && reviewDragMode == .pan {
                    isSettling = false
                    if panBaselineDomain == nil {
                        panBaselineDomain = domain
                        lastDragSample = (value.location.x, Date())
                        dragVelocityPxPerSec = 0
                    }
                    guard let base = panBaselineDomain else { return }
                    let now = Date()
                    if let prev = lastDragSample {
                        let dt = now.timeIntervalSince(prev.time)
                        if dt > 0.002 {
                            dragVelocityPxPerSec = Double(value.location.x - prev.x) / dt
                            lastDragSample = (value.location.x, now)
                        }
                    }
                    let span = base.1 - base.0
                    let deltaS = -Double(value.translation.width) / Double(max(1, plotRect.width)) * span
                    var proposedStart = base.0 + deltaS
                    var proposedEnd = base.1 + deltaS

                    let bounds = dataBounds
                    let totalSpan = bounds.maxS - bounds.minS
                    if proposedStart < bounds.minS {
                        let overshoot = bounds.minS - proposedStart
                        let damped = SpringPhysics.rubberband(overshoot: overshoot, dimension: totalSpan)
                        proposedStart = bounds.minS - damped
                        proposedEnd = proposedStart + span
                    } else if proposedEnd > bounds.maxS {
                        let overshoot = proposedEnd - bounds.maxS
                        let damped = SpringPhysics.rubberband(overshoot: overshoot, dimension: totalSpan)
                        proposedEnd = bounds.maxS + damped
                        proposedStart = proposedEnd - span
                    }
                    onDomainChange?(proposedStart, proposedEnd)
                } else {
                    guard !samples.isEmpty else { return }
                    let clampedX = min(max(value.location.x, plotRect.minX), plotRect.maxX)
                    let ratio = Double((clampedX - plotRect.minX) / max(1, plotRect.width))
                    let tS = domain.minS + ratio * (domain.maxS - domain.minS)
                    cursorTimeS = tS

                    if let idx = nearestSampleIndex(to: tS, in: samples) {
                        let sample = samples[idx]
                        onCursorSampleChanged?(sample)
                        triggerScrubHaptics(index: idx, sample: sample, stats: stats, domain: domain)
                    }
                }
            }
            .onEnded { _ in
                if chartMode == .review && reviewDragMode == .pan {
                    let current = effectiveDomain
                    let span = current.maxS - current.minS
                    let bounds = dataBounds
                    let projectedPx = SpringPhysics.projectMomentum(initialVelocityPerSec: dragVelocityPxPerSec)
                    let projectedDeltaS = -projectedPx / Double(max(1, plotRect.width)) * span

                    let rawTargetStart = current.minS + projectedDeltaS
                    let clampedStart = min(max(rawTargetStart, bounds.minS), max(bounds.minS, bounds.maxS - span))
                    let clampedEnd = min(bounds.maxS, clampedStart + span)

                    startSpringWithTarget(current: current, target: (clampedStart, clampedEnd))
                    panBaselineDomain = nil
                    lastDragSample = nil
                    dragVelocityPxPerSec = 0
                } else {
                    cursorTimeS = nil
                    lastScrubIndex = nil
                    wasAtPeak = false
                    onCursorSampleChanged?(nil)
                }
            }
    }

    private func magnifyGesture(domain: (minS: Double, maxS: Double)) -> some Gesture {
        MagnifyGesture()
            .onChanged { value in
                guard chartMode == .review else { return }
                isSettling = false
                if pinchBaselineDomain == nil {
                    pinchBaselineDomain = domain
                }
                guard let base = pinchBaselineDomain else { return }
                let baseSpan = base.1 - base.0
                let bounds = dataBounds
                let fullSpan = max(0.25, bounds.maxS - bounds.minS)
                let minSpan = min(0.2, fullSpan)
                let scale = max(0.2, Double(value.magnification))
                let newSpan = min(fullSpan, max(minSpan, baseSpan / scale))
                let center = (base.0 + base.1) / 2.0
                var newStart = center - newSpan / 2.0
                var newEnd = center + newSpan / 2.0
                if newStart < bounds.minS {
                    newStart = bounds.minS
                    newEnd = min(bounds.maxS, newStart + newSpan)
                }
                if newEnd > bounds.maxS {
                    newEnd = bounds.maxS
                    newStart = max(bounds.minS, newEnd - newSpan)
                }
                onDomainChange?(newStart, newEnd)
            }
            .onEnded { _ in
                pinchBaselineDomain = nil
            }
    }

    private func resetZoom() {
        let bounds = dataBounds
        startSpringWithTarget(current: effectiveDomain, target: (bounds.minS, bounds.maxS))
    }

    private func startSpringWithTarget(current: (Double, Double), target: (Double, Double)) {
        if reduceMotion {
            isSettling = false
            if abs(target.0 - dataBounds.minS) < 1e-4 && abs(target.1 - dataBounds.maxS) < 1e-4 {
                onDomainChange?(nil, nil)
            } else {
                onDomainChange?(target.0, target.1)
            }
            return
        }
        startSpring = SpringState(value: current.0, velocity: 0)
        endSpring = SpringState(value: current.1, velocity: 0)
        targetDomain = target
        lastFrameDate = Date()
        isSettling = true
    }

    private func stepDomainSpring(at date: Date) {
        let dt = lastFrameDate.map { date.timeIntervalSince($0) } ?? (1.0 / 60.0)
        lastFrameDate = date

        startSpring = SpringPhysics.stepSpring(
            state: startSpring,
            target: targetDomain.0,
            dt: dt,
            damping: 1.0,
            response: 0.25
        )
        endSpring = SpringPhysics.stepSpring(
            state: endSpring,
            target: targetDomain.1,
            dt: dt,
            damping: 1.0,
            response: 0.25
        )

        if startSpring.velocity == 0 && endSpring.velocity == 0 {
            isSettling = false
            let bounds = dataBounds
            if abs(targetDomain.0 - bounds.minS) < 1e-4 && abs(targetDomain.1 - bounds.maxS) < 1e-4 {
                onDomainChange?(nil, nil)
            } else {
                onDomainChange?(targetDomain.0, targetDomain.1)
            }
        } else {
            onDomainChange?(startSpring.value, endSpring.value)
        }
    }

    // MARK: - Haptics & Lookup

    private func triggerScrubHaptics(
        index: Int,
        sample: ThrustSample,
        stats: ComputedRunStats,
        domain: (minS: Double, maxS: Double)
    ) {
        #if canImport(UIKit)
        let peakWindow = max(0.01, (domain.maxS - domain.minS) * 0.015)
        let isNearPeak = stats.sampleCount > 0 && abs(sample.elapsedS - stats.peakElapsedS) <= peakWindow
        if isNearPeak && !wasAtPeak {
            let impact = UIImpactFeedbackGenerator(style: .light)
            impact.impactOccurred()
            wasAtPeak = true
        } else if !isNearPeak {
            wasAtPeak = false
            if lastScrubIndex != index {
                let selection = UISelectionFeedbackGenerator()
                selection.selectionChanged()
            }
        }
        #endif
        lastScrubIndex = index
    }

    private func nearestSampleIndex(to elapsedS: Double, in list: [ThrustSample]) -> Int? {
        guard !list.isEmpty else { return nil }
        var lo = 0
        var hi = list.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if list[mid].elapsedS < elapsedS {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        if lo > 0 && abs(list[lo - 1].elapsedS - elapsedS) < abs(list[lo].elapsedS - elapsedS) {
            return lo - 1
        }
        return lo
    }

    private func nearestSample(to elapsedS: Double, in list: [ThrustSample]) -> ThrustSample? {
        guard let idx = nearestSampleIndex(to: elapsedS, in: list) else { return nil }
        return list[idx]
    }

    private func accessibilitySummary(stats: ComputedRunStats) -> String {
        guard stats.sampleCount > 0 else {
            return "No samples recorded"
        }
        let peak = UnitsAndStats.formatThrust(stats.peakThrustG, unit: thrustUnit)
        let peakT = UnitsAndStats.formatTime(stats.peakElapsedS, unit: timeUnit)
        let mean = UnitsAndStats.formatThrust(stats.avgThrustG, unit: thrustUnit)
        let impulse = UnitsAndStats.formatImpulse(stats.totalImpulseNs, unit: thrustUnit)
        return "Peak \(peak) at \(peakT), mean \(mean), total impulse \(impulse), \(stats.sampleCount) samples"
    }

    private var cardBackgroundColor: Color {
        #if canImport(UIKit)
        Color(uiColor: .secondarySystemGroupedBackground)
        #else
        Color.secondary.opacity(0.08)
        #endif
    }

    private var borderColor: Color {
        #if canImport(UIKit)
        Color(uiColor: .separator).opacity(0.4)
        #else
        Color.secondary.opacity(0.2)
        #endif
    }
}
