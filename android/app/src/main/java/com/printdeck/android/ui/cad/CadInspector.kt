package com.printdeck.android.ui.cad

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Pause
import androidx.compose.material.icons.outlined.PlayArrow
import androidx.compose.material.icons.outlined.TouchApp
import androidx.compose.material.icons.outlined.Warning
import androidx.compose.material.icons.outlined.IosShare
import androidx.compose.material.icons.filled.TouchApp
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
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
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.printdeck.android.model.cad.*
import com.printdeck.android.ui.theme.LocalStatusColors
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlin.math.roundToInt

// The panel for the feature being made or changed, as the iPad's
// CadInspector.swift. On a phone it sits under the 3D view.

private fun count(n: Int, noun: String): String {
    val plural = if (noun == "body") "bodies" else noun + "s"
    return if (n == 1) "1 $noun" else "$n $plural"
}

/** The parameters and the edited feature's expressions, for NumberField. */
private class StoreExpressions(val store: CadStore) : CadExpressions {
    override val variables get() = store.parameterValues.values
    override fun expression(key: String) = store.edit.value?.feature?.expressions?.get(key)
    override fun setExpression(key: String, text: String?) = store.setExpression(key, text)
}

@Composable
fun CadInspector(store: CadStore, modifier: Modifier = Modifier) {
    val edit by store.edit.collectAsState()
    val building by store.building.collectAsState()
    val scene by store.scene.collectAsState()
    val e = edit ?: return
    val expressions = remember(store) { StoreExpressions(store) }
    Column(modifier.fillMaxWidth().background(MaterialTheme.colorScheme.surfaceContainerLow).testTag("cad.inspector")) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 4.dp), verticalAlignment = Alignment.CenterVertically) {
            TextButton(onClick = { store.cancelEdit() }, modifier = Modifier.testTag("cad.inspector.cancel")) { Text("Cancel") }
            Column(Modifier.weight(1f), horizontalAlignment = Alignment.CenterHorizontally) {
                Text(if (e.isNew) e.feature.kind.typeName else e.feature.name, style = MaterialTheme.typography.titleSmall)
                Text(if (building) "Building…" else if (store.buildMillis > 0) "${store.buildMillis} ms" else "", style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            TextButton(onClick = { store.commitEdit() }, enabled = isComplete(e.feature.kind), modifier = Modifier.testTag("cad.inspector.ok")) { Text("OK") }
        }
        HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
        CompositionLocalProvider(LocalCadExpressions provides expressions) {
            Column(Modifier.fillMaxWidth().weight(1f, fill = false).verticalScroll(rememberScrollState()).padding(bottom = 12.dp)) {
                scene.errors[e.feature.id]?.let { err ->
                    Row(Modifier.padding(16.dp), verticalAlignment = Alignment.CenterVertically) {
                        Icon(Icons.Outlined.Warning, null, tint = LocalStatusColors.current.red, modifier = Modifier.size(18.dp))
                        Text(err, Modifier.padding(start = 8.dp), color = LocalStatusColors.current.red, style = MaterialTheme.typography.bodyMedium)
                    }
                }
                Group(null) {
                    var name by remember(e.feature.id) { mutableStateOf(e.feature.name) }
                    Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically) {
                        Text("Name", Modifier.width(80.dp))
                        BasicTextField(name, { name = it; store.updateEdit { f -> f.copy(name = it) } }, singleLine = true,
                            textStyle = MaterialTheme.typography.bodyLarge.copy(color = MaterialTheme.colorScheme.onSurface),
                            cursorBrush = SolidColor(MaterialTheme.colorScheme.primary), modifier = Modifier.weight(1f).semantics { contentDescription = "Name" })
                    }
                }
                Content(store, e, scene)
            }
        }
    }
}

@Composable
private fun Group(title: String?, footer: String? = null, content: @Composable ColumnScope.() -> Unit) {
    Column(Modifier.fillMaxWidth().padding(top = 12.dp)) {
        title?.let { Text(it, Modifier.padding(horizontal = 16.dp, vertical = 4.dp), style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.onSurfaceVariant) }
        Surface(Modifier.fillMaxWidth().padding(horizontal = 12.dp), shape = RoundedCornerShape(12.dp), color = MaterialTheme.colorScheme.surfaceContainerHigh) {
            Column { content() }
        }
        footer?.let { Text(it, Modifier.padding(horizontal = 16.dp, vertical = 6.dp), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant) }
    }
}

@Composable
private fun ToggleRow(title: String, on: Boolean, onChange: (Boolean) -> Unit) {
    Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).clickable { onChange(!on) }.padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(title, Modifier.weight(1f))
        Switch(on, onChange)
    }
}

@Composable
private fun <T> MenuRow(title: String, value: String, options: List<Pair<String, T>>, highlight: Boolean = false, extra: List<Pair<String, () -> Unit>> = emptyList(), onPick: (T) -> Unit) {
    var open by remember { mutableStateOf(false) }
    Box {
        Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).clickable { open = true }.padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically) {
            Text(title, Modifier.weight(1f))
            Text(value, color = if (highlight) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        DropdownMenu(open, { open = false }) {
            options.forEach { (label, v) -> DropdownMenuItem({ Text(label) }, { onPick(v); open = false }) }
            if (extra.isNotEmpty()) HorizontalDivider()
            extra.forEach { (label, act) -> DropdownMenuItem({ Text(label) }, { act(); open = false }) }
        }
    }
}

