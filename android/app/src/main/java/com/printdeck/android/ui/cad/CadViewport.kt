package com.printdeck.android.ui.cad

import android.content.Context
import android.opengl.GLES30
import android.opengl.GLSurfaceView
import android.opengl.Matrix
import android.view.GestureDetector
import android.view.MotionEvent
import android.view.ScaleGestureDetector
import com.printdeck.android.model.cad.CadPick
import com.printdeck.android.model.cad.CadScene
import com.printdeck.android.model.cad.PickFilter
import com.printdeck.android.model.cad.V2
import com.printdeck.android.model.cad.V3
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.FloatBuffer
import java.nio.IntBuffer
import javax.microedition.khronos.egl.EGLConfig
import javax.microedition.khronos.opengles.GL10
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin
import kotlin.math.sqrt

/** The angles the CAD view's View menu offers, as the iPad's ViewerAngle. */
enum class CadAngle(val title: String, val yaw: Float, val pitch: Float) {
    STANDARD("Standard", -35f, 28f), FRONT("Front", 0f, 0f), BACK("Back", 180f, 0f), RIGHT("Right", 90f, 0f),
    LEFT("Left", -90f, 0f), TOP("Top", 0f, 89.9f), BOTTOM("Bottom", 0f, -89.9f),
}

/** A section cut: what lies on the plane's normal side is hidden. */
data class SectionPlane(val point: V3, val normal: V3)

/**
 * The CAD 3D view, drawn with OpenGL ES 3 where the iPad uses SceneKit:
 * bodies lit from above with their edges, sketches with their regions,
 * construction planes and the ground grid. Taps pick faces, edges, bodies,
 * regions, sketch lines and planes by casting a ray into the scene on the
 * phone's processor. Drag to turn, pinch to zoom, two fingers to move.
 */
class CadGlView(context: Context, val onPick: (CadPick?, V3?) -> Unit) : GLSurfaceView(context) {
    val r = CadRenderer()
    var filter: Int = PickFilter.ALL

    init {
        setEGLContextClientVersion(3)
        setEGLConfigChooser(8, 8, 8, 8, 24, 0)
        setRenderer(r)
        renderMode = RENDERMODE_WHEN_DIRTY
    }

    private val scale = ScaleGestureDetector(context, object : ScaleGestureDetector.SimpleOnScaleGestureListener() {
        override fun onScale(d: ScaleGestureDetector): Boolean { r.distance = (r.distance / d.scaleFactor).coerceIn(2f, 20000f); requestRender(); return true }
    })
    private val taps = GestureDetector(context, object : GestureDetector.SimpleOnGestureListener() {
        override fun onSingleTapUp(e: MotionEvent): Boolean { pick(e.x, e.y); return true }
        override fun onDoubleTap(e: MotionEvent): Boolean { r.fit(); requestRender(); return true }
    })
    private var lastX = 0f; private var lastY = 0f; private var lastCount = 0

    override fun onTouchEvent(e: MotionEvent): Boolean {
        scale.onTouchEvent(e)
        taps.onTouchEvent(e)
        val x = (0 until e.pointerCount).map { e.getX(it) }.average().toFloat()
        val y = (0 until e.pointerCount).map { e.getY(it) }.average().toFloat()
        if (e.actionMasked == MotionEvent.ACTION_DOWN || e.pointerCount != lastCount) { lastX = x; lastY = y; lastCount = e.pointerCount }
        if (e.actionMasked == MotionEvent.ACTION_MOVE) {
            val dx = x - lastX; val dy = y - lastY
            if (e.pointerCount == 1) { r.yaw -= dx * 0.4f; r.pitch = (r.pitch + dy * 0.4f).coerceIn(-89.9f, 89.9f) }
            else r.pan(dx, dy, width, height)
            lastX = x; lastY = y
            requestRender()
        }
        parent?.requestDisallowInterceptTouchEvent(true)
        return true
    }

