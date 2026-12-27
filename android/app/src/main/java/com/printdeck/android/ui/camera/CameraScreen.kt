package com.printdeck.android.ui.camera

import android.content.Intent
import android.graphics.BitmapFactory
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.detectTransformGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.outlined.Fullscreen
import androidx.compose.material.icons.outlined.Lightbulb
import androidx.compose.material.icons.outlined.Share
import androidx.compose.material.icons.outlined.VideocamOff
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.core.content.FileProvider
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.printdeck.android.PrintDeckApp
import com.printdeck.android.model.Format
import com.printdeck.android.ui.Section
import kotlinx.coroutines.delay
import java.io.File

/** The printer's camera on its own page, as on the iPad (CameraView): the picture, the readings, full screen and share. */
@Composable
fun CameraScreen(app: PrintDeckApp, onBack: () -> Unit) {
    val printer = app.printer
    val frame by printer.cameraFrame.collectAsStateWithLifecycle()
    val running by printer.cameraRunning.collectAsStateWithLifecycle()
    val error by printer.cameraError.collectAsStateWithLifecycle()
    val status by printer.status.collectAsStateWithLifecycle()
    val f by app.prefs.fahrenheit.collectAsStateWithLifecycle()
    val context = LocalContext.current
    val owner = remember { Any() }
    var full by remember { mutableStateOf(false) }
    val autoStart = remember { context.getSharedPreferences("prefs", 0).getBoolean("pref.camera.autoStart", true) }
    BackHandler { onBack() }
    DisposableEffect(Unit) {
        if (autoStart) printer.startCamera(owner)
        onDispose { if (!full) printer.stopCamera(owner) }
    }
    val image = remember(frame) { frame?.let { runCatching { BitmapFactory.decodeByteArray(it, 0, it.size)?.asImageBitmap() }.getOrNull() } }

    Column(Modifier.fillMaxSize().statusBarsPadding().testTag("camera.screen")) {
        Row(Modifier.padding(4.dp), verticalAlignment = Alignment.CenterVertically) {
            IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Outlined.ArrowBack, "Back") }
            Text("Camera", style = MaterialTheme.typography.titleLarge, modifier = Modifier.weight(1f))
            IconButton(onClick = { full = true }, enabled = image != null, modifier = Modifier.testTag("camera.full")) { Icon(Icons.Outlined.Fullscreen, "Full screen") }
            IconButton(onClick = { frame?.let { share(context, it) } }, enabled = frame != null) { Icon(Icons.Outlined.Share, "Share a picture") }
            IconButton(onClick = {
                val on = !(status?.chamberLight ?: false)
                printer.perform("Chamber light") { it.setLight(on) }
            }) { Icon(Icons.Outlined.Lightbulb, "Chamber light", tint = if (status?.chamberLight == true) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant) }
        }
        Column(Modifier.verticalScroll(rememberScrollState()).padding(16.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
            Box(Modifier.fillMaxWidth().aspectRatio(16f / 9f).clip(RoundedCornerShape(16.dp)).background(Color.Black)
                .pointerInput(image != null) { detectTapGestures(onDoubleTap = { if (image != null) full = true }) }, contentAlignment = Alignment.Center) {
                if (image != null) Image(image, "Printer camera", Modifier.fillMaxSize(), contentScale = ContentScale.Fit, alpha = if (running) 1f else 0.4f)
                when {
                    !running -> Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(10.dp), modifier = Modifier.padding(16.dp)) {
                        Icon(Icons.Outlined.VideocamOff, null, tint = Color.White, modifier = Modifier.size(36.dp))
                        Text(error ?: "Camera is off", color = Color.White, textAlign = TextAlign.Center)
                        Button(onClick = { printer.startCamera(owner) }, modifier = Modifier.testTag("camera.start")) { Text("Start camera") }
                    }
                    image == null -> Waiting { printer.stopCamera(owner); printer.startCamera(owner) }
                    else -> Surface(Modifier.align(Alignment.TopStart).padding(12.dp), shape = RoundedCornerShape(8.dp), color = Color(0xCC000000)) {
                        Text("LIVE", color = Color.White, style = MaterialTheme.typography.labelSmall, fontWeight = FontWeight.Bold, modifier = Modifier.padding(horizontal = 8.dp, vertical = 3.dp))
                    }
                }
            }
            status?.takeIf { it.hasData }?.let { s ->
                // A phone is taller than wide: bigger tiles, two to a row, as on an iPad in portrait.
                val tiles = buildList {
                    if (s.jobActive) {
                        add("Progress" to Format.percent(s.percent))
                        add("Time left" to Format.duration(s.remainingMinutes))
                        val l = s.layer; val t = s.totalLayers
                        if (l != null && t != null && t > 0u) add("Layer" to "$l of $t")
                    }
                    add("State" to s.stateLabel)
                    add("Nozzle" to Format.tempWithTarget(s.nozzleTemp, s.nozzleTarget, f))
                    add("Bed" to Format.tempWithTarget(s.bedTemp, s.bedTarget, f))
                }
                tiles.chunked(2).forEach { row ->
                    Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        row.forEach { (t, v) ->
                            Section(null, modifier = Modifier.weight(1f)) {
                                Column(Modifier.fillMaxWidth().heightIn(min = 72.dp).padding(horizontal = 16.dp, vertical = 12.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                                    Text(t, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                                    Text(v, style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.SemiBold, maxLines = 1)
                                }
                            }
                        }
                        if (row.size == 1) Box(Modifier.weight(1f))
                    }
                }
            }
        }
    }
    if (full) CameraFullScreen(app) { full = false }
}

