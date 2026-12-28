package com.printdeck.android.ui.prints

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.text.format.DateUtils
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Cancel
import androidx.compose.material.icons.outlined.CheckCircle
import androidx.compose.material.icons.outlined.MoreVert
import androidx.compose.material.icons.outlined.StopCircle
import androidx.compose.material3.Button
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.VerticalDivider
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.printdeck.android.PrintDeckApp
import com.printdeck.android.model.Format
import com.printdeck.android.model.IncomingFile
import com.printdeck.android.model.PrintHistory
import com.printdeck.android.model.SettingKey
import com.printdeck.android.ui.ConfirmDialog
import com.printdeck.android.ui.Section
import com.printdeck.android.ui.common.SmartSearchField
import com.printdeck.android.model.SmartSearchState
import com.printdeck.android.ui.theme.LocalStatusColors
import kotlinx.coroutines.launch
import uniffi.p1s_ffi.SearchFilter
import uniffi.p1s_ffi.SearchItem
import java.text.DateFormat
import java.util.Calendar
import java.util.Date

private enum class Show(val title: String) { ALL("All"), FINISHED("Finished"), FAILED("Failed"), CANCELLED("Canceled") }

private val KEYS = listOf("result", "date")
private val VALUES = mapOf("result" to listOf("Finished", "Failed", "Canceled"), "date" to listOf("today", "this week", "this month", "this year"))

/** Every print this phone watched, newest first, grouped by day, as on the iPad (HistoryView). */
@Composable
fun HistorySection(app: PrintDeckApp, onStartPrint: () -> Unit) {
    val history = app.history
    val entries by history.entries.collectAsStateWithLifecycle()
    var show by rememberSaveable { mutableStateOf(Show.ALL) }
    var query by remember { mutableStateOf(SmartSearchState()) }
    var confirmClear by remember { mutableStateOf(false) }

    if (entries.isEmpty()) {
        Column(Modifier.fillMaxWidth().padding(vertical = 32.dp, horizontal = 16.dp), horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Text("No prints yet", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
            Text("Prints show up here when they finish, fail or are canceled while the app is connected.",
                color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.Center)
            Button(onClick = onStartPrint) { Text("Start a print") }
        }
        return
    }

    val shown = remember(entries, show, query) {
        val base = entries.filter { show == Show.ALL || it.outcome.name == show.name }
        if (query.isEmpty) base else {
            val items = base.map { e ->
                SearchItem(e.id, e.name, listOfNotNull(e.errorCode), "History",
                    listOf(SearchFilter("result", e.outcome.title.lowercase())), e.ended / 1000)
            }
            val hits = uniffi.p1s_ffi.searchItems(query.query(KEYS), items, System.currentTimeMillis() / 1000).map { it.id }.toSet()
            base.filter { it.id in hits }
        }
    }

    SmartSearchField(query, { query = it }, "Search prints", VALUES)
    SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth()) {
        Show.entries.forEachIndexed { i, s ->
            SegmentedButton(selected = show == s, onClick = { show = s }, shape = SegmentedButtonDefaults.itemShape(i, Show.entries.size),
                label = { Text(s.title, maxLines = 1) })
        }
    }
    Summary(history.summary(shown))

    if (shown.isEmpty()) {
        Text("No prints match.", color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(16.dp))
    }
    groupByDay(shown).forEach { (day, list) ->
        Section(dayTitle(day)) { list.forEach { HistoryRow(app, it) } }
    }
    TextButton(onClick = {
        if (app.settings.bool(SettingKey.confirmClearHistory)) confirmClear = true else history.clear()
    }, modifier = Modifier.testTag("history.clear")) { Text("Clear history", color = MaterialTheme.colorScheme.error) }

    if (confirmClear) {
        ConfirmDialog(
            title = "Clear print history?",
            message = "This can't be undone.",
            confirm = if (entries.size == 1) "Clear 1 print" else "Clear ${entries.size} prints",
            onConfirm = { history.clear() },
            onDismiss = { confirmClear = false },
        )
    }
}

@Composable
private fun Summary(s: PrintHistory.Summary) {
    // One strip with three figures, not three boxes.
    Section(null) {
        Row(Modifier.fillMaxWidth().height(androidx.compose.foundation.layout.IntrinsicSize.Min).padding(vertical = 12.dp)) {
            Metric("Prints", "${s.count}", "${s.finished} finished")
            VerticalDivider(Modifier.padding(vertical = 4.dp))
            Metric("Success rate", s.successRate?.let { "${(it * 100).toInt()}%" } ?: "–", "Cancels not counted")
            VerticalDivider(Modifier.padding(vertical = 4.dp))
            Metric("Print time", Format.duration((s.printTimeMs.coerceAtLeast(0) / 60_000).toUInt()), "Where the start was seen")
        }
    }
}

