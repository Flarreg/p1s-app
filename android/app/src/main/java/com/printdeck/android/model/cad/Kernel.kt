package com.printdeck.android.model.cad

import com.sun.jna.Library
import com.sun.jna.Native
import com.sun.jna.Pointer
import com.sun.jna.Structure
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.withContext
import java.io.File
import java.util.concurrent.Executors
import kotlin.math.abs
import kotlin.math.sqrt

// Kotlin over the C layer in cad/kernel, which wraps OpenCascade: the same
// library and the same calls as the iPad's CadKernel.swift, reached through
// JNA. Every call runs on one thread: OpenCascade keeps the triangulation
// inside the shape, so two threads meshing the same shape would race.

data class V3(val x: Double, val y: Double, val z: Double) {
    operator fun plus(o: V3) = V3(x + o.x, y + o.y, z + o.z)
    operator fun minus(o: V3) = V3(x - o.x, y - o.y, z - o.z)
    operator fun times(k: Double) = V3(x * k, y * k, z * k)
    operator fun unaryMinus() = V3(-x, -y, -z)
    infix fun dot(o: V3) = x * o.x + y * o.y + z * o.z
    infix fun cross(o: V3) = V3(y * o.z - z * o.y, z * o.x - x * o.z, x * o.y - y * o.x)
    val length get() = sqrt(this dot this)
    val normalized get() = length.let { if (it > 0) this * (1 / it) else this }
    val array get() = doubleArrayOf(x, y, z)
    val isFinite get() = x.isFinite() && y.isFinite() && z.isFinite()

    companion object {
        val ZERO = V3(0.0, 0.0, 0.0)
        fun of(a: DoubleArray) = V3(a[0], a[1], a[2])
    }
}

data class V2(val x: Double, val y: Double) {
    operator fun plus(o: V2) = V2(x + o.x, y + o.y)
    operator fun minus(o: V2) = V2(x - o.x, y - o.y)
    operator fun times(k: Double) = V2(x * k, y * k)
    val length get() = sqrt(x * x + y * y)
}

class CadError(message: String) : Exception(message)

/** A sketch plane in model space: origin, X direction and normal. */
data class CadFrame(val origin: V3, val x: V3, val normal: V3) {
    val y: V3 get() = normal cross x
    fun point(p: V2) = origin + x * p.x + y * p.y
    fun local(p: V3): V2 { val d = p - origin; return V2(d dot x, d dot y) }
    fun offset(d: Double) = CadFrame(origin + normal * d, x, normal)
    val flipped get() = CadFrame(origin, x, -normal)
    val isValid get() = normal.length > 0.5 && x.length > 0.5 && abs(normal.normalized dot x.normalized) < 1e-3 && origin.isFinite

    internal fun c() = CadPlaneS().also { it.origin = origin.array; it.xdir = x.array; it.normal = normal.array }

    companion object {
        val XY = CadFrame(V3.ZERO, V3(1.0, 0.0, 0.0), V3(0.0, 0.0, 1.0))
        val XZ = CadFrame(V3.ZERO, V3(1.0, 0.0, 0.0), V3(0.0, -1.0, 0.0))
        val YZ = CadFrame(V3.ZERO, V3(0.0, 1.0, 0.0), V3(1.0, 0.0, 0.0))
    }
}

data class FaceInfo(
    val centroid: V3, val normal: V3, val area: Double, val planar: Boolean, val cylindrical: Boolean,
    val axisOrigin: V3, val axisDir: V3, val radius: Double, val frame: CadFrame,
)

data class EdgeInfo(
    val start: V3, val end: V3, val mid: V3, val tangent: V3, val length: Double,
    /** 0 line, 1 circle or arc, 2 other. */
    val kind: Int, val center: V3, val axis: V3, val radius: Double, val closed: Boolean, val seam: Boolean,
)

data class MassProperties(val volume: Double, val area: Double, val center: V3, val min: V3, val max: V3) {
    val size get() = max - min
}

