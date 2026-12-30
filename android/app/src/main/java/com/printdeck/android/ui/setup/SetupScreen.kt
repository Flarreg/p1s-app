package com.printdeck.android.ui.setup

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.ErrorOutline
import androidx.compose.material.icons.outlined.Print
import androidx.compose.material.icons.outlined.Science
import androidx.compose.material.icons.outlined.Visibility
import androidx.compose.material.icons.outlined.VisibilityOff
import androidx.compose.material3.Button
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import com.printdeck.android.ui.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import com.printdeck.android.ui.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.unit.dp
import com.printdeck.android.PrintDeckApp
import com.printdeck.android.model.describe
import com.printdeck.android.ui.Section
import uniffi.p1s_ffi.PrinterSettings

/** First-run setup, and the printer's details later. */
@Composable
fun SetupScreen(app: PrintDeckApp, firstRun: Boolean, addingNew: Boolean = false, onDone: () -> Unit) {
    val printer = app.printer
    val saved = if (firstRun || addingNew) null else printer.savedPrinter
    var name by rememberSaveable { mutableStateOf(saved?.name ?: "") }
    var host by rememberSaveable { mutableStateOf(saved?.host ?: "") }
    var serial by rememberSaveable { mutableStateOf(saved?.serial ?: "") }
    var code by rememberSaveable { mutableStateOf(saved?.accessCode ?: "") }
    var showCode by rememberSaveable { mutableStateOf(false) }
    var customPorts by rememberSaveable { mutableStateOf(saved?.mqttPort != null || saved?.ftpsPort != null || saved?.cameraPort != null) }
    var mqtt by rememberSaveable { mutableStateOf(saved?.mqttPort?.toString() ?: "") }
    var ftps by rememberSaveable { mutableStateOf(saved?.ftpsPort?.toString() ?: "") }
    var camera by rememberSaveable { mutableStateOf(saved?.cameraPort?.toString() ?: "") }
    var error by rememberSaveable { mutableStateOf<String?>(null) }
    val startingDemo by printer.startingDemo.collectAsStateWithLifecycle()

    fun port(text: String, label: String): UShort? {
        val t = text.trim()
        if (!customPorts || t.isEmpty()) return null
        val n = t.toIntOrNull()
        if (n == null || n !in 1..65535) throw IllegalArgumentException("The $label port must be a number from 1 to 65535.")
        return n.toUShort()
    }

    fun save() {
        error = null
        try {
            val s = PrinterSettings(
                name = name.trim(),
                host = host.trim(),
                serial = serial.trim().uppercase(),
                accessCode = code.trim(),
                certFingerprint = saved?.certFingerprint,
                mqttPort = port(mqtt, "MQTT"),
                ftpsPort = port(ftps, "file transfer"),
                cameraPort = port(camera, "camera"),
            )
            printer.save(s)
            onDone()
        } catch (e: IllegalArgumentException) {
            error = e.message
        } catch (e: Exception) {
            error = describe(e)
        }
    }

    Column(
        Modifier
            .verticalScroll(rememberScrollState())
            .statusBarsPadding()
            .imePadding()
            .padding(start = 16.dp, end = 16.dp, top = 8.dp, bottom = 20.dp)
            .widthIn(max = 640.dp),
        verticalArrangement = Arrangement.spacedBy(20.dp),
    ) {
        if (firstRun) {
            Column(Modifier.padding(horizontal = 8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Icon(Icons.Outlined.Print, contentDescription = null, tint = MaterialTheme.colorScheme.primary, modifier = Modifier.size(40.dp))
                Text("Connect your P1S", style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.SemiBold)
                Text(
                    "This app talks to the printer directly on your home network. No Bambu account or cloud is involved.",
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            DeveloperModeHelp()
            Section(
                "Demo printer",
                footer = "A simulated P1S that runs on this phone, with an AMS, a camera and two sample prints. Nothing is sent over the network, and your printer settings are kept.",
            ) {
                // Started by the printer model, not this screen: the screen
                // goes away as soon as the demo starts.
                com.printdeck.android.ui.ActionRow(
                    if (startingDemo) "Starting the demo printer…" else "Try the demo printer",
                    Icons.Outlined.Science,
                    onClick = { printer.useDemoPrinter(); onDone() },
                    enabled = !startingDemo,
                    modifier = Modifier.testTag("setup.demo"),
                )
            }
        }

        Section(
            "Printer",
            footer = "Your router can hand the printer a new IP address after a restart. To keep it the same, reserve the address for the printer in your router's settings.",
        ) {
            Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                OutlinedTextField(name, { name = it }, label = { Text("Name (optional)") }, singleLine = true, modifier = Modifier.fillMaxWidth())
                OutlinedTextField(
                    host, { host = it }, label = { Text("IP address") }, placeholder = { Text("e.g. 192.168.1.50") },
                    singleLine = true, modifier = Modifier.fillMaxWidth(),
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri, autoCorrectEnabled = false, imeAction = ImeAction.Next),
                )
                OutlinedTextField(
                    serial, { serial = it }, label = { Text("Serial number") }, singleLine = true, modifier = Modifier.fillMaxWidth(),
                    keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Characters, autoCorrectEnabled = false, imeAction = ImeAction.Next),
                )
                OutlinedTextField(
                    code, { code = it }, label = { Text("Access code") }, singleLine = true, modifier = Modifier.fillMaxWidth(),
                    textStyle = MaterialTheme.typography.bodyLarge.copy(fontFamily = FontFamily.Monospace),
                    visualTransformation = if (showCode) VisualTransformation.None else PasswordVisualTransformation(),
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password, autoCorrectEnabled = false, imeAction = ImeAction.Done),
                    trailingIcon = {
                        IconButton(onClick = { showCode = !showCode }) {
                            Icon(
                                if (showCode) Icons.Outlined.VisibilityOff else Icons.Outlined.Visibility,
                                contentDescription = if (showCode) "Hide access code" else "Show access code",
                            )
                        }
                    },
                )
            }
        }

        Section("Advanced", footer = "Only needed for a printer simulator on a computer. A real P1S always uses the standard ports.") {
            Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                Text("Custom ports", modifier = Modifier.weight(1f))
                Switch(customPorts, { customPorts = it })
            }
            if (customPorts) {
                Column(Modifier.padding(start = 16.dp, end = 16.dp, bottom = 16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    val numbers = KeyboardOptions(keyboardType = KeyboardType.Number)
                    OutlinedTextField(mqtt, { mqtt = it }, label = { Text("MQTT") }, placeholder = { Text("8883") }, singleLine = true, keyboardOptions = numbers, modifier = Modifier.fillMaxWidth())
                    OutlinedTextField(ftps, { ftps = it }, label = { Text("File transfer") }, placeholder = { Text("990") }, singleLine = true, keyboardOptions = numbers, modifier = Modifier.fillMaxWidth())
                    OutlinedTextField(camera, { camera = it }, label = { Text("Camera") }, placeholder = { Text("6000") }, singleLine = true, keyboardOptions = numbers, modifier = Modifier.fillMaxWidth())
                }
            }
        }

        error?.let {
            Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(horizontal = 8.dp)) {
                Icon(Icons.Outlined.ErrorOutline, contentDescription = null, tint = MaterialTheme.colorScheme.error)
                Spacer(Modifier.size(8.dp))
                Text(it, color = MaterialTheme.colorScheme.error)
            }
        }

        Button(
            onClick = ::save,
            enabled = listOf(host, serial, code).none { it.isBlank() },
            modifier = Modifier.fillMaxWidth().height(52.dp),
        ) { Text(if (firstRun) "Connect" else "Save and reconnect", fontWeight = FontWeight.SemiBold) }

        if (!firstRun) DeveloperModeHelp()
        Spacer(Modifier.height(8.dp))
    }
}

