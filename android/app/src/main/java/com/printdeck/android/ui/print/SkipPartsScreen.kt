package com.printdeck.android.ui.print

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.sizeIn
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Check
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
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
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.printdeck.android.PrintDeckApp
import com.printdeck.android.model.describe
import com.printdeck.android.ui.ConfirmDialog
import com.printdeck.android.ui.Section
import com.printdeck.android.ui.theme.LocalStatusColors
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import uniffi.p1s_ffi.PlatePart
import uniffi.p1s_ffi.PlateParts

/** The last job's parts, so opening this again doesn't read the file again. */
private object SkipPartsCache { var entry: Triple<String, UInt?, List<PlateParts>>? = null }

private sealed class Phase {
    object Loading : Phase()
    class Ready(val plates: List<PlateParts>) : Phase()
    class Failed(val message: String) : Phase()
}

/** Stop printing some parts of the job that's running, as on the iPad (SkipPartsView). */
@Composable
fun SkipPartsScreen(app: PrintDeckApp, onClose: () -> Unit) {
    val printer = app.printer
    val status by printer.status.collectAsStateWithLifecycle()
    val pending by printer.pending.collectAsStateWithLifecycle()
    val scope = rememberCoroutineScope()
    var phase by remember { mutableStateOf<Phase>(Phase.Loading) }
    var plate by remember { mutableStateOf<UInt?>(null) }
    var picked by remember { mutableStateOf(setOf<ULong>()) }
    var confirming by remember { mutableStateOf(false) }
    BackHandler { onClose() }

    suspend fun load() {
        phase = Phase.Loading
        val s = printer.status.value
        if (s == null || !s.jobActive) { phase = Phase.Failed("No print is running."); return }
        val key = s.gcodeFile ?: s.jobName ?: ""
        SkipPartsCache.entry?.let { (k, p, plates) -> if (k == key && key.isNotEmpty()) { plate = plate ?: p; phase = Phase.Ready(plates); return } }
        val sent = printer.lastSent.value
        var data: ByteArray? = sent?.bytes ?: sent?.libraryId?.let { id ->
            withContext(Dispatchers.IO) { runCatching { app.library.printLibrary?.modelBytes(id) }.getOrNull() }
        }
        val known = sent?.plate
        if (data == null) {
            val file = s.gcodeFile
            if (file == null || !file.lowercase().endsWith(".3mf")) {
                phase = Phase.Failed("The printer didn't say which file it's printing, or it's plain G-code without part labels."); return
            }
            data = try { printer.downloadFile(if (file.startsWith("/")) file else "/$file") } catch (e: kotlinx.coroutines.CancellationException) { throw e } catch (e: Exception) {
                phase = Phase.Failed("Couldn't read $file from the SD card. ${describe(e)}"); return
            }
        }
        val bytes = data ?: return
        try {
            val plates = withContext(Dispatchers.Default) { uniffi.p1s_ffi.jobParts(bytes) }
            val chosen = known ?: if (plates.size == 1) plates.first().plate else null
            plate = chosen
            if (key.isNotEmpty()) SkipPartsCache.entry = Triple(key, chosen, plates)
            phase = Phase.Ready(plates)
        } catch (e: kotlinx.coroutines.CancellationException) { throw e } catch (e: Exception) {
            phase = Phase.Failed(describe(e))
        }
    }

    LaunchedEffect(Unit) { load() }
    // The job ended: there's nothing left to skip.
    LaunchedEffect(status?.jobActive) { if (status != null && status?.jobActive != true) onClose() }

    val skipped = status?.skippedParts?.toSet() ?: emptySet()
    val plates = (phase as? Phase.Ready)?.plates ?: emptyList()
    val parts = plates.firstOrNull { it.plate == (plate ?: plates.firstOrNull()?.plate) }?.parts ?: emptyList()
    val left = parts.filter { !it.skipped && it.id !in skipped }.map { it.id }
    val allPicked = left.isNotEmpty() && picked.containsAll(left)
    val canSkip = phase is Phase.Ready && picked.isNotEmpty() && pending == null && !allPicked
    val skipLabel = if (picked.size > 1) "Skip ${picked.size} parts" else "Skip part"

    Column(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background).statusBarsPadding().testTag("skip.screen")) {
        Row(Modifier.padding(4.dp), verticalAlignment = Alignment.CenterVertically) {
            IconButton(onClick = onClose) { Icon(Icons.Outlined.Close, contentDescription = "Cancel") }
            Text("Skip parts", style = MaterialTheme.typography.titleLarge, modifier = Modifier.weight(1f))
            TextButton(onClick = { confirming = true }, enabled = canSkip, modifier = Modifier.testTag("skip.confirm")) {
                Text(skipLabel, color = if (canSkip) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurface.copy(alpha = 0.38f))
            }
        }
        when (val ph = phase) {
            is Phase.Loading -> Column(Modifier.fillMaxSize(), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(12.dp, Alignment.CenterVertically)) {
                CircularProgressIndicator(); Text("Reading the print file…", color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            is Phase.Failed -> Column(Modifier.fillMaxSize().padding(24.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(12.dp, Alignment.CenterVertically)) {
                Text("Parts can't be listed", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
                Text(ph.message, color = MaterialTheme.colorScheme.onSurfaceVariant)
                TextButton(onClick = { scope.launch { load() } }) { Text("Try again") }
            }
            is Phase.Ready -> if (parts.isEmpty()) {
                Column(Modifier.fillMaxSize().padding(24.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(12.dp, Alignment.CenterVertically)) {
                    Text("No part labels", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
                    Text("This print file doesn't name its parts, so they can't be skipped one by one. Files sliced in Bambu Studio or OrcaSlicer name them.", color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            } else Column(Modifier.verticalScroll(rememberScrollState()).padding(horizontal = 16.dp, vertical = 8.dp), verticalArrangement = Arrangement.spacedBy(20.dp)) {
                if (ph.plates.size > 1) {
                    Section("Plate", footer = "Pick the plate that is printing.") {
                        SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth().padding(16.dp)) {
                            ph.plates.forEachIndexed { i, p ->
                                SegmentedButton(selected = (plate ?: ph.plates[0].plate) == p.plate, onClick = { plate = p.plate; picked = emptySet() },
                                    shape = SegmentedButtonDefaults.itemShape(i, ph.plates.size), label = { Text("Plate ${p.plate}") })
                            }
                        }
                    }
                }
                if (parts.any { it.bbox.size == 4 }) {
                    Section("Plate map", footer = "Seen from above, with the front of the printer at the bottom.") {
                        Box(Modifier.fillMaxWidth().padding(16.dp), contentAlignment = Alignment.Center) {
                            PlateMap(parts, skipped, picked) { id -> picked = if (id in picked) picked - id else picked + id }
                        }
                    }
                }
                Section("${parts.size} parts", footer = if (allPicked) "To skip every part that's left, stop the print instead." else null) {
                    parts.forEachIndexed { i, part ->
                        val done = part.skipped || part.id in skipped
                        Row(
                            Modifier.fillMaxWidth().clickable(enabled = !done) { picked = if (part.id in picked) picked - part.id else picked + part.id }
                                .padding(horizontal = 16.dp, vertical = 12.dp).testTag("skip.part.${i + 1}"),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(12.dp),
                        ) {
                            Box(Modifier.sizeIn(minWidth = 24.dp, minHeight = 24.dp).background(MaterialTheme.colorScheme.surfaceVariant, RoundedCornerShape(6.dp)), contentAlignment = Alignment.Center) {
                                Text("${i + 1}", style = MaterialTheme.typography.labelMedium, fontWeight = FontWeight.SemiBold)
                            }
                            Text(part.name.ifEmpty { "Part ${i + 1}" }, modifier = Modifier.weight(1f),
                                color = if (done) MaterialTheme.colorScheme.onSurfaceVariant else MaterialTheme.colorScheme.onSurface,
                                textDecoration = if (done) TextDecoration.LineThrough else null)
                            if (done) Text("Skipped", color = MaterialTheme.colorScheme.onSurfaceVariant)
                            else if (part.id in picked) Icon(Icons.Outlined.Check, contentDescription = "Selected", tint = MaterialTheme.colorScheme.primary)
                        }
                    }
                }
            }
        }
    }

    if (confirming) {
        ConfirmDialog(
            title = if (picked.size > 1) "Skip ${picked.size} parts?" else "Skip this part?",
            message = "The printer stops printing ${if (picked.size > 1) "them" else "it"} for the rest of this job. This can't be undone.",
            confirm = skipLabel,
            onConfirm = {
                val ids = picked.toList()
                val n = ids.size
                printer.perform("Skip parts", success = if (n > 1) "Skipped $n parts" else "Skipped 1 part") { it.skipParts(ids) }
                onClose()
            },
            onDismiss = { confirming = false },
        )
    }
}

/** The 256 × 256 mm bed seen from above, each part's footprint numbered as in the list. */
@Composable
private fun PlateMap(parts: List<PlatePart>, skipped: Set<ULong>, picked: Set<ULong>, toggle: (ULong) -> Unit) {
    val accent = MaterialTheme.colorScheme.primary
    val red = LocalStatusColors.current.red
    val muted = MaterialTheme.colorScheme.onSurfaceVariant
    BoxWithConstraints(Modifier.widthIn(max = 420.dp).fillMaxWidth().aspectRatio(1f)
        .background(muted.copy(alpha = 0.08f), RoundedCornerShape(8.dp)).border(1.dp, muted.copy(alpha = 0.3f), RoundedCornerShape(8.dp))) {
        val scale = maxWidth / 256f
        parts.forEachIndexed { i, part ->
            val b = part.bbox
            if (b.size != 4) return@forEachIndexed
            val done = part.skipped || part.id in skipped
            val on = part.id in picked
            val w = maxOf(scale * (b[2] - b[0]), 8.dp)
            val h = maxOf(scale * (b[3] - b[1]), 8.dp)
            val stroke = if (done) muted.copy(alpha = 0.4f) else if (on) red else accent
            val fill = if (done) muted.copy(alpha = 0.12f) else if (on) red.copy(alpha = 0.25f) else accent.copy(alpha = 0.18f)
            Box(
                Modifier.offset(x = scale * b[0], y = scale * (256f - b[3])).size(w, h)
                    .drawBehind {
                        drawRoundRect(fill, cornerRadius = CornerRadius(3.dp.toPx()))
                        drawRoundRect(stroke, cornerRadius = CornerRadius(3.dp.toPx()), style = Stroke(
                            width = (if (on) 2 else 1).dp.toPx(),
                            pathEffect = if (done) PathEffect.dashPathEffect(floatArrayOf(3.dp.toPx(), 3.dp.toPx())) else null))
                    }
                    .clickable(enabled = !done) { toggle(part.id) },
                contentAlignment = Alignment.Center,
            ) {
                Text("${i + 1}", style = MaterialTheme.typography.labelSmall, fontWeight = FontWeight.SemiBold, color = if (done) muted else MaterialTheme.colorScheme.onSurface)
            }
        }
    }
}
