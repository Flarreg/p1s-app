package com.printdeck.android.ui.cad

import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.Redo
import androidx.compose.material.icons.automirrored.outlined.Undo
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.AssistChip
import androidx.compose.material3.Button
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.VerticalDivider
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import com.printdeck.android.model.cad.CadFormat
import com.printdeck.android.model.cad.CadStore
import com.printdeck.android.model.cad.SketchConstraint
import com.printdeck.android.model.cad.SketchEditorModel
import com.printdeck.android.model.cad.SketchItem
import com.printdeck.android.model.cad.SketchTool
import com.printdeck.android.model.cad.V2
import com.printdeck.android.model.cad.ValueParser
import com.printdeck.android.ui.theme.LocalStatusColors
import kotlin.math.PI
import kotlin.math.roundToInt

fun SketchTool.icon(): ImageVector = when (this) {
    SketchTool.SELECT -> Icons.Outlined.NearMe
    SketchTool.LINE -> Icons.Outlined.Polyline
    SketchTool.RECTANGLE -> Icons.Outlined.CropSquare
    SketchTool.CENTER_RECTANGLE -> Icons.Outlined.CenterFocusStrong
    SketchTool.CIRCLE -> Icons.Outlined.RadioButtonUnchecked
    SketchTool.ARC -> Icons.Outlined.Looks
    SketchTool.ARC3 -> Icons.Outlined.Gesture
    SketchTool.POLYGON -> Icons.Outlined.Hexagon
    SketchTool.SLOT -> Icons.Outlined.Commit
    SketchTool.SPLINE -> Icons.Outlined.Timeline
    SketchTool.POINT -> Icons.Outlined.FiberManualRecord
    SketchTool.DIMENSION -> Icons.Outlined.Straighten
    SketchTool.COINCIDENT -> Icons.Outlined.Adjust
    SketchTool.HORIZONTAL -> Icons.Outlined.HorizontalRule
    SketchTool.VERTICAL -> Icons.Outlined.MoreVert
    SketchTool.PARALLEL -> Icons.Outlined.DragHandle
    SketchTool.PERPENDICULAR -> Icons.Outlined.SquareFoot
    SketchTool.TANGENT -> Icons.Outlined.TurnSlightRight
    SketchTool.EQUAL -> Icons.Outlined.Reorder
    SketchTool.CONCENTRIC -> Icons.Outlined.TripOrigin
    SketchTool.MIDPOINT -> Icons.Outlined.VerticalAlignCenter
    SketchTool.SYMMETRIC -> Icons.Outlined.Flip
    SketchTool.FIX -> Icons.Outlined.Lock
    SketchTool.TRIM -> Icons.Outlined.ContentCut
    SketchTool.OFFSET -> Icons.Outlined.FilterNone
    SketchTool.FILLET -> Icons.Outlined.RoundedCorner
    SketchTool.MIRROR -> Icons.Outlined.Flip
    SketchTool.PROJECT -> Icons.Outlined.MoveDown
}

private fun toolHint(t: SketchTool) = when (t) {
    SketchTool.SPLINE -> "Tap fit points in order. Tap the first point again to close the curve, or the last point again to end it. Drag a fit point to reshape."
    SketchTool.DIMENSION -> "Tap a line for its length, two points for a distance, a circle for its diameter, or two lines for their angle. Tap a value to change it."
    SketchTool.COINCIDENT -> "Tap two points, or a point and a curve."
    SketchTool.HORIZONTAL, SketchTool.VERTICAL -> "Tap a line, or two points."
    SketchTool.PARALLEL, SketchTool.PERPENDICULAR -> "Tap two lines."
    SketchTool.EQUAL -> "Tap two lines, or two circles or arcs."
    SketchTool.TANGENT -> "Tap a line and an arc or circle, or two arcs."
    SketchTool.CONCENTRIC -> "Tap two circles or arcs."
    SketchTool.MIDPOINT -> "Tap a point, then the line it should sit at the middle of."
    SketchTool.SYMMETRIC -> "Tap two points, then the line they mirror across."
    SketchTool.FIX -> "Tap a point to lock it where it is."
    SketchTool.TRIM -> "Tap the piece of a curve to cut away, up to where other curves cross it. A curve that nothing crosses is deleted."
    SketchTool.OFFSET -> "Tap a curve to pick its connected chain, then tap the side to offset to."
    SketchTool.FILLET -> "Tap a corner where two lines meet to round it."
    SketchTool.MIRROR -> "Select curves with the Select tool, then come back and tap the line to mirror across."
    SketchTool.PROJECT -> "Tap a model edge behind the sketch to turn it into fixed sketch geometry."
    else -> ""
}

