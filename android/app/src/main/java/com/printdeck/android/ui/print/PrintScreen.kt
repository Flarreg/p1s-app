package com.printdeck.android.ui.print

import android.graphics.BitmapFactory
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.material.icons.outlined.MoreVert
import androidx.compose.ui.platform.LocalContext
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.outlined.WarningAmber
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.printdeck.android.PrintDeckApp
import com.printdeck.android.model.Format
import com.printdeck.android.model.Incoming
import com.printdeck.android.model.IncomingFile
import com.printdeck.android.model.PrintCost
import com.printdeck.android.model.PrintDefaults
import com.printdeck.android.model.describe
import com.printdeck.android.ui.ConfirmDialog
import com.printdeck.android.ui.Section
import com.printdeck.android.ui.theme.LocalStatusColors
import kotlinx.coroutines.launch
import uniffi.p1s_ffi.CommandResult
import uniffi.p1s_ffi.ConnectionState
import uniffi.p1s_ffi.FilamentMatch
import uniffi.p1s_ffi.PrintPreview
import uniffi.p1s_ffi.PrintRequest
import uniffi.p1s_ffi.Tray

/**
 * A sliced file, ready to print: plate, filament per tray, the options
 * before printing, then the warning gate and the upload. As on the iPad.
 */
@Composable
fun PrintScreen(app: PrintDeckApp, file: IncomingFile, onClose: () -> Unit, onStarted: () -> Unit) {
    val printer = app.printer
    val status by printer.status.collectAsStateWithLifecycle()
    val conn by printer.connection.collectAsStateWithLifecycle()
    val scope = rememberCoroutineScope()
    var preview by remember(file.id) { mutableStateOf<PrintPreview?>(null) }
    var error by remember(file.id) { mutableStateOf<String?>(null) }
    var plate by remember(file.id) { mutableStateOf(1u) }
    var view3d by remember { mutableStateOf(false) }
    val trayChoice = remember(file.id) { mutableStateMapOf<UInt, Int>() }
    val start = remember(file.id) { preferredRequest(app, 1u) }
    var useAms by remember(file.id) { mutableStateOf(start.useAms) }
    var bedLeveling by remember(file.id) { mutableStateOf(start.bedLeveling) }
    var flow by remember(file.id) { mutableStateOf(start.flowCalibration) }
    var vibration by remember(file.id) { mutableStateOf(start.vibrationCalibration) }
    var timelapse by remember(file.id) { mutableStateOf(start.timelapse) }
    var menu by remember { mutableStateOf(false) }
    val context = LocalContext.current
    val spools by app.spools.spools.collectAsStateWithLifecycle()
    val settingsVersion by app.settings.version.collectAsStateWithLifecycle()
    // A file that isn't sliced yet goes to the slice server; a sliced one replaces this one.
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        if (uri == null) return@rememberLauncherForActivityResult
        scope.launch {
            try {
                val f = Incoming.read(context, uri)
                if (Incoming.isSliced(f)) app.incoming.open(f) else error = "${f.name} isn't sliced yet. Open it from Explore to slice it on your slice server."
            } catch (e: kotlinx.coroutines.CancellationException) { throw e } catch (e: Exception) { error = describe(e) }
        }
    }
    var confirm by remember { mutableStateOf(false) }
    val upload by printer.upload.collectAsStateWithLifecycle()
    BackHandler(enabled = upload == null) { onClose() }

    fun applyAuto(p: PrintPreview) {
        trayChoice.clear()
        p.filaments.forEach { f -> trayChoice[f.filament] = f.tray?.toInt() ?: -1 }
    }

    suspend fun load(index: UInt?) {
        try {
            val p = printer.preview(file.bytes, index)
            preview = p
            plate = p.plate
            applyAuto(p)
            error = null
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (e: Exception) {
            error = describe(e)
        }
    }

    LaunchedEffect(file.id) { load(null) }
    // New trays loaded in the AMS: match the filaments again.
    LaunchedEffect(status?.ams?.size) { preview?.let { load(plate) } }

    val trays: List<Tray> = remember(status) {
        val s = status ?: return@remember emptyList()
        s.ams.flatMap { it.trays }.filter { it.loaded } + listOfNotNull(s.externalSpool?.takeIf { it.loaded })
    }
    val name = file.name.removeSuffix(".3mf").removeSuffix(".gcode")

    fun request(p: PrintPreview): PrintRequest {
        val base = uniffi.p1s_ffi.defaultPrintRequest(plate)
        val maxId = p.filaments.maxOfOrNull { it.filament }?.toInt() ?: 0
        return base.copy(
            plate = plate,
            useAms = useAms,
            trays = if (useAms) (0 until maxId).map { i -> trayChoice[(i + 1).toUInt()] ?: -1 } else emptyList(),
            timelapse = timelapse,
            bedLeveling = bedLeveling,
            flowCalibration = flow,
            vibrationCalibration = vibration,
            // First-layer inspection needs the X1's lidar; a P1S has none.
            layerInspect = false,
        )
    }

    fun blocker(p: PrintPreview): String? {
        if (conn !is ConnectionState.Connected) return "Connect to the printer first."
        val s = status
        if (s != null && s.jobActive) return "The printer is busy with ${s.jobName ?: "a job"}."
        if (s?.sdCard == false) return "Insert a microSD card in the printer."
        if (useAms && p.filaments.any { (trayChoice[it.filament] ?: -1) < 0 }) return "Choose a tray for every filament."
        return null
    }

    fun startPrint(p: PrintPreview) {
        scope.launch {
            if (!app.alerts.clearToPrint()) return@launch
            val r = request(p)
            error = null
            // The upload runs in the printer model, so folding the phone
            // or leaving this screen doesn't cut it off halfway.
            printer.printFile(file.bytes, file.name, r) { result, failure ->
                if (result != null) {
                    noteFilamentUse(app, p, r, trayChoice)
                    onStarted()
                } else error = failure
            }
        }
    }

    Column(Modifier.fillMaxSize().statusBarsPadding()) {
        Row(Modifier.padding(horizontal = 4.dp, vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
            IconButton(onClick = onClose, enabled = upload == null) { Icon(Icons.AutoMirrored.Outlined.ArrowBack, contentDescription = "Back") }
            Text("Print a file", style = MaterialTheme.typography.titleLarge, modifier = Modifier.weight(1f))
            if (preview != null) {
                TextButton(onClick = { picker.launch(arrayOf("*/*")) }, enabled = upload == null, modifier = Modifier.testTag("print.another")) {
                    Text("Choose another")
                }
                Box {
                    IconButton(onClick = { menu = true }, enabled = upload == null, modifier = Modifier.testTag("print.save")) {
                        Icon(Icons.Outlined.MoreVert, contentDescription = "Save")
                    }
                    DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                        DropdownMenuItem(text = { Text("Save to library") }, onClick = {
                            menu = false
                            app.library.add(file.bytes, name)
                        }, modifier = Modifier.testTag("print.saveLibrary"))
                        DropdownMenuItem(text = { Text("Add to print queue") }, onClick = {
                            menu = false
                            val pv = preview
                            app.library.add(file.bytes, name)?.let { saved -> if (pv != null) app.library.enqueue(saved, request(pv), 1u) }
                        }, modifier = Modifier.testTag("print.addQueue"))
                    }
                }
            }
        }
        val p = preview
        if (p == null) {
            Column(Modifier.fillMaxSize().padding(24.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(12.dp, Alignment.CenterVertically)) {
                if (error != null) {
                    Text(error ?: "", color = MaterialTheme.colorScheme.error)
                    TextButton(onClick = onClose) { Text("Choose another file") }
                } else {
                    CircularProgressIndicator()
                    Text("Reading $name…")
                }
            }
            return@Column
        }
        val info = p.plates.firstOrNull { it.index == plate }
        Column(
            Modifier.weight(1f).verticalScroll(rememberScrollState()).padding(horizontal = 16.dp, vertical = 8.dp),
            verticalArrangement = Arrangement.spacedBy(20.dp),
        ) {
            Row(horizontalArrangement = Arrangement.spacedBy(16.dp)) {
                val thumb = remember(file.id, plate, info?.thumbnailPng?.size) {
                    info?.thumbnailPng?.let { runCatching { BitmapFactory.decodeByteArray(it, 0, it.size)?.asImageBitmap() }.getOrNull() }
                }
                Box(Modifier.size(112.dp).clip(RoundedCornerShape(16.dp)).background(MaterialTheme.colorScheme.surfaceContainerHigh), contentAlignment = Alignment.Center) {
                    if (thumb != null) Image(thumb, contentDescription = "Picture of plate $plate", modifier = Modifier.fillMaxSize())
                }
                Column(verticalArrangement = Arrangement.spacedBy(4.dp), modifier = Modifier.weight(1f)) {
                    Text(name, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold, maxLines = 2, overflow = TextOverflow.Ellipsis)
                    p.slicer?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant) }
                    val cost = remember(info, settingsVersion) { PrintCost.estimate(app.settings, info?.weightGrams?.toDouble(), info?.printMinutes) }
                    Text(
                        listOfNotNull(Format.duration(info?.printMinutes), info?.weightGrams?.let { "%.0f g".format(it) }, cost?.let { PrintCost.text(it) }).joinToString(" · "),
                        style = MaterialTheme.typography.bodyMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    info?.objects?.takeIf { it.isNotEmpty() }?.let { o ->
                        Text(o.take(4).joinToString(", ") + if (o.size > 4) " +${o.size - 4}" else "", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 2)
                    }
                    TextButton(onClick = { view3d = true }, contentPadding = androidx.compose.foundation.layout.PaddingValues(0.dp), modifier = Modifier.testTag("print.view3d")) { Text("View in 3D") }
                }
            }
            if (view3d) com.printdeck.android.ui.viewer.ViewerScreen(app, file.name, file.bytes, plate) { view3d = false }

            val sliced = p.plates.filter { it.sliced }
            if (sliced.size > 1) {
                Section("Plate") {
                    SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth().padding(16.dp)) {
                        sliced.forEachIndexed { i, pl ->
                            SegmentedButton(
                                selected = plate == pl.index,
                                onClick = { plate = pl.index; scope.launch { load(pl.index) } },
                                shape = SegmentedButtonDefaults.itemShape(i, sliced.size),
                                label = { Text("Plate ${pl.index}") },
                            )
                        }
                    }
                }
            }

            val missing = useAms && p.filaments.any { (trayChoice[it.filament] ?: -1) < 0 }
            Section("Filament", footer = if (missing) "Choose a tray for every filament, or load the missing filament in the AMS." else null) {
                SwitchRow("Use the AMS", useAms) { useAms = it }
                if (useAms) {
                    p.filaments.forEach { f ->
                        val chosen = trayChoice[f.filament] ?: -1
                        val spool = spools.firstOrNull { it.tray.toInt() == chosen }
                        val low = f.grams?.let { g -> spool?.takeIf { app.spools.enabled && it.gramsLeft < g } }
                        FilamentRow(f, trays, chosen, lowLeft = low?.gramsLeft) { trayChoice[f.filament] = it }
                    }
                } else {
                    Text("Prints from the external spool.", modifier = Modifier.padding(16.dp), color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }

            Section("Before printing") {
                SwitchRow("Auto bed leveling", bedLeveling) { bedLeveling = it }
                SwitchRow("Flow dynamics calibration", flow) { flow = it }
                SwitchRow("Vibration compensation", vibration) { vibration = it }
                SwitchRow("Timelapse", timelapse) { timelapse = it }
            }
        }

        // Print stays in view at the bottom, however far the options scroll.
        Surface(color = MaterialTheme.colorScheme.surfaceContainer) {
            Column(Modifier.fillMaxWidth().padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                val u = upload
                if (u != null) {
                    Text(if (u < 1f) "Uploading to the printer · ${(u * 100).toInt()}%" else "Starting the print", style = MaterialTheme.typography.titleSmall)
                    LinearProgressIndicator(progress = { u }, modifier = Modifier.fillMaxWidth(), drawStopIndicator = {})
                } else {
                    val why = blocker(p)
                    Button(onClick = { confirm = true }, enabled = why == null, modifier = Modifier.fillMaxWidth().heightIn(min = 52.dp).testTag("print.start")) {
                        Text("Print", fontWeight = FontWeight.SemiBold)
                    }
                    why?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant) }
                }
                error?.let { e ->
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(e, color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodyMedium, modifier = Modifier.weight(1f))
                        TextButton(onClick = { confirm = true }) { Text("Try again") }
                    }
                }
            }
        }
    }

    if (confirm) {
        val minutes = preview?.plates?.firstOrNull { it.index == plate }?.printMinutes
        ConfirmDialog(
            title = "Print plate $plate (${Format.duration(minutes)})?",
            message = "Check the plate is clear and it's the right plate type for this print.",
            confirm = "Upload and print",
            destructive = false,
            onConfirm = { preview?.let { startPrint(it) } },
            onDismiss = { confirm = false },
        )
    }
}