    /** Casts a ray from the tap and picks what the filter allows. */
    private fun pick(sx: Float, sy: Float) {
        val scene = r.scene
        val (origin, dir) = r.ray(sx, sy, width, height)
        val tol = 14 * resources.displayMetrics.density
        fun screen(p: V3) = r.project(p, width, height)
        fun nearPolyline(pts: List<V3>): Float {
            var best = Float.MAX_VALUE
            for (i in 1 until pts.size) {
                val a = screen(pts[i - 1]) ?: continue; val b = screen(pts[i]) ?: continue
                best = min(best, segDist(sx, sy, a, b))
            }
            return best
        }
        // The nearest surface the ray hits, for faces and for hiding edges behind them.
        var faceHit: Triple<Int, Int, Double>? = null
        for (b in scene.bodies) {
            if (b.hidden) continue
            val m = b.mesh
            for (t in 0 until m.triangleCount) {
                val t0 = hit(origin, dir, m.positions, m.indices[t * 3], m.indices[t * 3 + 1], m.indices[t * 3 + 2]) ?: continue
                if (!inSection(origin + dir * t0)) continue
                if (faceHit == null || t0 < faceHit.third) faceHit = Triple(b.id, m.triangleFace[t], t0)
            }
        }
        val hitPoint = faceHit?.let { origin + dir * it.third }
        val f = filter
        if (f and PickFilter.EDGES != 0) {
            var best: Pair<CadPick, Float>? = null
            for (b in scene.bodies) {
                if (b.hidden) continue
                val m = b.mesh
                for (e in 0 until m.edgeCount) {
                    if (b.edges.getOrNull(e)?.seam == true) continue
                    val pts = (m.edgeStarts[e] until m.edgeStarts[e + 1]).map { k -> V3(m.edgePoints[k * 3].toDouble(), m.edgePoints[k * 3 + 1].toDouble(), m.edgePoints[k * 3 + 2].toDouble()) }
                    val d = nearPolyline(pts)
                    if (d < tol && (best == null || d < best.second)) best = CadPick.Edge(b.id, e + 1) to d
                }
            }
            best?.let { onPick(it.first, hitPoint); return }
        }
        if (f and PickFilter.SKETCH_LINES != 0) {
            var best: Pair<CadPick, Float>? = null
            for (s in scene.sketches) for (c in s.curves) {
                val d = nearPolyline(c.points)
                if (d < tol && (best == null || d < best.second)) best = CadPick.SketchLine(s.id, c.entity) to d
            }
            best?.let { onPick(it.first, null); return }
        }
        if (f and PickFilter.REGIONS != 0) {
            var best: Triple<String, V2, Double>? = null
            for (s in scene.sketches) {
                val denom = dir dot s.frame.normal
                if (abs(denom) < 1e-9) continue
                val t = ((s.frame.origin - origin) dot s.frame.normal) / denom
                if (t <= 0) continue
                val local = s.frame.local(origin + dir * t)
                if (s.regions.any { it.region.contains(local) } && (best == null || t < best.third)) best = Triple(s.id, local, t)
            }
            best?.let { onPick(CadPick.Region(it.first, it.second), null); return }
        }
        val face = faceHit
        if (face != null) {
            val info = scene.bodies.getOrNull(face.first)?.faces?.getOrNull(face.second - 1)
            when {
                f and PickFilter.FACES != 0 -> { onPick(CadPick.Face(face.first, face.second), hitPoint); return }
                f and PickFilter.PLANAR_FACES != 0 && info?.planar == true -> { onPick(CadPick.Face(face.first, face.second), hitPoint); return }
                f and PickFilter.BODIES != 0 -> { onPick(CadPick.Body(face.first), hitPoint); return }
            }
        }
        if (f and PickFilter.DATUMS != 0) {
            val half = r.datumSize / 2
            for (d in scene.datums) {
                val denom = dir dot d.frame.normal
                if (abs(denom) < 1e-9) continue
                val t = ((d.frame.origin - origin) dot d.frame.normal) / denom
                if (t <= 0) continue
                val l = d.frame.local(origin + dir * t)
                if (abs(l.x) <= half && abs(l.y) <= half) { onPick(CadPick.Datum(d.id), null); return }
            }
        }
        onPick(null, null)
    }

    private fun inSection(p: V3): Boolean = r.section?.let { ((p - it.point) dot it.normal) <= 0 } ?: true

