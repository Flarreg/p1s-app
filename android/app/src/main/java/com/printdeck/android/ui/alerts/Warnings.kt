package com.printdeck.android.ui.alerts

import android.graphics.BitmapFactory
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.ErrorOutline
import androidx.compose.material.icons.outlined.Visibility
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import com.printdeck.android.ui.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.printdeck.android.PrintDeckApp
import com.printdeck.android.model.AlertCenter
import com.printdeck.android.model.Format
import com.printdeck.android.ui.ConfirmDialog
import com.printdeck.android.ui.Section
import com.printdeck.android.ui.theme.LocalStatusColors
import uniffi.p1s_ffi.AlertLevel
import uniffi.p1s_ffi.AlertOrigin
import uniffi.p1s_ffi.AlertPlace
import uniffi.p1s_ffi.ConnectionState
import uniffi.p1s_ffi.FanKind
import uniffi.p1s_ffi.IssueAlert
import uniffi.p1s_ffi.JobState
import uniffi.p1s_ffi.WatchFinding
import uniffi.p1s_ffi.WatchFindingKind
import uniffi.p1s_ffi.WatchLevel
import uniffi.p1s_ffi.WatchMode

/**
 * The one full-screen layout every critical warning uses, as on the iPad: a
 * red rule across the top, what kind of warning it is, the problem as a large
 * title, the facts under it, and the safe choice as the first button at the
 * bottom.
 */
@Composable
fun WarningScreen(kind: String, icon: ImageVector, title: String, subtitle: String?, tag: String, content: @Composable ColumnScope.() -> Unit, actions: @Composable ColumnScope.() -> Unit) {
    Surface(Modifier.fillMaxSize().testTag(tag), color = MaterialTheme.colorScheme.background) {
        Column(Modifier.fillMaxSize()) {
            Box(Modifier.fillMaxWidth().statusBarsPadding().height(4.dp).background(LocalStatusColors.current.red))
            Column(Modifier.weight(1f).verticalScroll(rememberScrollState()).padding(horizontal = 24.dp, vertical = 24.dp),
                verticalArrangement = Arrangement.spacedBy(18.dp)) {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Icon(icon, null, tint = LocalStatusColors.current.red, modifier = Modifier.size(18.dp))
                        Spacer(Modifier.width(6.dp))
                        Text(kind, style = MaterialTheme.typography.labelLarge, color = LocalStatusColors.current.red)
                    }
                    Text(title, style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.Bold)
                    subtitle?.let { Text(it, style = MaterialTheme.typography.titleMedium, color = MaterialTheme.colorScheme.onSurfaceVariant) }
                }
                content()
            }
            Column(Modifier.fillMaxWidth().navigationBarsPadding().padding(horizontal = 24.dp, vertical = 14.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) { actions() }
        }
    }
}

/**
 * The printer's controls a critical fault needs at once: live temperatures
 * with each heater's off switch, pause or stop for a running print, and the
 * fans at full to cool down.
 */
@Composable
fun WarningControls(app: PrintDeckApp) {
    val printer = app.printer
    val s by printer.status.collectAsStateWithLifecycle()
    val conn by printer.connection.collectAsStateWithLifecycle()
    val f by app.prefs.fahrenheit.collectAsStateWithLifecycle()
    val pending by printer.pending.collectAsStateWithLifecycle()
    val connected = conn is ConnectionState.Connected
    var confirmStop by remember { mutableStateOf(false) }
    Surface(shape = RoundedCornerShape(14.dp), color = MaterialTheme.colorScheme.surfaceContainerHigh, modifier = Modifier.fillMaxWidth().testTag("warning.controls")) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Text("Printer controls", style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.onSurfaceVariant)
            Heater(app, "Nozzle", s?.nozzleTemp, s?.nozzleTarget, f, "nozzle", connected) { it.setNozzleTemp(0u.toUShort()) }
            Heater(app, "Bed", s?.bedTemp, s?.bedTarget, f, "bed", connected) { it.setBedTemp(0u.toUShort()) }
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                if (s?.jobActive == true) {
                    if (s?.state != JobState.PAUSED) {
                        OutlinedButton(onClick = { printer.perform("Pause", success = "Paused") { it.pause() } }, enabled = connected && pending == null, contentPadding = androidx.compose.foundation.layout.PaddingValues(horizontal = 8.dp, vertical = 10.dp), modifier = Modifier.weight(1f)) {
                            Text(if (pending == "Pause") "Pausing…" else "Pause print", maxLines = 1)
                        }
                    }
                    OutlinedButton(onClick = { confirmStop = true }, enabled = connected, contentPadding = androidx.compose.foundation.layout.PaddingValues(horizontal = 8.dp, vertical = 10.dp), modifier = Modifier.weight(1f)) { Text("Stop print", color = LocalStatusColors.current.red, maxLines = 1) }
                }
                OutlinedButton(onClick = {
                    listOf(FanKind.PART, FanKind.AUX, FanKind.CHAMBER).forEach { fan ->
                        printer.perform("Fans to full", key = "fan.$fan") { it.setFan(fan, 100u.toUByte()) }
                    }
                }, enabled = connected, contentPadding = androidx.compose.foundation.layout.PaddingValues(horizontal = 8.dp, vertical = 10.dp), modifier = Modifier.weight(1f)) { Text("Fans to full", maxLines = 1) }
            }
            if (!connected) Text("Not connected to the printer, so these can't be sent.", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
    if (confirmStop) ConfirmDialog("Stop this print?", "The job is canceled and can't be resumed.", "Stop print",
        onConfirm = { printer.perform("Stop", success = "Print stopped") { it.stop() } }, onDismiss = { confirmStop = false })
}

