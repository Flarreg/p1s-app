package com.printdeck.android.ui.cad

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.PathFillType
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChanged
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.TextMeasurer
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.drawText
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.unit.sp
import com.printdeck.android.model.cad.CadFormat
import com.printdeck.android.model.cad.SketchConstraint
import com.printdeck.android.model.cad.SketchEditorModel
import com.printdeck.android.model.cad.SketchEntity
import com.printdeck.android.model.cad.SketchItem
import com.printdeck.android.model.cad.SketchTool
import com.printdeck.android.model.cad.SplineCurve
import com.printdeck.android.model.cad.V2
import com.printdeck.android.model.cad.angleWithin
import com.printdeck.android.model.cad.circumcenter
import com.printdeck.android.ui.theme.LocalStatusColors
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.floor
import kotlin.math.hypot
import kotlin.math.log10
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.sin

// The sketch canvas, as the iPad's SketchCanvas.swift. On a phone there is no
// Pencil, so one finger draws with drawing tools and pans with Select, and
// two fingers always pan and pinch.

private class CanvasView {
    var scale = 4f            // pixels per millimetre
    var offset = Offset.Zero  // where the sketch origin sits
    var fitted = false
    var size = Size.Zero
    var dimensionRects = listOf<Pair<Rect, Int>>()
    var glyphRects = listOf<Pair<Rect, Int>>()
    var inputStart: V2? = null
    var dragging = false

    fun toScreen(p: V2) = Offset(offset.x + p.x.toFloat() * scale, offset.y - p.y.toFloat() * scale)
    fun toModel(p: Offset) = V2(((p.x - offset.x) / scale).toDouble(), ((offset.y - p.y) / scale).toDouble())
}

private fun boundsOf(model: SketchEditorModel): Pair<V2, V2> {
    var lo = V2(Double.POSITIVE_INFINITY, Double.POSITIVE_INFINITY); var hi = V2(Double.NEGATIVE_INFINITY, Double.NEGATIVE_INFINITY)
    fun add(p: V2) { lo = V2(min(lo.x, p.x), min(lo.y, p.y)); hi = V2(max(hi.x, p.x), max(hi.y, p.y)) }
    val d = model.data.value
    d.points.forEach { add(it.v) }
    d.entities.filter { it.kind == SketchEntity.Kind.CIRCLE }.forEach { e -> val c = model.point(e.center); val r = e.radius; if (c != null && r != null) { add(c - V2(r, r)); add(c + V2(r, r)) } }
    model.reference.forEach { poly -> poly.forEach { add(it) } }
    if (!lo.x.isFinite() || (hi - lo).length < 1) { lo = V2(-50.0, -50.0); hi = V2(50.0, 50.0) }
    return lo to hi
}

private fun CanvasView.fit(model: SketchEditorModel) {
    if (size.width <= 0f) return
    fitted = true
    val (lo, hi) = boundsOf(model)
    val sz = hi - lo
    val s = min(size.width / max(sz.x, 1.0).toFloat(), size.height / max(sz.y, 1.0).toFloat()) * 0.7f
    val c = (lo + hi) * 0.5
    scale = s.coerceIn(0.1f, 800f)
    offset = Offset(size.width / 2 - c.x.toFloat() * scale, size.height / 2 + c.y.toFloat() * scale)
}

