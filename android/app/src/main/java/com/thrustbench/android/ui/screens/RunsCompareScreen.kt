package com.thrustbench.android.ui.screens

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.automirrored.outlined.CompareArrows
import androidx.compose.material.icons.outlined.DeleteOutline
import androidx.compose.material.icons.outlined.FileOpen
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.thrustbench.android.core.model.ChartMode
import com.thrustbench.android.core.model.DocumentOrigin
import com.thrustbench.android.core.model.LoadedGraphDocument
import com.thrustbench.android.core.model.RunMetadata
import com.thrustbench.android.core.model.ThrustUnit
import com.thrustbench.android.core.model.TimeUnit
import com.thrustbench.android.core.physics.UnitsAndStats
import com.thrustbench.android.repository.BenchUiState
import com.thrustbench.android.ui.theme.ThrustTelemetrySmallStyle
import com.thrustbench.android.ui.theme.ThrustTelemetryStyle
import kotlin.math.abs

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun RunsCompareScreen(
    uiState: BenchUiState,
    onSelectRun: (Long) -> Unit,
    onDeleteRun: (Long) -> Unit,
    onToggleCompareRun: (Long) -> Unit,
    onSelectFile: (String) -> Unit,
    onCloseFile: (String) -> Unit,
    onToggleCompareFile: (String) -> Unit,
    onOpenFilePicker: () -> Unit,
    modifier: Modifier = Modifier,
) {
    var pendingDeleteRun by remember { mutableStateOf<RunMetadata?>(null) }

    val compDoc = uiState.comparisonDocument
    val compStats = remember(compDoc) {
        compDoc?.let { UnitsAndStats.computeRunStats(it.samples) }
    }

    LazyColumn(
        modifier = modifier
            .fillMaxSize()
            .padding(horizontal = 16.dp, vertical = 12.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        // Header + Import File action
        item(key = "header") {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    text = "Runs & Compare",
                    style = MaterialTheme.typography.titleLarge,
                    color = MaterialTheme.colorScheme.onSurface,
                )
                FilledTonalButton(
                    onClick = onOpenFilePicker,
                    enabled = !uiState.busy,
                    modifier = Modifier.defaultMinSize(minWidth = 48.dp, minHeight = 48.dp),
                ) {
                    Icon(
                        imageVector = Icons.Outlined.FileOpen,
                        contentDescription = null,
                        modifier = Modifier.size(18.dp),
                    )
                    Spacer(modifier = Modifier.width(6.dp))
                    Text("Import file")
                }
            }
        }

        // Side-by-side Δ comparison summary card when comparing
        if (compDoc != null && compStats != null) {
            item(key = "comparison_summary") {
                val primaryName = uiState.activeDocument?.run?.name
                    ?.ifBlank { uiState.activeDocument?.fileName ?: "Active graph" }
                    ?: "Live stream"
                val compName = compDoc.run.name.ifBlank { compDoc.fileName ?: "Comparison" }
                val primaryStats = uiState.stats

                val deltaPeakG = primaryStats.peakThrustG - compStats.peakThrustG
                val deltaMeanG = primaryStats.avgThrustG - compStats.avgThrustG
                val deltaImpulseNs = primaryStats.totalImpulseNs - compStats.totalImpulseNs

                Surface(
                    modifier = Modifier.fillMaxWidth(),
                    shape = RoundedCornerShape(14.dp),
                    color = MaterialTheme.colorScheme.secondaryContainer,
                    tonalElevation = 2.dp,
                ) {
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(14.dp),
                        verticalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.SpaceBetween,
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Text(
                                text = "Comparison active",
                                style = MaterialTheme.typography.titleSmall,
                                color = MaterialTheme.colorScheme.onSecondaryContainer,
                            )
                            Text(
                                text = "$primaryName vs $compName",
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSecondaryContainer,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }

                        HorizontalDivider(
                            color = MaterialTheme.colorScheme.onSecondaryContainer.copy(alpha = 0.16f),
                        )

                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.SpaceBetween,
                        ) {
                            ComparisonDeltaColumn(
                                label = "Δ Peak",
                                deltaValue = formatSignedThrust(deltaPeakG, uiState.thrustUnit),
                                baseValue = UnitsAndStats.formatThrust(compStats.peakThrustG, uiState.thrustUnit),
                            )
                            ComparisonDeltaColumn(
                                label = "Δ Mean",
                                deltaValue = formatSignedThrust(deltaMeanG, uiState.thrustUnit),
                                baseValue = UnitsAndStats.formatThrust(compStats.avgThrustG, uiState.thrustUnit),
                            )
                            ComparisonDeltaColumn(
                                label = "Δ Impulse",
                                deltaValue = formatSignedImpulse(deltaImpulseNs, uiState.thrustUnit),
                                baseValue = UnitsAndStats.formatImpulse(compStats.totalImpulseNs, uiState.thrustUnit),
                            )
                        }
                    }
                }
            }
        }

        // Opened External Files
        if (uiState.openedFiles.isNotEmpty()) {
            item(key = "files_heading") {
                Text(
                    text = "Opened files",
                    style = MaterialTheme.typography.titleMedium,
                    color = MaterialTheme.colorScheme.onSurface,
                    modifier = Modifier.padding(top = 4.dp),
                )
            }

            items(uiState.openedFiles, key = { "file_${it.sourceId}" }) { doc ->
                val isViewing = uiState.chartMode == ChartMode.REVIEW &&
                    uiState.activeDocument?.sourceId == doc.sourceId
                val isComparing = uiState.compareSourceId == doc.sourceId ||
                    uiState.comparisonDocument?.sourceId == doc.sourceId

                OpenedFileRow(
                    doc = doc,
                    thrustUnit = uiState.thrustUnit,
                    timeUnit = uiState.timeUnit,
                    isViewing = isViewing,
                    isComparing = isComparing,
                    onView = { onSelectFile(doc.sourceId) },
                    onToggleCompare = { onToggleCompareFile(doc.sourceId) },
                    onClose = { onCloseFile(doc.sourceId) },
                )
            }
        }

        // Saved Runs
        item(key = "runs_heading") {
            Text(
                text = "Saved runs",
                style = MaterialTheme.typography.titleMedium,
                color = MaterialTheme.colorScheme.onSurface,
                modifier = Modifier.padding(top = 4.dp),
            )
        }

        if (uiState.runs.isEmpty()) {
            item(key = "runs_empty") {
                Surface(
                    modifier = Modifier.fillMaxWidth(),
                    shape = RoundedCornerShape(12.dp),
                    color = MaterialTheme.colorScheme.surfaceContainerLow,
                ) {
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(20.dp),
                        verticalArrangement = Arrangement.spacedBy(4.dp),
                    ) {
                        Text(
                            text = "No saved runs",
                            style = MaterialTheme.typography.titleSmall,
                            color = MaterialTheme.colorScheme.onSurface,
                        )
                        Text(
                            text = "Record a thrust test on the Bench tab or import a CSV, JSON, or RASP .eng file.",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                }
            }
        } else {
            items(uiState.runs, key = { "run_${it.id ?: it.name}" }) { run ->
                val runId = run.id
                val isViewing = runId != null &&
                    uiState.chartMode == ChartMode.REVIEW &&
                    uiState.activeDocument?.origin == DocumentOrigin.DATABASE &&
                    uiState.activeDocument.run.id == runId
                val isComparing = runId != null &&
                    uiState.comparisonDocument?.origin == DocumentOrigin.DATABASE &&
                    uiState.comparisonDocument.run.id == runId

                SavedRunRow(
                    run = run,
                    thrustUnit = uiState.thrustUnit,
                    timeUnit = uiState.timeUnit,
                    isViewing = isViewing,
                    isComparing = isComparing,
                    onView = { if (runId != null) onSelectRun(runId) },
                    onToggleCompare = { if (runId != null) onToggleCompareRun(runId) },
                    onRequestDelete = { pendingDeleteRun = run },
                )
            }
        }
    }

    pendingDeleteRun?.let { runToDelete ->
        AlertDialog(
            onDismissRequest = { pendingDeleteRun = null },
            title = { Text("Delete run?") },
            text = {
                Text("Remove \"${runToDelete.name}\" and its recorded samples? This cannot be undone.")
            },
            confirmButton = {
                TextButton(
                    onClick = {
                        runToDelete.id?.let(onDeleteRun)
                        pendingDeleteRun = null
                    },
                ) {
                    Text("Delete", color = MaterialTheme.colorScheme.error)
                }
            },
            dismissButton = {
                TextButton(onClick = { pendingDeleteRun = null }) {
                    Text("Cancel")
                }
            },
        )
    }
}