/** The camera filling the screen: pinch to zoom up to 4x, drag to look around, double tap for 1x or 2x. */
@Composable
fun CameraFullScreen(app: PrintDeckApp, onClose: () -> Unit) {
    val frame by app.printer.cameraFrame.collectAsStateWithLifecycle()
    val image = remember(frame) { frame?.let { runCatching { BitmapFactory.decodeByteArray(it, 0, it.size)?.asImageBitmap() }.getOrNull() } }
    var zoom by remember { mutableFloatStateOf(1f) }
    var offset by remember { mutableStateOf(Offset.Zero) }
    var size by remember { mutableStateOf(IntSize.Zero) }
    fun clamp(o: Offset): Offset {
        val mx = size.width * (zoom - 1) / 2; val my = size.height * (zoom - 1) / 2
        return Offset(o.x.coerceIn(-mx, mx), o.y.coerceIn(-my, my))
    }
    Dialog(onDismissRequest = onClose, properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)) {
        Box(Modifier.fillMaxSize().background(Color.Black).onSizeChanged { size = it }.testTag("camera.fullscreen")
            .pointerInput(Unit) {
                detectTransformGestures { _, pan, gestureZoom, _ ->
                    zoom = (zoom * gestureZoom).coerceIn(1f, 4f)
                    offset = if (zoom <= 1.01f) Offset.Zero else clamp(offset + pan)
                }
            }
            .pointerInput(Unit) { detectTapGestures(onDoubleTap = { zoom = if (zoom > 1f) 1f else 2f; offset = Offset.Zero }) },
            contentAlignment = Alignment.Center) {
            if (image != null) Image(image, "Printer camera", Modifier.fillMaxSize().graphicsLayer { scaleX = zoom; scaleY = zoom; translationX = offset.x; translationY = offset.y }, contentScale = ContentScale.Fit)
            else CircularProgressIndicator(color = Color.White)
            if (zoom > 1.01f) Surface(Modifier.align(Alignment.TopStart).statusBarsPadding().padding(20.dp), shape = RoundedCornerShape(50), color = Color(0x99000000)) {
                Text("%.1fx".format(zoom), color = Color.White, fontWeight = FontWeight.SemiBold, modifier = Modifier.padding(horizontal = 12.dp, vertical = 6.dp))
            }
            Button(onClick = onClose, modifier = Modifier.align(Alignment.TopEnd).statusBarsPadding().padding(20.dp)) { Text("Done") }
        }
    }
}

/** The first picture is on its way; after 8 seconds it says why it might not come, with Try again. */
@Composable
private fun Waiting(retry: () -> Unit) {
    var slow by remember { mutableStateOf(false) }
    LaunchedEffect(slow) { if (!slow) { delay(8000); slow = true } }
    Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(10.dp), modifier = Modifier.padding(16.dp)) {
        CircularProgressIndicator(color = Color.White)
        if (slow) {
            Text("Still waiting for the first picture. The printer's camera serves one viewer at a time, so close the camera in Bambu Studio or any other app watching it. It also needs LAN Only Mode and Developer Mode on.",
                color = Color.White, textAlign = TextAlign.Center, style = MaterialTheme.typography.bodyMedium)
            Button(onClick = { slow = false; retry() }) { Text("Try again") }
        }
    }
}

/** Shares the picture on screen through Android's share sheet. */
fun share(context: android.content.Context, jpeg: ByteArray) {
    val dir = File(context.cacheDir, "shared").apply { mkdirs() }
    val f = File(dir, "printer-camera.jpg").apply { writeBytes(jpeg) }
    val uri = FileProvider.getUriForFile(context, context.packageName + ".files", f)
    context.startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).setType("image/jpeg").putExtra(Intent.EXTRA_STREAM, uri)
        .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION), "Printer camera"))
}
