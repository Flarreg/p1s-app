package com.printdeck.android.ui.controls

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.focusable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.automirrored.outlined.ArrowForward
import androidx.compose.material.icons.outlined.ArrowDownward
import androidx.compose.material.icons.outlined.ArrowUpward
import androidx.compose.material.icons.outlined.CheckCircle
import androidx.compose.material.icons.outlined.Home
import androidx.compose.material.icons.outlined.KeyboardArrowDown
import androidx.compose.material.icons.outlined.KeyboardArrowUp
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.printdeck.android.PrintDeckApp
import com.printdeck.android.model.Format
import com.printdeck.android.model.SettingKey
import com.printdeck.android.ui.CommandStatus
import com.printdeck.android.ui.ConfirmDialog
import com.printdeck.android.ui.Section
import com.printdeck.android.ui.sending
import com.printdeck.android.ui.settings.Scaffoldish
import com.printdeck.android.ui.theme.LocalStatusColors
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import org.json.JSONArray
import org.json.JSONObject
import uniffi.p1s_ffi.CommandResult
import uniffi.p1s_ffi.ConnectionState
import uniffi.p1s_ffi.StatusSnapshot

private val STEPS = listOf(0.1f, 1f, 10f, 50f)
private fun stepLabel(v: Float) = if (v < 1f) "0.1 mm" else "${v.toInt()} mm"

private fun feedFor(app: PrintDeckApp, zOnly: Boolean): UInt {
    val mmPerSecond = app.settings.double(if (zOnly) SettingKey.jogSpeedZ else SettingKey.jogSpeedXY)
    return (mmPerSecond * 60).coerceIn(60.0, 12_000.0).toUInt()
}

/** One jog at the speeds set in Settings › Controls; the app counts it towards its position estimate. */
internal fun jog(app: PrintDeckApp, x: Float, y: Float, z: Float) {
    val size = "%.1f".format(kotlin.math.abs(x + y + z)).removeSuffix(".0")
    val feed = feedFor(app, x == 0f && y == 0f)
    app.printer.perform("Move $size mm", key = "move", then = { app.printer.noteMove(dx = x.toDouble(), dy = y.toDouble(), dz = z.toDouble()) }) {
        it.jogAt(x, y, z, feed)
    }
}

private fun home(app: PrintDeckApp) = app.printer.home()

/** Asks first when Settings › Controls says to. */
@Composable
private fun HomeButton(app: PrintDeckApp, enabled: Boolean, label: String = "Home all axes") {
    var ask by remember { mutableStateOf(false) }
    FilledTonalButton(onClick = { if (app.settings.bool(SettingKey.confirmHome)) ask = true else home(app) },
        enabled = enabled && !sending(app, "home"), modifier = Modifier.testTag("controls.home")) {
        Icon(Icons.Outlined.Home, null); Spacer(Modifier.width(8.dp)); Text(label)
    }
    if (ask) ConfirmDialog("Home all axes?", "The toolhead goes to the back corner and the bed rises to touch the nozzle. Clear anything off the plate first.",
        "Home", destructive = false, onConfirm = { home(app) }, onDismiss = { ask = false })
}

