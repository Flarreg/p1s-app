package com.printdeck.android.ui.cad

import com.printdeck.android.ui.SegmentedButton
import com.printdeck.android.ui.Slider
import android.net.Uri
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.automirrored.outlined.Redo
import androidx.compose.material.icons.automirrored.outlined.Undo
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.printdeck.android.PrintDeckApp
import com.printdeck.android.model.cad.*
import com.printdeck.android.ui.ConfirmDialog
import com.printdeck.android.ui.theme.LocalStatusColors
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

// The CAD tab, as the iPad's CadView.swift, laid out for a phone: the 3D
// view on top with the tools in a row above it, and under it either the
// history and bodies or the panel for the feature being made.

private val PALETTE = listOf(
    "Graphite" to "4A4D52", "Silver" to "B8BFC9", "White" to "EDEDED", "Red" to "C8423B",
    "Orange" to "E07A2E", "Yellow" to "E5C143", "Green" to "4E9A5B", "Blue" to "3D6FB6", "Purple" to "7C5BB0",
)

private fun pickHint(e: EditSession?, measuring: Boolean, measureEmpty: Boolean): String? {
    if (measuring) return if (measureEmpty) "Tap faces or edges to measure" else null
    val f = e?.field ?: return null
    return when (f) {
        PickField.PROFILE -> "Tap the regions to use"
        PickField.PROFILES -> "Tap a region in each sketch, in order"
        PickField.PATH -> if (e.feature.kind is FeatureKind.Rib) "Tap the rib's sketch line" else "Tap a curve of the path sketch"
        PickField.AXIS, PickField.DIRECTION, PickField.DIRECTION2 -> "Tap a straight edge or sketch line"
        PickField.EDGES -> if (e.feature.kind is FeatureKind.Fillet || e.feature.kind is FeatureKind.Chamfer) "Tap edges, or a face for every edge around it. Smooth runs of edges follow along." else "Tap edges"
        PickField.FACES -> when (e.feature.kind) { is FeatureKind.Draft -> "Tap the faces to tilt"; is FeatureKind.Thread -> "Tap the side of a shaft or the inside of a hole"; else -> "Tap faces to remove" }
        PickField.FACE -> "Tap a flat face"
        PickField.PLANE -> "Tap a flat face or construction plane"
        PickField.BODIES -> "Tap bodies"
        PickField.TARGET -> "Tap the body to change"
        PickField.TOOLS -> "Tap the bodies to combine with it"
        PickField.FEATURES -> "Tap features in the history"
        PickField.JOINT_MOVING -> "Tap a face or edge on the part that moves"
        PickField.JOINT_FIXED -> "Tap a face or edge on the part it attaches to"
        PickField.CURVES -> "Tap a curve in each sketch to use"
    }
}