@Composable
fun SketchCanvas(model: SketchEditorModel, fitRequest: Int, modifier: Modifier = Modifier) {
    val view = remember(model) { CanvasView() }
    val rev by model.rev.collectAsState()
    val data by model.data.collectAsState()
    val text = rememberTextMeasurer()
    val scope = rememberCoroutineScope()
    val density = androidx.compose.ui.platform.LocalDensity.current.density
    val status = LocalStatusColors.current
    val ink = MaterialTheme.colorScheme.onSurface
    val faint = MaterialTheme.colorScheme.onSurfaceVariant
    val plate = MaterialTheme.colorScheme.surfaceContainerHigh
    val bg = MaterialTheme.colorScheme.surface
    LaunchedEffect(fitRequest) { if (fitRequest > 0) view.fit(model); model.hover = model.hover }

    val tol = { (16 * density / view.scale).toDouble() }
    val summary = run {
        val ents = data.entities.filter { !it.construction }
        "${ents.count { it.kind == SketchEntity.Kind.LINE }} lines, ${ents.count { it.kind == SketchEntity.Kind.CIRCLE }} circles, ${data.constraints.count { it.value != null }} dimensions"
    }

    fun hitDimension(p: Offset) = view.dimensionRects.firstOrNull { it.first.inflate(8 * density).contains(p) }?.second
    fun tap(p: Offset, m: V2) {
        hitDimension(p)?.let { model.selection = setOf(SketchItem.Constraint(it)); model.editingDimension = it; return }
        view.glyphRects.firstOrNull { it.first.inflate(6 * density).contains(p) }?.second?.let { g ->
            val item = SketchItem.Constraint(g)
            model.selection = if (item in model.selection) model.selection - item else setOf(item)
            return
        }
        if (model.select(m, tol(), true) == null) model.selection = emptySet()
    }

    Canvas(
        modifier
            .testTag("sketch.canvas")
            .semantics { contentDescription = "Sketch"; stateDescription = summary }
            .pointerInput(model) {
                awaitEachGesture {
                    val down = awaitFirstDown(requireUnconsumed = false)
                    val downPos = down.position
                    val downModel = view.toModel(downPos)
                    var moved = false
                    var multi = false
                    var last = downPos
                    var mode = 0 // 0 none, 1 input, 2 pan, 3 point drag, 4 circle drag
                    var dragIndex = -1
                    val t = tol()
                    if (model.tool == SketchTool.SELECT) {
                        val pi = model.nearestPoint(downModel, t)
                        val ei = model.nearestEntity(downModel, t)
                        when {
                            pi != null && pi != 0 -> { mode = 3; dragIndex = pi; model.beginDrag() }
                            ei != null && model.data.value.entities[ei].kind == SketchEntity.Kind.CIRCLE && model.nearestPoint(downModel, t * 2) == null -> { mode = 4; dragIndex = ei; model.beginDrag() }
                            else -> mode = 2
                        }
                    } else {
                        mode = 1
                        if (model.tool.isDrawing) { val s = model.snap(downModel, t).first; view.inputStart = s; model.hover = s }
                    }
                    var lastSpan = 0f
                    var lastCentroid = Offset.Zero
                    while (true) {
                        val ev = awaitPointerEvent()
                        val pressed = ev.changes.filter { it.pressed }
                        if (pressed.isEmpty()) {
                            val up = ev.changes.firstOrNull()?.position ?: last
                            if (!multi) {
                                val m = view.toModel(up)
                                when (mode) {
                                    3, 4 -> { model.endDrag(); if (!moved) tap(up, m) }
                                    2 -> if (!moved) tap(up, m)
                                    1 -> when {
                                        model.tool.isDrawing -> {
                                            model.place(m, t, if (moved) downModel else null)
                                            if (model.draft.isEmpty()) model.hover = null
                                        }
                                        model.tool == SketchTool.DIMENSION && hitDimension(up) != null -> model.editingDimension = hitDimension(up)
                                        else -> {
                                            model.pick(m, t)
                                            if (model.pendingLength != null) scope.launch { delay(900); model.commitPendingDimension() }
                                        }
                                    }
                                }
                            }
                            view.inputStart = null
                            ev.changes.forEach { it.consume() }
                            break
                        }
                        if (pressed.size >= 2) {
                            if (!multi) {
                                multi = true
                                if (mode == 3 || mode == 4) model.endDrag()
                                if (model.tool.isDrawing) { view.inputStart = null; model.hover = if (model.draft.isEmpty()) null else model.hover }
                                lastSpan = 0f
                            }
                            val c = pressed.fold(Offset.Zero) { a, p -> a + p.position } / pressed.size.toFloat()
                            val span = pressed.map { (it.position - c).getDistance() }.average().toFloat()
                            if (lastSpan > 0f) {
                                val before = view.toModel(c)
                                view.offset += c - lastCentroid
                                if (span > 0f) view.scale = (view.scale * span / lastSpan).coerceIn(0.1f, 800f)
                                val after = view.toScreen(before)
                                view.offset += c - after
                            }
                            lastSpan = span; lastCentroid = c
                            ev.changes.forEach { it.consume() }
                            model.hover = model.hover
                            continue
                        }
                        if (multi) { ev.changes.forEach { it.consume() }; continue }
                        val ch = pressed.first()
                        if (!ch.positionChanged()) continue
                        val p = ch.position
                        if (hypot(p.x - downPos.x, p.y - downPos.y) > 6 * density) moved = true
                        when (mode) {
                            2 -> { view.offset += p - last; model.hover = model.hover }
                            3 -> if (moved) model.dragPoint(dragIndex, model.snap(view.toModel(p), t * 0.6).first)
                            4 -> if (moved) model.dragCircle(dragIndex, view.toModel(p))
                            1 -> if (model.tool.isDrawing) model.hover = model.snap(view.toModel(p), t).first
                        }
                        view.dragging = moved
                        last = p
                        ch.consume()
                    }
                    view.dragging = false
                }
            }
    ) {
        rev.let { }
        if (view.size != size) { view.size = size; if (!view.fitted) view.fit(model) }
        drawRect(bg)
        val dims = mutableListOf<Pair<Rect, Int>>(); val glyphs = mutableListOf<Pair<Rect, Int>>()
        drawGrid(view, ink, status.red, status.green, text, faint)
        // What the sketch is drawn on.
        model.reference.filter { it.size >= 2 }.forEach { poly ->
            val path = Path().apply { moveTo(view.toScreen(poly[0])); poly.drop(1).forEach { lineTo(view.toScreen(it)) } }
            drawPath(path, ink.copy(alpha = 0.18f), style = Stroke(1.5f))
        }
        // Closed shapes.
        model.regions.forEach { r ->
            val path = Path().apply { fillType = PathFillType.EvenOdd }
            (listOf(r.outer) + r.holes).forEach { loop ->
                val pts = loop.outline.filter { it.size >= 2 }
                if (pts.isNotEmpty()) { path.moveTo(view.toScreen(V2(pts[0][0], pts[0][1]))); pts.drop(1).forEach { path.lineTo(view.toScreen(V2(it[0], it[1]))) }; path.close() }
            }
            drawPath(path, status.blue.copy(alpha = 0.08f))
        }
        val failing = model.report?.failing?.toSet() ?: emptySet()
        val failingEntities = failing.filter { it in data.constraints.indices }.flatMap { data.constraints[it].entities }.toSet()
        val picked = model.picked.toSet()
        data.entities.forEachIndexed { i, e ->
            val sel = SketchItem.Entity(i) in model.selection || SketchItem.Entity(i) in picked
            val color = when { sel -> status.orange; i in failingEntities -> status.red; e.construction -> faint; model.isDefinedEntity(i) -> ink; else -> status.blue }
            entityPath(view, model, e)?.let { drawPath(it, color, style = Stroke(if (sel) 2.5f * density else 1.6f * density, cap = StrokeCap.Round, pathEffect = if (e.construction) PathEffect.dashPathEffect(floatArrayOf(6 * density, 4 * density)) else null)) }
        }
        drawConstraints(view, model, failing, ink, faint, status.red, status.orange, plate, text, density, dims, glyphs)
        data.points.forEachIndexed { i, p ->
            val s = view.toScreen(p.v)
            val sel = SketchItem.Point(i) in model.selection || SketchItem.Point(i) in picked
            val used = i == 0 || data.entities.any { i in it.points }
            val r = (if (sel) 4.5f else if (i == 0) 4f else if (used) 2.6f else 3.2f) * density
            val color = if (sel) status.orange else if (i == 0 || model.isDefinedPoint(i)) ink else status.blue
            if (i == 0) { drawCircle(color, r, s, style = Stroke(1.2f * density)); drawCircle(color, 1.5f * density, s) }
            else drawRect(color, Offset(s.x - r, s.y - r), Size(r * 2, r * 2))
        }
        drawDraft(view, model, status.blue, ink, plate, text, density)
        view.dimensionRects = dims; view.glyphRects = glyphs
    }
}