@Composable
private fun Heater(app: PrintDeckApp, title: String, now: Float?, target: Float?, f: Boolean, key: String, connected: Boolean,
                   off: suspend (uniffi.p1s_ffi.PrinterSession) -> uniffi.p1s_ffi.CommandResult) {
    val on = (target ?: 0f) > 0f
    Row(verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f)) {
            Text(title)
            Text(if (on) "${Format.temp(now, f)} heating to ${Format.temp(target, f)}" else "${Format.temp(now, f)}, heater off",
                style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        OutlinedButton(onClick = { app.printer.perform("$title off", key = key, op = off) }, enabled = connected && on && !com.printdeck.android.ui.sending(app, key),
            modifier = Modifier.widthIn(min = 110.dp).testTag("warning.$key.off")) { Text("$title off") }
    }
    com.printdeck.android.ui.CommandStatus(app, key, modifier = Modifier.padding(start = 0.dp))
}

/** What's wrong, what it can damage and how to fix it, for one alert. */
@Composable
private fun CriticalDetail(alert: IssueAlert, showTitle: Boolean, go: ((AlertPlace) -> Unit)?) {
    val red = LocalStatusColors.current.red
    Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(14.dp)).background(MaterialTheme.colorScheme.surfaceContainerHigh)
        .border(1.dp, red.copy(alpha = 0.5f), RoundedCornerShape(14.dp)).padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        if (showTitle) Text(alert.title, style = MaterialTheme.typography.titleMedium)
        Fact("What's wrong", alert.why)
        if (alert.risk.isNotBlank()) Fact("What it can damage", alert.risk, labelColor = red)
        if (alert.steps.isNotEmpty()) {
            Text("How to fix it", style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.onSurfaceVariant)
            alert.steps.forEachIndexed { i, step -> Row { Text("${i + 1}.", fontWeight = FontWeight.SemiBold, modifier = Modifier.widthIn(min = 22.dp)); Text(step) } }
        } else if (alert.fix.isNotBlank()) Fact("How to fix it", alert.fix)
        if (alert.fixedWhen.isNotBlank()) Fact("You'll know it's fixed when", alert.fixedWhen)
        val place = alert.goTo
        if (go != null && place != null) OutlinedButton(onClick = { go(place) }) { Text(placeLabel(place)) }
    }
}

@Composable
private fun Fact(label: String, text: String, color: androidx.compose.ui.graphics.Color = MaterialTheme.colorScheme.onSurface,
                 labelColor: androidx.compose.ui.graphics.Color = MaterialTheme.colorScheme.onSurfaceVariant) {
    Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
        Text(label, style = MaterialTheme.typography.labelLarge, color = labelColor)
        Text(text, color = color)
    }
}

fun placeLabel(p: AlertPlace) = when (p) {
    AlertPlace.CONTROLS -> "Open Controls"
    AlertPlace.DEVICE -> "Open Device"
    AlertPlace.MAINTENANCE -> "Open Maintenance"
    AlertPlace.SD_CARD -> "Open SD card"
    AlertPlace.SETTINGS -> "Open Settings"
}