    private fun segDist(x: Float, y: Float, a: FloatArray, b: FloatArray): Float {
        val dx = b[0] - a[0]; val dy = b[1] - a[1]
        val l2 = dx * dx + dy * dy
        val t = if (l2 < 1e-6f) 0f else (((x - a[0]) * dx + (y - a[1]) * dy) / l2).coerceIn(0f, 1f)
        val px = a[0] + dx * t - x; val py = a[1] + dy * t - y
        return sqrt(px * px + py * py)
    }

    /** Möller–Trumbore: the ray's distance to a triangle, or null. */
    private fun hit(o: V3, d: V3, pos: FloatArray, i0: Int, i1: Int, i2: Int): Double? {
        val a = V3(pos[i0 * 3].toDouble(), pos[i0 * 3 + 1].toDouble(), pos[i0 * 3 + 2].toDouble())
        val b = V3(pos[i1 * 3].toDouble(), pos[i1 * 3 + 1].toDouble(), pos[i1 * 3 + 2].toDouble())
        val c = V3(pos[i2 * 3].toDouble(), pos[i2 * 3 + 1].toDouble(), pos[i2 * 3 + 2].toDouble())
        val e1 = b - a; val e2 = c - a
        val p = d cross e2
        val det = e1 dot p
        if (abs(det) < 1e-12) return null
        val inv = 1 / det
        val s = o - a
        val u = (s dot p) * inv
        if (u < 0 || u > 1) return null
        val q = s cross e1
        val v = (d dot q) * inv
        if (v < 0 || u + v > 1) return null
        val t = (e2 dot q) * inv
        return if (t > 1e-6) t else null
    }
}

class CadRenderer : GLSurfaceView.Renderer {
    @Volatile var yaw = CadAngle.STANDARD.yaw
    @Volatile var pitch = CadAngle.STANDARD.pitch
    @Volatile var distance = 300f
    @Volatile private var target = floatArrayOf(0f, 0f, 0f)
    private var fitDistance = 300f
    @Volatile var scene = CadScene(); private set
    @Volatile var selection: List<CadPick> = emptyList()
    @Volatile var showEdges = true
    @Volatile var showGrid = true
    @Volatile var section: SectionPlane? = null
    @Volatile var background = floatArrayOf(0.063f, 0.071f, 0.078f, 1f)
    @Volatile var accent = floatArrayOf(0.35f, 0.66f, 1f, 1f)
    // Settings › Appearance › CAD colours and Settings › CAD › Edge and sketch line widths.
    private var sketchColor = floatArrayOf(0.04f, 0.52f, 1f, 1f)
    private var edgeColor = floatArrayOf(0.12f, 0.12f, 0.12f, 0.9f)
    private var selectColor = floatArrayOf(1f, 0.58f, 0f, 1f)
    @Volatile var edgeWidthPx = 3f
    @Volatile var sketchWidthPx = 5f

    /** New colours rebuild the line buffers; the same ones change nothing. */
    fun setColors(sketch: FloatArray, edge: FloatArray, select: FloatArray) {
        if (sketch.contentEquals(sketchColor) && edge.contentEquals(edgeColor) && select.contentEquals(selectColor)) return
        sketchColor = sketch; edgeColor = edge; selectColor = select; dirty = true
    }
    var datumSize = 60.0; private set
    private var dirty = true
    private var lastGeneration = -1

    private var meshProg = 0; private var lineProg = 0
    private val buffers = mutableListOf<Int>()
    private class BodyGl(val id: Int, val vbo: Int, val ibo: Int, val count: Int, val edgeVbo: Int, val edgeCount: Int, val color: FloatArray, val hidden: Boolean)
    private var bodies = listOf<BodyGl>()
    private class LineGl(val vbo: Int, val count: Int, val mode: Int, val color: FloatArray)
    private var lines = listOf<LineGl>()
    private class FillGl(val vbo: Int, val count: Int, val color: FloatArray)
    private var fills = listOf<FillGl>()
    private var width = 1; private var height = 1
    private val proj = FloatArray(16); private val view = FloatArray(16); private val mvp = FloatArray(16)

    fun setScene(s: CadScene, keepView: Boolean) {
        val first = scene.bodies.isEmpty() && scene.sketches.isEmpty()
        scene = s
        dirty = true
        val b = s.bounds
        if (b != null) {
            val size = (b.second - b.first).length.toFloat().coerceAtLeast(20f)
            datumSize = size.toDouble() * 0.6
            fitDistance = size * 2.2f
            if (!keepView || first) fit()
        }
    }

