package com.printdeck.android.ui.viewer

import android.content.Context
import android.graphics.Bitmap
import android.opengl.GLES30
import android.opengl.GLSurfaceView
import android.opengl.Matrix
import android.view.GestureDetector
import android.view.MotionEvent
import android.view.ScaleGestureDetector
import uniffi.p1s_ffi.ModelShape
import uniffi.p1s_ffi.PrintPath
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.IntBuffer
import javax.microedition.khronos.egl.EGLConfig
import javax.microedition.khronos.opengles.GL10
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.sin

/** The angles the iPad's "View from" menu offers: yaw and pitch in degrees. */
enum class ViewAngle(val title: String, val yaw: Float, val pitch: Float) {
    STANDARD("Standard", -35f, 28f), FRONT("Front", 0f, 4f), SIDE("Right side", 90f, 4f),
    TOP("Top", 0f, 89f), BOTTOM("Underside", 0f, -60f),
}

enum class PathColoring(val title: String) { FEATURES("Line type"), FILAMENTS("Filament"), SPEED("Speed") }

/**
 * The 3D view, drawn with OpenGL ES 3 where the iPad uses SceneKit: a model's
 * surface lit from above, or a print path as coloured lines, on the 256 mm
 * plate. The Rust core hands over GPU-ready buffers, so they go up as they are.
 * Drag to turn, pinch to zoom, two fingers to move.
 */
class GlViewer(context: Context) : GLSurfaceView(context) {
    val r = ViewerRenderer()

    init {
        setEGLContextClientVersion(3)
        setEGLConfigChooser(8, 8, 8, 8, 24, 0)
        setRenderer(r)
        renderMode = RENDERMODE_WHEN_DIRTY
    }

    private val scale = ScaleGestureDetector(context, object : ScaleGestureDetector.SimpleOnScaleGestureListener() {
        override fun onScale(d: ScaleGestureDetector): Boolean {
            r.distance = (r.distance / d.scaleFactor).coerceIn(20f, 1200f); requestRender(); return true
        }
    })
    private val taps = GestureDetector(context, object : GestureDetector.SimpleOnGestureListener() {
        override fun onDoubleTap(e: MotionEvent): Boolean { r.setAngle(ViewAngle.STANDARD); requestRender(); return true }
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
            if (e.pointerCount == 1) {
                r.yaw -= dx * 0.4f
                r.pitch = (r.pitch + dy * 0.4f).coerceIn(-89f, 89f)
            } else if (!scale.isInProgress || e.pointerCount >= 2) {
                r.pan(dx, dy, width, height)
            }
            lastX = x; lastY = y
            requestRender()
        }
        parent?.requestDisallowInterceptTouchEvent(true)
        return true
    }
}

class ViewerRenderer : GLSurfaceView.Renderer {
    // Camera, read on the GL thread; small races only cost a frame.
    @Volatile var yaw = ViewAngle.STANDARD.yaw
    @Volatile var pitch = ViewAngle.STANDARD.pitch
    @Volatile var distance = 400f
    private var target = floatArrayOf(128f, 128f, 20f)
    private var fitDistance = 400f
    @Volatile var background = floatArrayOf(0.063f, 0.071f, 0.078f, 1f)
    @Volatile var plateColor = floatArrayOf(0.55f, 0.58f, 0.62f, 0.45f)
    @Volatile var meshColor = floatArrayOf(0.62f, 0.66f, 0.70f, 1f)
    /** Settings › Appearance › Grid on the plate; off draws only the plate's edge. */
    @Volatile var plateGrid = true

    private var pendingShape: ModelShape? = null
    private var pendingPath: PrintPath? = null
    private var shapeDirty = false
    private var pathDirty = false

    // GL objects
    private var meshProg = 0; private var lineProg = 0
    private var meshVbo = 0; private var meshIbo = 0; private var meshCount = 0; private var meshOffset = floatArrayOf(128f, 128f, 0f)
    private var pathVbo = 0; private val pathColorVbo = IntArray(3); private var pathIbo = 0
    private var plateVbo = 0; private var plateCount = 0
    private var hasMesh = false; private var hasPath = false
    private var pathIndexCount = 0

    // What the layer view draws: [from, to) in visible segments.
    @Volatile var showPath = false
    @Volatile var coloring = PathColoring.FEATURES
    @Volatile var drawFrom = 0
    @Volatile var drawTo = Int.MAX_VALUE
    private var filtered: IntBuffer? = null
    private var filterDirty = false
    /** Visible segments before each segment, so a segment number maps into the filtered buffer. */
    @Volatile var visibleBefore: IntArray = IntArray(1)
        private set
    private var hidden: Set<Int> = emptySet()
    private var path: PrintPath? = null

