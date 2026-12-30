package com.printdeck.android.ui.models

import androidx.compose.material.icons.outlined.Remove
import android.graphics.BitmapFactory
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.Sort
import androidx.compose.material.icons.outlined.Add
import androidx.compose.material.icons.outlined.CheckCircle
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.ViewInAr
import androidx.compose.material.icons.outlined.RadioButtonUnchecked
import androidx.compose.material.icons.outlined.Star
import androidx.compose.material.icons.outlined.StarOutline
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.IconToggleButton
import androidx.compose.material3.MaterialTheme
import com.printdeck.android.ui.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import com.printdeck.android.ui.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Surface
import com.printdeck.android.ui.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.printdeck.android.PrintDeckApp
import com.printdeck.android.model.Format
import com.printdeck.android.model.Incoming
import com.printdeck.android.model.IncomingFile
import com.printdeck.android.model.LibraryModel
import com.printdeck.android.model.LibrarySort
import com.printdeck.android.model.SettingKey
import com.printdeck.android.model.describe
import com.printdeck.android.ui.Section
import com.printdeck.android.ui.common.SmartSearchField
import com.printdeck.android.ui.theme.LocalStatusColors
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import uniffi.p1s_ffi.SavedModel

/** Decoded thumbnails, kept for the app's life so tiles seen before draw at once. */
private object ThumbCache {
    val map = object : LinkedHashMap<String, ImageBitmap>(64, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, ImageBitmap>?) = size > 200
    }
}

@Composable
private fun rememberThumb(app: PrintDeckApp, m: SavedModel, maxPx: Int = 400): ImageBitmap? {
    val v by produceState(ThumbCache.map[m.id], m.id) {
        if (value != null || !m.hasThumbnail) return@produceState
        value = withContext(Dispatchers.IO) {
            app.library.thumbnail(m)?.let { png ->
                val o = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                BitmapFactory.decodeByteArray(png, 0, png.size, o)
                var sample = 1
                while (o.outWidth / (sample * 2) >= maxPx) sample *= 2
                BitmapFactory.decodeByteArray(png, 0, png.size, BitmapFactory.Options().apply { inSampleSize = sample })?.asImageBitmap()
            }
        }?.also { ThumbCache.map[m.id] = it }
    }
    return v
}

