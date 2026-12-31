package com.thrustbench.android

import android.content.Intent
import android.hardware.usb.UsbManager
import android.net.Uri
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.lifecycleScope
import com.thrustbench.android.repository.BenchViewModel
import com.thrustbench.android.ui.ThrustBenchApp
import com.thrustbench.android.ui.io.GraphExportShareManager
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

class MainActivity : ComponentActivity() {
    private lateinit var viewModel: BenchViewModel

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        viewModel = ViewModelProvider(this)[BenchViewModel::class.java]
        handleIncomingIntent(intent)
        setContent {
            ThrustBenchApp(viewModel = viewModel)
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleIncomingIntent(intent)
    }

    private fun handleIncomingIntent(intent: Intent?) {
        if (intent == null) return
        when (intent.action) {
            UsbManager.ACTION_USB_DEVICE_ATTACHED -> {
                viewModel.refreshUsbDevices()
            }
            Intent.ACTION_VIEW -> {
                val uri: Uri = intent.data ?: return
                lifecycleScope.launch {
                    val result = withContext(Dispatchers.IO) {
                        runCatching { GraphExportShareManager.readUriText(this@MainActivity, uri) }
                    }
                    result.onSuccess { (fileName, content) ->
                        viewModel.openParsedFile(fileName, content)
                    }.onFailure { err ->
                        viewModel.showMessage(err.message ?: "Could not open file")
                    }
                }
            }
        }
    }
}
