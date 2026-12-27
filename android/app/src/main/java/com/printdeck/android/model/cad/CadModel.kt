package com.printdeck.android.model.cad

import kotlinx.serialization.KSerializer
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.builtins.DoubleArraySerializer
import kotlinx.serialization.descriptors.SerialDescriptor
import kotlinx.serialization.encoding.Decoder
import kotlinx.serialization.encoding.Encoder
import kotlinx.serialization.json.Json
import java.util.UUID
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.sqrt

// The CAD document, as the iPad's CadModel.swift: an ordered feature history
// that the rebuild replays from the top. A document saves as one JSON file.

val CadJson = Json { ignoreUnknownKeys = true; encodeDefaults = true; explicitNulls = false; classDiscriminator = "type" }

fun newId(): String = UUID.randomUUID().toString()

/** Points save as [x, y, z], as the iPad's SIMD3. */
object V3Serializer : KSerializer<V3> {
    private val d = DoubleArraySerializer()
    override val descriptor: SerialDescriptor = d.descriptor
    override fun serialize(encoder: Encoder, value: V3) = d.serialize(encoder, value.array)
    override fun deserialize(decoder: Decoder): V3 = d.deserialize(decoder).let { V3(it.getOrElse(0) { 0.0 }, it.getOrElse(1) { 0.0 }, it.getOrElse(2) { 0.0 }) }
}

object V2Serializer : KSerializer<V2> {
    private val d = DoubleArraySerializer()
    override val descriptor: SerialDescriptor = d.descriptor
    override fun serialize(encoder: Encoder, value: V2) = d.serialize(encoder, doubleArrayOf(value.x, value.y))
    override fun deserialize(decoder: Decoder): V2 = d.deserialize(decoder).let { V2(it.getOrElse(0) { 0.0 }, it.getOrElse(1) { 0.0 }) }
}

typealias SV3 = @Serializable(with = V3Serializer::class) V3
typealias SV2 = @Serializable(with = V2Serializer::class) V2

// MARK: Sketch data (same JSON as the Rust p1s-cad crate)

@Serializable data class SketchPoint(val x: Double, val y: Double) {
    val v get() = V2(x, y)
    companion object { fun of(v: V2) = SketchPoint(v.x, v.y) }
}

@Serializable data class SketchEntity(
    val kind: Kind,
    val a: Int? = null, val b: Int? = null, val center: Int? = null, val radius: Double? = null,
    val start: Int? = null, val end: Int? = null,
    /** A spline's fit points, in order. It passes through every one. */
    val fit: List<Int>? = null,
    val closed: Boolean? = null,
    val construction: Boolean = false,
) {
    @Serializable enum class Kind { @SerialName("line") LINE, @SerialName("circle") CIRCLE, @SerialName("arc") ARC, @SerialName("spline") SPLINE }

    val points: List<Int> get() = when (kind) {
        Kind.LINE -> listOfNotNull(a, b)
        Kind.CIRCLE -> listOfNotNull(center)
        Kind.ARC -> listOfNotNull(center, start, end)
        Kind.SPLINE -> fit ?: emptyList()
    }

    /** Point indices shifted down after [removed] was deleted. */
    fun renumbered(removed: Int): SketchEntity {
        fun f(i: Int?) = i?.let { if (it > removed) it - 1 else it }
        return copy(a = f(a), b = f(b), center = f(center), start = f(start), end = f(end), fit = fit?.map { if (it > removed) it - 1 else it })
    }

    companion object {
        fun line(a: Int, b: Int, construction: Boolean = false) = SketchEntity(Kind.LINE, a = a, b = b, construction = construction)
        fun circle(center: Int, radius: Double, construction: Boolean = false) = SketchEntity(Kind.CIRCLE, center = center, radius = radius, construction = construction)
        /** Counter-clockwise from start to end. */
        fun arc(center: Int, start: Int, end: Int, construction: Boolean = false) = SketchEntity(Kind.ARC, center = center, start = start, end = end, construction = construction)
        fun spline(fit: List<Int>, closed: Boolean = false, construction: Boolean = false) = SketchEntity(Kind.SPLINE, fit = fit, closed = if (closed) true else null, construction = construction)
    }
}

