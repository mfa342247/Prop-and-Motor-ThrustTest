package com.thrustbench.android.ui.components

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.thrustbench.android.core.model.ComputedRunStats
import com.thrustbench.android.core.model.ThrustSample
import com.thrustbench.android.core.model.ThrustUnit
import com.thrustbench.android.core.physics.UnitsAndStats
import com.thrustbench.android.ui.theme.ThrustTelemetryLargeStyle
import com.thrustbench.android.ui.theme.ThrustTelemetrySmallStyle
import com.thrustbench.android.ui.theme.ThrustTelemetryStyle
import java.util.Locale
import kotlin.math.abs

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun TelemetryStrip(
    stats: ComputedRunStats,
    currentSample: ThrustSample?,
    scrubSample: ThrustSample?,
    thrustUnit: ThrustUnit,
    comparisonStats: ComputedRunStats?,
    comparisonTitle: String?,
    modifier: Modifier = Modifier,
) {
    val activeSample = scrubSample ?: currentSample
    val primaryLabel = if (scrubSample != null) "Cursor" else "Current"
    val primaryValue = if (activeSample != null) {
        UnitsAndStats.formatThrust(activeSample.thrustG, thrustUnit, includeUnit = true)
    } else {
        "— ${thrustUnit.symbol}"
    }

    val rateOrRippleLabel: String
    val rateOrRippleValue: String
    if (scrubSample == null && currentSample?.rateHz != null) {
        rateOrRippleLabel = "Rate"
        rateOrRippleValue = String.format(Locale.US, "%.1f Hz", currentSample.rateHz)
    } else {
        rateOrRippleLabel = "Ripple"
        rateOrRippleValue = "±${UnitsAndStats.formatThrust(stats.stabilityRippleG, thrustUnit, includeUnit = true)}"
    }

    Surface(
        modifier = modifier.fillMaxWidth(),
        shape = RoundedCornerShape(12.dp),
        color = MaterialTheme.colorScheme.surfaceContainerLow,
        tonalElevation = 1.dp,
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 12.dp, vertical = 10.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            FlowRow(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(16.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                MetricCell(
                    label = primaryLabel,
                    value = primaryValue,
                    emphasized = true,
                )
                MetricCell(
                    label = "Peak",
                    value = UnitsAndStats.formatThrust(stats.peakThrustG, thrustUnit, includeUnit = true),
                )
                MetricCell(
                    label = "Mean",
                    value = UnitsAndStats.formatThrust(stats.avgThrustG, thrustUnit, includeUnit = true),
                )
                MetricCell(
                    label = "Impulse",
                    value = UnitsAndStats.formatImpulse(stats.totalImpulseNs, thrustUnit),
                )
                MetricCell(
                    label = rateOrRippleLabel,
                    value = rateOrRippleValue,
                )
            }

            if (comparisonStats != null) {
                HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
                val deltaPeakG = stats.peakThrustG - comparisonStats.peakThrustG
                val deltaMeanG = stats.avgThrustG - comparisonStats.avgThrustG
                val deltaImpulseNs = stats.totalImpulseNs - comparisonStats.totalImpulseNs

                Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    if (!comparisonTitle.isNullOrBlank()) {
                        Text(
                            text = "vs $comparisonTitle",
                            style = MaterialTheme.typography.labelMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                    FlowRow(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(16.dp),
                        verticalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        DeltaCell(
                            label = "Δ Peak",
                            value = formatSignedThrust(deltaPeakG, thrustUnit),
                        )
                        DeltaCell(
                            label = "Δ Mean",
                            value = formatSignedThrust(deltaMeanG, thrustUnit),
                        )
                        DeltaCell(
                            label = "Δ Impulse",
                            value = formatSignedImpulse(deltaImpulseNs, thrustUnit),
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun MetricCell(
    label: String,
    value: String,
    emphasized: Boolean = false,
) {
    Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
        Text(
            text = label,
            style = MaterialTheme.typography.labelSmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        Text(
            text = value,
            style = if (emphasized) ThrustTelemetryLargeStyle else ThrustTelemetryStyle,
            color = if (emphasized) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurface,
            maxLines = 1,
        )
    }
}

@Composable
private fun DeltaCell(
    label: String,
    value: String,
) {
    Row(
        horizontalArrangement = Arrangement.spacedBy(6.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(
            text = label,
            style = MaterialTheme.typography.labelSmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        Text(
            text = value,
            style = ThrustTelemetrySmallStyle,
            color = MaterialTheme.colorScheme.onSurface,
            maxLines = 1,
        )
    }
}

private fun formatSignedThrust(deltaG: Double, unit: ThrustUnit): String {
    val sign = if (deltaG >= 0.0) "+" else "-"
    return sign + UnitsAndStats.formatThrust(abs(deltaG), unit, includeUnit = true)
}

private fun formatSignedImpulse(deltaNs: Double, unit: ThrustUnit): String {
    val sign = if (deltaNs >= 0.0) "+" else "-"
    return sign + UnitsAndStats.formatImpulse(abs(deltaNs), unit)
}
