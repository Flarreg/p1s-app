package com.printdeck.android.ui.device

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Build
import androidx.compose.material.icons.outlined.Memory
import androidx.compose.material.icons.outlined.Movie
import androidx.compose.material.icons.outlined.Tune
import androidx.compose.material.icons.outlined.WifiOff
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Switch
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
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.printdeck.android.PrintDeckApp
import com.printdeck.android.model.Format
import com.printdeck.android.ui.ConfirmDialog
import com.printdeck.android.ui.ReadingRow
import com.printdeck.android.ui.Section
import com.printdeck.android.ui.alerts.AlertCards
import com.printdeck.android.ui.settings.Scaffoldish
import uniffi.p1s_ffi.ConnectionState
import uniffi.p1s_ffi.DetectionSensitivity
import uniffi.p1s_ffi.NozzleMaterial
import uniffi.p1s_ffi.StatusSnapshot
import uniffi.p1s_ffi.Tray

/**
 * The printer itself, as on the iPad's Device page: filament and AMS, print
 * behaviour, the printer's own checks, nozzle, calibration, then timelapses,
 * maintenance and firmware.
 */
@Composable
fun DeviceScreen(app: PrintDeckApp, onBack: () -> Unit, onOpenControls: () -> Unit, startAt: String = "") {
    var page by rememberSaveable { mutableStateOf(startAt) }
    BackHandler(enabled = page.isNotEmpty()) { page = if (page.startsWith("player:")) "timelapses" else "" }
    when {
        page == "timelapses" -> TimelapseListScreen(app, onBack = { page = "" }, open = { page = "player:$it" })
        page.startsWith("player:") -> TimelapsePlayerScreen(app, page.removePrefix("player:")) { page = "timelapses" }
        page == "maintenance" -> MaintenanceScreen(app) { page = "" }
        page == "firmware" -> FirmwareScreen(app) { page = "" }
        else -> DeviceMain(app, onBack, onOpenControls) { page = it }
    }
}