/** Triangles and edge polylines for drawing, with the topology ids that map a tap back to a face or an edge. */
class KernelMesh(
    val positions: FloatArray = FloatArray(0),
    val normals: FloatArray = FloatArray(0),
    val indices: IntArray = IntArray(0),
    /** 1-based face id for each triangle. */
    val triangleFace: IntArray = IntArray(0),
    /** Edge polylines, x y z per point; edge i (0-based) is points edgeStarts[i] until edgeStarts[i+1]. */
    val edgePoints: FloatArray = FloatArray(0),
    val edgeStarts: IntArray = intArrayOf(0),
) {
    val triangleCount get() = indices.size / 3
    val edgeCount get() = maxOf(edgeStarts.size - 1, 0)
}

/** Hidden-line projection for drawings, in sheet millimetres. */
class KernelDrawing(val visibleCount: Int, val hiddenCount: Int, val points: DoubleArray, val starts: IntArray, val kinds: IntArray) {
    fun polyline(i: Int): List<V2> = (starts[i] until starts[i + 1]).map { V2(points[it * 2], points[it * 2 + 1]) }
}

/** A 2D boundary piece on a sketch plane, as the kernel's CadSegment. */
data class Segment(
    val kind: Int, val a: V2 = V2(0.0, 0.0), val b: V2 = V2(0.0, 0.0), val center: V2 = V2(0.0, 0.0),
    val radius: Double = 0.0, val start: Double = 0.0, val sweep: Double = 0.0,
) {
    companion object {
        const val LINE = 0; const val ARC = 1; const val CIRCLE = 2; const val SPLINE = 3
        fun line(a: V2, b: V2) = Segment(LINE, a = a, b = b)
        fun arc(center: V2, radius: Double, start: Double, sweep: Double) = Segment(ARC, center = center, radius = radius, start = start, sweep = sweep)
        fun circle(center: V2, radius: Double) = Segment(CIRCLE, center = center, radius = radius)
        /** A smooth curve through [count] pool points starting at [first]. */
        fun spline(first: Int, count: Int) = Segment(SPLINE, start = first.toDouble(), sweep = count.toDouble())
    }
}

/** One OpenCascade shape. Immutable; freed when the last Kotlin reference goes. */
class BRep private constructor(val raw: Pointer) {
    @Suppress("unused") protected fun finalize() { runCatching { Kernel.lib.cad_free(raw) } }

    enum class Kind { EMPTY, SOLID, SHEET, WIRE, OTHER }
    val kind: Kind get() = when (Kernel.lib.cad_kind(raw)) { 0 -> Kind.EMPTY; 1 -> Kind.SOLID; 2 -> Kind.SHEET; 3 -> Kind.WIRE; else -> Kind.OTHER }
    val solidCount get() = Kernel.lib.cad_solid_count(raw)
    val faceCount get() = Kernel.lib.cad_face_count(raw)
    val edgeCount get() = Kernel.lib.cad_edge_count(raw)
    val vertexCount get() = Kernel.lib.cad_vertex_count(raw)
    /** Faces or shells with no solid: a surface body. */
    val isSurface get() = Kernel.lib.cad_is_surface(raw) != 0

    companion object {
        /** Wraps a result, or throws the kernel's message for a failure. */
        fun take(p: Pointer?, what: String): BRep {
            if (p == null) {
                val reason = Kernel.lib.cad_last_error() ?: ""
                throw CadError(reason.ifEmpty { "$what didn't work" })
            }
            return BRep(p)
        }
    }
}

@Structure.FieldOrder("origin", "xdir", "normal")
open class CadPlaneS : Structure() {
    @JvmField var origin = DoubleArray(3)
    @JvmField var xdir = DoubleArray(3)
    @JvmField var normal = DoubleArray(3)
}

@Structure.FieldOrder("kind", "a", "b", "center", "radius", "start", "sweep")
open class CadSegmentS : Structure() {
    @JvmField var kind = 0
    @JvmField var a = DoubleArray(2)
    @JvmField var b = DoubleArray(2)
    @JvmField var center = DoubleArray(2)
    @JvmField var radius = 0.0
    @JvmField var start = 0.0
    @JvmField var sweep = 0.0
}