    fun fit() {
        val b = scene.bounds
        target = if (b != null) floatArrayOf(((b.first.x + b.second.x) / 2).toFloat(), ((b.first.y + b.second.y) / 2).toFloat(), ((b.first.z + b.second.z) / 2).toFloat()) else floatArrayOf(0f, 0f, 0f)
        distance = if (b != null) fitDistance else 300f
    }

    fun setAngle(a: CadAngle) { yaw = a.yaw; pitch = a.pitch; fit() }

    private fun eye(): FloatArray {
        val p = Math.toRadians(pitch.toDouble()); val y = Math.toRadians(yaw.toDouble())
        return floatArrayOf(target[0] + distance * (cos(p) * sin(y)).toFloat(), target[1] - distance * (cos(p) * cos(y)).toFloat(), target[2] + distance * sin(p).toFloat())
    }

    fun pan(dx: Float, dy: Float, w: Int, h: Int) {
        val k = distance / max(h, 1) * 0.9f
        val y = Math.toRadians(yaw.toDouble())
        val rx = cos(y).toFloat(); val ry = sin(y).toFloat()
        val p = Math.toRadians(pitch.toDouble())
        // Right is (cos yaw, sin yaw, 0); up on screen follows pitch.
        val ux = (-sin(p) * sin(y)).toFloat(); val uy = (sin(p) * cos(y)).toFloat(); val uz = cos(p).toFloat()
        target = floatArrayOf(target[0] - rx * dx * k + ux * dy * k, target[1] - ry * dx * k + uy * dy * k, target[2] + uz * dy * k)
    }

    private fun matrices(w: Int, h: Int) {
        val e = eye()
        Matrix.setLookAtM(view, 0, e[0], e[1], e[2], target[0], target[1], target[2], 0f, 0f, 1f)
        Matrix.perspectiveM(proj, 0, 40f, w.toFloat() / max(h, 1), max(distance / 500f, 0.05f), distance * 50f)
        Matrix.multiplyMM(mvp, 0, proj, 0, view, 0)
    }

    /** The ray through a screen point, in model space. */
    fun ray(sx: Float, sy: Float, w: Int, h: Int): Pair<V3, V3> {
        matrices(w, h)
        val inv = FloatArray(16)
        Matrix.invertM(inv, 0, mvp, 0)
        val nx = 2 * sx / w - 1; val ny = 1 - 2 * sy / h
        fun un(z: Float): V3 {
            val out = FloatArray(4)
            Matrix.multiplyMV(out, 0, inv, 0, floatArrayOf(nx, ny, z, 1f), 0)
            return V3((out[0] / out[3]).toDouble(), (out[1] / out[3]).toDouble(), (out[2] / out[3]).toDouble())
        }
        val a = un(-1f); val b = un(1f)
        return a to (b - a).normalized
    }

    /** A model point on screen, in pixels, or null behind the eye. */
    fun project(p: V3, w: Int, h: Int): FloatArray? {
        val out = FloatArray(4)
        Matrix.multiplyMV(out, 0, mvp, 0, floatArrayOf(p.x.toFloat(), p.y.toFloat(), p.z.toFloat(), 1f), 0)
        if (out[3] <= 0) return null
        return floatArrayOf((out[0] / out[3] + 1) / 2 * w, (1 - out[1] / out[3]) / 2 * h)
    }

    override fun onSurfaceCreated(gl: GL10?, config: EGLConfig?) {
        meshProg = program(MESH_VS, MESH_FS)
        lineProg = program(LINE_VS, LINE_FS)
        GLES30.glEnable(GLES30.GL_DEPTH_TEST)
        GLES30.glEnable(GLES30.GL_BLEND)
        GLES30.glBlendFunc(GLES30.GL_SRC_ALPHA, GLES30.GL_ONE_MINUS_SRC_ALPHA)
        buffers.clear(); bodies = emptyList(); lines = emptyList(); fills = emptyList()
        dirty = true
    }

    override fun onSurfaceChanged(gl: GL10?, w: Int, h: Int) { width = w; height = h; GLES30.glViewport(0, 0, w, h) }

