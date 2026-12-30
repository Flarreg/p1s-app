package com.printdeck.android.ui.prints

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.CheckCircle
import androidx.compose.material.icons.outlined.KeyboardArrowDown
import androidx.compose.material.icons.outlined.KeyboardArrowUp
import androidx.compose.material.icons.outlined.MoreVert
import androidx.compose.material.icons.outlined.PlayArrow
import androidx.compose.material.icons.outlined.Print
import androidx.compose.material.icons.outlined.Schedule
import androidx.compose.material.icons.outlined.WarningAmber
import androidx.compose.material3.Button
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import com.printdeck.android.ui.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.printdeck.android.PrintDeckApp
import com.printdeck.android.model.Format
import com.printdeck.android.ui.ConfirmDialog
import com.printdeck.android.ui.Section
import com.printdeck.android.ui.theme.LocalStatusColors
import uniffi.p1s_ffi.QueueEntry
import uniffi.p1s_ffi.QueueNext
import uniffi.p1s_ffi.QueueState

/**
 * Prints waiting their turn, as on the iPad (QueueView). Nothing starts by
 * itself: after each print the person confirms the plate is clear. The iPad
 * reorders by dragging; here each row's menu moves it up or down.
 */
@Composable
fun QueueSection(app: PrintDeckApp, onOpenLibrary: () -> Unit) {
    val lib = app.library
    val queue by lib.queue.collectAsStateWithLifecycle()
    val next by lib.next.collectAsStateWithLifecycle()
    val upload by lib.upload.collectAsStateWithLifecycle()
    val status by app.printer.status.collectAsStateWithLifecycle()
    var confirmClear by remember { mutableStateOf(false) }
    LaunchedEffect(Unit) { lib.reloadQueue() }

    if (queue.isEmpty()) {
        Column(Modifier.fillMaxWidth().padding(vertical = 32.dp, horizontal = 16.dp), horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Text("The queue is empty", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
            Text("Add prints from your library, then start them one after another.", color = MaterialTheme.colorScheme.onSurfaceVariant)
            Button(onClick = onOpenLibrary, modifier = Modifier.testTag("queue.openLibrary")) { Text("Open the library") }
        }
        return
    }

    // The state in words, and the one action when there is one.
    Section(null) {
        Column(Modifier.fillMaxWidth().padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            val u = upload
            if (u != null) {
                LinearProgressIndicator(progress = { u }, modifier = Modifier.fillMaxWidth(), drawStopIndicator = {})
                Text(if (u < 1f) "Uploading ${(u * 100).toInt()}%…" else "Starting…", color = MaterialTheme.colorScheme.onSurfaceVariant)
            } else when (next) {
                is QueueNext.Empty -> Text("Everything in the queue is done or needs a retry.")
                is QueueNext.Printing -> Text("Printing ${status?.jobName ?: "the current item"}. The next one waits until you clear the plate.")
                is QueueNext.PrinterBusy -> Text("The printer is busy with another job.")
                is QueueNext.PrinterUnknown -> Text("Waiting for the printer to connect.")
                is QueueNext.ClearPlate -> {
                    Text("The last print is done. Take it off and clear the plate.")
                    Button(onClick = { confirmClear = true }, modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp).testTag("queue.start")) {
                        Icon(Icons.Outlined.PlayArrow, null); Spacer(Modifier.width(6.dp)); Text("The plate is clear, start next")
                    }
                }
                is QueueNext.Ready -> {
                    Text("The printer is free for the next one.")
                    Button(onClick = { confirmClear = true }, modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp).testTag("queue.start")) {
                        Icon(Icons.Outlined.PlayArrow, null); Spacer(Modifier.width(6.dp)); Text("Start the next print")
                    }
                }
            }
        }
    }

    Section("Up next", trailing = if (queue.any { it.state is QueueState.Done || it.state is QueueState.Failed }) ({
        TextButton(onClick = { lib.clearFinished() }, modifier = Modifier.testTag("queue.clearFinished")) { Text("Clear finished") }
    }) else null, footer = "Each print uses the settings it was queued with.") {
        queue.forEachIndexed { i, e -> QueueRow(app, e, i, queue.size) }
    }

    if (confirmClear) {
        ConfirmDialog(
            title = "Is the build plate clear?",
            message = "The next print starts on the plate as it is now.",
            confirm = "The plate is clear, start next",
            destructive = false,
            onConfirm = { lib.plateIsClearStartNext() },
            onDismiss = { confirmClear = false },
        )
    }
}

@Composable
private fun QueueRow(app: PrintDeckApp, e: QueueEntry, index: Int, count: Int) {
    val lib = app.library
    val colors = LocalStatusColors.current
    var menu by remember { mutableStateOf(false) }
    Row(Modifier.fillMaxWidth().padding(start = 16.dp, end = 4.dp, top = 8.dp, bottom = 8.dp).testTag("queue.row.$index"),
        verticalAlignment = Alignment.CenterVertically) {
        when (e.state) {
            is QueueState.Waiting -> Icon(Icons.Outlined.Schedule, "Waiting", tint = MaterialTheme.colorScheme.onSurfaceVariant)
            is QueueState.Printing -> Icon(Icons.Outlined.Print, "Printing", tint = MaterialTheme.colorScheme.primary)
            is QueueState.Done -> Icon(Icons.Outlined.CheckCircle, "Done", tint = colors.green)
            is QueueState.Failed -> Icon(Icons.Outlined.WarningAmber, "Failed", tint = colors.orange)
        }
        Column(Modifier.weight(1f).padding(horizontal = 14.dp)) {
            Text(e.modelName.ifEmpty { "Removed model" }, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(detail(e), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 2)
        }
        if (e.copies > 1u) Text("×${e.copies}", color = MaterialTheme.colorScheme.onSurfaceVariant)
        if (e.state !is QueueState.Printing) Box {
            IconButton(onClick = { menu = true }) { Icon(Icons.Outlined.MoreVert, "Actions for ${e.modelName}") }
            DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                if (index > 0) DropdownMenuItem(text = { Text("Move up") }, leadingIcon = { Icon(Icons.Outlined.KeyboardArrowUp, null) },
                    onClick = { menu = false; lib.move(index, index - 1) })
                if (index < count - 1) DropdownMenuItem(text = { Text("Move down") }, leadingIcon = { Icon(Icons.Outlined.KeyboardArrowDown, null) },
                    onClick = { menu = false; lib.move(index, index + 1) })
                if (e.state is QueueState.Failed) DropdownMenuItem(text = { Text("Try again") }, onClick = { menu = false; lib.retry(e) })
                DropdownMenuItem(text = { Text("Remove", color = MaterialTheme.colorScheme.error) }, onClick = { menu = false; lib.remove(e) },
                    modifier = Modifier.testTag("queue.remove"))
            }
        }
    }
}

private fun detail(e: QueueEntry): String {
    val parts = mutableListOf("Plate ${e.plate}", Format.duration(e.printMinutes))
    val r = e.request
    parts += if (r.useAms) "AMS" else "External spool"
    if (r.timelapse) parts += "Timelapse"
    if (!r.bedLeveling) parts += "No bed leveling"
    if (r.flowCalibration) parts += "Flow dynamics calibration"
    (e.state as? QueueState.Failed)?.let { parts += it.reason }
    return parts.joinToString(" · ")
}
