package com.printdeck.android.ui.cad

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Add
import androidx.compose.material.icons.outlined.ArrowDownward
import androidx.compose.material.icons.outlined.ArrowUpward
import androidx.compose.material.icons.outlined.CheckCircle
import androidx.compose.material.icons.outlined.Delete
import androidx.compose.material.icons.outlined.Warning
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.printdeck.android.model.cad.CadFormat
import com.printdeck.android.model.cad.CadParameter
import com.printdeck.android.model.cad.CadPick
import com.printdeck.android.model.cad.CadStore
import com.printdeck.android.model.cad.ParameterValues
import com.printdeck.android.model.cad.ValueParser
import com.printdeck.android.ui.theme.LocalStatusColors

/** A full-height sheet with a title bar, for the CAD tab's lists. */
@Composable
fun CadSheet(title: String, tag: String, onDismiss: () -> Unit, actions: @Composable RowScope.() -> Unit = {}, leading: @Composable () -> Unit = {}, content: @Composable ColumnScope.() -> Unit) {
    Dialog(onDismissRequest = onDismiss, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Surface(Modifier.fillMaxWidth(0.96f).fillMaxHeight(0.9f).testTag(tag), shape = RoundedCornerShape(20.dp), color = MaterialTheme.colorScheme.surfaceContainerLow) {
            Column {
                Row(Modifier.fillMaxWidth().padding(horizontal = 4.dp, vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                    leading()
                    Text(title, style = MaterialTheme.typography.titleMedium, modifier = Modifier.weight(1f).padding(horizontal = 12.dp))
                    actions()
                }
                HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
                content()
            }
        }
    }
}

/** The design's named values, as the iPad's ParametersView. */
@Composable
fun ParametersSheet(store: CadStore, onDismiss: () -> Unit) {
    var draft by remember { mutableStateOf(store.doc.value.parameterList) }
    val values = ParameterValues(draft)
    val names = draft.map { it.name }.filter { it.isNotEmpty() }
    val valid = names.toSet().size == names.size && names.all { ValueParser.isValidName(it) }
    CadSheet("Parameters", "cad.parameters", onDismiss,
        leading = { TextButton(onClick = onDismiss) { Text("Cancel") } },
        actions = { TextButton(onClick = { store.setParameters(draft.filter { it.name.isNotEmpty() }); onDismiss() }, enabled = valid, modifier = Modifier.testTag("parameters.done")) { Text("Done") } },
    ) {
        LazyColumn(Modifier.weight(1f)) {
            itemsIndexed(draft, key = { _, p -> p.id }) { i, p ->
                fun set(n: CadParameter) { draft = draft.toMutableList().also { it[i] = n } }
                val nameOK = p.name.isEmpty() || (ValueParser.isValidName(p.name) && draft.count { it.name == p.name } == 1)
                Column(Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 6.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        OutlinedTextField(p.name, { set(p.copy(name = it.trim())) }, singleLine = true, label = { Text("Name") }, isError = !nameOK,
                            textStyle = MaterialTheme.typography.bodyLarge.copy(fontFamily = FontFamily.Monospace),
                            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Ascii, autoCorrectEnabled = false), modifier = Modifier.weight(0.42f).testTag("parameter.name.$i"))
                        Text(" = ", color = MaterialTheme.colorScheme.onSurfaceVariant)
                        OutlinedTextField(p.expression, { set(p.copy(expression = it)) }, singleLine = true, label = { Text("Value") },
                            textStyle = MaterialTheme.typography.bodyLarge.copy(fontFamily = FontFamily.Monospace),
                            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Ascii, autoCorrectEnabled = false), modifier = Modifier.weight(0.58f).testTag("parameter.value.$i"))
                    }
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        val err = values.errors[p.id]
                        Text(
                            when {
                                err != null -> err
                                !nameOK -> "Use letters, digits and _, starting with a letter, and a name no other parameter has"
                                else -> values.values[p.name]?.let { "= ${CadFormat.number(it)}" } ?: ""
                            },
                            style = MaterialTheme.typography.bodySmall,
                            color = if (err != null || !nameOK) LocalStatusColors.current.red else MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.weight(1f),
                        )
                        IconButton(onClick = { if (i > 0) draft = draft.toMutableList().also { val x = it.removeAt(i); it.add(i - 1, x) } }, enabled = i > 0) { Icon(Icons.Outlined.ArrowUpward, "Move up") }
                        IconButton(onClick = { if (i + 1 < draft.size) draft = draft.toMutableList().also { val x = it.removeAt(i); it.add(i + 1, x) } }, enabled = i + 1 < draft.size) { Icon(Icons.Outlined.ArrowDownward, "Move down") }
                        IconButton(onClick = { draft = draft.filterIndexed { k, _ -> k != i } }) { Icon(Icons.Outlined.Delete, "Delete ${p.name}") }
                    }
                    OutlinedTextField(p.comment, { set(p.copy(comment = it)) }, singleLine = true, placeholder = { Text("Comment") }, textStyle = MaterialTheme.typography.bodySmall, modifier = Modifier.fillMaxWidth())
                }
                HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
            }
            item {
                Text("Type a parameter's name in any number field or sketch dimension, for example “width / 2 + wall”. Functions: sqrt, sin, cos, tan, min, max, round. Angles are in degrees.",
                    Modifier.padding(16.dp), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
        TextButton(onClick = {
            var n = draft.size + 1
            while (draft.any { it.name == "p$n" }) n++
            draft = draft + CadParameter(name = "p$n", expression = "10 mm")
        }, modifier = Modifier.padding(8.dp).navigationBarsPadding().testTag("parameters.add")) { Icon(Icons.Outlined.Add, null); Spacer(Modifier.width(8.dp)); Text("Add parameter") }
    }
}