@Serializable data class SketchConstraint(
    val kind: Kind,
    val p: Int? = null, val q: Int? = null,
    val line: Int? = null, val circle: Int? = null, val a: Int? = null, val b: Int? = null,
    val x: Double? = null, val y: Double? = null,
    /** Millimetres, or radians for angle. */
    val value: Double? = null,
    /** A parameter expression that sets value (degrees for angles). */
    val expression: String? = null,
) {
    @Serializable enum class Kind(val title: String) {
        @SerialName("coincident") COINCIDENT("Coincident"), @SerialName("fixed") FIXED("Fixed"),
        @SerialName("horizontal") HORIZONTAL("Horizontal"), @SerialName("vertical") VERTICAL("Vertical"),
        @SerialName("horizontalPoints") HORIZONTAL_POINTS("Horizontal"), @SerialName("verticalPoints") VERTICAL_POINTS("Vertical"),
        @SerialName("parallel") PARALLEL("Parallel"), @SerialName("perpendicular") PERPENDICULAR("Perpendicular"),
        @SerialName("tangent") TANGENT("Tangent"), @SerialName("equal") EQUAL("Equal"), @SerialName("collinear") COLLINEAR("Collinear"),
        @SerialName("concentric") CONCENTRIC("Concentric"), @SerialName("pointOnLine") POINT_ON_LINE("Point on line"),
        @SerialName("pointOnCircle") POINT_ON_CIRCLE("Point on circle"), @SerialName("midpoint") MIDPOINT("Midpoint"),
        @SerialName("symmetric") SYMMETRIC("Symmetric"), @SerialName("distance") DISTANCE("Distance"),
        @SerialName("horizontalDistance") HORIZONTAL_DISTANCE("Horizontal distance"), @SerialName("verticalDistance") VERTICAL_DISTANCE("Vertical distance"),
        @SerialName("pointLineDistance") POINT_LINE_DISTANCE("Distance to line"), @SerialName("length") LENGTH("Length"),
        @SerialName("radius") RADIUS("Radius"), @SerialName("diameter") DIAMETER("Diameter"), @SerialName("angle") ANGLE("Angle");

        val isDimension get() = this in setOf(DISTANCE, HORIZONTAL_DISTANCE, VERTICAL_DISTANCE, POINT_LINE_DISTANCE, LENGTH, RADIUS, DIAMETER, ANGLE)
    }

    val entities: List<Int> get() = listOfNotNull(line, circle, a, b)
    val pointRefs: List<Int> get() = listOfNotNull(p, q)
}

@Serializable data class SketchData(
    val points: List<SketchPoint> = listOf(SketchPoint(0.0, 0.0)),
    val entities: List<SketchEntity> = emptyList(),
    val constraints: List<SketchConstraint> = emptyList(),
) {
    fun addPoint(p: V2): Pair<SketchData, Int> = copy(points = points + SketchPoint.of(p)) to points.size

    /** Removes curves (and constraints on them), then points no curve uses. */
    fun remove(removed: Set<Int>, removedPoints: Set<Int> = emptySet()): SketchData {
        if (removed.isEmpty() && removedPoints.isEmpty()) return this
        val keep = entities.indices.filter { it !in removed }
        val map = keep.withIndex().associate { (n, old) -> old to n }
        var ents = keep.map { entities[it] }
        var cons = constraints.mapNotNull { c ->
            fun m(e: Int?): Int? = e?.let { map[it] ?: -1 }
            val l = m(c.line); val ci = m(c.circle); val a = m(c.a); val b = m(c.b)
            if (listOf(l, ci, a, b).any { it == -1 }) null else c.copy(line = l, circle = ci, a = a, b = b)
        }
        var pts = points
        val used = ents.flatMap { it.points }.toSet()
        val drop = (removedPoints - 0).toMutableSet()
        for (i in pts.indices.drop(1)) {
            if (i in used) continue
            val inConstraint = cons.any { i in it.pointRefs && it.kind != SketchConstraint.Kind.COINCIDENT && it.kind != SketchConstraint.Kind.FIXED }
            if (!inConstraint || i in removedPoints) drop += i
        }
        for (i in drop.sortedDescending()) {
            if (i >= pts.size || i in used) continue
            pts = pts.toMutableList().also { it.removeAt(i) }
            ents = ents.map { it.renumbered(i) }
            cons = cons.mapNotNull { c ->
                if (c.p == i || c.q == i) null
                else c.copy(p = c.p?.let { if (it > i) it - 1 else it }, q = c.q?.let { if (it > i) it - 1 else it })
            }
        }
        return SketchData(pts, ents, cons)
    }

    /** The drawn curve of a spline entity. */
    fun splineSamples(e: SketchEntity): List<V2> {
        val fit = (e.fit ?: emptyList()).mapNotNull { points.getOrNull(it)?.v }
        return SplineCurve.samples(fit, e.closed ?: false)
    }
}

// MARK: Solver output

