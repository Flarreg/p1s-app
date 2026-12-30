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
import com.printdeck.android.ui.OutlinedButton
import com.printdeck.android.ui.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import com.printdeck.android.ui.Slider
import com.printdeck.android.ui.Switch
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
    var pad by rememberSaveable { mutableStateOf(false) }
    var helpers by rememberSaveable { mutableStateOf(false) }
    if (pad) JogPadScreen(app) { pad = false }
    if (helpers) FilamentHelpersScreen(app) { helpers = false }
    var playground by rememberSaveable { mutableStateOf(false) }
    if (playground) com.printdeck.android.ui.playground.PlaygroundScreen(app) { playground = false }
    val openReq by app.openPage.collectAsStateWithLifecycle()
    LaunchedEffect(openReq) { if (openReq == "playground") { app.openPage.value = null; playground = true } }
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
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text("Controls", style = MaterialTheme.typography.headlineLarge, fontWeight = FontWeight.SemiBold, modifier = Modifier.padding(horizontal = 2.dp).weight(1f))
            androidx.compose.material3.TextButton(onClick = { playground = true }, modifier = Modifier.testTag("controls.playground")) { Text("Playground") }
        }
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
        MotionPanel(app, s, openPad = { pad = true })
        ExtruderPanel(app, s, f, openHelpers = { helpers = true })
        GcodePanel(app, s)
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
                ?: s.ams.flatMap { it.trays }.firstOrNull { it.index == s.activeTray })
            val presets = listOfNotNull(loaded) + PreheatPreset.all
            Text("Preheat both", style = MaterialTheme.typography.labelLarge, modifier = Modifier.padding(start = 16.dp, top = 4.dp))
            // An even grid, three to a row, name over the two temperatures, as on the iPad.
            Column(Modifier.padding(horizontal = 16.dp, vertical = 8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                presets.chunked(3).forEach { row ->
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        row.forEach { p ->
                            androidx.compose.material3.Surface(
                                onClick = {
                                    // The bed first: it takes longest.
                                    heatOrAsk(app, nozzle = false, celsius = p.bed, jobActive = false) { ask = it }
                                    heatOrAsk(app, nozzle = true, celsius = p.nozzle, jobActive = false) { ask = it }
                                },
                                shape = androidx.compose.foundation.shape.RoundedCornerShape(12.dp),
                                color = MaterialTheme.colorScheme.surfaceContainerHighest,
                                modifier = Modifier.weight(1f),
                            ) {
                                Column(Modifier.padding(horizontal = 8.dp, vertical = 10.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                                    Text(p.name, style = MaterialTheme.typography.labelLarge, maxLines = 1, overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis)
                                    Text("${Format.temp(p.nozzle.toFloat(), f)} / ${Format.temp(p.bed.toFloat(), f)}", style = MaterialTheme.typography.bodySmall,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1)
                                }
                            }
                        }
                        repeat(3 - row.size) { Spacer(Modifier.weight(1f)) }
                    }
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

