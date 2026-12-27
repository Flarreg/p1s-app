package com.printdeck.android.ui.device

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.printdeck.android.PrintDeckApp
import com.printdeck.android.model.Format
import uniffi.p1s_ffi.Tray
import uniffi.p1s_ffi.TrayFilamentSetting

/** The filament presets the AMS knows by id, with their usual nozzle range (°C), as on the iPad. */
data class FilamentPreset(val id: String, val material: String, val name: String, val low: Int, val high: Int) {
    companion object {
        val ALL = listOf(
            FilamentPreset("GFA00", "PLA", "PLA Basic", 190, 230),
            FilamentPreset("GFA01", "PLA", "PLA Matte", 190, 230),
            FilamentPreset("GFG02", "PETG", "PETG HF", 230, 260),
            FilamentPreset("GFL99", "PLA", "Generic PLA", 190, 230),
            FilamentPreset("GFG99", "PETG", "Generic PETG", 220, 260),
            FilamentPreset("GFB99", "ABS", "Generic ABS", 240, 270),
            FilamentPreset("GFB98", "ASA", "Generic ASA", 240, 270),
            FilamentPreset("GFU99", "TPU", "Generic TPU", 200, 240),
            FilamentPreset("GFC99", "PC", "Generic PC", 260, 280),
            FilamentPreset("GFN99", "PA", "Generic PA", 260, 290),
        )
    }
}

/**
 * Android has no system colour picker, so the colour is picked from the
 * colours Bambu sells most, or typed as a hex code.
 */
private val PALETTE = listOf(
    "FFFFFF", "000000", "8E9089", "C12E1F", "F5547C", "FF6A13", "F4EE2A", "FEC600",
    "00AE42", "164B35", "0A2989", "0086D6", "5E43B7", "9D432C", "D3B7A7", "E4BD68",
)

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun FilamentEditor(app: PrintDeckApp, tray: Tray, active: Boolean, onDismiss: () -> Unit) {
    val f by app.prefs.fahrenheit.collectAsStateWithLifecycle()
    val start = remember(tray.index) {
        FilamentPreset.ALL.firstOrNull { it.id == tray.filamentId }
            ?: FilamentPreset.ALL.firstOrNull { it.name == tray.name }
            ?: FilamentPreset.ALL.firstOrNull { it.material == tray.material && it.name.startsWith("Generic") }
            ?: FilamentPreset.ALL[3]
    }
    var preset by remember { mutableStateOf(start) }
    var hex by remember { mutableStateOf((tray.colorHex ?: "FFFFFF").trim('#').take(6).uppercase()) }
    val lo0 = (tray.nozzleTempMin?.toInt() ?: start.low).coerceIn(150, 300)
    val hi0 = (tray.nozzleTempMax?.toInt() ?: start.high).coerceIn(150, 300)
    var low by remember { mutableIntStateOf(minOf(lo0, hi0)) }
    var high by remember { mutableIntStateOf(maxOf(lo0, hi0)) }
    var menu by remember { mutableStateOf(false) }
    val validHex = Format.color(hex) != null
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(if (tray.index.toInt() == 254) "External spool" else "Slot ${tray.index.toInt() % 4 + 1}") },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState()).testTag("filament.editor"), verticalArrangement = Arrangement.spacedBy(14.dp)) {
                Box {
                    Row(Modifier.fillMaxWidth().clickable { menu = true }.padding(vertical = 8.dp).testTag("filament.preset"), verticalAlignment = Alignment.CenterVertically) {
                        Text("Filament", Modifier.weight(1f))
                        Text(preset.name, color = MaterialTheme.colorScheme.primary)
                    }
                    DropdownMenu(menu, { menu = false }) {
                        FilamentPreset.ALL.forEach { p ->
                            DropdownMenuItem({ Text(p.name) }, onClick = { menu = false; preset = p; low = p.low; high = p.high })
                        }
                    }
                }
                Text("Color", style = MaterialTheme.typography.labelLarge)
                FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    PALETTE.forEach { c ->
                        val chosen = c.equals(hex, ignoreCase = true)
                        Box(Modifier.size(32.dp).clip(CircleShape).background(Color(Format.color(c)!!))
                            .border(if (chosen) 3.dp else 1.dp, if (chosen) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.outline, CircleShape)
                            .clickable { hex = c })
                    }
                }
                Row(verticalAlignment = Alignment.CenterVertically) {
                    FilamentSwatch(if (validHex) hex else null, 28)
                    Spacer(Modifier.width(12.dp))
                    OutlinedTextField(hex, { hex = it.trim('#', ' ').take(6).uppercase() }, label = { Text("Hex code") }, singleLine = true,
                        isError = !validHex, keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Characters))
                }
                Text("Nozzle temperature", style = MaterialTheme.typography.labelLarge)
                TempStepper("Lowest", low, f, 150..high) { low = it }
                TempStepper("Highest", high, f, low..300) { high = it }
                Text("The range the printer heats to when it loads this spool. Slicer settings still decide the print temperature.",
                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        },
        confirmButton = {
            TextButton(enabled = validHex, onClick = {
                val setting = TrayFilamentSetting(tray.index, preset.id, preset.material, hex, low.toUShort(), high.toUShort())
                val name = preset.name
                app.printer.perform("Filament", success = "Saved $name") { it.setTrayFilament(setting) }
                onDismiss()
            }, modifier = Modifier.testTag("filament.save")) { Text("Save") }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Cancel") } },
    )
}

@Composable
private fun TempStepper(title: String, c: Int, f: Boolean, range: IntRange, set: (Int) -> Unit) {
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        Text("$title ${Format.temp(c.toFloat(), f)}", Modifier.weight(1f))
        IconButton(onClick = { set((c - 5).coerceIn(range)) }, enabled = c - 5 >= range.first) { Text("−", style = MaterialTheme.typography.titleLarge) }
        IconButton(onClick = { set((c + 5).coerceIn(range)) }, enabled = c + 5 <= range.last) { Text("+", style = MaterialTheme.typography.titleLarge) }
    }
}