@Serializable data class SolveReport(
    val status: Status,
    val dof: Int = 0,
    val maxResidual: Double = 0.0,
    val iterations: Int = 0,
    val failing: List<Int> = emptyList(),
    val redundant: List<Int> = emptyList(),
    val pointDefined: List<Boolean> = emptyList(),
    val entityDefined: List<Boolean> = emptyList(),
    val message: String? = null,
) {
    @Serializable enum class Status { @SerialName("solved") SOLVED, @SerialName("conflict") CONFLICT, @SerialName("invalid") INVALID }
}

/** A boundary piece of a region, as the Rust side writes it. */
@Serializable data class ProfileSegment(
    val kind: Kind,
    val a: List<Double>? = null, val b: List<Double>? = null, val center: List<Double>? = null,
    val radius: Double? = null, val start: Double? = null, val sweep: Double? = null,
    /** A spline piece, as a dense run of points along the curve. */
    val points: List<List<Double>>? = null,
) {
    @Serializable enum class Kind { @SerialName("line") LINE, @SerialName("arc") ARC, @SerialName("circle") CIRCLE, @SerialName("spline") SPLINE }

    val splinePoints: List<V2> get() = (points ?: emptyList()).mapNotNull { if (it.size >= 2) V2(it[0], it[1]) else null }

    /** The kernel segment. A spline's points go into [pool], which the segment indexes. */
    fun segment(pool: MutableList<Double>): Segment {
        fun v(x: List<Double>?) = V2(x?.getOrNull(0) ?: 0.0, x?.getOrNull(1) ?: 0.0)
        return when (kind) {
            Kind.LINE -> Segment.line(v(a), v(b))
            Kind.ARC -> Segment.arc(v(center), radius ?: 0.0, start ?: 0.0, sweep ?: 0.0)
            Kind.CIRCLE -> Segment.circle(v(center), radius ?: 0.0)
            Kind.SPLINE -> {
                val pts = splinePoints
                val first = pool.size / 2
                pts.forEach { pool += it.x; pool += it.y }
                Segment.spline(first, pts.size)
            }
        }
    }
}

/** Loops of segments with the point pool their spline pieces use. */
class KernelProfile(loops: List<List<ProfileSegment>>) {
    val loops: List<List<Segment>>
    val pool: DoubleArray
    init {
        val p = mutableListOf<Double>()
        this.loops = loops.map { loop -> loop.map { it.segment(p) } }
        pool = p.toDoubleArray()
    }
    constructor(region: SketchRegion) : this(listOf(region.outer.segments) + region.holes.map { it.segments })
}

@Serializable data class ProfileLoop(val segments: List<ProfileSegment>, val area: Double = 0.0, val outline: List<List<Double>> = emptyList())

@Serializable data class SketchRegion(val outer: ProfileLoop, val holes: List<ProfileLoop> = emptyList(), val area: Double = 0.0, val label: List<Double> = emptyList()) {
    val labelPoint get() = V2(label.getOrElse(0) { 0.0 }, label.getOrElse(1) { 0.0 })

    fun contains(p: V2): Boolean {
        fun inside(poly: List<List<Double>>): Boolean {
            var r = false
            var j = poly.size - 1
            for (i in poly.indices) {
                val a = poly[i]; val b = poly[j]
                if (a.size >= 2 && b.size >= 2 && (a[1] > p.y) != (b[1] > p.y)) {
                    val x = a[0] + (p.y - a[1]) / (b[1] - a[1]) * (b[0] - a[0])
                    if (p.x < x) r = !r
                }
                j = i
            }
            return r
        }
        return inside(outer.outline) && holes.none { inside(it.outline) }
    }
}

@Serializable data class SolveResult(val sketch: SketchData, val report: SolveReport, val regions: List<SketchRegion> = emptyList(), val chain: List<ProfileSegment>? = null)

object SketchSolver {
    /** Solves a sketch (and moves a dragged point first, if any). */
    fun solve(sketch: SketchData, drag: Pair<Int, V2>? = null): SolveResult {
        val json = CadJson.encodeToString(SketchData.serializer(), sketch)
        val d = drag?.let { uniffi.p1s_ffi.CadDrag(it.first.toUInt(), it.second.x, it.second.y) }
        val out = uniffi.p1s_ffi.cadSolveSketch(json, d)
        val result = CadJson.decodeFromString(SolveResult.serializer(), out)
        // The solver doesn't know about expressions; put them back.
        if (result.sketch.constraints.size == sketch.constraints.size && sketch.constraints.any { it.expression != null }) {
            val cons = result.sketch.constraints.mapIndexed { i, c -> sketch.constraints[i].expression?.let { c.copy(expression = it) } ?: c }
            return result.copy(sketch = result.sketch.copy(constraints = cons))
        }
        return result
    }
}