@Composable
fun CadScreen(app: PrintDeckApp, onBack: () -> Unit) {
    val store = app.cad
    val doc by store.doc.collectAsState()
    val docs by store.documents.collectAsState()
    val scene by store.scene.collectAsState()
    val selection by store.selection.collectAsState()
    val edit by store.edit.collectAsState()
    val sketch by store.sketch.collectAsState()
    val building by store.building.collectAsState()
    val message by store.message.collectAsState()
    val history by store.history.collectAsState()
    history.let { }
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val looks = remember { CadLooks.shared }
    var measuring by remember { mutableStateOf(false) }
    var measurePicks by remember { mutableStateOf(listOf<CadPick>()) }
    var measureLines by remember { mutableStateOf(listOf<String>()) }
    var working by remember { mutableStateOf<String?>(null) }
    var renamingDoc by remember { mutableStateOf(false) }
    var deletingDoc by remember { mutableStateOf(false) }
    var renamingFeature by remember { mutableStateOf<CadFeature?>(null) }
    var renamingBody by remember { mutableStateOf<Int?>(null) }
    var showParameters by remember { mutableStateOf(false) }
    var showInterference by remember { mutableStateOf(false) }
    var finding by remember { mutableStateOf(false) }
    var openDrawing by remember { mutableStateOf<String?>(null) }
    // Settings › CAD › Show the feature history; hiding or showing it here changes that setting, as on the iPad.
    var showHistory by remember { mutableStateOf(app.settings.bool(com.printdeck.android.model.SettingKey.cadShowHistory)) }
    var angle by remember { mutableStateOf<Pair<CadAngle, Int>?>(null) }

    BackHandler(enabled = edit != null || measuring) { if (measuring) measuring = false else store.cancelEdit() }
    LaunchedEffect(measuring) { measurePicks = emptyList(); measureLines = emptyList(); if (measuring) store.selection.value = emptyList() }
    LaunchedEffect(scene.generation) { if (measuring) { measurePicks = emptyList(); measureLines = emptyList() } }
    LaunchedEffect(message) { val m = message ?: return@LaunchedEffect; delay(4000); if (store.message.value == m) store.message.value = null }

    val importer = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri: Uri? ->
        if (uri == null) return@rememberLauncherForActivityResult
        val name = uri.lastPathSegment?.substringAfterLast('/')?.substringBeforeLast('.') ?: "Import"
        working = "Reading the file…"
        scope.launch {
            val data = withContext(Dispatchers.IO) { runCatching { context.contentResolver.openInputStream(uri)?.use { it.readBytes() } }.getOrNull() }
            working = null
            if (data == null) store.message.value = "Couldn't read $name" else store.importStep(data, name)
        }
    }

    fun export(kind: String) {
        working = "Exporting…"
        scope.launch {
            try {
                val f = when (kind) { "3mf" -> store.export3mf(); "stl" -> store.exportStl(); else -> store.exportStep() }
                shareFile(context, f, when (kind) { "3mf" -> "model/3mf"; "stl" -> "model/stl"; else -> "model/step" })
            } catch (e: Exception) { store.message.value = e.message ?: "The export failed" } finally { working = null }
        }
    }
    fun sliceAndPrint() {
        working = "Preparing the model…"
        scope.launch {
            try {
                val f = store.export3mf()
                app.explore.importAndPrint(f.readBytes(), f.name, null, print = true)
            } catch (e: Exception) { store.message.value = e.message ?: "The model couldn't be prepared" } finally { working = null }
        }
    }
    val selectedSketchPlane: PlaneRef? = selection.singleOrNull()?.let { p ->
        when (p) {
            is CadPick.Face -> store.faceInfo(p)?.takeIf { it.planar }?.let { store.faceRef(p.body, p.face) }?.let { PlaneRef(PlaneBase.Face(it)) }
            is CadPick.Datum -> PlaneRef(PlaneBase.Datum(p.id))
            else -> null
        }
    }

    Column(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.surface).testTag("cad.screen")) {
        // Top bar.
        Surface(color = MaterialTheme.colorScheme.surfaceContainer) {
            Row(Modifier.fillMaxWidth().statusBarsPadding().padding(horizontal = 2.dp), verticalAlignment = Alignment.CenterVertically) {
                IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Outlined.ArrowBack, "Back") }
                var docMenu by remember { mutableStateOf(false) }
                Box(Modifier.weight(1f)) {
                    Row(Modifier.clip(RoundedCornerShape(8.dp)).clickable { docMenu = true }.padding(horizontal = 6.dp, vertical = 8.dp).testTag("cad.docmenu"), verticalAlignment = Alignment.CenterVertically) {
                        Text(doc.name, style = MaterialTheme.typography.titleMedium, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
                        Icon(Icons.Outlined.ArrowDropDown, null)
                    }
                    DropdownMenu(docMenu, { docMenu = false }) {
                        DropdownMenuItem({ Text("New design") }, { store.newDocument(); docMenu = false }, leadingIcon = { Icon(Icons.Outlined.Add, null) })
                        DropdownMenuItem({ Text("Duplicate") }, { store.duplicateDocument(); docMenu = false }, leadingIcon = { Icon(Icons.Outlined.ContentCopy, null) })
                        DropdownMenuItem({ Text("Rename…") }, { renamingDoc = true; docMenu = false }, leadingIcon = { Icon(Icons.Outlined.Edit, null) })
                        val others = docs.filter { it.id != doc.id }
                        if (others.isNotEmpty()) {
                            HorizontalDivider()
                            Text("Open", Modifier.padding(horizontal = 12.dp, vertical = 4.dp), style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            others.forEach { d -> DropdownMenuItem({ Text(d.name) }, { store.openDocument(d.id); docMenu = false }) }
                        }
                        HorizontalDivider()
                        DropdownMenuItem({ Text("Delete design…", color = MaterialTheme.colorScheme.error) }, { deletingDoc = true; docMenu = false }, leadingIcon = { Icon(Icons.Outlined.Delete, null, tint = MaterialTheme.colorScheme.error) })
                    }
                }
                IconButton(onClick = { store.undo() }, enabled = store.undoName != null && edit == null) { Icon(Icons.AutoMirrored.Outlined.Undo, "Undo") }
                IconButton(onClick = { store.redo() }, enabled = store.redoName != null && edit == null) { Icon(Icons.AutoMirrored.Outlined.Redo, "Redo") }
                PartMenu(store, edit != null, scene, onParameters = { showParameters = true }, onInterference = { showInterference = true },
                    onDrawing = { openDrawing = it }, onNewDrawing = { openDrawing = newDrawing(store) })
                var exportMenu by remember { mutableStateOf(false) }
                Box {
                    IconButton(onClick = { exportMenu = true }, enabled = working == null, modifier = Modifier.testTag("cad.export")) { Icon(Icons.Outlined.IosShare, "Export") }
                    DropdownMenu(exportMenu, { exportMenu = false }) {
                        Text(if (scene.bodies.isEmpty()) "Nothing to export yet" else "Export", Modifier.padding(horizontal = 12.dp, vertical = 4.dp), style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        listOf("3MF" to "3mf", "STL" to "stl", "STEP" to "step").forEach { (t, k) ->
                            DropdownMenuItem({ Text(t) }, { exportMenu = false; export(k) }, enabled = scene.bodies.isNotEmpty())
                        }
                        HorizontalDivider()
                        DropdownMenuItem({ Text("Import STEP…") }, { exportMenu = false; importer.launch(arrayOf("*/*")) }, leadingIcon = { Icon(Icons.Outlined.FileOpen, null) })
                    }
                }
                TextButton(onClick = { sliceAndPrint() }, enabled = working == null && scene.bodies.any { !it.hidden }, modifier = Modifier.testTag("cad.print")) { Text("Print") }
            }
        }
        ToolStrip(store, scene, selection, edit != null, measuring, looks.sectionOn, selectedSketchPlane,
            onMeasure = { measuring = !measuring }, onSection = { looks.sectionOn = !looks.sectionOn }, onFind = { finding = true })
        // The 3D view and what floats over it.
        Box(Modifier.weight(1f).fillMaxWidth()) {
            Viewport(app, store, scene, if (measuring) measurePicks else selection,
                if (measuring) PickFilter.FACES or PickFilter.EDGES else store.pickFilter, looks, angle) { pick, at ->
                if (measuring) {
                    if (pick == null) { measurePicks = emptyList(); measureLines = emptyList() }
                    else {
                        var l = if (pick in measurePicks) measurePicks - pick else measurePicks + pick
                        if (l.size > 2) l = l.takeLast(2)
                        measurePicks = l
                        val picks = l; val sc = scene
                        scope.launch { val lines = measure(picks, sc); if (picks == measurePicks) measureLines = lines }
                    }
                } else store.apply(pick, at)
            }
            if (!Kernel.available) Surface(Modifier.align(Alignment.Center).padding(24.dp).testTag("cad.kernelMissing"), shape = RoundedCornerShape(16.dp), color = MaterialTheme.colorScheme.surfaceContainerHigh) {
                Text("The CAD kernel didn't load on this phone, so parts can't be built: ${Kernel.loadError ?: "unknown error"}", Modifier.padding(20.dp))
            } else if (scene.bodies.isEmpty() && scene.sketches.isEmpty() && sketch == null && edit == null) EmptyHint(Modifier.align(Alignment.BottomCenter).padding(bottom = 80.dp)) { store.newSketch(PlaneRef(PlaneBase.XY)) }
            Row(Modifier.align(Alignment.TopStart).fillMaxWidth().padding(10.dp), verticalAlignment = Alignment.Top) {
                pickHint(edit, measuring, measurePicks.isEmpty())?.let { h ->
                    Surface(shape = RoundedCornerShape(50), color = MaterialTheme.colorScheme.surfaceContainerHighest, modifier = Modifier.weight(1f, fill = false).testTag("cad.hint")) {
                        Row(Modifier.padding(horizontal = 12.dp, vertical = 7.dp), verticalAlignment = Alignment.CenterVertically) {
                            Icon(Icons.Outlined.TouchApp, null, Modifier.size(16.dp)); Spacer(Modifier.width(6.dp)); Text(h, style = MaterialTheme.typography.bodyMedium)
                        }
                    }
                }
                Spacer(Modifier.weight(0.01f))
                if (building) Surface(shape = CircleShape, color = MaterialTheme.colorScheme.surfaceContainerHighest) { CircularProgressIndicator(Modifier.padding(8.dp).size(18.dp), strokeWidth = 2.dp) }
            }
            Column(Modifier.align(Alignment.BottomEnd).padding(10.dp), horizontalAlignment = Alignment.End, verticalArrangement = Arrangement.spacedBy(8.dp)) {
                if (looks.sectionOn) SectionPanel(looks, scene)
                if (measuring) MeasurePanel(scene, measureLines) { measuring = false }
                working?.let { w -> Pill { CircularProgressIndicator(Modifier.size(14.dp), strokeWidth = 2.dp); Spacer(Modifier.width(8.dp)); Text(w, style = MaterialTheme.typography.bodyMedium) } }
                message?.let { m -> Pill(Modifier.clickable { store.message.value = null }.testTag("cad.message")) { Text(m, style = MaterialTheme.typography.bodyMedium) } }
            }
            ViewControls(looks, Modifier.align(Alignment.BottomStart).padding(10.dp)) { a -> angle = a to ((angle?.second ?: 0) + 1) }
        }
        // Under the view: the feature panel while editing, else the history.
        val maxPanel = (LocalConfiguration.current.screenHeightDp * 0.46f).dp
        if (edit != null && edit?.field != PickField.FEATURES) {
            CadInspector(store, Modifier.heightIn(max = maxPanel).navigationBarsPadding())
        } else if (doc.features.isNotEmpty()) {
            if (edit != null) CadInspector(store, Modifier.heightIn(max = maxPanel * 0.5f))
            HistoryPanel(store, doc, scene, selection, edit, showHistory || edit != null, maxPanel, onToggle = { showHistory = !showHistory; app.settings.set(com.printdeck.android.model.SettingKey.cadShowHistory, showHistory) },
                renameFeature = { renamingFeature = it }, renameBody = { renamingBody = it })
        } else Spacer(Modifier.navigationBarsPadding())
    }

    sketch?.let { s ->
        Dialog(onDismissRequest = { store.cancelSketch() }, properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false, dismissOnBackPress = false)) {
            BackHandler { store.cancelSketch() }
            SketchEditorScreen(s, store)
        }
    }
    if (finding) ToolFinder(store) { finding = false }
    if (showParameters) ParametersSheet(store) { showParameters = false }
    if (showInterference) InterferenceSheet(store) { showInterference = false }
    openDrawing?.let { id ->
        Dialog(onDismissRequest = { openDrawing = null }, properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)) {
            DrawingScreen(store, id) { openDrawing = null }
        }
    }
    if (renamingDoc) NameDialog("Rename design", doc.name, { renamingDoc = false }) { store.rename(it) }
    renamingFeature?.let { f -> NameDialog("Rename feature", f.name, { renamingFeature = null }) { store.renameFeature(f.id, it) } }
    renamingBody?.let { i -> NameDialog("Rename body", scene.bodies.getOrNull(i)?.name ?: "", { renamingBody = null }) { store.renameBody(i, it) } }
    if (deletingDoc) ConfirmDialog("Delete “${doc.name}”?", "The design and every sketch and feature in it are removed from this phone. This can't be undone.", "Delete design",
        onConfirm = { store.deleteDocument(doc.id) }, onDismiss = { deletingDoc = false })
}