private fun DrawScope.drawGrid(view: CanvasView, ink: Color, red: Color, green: Color, text: TextMeasurer, faint: Color) {
    val steps = listOf(0.1, 0.5, 1.0, 5.0, 10.0, 50.0, 100.0, 500.0, 1000.0, 5000.0)
    val minor = steps.firstOrNull { it * view.scale >= 10 * density } ?: 5000.0
    val lead = minor / 10.0.pow(floor(log10(minor)))
    val major = minor * (if (abs(lead - 5) < 0.01) 2 else 5)
    val lo = view.toModel(Offset(0f, size.height)); val hi = view.toModel(Offset(size.width, 0f))
    fun lines(step: Double, color: Color) {
        var x = floor(lo.x / step) * step
        while (x <= hi.x) { val s = view.toScreen(V2(x, 0.0)).x; drawLine(color, Offset(s, 0f), Offset(s, size.height), 1f); x += step }
        var y = floor(lo.y / step) * step
        while (y <= hi.y) { val s = view.toScreen(V2(0.0, y)).y; drawLine(color, Offset(0f, s), Offset(size.width, s), 1f); y += step }
    }
    lines(minor, ink.copy(alpha = 0.05f)); lines(major, ink.copy(alpha = 0.1f))
    val o = view.toScreen(V2(0.0, 0.0))
    drawLine(red.copy(alpha = 0.45f), Offset(0f, o.y), Offset(size.width, o.y), 1.5f)
    drawLine(green.copy(alpha = 0.45f), Offset(o.x, 0f), Offset(o.x, size.height), 1.5f)
    drawText(text, "Grid ${CadFormat.mm(minor)}", Offset(12 * density, size.height - 22 * density), TextStyle(fontSize = 11.sp, color = faint))
}