    private var shotCallback: ((Bitmap) -> Unit)? = null
    private var width = 1; private var height = 1
    private val proj = FloatArray(16); private val view = FloatArray(16); private val mvp = FloatArray(16); private val model = FloatArray(16)

    fun setAngle(a: ViewAngle) { yaw = a.yaw; pitch = a.pitch; distance = fitDistance }

    fun setShape(s: ModelShape?) {
        pendingShape = s; shapeDirty = true
        if (s != null) {
            target = floatArrayOf(128f, 128f, s.heightMm / 2)
            fitDistance = max(max(s.widthMm, s.depthMm), s.heightMm).coerceAtLeast(30f) * 2.4f
            distance = fitDistance
        }
    }

    fun setPath(p: PrintPath?) {
        pendingPath = p; pathDirty = true; path = p
        if (p != null) {
            target = floatArrayOf((p.minXMm + p.maxXMm) / 2, (p.minYMm + p.maxYMm) / 2, (p.minZMm + p.maxZMm) / 2)
            fitDistance = max(max(p.maxXMm - p.minXMm, p.maxYMm - p.minYMm), p.maxZMm - p.minZMm).coerceAtLeast(30f) * 2.4f
            distance = fitDistance
            setHidden(hidden, force = true)
        }
    }

    /** Line types to leave out, by `PathLegend.code`. */
    fun setHidden(codes: Set<Int>, force: Boolean = false) {
        if (!force && codes == hidden) return
        hidden = codes
        val p = path ?: return
        val n = p.segmentCount.toInt()
        val features = p.segmentFeatures
        val src = ByteBuffer.wrap(p.indices).order(ByteOrder.LITTLE_ENDIAN).asIntBuffer()
        val before = IntArray(n + 1)
        val out = IntBuffer.allocate(n * 2)
        var v = 0
        for (s in 0 until n) {
            before[s] = v
            val code = if (s < features.size) features[s].toInt() and 0xff else 0
            if (code !in codes) { out.put(src.get(s * 2)); out.put(src.get(s * 2 + 1)); v++ }
        }
        before[n] = v
        out.flip()
        filtered = out
        visibleBefore = before
        filterDirty = true
    }

    fun requestShot(cb: (Bitmap) -> Unit) { shotCallback = cb }

    fun pan(dx: Float, dy: Float, w: Int, h: Int) {
        val k = distance / max(h, 1) * 1.1f
        val yr = Math.toRadians(yaw.toDouble())
        val rightX = cos(yr).toFloat(); val rightY = sin(yr).toFloat()
        target = floatArrayOf(target[0] - dx * k * rightX, target[1] - dx * k * rightY, target[2] + dy * k)
    }

    override fun onSurfaceCreated(gl: GL10?, config: EGLConfig?) {
        meshProg = program(MESH_VS, MESH_FS)
        lineProg = program(LINE_VS, LINE_FS)
        val ids = IntArray(8); GLES30.glGenBuffers(8, ids, 0)
        meshVbo = ids[0]; meshIbo = ids[1]; pathVbo = ids[2]; pathColorVbo[0] = ids[3]; pathColorVbo[1] = ids[4]; pathColorVbo[2] = ids[5]; pathIbo = ids[6]; plateVbo = ids[7]
        // The plate: its edge and a grid every 32 mm.
        val pts = ArrayList<Float>()
        for (i in 0..8) {
            val t = i * 32f
            pts += listOf(t, 0f, 0f, t, 256f, 0f, 0f, t, 0f, 256f, t, 0f)
        }
        val fb = ByteBuffer.allocateDirect(pts.size * 4).order(ByteOrder.nativeOrder()).asFloatBuffer().apply { put(pts.toFloatArray()); flip() }
        GLES30.glBindBuffer(GLES30.GL_ARRAY_BUFFER, plateVbo)
        GLES30.glBufferData(GLES30.GL_ARRAY_BUFFER, pts.size * 4, fb, GLES30.GL_STATIC_DRAW)
        plateCount = pts.size / 3
        GLES30.glEnable(GLES30.GL_DEPTH_TEST)
        GLES30.glEnable(GLES30.GL_BLEND)
        GLES30.glBlendFunc(GLES30.GL_SRC_ALPHA, GLES30.GL_ONE_MINUS_SRC_ALPHA)
        // A new surface lost the old buffers' contents.
        if (path != null) { pathDirty = true; pendingPath = path; filterDirty = true }
    }

    override fun onSurfaceChanged(gl: GL10?, w: Int, h: Int) {
        width = max(w, 1); height = max(h, 1)
        GLES30.glViewport(0, 0, w, h)
    }

