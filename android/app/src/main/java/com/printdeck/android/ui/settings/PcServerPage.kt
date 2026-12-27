package com.printdeck.android.ui.settings

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.os.Build
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.ContentCopy
import androidx.compose.material.icons.outlined.QrCodeScanner
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.printdeck.android.PrintDeckApp
import uniffi.p1s_ffi.ExploreSettings
import com.printdeck.android.model.PcPairing
import com.printdeck.android.model.PcServer
import com.printdeck.android.model.describe
import com.printdeck.android.ui.ConfirmDialog
import com.printdeck.android.ui.ReadingRow
import com.printdeck.android.ui.Section
import com.printdeck.android.ui.theme.LocalStatusColors
import kotlinx.coroutines.launch

/** Settings › PC server: pair with p1s-server, as on the iPad. */
@Composable
fun ColumnScope.PcServerPage(app: PrintDeckApp) {
    val pairing by app.pcServer.pairing.collectAsStateWithLifecycle()
    var health by remember { mutableStateOf<PcServer.Health?>(null) }
    var healthError by remember { mutableStateOf<String?>(null) }
    var showPair by remember { mutableStateOf(false) }
    var confirmUnpair by remember { mutableStateOf(false) }
    var checkRun by remember { mutableStateOf(0) }
    val colors = LocalStatusColors.current
    LaunchedEffect(pairing?.url, checkRun) {
        if (pairing == null) return@LaunchedEffect
        health = null; healthError = null
        try { health = app.pcServer.health() } catch (e: kotlinx.coroutines.CancellationException) { throw e } catch (e: Exception) { healthError = e.message ?: describe(e) }
    }
    val p = pairing
    if (p != null) {
        Section("Paired", modifier = Modifier.testTag("pc.paired")) {
            ReadingRow("Computer", health?.name ?: p.name)
            ReadingRow("Address", p.url.removePrefix("https://"))
            ReadingRow("Certificate", "", trailing = { Text(p.shortFingerprint, fontFamily = FontFamily.Monospace) })
            ReadingRow("Status", "", divider = false, trailing = {
                val h = health
                when {
                    h != null -> Text("Connected, version ${h.version}", color = colors.green)
                    healthError != null -> Text(healthError!!, color = colors.orange, style = MaterialTheme.typography.bodySmall)
                    else -> CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp)
                }
            })
        }
        Section("Work it takes on", footer = if (health?.slicer?.isEmpty() == true) "Install OrcaSlicer or Bambu Studio on the PC and restart p1s-server to slice there."
            else "Models from Explore and the CAD tab are sliced on the PC.") {
            ReadingRow("Failure detection", "Measures camera frames")
            ReadingRow("Slicing", health?.let { h -> if (h.slicer.isEmpty()) "No slicer installed" else if (h.meshProfiles) "${h.slicer}, all files" else "${h.slicer}, 3MF projects" } ?: "–", divider = false)
        }
        Section(null) {
            TextButton(onClick = { checkRun++ }, modifier = Modifier.padding(horizontal = 8.dp)) { Text("Check again") }
            TextButton(onClick = { showPair = true }, modifier = Modifier.padding(horizontal = 8.dp)) { Text("Pair again") }
            TextButton(onClick = { confirmUnpair = true }, modifier = Modifier.padding(horizontal = 8.dp)) { Text("Unpair", color = MaterialTheme.colorScheme.error) }
        }
    } else {
        Section(null, footer = "Optional. A PC running p1s-server takes on slicing and the image work of failure detection. The app does everything on its own without one.") {
            Button(onClick = { showPair = true }, modifier = Modifier.padding(16.dp).testTag("pc.pair")) { Text("Pair with my PC") }
        }
        Section("Set up the PC") {
            Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
                SetupStep(1, "Install p1s-server from the p1s-server-arch download:", "makepkg -si")
                SetupStep(2, "Start it:", "systemctl --user enable --now p1s-server")
                SetupStep(3, "Pair it, then scan the QR code it shows:", "p1s-server pair")
            }
        }
        Text("The connection is encrypted with a certificate made on your PC. The pairing code proves it's your PC before anything is sent, and after pairing this phone accepts no other certificate.",
            style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(horizontal = 4.dp))
    }
    if (showPair) PairDialog(app, onClose = { showPair = false }) { new -> useForSlicing(app, new); checkRun++ }
    if (confirmUnpair) ConfirmDialog("Unpair this PC?", "The phone forgets the PC. To remove the phone on the PC too, run p1s-server unpair there.", "Unpair",
        onConfirm = { unpair(app) }, onDismiss = { confirmUnpair = false })
}

@Composable
private fun SetupStep(n: Int, text: String, command: String) {
    val context = LocalContext.current
    Row(verticalAlignment = Alignment.Top) {
        Text("$n", style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.SemiBold, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.width(18.dp))
        Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Text(text, style = MaterialTheme.typography.bodyMedium)
            Row(Modifier.fillMaxWidth().background(MaterialTheme.colorScheme.surfaceContainerHighest, RoundedCornerShape(8.dp)).padding(start = 10.dp),
                verticalAlignment = Alignment.CenterVertically) {
                Text(command, fontFamily = FontFamily.Monospace, style = MaterialTheme.typography.bodyMedium, maxLines = 1, modifier = Modifier.weight(1f))
                IconButton(onClick = {
                    (context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager).setPrimaryClip(ClipData.newPlainText(command, command))
                }) { Icon(Icons.Outlined.ContentCopy, "Copy $command", Modifier.size(18.dp)) }
            }
        }
    }
}