@Composable
private fun androidx.compose.foundation.layout.RowScope.Metric(title: String, value: String, detail: String) {
    Column(Modifier.weight(1f).padding(horizontal = 12.dp), verticalArrangement = Arrangement.spacedBy(2.dp)) {
        Text(title, style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
        Text(value, style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.SemiBold)
        Text(detail, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 2)
    }
}

@Composable
private fun HistoryRow(app: PrintDeckApp, e: PrintHistory.Entry) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val colors = LocalStatusColors.current
    var menu by remember { mutableStateOf(false) }
    val time = DateFormat.getTimeInstance(DateFormat.SHORT)
    Row(Modifier.fillMaxWidth().padding(start = 16.dp, end = 4.dp, top = 8.dp, bottom = 8.dp).testTag("history.row"),
        verticalAlignment = Alignment.CenterVertically) {
        when (e.outcome) {
            PrintHistory.Outcome.FINISHED -> Icon(Icons.Outlined.CheckCircle, null, tint = colors.green)
            PrintHistory.Outcome.FAILED -> Icon(Icons.Outlined.Cancel, null, tint = colors.red)
            PrintHistory.Outcome.CANCELLED -> Icon(Icons.Outlined.StopCircle, null, tint = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        Column(Modifier.weight(1f).padding(horizontal = 14.dp)) {
            Text(e.name, fontWeight = FontWeight.Medium, maxLines = 1, overflow = TextOverflow.Ellipsis)
            val parts = mutableListOf<String>()
            val end = time.format(Date(e.ended))
            parts += e.started?.let { "${time.format(Date(it))} to $end" } ?: "Ended $end"
            if (e.outcome != PrintHistory.Outcome.FINISHED) parts += e.outcome.title
            e.errorCode?.let { parts += "Error $it" }
            e.totalLayers?.let { parts += "$it layers" }
            Text(parts.joinToString(" · "), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        Text(e.durationMs?.let { Format.duration((it.coerceAtLeast(0) / 60_000).toUInt()) } ?: "–", color = MaterialTheme.colorScheme.onSurfaceVariant)
        Box {
            IconButton(onClick = { menu = true }) { Icon(Icons.Outlined.MoreVert, "Actions for ${e.name}") }
            DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                app.library.model(e.name)?.let { saved ->
                    DropdownMenuItem(text = { Text("Print again") }, onClick = {
                        menu = false
                        scope.launch { app.library.data(saved)?.let { app.incoming.open(IncomingFile(saved.name + ".gcode.3mf", it)) } }
                    })
                }
                DropdownMenuItem(text = { Text("Copy name") }, onClick = {
                    menu = false
                    context.getSystemService(ClipboardManager::class.java)?.setPrimaryClip(ClipData.newPlainText("Print name", e.name))
                })
                DropdownMenuItem(text = { Text("Delete", color = MaterialTheme.colorScheme.error) }, onClick = { menu = false; app.history.delete(setOf(e.id)) })
            }
        }
    }
}

private fun groupByDay(list: List<PrintHistory.Entry>): List<Pair<Long, List<PrintHistory.Entry>>> {
    val out = mutableListOf<Pair<Long, MutableList<PrintHistory.Entry>>>()
    val c = Calendar.getInstance()
    for (e in list) {
        c.timeInMillis = e.ended
        c.set(Calendar.HOUR_OF_DAY, 0); c.set(Calendar.MINUTE, 0); c.set(Calendar.SECOND, 0); c.set(Calendar.MILLISECOND, 0)
        val day = c.timeInMillis
        if (out.lastOrNull()?.first == day) out.last().second += e else out += day to mutableListOf(e)
    }
    return out
}

private fun dayTitle(day: Long): String = when {
    DateUtils.isToday(day) -> "Today"
    DateUtils.isToday(day + DateUtils.DAY_IN_MILLIS) -> "Yesterday"
    else -> java.text.SimpleDateFormat(android.text.format.DateFormat.getBestDateTimePattern(java.util.Locale.getDefault(), "EEEEMMMd"), java.util.Locale.getDefault()).format(Date(day))
}