@Composable
private fun <T> Segmented(options: List<Pair<String, T>>, selected: T, onPick: (T) -> Unit) {
    SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 8.dp)) {
        options.forEachIndexed { i, (label, v) ->
            SegmentedButton(selected = v == selected, onClick = { onPick(v) }, shape = SegmentedButtonDefaults.itemShape(i, options.size)) { Text(label, maxLines = 1) }
        }
    }
}

@Composable
private fun StepperRow(title: String, value: Int, range: IntRange, onChange: (Int) -> Unit) {
    Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).padding(start = 16.dp, end = 4.dp), verticalAlignment = Alignment.CenterVertically) {
        Text("$title: $value", Modifier.weight(1f))
        TextButton(onClick = { onChange((value - 1).coerceIn(range)) }, enabled = value > range.first) { Text("−") }
        TextButton(onClick = { onChange((value + 1).coerceIn(range)) }, enabled = value < range.last) { Text("+") }
    }
}

@Composable
private fun PickRow(store: CadStore, title: String, summary: String, field: PickField, e: EditSession) {
    val active = e.field == field
    Row(
        Modifier.fillMaxWidth().heightIn(min = 48.dp)
            .background(if (active) MaterialTheme.colorScheme.primary.copy(alpha = 0.10f) else MaterialTheme.colorScheme.surfaceContainerHigh)
            .clickable { store.setField(if (active) null else field) }
            .padding(horizontal = 16.dp)
            .testTag("pick.${field.name.lowercase()}"),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(title, Modifier.weight(1f))
        Text(summary, color = if (active) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(start = 8.dp))
        Icon(if (active) Icons.Filled.TouchApp else Icons.Outlined.TouchApp, if (active) "Picking now. Tap in the view to choose." else "Choose in the view",
            tint = if (active) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(start = 6.dp).size(18.dp))
    }
}

@Composable
private fun OpGroup(op: BodyOp, set: (BodyOp) -> Unit) = Group("Result") {
    MenuRow("Operation", op.title, BodyOp.entries.map { it.title to it }) { set(it) }
}

private val worldAxes = listOf("X axis" to (AxisRef.X as AxisRef), "Y axis" to (AxisRef.Y as AxisRef), "Z axis" to (AxisRef.Z as AxisRef))

@Composable
private fun AxisRow(store: CadStore, title: String, axis: AxisRef, field: PickField, e: EditSession, sketch: String? = null, set: (AxisRef) -> Unit) {
    val opts = (if (sketch != null) listOf("Sketch X axis" to (AxisRef.SketchX(sketch) as AxisRef), "Sketch Y axis" to (AxisRef.SketchY(sketch) as AxisRef)) else emptyList()) + worldAxes
    MenuRow(title, axis.title, opts, highlight = e.field == field, extra = listOf("Pick a line or edge…" to { store.setField(field) })) { set(it) }
}

@Composable
private fun PlaneRows(store: CadStore, plane: PlaneRef, e: EditSession, offsetKey: String?, set: (PlaneRef) -> Unit) {
    val opts = listOf("Top plane (XY)" to (PlaneBase.XY as PlaneBase), "Front plane (XZ)" to (PlaneBase.XZ as PlaneBase), "Right plane (YZ)" to (PlaneBase.YZ as PlaneBase)) +
        store.datumFeatures.map { it.name to (PlaneBase.Datum(it.id) as PlaneBase) }
    MenuRow("Plane", store.planeTitle(plane), opts, highlight = e.field == PickField.PLANE, extra = listOf("Pick a flat face or plane…" to { store.setField(PickField.PLANE) })) { set(plane.copy(base = it)) }
    NumberField("Offset", plane.offset, { set(plane.copy(offset = it)) }, allowNegative = true, key = offsetKey)
}