private fun Path.moveTo(o: Offset) = moveTo(o.x, o.y)
private fun Path.lineTo(o: Offset) = lineTo(o.x, o.y)

/** Adds a sketch arc, counter-clockwise from a0 by sweep (radians, sketch Y up). */
private fun Path.sketchArc(view: CanvasView, c: V2, r: Double, a0: Double, sweep: Double) {
    val s = view.toScreen(c); val rr = r.toFloat() * view.scale
    arcTo(Rect(s.x - rr, s.y - rr, s.x + rr, s.y + rr), (-a0 * 180 / PI).toFloat(), (-sweep * 180 / PI).toFloat(), true)
}

private fun ccwSweep(a0: Double, a1: Double): Double { var s = a1 - a0; while (s <= 0) s += 2 * PI; while (s > 2 * PI) s -= 2 * PI; return s }

private fun entityPath(view: CanvasView, model: SketchEditorModel, e: SketchEntity): Path? {
    val path = Path()
    when (e.kind) {
        SketchEntity.Kind.LINE -> { val a = model.point(e.a) ?: return null; val b = model.point(e.b) ?: return null; path.moveTo(view.toScreen(a)); path.lineTo(view.toScreen(b)) }
        SketchEntity.Kind.CIRCLE -> { val c = model.point(e.center) ?: return null; val r = e.radius ?: return null; val s = view.toScreen(c); val rr = r.toFloat() * view.scale; path.addOval(Rect(s.x - rr, s.y - rr, s.x + rr, s.y + rr)) }
        SketchEntity.Kind.ARC -> {
            val c = model.point(e.center) ?: return null; val a = model.point(e.start) ?: return null; val b = model.point(e.end) ?: return null
            val a0 = atan2(a.y - c.y, a.x - c.x); val a1 = atan2(b.y - c.y, b.x - c.x)
            path.sketchArc(view, c, (a - c).length, a0, ccwSweep(a0, a1))
        }
        SketchEntity.Kind.SPLINE -> { val pts = model.data.value.splineSamples(e); if (pts.isEmpty()) return null; path.moveTo(view.toScreen(pts[0])); pts.drop(1).forEach { path.lineTo(view.toScreen(it)) } }
    }
    return path
}