// MARK: References to geometry made by earlier features

/** A face found again after a rebuild by where it is, not by its number, so it survives edits above it. */
@Serializable data class FaceRef(val body: Int, val centroid: SV3, val normal: SV3, val area: Double)

@Serializable data class EdgeRef(val body: Int, val mid: SV3, val tangent: SV3, val length: Double)

/** Where a sketch sits. */
@Serializable data class PlaneRef(val base: PlaneBase = PlaneBase.XY, val offset: Double = 0.0, val flip: Boolean = false) {
    val title: String get() {
        val name = when (base) {
            PlaneBase.XY -> "Top plane"; PlaneBase.XZ -> "Front plane"; PlaneBase.YZ -> "Right plane"
            is PlaneBase.Face -> "Face"; is PlaneBase.Datum -> "Construction plane"
        }
        return if (abs(offset) > 1e-9) "$name, offset ${CadFormat.mm(offset)}" else name
    }
}

@Serializable sealed class PlaneBase {
    @Serializable @SerialName("xy") data object XY : PlaneBase()
    @Serializable @SerialName("xz") data object XZ : PlaneBase()
    @Serializable @SerialName("yz") data object YZ : PlaneBase()
    @Serializable @SerialName("face") data class Face(val face: FaceRef) : PlaneBase()
    /** A construction plane feature. */
    @Serializable @SerialName("datum") data class Datum(val id: String) : PlaneBase()
}

/** An axis for revolves, circular patterns and moves. */
@Serializable sealed class AxisRef {
    @Serializable @SerialName("x") data object X : AxisRef()
    @Serializable @SerialName("y") data object Y : AxisRef()
    @Serializable @SerialName("z") data object Z : AxisRef()
    /** A line in a sketch, by entity index. */
    @Serializable @SerialName("sketchLine") data class SketchLine(val sketch: String, val entity: Int) : AxisRef()
    @Serializable @SerialName("sketchX") data class SketchX(val sketch: String) : AxisRef()
    @Serializable @SerialName("sketchY") data class SketchY(val sketch: String) : AxisRef()
    @Serializable @SerialName("edge") data class Edge(val edge: EdgeRef) : AxisRef()

    val title: String get() = when (this) {
        X -> "X axis"; Y -> "Y axis"; Z -> "Z axis"; is SketchLine -> "Sketch line"
        is SketchX -> "Sketch X axis"; is SketchY -> "Sketch Y axis"; is Edge -> "Edge"
    }
}

/** Closed regions of a sketch, found again by a point inside each. */
@Serializable data class ProfileRef(val sketch: String, val points: List<SV2> = emptyList()) {
    val isEmpty get() = points.isEmpty()
}

// MARK: Features

@Serializable enum class BodyOp(val title: String) {
    @SerialName("newBody") NEW_BODY("New body"), @SerialName("join") JOIN("Join"), @SerialName("cut") CUT("Cut"), @SerialName("intersect") INTERSECT("Intersect")
}

@Serializable enum class ExtentKind(val title: String) {
    @SerialName("blind") BLIND("One side"), @SerialName("symmetric") SYMMETRIC("Symmetric"),
    @SerialName("twoSides") TWO_SIDES("Two sides"), @SerialName("throughAll") THROUGH_ALL("Through all")
}

@Serializable enum class HoleKind(val title: String) { @SerialName("simple") SIMPLE("Simple"), @SerialName("counterbore") COUNTERBORE("Counterbore"), @SerialName("countersink") COUNTERSINK("Countersink") }
@Serializable enum class PatternKind(val title: String) { @SerialName("linear") LINEAR("Rectangular"), @SerialName("circular") CIRCULAR("Circular") }
@Serializable enum class PrimitiveKind(val title: String) {
    @SerialName("box") BOX("Box"), @SerialName("cylinder") CYLINDER("Cylinder"), @SerialName("sphere") SPHERE("Sphere"),
    @SerialName("cone") CONE("Cone"), @SerialName("torus") TORUS("Torus"), @SerialName("coil") COIL("Coil")
}
@Serializable enum class DatumKind(val title: String) { @SerialName("offset") OFFSET("Offset"), @SerialName("angle") ANGLE("At an angle"), @SerialName("midplane") MIDPLANE("Midplane") }
@Serializable enum class SurfaceKind(val title: String) { @SerialName("extrude") EXTRUDE("Extrude"), @SerialName("revolve") REVOLVE("Revolve"), @SerialName("loft") LOFT("Loft") }

