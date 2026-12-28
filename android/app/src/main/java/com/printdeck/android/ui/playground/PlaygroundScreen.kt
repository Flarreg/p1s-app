package com.printdeck.android.ui.playground

import android.content.Context
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.net.Uri
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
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
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.printdeck.android.PrintDeckApp
import com.printdeck.android.model.Format
import com.printdeck.android.model.GreyPicture
import com.printdeck.android.model.IncomingFile
import com.printdeck.android.model.MakeFilament
import com.printdeck.android.model.PlaygroundRunner
import com.printdeck.android.model.PlaygroundRunner.Companion.pathSteps
import com.printdeck.android.model.SettingKey
import com.printdeck.android.ui.CommandStatus
import com.printdeck.android.ui.ConfirmDialog
import com.printdeck.android.ui.Section
import com.printdeck.android.ui.sending
import com.printdeck.android.ui.settings.Scaffoldish
import com.printdeck.android.ui.theme.LocalStatusColors
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import uniffi.p1s_ffi.BedPoint
import uniffi.p1s_ffi.ConnectionState
import uniffi.p1s_ffi.MadePrint
import kotlin.math.atan2

private enum class Tool(val title: String, val detail: String) {
    OUTLINE("Trace an outline", "Check a model fits before printing it"),
    DRAW("Draw in the air", "Sketch, and the toolhead traces it"),
    TEXT("Write text", "Type a word and it writes it out"),
    ETCH("Two-dial sketch", "Two dials steer the toolhead"),
    TILT("Tilt to steer", "Tilt the phone to move the toolhead"),
    SPIRO("Spirograph", "Loops and spirals"),
    GHOST("Ghost replay", "Replays a layer of a past print"),
    SPEED("Speed run", "Laps at top speed"),
    SHAKE("Shake test", "Find the speeds where the printer rattles"),
    MUSIC("Motor music", "Play a song on the motors"),
    DRAW_PRINT("Draw and print", "Your drawing, printed as raised lines"),
    LITHOPHANE("Photo lithophane", "A photo that shows when held to the light"),
    IMAGE_PRINT("Quick image print", "Any picture as a fast, light print");

    companion object {
        val AIR = listOf(OUTLINE, DRAW, TEXT, ETCH, TILT, SPIRO, GHOST, SPEED, SHAKE, MUSIC)
        val MAKE = listOf(DRAW_PRINT, LITHOPHANE, IMAGE_PRINT)
    }
}

/** The Playground: moves in the air with no filament, and quick prints made on the phone, as on the iPad. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun PlaygroundScreen(app: PrintDeckApp, onClose: () -> Unit) {
    val runner = remember { PlaygroundRunner(app.printer) }
    var tool by rememberSaveable { mutableStateOf<String?>(null) }
    val status by app.printer.status.collectAsStateWithLifecycle()
    val printing = status?.jobActive == true
    LaunchedEffect(printing) { if (printing) runner.stop() }
    DisposableEffect(Unit) { onDispose { runner.stop() } }
    Dialog(onDismissRequest = { runner.stop(); onClose() }, properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)) {
        BackHandler { if (tool != null) tool = null else { runner.stop(); onClose() } }
        Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
            Column(Modifier.fillMaxSize()) {
                Box(Modifier.weight(1f)) {
                    val t = tool?.let { Tool.valueOf(it) }
                    if (t == null) Scaffoldish("Playground", { runner.stop(); onClose() }) {
                        Column(Modifier.testTag("playground.screen"), verticalArrangement = Arrangement.spacedBy(20.dp)) {
                            if (printing) Text("The Playground is off while a print is running, so nothing here can get in its way.", color = MaterialTheme.colorScheme.onSurfaceVariant)
                            listOf("In the air, no filament" to Tool.AIR, "Make a print" to Tool.MAKE).forEach { (title, tools) ->
                                Text(title, style = MaterialTheme.typography.titleMedium)
                                FlowRow(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalArrangement = Arrangement.spacedBy(10.dp), maxItemsInEachRow = 2) {
                                    tools.forEach { tl ->
                                        Surface(shape = RoundedCornerShape(14.dp), color = MaterialTheme.colorScheme.surfaceContainerHigh,
                                            modifier = Modifier.weight(1f).clickable(enabled = !printing) { tool = tl.name }.testTag("playground.${tl.name.lowercase()}")) {
                                            Column(Modifier.padding(14.dp).heightIn(min = 84.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                                                Text(tl.title, fontWeight = FontWeight.SemiBold)
                                                Text(tl.detail, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 2)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    } else Scaffoldish(t.title, { tool = null }) {
                        Column(Modifier.testTag("tool.${t.name.lowercase()}"), verticalArrangement = Arrangement.spacedBy(16.dp)) {
                            if (t in Tool.AIR) Readiness(app)
                            when (t) {
                                Tool.OUTLINE -> OutlineTool(app)
                                Tool.DRAW -> DrawTool(app, runner)
                                Tool.TEXT -> TextTool(app, runner)
                                Tool.ETCH -> EtchTool(app)
                                Tool.TILT -> TiltTool(app)
                                Tool.SPIRO -> SpiroTool(app, runner)
                                Tool.GHOST -> GhostTool(app, runner)
                                Tool.SPEED -> SpeedTool(app, runner)
                                Tool.SHAKE -> ShakeTool(app, runner)
                                Tool.MUSIC -> MusicTool(app, runner)
                                Tool.DRAW_PRINT -> DrawPrintTool(app) { runner.stop(); onClose() }
                                Tool.LITHOPHANE -> PictureTool(app, lithophane = true) { runner.stop(); onClose() }
                                Tool.IMAGE_PRINT -> PictureTool(app, lithophane = false) { runner.stop(); onClose() }
                            }
                        }
                    }
                }
                RunnerBar(runner)
            }
        }
    }
}

private val PrintDeckApp.ready: Boolean
    get() = printer.connection.value is ConnectionState.Connected && printer.status.value?.jobActive != true && printer.homed.value

private fun PrintDeckApp.blocker(): String? = when {
    printer.connection.value !is ConnectionState.Connected -> "Connect to the printer first."
    printer.status.value?.jobActive == true -> "Wait for the print to finish first."
    !printer.homed.value -> "Home the printer first, on the Playground screen."
    else -> null
}

private val PrintDeckApp.lift get() = settings.double(SettingKey.traceLift).toFloat()
private val PrintDeckApp.traceSpeed get() = settings.double(SettingKey.traceSpeed)

/** Why the tools are off, when they are. */
@Composable
private fun Readiness(app: PrintDeckApp) {
    val conn by app.printer.connection.collectAsStateWithLifecycle()
    val s by app.printer.status.collectAsStateWithLifecycle()
    val homed by app.printer.homed.collectAsStateWithLifecycle()
    when {
        conn !is ConnectionState.Connected -> Text("Not connected to the printer.", color = MaterialTheme.colorScheme.onSurfaceVariant)
        s?.jobActive == true -> Text("Off while a print is loaded.", color = MaterialTheme.colorScheme.onSurfaceVariant)
        !homed -> Row(verticalAlignment = Alignment.CenterVertically) {
            Text("Home the printer first.", color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.weight(1f))
            Button(onClick = { app.printer.home() }, enabled = !sending(app, "home"), modifier = Modifier.testTag("playground.home")) { Text("Home now") }
        }
    }
}