private fun midpoint(model: SketchEditorModel, e: Int): V2? {
    val ent = model.data.value.entities.getOrNull(e) ?: return null
    return when (ent.kind) {
        SketchEntity.Kind.LINE -> { val a = model.point(ent.a) ?: return null; val b = model.point(ent.b) ?: return null; (a + b) * 0.5 }
        SketchEntity.Kind.CIRCLE -> { val c = model.point(ent.center) ?: return null; val r = ent.radius ?: return null; c + V2(r * 0.707, r * 0.707) }
        SketchEntity.Kind.ARC -> {
            val c = model.point(ent.center) ?: return null; val a = model.point(ent.start) ?: return null; val b = model.point(ent.end) ?: return null
            val a0 = atan2(a.y - c.y, a.x - c.x); val m = a0 + ccwSweep(a0, atan2(b.y - c.y, b.x - c.x)) / 2
            c + V2(cos(m), sin(m)) * (a - c).length
        }
        SketchEntity.Kind.SPLINE -> model.data.value.splineSamples(ent).let { if (it.isEmpty()) null else it[it.size / 2] }
    }
}

private fun DrawScope.label(view: CanvasView, text: TextMeasurer, s: String, at: Offset, color: Color, plate: Color, index: Int, density: Float, out: MutableList<Pair<Rect, Int>>) {
    val m = text.measure(s, TextStyle(fontSize = 12.sp, fontWeight = FontWeight.Medium, color = color))
    val r = Rect(at.x - m.size.width / 2 - 5 * density, at.y - m.size.height / 2 - 2 * density, at.x + m.size.width / 2 + 5 * density, at.y + m.size.height / 2 + 2 * density)
    drawRoundRect(plate.copy(alpha = 0.94f), r.topLeft, r.size, CornerRadius(5 * density))
    drawRoundRect(color.copy(alpha = 0.5f), r.topLeft, r.size, CornerRadius(5 * density), style = Stroke(0.8f * density))
    drawText(m, topLeft = Offset(r.left + 5 * density, r.top + 2 * density))
    out += r to index
}

private fun DrawScope.drawConstraints(
    view: CanvasView, model: SketchEditorModel, failing: Set<Int>, ink: Color, faint: Color, red: Color, orange: Color, plate: Color,
    text: TextMeasurer, density: Float, dims: MutableList<Pair<Rect, Int>>, glyphs: MutableList<Pair<Rect, Int>>,
) {
    val data = model.data.value
    val perEntity = HashMap<Int, Int>()
    data.constraints.forEachIndexed { i, c ->
        val sel = SketchItem.Constraint(i) in model.selection
        if (c.kind.isDimension) { drawDimension(view, model, c, i, if (i in failing) red else if (sel) orange else ink, plate, text, density, dims); return@forEachIndexed }
        val color = if (i in failing) red else if (sel) orange else faint
        val glyph = when (c.kind) {
            SketchConstraint.Kind.HORIZONTAL, SketchConstraint.Kind.HORIZONTAL_POINTS -> "H"
            SketchConstraint.Kind.VERTICAL, SketchConstraint.Kind.VERTICAL_POINTS -> "V"
            SketchConstraint.Kind.PARALLEL -> "∥"; SketchConstraint.Kind.PERPENDICULAR -> "⊥"; SketchConstraint.Kind.TANGENT -> "T"
            SketchConstraint.Kind.EQUAL -> "="; SketchConstraint.Kind.COLLINEAR -> "≡"; SketchConstraint.Kind.CONCENTRIC -> "◎"
            SketchConstraint.Kind.MIDPOINT -> "M"; SketchConstraint.Kind.SYMMETRIC -> "S"; SketchConstraint.Kind.FIXED -> "F"
            SketchConstraint.Kind.POINT_ON_LINE, SketchConstraint.Kind.POINT_ON_CIRCLE -> "∘"
            else -> return@forEachIndexed
        }
        val single = c.line ?: c.circle
        val anchors: List<V2> = when {
            single != null && c.kind !in setOf(SketchConstraint.Kind.POINT_ON_LINE, SketchConstraint.Kind.POINT_ON_CIRCLE, SketchConstraint.Kind.MIDPOINT, SketchConstraint.Kind.SYMMETRIC) -> listOfNotNull(midpoint(model, single))
            c.a != null && c.b != null -> listOfNotNull(midpoint(model, c.a), midpoint(model, c.b))
            c.p != null -> listOfNotNull(model.point(c.p))
            else -> emptyList()
        }
        anchors.forEachIndexed { k, anchor ->
            val key = single ?: (if (k == 0) c.a else c.b) ?: (-1 - (c.p ?: 0))
            val n = perEntity[key] ?: 0; perEntity[key] = n + 1
            val s = view.toScreen(anchor)
            val box = 15 * density
            val r = Rect(s.x + 6 * density + n * (box + 2 * density), s.y + 6 * density, s.x + 6 * density + n * (box + 2 * density) + box, s.y + 6 * density + box)
            drawRoundRect(plate, r.topLeft, r.size, CornerRadius(3 * density))
            drawRoundRect(color.copy(alpha = 0.6f), r.topLeft, r.size, CornerRadius(3 * density), style = Stroke(0.6f * density))
            val m = text.measure(glyph, TextStyle(fontSize = 10.sp, fontWeight = FontWeight.SemiBold, color = color))
            drawText(m, topLeft = Offset(r.center.x - m.size.width / 2, r.center.y - m.size.height / 2))
            glyphs += r to i
        }
    }
}