@Composable
internal fun MotionPanel(app: PrintDeckApp, s: StatusSnapshot, openPad: () -> Unit) {
    val homed by app.printer.homed.collectAsStateWithLifecycle()
    var step by rememberSaveable { mutableStateOf(app.settings.string(SettingKey.jogStep).toFloatOrNull() ?: 10f) }
    val locked = s.jobActive
    val can = !locked && homed && !sending(app, "move")
    Section("Motion") {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            HomeButton(app, enabled = !locked)
            CommandStatus(app, "home", idle = if (locked) "Moves are off while a print is loaded." else if (homed) null else "Home first, so the printer knows where the toolhead is.",
                modifier = Modifier.padding(start = 0.dp))
            SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth()) {
                STEPS.forEachIndexed { i, v ->
                    SegmentedButton(step == v, { step = v }, SegmentedButtonDefaults.itemShape(i, STEPS.size), label = { Text(stepLabel(v)) })
                }
            }
            val zStep = minOf(step, 10f)
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(24.dp, Alignment.CenterHorizontally), verticalAlignment = Alignment.CenterVertically) {
                Column(horizontalAlignment = Alignment.CenterHorizontally) {
                    SmallJog(Icons.Outlined.ArrowUpward, "Back, Y+ ${stepLabel(step)}", can) { jog(app, 0f, step, 0f) }
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        SmallJog(Icons.AutoMirrored.Outlined.ArrowBack, "Left, X− ${stepLabel(step)}", can) { jog(app, -step, 0f, 0f) }
                        Text("XY", style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.width(48.dp).padding(start = 14.dp))
                        SmallJog(Icons.AutoMirrored.Outlined.ArrowForward, "Right, X+ ${stepLabel(step)}", can) { jog(app, step, 0f, 0f) }
                    }
                    SmallJog(Icons.Outlined.ArrowDownward, "Front, Y− ${stepLabel(step)}", can) { jog(app, 0f, -step, 0f) }
                }
                Column(horizontalAlignment = Alignment.CenterHorizontally) {
                    SmallJog(Icons.Outlined.ArrowUpward, "Bed up, Z− ${stepLabel(zStep)}", can) { jog(app, 0f, 0f, -zStep) }
                    Text("Z", style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(vertical = 14.dp))
                    SmallJog(Icons.Outlined.ArrowDownward, "Bed down, Z+ ${stepLabel(zStep)}", can) { jog(app, 0f, 0f, zStep) }
                }
            }
            CommandStatus(app, "move", modifier = Modifier.padding(start = 0.dp))
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(if (step > 10f) "Z still moves 10 mm per tap at this step, so the bed can't hit the nozzle hard. Z+ lowers the bed."
                    else "Y+ moves the toolhead to the back. Z+ lowers the bed.",
                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.weight(1f))
                Spacer(Modifier.width(10.dp))
                OutlinedButton(onClick = openPad, modifier = Modifier.testTag("controls.jogpad")) { Text("Jog pad") }
            }
        }
    }
}

@Composable
private fun SmallJog(icon: ImageVector, label: String, enabled: Boolean, onClick: () -> Unit) {
    androidx.compose.material3.FilledTonalIconButton(onClick = onClick, enabled = enabled, modifier = Modifier.size(52.dp)) { Icon(icon, label) }
}

// MARK: Extruder

@Composable
internal fun ExtruderPanel(app: PrintDeckApp, s: StatusSnapshot, f: Boolean, openHelpers: () -> Unit) {
    val min = 170f
    val hot = (s.nozzleTemp ?: 0f) >= min
    val length = app.settings.double(SettingKey.extrudeLength).toFloat()
    val shown = length.toInt()
    fun extrude(mm: Float) = app.printer.perform(if (mm > 0) "Feed $shown mm" else "Retract $shown mm", key = "extrude") { it.extrude(mm) }
    val busy = s.jobActive
    val ok = !busy && hot && !sending(app, "extrude")
    Section("Extruder") {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                OutlinedButton(onClick = { extrude(-length) }, enabled = ok) { Icon(Icons.Outlined.ArrowUpward, null); Spacer(Modifier.width(6.dp)); Text("Retract $shown mm") }
                OutlinedButton(onClick = { extrude(length) }, enabled = ok) { Icon(Icons.Outlined.ArrowDownward, null); Spacer(Modifier.width(6.dp)); Text("Feed $shown mm") }
            }
            OutlinedButton(onClick = openHelpers, enabled = !busy, modifier = Modifier.testTag("controls.helpers")) { Text("Purge and cold pull…") }
        }
        CommandStatus(app, "extrude", idle = when {
            busy -> "Off while a print is loaded."
            hot -> null
            else -> "Heat the nozzle to at least ${Format.temp(min, f)} first. It reads ${Format.temp(s.nozzleTemp, f)}."
        }, modifier = Modifier.padding(bottom = 10.dp))
    }
}

// MARK: G-code and macros

/** A named piece of G-code. */
data class Macro(val id: String = java.util.UUID.randomUUID().toString(), val name: String, val gcode: String)

object MacroStore {
    private const val KEY = "macros.v1"
    fun load(app: PrintDeckApp): List<Macro> {
        val raw = app.prefs.string(KEY, "")
        if (raw.isEmpty()) return emptyList()
        return runCatching {
            val a = JSONArray(raw)
            (0 until a.length()).map { a.getJSONObject(it).let { o -> Macro(o.getString("id"), o.getString("name"), o.getString("gcode")) } }
        }.getOrDefault(emptyList())
    }
    fun save(app: PrintDeckApp, list: List<Macro>) {
        val a = JSONArray()
        list.forEach { a.put(JSONObject().put("id", it.id).put("name", it.name).put("gcode", it.gcode)) }
        app.prefs.set(KEY, a.toString())
    }
}