    override fun onDrawFrame(gl: GL10?) {
        upload()
        val bg = background
        GLES30.glClearColor(bg[0], bg[1], bg[2], 1f)
        GLES30.glClear(GLES30.GL_COLOR_BUFFER_BIT or GLES30.GL_DEPTH_BUFFER_BIT)
        Matrix.perspectiveM(proj, 0, 35f, width.toFloat() / height, max(1f, distance / 100f), distance * 10f)
        val yr = Math.toRadians(yaw.toDouble()); val pr = Math.toRadians(pitch.toDouble())
        val t = target
        val ex = t[0] + (distance * cos(pr) * sin(yr)).toFloat()
        val ey = t[1] - (distance * cos(pr) * cos(yr)).toFloat()
        val ez = t[2] + (distance * sin(pr)).toFloat()
        Matrix.setLookAtM(view, 0, ex, ey, ez, t[0], t[1], t[2], 0f, 0f, 1f)
        Matrix.multiplyMM(mvp, 0, proj, 0, view, 0)

        // Plate
        GLES30.glUseProgram(lineProg)
        GLES30.glUniformMatrix4fv(GLES30.glGetUniformLocation(lineProg, "uMvp"), 1, false, mvp, 0)
        GLES30.glBindBuffer(GLES30.GL_ARRAY_BUFFER, plateVbo)
        GLES30.glEnableVertexAttribArray(0)
        GLES30.glVertexAttribPointer(0, 3, GLES30.GL_FLOAT, false, 0, 0)
        GLES30.glDisableVertexAttribArray(1)
        val pc = plateColor
        GLES30.glVertexAttrib4f(1, pc[0], pc[1], pc[2], pc[3])
        if (plateGrid) GLES30.glDrawArrays(GLES30.GL_LINES, 0, plateCount)
        else { GLES30.glDrawArrays(GLES30.GL_LINES, 0, 4); GLES30.glDrawArrays(GLES30.GL_LINES, plateCount - 4, 4) }

        if (showPath && hasPath) {
            val f = filtered
            val total = (f?.limit() ?: 0) / 2
            val from = drawFrom.coerceIn(0, total)
            val to = drawTo.coerceIn(from, total)
            if (to > from) {
                GLES30.glBindBuffer(GLES30.GL_ARRAY_BUFFER, pathVbo)
                GLES30.glEnableVertexAttribArray(0)
                GLES30.glVertexAttribPointer(0, 3, GLES30.GL_FLOAT, false, 0, 0)
                GLES30.glBindBuffer(GLES30.GL_ARRAY_BUFFER, pathColorVbo[coloring.ordinal])
                GLES30.glEnableVertexAttribArray(1)
                GLES30.glVertexAttribPointer(1, 4, GLES30.GL_UNSIGNED_BYTE, true, 0, 0)
                GLES30.glBindBuffer(GLES30.GL_ELEMENT_ARRAY_BUFFER, pathIbo)
                GLES30.glLineWidth(2f)
                GLES30.glDrawElements(GLES30.GL_LINES, (to - from) * 2, GLES30.GL_UNSIGNED_INT, from * 2 * 4)
            }
        } else if (!showPath && hasMesh) {
            GLES30.glUseProgram(meshProg)
            Matrix.setIdentityM(model, 0)
            Matrix.translateM(model, 0, meshOffset[0], meshOffset[1], meshOffset[2])
            val m2 = FloatArray(16); Matrix.multiplyMM(m2, 0, mvp, 0, model, 0)
            GLES30.glUniformMatrix4fv(GLES30.glGetUniformLocation(meshProg, "uMvp"), 1, false, m2, 0)
            val mc = meshColor
            GLES30.glUniform4f(GLES30.glGetUniformLocation(meshProg, "uColor"), mc[0], mc[1], mc[2], mc[3])
            GLES30.glBindBuffer(GLES30.GL_ARRAY_BUFFER, meshVbo)
            GLES30.glEnableVertexAttribArray(0)
            GLES30.glVertexAttribPointer(0, 3, GLES30.GL_FLOAT, false, 0, 0)
            GLES30.glBindBuffer(GLES30.GL_ELEMENT_ARRAY_BUFFER, meshIbo)
            GLES30.glDrawElements(GLES30.GL_TRIANGLES, meshCount, GLES30.GL_UNSIGNED_INT, 0)
        }

        shotCallback?.let { cb ->
            shotCallback = null
            val buf = ByteBuffer.allocateDirect(width * height * 4).order(ByteOrder.nativeOrder())
            GLES30.glReadPixels(0, 0, width, height, GLES30.GL_RGBA, GLES30.GL_UNSIGNED_BYTE, buf)
            val bmp = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
            bmp.copyPixelsFromBuffer(buf)
            val flip = android.graphics.Matrix().apply { preScale(1f, -1f) }
            cb(Bitmap.createBitmap(bmp, 0, 0, width, height, flip, false))
        }
    }

