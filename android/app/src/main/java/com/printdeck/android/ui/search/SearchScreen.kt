package com.printdeck.android.ui.search

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.automirrored.outlined.Undo
import androidx.compose.material.icons.outlined.Build
import androidx.compose.material.icons.outlined.Block
import androidx.compose.material.icons.outlined.Toys
import androidx.compose.material.icons.outlined.Dashboard
import androidx.compose.material.icons.outlined.Download
import androidx.compose.material.icons.outlined.Explore
import androidx.compose.material.icons.outlined.FolderOpen
import androidx.compose.material.icons.outlined.History
import androidx.compose.material.icons.outlined.Lightbulb
import androidx.compose.material.icons.outlined.Memory
import androidx.compose.material.icons.outlined.Movie
import androidx.compose.material.icons.outlined.Pause
import androidx.compose.material.icons.outlined.PlayArrow
import androidx.compose.material.icons.outlined.Print
import androidx.compose.material.icons.outlined.Queue
import androidx.compose.material.icons.outlined.Refresh
import androidx.compose.material.icons.outlined.Settings
import androidx.compose.material.icons.outlined.SimCard
import androidx.compose.material.icons.outlined.Star
import androidx.compose.material.icons.outlined.Tune
import androidx.compose.material.icons.outlined.ViewInAr
import androidx.compose.material.icons.outlined.Videocam
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextField
import androidx.compose.material3.TextFieldDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.printdeck.android.PrintDeckApp
import com.printdeck.android.ui.settings.SettingsPage
import uniffi.p1s_ffi.ConnectionState
import uniffi.p1s_ffi.JobState

/** One thing search can find: a command, a screen, a Settings page or a saved model, as on the iPad's palette. */
class SearchHit(
    val id: String,
    val title: String,
    val subtitle: String? = null,
    val icon: ImageVector,
    val keywords: String = "",
    val kind: Int,
    val enabled: Boolean = true,
    val run: () -> Unit,
) {
    /**
     * How well [query] matches, 0 for no match. Every word has to appear;
     * matches at the start of the title or of a word rank above matches
     * inside a word.
     */
    fun score(query: String): Int {
        val words = query.lowercase().split(Regex("\\s+")).filter { it.isNotEmpty() }
        if (words.isEmpty()) return 1
        val t = title.lowercase()
        val hay = "$t ${subtitle.orEmpty().lowercase()} ${keywords.lowercase()}"
        val parts = hay.split(Regex("[^\\p{L}\\p{N}]+"))
        var total = 0
        for (w in words) {
            total += when {
                t.startsWith(w) -> 30
                parts.any { it.startsWith(w) } -> 20
                hay.contains(w) -> 8
                else -> return 0
            }
        }
        return total
    }

    companion object { const val ACTION = 0; const val SCREEN = 1; const val SETTINGS = 2; const val MODEL = 3 }
}

/**
 * Search everything: the iPad's command palette, opened from the search
 * button instead of ⌘K, since a phone has no keyboard. One box over screens,
 * Settings pages, printer commands, undo and saved models.
 */
