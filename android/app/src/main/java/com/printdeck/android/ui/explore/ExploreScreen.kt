package com.printdeck.android.ui.explore

import android.content.Intent
import android.graphics.BitmapFactory
import android.net.Uri
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.OpenInNew
import androidx.compose.material.icons.outlined.Check
import androidx.compose.material.icons.outlined.Image
import androidx.compose.material.icons.outlined.Language
import androidx.compose.material.icons.outlined.Search
import androidx.compose.material.icons.outlined.Settings
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.printdeck.android.PrintDeckApp
import com.printdeck.android.model.ExploreModel
import com.printdeck.android.model.describe
import com.printdeck.android.ui.Section
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import uniffi.p1s_ffi.ExploreSettings
import uniffi.p1s_ffi.PrepareStage
import uniffi.p1s_ffi.RemoteModel
import java.net.HttpURLConnection
import java.net.URL

/** Model pictures from Explore, kept in memory while the app runs; Settings › Storage can clear them. */
object RemoteThumbs {
    internal val map = object : LinkedHashMap<String, ImageBitmap>(64, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, ImageBitmap>?) = size > 120
    }
    /** Bytes the kept pictures take. */
    val bytes: Long get() = synchronized(map) { map.values.sumOf { it.width.toLong() * it.height * 4 } }
    val count: Int get() = synchronized(map) { map.size }
    fun clear() = synchronized(map) { map.clear() }
    /** For the emulator tests: a picture kept as if Explore had shown it. */
    fun putForTest(url: String, image: ImageBitmap) = synchronized(map) { map[url] = image }
}

@Composable
private fun remoteImage(url: String?): Pair<ImageBitmap?, Boolean> {
    val state by produceState<Pair<ImageBitmap?, Boolean>>(synchronized(RemoteThumbs.map) { RemoteThumbs.map[url ?: ""] } to false, url) {
        if (url == null || value.first != null) return@produceState
        val img = withContext(Dispatchers.IO) {
            runCatching {
                val c = URL(url).openConnection() as HttpURLConnection
                c.connectTimeout = 15_000; c.readTimeout = 20_000
                val bytes = c.inputStream.use { it.readBytes() }
                c.disconnect()
                val o = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                BitmapFactory.decodeByteArray(bytes, 0, bytes.size, o)
                var sample = 1
                while (o.outWidth / (sample * 2) >= 480) sample *= 2
                BitmapFactory.decodeByteArray(bytes, 0, bytes.size, BitmapFactory.Options().apply { inSampleSize = sample })?.asImageBitmap()
            }.getOrNull()
        }
        img?.let { synchronized(RemoteThumbs.map) { RemoteThumbs.map[url] = it } }
        value = img to (img == null)
    }
    return state
}

