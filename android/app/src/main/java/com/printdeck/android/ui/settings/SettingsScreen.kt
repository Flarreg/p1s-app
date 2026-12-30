package com.printdeck.android.ui.settings

import android.Manifest
import android.content.Intent
import android.os.Build
import android.provider.Settings as AndroidSettings
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.ui.draw.clip
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.automirrored.outlined.KeyboardArrowRight
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material.icons.outlined.KeyboardArrowDown
import androidx.compose.material.icons.outlined.KeyboardArrowUp
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import com.printdeck.android.ui.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import com.printdeck.android.ui.Switch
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
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.printdeck.android.PrintDeckApp
import com.printdeck.android.model.Appearance
import com.printdeck.android.model.Page
import com.printdeck.android.model.PrintDefaults
import com.printdeck.android.model.PrintNotifier
import com.printdeck.android.model.Settings
import com.printdeck.android.model.SmartSearchState
import com.printdeck.android.ui.ConfirmDialog
import com.printdeck.android.ui.Section
import com.printdeck.android.ui.common.SmartSearchField
import com.printdeck.android.ui.explore.ExploreSettingsDialog
import com.printdeck.android.ui.setup.SetupScreen

/** A settings page: its title, the words search finds it by, and the group it sits in. */
enum class SettingsPage(val title: String, val keywords: String) {
    PRINTER("Printer connection", "ip address host serial access code lan certificate ports"),
    PRINTERS("Saved printers", "switch add another second printer forget"),
    DEMO("Demo printer", "demo simulated pretend fake test try without printer runout fault offline pace"),
    CONTROLS("Controls", "jog move nozzle toolhead speed step heater temperature warn extrude gcode console keyboard arrows"),
    CAMERA("Camera", "video live stream start automatically frame rate fps battery"),
    DETECTION("Failure detection", "spaghetti watch ai camera failure detect loose part pause notify sensitivity"),
    SAFETY("Warnings and safety", "warning confirm ask alert maintenance critical hold block delete stop"),
    ALERTS("Alerts and banners", "banner notification notify reminder finish done duration confirmation messages"),
    PRINTING("Print defaults", "ams timelapse bed leveling flow calibration vibration ask confirm explore preview"),
    FILAMENT("Filament and cost", "spool roll grams left remaining cost price money electricity purge flush waste multicolor"),
    EXPLORE("Explore and slicer", "thingiverse token slicer orca bambu studio server"),
    PC_SERVER("PC server", "pc computer arch linux server pair qr code offload slicing detection"),
    HISTORY("Print history", "past prints log finished failed canceled success rate keep clear"),
    APPEARANCE("Appearance", "theme dark light accent color text size font black density motion haptics"),
    UNITS("Units", "celsius fahrenheit temperature degrees"),
    TABS("Bottom bar", "start screen tabs open on"),
    DASHBOARD("Dashboard", "conditions fans ams filament camera details keep screen awake on sleep"),
    LIBRARY("Library", "tiles grid size file type favorites order"),
    CAD("CAD", "history tree sketch dimensions edges lines width"),
    PERFORMANCE("Performance", "battery saver speed smooth frame rate search typos"),
    STORAGE("Storage", "cache thumbnails temporary files clear reset"),
    DIAGNOSTICS("Diagnostics", "crash report log bug stopped memory"),
    ABOUT("About", "version build android"),
}

private enum class Group(val title: String, val sections: List<Pair<String?, List<SettingsPage>>>) {
    PRINTER("Printer", listOf(null to listOf(SettingsPage.PRINTER, SettingsPage.PRINTERS, SettingsPage.DEMO),
        "On the printer" to listOf(SettingsPage.CONTROLS, SettingsPage.CAMERA, SettingsPage.DETECTION, SettingsPage.SAFETY, SettingsPage.ALERTS))),
    PRINTING("Printing and filament", listOf(null to listOf(SettingsPage.PRINTING, SettingsPage.FILAMENT),
        "Models and slicing" to listOf(SettingsPage.EXPLORE, SettingsPage.PC_SERVER), "Records" to listOf(SettingsPage.HISTORY))),
    APPEARANCE("Appearance and layout", listOf(null to listOf(SettingsPage.APPEARANCE, SettingsPage.UNITS),
        "Screens" to listOf(SettingsPage.TABS, SettingsPage.DASHBOARD, SettingsPage.LIBRARY, SettingsPage.CAD))),
    ADVANCED("Advanced", listOf(null to listOf(SettingsPage.PERFORMANCE), "Data" to listOf(SettingsPage.STORAGE, SettingsPage.DIAGNOSTICS))),
}

private fun registryPage(p: SettingsPage): Page? = when (p) {
    SettingsPage.CONTROLS -> Page.CONTROLS; SettingsPage.SAFETY -> Page.SAFETY; SettingsPage.LIBRARY -> Page.LIBRARY
    SettingsPage.CAD -> Page.CAD; SettingsPage.FILAMENT -> Page.FILAMENT; SettingsPage.APPEARANCE -> Page.APPEARANCE
    SettingsPage.PERFORMANCE -> Page.PERFORMANCE; else -> null
}

