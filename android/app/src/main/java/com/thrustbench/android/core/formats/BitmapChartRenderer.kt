package com.thrustbench.android.core.formats

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.DashPathEffect
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.graphics.Typeface
import com.thrustbench.android.core.model.LoadedGraphDocument
import com.thrustbench.android.core.model.ThrustUnit
import com.thrustbench.android.core.model.TimeUnit
import com.thrustbench.android.core.physics.Downsample
import com.thrustbench.android.core.physics.UnitsAndStats
import java.io.ByteArrayOutputStream
import java.util.Locale
import kotlin.math.max
import kotlin.math.min

object BitmapChartRenderer {
    private const val WIDTH = 2400
    private const val HEIGHT = 1440

    fun renderPngBytes(
        doc: LoadedGraphDocument,
        timeUnit: TimeUnit,
        thrustUnit: ThrustUnit,
        comparisonDoc: LoadedGraphDocument? = null,
        isDark: Boolean = false,
        domainS: Pair<Double, Double>? = null,
    ): ByteArray {
        val bitmap = Bitmap.createBitmap(WIDTH, HEIGHT, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bitmap)

        val bgColor = if (isDark) Color.parseColor("#141415") else Color.parseColor("#FAFAFA")
        val cardColor = if (isDark) Color.parseColor("#19191B") else Color.parseColor("#FFFFFF")
        val textColor = if (isDark) Color.parseColor("#EDEDED") else Color.parseColor("#171717")
        val secondaryColor = if (isDark) Color.parseColor("#A1A1A6") else Color.parseColor("#525252")
        val mutedColor = if (isDark) Color.parseColor("#8C8C94") else Color.parseColor("#6B6B70")
        val gridColor = if (isDark) Color.argb(23, 237, 237, 237) else Color.argb(20, 23, 23, 23)
        val axisColor = if (isDark) Color.argb(56, 237, 237, 237) else Color.argb(56, 23, 23, 23)
        val accentColor = if (isDark) Color.parseColor("#F26B3A") else Color.parseColor("#C84317")
        val accentFillColor = if (isDark) Color.argb(31, 242, 107, 58) else Color.argb(26, 200, 67, 23)
        val compareColor = if (isDark) Color.parseColor("#9898A0") else Color.parseColor("#6B6B70")

        val padLeft = 184f
        val padTop = 192f
        val padRight = 88f
        val padBottom = 176f
        val plotW = WIDTH - padLeft - padRight
        val plotH = HEIGHT - padTop - padBottom

        // Background & card
        canvas.drawColor(bgColor)
        val cardRect = RectF(40f, 40f, WIDTH - 40f, HEIGHT - 40f)
        val cardPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = cardColor
            style = Paint.Style.FILL
        }
        canvas.drawRoundRect(cardRect, 24f, 24f, cardPaint)
        val cardBorderPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = gridColor
            style = Paint.Style.STROKE
            strokeWidth = 2f
        }
        canvas.drawRoundRect(cardRect, 24f, 24f, cardBorderPaint)

        // Header
        val titlePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = textColor
            textSize = 40f
            typeface = Typeface.create(Typeface.SANS_SERIF, Typeface.BOLD)
        }
        canvas.drawText(doc.run.name, padLeft, 104f, titlePaint)

        val subtitleParts = listOf(doc.run.motorName, doc.run.propName, doc.run.batteryInfo)
            .filter { it.isNotBlank() }
        val subtitleText = subtitleParts.joinToString(" · ").ifEmpty { "Thrust Test Bench Run" }
        val subtitlePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = secondaryColor
            textSize = 26f
            typeface = Typeface.create(Typeface.SANS_SERIF, Typeface.NORMAL)
        }
        canvas.drawText(subtitleText, padLeft, 148f, subtitlePaint)

        // Series preparation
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

        fun mapX(s: Double): Float {
            val t = UnitsAndStats.convertTime(s, timeUnit)
            return (padLeft + ((t - xMinUnit) / max(1e-9, xMaxUnit - xMinUnit)) * plotW).toFloat()
        }

        fun mapY(g: Double): Float {
            val v = UnitsAndStats.convertThrustFromGrams(g, thrustUnit)
            return (padTop + plotH - ((v - yMin) / max(1e-9, yMax - yMin)) * plotH).toFloat()
        }

        val gridPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = gridColor
            strokeWidth = 2f
            style = Paint.Style.STROKE
        }
        val tickPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = mutedColor
            textSize = 24f
            typeface = Typeface.MONOSPACE
        }

        // Horizontal grid + Y labels
        tickPaint.textAlign = Paint.Align.RIGHT
        for (tick in yTicks) {
            val y = (padTop + plotH - ((tick - yMin) / max(1e-9, yMax - yMin)) * plotH).toFloat()
            canvas.drawLine(padLeft, y, WIDTH - padRight, y, gridPaint)
            val label = String.format(Locale.US, "%.${thrustUnit.decimals}f", tick)
            canvas.drawText(label, padLeft - 24f, y + 8f, tickPaint)
        }

        // Vertical grid + X labels
        tickPaint.textAlign = Paint.Align.CENTER
        for (tick in xTicks) {
            val x = (padLeft + ((tick - xMinUnit) / max(1e-9, xMaxUnit - xMinUnit)) * plotW).toFloat()
            canvas.drawLine(x, padTop, x, padTop + plotH, gridPaint)
            val label = String.format(Locale.US, "%.${timeUnit.decimals}f", tick)
            canvas.drawText(label, x, padTop + plotH + 44f, tickPaint)
        }

        // Plot frame
        val axisPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = axisColor
            strokeWidth = 2f
            style = Paint.Style.STROKE
        }
        canvas.drawRect(padLeft, padTop, padLeft + plotW, padTop + plotH, axisPaint)

        // Clip curves to plot area
        canvas.save()
        canvas.clipRect(padLeft, padTop, padLeft + plotW, padTop + plotH)

        // Area fill under primary curve
        if (visiblePrimary.size > 1) {
            val baselineY = mapY(0.0)
            val areaPath = Path().apply {
                moveTo(mapX(visiblePrimary.first().elapsedS), baselineY)
                for (s in visiblePrimary) {
                    lineTo(mapX(s.elapsedS), mapY(s.thrustG))
                }
                lineTo(mapX(visiblePrimary.last().elapsedS), baselineY)
                close()
            }
            val areaPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                color = accentFillColor
                style = Paint.Style.FILL
            }
            canvas.drawPath(areaPath, areaPaint)
        }

        // Dashed comparison trace
        if (visibleComp.size > 1) {
            val compPath = Path().apply {
                moveTo(mapX(visibleComp.first().elapsedS), mapY(visibleComp.first().thrustG))
                for (i in 1 until visibleComp.size) {
                    lineTo(mapX(visibleComp[i].elapsedS), mapY(visibleComp[i].thrustG))
                }
            }
            val compPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                color = compareColor
                style = Paint.Style.STROKE
                strokeWidth = 4f
                pathEffect = DashPathEffect(floatArrayOf(12f, 8f), 0f)
            }
            canvas.drawPath(compPath, compPaint)
        }

        // Primary curve
        if (visiblePrimary.size > 1) {
            val linePath = Path().apply {
                moveTo(mapX(visiblePrimary.first().elapsedS), mapY(visiblePrimary.first().thrustG))
                for (i in 1 until visiblePrimary.size) {
                    lineTo(mapX(visiblePrimary[i].elapsedS), mapY(visiblePrimary[i].thrustG))
                }
            }
            val linePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                color = accentColor
                style = Paint.Style.STROKE
                strokeWidth = 5f
                strokeJoin = Paint.Join.ROUND
                strokeCap = Paint.Cap.ROUND
            }
            canvas.drawPath(linePath, linePaint)
        }
        canvas.restore()

        // Peak marker
        val stats = UnitsAndStats.computeRunStats(doc.samples)
        if (visiblePrimary.isNotEmpty()) {
            val peakX = mapX(stats.peakElapsedS)
            val peakY = mapY(stats.peakThrustG)
            val dotFill = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                color = accentColor
                style = Paint.Style.FILL
            }
            val dotStroke = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                color = cardColor
                style = Paint.Style.STROKE
                strokeWidth = 4f
            }
            canvas.drawCircle(peakX, peakY, 9f, dotFill)
            canvas.drawCircle(peakX, peakY, 9f, dotStroke)

            val peakLabelPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                color = textColor
                textSize = 24f
                typeface = Typeface.create(Typeface.MONOSPACE, Typeface.BOLD)
            }
            val labelX = min(WIDTH - padRight - 16f, peakX + 20f)
            val labelY = max(padTop + 32f, peakY - 16f)
            canvas.drawText(
                "Peak ${UnitsAndStats.formatThrust(stats.peakThrustG, thrustUnit)}",
                labelX,
                labelY,
                peakLabelPaint,
            )
        }

        // Axis titles
        val axisLabelPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = secondaryColor
            textSize = 26f
            textAlign = Paint.Align.CENTER
            typeface = Typeface.create(Typeface.SANS_SERIF, Typeface.NORMAL)
        }
        canvas.drawText(
            "Time since start (${timeUnit.symbol})",
            padLeft + plotW / 2f,
            padTop + plotH + 92f,
            axisLabelPaint,
        )

        canvas.save()
        val yAxisCenterY = padTop + plotH / 2f
        canvas.rotate(-90f, 56f, yAxisCenterY)
        canvas.drawText("Thrust (${thrustUnit.symbol})", 56f, yAxisCenterY, axisLabelPaint)
        canvas.restore()

        // Summary footer
        val footerPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = mutedColor
            textSize = 24f
            typeface = Typeface.MONOSPACE
        }
        val summaryText =
            "Peak ${UnitsAndStats.formatThrust(stats.peakThrustG, thrustUnit)} at ${UnitsAndStats.formatTime(stats.peakElapsedS, timeUnit)}  |  Mean ${UnitsAndStats.formatThrust(stats.avgThrustG, thrustUnit)}  |  Impulse ${UnitsAndStats.formatImpulse(stats.totalImpulseNs, thrustUnit)}  |  Duration ${UnitsAndStats.formatTime(stats.durationS, timeUnit)}  |  G0 = ${UnitsAndStats.G0} m/s²"
        canvas.drawText(summaryText, padLeft, HEIGHT - 68f, footerPaint)

        return ByteArrayOutputStream().use { out ->
            bitmap.compress(Bitmap.CompressFormat.PNG, 100, out)
            bitmap.recycle()
            out.toByteArray()
        }
    }
}