@Composable
private fun DeviceMain(app: PrintDeckApp, onBack: () -> Unit, onOpenControls: () -> Unit, open: (String) -> Unit) {
    val printer = app.printer
    val s by printer.status.collectAsStateWithLifecycle()
    val conn by printer.connection.collectAsStateWithLifecycle()
    val offline = conn !is ConnectionState.Connected
    var editing by remember { mutableStateOf<Tray?>(null) }
    val maintenance by app.maintenance.items.collectAsStateWithLifecycle()
    Scaffoldish("Device", onBack) {
        Column(Modifier.testTag("device.screen"), verticalArrangement = Arrangement.spacedBy(20.dp)) {
            if (offline) {
                Row(Modifier.padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically) {
                    Icon(Icons.Outlined.WifiOff, null, tint = MaterialTheme.colorScheme.onSurfaceVariant)
                    Spacer(Modifier.width(10.dp))
                    Text("Not connected to the printer. Its settings show again once it reports. Maintenance still works.",
                        color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
            AttentionSection(app, onOpenControls)
            AmsSections(app, s, enabled = !offline) { editing = it }
            PrintOptionsSection(app, enabled = !offline)
            PrinterChecksSection(app, s, enabled = !offline)
            NozzleSection(app, s, enabled = !offline)
            CalibrationSection(app, s, enabled = !offline)
            Section("More") {
                ReadingRow("Timelapses", "", icon = Icons.Outlined.Movie, onClick = if (offline) null else ({ open("timelapses") }))
                val due = maintenance.count { app.maintenance.hoursLeft(it) <= 0 }
                ReadingRow("Maintenance", "", icon = Icons.Outlined.Build, onClick = { open("maintenance") },
                    trailing = { if (due > 0) Text("$due due", color = com.printdeck.android.ui.theme.LocalStatusColors.current.orange) })
                ReadingRow("Firmware", "", icon = Icons.Outlined.Memory, divider = false, onClick = if (offline) null else ({ open("firmware") }))
            }
        }
    }
    editing?.let { t ->
        FilamentEditor(app, t, active = s?.activeTray == t.index) { editing = null }
    }
}

// MARK: Needs attention

@Composable
private fun AttentionSection(app: PrintDeckApp, onOpenControls: () -> Unit) {
    val alerts by app.alerts.current.collectAsStateWithLifecycle()
    if (alerts.isEmpty()) return
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Text("Needs attention", style = MaterialTheme.typography.titleSmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.padding(start = 16.dp))
        AlertCards(app, onOpenControls, here = uniffi.p1s_ffi.AlertPlace.DEVICE)
        val footer = when {
            alerts.any { it.level == uniffi.p1s_ffi.AlertLevel.CRITICAL } -> com.printdeck.android.model.AlertCenter.GATE_RULE
            alerts.any { it.level == uniffi.p1s_ffi.AlertLevel.SERIOUS } -> "Starting a print asks you once first."
            else -> "Nothing stops a print. These are coming up."
        }
        Text(footer, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(horizontal = 16.dp))
    }
}

// MARK: AMS

@Composable
private fun AmsSections(app: PrintDeckApp, s: StatusSnapshot?, enabled: Boolean, edit: (Tray) -> Unit) {
    val printer = app.printer
    val f by app.prefs.fahrenheit.collectAsStateWithLifecycle()
    val busy = s?.jobActive == true
    s?.ams?.forEach { unit ->
        val trailing: @Composable () -> Unit = {
            val parts = buildList {
                unit.humidityLevel?.let { h -> add("Humidity: ${Format.humidity(h.toInt())}${if (h.toInt() <= 2) ". Dry the desiccant." else ""}") }
                unit.temperature?.let { add(Format.temp(it, f)) }
            }
            if (parts.isNotEmpty()) Text(parts.joinToString(" · "), style = MaterialTheme.typography.bodySmall,
                color = if ((unit.humidityLevel?.toInt() ?: 5) <= 2) com.printdeck.android.ui.theme.LocalStatusColors.current.orange else MaterialTheme.colorScheme.onSurfaceVariant)
        }
        Section("AMS ${unit.index.toInt() + 1}", trailing = trailing) {
            // The four slots side by side, as they sit in the AMS.
            Row(Modifier.fillMaxWidth().padding(10.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                unit.trays.forEach { t ->
                    Box(Modifier.weight(1f)) { Slot(app, t, inUse = s?.activeTray == t.index, busy = busy || !enabled, f = f, edit = edit) }
                }
            }
            com.printdeck.android.ui.CommandStatus(app, "ams.load")
            HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
            AmsOptions(app, unit.index, s, enabled)
        }
    }
    s?.externalSpool?.let { ext ->
        Section("External spool") {
            TrayRow(app, ext, inUse = s?.activeTray == ext.index, busy = busy || !enabled, f = f, edit = edit)
        }
    }
    if (s != null && s.activeTray != null && !busy) {
        Section(null, footer = "Heats the nozzle, cuts the filament and pulls it back into the AMS.") {
            TextButton(onClick = { printer.perform("Unload", success = "Unloading") { it.unloadFilament() } }, enabled = enabled,
                modifier = Modifier.padding(horizontal = 8.dp).testTag("device.unload")) { Text("Unload filament") }
        }
    }
}

@Composable
fun FilamentSwatch(hex: String?, size: Int) {
    val c = Format.color(hex)?.let { Color(it) } ?: MaterialTheme.colorScheme.surfaceVariant
    Box(Modifier.size(size.dp).clip(CircleShape).background(c).border(1.dp, MaterialTheme.colorScheme.outline, CircleShape))
}

private fun slotNumber(t: Tray) = t.index.toInt() % 4 + 1

private fun detail(t: Tray, f: Boolean): String {
    if (!t.loaded) return if (t.index.toInt() == 254) "Set what's loaded on the spool holder" else "Slot ${slotNumber(t)}"
    return listOfNotNull(
        t.material,
        if (t.nozzleTempMin != null && t.nozzleTempMax != null) "${Format.temp(t.nozzleTempMin!!.toFloat(), f)}–${Format.temp(t.nozzleTempMax!!.toFloat(), f)}" else null,
        t.remainingPercent?.let { "$it% left" },
    ).joinToString(" · ")
}

private fun load(app: PrintDeckApp, t: Tray) {
    val temp = t.nozzleTempMax ?: 220u.toUShort()
    app.printer.perform("Load slot ${slotNumber(t)}", key = "ams.load") { it.changeFilament(t.index, temp) }
}

/** One AMS slot: the spool's colour, what the printer says is in it, and whether it's feeding now. Tap for Load and Set filament. */
@Composable
private fun Slot(app: PrintDeckApp, t: Tray, inUse: Boolean, busy: Boolean, f: Boolean, edit: (Tray) -> Unit) {
    var menu by remember { mutableStateOf(false) }
    val accent = MaterialTheme.colorScheme.primary
    Box {
        Column(
            Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp))
                .background(MaterialTheme.colorScheme.onSurface.copy(alpha = 0.06f))
                .then(if (inUse) Modifier.border(2.dp, accent, RoundedCornerShape(12.dp)) else Modifier)
                .clickable { menu = true }.padding(vertical = 10.dp, horizontal = 4.dp).testTag("device.slot.${t.index}"),
            horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            Text("Slot ${slotNumber(t)}", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
            FilamentSwatch(if (t.loaded) t.colorHex else null, 36)
            Text(if (t.loaded) (t.material ?: "Filament") else "Empty", style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.SemiBold,
                color = if (t.loaded) MaterialTheme.colorScheme.onSurface else MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1)
            Text(if (t.loaded) (t.name ?: " ") else " ", style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
                maxLines = 1, overflow = TextOverflow.Ellipsis)
            // Only what the printer reports: nothing is guessed for other spools.
            Text(t.remainingPercent?.let { "$it% left" } ?: " ", style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            Text(if (inUse) "In use" else " ", style = MaterialTheme.typography.labelSmall, fontWeight = FontWeight.SemiBold, color = accent)
        }
        DropdownMenu(menu, { menu = false }) {
            if (t.loaded && !inUse) DropdownMenuItem({ Text("Load into the nozzle") }, enabled = !busy, onClick = { menu = false; load(app, t) })
            DropdownMenuItem({ Text("Set filament…") }, onClick = { menu = false; edit(t) })
        }
    }
}

@Composable
private fun TrayRow(app: PrintDeckApp, t: Tray, inUse: Boolean, busy: Boolean, f: Boolean, edit: (Tray) -> Unit) {
    Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
        FilamentSwatch(if (t.loaded) t.colorHex else null, 28)
        Spacer(Modifier.width(12.dp))
        Column(Modifier.weight(1f)) {
            Text(if (t.loaded) (t.name ?: t.material ?: "Filament") else "Empty",
                color = if (t.loaded) MaterialTheme.colorScheme.onSurface else MaterialTheme.colorScheme.onSurfaceVariant)
            Text(detail(t, f), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        if (inUse) Text("In use", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.primary)
        else if (t.loaded && !busy) OutlinedButton(onClick = { load(app, t) }) { Text("Load") }
        IconButton(onClick = { edit(t) }) { Icon(Icons.Outlined.Tune, "Edit filament") }
    }
}

@Composable
private fun AmsOptions(app: PrintDeckApp, unit: UInt, s: StatusSnapshot?, enabled: Boolean) {
    var open by remember { mutableStateOf(false) }
    Column {
        Row(Modifier.fillMaxWidth().clickable { open = !open }.padding(horizontal = 16.dp, vertical = 14.dp)) {
            Text("AMS options", modifier = Modifier.weight(1f))
            Text(if (open) "Hide" else "Show", color = MaterialTheme.colorScheme.primary)
        }
        if (open) {
            fun send(insert: Boolean? = null, power: Boolean? = null, remain: Boolean? = null) {
                val i = insert ?: s?.amsReadOnInsert ?: true
                val p = power ?: s?.amsReadAtPowerOn ?: false
                val r = remain ?: s?.amsEstimateRemaining ?: true
                app.printer.perform("AMS options") { it.setAmsOptions(unit, i, p, r) }
            }
            ToggleRow("Read new spools when inserted", s?.amsReadOnInsert, enabled) { send(insert = it) }
            ToggleRow("Read all spools at power on", s?.amsReadAtPowerOn, enabled) { send(power = it) }
            ToggleRow("Estimate what's left on Bambu spools", s?.amsEstimateRemaining, enabled) { send(remain = it) }
        }
    }
}

/** A switch that shows what the printer last reported, and "Not reported yet" until it has. */
@Composable
private fun ToggleRow(title: String, value: Boolean?, enabled: Boolean, detail: String? = null, tag: String? = null, set: (Boolean) -> Unit) {
    // The whole row toggles, as Android settings rows do.
    Row(Modifier.fillMaxWidth()
        .toggleable(value ?: false, enabled = enabled && value != null, role = androidx.compose.ui.semantics.Role.Switch, onValueChange = set)
        .padding(horizontal = 16.dp, vertical = 8.dp).then(if (tag != null) Modifier.testTag(tag) else Modifier),
        verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f)) {
            Text(title)
            val sub = detail ?: if (value == null) "Not reported yet" else null
            sub?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant) }
        }
        Switch(value ?: false, null, enabled = enabled && value != null)
    }
}