/** Settings, as on the iPad: a searchable list of groups, each with its pages. */
@Composable
fun SettingsScreen(app: PrintDeckApp, onBack: () -> Unit, startPage: SettingsPage? = null) {
    var group by rememberSaveable { mutableStateOf<String?>(null) }
    var page by rememberSaveable { mutableStateOf(startPage?.name) }
    BackHandler { when { page != null -> page = null; group != null -> group = null; else -> onBack() } }
    val open = page?.let { SettingsPage.valueOf(it) }
    if (open != null) { PageScreen(app, open) { page = null }; return }
    val g = group?.let { Group.valueOf(it) }
    Scaffoldish(g?.title ?: "Settings", onBack = { if (g != null) group = null else onBack() }) {
        if (g != null) {
            g.sections.forEach { (title, pages) -> Section(title) { pages.forEach { PageRow(it) { page = it.name } } } }
        } else {
            var search by remember { mutableStateOf(SmartSearchState()) }
            SmartSearchField(search, { search = it }, "Search settings", emptyMap())
            if (search.isEmpty) {
                Section(null) {
                    Group.entries.forEach { gr ->
                        Row(Modifier.fillMaxWidth().clickable { group = gr.name }.padding(horizontal = 16.dp, vertical = 14.dp).testTag("settings.group.${gr.name.lowercase()}"),
                            verticalAlignment = Alignment.CenterVertically) {
                            Text(gr.title, modifier = Modifier.weight(1f))
                            Icon(Icons.AutoMirrored.Outlined.KeyboardArrowRight, null, tint = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                    }
                    PageRow(SettingsPage.ABOUT) { page = it.name }
                }
            } else {
                val q = search.text.trim().lowercase()
                val pages = SettingsPage.entries.filter { "${it.title} ${it.keywords}".lowercase().contains(q) }
                val items = Settings.all.map { d -> uniffi.p1s_ffi.SearchItem(d.key, d.title, d.keywords + d.info, d.page.title, emptyList(), 0) }
                // Settings › Performance › Allow typos in search: off keeps only settings whose words hold every term typed.
                val strict = !app.settings.bool(com.printdeck.android.model.SettingKey.typoTolerance)
                val terms = q.split(Regex("\\s+")).filter { it.isNotEmpty() }
                val hits = if (q.isEmpty()) emptyList() else uniffi.p1s_ffi.searchItems(search.query(emptyList()), items, 0).mapNotNull { h -> Settings.def(h.id) }
                    .filter { d -> !strict || "${d.title} ${d.info} ${d.page.title} ${d.keywords.joinToString(" ")}".lowercase().let { t -> terms.all { it in t } } }
                if (pages.isEmpty() && hits.isEmpty()) Text("No settings match.", color = MaterialTheme.colorScheme.onSurfaceVariant)
                if (pages.isNotEmpty()) Section("Pages") { pages.forEach { PageRow(it) { page = it.name } } }
                val version by app.settings.version.collectAsStateWithLifecycle()
                hits.groupBy { it.page }.forEach { (p, defs) ->
                    Section(p.title) { defs.take(4).forEach { SettingRow(app, it, version) } }
                }
            }
        }
    }
}

@Composable
private fun PageRow(p: SettingsPage, open: (SettingsPage) -> Unit) {
    Row(Modifier.fillMaxWidth().clickable { open(p) }.padding(horizontal = 16.dp, vertical = 14.dp).testTag("settings.page.${p.name.lowercase()}"),
        verticalAlignment = Alignment.CenterVertically) {
        Text(p.title, modifier = Modifier.weight(1f))
        Icon(Icons.AutoMirrored.Outlined.KeyboardArrowRight, null, tint = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

@Composable
fun Scaffoldish(title: String, onBack: () -> Unit, content: @Composable ColumnScope.() -> Unit) {
    Column(Modifier.fillMaxSize().statusBarsPadding()) {
        Row(Modifier.padding(4.dp), verticalAlignment = Alignment.CenterVertically) {
            IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Outlined.ArrowBack, "Back") }
            Text(title, style = MaterialTheme.typography.titleLarge)
        }
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = 16.dp).padding(bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(20.dp), content = content)
    }
}

@Composable
private fun PageScreen(app: PrintDeckApp, p: SettingsPage, onBack: () -> Unit) = androidx.compose.foundation.layout.Box(Modifier.fillMaxSize().testTag("settings.open.${p.name}")) {
    when (p) {
        SettingsPage.PRINTER -> Column(Modifier.fillMaxSize()) {
            Row(Modifier.statusBarsPadding().padding(4.dp), verticalAlignment = Alignment.CenterVertically) {
                IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Outlined.ArrowBack, "Back") }
                Text(p.title, style = MaterialTheme.typography.titleLarge)
            }
            SetupScreen(app, firstRun = false, onDone = onBack)
        }
        SettingsPage.EXPLORE -> { ExploreSettingsDialog(app, onBack) }
        else -> Scaffoldish(p.title, onBack) {
            when (p) {
                SettingsPage.DEMO -> DemoPage(app)
                SettingsPage.PRINTERS -> PrintersPage(app)
                SettingsPage.CAMERA -> CameraPage(app)
                SettingsPage.DETECTION -> DetectionPage(app)
                SettingsPage.PC_SERVER -> PcServerPage(app)
                SettingsPage.ALERTS -> AlertsPage(app)
                SettingsPage.PRINTING -> PrintingPage(app)
                SettingsPage.FILAMENT -> RegistryPage(app, Page.FILAMENT) { SpoolList(app) }
                SettingsPage.HISTORY -> HistoryPage(app)
                SettingsPage.APPEARANCE -> AppearancePage(app)
                SettingsPage.UNITS -> UnitsPage(app)
                SettingsPage.TABS -> TabsPage(app)
                SettingsPage.DASHBOARD -> DashboardPage(app)
                SettingsPage.STORAGE -> StoragePage(app)
                SettingsPage.DIAGNOSTICS -> DiagnosticsPage()
                SettingsPage.ABOUT -> AboutPage()
                else -> registryPage(p)?.let { RegistryPage(app, it) }
            }
        }
    }
}

