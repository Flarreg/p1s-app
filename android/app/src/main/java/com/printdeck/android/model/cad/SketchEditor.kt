package com.printdeck.android.model.cad

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.acos
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.round
import kotlin.math.sin
import kotlin.math.sqrt
import kotlin.math.tan

// The sketch editor's state, as the iPad's SketchEditor.swift and
// SketchModify.swift: tools, what is picked, drawing in progress, the modify
// tools and the sketch's own undo history. Every change re-solves the sketch.

enum class SketchTool(val title: String) {
    SELECT("Select"), LINE("Line"), RECTANGLE("Rectangle"), CENTER_RECTANGLE("Center rectangle"), CIRCLE("Circle"),
    ARC("Center arc"), ARC3("Three-point arc"), POLYGON("Polygon"), SLOT("Slot"), SPLINE("Spline"), POINT("Point"), DIMENSION("Dimension"),
    COINCIDENT("Coincident"), HORIZONTAL("Horizontal"), VERTICAL("Vertical"), PARALLEL("Parallel"), PERPENDICULAR("Perpendicular"),
    TANGENT("Tangent"), EQUAL("Equal"), CONCENTRIC("Concentric"), MIDPOINT("Midpoint"), SYMMETRIC("Symmetric"), FIX("Fix"),
    TRIM("Trim"), OFFSET("Offset"), FILLET("Sketch fillet"), MIRROR("Mirror"), PROJECT("Project");

    val isDrawing get() = this in DRAWING
    val isConstraint get() = this in CONSTRAINTS
    val isModify get() = this in MODIFY

    companion object {
        val MODIFY = listOf(TRIM, OFFSET, FILLET, MIRROR, PROJECT)
        val DRAWING = listOf(LINE, RECTANGLE, CENTER_RECTANGLE, CIRCLE, ARC, ARC3, POLYGON, SLOT, SPLINE, POINT)
        val CONSTRAINTS = listOf(COINCIDENT, HORIZONTAL, VERTICAL, PARALLEL, PERPENDICULAR, TANGENT, EQUAL, CONCENTRIC, MIDPOINT, SYMMETRIC, FIX)
    }
}

sealed class SketchItem {
    data class Point(val i: Int) : SketchItem()
    data class Entity(val i: Int) : SketchItem()
    data class Constraint(val i: Int) : SketchItem()
}

/** A sketch being changed in place, turned back into SketchData at the end of a change. */
class MSketch(d: SketchData) {
    val points = d.points.toMutableList()
    val entities = d.entities.toMutableList()
    val constraints = d.constraints.toMutableList()
    fun addPoint(p: V2): Int { points += SketchPoint.of(p); return points.size - 1 }
    fun build() = SketchData(points.toList(), entities.toList(), constraints.toList())
    fun remove(removed: Set<Int>, removedPoints: Set<Int> = emptySet()) {
        val r = build().remove(removed, removedPoints)
        points.clear(); points += r.points; entities.clear(); entities += r.entities; constraints.clear(); constraints += r.constraints
    }
}

/** A sketch curve as plain geometry, for intersections. */
sealed class SketchCurve {
    data class Seg(val a: V2, val b: V2) : SketchCurve()
    data class Circ(val c: V2, val r: Double) : SketchCurve()
    /** Centre, radius, start angle and counter-clockwise sweep. */
    data class Arc(val c: V2, val r: Double, val a0: Double, val sweep: Double) : SketchCurve()

    val span: Double get() = when (this) { is Seg -> 1.0; is Circ -> TAU; is Arc -> sweep }

    /** Where this curve's underlying line or circle meets the other's. */
    fun rawIntersections(o: SketchCurve): List<V2> {
        val l1 = (this as? Seg)?.let { it.a to (it.b - it.a) }; val l2 = (o as? Seg)?.let { it.a to (it.b - it.a) }
        val r1 = when (this) { is Circ -> c to r; is Arc -> c to r; else -> null }; val r2 = when (o) { is Circ -> o.c to o.r; is Arc -> o.c to o.r; else -> null }
        if (l1 != null && l2 != null) return listOfNotNull(lineIntersection(l1.first, l1.second, l2.first, l2.second))
        if ((l1 != null && r2 != null) || (r1 != null && l2 != null)) {
            val (p, d) = l1 ?: l2!!; val (c, r) = r2 ?: r1!!
            val f = p - c
            val a = dot(d, d); val b = 2 * dot(f, d); val k = dot(f, f) - r * r
            val disc = b * b - 4 * a * k
            if (a <= 1e-18 || disc < -1e-12 * max(b * b, 1.0)) return emptyList()
            val s = sqrt(max(disc, 0.0))
            if (s < 1e-12) return listOf(p + d * (-b / (2 * a)))
            return listOf(p + d * ((-b - s) / (2 * a)), p + d * ((-b + s) / (2 * a)))
        }
        val (c1, rr1) = r1!!; val (c2, rr2) = r2!!
        val v = c2 - c1
        val dist = v.length
        if (dist <= 1e-12 || dist > rr1 + rr2 + 1e-9 || dist < abs(rr1 - rr2) - 1e-9) return emptyList()
        val a = (rr1 * rr1 - rr2 * rr2 + dist * dist) / (2 * dist)
        val h = sqrt(max(rr1 * rr1 - a * a, 0.0))
        val m = c1 + v * (a / dist)
        val n = V2(-v.y, v.x) * (1 / dist)
        if (h < 1e-12) return listOf(m)
        return listOf(m + n * h, m - n * h)
    }

    /** The position of p along the curve, or null off its extent (with slack). */
    fun parameter(p: V2, slack: Double = 1e-7): Double? = when (this) {
        is Seg -> {
            val d = b - a; val l2 = dot(d, d)
            if (l2 <= 1e-18) null else {
                val t = dot(p - a, d) / l2; val tolT = slack / sqrt(l2)
                if (t >= -tolT && t <= 1 + tolT) t.coerceIn(0.0, 1.0) else null
            }
        }
        is Circ -> wrap(atan2(p.y - c.y, p.x - c.x))
        is Arc -> {
            val ang = wrap(atan2(p.y - c.y, p.x - c.x) - a0); val tolA = slack / max(r, 1e-9)
            if (ang <= sweep + tolA) min(ang, sweep) else if (ang >= TAU - tolA) 0.0 else null
        }
    }
}

private const val TAU = 2 * PI
private fun wrap(a: Double): Double { val r = a % TAU; return if (r < 0) r + TAU else r }
private fun dot(a: V2, b: V2) = a.x * b.x + a.y * b.y
private fun cross2(a: V2, b: V2) = a.x * b.y - a.y * b.x
private fun normalize(a: V2): V2 { val l = a.length; return if (l > 0) a * (1 / l) else a }
private fun leftNormal(d: V2): V2 { val n = V2(-d.y, d.x); val l = n.length; return if (l > 1e-12) n * (1 / l) else V2(0.0, 0.0) }
private fun lineIntersection(p: V2, d: V2, q: V2, e: V2): V2? {
    val den = cross2(d, e)
    if (abs(den) <= 1e-12 * max(dot(d, d) * dot(e, e), 1e-30)) return null
    return p + d * (cross2(q - p, e) / den)
}

fun segmentDistance(p: V2, a: V2, b: V2): Double {
    val ab = b - a; val len2 = dot(ab, ab)
    if (len2 <= 1e-18) return (p - a).length
    return (p - (a + ab * (dot(p - a, ab) / len2).coerceIn(0.0, 1.0))).length
}

/** Whether direction v lies counter-clockwise between from and to. */
fun angleWithin(v: V2, from: V2, to: V2): Boolean {
    val a0 = atan2(from.y, from.x)
    var a1 = atan2(to.y, to.x) - a0
    var a = atan2(v.y, v.x) - a0
    while (a1 <= 0) a1 += TAU
    while (a < 0) a += TAU
    return a <= a1
}

