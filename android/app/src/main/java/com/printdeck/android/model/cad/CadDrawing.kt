package com.printdeck.android.model.cad

import android.graphics.Canvas
import android.graphics.DashPathEffect
import android.graphics.Paint
import android.graphics.Path
import android.graphics.Typeface
import android.graphics.pdf.PdfDocument
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import java.io.File
import java.text.DateFormat
import java.util.Date
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin

// Drawing sheets: projected views of the part with dimensions, notes and a
// title block, exported as PDF or DXF. As the iPad's CadDrawing.swift.

/** One view's lines in projected model millimetres, before placing on the sheet. */
class ViewGeometry(
    val visible: List<List<V2>> = emptyList(),
    val hidden: List<List<V2>> = emptyList(),
    val min: V2 = V2(0.0, 0.0),
    val max: V2 = V2(0.0, 0.0),
    /** Line ends, for snapping dimensions. */
    val vertices: List<V2> = emptyList(),
    /** Circles and arcs found among the visible lines. */
    val circles: List<Pair<V2, Double>> = emptyList(),
) {
    val center get() = (min + max) * 0.5
    val size get() = max - min

    companion object {
        fun from(d: KernelDrawing): ViewGeometry {
            val count = d.visibleCount + d.hiddenCount
            if (count == 0) return ViewGeometry()
            val vis = mutableListOf<List<V2>>(); val hid = mutableListOf<List<V2>>(); val circles = mutableListOf<Pair<V2, Double>>()
            var lo = V2(Double.POSITIVE_INFINITY, Double.POSITIVE_INFINITY); var hi = V2(Double.NEGATIVE_INFINITY, Double.NEGATIVE_INFINITY)
            val ends = mutableListOf<V2>()
            for (k in 0 until count) {
                val line = d.polyline(k)
                if (line.size < 2) continue
                line.forEach { lo = V2(kotlin.math.min(lo.x, it.x), kotlin.math.min(lo.y, it.y)); hi = V2(kotlin.math.max(hi.x, it.x), kotlin.math.max(hi.y, it.y)) }
                if (k < d.visibleCount) {
                    vis += line; ends += line.first(); ends += line.last()
                    if (line.size >= 5) fitCircle(line)?.let { circles += it }
                } else hid += line
            }
            val verts = mutableListOf<V2>()
            for (p in ends) if (verts.none { (it - p).length < 1e-6 }) verts += p
            for (c in circles) if (verts.none { (it - c.first).length < 1e-6 }) verts += c.first
            return if (lo.x.isFinite()) ViewGeometry(vis, hid, lo, hi, verts, circles) else ViewGeometry(vis, hid, vertices = verts, circles = circles)
        }

        private fun fitCircle(pts: List<V2>): Pair<V2, Double>? {
            val a = pts[0]; val b = pts[pts.size / 2]; val c = pts.last()
            val mid = if ((a - c).length < 1e-6) pts[pts.size / 4] else c
            val o = circumcenter(a, b, mid) ?: return null
            val r = (a - o).length
            if (r <= 1e-6 || r >= 1e5) return null
            val tol = max(r * 2e-3, 1e-4)
            return if (pts.all { abs((it - o).length - r) < tol }) o to r else null
        }
    }
}

class DrawingEditor(val store: CadStore, val sheetId: String) {
    enum class Tool { SELECT, DIMENSION, NOTE }
    sealed class Item { data class View(val id: String) : Item(); data class Dimension(val id: String) : Item(); data class Note(val id: String) : Item() }

    /** Bumped when anything shown changes, so the screen redraws. */
    private val _rev = MutableStateFlow(0)
    val rev: StateFlow<Int> = _rev
    private fun touch() { _rev.value++ }

    var tool = Tool.SELECT; set(v) { field = v; pending = null; touch() }
    var dimensionKind = DimensionKind.AUTO; set(v) { field = v; touch() }
    var selection: Item? = null; set(v) { field = v; touch() }
    var pending: Pair<String, V2>? = null; private set(v) { field = v; touch() }
    var geometry: Map<String, ViewGeometry> = emptyMap(); private set
    var computing = false; private set(v) { field = v; touch() }
    var editingNote: String? = null; set(v) { field = v; touch() }
    private var computedFor = HashMap<String, String>()
    private var refreshAgain = false

