package com.printdeck.android.ui.print

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Description
import androidx.compose.material.icons.outlined.Folder
import androidx.compose.material.icons.outlined.MoreVert
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.SegmentedButtonDefaults
import com.printdeck.android.ui.SegmentedButton
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.printdeck.android.PrintDeckApp
import com.printdeck.android.model.Incoming
import com.printdeck.android.model.describe
import com.printdeck.android.ui.ConfirmDialog
import com.printdeck.android.ui.Section
import kotlinx.coroutines.launch
import uniffi.p1s_ffi.CommandResult
import uniffi.p1s_ffi.ConnectionState
import uniffi.p1s_ffi.SdFile
import java.text.DateFormat
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Locale

/** The Prints tab: open a sliced file to print, and the files on the printer's SD card. */
@Composable
fun PrintsScreen(app: PrintDeckApp, onStarted: () -> Unit, onOpenLibrary: () -> Unit = {}) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var pickError by remember { mutableStateOf<String?>(null) }
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        if (uri == null) return@rememberLauncherForActivityResult
        scope.launch {
            try {
                val f = Incoming.read(context, uri)
                if (Incoming.isSliced(f)) {
                    pickError = null
                    app.incoming.open(f)
                } else {
                    pickError = "${f.name} isn't sliced yet. Open it from Explore to slice it on your slice server."
                }
            } catch (e: Exception) {
                pickError = e.message ?: "The file couldn't be opened."
            }
        }
    }

    var tab by androidx.compose.runtime.saveable.rememberSaveable { mutableStateOf(0) }

    val openReq by app.openPage.collectAsStateWithLifecycle()

    androidx.compose.runtime.LaunchedEffect(openReq) {
        when (openReq) { "queue" -> 0; "history" -> 1; "sdcard" -> 2; else -> null }?.let { tab = it; app.openPage.value = null }
    }
    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState()).statusBarsPadding().padding(horizontal = 16.dp).padding(top = 12.dp, bottom = 24.dp),
        verticalArrangement = Arrangement.spacedBy(20.dp),
    ) {
        Text("Prints", style = MaterialTheme.typography.headlineLarge, fontWeight = FontWeight.SemiBold, modifier = Modifier.padding(horizontal = 2.dp))
        Section("Print a file", footer = "A sliced 3MF prints with its full settings. You can also share a 3MF to PrintDeck from another app.") {
            // A plain row, as in a settings list, not a lone button in a box.
            androidx.compose.foundation.layout.Row(
                Modifier.fillMaxWidth().clickable { picker.launch(arrayOf("*/*")) }.heightIn(min = 56.dp)
                    .padding(horizontal = 16.dp, vertical = 12.dp).testTag("prints.choose"),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Icon(androidx.compose.material.icons.Icons.Outlined.FileOpen, null, tint = MaterialTheme.colorScheme.primary, modifier = Modifier.size(22.dp))
                androidx.compose.foundation.layout.Spacer(Modifier.width(14.dp))
                Text("Choose a file", style = MaterialTheme.typography.bodyLarge, color = MaterialTheme.colorScheme.primary, modifier = Modifier.weight(1f))
                Icon(androidx.compose.material.icons.Icons.AutoMirrored.Outlined.KeyboardArrowRight, null, tint = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            pickError?.let { Text(it, color = MaterialTheme.colorScheme.error, modifier = Modifier.padding(start = 16.dp, end = 16.dp, bottom = 16.dp)) }
        }
        // The iPad's Print queue and History screens, and its SD card screen, as three parts of one tab.
        SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth()) {
            listOf("Queue", "History", "SD card").forEachIndexed { i, t ->
                SegmentedButton(
                    selected = tab == i, onClick = { tab = i },
                    shape = SegmentedButtonDefaults.itemShape(i, 3),
                    label = { Text(t) }, modifier = Modifier.testTag("prints.tab.$i"),
                )
            }
        }
        when (tab) {
            0 -> com.printdeck.android.ui.prints.QueueSection(app, onOpenLibrary)
            1 -> com.printdeck.android.ui.prints.HistorySection(app) { picker.launch(arrayOf("*/*")) }
            else -> SdCardSection(app, onStarted)
        }
    }
}

