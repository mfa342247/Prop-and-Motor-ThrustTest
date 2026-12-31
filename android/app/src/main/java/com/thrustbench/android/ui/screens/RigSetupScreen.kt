package com.thrustbench.android.ui.screens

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
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Balance
import androidx.compose.material.icons.outlined.Check
import androidx.compose.material.icons.outlined.Link
import androidx.compose.material.icons.outlined.LinkOff
import androidx.compose.material.icons.outlined.PlayArrow
import androidx.compose.material.icons.outlined.Refresh
import androidx.compose.material.icons.outlined.Stop
import androidx.compose.material.icons.outlined.Usb
import androidx.compose.material.icons.outlined.WifiTethering
import androidx.compose.material3.Button
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Slider
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.thrustbench.android.core.model.ConnectionMode
import com.thrustbench.android.core.model.SimulatorProfile
import com.thrustbench.android.repository.BenchUiState
import com.thrustbench.android.ui.theme.LocalThrustSemanticColors
import com.thrustbench.android.ui.theme.ThrustTelemetrySmallStyle
import com.thrustbench.android.ui.theme.ThrustTelemetryStyle
import java.util.Locale
import kotlin.math.roundToInt

object RigSetupCopy {
    const val MODE_DIRECT_TO_BOARD = "Direct to Board"
    const val MODE_VIA_COMPUTER = "Via Computer"

    const val SOFTAP_CARD_TITLE = "Board's Wi-Fi (Easiest wireless)"
    const val SOFTAP_INSTRUCTIONS =
        "1. Join the ThrustBench-Rig Wi-Fi network in your phone's Wi-Fi settings. 2. Tap Connect to Board."
    const val SOFTAP_DEFAULT_URL = "ws://192.168.4.1:81/ws/device"
    const val SOFTAP_URL_LABEL = "Board Wi-Fi address"
    const val SOFTAP_CONNECT_BUTTON = "Connect to Board"
    const val SOFTAP_DISCONNECT_BUTTON = "Disconnect"

    const val USB_SECTION_TITLE = "USB Cable (USB-OTG)"
    const val USB_DESCRIPTION = "Plug your phone into the board using a USB-OTG cable."

    const val HOTSPOT_SECTION_TITLE = "Phone Hotspot / Home Wi-Fi Receiver"
    const val HOTSPOT_DESCRIPTION =
        "Have the board connect to your phone's hotspot or home Wi-Fi (ws://<phone-ip>:8000/ws/device)."

    const val VIA_COMPUTER_TITLE = "Via Computer"
    const val VIA_COMPUTER_DESCRIPTION =
        "Connect to the Thrust Bench app running on your Mac or PC on the same Wi-Fi."
}

