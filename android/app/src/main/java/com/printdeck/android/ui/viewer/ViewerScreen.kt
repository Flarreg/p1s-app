package com.printdeck.android.ui.viewer

import android.content.Intent
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.automirrored.outlined.KeyboardArrowLeft
import androidx.compose.material.icons.automirrored.outlined.KeyboardArrowRight
import androidx.compose.material.icons.outlined.Pause
import androidx.compose.material.icons.outlined.PlayArrow
import androidx.compose.material.icons.outlined.Share
import androidx.compose.material.icons.outlined._3dRotation
import androidx.compose.material.icons.outlined.Visibility
import androidx.compose.material.icons.outlined.VisibilityOff
import androidx.compose.material.icons.automirrored.outlined.List
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Slider
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.core.content.FileProvider
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.printdeck.android.PrintDeckApp
import com.printdeck.android.model.Format
import com.printdeck.android.ui.theme.LocalStatusColors
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import uniffi.p1s_ffi.ModelShape
import uniffi.p1s_ffi.PathLegend
import uniffi.p1s_ffi.PrintPath
import java.io.File

/**
 * The iPad's 3D preview, full screen: the model, or its layers from the
 * slicer's G-code, on the P1S plate. [live] follows the layer printing now.
 */
@Composable
fun ViewerScreen(app: PrintDeckApp, name: String, bytes: ByteArray, plate: UInt, startLayers: Boolean = false, live: Boolean = false, onClose: () -> Unit) {
    BackHandler(onBack = onClose)
    val context = LocalContext.current
    var shape by remember { mutableStateOf<ModelShape?>(null) }
    var path by remember { mutableStateOf<PrintPath?>(null) }
    var loading by remember { mutableStateOf(true) }
    var error by remember { mutableStateOf<String?>(null) }
    // Settings › Print defaults › Sliced files open on; a file with no model always opens on its path.
    var layers by rememberSaveable { mutableStateOf(startLayers || app.prefs.string("pref.viewer.startMode", "model") == "layers") }
    LaunchedEffect(name, plate) {
        loading = true
        try {
            withContext(Dispatchers.Default) {
                val sh = runCatching { uniffi.p1s_ffi.modelShape(name, bytes, plate) }.getOrNull()
                val pa = runCatching { uniffi.p1s_ffi.modelPrintPath(name, bytes, plate) }.getOrNull()
                shape = sh; path = pa
            }
            if (shape == null && path == null) error = "This file has no model or print path to show."
            if (path == null) layers = false else if (shape == null) layers = true
        } catch (e: kotlinx.coroutines.CancellationException) { throw e } catch (e: Exception) { error = app.printer.describe(e) }
        loading = false
    }
    val themeBg = MaterialTheme.colorScheme.background
    val accent = MaterialTheme.colorScheme.primary
    // Settings › Appearance › 3D view background, Grid on the plate and Model color, as on the iPad.
    val look = remember { Triple(app.settings.string(com.printdeck.android.model.SettingKey.viewerBackground),
        app.settings.bool(com.printdeck.android.model.SettingKey.viewerGrid), app.settings.string(com.printdeck.android.model.SettingKey.modelColor)) }
    val bg = when (look.first) { "dark" -> Color(0xFF171717); "light" -> Color(0xFFEDEDED); else -> themeBg }
    val surface = if (bg.luminance() > 0.5f) Color(0xFF202020) else Color(0xFFE8E8E8)
    val grey = if (bg.luminance() > 0.5f) Color(0xFFC7C7C7) else Color(0xFFB8B8B8)
    var viewer by remember { mutableStateOf<GlViewer?>(null) }
    var angleMenu by remember { mutableStateOf(false) }

    Dialog(onDismissRequest = onClose, properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)) {
        Surface(Modifier.fillMaxSize().testTag("viewer.screen"), color = bg) {
            Box(Modifier.fillMaxSize()) {
                AndroidView(factory = { ctx -> GlViewer(ctx).also { v ->
                    v.r.background = floatArrayOf(bg.red, bg.green, bg.blue, 1f)
                    v.r.plateColor = floatArrayOf(surface.red, surface.green, surface.blue, 0.22f)
                    v.r.plateGrid = look.second
                    viewer = v
                } }, modifier = Modifier.fillMaxSize())
                DisposableEffect(Unit) { onDispose { viewer = null } }
                val v = viewer
                LaunchedEffect(v, shape) { v?.queueEvent { v.r.setShape(shape) }; v?.requestRender() }
                LaunchedEffect(v, path) { v?.queueEvent { v.r.setPath(path) }; v?.requestRender() }
                LaunchedEffect(v, layers) { v?.queueEvent { v.r.showPath = layers }; v?.requestRender() }
                LaunchedEffect(v, shape) {
                    val col = when (look.third) {
                        "grey" -> grey
                        "accent" -> accent
                        else -> shape?.colorHex?.let { Format.color(it) }?.let { Color(it) } ?: grey
                    }
                    v?.queueEvent { v.r.meshColor = floatArrayOf(col.red, col.green, col.blue, 1f) }
                    v?.requestRender()
                }

                Column(Modifier.fillMaxSize()) {
                    Row(Modifier.fillMaxWidth().statusBarsPadding().padding(4.dp), verticalAlignment = Alignment.CenterVertically) {
                        IconButton(onClick = onClose) { Icon(Icons.AutoMirrored.Outlined.ArrowBack, "Done") }
                        Text(name.substringBeforeLast(".gcode").substringBeforeLast('.'), style = MaterialTheme.typography.titleMedium, maxLines = 1, modifier = Modifier.weight(1f))
                        Box {
                            IconButton(onClick = { angleMenu = true }) { Icon(Icons.Outlined._3dRotation, "View from") }
                            DropdownMenu(angleMenu, { angleMenu = false }) {
                                DropdownMenuItem({ Text("Reset view") }, onClick = { angleMenu = false; v?.queueEvent { v.r.setAngle(ViewAngle.STANDARD) }; v?.requestRender() })
                                ViewAngle.entries.forEach { a ->
                                    DropdownMenuItem({ Text(a.title) }, onClick = { angleMenu = false; v?.queueEvent { v.r.yaw = a.yaw; v.r.pitch = a.pitch }; v?.requestRender() })
                                }
                            }
                        }
                        IconButton(onClick = {
                            v?.r?.requestShot { bmp ->
                                val dir = File(context.cacheDir, "shared").apply { mkdirs() }
                                val f = File(dir, "printdeck-3d.png")
                                f.outputStream().use { bmp.compress(android.graphics.Bitmap.CompressFormat.PNG, 100, it) }
                                val uri = FileProvider.getUriForFile(context, context.packageName + ".files", f)
                                context.startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).setType("image/png").putExtra(Intent.EXTRA_STREAM, uri)
                                    .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK), "3D view"))
                            }
                            v?.requestRender()
                        }) { Icon(Icons.Outlined.Share, "Share a picture of this view") }
                    }
                    if (shape != null && path != null) {
                        SingleChoiceSegmentedButtonRow(Modifier.padding(horizontal = 16.dp).widthIn(max = 260.dp)) {
                            listOf(false to "Model", true to "Layers").forEachIndexed { i, (l, t) ->
                                SegmentedButton(layers == l, { layers = l }, SegmentedButtonDefaults.itemShape(i, 2), label = { Text(t) }, modifier = Modifier.testTag("viewer.mode.$i"))
                            }
                        }
                    }
                    Spacer(Modifier.weight(1f))
                    when {
                        loading -> Row(Modifier.padding(16.dp), verticalAlignment = Alignment.CenterVertically) {
                            CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp); Spacer(Modifier.width(10.dp)); Text("Reading the file…")
                        }
                        error != null -> Text(error!!, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(16.dp))
                        layers && path != null -> LayerBar(app, path!!, v, live)
                        shape != null -> ModelFacts(shape!!)
                    }
                }
            }
        }
    }
}

