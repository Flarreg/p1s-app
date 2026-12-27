package com.printdeck.android.ui.device

import android.content.Intent
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Pause
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Slider
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import androidx.core.content.FileProvider
import com.printdeck.android.PrintDeckApp
import com.printdeck.android.model.Format
import com.printdeck.android.model.TimelapseClip
import com.printdeck.android.model.TimelapseExporter
import com.printdeck.android.ui.Section
import com.printdeck.android.ui.print.listingDate
import com.printdeck.android.ui.print.listingText
import com.printdeck.android.ui.settings.Scaffoldish
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import uniffi.p1s_ffi.SdFile
import java.io.File

/** Timelapses on the printer's SD card, newest first. */
@Composable
fun TimelapseListScreen(app: PrintDeckApp, onBack: () -> Unit, open: (String) -> Unit) {
    var files by remember { mutableStateOf<List<SdFile>?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var attempt by remember { mutableIntStateOf(0) }
    LaunchedEffect(attempt) {
        val session = app.printer.currentSession
        if (session == null) { error = "Not connected to the printer."; return@LaunchedEffect }
        try {
            val all = withContext(Dispatchers.IO) { session.listFolder("/timelapse") }
            files = all.filter { !it.isDir && (it.name.lowercase().endsWith(".avi") || it.name.lowercase().endsWith(".mp4")) }
                // By the date itself: the listing's text sorted as text comes out in month-name order.
                .sortedByDescending { listingDate(it.modified) }
            error = null
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            error = app.printer.describe(e)
        }
    }
    Scaffoldish("Timelapses", onBack) {
        Column(Modifier.testTag("timelapse.list")) {
            val list = files
            when {
                list != null && list.isEmpty() -> Section(null) {
                    Text("No timelapses", style = MaterialTheme.typography.titleMedium, modifier = Modifier.padding(start = 16.dp, top = 16.dp))
                    Text("Turn on timelapse when you start a print and it's saved to the SD card.", color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.padding(16.dp))
                }
                list != null -> Section(null) {
                    list.forEachIndexed { i, f ->
                        Column(Modifier.fillMaxWidth().clickable { open(f.name) }.padding(horizontal = 16.dp, vertical = 10.dp).testTag("timelapse.${f.name}")) {
                            Text(listingText(f.modified), maxLines = 1)
                            Text("${Format.bytes(f.size.toLong())} · ${f.name}", style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1)
                        }
                        if (i < list.lastIndex) HorizontalDivider(Modifier.padding(start = 16.dp), color = MaterialTheme.colorScheme.outlineVariant)
                    }
                }
                error != null -> Section(null) {
                    Text("Can't read the SD card", style = MaterialTheme.typography.titleMedium, modifier = Modifier.padding(start = 16.dp, top = 16.dp))
                    Text(error!!, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(16.dp))
                    TextButton(onClick = { error = null; attempt++ }, modifier = Modifier.padding(horizontal = 8.dp)) { Text("Try again") }
                }
                else -> Row(Modifier.padding(16.dp), verticalAlignment = Alignment.CenterVertically) {
                    CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
                    Spacer(Modifier.width(12.dp))
                    Text("Reading the SD card…", color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
        }
    }
}

/** Downloads one timelapse (kept in the cache), then plays it frame by frame. */
@Composable
fun TimelapsePlayerScreen(app: PrintDeckApp, name: String, onBack: () -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var clip by remember { mutableStateOf<TimelapseClip?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var attempt by remember { mutableIntStateOf(0) }
    var frame by remember { mutableIntStateOf(0) }
    var image by remember { mutableStateOf<ImageBitmap?>(null) }
    var playing by remember { mutableStateOf(false) }
    var exporting by remember { mutableStateOf(false) }
    var exportProgress by remember { mutableFloatStateOf(0f) }
    var exported by remember { mutableStateOf<File?>(null) }
    val dir = remember { File(context.cacheDir, "timelapses").apply { mkdirs() } }
    val local = remember(name) { File(dir, name.replace("/", "_")) }

    LaunchedEffect(attempt) {
        try {
            val c = withContext(Dispatchers.IO) {
                if (!local.exists() || local.length() == 0L) {
                    val session = app.printer.currentSession ?: throw IllegalStateException("Not connected to the printer")
                    val bytes = session.downloadFile("/timelapse/$name")
                    val tmp = File(dir, local.name + ".part")
                    tmp.writeBytes(bytes)
                    tmp.renameTo(local)
                    TimelapseClip.prune(dir, local)
                }
                val index = uniffi.p1s_ffi.timelapseIndex(local.readBytes())
                if (index.offsets.isEmpty()) throw IllegalStateException("The file has no frames")
                TimelapseClip(local, index)
            }
            clip = c
            error = null
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            error = app.printer.describe(e)
        }
    }
    // Decoding a 1080p JPEG takes a few milliseconds; it's done off the main thread so the scrubber stays smooth.
    LaunchedEffect(clip, frame) {
        val c = clip ?: return@LaunchedEffect
        image = withContext(Dispatchers.Default) { c.bitmap(frame)?.asImageBitmap() } ?: image
    }
    LaunchedEffect(playing) {
        val c = clip ?: return@LaunchedEffect
        if (!playing) return@LaunchedEffect
        if (frame >= c.count - 1) frame = 0
        val step = (1000 / c.fps).toLong()
        while (playing) {
            delay(step)
            if (frame >= c.count - 1) { playing = false; break }
            frame++
        }
    }

    Scaffoldish(listingTitle(name), onBack) {
        val c = clip
        Column(Modifier.testTag("timelapse.player"), verticalArrangement = Arrangement.spacedBy(14.dp)) {
            when {
                c != null -> {
                    Box(Modifier.fillMaxWidth().aspectRatio(c.index.width.toFloat().coerceAtLeast(1f) / c.index.height.toFloat().coerceAtLeast(1f))
                        .clip(RoundedCornerShape(12.dp)).background(Color.Black)) {
                        image?.let { Image(it, "Timelapse frame ${frame + 1}", Modifier.fillMaxSize(), contentScale = ContentScale.Fit) }
                    }
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        IconButton(onClick = { playing = !playing }) {
                            Icon(if (playing) Icons.Filled.Pause else Icons.Filled.PlayArrow, if (playing) "Pause" else "Play")
                        }
                        Slider(frame.toFloat(), { playing = false; frame = it.toInt() }, valueRange = 0f..(c.count - 1).coerceAtLeast(1).toFloat(),
                            modifier = Modifier.weight(1f))
                        Text("${frame + 1}/${c.count}", color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(start = 8.dp))
                    }
                    Text("${c.count} frames, ${c.fps.toInt()} per second, ${c.index.width}×${c.index.height}",
                        style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    val out = exported
                    if (out != null) {
                        FilledTonalButton(onClick = { shareVideo(context, out) }) { Text("Share the MP4") }
                    } else if (exporting) {
                        Text("Making the MP4…")
                        LinearProgressIndicator(progress = { exportProgress }, modifier = Modifier.fillMaxWidth())
                    } else {
                        FilledTonalButton(onClick = {
                            exporting = true
                            scope.launch {
                                val target = File(File(context.cacheDir, "shared").apply { mkdirs() }, local.nameWithoutExtension + ".mp4")
                                try {
                                    withContext(Dispatchers.Default) { TimelapseExporter.write(c, target) { p -> exportProgress = p } }
                                    exported = target
                                } catch (e: CancellationException) {
                                    throw e
                                } catch (e: Exception) {
                                    app.printer.show("Couldn't make the MP4: ${app.printer.describe(e)}", true)
                                } finally {
                                    exporting = false
                                }
                            }
                        }, modifier = Modifier.testTag("timelapse.export")) { Text("Save as MP4") }
                    }
                }
                error != null -> Section(null) {
                    Text("Can't open this timelapse", style = MaterialTheme.typography.titleMedium, modifier = Modifier.padding(start = 16.dp, top = 16.dp))
                    Text(error!!, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(16.dp))
                    TextButton(onClick = { error = null; attempt++ }, modifier = Modifier.padding(horizontal = 8.dp)) { Text("Try again") }
                }
                else -> Column(Modifier.fillMaxWidth().padding(top = 40.dp), horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    CircularProgressIndicator()
                    Text("Downloading…")
                    Text("This can take a minute. Leaving this screen stops the download.", style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
        }
    }
}

private fun listingTitle(name: String) = name.substringAfterLast('/').substringBeforeLast('.')

private fun shareVideo(context: android.content.Context, f: File) {
    val uri = FileProvider.getUriForFile(context, context.packageName + ".files", f)
    context.startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).setType("video/mp4").putExtra(Intent.EXTRA_STREAM, uri)
        .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION), "Timelapse"))
}