/**
 * Saved models, as on the iPad (LibraryView): favorites, search, sorting,
 * select many, and adding prints to the queue. Long-press a tile for its
 * menu, as a long-press opens the context menu on the iPad.
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
fun LibraryScreen(app: PrintDeckApp, onOpenFile: (IncomingFile) -> Unit, onImportUnsliced: (IncomingFile) -> Unit) {
    val lib = app.library
    val models by lib.models.collectAsStateWithLifecycle()
    val values by lib.searchValues.collectAsStateWithLifecycle()
    val loadError by lib.loadError.collectAsStateWithLifecycle()
    val settingsVersion by app.settings.version.collectAsStateWithLifecycle()
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var query by remember { mutableStateOf(lib.query) }
    var favoritesOnly by remember { mutableStateOf(lib.favoritesOnly) }
    var sort by remember { mutableStateOf(lib.sort) }
    var sortMenu by remember { mutableStateOf(false) }
    var selecting by remember { mutableStateOf(false) }
    var picked by remember { mutableStateOf(setOf<String>()) }
    var open by remember { mutableStateOf<SavedModel?>(null) }
    // Search everything can ask for a model by its id.
    val openReq by app.openPage.collectAsStateWithLifecycle()
    androidx.compose.runtime.LaunchedEffect(openReq, models) {
        val id = openReq?.removePrefix("model:")?.takeIf { openReq!!.startsWith("model:") } ?: return@LaunchedEffect
        models.firstOrNull { it.id.toString() == id }?.let { open = it; app.openPage.value = null }
    }
    var renaming by remember { mutableStateOf<SavedModel?>(null) }
    LaunchedEffect(models) { picked = picked.intersect(models.map { it.id }.toSet()) }
    BackHandler(enabled = selecting) { selecting = false; picked = emptySet() }

    val importer = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris ->
        scope.launch {
            for (uri in uris) {
                try {
                    val f = Incoming.read(context, uri)
                    // Sliced 3MFs are saved as they are; anything else goes to the slice server first.
                    if (Incoming.isSliced(f)) lib.add(f.bytes, LibraryModel.stem(f.name)) else onImportUnsliced(f)
                } catch (e: kotlinx.coroutines.CancellationException) { throw e } catch (e: Exception) { app.printer.show(describe(e), true) }
            }
        }
    }
    androidx.compose.runtime.LaunchedEffect(openReq) { if (openReq == "import") { app.openPage.value = null; importer.launch(arrayOf("*/*")) } }

    val tile = remember(settingsVersion) { app.settings.string(SettingKey.tileSize) }
    val minWidth = when (tile) { "small" -> 120.dp; "large" -> 220.dp; else -> 150.dp }
    val pictureHeight = when (tile) { "small" -> 100.dp; "large" -> 190.dp; else -> 130.dp }
    val showType = remember(settingsVersion) { app.settings.bool(SettingKey.showFileType) } && lib.mixedFileTypes
    val showCount = remember(settingsVersion) { app.settings.bool(SettingKey.showPrintCount) }

    Box(Modifier.fillMaxSize()) {
        LazyVerticalGrid(
            columns = GridCells.Adaptive(minWidth),
            contentPadding = PaddingValues(start = 16.dp, end = 16.dp, top = 8.dp, bottom = if (selecting) 96.dp else 24.dp),
            horizontalArrangement = Arrangement.spacedBy(14.dp),
            verticalArrangement = Arrangement.spacedBy(18.dp),
            modifier = Modifier.fillMaxSize().testTag("library.grid"),
        ) {
            item(span = { GridItemSpan(maxLineSpan) }) {
                Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text("Library", style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f))
                        if (selecting) {
                            TextButton(onClick = { picked = if (picked.size == models.size) emptySet() else models.map { it.id }.toSet() }) {
                                Text(if (models.isNotEmpty() && picked.size == models.size) "Deselect all" else "Select all")
                            }
                            TextButton(onClick = { selecting = false; picked = emptySet() }) { Text("Done", fontWeight = FontWeight.SemiBold) }
                        } else {
                            Box {
                                IconButton(onClick = { sortMenu = true }, enabled = models.size >= 2) { Icon(Icons.AutoMirrored.Outlined.Sort, "Sort") }
                                DropdownMenu(expanded = sortMenu, onDismissRequest = { sortMenu = false }) {
                                    LibrarySort.entries.forEach { s ->
                                        DropdownMenuItem(text = { Text(s.title) }, onClick = { sortMenu = false; sort = s; lib.sort = s },
                                            trailingIcon = if (s == sort) ({ Icon(Icons.Outlined.CheckCircle, null) }) else null)
                                    }
                                }
                            }
                            IconToggleButton(checked = favoritesOnly, onCheckedChange = { favoritesOnly = it; lib.favoritesOnly = it }) {
                                Icon(if (favoritesOnly) Icons.Outlined.Star else Icons.Outlined.StarOutline, "Favorites only")
                            }
                            TextButton(onClick = { selecting = true }, enabled = models.isNotEmpty()) { Text("Select") }
                            IconButton(onClick = { importer.launch(arrayOf("*/*")) }, modifier = Modifier.testTag("library.import")) {
                                Icon(Icons.Outlined.Add, "Import a model file")
                            }
                        }
                    }
                    SmartSearchField(query, { query = it; lib.query = it }, "Search models", values)
                    loadError?.let { Text(it, color = MaterialTheme.colorScheme.error) }
                }
            }
            if (models.isEmpty()) {
                item(span = { GridItemSpan(maxLineSpan) }) {
                    Column(Modifier.fillMaxWidth().padding(vertical = 40.dp), horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.spacedBy(10.dp)) {
                        if (favoritesOnly || !query.isEmpty) {
                            Text("No models match", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
                        } else {
                            Text("No saved models yet", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
                            Text("Add 3MF, STL, STEP or other model files here to reprint them, keep favorites and queue several prints.",
                                color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.Center)
                            Button(onClick = { importer.launch(arrayOf("*/*")) }) { Text("Add a file") }
                        }
                    }
                }
            }
            items(models, key = { it.id }) { m ->
                var menu by remember { mutableStateOf(false) }
                Box {
                    ModelTile(app, m, pictureHeight, showType, showCount, if (selecting) m.id in picked else null,
                        Modifier.combinedClickable(
                            onClick = { if (selecting) picked = if (m.id in picked) picked - m.id else picked + m.id else open = m },
                            onLongClick = { if (!selecting) menu = true },
                        ).testTag("model.${m.name}"))
                    DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                        DropdownMenuItem(text = { Text(if (m.favorite) "Remove from favorites" else "Add to favorites") }, onClick = { menu = false; lib.toggleFavorite(m) })
                        DropdownMenuItem(text = { Text("Rename") }, onClick = { menu = false; renaming = m })
                        DropdownMenuItem(text = { Text("Select") }, onClick = { menu = false; selecting = true; picked = picked + m.id })
                        DropdownMenuItem(text = { Text("Remove from library", color = MaterialTheme.colorScheme.error) }, onClick = { menu = false; lib.remove(listOf(m)) })
                    }
                }
            }
        }

        if (selecting) {
            val chosen = models.filter { it.id in picked }
            val allFav = chosen.isNotEmpty() && chosen.all { it.favorite }
            Surface(Modifier.align(Alignment.BottomCenter).fillMaxWidth().padding(12.dp), shape = RoundedCornerShape(16.dp),
                color = MaterialTheme.colorScheme.surfaceContainerHigh, tonalElevation = 3.dp) {
                Row(Modifier.padding(horizontal = 14.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text(when (chosen.size) { 0 -> "Select models"; 1 -> "1 selected"; else -> "${chosen.size} selected" },
                        fontWeight = FontWeight.SemiBold, maxLines = 1, softWrap = false, modifier = Modifier.weight(1f))
                    TextButton(onClick = { lib.setFavorite(chosen, !allFav) }, enabled = chosen.isNotEmpty(), contentPadding = androidx.compose.foundation.layout.PaddingValues(horizontal = 8.dp)) { Text(if (allFav) "Unfavorite" else "Favorite") }
                    TextButton(onClick = { lib.enqueue(chosen); selecting = false; picked = emptySet() }, enabled = chosen.isNotEmpty(), contentPadding = androidx.compose.foundation.layout.PaddingValues(horizontal = 8.dp)) { Text("Add to queue") }
                    TextButton(onClick = { lib.remove(chosen); selecting = false; picked = emptySet() }, enabled = chosen.isNotEmpty(), contentPadding = androidx.compose.foundation.layout.PaddingValues(horizontal = 8.dp)) {
                        Text("Remove", color = if (chosen.isNotEmpty()) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurface.copy(alpha = 0.38f))
                    }
                }
            }
        }
    }

    renaming?.let { m ->
        var name by remember(m.id) { mutableStateOf(m.name) }
        AlertDialog(
            onDismissRequest = { renaming = null },
            title = { Text("Rename model") },
            text = { OutlinedTextField(name, { name = it }, singleLine = true, label = { Text("Name") }) },
            confirmButton = { TextButton(onClick = { if (name.isNotBlank()) lib.rename(m, name); renaming = null }) { Text("Save") } },
            dismissButton = { TextButton(onClick = { renaming = null }) { Text("Cancel") } },
        )
    }

    open?.let { m ->
        Dialog(onDismissRequest = { open = null }, properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)) {
            ModelDetail(app, m, onClose = { open = null }, onPrint = { data -> open = null; onOpenFile(IncomingFile(m.name + ".gcode.3mf", data)) })
        }
    }
}