    private fun upload() {
        if (buffers.isNotEmpty()) GLES30.glDeleteBuffers(buffers.size, buffers.toIntArray(), 0)
        buffers.clear()
        val s = scene
        val picked = selection
        bodies = s.bodies.map { b ->
            val m = b.mesh
            val inter = FloatArray(m.positions.size * 2)
            for (i in 0 until m.positions.size / 3) {
                for (k in 0..2) { inter[i * 6 + k] = m.positions[i * 3 + k]; inter[i * 6 + 3 + k] = m.normals.getOrElse(i * 3 + k) { 0f } }
            }
            val vbo = buf(GLES30.GL_ARRAY_BUFFER, floats(inter), inter.size * 4)
            val ibo = buf(GLES30.GL_ELEMENT_ARRAY_BUFFER, ints(m.indices), m.indices.size * 4)
            val seg = mutableListOf<Float>()
            for (e in 0 until m.edgeCount) {
                if (b.edges.getOrNull(e)?.seam == true) continue
                for (k in m.edgeStarts[e] + 1 until m.edgeStarts[e + 1]) {
                    for (c in 0..2) seg += m.edgePoints[(k - 1) * 3 + c]
                    for (c in 0..2) seg += m.edgePoints[k * 3 + c]
                }
            }
            val ev = buf(GLES30.GL_ARRAY_BUFFER, floats(seg.toFloatArray()), seg.size * 4)
            BodyGl(b.id, vbo, ibo, m.indices.size, ev, seg.size / 3, colorOf(b.colorHex), b.hidden)
        }
        // Highlights: selected faces and edges.
        val ls = mutableListOf<LineGl>(); val fs = mutableListOf<FillGl>()
        val hl = floatArrayOf(selectColor[0], selectColor[1], selectColor[2], 0.55f)
        for (p in picked) when (p) {
            is CadPick.Face -> s.bodies.getOrNull(p.body)?.let { b ->
                val m = b.mesh
                val tri = mutableListOf<Float>()
                for (t in 0 until m.triangleCount) if (m.triangleFace[t] == p.face) for (k in 0..2) { val i = m.indices[t * 3 + k]; for (c in 0..2) tri += m.positions[i * 3 + c] }
                if (tri.isNotEmpty()) fs += FillGl(buf(GLES30.GL_ARRAY_BUFFER, floats(tri.toFloatArray()), tri.size * 4), tri.size / 3, hl)
            }
            is CadPick.Edge -> s.bodies.getOrNull(p.body)?.let { b ->
                val m = b.mesh; val e = p.edge - 1
                if (e in 0 until m.edgeCount) {
                    val pts = (m.edgeStarts[e] until m.edgeStarts[e + 1]).flatMap { k -> (0..2).map { m.edgePoints[k * 3 + it] } }.toFloatArray()
                    ls += LineGl(buf(GLES30.GL_ARRAY_BUFFER, floats(pts), pts.size * 4), pts.size / 3, GLES30.GL_LINE_STRIP, selectColor)
                }
            }
            else -> {}
        }
        // Sketches: regions filled faintly (picked ones brighter), curves as lines.
        for (sk in s.sketches) {
            for (rg in sk.regions) {
                if (rg.triangles.isEmpty()) continue
                val sel = picked.any { it is CadPick.Region && it.sketch == sk.id && rg.region.contains(it.point) }
                val col = if (sel) floatArrayOf(selectColor[0], selectColor[1], selectColor[2], 0.45f) else floatArrayOf(sketchColor[0], sketchColor[1], sketchColor[2], 0.12f)
                fs += FillGl(buf(GLES30.GL_ARRAY_BUFFER, floats(rg.triangles), rg.triangles.size * 4), rg.triangles.size / 3, col)
            }
            for (c in sk.curves) {
                val sel = picked.any { it is CadPick.SketchLine && it.sketch == sk.id && it.entity == c.entity }
                val pts = c.points.flatMap { listOf(it.x.toFloat(), it.y.toFloat(), it.z.toFloat()) }.toFloatArray()
                val col = if (sel) selectColor else if (c.construction) floatArrayOf(0.75f, 0.6f, 0.3f, 0.9f) else sketchColor
                ls += LineGl(buf(GLES30.GL_ARRAY_BUFFER, floats(pts), pts.size * 4), c.points.size, GLES30.GL_LINE_STRIP, col)
            }
        }
        // Construction planes.
        val h = datumSize / 2
        for (d in s.datums) {
            val corners = listOf(V2(-h, -h), V2(h, -h), V2(h, h), V2(-h, h)).map { d.frame.point(it) }
            val tri = listOf(corners[0], corners[1], corners[2], corners[0], corners[2], corners[3]).flatMap { listOf(it.x.toFloat(), it.y.toFloat(), it.z.toFloat()) }.toFloatArray()
            val sel = picked.any { it is CadPick.Datum && it.id == d.id }
            fs += FillGl(buf(GLES30.GL_ARRAY_BUFFER, floats(tri), tri.size * 4), 6, floatArrayOf(0.9f, 0.6f, 0.2f, if (sel) 0.35f else 0.12f))
            val loop = (corners + corners[0]).flatMap { listOf(it.x.toFloat(), it.y.toFloat(), it.z.toFloat()) }.toFloatArray()
            ls += LineGl(buf(GLES30.GL_ARRAY_BUFFER, floats(loop), loop.size * 4), 5, GLES30.GL_LINE_STRIP, floatArrayOf(0.9f, 0.6f, 0.2f, 0.8f))
        }
        // Ground grid and axes, sized to the model.
        val extent = s.bounds?.let { b -> maxOf(abs(b.first.x), abs(b.second.x), abs(b.first.y), abs(b.second.y), 50.0) * 1.5 } ?: 100.0
        val step = niceStep(extent / 10)
        val n = (extent / step).toInt() + 1
        val g = mutableListOf<Float>()
        for (i in -n..n) {
            val v = (i * step).toFloat(); val e = (n * step).toFloat()
            if (i == 0) continue
            g += listOf(v, -e, 0f, v, e, 0f, -e, v, 0f, e, v, 0f)
        }
        gridLines = LineGl(buf(GLES30.GL_ARRAY_BUFFER, floats(g.toFloatArray()), g.size * 4), g.size / 3, GLES30.GL_LINES, floatArrayOf(0.6f, 0.65f, 0.7f, 0.16f))
        val e = (n * step).toFloat()
        val ax = floatArrayOf(-e, 0f, 0f, e, 0f, 0f)
        val ay = floatArrayOf(0f, -e, 0f, 0f, e, 0f)
        val az = floatArrayOf(0f, 0f, 0f, 0f, 0f, e * 0.5f)
        axes = listOf(
            LineGl(buf(GLES30.GL_ARRAY_BUFFER, floats(ax), 24), 2, GLES30.GL_LINES, floatArrayOf(0.85f, 0.35f, 0.32f, 0.7f)),
            LineGl(buf(GLES30.GL_ARRAY_BUFFER, floats(ay), 24), 2, GLES30.GL_LINES, floatArrayOf(0.4f, 0.75f, 0.42f, 0.7f)),
            LineGl(buf(GLES30.GL_ARRAY_BUFFER, floats(az), 24), 2, GLES30.GL_LINES, floatArrayOf(0.4f, 0.55f, 0.9f, 0.7f)),
        )
        lines = ls; fills = fs
    }

