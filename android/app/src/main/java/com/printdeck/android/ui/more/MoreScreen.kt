package com.printdeck.android.ui.more

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Settings
import androidx.compose.material.icons.outlined.Search
import androidx.compose.material.icons.outlined.Videocam
import androidx.compose.material.icons.outlined.ViewInAr
import androidx.compose.ui.platform.testTag
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.outlined.Print
import androidx.compose.material.icons.outlined.Science
import androidx.compose.material3.FilledTonalIconButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.printdeck.android.PrintDeckApp
import com.printdeck.android.model.Appearance
import com.printdeck.android.model.Format
import com.printdeck.android.ui.ConfirmDialog
import com.printdeck.android.ui.ReadingRow
import com.printdeck.android.ui.Section
import com.printdeck.android.ui.setup.SetupScreen

@Composable
fun MoreScreen(app: PrintDeckApp, onOpenControls: () -> Unit = {}) {
    var page by rememberSaveable { mutableStateOf("") }
    BackHandler(enabled = page.isNotEmpty()) { page = "" }
    val openReq by app.openPage.collectAsStateWithLifecycle()
    androidx.compose.runtime.LaunchedEffect(openReq) {
        openReq?.takeIf { it in setOf("device", "maintenance", "settings", "camera", "timelapses", "firmware", "cad") || it.startsWith("settings:") }?.let { page = it; app.openPage.value = null }
    }
    when (page) {
        "printer" -> Column(Modifier.fillMaxSize()) {
            BackRow("Printer details") { page = "" }
            SetupScreen(app, firstRun = false, onDone = { page = "" })
        }
        "camera" -> com.printdeck.android.ui.camera.CameraScreen(app) { page = "" }
        "cad" -> com.printdeck.android.ui.cad.CadScreen(app) { page = "" }
        "settings" -> com.printdeck.android.ui.settings.SettingsScreen(app, { page = "" })
        "timelapses", "firmware" -> com.printdeck.android.ui.device.DeviceScreen(app, onBack = { page = "" }, onOpenControls = onOpenControls, startAt = page)
        "device" -> com.printdeck.android.ui.device.DeviceScreen(app, onBack = { page = "" }, onOpenControls = onOpenControls)
        "maintenance" -> com.printdeck.android.ui.device.DeviceScreen(app, onBack = { page = "" }, onOpenControls = onOpenControls, startAt = "maintenance")
        else -> if (page.startsWith("settings:")) {
            com.printdeck.android.ui.settings.SettingsScreen(app, { page = "" }, startPage = runCatching { com.printdeck.android.ui.settings.SettingsPage.valueOf(page.removePrefix("settings:")) }.getOrNull())
        } else MoreList(app) { page = it }
    }
}

@Composable
private fun BackRow(title: String, onBack: () -> Unit) {
    Row(Modifier.statusBarsPadding().padding(horizontal = 4.dp, vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
        IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Outlined.ArrowBack, contentDescription = "Back") }
        Text(title, style = MaterialTheme.typography.titleLarge)
    }
}