/** Which visible bodies run into each other, as the iPad's InterferenceSheet. */
@Composable
fun InterferenceSheet(store: CadStore, onDismiss: () -> Unit) {
    var results by remember { mutableStateOf<List<Triple<Int, Int, Double>>?>(null) }
    LaunchedEffect(Unit) { results = runCatching { store.interference() }.getOrDefault(emptyList()) }
    val scene = store.scene.value
    fun name(i: Int) = scene.bodies.getOrNull(i)?.name ?: "Body ${i + 1}"
    CadSheet("Interference", "cad.interference", onDismiss, actions = { TextButton(onClick = onDismiss) { Text("Done") } }) {
        val r = results
        when {
            r == null -> Column(Modifier.fillMaxSize(), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.Center) {
                CircularProgressIndicator(); Text("Checking every pair of bodies…", Modifier.padding(top = 12.dp))
            }
            r.isEmpty() -> Column(Modifier.fillMaxSize().testTag("interference.none"), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.Center) {
                Icon(Icons.Outlined.CheckCircle, null, Modifier.size(36.dp), tint = MaterialTheme.colorScheme.onSurfaceVariant)
                Text("No overlaps", Modifier.padding(top = 8.dp), style = MaterialTheme.typography.titleMedium)
                Text("None of the visible bodies run into each other.", color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            else -> LazyColumn {
                itemsIndexed(r) { _, (a, b, v) ->
                    Row(Modifier.fillMaxWidth().clickable { store.selection.value = listOf(CadPick.Body(a), CadPick.Body(b)); onDismiss() }.padding(16.dp), verticalAlignment = Alignment.CenterVertically) {
                        Column(Modifier.weight(1f)) {
                            Text("${name(a)} and ${name(b)}")
                            Text("Overlap ${CadFormat.number(v)} mm³", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                        Icon(Icons.Outlined.Warning, null, tint = LocalStatusColors.current.orange)
                    }
                }
            }
        }
    }
}