@Composable
fun SearchScreen(app: PrintDeckApp, onClose: () -> Unit) {
    BackHandler(onBack = onClose)
    var query by rememberSaveable { mutableStateOf("") }
    val status by app.printer.status.collectAsStateWithLifecycle()
    val conn by app.printer.connection.collectAsStateWithLifecycle()
    val models by app.library.models.collectAsStateWithLifecycle()
    val undoRev by app.undo.revision.collectAsStateWithLifecycle()
    val pending by app.printer.pending.collectAsStateWithLifecycle()
    val focus = remember { FocusRequester() }
    LaunchedEffect(Unit) { runCatching { focus.requestFocus() } }
    fun go(page: String) { onClose(); app.openPage.value = page }

    val all = remember(status, conn, models, undoRev, pending) {
        buildList {
            val printer = app.printer
            val connected = conn is ConnectionState.Connected
            app.undo.undoName?.let { add(SearchHit("undo", "Undo $it", icon = Icons.AutoMirrored.Outlined.Undo, kind = SearchHit.ACTION) { onClose(); app.undo.undo() }) }
            app.undo.redoName?.let { add(SearchHit("redo", "Redo $it", icon = Icons.AutoMirrored.Outlined.Undo, kind = SearchHit.ACTION) { onClose(); app.undo.redo() }) }
            val s = status
            if (s?.state == JobState.PAUSED) add(SearchHit("resume", "Resume print", icon = Icons.Outlined.PlayArrow, kind = SearchHit.ACTION, enabled = pending == null) {
                onClose(); printer.perform("Resume", success = "Resumed") { it.resume() }
            }) else if (s?.jobActive == true) add(SearchHit("pause", "Pause print", icon = Icons.Outlined.Pause, kind = SearchHit.ACTION, enabled = pending == null) {
                onClose(); printer.perform("Pause", success = "Paused") { it.pause() }
            })
            if (s?.jobActive == true) add(SearchHit("skip", "Skip parts", "Stop printing some parts of this job", Icons.Outlined.Block,
                "cancel object exclude", SearchHit.ACTION) { go("skip") })
            s?.chamberLight?.let { light ->
                add(SearchHit("light", if (light) "Turn light off" else "Turn light on", "Chamber light", Icons.Outlined.Lightbulb, kind = SearchHit.ACTION, enabled = connected) {
                    onClose(); printer.perform("Chamber light") { it.setLight(!light) }
                })
            }
            add(SearchHit("refresh", "Refresh status", "Ask the printer for a full report", Icons.Outlined.Refresh, kind = SearchHit.ACTION, enabled = connected) {
                onClose(); app.printer.refreshNow()
            })
            add(SearchHit("import", "Import a model file", "Library", Icons.Outlined.Download, kind = SearchHit.ACTION) { go("import") })
            com.printdeck.android.model.LibrarySort.entries.filter { it != app.library.sort }.forEach { sort ->
                add(SearchHit("sort:${sort.name}", "Sort library by ${sort.title.lowercase()}", "Library", Icons.Outlined.Tune, "order arrange", SearchHit.ACTION) {
                    app.library.sort = sort; go("tab:MODELS")
                })
            }
            listOf(
                Triple("tab:PRINTER", "Printer", Icons.Outlined.Dashboard) to "dashboard home status job",
                Triple("tab:CONTROLS", "Controls", Icons.Outlined.Tune) to "heat temperature fans jog move home extrude gcode macro",
                Triple("tab:MODELS", "Library", Icons.Outlined.FolderOpen) to "models saved files",
                Triple("explore", "Explore", Icons.Outlined.Explore) to "printables thingiverse makerworld sites find download",
                Triple("queue", "Print queue", Icons.Outlined.Queue) to "next waiting",
                Triple("history", "History", Icons.Outlined.History) to "past prints finished failed",
                Triple("sdcard", "SD card", Icons.Outlined.SimCard) to "files printer storage",
                Triple("playground", "Playground", Icons.Outlined.Toys) to "draw trace outline spirograph music tilt lithophane text speed shake",
                Triple("cad", "CAD", Icons.Outlined.ViewInAr) to "design model sketch extrude part drawing parameters step stl",
                Triple("device", "Device", Icons.Outlined.Print) to "ams filament nozzle calibration spaghetti",
                Triple("camera", "Camera", Icons.Outlined.Videocam) to "live video picture",
                Triple("maintenance", "Maintenance", Icons.Outlined.Build) to "oil grease clean rods belts",
                Triple("timelapses", "Timelapses", Icons.Outlined.Movie) to "video recording",
                Triple("firmware", "Firmware", Icons.Outlined.Memory) to "version update",
                Triple("settings", "Settings", Icons.Outlined.Settings) to "preferences options",
            ).forEach { (t, kw) -> add(SearchHit("go:${t.first}", t.second, "Go to screen", t.third, kw, SearchHit.SCREEN) { go(t.first) }) }
            SettingsPage.entries.forEach { p ->
                add(SearchHit("settings:${p.name}", p.title, "Settings", Icons.Outlined.Settings, p.keywords, SearchHit.SETTINGS) { go("settings:${p.name}") })
            }
            models.take(300).forEach { m ->
                add(SearchHit("model:${m.id}", m.name, if (m.favorite) "Library · Favorite" else "Library",
                    if (m.favorite) Icons.Outlined.Star else Icons.Outlined.ViewInAr, kind = SearchHit.MODEL) { go("model:${m.id}") })
            }
        }
    }
    val shown = remember(all, query) {
        if (query.isBlank()) all.filter { it.kind != SearchHit.SETTINGS }.take(40)
        else all.map { it to it.score(query) }.filter { it.second > 0 }
            .sortedWith(compareByDescending<Pair<SearchHit, Int>> { it.second }.thenByDescending { it.first.enabled }.thenBy { it.first.kind })
            .take(40).map { it.first }
    }
    Dialog(onDismissRequest = onClose, properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)) {
        androidx.compose.material3.Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
            Column(Modifier.fillMaxSize().statusBarsPadding().imePadding().testTag("search.screen")) {
                Row(Modifier.padding(horizontal = 4.dp, vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                    IconButton(onClick = onClose) { Icon(Icons.AutoMirrored.Outlined.ArrowBack, "Back") }
                    TextField(query, { query = it }, placeholder = { Text("Search screens, settings, commands and models") }, singleLine = true,
                        keyboardOptions = KeyboardOptions(imeAction = ImeAction.Go, autoCorrectEnabled = false),
                        keyboardActions = KeyboardActions(onGo = { shown.firstOrNull { it.enabled }?.run?.invoke() }),
                        colors = TextFieldDefaults.colors(focusedContainerColor = Color.Transparent, unfocusedContainerColor = Color.Transparent),
                        modifier = Modifier.weight(1f).focusRequester(focus).testTag("search.field"))
                }
                HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
                if (shown.isEmpty()) Text("Nothing matches “$query”", color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.fillMaxWidth().padding(28.dp))
                LazyColumn(Modifier.fillMaxSize()) {
                    items(shown, key = { it.id }) { h ->
                        Row(Modifier.fillMaxWidth().clickable(enabled = h.enabled) { h.run() }.heightIn(min = 56.dp).padding(horizontal = 16.dp, vertical = 8.dp)
                            .testTag("search.${h.id}"), verticalAlignment = Alignment.CenterVertically) {
                            Icon(h.icon, null, tint = if (h.enabled) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.size(22.dp))
                            Spacer(Modifier.width(16.dp))
                            Column(verticalArrangement = Arrangement.spacedBy(1.dp)) {
                                Text(h.title, maxLines = 1, color = if (h.enabled) MaterialTheme.colorScheme.onSurface else MaterialTheme.colorScheme.onSurfaceVariant)
                                h.subtitle?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1) }
                            }
                        }
                    }
                }
            }
        }
    }
}