@Composable
private fun Content(store: CadStore, e: EditSession, scene: CadScene) {
    val doc by store.doc.collectAsState()
    fun up(k: FeatureKind) = store.updateKind { k }
    fun sketchName(id: String?) = id?.let { doc.feature(it)?.name }
    fun profileSummary(p: ProfileRef): String {
        if (p.isEmpty) return "Tap regions"
        val name = sketchName(p.sketch) ?: "Sketch"
        return if (p.points.size == 1) "1 region in $name" else "${p.points.size} regions in $name"
    }
    fun bodyName(i: Int) = scene.bodies.getOrNull(i)?.name ?: "Tap a body"
    when (val v = e.feature.kind) {
        is FeatureKind.Extrude -> {
            Group("Profile") { PickRow(store, "Regions", profileSummary(v.profile), PickField.PROFILE, e) }
            Group("Extent") {
                MenuRow("Direction", v.extent.title, ExtentKind.entries.map { it.title to it }) { up(v.copy(extent = it)) }
                if (v.extent != ExtentKind.THROUGH_ALL) NumberField(if (v.extent == ExtentKind.TWO_SIDES) "Side 1" else "Distance", v.distance, { up(v.copy(distance = it)) }, key = "distance")
                if (v.extent == ExtentKind.TWO_SIDES) NumberField("Side 2", v.distance2, { up(v.copy(distance2 = it)) }, key = "distance2")
                NumberField("Taper", v.taper, { up(v.copy(taper = it)) }, unit = "°", allowNegative = true, key = "taper")
                ToggleRow("Flip direction", v.flip) { up(v.copy(flip = it)) }
            }
            OpGroup(v.op) { up(v.copy(op = it)) }
        }
        is FeatureKind.Revolve -> {
            Group("Profile") {
                PickRow(store, "Regions", profileSummary(v.profile), PickField.PROFILE, e)
                AxisRow(store, "Axis", v.axis, PickField.AXIS, e, sketch = v.profile.sketch) { up(v.copy(axis = it)) }
            }
            Group("Angle") {
                NumberField("Angle", v.angle, { up(v.copy(angle = it)) }, unit = "°", key = "angle")
                ToggleRow("Symmetric", v.symmetric) { up(v.copy(symmetric = it)) }
                ToggleRow("Flip direction", v.flip) { up(v.copy(flip = it)) }
            }
            OpGroup(v.op) { up(v.copy(op = it)) }
        }
        is FeatureKind.Sweep -> {
            Group("Profile and path") {
                PickRow(store, "Profile", profileSummary(v.profile), PickField.PROFILE, e)
                PickRow(store, "Path", sketchName(v.path) ?: "Tap a sketch curve", PickField.PATH, e)
                ToggleRow("Keep profile upright", v.frenet) { up(v.copy(frenet = it)) }
            }
            OpGroup(v.op) { up(v.copy(op = it)) }
        }
        is FeatureKind.Loft -> {
            Group(null, footer = "Profiles are joined in the order you tap them.") {
                PickRow(store, "Profiles", if (v.profiles.isEmpty()) "Tap regions in order" else "${v.profiles.size} sketches", PickField.PROFILES, e)
                v.profiles.forEachIndexed { i, p -> Text("${i + 1}. ${sketchName(p.sketch) ?: "Sketch"}", Modifier.padding(horizontal = 16.dp, vertical = 4.dp), style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant) }
                ToggleRow("Straight sections", v.ruled) { up(v.copy(ruled = it)) }
            }
            OpGroup(v.op) { up(v.copy(op = it)) }
        }
        is FeatureKind.Fillet -> Group(null, footer = "Set an end radius for a fillet that changes along the edge.") {
            PickRow(store, "Edges", count(v.edges.size, "edge"), PickField.EDGES, e)
            NumberField("Radius", v.radius, { up(v.copy(radius = it)) }, key = "radius")
            NumberField("End radius", v.radius2, { up(v.copy(radius2 = it)) }, zeroText = "Same", key = "radius2")
        }
        is FeatureKind.Chamfer -> Group(null) {
            PickRow(store, "Edges", count(v.edges.size, "edge"), PickField.EDGES, e)
            NumberField("Distance", v.distance, { up(v.copy(distance = it)) }, key = "distance")
            NumberField("Second distance", v.distance2, { up(v.copy(distance2 = it)) }, zeroText = "Same", key = "distance2")
        }
        is FeatureKind.Rib -> Group(null, footer = "Draw an open line or curve on a plane through the part, with its ends on the body. The rib fills the gap under it, centered on the sketch plane.") {
            PickRow(store, "Curve", sketchName(v.sketch) ?: "Tap a sketch line", PickField.PATH, e)
            NumberField("Thickness", v.thickness, { up(v.copy(thickness = it)) }, key = "thickness")
        }
        is FeatureKind.Thread -> {
            Group(null, footer = "A 60° metric thread, cut outward on a shaft and into the wall on a hole. Model the shaft or hole at the nominal size; for printed threads, make holes about 0.2 mm larger.") {
                PickRow(store, "Face", if (v.face == null) "Tap a shaft or hole" else v.diameter?.let { "M${CadFormat.number(it, 1)} × ${CadFormat.number(v.pitch, 2)}" } ?: "Round face", PickField.FACES, e)
                NumberField("Pitch", v.pitch, { up(v.copy(pitch = it)) }, key = "pitch")
                NumberField("Depth", v.depth, { up(v.copy(depth = it)) }, zeroText = "ISO", key = "depth")
                ToggleRow("Left hand", v.leftHand) { up(v.copy(leftHand = it)) }
            }
            Group("Extent") {
                NumberField("Length", v.length, { up(v.copy(length = it)) }, zeroText = "Whole face", key = "length")
                NumberField("Offset", v.offset, { up(v.copy(offset = it)) }, key = "offset")
                ToggleRow("Start from the other end", v.fromEnd) { up(v.copy(fromEnd = it)) }
            }
        }
        is FeatureKind.Draft -> {
            Group(null, footer = "Side faces tilt by the angle. They keep their size where they cross the neutral plane.") {
                PickRow(store, "Faces", if (v.faces.isEmpty()) "Tap faces" else count(v.faces.size, "face"), PickField.FACES, e)
                NumberField("Angle", v.angle, { up(v.copy(angle = it)) }, unit = "°", key = "angle")
                ToggleRow("Flip direction", v.flip) { up(v.copy(flip = it)) }
            }
            Group("Neutral plane") { PlaneRows(store, v.plane, e, "plane.offset") { up(v.copy(plane = it)) } }
        }
        is FeatureKind.Shell -> Group(null, footer = "Pick the faces to remove. With none, the body is hollowed inside.") {
            PickRow(store, "Open faces", if (v.faces.isEmpty()) "None (hollow)" else count(v.faces.size, "face"), PickField.FACES, e)
            NumberField("Thickness", v.thickness, { up(v.copy(thickness = it)) }, key = "thickness")
        }
        is FeatureKind.Hole -> {
            Group(null, footer = "Tap a face where each hole goes. Tap a hole again to remove it.") {
                PickRow(store, "Placement", if (v.face == null) "Tap a flat face" else count(v.points.size, "hole"), PickField.FACE, e)
            }
            Group("Hole") {
                MenuRow("Type", v.kind.title, HoleKind.entries.map { it.title to it }) { up(v.copy(kind = it)) }
                NumberField("Diameter", v.diameter, { up(v.copy(diameter = it)) }, key = "diameter")
                NumberField("Depth", v.depth, { up(v.copy(depth = it)) }, zeroText = "Through all", key = "depth")
                if (v.kind == HoleKind.COUNTERBORE) {
                    NumberField("Counterbore ⌀", v.cbDiameter, { up(v.copy(cbDiameter = it)) }, key = "cbDiameter")
                    NumberField("Counterbore depth", v.cbDepth, { up(v.copy(cbDepth = it)) }, key = "cbDepth")
                }
                if (v.kind == HoleKind.COUNTERSINK) {
                    NumberField("Countersink ⌀", v.csDiameter, { up(v.copy(csDiameter = it)) }, key = "csDiameter")
                    NumberField("Countersink angle", v.csAngle, { up(v.copy(csAngle = it)) }, unit = "°", key = "csAngle")
                }
                if (v.depth > 0) NumberField("Tip angle", v.tipAngle, { up(v.copy(tipAngle = it)) }, unit = "°", zeroText = "Flat", key = "tipAngle")
            }
            if (v.points.isNotEmpty()) Group("Positions") {
                v.points.forEachIndexed { i, p ->
                    Row(Modifier.fillMaxWidth().heightIn(min = 40.dp).padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically) {
                        Text("Hole ${i + 1}", Modifier.weight(1f))
                        Text("${CadFormat.number(p.x, 2)}, ${CadFormat.number(p.y, 2)}, ${CadFormat.number(p.z, 2)}", color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium)
                    }
                }
            }
        }
        is FeatureKind.Pattern -> {
            Group("Objects") {
                PickRow(store, "Bodies", if (v.bodies.isEmpty()) "None" else count(v.bodies.size, "body"), PickField.BODIES, e)
                PickRow(store, "Features", if (v.features.isEmpty()) "None" else count(v.features.size, "feature"), PickField.FEATURES, e)
            }
            Group("Layout") {
                MenuRow("Type", v.kind.title, PatternKind.entries.map { it.title to it }) { up(v.copy(kind = it)) }
                if (v.kind == PatternKind.LINEAR) {
                    AxisRow(store, "Direction", v.direction, PickField.DIRECTION, e) { up(v.copy(direction = it)) }
                    StepperRow("Count", v.count, 1..100) { up(v.copy(count = it)) }
                    NumberField("Spacing", v.spacing, { up(v.copy(spacing = it)) }, allowNegative = true, key = "spacing")
                    StepperRow("Second count", v.count2, 1..100) { up(v.copy(count2 = it)) }
                    if (v.count2 > 1) {
                        AxisRow(store, "Second direction", v.direction2 ?: AxisRef.Y, PickField.DIRECTION2, e) { up(v.copy(direction2 = it)) }
                        NumberField("Second spacing", v.spacing2, { up(v.copy(spacing2 = it)) }, allowNegative = true, key = "spacing2")
                    }
                } else {
                    AxisRow(store, "Axis", v.axis, PickField.AXIS, e) { up(v.copy(axis = it)) }
                    StepperRow("Count", v.circularCount, 2..360) { up(v.copy(circularCount = it)) }
                    NumberField("Total angle", v.angle, { up(v.copy(angle = it)) }, unit = "°", key = "angle")
                }
            }
        }
        is FeatureKind.Mirror -> {
            Group("Objects") {
                PickRow(store, "Bodies", if (v.bodies.isEmpty()) "None" else count(v.bodies.size, "body"), PickField.BODIES, e)
                PickRow(store, "Features", if (v.features.isEmpty()) "None" else count(v.features.size, "feature"), PickField.FEATURES, e)
            }
            Group("Mirror plane") { PlaneRows(store, v.plane, e, "plane.offset") { up(v.copy(plane = it)) } }
        }
        is FeatureKind.PushPull -> Group(null, footer = "Moves a face along its normal. A negative distance pushes it in.") {
            PickRow(store, "Face", if (v.face == null) "Tap a face" else "1 face", PickField.FACE, e)
            NumberField("Distance", v.distance, { up(v.copy(distance = it)) }, allowNegative = true, key = "distance")
        }
        is FeatureKind.Primitive -> {
            Group(v.kind.title) {
                when (v.kind) {
                    PrimitiveKind.BOX -> {
                        NumberField("Width (X)", v.size.x, { up(v.copy(size = V3(it, v.size.y, v.size.z))) }, key = "size.0")
                        NumberField("Depth (Y)", v.size.y, { up(v.copy(size = V3(v.size.x, it, v.size.z))) }, key = "size.1")
                        NumberField("Height (Z)", v.size.z, { up(v.copy(size = V3(v.size.x, v.size.y, it))) }, key = "size.2")
                    }
                    PrimitiveKind.CYLINDER -> {
                        NumberField("Radius", v.radius, { up(v.copy(radius = it)) }, key = "radius")
                        NumberField("Height", v.height, { up(v.copy(height = it)) }, key = "height")
                    }
                    PrimitiveKind.SPHERE -> NumberField("Radius", v.radius, { up(v.copy(radius = it)) }, key = "radius")
                    PrimitiveKind.CONE -> {
                        NumberField("Base radius", v.radius, { up(v.copy(radius = it)) }, key = "radius")
                        NumberField("Top radius", v.radius2, { up(v.copy(radius2 = it)) }, zeroText = "Point", key = "radius2")
                        NumberField("Height", v.height, { up(v.copy(height = it)) }, key = "height")
                    }
                    PrimitiveKind.TORUS -> {
                        NumberField("Ring radius", v.radius, { up(v.copy(radius = it)) }, key = "radius")
                        NumberField("Tube radius", v.radius2, { up(v.copy(radius2 = it)) }, key = "radius2")
                    }
                    PrimitiveKind.COIL -> {
                        NumberField("Coil radius", v.radius, { up(v.copy(radius = it)) }, key = "radius")
                        NumberField("Wire radius", v.radius2, { up(v.copy(radius2 = it)) }, key = "radius2")
                        NumberField("Pitch", v.coilPitch, { up(v.copy(pitch = it)) }, key = "pitch")
                        NumberField("Height", v.height, { up(v.copy(height = it)) }, key = "height")
                        ToggleRow("Left hand", v.coilLeftHand) { up(v.copy(leftHand = it)) }
                    }
                }
            }
            Group("Position") {
                NumberField("X", v.position.x, { up(v.copy(position = V3(it, v.position.y, v.position.z))) }, allowNegative = true, key = "position.0")
                NumberField("Y", v.position.y, { up(v.copy(position = V3(v.position.x, it, v.position.z))) }, allowNegative = true, key = "position.1")
                NumberField("Z", v.position.z, { up(v.copy(position = V3(v.position.x, v.position.y, it))) }, allowNegative = true, key = "position.2")
            }
            OpGroup(v.op) { up(v.copy(op = it)) }
        }
        is FeatureKind.Combine -> Group(null) {
            PickRow(store, "Target", bodyName(v.target), PickField.TARGET, e)
            PickRow(store, "Tools", if (v.tools.isEmpty()) "Tap bodies" else count(v.tools.size, "body"), PickField.TOOLS, e)
            MenuRow("Operation", v.op.title, listOf(BodyOp.JOIN, BodyOp.CUT, BodyOp.INTERSECT).map { it.title to it }) { up(v.copy(op = it)) }
            ToggleRow("Keep tools", v.keepTools) { up(v.copy(keepTools = it)) }
        }
        is FeatureKind.Split -> {
            Group("Body") { PickRow(store, "Body", bodyName(v.body), PickField.BODIES, e) }
            Group("Split with") { PlaneRows(store, v.plane, e, "plane.offset") { up(v.copy(plane = it)) } }
        }
        is FeatureKind.Move -> {
            Group("Bodies") {
                PickRow(store, "Bodies", if (v.bodies.isEmpty()) "Tap bodies" else count(v.bodies.size, "body"), PickField.BODIES, e)
                ToggleRow("Make a copy", v.copy) { up(v.copy(copy = it)) }
            }
            Group("Move") {
                NumberField("X", v.translation.x, { up(v.copy(translation = V3(it, v.translation.y, v.translation.z))) }, allowNegative = true, key = "translation.0")
                NumberField("Y", v.translation.y, { up(v.copy(translation = V3(v.translation.x, it, v.translation.z))) }, allowNegative = true, key = "translation.1")
                NumberField("Z", v.translation.z, { up(v.copy(translation = V3(v.translation.x, v.translation.y, it))) }, allowNegative = true, key = "translation.2")
            }
            Group("Rotate and scale") {
                AxisRow(store, "Axis", v.axis, PickField.AXIS, e) { up(v.copy(axis = it)) }
                NumberField("Angle", v.angle, { up(v.copy(angle = it)) }, unit = "°", allowNegative = true, key = "angle")
                NumberField("Scale", v.scale, { up(v.copy(scale = it)) }, unit = "×", key = "scale")
            }
        }
        is FeatureKind.Plane -> {
            Group(null) { Segmented(DatumKind.entries.map { it.title to it }, v.kind) { up(v.copy(kind = it)) } }
            when (v.kind) {
                DatumKind.OFFSET -> Group("From") { PlaneRows(store, v.base, e, "base.offset") { up(v.copy(base = it)) } }
                DatumKind.ANGLE -> Group("From") {
                    PlaneRows(store, v.base, e, "base.offset") { up(v.copy(base = it)) }
                    AxisRow(store, "Turn about", v.axis, PickField.AXIS, e) { up(v.copy(axis = it)) }
                    NumberField("Angle", v.angle, { up(v.copy(angle = it)) }, unit = "°", allowNegative = true, key = "angle")
                }
                DatumKind.MIDPLANE -> Group("Between") {
                    PickRow(store, "Faces", if (v.faces.size == 2) "2 faces" else "Tap ${2 - v.faces.size} flat ${if (v.faces.size == 1) "face" else "faces"}", PickField.FACES, e)
                    NumberField("Offset", v.base.offset, { up(v.copy(base = v.base.copy(offset = it))) }, allowNegative = true, key = "base.offset")
                }
            }
            Group(null) { ToggleRow("Flip normal", v.base.flip) { up(v.copy(base = v.base.copy(flip = it))) } }
        }
        is FeatureKind.Joint -> JointContent(store, v, e)
        is FeatureKind.SheetMetal -> SheetMetalContent(store, v, e, profileSummary(v.profile))
        is FeatureKind.Surface -> {
            val names = v.sketches.mapNotNull { sketchName(it) }
            Group(null, footer = "Curves can be open. A sketch with one connected run of curves uses that run; otherwise each closed outline is used.") {
                Segmented(SurfaceKind.entries.map { it.title to it }, v.kind) { up(v.copy(kind = it)) }
                PickRow(store, if (v.kind == SurfaceKind.LOFT) "Sections" else "Curves", if (names.isEmpty()) "Tap a sketch curve" else if (v.kind == SurfaceKind.LOFT) "${names.size} sketches" else names[0], PickField.CURVES, e)
                if (v.kind == SurfaceKind.LOFT) names.forEachIndexed { i, n -> Text("${i + 1}. $n", Modifier.padding(horizontal = 16.dp, vertical = 4.dp), style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant) }
            }
            when (v.kind) {
                SurfaceKind.EXTRUDE -> Group("Extent") {
                    NumberField("Distance", v.distance, { up(v.copy(distance = it)) }, allowNegative = true, key = "distance")
                    ToggleRow("Symmetric", v.symmetric) { up(v.copy(symmetric = it)) }
                    ToggleRow("Flip direction", v.flip) { up(v.copy(flip = it)) }
                }
                SurfaceKind.REVOLVE -> Group("Revolve") {
                    AxisRow(store, "Axis", v.axis, PickField.AXIS, e, sketch = v.sketches.firstOrNull() ?: "") { up(v.copy(axis = it)) }
                    NumberField("Angle", v.angle, { up(v.copy(angle = it)) }, unit = "°", key = "angle")
                    ToggleRow("Symmetric", v.symmetric) { up(v.copy(symmetric = it)) }
                    ToggleRow("Flip direction", v.flip) { up(v.copy(flip = it)) }
                }
                SurfaceKind.LOFT -> Group(null) { ToggleRow("Straight sections", v.ruled) { up(v.copy(ruled = it)) } }
            }
        }
        is FeatureKind.Patch -> Group(null, footer = "Tap every edge around the opening. The patch is a new surface body; sew it to close a shape.") {
            PickRow(store, "Boundary", if (v.edges.isEmpty()) "Tap edges" else count(v.edges.size, "edge"), PickField.EDGES, e)
        }
        is FeatureKind.Sew -> Group(null, footer = "Edges closer than the tolerance are joined into one.") {
            PickRow(store, "Surfaces", if (v.bodies.isEmpty()) "Tap bodies" else count(v.bodies.size, "body"), PickField.BODIES, e)
            NumberField("Gap tolerance", v.tolerance, { up(v.copy(tolerance = it)) }, key = "tolerance")
            ToggleRow("Make a solid when closed", v.solid) { up(v.copy(solid = it)) }
        }
        is FeatureKind.Thicken -> Group(null, footer = "A negative thickness grows the solid to the other side of the surface.") {
            PickRow(store, "Surfaces", if (v.bodies.isEmpty()) "Tap bodies" else count(v.bodies.size, "body"), PickField.BODIES, e)
            NumberField("Thickness", v.thickness, { up(v.copy(thickness = it)) }, allowNegative = true, key = "thickness")
        }
        is FeatureKind.Sketch, is FeatureKind.ImportStep -> {}
    }
}