// MARK: Print options

@Composable
private fun PrintOptionsSection(app: PrintDeckApp, enabled: Boolean) {
    val prefs = app.prefs
    val changes by prefs.changes.collectAsStateWithLifecycle()
    val recovery = remember(changes) { prefs.bool("pref.device.autoRecovery", true) }
    val refill = remember(changes) { prefs.bool("pref.device.autoRefill", false) }
    Section("Print options", footer = "The P1S doesn't report these back, so the switches show what this phone last sent.") {
        ToggleRow("Recover from step loss", recovery, enabled) { v ->
            prefs.set("pref.device.autoRecovery", v)
            app.printer.perform("Print options") { it.setPrintOptions(v, null) }
        }
        ToggleRow("Switch to a matching spool when one runs out", refill, enabled) { v ->
            prefs.set("pref.device.autoRefill", v)
            app.printer.perform("Print options") { it.setPrintOptions(null, v) }
        }
    }
}

// MARK: The printer's own checks and camera

@Composable
private fun PrinterChecksSection(app: PrintDeckApp, s: StatusSnapshot?, enabled: Boolean) {
    val printer = app.printer
    fun spaghetti(on: Boolean, pause: Boolean? = null, sens: DetectionSensitivity? = null) =
        printer.perform(if (on) "Spaghetti check on" else "Spaghetti check off", key = "xcam") { it.setSpaghettiDetection(on, pause, sens) }
    Section("Printer checks and camera", footer = "These run on the printer. Higher sensitivity catches problems sooner but pauses more often by mistake.") {
        ToggleRow("Spaghetti check", s?.spaghettiDetection, enabled, tag = "device.spaghetti") { spaghetti(it) }
        if (s?.spaghettiDetection == true) {
            ToggleRow("Pause the print when it triggers", s?.spaghettiPausesPrint ?: true, enabled) { spaghetti(true, pause = it) }
            // The label above the choices: beside them on a phone it was
            // squeezed to one letter a line.
            Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp)) {
                Text("Sensitivity", Modifier.padding(bottom = 8.dp))
                val cur = s?.spaghettiSensitivity ?: DetectionSensitivity.MEDIUM
                SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth()) {
                    DetectionSensitivity.entries.forEachIndexed { i, d ->
                        SegmentedButton(cur == d, { spaghetti(true, sens = d) }, SegmentedButtonDefaults.itemShape(i, 3), enabled = enabled) {
                            Text(d.name.lowercase().replaceFirstChar { it.uppercase() })
                        }
                    }
                }
            }
        }
        com.printdeck.android.ui.CommandStatus(app, "xcam")
        ToggleRow("Record timelapses", s?.timelapse, enabled) { on ->
            printer.perform(if (on) "Timelapse on" else "Timelapse off", key = "camera") { it.setCameraTimelapse(on) }
        }
        ToggleRow("Camera recording", s?.cameraRecording, enabled) { on ->
            printer.perform(if (on) "Camera recording on" else "Camera recording off", key = "camera") { it.setCameraRecording(on) }
        }
        com.printdeck.android.ui.CommandStatus(app, "camera", modifier = Modifier.padding(bottom = 8.dp))
    }
}