@Serializable enum class JointKind(val title: String) {
    @SerialName("rigid") RIGID("Rigid"), @SerialName("revolute") REVOLUTE("Revolute"), @SerialName("slider") SLIDER("Slider"),
    @SerialName("cylindrical") CYLINDRICAL("Cylindrical"), @SerialName("planar") PLANAR("Planar"), @SerialName("ball") BALL("Ball");
    /** The number this joint is usually driven by: an angle or a distance. */
    val drivesAngle get() = this == REVOLUTE || this == CYLINDRICAL || this == BALL
    val drivesDistance get() = this == SLIDER || this == CYLINDRICAL || this == PLANAR
}
@Serializable enum class JointAxis { @SerialName("x") X, @SerialName("y") Y, @SerialName("z") Z }

/** Where a joint attaches on a body: a flat or round face, or a straight or round edge. */
@Serializable data class JointOrigin(val face: FaceRef? = null, val edge: EdgeRef? = null) { val isSet get() = face != null || edge != null }

/** A flange along one straight edge of a sheet metal base plate. */
@Serializable data class SheetFlange(
    val id: String = newId(),
    /** The middle of the edge it stands on, in sketch coordinates. */
    val at: SV2,
    val length: Double = 10.0,
    /** Degrees from flat; 90 is a right-angle flange. */
    val angle: Double = 90.0,
    val down: Boolean = false,
    val inset: Double = 0.0,
)