private fun DrawScope.drawDimension(view: CanvasView, model: SketchEditorModel, c: SketchConstraint, index: Int, color: Color, plate: Color, text: TextMeasurer, density: Float, out: MutableList<Pair<Rect, Int>>) {
    val data = model.data.value
    val fx = if (c.expression == null) "" else "ƒ "
    val value = c.value ?: 0.0
    val stroke = color.copy(alpha = 0.7f); val w = 0.8f * density
    fun arrowLine(a: Offset, b: Offset) {
        drawLine(stroke, a, b, w)
        for ((from, to) in listOf(a to b, b to a)) {
            val ang = atan2((to.y - from.y).toDouble(), (to.x - from.x).toDouble()); val l = 6 * density
            drawLine(stroke, from, Offset(from.x + l * cos(ang + 0.4).toFloat(), from.y + l * sin(ang + 0.4).toFloat()), w)
            drawLine(stroke, from, Offset(from.x + l * cos(ang - 0.4).toFloat(), from.y + l * sin(ang - 0.4).toFloat()), w)
        }
    }
    when (c.kind) {
        SketchConstraint.Kind.LENGTH, SketchConstraint.Kind.DISTANCE, SketchConstraint.Kind.HORIZONTAL_DISTANCE, SketchConstraint.Kind.VERTICAL_DISTANCE -> {
            val l = c.line?.let { data.entities.getOrNull(it) }
            val pa = (if (c.kind == SketchConstraint.Kind.LENGTH) model.point(l?.a) else model.point(c.p)) ?: return
            var pb = (if (c.kind == SketchConstraint.Kind.LENGTH) model.point(l?.b) else model.point(c.q)) ?: return
            if (c.kind == SketchConstraint.Kind.HORIZONTAL_DISTANCE) pb = V2(pb.x, pa.y)
            if (c.kind == SketchConstraint.Kind.VERTICAL_DISTANCE) pb = V2(pa.x, pb.y)
            val d = pb - pa; if (d.length < 1e-9) return
            val n = V2(-d.y, d.x) * (1 / d.length)
            val off = n * (22 * density / view.scale).toDouble()
            val sa = view.toScreen(pa + off); val sb = view.toScreen(pb + off)
            drawLine(stroke, view.toScreen(pa), view.toScreen(pa + off * 1.2), w); drawLine(stroke, view.toScreen(pb), view.toScreen(pb + off * 1.2), w)
            arrowLine(sa, sb)
            label(view, text, fx + CadFormat.number(value, 2), (sa + sb) / 2f, color, plate, index, density, out)
        }
        SketchConstraint.Kind.POINT_LINE_DISTANCE -> {
            val p = model.point(c.p) ?: return; val l = c.line?.let { data.entities.getOrNull(it) } ?: return
            val a = model.point(l.a) ?: return; val b = model.point(l.b) ?: return
            val ab = b - a; val len = ab.length; if (len < 1e-12) return
            val u = ab * (1 / len); val t = (p.x - a.x) * u.x + (p.y - a.y) * u.y
            val sa = view.toScreen(p); val sb = view.toScreen(a + u * t)
            arrowLine(sa, sb); label(view, text, fx + CadFormat.number(value, 2), (sa + sb) / 2f, color, plate, index, density, out)
        }
        SketchConstraint.Kind.RADIUS, SketchConstraint.Kind.DIAMETER -> {
            val ent = c.circle?.let { data.entities.getOrNull(it) } ?: return; val center = model.point(ent.center) ?: return
            val r = if (ent.kind == SketchEntity.Kind.CIRCLE) ent.radius ?: 0.0 else ((model.point(ent.start) ?: center) - center).length
            val dir = V2(0.7071, 0.7071)
            val rim = view.toScreen(center + dir * r)
            if (c.kind == SketchConstraint.Kind.DIAMETER) arrowLine(view.toScreen(center - dir * r), rim) else arrowLine(view.toScreen(center), rim)
            label(view, text, fx + (if (c.kind == SketchConstraint.Kind.DIAMETER) "⌀" else "R") + CadFormat.number(value, 2), Offset(rim.x + 18 * density, rim.y - 10 * density), color, plate, index, density, out)
        }
        SketchConstraint.Kind.ANGLE -> {
            val la = c.a?.let { data.entities.getOrNull(it) } ?: return; val lb = c.b?.let { data.entities.getOrNull(it) } ?: return
            val a0 = model.point(la.a) ?: return; val a1 = model.point(la.b) ?: return; val b0 = model.point(lb.a) ?: return; val b1 = model.point(lb.b) ?: return
            val u = a1 - a0; val v = b1 - b0
            val den = u.x * v.y - u.y * v.x
            var at = (a0 + a1 + b0 + b1) * 0.25
            if (abs(den) > 1e-12) { val t = ((b0.x - a0.x) * v.y - (b0.y - a0.y) * v.x) / den; at = a0 + u * t }
            val r = (36 * density / view.scale).toDouble()
            val start = atan2(u.y, u.x)
            drawPath(Path().apply { sketchArc(view, at, r, start, value) }, stroke, style = Stroke(w))
            val mid = start + value / 2
            label(view, text, fx + CadFormat.degrees(value), view.toScreen(at + V2(cos(mid), sin(mid)) * (r * 1.5)), color, plate, index, density, out)
        }
        else -> {}
    }
}

