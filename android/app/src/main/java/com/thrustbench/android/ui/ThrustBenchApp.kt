package com.thrustbench.android.ui

import android.app.Activity
import android.content.Intent
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.CompareArrows
import androidx.compose.material.icons.automirrored.outlined.ShowChart
import androidx.compose.material.icons.outlined.SettingsInputComponent
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.NavigationRail
import androidx.compose.material3.NavigationRailItem
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.thrustbench.android.core.model.DocumentOrigin
import com.thrustbench.android.core.model.ExportFormat
import com.thrustbench.android.core.model.LoadedGraphDocument
import com.thrustbench.android.core.model.RunMetadata
import com.thrustbench.android.repository.BenchUiState
import com.thrustbench.android.repository.BenchViewModel
import com.thrustbench.android.ui.components.ExportSheet
import com.thrustbench.android.ui.io.GraphExportShareManager
import com.thrustbench.android.ui.screens.BenchScreen
import com.thrustbench.android.ui.screens.RigSetupScreen
import com.thrustbench.android.ui.screens.RunsCompareScreen
import com.thrustbench.android.ui.theme.ThrustBenchTheme
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

private enum class AppDestination(
    val label: String,
    val shortLabel: String,
    val icon: ImageVector,
) {
    BENCH("Bench", "Bench", Icons.AutoMirrored.Outlined.ShowChart),
    RUNS("Runs & Compare", "Runs", Icons.AutoMirrored.Outlined.CompareArrows),
    RIG("Rig & Links", "Rig", Icons.Outlined.SettingsInputComponent),
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ThrustBenchApp(
    viewModel: BenchViewModel,
) {
    val uiState by viewModel.uiState.collectAsStateWithLifecycle()
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val isDark = isSystemInDarkTheme()

    ThrustBenchTheme(
        useDynamicColor = uiState.useDynamicColor,
        darkTheme = isDark,
    ) {
        var currentDestination by rememberSaveable { mutableStateOf(AppDestination.BENCH) }
        var showExportSheet by rememberSaveable { mutableStateOf(false) }
        var pendingSaveFormat by remember { mutableStateOf<ExportFormat?>(null) }

        val snackbarHostState = remember { SnackbarHostState() }

        LaunchedEffect(uiState.snackbarMessage) {
            val msg = uiState.snackbarMessage ?: return@LaunchedEffect
            snackbarHostState.showSnackbar(msg)
            viewModel.clearSnackbar()
        }

        BackHandler(enabled = currentDestination != AppDestination.BENCH) {
            currentDestination = AppDestination.BENCH
        }

        val openDocumentLauncher = rememberLauncherForActivityResult(
            contract = ActivityResultContracts.OpenDocument(),
        ) { uri ->
            if (uri == null) return@rememberLauncherForActivityResult
            scope.launch {
                runCatching {
                    withContext(Dispatchers.IO) {
                        GraphExportShareManager.readUriText(context, uri)
                    }
                }.onSuccess { (fileName, text) ->
                    viewModel.openParsedFile(fileName, text)
                    currentDestination = AppDestination.BENCH
                }.onFailure { err ->
                    viewModel.showMessage(err.message ?: "Could not open file")
                }
            }
        }

        val createDocumentLauncher = rememberLauncherForActivityResult(
            contract = ActivityResultContracts.StartActivityForResult(),
        ) { result ->
            val format = pendingSaveFormat
            pendingSaveFormat = null
            if (result.resultCode != Activity.RESULT_OK) return@rememberLauncherForActivityResult
            val uri = result.data?.data ?: return@rememberLauncherForActivityResult
            val doc = buildExportDocument(uiState)
            if (format == null || doc == null) return@rememberLauncherForActivityResult

            scope.launch {
                runCatching {
                    withContext(Dispatchers.IO) {
                        val bytes = GraphExportShareManager.buildExportBytes(
                            doc = doc,
                            format = format,
                            timeUnit = uiState.timeUnit,
                            thrustUnit = uiState.thrustUnit,
                            comparisonDoc = uiState.comparisonDocument,
                            isDark = isDark,
                            domainS = uiState.domainS,
                        )
                        GraphExportShareManager.writeToUri(context, uri, bytes)
                    }
                }.onSuccess {
                    viewModel.showMessage("Saved ${format.label}")
                    showExportSheet = false
                }.onFailure { err ->
                    viewModel.showMessage(err.message ?: "Export failed")
                }
            }
        }

        val launchFilePicker: () -> Unit = {
            openDocumentLauncher.launch(
                arrayOf(
                    "text/*",
                    "application/json",
                    "application/octet-stream",
                ),
            )
        }

        BoxWithConstraints(modifier = Modifier.fillMaxSize()) {
            val useNavRail = maxWidth >= 600.dp

            Scaffold(
                contentWindowInsets = WindowInsets.safeDrawing,
                topBar = {
                    TopAppBar(
                        title = {
                            Text(
                                text = when (currentDestination) {
                                    AppDestination.BENCH -> "Thrust Bench"
                                    AppDestination.RUNS -> "Runs & Compare"
                                    AppDestination.RIG -> "Rig & Links"
                                },
                                style = MaterialTheme.typography.titleLarge,
                            )
                        },
                    )
                },
                snackbarHost = { SnackbarHost(hostState = snackbarHostState) },
                bottomBar = {
                    if (!useNavRail) {
                        NavigationBar {
                            AppDestination.entries.forEach { dest ->
                                NavigationBarItem(
                                    selected = currentDestination == dest,
                                    onClick = { currentDestination = dest },
                                    icon = { Icon(dest.icon, contentDescription = null) },
                                    label = { Text(dest.shortLabel) },
                                )
                            }
                        }
                    }
                },
            ) { innerPadding ->
                Row(
                    modifier = Modifier
                        .fillMaxSize()
                        .padding(innerPadding),
                ) {
                    if (useNavRail) {
                        NavigationRail(modifier = Modifier.fillMaxHeight()) {
                            AppDestination.entries.forEach { dest ->
                                NavigationRailItem(
                                    selected = currentDestination == dest,
                                    onClick = { currentDestination = dest },
                                    icon = { Icon(dest.icon, contentDescription = null) },
                                    label = { Text(dest.shortLabel) },
                                )
                            }
                        }
                    }

                    when (currentDestination) {
                        AppDestination.BENCH -> {
                            BenchScreen(
                                uiState = uiState,
                                onSetTimeUnit = viewModel::setTimeUnit,
                                onSetThrustUnit = viewModel::setThrustUnit,
                                onSetLiveWindowSec = viewModel::setLiveWindowSec,
                                onSetDomainS = viewModel::setDomainS,
                                onUpdateMetadata = viewModel::updateRunMetadataFields,
                                onTare = { viewModel.tareDevice() },
                                onToggleRecord = viewModel::toggleRecord,
                                onSelectLive = viewModel::selectLive,
                                onOpenExportSheet = { showExportSheet = true },
                                onOpenFilePicker = launchFilePicker,
                                modifier = Modifier.weight(1f),
                            )
                        }

                        AppDestination.RUNS -> {
                            RunsCompareScreen(
                                uiState = uiState,
                                onSelectRun = { runId ->
                                    viewModel.selectRun(runId)
                                    currentDestination = AppDestination.BENCH
                                },
                                onDeleteRun = viewModel::deleteRun,
                                onToggleCompareRun = viewModel::toggleCompareRun,
                                onSelectFile = { sourceId ->
                                    viewModel.selectFile(sourceId)
                                    currentDestination = AppDestination.BENCH
                                },
                                onCloseFile = viewModel::closeFile,
                                onToggleCompareFile = viewModel::toggleCompareFile,
                                onOpenFilePicker = launchFilePicker,
                                modifier = Modifier.weight(1f),
                            )
                        }

                        AppDestination.RIG -> {
                            RigSetupScreen(
                                uiState = uiState,
                                onSetConnectionMode = viewModel::setConnectionMode,
                                onSetRemoteUrl = viewModel::setRemoteUrl,
                                onConnectRemoteBackend = viewModel::connectRemoteBackend,
                                onDisconnectRemoteBackend = viewModel::disconnectRemoteBackend,
                                onRefreshUsbDevices = viewModel::refreshUsbDevices,
                                onConnectUsbDevice = viewModel::connectUsbDevice,
                                onDisconnectUsbDevice = viewModel::disconnectUsbDevice,
                                onStartWifiHub = viewModel::startWifiHub,
                                onStopWifiHub = viewModel::stopWifiHub,
                                onConnectDirectEspWs = viewModel::connectDirectEspWs,
                                onDisconnectDirectEspWs = viewModel::disconnectDirectEspWs,
                                onStartSimulator = { profile -> viewModel.startSimulator(profile) },
                                onStopSimulator = viewModel::stopSimulator,
                                onSetSimulatorThrottle = viewModel::setSimulatorThrottle,
                                onTare = { viewModel.tareDevice() },
                                onCalibrate = { weightG -> viewModel.calibrateDevice(weightG) },
                                onSaveCalibrationProfile = viewModel::saveCalibrationProfile,
                                onActivateCalibrationProfile = viewModel::activateCalibrationProfile,
                                onSetUseDynamicColor = viewModel::setUseDynamicColor,
                                modifier = Modifier.weight(1f),
                            )
                        }
                    }
                }
            }
        }

        if (showExportSheet) {
            val exportDoc = buildExportDocument(uiState)
            if (exportDoc != null) {
                ExportSheet(
                    title = exportDoc.run.name,
                    sampleCount = exportDoc.samples.size,
                    busy = uiState.busy,
                    onDismiss = { showExportSheet = false },
                    onShare = { format ->
                        scope.launch {
                            runCatching {
                                withContext(Dispatchers.IO) {
                                    GraphExportShareManager.shareExport(
                                        context = context,
                                        doc = exportDoc,
                                        format = format,
                                        timeUnit = uiState.timeUnit,
                                        thrustUnit = uiState.thrustUnit,
                                        comparisonDoc = uiState.comparisonDocument,
                                        isDark = isDark,
                                        domainS = uiState.domainS,
                                    )
                                }
                            }.onSuccess {
                                showExportSheet = false
                            }.onFailure { err ->
                                viewModel.showMessage(err.message ?: "Share failed")
                            }
                        }
                    },
                    onSave = { format ->
                        pendingSaveFormat = format
                        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                            addCategory(Intent.CATEGORY_OPENABLE)
                            type = format.mimeType
                            putExtra(
                                Intent.EXTRA_TITLE,
                                GraphExportShareManager.suggestedFileName(exportDoc, format),
                            )
                        }
                        createDocumentLauncher.launch(intent)
                    },
                )
            }
        }
    }
}

private fun buildExportDocument(uiState: BenchUiState): LoadedGraphDocument? {
    uiState.activeDocument?.let { return it }
    if (uiState.displayedSamples.isEmpty()) return null
    val runName = uiState.runName.ifBlank { "Live capture" }
    val stats = uiState.stats
    return LoadedGraphDocument(
        sourceId = "live",
        origin = DocumentOrigin.LIVE,
        run = RunMetadata(
            name = runName,
            motorName = uiState.motorName,
            propName = uiState.propName,
            batteryInfo = uiState.batteryInfo,
            sampleCount = stats.sampleCount,
            durationS = stats.durationS,
            peakThrustG = stats.peakThrustG,
            avgThrustG = stats.avgThrustG,
            totalImpulseNs = stats.totalImpulseNs,
        ),
        samples = uiState.displayedSamples,
    )
}
