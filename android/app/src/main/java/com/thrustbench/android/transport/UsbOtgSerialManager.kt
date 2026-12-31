package com.thrustbench.android.transport

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.hardware.usb.UsbDevice
import android.hardware.usb.UsbManager
import android.os.Build
import androidx.core.content.ContextCompat
import com.hoho.android.usbserial.driver.UsbSerialDriver
import com.hoho.android.usbserial.driver.UsbSerialPort
import com.hoho.android.usbserial.driver.UsbSerialProber
import com.thrustbench.android.core.model.DeviceAckMsg
import com.thrustbench.android.core.model.UsbDeviceSummary
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withTimeoutOrNull
import java.io.IOException
import java.util.concurrent.ConcurrentHashMap

class UsbOtgSerialManager(
    private val context: Context,
    private val onSample: (DeviceMessage.Sample) -> Unit = {},
    private val onStatus: (DeviceMessage.Status) -> Unit = {},
    private val onAck: (DeviceAckMsg) -> Unit = {},
    private val onConnectionChanged: (connected: Boolean, deviceName: String?, error: String?) -> Unit = { _, _, _ -> },
) {
    companion object {
        private const val ACTION_USB_PERMISSION = "com.thrustbench.android.USB_PERMISSION"
        private const val BAUD_RATE = 115200
        private const val READ_TIMEOUT_MS = 200
        private const val WRITE_TIMEOUT_MS = 1000
        private const val ACK_TIMEOUT_MS = 5000L
    }

    private val usbManager: UsbManager? =
        context.getSystemService(Context.USB_SERVICE) as? UsbManager

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val writeMutex = Mutex()
    private val pendingAcks = ConcurrentHashMap<String, CompletableDeferred<DeviceAckMsg>>()

    @Volatile
    private var activePort: UsbSerialPort? = null

    @Volatile
    private var activeDeviceName: String? = null

    private var readJob: Job? = null
    private var pendingDeviceIdForPermission: Int? = null
    private var receiverRegistered = false

    private val permissionReceiver = object : BroadcastReceiver() {
        override fun onReceive(ctx: Context?, intent: Intent?) {
            if (intent?.action != ACTION_USB_PERMISSION) return
            val device: UsbDevice? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                intent.getParcelableExtra(UsbManager.EXTRA_DEVICE, UsbDevice::class.java)
            } else {
                @Suppress("DEPRECATION")
                intent.getParcelableExtra(UsbManager.EXTRA_DEVICE)
            }
            val granted = intent.getBooleanExtra(UsbManager.EXTRA_PERMISSION_GRANTED, false)
            if (granted && device != null && (pendingDeviceIdForPermission == null || pendingDeviceIdForPermission == device.deviceId)) {
                pendingDeviceIdForPermission = null
                openDeviceInternal(device.deviceId)
            } else if (!granted) {
                pendingDeviceIdForPermission = null
                onConnectionChanged(false, null, "USB permission denied")
            }
        }
    }

    fun listDevices(): List<UsbDeviceSummary> {
        val manager = usbManager ?: return emptyList()
        val drivers = UsbSerialProber.getDefaultProber().findAllDrivers(manager)
        return drivers.map { driver ->
            val dev = driver.device
            UsbDeviceSummary(
                deviceId = dev.deviceId,
                deviceName = dev.deviceName,
                productName = dev.productName ?: "USB Serial (${dev.vendorId}:${dev.productId})",
                vendorId = dev.vendorId,
                productId = dev.productId,
                driverName = driver.javaClass.simpleName,
                hasPermission = manager.hasPermission(dev),
            )
        }
    }

    fun connect(deviceId: Int? = null) {
        val manager = usbManager ?: run {
            onConnectionChanged(false, null, "UsbManager unavailable")
            return
        }
        val drivers = UsbSerialProber.getDefaultProber().findAllDrivers(manager)
        val driver: UsbSerialDriver? = if (deviceId != null) {
            drivers.firstOrNull { it.device.deviceId == deviceId }
        } else {
            drivers.firstOrNull()
        }
        if (driver == null) {
            onConnectionChanged(false, null, "No compatible USB serial device found")
            return
        }

        val dev = driver.device
        if (manager.hasPermission(dev)) {
            openDeviceInternal(dev.deviceId)
        } else {
            ensureReceiverRegistered()
            pendingDeviceIdForPermission = dev.deviceId
            val intent = Intent(ACTION_USB_PERMISSION).apply {
                setPackage(context.packageName)
            }
            val flags = PendingIntent.FLAG_UPDATE_CURRENT or
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) PendingIntent.FLAG_MUTABLE else 0
            val pendingIntent = PendingIntent.getBroadcast(context, 0, intent, flags)
            manager.requestPermission(dev, pendingIntent)
        }
    }

    private fun ensureReceiverRegistered() {
        if (receiverRegistered) return
        val filter = IntentFilter(ACTION_USB_PERMISSION)
        ContextCompat.registerReceiver(
            context,
            permissionReceiver,
            filter,
            ContextCompat.RECEIVER_NOT_EXPORTED,
        )
        receiverRegistered = true
    }

    private fun openDeviceInternal(deviceId: Int) {
        disconnect()
        val manager = usbManager ?: return
        val driver = UsbSerialProber.getDefaultProber()
            .findAllDrivers(manager)
            .firstOrNull { it.device.deviceId == deviceId }
            ?: run {
                onConnectionChanged(false, null, "USB device disconnected before open")
                return
            }

        val connection = manager.openDevice(driver.device) ?: run {
            onConnectionChanged(false, null, "Failed to open USB device connection")
            return
        }
        val port = driver.ports.firstOrNull() ?: run {
            connection.close()
            onConnectionChanged(false, null, "No serial ports on USB device")
            return
        }

        try {
            port.open(connection)
            port.setParameters(
                BAUD_RATE,
                8,
                UsbSerialPort.STOPBITS_1,
                UsbSerialPort.PARITY_NONE,
            )
            // Keep DTR/RTS false so NodeMCU / Wemos D1 Mini does not reset into bootloader mode.
            runCatching { port.dtr = false }
            runCatching { port.rts = false }

            activePort = port
            activeDeviceName = driver.device.productName ?: driver.device.deviceName
            onConnectionChanged(true, activeDeviceName, null)
            startReadLoop(port)
            scope.launch {
                runCatching { writeLine(WireProtocol.serializeCommand("get_status")) }
            }
        } catch (e: Exception) {
            runCatching { port.close() }
            activePort = null
            activeDeviceName = null
            onConnectionChanged(false, null, e.message ?: "USB serial open failed")
        }
    }

    private fun startReadLoop(port: UsbSerialPort) {
        readJob?.cancel()
        readJob = scope.launch {
            val buf = ByteArray(1024)
            val lineBuffer = StringBuilder()
            try {
                while (isActive && activePort === port) {
                    val len = try {
                        port.read(buf, READ_TIMEOUT_MS)
                    } catch (e: IOException) {
                        throw e
                    }
                    if (len <= 0) continue
                    val chunk = String(buf, 0, len, Charsets.UTF_8)
                    for (ch in chunk) {
                        if (ch == '\n') {
                            val line = lineBuffer.toString().trim()
                            lineBuffer.setLength(0)
                            handleLine(line)
                        } else if (ch != '\r') {
                            lineBuffer.append(ch)
                            if (lineBuffer.length > 8192) {
                                lineBuffer.setLength(0)
                            }
                        }
                    }
                }
            } catch (e: Exception) {
                if (activePort === port) {
                    disconnect()
                    onConnectionChanged(false, null, e.message ?: "USB serial read error")
                }
            }
        }
    }

    private fun handleLine(line: String) {
        if (line.isEmpty() || !line.startsWith("{")) return
        when (val msg = WireProtocol.parseDeviceMessage(line)) {
            is DeviceMessage.Sample -> onSample(msg)
            is DeviceMessage.Status -> onStatus(msg)
            is DeviceMessage.Ack -> {
                val ack = msg.toDeviceAckMsg()
                pendingAcks.remove(ack.cmd)?.complete(ack)
                onAck(ack)
            }
            null -> Unit
        }
    }

    suspend fun sendCommandAndAwaitAck(
        cmd: String,
        samples: Int? = null,
        knownWeightG: Double? = null,
        offset: Long? = null,
        scaleFactor: Double? = null,
        save: Boolean? = null,
        timeoutMs: Long = ACK_TIMEOUT_MS,
    ): DeviceAckMsg? {
        if (activePort == null) return null
        val deferred = CompletableDeferred<DeviceAckMsg>()
        pendingAcks[cmd] = deferred
        val json = WireProtocol.serializeCommand(
            cmd = cmd,
            samples = samples,
            knownWeightG = knownWeightG,
            offset = offset,
            scaleFactor = scaleFactor,
            save = save,
        )
        return try {
            writeLine(json)
            withTimeoutOrNull(timeoutMs) {
                deferred.await()
            }
        } catch (_: Exception) {
            null
        } finally {
            pendingAcks.remove(cmd, deferred)
        }
    }

    private suspend fun writeLine(json: String) {
        val port = activePort ?: throw IOException("USB serial not connected")
        val bytes = (json + "\n").toByteArray(Charsets.UTF_8)
        writeMutex.withLock {
            port.write(bytes, WRITE_TIMEOUT_MS)
        }
    }

    fun isConnected(): Boolean = activePort != null

    fun disconnect() {
        readJob?.cancel()
        readJob = null
        val port = activePort
        activePort = null
        val hadPort = port != null
        activeDeviceName = null
        if (port != null) {
            runCatching { port.close() }
        }
        pendingAcks.values.forEach { it.cancel() }
        pendingAcks.clear()
        if (hadPort) {
            onConnectionChanged(false, null, null)
        }
    }

    fun release() {
        disconnect()
        if (receiverRegistered) {
            runCatching { context.unregisterReceiver(permissionReceiver) }
            receiverRegistered = false
        }
        scope.cancel()
    }
}