/** How the 3D view looks, kept while the CAD tab is closed and opened again. */
/** The viewport's line colours and widths from Settings, as on the iPad. */
class CadLineLook(val sketch: FloatArray, val edge: FloatArray, val select: FloatArray, val edgeWidth: Float, val sketchWidth: Float) {
    companion object {
        private fun rgba(c: androidx.compose.ui.graphics.Color, alpha: Float = 1f) = floatArrayOf(c.red, c.green, c.blue, alpha)
        fun from(app: PrintDeckApp, accent: androidx.compose.ui.graphics.Color): CadLineLook {
            val st = app.settings
            val sketch = when (st.string(com.printdeck.android.model.SettingKey.cadSketchColor)) {
                "accent" -> rgba(accent); "purple" -> floatArrayOf(0.69f, 0.32f, 0.87f, 1f); "teal" -> floatArrayOf(0.19f, 0.69f, 0.78f, 1f)
                else -> floatArrayOf(0.04f, 0.52f, 1f, 1f)
            }
            val edge = when (st.string(com.printdeck.android.model.SettingKey.cadEdgeColor)) {
                "light" -> floatArrayOf(0.92f, 0.92f, 0.92f, 0.95f); "accent" -> rgba(accent)
                else -> floatArrayOf(0.12f, 0.12f, 0.12f, 0.9f)
            }
            val select = when (st.string(com.printdeck.android.model.SettingKey.cadSelectionColor)) {
                "accent" -> rgba(accent); "green" -> floatArrayOf(0.2f, 0.78f, 0.35f, 1f); "pink" -> floatArrayOf(1f, 0.18f, 0.33f, 1f)
                else -> floatArrayOf(1f, 0.58f, 0f, 1f)
            }
            return CadLineLook(sketch, edge, select,
                st.double(com.printdeck.android.model.SettingKey.cadEdgeWidth).toFloat(),
                st.double(com.printdeck.android.model.SettingKey.cadSketchWidth).toFloat())
        }
    }
}