@Serializable sealed class FeatureKind {
    @Serializable @SerialName("sketch") data class Sketch(val plane: PlaneRef, val sketch: SketchData) : FeatureKind()
    @Serializable @SerialName("extrude") data class Extrude(
        val profile: ProfileRef, val extent: ExtentKind = ExtentKind.BLIND, val distance: Double = 10.0, val distance2: Double = 5.0,
        /** Degrees; positive leans the sides inward. */
        val taper: Double = 0.0, val flip: Boolean = false, val op: BodyOp = BodyOp.NEW_BODY,
    ) : FeatureKind()
    @Serializable @SerialName("revolve") data class Revolve(
        val profile: ProfileRef, val axis: AxisRef, val angle: Double = 360.0, val symmetric: Boolean = false, val flip: Boolean = false, val op: BodyOp = BodyOp.NEW_BODY,
    ) : FeatureKind()
    @Serializable @SerialName("sweep") data class Sweep(val profile: ProfileRef, val path: String? = null, val frenet: Boolean = false, val op: BodyOp = BodyOp.NEW_BODY) : FeatureKind()
    @Serializable @SerialName("loft") data class Loft(val profiles: List<ProfileRef> = emptyList(), val ruled: Boolean = false, val op: BodyOp = BodyOp.NEW_BODY) : FeatureKind()
    @Serializable @SerialName("fillet") data class Fillet(val edges: List<EdgeRef> = emptyList(), val radius: Double = 2.0, val radius2: Double = 0.0) : FeatureKind()
    @Serializable @SerialName("chamfer") data class Chamfer(val edges: List<EdgeRef> = emptyList(), val distance: Double = 1.0, val distance2: Double = 0.0) : FeatureKind()
    @Serializable @SerialName("shell") data class Shell(val faces: List<FaceRef> = emptyList(), val body: Int = 0, val thickness: Double = 2.0) : FeatureKind()
    @Serializable @SerialName("draft") data class Draft(val faces: List<FaceRef> = emptyList(), val body: Int = 0, val plane: PlaneRef = PlaneRef(), val angle: Double = 3.0, val flip: Boolean = false) : FeatureKind()
    @Serializable @SerialName("thread") data class Thread(
        val face: FaceRef? = null, val pitch: Double = 1.5, val depth: Double = 0.0, val length: Double = 0.0, val offset: Double = 0.0,
        val leftHand: Boolean = false, val fromEnd: Boolean = false, val diameter: Double? = null,
    ) : FeatureKind()
    @Serializable @SerialName("rib") data class Rib(val sketch: String? = null, val thickness: Double = 3.0) : FeatureKind()
    @Serializable @SerialName("hole") data class Hole(
        val face: FaceRef? = null, val points: List<SV3> = emptyList(), val direction: SV3 = V3(0.0, 0.0, -1.0), val kind: HoleKind = HoleKind.SIMPLE,
        val diameter: Double = 5.0, val depth: Double = 10.0, val cbDiameter: Double = 9.0, val cbDepth: Double = 5.0,
        val csDiameter: Double = 10.0, val csAngle: Double = 90.0, val tipAngle: Double = 118.0,
    ) : FeatureKind()
    @Serializable @SerialName("pattern") data class Pattern(
        val kind: PatternKind = PatternKind.LINEAR, val features: List<String> = emptyList(), val bodies: List<Int> = emptyList(),
        val direction: AxisRef = AxisRef.X, val count: Int = 3, val spacing: Double = 20.0,
        val direction2: AxisRef? = null, val count2: Int = 1, val spacing2: Double = 20.0,
        val axis: AxisRef = AxisRef.Z, val circularCount: Int = 6, val angle: Double = 360.0,
    ) : FeatureKind()
    @Serializable @SerialName("mirror") data class Mirror(val features: List<String> = emptyList(), val bodies: List<Int> = emptyList(), val plane: PlaneRef = PlaneRef(PlaneBase.YZ)) : FeatureKind()
    @Serializable @SerialName("pushPull") data class PushPull(val face: FaceRef? = null, val distance: Double = 5.0) : FeatureKind()
    @Serializable @SerialName("primitive") data class Primitive(
        val kind: PrimitiveKind = PrimitiveKind.BOX, val position: SV3 = V3.ZERO, val size: SV3 = V3(20.0, 20.0, 20.0),
        val radius: Double = 10.0, val radius2: Double = 3.0, val height: Double = 20.0, val op: BodyOp = BodyOp.NEW_BODY,
        val pitch: Double? = null, val leftHand: Boolean? = null,
    ) : FeatureKind() { val coilPitch get() = pitch ?: 5.0; val coilLeftHand get() = leftHand ?: false }
    @Serializable @SerialName("combine") data class Combine(val target: Int = 0, val tools: List<Int> = emptyList(), val op: BodyOp = BodyOp.JOIN, val keepTools: Boolean = false) : FeatureKind()
    @Serializable @SerialName("split") data class Split(val body: Int = 0, val plane: PlaneRef = PlaneRef()) : FeatureKind()
    @Serializable @SerialName("move") data class Move(
        val bodies: List<Int> = emptyList(), val translation: SV3 = V3.ZERO, val axis: AxisRef = AxisRef.Z,
        /** Degrees about axis through the origin. */
        val angle: Double = 0.0, val scale: Double = 1.0, val copy: Boolean = false,
    ) : FeatureKind()
    @Serializable @SerialName("importSTEP") data class ImportStep(val name: String, /** The STEP file as it was imported, base64. */ val data: String) : FeatureKind()
    @Serializable @SerialName("plane") data class Plane(
        val kind: DatumKind = DatumKind.OFFSET, val base: PlaneRef = PlaneRef(PlaneBase.XY, 20.0), val axis: AxisRef = AxisRef.X,
        val angle: Double = 45.0, val faces: List<FaceRef> = emptyList(),
    ) : FeatureKind()
    @Serializable @SerialName("joint") data class Joint(
        val kind: JointKind = JointKind.RIGID, val moving: JointOrigin = JointOrigin(), val fixed: JointOrigin = JointOrigin(),
        val axis: JointAxis = JointAxis.Z, val angle: Double = 0.0, val pitch: Double = 0.0, val roll: Double = 0.0,
        val distance: Double = 0.0, val distance2: Double = 0.0, val offset: Double = 0.0, val flip: Boolean = false,
        val minimum: Double? = null, val maximum: Double? = null,
    ) : FeatureKind()
    @Serializable @SerialName("sheetMetal") data class SheetMetal(
        val profile: ProfileRef, val thickness: Double = 1.5, val bendRadius: Double = 1.5, val kFactor: Double = 0.44,
        val flanges: List<SheetFlange> = emptyList(), val flip: Boolean = false, val flat: Boolean = false,
    ) : FeatureKind()
    @Serializable @SerialName("surface") data class Surface(
        val kind: SurfaceKind = SurfaceKind.EXTRUDE, val sketches: List<String> = emptyList(), val distance: Double = 10.0,
        val symmetric: Boolean = false, val flip: Boolean = false, val axis: AxisRef = AxisRef.Z, val angle: Double = 360.0, val ruled: Boolean = false,
    ) : FeatureKind()
    @Serializable @SerialName("patch") data class Patch(val edges: List<EdgeRef> = emptyList()) : FeatureKind()
    @Serializable @SerialName("sew") data class Sew(val bodies: List<Int> = emptyList(), val tolerance: Double = 0.01, val solid: Boolean = true) : FeatureKind()
    @Serializable @SerialName("thicken") data class Thicken(val bodies: List<Int> = emptyList(), val thickness: Double = 2.0) : FeatureKind()

