package com.printdeck.android.ui.device

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import com.printdeck.android.PrintDeckApp
import com.printdeck.android.ui.Section
import com.printdeck.android.ui.settings.Scaffoldish
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import uniffi.p1s_ffi.FirmwareModule

@Composable
fun FirmwareScreen(app: PrintDeckApp, onBack: () -> Unit) {
    var modules by remember { mutableStateOf<List<FirmwareModule>?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var attempt by remember { mutableIntStateOf(0) }
    LaunchedEffect(attempt) {
        val session = app.printer.currentSession
        if (session == null) { error = "Not connected to the printer"; return@LaunchedEffect }
        try {
            modules = withContext(Dispatchers.IO) { session.firmwareVersions() }
            error = null
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (e: Exception) {
            error = app.printer.describe(e)
        }
    }
    Scaffoldish("Firmware", onBack) {
        Column(Modifier.testTag("firmware.screen")) {
            val m = modules
            when {
                m != null -> Section(null, footer = "Updates are installed from the printer's screen or Bambu Handy; this app doesn't install firmware.") {
                    m.forEachIndexed { i, mod ->
                        Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 10.dp)) {
                            Row {
                                Text(label(mod.name), Modifier.weight(1f))
                                Text(mod.version ?: "–", color = MaterialTheme.colorScheme.onSurfaceVariant)
                            }
                            mod.serial?.takeIf { it.isNotEmpty() }?.let {
                                SelectionContainer { Text("Serial $it", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant) }
                            }
                        }
                        if (i < m.lastIndex) HorizontalDivider(Modifier.padding(start = 16.dp), color = MaterialTheme.colorScheme.outlineVariant)
                    }
                }
                error != null -> Section(null) {
                    Text(error!!, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(16.dp))
                    TextButton(onClick = { error = null; attempt++ }, modifier = Modifier.padding(horizontal = 8.dp)) { Text("Try again") }
                }
                else -> Row(Modifier.padding(16.dp), verticalAlignment = Alignment.CenterVertically) {
                    CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
                    Spacer(Modifier.width(12.dp))
                    Text("Asking the printer…", color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
        }
    }
}

private fun label(name: String) = when {
    name == "ota" -> "Printer firmware"
    name == "mc" -> "Motion controller"
    name == "th" -> "Toolhead"
    name == "esp32" -> "Wi-Fi module"
    name.startsWith("ams/") -> "AMS ${(name.removePrefix("ams/").toIntOrNull() ?: 0) + 1}"
    else -> name
}