@Composable
private fun DeveloperModeHelp() {
    var open by rememberSaveable { mutableStateOf(false) }
    Section(null) {
        TextButton(onClick = { open = !open }, modifier = Modifier.padding(horizontal = 4.dp)) {
            Text(if (open) "Hide how to get these details" else "How to get these details")
        }
        if (open) {
            val steps = listOf(
                "On the printer's screen, open Settings, then WLAN, and join your home Wi-Fi if it hasn't yet. The P1S uses 2.4 GHz only; this phone can be on either band of the same router, but not a guest network.",
                "Turn on LAN Only Mode.",
                "Scroll down to Developer Mode, read the notice and turn it on. It only shows once LAN Only Mode is on. Current firmware ignores commands from apps like this one without it.",
                "Switch the printer off and on again. Developer Mode doesn't apply until it restarts.",
                "Copy the IP address and the access code from the WLAN page, and the serial number from Settings, Device.",
            )
            Column(Modifier.padding(start = 16.dp, end = 16.dp, bottom = 16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                steps.forEachIndexed { i, step ->
                    Row {
                        Text("${i + 1}.", fontWeight = FontWeight.SemiBold, modifier = Modifier.widthIn(min = 22.dp))
                        Text(step)
                    }
                }
                Text(
                    "The access code changes every time LAN Only Mode or Developer Mode is switched, so copy it last. While they're on, Bambu Handy and cloud printing are off.",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }
    }
}
