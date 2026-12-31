package com.thrustbench.android.ui.screens

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Balance
import androidx.compose.material.icons.outlined.ExpandLess
import androidx.compose.material.icons.outlined.ExpandMore
import androidx.compose.material.icons.outlined.FiberManualRecord
import androidx.compose.material.icons.outlined.FileOpen
import androidx.compose.material.icons.outlined.IosShare
import androidx.compose.material.icons.outlined.Sensors
import androidx.compose.material.icons.outlined.Stop
import androidx.compose.material.icons.outlined.ZoomOutMap
import androidx.compose.material3.FilterChip
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.FloatingActionButton
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.thrustbench.android.core.model.ChartMode
import com.thrustbench.android.core.model.ThrustSample
import com.thrustbench.android.core.model.ThrustUnit
import com.thrustbench.android.core.model.TimeUnit
import com.thrustbench.android.core.physics.UnitsAndStats
import com.thrustbench.android.repository.BenchUiState
import com.thrustbench.android.ui.chart.ThrustCurveCanvas
import com.thrustbench.android.ui.components.TelemetryStrip
import com.thrustbench.android.ui.theme.LocalThrustSemanticColors

@Composable
fun BenchScreen(
    uiState: BenchUiState,
    onSetTimeUnit: (TimeUnit) -> Unit,
    onSetThrustUnit: (ThrustUnit) -> Unit,
    onSetLiveWindowSec: (Int) -> Unit,
    onSetDomainS: (Pair<Double, Double>?) -> Unit,
    onUpdateMetadata: (runName: String, motorName: String, propName: String, batteryInfo: String) -> Unit,
    onTare: () -> Unit,
    onToggleRecord: () -> Unit,
    onSelectLive: () -> Unit,
    onOpenExportSheet: () -> Unit,
    onOpenFilePicker: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val semanticColors = LocalThrustSemanticColors.current
    var scrubSample by remember { mutableStateOf<ThrustSample?>(null) }
    var metadataExpanded by rememberSaveable { mutableStateOf(false) }

    val comparisonStats = remember(uiState.comparisonDocument) {
        uiState.comparisonDocument?.let { UnitsAndStats.computeRunStats(it.samples) }
    }
    val comparisonTitle = uiState.comparisonDocument?.let { doc ->
        doc.run.name.ifBlank { doc.fileName ?: "Comparison" }
    }

    val activeDeviceConnected = uiState.devices.any { it.connected } ||
        uiState.simulatorStatus.running ||
        uiState.usbConnectedDeviceName != null ||
        uiState.directEspWsConnected ||
        uiState.hubStatus.connectedDeviceCount > 0 ||
        uiState.backendConnected

    Box(modifier = modifier.fillMaxSize()) {
        Column(
            modifier = Modifier
                .fillMaxSize()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 16.dp, vertical = 12.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            // Mode & active document status row
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                val modeLabel = when (uiState.chartMode) {
                    ChartMode.LIVE -> if (activeDeviceConnected) "Live telemetry" else "Standby"
                    ChartMode.RECORDING -> "Recording run"
                    ChartMode.REVIEW -> uiState.activeDocument?.run?.name
                        ?.ifBlank { uiState.activeDocument?.fileName ?: "Review" }
                        ?: "Review"
                }
                Row(
                    modifier = Modifier.weight(1f),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Surface(
                        shape = RoundedCornerShape(8.dp),
                        color = when (uiState.chartMode) {
                            ChartMode.RECORDING -> semanticColors.recordingRed.copy(alpha = 0.14f)
                            ChartMode.LIVE -> if (activeDeviceConnected) {
                                semanticColors.taredGreen.copy(alpha = 0.14f)
                            } else {
                                MaterialTheme.colorScheme.surfaceContainerHigh
                            }
                            ChartMode.REVIEW -> MaterialTheme.colorScheme.secondaryContainer
                        },
                    ) {
                        Text(
                            text = when (uiState.chartMode) {
                                ChartMode.LIVE -> if (activeDeviceConnected) "Live" else "Idle"
                                ChartMode.RECORDING -> "Recording"
                                ChartMode.REVIEW -> "Review"
                            },
                            style = MaterialTheme.typography.labelMedium,
                            color = when (uiState.chartMode) {
                                ChartMode.RECORDING -> semanticColors.recordingRed
                                ChartMode.LIVE -> if (activeDeviceConnected) {
                                    semanticColors.taredGreen
                                } else {
                                    MaterialTheme.colorScheme.onSurfaceVariant
                                }
                                ChartMode.REVIEW -> MaterialTheme.colorScheme.onSecondaryContainer
                            },
                            modifier = Modifier.padding(horizontal = 8.dp, vertical = 4.dp),
                        )
                    }
                    Text(
                        text = modeLabel,
                        style = MaterialTheme.typography.titleMedium,
                        color = MaterialTheme.colorScheme.onSurface,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }

                if (uiState.chartMode == ChartMode.REVIEW) {
                    TextButton(
                        onClick = onSelectLive,
                        modifier = Modifier.defaultMinSize(minWidth = 48.dp, minHeight = 48.dp),
                    ) {
                        Icon(
                            imageVector = Icons.Outlined.Sensors,
                            contentDescription = null,
                            modifier = Modifier.size(18.dp),
                        )
                        Spacer(modifier = Modifier.width(4.dp))
                        Text("Live")
                    }
                }
            }

            // Telemetry Strip
            TelemetryStrip(
                stats = uiState.stats,
                currentSample = uiState.currentSample,
                scrubSample = scrubSample,
                thrustUnit = uiState.thrustUnit,
                comparisonStats = comparisonStats,
                comparisonTitle = comparisonTitle,
            )

            // Main Thrust Curve Canvas Card
            Surface(
                modifier = Modifier
                    .fillMaxWidth()
                    .height(290.dp),
                shape = RoundedCornerShape(14.dp),
                color = MaterialTheme.colorScheme.surface,
                tonalElevation = 1.dp,
            ) {
                Box(modifier = Modifier.fillMaxSize()) {
                    if (uiState.displayedSamples.isEmpty()) {
                        Column(
                            modifier = Modifier
                                .align(Alignment.Center)
                                .padding(24.dp),
                            horizontalAlignment = Alignment.CenterHorizontally,
                            verticalArrangement = Arrangement.spacedBy(6.dp),
                        ) {
                            Text(
                                text = "No thrust samples yet",
                                style = MaterialTheme.typography.titleMedium,
                                color = MaterialTheme.colorScheme.onSurface,
                            )
                            Text(
                                text = "Connect a load-cell rig or start the simulator in Rig & Links.",
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                    } else {
                        ThrustCurveCanvas(
                            samples = uiState.displayedSamples,
                            comparisonDoc = uiState.comparisonDocument,
                            chartMode = uiState.chartMode,
                            timeUnit = uiState.timeUnit,
                            thrustUnit = uiState.thrustUnit,
                            domainS = uiState.domainS,
                            onDomainChange = onSetDomainS,
                            onScrubSampleChange = { scrubSample = it },
                            modifier = Modifier.fillMaxSize(),
                        )
                    }
                }
            }

            // Reset zoom button when zoomed in Review mode
            if (uiState.chartMode == ChartMode.REVIEW && uiState.domainS != null) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.End,
                ) {
                    OutlinedButton(
                        onClick = { onSetDomainS(null) },
                        modifier = Modifier.defaultMinSize(minWidth = 48.dp, minHeight = 48.dp),
                    ) {
                        Icon(
                            imageVector = Icons.Outlined.ZoomOutMap,
                            contentDescription = null,
                            modifier = Modifier.size(18.dp),
                        )
                        Spacer(modifier = Modifier.width(6.dp))
                        Text("Reset zoom")
                    }
                }
            }

            // Unit & Window Selectors
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .horizontalScroll(rememberScrollState()),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                ThrustUnit.entries.forEach { unit ->
                    FilterChip(
                        selected = uiState.thrustUnit == unit,
                        onClick = { onSetThrustUnit(unit) },
                        label = { Text(unit.symbol) },
                        modifier = Modifier.defaultMinSize(minWidth = 48.dp, minHeight = 48.dp),
                    )
                }
            }

            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .horizontalScroll(rememberScrollState()),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                TimeUnit.entries.forEach { unit ->
                    FilterChip(
                        selected = uiState.timeUnit == unit,
                        onClick = { onSetTimeUnit(unit) },
                        label = { Text(unit.symbol) },
                        modifier = Modifier.defaultMinSize(minWidth = 48.dp, minHeight = 48.dp),
                    )
                }

                if (uiState.chartMode != ChartMode.REVIEW) {
                    listOf(15, 30, 60).forEach { windowSec ->
                        FilterChip(
                            selected = uiState.liveWindowSec.toInt() == windowSec,
                            onClick = { onSetLiveWindowSec(windowSec) },
                            label = { Text("${windowSec}s") },
                            modifier = Modifier.defaultMinSize(minWidth = 48.dp, minHeight = 48.dp),
                        )
                    }
                }
            }

            // Action Controls: Tare, Export, Open
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                FilledTonalButton(
                    onClick = onTare,
                    enabled = !uiState.busy,
                    modifier = Modifier
                        .weight(1f)
                        .defaultMinSize(minWidth = 48.dp, minHeight = 48.dp),
                ) {
                    Icon(
                        imageVector = Icons.Outlined.Balance,
                        contentDescription = null,
                        modifier = Modifier.size(18.dp),
                    )
                    Spacer(modifier = Modifier.width(6.dp))
                    Text("Tare")
                }

                OutlinedButton(
                    onClick = onOpenExportSheet,
                    enabled = uiState.displayedSamples.isNotEmpty() && !uiState.busy,
                    modifier = Modifier
                        .weight(1f)
                        .defaultMinSize(minWidth = 48.dp, minHeight = 48.dp),
                ) {
                    Icon(
                        imageVector = Icons.Outlined.IosShare,
                        contentDescription = null,
                        modifier = Modifier.size(18.dp),
                    )
                    Spacer(modifier = Modifier.width(6.dp))
                    Text("Export")
                }

                OutlinedButton(
                    onClick = onOpenFilePicker,
                    enabled = !uiState.busy,
                    modifier = Modifier
                        .weight(1f)
                        .defaultMinSize(minWidth = 48.dp, minHeight = 48.dp),
                ) {
                    Icon(
                        imageVector = Icons.Outlined.FileOpen,
                        contentDescription = null,
                        modifier = Modifier.size(18.dp),
                    )
                    Spacer(modifier = Modifier.width(6.dp))
                    Text("Open")
                }
            }

            // Collapsible pre-run metadata bar
            Surface(
                modifier = Modifier.fillMaxWidth(),
                shape = RoundedCornerShape(12.dp),
                color = MaterialTheme.colorScheme.surfaceContainerLow,
                tonalElevation = 1.dp,
            ) {
                Column(modifier = Modifier.fillMaxWidth()) {
                    TextButton(
                        onClick = { metadataExpanded = !metadataExpanded },
                        modifier = Modifier
                            .fillMaxWidth()
                            .defaultMinSize(minWidth = 48.dp, minHeight = 48.dp),
                    ) {
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.SpaceBetween,
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Text(
                                text = "Run metadata",
                                style = MaterialTheme.typography.titleSmall,
                                color = MaterialTheme.colorScheme.onSurface,
                            )
                            Icon(
                                imageVector = if (metadataExpanded) {
                                    Icons.Outlined.ExpandLess
                                } else {
                                    Icons.Outlined.ExpandMore
                                },
                                contentDescription = if (metadataExpanded) "Collapse metadata" else "Expand metadata",
                                tint = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                    }

                    AnimatedVisibility(visible = metadataExpanded) {
                        Column(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(start = 12.dp, end = 12.dp, bottom = 12.dp),
                            verticalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            OutlinedTextField(
                                value = uiState.runName,
                                onValueChange = {
                                    onUpdateMetadata(it, uiState.motorName, uiState.propName, uiState.batteryInfo)
                                },
                                label = { Text("Run name") },
                                singleLine = true,
                                modifier = Modifier.fillMaxWidth(),
                            )
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                            ) {
                                OutlinedTextField(
                                    value = uiState.motorName,
                                    onValueChange = {
                                        onUpdateMetadata(uiState.runName, it, uiState.propName, uiState.batteryInfo)
                                    },
                                    label = { Text("Motor") },
                                    singleLine = true,
                                    modifier = Modifier.weight(1f),
                                )
                                OutlinedTextField(
                                    value = uiState.propName,
                                    onValueChange = {
                                        onUpdateMetadata(uiState.runName, uiState.motorName, it, uiState.batteryInfo)
                                    },
                                    label = { Text("Prop") },
                                    singleLine = true,
                                    modifier = Modifier.weight(1f),
                                )
                            }
                            OutlinedTextField(
                                value = uiState.batteryInfo,
                                onValueChange = {
                                    onUpdateMetadata(uiState.runName, uiState.motorName, uiState.propName, it)
                                },
                                label = { Text("Battery") },
                                singleLine = true,
                                modifier = Modifier.fillMaxWidth(),
                            )
                        }
                    }
                }
            }

            // Clearance for FAB
            Spacer(modifier = Modifier.height(76.dp))
        }

        // Single Primary Record/Stop FAB
        val isRecording = uiState.chartMode == ChartMode.RECORDING
        FloatingActionButton(
            onClick = onToggleRecord,
            containerColor = if (isRecording) {
                semanticColors.recordingRed
            } else {
                MaterialTheme.colorScheme.primary
            },
            contentColor = if (isRecording) {
                semanticColors.onRecordingRed
            } else {
                MaterialTheme.colorScheme.onPrimary
            },
            modifier = Modifier
                .align(Alignment.BottomEnd)
                .padding(16.dp),
        ) {
            Icon(
                imageVector = if (isRecording) Icons.Outlined.Stop else Icons.Outlined.FiberManualRecord,
                contentDescription = if (isRecording) "Stop recording" else "Start recording",
            )
        }
    }
}