    val sheet: DrawingSheet get() = store.doc.value.drawingList.firstOrNull { it.id == sheetId } ?: DrawingSheet()

    fun change(name: String, body: (DrawingSheet) -> DrawingSheet) {
        store.mutate(name, rebuild = false) { d ->
            val list = d.drawingList.toMutableList()
            val i = list.indexOfFirst { it.id == sheetId }
            if (i < 0) d else { list[i] = body(list[i]); d.copy(drawings = list) }
        }
        touch()
    }

    // Projection

    suspend fun refresh() {
        if (computing) { refreshAgain = true; return }
        do { refreshAgain = false; refreshOnce() } while (refreshAgain)
    }

    private suspend fun refreshOnce() {
        val scene = store.scene.value
        val visible = scene.bodies.filter { !it.hidden }.map { it.shape }
        val generation = scene.generation
        val views = sheet.views
        val todo = views.filter { computedFor[it.id] != "$generation-${it.kind}-${it.showHidden}" }
        if (todo.isEmpty()) return
        computing = true
        try {
            val diag = scene.bounds?.let { (it.second - it.first).length } ?: 100.0
            val deflection = (diag * 0.0008).coerceIn(0.005, 0.2)
            val results = runCatching {
                Kernel.run {
                    if (visible.isEmpty()) todo.map { it.id to ViewGeometry() }
                    else {
                        val shape = if (visible.size == 1) visible[0] else Kernel.compound(visible)
                        todo.map { v ->
                            val (dir, up) = v.kind.direction
                            v.id to (runCatching { ViewGeometry.from(Kernel.hlr(shape, dir, up, deflection, v.showHidden)) }.getOrDefault(ViewGeometry()))
                        }
                    }
                }
            }.getOrDefault(emptyList())
            val g = geometry.toMutableMap()
            for ((id, geo) in results) {
                g[id] = geo
                views.firstOrNull { it.id == id }?.let { computedFor[id] = "$generation-${it.kind}-${it.showHidden}" }
            }
            geometry = g
            reattachDimensions()
        } finally { computing = false }
    }

    /** Moves each dimension end onto the nearest vertex after the model changed. */
    private fun reattachDimensions() {
        val s = sheet
        val moved = s.dimensions.toMutableList()
        var any = false
        s.dimensions.forEachIndexed { i, d ->
            val g = geometry[d.view] ?: return@forEachIndexed
            if (d.kind == DimensionKind.DIAMETER || d.kind == DimensionKind.RADIUS) {
                val c = g.circles.minByOrNull { (it.first - d.a).length }
                if (c != null && (c.first - d.a).length < 0.5 && ((c.first - d.a).length > 1e-9 || abs((d.b - d.a).length - c.second) > 1e-9)) {
                    val dir = if ((d.b - d.a).length > 1e-9) (d.b - d.a).normalized() else V2(1.0, 0.0)
                    moved[i] = d.copy(a = c.first, b = c.first + dir * c.second); any = true
                }
                return@forEachIndexed
            }
            var x = d
            for (end in 0..1) {
                val p = if (end == 0) x.a else x.b
                val v = g.vertices.minByOrNull { (it - p).length }
                if (v != null && (v - p).length < 0.5 && (v - p).length > 1e-9) { x = if (end == 0) x.copy(a = v) else x.copy(b = v); any = true }
            }
            moved[i] = x
        }
        if (!any) return
        store.mutateQuietly { d ->
            val list = d.drawingList.toMutableList()
            val i = list.indexOfFirst { it.id == sheetId }
            if (i < 0) d else { list[i] = list[i].copy(dimensions = moved); d.copy(drawings = list) }
        }
    }

    // Placement