@Structure.FieldOrder("centroid", "normal", "area", "planar", "cylindrical", "axis_origin", "axis_dir", "radius", "plane")
open class CadFaceInfoS : Structure() {
    @JvmField var centroid = DoubleArray(3)
    @JvmField var normal = DoubleArray(3)
    @JvmField var area = 0.0
    @JvmField var planar = 0
    @JvmField var cylindrical = 0
    @JvmField var axis_origin = DoubleArray(3)
    @JvmField var axis_dir = DoubleArray(3)
    @JvmField var radius = 0.0
    @JvmField var plane = CadPlaneS()
}

@Structure.FieldOrder("start", "end", "mid", "tangent", "length", "kind", "center", "axis", "radius", "closed", "seam")
open class CadEdgeInfoS : Structure() {
    @JvmField var start = DoubleArray(3)
    @JvmField var end = DoubleArray(3)
    @JvmField var mid = DoubleArray(3)
    @JvmField var tangent = DoubleArray(3)
    @JvmField var length = 0.0
    @JvmField var kind = 0
    @JvmField var center = DoubleArray(3)
    @JvmField var axis = DoubleArray(3)
    @JvmField var radius = 0.0
    @JvmField var closed = 0
    @JvmField var seam = 0
}

@Structure.FieldOrder("vertex_count", "triangle_count", "positions", "normals", "indices", "triangle_face", "edge_count", "edge_point_count", "edge_points", "edge_starts")
open class CadMeshS(p: Pointer? = null) : Structure(p) {
    @JvmField var vertex_count = 0
    @JvmField var triangle_count = 0
    @JvmField var positions: Pointer? = null
    @JvmField var normals: Pointer? = null
    @JvmField var indices: Pointer? = null
    @JvmField var triangle_face: Pointer? = null
    @JvmField var edge_count = 0
    @JvmField var edge_point_count = 0
    @JvmField var edge_points: Pointer? = null
    @JvmField var edge_starts: Pointer? = null
    init { if (p != null) read() }
}

@Structure.FieldOrder("visible_count", "hidden_count", "point_count", "points", "starts", "kinds")
open class CadDrawingS(p: Pointer? = null) : Structure(p) {
    @JvmField var visible_count = 0
    @JvmField var hidden_count = 0
    @JvmField var point_count = 0
    @JvmField var points: Pointer? = null
    @JvmField var starts: Pointer? = null
    @JvmField var kinds: Pointer? = null
    init { if (p != null) read() }
}

@Structure.FieldOrder("volume", "area", "center", "bbox_min", "bbox_max")
open class CadPropertiesS : Structure() {
    @JvmField var volume = 0.0
    @JvmField var area = 0.0
    @JvmField var center = DoubleArray(3)
    @JvmField var bbox_min = DoubleArray(3)
    @JvmField var bbox_max = DoubleArray(3)
}

