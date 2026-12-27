package com.printdeck.android.ui.device

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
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
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.printdeck.android.PrintDeckApp
import com.printdeck.android.model.MaintenanceStore
import com.printdeck.android.ui.ConfirmDialog
import com.printdeck.android.ui.ReadingRow
import com.printdeck.android.ui.Section
import com.printdeck.android.ui.settings.Scaffoldish
import com.printdeck.android.ui.theme.LocalStatusColors
import uniffi.p1s_ffi.BedPoint
import uniffi.p1s_ffi.CommandResult
import uniffi.p1s_ffi.ConnectionState
import uniffi.p1s_ffi.PrinterSession
import java.text.DateFormat
import java.util.Date
import kotlin.math.ceil

@Composable
fun MaintenanceScreen(app: PrintDeckApp, onBack: () -> Unit) {
    val store = app.maintenance
    val items by store.items.collectAsStateWithLifecycle()
    val base by store.baseHours.collectAsStateWithLifecycle()
    // Print hours change with the history.
    app.history.entries.collectAsStateWithLifecycle().value
    var confirmReset by remember { mutableStateOf(false) }
    Scaffoldish("Maintenance", onBack) {
        Column(Modifier.testTag("maintenance.screen"), verticalArrangement = Arrangement.spacedBy(20.dp)) {
            Section(null, footer = "Counted from prints this phone watched. Add the hours from the printer's screen (Settings, Device) if it printed before.") {
                ReadingRow("Print hours", "%.1f".format(store.printHours))
                Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text("Hours before this phone", Modifier.weight(1f))
                    IconButton(onClick = { store.setBaseHours(base - 10) }, enabled = base >= 10) { Text("−", style = MaterialTheme.typography.titleLarge) }
                    Text("%,d".format(base.toInt()))
                    IconButton(onClick = { store.setBaseHours(base + 10) }) { Text("+", style = MaterialTheme.typography.titleLarge) }
                }
            }
            Section("Tasks") {
                items.forEachIndexed { i, item -> MaintenanceRow(app, item, store.hoursLeft(item), divider = i < items.lastIndex) }
            }
            MaintenanceMoves(app)
            Section(null) {
                TextButton(onClick = { confirmReset = true }, modifier = Modifier.padding(horizontal = 8.dp)) {
                    Text("Mark everything as done now", color = MaterialTheme.colorScheme.error)
                }
            }
        }
    }
    if (confirmReset) ConfirmDialog("Mark every task as done?",
        "Every countdown starts again from the current print hours, and intervals go back to the defaults.", "Mark all done",
        onConfirm = { store.reset() }, onDismiss = { confirmReset = false })
}

@Composable
private fun MaintenanceRow(app: PrintDeckApp, item: MaintenanceStore.Item, left: Double, divider: Boolean) {
    var open by rememberSaveable(item.id) { mutableStateOf(false) }
    val orange = LocalStatusColors.current.orange
    Column(Modifier.testTag("maintenance.${item.id}")) {
        Row(Modifier.fillMaxWidth().clickable { open = !open }.padding(horizontal = 16.dp, vertical = 12.dp), verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(item.title)
                LinearProgressIndicator(progress = { (1 - left / item.intervalHours).toFloat().coerceIn(0f, 1f) }, modifier = Modifier.fillMaxWidth(),
                    color = if (left <= 0) orange else MaterialTheme.colorScheme.primary)
            }
            Spacer(Modifier.width(12.dp))
            Text(if (left <= 0) "Due" else "${ceil(left).toInt()} h", color = if (left <= 0) orange else MaterialTheme.colorScheme.onSurfaceVariant)
        }
        if (open) {
            Column(Modifier.padding(horizontal = 16.dp).padding(bottom = 8.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(item.detail, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text("Every ${item.intervalHours.toInt()} h", Modifier.weight(1f))
                    IconButton(onClick = { app.maintenance.setInterval(item.id, (item.intervalHours - 10).coerceAtLeast(10.0)) }) { Text("−", style = MaterialTheme.typography.titleLarge) }
                    IconButton(onClick = { app.maintenance.setInterval(item.id, (item.intervalHours + 10).coerceAtMost(5000.0)) }) { Text("+", style = MaterialTheme.typography.titleLarge) }
                }
                item.doneOn?.let { Text("Last done ${DateFormat.getDateInstance(DateFormat.MEDIUM).format(Date(it))}", color = MaterialTheme.colorScheme.onSurfaceVariant) }
                TextButton(onClick = { markDone(app, item) }, modifier = Modifier.testTag("maintenance.done.${item.id}")) { Text("Mark as done") }
            }
        }
        if (divider) androidx.compose.material3.HorizontalDivider(Modifier.padding(start = 16.dp), color = MaterialTheme.colorScheme.outlineVariant)
    }
}