@Composable
private fun MoreList(app: PrintDeckApp, open: (String) -> Unit) {
    val printer = app.printer
    val settings by printer.settings.collectAsStateWithLifecycle()
    val startingDemo by printer.startingDemo.collectAsStateWithLifecycle()
    // Read from the two flows, so the demo section shows as soon as the demo printer starts.
    val isDemo = settings?.let { uniffi.p1s_ffi.isDemoPrinter(it.serial) } ?: startingDemo
    val f by app.prefs.fahrenheit.collectAsStateWithLifecycle()
    val appearance by app.prefs.appearance.collectAsStateWithLifecycle()
    val confirmStop by app.prefs.confirmStop.collectAsStateWithLifecycle()
    var askRemove by remember { mutableStateOf(false) }
    var askTrust by remember { mutableStateOf(false) }
    val context = LocalContext.current

    Column(
        Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .statusBarsPadding()
            .padding(horizontal = 16.dp)
            .padding(top = 12.dp, bottom = 24.dp),
        verticalArrangement = Arrangement.spacedBy(20.dp),
    ) {
        Text("More", style = MaterialTheme.typography.headlineLarge, fontWeight = FontWeight.SemiBold, modifier = Modifier.padding(horizontal = 4.dp))

        // The iPad sidebar's other places, and any tab hidden in Settings › Bottom bar.
        val barChanges by app.prefs.changes.collectAsStateWithLifecycle()
        val hiddenTabs = androidx.compose.runtime.remember(barChanges) { com.printdeck.android.ui.Tab.entries - com.printdeck.android.ui.barTabs(app).toSet() }
        Section(null) {
            hiddenTabs.forEach { t ->
                Box(Modifier.testTag("more.tab.${t.name.lowercase()}")) { ReadingRow(t.title, "", icon = t.icon, onClick = { app.openPage.value = "tab:${t.name}" }) }
            }
            Box(Modifier.testTag("more.search")) { ReadingRow("Search everything", "", icon = androidx.compose.material.icons.Icons.Outlined.Search, onClick = { app.openPage.value = "search" }) }
            Box(Modifier.testTag("more.device")) { ReadingRow("Device", "", icon = Icons.Outlined.Print, onClick = { open("device") },
                trailing = { val due = app.maintenance.dueCount; if (due > 0) Text("$due due", color = com.printdeck.android.ui.theme.LocalStatusColors.current.orange) }) }
            Box(Modifier.testTag("more.cad")) { ReadingRow("CAD", "", icon = Icons.Outlined.ViewInAr, onClick = { open("cad") }) }
            Box(Modifier.testTag("more.camera")) { ReadingRow("Camera", "", icon = Icons.Outlined.Videocam, onClick = { open("camera") }) }
            Box(Modifier.testTag("more.settings")) { ReadingRow("Settings", "", icon = Icons.Outlined.Settings, divider = false, onClick = { open("settings") }) }
        }

        if (isDemo) {
            Section("Demo printer", footer = "A simulated P1S running on this phone. Fill in your real printer under Printer details to switch to it.") {
                ReadingRow("Demo P1S", "In use", icon = Icons.Outlined.Science)
                TextButton(onClick = { printer.leaveDemoPrinter() }, modifier = Modifier.padding(start = 4.dp)) {
                    Text("Stop using the demo printer", color = MaterialTheme.colorScheme.error)
                }
            }
        }

        Section("Printer") {
            ReadingRow(
                "Printer details",
                if (isDemo) "Not set" else settings?.host ?: "Not set",
                icon = Icons.Outlined.Print,
                onClick = { open("printer") },
            )
            if (!isDemo && settings != null) {
                ReadingRow(
                    "Certificate",
                    settings?.certFingerprint?.let { it.take(16) + "…" } ?: "Not yet trusted",
                    divider = true,
                )
                TextButton(onClick = { askTrust = true }, modifier = Modifier.padding(start = 4.dp)) { Text("Trust the printer's certificate again…") }
                TextButton(onClick = { askRemove = true }, modifier = Modifier.padding(start = 4.dp)) {
                    Text("Remove this printer", color = MaterialTheme.colorScheme.error)
                }
            } else if (!isDemo) {
                TextButton(onClick = { printer.useDemoPrinter() }, modifier = Modifier.padding(start = 4.dp)) { Text("Try the demo printer") }
            }
        }

        Section("Appearance") {
            SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth().padding(16.dp)) {
                val options = listOf(Appearance.DARK to "Dark", Appearance.LIGHT to "Light", Appearance.SYSTEM to "System")
                options.forEachIndexed { i, (a, label) ->
                    SegmentedButton(
                        selected = appearance == a,
                        onClick = { app.prefs.setAppearance(a) },
                        shape = SegmentedButtonDefaults.itemShape(i, options.size),
                        label = { Text(label) },
                    )
                }
            }
            Text("Temperatures", modifier = Modifier.padding(start = 16.dp), style = MaterialTheme.typography.labelLarge)
            SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth().padding(16.dp)) {
                SegmentedButton(selected = f, onClick = { app.prefs.setFahrenheit(true) }, shape = SegmentedButtonDefaults.itemShape(0, 2), label = { Text("°F") })
                SegmentedButton(selected = !f, onClick = { app.prefs.setFahrenheit(false) }, shape = SegmentedButtonDefaults.itemShape(1, 2), label = { Text("°C") })
            }
        }

        Section("Safety", footer = "Setting a heater hotter than these asks first.") {
            Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text("Ask before stopping a print")
                    Text("A stopped print can't be resumed.", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                Switch(confirmStop, { app.prefs.setConfirmStop(it) })
            }
            WarnStepper("Warn above nozzle", app.prefs.nozzleWarnC, 200..300, f) { app.prefs.nozzleWarnC = it }
            WarnStepper("Warn above bed", app.prefs.bedWarnC, 60..100, f) { app.prefs.bedWarnC = it }
        }

        val version = remember {
            runCatching { context.packageManager.getPackageInfo(context.packageName, 0).versionName }.getOrNull() ?: ""
        }
        Text(
            "PrintDeck $version for Android. Talks to your printer directly on your network.",
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            textAlign = TextAlign.Center,
            modifier = Modifier.fillMaxWidth(),
        )
    }

    if (askRemove) {
        ConfirmDialog(
            title = "Remove this printer?",
            message = "The access code is deleted from this phone. The printer itself isn't changed.",
            confirm = "Remove",
            onConfirm = { printer.removePrinter() },
            onDismiss = { askRemove = false },
        )
    }
    if (askTrust) {
        ConfirmDialog(
            title = "Trust the printer's certificate again?",
            message = "Only do this if you reset or replaced the printer, or just updated its firmware. If you didn't, another device on your network may be pretending to be the printer.",
            confirm = "Trust it again",
            destructive = false,
            onConfirm = { printer.forgetCertificate() },
            onDismiss = { askTrust = false },
        )
    }
}

@Composable
private fun WarnStepper(title: String, start: Int, range: IntRange, f: Boolean, save: (Int) -> Unit) {
    var value by remember { mutableIntStateOf(start) }
    Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(title, modifier = Modifier.weight(1f))
        FilledTonalIconButton(onClick = { value = (value - 5).coerceAtLeast(range.first); save(value) }, enabled = value > range.first) { Text("−") }
        Text(Format.temp(value.toFloat(), f), modifier = Modifier.width(72.dp), textAlign = TextAlign.Center)
        FilledTonalIconButton(onClick = { value = (value + 5).coerceAtMost(range.last); save(value) }, enabled = value < range.last) { Text("+") }
    }
}