@Suppress("FunctionName")
interface CadLib : Library {
    fun cad_last_error(): String?
    fun cad_free(s: Pointer)
    fun cad_copy(s: Pointer): Pointer?
    fun cad_kind(s: Pointer): Int
    fun cad_solid_count(s: Pointer): Int
    fun cad_fix(s: Pointer): Pointer?
    fun cad_face2(plane: CadPlaneS, segs: CadSegmentS?, loopSizes: IntArray, loopCount: Int, pool: DoubleArray, poolCount: Int): Pointer?
    fun cad_wire2(plane: CadPlaneS, segs: CadSegmentS?, count: Int, pool: DoubleArray, poolCount: Int): Pointer?
    fun cad_polyline_wire(points3: DoubleArray, count: Int, closed: Int): Pointer?
    fun cad_extrude(profile: Pointer, dir: DoubleArray, forward: Double, backward: Double, taper: Double): Pointer?
    fun cad_revolve(profile: Pointer, axisOrigin: DoubleArray, axisDir: DoubleArray, angle: Double): Pointer?
    fun cad_sweep(profile: Pointer, path: Pointer, frenet: Int): Pointer?
    fun cad_loft(profiles: Array<Pointer>, count: Int, solid: Int, ruled: Int): Pointer?
    fun cad_box(origin: DoubleArray, dx: Double, dy: Double, dz: Double): Pointer?
    fun cad_cylinder(origin: DoubleArray, dir: DoubleArray, radius: Double, height: Double): Pointer?
    fun cad_sphere(center: DoubleArray, radius: Double): Pointer?
    fun cad_cone(origin: DoubleArray, dir: DoubleArray, r1: Double, r2: Double, height: Double): Pointer?
    fun cad_torus(origin: DoubleArray, dir: DoubleArray, r1: Double, r2: Double): Pointer?
    fun cad_boolean(a: Pointer, b: Pointer, op: Int): Pointer?
    fun cad_compound(shapes: Array<Pointer>, count: Int): Pointer?
    fun cad_fillet(s: Pointer, edges: IntArray, count: Int, r1: Double, r2: Double): Pointer?
    fun cad_chamfer(s: Pointer, edges: IntArray, count: Int, d1: Double, d2: Double): Pointer?
    fun cad_shell(s: Pointer, faces: IntArray, count: Int, thickness: Double): Pointer?
    fun cad_coil(origin: DoubleArray, axis: DoubleArray, radius: Double, pitch: Double, height: Double, wireRadius: Double, leftHand: Int): Pointer?
    fun cad_rib(body: Pointer, wire: Pointer, plane: CadPlaneS, thickness: Double): Pointer?
    fun cad_thread(s: Pointer, face: Int, pitch: Double, depth: Double, length: Double, offset: Double, leftHand: Int, fromEnd: Int): Pointer?
    fun cad_draft(s: Pointer, faces: IntArray, count: Int, pull: DoubleArray, neutral: DoubleArray, angle: Double): Pointer?
    fun cad_offset_face(s: Pointer, face: Int, distance: Double): Pointer?
    fun cad_hole(s: Pointer, point: DoubleArray, dir: DoubleArray, diameter: Double, depth: Double, cbDiameter: Double, cbDepth: Double, csDiameter: Double, csAngle: Double, tipAngle: Double): Pointer?
    fun cad_hole_tool(point: DoubleArray, dir: DoubleArray, diameter: Double, depth: Double, throughLength: Double, cbDiameter: Double, cbDepth: Double, csDiameter: Double, csAngle: Double, tipAngle: Double): Pointer?
    fun cad_transform(s: Pointer, m: DoubleArray): Pointer?
    fun cad_mirror(s: Pointer, point: DoubleArray, normal: DoubleArray): Pointer?
    fun cad_scale(s: Pointer, center: DoubleArray, factor: Double): Pointer?
    fun cad_section_cut(s: Pointer, point: DoubleArray, normal: DoubleArray): Pointer?
    fun cad_section_curves(s: Pointer, point: DoubleArray, normal: DoubleArray): Pointer?
    fun cad_split(s: Pointer, point: DoubleArray, normal: DoubleArray): Pointer?
    fun cad_thicken(s: Pointer, thickness: Double): Pointer?
    fun cad_sew(shapes: Array<Pointer>, count: Int, tolerance: Double, makeSolid: Int): Pointer?
    fun cad_fill(shapes: Array<Pointer>, edges: IntArray, count: Int): Pointer?
    fun cad_is_surface(s: Pointer): Int
    fun cad_face_count(s: Pointer): Int
    fun cad_edge_count(s: Pointer): Int
    fun cad_vertex_count(s: Pointer): Int
    fun cad_face_info(s: Pointer, face: Int, out: CadFaceInfoS): Int
    fun cad_edge_info(s: Pointer, edge: Int, out: CadEdgeInfoS): Int
    fun cad_vertex_point(s: Pointer, vertex: Int, out: DoubleArray): Int
    fun cad_face_edges(s: Pointer, face: Int, out: IntArray, cap: Int): Int
    fun cad_sub_face(s: Pointer, face: Int): Pointer?
    fun cad_sub_edge(s: Pointer, edge: Int): Pointer?
    fun cad_point(p: DoubleArray): Pointer?
    fun cad_mesh(s: Pointer, linear: Double, angular: Double): Pointer?
    fun cad_mesh_free(m: Pointer)
    fun cad_hlr(s: Pointer, dir: DoubleArray, up: DoubleArray, deflection: Double, withHidden: Int): Pointer?
    fun cad_drawing_free(d: Pointer)
    fun cad_properties(s: Pointer, out: CadPropertiesS): Int
    fun cad_bounds(s: Pointer, lo: DoubleArray, hi: DoubleArray): Int
    fun cad_distance(a: Pointer, b: Pointer, p1: DoubleArray, p2: DoubleArray): Double
    fun cad_write_step(shapes: Array<Pointer>, names: Array<String>, count: Int, path: String): Int
    fun cad_read_step(path: String): Pointer?
    fun cad_write_stl(s: Pointer, path: String, deflection: Double): Int
    fun cad_read_brep(path: String): Pointer?
    fun cad_write_brep(s: Pointer, path: String): Int
}