    private var gridLines: LineGl? = null
    private var axes = listOf<LineGl>()
    @Volatile private var lastSelection: List<CadPick> = emptyList()

    override fun onDrawFrame(gl: GL10?) {
        if (dirty || scene.generation != lastGeneration || selection != lastSelection) {
            dirty = false; lastGeneration = scene.generation; lastSelection = selection
            upload()
        }
        val bg = background
        GLES30.glClearColor(bg[0], bg[1], bg[2], 1f)
        GLES30.glClear(GLES30.GL_COLOR_BUFFER_BIT or GLES30.GL_DEPTH_BUFFER_BIT)
        matrices(width, height)
        val sec = section
        val clip = if (sec != null) floatArrayOf(sec.normal.x.toFloat(), sec.normal.y.toFloat(), sec.normal.z.toFloat(), -(sec.normal dot sec.point).toFloat()) else floatArrayOf(0f, 0f, 0f, 1f)
        val useClip = sec != null

        // Bodies.
        GLES30.glUseProgram(meshProg)
        GLES30.glUniformMatrix4fv(GLES30.glGetUniformLocation(meshProg, "uMvp"), 1, false, mvp, 0)
        GLES30.glUniform4fv(GLES30.glGetUniformLocation(meshProg, "uClip"), 1, clip, 0)
        GLES30.glUniform1i(GLES30.glGetUniformLocation(meshProg, "uUseClip"), if (useClip) 1 else 0)
        val e = eye()
        GLES30.glUniform3f(GLES30.glGetUniformLocation(meshProg, "uEye"), e[0], e[1], e[2])
        val colorLoc = GLES30.glGetUniformLocation(meshProg, "uColor")
        GLES30.glEnable(GLES30.GL_POLYGON_OFFSET_FILL)
        GLES30.glPolygonOffset(1f, 1f)
        for (b in bodies) {
            if (b.hidden || b.count == 0) continue
            val selected = selection.any { it is CadPick.Body && it.index == b.id }
            val c = if (selected) floatArrayOf(b.color[0] * 0.5f + selectColor[0] * 0.5f, b.color[1] * 0.5f + selectColor[1] * 0.5f, b.color[2] * 0.5f + selectColor[2] * 0.5f, 1f) else b.color
            GLES30.glUniform4fv(colorLoc, 1, c, 0)
            GLES30.glBindBuffer(GLES30.GL_ARRAY_BUFFER, b.vbo)
            GLES30.glEnableVertexAttribArray(0); GLES30.glVertexAttribPointer(0, 3, GLES30.GL_FLOAT, false, 24, 0)
            GLES30.glEnableVertexAttribArray(1); GLES30.glVertexAttribPointer(1, 3, GLES30.GL_FLOAT, false, 24, 12)
            GLES30.glBindBuffer(GLES30.GL_ELEMENT_ARRAY_BUFFER, b.ibo)
            GLES30.glDrawElements(GLES30.GL_TRIANGLES, b.count, GLES30.GL_UNSIGNED_INT, 0)
        }
        GLES30.glDisableVertexAttribArray(1)
        GLES30.glDisable(GLES30.GL_POLYGON_OFFSET_FILL)

        // Lines and fills.
        GLES30.glUseProgram(lineProg)
        GLES30.glUniformMatrix4fv(GLES30.glGetUniformLocation(lineProg, "uMvp"), 1, false, mvp, 0)
        GLES30.glUniform4fv(GLES30.glGetUniformLocation(lineProg, "uClip"), 1, clip, 0)
        GLES30.glUniform1i(GLES30.glGetUniformLocation(lineProg, "uUseClip"), if (useClip) 1 else 0)
        val lc = GLES30.glGetUniformLocation(lineProg, "uColor")
        fun draw(vbo: Int, count: Int, mode: Int, color: FloatArray) {
            GLES30.glUniform4fv(lc, 1, color, 0)
            GLES30.glBindBuffer(GLES30.GL_ARRAY_BUFFER, vbo)
            GLES30.glEnableVertexAttribArray(0); GLES30.glVertexAttribPointer(0, 3, GLES30.GL_FLOAT, false, 12, 0)
            GLES30.glDrawArrays(mode, 0, count)
        }
        GLES30.glLineWidth(edgeWidthPx)
        if (showEdges) for (b in bodies) if (!b.hidden && b.edgeCount > 0) draw(b.edgeVbo, b.edgeCount, GLES30.GL_LINES, edgeColor)
        GLES30.glLineWidth(1f)
        if (showGrid) { gridLines?.let { draw(it.vbo, it.count, it.mode, it.color) }; axes.forEach { draw(it.vbo, it.count, it.mode, it.color) } }
        GLES30.glDepthMask(false)
        for (f in fills) draw(f.vbo, f.count, GLES30.GL_TRIANGLES, f.color)
        GLES30.glDepthMask(true)
        GLES30.glDisable(GLES30.GL_DEPTH_TEST)
        GLES30.glLineWidth(sketchWidthPx)
        for (l in lines) draw(l.vbo, l.count, l.mode, l.color)
        GLES30.glLineWidth(1f)
        GLES30.glEnable(GLES30.GL_DEPTH_TEST)
    }