/** Find models on other sites and print them with one tap, as on the iPad (ExploreView). */
@OptIn(ExperimentalFoundationApi::class)
@Composable
fun ExploreScreen(app: PrintDeckApp) {
    val explore = app.explore
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val results by explore.results.collectAsStateWithLifecycle()
    val searching by explore.searching.collectAsStateWithLifecycle()
    val searchError by explore.searchError.collectAsStateWithLifecycle()
    val needsKey by explore.needsKey.collectAsStateWithLifecycle()
    val lastQuery by explore.lastQuery.collectAsStateWithLifecycle()
    val stages by explore.stages.collectAsStateWithLifecycle()
    val importStage by explore.importStage.collectAsStateWithLifecycle()
    val justSent by explore.justSent.collectAsStateWithLifecycle()
    com.printdeck.android.ui.BuzzOn(justSent.size) { old, new -> if (new > old) androidx.compose.ui.hapticfeedback.HapticFeedbackType.Confirm else null }
    val upload by app.library.upload.collectAsStateWithLifecycle()
    var query by remember { mutableStateOf(explore.query) }
    var showSettings by remember { mutableStateOf(false) }
    var confirming by remember { mutableStateOf<RemoteModel?>(null) }
    LaunchedEffect(Unit) { if (explore.results.value.isEmpty()) explore.search() }

    fun print(m: RemoteModel) { if (app.prefs.confirmExplorePrint) confirming = m else explore.print(m) }

    LazyVerticalGrid(
        columns = GridCells.Adaptive(170.dp),
        contentPadding = PaddingValues(16.dp),
        horizontalArrangement = Arrangement.spacedBy(14.dp),
        verticalArrangement = Arrangement.spacedBy(20.dp),
        modifier = Modifier.fillMaxSize().testTag("explore.grid"),
    ) {
        item(span = { GridItemSpan(maxLineSpan) }) {
            Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text("Explore", style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f))
                    if (app.browser.tabs.isNotEmpty()) TextButton(onClick = { app.browser.presented = true }) { Text("Open browser") }
                    IconButton(onClick = { showSettings = true }, modifier = Modifier.testTag("explore.settings")) { Icon(Icons.Outlined.Settings, "Explore settings") }
                }
                OutlinedTextField(
                    value = query, onValueChange = { query = it; explore.query = it },
                    placeholder = { Text("Search models") }, singleLine = true,
                    leadingIcon = { Icon(Icons.Outlined.Search, null) },
                    keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
                    keyboardActions = KeyboardActions(onSearch = { scope.launch { explore.search() } }),
                    shape = MaterialTheme.shapes.extraLarge, modifier = Modifier.fillMaxWidth().testTag("explore.search"),
                )
                importStage?.let { StageCard(it) }
                upload?.let { u ->
                    Section(null) {
                        Column(Modifier.fillMaxWidth().padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                            Text("Sending to the printer", fontWeight = FontWeight.Medium)
                            LinearProgressIndicator(progress = { u }, modifier = Modifier.fillMaxWidth(), drawStopIndicator = {})
                            Text("${(u * 100).toInt()}%", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                    }
                }
                Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text("Thingiverse", style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f))
                        if (searching && results.isNotEmpty()) CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp)
                    }
                    if (!needsKey) Text(if (lastQuery.isEmpty()) "Popular right now" else "Results for \u201C$lastQuery\u201D",
                        color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                if (needsKey) {
                    Section(null) {
                        Row(Modifier.fillMaxWidth().padding(16.dp), verticalAlignment = Alignment.CenterVertically) {
                            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                                Text("Connect Thingiverse", fontWeight = FontWeight.SemiBold)
                                Text("Add your own Thingiverse app token to search and print from Thingiverse here.",
                                    style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            }
                            Button(onClick = { showSettings = true }, modifier = Modifier.testTag("explore.addToken")) { Text("Add token") }
                        }
                    }
                } else {
                    searchError?.let { e ->
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Text(e, color = MaterialTheme.colorScheme.error, modifier = Modifier.weight(1f))
                            TextButton(onClick = { scope.launch { explore.search() } }) { Text("Try again") }
                        }
                    }
                    if (searching && results.isEmpty()) Row(Modifier.fillMaxWidth().padding(24.dp), horizontalArrangement = Arrangement.Center) { CircularProgressIndicator() }
                    else if (results.isEmpty() && searchError == null) Text("No results for \u201C$lastQuery\u201D", color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
        }
        if (!needsKey) items(results, key = { it.id }) { m ->
            LaunchedEffect(m.id) { if (m.id == explore.results.value.lastOrNull()?.id) explore.loadMore() }
            ModelCard(m, stages[m.id], m.id in justSent, onPrint = { print(m) }, onOpenPage = {
                runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(m.pageUrl))) }
            }, onShare = {
                context.startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, m.pageUrl), null))
            })
        }
        item(span = { GridItemSpan(maxLineSpan) }) {
            val q = query.trim()
            Column(verticalArrangement = Arrangement.spacedBy(10.dp), modifier = Modifier.padding(top = 8.dp)) {
                Text(if (q.isEmpty()) "More sites" else "Search \u201C$q\u201D on more sites", style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.SemiBold)
                Text(if (q.isEmpty()) "These sites don't let apps download for you. Open one and tap its Download button: the file opens here, ready to check and print."
                    else "Each site's results open in the browser. Tap Download on a model there and it opens here, ready to print.",
                    color = MaterialTheme.colorScheme.onSurfaceVariant)
                Section(null) {
                    explore.browserSources.forEachIndexed { i, s ->
                        if (i > 0) HorizontalDivider(Modifier.padding(start = 68.dp))
                        Row(Modifier.fillMaxWidth().clickable { app.browser.open(context, s, explore.browseUrl(s)) }
                            .padding(horizontal = 16.dp, vertical = 10.dp).testTag("site.${s.id}"), verticalAlignment = Alignment.Top) {
                            Box(Modifier.size(40.dp).background(MaterialTheme.colorScheme.surfaceContainerHighest, RoundedCornerShape(9.dp)), contentAlignment = Alignment.Center) {
                                Text(s.name.take(1), style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            }
                            Column(Modifier.weight(1f).padding(horizontal = 12.dp)) {
                                Text(s.name, fontWeight = FontWeight.SemiBold)
                                Text(s.usualFiles, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 2)
                            }
                            Icon(Icons.AutoMirrored.Outlined.OpenInNew, null, tint = MaterialTheme.colorScheme.outline, modifier = Modifier.padding(top = 10.dp).size(16.dp))
                        }
                    }
                }
            }
        }
    }

    if (showSettings) ExploreSettingsDialog(app) { showSettings = false }
    confirming?.let { m ->
        AlertDialog(
            onDismissRequest = { confirming = null },
            title = { Text("Print this model?") },
            text = { Text("${m.name} is downloaded, sliced if needed and sent to the printer.") },
            confirmButton = { TextButton(onClick = { confirming = null; explore.print(m) }) { Text("Download and print") } },
            dismissButton = { TextButton(onClick = { confirming = null }) { Text("Cancel") } },
        )
    }
}

