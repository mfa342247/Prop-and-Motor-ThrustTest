package com.thrustbench.android.ui.chart

import android.provider.Settings
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.calculateCentroid
import androidx.compose.foundation.gestures.calculatePan
import androidx.compose.foundation.gestures.calculateZoom
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChanged
import androidx.compose.ui.input.pointer.util.VelocityTracker
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.text.drawText
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.unit.dp
import com.thrustbench.android.core.model.ChartMode
import com.thrustbench.android.core.model.LoadedGraphDocument
import com.thrustbench.android.core.model.ThrustSample
import com.thrustbench.android.core.model.ThrustUnit
import com.thrustbench.android.core.model.TimeUnit
import com.thrustbench.android.core.motion.SpringPhysics
import com.thrustbench.android.core.motion.SpringState
import com.thrustbench.android.core.physics.UnitsAndStats
import com.thrustbench.android.ui.theme.LocalThrustSemanticColors
import com.thrustbench.android.ui.theme.ThrustTelemetrySmallStyle
import com.thrustbench.android.ui.theme.ThrustTelemetryStyle
import java.util.Locale
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

@Composable
fun ThrustCurveCanvas(
    samples: List<ThrustSample>,
    comparisonDoc: LoadedGraphDocument?,
    chartMode: ChartMode,
    timeUnit: TimeUnit,
    thrustUnit: ThrustUnit,
    domainS: Pair<Double, Double>?,
    onDomainChange: (Pair<Double, Double>?) -> Unit,
    onScrubSampleChange: (ThrustSample?) -> Unit,
    modifier: Modifier = Modifier,
) {
    val context = LocalContext.current
    val haptic = LocalHapticFeedback.current
    val textMeasurer = rememberTextMeasurer()

    val reduceMotion = remember(context) {
        Settings.Global.getFloat(
            context.contentResolver,
            Settings.Global.ANIMATOR_DURATION_SCALE,
            1f,
        ) == 0f
    }

    val colorScheme = MaterialTheme.colorScheme
    val semanticColors = LocalThrustSemanticColors.current

    val fullDomain = remember(samples, comparisonDoc, chartMode) {
        val primaryMin = samples.firstOrNull()?.elapsedS
        val primaryMax = samples.lastOrNull()?.elapsedS
        val compMin = if (chartMode == ChartMode.REVIEW) comparisonDoc?.samples?.firstOrNull()?.elapsedS else null
        val compMax = if (chartMode == ChartMode.REVIEW) comparisonDoc?.samples?.lastOrNull()?.elapsedS else null

        val minT = listOfNotNull(primaryMin, compMin).minOrNull() ?: 0.0
        val maxT = listOfNotNull(primaryMax, compMax).maxOrNull() ?: (minT + 1.0)
        minT to max(maxT, minT + 0.1)
    }

    val fullSpan = max(0.1, fullDomain.second - fullDomain.first)
    val targetDomain = domainS ?: fullDomain

    var animMinS by remember { mutableDoubleStateOf(targetDomain.first) }
    var animMaxS by remember { mutableDoubleStateOf(targetDomain.second) }
    var springMin by remember { mutableStateOf(SpringState(targetDomain.first, 0.0)) }
    var springMax by remember { mutableStateOf(SpringState(targetDomain.second, 0.0)) }
    var isGesturing by remember { mutableStateOf(false) }

    LaunchedEffect(targetDomain, isGesturing, reduceMotion) {
        if (isGesturing) return@LaunchedEffect
        if (reduceMotion || chartMode != ChartMode.REVIEW) {
            animMinS = targetDomain.first
            animMaxS = targetDomain.second
            springMin = SpringState(targetDomain.first, 0.0)
            springMax = SpringState(targetDomain.second, 0.0)
            return@LaunchedEffect
        }

        var lastNanos = 0L
        while (true) {
            val settled = withFrameNanos { frameNanos ->
                val dt = if (lastNanos == 0L) 1.0 / 60.0 else ((frameNanos - lastNanos) / 1_000_000_000.0).coerceIn(0.001, 0.05)
                lastNanos = frameNanos

                springMin = SpringPhysics.stepSpring(
                    state = springMin,
                    target = targetDomain.first,
                    dt = dt,
                    damping = 1.0,
                    response = 0.25,
                )
                springMax = SpringPhysics.stepSpring(
                    state = springMax,
                    target = targetDomain.second,
                    dt = dt,
                    damping = 1.0,
                    response = 0.25,
                )
                animMinS = springMin.value
                animMaxS = springMax.value

                springMin.velocity == 0.0 &&
                    springMax.velocity == 0.0 &&
                    abs(springMin.value - targetDomain.first) < 1e-4 &&
                    abs(springMax.value - targetDomain.second) < 1e-4
            }
            if (settled) break
        }
    }

    var scrubTimeS by remember { mutableStateOf<Double?>(null) }
    val latestSamples by rememberUpdatedState(samples)
    val latestCompDoc by rememberUpdatedState(comparisonDoc)
    val latestChartMode by rememberUpdatedState(chartMode)
    val latestFullDomain by rememberUpdatedState(fullDomain)
    val latestAnimDomain by rememberUpdatedState(animMinS to animMaxS)

    // Clear scrub when returning to live mode
    LaunchedEffect(chartMode) {
        if (chartMode != ChartMode.REVIEW) {
            scrubTimeS = null
            onScrubSampleChange(null)
        }
    }

    val peakSample = remember(samples) {
        samples.maxByOrNull { it.thrustG }
    }

    val scrubSample = remember(samples, scrubTimeS) {
        val t = scrubTimeS ?: return@remember null
        findNearestSample(samples, t)
    }

    val comparisonScrubSample = remember(comparisonDoc, scrubTimeS) {
        val t = scrubTimeS ?: return@remember null
        val compSamples = comparisonDoc?.samples ?: return@remember null
        findNearestSample(compSamples, t)
    }

    LaunchedEffect(scrubSample) {
        onScrubSampleChange(scrubSample)
    }

    // Track peak crossing for haptic tick
    var lastScrubTimeForHaptic by remember { mutableStateOf<Double?>(null) }
    LaunchedEffect(scrubTimeS, peakSample) {
        val currT = scrubTimeS
        val prevT = lastScrubTimeForHaptic
        val peakT = peakSample?.elapsedS
        if (currT != null && prevT != null && peakT != null) {
            val crossedPeak = (prevT < peakT && currT >= peakT) || (prevT > peakT && currT <= peakT)
            if (crossedPeak) {
                haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
            }
        }
        lastScrubTimeForHaptic = currT
    }

    Box(modifier = modifier.fillMaxSize()) {
        val paddingLeftPx = 56.dp
        val paddingRightPx = 16.dp
        val paddingTopPx = 16.dp
        val paddingBottomPx = 32.dp

        Canvas(
            modifier = Modifier
                .fillMaxSize()
                .pointerInput(Unit) {
                    awaitEachGesture {
                        val down = awaitFirstDown(requireUnconsumed = false)
                        val padLeft = paddingLeftPx.toPx()
                        val padRight = paddingRightPx.toPx()
                        val plotWidth = (size.width - padLeft - padRight).coerceAtLeast(1f)

                        val velocityTracker = VelocityTracker()
                        velocityTracker.addPosition(down.uptimeMillis, down.position)

                        var isPanning = false
                        var isZooming = false
                        var prevScrubIdx = -1

                        val currentMin = latestAnimDomain.first
                        val currentMax = latestAnimDomain.second
                        val currentSpan = max(0.05, currentMax - currentMin)
                        val fullMin = latestFullDomain.first
                        val fullMax = latestFullDomain.second
                        val totalSpan = max(0.1, fullMax - fullMin)
                        val isZoomedIn = latestChartMode == ChartMode.REVIEW && currentSpan < totalSpan - 1e-3

                        if (!isZoomedIn && latestSamples.isNotEmpty()) {
                            val frac = ((down.position.x - padLeft) / plotWidth).coerceIn(0f, 1f)
                            val t = currentMin + frac * currentSpan
                            scrubTimeS = t
                            val nearest = findNearestSampleIndex(latestSamples, t)
                            if (nearest != prevScrubIdx) {
                                prevScrubIdx = nearest
                            }
                        }

                        var workingMin = currentMin
                        var workingMax = currentMax

                        while (true) {
                            val event = awaitPointerEvent(PointerEventPass.Main)
                            val pressedCount = event.changes.count { it.pressed }
                            if (pressedCount == 0) break

                            if (pressedCount >= 2 && latestChartMode == ChartMode.REVIEW) {
                                isGesturing = true
                                isZooming = true
                                isPanning = false
                                scrubTimeS = null

                                val zoom = event.calculateZoom()
                                val pan = event.calculatePan()
                                val centroid = event.calculateCentroid(useCurrent = true)

                                if (zoom != 1f || pan.x != 0f) {
                                    val span = max(0.05, workingMax - workingMin)
                                    val centroidFrac = ((centroid.x - padLeft) / plotWidth).coerceIn(0f, 1f)
                                    val anchorT = workingMin + centroidFrac * span

                                    val newSpan = (span / zoom.toDouble()).coerceIn(0.05, totalSpan)
                                    var newMin = anchorT - centroidFrac * newSpan
                                    var newMax = newMin + newSpan

                                    val dtPan = -(pan.x / plotWidth) * newSpan
                                    newMin += dtPan
                                    newMax += dtPan

                                    if (newMin < fullMin) {
                                        val overshoot = fullMin - newMin
                                        val damped = SpringPhysics.rubberband(overshoot, totalSpan)
                                        newMin = fullMin - damped
                                        newMax = newMin + newSpan
                                    } else if (newMax > fullMax) {
                                        val overshoot = newMax - fullMax
                                        val damped = SpringPhysics.rubberband(overshoot, totalSpan)
                                        newMax = fullMax + damped
                                        newMin = newMax - newSpan
                                    }

                                    workingMin = newMin
                                    workingMax = newMax
                                    animMinS = newMin
                                    animMaxS = newMax
                                    springMin = SpringState(newMin, 0.0)
                                    springMax = SpringState(newMax, 0.0)
                                }
                                event.changes.forEach { if (it.positionChanged()) it.consume() }
                            } else if (pressedCount == 1) {
                                val change = event.changes.first()
                                velocityTracker.addPosition(change.uptimeMillis, change.position)

                                if (isZoomedIn && !isZooming) {
                                    isGesturing = true
                                    isPanning = true
                                    scrubTimeS = null
                                    val dx = change.position.x - change.previousPosition.x
                                    val span = max(0.05, workingMax - workingMin)
                                    val dtPan = -(dx / plotWidth) * span
                                    var newMin = workingMin + dtPan
                                    var newMax = workingMax + dtPan

                                    if (newMin < fullMin) {
                                        val overshoot = fullMin - newMin
                                        val damped = SpringPhysics.rubberband(overshoot, totalSpan)
                                        newMin = fullMin - damped
                                        newMax = newMin + span
                                    } else if (newMax > fullMax) {
                                        val overshoot = newMax - fullMax
                                        val damped = SpringPhysics.rubberband(overshoot, totalSpan)
                                        newMax = fullMax + damped
                                        newMin = newMax - span
                                    }

                                    workingMin = newMin
                                    workingMax = newMax
                                    animMinS = newMin
                                    animMaxS = newMax
                                    springMin = SpringState(newMin, 0.0)
                                    springMax = SpringState(newMax, 0.0)
                                    if (change.positionChanged()) change.consume()
                                } else if (!isZooming && latestSamples.isNotEmpty()) {
                                    val frac = ((change.position.x - padLeft) / plotWidth).coerceIn(0f, 1f)
                                    val t = workingMin + frac * max(0.05, workingMax - workingMin)
                                    scrubTimeS = t
                                    val nearest = findNearestSampleIndex(latestSamples, t)
                                    if (nearest != prevScrubIdx && prevScrubIdx != -1) {
                                        // Subtle haptic tick when stepping between samples
                                        if (abs(nearest - prevScrubIdx) >= 3) {
                                            haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                                        }
                                    }
                                    prevScrubIdx = nearest
                                    if (change.positionChanged()) change.consume()
                                }
                            }
                        }

                        if (isGesturing && latestChartMode == ChartMode.REVIEW) {
                            isGesturing = false
                            val span = max(0.05, workingMax - workingMin).coerceAtMost(totalSpan)
                            val velPxPerSec = velocityTracker.calculateVelocity().x
                            val velTimePerSec = -(velPxPerSec / plotWidth) * span
                            val projectedDelta = if (isPanning) {
                                SpringPhysics.projectMomentum(velTimePerSec)
                            } else {
                                0.0
                            }

                            var finalMin = (workingMin + projectedDelta).coerceIn(fullMin, max(fullMin, fullMax - span))
                            val finalMax = (finalMin + span).coerceAtMost(fullMax)
                            finalMin = (finalMax - span).coerceAtLeast(fullMin)

                            springMin = SpringState(workingMin, velTimePerSec)
                            springMax = SpringState(workingMax, velTimePerSec)

                            if (span >= totalSpan - 1e-3) {
                                onDomainChange(null)
                            } else {
                                onDomainChange(finalMin to finalMax)
                            }
                        }
                    }
                },
        ) {
            val padLeft = paddingLeftPx.toPx()
            val padRight = paddingRightPx.toPx()
            val padTop = paddingTopPx.toPx()
            val padBottom = paddingBottomPx.toPx()

            val plotLeft = padLeft
            val plotTop = padTop
            val plotRight = (size.width - padRight).coerceAtLeast(plotLeft + 1f)
            val plotBottom = (size.height - padBottom).coerceAtLeast(plotTop + 1f)
            val plotWidth = plotRight - plotLeft
            val plotHeight = plotBottom - plotTop

            val xMinS = animMinS
            val xMaxS = max(animMaxS, xMinS + 0.05)

            // Filter visible samples for Y-range calculation
            val visiblePrimary = samples.filter { it.elapsedS in (xMinS - 0.5)..(xMaxS + 0.5) }
            val visibleComp = if (comparisonDoc != null) {
                comparisonDoc.samples.filter { it.elapsedS in (xMinS - 0.5)..(xMaxS + 0.5) }
            } else {
                emptyList()
            }

            val allVisibleThrustG = buildList {
                visiblePrimary.forEach { add(it.thrustG) }
                visibleComp.forEach { add(it.thrustG) }
            }

            val rawMinY = min(0.0, allVisibleThrustG.minOrNull() ?: 0.0)
            val rawMaxY = max(100.0, (allVisibleThrustG.maxOrNull() ?: 100.0) * 1.08)

            val minDisplayY = UnitsAndStats.convertThrustFromGrams(rawMinY, thrustUnit)
            val maxDisplayY = UnitsAndStats.convertThrustFromGrams(rawMaxY, thrustUnit)

            val yTicksDisplay = UnitsAndStats.computeNiceTicks(minDisplayY, maxDisplayY, targetCount = 5)
            val yMinDisplay = min(minDisplayY, yTicksDisplay.firstOrNull() ?: minDisplayY)
            val yMaxDisplay = max(maxDisplayY, yTicksDisplay.lastOrNull() ?: maxDisplayY)
            val ySpanDisplay = max(1e-6, yMaxDisplay - yMinDisplay)

            val minDisplayX = UnitsAndStats.convertTime(xMinS, timeUnit)
            val maxDisplayX = UnitsAndStats.convertTime(xMaxS, timeUnit)
            val xTicksDisplay = UnitsAndStats.computeNiceTicks(minDisplayX, maxDisplayX, targetCount = 5)

            fun xToPx(elapsedS: Double): Float {
                val frac = ((elapsedS - xMinS) / (xMaxS - xMinS)).toFloat()
                return plotLeft + frac * plotWidth
            }

            fun yToPx(thrustG: Double): Float {
                val yDisp = UnitsAndStats.convertThrustFromGrams(thrustG, thrustUnit)
                val frac = ((yDisp - yMinDisplay) / ySpanDisplay).toFloat()
                return plotBottom - frac * plotHeight
            }

            // Gridlines & Y-axis labels
            val gridColor = semanticColors.gridLine
            val labelColor = colorScheme.onSurfaceVariant

            yTicksDisplay.forEach { tickDisp ->
                val frac = ((tickDisp - yMinDisplay) / ySpanDisplay).toFloat()
                val py = plotBottom - frac * plotHeight
                if (py in plotTop..plotBottom) {
                    drawLine(
                        color = gridColor,
                        start = Offset(plotLeft, py),
                        end = Offset(plotRight, py),
                        strokeWidth = 1.dp.toPx(),
                    )
                    val labelText = formatTickNumber(tickDisp, thrustUnit.decimals)
                    val measured = textMeasurer.measure(
                        text = labelText,
                        style = ThrustTelemetrySmallStyle.copy(color = labelColor),
                    )
                    drawText(
                        textLayoutResult = measured,
                        topLeft = Offset(
                            x = (plotLeft - measured.size.width - 6.dp.toPx()).coerceAtLeast(2f),
                            y = py - measured.size.height / 2f,
                        ),
                    )
                }
            }

            // X-axis gridlines & labels
            xTicksDisplay.forEach { tickDisp ->
                val tickS = if (timeUnit == TimeUnit.MILLISECONDS) tickDisp / 1000.0 else tickDisp
                val px = xToPx(tickS)
                if (px in plotLeft..plotRight) {
                    drawLine(
                        color = gridColor,
                        start = Offset(px, plotTop),
                        end = Offset(px, plotBottom),
                        strokeWidth = 1.dp.toPx(),
                    )
                    val labelText = "${formatTickNumber(tickDisp, timeUnit.decimals)}${timeUnit.symbol}"
                    val measured = textMeasurer.measure(
                        text = labelText,
                        style = ThrustTelemetrySmallStyle.copy(color = labelColor),
                    )
                    drawText(
                        textLayoutResult = measured,
                        topLeft = Offset(
                            x = (px - measured.size.width / 2f).coerceIn(plotLeft, plotRight - measured.size.width),
                            y = plotBottom + 6.dp.toPx(),
                        ),
                    )
                }
            }

            // Zero thrust baseline
            val zeroY = yToPx(0.0)
            if (zeroY in plotTop..plotBottom) {
                drawLine(
                    color = colorScheme.outline,
                    start = Offset(plotLeft, zeroY),
                    end = Offset(plotRight, zeroY),
                    strokeWidth = 1.dp.toPx(),
                )
            }

            // Dashed comparison trace
            if (visibleComp.size >= 2) {
                val compPath = Path()
                visibleComp.forEachIndexed { idx, sample ->
                    val px = xToPx(sample.elapsedS).coerceIn(plotLeft, plotRight)
                    val py = yToPx(sample.thrustG).coerceIn(plotTop, plotBottom)
                    if (idx == 0) compPath.moveTo(px, py) else compPath.lineTo(px, py)
                }
                drawPath(
                    path = compPath,
                    color = semanticColors.compareTrace,
                    style = Stroke(
                        width = 2.dp.toPx(),
                        cap = StrokeCap.Round,
                        join = StrokeJoin.Round,
                        pathEffect = PathEffect.dashPathEffect(floatArrayOf(14f, 10f), 0f),
                    ),
                )
            }

            // Primary curve + subtle single-hue area fill
            if (visiblePrimary.size >= 2) {
                val linePath = Path()
                val fillPath = Path()
                var firstX = plotLeft
                var lastX = plotLeft

                visiblePrimary.forEachIndexed { idx, sample ->
                    val px = xToPx(sample.elapsedS).coerceIn(plotLeft, plotRight)
                    val py = yToPx(sample.thrustG).coerceIn(plotTop, plotBottom)
                    if (idx == 0) {
                        firstX = px
                        linePath.moveTo(px, py)
                        fillPath.moveTo(px, plotBottom)
                        fillPath.lineTo(px, py)
                    } else {
                        linePath.lineTo(px, py)
                        fillPath.lineTo(px, py)
                    }
                    lastX = px
                }
                fillPath.lineTo(lastX, plotBottom)
                fillPath.lineTo(firstX, plotBottom)
                fillPath.close()

                drawPath(
                    path = fillPath,
                    brush = Brush.verticalGradient(
                        colors = listOf(
                            colorScheme.primary.copy(alpha = 0.18f),
                            colorScheme.primary.copy(alpha = 0.0f),
                        ),
                        startY = plotTop,
                        endY = plotBottom,
                    ),
                )

                drawPath(
                    path = linePath,
                    color = colorScheme.primary,
                    style = Stroke(
                        width = 2.5.dp.toPx(),
                        cap = StrokeCap.Round,
                        join = StrokeJoin.Round,
                    ),
                )
            }

            // Peak thrust marker dot & label
            if (peakSample != null && peakSample.elapsedS in xMinS..xMaxS) {
                val peakX = xToPx(peakSample.elapsedS)
                val peakY = yToPx(peakSample.thrustG).coerceIn(plotTop, plotBottom)
                drawCircle(
                    color = colorScheme.surface,
                    radius = 6.dp.toPx(),
                    center = Offset(peakX, peakY),
                )
                drawCircle(
                    color = colorScheme.primary,
                    radius = 4.dp.toPx(),
                    center = Offset(peakX, peakY),
                )
                val peakLabel = "Peak ${UnitsAndStats.formatThrust(peakSample.thrustG, thrustUnit, includeUnit = true)}"
                val measuredPeak = textMeasurer.measure(
                    text = peakLabel,
                    style = ThrustTelemetrySmallStyle.copy(color = colorScheme.primary),
                )
                val labelX = (peakX + 8.dp.toPx()).let { candidate ->
                    if (candidate + measuredPeak.size.width > plotRight) {
                        peakX - measuredPeak.size.width - 8.dp.toPx()
                    } else {
                        candidate
                    }
                }.coerceIn(plotLeft, plotRight - measuredPeak.size.width)
                val labelY = (peakY - measuredPeak.size.height - 4.dp.toPx()).coerceAtLeast(plotTop)
                drawText(
                    textLayoutResult = measuredPeak,
                    topLeft = Offset(labelX, labelY),
                )
            }

            // Vernier scrub reticle
            if (scrubSample != null && scrubSample.elapsedS in xMinS..xMaxS) {
                val sx = xToPx(scrubSample.elapsedS)
                val sy = yToPx(scrubSample.thrustG).coerceIn(plotTop, plotBottom)
                drawLine(
                    color = colorScheme.onSurface.copy(alpha = 0.55f),
                    start = Offset(sx, plotTop),
                    end = Offset(sx, plotBottom),
                    strokeWidth = 1.5.dp.toPx(),
                )
                drawLine(
                    color = colorScheme.onSurface.copy(alpha = 0.25f),
                    start = Offset(plotLeft, sy),
                    end = Offset(plotRight, sy),
                    strokeWidth = 1.dp.toPx(),
                )
                drawCircle(
                    color = colorScheme.onSurface,
                    radius = 5.5.dp.toPx(),
                    center = Offset(sx, sy),
                )
                drawCircle(
                    color = colorScheme.primary,
                    radius = 3.5.dp.toPx(),
                    center = Offset(sx, sy),
                )
            }
        }

        // Floating Vernier Readout Badge
        if (scrubSample != null) {
            Surface(
                modifier = Modifier
                    .align(Alignment.TopEnd)
                    .padding(top = 8.dp, end = 12.dp),
                shape = RoundedCornerShape(10.dp),
                color = colorScheme.surfaceContainerHigh,
                tonalElevation = 2.dp,
            ) {
                Column(
                    modifier = Modifier.padding(horizontal = 10.dp, vertical = 6.dp),
                ) {
                    Text(
                        text = UnitsAndStats.formatThrust(scrubSample.thrustG, thrustUnit, includeUnit = true),
                        style = ThrustTelemetryStyle,
                        color = colorScheme.primary,
                    )
                    Text(
                        text = "t = ${UnitsAndStats.formatTime(scrubSample.elapsedS, timeUnit, includeUnit = true)}",
                        style = ThrustTelemetrySmallStyle,
                        color = colorScheme.onSurfaceVariant,
                    )
                    if (comparisonDoc != null && comparisonScrubSample != null) {
                        val deltaG = scrubSample.thrustG - comparisonScrubSample.thrustG
                        val sign = if (deltaG >= 0.0) "+" else "-"
                        val compName = comparisonDoc.run.name.ifBlank { comparisonDoc.fileName ?: "Comparison" }
                        Text(
                            text = "vs $compName: $sign${UnitsAndStats.formatThrust(abs(deltaG), thrustUnit, includeUnit = true)}",
                            style = ThrustTelemetrySmallStyle,
                            color = colorScheme.onSurface,
                        )
                    }
                }
            }
        }
    }
}

private fun findNearestSample(samples: List<ThrustSample>, targetS: Double): ThrustSample? {
    val idx = findNearestSampleIndex(samples, targetS)
    return if (idx in samples.indices) samples[idx] else null
}

private fun findNearestSampleIndex(samples: List<ThrustSample>, targetS: Double): Int {
    if (samples.isEmpty()) return -1
    var lo = 0
    var hi = samples.lastIndex
    while (lo < hi) {
        val mid = (lo + hi) ushr 1
        if (samples[mid].elapsedS < targetS) {
            lo = mid + 1
        } else {
            hi = mid
        }
    }
    if (lo > 0 && abs(samples[lo - 1].elapsedS - targetS) < abs(samples[lo].elapsedS - targetS)) {
        return lo - 1
    }
    return lo
}

private fun formatTickNumber(value: Double, maxDecimals: Int): String {
    val absVal = abs(value)
    return when {
        absVal < 1e-9 -> "0"
        maxDecimals == 0 || abs(value - value.toLong().toDouble()) < 1e-6 -> String.format(Locale.US, "%.0f", value)
        else -> String.format(Locale.US, "%.${min(maxDecimals, 2)}f", value)
    }
}