@Composable
private fun SdCardSection(app: PrintDeckApp, onStarted: () -> Unit) {
    val printer = app.printer
    val conn by printer.connection.collectAsStateWithLifecycle()
    val scope = rememberCoroutineScope()
    var files by remember { mutableStateOf<List<SdFile>?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var loading by remember { mutableStateOf(false) }
    var working by remember { mutableStateOf<String?>(null) }
    var toDelete by remember { mutableStateOf<SdFile?>(null) }
    var toReprint by remember { mutableStateOf<SdFile?>(null) }

    suspend fun reload() {
        loading = true
        try {
            files = printer.listFiles().filter { !it.name.startsWith(".") }.sortedByDescending { listingDate(it.modified) }
            error = null
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (e: Exception) {
            error = describe(e)
        }
        loading = false
    }
    suspend fun delete(f: SdFile) {
        try {
            printer.deleteFile(f.name)
            printer.show("Deleted ${f.name}", false)
            reload()
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (e: Exception) {
            printer.show(e)
        }
    }
    LaunchedEffect(conn is ConnectionState.Connected) { if (conn is ConnectionState.Connected) reload() }

    Section("SD card", trailing = {
        TextButton(onClick = { scope.launch { reload() } }, enabled = !loading) { Text("Read again") }
    }) {
        when {
            conn !is ConnectionState.Connected -> Text("Connect to the printer to see its SD card.", modifier = Modifier.padding(16.dp), color = MaterialTheme.colorScheme.onSurfaceVariant)
            loading && files == null -> Row(Modifier.padding(16.dp), verticalAlignment = Alignment.CenterVertically) {
                CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp); Text("  Reading the SD card…")
            }
            error != null -> Row(Modifier.fillMaxWidth().padding(start = 16.dp, end = 8.dp, top = 8.dp, bottom = 8.dp).testTag("sd.error"), verticalAlignment = Alignment.CenterVertically) {
                Text(error ?: "", Modifier.weight(1f), color = MaterialTheme.colorScheme.error)
                TextButton(onClick = { scope.launch { reload() } }, enabled = !loading, modifier = Modifier.testTag("sd.retry")) { Text("Try again") }
            }
            files.isNullOrEmpty() -> Text("SD card is empty", modifier = Modifier.padding(16.dp).testTag("sd.empty"), color = MaterialTheme.colorScheme.onSurfaceVariant)
            else -> files?.forEach { f ->
                SdRow(f, busy = working == f.name, onPrint = { toReprint = f },
                    onDelete = { if (app.settings.bool(com.printdeck.android.model.SettingKey.confirmDeleteFiles)) toDelete = f else scope.launch { delete(f) } },
                    onSave = {
                        scope.launch {
                            working = f.name
                            try {
                                val data = printer.downloadFile(f.name)
                                app.library.add(data, f.name.removeSuffix(".3mf").removeSuffix(".gcode"))
                            } catch (e: kotlinx.coroutines.CancellationException) { throw e } catch (e: Exception) { printer.show(e) }
                            working = null
                        }
                    })
            }
        }
    }

    toReprint?.let { f ->
        ConfirmDialog(
            title = "Print ${f.name} again?",
            message = "Uses the file already on the SD card, with AMS trays matched automatically. Check the build plate is clear first.",
            confirm = "Print again",
            destructive = false,
            onConfirm = {
                scope.launch {
                    val s = printer.status.value
                    if (s != null && s.jobActive) { printer.show("The printer is busy with ${s.jobName ?: "a job"}", true); return@launch }
                    if (working != null || !app.alerts.clearToPrint()) return@launch
                    working = f.name
                    printer.reprintSd(f.name, { plate -> preferredRequest(app, plate) }) { ok ->
                        working = null
                        if (ok) onStarted()
                    }
                }
            },
            onDismiss = { toReprint = null },
        )
    }
    toDelete?.let { f ->
        ConfirmDialog(
            title = "Delete ${f.name}?",
            message = "This can't be undone.",
            confirm = "Delete from SD card",
            onConfirm = { scope.launch { delete(f) } },
            onDismiss = { toDelete = null },
        )
    }
}

@Composable
private fun SdRow(f: SdFile, busy: Boolean, onPrint: () -> Unit, onDelete: () -> Unit, onSave: () -> Unit) {
    var menu by remember { mutableStateOf(false) }
    val printable = !f.isDir && (f.name.endsWith(".3mf", true) || f.name.endsWith(".gcode", true))
    Row(Modifier.fillMaxWidth().padding(start = 16.dp, end = 4.dp, top = 6.dp, bottom = 6.dp), verticalAlignment = Alignment.CenterVertically) {
        Icon(if (f.isDir) Icons.Outlined.Folder else Icons.Outlined.Description, contentDescription = null, tint = MaterialTheme.colorScheme.onSurfaceVariant)
        Column(Modifier.weight(1f).padding(horizontal = 14.dp)) {
            Text(f.name, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(
                if (f.isDir) listingText(f.modified) else "${bytes(f.size.toLong())} · ${listingText(f.modified)}",
                style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
        if (busy) CircularProgressIndicator(Modifier.size(20.dp).padding(end = 12.dp), strokeWidth = 2.dp)
        else if (!f.isDir) Box {
            IconButton(onClick = { menu = true }) { Icon(Icons.Outlined.MoreVert, contentDescription = "Actions for ${f.name}") }
            DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                if (printable) DropdownMenuItem(text = { Text("Print again") }, onClick = { menu = false; onPrint() })
                if (printable) DropdownMenuItem(text = { Text("Save to library") }, onClick = { menu = false; onSave() })
                DropdownMenuItem(text = { Text("Delete from SD card", color = MaterialTheme.colorScheme.error) }, onClick = { menu = false; onDelete() })
            }
        }
    }
}

private fun bytes(v: Long): String = when {
    v >= 1_000_000_000 -> "%.1f GB".format(v / 1e9)
    v >= 1_000_000 -> "%.1f MB".format(v / 1e6)
    v >= 1_000 -> "%.0f KB".format(v / 1e3)
    else -> "$v bytes"
}

/** The printer lists "Dec 14 10:02" (this year, 24-hour) or "Dec 14 2025" (older). */
internal fun listingDate(raw: String): Long {
    val now = Calendar.getInstance()
    for ((pattern, addYear) in listOf("MMM d HH:mm" to true, "MMM d yyyy" to false)) {
        val parsed = runCatching { SimpleDateFormat(pattern, Locale.US).parse(raw.trim().replace(Regex("\\s+"), " ")) }.getOrNull() ?: continue
        val c = Calendar.getInstance().apply { time = parsed }
        if (addYear) {
            c.set(Calendar.YEAR, now.get(Calendar.YEAR))
            if (c.after(now)) c.add(Calendar.YEAR, -1)
        }
        return c.timeInMillis
    }
    return 0
}

internal fun listingText(raw: String): String {
    val t = listingDate(raw)
    if (t == 0L) return raw
    return DateFormat.getDateTimeInstance(DateFormat.MEDIUM, DateFormat.SHORT).format(java.util.Date(t))
}