/** Settings › Saved printers: switch between printers, forget one, add another. */
@Composable
private fun ColumnScope.PrintersPage(app: PrintDeckApp) {
    val printer = app.printer
    var printers by remember { mutableStateOf(printer.savedPrinters()) }
    var switching by remember { mutableStateOf<uniffi.p1s_ffi.PrinterSettings?>(null) }
    var forgetting by remember { mutableStateOf<uniffi.p1s_ffi.PrinterSettings?>(null) }
    var adding by remember { mutableStateOf(false) }
    val current = if (printer.isDemo) null else printer.settings.value?.serial
    if (adding) {
        androidx.compose.ui.window.Dialog(onDismissRequest = { adding = false },
            properties = androidx.compose.ui.window.DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)) {
            androidx.compose.material3.Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
                Column(Modifier.fillMaxSize()) {
                    Row(Modifier.statusBarsPadding().padding(4.dp), verticalAlignment = Alignment.CenterVertically) {
                        IconButton(onClick = { adding = false }) { Icon(Icons.AutoMirrored.Outlined.ArrowBack, "Back") }
                        Text("Add a printer", style = MaterialTheme.typography.titleLarge)
                    }
                    com.printdeck.android.ui.setup.SetupScreen(app, firstRun = false, addingNew = true, onDone = { adding = false; printers = printer.savedPrinters() })
                }
            }
        }
    }
    if (printers.isEmpty()) {
        Section(null) {
            Text("No printers saved yet", style = MaterialTheme.typography.titleMedium, modifier = Modifier.padding(start = 16.dp, top = 16.dp))
            Text("A printer is saved here when you connect to it, with its access code, so you can switch between printers later.",
                color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(16.dp))
        }
    } else {
        Section(null, footer = "Tap one to switch to it. Touch and hold to forget a printer you don't use; the one connected now can be removed from Printer connection.") {
            printers.forEach { p ->
                Box {
                    var menu by remember { mutableStateOf(false) }
                    Row(Modifier.fillMaxWidth().combinedClickableCompat(onClick = { if (p.serial != current) switching = p }, onLongClick = { if (p.serial != current) menu = true })
                        .padding(horizontal = 16.dp, vertical = 10.dp).testTag("printer.${p.serial}"), verticalAlignment = Alignment.CenterVertically) {
                        Column(Modifier.weight(1f)) {
                            Text(p.name.ifEmpty { "P1S" })
                            Text("${p.host} · ${p.serial}", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                        if (p.serial == current) Text("Connected now", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                    androidx.compose.material3.DropdownMenu(menu, { menu = false }) {
                        androidx.compose.material3.DropdownMenuItem({ Text("Forget", color = MaterialTheme.colorScheme.error) }, onClick = { menu = false; forgetting = p })
                    }
                }
            }
        }
    }
    TextButton(onClick = { adding = true }) { Text("Add a printer") }
    switching?.let { p ->
        com.printdeck.android.ui.ConfirmDialog("Switch to ${p.name.ifEmpty { "this printer" }}?",
            if (printer.status.value?.jobActive == true) "The print on the current printer carries on; the app just stops watching it."
            else "The app disconnects from the current printer and connects to this one.",
            "Switch", destructive = false, onConfirm = { printer.switchPrinter(p); printers = printer.savedPrinters() }, onDismiss = { switching = null })
    }
    forgetting?.let { p ->
        com.printdeck.android.ui.ConfirmDialog("Forget ${p.name.ifEmpty { "this printer" }}?", "Its access code is deleted from this phone. You can add it again any time.",
            "Forget", onConfirm = { printer.forgetPrinter(p.serial); printers = printer.savedPrinters() }, onDismiss = { forgetting = null })
    }
}

@OptIn(androidx.compose.foundation.ExperimentalFoundationApi::class)
private fun Modifier.combinedClickableCompat(onClick: () -> Unit, onLongClick: () -> Unit) =
    this.combinedClickable(onClick = onClick, onLongClick = onLongClick)

/** Settings › Diagnostics: crash reports kept on the phone and this session's log. */
@Composable
private fun ColumnScope.DiagnosticsPage() {
    val context = androidx.compose.ui.platform.LocalContext.current
    var reports by remember { mutableStateOf(com.printdeck.android.model.Diagnostics.reports) }
    var reading by remember { mutableStateOf<Pair<String, String>?>(null) }
    var confirmDelete by remember { mutableStateOf(false) }
    Section("Reports", footer = "Android tells the app why it last closed the next time it opens. A report also appears when the app stopped while open without closing, which is how running out of memory looks. Nothing is sent anywhere unless you share it.") {
        if (reports.isEmpty()) Text("No crashes recorded.", color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(16.dp))
        reports.forEach { r ->
            Column(Modifier.fillMaxWidth().clickable { reading = r.title to r.file.readText() }.padding(horizontal = 16.dp, vertical = 10.dp)) {
                Text(r.title, maxLines = 2)
                Text(java.text.DateFormat.getDateTimeInstance(java.text.DateFormat.MEDIUM, java.text.DateFormat.MEDIUM).format(java.util.Date(r.date)),
                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
    }
    Section(null, footer = "What the app has done since it opened: screens, commands, files opened. File contents and passwords are never logged.") {
        com.printdeck.android.ui.ReadingRow("This session's log", "", divider = false, onClick = { reading = "This session's log" to com.printdeck.android.model.Diagnostics.currentLog })
    }
    if (reports.isNotEmpty()) TextButton(onClick = { confirmDelete = true }) { Text("Delete all reports", color = MaterialTheme.colorScheme.error) }
    reading?.let { (title, text) ->
        androidx.compose.material3.AlertDialog(
            onDismissRequest = { reading = null },
            title = { Text(title, maxLines = 2) },
            text = { androidx.compose.foundation.text.selection.SelectionContainer {
                Text(text.ifEmpty { "Nothing logged yet." }, style = MaterialTheme.typography.bodySmall.copy(fontFamily = androidx.compose.ui.text.font.FontFamily.Monospace),
                    modifier = Modifier.verticalScroll(rememberScrollState()))
            } },
            confirmButton = { TextButton(onClick = {
                context.startActivity(android.content.Intent.createChooser(android.content.Intent(android.content.Intent.ACTION_SEND).setType("text/plain")
                    .putExtra(android.content.Intent.EXTRA_SUBJECT, "PrintDeck: $title").putExtra(android.content.Intent.EXTRA_TEXT, text), "Share"))
            }) { Text("Share") } },
            dismissButton = { TextButton(onClick = { reading = null }) { Text("Close") } },
        )
    }
    if (confirmDelete) com.printdeck.android.ui.ConfirmDialog("Delete all crash reports?", "This can't be undone.", if (reports.size == 1) "Delete 1 report" else "Delete ${reports.size} reports",
        onConfirm = { com.printdeck.android.model.Diagnostics.deleteAll(); reports = emptyList() }, onDismiss = { confirmDelete = false })
}

/** Settings › Failure detection, as on the iPad. */
@Composable
private fun ColumnScope.DetectionPage(app: PrintDeckApp) {
    val context = androidx.compose.ui.platform.LocalContext.current
    val changes by app.prefs.changes.collectAsStateWithLifecycle()
    val enabled = remember(changes) { app.prefs.bool("pref.watch.enabled", true) }
    val autoPause = remember(changes) { app.prefs.bool("pref.watch.autoPause", false) }
    val sens = remember(changes) { app.prefs.string("pref.watch.sensitivity", "normal") }
    val permission = androidx.activity.compose.rememberLauncherForActivityResult(androidx.activity.result.contract.ActivityResultContracts.RequestPermission()) {}
    Section(null, footer = "While a print runs and this app is open, it looks at a camera frame about every two seconds and at every report from the printer. Nothing leaves your home network.") {
        PrefSwitch(app, "Watch prints for failures", "pref.watch.enabled", true)
    }
    if (!enabled) return
    Section("Sensitivity", footer = when (sens) {
        "low" -> "Speaks up only for clear failures. Fewest false alarms."
        "high" -> "Catches smaller problems sooner, with more false alarms."
        else -> "A balance that suits most prints."
    }) {
        androidx.compose.material3.SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth().padding(16.dp)) {
            listOf("low" to "Low", "normal" to "Medium", "high" to "High").forEachIndexed { i, (v, t) ->
                SegmentedButton(sens == v, { app.prefs.set("pref.watch.sensitivity", v); app.printer.setWatchSensitivity() },
                    androidx.compose.material3.SegmentedButtonDefaults.itemShape(i, 3), label = { Text(t) })
            }
        }
    }
    Section(null, footer = if (autoPause) "The print pauses once per kind of problem, when detection is confident. You can resume from the alert if it was wrong."
        else "You decide from the alert: resume, stop or ignore it for this print.") {
        PrefSwitch(app, "Pause the print on an alert", "pref.watch.autoPause", false)
        PrefSwitch(app, "Send a notification", "pref.watch.notify", true) { on ->
            if (on && android.os.Build.VERSION.SDK_INT >= 33 && !com.printdeck.android.model.PrintNotifier.isAllowed(context)) permission.launch(android.Manifest.permission.POST_NOTIFICATIONS)
        }
    }
    val paired by app.pcServer.pairing.collectAsStateWithLifecycle()
    Section(null, footer = if (paired == null) "With a PC paired in Settings › PC server, it can do the image work and save the phone's battery."
        else "Frames go to your PC over the encrypted connection. If it doesn't answer, the phone does the work for a minute and tries again.") {
        // Off, not a greyed "on", while there's no PC to use.
        if (paired == null) Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 12.dp), verticalAlignment = Alignment.CenterVertically) {
            Text("Let the PC measure frames", Modifier.weight(1f), color = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.4f))
            Switch(false, null, enabled = false)
        } else PrefSwitch(app, "Let the PC measure frames", com.printdeck.android.model.PcServer.USE_PC, true)
    }
    Section("What it catches") {
        listOf(
            "Spaghetti" to "Loose strands spreading over the plate.",
            "A part that came loose" to "The print moving or knocked over.",
            "Heater trouble" to "Nozzle or bed drifting from its target.",
            "A stalled print" to "No new layer for much longer than usual.",
            "Part fan stopped" to "During PLA or PETG prints, after the first layers.",
            "Spool running out" to "Under 5% left with much of the print to go.",
        ).forEach { (t, d) ->
            Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp)) {
                Text(t)
                Text(d, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
    }
    Section("Limits") {
        Text("It measures the picture; it isn't a trained model. It needs the chamber light on, can miss filament the same color as the plate and very small or flat parts, and takes 10 to 30 seconds to be sure. Blobs on the nozzle and clogs only show indirectly, through temperature and stalled layers. A real camera's lighting can cause false alarms: lower the sensitivity or ignore a finding for the print.",
            color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(16.dp))
    }
    if (app.printer.isDemo) Note("Settings › Demo printer can turn a demo print to spaghetti or knock its part loose, to see an alert.")
}

@Composable
fun PrefSwitch(app: PrintDeckApp, title: String, key: String, default: Boolean, detail: String? = null, onChange: (Boolean) -> Unit = {}) {
    val changes by app.prefs.changes.collectAsStateWithLifecycle()
    val on = remember(changes) { app.prefs.bool(key, default) }
    Row(Modifier.fillMaxWidth().clickable { app.prefs.set(key, !on); onChange(!on) }.padding(horizontal = 16.dp, vertical = 8.dp).testTag("pref.$key"),
        verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f)) {
            Text(title)
            detail?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant) }
        }
        Switch(on, { app.prefs.set(key, it); onChange(it) })
    }
}