@Composable
private fun ComparisonDeltaColumn(
    label: String,
    deltaValue: String,
    baseValue: String,
) {
    Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
        Text(
            text = label,
            style = MaterialTheme.typography.labelSmall,
            color = MaterialTheme.colorScheme.onSecondaryContainer.copy(alpha = 0.78f),
        )
        Text(
            text = deltaValue,
            style = ThrustTelemetryStyle,
            color = MaterialTheme.colorScheme.onSecondaryContainer,
        )
        Text(
            text = "ref $baseValue",
            style = ThrustTelemetrySmallStyle,
            color = MaterialTheme.colorScheme.onSecondaryContainer.copy(alpha = 0.78f),
        )
    }
}

@Composable
private fun SavedRunRow(
    run: RunMetadata,
    thrustUnit: ThrustUnit,
    timeUnit: TimeUnit,
    isViewing: Boolean,
    isComparing: Boolean,
    onView: () -> Unit,
    onToggleCompare: () -> Unit,
    onRequestDelete: () -> Unit,
) {
    Surface(
        modifier = Modifier
            .fillMaxWidth()
            .clickable(onClick = onView),
        shape = RoundedCornerShape(12.dp),
        color = if (isViewing) {
            MaterialTheme.colorScheme.primaryContainer.copy(alpha = 0.45f)
        } else {
            MaterialTheme.colorScheme.surfaceContainerLow
        },
        tonalElevation = if (isViewing) 2.dp else 1.dp,
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(12.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Column(
                    modifier = Modifier.weight(1f),
                    verticalArrangement = Arrangement.spacedBy(2.dp),
                ) {
                    Text(
                        text = run.name.ifBlank { "Untitled run" },
                        style = MaterialTheme.typography.titleSmall,
                        color = MaterialTheme.colorScheme.onSurface,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                    val hw = listOf(run.motorName, run.propName, run.batteryInfo)
                        .filter { it.isNotBlank() }
                        .joinToString(" · ")
                    if (hw.isNotBlank()) {
                        Text(
                            text = hw,
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                }

                IconButton(
                    onClick = onRequestDelete,
                    modifier = Modifier.defaultMinSize(minWidth = 48.dp, minHeight = 48.dp),
                ) {
                    Icon(
                        imageVector = Icons.Outlined.DeleteOutline,
                        contentDescription = "Delete run",
                        tint = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }

            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    text = "Peak ${UnitsAndStats.formatThrust(run.peakThrustG, thrustUnit)} · " +
                        "${UnitsAndStats.formatImpulse(run.totalImpulseNs, thrustUnit)} · " +
                        UnitsAndStats.formatTime(run.durationS, timeUnit),
                    style = ThrustTelemetrySmallStyle,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.weight(1f),
                )

                FilterChip(
                    selected = isComparing,
                    onClick = onToggleCompare,
                    label = { Text(if (isComparing) "Comparing" else "Compare") },
                    leadingIcon = {
                        Icon(
                            imageVector = Icons.AutoMirrored.Outlined.CompareArrows,
                            contentDescription = null,
                            modifier = Modifier.size(16.dp),
                        )
                    },
                    modifier = Modifier.defaultMinSize(minWidth = 48.dp, minHeight = 48.dp),
                )
            }
        }
    }
}

@Composable
private fun OpenedFileRow(
    doc: LoadedGraphDocument,
    thrustUnit: ThrustUnit,
    timeUnit: TimeUnit,
    isViewing: Boolean,
    isComparing: Boolean,
    onView: () -> Unit,
    onToggleCompare: () -> Unit,
    onClose: () -> Unit,
) {
    Surface(
        modifier = Modifier
            .fillMaxWidth()
            .clickable(onClick = onView),
        shape = RoundedCornerShape(12.dp),
        color = if (isViewing) {
            MaterialTheme.colorScheme.primaryContainer.copy(alpha = 0.45f)
        } else {
            MaterialTheme.colorScheme.surfaceContainerLow
        },
        tonalElevation = if (isViewing) 2.dp else 1.dp,
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(12.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Column(
                    modifier = Modifier.weight(1f),
                    verticalArrangement = Arrangement.spacedBy(2.dp),
                ) {
                    Text(
                        text = doc.fileName ?: doc.run.name,
                        style = MaterialTheme.typography.titleSmall,
                        color = MaterialTheme.colorScheme.onSurface,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                    Text(
                        text = "${doc.format?.uppercase() ?: "FILE"} · ${doc.samples.size} samples",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }

                IconButton(
                    onClick = onClose,
                    modifier = Modifier.defaultMinSize(minWidth = 48.dp, minHeight = 48.dp),
                ) {
                    Icon(
                        imageVector = Icons.Outlined.Close,
                        contentDescription = "Close file",
                        tint = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }

            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    text = "Peak ${UnitsAndStats.formatThrust(doc.run.peakThrustG, thrustUnit)} · " +
                        UnitsAndStats.formatTime(doc.run.durationS, timeUnit),
                    style = ThrustTelemetrySmallStyle,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.weight(1f),
                )

                FilterChip(
                    selected = isComparing,
                    onClick = onToggleCompare,
                    label = { Text(if (isComparing) "Comparing" else "Compare") },
                    leadingIcon = {
                        Icon(
                            imageVector = Icons.AutoMirrored.Outlined.CompareArrows,
                            contentDescription = null,
                            modifier = Modifier.size(16.dp),
                        )
                    },
                    modifier = Modifier.defaultMinSize(minWidth = 48.dp, minHeight = 48.dp),
                )
            }
        }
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