    fun sheetPoint(p: V2, v: DrawingView): V2 { val g = geometry[v.id] ?: ViewGeometry(); return V2(v.x, v.y) + (p - g.center) * sheet.scaleOf(v) }
    fun modelPoint(q: V2, v: DrawingView): V2 { val g = geometry[v.id] ?: ViewGeometry(); return g.center + (q - V2(v.x, v.y)) * (1 / sheet.scaleOf(v)) }
    fun viewFrame(v: DrawingView): Pair<V2, V2> {
        val g = geometry[v.id] ?: ViewGeometry()
        val half = g.size * (sheet.scaleOf(v) / 2) + V2(4.0, 4.0)
        val c = V2(v.x, v.y)
        return (c - half) to (c + half)
    }

    /** Front, top, right and isometric, laid out for the sheet's projection. */
    fun addStandardViews() {
        val s = sheet
        val w = V2(s.size.w, s.size.h)
        val b = store.scene.value.bounds?.let { it.second - it.first } ?: V3(50.0, 50.0, 50.0)
        val across = b.x + b.y + 60; val up = b.z + b.y + 60
        val scale = niceScale(min((w.x - 40) / across, (w.y - 70) / up))
        val fx = 20 + 15 + b.x * scale / 2
        val fy = 60 + 15 + (if (s.firstAngle) b.y * scale + 20 else 0.0) + b.z * scale / 2
        val topY = if (s.firstAngle) fy - (b.z + b.y) * scale / 2 - 20 else fy + (b.z + b.y) * scale / 2 + 20
        val sideX = if (s.firstAngle) fx else fx + (b.x + b.y) * scale / 2 + 20
        val frontX = if (s.firstAngle) fx + (b.x + b.y) * scale / 2 + 20 else fx
        change("Standard views") { sh ->
            sh.copy(scale = scale, dimensions = emptyList(), views = listOf(
                DrawingView(kind = DrawingViewKind.FRONT, x = frontX, y = fy),
                DrawingView(kind = DrawingViewKind.TOP, x = frontX, y = topY),
                DrawingView(kind = if (s.firstAngle) DrawingViewKind.LEFT else DrawingViewKind.RIGHT, x = sideX, y = fy),
                DrawingView(kind = DrawingViewKind.ISO, x = w.x - 20 - max(b.x, b.y) * scale * 0.6, y = w.y - 20 - max(b.z, b.y) * scale * 0.6, showHidden = false),
            ))
        }
    }

    fun addView(kind: DrawingViewKind) {
        val s = sheet
        change("Add view") { it.copy(views = it.views + DrawingView(kind = kind, x = s.size.w / 2, y = s.size.h / 2 + 20, showHidden = kind != DrawingViewKind.ISO)) }
    }

    /** Width and height dimensions for every orthographic view. */
    fun addOverallDimensions() {
        val s = sheet
        change("Overall dimensions") { sh ->
            var dims = sh.dimensions
            for (v in s.views) {
                if (v.kind == DrawingViewKind.ISO) continue
                val g = geometry[v.id] ?: continue
                if (g.size.x <= 1e-6) continue
                dims = dims.filterNot { it.view == v.id && it.text == null && (it.kind == DimensionKind.HORIZONTAL || it.kind == DimensionKind.VERTICAL) && isOverall(it, g) }
                dims = dims + DrawingDimension(view = v.id, kind = DimensionKind.HORIZONTAL, a = V2(g.min.x, g.min.y), b = V2(g.max.x, g.min.y), offset = -10.0) +
                    DrawingDimension(view = v.id, kind = DimensionKind.VERTICAL, a = V2(g.max.x, g.min.y), b = V2(g.max.x, g.max.y), offset = 10.0)
            }
            sh.copy(dimensions = dims)
        }
    }

    private fun isOverall(d: DrawingDimension, g: ViewGeometry): Boolean {
        val span = abs(if (d.kind == DimensionKind.HORIZONTAL) d.b.x - d.a.x else d.b.y - d.a.y)
        val full = if (d.kind == DimensionKind.HORIZONTAL) g.size.x else g.size.y
        return abs(span - full) < 1e-6
    }

    // Taps