@Composable
fun PrefChoice(app: PrintDeckApp, title: String, key: String, default: String, options: List<Pair<String, String>>) {
    val changes by app.prefs.changes.collectAsStateWithLifecycle()
    val cur = remember(changes) { app.prefs.string(key, default) }
    var open by remember { mutableStateOf(false) }
    Row(Modifier.fillMaxWidth().clickable { open = true }.padding(start = 16.dp, end = 8.dp, top = 4.dp, bottom = 4.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(title, modifier = Modifier.weight(1f))
        Box {
            com.printdeck.android.ui.ChoiceButton(options.firstOrNull { it.first == cur }?.second ?: "", { open = true })
            DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
                options.forEach { (v, t) -> DropdownMenuItem(text = { Text(t) }, onClick = { open = false; app.prefs.set(key, v) }) }
            }
        }
    }
}

@Composable
private fun Note(text: String) = Text(text, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(horizontal = 16.dp))

@Composable
private fun ColumnScope.DemoPage(app: PrintDeckApp) {
    val printer = app.printer
    var alerts by remember { mutableStateOf(false) }
    if (alerts) { DemoAlertsDialog(app) { alerts = false } }
    if (printer.isDemo) {
        Section("Pace", footer = "At 10× the calibration cube takes about 2 minutes and the pen holder about 8. Real time matches what the slicer predicts.") {
            PrefChoice(app, "Pace", "pref.demo.pace", "quick", listOf("quick" to "10× faster", "realTime" to "Real time"))
        }
        val changes by app.prefs.changes.collectAsStateWithLifecycle()
        LaunchedEffect(changes) { printer.applyDemoPace() }
        Section("During a print") {
            DemoEventRow(app, "Run out of filament", "The slot in use empties and the print pauses. Resuming loads a fresh spool.", uniffi.p1s_ffi.DemoEvent.FILAMENT_RUNOUT)
            DemoEventRow(app, "Nozzle temperature fault", "The print pauses with the hotend error.", uniffi.p1s_ffi.DemoEvent.NOZZLE_TEMPERATURE_FAULT)
            DemoEventRow(app, "Heatbreak fan fault", "The print pauses because the heatbreak fan is too slow.", uniffi.p1s_ffi.DemoEvent.HEATBREAK_FAN_FAULT)
            DemoEventRow(app, "Finish the print now", "Skips to the end, as if the print had completed.", uniffi.p1s_ffi.DemoEvent.FINISH_NOW)
        }
        Section("Try failure detection", footer = "Start a demo print first. The print keeps going, as a real printer would, until you or detection pause it.") {
            DemoEventRow(app, "Turn the print to spaghetti", "Strands spread over the plate. Only the camera shows it; failure detection should raise an alert within half a minute.", uniffi.p1s_ffi.DemoEvent.SPAGHETTI)
            DemoEventRow(app, "Knock the part loose", "The part tips over and slides. Only the camera shows it.", uniffi.p1s_ffi.DemoEvent.PART_LOOSE)
        }
        Section(null) {
            DemoEventRow(app, "Go offline for 15 seconds", "The printer stops answering, then comes back, as after a Wi-Fi drop.", uniffi.p1s_ffi.DemoEvent.GO_OFFLINE)
        }
        Section(null, footer = "Put the demo printer in a bad state, or raise any alert to any level, to see the badge and the warnings before printing.") {
            com.printdeck.android.ui.ReadingRow("Try the alerts", "", divider = false, onClick = { alerts = true })
        }
        TextButton(onClick = { printer.leaveDemoPrinter() }) { Text("Stop using the demo printer", color = MaterialTheme.colorScheme.error) }
        Note("Your real printer's settings, if any, are used again.")
    } else {
        TextButton(onClick = { printer.useDemoPrinter() }) { Text("Use the demo printer") }
        Note("A simulated P1S that runs on this phone, with an AMS, a camera and two sample prints. It works like a real P1S, so every screen works. Nothing is sent to your printer.")
    }
}