private enum class PatternKind { LINEAR, CIRCULAR }

/** The full-screen sketch editor, laid out for a phone held upright. */
@Composable
fun SketchEditorScreen(model: SketchEditorModel, store: CadStore) {
    val rev by model.rev.collectAsState()
    val data by model.data.collectAsState()
    var fitRequest by remember { mutableIntStateOf(0) }
    var name by remember(model) { mutableStateOf(model.name) }
    rev.let { }
    Box(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.surface).testTag("sketch.editor")) {
        Column(Modifier.fillMaxSize()) {
            // Top bar.
            Surface(color = MaterialTheme.colorScheme.surfaceContainer) {
                Row(Modifier.fillMaxWidth().statusBarsPadding().padding(horizontal = 4.dp, vertical = 2.dp), verticalAlignment = Alignment.CenterVertically) {
                    TextButton(onClick = { store.cancelSketch() }, modifier = Modifier.testTag("sketch.cancel")) { Text("Cancel") }
                    Column(Modifier.weight(1f).padding(horizontal = 4.dp)) {
                        BasicTextField(
                            name, { name = it; model.name = it }, singleLine = true,
                            textStyle = MaterialTheme.typography.titleMedium.copy(color = MaterialTheme.colorScheme.onSurface),
                            cursorBrush = SolidColor(MaterialTheme.colorScheme.primary),
                            modifier = Modifier.fillMaxWidth().semantics { contentDescription = "Sketch name" },
                        )
                        Text(store.planeTitle(model.plane), style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1)
                    }
                    IconButton(onClick = { model.undo() }, enabled = model.undoName != null) { Icon(Icons.AutoMirrored.Outlined.Undo, "Undo") }
                    IconButton(onClick = { model.redo() }, enabled = model.redoName != null) { Icon(Icons.AutoMirrored.Outlined.Redo, "Redo") }
                    IconButton(onClick = { fitRequest++ }) { Icon(Icons.Outlined.FitScreen, "Zoom to fit") }
                    Button(onClick = { store.finishSketch() }, modifier = Modifier.padding(end = 4.dp).testTag("sketch.finish")) { Text("Finish") }
                }
            }
            HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
            Box(Modifier.weight(1f).fillMaxWidth()) {
                SketchCanvas(model, fitRequest, Modifier.fillMaxSize())
                Column(Modifier.align(Alignment.TopCenter).padding(10.dp)) {
                    model.status?.let { s -> Surface(shape = RoundedCornerShape(8.dp), color = MaterialTheme.colorScheme.surfaceContainerHighest) { Text(s, Modifier.padding(horizontal = 12.dp, vertical = 6.dp), style = MaterialTheme.typography.bodyMedium) } }
                }
                val showPanel = model.selection.isNotEmpty() || model.tool.isConstraint || model.tool.isModify || model.tool == SketchTool.DIMENSION
                if (showPanel) SelectionPanel(model, Modifier.align(Alignment.BottomCenter).padding(10.dp))
            }
            StatusLine(model)
            ToolRow(model)
        }
    }
    model.editingDimension?.let { DimensionDialog(model, it) }
    LaunchedEffect(data.points.size) { }
}