// MARK: Nozzle

private val SIZES = listOf(0.2f, 0.4f, 0.6f, 0.8f)

/** The nozzle the printer thinks is fitted. Telling it the wrong one makes it refuse or spoil prints, so a change asks first. */
@Composable
private fun NozzleSection(app: PrintDeckApp, s: StatusSnapshot?, enabled: Boolean) {
    val reportedD = s?.nozzleDiameter?.toFloatOrNull()
    val reportedM = when (s?.nozzleType) { "hardened_steel" -> NozzleMaterial.HARDENED_STEEL; "stainless_steel" -> NozzleMaterial.STAINLESS_STEEL; else -> null }
    var d by remember { mutableStateOf(0.4f) }
    var m by remember { mutableStateOf(NozzleMaterial.STAINLESS_STEEL) }
    var confirm by remember { mutableStateOf(false) }
    LaunchedEffect(reportedD, reportedM) {
        reportedD?.let { r -> d = SIZES.minBy { kotlin.math.abs(it - r) } }
        reportedM?.let { m = it }
    }
    fun name(x: NozzleMaterial) = if (x == NozzleMaterial.HARDENED_STEEL) "hardened steel" else "stainless steel"
    val busy = s?.jobActive == true
    val changed = reportedD == null || reportedM == null || kotlin.math.abs(reportedD - d) > 0.01f || reportedM != m
    Section("Nozzle", footer = if (busy) "Can't change this while a print is loaded." else
        "Set this after you swap the nozzle. Hardened steel is for abrasive filaments like carbon fiber and glow-in-the-dark.") {
        ReadingRow("Fitted now", reportedD?.let { "%.1f mm, %s".format(it, reportedM?.let(::name) ?: "unknown material") } ?: "Not reported")
        Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
            Text("Size", Modifier.weight(1f))
            SingleChoiceSegmentedButtonRow {
                SIZES.forEachIndexed { i, v -> SegmentedButton(d == v, { d = v }, SegmentedButtonDefaults.itemShape(i, SIZES.size)) { Text("%.1f".format(v)) } }
            }
        }
        Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
            Text("Material", Modifier.weight(1f))
            SingleChoiceSegmentedButtonRow {
                listOf(NozzleMaterial.STAINLESS_STEEL to "Stainless", NozzleMaterial.HARDENED_STEEL to "Hardened").forEachIndexed { i, (v, t) ->
                    SegmentedButton(m == v, { m = v }, SegmentedButtonDefaults.itemShape(i, 2)) { Text(t) }
                }
            }
        }
        TextButton(onClick = { confirm = true }, enabled = enabled && !busy && changed && !com.printdeck.android.ui.sending(app, "nozzle.set"),
            modifier = Modifier.padding(horizontal = 8.dp).testTag("device.nozzle.set")) { Text("Tell the printer") }
        com.printdeck.android.ui.CommandStatus(app, "nozzle.set", modifier = Modifier.padding(bottom = 8.dp))
    }
    if (confirm) ConfirmDialog(
        "Tell the printer a %.1f mm %s nozzle is fitted?".format(d, name(m)),
        "Only do this if that's the nozzle on the printer. Files sliced for another size won't print right, and the printer may refuse them.",
        "Set %.1f mm nozzle".format(d), destructive = false,
        onConfirm = { val dd = d; val mm = m; app.printer.perform("Nozzle setting", key = "nozzle.set") { it.setNozzle(dd, mm) } },
        onDismiss = { confirm = false },
    )
}