/**
 * Pops a new critical problem up full screen from any screen, as the iPad's
 * CriticalAlertPresenter: each critical alert once, and again if it clears and
 * comes back. Closing leaves it on the Dashboard and Device.
 */
@Composable
fun CriticalAlertPopup(app: PrintDeckApp) {
    val alerts by app.alerts.current.collectAsStateWithLifecycle()
    val critical = alerts.filter { it.level == AlertLevel.CRITICAL }
    var shown by rememberSaveable { mutableStateOf(setOf<String>()) }
    var popup by remember { mutableStateOf<List<IssueAlert>?>(null) }
    LaunchedEffect(critical.map { it.id }) {
        // Forget ones that cleared, so a comeback pops up again.
        shown = shown.intersect(critical.map { it.id }.toSet())
        val new = critical.filter { it.id !in shown }
        if (new.isNotEmpty()) { shown = shown + new.map { it.id }; popup = new }
    }
    val list = popup ?: return
    // Show the alerts as they are now; close when they have all cleared.
    val live = list.mapNotNull { a -> critical.firstOrNull { it.id == a.id } }
    if (live.isEmpty()) { popup = null; return }
    val emergency by app.printer.emergencyRunning.collectAsStateWithLifecycle()
    fun go(place: AlertPlace) { popup = null; app.open(place) }
    Dialog(onDismissRequest = { popup = null }, properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)) {
        val one = live.size == 1
        WarningScreen(
            kind = if (one) "Critical problem" else "${live.size} critical problems",
            icon = Icons.Outlined.ErrorOutline,
            title = if (one) live[0].title else "Your printer has ${live.size} problems that can damage it",
            subtitle = if (one) "This can damage your printer. Fix it before you print again." else "Fix these before you print again.",
            tag = "critical.popup",
            content = {
                // The controls the steps name come first, so fixing it never means leaving the warning.
                if (live.any { it.origin == AlertOrigin.PRINTER || it.origin == AlertOrigin.DEMO }) WarningControls(app)
                live.forEach { CriticalDetail(it, showTitle = !one, go = if (one) null else ::go) }
                Text(AlertCenter.GATE_RULE, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            },
            actions = {
                HoldToStop(disabled = emergency) { app.printer.emergencyStop() }
                val place = live[0].goTo
                // Grey, so the red stop button stays the one loud thing here.
                androidx.compose.material3.FilledTonalButton(onClick = { if (one && place != null) go(place) else go(AlertPlace.DEVICE) }, modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp)) {
                    Text(if (one && place != null) placeLabel(place) else "Open Device")
                }
                TextButton(onClick = { popup = null }, modifier = Modifier.fillMaxWidth().heightIn(min = 44.dp).testTag("critical.close")) { Text("Close") }
            },
        )
    }
}

// Failure detection

fun findingFromCamera(k: WatchFindingKind) = when (k) {
    WatchFindingKind.SPAGHETTI, WatchFindingKind.PART_MOVED, WatchFindingKind.NOTHING_ON_PLATE, WatchFindingKind.CAMERA_DARK -> true
    else -> false
}

fun watchModeLabel(m: WatchMode) = when (m) {
    WatchMode.IDLE -> "Off"
    WatchMode.LEARNING -> "Learning the print"
    WatchMode.WATCHING -> "Watching camera and reports"
    WatchMode.REPORTS_ONLY -> "Watching the printer's reports"
}

