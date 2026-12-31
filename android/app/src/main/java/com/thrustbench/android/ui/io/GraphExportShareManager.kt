package com.thrustbench.android.ui.io

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.OpenableColumns
import androidx.core.content.FileProvider
import com.thrustbench.android.core.formats.BitmapChartRenderer
import com.thrustbench.android.core.formats.GraphFormats
import com.thrustbench.android.core.model.ExportFormat
import com.thrustbench.android.core.model.LoadedGraphDocument
import com.thrustbench.android.core.model.ThrustUnit
import com.thrustbench.android.core.model.TimeUnit
import java.io.File

object GraphExportShareManager {
    fun buildExportBytes(
        doc: LoadedGraphDocument,
        format: ExportFormat,
        timeUnit: TimeUnit,
        thrustUnit: ThrustUnit,
        comparisonDoc: LoadedGraphDocument? = null,
        isDark: Boolean = false,
        domainS: Pair<Double, Double>? = null,
    ): ByteArray =
        when (format) {
            ExportFormat.CSV -> GraphFormats.exportCsv(doc).toByteArray(Charsets.UTF_8)
            ExportFormat.THRUST_JSON -> GraphFormats.exportThrustJson(doc, timeUnit, thrustUnit).toByteArray(Charsets.UTF_8)
            ExportFormat.RASP_ENG -> GraphFormats.exportRaspEng(doc).toByteArray(Charsets.UTF_8)
            ExportFormat.SVG -> GraphFormats.buildChartSvg(
                doc = doc,
                timeUnit = timeUnit,
                thrustUnit = thrustUnit,
                comparisonDoc = comparisonDoc,
                isDark = isDark,
                domainS = domainS,
            ).toByteArray(Charsets.UTF_8)
            ExportFormat.PNG -> BitmapChartRenderer.renderPngBytes(
                doc = doc,
                timeUnit = timeUnit,
                thrustUnit = thrustUnit,
                comparisonDoc = comparisonDoc,
                isDark = isDark,
                domainS = domainS,
            )
        }

    fun suggestedFileName(doc: LoadedGraphDocument, format: ExportFormat): String {
        val base = doc.run.name
            .trim()
            .ifEmpty { "thrust-run" }
            .replace(Regex("[^A-Za-z0-9._-]+"), "_")
            .trim('_')
            .ifEmpty { "thrust-run" }
        return "$base.${format.extension}"
    }

    fun shareExport(
        context: Context,
        doc: LoadedGraphDocument,
        format: ExportFormat,
        timeUnit: TimeUnit,
        thrustUnit: ThrustUnit,
        comparisonDoc: LoadedGraphDocument? = null,
        isDark: Boolean = false,
        domainS: Pair<Double, Double>? = null,
    ) {
        val exportsDir = File(context.cacheDir, "exports").apply { mkdirs() }
        val fileName = suggestedFileName(doc, format)
        val outFile = File(exportsDir, fileName)
        val bytes = buildExportBytes(
            doc = doc,
            format = format,
            timeUnit = timeUnit,
            thrustUnit = thrustUnit,
            comparisonDoc = comparisonDoc,
            isDark = isDark,
            domainS = domainS,
        )
        outFile.writeBytes(bytes)

        val uri = FileProvider.getUriForFile(
            context,
            "${context.packageName}.fileprovider",
            outFile,
        )
        val sendIntent = Intent(Intent.ACTION_SEND).apply {
            type = format.mimeType
            putExtra(Intent.EXTRA_STREAM, uri)
            putExtra(Intent.EXTRA_SUBJECT, fileName)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        val chooser = Intent.createChooser(sendIntent, "Share ${format.label}").apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        context.startActivity(chooser)
    }

    fun writeToUri(context: Context, uri: Uri, bytes: ByteArray) {
        context.contentResolver.openOutputStream(uri)?.use { stream ->
            stream.write(bytes)
            stream.flush()
        } ?: error("Could not open destination URI for writing")
    }

    fun readUriText(context: Context, uri: Uri): Pair<String, String> {
        var displayName = uri.lastPathSegment?.substringAfterLast('/') ?: "imported_run"
        context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cursor ->
            if (cursor.moveToFirst()) {
                val idx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                if (idx >= 0) {
                    cursor.getString(idx)?.takeIf { it.isNotBlank() }?.let { displayName = it }
                }
            }
        }
        val text = context.contentResolver.openInputStream(uri)?.use { stream ->
            stream.bufferedReader(Charsets.UTF_8).readText()
        } ?: error("Could not read selected file")
        return displayName to text
    }
}