@OptIn(ExperimentalMaterial3Api::class, ExperimentalLayoutApi::class)
@Composable
fun RigSetupScreen(
    uiState: BenchUiState,
    onSetConnectionMode: (ConnectionMode) -> Unit,
    onSetRemoteUrl: (String) -> Unit,
    onConnectRemoteBackend: () -> Unit,
    onDisconnectRemoteBackend: () -> Unit,
    onRefreshUsbDevices: () -> Unit,
    onConnectUsbDevice: (Int) -> Unit,
    onDisconnectUsbDevice: () -> Unit,
    onStartWifiHub: () -> Unit,
    onStopWifiHub: () -> Unit,
    onConnectDirectEspWs: (String) -> Unit,
    onDisconnectDirectEspWs: () -> Unit,
    onStartSimulator: (SimulatorProfile) -> Unit,
    onStopSimulator: () -> Unit,
    onSetSimulatorThrottle: (Double) -> Unit,
    onTare: () -> Unit,
    onCalibrate: (Double) -> Unit,
    onSaveCalibrationProfile: (String) -> Unit,
    onActivateCalibrationProfile: (Long) -> Unit,
    onSetUseDynamicColor: (Boolean) -> Unit,
    modifier: Modifier = Modifier,
) {
    val semanticColors = LocalThrustSemanticColors.current

    var directWsUrlInput by rememberSaveable(uiState.directEspWsUrl) {
        mutableStateOf(uiState.directEspWsUrl.ifBlank { RigSetupCopy.SOFTAP_DEFAULT_URL })
    }
    var knownWeightInput by rememberSaveable { mutableStateOf("500") }
    var profileNameInput by rememberSaveable { mutableStateOf("") }
    var selectedSimProfile by rememberSaveable { mutableStateOf(uiState.simulatorStatus.profile) }

    Column(
        modifier = modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 16.dp, vertical = 12.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        Text(
            text = "Rig & Links",
            style = MaterialTheme.typography.titleLarge,
            color = MaterialTheme.colorScheme.onSurface,
        )

        // Connection Mode Segmented Button
        SingleChoiceSegmentedButtonRow(modifier = Modifier.fillMaxWidth()) {
            val modes = listOf(
                ConnectionMode.STANDALONE to RigSetupCopy.MODE_DIRECT_TO_BOARD,
                ConnectionMode.REMOTE_BACKEND to RigSetupCopy.MODE_VIA_COMPUTER,
            )
            modes.forEachIndexed { index, (mode, label) ->
                SegmentedButton(
                    selected = uiState.connectionMode == mode,
                    onClick = { onSetConnectionMode(mode) },
                    shape = SegmentedButtonDefaults.itemShape(index = index, count = modes.size),
                    modifier = Modifier.defaultMinSize(minHeight = 48.dp),
                ) {
                    Text(label, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
            }
        }

        if (uiState.connectionMode == ConnectionMode.STANDALONE) {
            // Board's Wi-Fi (SoftAP) — Prominent 1-tap card
            SectionSurface(title = RigSetupCopy.SOFTAP_CARD_TITLE) {
                Text(
                    text = RigSetupCopy.SOFTAP_INSTRUCTIONS,
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )

                OutlinedTextField(
                    value = directWsUrlInput,
                    onValueChange = { directWsUrlInput = it },
                    label = { Text(RigSetupCopy.SOFTAP_URL_LABEL) },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                )

                if (uiState.directEspWsConnected) {
                    Text(
                        text = "Connected to board",
                        style = MaterialTheme.typography.bodySmall,
                        color = semanticColors.taredGreen,
                    )
                    OutlinedButton(
                        onClick = onDisconnectDirectEspWs,
                        modifier = Modifier
                            .fillMaxWidth()
                            .defaultMinSize(minWidth = 48.dp, minHeight = 48.dp),
                    ) {
                        Icon(Icons.Outlined.LinkOff, contentDescription = null, modifier = Modifier.size(18.dp))
                        Spacer(modifier = Modifier.width(8.dp))
                        Text(RigSetupCopy.SOFTAP_DISCONNECT_BUTTON)
                    }
                } else {
                    Button(
                        onClick = { onConnectDirectEspWs(directWsUrlInput.trim()) },
                        enabled = directWsUrlInput.isNotBlank() && !uiState.busy,
                        modifier = Modifier
                            .fillMaxWidth()
                            .defaultMinSize(minWidth = 48.dp, minHeight = 48.dp),
                    ) {
                        Icon(Icons.Outlined.Link, contentDescription = null, modifier = Modifier.size(18.dp))
                        Spacer(modifier = Modifier.width(8.dp))
                        Text(RigSetupCopy.SOFTAP_CONNECT_BUTTON)
                    }
                }
            }

            // USB Cable (USB-OTG) Section
            SectionSurface(title = RigSetupCopy.USB_SECTION_TITLE) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        text = if (uiState.usbConnectedDeviceName != null) {
                            "Connected: ${uiState.usbConnectedDeviceName}"
                        } else {
                            RigSetupCopy.USB_DESCRIPTION
                        },
                        style = MaterialTheme.typography.bodySmall,
                        color = if (uiState.usbConnectedDeviceName != null) {
                            semanticColors.taredGreen
                        } else {
                            MaterialTheme.colorScheme.onSurfaceVariant
                        },
                        modifier = Modifier.weight(1f),
                    )
                    IconButton(
                        onClick = onRefreshUsbDevices,
                        modifier = Modifier.defaultMinSize(minWidth = 48.dp, minHeight = 48.dp),
                    ) {
                        Icon(
                            imageVector = Icons.Outlined.Refresh,
                            contentDescription = "Refresh USB devices",
                        )
                    }
                }

                if (uiState.usbConnectedDeviceName != null) {
                    OutlinedButton(
                        onClick = onDisconnectUsbDevice,
                        modifier = Modifier
                            .fillMaxWidth()
                            .defaultMinSize(minWidth = 48.dp, minHeight = 48.dp),
                    ) {
                        Icon(Icons.Outlined.LinkOff, contentDescription = null, modifier = Modifier.size(18.dp))
                        Spacer(modifier = Modifier.width(8.dp))
                        Text("Disconnect USB")
                    }
                }

                if (uiState.usbDevices.isEmpty()) {
                    Text(
                        text = "No USB-OTG cable or adapter detected.",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                } else {
                    uiState.usbDevices.forEach { device ->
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
                                    text = device.productName.ifBlank { device.deviceName },
                                    style = MaterialTheme.typography.bodyMedium,
                                    color = MaterialTheme.colorScheme.onSurface,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                                Text(
                                    text = "${device.driverName} · VID:${device.vendorId} PID:${device.productId}",
                                    style = ThrustTelemetrySmallStyle,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            }
                            FilledTonalButton(
                                onClick = { onConnectUsbDevice(device.deviceId) },
                                modifier = Modifier.defaultMinSize(minWidth = 48.dp, minHeight = 48.dp),
                            ) {
                                Icon(Icons.Outlined.Usb, contentDescription = null, modifier = Modifier.size(18.dp))
                                Spacer(modifier = Modifier.width(6.dp))
                                Text("Connect")
                            }
                        }
                    }
                }
            }

            // Phone Hotspot / Home Wi-Fi Receiver
            SectionSurface(title = RigSetupCopy.HOTSPOT_SECTION_TITLE) {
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
                            text = if (uiState.hubStatus.running) {
                                "Listening on port ${uiState.hubStatus.port} (${uiState.hubStatus.connectedDeviceCount} connected)"
                            } else {
                                RigSetupCopy.HOTSPOT_DESCRIPTION
                            },
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    Switch(
                        checked = uiState.hubStatus.running,
                        onCheckedChange = { enabled ->
                            if (enabled) onStartWifiHub() else onStopWifiHub()
                        },
                    )
                }

                if (uiState.hubStatus.running && uiState.hubStatus.localUrls.isNotEmpty()) {
                    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        uiState.hubStatus.localUrls.forEach { url ->
                            Surface(
                                shape = RoundedCornerShape(8.dp),
                                color = MaterialTheme.colorScheme.surfaceContainerHigh,
                                modifier = Modifier.fillMaxWidth(),
                            ) {
                                Row(
                                    modifier = Modifier.padding(horizontal = 10.dp, vertical = 8.dp),
                                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                ) {
                                    Icon(
                                        imageVector = Icons.Outlined.WifiTethering,
                                        contentDescription = null,
                                        modifier = Modifier.size(16.dp),
                                        tint = MaterialTheme.colorScheme.primary,
                                    )
                                    Text(
                                        text = url,
                                        style = ThrustTelemetrySmallStyle,
                                        color = MaterialTheme.colorScheme.onSurface,
                                    )
                                }
                            }
                        }
                    }
                }

                uiState.hubStatus.lastError?.let { err ->
                    Text(
                        text = err,
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.error,
                    )
                }
            }
        } else {
            // Via Computer Section
            SectionSurface(title = RigSetupCopy.VIA_COMPUTER_TITLE) {
                Text(
                    text = RigSetupCopy.VIA_COMPUTER_DESCRIPTION,
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )

                OutlinedTextField(
                    value = uiState.remoteUrl,
                    onValueChange = onSetRemoteUrl,
                    label = { Text("Computer address") },
                    placeholder = { Text("http://192.168.1.100:8000") },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                )

                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        text = if (uiState.backendConnected) "Connected to computer" else "Disconnected",
                        style = MaterialTheme.typography.bodySmall,
                        color = if (uiState.backendConnected) {
                            semanticColors.taredGreen
                        } else {
                            MaterialTheme.colorScheme.onSurfaceVariant
                        },
                    )

                    if (uiState.backendConnected) {
                        OutlinedButton(
                            onClick = onDisconnectRemoteBackend,
                            modifier = Modifier.defaultMinSize(minWidth = 48.dp, minHeight = 48.dp),
                        ) {
                            Text("Disconnect")
                        }
                    } else {
                        Button(
                            onClick = onConnectRemoteBackend,
                            enabled = uiState.remoteUrl.isNotBlank() && !uiState.busy,
                            modifier = Modifier.defaultMinSize(minWidth = 48.dp, minHeight = 48.dp),
                        ) {
                            Text("Connect")
                        }
                    }
                }
            }
        }

        // 2-step Calibration & Profiles
        SectionSurface(title = "Load-cell calibration") {
            Text(
                text = "1. Tare unloaded",
                style = MaterialTheme.typography.titleSmall,
                color = MaterialTheme.colorScheme.onSurface,
            )
            FilledTonalButton(
                onClick = onTare,
                enabled = !uiState.busy,
                modifier = Modifier
                    .fillMaxWidth()
                    .defaultMinSize(minWidth = 48.dp, minHeight = 48.dp),
            ) {
                Icon(Icons.Outlined.Balance, contentDescription = null, modifier = Modifier.size(18.dp))
                Spacer(modifier = Modifier.width(8.dp))
                Text("Tare zero offset")
            }

            HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)

            Text(
                text = "2. Calibrate known weight (g)",
                style = MaterialTheme.typography.titleSmall,
                color = MaterialTheme.colorScheme.onSurface,
            )
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                OutlinedTextField(
                    value = knownWeightInput,
                    onValueChange = { knownWeightInput = it },
                    label = { Text("Known weight (g)") },
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal),
                    singleLine = true,
                    modifier = Modifier.weight(1f),
                )
                Button(
                    onClick = {
                        val weightG = knownWeightInput.toDoubleOrNull()
                        if (weightG != null && weightG > 0.0) {
                            onCalibrate(weightG)
                        }
                    },
                    enabled = (knownWeightInput.toDoubleOrNull() ?: 0.0) > 0.0 && !uiState.busy,
                    modifier = Modifier.defaultMinSize(minWidth = 48.dp, minHeight = 48.dp),
                ) {
                    Text("Calibrate")
                }
            }

            HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)

            Text(
                text = "Calibration profiles",
                style = MaterialTheme.typography.titleSmall,
                color = MaterialTheme.colorScheme.onSurface,
            )
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                OutlinedTextField(
                    value = profileNameInput,
                    onValueChange = { profileNameInput = it },
                    label = { Text("Profile name") },
                    singleLine = true,
                    modifier = Modifier.weight(1f),
                )
                FilledTonalButton(
                    onClick = {
                        if (profileNameInput.isNotBlank()) {
                            onSaveCalibrationProfile(profileNameInput.trim())
                            profileNameInput = ""
                        }
                    },
                    enabled = profileNameInput.isNotBlank() && !uiState.busy,
                    modifier = Modifier.defaultMinSize(minWidth = 48.dp, minHeight = 48.dp),
                ) {
                    Text("Save")
                }
            }

            if (uiState.profiles.isEmpty()) {
                Text(
                    text = "No saved calibration profiles.",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            } else {
                uiState.profiles.forEach { profile ->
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
                                text = profile.name,
                                style = MaterialTheme.typography.bodyMedium,
                                color = MaterialTheme.colorScheme.onSurface,
                            )
                            Text(
                                text = String.format(
                                    Locale.US,
                                    "offset %d · scale %.3f",
                                    profile.offset,
                                    profile.scaleFactor,
                                ),
                                style = ThrustTelemetrySmallStyle,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                        if (profile.isActive) {
                            FilterChip(
                                selected = true,
                                onClick = {},
                                label = { Text("Active") },
                                leadingIcon = {
                                    Icon(Icons.Outlined.Check, contentDescription = null, modifier = Modifier.size(16.dp))
                                },
                                modifier = Modifier.defaultMinSize(minWidth = 48.dp, minHeight = 48.dp),
                            )
                        } else {
                            OutlinedButton(
                                onClick = { onActivateCalibrationProfile(profile.id) },
                                modifier = Modifier.defaultMinSize(minWidth = 48.dp, minHeight = 48.dp),
                            ) {
                                Text("Activate")
                            }
                        }
                    }
                }
            }
        }

        // On-device Bench Simulator
        SectionSurface(title = "Bench simulator") {
            FlowRow(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                SimulatorProfile.entries.forEach { profile ->
                    FilterChip(
                        selected = selectedSimProfile == profile,
                        onClick = {
                            selectedSimProfile = profile
                            if (uiState.simulatorStatus.running) {
                                onStartSimulator(profile)
                            }
                        },
                        label = { Text(profile.label) },
                        modifier = Modifier.defaultMinSize(minWidth = 48.dp, minHeight = 48.dp),
                    )
                }
            }

            if (selectedSimProfile == SimulatorProfile.MANUAL_THROTTLE ||
                uiState.simulatorStatus.profile == SimulatorProfile.MANUAL_THROTTLE
            ) {
                val pct = (uiState.simulatorStatus.targetThrottle * 100.0).roundToInt()
                Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.SpaceBetween,
                    ) {
                        Text(
                            text = "Manual RC throttle",
                            style = MaterialTheme.typography.bodyMedium,
                            color = MaterialTheme.colorScheme.onSurface,
                        )
                        Text(
                            text = "$pct%",
                            style = ThrustTelemetryStyle,
                            color = MaterialTheme.colorScheme.primary,
                        )
                    }
                    Slider(
                        value = uiState.simulatorStatus.targetThrottle.toFloat().coerceIn(0f, 1f),
                        onValueChange = { onSetSimulatorThrottle(it.toDouble()) },
                        valueRange = 0f..1f,
                    )
                }
            }

            if (uiState.simulatorStatus.running) {
                OutlinedButton(
                    onClick = onStopSimulator,
                    modifier = Modifier
                        .fillMaxWidth()
                        .defaultMinSize(minWidth = 48.dp, minHeight = 48.dp),
                ) {
                    Icon(Icons.Outlined.Stop, contentDescription = null, modifier = Modifier.size(18.dp))
                    Spacer(modifier = Modifier.width(8.dp))
                    Text("Stop simulator")
                }
            } else {
                FilledTonalButton(
                    onClick = { onStartSimulator(selectedSimProfile) },
                    modifier = Modifier
                        .fillMaxWidth()
                        .defaultMinSize(minWidth = 48.dp, minHeight = 48.dp),
                ) {
                    Icon(Icons.Outlined.PlayArrow, contentDescription = null, modifier = Modifier.size(18.dp))
                    Spacer(modifier = Modifier.width(8.dp))
                    Text("Start simulator")
                }
            }
        }

        // Appearance: Dynamic Color toggle
        SectionSurface(title = "Appearance") {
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
                        text = "Material You dynamic color",
                        style = MaterialTheme.typography.bodyMedium,
                        color = MaterialTheme.colorScheme.onSurface,
                    )
                    Text(
                        text = "Uses wallpaper palette on Android 12+, or Graphite & Signal Vermilion.",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
                Switch(
                    checked = uiState.useDynamicColor,
                    onCheckedChange = onSetUseDynamicColor,
                )
            }
        }
    }
}

@Composable
private fun SectionSurface(
    title: String,
    content: @Composable () -> Unit,
) {
    Surface(
        modifier = Modifier.fillMaxWidth(),
        shape = RoundedCornerShape(14.dp),
        color = MaterialTheme.colorScheme.surfaceContainerLow,
        tonalElevation = 1.dp,
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(14.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Text(
                text = title,
                style = MaterialTheme.typography.titleMedium,
                color = MaterialTheme.colorScheme.onSurface,
            )
            content()
        }
    }
}