    fun tap(q: V2, tol: Double) {
        val s = sheet
        when (tool) {
            Tool.SELECT -> selection = hit(q, tol)
            Tool.NOTE -> {
                val n = DrawingNote(x = q.x, y = q.y, text = "Note")
                change("Add note") { it.copy(notes = it.notes + n) }
                selection = Item.Note(n.id); editingNote = n.id; tool = Tool.SELECT
            }
            Tool.DIMENSION -> {
                val v = s.views.lastOrNull { val (lo, hi) = viewFrame(it); q.x in lo.x..hi.x && q.y in lo.y..hi.y }
                val g = v?.let { geometry[it.id] }
                if (v == null || g == null) { pending = null; return }
                val p = modelPoint(q, v)
                val snapTol = tol / s.scaleOf(v)
                val vertex = g.vertices.minByOrNull { (it - p).length }
                val nearVertex = vertex?.takeIf { (it - p).length <= snapTol }
                if (pending == null && (nearVertex == null || dimensionKind == DimensionKind.DIAMETER || dimensionKind == DimensionKind.RADIUS)) {
                    val c = g.circles.minByOrNull { abs((p - it.first).length - it.second) }
                    if (c != null && abs((p - c.first).length - c.second) <= snapTol) {
                        val dir = if ((p - c.first).length > 1e-9) (p - c.first).normalized() else V2(1.0, 0.0)
                        val d = DrawingDimension(view = v.id, kind = if (dimensionKind == DimensionKind.RADIUS) DimensionKind.RADIUS else DimensionKind.DIAMETER, a = c.first, b = c.first + dir * c.second, offset = 0.0)
                        change("Add dimension") { it.copy(dimensions = it.dimensions + d) }
                        selection = Item.Dimension(d.id)
                        return
                    }
                }
                val point = nearVertex ?: return
                val first = pending
                if (first != null && first.first == v.id) {
                    if ((point - first.second).length <= 1e-6) return
                    var kind = dimensionKind
                    if (kind == DimensionKind.AUTO || kind == DimensionKind.DIAMETER || kind == DimensionKind.RADIUS) {
                        val dx = abs(point.x - first.second.x); val dy = abs(point.y - first.second.y)
                        kind = if (dy < 1e-6) DimensionKind.HORIZONTAL else if (dx < 1e-6) DimensionKind.VERTICAL else DimensionKind.ALIGNED
                    }
                    val dim = DrawingDimension(view = v.id, kind = kind, a = first.second, b = point, offset = 10.0)
                    change("Add dimension") { it.copy(dimensions = it.dimensions + dim) }
                    selection = Item.Dimension(dim.id)
                    pending = null
                } else pending = v.id to point
            }
        }
    }

    fun hit(q: V2, tol: Double): Item? {
        val s = sheet
        for (d in s.dimensions.reversed()) {
            val v = s.views.firstOrNull { it.id == d.view } ?: continue
            if ((DrawingRenderer.layout(d, v, this).textAt - q).length < max(tol, 5.0)) return Item.Dimension(d.id)
        }
        for (n in s.notes.reversed()) if (abs(n.x - q.x) < 30 && abs(n.y - q.y) < max(tol, 4.0)) return Item.Note(n.id)
        for (v in s.views.reversed()) { val (lo, hi) = viewFrame(v); if (q.x in lo.x..hi.x && q.y in lo.y..hi.y) return Item.View(v.id) }
        return null
    }

    fun deleteSelection() {
        val item = selection ?: return
        change("Delete") { s ->
            when (item) {
                is Item.View -> s.copy(views = s.views.filterNot { it.id == item.id }, dimensions = s.dimensions.filterNot { it.view == item.id })
                is Item.Dimension -> s.copy(dimensions = s.dimensions.filterNot { it.id == item.id })
                is Item.Note -> s.copy(notes = s.notes.filterNot { it.id == item.id })
            }
        }
        selection = null
    }

    // Export

    private fun fileName(s: DrawingSheet): String {
        val base = s.title.ifEmpty { s.name }
        return base.replace(Regex("[/\\\\:?%*|\"<>]"), "-").ifEmpty { "Drawing" }
    }