@Composable
private fun StatusLine(model: SketchEditorModel) {
    val c = LocalStatusColors.current
    Row(Modifier.fillMaxWidth().background(MaterialTheme.colorScheme.surfaceContainerLow).padding(horizontal = 14.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
        Box(Modifier.size(8.dp).clip(CircleShape).background(if (model.hasProblem) c.red else if (model.isFullyDefined) MaterialTheme.colorScheme.onSurface else c.blue))
        Text(model.statusText, Modifier.padding(start = 8.dp).weight(1f), style = MaterialTheme.typography.labelMedium, maxLines = 1)
        when (model.tool) {
            SketchTool.POLYGON -> {
                IconButton(onClick = { model.polygonSides = (model.polygonSides - 1).coerceAtLeast(3); model.hover = model.hover }, Modifier.size(32.dp)) { Icon(Icons.Outlined.Remove, "Fewer sides") }
                Text("${model.polygonSides} sides", style = MaterialTheme.typography.labelMedium)
                IconButton(onClick = { model.polygonSides = (model.polygonSides + 1).coerceAtMost(64); model.hover = model.hover }, Modifier.size(32.dp)) { Icon(Icons.Outlined.Add, "More sides") }
            }
            SketchTool.OFFSET, SketchTool.FILLET -> {
                val off = model.tool == SketchTool.OFFSET
                var text by remember(model.tool) { mutableStateOf(CadFormat.number(if (off) model.offsetDistance else model.filletRadius)) }
                Text(if (off) "Distance" else "Radius", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                BasicTextField(text, { t -> text = t; t.toDoubleOrNull()?.takeIf { it > 0 }?.let { if (off) model.offsetDistance = it else model.filletRadius = it } },
                    singleLine = true, textStyle = TextStyle(color = MaterialTheme.colorScheme.onSurface, fontFamily = FontFamily.Monospace),
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal), cursorBrush = SolidColor(MaterialTheme.colorScheme.primary),
                    modifier = Modifier.padding(horizontal = 6.dp).width(48.dp).testTag("sketch.amount"))
                Text("mm", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            else -> Text("${model.regions.size} ${if (model.regions.size == 1) "profile" else "profiles"}", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

@Composable
private fun ToolButton(icon: ImageVector, label: String, selected: Boolean, tag: String, dashed: Boolean = false, onClick: () -> Unit) {
    val bg = if (selected) MaterialTheme.colorScheme.primary else Color.Transparent
    val fg = if (selected) MaterialTheme.colorScheme.onPrimary else MaterialTheme.colorScheme.onSurface
    Box(
        Modifier.padding(2.dp).size(46.dp, 44.dp).clip(RoundedCornerShape(10.dp)).background(bg).testTag(tag),
        contentAlignment = Alignment.Center,
    ) {
        IconButton(onClick = onClick, modifier = Modifier.fillMaxSize()) { Icon(icon, label, tint = if (dashed && !selected) fg.copy(alpha = 0.7f) else fg) }
    }
}

@Composable
private fun ToolRow(model: SketchEditorModel) {
    var constraintsOpen by remember { mutableStateOf(false) }
    var modifyOpen by remember { mutableStateOf(false) }
    var tick by remember { mutableIntStateOf(0) }
    tick.let { }
    Surface(color = MaterialTheme.colorScheme.surfaceContainer) {
        Row(Modifier.fillMaxWidth().navigationBarsPadding().horizontalScroll(rememberScrollState()).padding(horizontal = 6.dp, vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
            ToolButton(SketchTool.SELECT.icon(), "Select", model.tool == SketchTool.SELECT, "sketch.tool.select") { model.tool = SketchTool.SELECT }
            VerticalDivider(Modifier.height(28.dp).padding(horizontal = 4.dp))
            SketchTool.DRAWING.forEach { t -> ToolButton(t.icon(), t.title, model.tool == t, "sketch.tool.${t.name.lowercase()}") { model.tool = t } }
            VerticalDivider(Modifier.height(28.dp).padding(horizontal = 4.dp))
            ToolButton(SketchTool.DIMENSION.icon(), "Dimension", model.tool == SketchTool.DIMENSION, "sketch.tool.dimension") { model.tool = SketchTool.DIMENSION }
            Box {
                ToolButton(if (model.tool.isConstraint) model.tool.icon() else Icons.Outlined.Link, "Constraints", model.tool.isConstraint, "sketch.constraints") { constraintsOpen = true }
                DropdownMenu(constraintsOpen, { constraintsOpen = false }) {
                    SketchTool.CONSTRAINTS.forEach { t -> DropdownMenuItem({ Text(t.title) }, { model.tool = t; constraintsOpen = false }, leadingIcon = { Icon(t.icon(), null) }) }
                }
            }
            Box {
                ToolButton(if (model.tool.isModify) model.tool.icon() else Icons.Outlined.ContentCut, "Modify", model.tool.isModify, "sketch.modify") { modifyOpen = true }
                DropdownMenu(modifyOpen, { modifyOpen = false }) {
                    SketchTool.MODIFY.forEach { t -> DropdownMenuItem({ Text(t.title) }, { model.tool = t; modifyOpen = false }, leadingIcon = { Icon(t.icon(), null) }) }
                }
            }
            VerticalDivider(Modifier.height(28.dp).padding(horizontal = 4.dp))
            ToolButton(Icons.Outlined.LinearScale, if (model.construction) "Construction geometry on" else "Construction geometry off", model.construction, "sketch.construction", dashed = true) { model.construction = !model.construction; tick++ }
            ToolButton(Icons.Outlined.Grid4x4, if (model.gridSnap) "Snap to grid on" else "Snap to grid off", model.gridSnap, "sketch.grid") { model.gridSnap = !model.gridSnap; tick++ }
            ToolButton(Icons.Outlined.AutoFixHigh, if (model.autoConstrain) "Automatic constraints on" else "Automatic constraints off", model.autoConstrain, "sketch.auto") { model.autoConstrain = !model.autoConstrain; tick++ }
            if (model.tool == SketchTool.SPLINE && model.draft.size >= 2) TextButton(onClick = { model.finishSpline() }) { Text("End curve") }
        }
    }
}

@Composable
private fun SelectionPanel(model: SketchEditorModel, modifier: Modifier) {
    val data = model.data.value
    var pattern by remember { mutableStateOf<PatternKind?>(null) }
    var count by remember { mutableDoubleStateOf(4.0) }
    var dx by remember { mutableDoubleStateOf(20.0) }
    var dy by remember { mutableDoubleStateOf(0.0) }
    var angle by remember { mutableDoubleStateOf(360.0) }
    val toolPanel = model.tool.isConstraint || model.tool.isModify || model.tool == SketchTool.DIMENSION
    val hasEntities = model.selection.any { it is SketchItem.Entity }
    Surface(modifier.fillMaxWidth().widthIn(max = 480.dp).testTag("sketch.panel"), shape = RoundedCornerShape(14.dp), color = MaterialTheme.colorScheme.surfaceContainerHigh, tonalElevation = 2.dp) {
        Column(Modifier.padding(vertical = 10.dp)) {
            if (toolPanel) {
                Text(model.tool.title, Modifier.padding(horizontal = 14.dp), style = MaterialTheme.typography.titleSmall)
                Text(toolHint(model.tool), Modifier.padding(horizontal = 14.dp, vertical = 2.dp), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            if (model.selection.isNotEmpty()) {
                if (toolPanel) HorizontalDivider(Modifier.padding(vertical = 6.dp), color = MaterialTheme.colorScheme.outlineVariant)
                Text(selectionTitle(model), Modifier.padding(horizontal = 14.dp), style = MaterialTheme.typography.titleSmall)
                selectedConstraints(model).forEach { i ->
                    val c = data.constraints[i]
                    Row(Modifier.fillMaxWidth().padding(start = 14.dp, end = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                        Text(c.kind.title, color = if (model.isFailing(i)) LocalStatusColors.current.red else MaterialTheme.colorScheme.onSurface, style = MaterialTheme.typography.bodyMedium)
                        c.value?.let { v -> Text(if (c.kind == SketchConstraint.Kind.ANGLE) CadFormat.degrees(v) else CadFormat.mm(v), Modifier.padding(start = 8.dp), color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium) }
                        Spacer(Modifier.weight(1f))
                        if (c.kind.isDimension) TextButton(onClick = { model.editingDimension = i }) { Text("Edit") }
                        IconButton(onClick = { model.deleteConstraint(i) }) { Icon(Icons.Outlined.Close, "Delete ${c.kind.title}") }
                    }
                }
                if (hasEntities) pattern?.let { kind ->
                    Text(if (kind == PatternKind.LINEAR) "Linear pattern" else "Circular pattern", Modifier.padding(horizontal = 14.dp, vertical = 4.dp), style = MaterialTheme.typography.labelLarge)
                    NumberField("Count", count, { count = it }, unit = "")
                    if (kind == PatternKind.LINEAR) {
                        NumberField("Step X", dx, { dx = it }, allowNegative = true)
                        NumberField("Step Y", dy, { dy = it }, allowNegative = true)
                    } else {
                        NumberField("Angle", angle, { angle = it }, unit = "°", allowNegative = true)
                        Text("Around the selected point, or the origin.", Modifier.padding(horizontal = 14.dp), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                    Row(Modifier.fillMaxWidth().padding(horizontal = 10.dp)) {
                        TextButton(onClick = { pattern = null }) { Text("Cancel") }
                        Spacer(Modifier.weight(1f))
                        Button(onClick = {
                            val n = count.roundToInt().coerceIn(2, 200)
                            if (kind == PatternKind.LINEAR) model.patternLinear(n, V2(dx, dy)) else model.patternCircular(n, model.patternCenter, angle * PI / 180)
                            pattern = null
                        }, modifier = Modifier.testTag("sketch.pattern.apply")) { Text("Apply") }
                    }
                }
                Row(Modifier.fillMaxWidth().padding(horizontal = 10.dp, vertical = 4.dp), horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                    if (hasEntities) {
                        AssistChip(onClick = { model.toggleConstruction() }, label = { Text("Construction") }, leadingIcon = { Icon(Icons.Outlined.LinearScale, null) })
                        var open by remember { mutableStateOf(false) }
                        Box {
                            AssistChip(onClick = { open = true }, label = { Text("Pattern") }, leadingIcon = { Icon(Icons.Outlined.GridView, null) })
                            DropdownMenu(open, { open = false }) {
                                DropdownMenuItem({ Text("Linear pattern") }, { pattern = PatternKind.LINEAR; open = false })
                                DropdownMenuItem({ Text("Circular pattern") }, { pattern = PatternKind.CIRCULAR; open = false })
                            }
                        }
                    }
                    Spacer(Modifier.weight(1f))
                    OutlinedButton(onClick = { model.deleteSelection() }, modifier = Modifier.testTag("sketch.delete")) {
                        Icon(Icons.Outlined.Delete, null, Modifier.size(18.dp)); Text("Delete", Modifier.padding(start = 6.dp))
                    }
                }
            }
        }
    }
}

private fun selectionTitle(model: SketchEditorModel): String {
    val s = model.selection
    val curves = s.count { it is SketchItem.Entity }; val points = s.count { it is SketchItem.Point }; val cons = s.count { it is SketchItem.Constraint }
    return listOfNotNull(
        if (curves > 0) (if (curves == 1) "1 curve" else "$curves curves") else null,
        if (points > 0) (if (points == 1) "1 point" else "$points points") else null,
        if (cons > 0) (if (cons == 1) "1 constraint" else "$cons constraints") else null,
    ).joinToString(", ")
}

/** Constraints that are selected, or that touch what is selected. */
private fun selectedConstraints(model: SketchEditorModel): List<Int> {
    val ents = model.selection.filterIsInstance<SketchItem.Entity>().map { it.i }.toSet()
    val pts = model.selection.filterIsInstance<SketchItem.Point>().map { it.i }.toSet()
    val direct = model.selection.filterIsInstance<SketchItem.Constraint>().map { it.i }.toSet()
    val cons = model.data.value.constraints
    return cons.indices.filter { i -> i in direct || cons[i].entities.any { it in ents } || cons[i].pointRefs.any { it in pts } }.take(6)
}

@Composable
private fun DimensionDialog(model: SketchEditorModel, index: Int) {
    val c = model.data.value.constraints.getOrNull(index) ?: run { model.editingDimension = null; return }
    val isAngle = c.kind == SketchConstraint.Kind.ANGLE
    var text by remember(index) { mutableStateOf(c.expression ?: c.value?.let { CadFormat.number(if (isAngle) it * 180 / PI else it, 3) } ?: "") }
    val parsed = ValueParser.parse(text, model.variables)
    val ok = parsed != null && (isAngle || parsed > 0)
    val focus = remember { FocusRequester() }
    fun apply() {
        val v = ValueParser.parse(text.trim(), model.variables) ?: return
        if (!isAngle && v <= 0) return
        model.setDimension(index, if (isAngle) v * PI / 180 else v, if (ValueParser.usesNames(text)) text.trim() else null)
        model.editingDimension = null
    }
    AlertDialog(
        onDismissRequest = { model.editingDimension = null },
        title = { Text(c.kind.title) },
        text = {
            Column {
                OutlinedTextField(
                    text, { text = it }, singleLine = true,
                    label = { Text(if (isAngle) "Degrees" else "Millimeters") },
                    supportingText = { Text(if (parsed != null) (if (isAngle) CadFormat.degrees(parsed * PI / 180) else CadFormat.mm(parsed)) else if (isAngle) "Type an angle, such as 45 or 90 - 30." else "Type a value or a sum, such as 25, 1 in or 40 / 2.") },
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Ascii, autoCorrectEnabled = false),
                    modifier = Modifier.fillMaxWidth().focusRequester(focus).testTag("sketch.dimension.value"),
                )
                val names = model.variables.keys.sorted()
                if (names.isNotEmpty()) {
                    Text("Parameters", Modifier.padding(top = 8.dp), style = MaterialTheme.typography.labelLarge)
                    Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        names.forEach { n ->
                            AssistChip(onClick = {
                                val t = text.trim()
                                text = if (t.isEmpty() || (ValueParser.parse(t, model.variables) != null && !ValueParser.usesNames(t))) n else "$t $n"
                            }, label = { Text(n, fontFamily = FontFamily.Monospace) })
                        }
                    }
                }
            }
        },
        confirmButton = { TextButton(onClick = { apply() }, enabled = ok, modifier = Modifier.testTag("sketch.dimension.done")) { Text("Done") } },
        dismissButton = { TextButton(onClick = { model.editingDimension = null }) { Text("Cancel") } },
    )
    LaunchedEffect(index) { runCatching { focus.requestFocus() } }
}