/** Slicing goes to the paired PC unless another slice server is set up. */
private fun useForSlicing(app: PrintDeckApp, p: PcPairing) {
    val s = app.explore.exploreSettings.value
    val previous = s.slicerUrl ?: ""
    if (previous.isEmpty() || previous.startsWith("https://")) app.explore.save(ExploreSettings(s.thingiverseToken, p.url, app.pcServer.deviceToken))
}

private fun unpair(app: PrintDeckApp) {
    val url = app.pcServer.pairing.value?.url
    app.pcServer.unpair()
    val s = app.explore.exploreSettings.value
    if (url != null && s.slicerUrl == url) app.explore.save(ExploreSettings(s.thingiverseToken, null, null))
}

/**
 * Scan the QR code from `p1s-server pair`, or type the address and code.
 * The scanner is Google's code scanner, which needs no camera permission;
 * it stands in for the iPad's live text scanner.
 */
@Composable
private fun PairDialog(app: PrintDeckApp, onClose: () -> Unit, onPaired: (PcPairing) -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var address by remember { mutableStateOf("") }
    var code by remember { mutableStateOf("") }
    var working by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    val deviceName = remember {
        android.provider.Settings.Global.getString(context.contentResolver, "device_name")?.takeIf { it.isNotBlank() } ?: "${Build.MANUFACTURER} ${Build.MODEL}"
    }
    fun pair(input: String) {
        if (working) return
        working = true; error = null
        scope.launch {
            try { onPaired(app.pcServer.pair(input, address, deviceName)); onClose() }
            catch (e: kotlinx.coroutines.CancellationException) { throw e }
            catch (e: Exception) { error = e.message ?: describe(e) }
            working = false
        }
    }
    val codeOk = code.count { it.isLetterOrDigit() } == 20
    AlertDialog(
        onDismissRequest = onClose,
        title = { Text("Pair with your PC") },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState()).testTag("pc.pairDialog"), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                FilledTonalButton(onClick = {
                    error = null
                    scanQr(context, onCode = { text ->
                        if (text.lowercase().startsWith("p1spair://")) pair(text) else error = "That QR code isn't from p1s-server pair."
                    }, onError = { error = it })
                }, enabled = !working) {
                    Icon(Icons.Outlined.QrCodeScanner, null, Modifier.size(18.dp)); Spacer(Modifier.width(8.dp)); Text("Scan the QR code")
                }
                Text("Run p1s-server pair on the PC; it shows the code in the terminal.", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                Text("Or type them", style = MaterialTheme.typography.titleSmall, modifier = Modifier.padding(top = 4.dp))
                OutlinedTextField(address, { address = it }, label = { Text("Address") }, placeholder = { Text("192.168.1.20:8766") }, singleLine = true,
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri, autoCorrectEnabled = false, imeAction = ImeAction.Next),
                    modifier = Modifier.fillMaxWidth().testTag("pc.address"))
                OutlinedTextField(code, { code = it.uppercase() }, label = { Text("Code") }, placeholder = { Text("XXXXX-XXXXX-XXXXX-XXXXX") }, singleLine = true,
                    textStyle = MaterialTheme.typography.bodyLarge.copy(fontFamily = FontFamily.Monospace),
                    keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Characters, autoCorrectEnabled = false, imeAction = ImeAction.Go),
                    keyboardActions = KeyboardActions(onGo = { if (codeOk) pair(code) }),
                    modifier = Modifier.fillMaxWidth().testTag("pc.code"))
                val e = error
                if (e != null) Text(e, color = LocalStatusColors.current.red, modifier = Modifier.testTag("pc.error"))
                else Text("Both are printed by p1s-server pair. The code works once, for 10 minutes.", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        },
        confirmButton = {
            if (working) CircularProgressIndicator(Modifier.size(22.dp), strokeWidth = 2.dp)
            else TextButton(onClick = { pair(code) }, enabled = codeOk, modifier = Modifier.testTag("pc.pairGo")) { Text("Pair") }
        },
        dismissButton = { TextButton(onClick = onClose) { Text("Cancel") } },
    )
}

private fun scanQr(context: Context, onCode: (String) -> Unit, onError: (String) -> Unit) {
    try {
        val options = com.google.mlkit.vision.codescanner.GmsBarcodeScannerOptions.Builder()
            .setBarcodeFormats(com.google.mlkit.vision.barcode.common.Barcode.FORMAT_QR_CODE)
            .build()
        com.google.mlkit.vision.codescanner.GmsBarcodeScanning.getClient(context, options).startScan()
            .addOnSuccessListener { b -> b.rawValue?.let(onCode) ?: onError("That QR code is empty.") }
            .addOnFailureListener { onError("Couldn't open the scanner: ${it.message ?: it}. Type the address and code instead.") }
    } catch (e: Exception) {
        onError("This phone can't scan codes here. Type the address and code instead.")
    }
}