    private fun buf(target: Int, data: java.nio.Buffer, bytes: Int): Int {
        val id = IntArray(1)
        GLES30.glGenBuffers(1, id, 0)
        GLES30.glBindBuffer(target, id[0])
        GLES30.glBufferData(target, max(bytes, 4), if (bytes == 0) null else data, GLES30.GL_STATIC_DRAW)
        buffers += id[0]
        return id[0]
    }

    private fun floats(a: FloatArray): FloatBuffer = ByteBuffer.allocateDirect(max(a.size * 4, 4)).order(ByteOrder.nativeOrder()).asFloatBuffer().also { it.put(a); it.position(0) }
    private fun ints(a: IntArray): IntBuffer = ByteBuffer.allocateDirect(max(a.size * 4, 4)).order(ByteOrder.nativeOrder()).asIntBuffer().also { it.put(a); it.position(0) }

    private fun niceStep(v: Double): Double {
        val p = Math.pow(10.0, kotlin.math.floor(kotlin.math.log10(max(v, 1e-6))))
        return listOf(1.0, 2.0, 5.0, 10.0).map { it * p }.first { it >= v }
    }

    private fun program(vs: String, fs: String): Int {
        fun shader(type: Int, src: String) = GLES30.glCreateShader(type).also { GLES30.glShaderSource(it, src); GLES30.glCompileShader(it) }
        val p = GLES30.glCreateProgram()
        GLES30.glAttachShader(p, shader(GLES30.GL_VERTEX_SHADER, vs))
        GLES30.glAttachShader(p, shader(GLES30.GL_FRAGMENT_SHADER, fs))
        GLES30.glBindAttribLocation(p, 0, "aPos")
        GLES30.glBindAttribLocation(p, 1, "aNormal")
        GLES30.glLinkProgram(p)
        return p
    }