    fun exportPdf(dir: File): File {
        val s = sheet
        val k = 72 / 25.4
        val doc = PdfDocument()
        val page = doc.startPage(PdfDocument.PageInfo.Builder((s.size.w * k).toInt(), (s.size.h * k).toInt(), 1).create())
        DrawingRenderer.draw(page.canvas, s, this, k, forPrint = true)
        doc.finishPage(page)
        dir.mkdirs()
        val f = File(dir, "${fileName(s)}.pdf")
        f.outputStream().use { doc.writeTo(it) }
        doc.close()
        return f
    }

    /** An AutoCAD R12 DXF, in millimetres, with visible, hidden and annotation layers. */
    fun exportDxf(dir: File): File {
        val s = sheet
        val out = StringBuilder("0\nSECTION\n2\nHEADER\n9\n\$INSUNITS\n70\n4\n0\nENDSEC\n")
        out.append("0\nSECTION\n2\nTABLES\n0\nTABLE\n2\nLTYPE\n70\n2\n")
        out.append("0\nLTYPE\n2\nCONTINUOUS\n70\n0\n3\nSolid line\n72\n65\n73\n0\n40\n0.0\n")
        out.append("0\nLTYPE\n2\nDASHED\n70\n0\n3\n__ __ __\n72\n65\n73\n2\n40\n4.5\n49\n3.0\n49\n-1.5\n")
        out.append("0\nENDTAB\n0\nTABLE\n2\nLAYER\n70\n3\n")
        for ((name, color, lt) in listOf(Triple("VISIBLE", 7, "CONTINUOUS"), Triple("HIDDEN", 8, "DASHED"), Triple("ANNOTATION", 3, "CONTINUOUS")))
            out.append("0\nLAYER\n2\n$name\n70\n0\n62\n$color\n6\n$lt\n")
        out.append("0\nENDTAB\n0\nENDSEC\n0\nSECTION\n2\nENTITIES\n")
        fun line(a: V2, b: V2, layer: String) = out.append("0\nLINE\n8\n$layer\n10\n${a.x}\n20\n${a.y}\n30\n0\n11\n${b.x}\n21\n${b.y}\n31\n0\n")
        fun text(t: String, p: V2, h: Double) = out.append("0\nTEXT\n8\nANNOTATION\n10\n${p.x}\n20\n${p.y}\n30\n0\n40\n$h\n1\n${t.replace("\n", " ")}\n")
        for (v in s.views) {
            val g = geometry[v.id] ?: continue
            for ((lines, layer) in listOf(g.visible to "VISIBLE", g.hidden to "HIDDEN"))
                for (l in lines) for (i in 1 until l.size) line(sheetPoint(l[i - 1], v), sheetPoint(l[i], v), layer)
        }
        for (d in s.dimensions) {
            val v = s.views.firstOrNull { it.id == d.view } ?: continue
            val L = DrawingRenderer.layout(d, v, this)
            L.lines.forEach { line(it.first, it.second, "ANNOTATION") }
            text(L.text, L.textAt - V2(L.text.length * 1.2, 1.75), 3.5)
        }
        for (n in s.notes) text(n.text, V2(n.x, n.y), 3.5)
        out.append("0\nENDSEC\n0\nEOF\n")
        dir.mkdirs()
        return File(dir, "${fileName(s)}.dxf").also { it.writeText(out.toString(), Charsets.US_ASCII) }
    }

    companion object {
        val SCALES = listOf(50.0, 20.0, 10.0, 5.0, 4.0, 2.0, 1.0, 0.5, 0.25, 0.2, 0.1, 0.05, 0.02, 0.01)
        /** The largest standard drawing scale at or below s. */
        fun niceScale(s: Double) = SCALES.firstOrNull { it <= s } ?: 0.01
        fun scaleText(s: Double) = if (s >= 1) "${CadFormat.number(s)}:1" else "1:${CadFormat.number(1 / s)}"
    }
}

private fun V2.normalized(): V2 { val l = length; return if (l < 1e-12) this else V2(x / l, y / l) }
private fun dot2(a: V2, b: V2) = a.x * b.x + a.y * b.y