@Composable
private fun ModelTile(app: PrintDeckApp, m: SavedModel, pictureHeight: androidx.compose.ui.unit.Dp, showType: Boolean, showCount: Boolean, picked: Boolean?, modifier: Modifier) {
    val thumb = rememberThumb(app, m)
    val accent = MaterialTheme.colorScheme.primary
    Column(modifier, verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Box(Modifier.fillMaxWidth().height(pictureHeight).background(MaterialTheme.colorScheme.surfaceContainer, RoundedCornerShape(16.dp))
            .then(if (picked == true) Modifier.border(3.dp, accent, RoundedCornerShape(16.dp)) else Modifier), contentAlignment = Alignment.Center) {
            if (thumb != null) Image(thumb, contentDescription = null, modifier = Modifier.fillMaxSize().padding(10.dp))
            else Icon(Icons.Outlined.ViewInAr, null, tint = MaterialTheme.colorScheme.outline, modifier = Modifier.size(36.dp))
            if (showType) {
                Text(LibraryModel.fileType(m.name), style = MaterialTheme.typography.labelSmall, fontWeight = FontWeight.SemiBold,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.align(Alignment.TopStart).padding(8.dp).background(MaterialTheme.colorScheme.surfaceContainerHighest, CircleShape).padding(horizontal = 6.dp, vertical = 2.dp))
            }
            Box(Modifier.align(Alignment.BottomEnd).padding(8.dp)) {
                when {
                    picked == true -> Icon(Icons.Outlined.CheckCircle, "Selected", tint = accent)
                    picked == false -> Icon(Icons.Outlined.RadioButtonUnchecked, null, tint = MaterialTheme.colorScheme.onSurfaceVariant)
                    m.favorite -> Icon(Icons.Outlined.Star, "Favorite", tint = LocalStatusColors.current.gold, modifier = Modifier.size(16.dp))
                }
            }
        }
        Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(m.name, style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold, maxLines = 2, overflow = TextOverflow.Ellipsis)
            val parts = mutableListOf(Format.duration(m.plates.firstOrNull()?.printMinutes))
            if (m.plates.size > 1) parts += "${m.plates.size} plates"
            if (showCount && m.printCount > 0u) parts += "printed ${m.printCount}×"
            m.sourceSite?.let { parts += it }
            Text(parts.joinToString(" · "), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
    }
}

/** A saved model: its picture large, the print choices under it, and both ways to print at the bottom. */
@Composable
private fun ModelDetail(app: PrintDeckApp, m: SavedModel, onClose: () -> Unit, onPrint: (ByteArray) -> Unit) {
    val scope = rememberCoroutineScope()
    BackHandler { onClose() }
    var plate by remember { mutableStateOf(m.plates.firstOrNull()?.index ?: 1u) }
    var copies by remember { mutableIntStateOf(1) }
    var opening by remember { mutableStateOf(false) }
    val start = remember { com.printdeck.android.model.PrintDefaults.request(app.settings, plate) }
    var useAms by remember { mutableStateOf(start.useAms) }
    var bedLeveling by remember { mutableStateOf(start.bedLeveling) }
    var timelapse by remember { mutableStateOf(start.timelapse) }
    val thumb = rememberThumb(app, m, 900)
    var view3d by remember { mutableStateOf<ByteArray?>(null) }
    view3d?.let { data -> com.printdeck.android.ui.viewer.ViewerScreen(app, m.name + ".3mf", data, plate) { view3d = null } }
    Column(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background).statusBarsPadding().navigationBarsPadding().testTag("model.detail")) {
        Row(Modifier.padding(4.dp), verticalAlignment = Alignment.CenterVertically) {
            IconButton(onClick = onClose) { Icon(Icons.Outlined.Close, "Done") }
            Text(m.name, style = MaterialTheme.typography.titleLarge, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
        }
        Column(Modifier.weight(1f).verticalScroll(rememberScrollState()).padding(horizontal = 16.dp), verticalArrangement = Arrangement.spacedBy(20.dp)) {
            Box(Modifier.fillMaxWidth().height(260.dp).background(MaterialTheme.colorScheme.surfaceContainer, RoundedCornerShape(16.dp)), contentAlignment = Alignment.Center) {
                if (thumb != null) Image(thumb, "Picture of ${m.name}", Modifier.fillMaxSize().padding(16.dp))
                else Icon(Icons.Outlined.ViewInAr, null, tint = MaterialTheme.colorScheme.outline, modifier = Modifier.size(48.dp))
            }
            OutlinedButton(onClick = { scope.launch { view3d = app.library.data(m) } }, modifier = Modifier.testTag("detail.view3d")) { Text("View in 3D") }
            Section(null) {
                Info("File size", Format.bytes(m.fileSize.toLong()))
                m.plates.firstOrNull { it.index == plate }?.printMinutes?.let { Info("Print time", Format.duration(it)) }
                m.sourceSite?.let { Info("From", it) }
                m.lastPrintedUnix?.let { Info("Last printed", android.text.format.DateUtils.getRelativeTimeSpanString(it.toLong() * 1000).toString()) }
            }
            if (m.plates.size > 1) {
                Section("Plate") {
                    SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth().padding(16.dp)) {
                        m.plates.forEachIndexed { i, p ->
                            SegmentedButton(selected = plate == p.index, onClick = { plate = p.index }, shape = SegmentedButtonDefaults.itemShape(i, m.plates.size), label = { Text("Plate ${p.index}") })
                        }
                    }
                }
            }
            Section("Print options", footer = "AMS slots are matched to the filaments when each print starts. Between prints the queue waits for you to confirm the plate is clear.") {
                Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text("Copies", modifier = Modifier.weight(1f))
                    androidx.compose.material3.FilledTonalIconButton(onClick = { if (copies > 1) copies-- }, enabled = copies > 1) {
                        androidx.compose.material3.Icon(androidx.compose.material.icons.Icons.Outlined.Remove, "Fewer copies")
                    }
                    Text("$copies", style = MaterialTheme.typography.titleMedium, textAlign = androidx.compose.ui.text.style.TextAlign.Center, modifier = Modifier.width(44.dp))
                    androidx.compose.material3.FilledTonalIconButton(onClick = { if (copies < 50) copies++ }, enabled = copies < 50, modifier = Modifier.testTag("detail.copiesUp")) {
                        androidx.compose.material3.Icon(androidx.compose.material.icons.Icons.Outlined.Add, "More copies")
                    }
                }
                Toggle("Use the AMS", useAms) { useAms = it }
                Toggle("Auto bed leveling", bedLeveling) { bedLeveling = it }
                Toggle("Timelapse", timelapse) { timelapse = it }
            }
        }
        Row(Modifier.fillMaxWidth().padding(16.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            FilledTonalButton(onClick = {
                val r = com.printdeck.android.model.PrintDefaults.request(app.settings, plate).copy(useAms = useAms, bedLeveling = bedLeveling, timelapse = timelapse, trays = emptyList())
                app.library.enqueue(m, r, copies.toUInt())
                onClose()
            }, modifier = Modifier.weight(1f).heightIn(min = 48.dp).testTag("detail.queue")) { Text(if (copies > 1) "Add $copies to queue" else "Add to queue", maxLines = 1) }
            Button(onClick = {
                opening = true
                scope.launch { app.library.data(m)?.let(onPrint); opening = false }
            }, enabled = !opening, modifier = Modifier.weight(1f).heightIn(min = 48.dp).testTag("detail.print")) { Text("Print…") }
        }
    }
}

@Composable
private fun Info(title: String, value: String) {
    Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 10.dp)) {
        Text(title, modifier = Modifier.weight(1f))
        Text(value, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

@Composable
private fun Toggle(title: String, on: Boolean, set: (Boolean) -> Unit) {
    Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(title, modifier = Modifier.weight(1f)); Switch(on, set)
    }
}