@Composable
private fun SwitchRow(title: String, on: Boolean, set: (Boolean) -> Unit) {
    Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(title, modifier = Modifier.weight(1f))
        Switch(on, set)
    }
}

/** The print options a new print starts with: Settings › Print defaults. */
fun preferredRequest(app: PrintDeckApp, plate: UInt): PrintRequest = PrintDefaults.request(app.settings, plate)

/** Grams per tray for the roll counts, from the slicer's figures. */
fun noteFilamentUse(app: PrintDeckApp, p: PrintPreview, r: PrintRequest, choice: Map<UInt, Int>) {
    val grams = mutableMapOf<UInt, Double>()
    for (f in p.filaments) {
        val g = f.grams ?: continue
        val tray = if (r.useAms) (choice[f.filament]?.takeIf { it >= 0 } ?: continue).toUInt() else 254u
        grams[tray] = (grams[tray] ?: 0.0) + g
    }
    app.spools.noteStart(grams)
}

fun trayName(t: Tray): String {
    val i = t.index.toInt()
    val slot = if (i == 254) "External" else "AMS ${i / 4 + 1} · slot ${i % 4 + 1}"
    return "$slot: ${t.name ?: t.material ?: "Filament"}"
}

@Composable
private fun Swatch(hex: String?, size: Int = 22) {
    val c = Format.color(hex)?.let { Color(it) } ?: MaterialTheme.colorScheme.surfaceVariant
    Box(Modifier.size(size.dp).clip(CircleShape).background(c).border(1.dp, MaterialTheme.colorScheme.outline, CircleShape))
}

