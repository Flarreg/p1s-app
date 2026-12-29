package com.printdeck.android.ui.settings

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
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
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.ExpandLess
import androidx.compose.material.icons.outlined.ExpandMore
import androidx.compose.material.icons.outlined.Info
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.FilledTonalIconButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.printdeck.android.PrintDeckApp
import com.printdeck.android.model.Format
import com.printdeck.android.model.Kind
import com.printdeck.android.model.Page
import com.printdeck.android.model.SettingDef
import com.printdeck.android.model.Settings
import com.printdeck.android.ui.ConfirmDialog
import com.printdeck.android.ui.Section
import kotlin.math.roundToLong

/**
 * A page's settings drawn from the registry, as on the iPad
 * (RegistrySettingsPage): grouped by heading, advanced ones behind a
 * disclosure, each with its explanation, Reset on a long press, and a
 * warning before a risky value. [extra] adds live sections after them.
 */
@Composable
fun ColumnScope.RegistryPage(app: PrintDeckApp, page: Page, extra: @Composable ColumnScope.() -> Unit = {}) {
    val version by app.settings.version.collectAsStateWithLifecycle()
    val defs = Settings.on(page)
    val basic = defs.filter { !it.advanced }
    val advanced = defs.filter { it.advanced }
    var showAdvanced by remember { mutableStateOf(false) }
    var confirmReset by remember { mutableStateOf(false) }
    groups(basic).forEach { g ->
        Section(g) { basic.filter { it.group == g }.forEach { SettingRow(app, it, version) } }
    }
    extra()
    if (advanced.isNotEmpty()) {
        Section(null) {
            Row(Modifier.fillMaxWidth().clickable { showAdvanced = !showAdvanced }.padding(horizontal = 16.dp, vertical = 14.dp).testTag("settings.advanced"), verticalAlignment = Alignment.CenterVertically) {
                Text("Advanced", modifier = Modifier.weight(1f))
                Icon(if (showAdvanced) Icons.Outlined.ExpandLess else Icons.Outlined.ExpandMore, null)
            }
            if (showAdvanced) advanced.forEach { SettingRow(app, it, version) }
        }
    }
    // Only offered once something on the page has been changed.
    if (version >= 0 && !defs.all { app.settings.isDefault(it) }) {
        TextButton(onClick = { confirmReset = true }) { Text("Reset ${page.title} settings", color = MaterialTheme.colorScheme.error) }
    }
    if (confirmReset) ConfirmDialog(
        title = "Put every ${page.title} setting back to its default?", message = "Only the settings on this page change.", confirm = "Reset",
        onConfirm = { app.settings.reset(defs) }, onDismiss = { confirmReset = false },
    )
}

/** A page's registry settings as sections, for pages that mix them with their own controls. */
@Composable
fun RegistryGroups(app: PrintDeckApp, page: Page) {
    val version by app.settings.version.collectAsStateWithLifecycle()
    val defs = Settings.on(page)
    val basic = defs.filter { !it.advanced }
    val advanced = defs.filter { it.advanced }
    var showAdvanced by remember { mutableStateOf(false) }
    groups(basic).forEach { g -> Section(g) { basic.filter { it.group == g }.forEach { SettingRow(app, it, version) } } }
    if (advanced.isNotEmpty()) Section(null) {
        Row(Modifier.fillMaxWidth().clickable { showAdvanced = !showAdvanced }.padding(horizontal = 16.dp, vertical = 14.dp).testTag("settings.advanced"), verticalAlignment = Alignment.CenterVertically) {
            Text("More ${page.title.lowercase()} options", modifier = Modifier.weight(1f))
            Icon(if (showAdvanced) Icons.Outlined.ExpandLess else Icons.Outlined.ExpandMore, null)
        }
        if (showAdvanced) advanced.forEach { SettingRow(app, it, version) }
    }
}

private fun groups(defs: List<SettingDef>): List<String> = defs.map { it.group }.distinct()