@Composable
private fun DemoEventRow(app: PrintDeckApp, title: String, detail: String, e: uniffi.p1s_ffi.DemoEvent) {
    Column(Modifier.fillMaxWidth().clickable { app.printer.trigger(e) }.padding(horizontal = 16.dp, vertical = 10.dp)) {
        Text(title, color = MaterialTheme.colorScheme.primary)
        Text(detail, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

/** The iPad's "Try the alerts": printer conditions that come from the demo printer's status, and any maintenance alert at any level. */
@Composable
private fun DemoAlertsDialog(app: PrintDeckApp, onDismiss: () -> Unit) {
    val f by app.prefs.fahrenheit.collectAsStateWithLifecycle()
    val conditions = listOf(
        Triple(uniffi.p1s_ffi.DemoCondition.NO_SD_CARD, "SD card out", "The printer reports no card. Serious."),
        Triple(uniffi.p1s_ffi.DemoCondition.AMS_WET, "AMS wet", "Humidity at its wettest level. Serious."),
        Triple(uniffi.p1s_ffi.DemoCondition.AMS_DAMP, "AMS damp", "One level from wettest. Minor."),
        Triple(uniffi.p1s_ffi.DemoCondition.HOTEND_FAN_STOPPED, "Hotend fan stopped", "Reports 0% while the nozzle is hot. Heat the nozzle to ${com.printdeck.android.model.Format.temp(80f, f)} or more to see it. Critical."),
        Triple(uniffi.p1s_ffi.DemoCondition.FATAL_ERROR, "Fatal printer error", "The printer reports a fatal error code. Critical."),
    )
    // The switches show what the demo printer really has set.
    var on by remember { mutableStateOf(runCatching { uniffi.p1s_ffi.demoConditions().toSet() }.getOrDefault(emptySet())) }
    var demo by remember { mutableStateOf(app.alerts.demoAlerts) }
    val items by app.maintenance.items.collectAsStateWithLifecycle()
    androidx.compose.material3.AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Try the alerts") },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState()).testTag("demo.alerts")) {
                Text("Printer conditions", style = MaterialTheme.typography.labelLarge)
                conditions.forEach { (c, title, detail) ->
                    Row(Modifier.fillMaxWidth().padding(vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                        Column(Modifier.weight(1f)) {
                            Text(title)
                            Text(detail, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                        Switch(c in on, { v ->
                            app.printer.setDemoConditionForTest(c, v)
                            on = runCatching { uniffi.p1s_ffi.demoConditions().toSet() }.getOrDefault(on)
                        }, modifier = Modifier.testTag("demo.condition.${c.name}"))
                    }
                }
                Text("These come from the printer's status, like on a real P1S, so the alert clears the moment you switch them off.",
                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                Spacer(Modifier.height(14.dp))
                Text("Maintenance alerts", style = MaterialTheme.typography.labelLarge)
                items.forEach { item ->
                    val id = "maint:${item.id}"
                    val cur = demo.firstOrNull { it.id == id }?.level
                    var menu by remember { mutableStateOf(false) }
                    Box {
                        Row(Modifier.fillMaxWidth().clickable { menu = true }.padding(vertical = 8.dp)) {
                            Text(item.title, Modifier.weight(1f))
                            Text(cur?.let { com.printdeck.android.model.AlertCenter.name(it) } ?: "Off", color = MaterialTheme.colorScheme.primary)
                        }
                        androidx.compose.material3.DropdownMenu(menu, { menu = false }) {
                            (listOf<uniffi.p1s_ffi.AlertLevel?>(null) + uniffi.p1s_ffi.AlertLevel.entries).forEach { l ->
                                androidx.compose.material3.DropdownMenuItem({ Text(l?.let { com.printdeck.android.model.AlertCenter.name(it) } ?: "Off") }, onClick = {
                                    menu = false
                                    demo = demo.filter { it.id != id } + listOfNotNull(l?.let { uniffi.p1s_ffi.DemoAlert(id, it) })
                                    app.alerts.demoAlerts = demo
                                })
                            }
                        }
                    }
                }
                Text("Forces an alert to a level without touching your maintenance log.",
                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                TextButton(onClick = {
                    conditions.forEach { app.printer.setDemoConditionForTest(it.first, false) }
                    on = emptySet(); demo = emptyList(); app.alerts.demoAlerts = emptyList()
                }) { Text("Clear everything", color = MaterialTheme.colorScheme.error) }
            }
        },
        confirmButton = { TextButton(onClick = onDismiss) { Text("Done") } },
    )
}

@Composable
private fun ColumnScope.CameraPage(app: PrintDeckApp) {
    Section(null, footer = "The P1S camera allows one viewer at a time, so turning off automatic start leaves it free for Bambu Handy. The camera always stops when the app goes to the background.") {
        PrefSwitch(app, "Start when opening Camera", "pref.camera.autoStart", true)
        PrefSwitch(app, "Show on the dashboard", "pref.dashboard.camera", true)
    }
    Section(null, footer = "Frames past the limit are dropped before they are decoded, so a lower rate saves battery and keeps the rest of the app smooth. Takes effect the next time the camera starts.") {
        PrefChoice(app, "Frame rate", "pref.camera.frameRate", "full", listOf("full" to "Full", "balanced" to "15 fps", "saver" to "5 fps"))
    }
}

@Composable
private fun ColumnScope.AlertsPage(app: PrintDeckApp) {
    val context = LocalContext.current
    val permission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) {}
    Section(null, footer = "Confirmations are messages like \u201CPrint started\u201D and \u201CLight on\u201D. Errors always show, and stay twice as long.") {
        PrefChoice(app, "Show banners for", "pref.banner.duration", "normal", listOf("short" to "Short (2 s)", "normal" to "Normal (3 s)", "long" to "Long (6 s)"))
        PrefSwitch(app, "Confirmations", "pref.banner.success", true)
    }
    Section("Notifications", footer = "PrintDeck can't watch the printer once the app is closed, so the reminder goes by the time left the printer last reported.") {
        PrefSwitch(app, "Notify when a print is due to finish", "pref.notify.due", false) { on ->
            if (on && Build.VERSION.SDK_INT >= 33 && !PrintNotifier.isAllowed(context)) permission.launch(Manifest.permission.POST_NOTIFICATIONS)
        }
        if (!PrintNotifier.isAllowed(context)) TextButton(onClick = {
            context.startActivity(Intent(AndroidSettings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(AndroidSettings.EXTRA_APP_PACKAGE, context.packageName))
        }, modifier = Modifier.padding(start = 4.dp)) { Text("Turn on notifications in Settings") }
    }
    Section("Try them") {
        TextButton(onClick = { app.printer.show("Light on", false) }, modifier = Modifier.padding(start = 4.dp)) { Text("Show a sample banner") }
        TextButton(onClick = { app.printer.show("Couldn't reach the printer. Check it's on and on the same Wi-Fi.", true) }, modifier = Modifier.padding(start = 4.dp)) { Text("Show a sample error") }
    }
}

@Composable
private fun ColumnScope.PrintingPage(app: PrintDeckApp) {
    val d = uniffi.p1s_ffi.defaultPrintRequest(1u)
    var confirmReset by remember { mutableStateOf(false) }
    val version by app.settings.version.collectAsStateWithLifecycle()
    Section("Start every print with", footer = "These are the starting choices in Print a file, the Library, the SD card and Explore. You can still change them for one print on the print screen.") {
        listOf(Triple("Use the AMS", PrintDefaults.useAms, d.useAms), Triple("Auto bed leveling", PrintDefaults.bedLeveling, d.bedLeveling),
            Triple("Flow dynamics calibration", PrintDefaults.flowCalibration, d.flowCalibration), Triple("Vibration compensation", PrintDefaults.vibration, d.vibrationCalibration),
            Triple("Timelapse", PrintDefaults.timelapse, d.timelapse)).forEach { (t, k, def) ->
            val on = remember(version) { app.settings.boolOr(k, def) }
            Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                Text(t, modifier = Modifier.weight(1f)); Switch(on, { app.settings.set(k, it) })
            }
        }
    }
    Section("Explore", footer = "With the model shown first, Print downloads and slices it, then shows its picture with its time and filament, and starts it when you tap Print.") {
        PrefSwitch(app, "Ask before downloading from Explore", "pref.print.confirmExplore", false)
        PrefSwitch(app, "Show the model before printing", "pref.print.previewExplore", true)
    }
    Section("3D preview", footer = "The print path is what the nozzle will do, layer by layer, read from the file's G-code. Files with only print instructions always open on it. Changes here also apply to a preview that's already open.") {
        PrefChoice(app, "Sliced files open on", "pref.viewer.startMode", "model", listOf("model" to "The model", "layers" to "The print path"))
        PrefChoice(app, "Color the print path by", "pref.viewer.pathColoring", "features", listOf("features" to "Line type", "filaments" to "Filament", "speed" to "Speed"))
        PrefSwitch(app, "Show only the current layer", "pref.viewer.singleLayer", false)
        PrefChoice(app, "Play speed", "pref.viewer.playSpeed", "12", listOf("6" to "Slow (6 layers a second)", "12" to "Normal (12 layers a second)", "30" to "Fast (30 layers a second)"))
    }
    TextButton(onClick = { confirmReset = true }) { Text("Reset print defaults", color = MaterialTheme.colorScheme.error) }
    if (confirmReset) ConfirmDialog("Reset print defaults?", "Every print starts with the app's own choices again.", "Reset",
        onConfirm = { app.settings.remove(listOf(PrintDefaults.useAms, PrintDefaults.bedLeveling, PrintDefaults.flowCalibration, PrintDefaults.vibration, PrintDefaults.timelapse)) },
        onDismiss = { confirmReset = false })
}

@Composable
private fun ColumnScope.HistoryPage(app: PrintDeckApp) {
    val entries by app.history.entries.collectAsStateWithLifecycle()
    var confirm by remember { mutableStateOf(false) }
    Section(null, footer = "Each print this phone sees is logged with its name, start and end time, and how it ended. The log stays on this phone and keeps the latest ${com.printdeck.android.model.PrintHistory.LIMIT} prints.") {
        PrefSwitch(app, "Keep print history", "pref.history.keep", true)
        Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 12.dp)) {
            Text("Prints recorded", modifier = Modifier.weight(1f)); Text("${entries.size}", color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
    TextButton(onClick = { confirm = true }, enabled = entries.isNotEmpty()) { Text("Clear print history", color = MaterialTheme.colorScheme.error) }
    if (confirm) ConfirmDialog("Clear print history?", "This can't be undone.", "Clear ${entries.size} prints", onConfirm = { app.history.clear() }, onDismiss = { confirm = false })
}

@Composable
private fun ColumnScope.AppearancePage(app: PrintDeckApp) {
    val appearance by app.prefs.appearance.collectAsStateWithLifecycle()
    var confirmReset by remember { mutableStateOf(false) }
    // A sample of the look as it stands, as on the iPad; its controls are only pictures.
    AppearancePreview(app)
    Section("Theme") {
        SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth().padding(16.dp)) {
            val options = listOf(Appearance.SYSTEM to "Automatic", Appearance.LIGHT to "Light", Appearance.DARK to "Dark")
            options.forEachIndexed { i, (a, label) ->
                SegmentedButton(selected = appearance == a, onClick = { app.prefs.setAppearance(a) }, shape = SegmentedButtonDefaults.itemShape(i, options.size), label = { Text(label) })
            }
        }
    }
    Section("Accent color", footer = "Used for buttons, progress, the bottom bar selection and the background tint.") {
        AccentPicker(app)
    }
    Section("Layout", footer = "Glass lets the background tint show through the panels; Solid keeps them plain.") {
        PrefChoice(app, "Background", "pref.background", "plain", listOf("plain" to "System", "tinted" to "Tinted"))
        PrefChoice(app, "Surfaces", "pref.surface", "glass", listOf("glass" to "Glass", "solid" to "Solid"))
        PrefChoice(app, "Density", "pref.density", "comfortable", listOf("comfortable" to "Comfortable", "compact" to "Compact"))
    }
    Section(null) {
        PrefChoice(app, "Motion", "pref.motion", "full", listOf("full" to "Full", "reduced" to "Reduced"))
        PrefSwitch(app, "Haptics", "pref.haptics", true)
    }
    RegistryGroups(app, Page.APPEARANCE)
    TextButton(onClick = { confirmReset = true }) { Text("Restore appearance defaults", color = MaterialTheme.colorScheme.error) }
    if (confirmReset) ConfirmDialog("Restore appearance defaults?", "Theme, colors, text and layout go back to how the app started.", "Restore",
        onConfirm = {
            app.prefs.setAppearance(Appearance.DARK)
            app.prefs.remove(listOf("pref.accent", "pref.background", "pref.surface", "pref.density", "pref.motion", "pref.haptics"))
            app.settings.reset(Settings.on(Page.APPEARANCE))
        }, onDismiss = { confirmReset = false })
}

@Composable
private fun AppearancePreview(app: PrintDeckApp) {
    val f by app.prefs.fahrenheit.collectAsStateWithLifecycle()
    Text("Preview", style = MaterialTheme.typography.titleSmall, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(start = 16.dp))
    Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(16.dp)).background(MaterialTheme.colorScheme.background).padding(12.dp).testTag("appearance.preview")
        .semantics(mergeDescendants = true) { contentDescription = "Preview of the current appearance" },
        verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Section(null) {
            com.printdeck.android.ui.ReadingRow("Nozzle", com.printdeck.android.model.Format.temp(220f, f))
            com.printdeck.android.ui.ReadingRow("Bed", com.printdeck.android.model.Format.temp(55f, f), divider = false)
        }
        Row(verticalAlignment = Alignment.CenterVertically) {
            com.printdeck.android.ui.StatusBadge("Printing", MaterialTheme.colorScheme.primary)
            Spacer(Modifier.weight(1f))
            androidx.compose.material3.FilledTonalButton(onClick = {}, enabled = true, modifier = Modifier.clearAndSetSemantics {}) { Text("Pause") }
        }
    }
}

/** The iPad's accent colors, in Android's own tones. */
val ACCENTS = listOf("green" to Color(0xFF3DDC74), "blue" to Color(0xFF5AA9FF), "teal" to Color(0xFF4FD1C5), "orange" to Color(0xFFFF9F43),
    "red" to Color(0xFFFF6B5E), "pink" to Color(0xFFFF7EB6), "purple" to Color(0xFFB18CFF), "graphite" to Color(0xFF9AA0A6))

@Composable
private fun AccentPicker(app: PrintDeckApp) {
    val changes by app.prefs.changes.collectAsStateWithLifecycle()
    val cur = remember(changes) { app.prefs.string("pref.accent", "green") }
    Row(Modifier.fillMaxWidth().padding(16.dp), horizontalArrangement = Arrangement.SpaceBetween) {
        ACCENTS.forEach { (name, c) ->
            Box(Modifier.size(32.dp).background(c, CircleShape).clickable { app.prefs.set("pref.accent", name) }.testTag("accent.$name"), contentAlignment = Alignment.Center) {
                if (cur == name) Box(Modifier.size(12.dp).background(Color.White, CircleShape))
            }
        }
    }
}

@Composable
private fun ColumnScope.UnitsPage(app: PrintDeckApp) {
    val f by app.prefs.fahrenheit.collectAsStateWithLifecycle()
    Section("Temperature", footer = "A 220°C nozzle shows as ${com.printdeck.android.model.Format.temp(220f, f)}. The printer itself always works in Celsius; targets you set are converted.") {
        SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth().padding(16.dp)) {
            SegmentedButton(selected = f, onClick = { app.prefs.setFahrenheit(true) }, shape = SegmentedButtonDefaults.itemShape(0, 2), label = { Text("Fahrenheit") })
            SegmentedButton(selected = !f, onClick = { app.prefs.setFahrenheit(false) }, shape = SegmentedButtonDefaults.itemShape(1, 2), label = { Text("Celsius") })
        }
    }
}

@Composable
private fun ColumnScope.TabsPage(app: PrintDeckApp) {
    Section(null, footer = "The screen the app shows when it starts.") {
        PrefChoice(app, "Open on", "pref.sidebar.start", "PRINTER",
            listOf("PRINTER" to "Printer", "CONTROLS" to "Controls", "MODELS" to "Models", "PRINTS" to "Prints", "MORE" to "More"))
    }
    // The iPad's sidebar order and hidden sections: here the bottom bar's tabs.
    val changes by app.prefs.changes.collectAsStateWithLifecycle()
    val order = remember(changes) {
        val saved = app.prefs.string("pref.tabs.order", "").split(',').mapNotNull { n -> com.printdeck.android.ui.Tab.entries.firstOrNull { it.name == n } }
        (saved + com.printdeck.android.ui.Tab.entries.filter { it !in saved }).filter { it != com.printdeck.android.ui.Tab.MORE }
    }
    val hidden = remember(changes) { app.prefs.string("pref.tabs.hidden", "").split(',').filter { it.isNotEmpty() }.toSet() }
    fun save(list: List<com.printdeck.android.ui.Tab>) = app.prefs.set("pref.tabs.order", list.joinToString(",") { it.name })
    Section("Tabs", footer = "Printer and More always show; More holds everything that isn't a tab.") {
        order.forEachIndexed { i, t ->
            Row(Modifier.fillMaxWidth().padding(start = 16.dp, end = 4.dp).testTag("tabs.row.${t.name.lowercase()}"), verticalAlignment = Alignment.CenterVertically) {
                Text(t.title, modifier = Modifier.weight(1f))
                IconButton(onClick = { save(order.toMutableList().also { it.add(i - 1, it.removeAt(i)) }) }, enabled = i > 0) {
                    Icon(androidx.compose.material.icons.Icons.Outlined.KeyboardArrowUp, "Move ${t.title} up")
                }
                IconButton(onClick = { save(order.toMutableList().also { it.add(i + 1, it.removeAt(i)) }) }, enabled = i < order.lastIndex) {
                    Icon(androidx.compose.material.icons.Icons.Outlined.KeyboardArrowDown, "Move ${t.title} down")
                }
                Switch(checked = t == com.printdeck.android.ui.Tab.PRINTER || t.name !in hidden, enabled = t != com.printdeck.android.ui.Tab.PRINTER,
                    onCheckedChange = { on -> app.prefs.set("pref.tabs.hidden", (if (on) hidden - t.name else hidden + t.name).joinToString(",")) },
                    modifier = Modifier.testTag("tabs.show.${t.name.lowercase()}"))
            }
        }
    }
    TextButton(onClick = { app.prefs.remove(listOf("pref.tabs.order", "pref.tabs.hidden")) }) { Text("Restore the default order") }
}

@Composable
private fun ColumnScope.DashboardPage(app: PrintDeckApp) {
    Section("Show on the dashboard", footer = "Temperatures, speed, the light and the current job always show.") {
        PrefSwitch(app, "Fan speeds", "pref.dashboard.fans", true)
        PrefSwitch(app, "Filament (AMS)", "pref.dashboard.ams", true)
        PrefSwitch(app, "Camera", "pref.dashboard.camera", true)
        PrefSwitch(app, "Printer details", "pref.dashboard.details", true)
    }
    Section(null, footer = "Stops the phone from locking while the app is open, so you can watch a print. Uses more battery.") {
        PrefChoice(app, "Keep the screen on", "pref.keepAwake", "never", listOf("never" to "Never", "whilePrinting" to "While printing", "always" to "Always"))
    }
}

@Composable
private fun ColumnScope.StoragePage(app: PrintDeckApp) {
    val context = LocalContext.current
    var confirmReset by remember { mutableStateOf(false) }
    var tick by remember { mutableStateOf(0) }
    val temp = remember(tick) { context.cacheDir.walkTopDown().filter { it.isFile }.sumOf { it.length() } }
    val pictures = remember(tick) { com.printdeck.android.ui.explore.RemoteThumbs.bytes }
    Section(null, footer = "Thumbnails from Explore. They download again when shown.") {
        Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 12.dp)) {
            Text("Model pictures", modifier = Modifier.weight(1f)); Text(com.printdeck.android.model.Format.bytes(pictures), color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        TextButton(onClick = { com.printdeck.android.ui.explore.RemoteThumbs.clear(); tick++ }, modifier = Modifier.padding(start = 4.dp).testTag("storage.pictures")) { Text("Clear model pictures") }
    }
    Section(null, footer = "Downloads and slices left over from earlier prints, and shared pictures. Your library, queue and printer settings are kept.") {
        Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 12.dp)) {
            Text("Temporary files", modifier = Modifier.weight(1f)); Text(com.printdeck.android.model.Format.bytes(temp), color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        TextButton(onClick = { context.cacheDir.listFiles()?.forEach { it.deleteRecursively() }; tick++ }, modifier = Modifier.padding(start = 4.dp).testTag("storage.temp")) { Text("Clear temporary files") }
    }
    TextButton(onClick = { confirmReset = true }) { Text("Reset all settings", color = MaterialTheme.colorScheme.error) }
    Note("Puts every option in Settings back to its default. Your printer, library, queue and Explore tokens are kept.")
    if (confirmReset) ConfirmDialog("Reset all settings?", "Appearance, bottom bar, dashboard, units, print defaults, camera and banner options go back to their defaults.", "Reset all settings",
        onConfirm = {
            app.settings.reset(Settings.all)
            app.settings.remove(listOf(PrintDefaults.useAms, PrintDefaults.bedLeveling, PrintDefaults.flowCalibration, PrintDefaults.vibration, PrintDefaults.timelapse))
            app.prefs.remove(listOf("pref.accent", "pref.background", "pref.surface", "pref.density", "pref.motion", "pref.haptics", "pref.camera.autoStart", "pref.camera.frameRate",
                "pref.dashboard.fans", "pref.dashboard.ams", "pref.dashboard.camera", "pref.dashboard.details", "pref.keepAwake", "pref.banner.duration", "pref.banner.success",
                "pref.notify.due", "pref.viewer.startMode", "pref.viewer.pathColoring", "pref.viewer.singleLayer", "pref.viewer.playSpeed", "pref.sidebar.start", "pref.tabs.order", "pref.tabs.hidden", "pref.print.confirmExplore", "pref.print.previewExplore", "pref.library.sort"))
            app.prefs.setAppearance(Appearance.DARK); app.prefs.setFahrenheit(true)
        }, onDismiss = { confirmReset = false })
}

@Composable
private fun ColumnScope.AboutPage() {
    val context = LocalContext.current
    val info = remember { runCatching { context.packageManager.getPackageInfo(context.packageName, 0) }.getOrNull() }
    Column(verticalArrangement = Arrangement.spacedBy(4.dp), modifier = Modifier.padding(horizontal = 4.dp)) {
        Text("PrintDeck", style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold)
        Text("Control and print for the Bambu Lab P1S, over your own network.", color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
    Section(null) {
        listOf("Version" to (info?.versionName ?: ""), "Build" to "${info?.longVersionCode ?: ""}", "Android" to Build.VERSION.RELEASE).forEachIndexed { i, (t, v) ->
            if (i > 0) HorizontalDivider(Modifier.padding(start = 16.dp))
            Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 12.dp)) { Text(t, modifier = Modifier.weight(1f)); Text(v, color = MaterialTheme.colorScheme.onSurfaceVariant) }
        }
    }
}

/** Each loaded roll with what's left; tap one to set what's left and its roll weight, as on the iPad (SpoolEditor). */
@Composable
private fun ColumnScope.SpoolList(app: PrintDeckApp) {
    val spools by app.spools.spools.collectAsStateWithLifecycle()
    var editing by remember { mutableStateOf<com.printdeck.android.model.SpoolStore.Spool?>(null) }
    if (spools.isEmpty() || !app.spools.enabled) return
    val low = app.settings.double(com.printdeck.android.model.SettingKey.spoolLowGrams)
    val orange = com.printdeck.android.ui.theme.LocalStatusColors.current.orange
    Section("Rolls loaded now", footer = "Bambu rolls with a tag report what's left themselves; others start at the new roll weight and are counted down by each print from this app. Tap a roll to set what's left.") {
        spools.forEach { s ->
            Row(Modifier.fillMaxWidth().clickable { editing = s }.padding(horizontal = 16.dp, vertical = 10.dp).testTag("spool.${s.tray}"),
                verticalAlignment = Alignment.CenterVertically) {
                com.printdeck.android.ui.device.FilamentSwatch(s.colorHex, 24)
                Spacer(Modifier.width(12.dp))
                Column(Modifier.weight(1f)) {
                    Text(app.spools.label(s), maxLines = 1)
                    Text(if (s.guessed) "Assumed full until you set it" else "Counted from your prints",
                        style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                Column(horizontalAlignment = Alignment.End, verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text("${s.gramsLeft.toInt()} g left", color = if (s.gramsLeft <= low) orange else MaterialTheme.colorScheme.onSurface)
                    com.printdeck.android.ui.LinearProgressIndicator(progress = { (s.gramsLeft / maxOf(1.0, s.fullGrams)).toFloat().coerceIn(0f, 1f) },
                        modifier = Modifier.width(90.dp))
                }
            }
        }
    }
    editing?.let { sp -> SpoolEditor(app, sp) { editing = null } }
}

@Composable
private fun SpoolEditor(app: PrintDeckApp, spool: com.printdeck.android.model.SpoolStore.Spool, onDone: () -> Unit) {
    var left by remember { mutableStateOf(spool.gramsLeft) }
    var full by remember { mutableStateOf(spool.fullGrams) }
    androidx.compose.material3.AlertDialog(
        onDismissRequest = onDone,
        title = { Text(app.spools.label(spool)) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(10.dp), modifier = Modifier.testTag("spool.editor")) {
                Row { Text("Left on the roll", Modifier.weight(1f)); Text("${left.toInt()} g") }
                com.printdeck.android.ui.Slider(value = left.toFloat(), onValueChange = { left = (Math.round(it / 5.0) * 5.0).coerceIn(0.0, full) },
                    valueRange = 0f..full.toFloat(), modifier = Modifier.testTag("spool.left"))
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text("Roll weight: ${full.toInt()} g", Modifier.weight(1f))
                    IconButton(onClick = { full = (full - 50).coerceAtLeast(250.0); left = minOf(left, full) }, enabled = full > 250) {
                        Text("\u2212", style = MaterialTheme.typography.titleLarge)
                    }
                    IconButton(onClick = { full = (full + 50).coerceAtMost(3000.0) }, enabled = full < 3000, modifier = Modifier.testTag("spool.fullUp")) {
                        Text("+", style = MaterialTheme.typography.titleLarge)
                    }
                }
                Text("Weigh the roll and take off the empty spool's weight (often 200 to 250 g for cardboard, printed on the label) for the best count.",
                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                TextButton(onClick = { left = full }, modifier = Modifier.testTag("spool.new")) { Text("This is a new roll") }
            }
        },
        confirmButton = { TextButton(onClick = { app.spools.set(spool.tray, left, full); onDone() }, modifier = Modifier.testTag("spool.save")) { Text("Save") } },
        dismissButton = { TextButton(onClick = onDone) { Text("Cancel") } },
    )
}