object Kernel {
    private val loaded: Result<CadLib> by lazy { runCatching { Native.load("cadkernel", CadLib::class.java) } }
    internal val lib: CadLib get() = loaded.getOrElse { throw CadError("The CAD kernel isn't in this build") }
    /** False when this build has no kernel library, so the CAD tab can say so. */
    val available: Boolean get() = loaded.isSuccess
    val loadError: String? get() = loaded.exceptionOrNull()?.message

    private val thread = Executors.newSingleThreadExecutor { Thread(it, "cad-kernel").apply { isDaemon = true } }.asCoroutineDispatcher()

    /** Runs kernel work off the main thread, one job at a time. */
    suspend fun <T> run(work: () -> T): T = withContext(thread) { work() }

    private fun segs(list: List<Segment>): CadSegmentS? {
        if (list.isEmpty()) return null
        @Suppress("UNCHECKED_CAST")
        val arr = CadSegmentS().toArray(list.size) as Array<CadSegmentS>
        list.forEachIndexed { i, s ->
            arr[i].kind = s.kind; arr[i].a = doubleArrayOf(s.a.x, s.a.y); arr[i].b = doubleArrayOf(s.b.x, s.b.y)
            arr[i].center = doubleArrayOf(s.center.x, s.center.y); arr[i].radius = s.radius; arr[i].start = s.start; arr[i].sweep = s.sweep
            arr[i].write()
        }
        return arr[0]
    }
    private fun ptrs(shapes: List<BRep>) = shapes.map { it.raw }.toTypedArray()
    private fun err(what: String): Nothing = throw CadError(lib.cad_last_error()?.ifEmpty { null } ?: what)

    // Profiles

    fun face(frame: CadFrame, loops: List<List<Segment>>, pool: DoubleArray = DoubleArray(0)): BRep {
        val all = loops.flatten()
        if (all.isEmpty()) throw CadError("The profile is empty")
        val sizes = loops.map { it.size }.toIntArray()
        return BRep.take(lib.cad_face2(frame.c(), segs(all), sizes, sizes.size, pool, pool.size / 2), "Profile")
    }

    fun wire(frame: CadFrame, segments: List<Segment>, pool: DoubleArray = DoubleArray(0)): BRep {
        if (segments.isEmpty()) throw CadError("The path is empty")
        return BRep.take(lib.cad_wire2(frame.c(), segs(segments), segments.size, pool, pool.size / 2), "Path")
    }

    fun polyline(points: List<V3>, closed: Boolean): BRep =
        BRep.take(lib.cad_polyline_wire(points.flatMap { listOf(it.x, it.y, it.z) }.toDoubleArray(), points.size, if (closed) 1 else 0), "Path")