@Composable
private fun JointContent(store: CadStore, v: FeatureKind.Joint, e: EditSession) {
    val scene by store.scene.collectAsState()
    fun up(k: FeatureKind) = store.updateKind { k }
    fun originSummary(o: JointOrigin): String {
        fun name(b: Int) = scene.bodies.getOrNull(b)?.name ?: "Tap a body"
        o.face?.let { return "Face on ${name(it.body)}" }
        o.edge?.let { return "Edge on ${name(it.body)}" }
        return "Tap a face or edge"
    }
    Group(null) { MenuRow("Type", v.kind.title, JointKind.entries.map { it.title to it }) { up(v.copy(kind = it)) } }
    Group(null, footer = "Pick a flat or round face, or a straight or round edge, on each body. The first body moves.") {
        PickRow(store, "Moving part", originSummary(v.moving), PickField.JOINT_MOVING, e)
        PickRow(store, "Attach to", originSummary(v.fixed), PickField.JOINT_FIXED, e)
    }
    if (v.kind in setOf(JointKind.REVOLUTE, JointKind.SLIDER, JointKind.CYLINDRICAL, JointKind.RIGID)) Group(if (v.kind == JointKind.SLIDER) "Slide along" else "Turn about") {
        Segmented(JointAxis.entries.map { it.name to it }, v.axis) { up(v.copy(axis = it)) }
    }
    Group("Position") {
        when (v.kind) {
            JointKind.RIGID -> NumberField("Angle", v.angle, { up(v.copy(angle = it)) }, unit = "°", allowNegative = true, key = "angle")
            JointKind.REVOLUTE -> {
                JointDriveRow(store, v.angle, (v.minimum ?: -180.0)..(v.maximum ?: 180.0))
                NumberField("Angle", v.angle, { up(v.copy(angle = it)) }, unit = "°", allowNegative = true, key = "angle")
            }
            JointKind.SLIDER -> {
                JointDriveRow(store, v.distance, (v.minimum ?: -50.0)..(v.maximum ?: 50.0))
                NumberField("Distance", v.distance, { up(v.copy(distance = it)) }, allowNegative = true, key = "distance")
            }
            JointKind.CYLINDRICAL -> {
                JointDriveRow(store, v.angle, (v.minimum ?: -180.0)..(v.maximum ?: 180.0))
                NumberField("Angle", v.angle, { up(v.copy(angle = it)) }, unit = "°", allowNegative = true, key = "angle")
                NumberField("Distance", v.distance, { up(v.copy(distance = it)) }, allowNegative = true, key = "distance")
            }
            JointKind.PLANAR -> {
                NumberField("X", v.distance, { up(v.copy(distance = it)) }, allowNegative = true, key = "distance")
                NumberField("Y", v.distance2, { up(v.copy(distance2 = it)) }, allowNegative = true, key = "distance2")
                NumberField("Angle", v.angle, { up(v.copy(angle = it)) }, unit = "°", allowNegative = true, key = "angle")
            }
            JointKind.BALL -> {
                NumberField("Yaw", v.angle, { up(v.copy(angle = it)) }, unit = "°", allowNegative = true, key = "angle")
                NumberField("Pitch", v.pitch, { up(v.copy(pitch = it)) }, unit = "°", allowNegative = true, key = "pitch")
                NumberField("Roll", v.roll, { up(v.copy(roll = it)) }, unit = "°", allowNegative = true, key = "roll")
            }
        }
        NumberField("Gap", v.offset, { up(v.copy(offset = it)) }, allowNegative = true, key = "offset")
        ToggleRow("Flip", v.flip) { up(v.copy(flip = it)) }
    }
    if (v.kind in setOf(JointKind.REVOLUTE, JointKind.SLIDER, JointKind.CYLINDRICAL)) Group("Limits") {
        val angle = v.kind.drivesAngle
        ToggleRow("Limit motion", v.minimum != null) { on -> up(if (on) v.copy(minimum = 0.0, maximum = if (angle) 90.0 else 20.0) else v.copy(minimum = null, maximum = null)) }
        if (v.minimum != null) {
            NumberField("Minimum", v.minimum, { up(v.copy(minimum = it)) }, unit = if (angle) "°" else "mm", allowNegative = true)
            NumberField("Maximum", v.maximum ?: 0.0, { up(v.copy(maximum = it)) }, unit = if (angle) "°" else "mm", allowNegative = true)
        }
    }
}