fun circumcenter(a: V2, b: V2, c: V2): V2? {
    val d = 2 * (a.x * (b.y - c.y) + b.x * (c.y - a.y) + c.x * (a.y - b.y))
    if (abs(d) <= 1e-12) return null
    val a2 = dot(a, a); val b2 = dot(b, b); val c2 = dot(c, c)
    return V2((a2 * (b.y - c.y) + b2 * (c.y - a.y) + c2 * (a.y - b.y)) / d, (a2 * (c.x - b.x) + b2 * (a.x - c.x) + c2 * (b.x - a.x)) / d)
}

class SketchEditorModel(val index: Int?, val plane: PlaneRef, val frame: CadFrame, data0: SketchData, var name: String, autoConstrain: Boolean = true) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    /** Bumped on every change, so the canvas redraws. */
    private val _rev = MutableStateFlow(0)
    val rev: StateFlow<Int> = _rev
    private fun touch() { _rev.value++ }

    val data = MutableStateFlow(if (data0.points.isEmpty()) SketchData() else data0)
    var report: SolveReport? = null; private set
    var regions: List<SketchRegion> = emptyList(); private set
    var reference: List<List<V2>> = emptyList()
    /** The document's parameters, for dimensions typed as expressions. */
    var variables: Map<String, Double> = emptyMap()
        set(v) { val changed = v != field; field = v; if (changed) refreshExpressions() }

    var tool: SketchTool = SketchTool.LINE
        set(v) {
            if (v != field) {
                if (field == SketchTool.SPLINE) finishSpline()
                field = v
                cancelDraft(); picked = emptyList(); offsetChain = emptyList(); touch()
            }
        }
    var construction = false
    var polygonSides = 6
    var offsetDistance = 2.0
    var filletRadius = 2.0
    /** The chain the offset tool picked, waiting for a tap on the side. */
    var offsetChain: List<Pair<Int, Boolean>> = emptyList()
    var autoConstrain = autoConstrain
    var gridSnap = false
    var gridStep = 1.0

    var selection: Set<SketchItem> = emptySet()
        set(v) { field = v; touch() }
    /** Items picked so far for a constraint or dimension tool. */
    var picked: List<SketchItem> = emptyList()
    /** Points of a shape being drawn, in sketch millimetres. */
    var draft: List<V2> = emptyList(); private set
    /** Where the pointer is now, for the rubber band. */
    var hover: V2? = null
        set(v) { field = v; touch() }
    var anchor: Int? = null; private set
    private var splineHits: List<Int?> = emptyList()
    /** A dimension whose value is being typed. */
    var editingDimension: Int? = null
        set(v) { field = v; touch() }
    var status: String? = null
        set(v) { field = v; touch() }

    private val undoStack = ArrayDeque<SketchData>()
    private val redoStack = ArrayDeque<SketchData>()
    val undoName: String? get() = if (undoStack.isEmpty()) null else "Sketch edit"
    val redoName: String? get() = if (redoStack.isEmpty()) null else "Sketch edit"
    private var dragStart: SketchData? = null

    init { resolve() }

    private val d get() = data.value

    // Solving and history

    private fun resolve(drag: Pair<Int, V2>? = null) {
        try {
            val r = SketchSolver.solve(d, drag)
            data.value = r.sketch; report = r.report; regions = r.regions
        } catch (e: Exception) { status = e.message ?: "The sketch couldn't be solved" }
        touch()
    }

    /** Changes the sketch as one undo step. */
    fun change(body: (MSketch) -> Unit) {
        val m = MSketch(d)
        body(m)
        val next = m.build()
        if (next == d) return
        undoStack.addLast(d)
        while (undoStack.size > 200) undoStack.removeFirst()
        redoStack.clear()
        data.value = next
        resolve()
    }

    fun undo() {
        cancelDraft()
        val prev = undoStack.removeLastOrNull() ?: return
        redoStack.addLast(d); data.value = prev; selection = emptySet(); resolve()
    }

    fun redo() {
        cancelDraft()
        val next = redoStack.removeLastOrNull() ?: return
        undoStack.addLast(d); data.value = next; selection = emptySet(); resolve()
    }

    // Facts for drawing

    fun point(i: Int?): V2? = i?.let { d.points.getOrNull(it)?.v }
    fun isDefinedPoint(i: Int) = report?.pointDefined?.getOrNull(i) ?: false
    fun isDefinedEntity(i: Int) = report?.entityDefined?.getOrNull(i) ?: false
    fun isFailing(c: Int) = report?.failing?.contains(c) ?: false

    val statusText: String get() {
        status?.let { return it }
        val r = report ?: return ""
        return when (r.status) {
            SolveReport.Status.INVALID -> r.message ?: "The sketch refers to missing geometry"
            SolveReport.Status.CONFLICT -> if (r.failing.size == 1) "One constraint conflicts with the others" else "${r.failing.size} constraints conflict"
            SolveReport.Status.SOLVED -> when {
                d.entities.isEmpty() -> "Draw with a finger or a stylus"
                r.dof == 0 -> "Fully defined"
                r.dof == 1 -> "1 degree of freedom left"
                else -> "${r.dof} degrees of freedom left"
            }
        }
    }
    val hasProblem get() = report?.let { it.status != SolveReport.Status.SOLVED } ?: false
    val isFullyDefined get() = report?.status == SolveReport.Status.SOLVED && report?.dof == 0 && d.entities.isNotEmpty()

    // Hit testing (tolerance in sketch millimetres)

    fun nearestPoint(p: V2, tol: Double, excluding: Set<Int> = emptySet()): Int? =
        d.points.withIndex().filter { it.index !in excluding }.map { it.index to (it.value.v - p).length }.filter { it.second <= tol }.minByOrNull { it.second }?.first

    fun distanceTo(p: V2, i: Int): Double {
        val e = d.entities[i]
        return when (e.kind) {
            SketchEntity.Kind.LINE -> { val a = point(e.a); val b = point(e.b); if (a != null && b != null) segmentDistance(p, a, b) else Double.POSITIVE_INFINITY }
            SketchEntity.Kind.CIRCLE -> { val c = point(e.center); val r = e.radius; if (c != null && r != null) abs((p - c).length - r) else Double.POSITIVE_INFINITY }
            SketchEntity.Kind.ARC -> {
                val c = point(e.center); val s = point(e.start); val t = point(e.end)
                if (c == null || s == null || t == null) Double.POSITIVE_INFINITY
                else if (angleWithin(p - c, s - c, t - c)) abs((p - c).length - (s - c).length) else min((p - s).length, (p - t).length)
            }
            SketchEntity.Kind.SPLINE -> {
                val pts = d.splineSamples(e)
                if (pts.size < 2) pts.firstOrNull()?.let { (p - it).length } ?: Double.POSITIVE_INFINITY
                else pts.zipWithNext { a, b -> segmentDistance(p, a, b) }.min()
            }
        }
    }

    fun nearestEntity(p: V2, tol: Double): Int? = d.entities.indices.map { it to distanceTo(p, it) }.filter { it.second <= tol }.minByOrNull { it.second }?.first

    /** Snaps a pointer position: to a point, a line's midpoint, or the grid. */
    fun snap(p: V2, tol: Double): Pair<V2, Int?> {
        nearestPoint(p, tol)?.let { return d.points[it].v to it }
        for (e in d.entities) if (e.kind == SketchEntity.Kind.LINE) {
            val a = point(e.a); val b = point(e.b)
            if (a != null && b != null) { val m = (a + b) * 0.5; if ((m - p).length <= tol * 0.8) return m to null }
        }
        if (gridSnap && gridStep > 0) return V2(round(p.x / gridStep) * gridStep, round(p.y / gridStep) * gridStep) to null
        return p to null
    }

    // Drawing

    fun cancelDraft() { draft = emptyList(); splineHits = emptyList(); offsetChain = emptyList(); anchor = null; hover = null }

    private fun pointIndex(m: MSketch, p: V2, existing: Int?): Int = if (existing != null && existing in m.points.indices) existing else m.addPoint(p)

    private fun autoAlign(m: MSketch, line: Int) {
        val a = m.entities[line].a; val b = m.entities[line].b
        if (!autoConstrain || a == null || b == null) return
        val v = m.points[b].v - m.points[a].v
        if (v.length <= 1e-9) return
        val angle = abs(atan2(v.y, v.x)) * 180 / PI
        if (angle < 4 || angle > 176) m.constraints += SketchConstraint(SketchConstraint.Kind.HORIZONTAL, line = line)
        else if (abs(angle - 90) < 4) m.constraints += SketchConstraint(SketchConstraint.Kind.VERTICAL, line = line)
    }

    /** A tap (or the end of a stroke) with a drawing tool. */
    fun place(raw: V2, tol: Double, dragFrom: V2? = null) {
        val (p, hit) = snap(raw, tol)
        when (tool) {
            SketchTool.POINT -> change { it.addPoint(p) }
            SketchTool.LINE -> {
                if (dragFrom != null && anchor == null) {
                    val (s, sHit) = snap(dragFrom, tol)
                    if ((p - s).length <= tol) return
                    var newAnchor: Int? = null
                    change { m ->
                        val a = pointIndex(m, s, sHit); val b = pointIndex(m, p, hit)
                        m.entities += SketchEntity.line(a, b, construction); autoAlign(m, m.entities.size - 1); newAnchor = b
                    }
                    anchor = newAnchor; touch(); return
                }
                val a = anchor
                if (a == null) {
                    var start: Int? = null
                    change { m -> start = pointIndex(m, p, hit) }
                    anchor = start ?: hit; draft = listOf(p); touch(); return
                }
                if (hit == a || (p - (point(a) ?: p)).length <= tol * 0.5) { cancelDraft(); return }
                var newAnchor: Int? = null
                var closed = false
                change { m ->
                    val b = pointIndex(m, p, hit)
                    m.entities += SketchEntity.line(a, b, construction); autoAlign(m, m.entities.size - 1); newAnchor = b
                    // Back on a point that already had a line: the loop is closed.
                    closed = hit != null && m.entities.dropLast(1).any { b in it.points }
                }
                if (closed) cancelDraft() else { anchor = newAnchor; draft = listOf(p) }
                touch()
            }
            SketchTool.RECTANGLE, SketchTool.CENTER_RECTANGLE, SketchTool.CIRCLE, SketchTool.POLYGON -> {
                if (dragFrom != null && draft.isEmpty()) draft = listOf(snap(dragFrom, tol).first)
                if (draft.isEmpty()) { draft = listOf(p); touch(); return }
                val first = draft[0]
                if ((p - first).length <= tol * 0.5) return
                commitTwoPoint(first, p, nearestPoint(first, 1e-9), hit)
                draft = emptyList(); touch()
            }
            SketchTool.ARC, SketchTool.ARC3, SketchTool.SLOT -> {
                if (dragFrom != null && draft.isEmpty()) draft = listOf(snap(dragFrom, tol).first)
                draft = draft + p
                if (draft.size == 3) { commitThreePoint(draft[0], draft[1], draft[2], draft.map { nearestPoint(it, 1e-9) }); draft = emptyList() }
                else if (draft.size == 2 && (draft[1] - draft[0]).length <= tol * 0.5) draft = draft.dropLast(1)
                touch()
            }
            SketchTool.SPLINE -> {
                if (dragFrom != null && draft.isEmpty()) {
                    val (q, h) = snap(dragFrom, tol)
                    if ((p - q).length > tol * 0.5) { draft = draft + q; splineHits = splineHits + h }
                }
                // Tap fit points in order. Tapping the first again closes the spline; the last again ends it open.
                if (draft.size >= 3 && (p - draft[0]).length <= tol) finishSpline(true)
                else if (draft.lastOrNull()?.let { (p - it).length <= tol * 0.5 } == true) finishSpline()
                else { draft = draft + p; splineHits = splineHits + hit }
                touch()
            }
            else -> {}
        }
    }

    /** Turns the fit points tapped so far into a spline. */
    fun finishSpline(closed: Boolean = false) {
        val pts = draft; val hits = splineHits
        draft = emptyList(); splineHits = emptyList()
        if (pts.size < (if (closed) 3 else 2)) return
        val c = construction
        change { m ->
            val fit = pts.mapIndexed { k, q -> val existing = hits.getOrNull(k); if (existing != null && existing in m.points.indices) existing else m.addPoint(q) }
            m.entities += SketchEntity.spline(fit, closed, c)
        }
    }

    private fun commitTwoPoint(a: V2, b: V2, hitFirst: Int?, hitSecond: Int?) {
        val c = construction
        val t = tool
        change { m ->
            when (t) {
                SketchTool.RECTANGLE, SketchTool.CENTER_RECTANGLE -> {
                    val lo: V2; val hi: V2
                    if (t == SketchTool.RECTANGLE) { lo = V2(min(a.x, b.x), min(a.y, b.y)); hi = V2(max(a.x, b.x), max(a.y, b.y)) }
                    else { val h = V2(abs(b.x - a.x), abs(b.y - a.y)); lo = a - h; hi = a + h }
                    if (hi.x - lo.x <= 1e-6 || hi.y - lo.y <= 1e-6) return@change
                    val p0 = m.addPoint(lo); val p1 = m.addPoint(V2(hi.x, lo.y)); val p2 = m.addPoint(hi); val p3 = m.addPoint(V2(lo.x, hi.y))
                    val base = m.entities.size
                    m.entities += listOf(SketchEntity.line(p0, p1, c), SketchEntity.line(p1, p2, c), SketchEntity.line(p2, p3, c), SketchEntity.line(p3, p0, c))
                    m.constraints += listOf(SketchConstraint(SketchConstraint.Kind.HORIZONTAL, line = base), SketchConstraint(SketchConstraint.Kind.VERTICAL, line = base + 1),
                        SketchConstraint(SketchConstraint.Kind.HORIZONTAL, line = base + 2), SketchConstraint(SketchConstraint.Kind.VERTICAL, line = base + 3))
                    // Width and height, shown and editable at once, unless automatic constraints are off.
                    if (!c && autoConstrain) m.constraints += listOf(
                        SketchConstraint(SketchConstraint.Kind.DISTANCE, p = p0, q = p1, value = hi.x - lo.x),
                        SketchConstraint(SketchConstraint.Kind.DISTANCE, p = p1, q = p2, value = hi.y - lo.y))
                    if (t == SketchTool.CENTER_RECTANGLE) {
                        val center = pointIndex(m, a, hitFirst)
                        m.entities += SketchEntity.line(p0, p2, true)
                        m.constraints += SketchConstraint(SketchConstraint.Kind.MIDPOINT, p = center, line = m.entities.size - 1)
                    } else if (hitFirst != null) {
                        val corner = listOf(p0, p1, p2, p3).minBy { (m.points[it].v - a).length }
                        m.constraints += SketchConstraint(SketchConstraint.Kind.COINCIDENT, p = corner, q = hitFirst)
                    }
                }
                SketchTool.CIRCLE -> {
                    val center = pointIndex(m, a, hitFirst)
                    val r = (b - a).length
                    m.entities += SketchEntity.circle(center, r, c)
                    if (!c && autoConstrain) m.constraints += SketchConstraint(SketchConstraint.Kind.DIAMETER, circle = m.entities.size - 1, value = r * 2)
                }
                SketchTool.POLYGON -> {
                    val n = polygonSides.coerceIn(3, 64)
                    val center = pointIndex(m, a, hitFirst)
                    val r = (b - a).length
                    val a0 = atan2(b.y - a.y, b.x - a.x)
                    val pts = (0 until n).map { k -> m.addPoint(a + V2(cos(a0 + k * 2 * PI / n), sin(a0 + k * 2 * PI / n)) * r) }
                    m.entities += SketchEntity.circle(center, r, true)
                    val circle = m.entities.size - 1
                    val first = m.entities.size
                    for (k in 0 until n) m.entities += SketchEntity.line(pts[k], pts[(k + 1) % n], c)
                    for (k in 0 until n) m.constraints += SketchConstraint(SketchConstraint.Kind.POINT_ON_CIRCLE, p = pts[k], circle = circle)
                    for (k in 1 until n) m.constraints += SketchConstraint(SketchConstraint.Kind.EQUAL, a = first, b = first + k)
                }
                else -> {}
            }
        }
    }

    private fun commitThreePoint(p0: V2, p1: V2, p2: V2, hits: List<Int?>) {
        val c = construction
        val t = tool
        change { m ->
            when (t) {
                SketchTool.ARC -> {
                    // Centre, start, then the end's direction.
                    val r = (p1 - p0).length
                    val dir = p2 - p0
                    if (r <= 1e-6 || dir.length <= 1e-9) return@change
                    val end = p0 + normalize(dir) * r
                    val ci = pointIndex(m, p0, hits[0]); val si = pointIndex(m, p1, hits[1]); val ei = m.addPoint(end)
                    m.entities += SketchEntity.arc(ci, si, ei, c)
                }
                SketchTool.ARC3 -> {
                    // Start, end, and a point the arc passes through.
                    val center = circumcenter(p0, p1, p2) ?: return@change
                    val ci = m.addPoint(center); val si = pointIndex(m, p0, hits[0]); val ei = pointIndex(m, p1, hits[1])
                    m.entities += if (angleWithin(p2 - center, p0 - center, p1 - center)) SketchEntity.arc(ci, si, ei, c) else SketchEntity.arc(ci, ei, si, c)
                }
                SketchTool.SLOT -> {
                    val axis = p1 - p0
                    val len = axis.length
                    if (len <= 1e-6) return@change
                    val u = axis * (1 / len); val n = V2(-u.y, u.x)
                    val r = max(abs(dot(p2 - p0, n)), 1e-3)
                    val c1 = pointIndex(m, p0, hits[0]); val c2 = pointIndex(m, p1, hits[1])
                    val a = m.addPoint(p0 + n * r); val b = m.addPoint(p1 + n * r); val e = m.addPoint(p1 - n * r); val f = m.addPoint(p0 - n * r)
                    val base = m.entities.size
                    m.entities += listOf(SketchEntity.line(b, a, c), SketchEntity.arc(c1, a, f, c), SketchEntity.line(f, e, c), SketchEntity.arc(c2, e, b, c))
                    val k = SketchConstraint.Kind.TANGENT
                    m.constraints += listOf(SketchConstraint(k, a = base, b = base + 1), SketchConstraint(k, a = base, b = base + 3),
                        SketchConstraint(k, a = base + 2, b = base + 1), SketchConstraint(k, a = base + 2, b = base + 3),
                        SketchConstraint(SketchConstraint.Kind.EQUAL, a = base + 1, b = base + 3))
                }
                else -> {}
            }
        }
    }

    // Selecting, dragging, deleting

    fun select(p: V2, tol: Double, extend: Boolean): SketchItem? {
        val item: SketchItem? = nearestPoint(p, tol)?.let { SketchItem.Point(it) } ?: nearestEntity(p, tol)?.let { SketchItem.Entity(it) }
        if (item != null) selection = if (extend) { if (item in selection) selection - item else selection + item } else setOf(item)
        else if (!extend) selection = emptySet()
        return item
    }

    fun beginDrag() { dragStart = d }

    /** Moves a point under the finger; other geometry gives way. */
    fun dragPoint(i: Int, p: V2) { if (i != 0 && i in d.points.indices) resolve(i to p) }

    /** Changes a circle's radius by dragging its rim, when no dimension holds it. */
    fun dragCircle(e: Int, p: V2) {
        val ent = d.entities.getOrNull(e) ?: return
        if (ent.kind != SketchEntity.Kind.CIRCLE) return
        val c = point(ent.center) ?: return
        if (d.constraints.any { (it.kind == SketchConstraint.Kind.RADIUS || it.kind == SketchConstraint.Kind.DIAMETER) && it.circle == e }) return
        data.value = d.copy(entities = d.entities.toMutableList().also { it[e] = ent.copy(radius = max((p - c).length, 1e-3)) })
        resolve()
    }

    fun endDrag() {
        val start = dragStart ?: return
        dragStart = null
        if (start != d) { undoStack.addLast(start); redoStack.clear() }
    }

    fun deleteSelection() {
        val ents = selection.filterIsInstance<SketchItem.Entity>().map { it.i }.toSet()
        val pts = selection.filterIsInstance<SketchItem.Point>().map { it.i }.toSet()
        val cons = selection.filterIsInstance<SketchItem.Constraint>().map { it.i }.toSet()
        if (ents.isEmpty() && pts.isEmpty() && cons.isEmpty()) return
        change { m ->
            // Curves that use a deleted point go too.
            val drop = ents.toMutableSet()
            m.entities.forEachIndexed { i, e -> if (e.points.any { it in pts }) drop += i }
            val kept = m.constraints.filterIndexed { i, _ -> i !in cons }
            m.constraints.clear(); m.constraints += kept
            m.remove(drop, pts)
        }
        selection = emptySet()
    }

    fun toggleConstruction() {
        val ents = selection.filterIsInstance<SketchItem.Entity>().map { it.i }
        if (ents.isEmpty()) { construction = !construction; touch(); return }
        change { m -> for (e in ents) if (e in m.entities.indices) m.entities[e] = m.entities[e].copy(construction = !m.entities[e].construction) }
    }

    // Constraint and dimension tools

    /** A tap with a constraint or dimension tool. */
    fun pick(p: V2, tol: Double) {
        if (tool.isModify) { modify(p, tol); return }
        val item: SketchItem = nearestPoint(p, tol)?.let { SketchItem.Point(it) } ?: nearestEntity(p, tol)?.let { SketchItem.Entity(it) }
            ?: run { picked = emptyList(); touch(); return }
        if (item !in picked) picked = picked + item
        if (tool == SketchTool.DIMENSION) tryDimension() else tryConstraint()
        touch()
    }

    private fun flash(message: String) {
        status = message
        scope.launch { delay(2500); if (status == message) status = null }
    }

    private fun tryConstraint() {
        val pts = picked.filterIsInstance<SketchItem.Point>().map { it.i }
        val ents = picked.filterIsInstance<SketchItem.Entity>().map { it.i }
        val lines = ents.filter { d.entities[it].kind == SketchEntity.Kind.LINE }
        val rounds = ents.filter { d.entities[it].kind == SketchEntity.Kind.CIRCLE || d.entities[it].kind == SketchEntity.Kind.ARC }
        var made: SketchConstraint? = null
        var needMore = true
        when (tool) {
            SketchTool.HORIZONTAL, SketchTool.VERTICAL -> {
                val h = tool == SketchTool.HORIZONTAL
                if (lines.isNotEmpty() && pts.isEmpty()) made = SketchConstraint(if (h) SketchConstraint.Kind.HORIZONTAL else SketchConstraint.Kind.VERTICAL, line = lines[0])
                else if (pts.size == 2) made = SketchConstraint(if (h) SketchConstraint.Kind.HORIZONTAL_POINTS else SketchConstraint.Kind.VERTICAL_POINTS, p = pts[0], q = pts[1])
            }
            SketchTool.COINCIDENT -> made = when {
                pts.size == 2 -> SketchConstraint(SketchConstraint.Kind.COINCIDENT, p = pts[0], q = pts[1])
                pts.size == 1 && lines.isNotEmpty() -> SketchConstraint(SketchConstraint.Kind.POINT_ON_LINE, p = pts[0], line = lines[0])
                pts.size == 1 && rounds.isNotEmpty() -> SketchConstraint(SketchConstraint.Kind.POINT_ON_CIRCLE, p = pts[0], circle = rounds[0])
                else -> null
            }
            SketchTool.PARALLEL, SketchTool.PERPENDICULAR -> if (lines.size == 2) made = SketchConstraint(if (tool == SketchTool.PARALLEL) SketchConstraint.Kind.PARALLEL else SketchConstraint.Kind.PERPENDICULAR, a = lines[0], b = lines[1])
            SketchTool.TANGENT -> if (ents.size == 2 && rounds.isNotEmpty()) made = SketchConstraint(SketchConstraint.Kind.TANGENT, a = ents[0], b = ents[1])
            SketchTool.EQUAL -> made = if (lines.size == 2) SketchConstraint(SketchConstraint.Kind.EQUAL, a = lines[0], b = lines[1]) else if (rounds.size == 2) SketchConstraint(SketchConstraint.Kind.EQUAL, a = rounds[0], b = rounds[1]) else null
            SketchTool.CONCENTRIC -> if (rounds.size == 2) made = SketchConstraint(SketchConstraint.Kind.CONCENTRIC, a = rounds[0], b = rounds[1])
            SketchTool.MIDPOINT -> if (pts.size == 1 && lines.isNotEmpty()) made = SketchConstraint(SketchConstraint.Kind.MIDPOINT, p = pts[0], line = lines[0])
            SketchTool.SYMMETRIC -> if (pts.size == 2 && lines.isNotEmpty()) made = SketchConstraint(SketchConstraint.Kind.SYMMETRIC, p = pts[0], q = pts[1], line = lines[0])
            SketchTool.FIX -> {
                val q = pts.firstOrNull()?.let { point(it) }
                if (q != null) made = SketchConstraint(SketchConstraint.Kind.FIXED, p = pts[0], x = q.x, y = q.y)
                else if (ents.isNotEmpty()) {
                    // Fix every point of the curve.
                    val all = ents.flatMap { d.entities[it].points }.toSet()
                    change { m -> for (i in all) m.constraints += SketchConstraint(SketchConstraint.Kind.FIXED, p = i, x = m.points[i].x, y = m.points[i].y) }
                    picked = emptyList()
                    return
                }
            }
            else -> needMore = false
        }
        if (made != null) { val c = made; change { it.constraints += c }; picked = emptyList() }
        else if (picked.size >= 3 || !needMore) { picked = emptyList(); flash("Those can't take a ${tool.title.lowercase()} constraint") }
    }

    /** A line's length waiting to see whether a second pick follows. */
    var pendingLength: SketchConstraint? = null; private set

    private fun tryDimension() {
        val pts = picked.filterIsInstance<SketchItem.Point>().map { it.i }
        val ents = picked.filterIsInstance<SketchItem.Entity>().map { it.i }
        var made: SketchConstraint? = null
        if (picked.size == 1 && ents.isNotEmpty()) {
            val e = ents[0]; val ent = d.entities[e]
            when (ent.kind) {
                SketchEntity.Kind.LINE -> { val a = point(ent.a); val b = point(ent.b); if (a != null && b != null) made = SketchConstraint(SketchConstraint.Kind.LENGTH, line = e, value = (b - a).length) }
                SketchEntity.Kind.CIRCLE -> made = SketchConstraint(SketchConstraint.Kind.DIAMETER, circle = e, value = (ent.radius ?: 1.0) * 2)
                SketchEntity.Kind.ARC -> { val c = point(ent.center); val s = point(ent.start); if (c != null && s != null) made = SketchConstraint(SketchConstraint.Kind.RADIUS, circle = e, value = (s - c).length) }
                SketchEntity.Kind.SPLINE -> made = null
            }
            // A single line waits for a second pick (angle or distance); circles and arcs are done at once.
            if (ent.kind == SketchEntity.Kind.LINE) { pendingLength = made; return }
        } else if (pts.size == 2) {
            val a = point(pts[0]); val b = point(pts[1])
            if (a != null && b != null) made = SketchConstraint(SketchConstraint.Kind.DISTANCE, p = pts[0], q = pts[1], value = (b - a).length)
        } else if (ents.size == 2 && d.entities[ents[0]].kind == SketchEntity.Kind.LINE && d.entities[ents[1]].kind == SketchEntity.Kind.LINE) {
            val l0 = d.entities[ents[0]]; val l1 = d.entities[ents[1]]
            val a0 = point(l0.a); val b0 = point(l0.b); val a1 = point(l1.a); val b1 = point(l1.b)
            if (a0 != null && b0 != null && a1 != null && b1 != null) {
                val u = normalize(b0 - a0); val v = normalize(b1 - a1)
                val cr = cross2(u, v)
                made = if (abs(cr) < 1e-6) SketchConstraint(SketchConstraint.Kind.POINT_LINE_DISTANCE, p = l1.a, line = ents[0], value = abs(dot(a1 - a0, V2(-u.y, u.x))))
                else { var ang = atan2(cr, dot(u, v)); if (ang < 0) ang += TAU; SketchConstraint(SketchConstraint.Kind.ANGLE, a = ents[0], b = ents[1], value = ang) }
            }
        } else if (pts.size == 1 && ents.isNotEmpty()) {
            val e = ents[0]; val ent = d.entities[e]
            val q = point(pts[0]); val a = point(ent.a); val b = point(ent.b); val c = point(ent.center)
            if (ent.kind == SketchEntity.Kind.LINE && q != null && a != null && b != null) {
                val u = normalize(b - a)
                made = SketchConstraint(SketchConstraint.Kind.POINT_LINE_DISTANCE, p = pts[0], line = e, value = abs(dot(q - a, V2(-u.y, u.x))))
            } else if (c != null && q != null) made = SketchConstraint(SketchConstraint.Kind.DISTANCE, p = pts[0], q = ent.center, value = (q - c).length)
        }
        if (made != null) { pendingLength = null; add(made) }
        else if (picked.size >= 2) { picked = emptyList(); pendingLength = null }
    }

    /** Places a waiting length dimension (after a pause, or on Done). */
    fun commitPendingDimension() { val p = pendingLength ?: return; pendingLength = null; add(p) }

    private fun add(c: SketchConstraint) {
        change { it.constraints += c }
        picked = emptyList()
        editingDimension = d.constraints.size - 1
    }

    fun setDimension(index: Int, value: Double, expression: String? = null) {
        val c = d.constraints.getOrNull(index) ?: return
        if (!c.kind.isDimension || !value.isFinite()) return
        if (!(c.kind == SketchConstraint.Kind.ANGLE || value > 0 || c.kind == SketchConstraint.Kind.HORIZONTAL_DISTANCE || c.kind == SketchConstraint.Kind.VERTICAL_DISTANCE)) return
        change { m -> m.constraints[index] = m.constraints[index].copy(value = value, expression = expression) }
    }

    /** Works out dimensions that use parameters again. */
    private fun refreshExpressions() {
        var changed = false
        val cons = d.constraints.map { c ->
            val e = c.expression ?: return@map c
            var v = ValueParser.parse(e, variables) ?: return@map c
            if (c.kind == SketchConstraint.Kind.ANGLE) v *= PI / 180
            if (c.value != v) { changed = true; c.copy(value = v) } else c
        }
        if (!changed) return
        data.value = d.copy(constraints = cons)
        resolve()
    }

    fun deleteConstraint(index: Int) {
        if (index !in d.constraints.indices) return
        change { it.constraints.removeAt(index) }
        selection = emptySet()
    }

    // Modify tools

    fun curve(i: Int): SketchCurve? {
        val e = d.entities.getOrNull(i) ?: return null
        return when (e.kind) {
            SketchEntity.Kind.LINE -> { val a = point(e.a); val b = point(e.b); if (a != null && b != null) SketchCurve.Seg(a, b) else null }
            SketchEntity.Kind.CIRCLE -> { val c = point(e.center); val r = e.radius; if (c != null && r != null) SketchCurve.Circ(c, r) else null }
            SketchEntity.Kind.ARC -> {
                val c = point(e.center); val s = point(e.start); val t = point(e.end)
                if (c == null || s == null || t == null) null else {
                    val a0 = atan2(s.y - c.y, s.x - c.x)
                    var sweep = wrap(atan2(t.y - c.y, t.x - c.x) - a0)
                    if (sweep < 1e-9) sweep = TAU
                    SketchCurve.Arc(c, (s - c).length, a0, sweep)
                }
            }
            SketchEntity.Kind.SPLINE -> null
        }
    }

    private class Cut(val t: Double, val p: V2, val by: Int)

    /** Where curve i meets every other curve, ordered along i, leaving out meetings at its own two ends. */
    private fun cuts(i: Int): List<Cut> {
        val c = curve(i) ?: return emptyList()
        val out = mutableListOf<Cut>()
        for (j in d.entities.indices) {
            if (j == i) continue
            val o = curve(j) ?: continue
            for (p in c.rawIntersections(o)) {
                if (o.parameter(p) == null) continue
                val t = c.parameter(p) ?: continue
                if (c !is SketchCurve.Circ) { val edge = c.span * 1e-6 + 1e-9; if (t < edge || t > c.span - edge) continue }
                if (out.any { (it.p - p).length < 1e-7 }) continue
                out += Cut(t, p, j)
            }
        }
        return out.sortedBy { it.t }
    }

    fun modify(p: V2, tol: Double) {
        when (tool) {
            SketchTool.TRIM -> trim(p, tol)
            SketchTool.OFFSET -> offset(p, tol)
            SketchTool.FILLET -> fillet(p, tol)
            SketchTool.MIRROR -> mirror(p, tol)
            SketchTool.PROJECT -> project(p, tol)
            else -> {}
        }
    }

    /** Keeps a new point on the curve that cut it, so the trim follows edits. */
    private fun pin(m: MSketch, point: Int, by: Int) {
        if (by !in m.entities.indices) return
        m.constraints += if (m.entities[by].kind == SketchEntity.Kind.LINE) SketchConstraint(SketchConstraint.Kind.POINT_ON_LINE, p = point, line = by)
        else SketchConstraint(SketchConstraint.Kind.POINT_ON_CIRCLE, p = point, circle = by)
    }

    /** Dimensions that would fight a curve whose ends just moved. */
    private fun dropSizeDimensions(m: MSketch, e: Int) { m.constraints.removeAll { it.kind == SketchConstraint.Kind.LENGTH && it.line == e } }

    fun trim(p: V2, tol: Double) {
        val i = nearestEntity(p, tol)
        val c = i?.let { curve(it) }
        if (i == null || c == null) { flash("Tap the piece of a curve to cut away"); return }
        val cs = cuts(i)
        val tap = when (c) { is SketchCurve.Circ -> wrap(atan2(p.y - c.c.y, p.x - c.c.x)); else -> c.parameter(p, tol) ?: return }
        val e = d.entities[i]
        val line = e.kind == SketchEntity.Kind.LINE
        if (c !is SketchCurve.Circ) {
            val lo = cs.lastOrNull { it.t < tap }
            val hi = cs.firstOrNull { it.t > tap }
            change { m ->
                when {
                    lo == null && hi == null -> m.remove(setOf(i))
                    lo != null && hi == null -> {
                        val n = m.addPoint(lo.p)
                        m.entities[i] = if (line) m.entities[i].copy(b = n) else m.entities[i].copy(end = n)
                        dropSizeDimensions(m, i); pin(m, n, lo.by)
                    }
                    lo == null && hi != null -> {
                        val n = m.addPoint(hi.p)
                        m.entities[i] = if (line) m.entities[i].copy(a = n) else m.entities[i].copy(start = n)
                        dropSizeDimensions(m, i); pin(m, n, hi.by)
                    }
                    else -> {
                        val n1 = m.addPoint(lo!!.p); val n2 = m.addPoint(hi!!.p)
                        dropSizeDimensions(m, i)
                        val other = if (line) SketchEntity.line(n2, e.b ?: n2, e.construction) else SketchEntity.arc(e.center ?: 0, n2, e.end ?: n2, e.construction)
                        m.entities[i] = if (line) m.entities[i].copy(b = n1) else m.entities[i].copy(end = n1)
                        m.entities += other
                        val j = m.entities.size - 1
                        m.constraints += SketchConstraint(if (line) SketchConstraint.Kind.COLLINEAR else SketchConstraint.Kind.EQUAL, a = i, b = j)
                        pin(m, n1, lo.by); pin(m, n2, hi.by)
                    }
                }
            }
        } else {
            if (cs.size < 2) { change { it.remove(setOf(i)) }; return }
            // The cut away piece runs from the last cut behind the tap to the first one ahead of it.
            val ahead = cs.minBy { wrap(it.t - tap) }
            val behind = cs.maxBy { wrap(it.t - tap) }
            change { m ->
                val s = m.addPoint(ahead.p); val t = m.addPoint(behind.p)
                m.entities[i] = SketchEntity.arc(e.center ?: 0, s, t, e.construction)
                pin(m, s, ahead.by); pin(m, t, behind.by)
            }
        }
        selection = emptySet()
    }

    /** The connected run of lines and arcs through curve i, in order, with whether each runs start to end. */
    fun chain(i: Int): Pair<List<Pair<Int, Boolean>>, Boolean> {
        val ents = d.entities
        fun ends(k: Int): Pair<Int, Int>? {
            val e = ents[k]
            return when (e.kind) {
                SketchEntity.Kind.LINE -> if (e.a != null && e.b != null) e.a to e.b else null
                SketchEntity.Kind.ARC -> if (e.start != null && e.end != null) e.start to e.end else null
                SketchEntity.Kind.SPLINE -> { val f = e.fit; if (e.closed != true && f != null && f.size >= 2 && f.first() != f.last()) f.first() to f.last() else null }
                SketchEntity.Kind.CIRCLE -> null
            }
        }
        val start = ends(i) ?: return listOf(i to true) to true
        val users = HashMap<Int, MutableList<Int>>()
        for (k in ents.indices) if (ents[k].construction == ents[i].construction) ends(k)?.let { (a, b) -> users.getOrPut(a) { mutableListOf() } += k; users.getOrPut(b) { mutableListOf() } += k }
        fun next(after: Int, at: Int): Int? = users[at]?.takeIf { it.size == 2 }?.firstOrNull { it != after }
        val items = ArrayDeque(listOf(i to true))
        val seen = mutableSetOf(i)
        var cur = i; var at = start.second
        var closed = false
        while (true) {
            val n = next(cur, at) ?: break
            if (n == i) { closed = true; break }
            if (n in seen) break
            val (a, b) = ends(n) ?: break
            val fwd = a == at
            items.addLast(n to fwd); seen += n; cur = n; at = if (fwd) b else a
        }
        if (!closed) {
            cur = i; at = start.first
            while (true) {
                val n = next(cur, at) ?: break
                if (n in seen) break
                val (a, b) = ends(n) ?: break
                val fwd = b == at
                items.addFirst(n to fwd); seen += n; cur = n; at = if (fwd) a else b
            }
        }
        return items.toList() to closed
    }

    fun offset(p: V2, tol: Double) {
        if (offsetChain.isEmpty()) {
            val i = nearestEntity(p, tol) ?: run { flash("Tap a curve to offset its chain"); return }
            offsetChain = chain(i).first
            picked = offsetChain.map { SketchItem.Entity(it.first) }
            flash("Now tap the side to offset to")
            return
        }
        val items = offsetChain
        offsetChain = emptyList(); picked = emptyList()
        val first = items.firstOrNull() ?: return
        if (offsetDistance <= 1e-9 || first.first !in d.entities.indices) return
        val d0 = offsetDistance
        val fe = d.entities[first.first]
        if (fe.kind == SketchEntity.Kind.CIRCLE) {
            val c = point(fe.center) ?: return; val r = fe.radius ?: return
            val r2 = if ((p - c).length < r) r - d0 else r + d0
            if (r2 <= 1e-6) { flash("The offset is bigger than the circle"); return }
            change { m ->
                m.entities += SketchEntity.circle(fe.center ?: 0, r2, fe.construction)
                m.constraints += SketchConstraint(SketchConstraint.Kind.RADIUS, circle = m.entities.size - 1, value = r2)
            }
            return
        }
        val closed = chain(first.first).second && items.size > 1
        // Which side: left or right of the tapped curve's direction.
        val tapped = items.minBy { distanceTo(p, it.first) }
        val side = run {
            val e = d.entities[tapped.first]
            val a = point(e.a); val b = point(e.b)
            if (e.kind == SketchEntity.Kind.LINE && a != null && b != null) {
                val dir = if (tapped.second) b - a else a - b
                val t = dot(p - a, b - a) / max(dot(b - a, b - a), 1e-18)
                val foot = a + (b - a) * t.coerceIn(0.0, 1.0)
                if (dot(p - foot, leftNormal(dir)) >= 0) 1.0 else -1.0
            } else {
                val c = point(e.center); val s = point(e.start)
                if (c == null || s == null) 1.0 else { val inside = (p - c).length < (s - c).length; if (inside == tapped.second) 1.0 else -1.0 }
            }
        }
        val s = side * d0
        class Piece(val start: V2, val end: V2, val line: Boolean, val dir: V2)
        val pieces = mutableListOf<Piece>()
        for ((ent, fwd) in items) {
            val e = d.entities[ent]
            val a = point(e.a); val b = point(e.b)
            if (e.kind == SketchEntity.Kind.LINE && a != null && b != null) {
                val (u, v) = if (fwd) a to b else b to a
                val n = leftNormal(v - u) * s
                pieces += Piece(u + n, v + n, true, v - u)
            } else {
                val c = point(e.center); val sa = point(e.start); val sb = point(e.end)
                if (c == null || sa == null || sb == null) return
                val r = (sa - c).length
                val r2 = if (fwd) r - s else r + s
                if (r2 <= 1e-6) { flash("The offset is bigger than an arc's radius"); return }
                val (u, v) = if (fwd) sa to sb else sb to sa
                pieces += Piece(c + (u - c) * (r2 / r), c + (v - c) * (r2 / r), false, V2(0.0, 0.0))
            }
        }
        // Joints between neighbours: lines meet at their corner, arcs keep their own ends.
        fun joint(x: Piece, y: Piece): V2 = when {
            x.line && y.line -> lineIntersection(x.end, x.dir, y.start, y.dir) ?: (x.end + y.start) * 0.5
            !x.line && y.line -> x.end
            x.line && !y.line -> y.start
            else -> (x.end + y.start) * 0.5
        }
        val n = pieces.size
        val joints = (0 until n).map { k -> if (k == 0) (if (closed) joint(pieces[n - 1], pieces[0]) else pieces[0].start) else joint(pieces[k - 1], pieces[k]) }
        val lastEnd = pieces[n - 1].end
        change { m ->
            val ids = joints.map { m.addPoint(it) }.toMutableList()
            ids += if (closed) ids[0] else m.addPoint(lastEnd)
            var dimensioned = false
            for ((k, it) in items.withIndex()) {
                val e = m.entities[it.first]
                val u = ids[k]; val v = ids[k + 1]
                if (e.kind == SketchEntity.Kind.LINE) {
                    m.entities += SketchEntity.line(u, v, e.construction)
                    val j = m.entities.size - 1
                    m.constraints += SketchConstraint(SketchConstraint.Kind.PARALLEL, a = it.first, b = j)
                    m.constraints += SketchConstraint(SketchConstraint.Kind.POINT_LINE_DISTANCE, p = u, line = it.first, value = d0)
                    dimensioned = true
                } else {
                    val (a, b) = if (it.second) u to v else v to u
                    m.entities += SketchEntity.arc(e.center ?: 0, a, b, e.construction)
                    val j = m.entities.size - 1
                    if (!dimensioned && items.size == 1) m.constraints += SketchConstraint(SketchConstraint.Kind.RADIUS, circle = j, value = (m.points[a].v - m.points[e.center ?: 0].v).length)
                }
            }
        }
    }

    fun fillet(p: V2, tol: Double) {
        val corner = nearestPoint(p, tol * 1.5) ?: run { flash("Tap the corner where two lines meet"); return }
        val lines = d.entities.indices.filter { d.entities[it].kind == SketchEntity.Kind.LINE && (d.entities[it].a == corner || d.entities[it].b == corner) }
        if (lines.size != 2) { flash(if (lines.size > 2) "More than two lines meet there" else "Tap the corner where two lines meet"); return }
        val r = filletRadius
        val cp = point(corner)
        if (r <= 1e-9 || cp == null) return
        fun far(l: Int) = if (d.entities[l].a == corner) d.entities[l].b else d.entities[l].a
        val pa = point(far(lines[0])) ?: return; val pb = point(far(lines[1])) ?: return
        val la = (pa - cp).length; val lb = (pb - cp).length
        if (la <= 1e-9 || lb <= 1e-9) return
        val u1 = (pa - cp) * (1 / la); val u2 = (pb - cp) * (1 / lb)
        val half = acos(dot(u1, u2).coerceIn(-1.0, 1.0)) / 2
        if (half <= 1e-4 || half >= PI / 2 - 1e-4) { flash("Those lines are straight through, so there's no corner"); return }
        val t = r / tan(half)
        if (t >= la - 1e-6 || t >= lb - 1e-6) { flash("The radius is too big for those lines"); return }
        val t1 = cp + u1 * t; val t2 = cp + u2 * t
        val center = cp + normalize(u1 + u2) * (r / sin(half))
        val ccw = cross2(t1 - center, t2 - center) > 0
        change { m ->
            val n1 = m.addPoint(t1); val n2 = m.addPoint(t2); val nc = m.addPoint(center)
            for ((l, n) in listOf(lines[0] to n1, lines[1] to n2)) {
                m.entities[l] = if (m.entities[l].a == corner) m.entities[l].copy(a = n) else m.entities[l].copy(b = n)
                dropSizeDimensions(m, l)
            }
            m.entities += SketchEntity.arc(nc, if (ccw) n1 else n2, if (ccw) n2 else n1, m.entities[lines[0]].construction)
            val arc = m.entities.size - 1
            m.constraints += SketchConstraint(SketchConstraint.Kind.TANGENT, a = lines[0], b = arc)
            m.constraints += SketchConstraint(SketchConstraint.Kind.TANGENT, a = lines[1], b = arc)
            m.constraints += SketchConstraint(SketchConstraint.Kind.RADIUS, circle = arc, value = r)
            m.remove(emptySet(), setOf(corner))
        }
        selection = emptySet()
    }

    fun mirror(p: V2, tol: Double) {
        val chosen = selection.filterIsInstance<SketchItem.Entity>().map { it.i }
        val axis = nearestEntity(p, tol)
        val a = axis?.let { point(d.entities[it].a) }; val b = axis?.let { point(d.entities[it].b) }
        if (axis == null || d.entities[axis].kind != SketchEntity.Kind.LINE || a == null || b == null || (b - a).length <= 1e-9) {
            flash(if (chosen.isEmpty()) "Select curves first, then tap the line to mirror across" else "Tap a line to mirror across"); return
        }
        val source = chosen.filter { it != axis && it in d.entities.indices }
        if (source.isEmpty()) { flash("Select curves first, then tap the line to mirror across"); return }
        val u = normalize(b - a)
        change { m ->
            val map = HashMap<Int, Int>()
            fun image(i: Int?): Int? {
                if (i == null || i !in m.points.indices) return null
                map[i]?.let { return it }
                val q = m.points[i].v
                if (abs(cross2(q - a, u)) < 1e-7) { map[i] = i; return i }
                val v = q - a
                val n = m.addPoint(a + u * (2 * dot(v, u)) - v)
                map[i] = n
                m.constraints += SketchConstraint(SketchConstraint.Kind.SYMMETRIC, p = i, q = n, line = axis)
                return n
            }
            for (i in source) {
                val e = m.entities[i]
                when (e.kind) {
                    SketchEntity.Kind.LINE -> { val x = image(e.a); val y = image(e.b); if (x != null && y != null) m.entities += SketchEntity.line(x, y, e.construction) }
                    SketchEntity.Kind.CIRCLE -> { val c = image(e.center); val r = e.radius; if (c != null && r != null) { m.entities += SketchEntity.circle(c, r, e.construction); m.constraints += SketchConstraint(SketchConstraint.Kind.EQUAL, a = i, b = m.entities.size - 1) } }
                    // A reflection turns counter-clockwise into clockwise, so the ends swap.
                    SketchEntity.Kind.ARC -> { val c = image(e.center); val s = image(e.start); val t = image(e.end); if (c != null && s != null && t != null) m.entities += SketchEntity.arc(c, t, s, e.construction) }
                    SketchEntity.Kind.SPLINE -> {
                        val fit = (e.fit ?: emptyList()).mapNotNull { image(it) }
                        if (fit.size == e.fit?.size && fit.size >= 2) m.entities += SketchEntity.spline(fit, e.closed ?: false, e.construction)
                    }
                }
            }
        }
        selection = emptySet()
    }

    /** Turns a reference edge from the model into sketch geometry, fixed in place. */
    fun project(p: V2, tol: Double) {
        val k = reference.withIndex().filter { it.value.size >= 2 }.map { (k, poly) -> k to poly.zipWithNext { a, b -> segmentDistance(p, a, b) }.min() }
            .filter { it.second <= tol }.minByOrNull { it.second }?.first
        if (k == null) { flash(if (reference.isEmpty()) "There are no model edges behind this sketch" else "Tap a model edge to bring it in"); return }
        var pts = reference[k]
        val closed = pts.size > 3 && (pts[0] - pts.last()).length < 1e-6
        if (closed) pts = pts.dropLast(1)
        val scale = pts.maxOf { (it - pts[0]).length }
        val fitTol = max(scale * 1e-3, 1e-4)
        // A circle or arc when every point sits on one circle.
        var fit: Pair<V2, Double>? = null
        if (pts.size >= 4) circumcenter(pts[0], pts[pts.size / 3], pts[2 * pts.size / 3])?.let { c ->
            val r = (pts[0] - c).length
            if (r < scale * 1e3 && pts.all { abs((it - c).length - r) < fitTol }) fit = c to r
        }
        val cons = construction
        change { m ->
            fun fixed(q: V2): Int {
                m.points.indices.firstOrNull { (m.points[it].v - q).length < 1e-7 }?.let { return it }
                val i = m.addPoint(q)
                m.constraints += SketchConstraint(SketchConstraint.Kind.FIXED, p = i, x = q.x, y = q.y)
                return i
            }
            val f = fit
            if (f != null) {
                val (c, r) = f
                val ci = fixed(c)
                if (closed) {
                    m.entities += SketchEntity.circle(ci, r, cons)
                    m.constraints += SketchConstraint(SketchConstraint.Kind.RADIUS, circle = m.entities.size - 1, value = r)
                } else {
                    val ccw = cross2(pts[0] - c, pts[1] - c) > 0
                    val s = fixed(pts[0]); val t = fixed(pts.last())
                    m.entities += SketchEntity.arc(ci, if (ccw) s else t, if (ccw) t else s, cons)
                }
                return@change
            }
            // Otherwise straight pieces, dropping points that sit on a straight run.
            val keep = mutableListOf(pts[0])
            for (j in 1 until pts.size) {
                val q = pts[j]
                if (keep.size >= 2 && (j < pts.size - 1 || closed)) {
                    val a = keep[keep.size - 2]; val b = keep[keep.size - 1]
                    if (abs(cross2(normalize(b - a), q - b)) < fitTol && dot(b - a, q - b) > 0) { keep[keep.size - 1] = q; continue }
                }
                keep += q
            }
            val ids = keep.map { fixed(it) }
            for (j in 1 until ids.size) if (ids[j] != ids[j - 1]) m.entities += SketchEntity.line(ids[j - 1], ids[j], cons)
            if (closed && ids.first() != ids.last()) m.entities += SketchEntity.line(ids.last(), ids.first(), cons)
        }
    }

    // Sketch patterns

    /** The selected point, if one is picked beside the curves: the centre for a circular pattern. */
    val patternCenter: V2 get() = selection.filterIsInstance<SketchItem.Point>().firstNotNullOfOrNull { point(it.i) } ?: d.points.firstOrNull()?.v ?: V2(0.0, 0.0)

    /** [count] copies in all (the original is the first), [step] apart. */
    fun patternLinear(count: Int, step: V2) { if (count >= 2) copySelection(count) { k, p -> p + step * k.toDouble() } }

    /** [count] copies in all around [center], spread over [total] radians. */
    fun patternCircular(count: Int, center: V2, total: Double) {
        if (count < 2) return
        val full = abs(abs(total) - TAU) < 1e-9
        val step = if (full) total / count else total / (count - 1)
        copySelection(count) { k, p -> val a = step * k; val v = p - center; center + V2(v.x * cos(a) - v.y * sin(a), v.x * sin(a) + v.y * cos(a)) }
    }

    private fun copySelection(count: Int, place: (Int, V2) -> V2) {
        val source = selection.filterIsInstance<SketchItem.Entity>().map { it.i }.filter { it in d.entities.indices }.sorted()
        if (source.isEmpty()) { flash("Select curves first"); return }
        change { m ->
            for (k in 1 until count) {
                val map = HashMap<Int, Int>()
                fun copy(i: Int?): Int? {
                    if (i == null || i !in m.points.indices) return null
                    map[i]?.let { return it }
                    val n = m.addPoint(place(k, m.points[i].v)); map[i] = n; return n
                }
                for (i in source) {
                    val e = m.entities[i]
                    m.entities += e.copy(a = copy(e.a), b = copy(e.b), center = copy(e.center), start = copy(e.start), end = copy(e.end), fit = e.fit?.mapNotNull { copy(it) })
                    if (e.kind == SketchEntity.Kind.CIRCLE || e.kind == SketchEntity.Kind.ARC) m.constraints += SketchConstraint(SketchConstraint.Kind.EQUAL, a = i, b = m.entities.size - 1)
                }
            }
        }
    }
}
