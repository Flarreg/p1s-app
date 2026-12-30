package com.printdeck.android.ui.dashboard

import android.graphics.BitmapFactory
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Air
import androidx.compose.material.icons.outlined.Lightbulb
import androidx.compose.material.icons.outlined.LocalFireDepartment
import androidx.compose.material.icons.outlined.Pause
import androidx.compose.material.icons.outlined.PlayArrow
import androidx.compose.material.icons.outlined.SdCard
import androidx.compose.material.icons.outlined.Speed
import androidx.compose.material.icons.outlined.Stop
import androidx.compose.material.icons.outlined.Sync
import androidx.compose.material.icons.outlined.Thermostat
import androidx.compose.material.icons.outlined.Videocam
import androidx.compose.material.icons.outlined.VideocamOff
import androidx.compose.material.icons.outlined.Wifi
import androidx.compose.material.icons.outlined.WifiOff
import androidx.compose.material.icons.outlined.Layers
import androidx.compose.material.icons.outlined.Circle
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material.icons.outlined.Search
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import com.printdeck.android.ui.OutlinedButton
import com.printdeck.android.ui.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.Surface
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.printdeck.android.PrintDeckApp
import com.printdeck.android.model.Format
import com.printdeck.android.ui.ConfirmDialog
import com.printdeck.android.ui.ReadingRow
import com.printdeck.android.ui.Section
import com.printdeck.android.ui.StatusBadge
import com.printdeck.android.ui.alerts.AlertCards
import com.printdeck.android.ui.controls.HeatRequest
import com.printdeck.android.ui.controls.PreheatPreset
import com.printdeck.android.ui.controls.heatOrAsk
import com.printdeck.android.ui.stateTint
import com.printdeck.android.ui.theme.LocalStatusColors
import kotlinx.coroutines.delay
import uniffi.p1s_ffi.ConnectionState
import uniffi.p1s_ffi.FanKind
import uniffi.p1s_ffi.JobState
import uniffi.p1s_ffi.PrintSpeed
import uniffi.p1s_ffi.StatusSnapshot
import uniffi.p1s_ffi.Tray