/** Drags or animates a joint through its range, rebuilding as it goes. */
@Composable
private fun JointDriveRow(store: CadStore, value: Double, range: ClosedFloatingPointRange<Double>) {
    val scope = rememberCoroutineScope()
    var playing by remember { mutableStateOf<Job?>(null) }
    DisposableEffect(Unit) { onDispose { playing?.cancel() } }
    Row(Modifier.fillMaxWidth().padding(horizontal = 8.dp), verticalAlignment = Alignment.CenterVertically) {
        IconButton(onClick = {
            val job = playing
            if (job != null) { job.cancel(); playing = null }
            else if (range.endInclusive > range.start) playing = scope.launch {
                val steps = 90
                for (k in 0..(2 * steps)) {
                    val f = (if (k <= steps) k else 2 * steps - k).toDouble() / steps
                    store.driveJoint(range.start + (range.endInclusive - range.start) * f)
                    delay(33)
                    while (store.building.value) delay(10)
                }
                playing = null
            }
        }, modifier = Modifier.testTag("joint.play")) { Icon(if (playing == null) Icons.Outlined.PlayArrow else Icons.Outlined.Pause, if (playing == null) "Animate the joint" else "Stop") }
        Slider(value.coerceIn(range.start, range.endInclusive).toFloat(), { store.driveJoint((it * 10).roundToInt() / 10.0) },
            valueRange = range.start.toFloat()..range.endInclusive.toFloat(), modifier = Modifier.weight(1f))
    }
}

