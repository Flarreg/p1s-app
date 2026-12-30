package com.printdeck.android.ui.cad

import com.printdeck.android.ui.OutlinedButton
import com.printdeck.android.ui.SegmentedButton
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.Redo
import androidx.compose.material.icons.automirrored.outlined.Undo
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import com.printdeck.android.model.cad.*
import kotlin.math.hypot
import kotlin.math.min

// A drawing sheet of the part, as the iPad's DrawingScreen: views, dimensions
// and notes on a white sheet, exported as PDF or DXF.

@Composable
fun DrawingScreen(store: CadStore, sheetId: String, onClose: () -> Unit) {
    val editor = remember(sheetId) { DrawingEditor(store, sheetId) }
    val rev by editor.rev.collectAsState()
    val doc by store.doc.collectAsState()
    val scene by store.scene.collectAsState()
    val context = LocalContext.current
    val density = LocalDensity.current.density
    var zoom by remember { mutableFloatStateOf(1f) }
    var pan by remember { mutableStateOf(Offset.Zero) }
    var showSettings by remember { mutableStateOf(false) }
    var addMenu by remember { mutableStateOf(false) }
    var exportMenu by remember { mutableStateOf(false) }
    rev.let { }
    val sheet = doc.drawingList.firstOrNull { it.id == sheetId } ?: DrawingSheet()
    LaunchedEffect(scene.generation, sheet.views.map { "${it.id}${it.kind}${it.showHidden}" }) { editor.refresh() }
    LaunchedEffect(Unit) { if (editor.sheet.views.isEmpty() && store.scene.value.bodies.isNotEmpty()) editor.addStandardViews() }

    Column(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.surface).testTag("drawing.screen")) {
        Surface(color = MaterialTheme.colorScheme.surfaceContainer) {
            Column(Modifier.statusBarsPadding()) {
                Row(Modifier.fillMaxWidth().padding(horizontal = 2.dp), verticalAlignment = Alignment.CenterVertically) {
                    TextButton(onClick = onClose, modifier = Modifier.testTag("drawing.done")) { Text("Done") }
                    Text(sheet.name, style = MaterialTheme.typography.titleMedium, modifier = Modifier.weight(1f), maxLines = 1)
                    IconButton(onClick = { store.undo() }, enabled = store.undoName != null) { Icon(Icons.AutoMirrored.Outlined.Undo, "Undo") }
                    IconButton(onClick = { store.redo() }, enabled = store.redoName != null) { Icon(Icons.AutoMirrored.Outlined.Redo, "Redo") }
                    Box {
                        IconButton(onClick = { addMenu = true }, modifier = Modifier.testTag("drawing.add")) { Icon(Icons.Outlined.Add, "Add") }
                        DropdownMenu(addMenu, { addMenu = false }) {
                            DropdownMenuItem({ Text("Standard views") }, { addMenu = false; editor.addStandardViews() })
                            HorizontalDivider()
                            DrawingViewKind.entries.forEach { k -> DropdownMenuItem({ Text(k.title) }, { addMenu = false; editor.addView(k) }) }
                            HorizontalDivider()
                            DropdownMenuItem({ Text("Overall dimensions") }, { addMenu = false; editor.addOverallDimensions() }, enabled = sheet.views.isNotEmpty())
                        }
                    }
                    IconButton(onClick = { showSettings = true }) { Icon(Icons.Outlined.Description, "Sheet") }
                    Box {
                        IconButton(onClick = { exportMenu = true }, modifier = Modifier.testTag("drawing.export")) { Icon(Icons.Outlined.IosShare, "Export") }
                        DropdownMenu(exportMenu, { exportMenu = false }) {
                            DropdownMenuItem({ Text("PDF") }, { exportMenu = false; runCatching { editor.exportPdf(store.exportDir) }.onSuccess { shareFile(context, it, "application/pdf") }.onFailure { store.message.value = it.message } })
                            DropdownMenuItem({ Text("DXF") }, { exportMenu = false; runCatching { editor.exportDxf(store.exportDir) }.onSuccess { shareFile(context, it, "image/vnd.dxf") }.onFailure { store.message.value = it.message } })
                        }
                    }
                }
                Row(Modifier.fillMaxWidth().padding(horizontal = 10.dp, vertical = 4.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    SingleChoiceSegmentedButtonRow(Modifier.weight(1f)) {
                        listOf("Select" to DrawingEditor.Tool.SELECT, "Dimension" to DrawingEditor.Tool.DIMENSION, "Note" to DrawingEditor.Tool.NOTE).forEachIndexed { i, (t, tool) ->
                            SegmentedButton(selected = editor.tool == tool, onClick = { editor.tool = tool }, shape = SegmentedButtonDefaults.itemShape(i, 3), modifier = Modifier.testTag("drawing.tool.${tool.name.lowercase()}")) { Text(t, maxLines = 1) }
                        }
                    }
                }
                Row(Modifier.fillMaxWidth().padding(horizontal = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                    if (editor.tool == DrawingEditor.Tool.DIMENSION) {
                        var open by remember { mutableStateOf(false) }
                        Box {
                            TextButton(onClick = { open = true }) { Text(editor.dimensionKind.title); Icon(Icons.Outlined.ArrowDropDown, null) }
                            DropdownMenu(open, { open = false }) { DimensionKind.entries.forEach { k -> DropdownMenuItem({ Text(k.title) }, { editor.dimensionKind = k; open = false }) } }
                        }
                    }
                    when (val sel = editor.selection) {
                        is DrawingEditor.Item.View -> sheet.views.firstOrNull { it.id == sel.id }?.let { v ->
                            var open by remember { mutableStateOf(false) }
                            Box {
                                TextButton(onClick = { open = true }) { Text("View"); Icon(Icons.Outlined.ArrowDropDown, null) }
                                DropdownMenu(open, { open = false }) {
                                    DropdownMenuItem({ Text(if (v.showHidden) "Hide hidden lines" else "Show hidden lines") }, {
                                        open = false; editor.change("Hidden lines") { s -> s.copy(views = s.views.map { if (it.id == v.id) it.copy(showHidden = !v.showHidden) else it }) }
                                    })
                                    HorizontalDivider()
                                    DropdownMenuItem({ Text("Sheet scale") }, { open = false; editor.change("View scale") { s -> s.copy(views = s.views.map { if (it.id == v.id) it.copy(scale = null) else it }) } })
                                    listOf(10.0, 5.0, 2.0, 1.0, 0.5, 0.2, 0.1).forEach { sc ->
                                        DropdownMenuItem({ Text("Scale ${DrawingEditor.scaleText(sc)}") }, { open = false; editor.change("View scale") { s -> s.copy(views = s.views.map { if (it.id == v.id) it.copy(scale = sc) else it }) } })
                                    }
                                }
                            }
                        }
                        is DrawingEditor.Item.Note -> TextButton(onClick = { editor.editingNote = sel.id }) { Text("Edit note") }
                        else -> {}
                    }
                    Spacer(Modifier.weight(1f))
                    TextButton(onClick = { editor.deleteSelection() }, enabled = editor.selection != null, modifier = Modifier.testTag("drawing.delete")) { Text("Delete") }
                }
            }
        }
        // The sheet.
        Box(Modifier.weight(1f).fillMaxWidth().background(MaterialTheme.colorScheme.surfaceContainerLowest)) {
            var size by remember { mutableStateOf(androidx.compose.ui.geometry.Size.Zero) }
            fun k(): Double { val fit = min(size.width / sheet.size.w, size.height / sheet.size.h) * 0.94; return fit * zoom }
            fun origin(): Offset { val kk = k(); return Offset(((size.width - sheet.size.w * kk) / 2).toFloat() + pan.x, ((size.height - sheet.size.h * kk) / 2).toFloat() + pan.y) }
            fun toSheet(p: Offset): V2 { val o = origin(); val kk = k(); return V2((p.x - o.x) / kk, sheet.size.h - (p.y - o.y) / kk) }
            Canvas(
                Modifier.fillMaxSize().testTag("drawing.sheet").semantics { contentDescription = "${sheet.views.size} views, ${sheet.dimensions.size} dimensions" }
                    .pointerInput(sheetId) {
                        awaitEachGesture {
                            val down = awaitFirstDown(requireUnconsumed = false)
                            val start = toSheet(down.position)
                            var moved = false; var multi = false
                            var last = down.position
                            var lastSpan = 0f
                            // Dragging a selected item moves it; anything else pans.
                            val item = if (editor.tool == DrawingEditor.Tool.SELECT) editor.hit(start, 12 * density / k())?.takeIf { it == editor.selection } else null
                            val s0 = editor.sheet
                            val origin0: V2 = when (item) {
                                is DrawingEditor.Item.View -> s0.views.firstOrNull { it.id == item.id }?.let { V2(it.x, it.y) } ?: V2(0.0, 0.0)
                                is DrawingEditor.Item.Dimension -> V2(s0.dimensions.firstOrNull { it.id == item.id }?.offset ?: 0.0, 0.0)
                                is DrawingEditor.Item.Note -> s0.notes.firstOrNull { it.id == item.id }?.let { V2(it.x, it.y) } ?: V2(0.0, 0.0)
                                null -> V2(0.0, 0.0)
                            }
                            var gesture = false
                            while (true) {
                                val ev = awaitPointerEvent()
                                val pressed = ev.changes.filter { it.pressed }
                                if (pressed.isEmpty()) {
                                    if (!moved && !multi) editor.tap(toSheet(last), 12 * density / k())
                                    if (gesture) store.endGesture("Move")
                                    break
                                }
                                if (pressed.size >= 2) {
                                    multi = true
                                    val c = pressed.fold(Offset.Zero) { a, p -> a + p.position } / pressed.size.toFloat()
                                    val span = pressed.map { (it.position - c).getDistance() }.average().toFloat()
                                    if (lastSpan > 0f) zoom = (zoom * span / lastSpan).coerceIn(0.3f, 30f)
                                    lastSpan = span
                                    ev.changes.forEach { it.consume() }
                                    continue
                                }
                                val ch = pressed.first()
                                if (!ch.positionChanged()) continue
                                val p = ch.position
                                if (hypot(p.x - down.position.x, p.y - down.position.y) > 6 * density) moved = true
                                if (moved && !multi) {
                                    if (item != null) {
                                        if (!gesture) { store.beginGesture(); gesture = true }
                                        val delta = toSheet(p) - start
                                        editor.change("Move") { s -> moveItem(editor, s, item, origin0, delta) }
                                    } else pan += p - last
                                }
                                last = p
                                ch.consume()
                            }
                        }
                    }
            ) {
                size = this.size
                rev.let { }
                val kk = k(); val o = origin()
                val pending = editor.pending?.let { (vid, pt) -> editor.sheet.views.firstOrNull { it.id == vid }?.let { editor.sheetPoint(pt, it) } }
                drawIntoCanvas { c ->
                    c.nativeCanvas.save()
                    c.nativeCanvas.translate(o.x, o.y)
                    DrawingRenderer.draw(c.nativeCanvas, editor.sheet, editor, kk, forPrint = false, highlight = editor.selection, pending = pending)
                    c.nativeCanvas.restore()
                }
            }
            Surface(Modifier.align(Alignment.BottomCenter).padding(12.dp).navigationBarsPadding(), shape = RoundedCornerShape(50), color = MaterialTheme.colorScheme.surfaceContainerHighest) {
                Row(Modifier.padding(horizontal = 14.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                    if (editor.computing) { CircularProgressIndicator(Modifier.size(14.dp), strokeWidth = 2.dp); Spacer(Modifier.width(8.dp)) }
                    Text(
                        when {
                            editor.computing -> "Projecting views…"
                            sheet.views.isEmpty() -> "Add standard views to start"
                            editor.tool == DrawingEditor.Tool.SELECT -> "Drag the selected view, dimension or note to move it"
                            editor.tool == DrawingEditor.Tool.DIMENSION -> if (editor.pending == null) "Tap a corner or a circle" else "Tap the second corner in the same view"
                            else -> "Tap where the note goes"
                        },
                        style = MaterialTheme.typography.labelMedium,
                    )
                }
            }
        }
    }

    editor.editingNote?.let { id ->
        var text by remember(id) { mutableStateOf(editor.sheet.notes.firstOrNull { it.id == id }?.text ?: "") }
        AlertDialog(
            onDismissRequest = { editor.editingNote = null },
            title = { Text("Note") },
            text = { OutlinedTextField(text, { text = it }, label = { Text("Text") }, modifier = Modifier.fillMaxWidth().testTag("drawing.note.text")) },
            confirmButton = { TextButton(onClick = { val t = text; editor.change("Edit note") { s -> s.copy(notes = s.notes.map { if (it.id == id) it.copy(text = t) else it }) }; editor.editingNote = null }) { Text("Done") } },
            dismissButton = { TextButton(onClick = { editor.editingNote = null }) { Text("Cancel") } },
        )
    }
    if (showSettings) SheetSettings(editor) { showSettings = false }
}

private fun moveItem(editor: DrawingEditor, s: DrawingSheet, item: DrawingEditor.Item, origin: V2, delta: V2): DrawingSheet = when (item) {
    is DrawingEditor.Item.View -> s.copy(views = s.views.map { if (it.id == item.id) it.copy(x = origin.x + delta.x, y = origin.y + delta.y) else it })
    is DrawingEditor.Item.Note -> s.copy(notes = s.notes.map { if (it.id == item.id) it.copy(x = origin.x + delta.x, y = origin.y + delta.y) else it })
    is DrawingEditor.Item.Dimension -> s.copy(dimensions = s.dimensions.map { dim ->
        if (dim.id != item.id) return@map dim
        val v = s.views.firstOrNull { it.id == dim.view } ?: return@map dim
        val n: V2 = when (dim.kind) {
            DimensionKind.HORIZONTAL -> V2(0.0, 1.0)
            DimensionKind.VERTICAL -> V2(-1.0, 0.0)
            DimensionKind.DIAMETER, DimensionKind.RADIUS -> { val a = editor.sheetPoint(dim.a, v); val b = editor.sheetPoint(dim.b, v); val d = b - a; if (d.length > 1e-9) d * (1 / d.length) else V2(0.0, 1.0) }
            else -> { val d = dim.b - dim.a; val u = if (d.length > 1e-9) d * (1 / d.length) else V2(1.0, 0.0); V2(-u.y, u.x) }
        }
        dim.copy(offset = origin.x + delta.x * n.x + delta.y * n.y)
    })
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun SheetSettings(editor: DrawingEditor, onDismiss: () -> Unit) {
    val s = editor.sheet
    CadSheet("Sheet", "drawing.settings", onDismiss, actions = { TextButton(onClick = onDismiss) { Text("Done") } }) {
        Column(Modifier.verticalScroll(rememberScrollState()).padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            @Composable fun field(label: String, value: String, name: String, set: (DrawingSheet, String) -> DrawingSheet) {
                var t by remember(label) { mutableStateOf(value) }
                OutlinedTextField(t, { t = it; editor.change(name) { sh -> set(sh, it) } }, singleLine = true, label = { Text(label) }, modifier = Modifier.fillMaxWidth())
            }
            Text("Sheet", style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.onSurfaceVariant)
            field("Name", s.name, "Rename sheet") { sh, v -> sh.copy(name = v) }
            @Composable fun <T> menu(label: String, value: String, options: List<Pair<String, T>>, set: (T) -> Unit) {
                var open by remember { mutableStateOf(false) }
                Box {
                    OutlinedButton(onClick = { open = true }, modifier = Modifier.fillMaxWidth()) { Text("$label: $value", Modifier.weight(1f)); Icon(Icons.Outlined.ArrowDropDown, null) }
                    DropdownMenu(open, { open = false }) { options.forEach { (t, v) -> DropdownMenuItem({ Text(t) }, { set(v); open = false }) } }
                }
            }
            menu("Size", s.size.title, SheetSize.entries.map { it.title to it }) { v -> editor.change("Sheet size") { it.copy(size = v) } }
            menu("Scale", DrawingEditor.scaleText(s.scale), DrawingEditor.SCALES.map { DrawingEditor.scaleText(it) to it }) { v -> editor.change("Sheet scale") { it.copy(scale = v) } }
            menu("Projection", if (s.firstAngle) "First angle (ISO)" else "Third angle (ASME)", listOf("Third angle (ASME)" to false, "First angle (ISO)" to true)) { v -> editor.change("Projection") { it.copy(firstAngle = v) } }
            Text("Title block", Modifier.padding(top = 8.dp), style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.onSurfaceVariant)
            field("Title", s.title, "Title") { sh, v -> sh.copy(title = v) }
            field("Part number", s.partNumber, "Part number") { sh, v -> sh.copy(partNumber = v) }
            field("Material", s.material, "Material") { sh, v -> sh.copy(material = v) }
            field("Drawn by", s.drawnBy, "Drawn by") { sh, v -> sh.copy(drawnBy = v) }
            field("Revision", s.revision, "Revision") { sh, v -> sh.copy(revision = v) }
            var picking by remember { mutableStateOf(false) }
            OutlinedButton(onClick = { picking = true }, modifier = Modifier.fillMaxWidth()) { Text("Date: ${java.text.DateFormat.getDateInstance().format(java.util.Date(s.date))}") }
            if (picking) {
                val state = rememberDatePickerState(initialSelectedDateMillis = s.date)
                DatePickerDialog(onDismissRequest = { picking = false }, confirmButton = {
                    TextButton(onClick = { state.selectedDateMillis?.let { d -> editor.change("Date") { it.copy(date = d) } }; picking = false }) { Text("Done") }
                }) { DatePicker(state) }
            }
        }
    }
}