/** One setting, read and written under its key, where the screens that use it read it. */
@OptIn(ExperimentalFoundationApi::class)
@Composable
fun SettingRow(app: PrintDeckApp, def: SettingDef, version: Int = 0) {
    val s = app.settings
    val f by app.prefs.fahrenheit.collectAsStateWithLifecycle()
    var info by remember { mutableStateOf(false) }
    var pending by remember { mutableStateOf<Any?>(null) }
    var menu by remember { mutableStateOf(false) }
    var typing by remember { mutableStateOf(false) }
    var choiceMenu by remember { mutableStateOf(false) }
    // Followed as state, so the row lights up the moment the switch it depends on turns on.
    val enabled = def.requires?.let { s.boolFlow(it).collectAsStateWithLifecycle().value } ?: true
    fun set(v: Any) {
        val risky = def.danger != null && v == false
        if (risky) pending = v else write(s, def, v)
    }
    Box {
        Row(
            Modifier.fillMaxWidth().alpha(if (enabled) 1f else 0.4f)
                .combinedClickable(enabled = enabled, onClick = {
                    when (val k = def.kind) {
                        is Kind.Toggle -> set(!s.bool(def.key))
                        is Kind.Choice -> choiceMenu = true
                        is Kind.Number -> typing = true
                    }
                }, onLongClick = { menu = true })
                .padding(start = 16.dp, end = 8.dp, top = 6.dp, bottom = 6.dp).testTag("setting.${def.key}"),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Row(Modifier.weight(1f), verticalAlignment = Alignment.CenterVertically) {
                Text(def.title)
                IconButton(onClick = { info = true }, modifier = Modifier.size(36.dp)) {
                    Icon(Icons.Outlined.Info, "About ${def.title}", tint = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.size(18.dp))
                }
            }
            when (val k = def.kind) {
                is Kind.Toggle -> Switch(s.boolFlow(def.key).collectAsStateWithLifecycle().value, { set(it) }, enabled = enabled)
                is Kind.Choice -> Box {
                    TextButton(onClick = { choiceMenu = true }, enabled = enabled, modifier = Modifier.testTag("setting.${def.key}.choice")) {
                        Text(k.options.firstOrNull { it.first == s.string(def.key) }?.second ?: "")
                    }
                    DropdownMenu(expanded = choiceMenu, onDismissRequest = { choiceMenu = false }) {
                        k.options.forEach { (v, t) -> DropdownMenuItem(text = { Text(t) }, onClick = { choiceMenu = false; set(v) }, modifier = Modifier.testTag("setting.${def.key}.option.$v")) }
                    }
                }
                is Kind.Number -> Row(verticalAlignment = Alignment.CenterVertically) {
                    val v = s.double(def.key)
                    FilledTonalIconButton(onClick = { set(stepped(v, -1.0, k, f)) }, enabled = enabled && v > k.min, modifier = Modifier.size(36.dp)) { Text("−") }
                    Text(shown(v, k, f), textAlign = TextAlign.Center, modifier = Modifier.width(96.dp).clickable(enabled = enabled) { typing = true }
                        .background(MaterialTheme.colorScheme.surfaceContainerHighest, CircleShape).padding(horizontal = 6.dp, vertical = 4.dp))
                    FilledTonalIconButton(onClick = { set(stepped(v, 1.0, k, f)) }, enabled = enabled && v < k.max, modifier = Modifier.size(36.dp)) { Text("+") }
                }
            }
        }
        DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
            DropdownMenuItem(text = { Text("Reset to default") }, enabled = !s.isDefault(def), onClick = { menu = false; s.reset(listOf(def)) })
        }
    }
    if (info) AlertDialog(onDismissRequest = { info = false }, title = { Text(def.title) }, text = { Text(def.info) },
        confirmButton = { TextButton(onClick = { info = false }) { Text("OK") } })
    pending?.let { v ->
        ConfirmDialog(title = def.title, message = def.danger ?: "", confirm = "Change ${def.title.lowercase()}",
            onConfirm = { write(s, def, v); pending = null }, onDismiss = { pending = null })
    }
    if (typing) (def.kind as? Kind.Number)?.let { k ->
        var text by remember { mutableStateOf(editable(s.double(def.key), k, f)) }
        AlertDialog(
            onDismissRequest = { typing = false },
            title = { Text(def.title) },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text("From ${shown(k.min, k, f)} to ${shown(k.max, k, f)}.")
                    OutlinedTextField(text, { text = it }, singleLine = true, keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal))
                }
            },
            confirmButton = { TextButton(onClick = { parsed(text, k, f)?.let { set(it) }; typing = false }) { Text("Set") } },
            dismissButton = { TextButton(onClick = { typing = false }) { Text("Cancel") } },
        )
    }
}

private fun write(s: Settings, def: SettingDef, v: Any) {
    when (v) {
        is Boolean -> s.set(def.key, v)
        is Double -> s.set(def.key, v)
        is String -> s.set(def.key, v)
    }
}

/** Temperatures are kept in °C in steps of 5; shown in °F a step is 10 °F, landing on round numbers. */
private fun stepped(v: Double, dir: Double, k: Kind.Number, f: Boolean): Double {
    if (k.unit == "°C" && f) {
        val fv = v * 9 / 5 + 32
        val next = ((fv / 10).roundToLong() + dir) * 10
        return ((next - 32) * 5 / 9).coerceIn(k.min, k.max)
    }
    return (v + dir * k.step).coerceIn(k.min, k.max)
}

private fun editable(v: Double, k: Kind.Number, f: Boolean): String =
    if (k.unit == "°C") Format.whole(Format.display(v.toFloat(), f)).toString()
    else if (k.step < 1) "%.2f".format(v).trimEnd('0').trimEnd('.') else v.roundToLong().toString()

private fun parsed(t: String, k: Kind.Number, f: Boolean): Double? {
    var v = t.replace(',', '.').filter { it in "0123456789.-" }.toDoubleOrNull() ?: return null
    if (k.unit == "°C" && f) v = (v - 32) * 5 / 9
    return v.coerceIn(k.min, k.max)
}

/** "1,000 g", "$20 per kg", "428°F". */
fun shown(v: Double, k: Kind.Number, f: Boolean): String {
    if (k.unit == "°C") return Format.temp(v.toFloat(), f)
    if (k.unit == "× interval") {
        val pct = (v * 100).roundToLong()
        return if (pct == 100L) "one full interval" else "$pct% of an interval"
    }
    val n = if (k.step < 1) "%.2f".format(v).trimEnd('0').trimEnd('.') else "%,d".format(v.roundToLong())
    if (k.unit.startsWith("$ ")) return "$$n ${k.unit.drop(2)}"
    return "$n ${k.unit}"
}