object DrawingRenderer {
    class DimensionLayout(val lines: List<Pair<V2, V2>>, val arrows: List<Pair<V2, V2>>, val text: String, val textAt: V2, val textAngle: Double)

    fun value(d: DrawingDimension) = when (d.kind) {
        DimensionKind.HORIZONTAL -> abs(d.b.x - d.a.x)
        DimensionKind.VERTICAL -> abs(d.b.y - d.a.y)
        DimensionKind.ALIGNED, DimensionKind.AUTO -> (d.b - d.a).length
        DimensionKind.DIAMETER -> 2 * (d.b - d.a).length
        DimensionKind.RADIUS -> (d.b - d.a).length
    }

    fun layout(d: DrawingDimension, v: DrawingView, editor: DrawingEditor): DimensionLayout {
        val a = editor.sheetPoint(d.a, v); val b = editor.sheetPoint(d.b, v)
        val measured = value(d)
        val number = CadFormat.number(measured, if (measured >= 100) 1 else 2)
        if (d.kind == DimensionKind.DIAMETER || d.kind == DimensionKind.RADIUS) {
            val text = d.text ?: if (d.kind == DimensionKind.DIAMETER) "⌀$number" else "R$number"
            val dir = if ((b - a).length > 1e-9) (b - a).normalized() else V2(1.0, 0.0)
            val r = (b - a).length
            val outside = b + dir * max(d.offset, 6.0)
            return if (d.kind == DimensionKind.DIAMETER) {
                val far = a - dir * r
                DimensionLayout(listOf(far to outside), listOf(b to dir, far to (dir * -1.0)), text, outside + dir * 6.0 + V2(0.0, 2.5), 0.0)
            } else DimensionLayout(listOf(a to outside), listOf(b to dir), text, outside + dir * 6.0 + V2(0.0, 2.5), 0.0)
        }
        val text = d.text ?: number
        val dir = when (d.kind) { DimensionKind.HORIZONTAL -> V2(1.0, 0.0); DimensionKind.VERTICAL -> V2(0.0, 1.0); else -> if ((b - a).length > 1e-9) (b - a).normalized() else V2(1.0, 0.0) }
        val n = V2(-dir.y, dir.x)
        val along = if (d.offset >= 0) max(dot2(a, n), dot2(b, n)) else min(dot2(a, n), dot2(b, n))
        val level = along + d.offset
        val pa = a + n * (level - dot2(a, n)); val pb = b + n * (level - dot2(b, n))
        val gap = 1.5; val over = 2.0
        val sideA = if (level >= dot2(a, n)) 1.0 else -1.0; val sideB = if (level >= dot2(b, n)) 1.0 else -1.0
        val lines = mutableListOf<Pair<V2, V2>>()
        if (abs(level - dot2(a, n)) > gap) lines += (a + n * (gap * sideA)) to (pa + n * (over * sideA))
        if (abs(level - dot2(b, n)) > gap) lines += (b + n * (gap * sideB)) to (pb + n * (over * sideB))
        lines += pa to pb
        val u = if ((pb - pa).length > 1e-9) (pb - pa).normalized() else dir
        var angle = atan2(u.y, u.x)
        if (angle > PI / 2 + 1e-6) angle -= PI else if (angle < -PI / 2 + 1e-6) angle += PI
        val mid = (pa + pb) * 0.5
        return DimensionLayout(lines, listOf(pa to (u * -1.0), pb to u), text, mid + V2(-sin(angle), cos(angle)) * 2.6, angle)
    }

    private const val INK = 0xFF000000.toInt()
    private const val GREY = 0xFF555555.toInt()
    private const val ACCENT = 0xFF1E6FD9.toInt()