private fun DrawScope.drawDraft(view: CanvasView, model: SketchEditorModel, color: Color, ink: Color, plate: Color, text: TextMeasurer, density: Float) {
    if (!model.tool.isDrawing) return
    val st = Stroke(2f * density)
    val h = model.hover ?: return
    drawCircle(color, 4 * density, view.toScreen(h))
    var draft = model.draft
    if (draft.isEmpty() && view.dragging) view.inputStart?.let { draft = listOf(it) }
    var preview: String? = null
    fun line(a: V2, b: V2) = drawLine(color, view.toScreen(a), view.toScreen(b), st.width)
    fun circle(c: V2, r: Double) = drawCircle(color, r.toFloat() * view.scale, view.toScreen(c), style = st)
    when (model.tool) {
        SketchTool.LINE -> (model.point(model.anchor) ?: draft.firstOrNull())?.let { a -> line(a, h); val d = h - a; preview = "${CadFormat.number(d.length, 2)}  ${CadFormat.degrees(atan2(d.y, d.x))}" }
        SketchTool.RECTANGLE, SketchTool.CENTER_RECTANGLE -> draft.firstOrNull()?.let { a ->
            val lo: V2; val hi: V2
            if (model.tool == SketchTool.RECTANGLE) { lo = V2(min(a.x, h.x), min(a.y, h.y)); hi = V2(max(a.x, h.x), max(a.y, h.y)) }
            else { val d = V2(abs(h.x - a.x), abs(h.y - a.y)); lo = a - d; hi = a + d }
            val tl = view.toScreen(V2(lo.x, hi.y))
            drawRect(color, tl, Size((hi.x - lo.x).toFloat() * view.scale, (hi.y - lo.y).toFloat() * view.scale), style = st)
            preview = "${CadFormat.number(hi.x - lo.x, 2)} × ${CadFormat.number(hi.y - lo.y, 2)}"
        }
        SketchTool.CIRCLE -> draft.firstOrNull()?.let { a -> circle(a, (h - a).length); preview = "⌀${CadFormat.number((h - a).length * 2, 2)}" }
        SketchTool.POLYGON -> draft.firstOrNull()?.let { a ->
            val n = max(3, model.polygonSides); val r = (h - a).length; val a0 = atan2(h.y - a.y, h.x - a.x)
            val path = Path()
            for (k in 0..n) { val ang = a0 + k * 2 * PI / n; val p = view.toScreen(a + V2(cos(ang), sin(ang)) * r); if (k == 0) path.moveTo(p) else path.lineTo(p) }
            drawPath(path, color, style = st); preview = "$n sides, R${CadFormat.number(r, 2)}"
        }
        SketchTool.ARC, SketchTool.ARC3, SketchTool.SLOT -> when (draft.size) {
            1 -> { line(draft[0], h); val len = CadFormat.number((h - draft[0]).length, 2); preview = when (model.tool) { SketchTool.ARC -> "R$len"; SketchTool.SLOT -> "Length $len"; else -> "Chord $len" } }
            2 -> when (model.tool) {
                SketchTool.ARC -> {
                    val c = draft[0]; val r = (draft[1] - c).length
                    val a0 = atan2(draft[1].y - c.y, draft[1].x - c.x); val sweep = ccwSweep(a0, atan2(h.y - c.y, h.x - c.x))
                    drawPath(Path().apply { sketchArc(view, c, r, a0, sweep) }, color, style = st)
                    preview = "R${CadFormat.number(r, 2)}  ${CadFormat.degrees(sweep)}"
                }
                SketchTool.ARC3 -> circumcenter(draft[0], draft[1], h)?.let { c ->
                    val r = (draft[0] - c).length
                    val ccw = angleWithin(h - c, draft[0] - c, draft[1] - c)
                    val (s, e) = if (ccw) draft[0] to draft[1] else draft[1] to draft[0]
                    val a0 = atan2(s.y - c.y, s.x - c.x)
                    drawPath(Path().apply { sketchArc(view, c, r, a0, ccwSweep(a0, atan2(e.y - c.y, e.x - c.x))) }, color, style = st)
                }
                else -> {
                    val axis = draft[1] - draft[0]
                    if (axis.length > 1e-9) {
                        val u = axis * (1 / axis.length); val n = V2(-u.y, u.x)
                        val r = abs((h.x - draft[0].x) * n.x + (h.y - draft[0].y) * n.y)
                        for (side in listOf(1.0, -1.0)) line(draft[0] + n * (r * side), draft[1] + n * (r * side))
                        circle(draft[0], r); circle(draft[1], r)
                    }
                }
            }
        }
        SketchTool.SPLINE -> if (draft.isNotEmpty()) {
            val pts = SplineCurve.samples(draft + h, false)
            drawPath(Path().apply { moveTo(view.toScreen(pts[0])); pts.drop(1).forEach { lineTo(view.toScreen(it)) } }, color, style = st)
            draft.forEach { drawCircle(color, 3.5f * density, view.toScreen(it)) }
            preview = if (draft.size >= 3) "Tap the first point to close" else "${draft.size} points"
        }
        else -> {}
    }
    preview?.let { p ->
        // Above and left of the finger, where it doesn't cover it.
        val s = view.toScreen(h)
        val m = text.measure(p, TextStyle(fontSize = 15.sp, fontWeight = FontWeight.SemiBold, color = ink))
        var x = s.x - m.size.width - 24 * density; var y = s.y - m.size.height - 56 * density
        if (x < 8 * density) x = s.x + 16 * density
        if (y < 8 * density) y = s.y + 32 * density
        val box = Rect(x, y, x + m.size.width + 14 * density, y + m.size.height + 8 * density)
        drawRoundRect(plate.copy(alpha = 0.96f), box.topLeft, box.size, CornerRadius(6 * density))
        drawText(m, topLeft = Offset(box.left + 7 * density, box.top + 4 * density))
    }
}