// MARK: Calibration

@Composable
private fun CalibrationSection(app: PrintDeckApp, s: StatusSnapshot?, enabled: Boolean) {
    var bed by rememberSaveable { mutableStateOf(true) }
    var vib by rememberSaveable { mutableStateOf(true) }
    var motor by rememberSaveable { mutableStateOf(false) }
    var confirm by remember { mutableStateOf(false) }
    val busy = s?.jobActive == true
    val minutes = (if (bed) 6 else 0) + (if (vib) 5 else 0) + (if (motor) 4 else 0)
    Section("Calibration", footer = if (busy) "Off while a print is loaded." else "Roughly $minutes minutes. Clear the plate first; the printer moves on its own.") {
        ToggleRow("Bed leveling", bed, true, "Probes the plate at many points so the first layer is the same thickness everywhere. Run it after moving the printer or changing the plate.") { bed = it }
        ToggleRow("Vibration compensation", vib, true, "Shakes each axis to measure its resonance, so fast moves don't leave ripples on walls. Run it after moving the printer to a new surface.") { vib = it }
        ToggleRow("Motor noise cancellation", motor, true, "Tunes the motor drivers to run more quietly. Only needed once, or if the printer gets louder.") { motor = it }
        FilledTonalButton(onClick = { confirm = true }, enabled = enabled && !busy && (bed || vib || motor) && !com.printdeck.android.ui.sending(app, "calibrate"),
            modifier = Modifier.padding(16.dp).testTag("device.calibrate")) { Text("Calibrate") }
        com.printdeck.android.ui.CommandStatus(app, "calibrate", modifier = Modifier.padding(bottom = 8.dp))
    }
    if (confirm) ConfirmDialog("Start calibration?", "The printer homes and moves on its own. Keep hands out of it.", "Calibrate", destructive = false,
        onConfirm = { val b = bed; val v = vib; val mo = motor; app.printer.perform("Calibration", key = "calibrate") { it.calibrate(b, v, mo) } },
        onDismiss = { confirm = false })
}

/** A line of help under a group, used by the sub-pages. */
@Composable
internal fun Hint(text: String) =
    Text(text, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(horizontal = 16.dp))
