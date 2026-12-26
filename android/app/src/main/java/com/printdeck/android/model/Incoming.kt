package com.printdeck.android.model

import android.content.Context
import android.net.Uri
import android.provider.OpenableColumns
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.withContext

/** A file to print: picked here, shared from another app, or from the printer's SD card. */
class IncomingFile(val name: String, val bytes: ByteArray) {
    val id = System.nanoTime()
}

/** Where files on their way to the print screen wait. */
class Incoming {
    private val _file = MutableStateFlow<IncomingFile?>(null)
    val file: StateFlow<IncomingFile?> = _file
    fun open(f: IncomingFile) { _file.value = f }
    fun clear() { _file.value = null }

    companion object {
        /** Biggest file read into memory: the same limit the iPad's downloads have. */
        const val MAX_BYTES = 500L * 1024 * 1024

        suspend fun read(context: Context, uri: Uri): IncomingFile = withContext(Dispatchers.IO) {
            val cr = context.contentResolver
            var name = uri.lastPathSegment?.substringAfterLast('/') ?: "model.3mf"
            var size = -1L
            runCatching {
                cr.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)?.use { c ->
                    if (c.moveToFirst()) {
                        c.getString(0)?.let { name = it }
                        if (!c.isNull(1)) size = c.getLong(1)
                    }
                }
            }
            if (size > MAX_BYTES) throw IllegalArgumentException("This file is over 500 MB, too big to open on the phone.")
            val bytes = cr.openInputStream(uri)?.use { it.readBytes() } ?: throw IllegalArgumentException("The file couldn't be opened.")
            IncomingFile(name, bytes)
        }

        /** A sliced 3MF has G-code for at least one plate inside. */
        fun isSliced(f: IncomingFile): Boolean {
            val n = f.name.lowercase()
            if (n.endsWith(".gcode")) return true
            if (!n.endsWith(".3mf")) return false
            return runCatching {
                java.util.zip.ZipInputStream(f.bytes.inputStream()).use { z ->
                    generateSequence { z.nextEntry }.any { it.name.startsWith("Metadata/plate_") && it.name.endsWith(".gcode") }
                }
            }.getOrDefault(false)
        }
    }
}