class CadLooks {
    var showEdges by mutableStateOf(true)
    var showGrid by mutableStateOf(true)
    var sectionOn by mutableStateOf(false)
    var sectionAxis by mutableIntStateOf(2)
    var sectionOffset by mutableDoubleStateOf(0.0)
    var sectionFlip by mutableStateOf(false)
    companion object { val shared = CadLooks() }
}

private fun newDrawing(store: CadStore): String {
    val d = store.doc.value
    val sheet = DrawingSheet(name = "Drawing ${d.drawingList.size + 1}", title = d.name)
    store.mutate("New drawing", rebuild = false) { it.copy(drawings = it.drawingList + sheet) }
    return sheet.id
}

@Composable
private fun Pill(modifier: Modifier = Modifier, content: @Composable RowScope.() -> Unit) {
    Surface(modifier, shape = RoundedCornerShape(50), color = MaterialTheme.colorScheme.surfaceContainerHighest) {
        Row(Modifier.padding(horizontal = 14.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically, content = content)
    }
}

@Composable
private fun Viewport(app: PrintDeckApp, store: CadStore, scene: CadScene, selection: List<CadPick>, filter: Int, looks: CadLooks, angle: Pair<CadAngle, Int>?, onPick: (CadPick?, V3?) -> Unit) {
    val bg = MaterialTheme.colorScheme.surfaceContainerLowest
    val accent = MaterialTheme.colorScheme.primary
    val pick by rememberUpdatedState(onPick)
    val settingsVersion by app.settings.version.collectAsState()
    val lines = remember(settingsVersion, accent) { CadLineLook.from(app, accent) }
    val section = if (looks.sectionOn) {
        val n = doubleArrayOf(0.0, 0.0, 0.0).also { it[looks.sectionAxis] = if (looks.sectionFlip) -1.0 else 1.0 }
        val p = doubleArrayOf(0.0, 0.0, 0.0).also { it[looks.sectionAxis] = looks.sectionOffset }
        SectionPlane(V3(p[0], p[1], p[2]), V3(n[0], n[1], n[2]))
    } else null
    AndroidView(
        factory = { ctx -> CadGlView(ctx) { p, at -> pick(p, at) }.also { it.contentDescription = "3D view" } },
        modifier = Modifier.fillMaxSize().testTag("cad.viewport").semantics { contentDescription = "3D view, ${scene.bodies.size} bodies" },
        update = { v ->
            val c = bg.toArgb(); val a = accent.toArgb()
            v.r.background = floatArrayOf(((c shr 16) and 255) / 255f, ((c shr 8) and 255) / 255f, (c and 255) / 255f, 1f)
            v.r.accent = floatArrayOf(((a shr 16) and 255) / 255f, ((a shr 8) and 255) / 255f, (a and 255) / 255f, 1f)
            v.r.setColors(lines.sketch, lines.edge, lines.select)
            v.r.edgeWidthPx = lines.edgeWidth * v.resources.displayMetrics.density
            v.r.sketchWidthPx = lines.sketchWidth * v.resources.displayMetrics.density
            if (v.r.scene !== scene) v.r.setScene(scene, keepView = true)
            v.r.selection = selection
            v.filter = filter
            v.r.showEdges = looks.showEdges
            v.r.showGrid = looks.showGrid
            v.r.section = section
            if (angle != null && v.tag != angle.second) { v.tag = angle.second; v.r.setAngle(angle.first) }
            v.requestRender()
        },
    )
}

@Composable
private fun EmptyHint(modifier: Modifier, onStart: () -> Unit) {
    Surface(modifier.padding(horizontal = 24.dp).testTag("cad.empty"), shape = RoundedCornerShape(16.dp), color = MaterialTheme.colorScheme.surfaceContainerHigh) {
        Column(Modifier.padding(22.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Icon(Icons.Outlined.ViewInAr, null, Modifier.size(32.dp), tint = MaterialTheme.colorScheme.onSurfaceVariant)
            Text("Empty part", style = MaterialTheme.typography.titleMedium)
            Text("Draw a sketch on the ground plane, then extrude it into a solid.", style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = androidx.compose.ui.text.style.TextAlign.Center)
            Button(onClick = onStart, modifier = Modifier.padding(top = 4.dp).testTag("cad.startSketch")) { Icon(Icons.Outlined.Draw, null, Modifier.size(18.dp)); Spacer(Modifier.width(8.dp)); Text("Start a sketch") }
        }
    }
}

@Composable
private fun ViewControls(looks: CadLooks, modifier: Modifier, setAngle: (CadAngle) -> Unit) {
    var menu by remember { mutableStateOf(false) }
    Surface(modifier, shape = RoundedCornerShape(50), color = MaterialTheme.colorScheme.surfaceContainerHighest) {
        Row(Modifier.padding(horizontal = 4.dp)) {
            Box {
                ViewButton(Icons.Outlined.ViewInAr, "View", "View angle") { menu = true }
                DropdownMenu(menu, { menu = false }) { CadAngle.entries.forEach { a -> DropdownMenuItem({ Text(a.title) }, { setAngle(a); menu = false }) } }
            }
            ViewButton(Icons.Outlined.FitScreen, "Fit", "Reset view") { setAngle(CadAngle.STANDARD) }
            ViewButton(if (looks.showEdges) Icons.Outlined.FilterNone else Icons.Outlined.CropSquare, "Edges", if (looks.showEdges) "Hide edges" else "Show edges") { looks.showEdges = !looks.showEdges }
            ViewButton(if (looks.showGrid) Icons.Outlined.Grid4x4 else Icons.Outlined.CropSquare, "Grid", if (looks.showGrid) "Hide grid" else "Show grid") { looks.showGrid = !looks.showGrid }
        }
    }
}

@Composable
private fun ViewButton(icon: ImageVector, title: String, label: String, onClick: () -> Unit) {
    Column(Modifier.clip(RoundedCornerShape(10.dp)).clickable(onClick = onClick).semantics { contentDescription = label }.size(52.dp, 46.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.Center) {
        Icon(icon, null, Modifier.size(18.dp)); Text(title, style = MaterialTheme.typography.labelSmall)
    }
}

@Composable
private fun SectionPanel(looks: CadLooks, scene: CadScene) {
    val b = scene.bounds
    val lo = b?.first?.let { listOf(it.x, it.y, it.z)[looks.sectionAxis] } ?: -50.0
    val hi = b?.second?.let { listOf(it.x, it.y, it.z)[looks.sectionAxis] } ?: 50.0
    val range = if (hi - lo < 1e-6) (lo - 1)..(hi + 1) else lo..hi
    Surface(Modifier.width(300.dp).testTag("cad.section"), shape = RoundedCornerShape(14.dp), color = MaterialTheme.colorScheme.surfaceContainerHighest) {
        Column(Modifier.padding(12.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("Section", style = MaterialTheme.typography.titleSmall, modifier = Modifier.weight(1f))
                SingleChoiceSegmentedButtonRow(Modifier.width(132.dp)) {
                    listOf("X", "Y", "Z").forEachIndexed { i, t ->
                        SegmentedButton(selected = looks.sectionAxis == i, onClick = {
                            looks.sectionAxis = i
                            val l2 = b?.first?.let { listOf(it.x, it.y, it.z)[i] } ?: -50.0; val h2 = b?.second?.let { listOf(it.x, it.y, it.z)[i] } ?: 50.0
                            looks.sectionOffset = (l2 + h2) / 2
                        }, shape = SegmentedButtonDefaults.itemShape(i, 3)) { Text(t) }
                    }
                }
                IconButton(onClick = { looks.sectionFlip = !looks.sectionFlip }) { Icon(Icons.Outlined.SwapHoriz, "Flip side") }
            }
            Slider(looks.sectionOffset.coerceIn(range.start, range.endInclusive).toFloat(), { looks.sectionOffset = it.toDouble() }, valueRange = range.start.toFloat()..range.endInclusive.toFloat())
            Text("${listOf("X", "Y", "Z")[looks.sectionAxis]} = ${CadFormat.mm(looks.sectionOffset)}", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

@Composable
private fun MeasurePanel(scene: CadScene, lines: List<String>, onDone: () -> Unit) {
    Surface(Modifier.width(300.dp).testTag("cad.measure"), shape = RoundedCornerShape(14.dp), color = MaterialTheme.colorScheme.surfaceContainerHighest) {
        Column(Modifier.padding(start = 14.dp, end = 4.dp, bottom = 12.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("Measure", style = MaterialTheme.typography.titleSmall, modifier = Modifier.weight(1f))
                TextButton(onClick = onDone) { Text("Done") }
            }
            if (lines.isEmpty()) {
                val bodies = scene.bodies.filter { !it.hidden }
                val volume = bodies.sumOf { it.properties?.volume ?: 0.0 }
                val t = if (bodies.isEmpty()) "No bodies yet" else buildString {
                    append(if (bodies.size == 1) "1 body" else "${bodies.size} bodies"); append(", ${CadFormat.number(volume / 1000, 2)} cm³")
                    scene.bounds?.let { (a, b) -> val d = b - a; append("\n${CadFormat.number(d.x, 1)} × ${CadFormat.number(d.y, 1)} × ${CadFormat.number(d.z, 1)} mm") }
                }
                Text(t, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
            } else lines.forEach { Text(it, style = MaterialTheme.typography.bodyMedium) }
        }
    }
}

@Composable
private fun PartMenu(store: CadStore, editing: Boolean, scene: CadScene, onParameters: () -> Unit, onInterference: () -> Unit, onDrawing: (String) -> Unit, onNewDrawing: () -> Unit) {
    var open by remember { mutableStateOf(false) }
    var sub by remember { mutableStateOf("") }
    val doc = store.doc.value
    Box {
        IconButton(onClick = { open = true; sub = "" }, modifier = Modifier.testTag("cad.partmenu")) { Icon(Icons.Outlined.MoreVert, "Part tools") }
        DropdownMenu(open, { open = false }) {
            when (sub) {
                "planes" -> {
                    DropdownMenuItem({ Text("Top plane (XY)") }, { store.newSketch(PlaneRef(PlaneBase.XY)); open = false })
                    DropdownMenuItem({ Text("Front plane (XZ)") }, { store.newSketch(PlaneRef(PlaneBase.XZ)); open = false })
                    DropdownMenuItem({ Text("Right plane (YZ)") }, { store.newSketch(PlaneRef(PlaneBase.YZ)); open = false })
                    doc.features.take(doc.activeCount).filter { it.kind.isPlane }.forEach { f -> DropdownMenuItem({ Text(f.name) }, { store.newSketch(PlaneRef(PlaneBase.Datum(f.id))); open = false }) }
                }
                "drawings" -> {
                    doc.drawingList.forEach { s -> DropdownMenuItem({ Text(s.name) }, { onDrawing(s.id); open = false }) }
                    if (doc.drawingList.isNotEmpty()) HorizontalDivider()
                    DropdownMenuItem({ Text("New drawing") }, { onNewDrawing(); open = false }, leadingIcon = { Icon(Icons.Outlined.Add, null) })
                }
                else -> {
                    DropdownMenuItem({ Text("Sketch on a plane") }, { sub = "planes" }, enabled = !editing, leadingIcon = { Icon(Icons.Outlined.Grid4x4, null) }, trailingIcon = { Icon(Icons.Outlined.ChevronRight, null) })
                    DropdownMenuItem({ Text("Parameters") }, { onParameters(); open = false }, enabled = !editing, leadingIcon = { Icon(Icons.Outlined.Functions, null) })
                    DropdownMenuItem({ Text("Check interference") }, { onInterference(); open = false }, enabled = !editing && scene.bodies.count { !it.hidden } >= 2, leadingIcon = { Icon(Icons.Outlined.JoinInner, null) })
                    DropdownMenuItem({ Text("Drawings") }, { sub = "drawings" }, enabled = !editing && scene.bodies.isNotEmpty(), leadingIcon = { Icon(Icons.Outlined.Description, null) }, trailingIcon = { Icon(Icons.Outlined.ChevronRight, null) })
                }
            }
        }
    }
}

@Composable
private fun StripButton(title: String, icon: ImageVector, enabled: Boolean = true, on: Boolean = false, tag: String, onClick: () -> Unit) {
    val fg = when { !enabled -> MaterialTheme.colorScheme.onSurface.copy(alpha = 0.38f); on -> MaterialTheme.colorScheme.primary; else -> MaterialTheme.colorScheme.onSurface }
    Column(
        Modifier.padding(1.dp).clip(RoundedCornerShape(8.dp))
            .background(if (on) MaterialTheme.colorScheme.primary.copy(alpha = 0.16f) else Color.Transparent)
            .clickable(enabled = enabled, onClick = onClick).size(66.dp, 50.dp).testTag(tag).semantics { contentDescription = title },
        horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.Center,
    ) {
        Icon(icon, null, Modifier.size(20.dp), tint = fg)
        Text(title, style = MaterialTheme.typography.labelSmall, color = fg, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(horizontal = 2.dp))
    }
}

@Composable
private fun ToolStrip(store: CadStore, scene: CadScene, picks: List<CadPick>, editing: Boolean, measuring: Boolean, sectionOn: Boolean, sketchPlane: PlaneRef?,
                      onMeasure: () -> Unit, onSection: () -> Unit, onFind: () -> Unit) {
    val contextual = when {
        picks.any { it is CadPick.Edge } -> listOf(NewFeature.FILLET, NewFeature.CHAMFER)
        picks.any { it is CadPick.Face } -> listOf(NewFeature.PUSH_PULL, NewFeature.SHELL, NewFeature.DRAFT, NewFeature.HOLE, NewFeature.THREAD)
        picks.any { it is CadPick.Region } -> listOf(NewFeature.EXTRUDE, NewFeature.REVOLVE, NewFeature.SWEEP)
        picks.any { it is CadPick.Body } -> listOf(NewFeature.MOVE, NewFeature.PATTERN, NewFeature.MIRROR, NewFeature.COMBINE)
        else -> emptyList()
    }
    val everyday = listOf(NewFeature.EXTRUDE, NewFeature.REVOLVE, NewFeature.HOLE, NewFeature.FILLET, NewFeature.CHAMFER, NewFeature.SHELL, NewFeature.PATTERN, NewFeature.MIRROR, NewFeature.COMBINE).filter { it !in contextual }
    fun missing(f: NewFeature): String? = when (f) {
        NewFeature.EXTRUDE, NewFeature.REVOLVE, NewFeature.SWEEP, NewFeature.LOFT -> if (scene.sketches.isEmpty()) "Draw a sketch first, then ${f.title.lowercase()} it." else null
        NewFeature.HOLE, NewFeature.THREAD, NewFeature.FILLET, NewFeature.CHAMFER, NewFeature.SHELL, NewFeature.DRAFT, NewFeature.PUSH_PULL,
        NewFeature.PATTERN, NewFeature.MIRROR, NewFeature.COMBINE, NewFeature.MOVE -> if (scene.bodies.isEmpty()) "Make a body first. Start with Sketch, then Extrude." else null
        else -> null
    }
    var more by remember { mutableStateOf(false) }
    Surface(color = MaterialTheme.colorScheme.surfaceContainer) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Row(Modifier.weight(1f).horizontalScroll(rememberScrollState()).padding(start = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                StripButton(if (sketchPlane == null) "Sketch" else "On face", Icons.Outlined.Draw, enabled = !editing, tag = "cad.tool.sketch") { store.newSketch(sketchPlane ?: PlaneRef(PlaneBase.XY)) }
                VerticalDivider(Modifier.height(32.dp).padding(horizontal = 3.dp))
                if (contextual.isNotEmpty()) {
                    contextual.forEach { f -> StripButton(f.title, f.icon, enabled = !editing && missing(f) == null, tag = "cad.tool.${f.name.lowercase()}") { store.start(f) } }
                    VerticalDivider(Modifier.height(32.dp).padding(horizontal = 3.dp))
                }
                everyday.forEach { f -> StripButton(f.title, f.icon, enabled = !editing && missing(f) == null, tag = "cad.tool.${f.name.lowercase()}") { store.start(f) } }
            }
            VerticalDivider(Modifier.height(32.dp))
            Box {
                StripButton("More", Icons.Outlined.MoreHoriz, enabled = !editing, tag = "cad.more") { more = true }
                DropdownMenu(more, { more = false }) {
                    DropdownMenuItem({ Text("Find tool") }, { more = false; onFind() }, leadingIcon = { Icon(Icons.Outlined.Search, null) })
                    DropdownMenuItem({ Text(if (measuring) "Stop measuring" else "Measure") }, { more = false; onMeasure() }, leadingIcon = { Icon(Icons.Outlined.Straighten, null) })
                    DropdownMenuItem({ Text(if (sectionOn) "Close section" else "Section view") }, { more = false; onSection() }, leadingIcon = { Icon(Icons.Outlined.VerticalSplit, null) })
                    NEW_FEATURE_GROUPS.forEach { g ->
                        HorizontalDivider()
                        Text(g, Modifier.padding(horizontal = 12.dp, vertical = 4.dp), style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        NewFeature.entries.filter { it.group == g }.forEach { f ->
                            DropdownMenuItem({ Text(f.title) }, { more = false; store.start(f) }, enabled = missing(f) == null, leadingIcon = { Icon(f.icon, null) })
                        }
                    }
                }
            }
            StripButton("Measure", Icons.Outlined.Straighten, on = measuring, tag = "cad.measureTool", onClick = onMeasure)
        }
    }
}

@Composable
private fun ToolFinder(store: CadStore, onDismiss: () -> Unit) {
    var query by remember { mutableStateOf("") }
    val q = query.trim().lowercase()
    val matches = if (q.isEmpty()) NewFeature.entries else NewFeature.entries.filter { "${it.title} ${it.summary} ${it.group}".lowercase().contains(q) }
    Dialog(onDismissRequest = onDismiss, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Surface(Modifier.fillMaxWidth(0.94f).fillMaxHeight(0.85f).testTag("cad.finder"), shape = RoundedCornerShape(16.dp), color = MaterialTheme.colorScheme.surfaceContainerLow) {
            Column {
                Row(Modifier.padding(start = 16.dp, end = 4.dp, top = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text("Find tool", style = MaterialTheme.typography.titleMedium, modifier = Modifier.weight(1f))
                    TextButton(onClick = onDismiss) { Text("Close") }
                }
                OutlinedTextField(query, { query = it }, singleLine = true, placeholder = { Text("Tool name or what it does") }, leadingIcon = { Icon(Icons.Outlined.Search, null) },
                    modifier = Modifier.fillMaxWidth().padding(horizontal = 12.dp).testTag("cad.finder.query"))
                if (matches.isEmpty()) Text("No tools match “$query”.", Modifier.padding(24.dp), color = MaterialTheme.colorScheme.onSurfaceVariant)
                LazyColumn(Modifier.fillMaxSize().padding(top = 8.dp)) {
                    NEW_FEATURE_GROUPS.forEach { g ->
                        val tools = matches.filter { it.group == g }
                        if (tools.isNotEmpty()) {
                            item { Text(g, Modifier.padding(horizontal = 16.dp, vertical = 6.dp), style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.onSurfaceVariant) }
                            items(tools) { f ->
                                Row(Modifier.fillMaxWidth().clickable { onDismiss(); store.start(f) }.padding(horizontal = 16.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
                                    Icon(f.icon, null, Modifier.size(22.dp))
                                    Column(Modifier.padding(start = 14.dp)) {
                                        Text(f.title); Text(f.summary, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun HistoryPanel(
    store: CadStore, doc: CadDocument, scene: CadScene, selection: List<CadPick>, edit: EditSession?, expanded: Boolean, maxHeight: androidx.compose.ui.unit.Dp,
    onToggle: () -> Unit, renameFeature: (CadFeature) -> Unit, renameBody: (Int) -> Unit,
) {
    val picking = edit?.field == PickField.FEATURES
    Surface(color = MaterialTheme.colorScheme.surfaceContainerLow, modifier = Modifier.testTag("cad.history")) {
        Column(Modifier.navigationBarsPadding()) {
            Row(Modifier.fillMaxWidth().clickable(onClick = onToggle).padding(horizontal = 16.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                Text("History", style = MaterialTheme.typography.titleSmall)
                Text("  ${doc.features.size} ${if (doc.features.size == 1) "feature" else "features"} · ${scene.bodies.size} ${if (scene.bodies.size == 1) "body" else "bodies"}",
                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.weight(1f))
                Icon(if (expanded) Icons.Outlined.ExpandMore else Icons.Outlined.ExpandLess, if (expanded) "Hide history" else "Show history")
            }
            if (expanded) LazyColumn(Modifier.heightIn(max = maxHeight * 0.7f)) {
                doc.features.forEachIndexed { i, f ->
                    item(key = f.id) { FeatureRow(store, doc, f, i, edit, picking, renameFeature) }
                    if (doc.rollback == i + 1 && i + 1 < doc.features.size) item(key = "rollback") {
                        Row(Modifier.fillMaxWidth().clickable { store.setRollback(null) }.padding(horizontal = 16.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                            HorizontalDivider(Modifier.weight(1f), thickness = 2.dp, color = MaterialTheme.colorScheme.primary)
                            Text("  Roll forward  ", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.primary)
                            HorizontalDivider(Modifier.weight(1f), thickness = 2.dp, color = MaterialTheme.colorScheme.primary)
                        }
                    }
                }
                if (scene.bodies.isNotEmpty()) {
                    item { Text("Bodies", Modifier.padding(start = 16.dp, top = 10.dp, bottom = 4.dp), style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.onSurfaceVariant) }
                    items(scene.bodies.size) { i -> BodyRow(store, scene.bodies[i], i, CadPick.Body(i) in selection, edit != null, renameBody) }
                }
            }
        }
    }
}

@Composable
private fun FeatureRow(store: CadStore, doc: CadDocument, f: CadFeature, i: Int, edit: EditSession?, picking: Boolean, rename: (CadFeature) -> Unit) {
    val active = i < doc.activeCount
    val error = store.featureError(f.id)
    val included = when (val k = edit?.feature?.kind) { is FeatureKind.Pattern -> f.id in k.features; is FeatureKind.Mirror -> f.id in k.features; else -> false }
    val editing = edit?.index == i
    var menu by remember { mutableStateOf(false) }
    val red = LocalStatusColors.current.red
    Box {
        Row(
            Modifier.fillMaxWidth()
                .background(if (editing) MaterialTheme.colorScheme.primary.copy(alpha = 0.12f) else Color.Transparent)
                .clickable { if (picking) store.toggleFeatureInEdit(f.id) else store.beginEditing(f.id) }
                .padding(start = 16.dp, end = 4.dp).heightIn(min = 44.dp).testTag("cad.feature.$i"),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Icon(f.kind.icon, null, Modifier.size(20.dp), tint = if (error != null) red else MaterialTheme.colorScheme.primary)
            Text(f.name, Modifier.padding(start = 12.dp).weight(1f), textDecoration = if (f.suppressed) TextDecoration.LineThrough else null,
                color = if (active && !f.suppressed) MaterialTheme.colorScheme.onSurface else MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
            if (error != null) Icon(Icons.Outlined.Warning, error, Modifier.size(18.dp), tint = red)
            if (f.kind.isSketch || f.kind.isPlane) {
                val hidden = f.id in doc.hiddenSketches
                IconButton(onClick = { store.toggleSketchHidden(f.id) }) { Icon(if (hidden) Icons.Outlined.VisibilityOff else Icons.Outlined.Visibility, if (hidden) "Show ${f.kind.typeName.lowercase()}" else "Hide ${f.kind.typeName.lowercase()}", tint = MaterialTheme.colorScheme.onSurfaceVariant) }
            }
            if (picking && included) Icon(Icons.Outlined.Check, "Included", tint = MaterialTheme.colorScheme.primary)
            IconButton(onClick = { menu = true }) { Icon(Icons.Outlined.MoreVert, "More for ${f.name}", tint = MaterialTheme.colorScheme.onSurfaceVariant) }
        }
        DropdownMenu(menu, { menu = false }) {
            DropdownMenuItem({ Text("Edit") }, { menu = false; store.beginEditing(f.id) })
            DropdownMenuItem({ Text("Rename") }, { menu = false; rename(f) })
            DropdownMenuItem({ Text(if (f.suppressed) "Unsuppress" else "Suppress") }, { menu = false; store.toggleSuppressed(f.id) })
            DropdownMenuItem({ Text("Roll back to here") }, { menu = false; store.setRollback(i + 1) })
            if (i > 0) DropdownMenuItem({ Text("Move up") }, { menu = false; store.moveFeature(i, i - 1) })
            if (i + 1 < doc.features.size) DropdownMenuItem({ Text("Move down") }, { menu = false; store.moveFeature(i, i + 2) })
            HorizontalDivider()
            DropdownMenuItem({ Text("Delete", color = MaterialTheme.colorScheme.error) }, { menu = false; store.deleteFeature(f.id) })
        }
    }
}

@Composable
private fun BodyRow(store: CadStore, b: SceneBody, i: Int, selected: Boolean, editing: Boolean, rename: (Int) -> Unit) {
    var menu by remember { mutableStateOf(false) }
    val c = CadRenderer.colorOf(b.colorHex)
    Box {
        Row(
            Modifier.fillMaxWidth()
                .background(if (selected) MaterialTheme.colorScheme.primary.copy(alpha = 0.12f) else Color.Transparent)
                .clickable {
                    if (editing) store.apply(CadPick.Body(i), null)
                    else store.selection.value = if (selected) store.selection.value - CadPick.Body(i) else store.selection.value + CadPick.Body(i)
                }
                .padding(start = 16.dp, end = 4.dp).heightIn(min = 44.dp).testTag("cad.body.$i"),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Box(Modifier.size(12.dp).clip(CircleShape).background(Color(c[0], c[1], c[2])))
            Text(b.name, Modifier.padding(start = 12.dp).weight(1f), color = if (b.hidden) MaterialTheme.colorScheme.onSurfaceVariant else MaterialTheme.colorScheme.onSurface)
            b.properties?.volume?.let { Text("${CadFormat.number(it / 1000, 2)} cm³", style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant) }
            IconButton(onClick = { store.toggleBodyHidden(i) }) { Icon(if (b.hidden) Icons.Outlined.VisibilityOff else Icons.Outlined.Visibility, if (b.hidden) "Show ${b.name}" else "Hide ${b.name}", tint = MaterialTheme.colorScheme.onSurfaceVariant) }
            IconButton(onClick = { menu = true }) { Icon(Icons.Outlined.MoreVert, "More for ${b.name}", tint = MaterialTheme.colorScheme.onSurfaceVariant) }
        }
        DropdownMenu(menu, { menu = false }) {
            DropdownMenuItem({ Text("Rename") }, { menu = false; rename(i) })
            PALETTE.forEach { (name, hex) ->
                val col = CadRenderer.colorOf(hex)
                DropdownMenuItem({ Text(name) }, { menu = false; store.setBodyColor(i, hex) }, leadingIcon = { Box(Modifier.size(14.dp).clip(CircleShape).background(Color(col[0], col[1], col[2]))) })
            }
            DropdownMenuItem({ Text("Default color") }, { menu = false; store.setBodyColor(i, null) })
            DropdownMenuItem({ Text(if (b.hidden) "Show" else "Hide") }, { menu = false; store.toggleBodyHidden(i) })
        }
    }
}

@Composable
fun NameDialog(title: String, initial: String, onDismiss: () -> Unit, onSave: (String) -> Unit) {
    var text by remember { mutableStateOf(initial) }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(title) },
        text = { OutlinedTextField(text, { text = it }, singleLine = true, label = { Text("Name") }, modifier = Modifier.fillMaxWidth().testTag("name.field")) },
        confirmButton = { TextButton(onClick = { onSave(text); onDismiss() }, enabled = text.isNotBlank()) { Text("Rename") } },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Cancel") } },
    )
}