@Composable
fun DashboardScreen(app: PrintDeckApp, onOpenControls: () -> Unit, onOpenSettings: () -> Unit, onStartPrint: () -> Unit) {
    val printer = app.printer
    val status by printer.status.collectAsStateWithLifecycle()
    val cached by printer.statusIsCached.collectAsStateWithLifecycle()
    val f by app.prefs.fahrenheit.collectAsStateWithLifecycle()
    val wide = LocalConfiguration.current.screenWidthDp >= 600
    // Settings › Dashboard: which panels show, as on the iPad.
    val prefChanges by app.prefs.changes.collectAsStateWithLifecycle()
    val showCamera = remember(prefChanges) { app.prefs.bool("pref.dashboard.camera", true) }
    val showAms = remember(prefChanges) { app.prefs.bool("pref.dashboard.ams", true) }
    val showFans = remember(prefChanges) { app.prefs.bool("pref.dashboard.fans", true) }
    val showDetails = remember(prefChanges) { app.prefs.bool("pref.dashboard.details", true) }

    Column(
        Modifier
            .fillMaxSize()
            .testTag("dashboard.scroll")
            .verticalScroll(rememberScrollState())
            .statusBarsPadding()
            .padding(horizontal = 16.dp)
            .padding(top = 12.dp, bottom = 24.dp),
        verticalArrangement = Arrangement.spacedBy(if (com.printdeck.android.ui.theme.LocalLook.current.compact) 14.dp else 20.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(
                if (printer.isDemo) "Demo P1S" else printer.settings.value?.name?.ifBlank { null } ?: "Dashboard",
                style = MaterialTheme.typography.headlineLarge,
                fontWeight = FontWeight.SemiBold,
                modifier = Modifier.weight(1f).padding(horizontal = 2.dp).testTag("dashboard.title"),
            )
            // Search everything: the iPad's ⌘K palette.
            androidx.compose.material3.IconButton(onClick = { app.openPage.value = "search" }, modifier = Modifier.testTag("open.search")) {
                Icon(androidx.compose.material.icons.Icons.Outlined.Search, "Search everything")
            }
        }
        val s = status
        // As on the iPad: until the printer's first full report, the waiting view, not empty panels.
        if (s == null || !s.hasData) {
            WaitingView(app, onOpenSettings)
            return@Column
        }
        ConnectionStrip(app, onOpenSettings)
        if (cached) {
            Text(
                "Showing the last report saved on this phone. Waiting for the printer…",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(horizontal = 4.dp),
            )
        }
        if (s.firmwareUpdating) FirmwareUpdateNote(s.firmwareProgress?.toInt())
        // As on the iPad: a print finishing, failing, pausing or starting can be felt.
        com.printdeck.android.ui.BuzzOn(s.state) { old, new ->
            when (new) {
                JobState.FINISHED -> androidx.compose.ui.hapticfeedback.HapticFeedbackType.Confirm
                JobState.FAILED -> androidx.compose.ui.hapticfeedback.HapticFeedbackType.Reject
                JobState.PAUSED -> androidx.compose.ui.hapticfeedback.HapticFeedbackType.LongPress
                JobState.PRINTING -> if (old != JobState.PAUSED) androidx.compose.ui.hapticfeedback.HapticFeedbackType.Confirm else null
                else -> null
            }
        }
        com.printdeck.android.ui.BuzzOn(s.chamberLight) { _, _ -> androidx.compose.ui.hapticfeedback.HapticFeedbackType.SegmentTick }
        com.printdeck.android.ui.alerts.PrinterErrorCard(app, s)
        AlertCards(app, onOpenControls)
        JobHeader(app, s, f, onStartPrint)
        com.printdeck.android.ui.alerts.WatchPanel(app)
        if (wide && (showCamera || showAms)) {
            Row(horizontalArrangement = Arrangement.spacedBy(16.dp)) {
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(20.dp)) {
                    if (showCamera) CameraCard(app)
                    if (showAms) FilamentCard(s)
                    if (showDetails) PrinterCard(app, s)
                }
                Column(Modifier.weight(1f)) { ConditionsCard(app, s, f, showFans, onOpenControls) }
            }
        } else {
            if (showCamera) CameraCard(app)
            if (showAms) FilamentCard(s)
            ConditionsCard(app, s, f, showFans, onOpenControls)
            if (showDetails) PrinterCard(app, s)
        }
    }
}

/**
 * What the iPad shows at the foot of its sidebar: the connection when it isn't
 * simply connected, with the fix for each failure, and a warning when a link
 * that looks open has gone quiet.
 */