/** The alerts and the ready-to-print page an Explore print can raise, wherever it was started. */
@Composable
fun ExploreDialogs(app: PrintDeckApp, openSettings: () -> Unit) {
    val explore = app.explore
    val needsSlicer by explore.needsSlicer.collectAsStateWithLifecycle()
    val warning by explore.pendingWarning.collectAsStateWithLifecycle()
    val clear by explore.pendingClearPlate.collectAsStateWithLifecycle()
    com.printdeck.android.ui.BuzzOn(clear != null) { _, asking -> if (asking) androidx.compose.ui.hapticfeedback.HapticFeedbackType.LongPress else null }
    val review by explore.pendingReview.collectAsStateWithLifecycle()
    needsSlicer?.let { msg ->
        AlertDialog(
            onDismissRequest = { explore.needsSlicer.value = null },
            title = { Text("This file needs slicing") }, text = { Text(msg) },
            confirmButton = { TextButton(onClick = { explore.needsSlicer.value = null; openSettings() }) { Text("Set up slice server") } },
            dismissButton = { TextButton(onClick = { explore.needsSlicer.value = null }) { Text("Not now") } },
        )
    }
    warning?.let { w ->
        AlertDialog(
            onDismissRequest = { explore.pendingWarning.value = null },
            title = { Text("Check before printing") }, text = { Text(w.text + "\n\n${w.model.name} is saved in your library.") },
            confirmButton = { TextButton(onClick = { explore.pendingWarning.value = null; explore.sendLater(w.model) }) { Text("Print anyway") } },
            dismissButton = { TextButton(onClick = { explore.pendingWarning.value = null }) { Text("Keep in library") } },
        )
    }
    clear?.let { m ->
        AlertDialog(
            onDismissRequest = { explore.notYet() },
            title = { Text("Is the build plate clear?") },
            text = { Text("The last print is still on the plate as far as the printer knows. ${m.name} is first in the queue.") },
            confirmButton = { TextButton(onClick = { explore.plateIsClear() }) { Text("Plate is clear, print") } },
            dismissButton = { TextButton(onClick = { explore.notYet() }) { Text("Not yet") } },
        )
    }
    review?.let { r ->
        Dialog(onDismissRequest = { explore.keepForLater(r) }, properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)) {
            ReadyToPrintScreen(app, r)
        }
    }
}