    // Solids

    fun extrude(profile: BRep, dir: V3, forward: Double, backward: Double, taper: Double) = BRep.take(lib.cad_extrude(profile.raw, dir.array, forward, backward, taper), "Extrude")
    fun revolve(profile: BRep, origin: V3, axis: V3, angle: Double) = BRep.take(lib.cad_revolve(profile.raw, origin.array, axis.array, angle), "Revolve")
    fun sweep(profile: BRep, path: BRep, frenet: Boolean) = BRep.take(lib.cad_sweep(profile.raw, path.raw, if (frenet) 1 else 0), "Sweep")
    fun loft(profiles: List<BRep>, solid: Boolean, ruled: Boolean) = BRep.take(lib.cad_loft(ptrs(profiles), profiles.size, if (solid) 1 else 0, if (ruled) 1 else 0), "Loft")
    fun box(origin: V3, size: V3) = BRep.take(lib.cad_box(origin.array, size.x, size.y, size.z), "Box")
    fun cylinder(origin: V3, axis: V3, radius: Double, height: Double) = BRep.take(lib.cad_cylinder(origin.array, axis.array, radius, height), "Cylinder")
    fun sphere(center: V3, radius: Double) = BRep.take(lib.cad_sphere(center.array, radius), "Sphere")
    fun cone(origin: V3, axis: V3, r1: Double, r2: Double, height: Double) = BRep.take(lib.cad_cone(origin.array, axis.array, r1, r2, height), "Cone")
    fun torus(origin: V3, axis: V3, major: Double, minor: Double) = BRep.take(lib.cad_torus(origin.array, axis.array, major, minor), "Torus")
    fun coil(origin: V3, axis: V3, radius: Double, pitch: Double, height: Double, wireRadius: Double, leftHand: Boolean) =
        BRep.take(lib.cad_coil(origin.array, axis.array, radius, pitch, height, wireRadius, if (leftHand) 1 else 0), "Coil")

    // Modifiers

    enum class BoolOp(val code: Int) { FUSE(0), CUT(1), COMMON(2) }

    fun boolean(a: BRep, b: BRep, op: BoolOp) = BRep.take(lib.cad_boolean(a.raw, b.raw, op.code), "Combine")
    fun compound(shapes: List<BRep>) = BRep.take(lib.cad_compound(ptrs(shapes), shapes.size), "Group")
    fun fillet(s: BRep, edges: List<Int>, r1: Double, r2: Double) = BRep.take(lib.cad_fillet(s.raw, edges.toIntArray(), edges.size, r1, r2), "Fillet")
    fun chamfer(s: BRep, edges: List<Int>, d1: Double, d2: Double) = BRep.take(lib.cad_chamfer(s.raw, edges.toIntArray(), edges.size, d1, d2), "Chamfer")
    fun rib(body: BRep, wire: BRep, frame: CadFrame, thickness: Double) = BRep.take(lib.cad_rib(body.raw, wire.raw, frame.c(), thickness), "Rib")
    fun thread(s: BRep, face: Int, pitch: Double, depth: Double, length: Double, offset: Double, leftHand: Boolean, fromEnd: Boolean) =
        BRep.take(lib.cad_thread(s.raw, face, pitch, depth, length, offset, if (leftHand) 1 else 0, if (fromEnd) 1 else 0), "Thread")
    fun draft(s: BRep, faces: List<Int>, pull: V3, neutral: V3, angle: Double) = BRep.take(lib.cad_draft(s.raw, faces.toIntArray(), faces.size, pull.array, neutral.array, angle), "Draft")
    fun shell(s: BRep, faces: List<Int>, thickness: Double) = BRep.take(lib.cad_shell(s.raw, faces.toIntArray(), faces.size, thickness), "Shell")
    fun offsetFace(s: BRep, face: Int, distance: Double) = BRep.take(lib.cad_offset_face(s.raw, face, distance), "Push/pull")