@Composable
private fun ConnectionStrip(app: PrintDeckApp, onOpenSettings: () -> Unit) {
    val printer = app.printer
    val conn by printer.connection.collectAsStateWithLifecycle()
    var confirmTrust by remember { mutableStateOf(false) }
    var quiet by remember { mutableStateOf<Long?>(null) }
    LaunchedEffect(conn) {
        // Checked every 5 s: the warning starts at 20 s, so a faster tick only wakes the CPU.
        while (true) { quiet = printer.secondsSinceUpdate()?.takeIf { it >= 20 }; delay(5_000) }
    }
    val colors = com.printdeck.android.ui.theme.LocalStatusColors.current
    val (tint, lines) = when (val c = conn) {
        is ConnectionState.Connected -> if (quiet == null) return else colors.orange to "No update for $quiet s. The status may be out of date."
        is ConnectionState.Connecting -> colors.orange to null
        is ConnectionState.Reconnecting -> colors.orange to c.reason
        is ConnectionState.WrongAccessCode -> colors.red to "Check the access code on the printer screen under Settings › WLAN. It can change after a firmware update."
        is ConnectionState.CertificateChanged -> colors.red to "The printer presented a different security certificate. If you reset or replaced it, trust it again."
        is ConnectionState.Closed -> MaterialTheme.colorScheme.onSurfaceVariant to null
    }
    Surface(shape = RoundedCornerShape(16.dp), color = tint.copy(alpha = 0.12f), modifier = Modifier.fillMaxWidth().testTag("connection.strip")) {
        Column(Modifier.padding(horizontal = 16.dp, vertical = 12.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Box(Modifier.size(8.dp).clip(CircleShape).background(tint))
                Spacer(Modifier.width(10.dp))
                Text(if (conn is ConnectionState.Connected) "Connected" else Format.connection(conn), style = MaterialTheme.typography.titleSmall)
            }
            lines?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = if (conn is ConnectionState.Connected) tint else MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 3) }
            when (conn) {
                is ConnectionState.WrongAccessCode -> TextButton(onClick = onOpenSettings) { Text("Change the access code") }
                is ConnectionState.CertificateChanged -> TextButton(onClick = { confirmTrust = true }) { Text("Trust the printer again…") }
                is ConnectionState.Closed -> TextButton(onClick = { printer.reconnect() }) { Text("Connect") }
                is ConnectionState.Connected -> TextButton(onClick = { printer.wake() }) { Text("Check now") }
                else -> {}
            }
        }
    }
    if (confirmTrust) com.printdeck.android.ui.ConfirmDialog("Trust the new certificate?",
        "Only do this if you reset or replaced the printer, or just updated its firmware. If you didn't, another device on your network may be pretending to be the printer.",
        "Trust it", destructive = false, onConfirm = { printer.forgetCertificate() }, onDismiss = { confirmTrust = false })
}