@Composable
private fun FilamentRow(f: FilamentMatch, trays: List<Tray>, chosen: Int, lowLeft: Double? = null, choose: (Int) -> Unit) {
    var open by remember { mutableStateOf(false) }
    val tray = trays.firstOrNull { it.index.toInt() == chosen }
    Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
        Swatch(f.colorHex)
        Spacer(Modifier.width(12.dp))
        Column(Modifier.weight(1f)) {
            Text(f.material, fontWeight = FontWeight.Medium)
            f.grams?.let { Text("%.1f g".format(it), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant) }
            lowLeft?.let { Text("About ${it.toInt()} g left on that roll", style = MaterialTheme.typography.bodySmall, color = LocalStatusColors.current.orange) }
        }
        Box {
            TextButton(onClick = { open = true }) {
                if (tray != null) { Swatch(tray.colorHex, 16); Spacer(Modifier.width(6.dp)) }
                Text(
                    tray?.let { trayName(it) } ?: "Choose tray",
                    color = if (tray == null) LocalStatusColors.current.red else MaterialTheme.colorScheme.onSurface,
                    maxLines = 1, overflow = TextOverflow.Ellipsis,
                )
                if (tray != null && tray.material?.uppercase() != f.material.uppercase()) {
                    Spacer(Modifier.width(4.dp))
                    Icon(Icons.Outlined.WarningAmber, contentDescription = "Different material", tint = LocalStatusColors.current.orange, modifier = Modifier.size(18.dp))
                }
            }
            DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
                trays.forEach { t ->
                    DropdownMenuItem(
                        text = { Text(trayName(t)) },
                        leadingIcon = { Swatch(t.colorHex, 16) },
                        onClick = { open = false; choose(t.index.toInt()) },
                    )
                }
                if (trays.isEmpty()) DropdownMenuItem(text = { Text("No filament loaded") }, onClick = { open = false }, enabled = false)
            }
        }
    }
}