/** Marked done by mistake is one tap back, from the banner's Undo. */
private fun markDone(app: PrintDeckApp, item: MaintenanceStore.Item) {
    val store = app.maintenance
    val before = item.doneAtHours to item.doneOn
    store.markDone(item.id)
    val id = java.util.UUID.randomUUID()
    app.undo.record("Mark ${item.title} done", id, undo = { store.restoreDone(item.id, before.first, before.second) }, redo = { store.markDone(item.id) })
    app.printer.show("${item.title}: marked done", false, app.undo.lastStepId)
}

private class Move(val id: String, val title: String, val detail: String, val run: suspend (PrinterSession) -> CommandResult)

/** Moves that help with the jobs above. Each asks first and needs the printer homed and idle. */
@Composable
private fun MaintenanceMoves(app: PrintDeckApp) {
    val printer = app.printer
    val conn by printer.connection.collectAsStateWithLifecycle()
    val homed by printer.homed.collectAsStateWithLifecycle()
    val s by printer.status.collectAsStateWithLifecycle()
    val ready = conn is ConnectionState.Connected && homed && s?.jobActive != true
    var pending by remember { mutableStateOf<Move?>(null) }
    val t = remember { uniffi.p1s_ffi.printerTravel() }
    val w = t.xMax; val d = t.yMax
    val moves = remember(w, d) {
        listOf(
            Move("front", "Toolhead to the front", "Brings the toolhead to the front middle, for a nozzle swap or cleaning the hotend.") { it.moveTo(w / 2, 20f, null, 3000u) },
            Move("bed", "Lower the bed", "Drops the bed to 200 mm so you can reach the plate and the lead screws.") { it.moveTo(null, null, 200f, 600u) },
            Move("rods", "Spread the oil on the rods", "Runs the toolhead slowly round the edge of its travel three times, after you've oiled the rods.") {
                val m = 10f
                val loop = listOf(BedPoint(m, m), BedPoint(w - m, m), BedPoint(w - m, d - m), BedPoint(m, d - m))
                it.tracePath(loop + loop + loop + listOf(loop[0]), 0f, 1800u)
            },
            Move("screws", "Spread the grease on the lead screws", "Moves the bed slowly down to 200 mm and back up to 20 mm, after you've greased the screws.") {
                it.moveTo(null, null, 200f, 480u)
                it.moveTo(null, null, 20f, 480u)
            },
        )
    }
    Section("Maintenance moves", footer = when {
        ready -> null
        homed -> "Off while a print is loaded or the printer isn't connected."
        else -> "Home the printer on Controls first."
    }) {
        moves.forEachIndexed { i, m ->
            Column(Modifier.fillMaxWidth().clickable(enabled = ready && !com.printdeck.android.ui.sending(app, "maintenance.move")) { pending = m }.padding(horizontal = 16.dp, vertical = 10.dp)) {
                Text(m.title, color = if (ready) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant)
                Text(m.detail, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            if (i < moves.lastIndex) androidx.compose.material3.HorizontalDivider(Modifier.padding(start = 16.dp), color = MaterialTheme.colorScheme.outlineVariant)
        }
        com.printdeck.android.ui.CommandStatus(app, "maintenance.move", modifier = Modifier.padding(bottom = 8.dp))
    }
    pending?.let { m ->
        ConfirmDialog(m.title, m.detail + " Keep hands out while it moves.", "Start", destructive = false,
            onConfirm = { printer.perform(m.title, key = "maintenance.move", then = { printer.forgetToolhead() }, op = m.run) }, onDismiss = { pending = null })
    }
}