@OptIn(ExperimentalLayoutApi::class, ExperimentalFoundationApi::class)
@Composable
internal fun GcodePanel(app: PrintDeckApp, s: StatusSnapshot) {
    var gcode by rememberSaveable { mutableStateOf("") }
    var expanded by rememberSaveable { mutableStateOf(false) }
    var macros by remember { mutableStateOf(MacroStore.load(app)) }
    var running by remember { mutableStateOf<Macro?>(null) }
    var naming by remember { mutableStateOf(false) }
    var menuFor by remember { mutableStateOf<String?>(null) }
    val consoleOn = app.settings.bool(SettingKey.gcodeConsole)
    val busy = s.jobActive
    val empty = gcode.isBlank()
    val inFlight = sending(app, "gcode")
    Section("G-code and macros") {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            if (macros.isEmpty()) {
                Text("Save G-code you use often as a macro and it shows up here as a button.", style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant)
            } else {
                FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    macros.forEach { m ->
                        Box {
                            // Long-press for the macro's menu, as the iPad's context menu.
                            Box(Modifier.clip(RoundedCornerShape(50)).background(MaterialTheme.colorScheme.secondaryContainer)
                                .combinedClickable(enabled = !inFlight, onClick = { running = m }, onLongClick = { menuFor = m.id })
                                .padding(horizontal = 16.dp, vertical = 10.dp).widthIn(min = 80.dp).testTag("macro.${m.name}")) {
                                Text(m.name, maxLines = 1, color = MaterialTheme.colorScheme.onSecondaryContainer)
                            }
                            DropdownMenu(menuFor == m.id, { menuFor = null }) {
                                DropdownMenuItem({ Text("Copy to the console") }, onClick = { menuFor = null; gcode = m.gcode; expanded = true })
                                DropdownMenuItem({ Text("Delete", color = MaterialTheme.colorScheme.error) }, onClick = {
                                    menuFor = null; macros = macros.filter { it.id != m.id }; MacroStore.save(app, macros)
                                })
                            }
                        }
                    }
                }
                Text("Touch and hold a macro to copy or delete it.", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            if (consoleOn) {
                Row(Modifier.fillMaxWidth().clickable { expanded = !expanded }.padding(vertical = 6.dp).testTag("gcode.toggle"), verticalAlignment = Alignment.CenterVertically) {
                    Text("Send G-code", Modifier.weight(1f))
                    Icon(if (expanded) Icons.Outlined.KeyboardArrowUp else Icons.Outlined.KeyboardArrowDown, if (expanded) "Hide" else "Show")
                }
                if (expanded) {
                    Text("Goes straight to the printer with no checks. A wrong command can crash the toolhead or overheat parts.",
                        style = MaterialTheme.typography.bodySmall, color = LocalStatusColors.current.orange)
                    OutlinedTextField(gcode, { gcode = it }, placeholder = { Text("e.g. M500") }, minLines = 1, maxLines = 6,
                        textStyle = MaterialTheme.typography.bodyLarge.copy(fontFamily = FontFamily.Monospace),
                        keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Characters, autoCorrectEnabled = false),
                        modifier = Modifier.fillMaxWidth().testTag("gcode.field"))
                    Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        OutlinedButton(onClick = {
                            val text = gcode
                            app.printer.perform("G-code", key = "gcode") { it.sendGcode(text) }
                            gcode = ""
                        }, enabled = !empty && !inFlight, modifier = Modifier.testTag("gcode.send")) { Text("Send") }
                        TextButton(onClick = { naming = true }, enabled = !empty, modifier = Modifier.testTag("gcode.saveMacro")) { Text("Save as macro…") }
                    }
                }
            } else {
                Text("The console is off in Settings › Controls. Macros still work.", style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
        CommandStatus(app, "gcode", modifier = Modifier.padding(bottom = 10.dp))
    }
    running?.let { m ->
        ConfirmDialog("Run “${m.name}”?",
            (if (busy) "A print is running, and this will run in the middle of it.\n\n" else "") + "Sends this to the printer as it is:\n" + m.gcode,
            "Run macro", onConfirm = { app.printer.perform("Macro ${m.name}", key = "gcode") { it.sendGcode(m.gcode) } }, onDismiss = { running = null })
    }
    if (naming) {
        var name by remember { mutableStateOf("") }
        AlertDialog(
            onDismissRequest = { naming = false },
            title = { Text("Name this macro") },
            text = {
                Column {
                    Text("It shows up as a button above the console.")
                    OutlinedTextField(name, { name = it }, label = { Text("Name") }, singleLine = true, modifier = Modifier.testTag("macro.name"))
                }
            },
            confirmButton = {
                TextButton(onClick = {
                    val n = name.trim()
                    if (n.isNotEmpty()) { macros = macros + Macro(name = n, gcode = gcode); MacroStore.save(app, macros) }
                    naming = false
                }, modifier = Modifier.testTag("macro.save")) { Text("Save") }
            },
            dismissButton = { TextButton(onClick = { naming = false }) { Text("Cancel") } },
        )
    }
}

// MARK: Jog pad

/**
 * Driving the toolhead and bed by hand: a jog pad you can hold, steps from
 * 0.1 to 50 mm, go-to points, and the arrow keys on a keyboard. The P1S
 * doesn't report where the toolhead is, so the position shown is the app's
 * own count, known only after a Go to move, and labelled as an estimate.
 */
@Composable
fun JogPadScreen(app: PrintDeckApp, onDone: () -> Unit) {
    BackHandler(onBack = onDone)
    val printer = app.printer
    val s by printer.status.collectAsStateWithLifecycle()
    val conn by printer.connection.collectAsStateWithLifecycle()
    val homed by printer.homed.collectAsStateWithLifecycle()
    val head by printer.toolhead.collectAsStateWithLifecycle()
    var step by rememberSaveable { mutableStateOf(app.settings.string(SettingKey.jogStep).toFloatOrNull() ?: 10f) }
    val connected = conn is ConnectionState.Connected
    val busy = s?.jobActive == true
    val can = connected && !busy && homed
    val t = remember { uniffi.p1s_ffi.printerTravel() }
    val focus = remember { FocusRequester() }
    LaunchedEffect(Unit) { runCatching { focus.requestFocus() } }
    Dialog(onDismissRequest = onDone, properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)) {
        androidx.compose.material3.Surface(Modifier.fillMaxWidth().height(androidx.compose.ui.platform.LocalConfiguration.current.screenHeightDp.dp),
            color = MaterialTheme.colorScheme.background) {
            Box(Modifier.focusRequester(focus).focusable().onKeyEvent { e ->
                if (e.type != KeyEventType.KeyDown || !can || !app.settings.bool(SettingKey.keyboardJog)) return@onKeyEvent false
                when (e.key) {
                    Key.DirectionUp -> jog(app, 0f, step, 0f)
                    Key.DirectionDown -> jog(app, 0f, -step, 0f)
                    Key.DirectionLeft -> jog(app, -step, 0f, 0f)
                    Key.DirectionRight -> jog(app, step, 0f, 0f)
                    Key.PageUp -> jog(app, 0f, 0f, -minOf(step, 10f))
                    Key.PageDown -> jog(app, 0f, 0f, minOf(step, 10f))
                    else -> return@onKeyEvent false
                }
                true
            }) {
                Scaffoldish("Jog pad", onDone) {
                    Column(Modifier.fillMaxWidth().testTag("jogpad.screen"), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(20.dp)) {
                        HomeButton(app, enabled = connected && !busy, label = "Home axes")
                        when {
                            !connected -> Text("Not connected to the printer.", color = MaterialTheme.colorScheme.onSurfaceVariant)
                            busy -> Text("Moves are off while a print is loaded.", color = MaterialTheme.colorScheme.onSurfaceVariant)
                            !homed -> Text("Home first, so the printer knows where the toolhead is.", color = LocalStatusColors.current.orange)
                        }
                        if (!head.known) Text("Position unknown", style = MaterialTheme.typography.titleLarge, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        else Row(horizontalArrangement = Arrangement.spacedBy(18.dp)) {
                            listOf("X" to head.x, "Y" to head.y, "Z" to head.z).forEach { (a, v) ->
                                Text("$a ${v?.let { "%.1f".format(it) } ?: "–"}", style = MaterialTheme.typography.titleLarge)
                            }
                        }
                        Text(if (!head.known) (if (homed && !busy) "Use a Go to button and it's counted from there." else "It's known once the printer is homed.")
                            else "Estimated from your moves. The printer doesn't report its position.",
                            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        Row(horizontalArrangement = Arrangement.spacedBy(28.dp), verticalAlignment = Alignment.CenterVertically) {
                            Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
                                BigJog(app, Icons.Outlined.KeyboardArrowUp, "Back, Y plus", can, "jog.yplus") { jog(app, 0f, step, 0f) }
                                Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                                    BigJog(app, Icons.AutoMirrored.Outlined.ArrowBack, "Left, X minus", can, "jog.xminus") { jog(app, -step, 0f, 0f) }
                                    Text("XY", style = MaterialTheme.typography.titleMedium, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.width(64.dp).padding(start = 20.dp))
                                    BigJog(app, Icons.AutoMirrored.Outlined.ArrowForward, "Right, X plus", can, "jog.xplus") { jog(app, step, 0f, 0f) }
                                }
                                BigJog(app, Icons.Outlined.KeyboardArrowDown, "Front, Y minus", can, "jog.yminus") { jog(app, 0f, -step, 0f) }
                            }
                            // On a P1S the bed moves, not the nozzle, so "up" brings it closer to the nozzle.
                            Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(6.dp)) {
                                BigJog(app, Icons.Outlined.ArrowUpward, "Bed up, Z minus", can, "jog.zminus") { jog(app, 0f, 0f, -minOf(step, 10f)) }
                                Text("Bed up", style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                                Text("Z", style = MaterialTheme.typography.titleMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                                Text("Bed down", style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                                BigJog(app, Icons.Outlined.ArrowDownward, "Bed down, Z plus", can, "jog.zplus") { jog(app, 0f, 0f, minOf(step, 10f)) }
                            }
                        }
                        SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth()) {
                            STEPS.forEachIndexed { i, v -> SegmentedButton(step == v, { step = v }, SegmentedButtonDefaults.itemShape(i, STEPS.size), label = { Text(stepLabel(v)) }) }
                        }
                        val hold = if (app.settings.bool(SettingKey.holdToRepeat)) " Hold a button to keep moving." else ""
                        Text("Toolhead ${app.settings.double(SettingKey.jogSpeedXY).toInt()} mm/s, bed ${app.settings.double(SettingKey.jogSpeedZ).toInt()} mm/s, set in Settings › Controls. Z moves 10 mm at most per tap.$hold",
                            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        GoTo(app, t.xMax.toDouble(), t.yMax.toDouble(), can && !sending(app, "move"))
                        CommandStatus(app, "move")
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun GoTo(app: PrintDeckApp, w: Double, d: Double, enabled: Boolean) {
    val margin = 20.0
    fun moveTo(x: Double, y: Double, z: Double?, label: String) {
        val feed = feedFor(app, false)
        app.printer.perform(label, key = "move", then = { app.printer.noteMove(x = x, y = y, z = z) }) {
            it.moveTo(x.toFloat(), y.toFloat(), z?.toFloat(), feed)
        }
    }
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Text("Go to", style = MaterialTheme.typography.titleMedium)
        FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            listOf("Center" to (w / 2 to d / 2), "Front left" to (margin to margin), "Front right" to (w - margin to margin),
                "Back left" to (margin to d - margin), "Back right" to (w - margin to d - margin)).forEach { (title, p) ->
                OutlinedButton(onClick = { moveTo(p.first, p.second, null, "Go to ${title.lowercase()}") }, enabled = enabled,
                    modifier = Modifier.testTag("goto.${title.lowercase().replace(' ', '_')}")) { Text(title) }
            }
            // Bed down for cleaning or a nozzle swap: toolhead to the front middle, bed lowered to 150 mm.
            OutlinedButton(onClick = { moveTo(w / 2, margin, 150.0, "Park for maintenance") }, enabled = enabled) { Text("Park") }
        }
        Text("Go to moves keep the bed where it is, except Park, which lowers it to 150 mm.",
            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

/** A big jog button: one move per tap, and with Hold to keep moving on, a move at the set interval while it's held. */
@Composable
private fun BigJog(app: PrintDeckApp, icon: ImageVector, label: String, enabled: Boolean, tag: String, action: () -> Unit) {
    val scope = rememberCoroutineScope()
    var holding by remember { mutableStateOf<Job?>(null) }
    DisposableEffect(Unit) { onDispose { holding?.cancel() } }
    val alpha = if (holding != null) 0.22f else 0.10f
    Box(
        Modifier.size(76.dp).clip(RoundedCornerShape(16.dp)).background(MaterialTheme.colorScheme.onSurface.copy(alpha = alpha))
            .semantics(mergeDescendants = true) {
                contentDescription = label
                role = androidx.compose.ui.semantics.Role.Button
                onClick { if (enabled) action(); enabled }
            }
            .testTag(tag)
            .pointerInput(enabled) {
                if (!enabled) return@pointerInput
                detectTapGestures(onPress = {
                    action()
                    if (app.settings.bool(SettingKey.holdToRepeat)) {
                        val interval = app.settings.double(SettingKey.repeatInterval).toLong().coerceAtLeast(80)
                        holding = scope.launch {
                            // A short pause first, so a tap stays one move.
                            delay(450)
                            while (true) { action(); delay(interval) }
                        }
                    } else holding = scope.launch {}
                    tryAwaitRelease()
                    holding?.cancel(); holding = null
                })
            },
        contentAlignment = Alignment.Center,
    ) {
        Icon(icon, null, tint = if (enabled) MaterialTheme.colorScheme.onSurface else MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.5f),
            modifier = Modifier.size(34.dp))
    }
}

// MARK: Filament helpers

/** Filament jobs that take a few steps: purging old colour out of the nozzle, and a cold pull to clean it. */
@Composable
fun FilamentHelpersScreen(app: PrintDeckApp, onDone: () -> Unit) {
    val printer = app.printer
    val s by printer.status.collectAsStateWithLifecycle()
    val conn by printer.connection.collectAsStateWithLifecycle()
    val f by app.prefs.fahrenheit.collectAsStateWithLifecycle()
    var purgeLength by rememberSaveable { mutableIntStateOf(50) }
    var coldStep by rememberSaveable { mutableIntStateOf(0) }
    var heatedHere by rememberSaveable { mutableStateOf(false) }
    var confirmLeaveHot by remember { mutableStateOf(false) }
    val nozzle = s?.nozzleTemp
    val busy = s?.jobActive == true
    val enabled = conn is ConnectionState.Connected && !busy
    val hot = (nozzle ?: 0f) >= 190f
    fun close() { if (heatedHere && (s?.nozzleTarget ?: 0f) > 0f && !busy) confirmLeaveHot = true else onDone() }
    BackHandler(onBack = ::close)
    Dialog(onDismissRequest = ::close, properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)) {
        androidx.compose.material3.Surface(Modifier.fillMaxWidth().height(androidx.compose.ui.platform.LocalConfiguration.current.screenHeightDp.dp),
            color = MaterialTheme.colorScheme.background) {
            Scaffoldish("Filament helpers", ::close) {
                Column(Modifier.testTag("helpers.screen"), verticalArrangement = Arrangement.spacedBy(20.dp)) {
                    Section(null) { com.printdeck.android.ui.ReadingRow("Nozzle now", Format.temp(nozzle, f), divider = false) }
                    Section("Purge", footer = "Pushes filament through to clear the last color. Catch it with tweezers at the back of the toolhead; it comes out of the nozzle, not the chute.") {
                        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                            SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth()) {
                                listOf(20, 50, 100).forEachIndexed { i, v -> SegmentedButton(purgeLength == v, { purgeLength = v }, SegmentedButtonDefaults.itemShape(i, 3), label = { Text("$v mm") }) }
                            }
                            if (hot) {
                                Button(onClick = {
                                    val total = purgeLength
                                    printer.perform("Purge $total mm", key = "purge") { sess ->
                                        // The printer takes at most 50 mm per extrude command.
                                        var left = total.toFloat()
                                        var last = CommandResult.SENT
                                        while (left > 0) { val chunk = minOf(left, 50f); last = sess.extrude(chunk); left -= chunk }
                                        last
                                    }
                                }, enabled = enabled && !sending(app, "purge"), modifier = Modifier.fillMaxWidth().testTag("helpers.purge")) { Text("Purge $purgeLength mm") }
                            } else {
                                // Cold, the next step is heating, so that's the button.
                                FilledTonalButton(onClick = {
                                    heatedHere = true
                                    printer.perform("Heat for a purge", key = "purge") { it.setNozzleTemp(220.toUShort()) }
                                }, enabled = enabled && !sending(app, "purge"), modifier = Modifier.fillMaxWidth().testTag("helpers.heat")) { Text("Heat the nozzle to ${Format.temp(220f, f)}") }
                            }
                        }
                        CommandStatus(app, "purge", idle = if (hot) null else "Purging needs the filament fully melted, so the nozzle has to be at ${Format.temp(190f, f)} or more. Feed on the Controls page works from ${Format.temp(170f, f)}, the printer's own limit, for small moves.",
                            modifier = Modifier.padding(bottom = 10.dp))
                    }
                    Section("Cold pull", footer = "Cleans a partial clog. The tip of what you pull out shows the inside of the nozzle: repeat until it comes out clean.") {
                        ColdPullStep(1, coldStep, "Heat to ${Format.temp(250f, f)}", "Hot enough to soften what's stuck inside, for PLA or a cleaning filament.", enabled) {
                            heatedHere = true
                            printer.perform("Heat for a cold pull", key = "coldpull") { it.setNozzleTemp(250.toUShort()) }
                            coldStep = 1
                        }
                        ColdPullStep(2, coldStep, "Push filament through by hand", "Unload from the AMS, take the tube off the top of the toolhead and push filament in until it comes out of the nozzle.", enabled) { coldStep = 2 }
                        ColdPullStep(3, coldStep, "Cool to ${Format.temp(90f, f)}", "The filament sets inside the nozzle, holding on to the dirt.", enabled) {
                            printer.perform("Cool for a cold pull", key = "coldpull") { it.setNozzleTemp(90.toUShort()) }
                            coldStep = 3
                        }
                        if (coldStep >= 3) {
                            val ready = (nozzle ?: 999f) <= 95f
                            Text(if (ready) "At ${Format.temp(nozzle, f)}. Pull the filament out firmly in one go." else "Cooling, at ${Format.temp(nozzle, f)}. Wait for ${Format.temp(95f, f)} or less.",
                                color = if (ready) LocalStatusColors.current.green else MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(horizontal = 16.dp))
                            TextButton(onClick = {
                                printer.perform("Heater off", key = "coldpull") { it.setNozzleTemp(0.toUShort()) }
                                coldStep = 0; heatedHere = false
                            }, modifier = Modifier.padding(horizontal = 8.dp)) { Text("Done, turn the heater off") }
                        }
                        CommandStatus(app, "coldpull", modifier = Modifier.padding(bottom = 10.dp))
                    }
                }
            }
        }
    }
    // A nozzle left hot with nobody watching it: the printer doesn't reliably turn it off by itself.
    if (confirmLeaveHot) AlertDialog(
        onDismissRequest = { confirmLeaveHot = false },
        title = { Text("Leave the nozzle at ${Format.temp(s?.nozzleTarget, f)}?") },
        text = { Text("It stays this hot until you turn it off.") },
        confirmButton = { TextButton(onClick = { confirmLeaveHot = false; printer.perform("Heater off", key = "purge") { it.setNozzleTemp(0.toUShort()) }; onDone() }) { Text("Turn the heater off") } },
        dismissButton = { TextButton(onClick = { confirmLeaveHot = false; onDone() }) { Text("Keep it hot") } },
    )
}

@Composable
private fun ColdPullStep(n: Int, current: Int, title: String, detail: String, enabled: Boolean, action: () -> Unit) {
    val done = current >= n
    Row(Modifier.fillMaxWidth().clickable(enabled = enabled && current >= n - 1, onClick = action).padding(horizontal = 16.dp, vertical = 10.dp).testTag("coldpull.$n"),
        verticalAlignment = Alignment.Top) {
        if (done) Icon(Icons.Outlined.CheckCircle, "Done", tint = LocalStatusColors.current.green, modifier = Modifier.size(26.dp))
        else Box(Modifier.size(26.dp).clip(androidx.compose.foundation.shape.CircleShape).background(MaterialTheme.colorScheme.surfaceVariant), contentAlignment = Alignment.Center) {
            Text("$n", style = MaterialTheme.typography.labelLarge)
        }
        Spacer(Modifier.width(12.dp))
        Column {
            Text(title, color = if (current >= n - 1) MaterialTheme.colorScheme.onSurface else MaterialTheme.colorScheme.onSurfaceVariant, fontWeight = FontWeight.Medium)
            Text(detail, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}