@Composable
private fun StageCard(stage: PrepareStage) {
    Section(null) {
        Row(Modifier.fillMaxWidth().padding(16.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
            Text(ExploreModel.label(stage), fontWeight = FontWeight.Medium)
        }
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun ModelCard(m: RemoteModel, stage: PrepareStage?, sent: Boolean, onPrint: () -> Unit, onOpenPage: () -> Unit, onShare: () -> Unit) {
    var menu by remember { mutableStateOf(false) }
    val (img, failed) = remoteImage(m.thumbnailUrl)
    Box {
        Column(Modifier.combinedClickable(onClick = {}, onLongClick = { menu = true }), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Box(Modifier.fillMaxWidth().height(140.dp).background(MaterialTheme.colorScheme.surfaceContainer, RoundedCornerShape(16.dp)), contentAlignment = Alignment.Center) {
                if (img != null) Image(img, null, contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize().clip(RoundedCornerShape(16.dp)))
                else if (failed) Icon(Icons.Outlined.Image, null, tint = MaterialTheme.colorScheme.outline)
            }
            Row(verticalAlignment = Alignment.Top) {
                Column(Modifier.weight(1f)) {
                    Text(m.name, style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold, maxLines = 2, minLines = 2, overflow = TextOverflow.Ellipsis)
                    val by = listOfNotNull(m.creator?.takeIf { it.isNotEmpty() }, m.likes?.let { "$it likes" }).joinToString(" · ")
                    Text(by.ifEmpty { " " }, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1)
                }
                when {
                    stage != null -> CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
                    sent -> Row(verticalAlignment = Alignment.CenterVertically) { Icon(Icons.Outlined.Check, null, Modifier.size(16.dp)); Text(" Sent", fontWeight = FontWeight.SemiBold) }
                    else -> OutlinedButton(onClick = onPrint, contentPadding = PaddingValues(horizontal = 14.dp, vertical = 0.dp), modifier = Modifier.height(34.dp)) {
                        Text("Print", fontWeight = FontWeight.SemiBold)
                    }
                }
            }
            stage?.let { Text(ExploreModel.label(it), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant) }
        }
        DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
            DropdownMenuItem(text = { Text("Print") }, onClick = { menu = false; onPrint() }, enabled = stage == null)
            DropdownMenuItem(text = { Text("Open on Thingiverse") }, leadingIcon = { Icon(Icons.Outlined.Language, null) }, onClick = { menu = false; onOpenPage() })
            DropdownMenuItem(text = { Text("Share") }, onClick = { menu = false; onShare() })
        }
    }
}


/** Thingiverse token and the slice server on the person's computer. */
@Composable
fun ExploreSettingsDialog(app: PrintDeckApp, onClose: () -> Unit) {
    val explore = app.explore
    val current = explore.exploreSettings.collectAsStateWithLifecycle().value
    val scope = rememberCoroutineScope()
    var token by remember { mutableStateOf(current.thingiverseToken ?: "") }
    var address by remember { mutableStateOf(current.slicerUrl ?: "") }
    var slicerToken by remember { mutableStateOf(current.slicerToken ?: "") }
    var addressError by remember { mutableStateOf<String?>(null) }
    var testResult by remember { mutableStateOf<String?>(null) }
    var testing by remember { mutableStateOf(false) }

    fun save(): Boolean {
        val trimmed = address.trim()
        val url = if (trimmed.isEmpty()) null else try { uniffi.p1s_ffi.exploreNormalizeSlicerUrl(trimmed).also { addressError = null } } catch (e: Exception) { addressError = describe(e); return false }
        explore.save(ExploreSettings(token.trim().ifEmpty { null }, url, slicerToken.trim().ifEmpty { null }))
        url?.let { address = it }
        return true
    }

    AlertDialog(
        onDismissRequest = onClose,
        title = { Text("Explore and slicer") },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Text("Thingiverse", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                OutlinedTextField(token, { token = it }, label = { Text("App token") }, singleLine = true, visualTransformation = PasswordVisualTransformation(),
                    modifier = Modifier.fillMaxWidth().testTag("explore.token"))
                explore.apiSources.firstOrNull()?.keyHelp?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant) }
                Text("The token stays encrypted on this phone and is only sent to api.thingiverse.com.", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                Text("PC server (p1s-server)", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold, modifier = Modifier.padding(top = 8.dp))
                OutlinedTextField(address, { address = it }, label = { Text("Computer address, e.g. 192.168.1.20") }, singleLine = true, modifier = Modifier.fillMaxWidth())
                OutlinedTextField(slicerToken, { slicerToken = it }, label = { Text("Slicer token") }, singleLine = true, visualTransformation = PasswordVisualTransformation(), modifier = Modifier.fillMaxWidth())
                addressError?.let { Text(it, color = MaterialTheme.colorScheme.error) }
                Row(verticalAlignment = Alignment.CenterVertically) {
                    OutlinedButton(onClick = {
                        if (!save()) return@OutlinedButton
                        testResult = null; testing = true
                        scope.launch {
                            testResult = try {
                                val s = explore.slicerStatus()
                                "Connected to ${s.slicer} (p1s-server ${s.version})." + if (s.meshProfiles) "" else " It has no printer profiles yet, so STL files can't be sliced."
                            } catch (e: kotlinx.coroutines.CancellationException) { throw e } catch (e: Exception) { describe(e) }
                            testing = false
                        }
                    }, enabled = address.isNotBlank() && !testing) { Text("Test connection") }
                    if (testing) CircularProgressIndicator(Modifier.padding(start = 12.dp).size(18.dp), strokeWidth = 2.dp)
                }
                testResult?.let { Text(it) }
                Text("Most models are STL or unsliced 3MF files. Run p1s-server on your PC or Steam Deck and the app sends those to it to slice. Already-sliced files skip this.",
                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        },
        confirmButton = { TextButton(onClick = { if (save()) onClose() }) { Text("Save") } },
        dismissButton = { TextButton(onClick = onClose) { Text("Cancel") } },
    )
}