    /** Draws a sheet onto an Android canvas, k pixels per sheet millimetre, with (0, 0) at the sheet's top left. */
    fun draw(c: Canvas, s: DrawingSheet, editor: DrawingEditor, k: Double, forPrint: Boolean, highlight: DrawingEditor.Item? = null, pending: V2? = null) {
        val h = s.size.h
        fun x(p: Double) = (p * k).toFloat()
        fun y(p: Double) = ((h - p) * k).toFloat()
        val stroke = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.STROKE; strokeCap = Paint.Cap.ROUND; strokeJoin = Paint.Join.ROUND }
        val fill = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.FILL }
        fun width(mm: Double) { stroke.strokeWidth = max(0.6f, (mm * k).toFloat()) }
        fun dash(vararg mm: Double) { stroke.pathEffect = if (mm.isEmpty()) null else DashPathEffect(mm.map { (it * k).toFloat() }.toFloatArray(), 0f) }
        fun seg(a: V2, b: V2) = c.drawLine(x(a.x), y(a.y), x(b.x), y(b.y), stroke)
        fun rect(x0: Double, y0: Double, w: Double, hh: Double) = c.drawRect(x(x0), y(y0 + hh), x(x0 + w), y(y0), stroke)
        fun text(t: String, p: V2, size: Double, color: Int, align: Paint.Align, angle: Double = 0.0) {
            if (t.isEmpty()) return
            val tp = Paint(Paint.ANTI_ALIAS_FLAG).apply { textSize = (size * k).toFloat(); this.color = color; textAlign = align; typeface = Typeface.SANS_SERIF }
            c.save()
            c.translate(x(p.x), y(p.y))
            c.rotate((-angle * 180 / PI).toFloat())
            c.drawText(t, 0f, (size * 0.35 * k).toFloat(), tp)
            c.restore()
        }
        fill.color = 0xFFFFFFFF.toInt()
        c.drawRect(0f, 0f, x(s.size.w), (h * k).toFloat(), fill)
        stroke.color = INK; width(0.5); dash()
        rect(10.0, 10.0, s.size.w - 20, h - 20)
        titleBlock(s, editor, ::width, { stroke.color = it }, ::seg, ::rect, ::text)

        for (v in s.views) {
            val g = editor.geometry[v.id] ?: continue
            val selected = highlight == DrawingEditor.Item.View(v.id)
            stroke.color = if (selected) ACCENT else INK
            fun lines(ls: List<List<V2>>) = ls.forEach { l ->
                val path = Path(); val f = editor.sheetPoint(l[0], v); path.moveTo(x(f.x), y(f.y))
                l.drop(1).forEach { p -> val q = editor.sheetPoint(p, v); path.lineTo(x(q.x), y(q.y)) }
                c.drawPath(path, stroke)
            }
            width(0.35); dash(); lines(g.visible)
            if (v.showHidden && g.hidden.isNotEmpty()) { width(0.18); dash(2.0, 1.2); lines(g.hidden); dash() }
            if (v.kind != DrawingViewKind.ISO) {
                width(0.13); dash(3.0, 1.0, 0.6, 1.0)
                for ((center, radius) in g.circles) {
                    val o = editor.sheetPoint(center, v); val r = radius * s.scaleOf(v) + 2
                    seg(V2(o.x - r, o.y), V2(o.x + r, o.y)); seg(V2(o.x, o.y - r), V2(o.x, o.y + r))
                }
                dash()
            }
            val (lo, hi) = editor.viewFrame(v)
            var label = v.kind.title.uppercase()
            v.scale?.let { vs -> if (abs(vs - s.scale) > 1e-9) label += "  SCALE ${DrawingEditor.scaleText(vs)}" }
            text(label, V2((lo.x + hi.x) / 2, lo.y - 3), 2.5, if (selected) ACCENT else INK, Paint.Align.CENTER)
            if (!forPrint && selected) { stroke.color = ACCENT; width(0.25); dash(1.5, 1.5); rect(lo.x, lo.y, hi.x - lo.x, hi.y - lo.y); dash() }
        }

        for (d in s.dimensions) {
            val v = s.views.firstOrNull { it.id == d.view } ?: continue
            val color = if (highlight == DrawingEditor.Item.Dimension(d.id)) ACCENT else INK
            val L = layout(d, v, editor)
            stroke.color = color; fill.color = color; width(0.18); dash()
            L.lines.forEach { seg(it.first, it.second) }
            for ((t, u) in L.arrows) {
                val n = V2(-u.y, u.x); val back = t - u * 2.5
                val p = Path(); p.moveTo(x(t.x), y(t.y)); p.lineTo(x(back.x + n.x * 0.6), y(back.y + n.y * 0.6)); p.lineTo(x(back.x - n.x * 0.6), y(back.y - n.y * 0.6)); p.close()
                c.drawPath(p, fill)
            }
            text(L.text, L.textAt, 3.5, color, Paint.Align.CENTER, L.textAngle)
        }
        for (n in s.notes) text(n.text, V2(n.x, n.y), 3.5, if (highlight == DrawingEditor.Item.Note(n.id)) ACCENT else INK, Paint.Align.LEFT)
        if (!forPrint && pending != null) { fill.color = ACCENT; c.drawCircle(x(pending.x), y(pending.y), (k).toFloat(), fill) }
    }

    private fun titleBlock(
        s: DrawingSheet, editor: DrawingEditor, width: (Double) -> Unit, color: (Int) -> Unit, seg: (V2, V2) -> Unit,
        rect: (Double, Double, Double, Double) -> Unit, text: (String, V2, Double, Int, Paint.Align, Double) -> Unit,
    ) {
        val w = 180.0; val rowH = 8.0
        val x0 = s.size.w - 10 - w; val y0 = 10.0
        val rows = listOf(
            listOf("TITLE", s.title.ifEmpty { editor.store.doc.value.name }, "REV", s.revision),
            listOf("PART NO.", s.partNumber, "SCALE", DrawingEditor.scaleText(s.scale)),
            listOf("MATERIAL", s.material, "SHEET", s.size.title),
            listOf("DRAWN", s.drawnBy, "DATE", DateFormat.getDateInstance(DateFormat.SHORT).format(Date(s.date))),
        )
        color(INK); width(0.35); rect(x0, y0, w, rowH * rows.size)
        width(0.18)
        rows.forEachIndexed { i, r ->
            val y = y0 + rowH * (rows.size - 1 - i)
            if (i > 0) seg(V2(x0, y + rowH), V2(x0 + w, y + rowH))
            text(r[0], V2(x0 + 1.5, y + rowH - 2.2), 1.8, GREY, Paint.Align.LEFT, 0.0)
            text(r[1], V2(x0 + 1.5, y + 2.6), if (i == 0) 3.5 else 2.8, INK, Paint.Align.LEFT, 0.0)
            text(r[2], V2(x0 + w - 44 + 1.5, y + rowH - 2.2), 1.8, GREY, Paint.Align.LEFT, 0.0)
            text(r[3], V2(x0 + w - 44 + 1.5, y + 2.6), 2.8, INK, Paint.Align.LEFT, 0.0)
        }
        seg(V2(x0 + w - 44, y0), V2(x0 + w - 44, y0 + rowH * rows.size))
        // Projection symbol.
        val px = x0 - 24; val py = y0 + 6
        text(if (s.firstAngle) "FIRST ANGLE" else "THIRD ANGLE", V2(px + 10, py - 3.5), 1.8, GREY, Paint.Align.CENTER, 0.0)
        val coneX = if (s.firstAngle) px + 14 else px
        val circX = if (s.firstAngle) px + 2 else px + 16
        width(0.25)
        seg(V2(coneX, py + 2), V2(coneX + 8, py)); seg(V2(coneX + 8, py), V2(coneX + 8, py + 10)); seg(V2(coneX + 8, py + 10), V2(coneX, py + 8)); seg(V2(coneX, py + 8), V2(coneX, py + 2))
        fun circle(cx: Double, cy: Double, r: Double) { val n = 24; for (i in 0 until n) { val a0 = 2 * PI * i / n; val a1 = 2 * PI * (i + 1) / n; seg(V2(cx + r * cos(a0), cy + r * sin(a0)), V2(cx + r * cos(a1), cy + r * sin(a1))) } }
        circle(circX + 4.5, py + 5, 4.5); circle(circX + 4.5, py + 5, 2.0)
    }
}