    data class HoleSpec(
        val diameter: Double,
        /** 0 or less goes all the way through. */
        val depth: Double,
        val cbDiameter: Double = 0.0, val cbDepth: Double = 0.0,
        val csDiameter: Double = 0.0, val csAngle: Double = 0.0,
        val tipAngle: Double = 0.0,
    )

    fun holeTool(p: V3, dir: V3, h: HoleSpec, throughLength: Double) =
        BRep.take(lib.cad_hole_tool(p.array, dir.array, h.diameter, h.depth, throughLength, h.cbDiameter, h.cbDepth, h.csDiameter, h.csAngle, h.tipAngle), "Hole")

    /** Row-major 3×4: rotation and scale, then translation in the last column. */
    fun transform(s: BRep, m: DoubleArray): BRep { require(m.size == 12); return BRep.take(lib.cad_transform(s.raw, m), "Move") }
    fun mirror(s: BRep, point: V3, normal: V3) = BRep.take(lib.cad_mirror(s.raw, point.array, normal.array), "Mirror")
    fun scale(s: BRep, center: V3, factor: Double) = BRep.take(lib.cad_scale(s.raw, center.array, factor), "Scale")
    fun sectionCut(s: BRep, point: V3, normal: V3) = BRep.take(lib.cad_section_cut(s.raw, point.array, normal.array), "Section")
    fun sectionCurves(s: BRep, point: V3, normal: V3) = BRep.take(lib.cad_section_curves(s.raw, point.array, normal.array), "Section")
    fun split(s: BRep, point: V3, normal: V3) = BRep.take(lib.cad_split(s.raw, point.array, normal.array), "Split")
    fun thicken(s: BRep, thickness: Double) = BRep.take(lib.cad_thicken(s.raw, thickness), "Thicken")
    fun sew(shapes: List<BRep>, tolerance: Double, solid: Boolean) = BRep.take(lib.cad_sew(ptrs(shapes), shapes.size, tolerance, if (solid) 1 else 0), "Sew")
    fun fill(edges: List<Pair<BRep, Int>>) = BRep.take(lib.cad_fill(edges.map { it.first.raw }.toTypedArray(), edges.map { it.second }.toIntArray(), edges.size), "Patch")
    fun fix(s: BRep) = BRep.take(lib.cad_fix(s.raw), "Repair")
    fun copy(s: BRep) = BRep.take(lib.cad_copy(s.raw), "Copy")

    // Topology

    fun faceInfo(s: BRep, face: Int): FaceInfo? {
        val i = CadFaceInfoS()
        if (lib.cad_face_info(s.raw, face, i) == 0) return null
        i.read()
        val frame = CadFrame(V3.of(i.plane.origin), V3.of(i.plane.xdir), V3.of(i.plane.normal))
        return FaceInfo(V3.of(i.centroid), V3.of(i.normal), i.area, i.planar != 0, i.cylindrical != 0, V3.of(i.axis_origin), V3.of(i.axis_dir), i.radius, frame)
    }

    fun edgeInfo(s: BRep, edge: Int): EdgeInfo? {
        val i = CadEdgeInfoS()
        if (lib.cad_edge_info(s.raw, edge, i) == 0) return null
        i.read()
        return EdgeInfo(V3.of(i.start), V3.of(i.end), V3.of(i.mid), V3.of(i.tangent), i.length, i.kind, V3.of(i.center), V3.of(i.axis), i.radius, i.closed != 0, i.seam != 0)
    }

    fun vertex(s: BRep, v: Int): V3? { val p = DoubleArray(3); return if (lib.cad_vertex_point(s.raw, v, p) != 0) V3.of(p) else null }

    fun faceEdges(s: BRep, face: Int): List<Int> {
        val out = IntArray(512)
        val n = lib.cad_face_edges(s.raw, face, out, out.size)
        return out.take(n.coerceIn(0, out.size))
    }

    fun subFace(s: BRep, face: Int) = BRep.take(lib.cad_sub_face(s.raw, face), "Face")
    fun subEdge(s: BRep, edge: Int) = BRep.take(lib.cad_sub_edge(s.raw, edge), "Edge")
    fun point(p: V3) = BRep.take(lib.cad_point(p.array), "Point")