@Composable
private fun RunnerBar(runner: PlaygroundRunner) {
    val running by runner.running.collectAsStateWithLifecycle()
    if (!running) return
    val label by runner.label.collectAsStateWithLifecycle()
    val done by runner.done.collectAsStateWithLifecycle()
    val total by runner.total.collectAsStateWithLifecycle()
    Surface(color = MaterialTheme.colorScheme.surfaceContainerHighest) {
        Column(Modifier.fillMaxWidth().navigationBarsPadding().padding(horizontal = 16.dp, vertical = 10.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    LinearProgressIndicator(progress = { done.toFloat() / total.coerceAtLeast(1) }, modifier = Modifier.fillMaxWidth())
                    Text(label ?: "", style = MaterialTheme.typography.bodyMedium, maxLines = 1, modifier = Modifier.padding(top = 4.dp))
                }
                Spacer(Modifier.width(12.dp))
                Button(onClick = { runner.stop() }, colors = androidx.compose.material3.ButtonDefaults.buttonColors(containerColor = LocalStatusColors.current.red),
                    modifier = Modifier.testTag("playground.stop")) { Text("Stop") }
            }
            Text("Stop lets the last bit already sent finish, a second or two.", style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

/** The start button every air tool uses: asks first, then hands the path to the runner. */
@Composable
private fun Start(app: PrintDeckApp, runner: PlaygroundRunner, title: String, detail: String, enabled: Boolean = true, steps: () -> List<PlaygroundRunner.Step>) {
    val running by runner.running.collectAsStateWithLifecycle()
    app.printer.homed.collectAsStateWithLifecycle().value
    app.printer.status.collectAsStateWithLifecycle().value
    var confirm by remember { mutableStateOf(false) }
    val can = enabled && app.ready && !running
    Column(horizontalAlignment = Alignment.CenterHorizontally, modifier = Modifier.fillMaxWidth()) {
        Button(onClick = { confirm = true }, enabled = can, modifier = Modifier.fillMaxWidth().testTag("playground.start")) { Text(title) }
        if (!can) (if (running) "Running. Stop is at the bottom of the screen." else app.blocker())?.let {
            Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
    if (confirm) ConfirmDialog("$title?", "$detail Keep hands out of the printer. Stop is at the bottom of the screen.", "Start", destructive = false,
        onConfirm = { runner.run(title, steps()) }, onDismiss = { confirm = false })
}

/** The 256 × 256 mm bed from above, with a path on it. Y points to the back. */
@Composable
private fun BedCanvas(path: List<BedPoint>, modifier: Modifier = Modifier, live: List<Offset> = emptyList(), strokes: List<List<BedPoint>> = emptyList(), strokeMm: Float? = null) {
    val accent = MaterialTheme.colorScheme.primary
    val faint = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.06f)
    Canvas(modifier.fillMaxWidth().aspectRatio(1f)) {
        val s = size.minDimension
        val ox = (size.width - s) / 2; val oy = (size.height - s) / 2
        drawRoundRect(faint, Offset(ox, oy), Size(s, s), androidx.compose.ui.geometry.CornerRadius(8.dp.toPx()))
        for (i in 1 until 8) {
            val t = s * i / 8
            drawLine(faint, Offset(ox + t, oy), Offset(ox + t, oy + s))
            drawLine(faint, Offset(ox, oy + t), Offset(ox + s, oy + t))
        }
        fun p(b: BedPoint) = Offset(ox + b.x / 256f * s, oy + s - b.y / 256f * s)
        val width = strokeMm?.let { maxOf(1.5f, it / 256f * s) } ?: 2.5.dp.toPx()
        fun drawPts(pts: List<Offset>, c: Color) {
            if (pts.size < 2) return
            val path2 = androidx.compose.ui.graphics.Path().apply { moveTo(pts[0].x, pts[0].y); pts.drop(1).forEach { lineTo(it.x, it.y) } }
            drawPath(path2, c, style = Stroke(width, cap = StrokeCap.Round, join = StrokeJoin.Round))
        }
        drawPts(path.map(::p), accent)
        strokes.forEach { drawPts(it.map(::p), accent) }
        drawPts(live, accent.copy(alpha = 0.6f))
    }
}

/** Finger strokes on a bed canvas, turned into bed millimetres. */
@Composable
private fun DrawingBed(strokes: List<List<BedPoint>>, onStroke: (List<BedPoint>) -> Unit, strokeMm: Float? = null, testTag: String) {
    val live = remember { mutableStateListOf<Offset>() }
    BoxWithConstraints(Modifier.fillMaxWidth().aspectRatio(1f).testTag(testTag)) {
        val wPx = constraints.maxWidth.toFloat(); val hPx = constraints.maxHeight.toFloat()
        val s = minOf(wPx, hPx); val ox = (wPx - s) / 2; val oy = (hPx - s) / 2
        BedCanvas(emptyList(), Modifier.pointerInput(Unit) {
            detectDragGestures(
                onDragStart = { live.clear(); live.add(it) },
                onDrag = { change, _ -> live.add(change.position) },
                onDragEnd = {
                    val pts = live.filter { it.x in ox..(ox + s) && it.y in oy..(oy + s) }
                        .map { BedPoint((it.x - ox) / s * 256f, (oy + s - it.y) / s * 256f) }
                    if (pts.size >= 2) onStroke(pts)
                    live.clear()
                },
            )
        }, live = live, strokes = strokes, strokeMm = strokeMm)
    }
}

@Composable
private fun ModelChooser(app: PrintDeckApp, chosen: String?, choose: (String?) -> Unit, label: String) {
    val models by app.library.models.collectAsStateWithLifecycle()
    var open by remember { mutableStateOf(false) }
    Box {
        Row(Modifier.fillMaxWidth().clickable { open = true }.padding(vertical = 12.dp)) {
            Text(label, Modifier.weight(1f))
            Text(models.firstOrNull { it.id == chosen }?.name ?: "Choose…", color = MaterialTheme.colorScheme.primary, maxLines = 1)
        }
        DropdownMenu(open, { open = false }) {
            if (models.isEmpty()) DropdownMenuItem({ Text("Save a sliced model to the Library first") }, onClick = { open = false }, enabled = false)
            models.forEach { m -> DropdownMenuItem({ Text(m.name) }, onClick = { open = false; choose(m.id) }) }
        }
    }
}

@Composable
private fun LabeledSlider(title: String, value: Float, range: ClosedFloatingPointRange<Float>, steps: Int = 0, shown: String, set: (Float) -> Unit) {
    Column {
        Row { Text(title, Modifier.weight(1f)); Text(shown, color = MaterialTheme.colorScheme.onSurfaceVariant) }
        Slider(value, set, valueRange = range, steps = steps)
    }
}

@Composable
private fun Note(text: String) = Text(text, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)

// MARK: Air tools

@Composable
private fun OutlineTool(app: PrintDeckApp) {
    val scope = rememberCoroutineScope()
    var modelId by rememberSaveable { mutableStateOf<String?>(null) }
    var plates by remember { mutableStateOf<List<uniffi.p1s_ffi.PlateParts>>(emptyList()) }
    var plate by remember { mutableStateOf(1u) }
    var message by remember { mutableStateOf<String?>(null) }
    var confirm by remember { mutableStateOf(false) }
    LaunchedEffect(modelId) {
        plates = emptyList(); message = null
        val m = app.library.models.value.firstOrNull { it.id == modelId } ?: return@LaunchedEffect
        val data = app.library.data(m) ?: return@LaunchedEffect
        try {
            plates = withContext(Dispatchers.Default) { uniffi.p1s_ffi.jobParts(data) }
            plate = plates.firstOrNull()?.plate ?: 1u
            if (plates.all { uniffi.p1s_ffi.footprintPath(it.parts, 2f).isEmpty() }) message = "This file doesn't say where its parts sit on the plate."
        } catch (e: kotlinx.coroutines.CancellationException) { throw e } catch (e: Exception) {
            message = "This file isn't sliced, so there's no plate layout to trace."
        }
    }
    val outline = remember(plates, plate) { plates.firstOrNull { it.plate == plate }?.parts?.let { uniffi.p1s_ffi.footprintPath(it, 2f) } ?: emptyList() }
    ModelChooser(app, modelId, { modelId = it }, "Model")
    if (plates.size > 1) Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) { plates.forEach { p -> OutlinedButton(onClick = { plate = p.plate }) { Text("Plate ${p.plate}") } } }
    message?.let { Note(it) }
    Note("Traces a rectangle 2 mm outside every part on the plate, so you can see it fits and clears clips or the plate's edge. Sliced files only.")
    Box(contentAlignment = Alignment.Center) {
        BedCanvas(outline)
        if (outline.isEmpty()) Text(if (modelId == null) "Choose a sliced model to see its outline here." else "No outline for this plate.",
            color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(24.dp))
    }
    CommandStatus(app, "trace")
    app.printer.homed.collectAsStateWithLifecycle().value
    Button(onClick = { confirm = true }, enabled = app.ready && outline.isNotEmpty() && !sending(app, "trace"), modifier = Modifier.fillMaxWidth()) { Text("Trace the outline") }
    if (confirm) ConfirmDialog("Trace this outline?", "The bed lowers ${app.lift.toInt()} mm, then the nozzle moves around the outline with no filament. Keep hands out of the printer.",
        "Trace it", destructive = false, onConfirm = {
            val pts = outline; val lift = app.lift; val feed = PlaygroundRunner.feed(app.traceSpeed)
            app.printer.perform("Trace outline", key = "trace", then = { app.printer.noteMove(dz = lift.toDouble(), x = pts.last().x.toDouble(), y = pts.last().y.toDouble()) }) { it.tracePath(pts, lift, feed) }
        }, onDismiss = { confirm = false })
}

@Composable
private fun DrawTool(app: PrintDeckApp, runner: PlaygroundRunner) {
    val strokes = remember { mutableStateListOf<List<BedPoint>>() }
    var cleared by remember { mutableStateOf<List<List<BedPoint>>?>(null) }
    val max = remember { uniffi.p1s_ffi.printerTravel().maxPathPoints }
    val path = remember(strokes.toList()) { if (strokes.isEmpty()) emptyList() else uniffi.p1s_ffi.simplifyPath(strokes.flatten(), max) }
    DrawingBed(strokes, { strokes.add(it); cleared = null }, testTag = "draw.bed")
    Row(verticalAlignment = Alignment.CenterVertically) {
        val c = cleared
        if (strokes.isEmpty() && c != null) TextButton(onClick = { strokes.addAll(c); cleared = null }) { Text("Undo clear") }
        else TextButton(onClick = { strokes.removeAt(strokes.lastIndex) }, enabled = strokes.isNotEmpty()) { Text("Undo stroke") }
        TextButton(onClick = { cleared = strokes.toList(); strokes.clear() }, enabled = strokes.isNotEmpty()) { Text("Clear", color = MaterialTheme.colorScheme.error) }
        Spacer(Modifier.weight(1f))
        Text("${path.size} points", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
    Note("Draw on the bed with your finger. The toolhead follows it above the plate with no filament, simplified to at most $max points.")
    Start(app, runner, "Trace the drawing", "The bed lowers ${app.lift.toInt()} mm, then the toolhead traces your drawing with no filament.", path.size >= 2) {
        pathSteps(path, app.lift, app.traceSpeed)
    }
}

@Composable
private fun TextTool(app: PrintDeckApp, runner: PlaygroundRunner) {
    var text by rememberSaveable { mutableStateOf("Hello") }
    var width by rememberSaveable { mutableFloatStateOf(120f) }
    val path = remember(text, width) { PlaygroundRunner.textPath(text, width.toDouble()) }
    OutlinedTextField(text, { text = it }, label = { Text("Text") }, singleLine = true, modifier = Modifier.fillMaxWidth().testTag("text.field"))
    LabeledSlider("Width", width, 30f..220f, 37, "${width.toInt()} mm") { width = it }
    Note("Letter outlines in the air, with no filament. Short words work best.")
    Box(contentAlignment = Alignment.Center) {
        BedCanvas(path)
        if (path.size < 2) Text("Type some text to see it here.", color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
    Start(app, runner, "Write it", "The bed lowers ${app.lift.toInt()} mm, then the toolhead writes “$text”.", path.size >= 2) { pathSteps(path, app.lift, app.traceSpeed) }
}

@Composable
private fun EtchTool(app: PrintDeckApp) {
    var armed by remember { mutableStateOf(false) }
    var pendingX by remember { mutableStateOf(0.0) }
    var pendingY by remember { mutableStateOf(0.0) }
    app.printer.homed.collectAsStateWithLifecycle().value
    val moving = sending(app, "move")
    DisposableEffect(Unit) { onDispose { armed = false } }
    fun nudge(x: Double, y: Double) {
        pendingX += x; pendingY += y
        if (moving || (kotlin.math.abs(pendingX) < 1 && kotlin.math.abs(pendingY) < 1)) return
        val dx = Math.round(pendingX).toFloat(); val dy = Math.round(pendingY).toFloat()
        pendingX -= dx; pendingY -= dy
        app.printer.perform("Move", key = "move") { it.jogAt(dx, dy, 0f, 3000u) }
    }
    Row(verticalAlignment = Alignment.CenterVertically) {
        Text("Dials move the toolhead", Modifier.weight(1f))
        Switch(armed, { armed = it }, enabled = app.ready, modifier = Modifier.testTag("etch.arm"))
    }
    Note("Turn this on, then turn the dials: left for left and right, right for front and back. 10° is 1 mm. Turn it off and the dials do nothing.")
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceEvenly) {
        Dial("Left · Right", armed && app.ready, "etch.dial.x") { nudge(it / 10, 0.0) }
        Dial("Front · Back", armed && app.ready, "etch.dial.y") { nudge(0.0, it / 10) }
    }
    CommandStatus(app, "move", idle = app.blocker() ?: if (armed) "Turn a dial to move the toolhead." else "Turn on Dials move the toolhead first.")
}

@Composable
private fun Dial(title: String, enabled: Boolean, tag: String, turned: (Double) -> Unit) {
    var angle by remember { mutableFloatStateOf(0f) }
    var last by remember { mutableStateOf<Double?>(null) }
    val accent = MaterialTheme.colorScheme.primary
    val faint = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.08f)
    Column(horizontalAlignment = Alignment.CenterHorizontally) {
        Canvas(Modifier.size(140.dp).testTag(tag).pointerInput(enabled) {
            if (!enabled) return@pointerInput
            detectDragGestures(onDragEnd = { last = null }, onDragCancel = { last = null }) { change, _ ->
                val c = Offset(size.width / 2f, size.height / 2f)
                val a = Math.toDegrees(atan2((change.position.y - c.y).toDouble(), (change.position.x - c.x).toDouble()))
                last?.let { l -> var d = a - l; if (d > 180) d -= 360; if (d < -180) d += 360; angle += d.toFloat(); turned(d) }
                last = a
            }
        }) {
            drawCircle(faint)
            val r = size.minDimension / 2
            val rad = Math.toRadians(angle.toDouble() - 90)
            val end = Offset(center.x + (r * 0.75f * kotlin.math.cos(rad)).toFloat(), center.y + (r * 0.75f * kotlin.math.sin(rad)).toFloat())
            val start = Offset(center.x + (r * 0.35f * kotlin.math.cos(rad)).toFloat(), center.y + (r * 0.35f * kotlin.math.sin(rad)).toFloat())
            drawLine(if (enabled) accent else accent.copy(alpha = 0.4f), start, end, strokeWidth = 6.dp.toPx(), cap = StrokeCap.Round)
        }
        Text(title, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

/** Steering by tilt, with the phone's gravity sensor where the iPad uses Core Motion. */
@Composable
private fun TiltTool(app: PrintDeckApp) {
    val context = LocalContext.current
    val sm = remember { context.getSystemService(Context.SENSOR_SERVICE) as SensorManager }
    val sensor = remember { sm.getDefaultSensor(Sensor.TYPE_GRAVITY) ?: sm.getDefaultSensor(Sensor.TYPE_ACCELEROMETER) }
    var holding by remember { mutableStateOf(false) }
    var gx by remember { mutableFloatStateOf(0f) }
    var gy by remember { mutableFloatStateOf(0f) }
    app.printer.homed.collectAsStateWithLifecycle().value
    val usable = app.ready && sensor != null
    DisposableEffect(holding) {
        val l = object : SensorEventListener {
            // Android reports m/s² with x to the right and y to the top of the screen; the iPad's gravity is in g.
            override fun onSensorChanged(e: SensorEvent) { gx = -e.values[0] / 9.81f; gy = -e.values[1] / 9.81f }
            override fun onAccuracyChanged(s: Sensor?, a: Int) {}
        }
        if (holding && sensor != null) sm.registerListener(l, sensor, SensorManager.SENSOR_DELAY_GAME)
        onDispose { sm.unregisterListener(l); gx = 0f; gy = 0f }
    }
    LaunchedEffect(holding) {
        while (holding) {
            val dx = if (kotlin.math.abs(gx) > 0.12f) gx * 8 else 0f
            val dy = if (kotlin.math.abs(gy) > 0.12f) gy * 8 else 0f
            if ((dx != 0f || dy != 0f) && app.printer.commandStates.value["move"] != com.printdeck.android.model.PrinterModel.CommandState.Sending) {
                app.printer.perform("Move", key = "move") { it.jogAt(dx, dy, 0f, 4800u) }
            }
            delay(200)
        }
    }
    val accent = MaterialTheme.colorScheme.primary
    Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(20.dp)) {
        Box(Modifier.size(240.dp), contentAlignment = Alignment.Center) {
            Canvas(Modifier.fillMaxSize()) { drawCircle(Color.Gray.copy(alpha = 0.3f), style = Stroke(2.dp.toPx())) }
            Box(Modifier.offset { IntOffset((gx * 100.dp.toPx()).toInt(), (-gy * 100.dp.toPx()).toInt()) }.size(28.dp).clip(CircleShape).background(accent))
        }
        Note(if (sensor != null) "Hold the button and tilt the phone. Let go and it stops. Small tilts are ignored."
            else "This phone doesn't report its tilt, so steering by tilt isn't available.")
        Box(Modifier.size(240.dp, 56.dp).clip(RoundedCornerShape(16.dp)).background(if (holding) accent else MaterialTheme.colorScheme.onSurface.copy(alpha = 0.1f))
            .pointerInput(usable) {
                if (!usable) return@pointerInput
                detectTapGestures(onPress = { holding = true; tryAwaitRelease(); holding = false })
            }, contentAlignment = Alignment.Center) {
            Text("Hold to steer", fontWeight = FontWeight.SemiBold, color = if (holding) MaterialTheme.colorScheme.onPrimary else MaterialTheme.colorScheme.onSurface.copy(alpha = if (usable) 1f else 0.4f))
        }
        CommandStatus(app, "move")
    }
}

@Composable
private fun SpiroTool(app: PrintDeckApp, runner: PlaygroundRunner) {
    var big by rememberSaveable { mutableFloatStateOf(80f) }
    var small by rememberSaveable { mutableFloatStateOf(31f) }
    var pen by rememberSaveable { mutableFloatStateOf(45f) }
    var size by rememberSaveable { mutableFloatStateOf(160f) }
    val path = remember(big, small, pen, size) { PlaygroundRunner.spirograph(big.toDouble(), small.toDouble(), pen.toDouble(), size.toDouble()) }
    LabeledSlider("Big wheel", big, 40f..120f, 79, "${big.toInt()}") { big = it }
    LabeledSlider("Small wheel", small, 5f..79f, 73, "${small.toInt()}") { small = it }
    LabeledSlider("Pen", pen, 5f..80f, 74, "${pen.toInt()}") { pen = it }
    LabeledSlider("Size (mm)", size, 40f..220f, 179, "${size.toInt()}") { size = it }
    BedCanvas(path)
    Start(app, runner, "Trace it", "The bed lowers ${app.lift.toInt()} mm, then the toolhead traces the pattern.", path.size >= 2) { pathSteps(path, app.lift, app.traceSpeed) }
}

@Composable
private fun GhostTool(app: PrintDeckApp, runner: PlaygroundRunner) {
    var modelId by rememberSaveable { mutableStateOf<String?>(null) }
    var layer by rememberSaveable { mutableFloatStateOf(1f) }
    var settled by remember { mutableFloatStateOf(1f) }
    var path by remember { mutableStateOf<List<BedPoint>>(emptyList()) }
    var loading by remember { mutableStateOf(false) }
    LaunchedEffect(modelId, settled) {
        val m = app.library.models.value.firstOrNull { it.id == modelId } ?: run { path = emptyList(); return@LaunchedEffect }
        val data = app.library.data(m) ?: return@LaunchedEffect
        loading = true
        val name = if (m.name.endsWith(".3mf")) m.name else m.name + ".gcode.3mf"
        val plate = m.plates.firstOrNull()?.index ?: 1u
        path = withContext(Dispatchers.Default) { runCatching { uniffi.p1s_ffi.ghostLayerPath(name, data, plate, (settled - 1).toUInt(), 500u) }.getOrDefault(emptyList()) }
        loading = false
    }
    ModelChooser(app, modelId, { modelId = it }, "Print")
    Row { Text("Layer", Modifier.weight(1f)); Text("${layer.toInt()}", color = MaterialTheme.colorScheme.onSurfaceVariant) }
    Slider(layer, { layer = it }, valueRange = 1f..200f, steps = 198, enabled = modelId != null, onValueChangeFinished = { settled = layer })
    Note("Replays one layer of a sliced file above the bed, with no filament, simplified to 500 points.")
    Box(contentAlignment = Alignment.Center) {
        BedCanvas(path)
        if (loading) CircularProgressIndicator()
        else if (path.size < 2) Text("Choose a print to see its path here.", color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
    Start(app, runner, "Replay it", "The bed lowers ${app.lift.toInt()} mm, then the toolhead follows layer ${settled.toInt()}.", path.size >= 2) { pathSteps(path, app.lift, app.traceSpeed) }
}

@Composable
private fun SpeedTool(app: PrintDeckApp, runner: PlaygroundRunner) {
    var speed by rememberSaveable { mutableFloatStateOf(150f) }
    var laps by rememberSaveable { mutableFloatStateOf(3f) }
    val path = remember(laps) { PlaygroundRunner.speedRun(laps.toInt()) }
    LabeledSlider("Speed", speed, 50f..200f, 14, "${speed.toInt()} mm/s") { speed = it }
    LabeledSlider("Laps", laps, 1f..10f, 8, "${laps.toInt()}") { laps = it }
    Note("An hourglass pattern at the speed you pick, up to 200 mm/s, the most the app sends. The printer limits acceleration itself, so short moves won't reach full speed. The printer doesn't report its real speed, so this is the speed the app asks for.")
    BedCanvas(path)
    Start(app, runner, "Run it", "The bed lowers ${app.lift.toInt()} mm, then the toolhead runs ${laps.toInt()} laps at ${speed.toInt()} mm/s. It's loud.") { pathSteps(path, app.lift, speed.toDouble()) }
}

@Composable
private fun ShakeTool(app: PrintDeckApp, runner: PlaygroundRunner) {
    val running by runner.running.collectAsStateWithLifecycle()
    val done by runner.done.collectAsStateWithLifecycle()
    val marked = remember { mutableStateListOf<Int>() }
    val hz = PlaygroundRunner.SHAKE_HZ
    Section(null) {
        com.printdeck.android.ui.ReadingRow("Speeds", "10 to 100 shakes a second")
        com.printdeck.android.ui.ReadingRow("Steps", "${hz.size}, two seconds each")
        com.printdeck.android.ui.ReadingRow("Takes", "about ${hz.size * 2} s", divider = false)
    }
    Note("Listen and tap when something rattles. Frequencies are what the app asks for; the printer's acceleration limits soften the higher ones.")
    if (marked.isNotEmpty()) Section("Rattled at") {
        marked.forEach { com.printdeck.android.ui.ReadingRow("about $it Hz", "") }
        TextButton(onClick = { marked.clear() }, modifier = Modifier.padding(horizontal = 8.dp)) { Text("Clear") }
    }
    if (running) {
        val f = hz[done.coerceAtMost(hz.size - 1)]
        Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Text("About $f shakes a second", style = MaterialTheme.typography.titleLarge)
            OutlinedButton(onClick = { if (f !in marked) marked.add(f) }) { Text("It rattles at this speed") }
        }
    } else Note("The toolhead shakes half a millimeter at the center of the bed, faster every two seconds.")
    Start(app, runner, "Start the sweep", "The toolhead shakes left and right by half a millimeter at the center of the bed, from 10 to 100 shakes a second, two seconds each.") { PlaygroundRunner.shakeSteps() }
}

@Composable
private fun MusicTool(app: PrintDeckApp, runner: PlaygroundRunner) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var tune by remember { mutableStateOf<uniffi.p1s_ffi.MotorTune?>(null) }
    var name by remember { mutableStateOf<String?>(null) }
    var working by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    val maxMs = (app.settings.double(SettingKey.musicMaxMinutes) * 60_000).toLong()
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri: Uri? ->
        uri ?: return@rememberLauncherForActivityResult
        val display = uri.lastPathSegment?.substringAfterLast('/') ?: "that file"
        working = true; error = null
        scope.launch {
            try {
                val t = withContext(Dispatchers.Default) {
                    val bytes = context.contentResolver.openInputStream(uri)!!.use { it.readBytes() }
                    val mime = context.contentResolver.getType(uri).orEmpty()
                    val midi = mime.contains("midi") || display.lowercase().let { it.endsWith(".mid") || it.endsWith(".midi") || it.endsWith(".kar") }
                    if (midi) uniffi.p1s_ffi.tuneFromMidi(bytes) else {
                        val f = java.io.File(context.cacheDir, "tune-source").apply { writeBytes(bytes) }
                        val (samples, rate) = PlaygroundRunner.decodeMono(f.path, app.settings.double(SettingKey.musicMaxMinutes) * 60)
                        f.delete()
                        uniffi.p1s_ffi.tuneFromSamples(samples.toList(), rate.toUInt())
                    }
                }
                tune = t; name = display
            } catch (e: kotlinx.coroutines.CancellationException) { throw e } catch (e: Exception) {
                tune = null; error = "Couldn't make a tune from $display: ${app.printer.describe(e)}"
            }
            working = false
        }
    }
    OutlinedButton(onClick = { picker.launch(arrayOf("audio/*", "audio/midi", "audio/x-midi")) }, modifier = Modifier.fillMaxWidth()) {
        Text(if (tune == null) "Choose a music file" else "Choose another file")
    }
    if (working) Row(verticalAlignment = Alignment.CenterVertically) { CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp); Spacer(Modifier.width(10.dp)); Text("Listening for the tune…") }
    error?.let { Text(it, color = LocalStatusColors.current.red) }
    Note("MIDI files play note for note. Other audio (MP3, WAV, M4A and so on) is turned into one melody line by listening for the main pitch, so it's an approximation: chords, drums and busy songs come out rough.")
    val t = tune
    if (t == null && !working) Note("Choose a song for the motors to hum. You'll see the notes and how long it runs before anything moves.")
    if (t != null) {
        Section("Preview") {
            com.printdeck.android.ui.ReadingRow("File", name ?: "")
            com.printdeck.android.ui.ReadingRow("Notes", "${t.notes.count { it.frequencyHz > 0 }}")
            com.printdeck.android.ui.ReadingRow("Length", Format.duration((((minOf(t.totalMs.toLong(), maxMs)) + 59_999) / 60_000).toUInt()), divider = false)
            if (t.approximate) Text("Found by listening, so it's approximate.", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(horizontal = 16.dp))
            if (t.totalMs.toLong() > maxMs || t.trimmed) Text("Stops after ${maxMs / 60_000} min, the longest tune set in Settings › Controls.",
                style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(horizontal = 16.dp))
            NoteRoll(t.notes, Modifier.fillMaxWidth().height(90.dp).padding(16.dp))
        }
        Start(app, runner, "Play on the motors", "The toolhead moves to the center and hums the tune by moving left and right, at most 60 mm either way, for up to ${maxMs / 60_000} min.") {
            PlaygroundRunner.tuneSteps(t, maxMs)
        }
        Note("The toolhead hums the tune by moving left and right around the center of the bed, at most 60 mm either way. Pitch is an estimate: the P1S doesn't publish its motor steps, so notes can sound a little off.")
    }
}

@Composable
private fun NoteRoll(notes: List<uniffi.p1s_ffi.TuneNote>, modifier: Modifier) {
    val accent = MaterialTheme.colorScheme.primary
    Canvas(modifier) {
        val total = notes.sumOf { it.durationMs.toDouble() }.coerceAtLeast(1.0)
        val pitched = notes.filter { it.frequencyHz > 0 }.map { kotlin.math.log2(it.frequencyHz.toDouble()) }
        val lo = pitched.minOrNull() ?: return@Canvas; val hi = pitched.maxOrNull() ?: return@Canvas
        val span = maxOf(hi - lo, 1.0)
        var t = 0.0
        notes.forEach { n ->
            val w = n.durationMs.toDouble() / total * size.width
            if (n.frequencyHz > 0) {
                val y = (1 - (kotlin.math.log2(n.frequencyHz.toDouble()) - lo) / span) * (size.height - 6)
                drawRoundRect(accent, Offset(t.toFloat(), y.toFloat()), Size(maxOf(w - 0.5, 1.0).toFloat(), 5f), androidx.compose.ui.geometry.CornerRadius(2f))
            }
            t += w
        }
    }
}

// MARK: Make a print

@Composable
private fun FilamentLine(f: MakeFilament) {
    com.printdeck.android.ui.ReadingRow("Filament", "", detail = null, trailing = { Text(f.source, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 2) })
    f.problem?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = LocalStatusColors.current.orange, modifier = Modifier.padding(horizontal = 16.dp)) }
}

/** What a quick print came to, and the way to the print screen; nothing prints yet. */
@Composable
private fun MadeSummary(app: PrintDeckApp, made: MadePrint, onOpened: () -> Unit) {
    fun mm(v: Double) = if (v < 10) "%.1f".format(v) else "%.0f".format(v)
    Section("Ready to print", footer = "Nothing prints yet. The print screen shows it in 3D and asks before starting. Time and filament are this app's own estimate, so treat them as rough.") {
        com.printdeck.android.ui.ReadingRow("Size", "${mm(made.widthMm)} × ${mm(made.depthMm)} × ${mm(made.heightMm)} mm")
        com.printdeck.android.ui.ReadingRow("Print time", Format.duration(made.minutes))
        com.printdeck.android.ui.ReadingRow("Filament", "%.1f g".format(made.grams))
        com.printdeck.android.ui.ReadingRow("Layers", "${made.layers}", divider = false)
        Button(onClick = { app.incoming.open(IncomingFile(made.fileName, made.bytes)); onOpened() }, modifier = Modifier.padding(16.dp).testTag("made.open")) { Text("Open in Print") }
    }
}

@Composable
private fun MakeButton(enabled: Boolean, working: Boolean, onClick: () -> Unit) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Button(onClick = onClick, enabled = enabled && !working, modifier = Modifier.weight(1f).testTag("make.print")) { Text("Make the print") }
        if (working) { Spacer(Modifier.width(10.dp)); CircularProgressIndicator(Modifier.size(22.dp), strokeWidth = 2.dp) }
    }
}

@Composable
private fun DrawPrintTool(app: PrintDeckApp, onOpened: () -> Unit) {
    val scope = rememberCoroutineScope()
    val s by app.printer.status.collectAsStateWithLifecycle()
    val filament = remember(s) { MakeFilament(s) }
    val strokes = remember { mutableStateListOf<List<BedPoint>>() }
    var line by rememberSaveable { mutableFloatStateOf(2f) }
    var height by rememberSaveable { mutableFloatStateOf(1.6f) }
    var made by remember { mutableStateOf<MadePrint?>(null) }
    var working by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    DrawingBed(strokes, { strokes.add(uniffi.p1s_ffi.simplifyPath(it, 300u)); made = null }, strokeMm = line, testTag = "drawprint.bed")
    Row {
        TextButton(onClick = { strokes.removeAt(strokes.lastIndex); made = null }, enabled = strokes.isNotEmpty()) { Text("Undo stroke") }
        TextButton(onClick = { strokes.clear(); made = null }, enabled = strokes.isNotEmpty()) { Text("Clear", color = MaterialTheme.colorScheme.error) }
    }
    Note("The square is the bed, 256 mm across, drawn to scale. Each line becomes a raised ridge printed flat on the plate.")
    Section(null) {
        Column(Modifier.padding(16.dp)) {
            LabeledSlider("Line width", line, 0.8f..4f, 15, "%.1f mm".format(line)) { line = it; made = null }
            LabeledSlider("Height", height, 0.6f..5f, 21, "%.1f mm".format(height)) { height = it; made = null }
        }
        FilamentLine(filament)
    }
    error?.let { Text(it, color = LocalStatusColors.current.red) }
    made?.let { MadeSummary(app, it, onOpened) }
    MakeButton(strokes.isNotEmpty() && filament.problem == null, working) {
        val st = strokes.toList(); val w = line.toDouble(); val h = height; val m = filament.material
        working = true; error = null
        scope.launch {
            try { made = withContext(Dispatchers.Default) { uniffi.p1s_ffi.makeDrawingPrint(st, w, h, m) } }
            catch (e: kotlinx.coroutines.CancellationException) { throw e } catch (e: Exception) { made = null; error = "Couldn't make the print: ${app.printer.describe(e)}" }
            working = false
        }
    }
}

/** Photo lithophane and quick image print: both start from a picture in grey. */
@Composable
private fun PictureTool(app: PrintDeckApp, lithophane: Boolean, onOpened: () -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val s by app.printer.status.collectAsStateWithLifecycle()
    val filament = remember(s) { MakeFilament(s) }
    var picture by remember { mutableStateOf<GreyPicture?>(null) }
    var pickError by remember { mutableStateOf<String?>(null) }
    var width by rememberSaveable { mutableFloatStateOf(if (lithophane) 100f else 80f) }
    var thin by rememberSaveable { mutableFloatStateOf(0.8f) }
    var thick by rememberSaveable { mutableFloatStateOf(3f) }
    var levels by rememberSaveable { mutableFloatStateOf(3f) }
    var detail by rememberSaveable { mutableFloatStateOf(0.4f) }
    var made by remember { mutableStateOf<MadePrint?>(null) }
    var working by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    val maxSide = if (lithophane) 320 else 256
    fun take(uri: Uri?) {
        uri ?: return
        scope.launch {
            val p = withContext(Dispatchers.Default) { runCatching { context.contentResolver.openInputStream(uri)?.use { it.readBytes() } }.getOrNull()?.let { GreyPicture.from(it, maxSide) } }
            if (p != null) { picture = p; pickError = null; made = null } else pickError = "Couldn't open that file as a picture. Try a JPEG, PNG or HEIC."
        }
    }
    // The system photo picker, the Android way to choose a photo, and Files for anything else.
    val photos = rememberLauncherForActivityResult(ActivityResultContracts.PickVisualMedia()) { take(it) }
    val files = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { take(it) }
    Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        FilledTonalButton(onClick = { photos.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly)) }) { Text(if (picture == null) "Choose a photo" else "Choose another photo") }
        OutlinedButton(onClick = { files.launch(arrayOf("image/*")) }) { Text("From Files") }
    }
    pickError?.let { Text(it, color = LocalStatusColors.current.red) }
    Note(if (lithophane) "A flat panel that's thin where the photo is light and thick where it's dark. It looks plain until you hold it up to a window or a lamp. White filament works best."
        else "Turns any picture into a quick relief: white is left out and darker parts stand taller. Logos, drawings and high-contrast pictures come out best. It's built for speed, not fine detail.")
    val pic = picture
    if (pic != null) {
        Image(pic.preview.asImageBitmap(), if (lithophane) "The photo in gray, as it will show in the light" else "The picture in gray",
            Modifier.fillMaxWidth().heightIn(max = 380.dp), contentScale = ContentScale.Fit)
        Section(null, footer = if (lithophane) "Thicker panels show more contrast but take longer. Around 3 mm suits most photos." else "One height step prints a flat stencil. More steps show more shading but take longer.") {
            Column(Modifier.padding(16.dp)) {
                if (lithophane) {
                    LabeledSlider("Width", width, 40f..200f, 31, "${width.toInt()} mm") { width = it; made = null }
                    LabeledSlider("Thinnest", thin, 0.4f..1.6f, 11, "%.1f mm".format(thin)) { thin = it; made = null }
                    LabeledSlider("Thickest", thick, 1.6f..6f, 21, "%.1f mm".format(thick)) { thick = it; made = null }
                } else {
                    LabeledSlider("Width", width, 30f..200f, 33, "${width.toInt()} mm") { width = it; made = null }
                    LabeledSlider("Height steps", levels, 1f..6f, 4, "${levels.toInt()}") { levels = it; made = null }
                    LabeledSlider("Detail", detail, 0f..1f, 0, if (detail < 0.34f) "Fastest" else if (detail < 0.67f) "Balanced" else "Sharpest") { detail = it; made = null }
                }
            }
            FilamentLine(filament)
        }
    } else Note(if (lithophane) "Choose a photo to see it as a lithophane. You'll set the size and thickness next, then the app makes a print file ready to send."
        else "Choose a picture to turn into a relief. You'll set the size next, then the app makes a print file ready to send.")
    error?.let { Text(it, color = LocalStatusColors.current.red) }
    made?.let { MadeSummary(app, it, onOpened) }
    MakeButton(pic != null && filament.problem == null, working) {
        val p = pic ?: return@MakeButton
        val m = filament.material; val w = width.toDouble(); val a = thin; val b = thick; val l = levels.toInt().toUByte(); val d = detail
        working = true; error = null
        scope.launch {
            try {
                made = withContext(Dispatchers.Default) {
                    if (lithophane) uniffi.p1s_ffi.makeLithophane(p.pixels, p.width.toUInt(), p.height.toUInt(), w, a, b, m)
                    else uniffi.p1s_ffi.makeImagePrint(p.pixels, p.width.toUInt(), p.height.toUInt(), w, l, d, m)
                }
            } catch (e: kotlinx.coroutines.CancellationException) { throw e } catch (e: Exception) { made = null; error = "Couldn't make the print: ${app.printer.describe(e)}" }
            working = false
        }
    }
}