    val typeName: String get() = when (this) {
        is Sketch -> "Sketch"; is Extrude -> "Extrude"; is Revolve -> "Revolve"; is Sweep -> "Sweep"; is Loft -> "Loft"
        is Fillet -> "Fillet"; is Chamfer -> "Chamfer"; is Shell -> "Shell"; is Draft -> "Draft"; is Rib -> "Rib"
        is Thread -> if (leftHand) "Thread (left hand)" else "Thread"
        is Hole -> "Hole"; is Pattern -> "Pattern"; is Mirror -> "Mirror"; is PushPull -> "Push/pull"
        is Primitive -> kind.title; is Combine -> "Combine"; is Split -> "Split"; is Move -> "Move"; is ImportStep -> "Import"
        is Plane -> "Plane"; is Joint -> "${kind.title} joint"; is SheetMetal -> "Sheet metal"; is Surface -> "${kind.title} surface"
        is Patch -> "Patch"; is Sew -> "Sew"; is Thicken -> "Thicken"
    }
    val isSketch get() = this is Sketch
    val isPlane get() = this is Plane
}

@Serializable data class CadFeature(
    val id: String = newId(),
    val name: String,
    val kind: FeatureKind,
    val suppressed: Boolean = false,
    /** Field path to a parameter expression, for numbers driven by parameters. */
    val expressions: Map<String, String>? = null,
)

@Serializable data class CadParameter(val id: String = newId(), val name: String, val expression: String, val comment: String = "")

@Serializable data class CadDocument(
    val id: String = newId(),
    val name: String,
    val features: List<CadFeature> = emptyList(),
    /** Only features before this index are built (the rollback bar). */
    val rollback: Int? = null,
    val modified: Long = System.currentTimeMillis(),
    val bodyNames: Map<Int, String> = emptyMap(),
    val hiddenBodies: Set<Int> = emptySet(),
    val hiddenSketches: Set<String> = emptySet(),
    /** Body colours by index, as RRGGBB. */
    val bodyColors: Map<Int, String> = emptyMap(),
    val parameters: List<CadParameter>? = null,
    val drawings: List<DrawingSheet>? = null,
) {
    /** A name like "Extrude 3" that isn't taken yet. */
    fun nextName(kind: FeatureKind): String {
        val base = kind.typeName
        var n = features.count { it.kind.typeName == base } + 1
        while (features.any { it.name == "$base $n" }) n++
        return "$base $n"
    }
    val activeCount get() = minOf(rollback ?: features.size, features.size)
    fun feature(id: String) = features.firstOrNull { it.id == id }
    fun index(id: String) = features.indexOfFirst { it.id == id }.takeIf { it >= 0 }
    val parameterList get() = parameters ?: emptyList()
    val drawingList get() = drawings ?: emptyList()
}

// MARK: Drawings

@Serializable enum class SheetSize(val title: String, val w: Double, val h: Double) {
    @SerialName("a4") A4("A4", 297.0, 210.0), @SerialName("a3") A3("A3", 420.0, 297.0), @SerialName("a2") A2("A2", 594.0, 420.0),
    @SerialName("letter") LETTER("Letter", 279.4, 215.9), @SerialName("tabloid") TABLOID("Tabloid", 431.8, 279.4)
}

@Serializable enum class DrawingViewKind(val title: String) {
    @SerialName("front") FRONT("Front"), @SerialName("top") TOP("Top"), @SerialName("right") RIGHT("Right"), @SerialName("left") LEFT("Left"),
    @SerialName("back") BACK("Back"), @SerialName("bottom") BOTTOM("Bottom"), @SerialName("iso") ISO("Isometric");

    /** Where the eye looks and which way is up on the sheet (model is Z up). */
    val direction: Pair<V3, V3> get() = when (this) {
        FRONT -> V3(0.0, 1.0, 0.0) to V3(0.0, 0.0, 1.0)
        BACK -> V3(0.0, -1.0, 0.0) to V3(0.0, 0.0, 1.0)
        TOP -> V3(0.0, 0.0, -1.0) to V3(0.0, 1.0, 0.0)
        BOTTOM -> V3(0.0, 0.0, 1.0) to V3(0.0, -1.0, 0.0)
        RIGHT -> V3(-1.0, 0.0, 0.0) to V3(0.0, 0.0, 1.0)
        LEFT -> V3(1.0, 0.0, 0.0) to V3(0.0, 0.0, 1.0)
        ISO -> V3(-1.0, 1.0, -1.0).normalized to V3(0.0, 0.0, 1.0)
    }
}