/** Failure detection's alert, full screen from any screen, as the iPad's WatchAlertSheet. */
@Composable
fun WatchAlertScreen(app: PrintDeckApp) {
    val printer = app.printer
    val finding by printer.watchAlert.collectAsStateWithLifecycle()
    val s by printer.status.collectAsStateWithLifecycle()
    val frame by printer.cameraFrame.collectAsStateWithLifecycle()
    val fd = finding ?: return
    var confirmStop by remember { mutableStateOf(false) }
    Dialog(onDismissRequest = { printer.closeWatchAlert() }, properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)) {
        WarningScreen(
            kind = if (s?.state == JobState.PAUSED) "Print paused: it may be failing" else "Your print may be failing",
            icon = Icons.Outlined.Visibility, title = fd.title, subtitle = fd.detail, tag = "watch.alert",
            content = {
                val bmp = remember(frame) { frame?.let { BitmapFactory.decodeByteArray(it, 0, it.size)?.asImageBitmap() } }
                if (findingFromCamera(fd.kind) && bmp != null) {
                    Image(bmp, "Camera picture of the print", Modifier.fillMaxWidth().heightIn(max = 360.dp).clip(RoundedCornerShape(12.dp)), contentScale = ContentScale.Fit)
                }
                Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(14.dp)).background(MaterialTheme.colorScheme.surfaceContainerHigh)
                    .border(1.dp, LocalStatusColors.current.red.copy(alpha = 0.5f), RoundedCornerShape(14.dp)).padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Fact("How sure", "${(fd.confidence * 100).toInt()}%, from the ${if (findingFromCamera(fd.kind)) "camera" else "printer's reports"}")
                    Fact("What to do", when (s?.state) {
                        JobState.PAUSED -> "The print is paused. Look at it, then resume if it's fine or stop it if it isn't."
                        JobState.PRINTING -> "Pause the print and look at it. If it's fine, resume it from here."
                        else -> "Look at the printer before you start another print."
                    })
                }
            },
            actions = {
                if (s?.state == JobState.PAUSED) {
                    Button(onClick = { printer.perform("Resume", success = "Resumed") { it.resume() }; printer.ignoreFinding(fd.kind) }, modifier = Modifier.fillMaxWidth()) { Text("It's fine, resume") }
                } else if (s?.state == JobState.PRINTING) {
                    // Pausing is the safe first step: it can be resumed.
                    Button(onClick = { printer.perform("Pause", success = "Paused") { it.pause() }; printer.closeWatchAlert() }, modifier = Modifier.fillMaxWidth().testTag("watch.pause")) { Text("Pause the print") }
                }
                if (s?.jobActive == true) OutlinedButton(onClick = { confirmStop = true }, modifier = Modifier.fillMaxWidth()) { Text("Stop the print", color = LocalStatusColors.current.red) }
                TextButton(onClick = { printer.ignoreFinding(fd.kind) }, modifier = Modifier.fillMaxWidth().testTag("watch.ignore")) { Text("Ignore for this print") }
            },
        )
    }
    if (confirmStop) ConfirmDialog("Stop this print?", "The job is canceled and can't be resumed.", "Stop print",
        onConfirm = { printer.perform("Stop", success = "Print stopped") { it.stop() }; printer.closeWatchAlert() }, onDismiss = { confirmStop = false })
}

/** The Dashboard's group on failure detection: what it watches and anything it has seen. */
@Composable
fun WatchPanel(app: PrintDeckApp) {
    val verdict by app.printer.watchVerdict.collectAsStateWithLifecycle()
    val v = verdict ?: return
    val c = LocalStatusColors.current
    val color = when {
        v.findings.any { it.level == WatchLevel.ALERT } -> c.red
        v.findings.any { it.level == WatchLevel.WATCH } -> c.orange
        v.mode == WatchMode.WATCHING -> c.green
        v.mode == WatchMode.IDLE -> MaterialTheme.colorScheme.onSurfaceVariant
        else -> c.yellow
    }
    Section("Failure detection", trailing = { TextButton(onClick = { app.openPage.value = "settings:DETECTION" }, modifier = Modifier.testTag("watch.settings")) { Text("Settings") } }) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 14.dp).testTag("watch.panel"), verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.size(8.dp).clip(CircleShape).background(color))
            Spacer(Modifier.width(10.dp))
            Text(watchModeLabel(v.mode))
        }
        v.findings.filter { it.level != WatchLevel.INFO || it.kind == WatchFindingKind.CAMERA_DARK }.forEach { f ->
            androidx.compose.material3.HorizontalDivider(Modifier.padding(start = 16.dp), color = MaterialTheme.colorScheme.outlineVariant)
            Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 10.dp), verticalAlignment = Alignment.Top) {
                Box(Modifier.padding(top = 6.dp).size(8.dp).clip(CircleShape).background(when (f.level) { WatchLevel.ALERT -> c.red; WatchLevel.WATCH -> c.orange; else -> MaterialTheme.colorScheme.onSurfaceVariant }))
                Spacer(Modifier.width(10.dp))
                Column(Modifier.weight(1f)) {
                    Text(f.title, fontWeight = FontWeight.Medium)
                    Text(f.detail, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                TextButton(onClick = { app.printer.ignoreFinding(f.kind) }) { Text("Ignore") }
            }
        }
    }
}