@Composable
private fun WaitingView(app: PrintDeckApp, onOpenSettings: () -> Unit) {
    val conn by app.printer.connection.collectAsStateWithLifecycle()
    var slow by remember { mutableStateOf(false) }
    LaunchedEffect(app.printer.isDemo) {
        slow = false
        delay(20_000)
        slow = true
    }
    Column(
        Modifier.fillMaxWidth().heightIn(min = 360.dp).padding(24.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(14.dp, Alignment.CenterVertically),
    ) {
        val failed = conn is ConnectionState.WrongAccessCode || conn is ConnectionState.CertificateChanged || conn is ConnectionState.Closed
        Icon(if (failed) Icons.Outlined.WifiOff else Icons.Outlined.Wifi, contentDescription = null, modifier = Modifier.size(40.dp), tint = MaterialTheme.colorScheme.onSurfaceVariant)
        Text(Format.connection(conn), style = MaterialTheme.typography.titleLarge, textAlign = TextAlign.Center)
        when {
            failed -> {
                val why = when (val c = conn) {
                    is ConnectionState.WrongAccessCode -> "The printer turned down the access code. It changes whenever LAN Only Mode or Developer Mode is switched; copy it again from the printer's WLAN page."
                    is ConnectionState.CertificateChanged -> c.message
                    else -> "Check that the printer is on and on the same Wi-Fi as this phone."
                }
                Text(why, textAlign = TextAlign.Center, color = MaterialTheme.colorScheme.onSurfaceVariant)
                Button(onClick = onOpenSettings) { Text("Check printer details") }
                TextButton(onClick = { app.printer.reconnect() }) { Text("Try again") }
            }
            slow -> {
                Text(
                    "This is taking longer than it should. Check that the IP address and serial number match the printer's screen, and that the printer and this phone are on the same Wi-Fi.",
                    textAlign = TextAlign.Center,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                Button(onClick = onOpenSettings) { Text("Check printer details") }
                TextButton(onClick = { app.printer.reconnect() }) { Text("Try again") }
            }
            else -> {
                Text("Waiting for the printer's first report.", color = MaterialTheme.colorScheme.onSurfaceVariant)
                CircularProgressIndicator()
            }
        }
    }
}

/** The job: name and state, the percentage as the one large figure, a thin bar and the time left. */
@Composable
private fun JobHeader(app: PrintDeckApp, s: StatusSnapshot, f: Boolean, onStartPrint: () -> Unit) {
    var showSkip by remember { mutableStateOf(false) }
    // Search everything's "Skip parts".
    val openReq by app.openPage.collectAsStateWithLifecycle()
    LaunchedEffect(openReq) { if (openReq == "skip") { app.openPage.value = null; if (s.jobActive) showSkip = true } }
    if (showSkip) {
        androidx.compose.ui.window.Dialog(
            onDismissRequest = { showSkip = false },
            properties = androidx.compose.ui.window.DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false),
        ) { com.printdeck.android.ui.print.SkipPartsScreen(app) { showSkip = false } }
    }
    val printer = app.printer
    val pending by printer.pending.collectAsStateWithLifecycle()
    val confirmStop by app.prefs.confirmStop.collectAsStateWithLifecycle()
    var askStop by remember { mutableStateOf(false) }
    val fraction = ((s.percent?.toInt() ?: 0).coerceIn(0, 100)) / 100f

    Column(Modifier.padding(horizontal = 4.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Row(verticalAlignment = Alignment.Bottom) {
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(
                    s.jobName ?: "No job",
                    style = MaterialTheme.typography.titleLarge,
                    fontWeight = FontWeight.SemiBold,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    StatusBadge(s.stateLabel, stateTint(s.state))
                    val layer = s.layer
                    val total = s.totalLayers
                    if (layer != null && total != null && total > 0u) {
                        Text("Layer $layer of $total", style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
                s.stageLabel?.let { Text(it, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1) }
            }
            if (s.jobActive || s.percent != null && s.jobName != null) {
                Text(Format.percent(s.percent), style = MaterialTheme.typography.displaySmall, fontWeight = FontWeight.SemiBold)
            }
        }
        if (!s.jobActive) {
            // An idle printer: the next thing to do is start one. While a
            // critical problem stands, printing goes through the three-step warning.
            val held = app.alerts.current.collectAsStateWithLifecycle().value.any { it.level == uniffi.p1s_ffi.AlertLevel.CRITICAL }
            Button(onClick = onStartPrint, modifier = Modifier.testTag("dashboard.startPrint")) {
                Icon(Icons.Outlined.PlayArrow, null); Spacer(Modifier.width(6.dp)); Text("Start a print")
            }
            if (held) Text(com.printdeck.android.model.AlertCenter.GATE_RULE, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        if (s.jobActive || s.state == JobState.FINISHED) {
            LinearProgressIndicator(
                progress = { fraction },
                modifier = Modifier.fillMaxWidth().height(6.dp).clip(RoundedCornerShape(3.dp)),
                drawStopIndicator = {},
            )
            val left = s.remainingMinutes
            if (s.jobActive && left != null) {
                val finish = Format.finishTime(left)
                Text(
                    "${Format.duration(left)} left" + (finish?.let { " · done around $it" } ?: ""),
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }
        if (s.jobActive) {
            // Two even rows: what changes the print (Pause or Resume, Stop), then what looks at it.
            val sent by printer.lastSent.collectAsStateWithLifecycle()
            val job = sent
            val data = job?.bytes
            var follow by remember { mutableStateOf(false) }
            val gap = Arrangement.spacedBy(10.dp)
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Row(horizontalArrangement = gap) {
                    if (s.state == JobState.PAUSED) {
                        FilledTonalButton(
                            onClick = { printer.perform("Resume", success = "Resumed") { it.resume() } },
                            enabled = pending == null,
                            modifier = Modifier.weight(1f).heightIn(min = 44.dp).testTag("job.resume"),
                        ) {
                            Icon(Icons.Outlined.PlayArrow, null, Modifier.size(20.dp)); Spacer(Modifier.width(6.dp)); Text(if (pending == "Resume") "Sending…" else "Resume")
                        }
                    } else {
                        FilledTonalButton(
                            onClick = { printer.perform("Pause", success = "Paused") { it.pause() } },
                            enabled = pending == null,
                            modifier = Modifier.weight(1f).heightIn(min = 44.dp).testTag("job.pause"),
                        ) {
                            Icon(Icons.Outlined.Pause, null, Modifier.size(20.dp)); Spacer(Modifier.width(6.dp)); Text(if (pending == "Pause") "Sending…" else "Pause")
                        }
                    }
                    FilledTonalButton(
                        onClick = { if (confirmStop) askStop = true else printer.perform("Stop", success = "Print stopped") { it.stop() } },
                        enabled = pending == null,
                        colors = ButtonDefaults.filledTonalButtonColors(contentColor = com.printdeck.android.ui.theme.LocalStatusColors.current.red),
                        modifier = Modifier.weight(1f).heightIn(min = 44.dp).testTag("job.stop"),
                    ) {
                        Icon(Icons.Outlined.Stop, null, Modifier.size(20.dp)); Spacer(Modifier.width(6.dp)); Text(if (pending == "Stop") "Sending…" else "Stop")
                    }
                }
                Row(horizontalArrangement = gap) {
                    OutlinedButton(onClick = { showSkip = true }, modifier = Modifier.weight(1f).heightIn(min = 44.dp).testTag("job.skip")) {
                        Text("Skip parts")
                    }
                    // Follow in 3D: the print path of the job this phone sent, at the layer printing now.
                    if (job != null && data != null) {
                        OutlinedButton(onClick = { follow = true }, modifier = Modifier.weight(1f).heightIn(min = 44.dp).testTag("job.follow3d")) { Text("Follow in 3D") }
                    } else Spacer(Modifier.weight(1f))
                }
            }
            if (follow && job != null && data != null) com.printdeck.android.ui.viewer.ViewerScreen(app, job.name, data, job.plate, startLayers = true, live = true) { follow = false }
        }
    }
    if (askStop) {
        ConfirmDialog(
            title = "Stop this print?",
            message = "The job is canceled and can't be resumed.",
            confirm = "Stop print",
            onConfirm = { printer.perform("Stop", success = "Print stopped") { it.stop() } },
            onDismiss = { askStop = false },
        )
    }
}

@Composable
private fun CameraCard(app: PrintDeckApp) {
    val printer = app.printer
    var on by rememberSaveable { mutableStateOf(false) }
    val frame by printer.cameraFrame.collectAsStateWithLifecycle()
    val error by printer.cameraError.collectAsStateWithLifecycle()
    DisposableEffect(on) {
        if (on) printer.startCamera()
        onDispose { if (on) printer.stopCamera() }
    }
    Section("Camera", trailing = {
        TextButton(onClick = { on = !on }, modifier = Modifier.testTag("camera.toggle")) { Text(if (on) "Stop" else "Start") }
    }) {
        val bitmap = remember(frame) { frame?.let { runCatching { BitmapFactory.decodeByteArray(it, 0, it.size)?.asImageBitmap() }.getOrNull() } }
        when {
            on && bitmap != null -> Image(
                bitmap, contentDescription = "Camera view of the print bed",
                contentScale = ContentScale.Fit,
                modifier = Modifier.fillMaxWidth().aspectRatio(16f / 9f).background(Color.Black),
            )
            on && error != null -> Text(error ?: "", modifier = Modifier.padding(16.dp), color = MaterialTheme.colorScheme.onSurfaceVariant)
            on -> Box(Modifier.fillMaxWidth().aspectRatio(16f / 9f), contentAlignment = Alignment.Center) { CircularProgressIndicator() }
            else -> ReadingRow("Camera off", "", icon = Icons.Outlined.VideocamOff, divider = false, trailing = {})
        }
    }
}

@Composable
private fun FilamentCard(s: StatusSnapshot) {
    val ams = s.ams
    if (ams.isEmpty() && s.externalSpool == null) return
    Section("Filament") {
        ams.forEachIndexed { i, unit ->
            Row(Modifier.fillMaxWidth().padding(start = 16.dp, end = 16.dp, top = 14.dp), verticalAlignment = Alignment.CenterVertically) {
                Text("AMS ${unit.index + 1u}", style = MaterialTheme.typography.titleSmall, modifier = Modifier.weight(1f))
                unit.humidityLevel?.let {
                    Text("Humidity: ${Format.humidity(it.toInt())}", style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
            Row(Modifier.fillMaxWidth().padding(12.dp), horizontalArrangement = Arrangement.SpaceEvenly) {
                for (slot in 0 until 4) {
                    val tray = unit.trays.firstOrNull { it.index.toInt() % 4 == slot }
                    TraySlot(tray, active = tray != null && s.activeTray == tray.index, modifier = Modifier.weight(1f))
                }
            }
            if (i < ams.lastIndex) HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
        }
        s.externalSpool?.takeIf { it.loaded }?.let { tray ->
            if (ams.isNotEmpty()) HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
            ReadingRow("External spool", listOfNotNull(tray.material, tray.remainingPercent?.let { "$it%" }).joinToString(" · ").ifEmpty { "Loaded" }, divider = false)
        }
    }
}

@Composable
private fun TraySlot(tray: Tray?, active: Boolean, modifier: Modifier) {
    val loaded = tray?.loaded == true
    val color = Format.color(tray?.colorHex)?.let { Color(it) }
    Column(modifier, horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Box(
            Modifier
                .size(34.dp)
                .clip(CircleShape)
                .background(if (loaded && color != null) color else MaterialTheme.colorScheme.surfaceVariant)
                .border(if (active) 3.dp else 1.dp, if (active) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.outline, CircleShape)
        )
        Text(if (loaded) tray?.material ?: "Loaded" else "Empty", style = MaterialTheme.typography.labelLarge, color = if (loaded) MaterialTheme.colorScheme.onSurface else MaterialTheme.colorScheme.onSurfaceVariant)
        if (loaded) tray?.remainingPercent?.let { Text("$it%", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant) }
    }
}

@Composable
private fun ConditionsCard(app: PrintDeckApp, s: StatusSnapshot, f: Boolean, showFans: Boolean, onOpenControls: () -> Unit) {
    val printer = app.printer
    var ask by remember { mutableStateOf<HeatRequest?>(null) }
    var menu by remember { mutableStateOf<String?>(null) }
    Section("Conditions") {
        Box {
            ReadingRow(
                "Nozzle", Format.tempWithTarget(s.nozzleTemp, s.nozzleTarget, f), icon = Icons.Outlined.LocalFireDepartment,
                detail = if ((s.nozzleTarget ?: 0f) > 0f) null else "Heater off",
                onClick = { menu = "nozzle" },
            )
            HeaterMenu(menu == "nozzle", nozzle = true, f = f, onDismiss = { menu = null }, onOpenControls = onOpenControls) { c ->
                heatOrAsk(app, nozzle = true, celsius = c, jobActive = s.jobActive) { ask = it }
            }
        }
        Box {
            ReadingRow(
                "Bed", Format.tempWithTarget(s.bedTemp, s.bedTarget, f), icon = Icons.Outlined.Layers,
                detail = if ((s.bedTarget ?: 0f) > 0f) null else "Heater off",
                onClick = { menu = "bed" },
            )
            HeaterMenu(menu == "bed", nozzle = false, f = f, onDismiss = { menu = null }, onOpenControls = onOpenControls) { c ->
                heatOrAsk(app, nozzle = false, celsius = c, jobActive = s.jobActive) { ask = it }
            }
        }
        s.chamberTemp?.let { ReadingRow("Chamber", Format.temp(it, f), icon = Icons.Outlined.Thermostat) }
        if (showFans) {
            ReadingRow("Part fan", Format.percent(s.partFanPercent), icon = Icons.Outlined.Air, onClick = onOpenControls)
            ReadingRow("Aux fan", Format.percent(s.auxFanPercent), icon = Icons.Outlined.Air, onClick = onOpenControls)
            ReadingRow("Chamber fan", Format.percent(s.chamberFanPercent), icon = Icons.Outlined.Air, onClick = onOpenControls)
        }
        Box {
            ReadingRow(
                "Speed", s.speed?.let { Format.speed(it) } ?: "–", icon = Icons.Outlined.Speed,
                detail = s.speedPercent?.let { "$it%" },
                onClick = { menu = "speed" },
            )
            DropdownMenu(expanded = menu == "speed", onDismissRequest = { menu = null }) {
                PrintSpeed.entries.forEach { sp ->
                    DropdownMenuItem(text = { Text(Format.speed(sp)) }, onClick = {
                        menu = null
                        printer.perform("Speed", success = "Speed set to ${Format.speed(sp)}") { it.setSpeed(sp) }
                    })
                }
            }
        }
        ReadingRow("Light", "", icon = Icons.Outlined.Lightbulb, divider = false, trailing = {
            Switch(
                checked = s.chamberLight == true,
                onCheckedChange = { on -> printer.perform(if (on) "Light on" else "Light off") { it.setLight(on) } },
                modifier = Modifier.testTag("light.switch"),
            )
        })
    }
    ask?.let { r ->
        ConfirmDialog(
            title = "Heat the ${r.title.lowercase()} to ${Format.temp(r.celsius.toFloat(), f)}?",
            message = "That's above the ${Format.temp(r.warnAbove.toFloat(), f)} you set as the warning point. Stay nearby: parts near the ${r.title.lowercase()} get very hot, and most filaments burn well below this.",
            confirm = "Heat to ${Format.temp(r.celsius.toFloat(), f)}",
            onConfirm = { r.send() },
            onDismiss = { ask = null },
        )
    }
}

@Composable
private fun HeaterMenu(
    open: Boolean,
    nozzle: Boolean,
    f: Boolean,
    onDismiss: () -> Unit,
    onOpenControls: () -> Unit,
    onPick: (Int) -> Unit,
) {
    DropdownMenu(expanded = open, onDismissRequest = onDismiss) {
        PreheatPreset.all.forEach { p ->
            val c = if (nozzle) p.nozzle else p.bed
            DropdownMenuItem(text = { Text("${p.name}: ${Format.temp(c.toFloat(), f)}") }, onClick = { onDismiss(); onPick(c) })
        }
        DropdownMenuItem(text = { Text("Turn off") }, onClick = { onDismiss(); onPick(0) })
        HorizontalDivider()
        DropdownMenuItem(text = { Text("More in Controls") }, onClick = { onDismiss(); onOpenControls() })
    }
}

@Composable
private fun PrinterCard(app: PrintDeckApp, s: StatusSnapshot) {
    Section("Printer") {
        ReadingRow("Nozzle size", s.nozzleDiameter?.let { "$it mm" } ?: "–", icon = Icons.Outlined.Circle)
        ReadingRow("SD card", when (s.sdCard) { true -> "Inserted"; false -> "None"; null -> "–" }, icon = Icons.Outlined.SdCard)
        ReadingRow("Wi-Fi", Format.wifi(s.wifiSignal) ?: "–", icon = Icons.Outlined.Wifi)
        ReadingRow("Timelapse", "", icon = Icons.Outlined.Videocam, divider = false, trailing = {
            Switch(
                checked = s.timelapse == true,
                onCheckedChange = { on -> app.printer.perform(if (on) "Timelapse on" else "Timelapse off") { it.setCameraTimelapse(on) } },
            )
        })
    }
}

/** The printer is installing firmware: what that means, as on the iPad. */
@Composable
private fun FirmwareUpdateNote(progress: Int?) {
    Row(Modifier.fillMaxWidth().padding(horizontal = 4.dp).testTag("dashboard.firmwareUpdate"), verticalAlignment = Alignment.Top) {
        Icon(Icons.Outlined.Sync, null, tint = com.printdeck.android.ui.theme.LocalStatusColors.current.orange, modifier = Modifier.padding(top = 2.dp))
        Spacer(Modifier.width(10.dp))
        Column {
            Text(progress?.let { "The printer is updating its firmware, $it% done" } ?: "The printer is updating its firmware", style = MaterialTheme.typography.titleMedium)
            Text("Leave it switched on. It won't take prints until it's done, and it restarts at the end, so the app reconnects by itself.",
                style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}