    companion object {
        val DEFAULT_BODY = floatArrayOf(0.72f, 0.75f, 0.80f, 1f)

        fun colorOf(hex: String?): FloatArray {
            val v = hex?.toLongOrNull(16) ?: return DEFAULT_BODY
            return floatArrayOf(((v shr 16) and 0xFF) / 255f, ((v shr 8) and 0xFF) / 255f, (v and 0xFF) / 255f, 1f)
        }

        private const val MESH_VS = """#version 300 es
layout(location = 0) in vec3 aPos;
layout(location = 1) in vec3 aNormal;
uniform mat4 uMvp;
out vec3 vNormal;
out vec3 vPos;
void main() { vNormal = aNormal; vPos = aPos; gl_Position = uMvp * vec4(aPos, 1.0); }
"""
        private const val MESH_FS = """#version 300 es
precision mediump float;
in vec3 vNormal;
in vec3 vPos;
uniform vec4 uColor;
uniform vec4 uClip;
uniform int uUseClip;
uniform vec3 uEye;
out vec4 frag;
void main() {
    if (uUseClip == 1 && dot(uClip.xyz, vPos) + uClip.w > 0.0) discard;
    vec3 n = normalize(vNormal);
    if (!gl_FrontFacing) n = -n;
    vec3 v = normalize(uEye - vPos);
    vec3 l1 = normalize(vec3(0.35, -0.5, 0.8));
    vec3 l2 = normalize(vec3(-0.6, 0.4, 0.3));
    float d = 0.32 + 0.55 * max(dot(n, l1), 0.0) + 0.2 * max(dot(n, l2), 0.0) + 0.12 * max(dot(n, v), 0.0);
    frag = vec4(uColor.rgb * d, uColor.a);
}
"""
        private const val LINE_VS = """#version 300 es
layout(location = 0) in vec3 aPos;
uniform mat4 uMvp;
out vec3 vPos;
void main() { vPos = aPos; gl_Position = uMvp * vec4(aPos, 1.0); }
"""
        private const val LINE_FS = """#version 300 es
precision mediump float;
in vec3 vPos;
uniform vec4 uColor;
uniform vec4 uClip;
uniform int uUseClip;
out vec4 frag;
void main() {
    if (uUseClip == 1 && dot(uClip.xyz, vPos) + uClip.w > 0.0) discard;
    frag = uColor;
}
"""
    }
}