@Composable
private fun SheetMetalContent(store: CadStore, v: FeatureKind.SheetMetal, e: EditSession, profileSummary: String) {
    val context = LocalContext.current
    var flatError by remember { mutableStateOf<String?>(null) }
    fun up(k: FeatureKind) = store.updateKind { k }
    Group("Plate") {
        PickRow(store, "Region", profileSummary, PickField.PROFILE, e)
        NumberField("Thickness", v.thickness, { up(v.copy(thickness = it)) }, key = "thickness")
        ToggleRow("Flip side", v.flip) { up(v.copy(flip = it)) }
    }
    Group("Bends", footer = "The K-factor places the neutral line through the thickness: about 0.44 for mild steel, 0.40 for aluminium, 0.33 for a tight bend in soft metal.") {
        NumberField("Bend radius", v.bendRadius, { up(v.copy(bendRadius = it)) }, key = "bendRadius")
        NumberField("K-factor", v.kFactor, { up(v.copy(kFactor = it)) }, unit = "", key = "kFactor")
    }
    val region = store.sheetRegion(v)
    val edges = region?.let { SheetMetalMath.edges(it) } ?: emptyList()
    Group("Flanges", footer = "Length is the straight part past the bend. End relief keeps neighbouring flanges from touching at corners.") {
        if (edges.isEmpty()) Text(if (v.profile.isEmpty) "Pick the plate's region first." else "The region has no straight edges.", Modifier.padding(16.dp), color = MaterialTheme.colorScheme.onSurfaceVariant)
        edges.forEachIndexed { i, edge ->
            val index = v.flanges.indexOfFirst { SheetMetalMath.edge(it, edges) == edge }.takeIf { it >= 0 }
            ToggleRow("Edge ${i + 1}   ${CadFormat.mm(edge.length)}", index != null) { on ->
                if (on && index == null) up(v.copy(flanges = v.flanges + SheetFlange(at = edge.mid)))
                else if (!on && index != null) up(v.copy(flanges = v.flanges.filterIndexed { k, _ -> k != index }))
            }
            if (index != null) {
                val f = v.flanges[index]
                fun setF(n: SheetFlange) = up(v.copy(flanges = v.flanges.toMutableList().also { it[index] = n }))
                NumberField("Length", f.length, { setF(f.copy(length = it)) }, key = "flanges.$index.length")
                NumberField("Angle", f.angle, { setF(f.copy(angle = it)) }, unit = "°", key = "flanges.$index.angle")
                Segmented(listOf("Up" to false, "Down" to true), f.down) { setF(f.copy(down = it)) }
                NumberField("End relief", f.inset, { setF(f.copy(inset = it)) }, zeroText = "None", key = "flanges.$index.inset")
            }
        }
    }
    Group("Flat pattern") {
        ToggleRow("Show flat", v.flat) { up(v.copy(flat = it)) }
        if (region != null) {
            val (outline, bends) = SheetMetalMath.flatPattern(v, region)
            SheetMetalMath.flatSize(outline)?.let { s -> InfoRow("Blank size", "${CadFormat.number(s.x, 2)} × ${CadFormat.number(s.y, 2)} mm") }
            InfoRow("Bends", "${bends.size / 2}")
            v.flanges.firstOrNull()?.let { InfoRow("Bend allowance", CadFormat.mm(SheetMetalMath.bendAllowance(v, it.angle))) }
        }
        TextButton(onClick = {
            runCatching { store.flatPatternFile(v, e.feature.name) }.onSuccess { shareFile(context, it, "image/vnd.dxf") }.onFailure { flatError = it.message ?: "The flat pattern couldn't be saved." }
        }, enabled = region != null, modifier = Modifier.padding(horizontal = 4.dp)) {
            Icon(Icons.Outlined.IosShare, null, Modifier.size(18.dp)); Spacer(Modifier.width(8.dp)); Text("Export flat pattern (DXF)")
        }
        flatError?.let { Text(it, Modifier.padding(horizontal = 16.dp, vertical = 4.dp), color = LocalStatusColors.current.red, style = MaterialTheme.typography.bodySmall) }
    }
}

@Composable
private fun InfoRow(title: String, value: String) {
    Row(Modifier.fillMaxWidth().heightIn(min = 44.dp).padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(title, Modifier.weight(1f)); Text(value, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

