package com.printdeck.android.ui.controls

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.automirrored.outlined.ArrowForward
import androidx.compose.material.icons.outlined.Add
import androidx.compose.material.icons.outlined.ArrowDownward
import androidx.compose.material.icons.outlined.ArrowUpward
import androidx.compose.material.icons.outlined.Home
import androidx.compose.material.icons.outlined.Remove
import androidx.compose.material3.AssistChip
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.FilledTonalIconButton
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Slider
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.printdeck.android.PrintDeckApp
import com.printdeck.android.model.Format
import com.printdeck.android.ui.ConfirmDialog
import com.printdeck.android.ui.Section
import uniffi.p1s_ffi.FanKind
import uniffi.p1s_ffi.PrintSpeed
import uniffi.p1s_ffi.StatusSnapshot

private const val EXTRUDE_MIN_C = 170f

@Composable
fun ControlsScreen(app: PrintDeckApp) {
    val status by app.printer.status.collectAsStateWithLifecycle()
    val cached by app.printer.statusIsCached.collectAsStateWithLifecycle()
    val f by app.prefs.fahrenheit.collectAsStateWithLifecycle()
    Column(
        Modifier
            .fillMaxSize()
            .testTag("controls.scroll")
            .verticalScroll(rememberScrollState())
            .statusBarsPadding()
            .padding(horizontal = 16.dp)
            .padding(top = 12.dp, bottom = 24.dp),
        verticalArrangement = Arrangement.spacedBy(20.dp),
    ) {
        Text("Controls", style = MaterialTheme.typography.headlineLarge, fontWeight = FontWeight.SemiBold, modifier = Modifier.padding(horizontal = 4.dp))
        val s = status
        if (s == null || cached) {
            Text(
                "Not connected to the printer. Controls show again once it reports.",
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(horizontal = 4.dp),
            )
            return@Column
        }
        HeatersPanel(app, s, f)
        FansPanel(app, s)
        SpeedLightPanel(app, s)
        MotionPanel(app, s)
        ExtruderPanel(app, s, f)
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun HeatersPanel(app: PrintDeckApp, s: StatusSnapshot, f: Boolean) {
    var ask by remember { mutableStateOf<HeatRequest?>(null) }
    val footer = if (s.jobActive) "The print sets its own temperatures while it runs."
    else "Each preset shows nozzle / bed. The bed heats first, since it takes longest."
    Section("Heaters", footer = footer) {
        HeaterRow(app, "Nozzle", s.nozzleTemp, s.nozzleTarget, f, max = 300, nozzle = true, jobActive = s.jobActive) { ask = it }
        HeaterRow(app, "Bed", s.bedTemp, s.bedTarget, f, max = 110, nozzle = false, jobActive = s.jobActive) { ask = it }
        if (!s.jobActive) {
            val loaded = PreheatPreset.forLoaded(s.externalSpool?.takeIf { s.activeTray?.toInt() == 254 }
                ?: s.ams.flatMap { u -> u.trays.map { u.index.toInt() * 4 + it.index.toInt() to it } }.firstOrNull { it.first == s.activeTray?.toInt() }?.second)
            val presets = listOfNotNull(loaded) + PreheatPreset.all
            Text("Preheat both", style = MaterialTheme.typography.labelLarge, modifier = Modifier.padding(start = 16.dp, top = 4.dp))
            FlowRow(Modifier.padding(horizontal = 12.dp, vertical = 8.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                presets.forEach { p ->
                    AssistChip(
                        onClick = {
                            // The bed first: it takes longest.
                            heatOrAsk(app, nozzle = false, celsius = p.bed, jobActive = false) { ask = it }
                            heatOrAsk(app, nozzle = true, celsius = p.nozzle, jobActive = false) { ask = it }
                        },
                        label = { Text("${p.name}  ${Format.temp(p.nozzle.toFloat(), f)} / ${Format.temp(p.bed.toFloat(), f)}") },
                    )
                }
            }
            TextButton(
                onClick = {
                    heatOrAsk(app, nozzle = true, celsius = 0, jobActive = false) {}
                    heatOrAsk(app, nozzle = false, celsius = 0, jobActive = false) {}
                },
                modifier = Modifier.padding(start = 4.dp, bottom = 4.dp),
            ) { Text("Turn both off") }
        }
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
private fun HeaterRow(
    app: PrintDeckApp,
    title: String,
    temp: Float?,
    target: Float?,
    f: Boolean,
    max: Int,
    nozzle: Boolean,
    jobActive: Boolean,
    ask: (HeatRequest) -> Unit,
) {
    val current = (target ?: 0f).toInt()
    // The number shown while choosing, sent when the person stops tapping.
    var setpoint by remember(current) { mutableStateOf(current) }
    Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f)) {
            Text(title, style = MaterialTheme.typography.bodyLarge)
            Text(
                if (current > 0) "Now ${Format.temp(temp, f)} · target ${Format.temp(current.toFloat(), f)}" else "Now ${Format.temp(temp, f)} · off",
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
        FilledTonalIconButton(onClick = { setpoint = (setpoint - 5).coerceAtLeast(0) }, enabled = setpoint > 0) {
            Icon(Icons.Outlined.Remove, contentDescription = "Lower $title setpoint")
        }
        Text(
            if (setpoint == 0) "Off" else Format.temp(setpoint.toFloat(), f),
            style = MaterialTheme.typography.titleMedium,
            modifier = Modifier.width(72.dp),
            textAlign = androidx.compose.ui.text.style.TextAlign.Center,
        )
        FilledTonalIconButton(onClick = { setpoint = (if (setpoint == 0) (if (nozzle) 200 else 50) else setpoint + 5).coerceAtMost(max) }) {
            Icon(Icons.Outlined.Add, contentDescription = "Raise $title setpoint")
        }
    }
    if (setpoint != current) {
        Row(Modifier.padding(start = 8.dp, bottom = 6.dp)) {
            TextButton(onClick = { heatOrAsk(app, nozzle, setpoint, jobActive, ask) }) {
                Text(if (setpoint == 0) "Turn ${title.lowercase()} off" else "Set ${title.lowercase()} to ${Format.temp(setpoint.toFloat(), f)}")
            }
            TextButton(onClick = { setpoint = current }) { Text("Cancel") }
        }
    }
}

@Composable
private fun FansPanel(app: PrintDeckApp, s: StatusSnapshot) {
    Section("Fans") {
        FanSlider(app, "Part fan", FanKind.PART, s.partFanPercent?.toInt())
        FanSlider(app, "Aux fan", FanKind.AUX, s.auxFanPercent?.toInt())
        FanSlider(app, "Chamber fan", FanKind.CHAMBER, s.chamberFanPercent?.toInt())
    }
}

@Composable
private fun FanSlider(app: PrintDeckApp, title: String, kind: FanKind, reported: Int?) {
    var value by remember(reported) { mutableFloatStateOf((reported ?: 0).toFloat()) }
    Column(Modifier.padding(horizontal = 16.dp, vertical = 8.dp)) {
        Row {
            Text(title, modifier = Modifier.weight(1f))
            Text(if (reported == null) "Not reported" else "${value.toInt()}%", color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        Slider(
            value = value,
            onValueChange = { value = it },
            onValueChangeFinished = {
                val pct = value.toInt().coerceIn(0, 100)
                app.printer.perform(title, success = "$title at $pct%") { it.setFan(kind, pct.toUByte()) }
            },
            valueRange = 0f..100f,
        )
    }
}

@Composable
private fun SpeedLightPanel(app: PrintDeckApp, s: StatusSnapshot) {
    Section("Speed and light", footer = "Speed can be changed while printing.") {
        SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth().padding(16.dp)) {
            PrintSpeed.entries.forEachIndexed { i, sp ->
                SegmentedButton(
                    selected = s.speed == sp,
                    onClick = { app.printer.perform("Speed", success = "Speed set to ${Format.speed(sp)}") { it.setSpeed(sp) } },
                    shape = SegmentedButtonDefaults.itemShape(i, PrintSpeed.entries.size),
                    label = { Text(Format.speed(sp), maxLines = 1) },
                )
            }
        }
        Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) {
                Text("Chamber light")
                if (s.chamberLight == null) Text("The printer hasn't reported the light.", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            Switch(s.chamberLight == true, { on -> app.printer.perform(if (on) "Light on" else "Light off") { it.setLight(on) } })
        }
        TextButton(onClick = { app.printer.perform("Flash the light", success = "Flashing the light") { it.blinkLight() } }, modifier = Modifier.padding(start = 4.dp, bottom = 4.dp)) {
            Text("Flash the light")
        }
    }
}

@Composable
private fun MotionPanel(app: PrintDeckApp, s: StatusSnapshot) {
    val homed by app.printer.homed.collectAsStateWithLifecycle()
    var step by rememberSaveable { mutableFloatStateOf(10f) }
    var askHome by remember { mutableStateOf(false) }
    val locked = s.jobActive
    val footer = when {
        locked -> "Moves are off while a print is loaded."
        !homed -> "Home first, so the printer knows where the toolhead is."
        step > 10f -> "Z still moves 10 mm per tap at this step, so the bed can't hit the nozzle hard. Z+ lowers the bed."
        else -> "Y+ moves the toolhead to the back. Z+ lowers the bed."
    }
    Section("Motion", footer = footer) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
            FilledTonalButton(onClick = { askHome = true }, enabled = !locked, modifier = Modifier.testTag("controls.home")) {
                Icon(Icons.Outlined.Home, null); Spacer(Modifier.width(8.dp)); Text("Home all axes")
            }
            SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth()) {
                val steps = listOf(0.1f, 1f, 10f, 50f)
                steps.forEachIndexed { i, v ->
                    SegmentedButton(
                        selected = step == v,
                        onClick = { step = v },
                        shape = SegmentedButtonDefaults.itemShape(i, steps.size),
                        label = { Text(if (v < 1f) "0.1 mm" else "${v.toInt()} mm") },
                    )
                }
            }
            val can = !locked && homed
            fun move(x: Float, y: Float, z: Float, label: String) =
                app.printer.perform(label) { it.jog(x, y, z) }
            val zStep = minOf(step, 10f)
            Row(horizontalArrangement = Arrangement.spacedBy(24.dp), verticalAlignment = Alignment.CenterVertically) {
                Column(horizontalAlignment = Alignment.CenterHorizontally) {
                    Text("XY", style = MaterialTheme.typography.labelLarge)
                    FilledTonalIconButton(onClick = { move(0f, step, 0f, "Move Y") }, enabled = can) { Icon(Icons.Outlined.ArrowUpward, "Move Y+ ${step} mm") }
                    Row {
                        FilledTonalIconButton(onClick = { move(-step, 0f, 0f, "Move X") }, enabled = can) { Icon(Icons.AutoMirrored.Outlined.ArrowBack, "Move X− ${step} mm") }
                        Spacer(Modifier.size(48.dp))
                        FilledTonalIconButton(onClick = { move(step, 0f, 0f, "Move X") }, enabled = can) { Icon(Icons.AutoMirrored.Outlined.ArrowForward, "Move X+ ${step} mm") }
                    }
                    FilledTonalIconButton(onClick = { move(0f, -step, 0f, "Move Y") }, enabled = can) { Icon(Icons.Outlined.ArrowDownward, "Move Y− ${step} mm") }
                }
                Column(horizontalAlignment = Alignment.CenterHorizontally) {
                    Text("Z", style = MaterialTheme.typography.labelLarge)
                    FilledTonalIconButton(onClick = { move(0f, 0f, -zStep, "Move Z") }, enabled = can) { Icon(Icons.Outlined.ArrowUpward, "Raise the bed ${zStep} mm") }
                    Spacer(Modifier.size(48.dp))
                    FilledTonalIconButton(onClick = { move(0f, 0f, zStep, "Move Z") }, enabled = can) { Icon(Icons.Outlined.ArrowDownward, "Lower the bed ${zStep} mm") }
                }
            }
        }
    }
    if (askHome) {
        ConfirmDialog(
            title = "Home all axes?",
            message = "The toolhead goes to the back corner and the bed rises to touch the nozzle. Clear anything off the plate first.",
            confirm = "Home all axes",
            destructive = false,
            onConfirm = { app.printer.home() },
            onDismiss = { askHome = false },
        )
    }
}

@Composable
private fun ExtruderPanel(app: PrintDeckApp, s: StatusSnapshot, f: Boolean) {
    val hot = (s.nozzleTemp ?: 0f) >= EXTRUDE_MIN_C
    val footer = if (hot) null
    else "Heat the nozzle to at least ${Format.temp(EXTRUDE_MIN_C, f)} first. It reads ${Format.temp(s.nozzleTemp, f)}."
    Section("Extruder", footer = footer) {
        Row(Modifier.padding(16.dp), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            OutlinedButton(onClick = { app.printer.perform("Retract 10 mm") { it.extrude(-10f) } }, enabled = hot && !s.jobActive) {
                Icon(Icons.Outlined.ArrowUpward, null); Spacer(Modifier.width(6.dp)); Text("Retract 10 mm")
            }
            OutlinedButton(onClick = { app.printer.perform("Feed 10 mm") { it.extrude(10f) } }, enabled = hot && !s.jobActive) {
                Icon(Icons.Outlined.ArrowDownward, null); Spacer(Modifier.width(6.dp)); Text("Feed 10 mm")
            }
        }
    }
}