@Serializable data class DrawingView(val id: String = newId(), val kind: DrawingViewKind, val x: Double, val y: Double, val showHidden: Boolean = true, val scale: Double? = null)

@Serializable enum class DimensionKind(val title: String) {
    @SerialName("auto") AUTO("Automatic"), @SerialName("horizontal") HORIZONTAL("Horizontal"), @SerialName("vertical") VERTICAL("Vertical"),
    @SerialName("aligned") ALIGNED("Aligned"), @SerialName("diameter") DIAMETER("Diameter"), @SerialName("radius") RADIUS("Radius")
}

@Serializable data class DrawingDimension(val id: String = newId(), val view: String, val kind: DimensionKind, val a: SV2, val b: SV2, val offset: Double = 10.0, val text: String? = null)
@Serializable data class DrawingNote(val id: String = newId(), val x: Double, val y: Double, val text: String)

@Serializable data class DrawingSheet(
    val id: String = newId(), val name: String = "Drawing 1", val size: SheetSize = SheetSize.A3, val scale: Double = 1.0,
    /** First angle (ISO) puts the top view below the front; third angle (ASME) puts it above. */
    val firstAngle: Boolean = false,
    val title: String = "", val drawnBy: String = "", val material: String = "", val partNumber: String = "", val revision: String = "A",
    val date: Long = System.currentTimeMillis(),
    val views: List<DrawingView> = emptyList(), val dimensions: List<DrawingDimension> = emptyList(), val notes: List<DrawingNote> = emptyList(),
) {
    fun scaleOf(v: DrawingView) = v.scale ?: scale
}

object CadFormat {
    /** "12.5 mm", trimmed of trailing zeros. */
    fun mm(v: Double) = "${number(v)} mm"
    fun number(v: Double, digits: Int = 3): String {
        if (!v.isFinite()) return "–"
        val x = if (abs(v) < 5e-7) 0.0 else v
        return java.math.BigDecimal(x).setScale(digits, java.math.RoundingMode.HALF_UP).stripTrailingZeros().toPlainString().let { if (it == "-0") "0" else it }
    }
    fun degrees(radians: Double) = "${number(radians * 180 / Math.PI, 2)}°"
}

/** The same centripetal Catmull-Rom curve the solver uses, so what the sketch draws is what the profile becomes. */
object SplineCurve {
    const val STEPS = 16

    fun samples(fit: List<V2>, closed: Boolean): List<V2> {
        val n = fit.size
        if (n < 2 || (n == 2 && !closed)) return fit
        fun at(i: Int): V2 = when {
            closed -> fit[((i % n) + n) % n]
            i < 0 -> fit[0] * 2.0 - fit[1]
            i >= n -> fit[n - 1] * 2.0 - fit[n - 2]
            else -> fit[i]
        }
        fun knot(a: V2, b: V2) = max(sqrt((b - a).length), 1e-9)
        fun lerp(a: V2, b: V2, ta: Double, tb: Double, t: Double) = a + (b - a) * ((t - ta) / (tb - ta))
        val spans = if (closed) n else n - 1
        val out = ArrayList<V2>(spans * STEPS + 1)
        out += fit[0]
        for (k in 0 until spans) {
            val p0 = at(k - 1); val p1 = at(k); val p2 = at(k + 1); val p3 = at(k + 2)
            val t0 = 0.0; val t1 = t0 + knot(p0, p1); val t2 = t1 + knot(p1, p2); val t3 = t2 + knot(p2, p3)
            for (s in 1..STEPS) {
                if (s == STEPS) { out += p2; break }
                val t = t1 + (t2 - t1) * s / STEPS
                val a1 = lerp(p0, p1, t0, t1, t); val a2 = lerp(p1, p2, t1, t2, t); val a3 = lerp(p2, p3, t2, t3, t)
                val b1 = lerp(a1, a2, t0, t2, t); val b2 = lerp(a2, a3, t1, t3, t)
                out += lerp(b1, b2, t1, t2, t)
            }
        }
        return out
    }
}

/** ISO metric coarse pitch for a nominal diameter. */
fun coarsePitch(d: Double): Double {
    val table = listOf(1.6 to 0.35, 2.0 to 0.4, 2.5 to 0.45, 3.0 to 0.5, 4.0 to 0.7, 5.0 to 0.8, 6.0 to 1.0, 8.0 to 1.25,
        10.0 to 1.5, 12.0 to 1.75, 14.0 to 2.0, 16.0 to 2.0, 20.0 to 2.5, 24.0 to 3.0, 30.0 to 3.5, 36.0 to 4.0)
    return table.minByOrNull { abs(it.first - d) }?.second ?: 1.5
}