@Composable
private fun ModelFacts(s: ModelShape) {
    Row(Modifier.fillMaxWidth().navigationBarsPadding().padding(12.dp), verticalAlignment = Alignment.Bottom) {
        Surface(shape = RoundedCornerShape(12.dp), color = MaterialTheme.colorScheme.surfaceContainerHigh.copy(alpha = 0.9f)) {
            Column(Modifier.padding(horizontal = 12.dp, vertical = 8.dp)) {
                Text("%.1f × %.1f × %.1f mm".format(s.widthMm, s.depthMm, s.heightMm), style = MaterialTheme.typography.bodySmall)
                if (s.sourceTriangles > s.triangleCount.toULong()) Text("Simplified to ${count(s.triangleCount.toLong())} of ${count(s.sourceTriangles.toLong())} triangles",
                    style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
        Spacer(Modifier.weight(1f))
        if (!s.fitsBuildVolume) Surface(shape = RoundedCornerShape(12.dp), color = MaterialTheme.colorScheme.surfaceContainerHigh.copy(alpha = 0.9f)) {
            Text("Bigger than the 256 mm build volume", color = LocalStatusColors.current.orange, style = MaterialTheme.typography.bodySmall,
                modifier = Modifier.padding(horizontal = 12.dp, vertical = 8.dp))
        }
    }
}

private fun count(n: Long) = when { n >= 1_000_000 -> "%.1f million".format(n / 1e6); n >= 10_000 -> "${n / 1000}k"; else -> "%,d".format(n) }

private fun time(seconds: Float): String {
    val m = (seconds / 60).toInt()
    return if (m >= 60) "${m / 60} h ${m % 60} min" else "$m min"
}

/** The layer slider, play, progress through the layer, Live, and the colour key with line types to show and hide. */
@Composable
private fun LayerBar(app: PrintDeckApp, path: PrintPath, v: GlViewer?, live: Boolean) {
    val last = (path.layers.size - 1).coerceAtLeast(0)
    var layer by rememberSaveable { mutableIntStateOf(last) }
    var progress by remember { mutableFloatStateOf(1f) }
    var playing by remember { mutableStateOf(false) }
    com.printdeck.android.ui.BuzzOn(layer) { _, _ -> if (!playing) androidx.compose.ui.hapticfeedback.HapticFeedbackType.SegmentTick else null }
    // The starting choices from Settings › Print defaults › 3D preview, which also reach a preview already open.
    val prefChanges by app.prefs.changes.collectAsStateWithLifecycle()
    var single by rememberSaveable(prefChanges) { mutableStateOf(app.prefs.bool("pref.viewer.singleLayer", false)) }
    var showKey by rememberSaveable { mutableStateOf(false) }
    var coloring by rememberSaveable(prefChanges) { mutableStateOf(when (app.prefs.string("pref.viewer.pathColoring", "features")) {
        "filaments" -> PathColoring.FILAMENTS; "speed" -> PathColoring.SPEED; else -> PathColoring.FEATURES }) }
    val perSecond = remember(prefChanges) { app.prefs.string("pref.viewer.playSpeed", "12").toIntOrNull()?.coerceIn(1, 60) ?: 12 }
    var hidden by remember { mutableStateOf(setOf<Int>()) }
    var following by remember { mutableStateOf(live) }
    val status by app.printer.status.collectAsStateWithLifecycle()
    // The layer printing now, while this file is the job.
    val liveLayer = if (!live) null else status?.layer?.toInt()?.let { n -> path.layers.indexOfLast { it.number.toInt() <= n }.takeIf { it >= 0 } }
    LaunchedEffect(liveLayer, following) { if (following && liveLayer != null) { layer = liveLayer; progress = 1f } }
    LaunchedEffect(playing) {
        if (!playing) return@LaunchedEffect
        if (layer >= last) layer = 0
        while (playing && layer < last) { delay(1000L / perSecond); layer++ }
        playing = false
    }
    LaunchedEffect(hidden) { v?.queueEvent { v.r.setHidden(hidden) }; v?.requestRender() }
    LaunchedEffect(coloring) { v?.queueEvent { v.r.coloring = coloring }; v?.requestRender() }
    LaunchedEffect(layer, progress, single, hidden, v) {
        if (path.layers.isEmpty()) return@LaunchedEffect
        val r = v?.r ?: return@LaunchedEffect
        val start = if (layer == 0) 0 else path.layers[layer - 1].endSegment.toInt()
        val end = path.layers[layer].endSegment.toInt()
        val cut = start + ((end - start) * progress).toInt()
        val only = single
        // Run on the drawing thread, after any change to the hidden line types.
        v.queueEvent {
            val before = r.visibleBefore
            fun vis(seg: Int) = before[seg.coerceIn(0, before.size - 1)]
            r.drawFrom = if (only) vis(start) else 0
            r.drawTo = vis(cut)
        }
        v.requestRender()
    }
    val cur = path.layers.getOrNull(layer.coerceIn(0, last))
    val lastL = path.layers.getOrNull(last)
    val layerText = if (cur == null || lastL == null) "No layers" else buildString {
        append("Layer ${cur.number} of ${lastL.number} · ${"%.2f".format(cur.zMm)} mm")
        if (lastL.endSeconds > 0) append(" · ${time(cur.endSeconds)} of ${time(lastL.endSeconds)}")
    }
    Column(Modifier.fillMaxWidth().navigationBarsPadding()) {
        if (showKey) ColorKey(path, coloring, { coloring = it }, hidden, { hidden = it }, single, { single = it })
        Surface(color = MaterialTheme.colorScheme.surfaceContainerHigh.copy(alpha = 0.94f), shape = RoundedCornerShape(topStart = 16.dp, topEnd = 16.dp)) {
            Column(Modifier.padding(horizontal = 8.dp, vertical = 6.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    IconButton(onClick = { playing = !playing; following = false }) { Icon(if (playing) Icons.Outlined.Pause else Icons.Outlined.PlayArrow, if (playing) "Pause" else "Play through the layers") }
                    IconButton(onClick = { following = false; layer = (layer - 1).coerceAtLeast(0) }, enabled = layer > 0) { Icon(Icons.AutoMirrored.Outlined.KeyboardArrowLeft, "Previous layer") }
                    Slider(layer.toFloat(), { following = false; playing = false; layer = it.toInt(); progress = 1f }, valueRange = 0f..last.coerceAtLeast(1).toFloat(),
                        enabled = last > 0, modifier = Modifier.weight(1f).testTag("viewer.layer"))
                    IconButton(onClick = { following = false; layer = (layer + 1).coerceAtMost(last) }, enabled = layer < last) { Icon(Icons.AutoMirrored.Outlined.KeyboardArrowRight, "Next layer") }
                    IconButton(onClick = { showKey = !showKey }) { Icon(Icons.AutoMirrored.Outlined.List, if (showKey) "Hide the color key" else "Show the color key") }
                }
                Row(Modifier.padding(horizontal = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                    if (liveLayer != null) {
                        val c = if (following) LocalStatusColors.current.red else MaterialTheme.colorScheme.primary
                        Text("Live", color = c, style = MaterialTheme.typography.labelMedium, modifier = Modifier.clip(CircleShape).background(c.copy(alpha = 0.18f))
                            .clickable { following = true }.padding(horizontal = 10.dp, vertical = 4.dp))
                        Spacer(Modifier.width(8.dp))
                    }
                    Text(layerText, style = MaterialTheme.typography.labelMedium, maxLines = 1, modifier = Modifier.weight(1f))
                    Slider(progress, { following = false; progress = it }, modifier = Modifier.width(120.dp))
                }
                Row(Modifier.padding(horizontal = 8.dp)) {
                    TextButton(onClick = { following = false; layer = 0 }) { Text("First layer") }
                    TextButton(onClick = { following = false; layer = last }) { Text("Last layer") }
                }
            }
        }
    }
}

@Composable
private fun ColorKey(path: PrintPath, coloring: PathColoring, setColoring: (PathColoring) -> Unit, hidden: Set<Int>, setHidden: (Set<Int>) -> Unit,
                     single: Boolean, setSingle: (Boolean) -> Unit) {
    val total = path.segmentCount.toDouble().coerceAtLeast(1.0)
    Surface(Modifier.padding(12.dp).widthIn(max = 320.dp).heightIn(max = 420.dp), shape = RoundedCornerShape(16.dp),
        color = MaterialTheme.colorScheme.surfaceContainerHigh.copy(alpha = 0.95f)) {
        Column(Modifier.verticalScroll(rememberScrollState()).padding(12.dp).testTag("viewer.key"), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth()) {
                PathColoring.entries.forEachIndexed { i, c -> SegmentedButton(coloring == c, { setColoring(c) }, SegmentedButtonDefaults.itemShape(i, 3), label = { Text(c.title, maxLines = 1) }) }
            }
            when (coloring) {
                PathColoring.FEATURES -> path.features.forEach { item ->
                    val code = item.code.toInt()
                    val visible = code !in hidden
                    var menu by remember { mutableStateOf(false) }
                    Box {
                        Row(Modifier.fillMaxWidth().clickable { setHidden(if (visible) hidden + code else hidden - code) }.padding(vertical = 4.dp),
                            verticalAlignment = Alignment.CenterVertically) {
                            Icon(if (visible) Icons.Outlined.Visibility else Icons.Outlined.VisibilityOff, if (visible) "Shown" else "Hidden",
                                tint = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.size(18.dp))
                            Spacer(Modifier.width(8.dp))
                            Legend(item, total, if (visible) 1f else 0.4f)
                            TextButton(onClick = { menu = true }) { Text("Only") }
                        }
                        DropdownMenu(menu, { menu = false }) {
                            DropdownMenuItem({ Text("Show only ${item.name}") }, onClick = { menu = false; setHidden(path.features.map { it.code.toInt() }.toSet() - code) })
                            DropdownMenuItem({ Text("Show all line types") }, enabled = hidden.isNotEmpty(), onClick = { menu = false; setHidden(emptySet()) })
                        }
                    }
                }
                PathColoring.FILAMENTS -> path.filaments.forEach { Legend(it, total, 1f) }
                PathColoring.SPEED -> {
                    Row(Modifier.fillMaxWidth().heightIn(min = 10.dp)) {
                        path.speedRamp.forEach { hex -> Box(Modifier.weight(1f).size(height = 10.dp, width = 1.dp).background(Color(Format.color(hex) ?: 0xFF888888.toInt()))) }
                    }
                    Row { Text("${path.speedMinMmS.toInt()} mm/s", style = MaterialTheme.typography.labelSmall); Spacer(Modifier.weight(1f)); Text("${path.speedMaxMmS.toInt()} mm/s", style = MaterialTheme.typography.labelSmall) }
                    Text("Feed rate the slicer set for each line. The slowest and fastest 1% are drawn at the ends.", style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
            val drawing = path.features.sumOf { it.seconds.toDouble() }
            val rest = path.totalSeconds - drawing
            if (drawing > 0 && rest >= 60) Row { Text("Travel, heating and pauses", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.weight(1f)); Text(time(rest.toFloat()), style = MaterialTheme.typography.bodySmall) }
            if (hidden.isNotEmpty() && coloring != PathColoring.FEATURES) Row(verticalAlignment = Alignment.CenterVertically) {
                Text(if (hidden.size == 1) "1 line type hidden" else "${hidden.size} line types hidden", style = MaterialTheme.typography.bodySmall, modifier = Modifier.weight(1f))
                TextButton(onClick = { setHidden(emptySet()) }) { Text("Show all") }
            }
            Row(verticalAlignment = Alignment.CenterVertically) { Text("Only this layer", Modifier.weight(1f)); Switch(single, setSingle) }
            if (path.layerStep > 1u || path.toleranceMm > 0.05f) Text(
                buildString {
                    if (path.layerStep > 1u) append("Every ${path.layerStep} layers drawn, to keep a big print smooth. ")
                    if (path.toleranceMm > 0.05f) append("Lines simplified by up to ${"%.2f".format(path.toleranceMm)} mm.")
                }.trim(), style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

@Composable
private fun Legend(item: PathLegend, total: Double, alpha: Float) {
    Row(Modifier.fillMaxWidth(0.82f), verticalAlignment = Alignment.CenterVertically) {
        Box(Modifier.size(10.dp).clip(CircleShape).background(Color(Format.color(item.colorHex) ?: 0xFF888888.toInt()).copy(alpha = alpha)))
        Spacer(Modifier.width(8.dp))
        Text(item.name, style = MaterialTheme.typography.bodySmall, maxLines = 1, modifier = Modifier.weight(1f), color = MaterialTheme.colorScheme.onSurface.copy(alpha = alpha))
        if (item.seconds >= 30) Text(time(item.seconds), style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        Spacer(Modifier.width(6.dp))
        Text("${(item.segments.toDouble() / total * 100).toInt()}%", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}