    // Mesh and measurement

    fun mesh(s: BRep, linear: Double, angular: Double = 0.35): KernelMesh {
        val ptr = lib.cad_mesh(s.raw, linear, angular) ?: err("Couldn't draw the shape")
        try {
            val c = CadMeshS(ptr)
            val nv = c.vertex_count * 3
            val nt = c.triangle_count
            val ne = c.edge_count
            return KernelMesh(
                positions = if (nv > 0) c.positions!!.getFloatArray(0, nv) else FloatArray(0),
                normals = if (nv > 0) c.normals!!.getFloatArray(0, nv) else FloatArray(0),
                indices = if (nt > 0) c.indices!!.getIntArray(0, nt * 3) else IntArray(0),
                triangleFace = if (nt > 0) c.triangle_face!!.getIntArray(0, nt) else IntArray(0),
                edgePoints = if (ne > 0) c.edge_points!!.getFloatArray(0, c.edge_point_count * 3) else FloatArray(0),
                edgeStarts = if (ne > 0) c.edge_starts!!.getIntArray(0, ne + 1) else intArrayOf(0),
            )
        } finally { lib.cad_mesh_free(ptr) }
    }

    fun hlr(s: BRep, dir: V3, up: V3, deflection: Double, withHidden: Boolean): KernelDrawing {
        val ptr = lib.cad_hlr(s.raw, dir.array, up.array, deflection, if (withHidden) 1 else 0) ?: err("Couldn't project the views")
        try {
            val d = CadDrawingS(ptr)
            val n = d.visible_count + d.hidden_count
            return KernelDrawing(d.visible_count, d.hidden_count,
                if (d.point_count > 0) d.points!!.getDoubleArray(0, d.point_count * 2) else DoubleArray(0),
                if (n > 0) d.starts!!.getIntArray(0, n + 1) else intArrayOf(0),
                if (n > 0) d.kinds!!.getIntArray(0, n) else IntArray(0))
        } finally { lib.cad_drawing_free(ptr) }
    }

    fun properties(s: BRep): MassProperties? {
        val p = CadPropertiesS()
        if (lib.cad_properties(s.raw, p) == 0) return null
        p.read()
        return MassProperties(p.volume, p.area, V3.of(p.center), V3.of(p.bbox_min), V3.of(p.bbox_max))
    }

    /** The bounding box alone, cheap enough to call after every feature. */
    fun bounds(s: BRep): Pair<V3, V3>? {
        val lo = DoubleArray(3); val hi = DoubleArray(3)
        return if (lib.cad_bounds(s.raw, lo, hi) != 0) V3.of(lo) to V3.of(hi) else null
    }

    /** The shortest distance between two shapes and where it is. */
    fun distance(a: BRep, b: BRep): Triple<Double, V3, V3>? {
        val p1 = DoubleArray(3); val p2 = DoubleArray(3)
        val d = lib.cad_distance(a.raw, b.raw, p1, p2)
        return if (d >= 0 && d.isFinite()) Triple(d, V3.of(p1), V3.of(p2)) else null
    }

    // Files

    fun writeStep(shapes: List<BRep>, names: List<String>, file: File) {
        if (lib.cad_write_step(ptrs(shapes), names.toTypedArray(), shapes.size, file.path) == 0) err("Couldn't write the STEP file")
    }
    fun readStep(file: File) = BRep.take(lib.cad_read_step(file.path), "STEP import")
    fun writeStl(s: BRep, file: File, deflection: Double) { if (lib.cad_write_stl(s.raw, file.path, deflection) == 0) err("Couldn't write the STL file") }
    fun writeBRep(s: BRep, file: File) { if (lib.cad_write_brep(s.raw, file.path) == 0) err("Couldn't save the shape") }
    fun readBRep(file: File) = BRep.take(lib.cad_read_brep(file.path), "Open")
}