    private fun direct(bytes: ByteArray): ByteBuffer = ByteBuffer.allocateDirect(bytes.size).order(ByteOrder.nativeOrder()).apply { put(bytes); flip() }

    private fun upload() {
        if (shapeDirty) {
            shapeDirty = false
            val s = pendingShape
            hasMesh = s != null && s.triangleCount > 0u
            if (s != null && hasMesh) {
                // The core's buffers are little-endian, as every Android phone is.
                GLES30.glBindBuffer(GLES30.GL_ARRAY_BUFFER, meshVbo)
                GLES30.glBufferData(GLES30.GL_ARRAY_BUFFER, s.positions.size, direct(s.positions), GLES30.GL_STATIC_DRAW)
                GLES30.glBindBuffer(GLES30.GL_ELEMENT_ARRAY_BUFFER, meshIbo)
                GLES30.glBufferData(GLES30.GL_ELEMENT_ARRAY_BUFFER, s.indices.size, direct(s.indices), GLES30.GL_STATIC_DRAW)
                meshCount = s.triangleCount.toInt() * 3
            }
            pendingShape = null
        }
        if (pathDirty) {
            pathDirty = false
            val p = pendingPath
            hasPath = p != null && p.segmentCount > 0u
            if (p != null && hasPath) {
                GLES30.glBindBuffer(GLES30.GL_ARRAY_BUFFER, pathVbo)
                GLES30.glBufferData(GLES30.GL_ARRAY_BUFFER, p.positions.size, direct(p.positions), GLES30.GL_STATIC_DRAW)
                listOf(p.featureColors, p.filamentColors, p.speedColors).forEachIndexed { i, c ->
                    GLES30.glBindBuffer(GLES30.GL_ARRAY_BUFFER, pathColorVbo[i])
                    GLES30.glBufferData(GLES30.GL_ARRAY_BUFFER, c.size, direct(c), GLES30.GL_STATIC_DRAW)
                }
                filterDirty = true
            }
            pendingPath = null
        }
        if (filterDirty) {
            filterDirty = false
            val f = filtered ?: return
            val bb = ByteBuffer.allocateDirect(f.limit() * 4).order(ByteOrder.nativeOrder())
            val ib = bb.asIntBuffer(); f.rewind(); ib.put(f); f.rewind()
            GLES30.glBindBuffer(GLES30.GL_ELEMENT_ARRAY_BUFFER, pathIbo)
            GLES30.glBufferData(GLES30.GL_ELEMENT_ARRAY_BUFFER, f.limit() * 4, bb, GLES30.GL_STATIC_DRAW)
            pathIndexCount = f.limit()
        }
    }

    private fun shader(type: Int, src: String): Int {
        val s = GLES30.glCreateShader(type)
        GLES30.glShaderSource(s, src); GLES30.glCompileShader(s)
        return s
    }

    private fun program(vs: String, fs: String): Int {
        val p = GLES30.glCreateProgram()
        GLES30.glAttachShader(p, shader(GLES30.GL_VERTEX_SHADER, vs))
        GLES30.glAttachShader(p, shader(GLES30.GL_FRAGMENT_SHADER, fs))
        GLES30.glBindAttribLocation(p, 0, "aPos")
        GLES30.glBindAttribLocation(p, 1, "aColor")
        GLES30.glLinkProgram(p)
        return p
    }

    private companion object {
        const val MESH_VS = """#version 300 es
            layout(location = 0) in vec3 aPos;
            uniform mat4 uMvp;
            out vec3 vPos;
            void main() { vPos = aPos; gl_Position = uMvp * vec4(aPos, 1.0); }"""
        // Flat shading from screen-space derivatives: the core sends corners
        // without normals, and a print is read by its faces.
        const val MESH_FS = """#version 300 es
            precision mediump float;
            in vec3 vPos;
            uniform vec4 uColor;
            out vec4 frag;
            void main() {
                vec3 n = normalize(cross(dFdx(vPos), dFdy(vPos)));
                vec3 l = normalize(vec3(-0.4, -0.6, 0.9));
                float d = abs(dot(n, l));
                frag = vec4(uColor.rgb * (0.32 + 0.68 * d), uColor.a);
            }"""
        const val LINE_VS = """#version 300 es
            layout(location = 0) in vec3 aPos;
            layout(location = 1) in vec4 aColor;
            uniform mat4 uMvp;
            out vec4 vColor;
            void main() { vColor = aColor; gl_Position = uMvp * vec4(aPos, 1.0); }"""
        const val LINE_FS = """#version 300 es
            precision mediump float;
            in vec4 vColor;
            out vec4 frag;
            void main() { frag = vColor; }"""
    }
}
