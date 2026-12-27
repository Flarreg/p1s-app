package com.printdeck.android.model.cad

import android.util.Base64
import java.io.File
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.ln
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin
import kotlin.math.sqrt

// Replays a document's features into bodies, as the iPad's CadRebuild.swift.
// Runs on the kernel thread. Each feature's result is cached with the
// feature's JSON, so editing the last feature rebuilds only that one and the
// ones after it.

class BuiltBody(var name: String, var shape: BRep, val origin: String?)

class BuiltSketch(val frame: CadFrame, val data: SketchData, val report: SolveReport, val regions: List<SketchRegion>, val chain: List<ProfileSegment>?)

/** What a feature added or removed, kept so patterns and mirrors can repeat it. */
class ToolRecord(val shape: BRep, val op: BodyOp)

class BuildState(
    val bodies: MutableList<BuiltBody> = mutableListOf(),
    val sketches: MutableMap<String, BuiltSketch> = mutableMapOf(),
    val tools: MutableMap<String, List<ToolRecord>> = mutableMapOf(),
    /** Construction planes by feature. */
    val planes: MutableMap<String, CadFrame> = mutableMapOf(),
    val errors: MutableMap<String, String> = mutableMapOf(),
    /** The size of everything so far, for "through all". */
    var extent: Double = 100.0,
) {
    /** A copy whose lists can change without touching this one; shapes are shared, which is safe as they never change. */
    fun copy() = BuildState(
        bodies.map { BuiltBody(it.name, it.shape, it.origin) }.toMutableList(), sketches.toMutableMap(), tools.toMutableMap(),
        planes.toMutableMap(), errors.toMutableMap(), extent,
    )
}

/** Row-major 3×4 for a move. */
fun translation(t: V3) = doubleArrayOf(1.0, 0.0, 0.0, t.x, 0.0, 1.0, 0.0, t.y, 0.0, 0.0, 1.0, t.z)

/** A 3×3 rotation of [angle] radians about [axis], row-major. */
fun rotationMatrix(axis: V3, angle: Double): DoubleArray {
    val a = axis.normalized
    val c = cos(angle); val s = sin(angle); val t = 1 - c
    return doubleArrayOf(
        t * a.x * a.x + c, t * a.x * a.y - s * a.z, t * a.x * a.z + s * a.y,
        t * a.x * a.y + s * a.z, t * a.y * a.y + c, t * a.y * a.z - s * a.x,
        t * a.x * a.z - s * a.y, t * a.y * a.z + s * a.x, t * a.z * a.z + c,
    )
}

fun mul3(r: DoubleArray, v: V3) = V3(r[0] * v.x + r[1] * v.y + r[2] * v.z, r[3] * v.x + r[4] * v.y + r[5] * v.z, r[6] * v.x + r[7] * v.y + r[8] * v.z)
fun mul33(a: DoubleArray, b: DoubleArray) = DoubleArray(9) { i -> val r = i / 3; val c = i % 3; a[r * 3] * b[c] + a[r * 3 + 1] * b[3 + c] + a[r * 3 + 2] * b[6 + c] }
fun transpose3(a: DoubleArray) = doubleArrayOf(a[0], a[3], a[6], a[1], a[4], a[7], a[2], a[5], a[8])
fun identity3() = doubleArrayOf(1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0)

/** Row-major 3×4 for a turn of [angle] radians about a line. */
fun rotation(origin: V3, axis: V3, angle: Double): DoubleArray {
    val r = rotationMatrix(axis, angle)
    // p' = R (p - o) + o
    val t = origin - mul3(r, origin)
    return doubleArrayOf(r[0], r[1], r[2], t.x, r[3], r[4], r[5], t.y, r[6], r[7], r[8], t.z)
}

/** Columns x, y, normal, row-major. */
fun basis(f: CadFrame): DoubleArray { val y = f.y; return doubleArrayOf(f.x.x, y.x, f.normal.x, f.x.y, y.y, f.normal.y, f.x.z, y.z, f.normal.z) }

/** A row-major 3×4 matrix that carries frame [a] onto frame [b]. */
fun frameTransform(a: CadFrame, b: CadFrame): DoubleArray {
    val r = mul33(basis(b), transpose3(basis(a)))
    val t = b.origin - mul3(r, a.origin)
    return doubleArrayOf(r[0], r[1], r[2], t.x, r[3], r[4], r[5], t.y, r[6], r[7], r[8], t.z)
}

class CadBuilder {
    private val cache = mutableListOf<Pair<String, BuildState>>()

    fun reset() = cache.clear()

    /** Builds features up to the rollback bar. Call on the kernel thread. */
    fun build(source: CadDocument): BuildState {
        // Parameters first: features see plain numbers.
        val (doc, expressionErrors) = ExpressionResolver.apply(source)
        var state = BuildState()
        val active = doc.features.take(doc.activeCount)
        var reused = 0
        for ((i, feature) in active.withIndex()) {
            val key = CadJson.encodeToString(CadFeature.serializer(), feature)
            if (i == reused && i < cache.size && cache[i].first == key) {
                state = cache[i].second.copy()
                reused++
                continue
            }
            if (!feature.suppressed) {
                try { apply(feature, state) } catch (e: Exception) { state.errors[feature.id] = e.message ?: e.toString() }
            }
            state.extent = extent(state.bodies)
            val snapshot = state.copy()
            if (i < cache.size) cache[i] = key to snapshot else cache += key to snapshot
        }
        while (cache.size > active.size) cache.removeAt(cache.lastIndex)
        for ((id, message) in expressionErrors) if (state.errors[id] == null) state.errors[id] = message
        return state
    }

    // Features

    private fun apply(f: CadFeature, s: BuildState) {
        when (val k = f.kind) {
            is FeatureKind.Sketch -> {
                val frame = resolvePlane(k.plane, s)
                val solved = SketchSolver.solve(k.sketch)
                s.sketches[f.id] = BuiltSketch(frame, solved.sketch, solved.report, solved.regions, solved.chain)
                if (solved.report.status == SolveReport.Status.CONFLICT) throw CadError("Some constraints conflict")
            }
            is FeatureKind.Extrude -> {
                val (frame, faces) = profileFaces(k.profile, s)
                var dir = frame.normal * (if (k.flip) -1.0 else 1.0)
                var forward = k.distance; var backward = 0.0
                when (k.extent) {
                    ExtentKind.BLIND -> {}
                    ExtentKind.SYMMETRIC -> { forward = k.distance / 2; backward = k.distance / 2 }
                    ExtentKind.TWO_SIDES -> backward = k.distance2
                    ExtentKind.THROUGH_ALL -> { forward = s.extent; backward = 0.0 }
                }
                if (forward < 0 && backward <= 0) { dir = -dir; forward = -forward }
                if (forward + backward <= 1e-6) throw CadError("The distance is zero")
                val taper = k.taper * Math.PI / 180
                record(f, fuse(faces.map { Kernel.extrude(it, dir, forward, backward, taper) }), k.op, s)
            }
            is FeatureKind.Revolve -> {
                val (frame, faces) = profileFaces(k.profile, s)
                val (origin, axis0) = resolveAxis(k.axis, s, frame)
                val axis = if (k.flip) -axis0 else axis0
                val angle = min(max(k.angle, 0.01), 360.0) * Math.PI / 180
                val tools = faces.map { face ->
                    val profile = if (k.symmetric && k.angle < 359.999) Kernel.transform(face, rotation(origin, axis, -angle / 2)) else face
                    Kernel.revolve(profile, origin, axis, angle)
                }
                record(f, fuse(tools), k.op, s)
            }
            is FeatureKind.Sweep -> {
                val path = k.path?.let { s.sketches[it] } ?: throw CadError("Pick a path sketch")
                val chain = path.chain?.takeIf { it.isNotEmpty() } ?: throw CadError("The path sketch needs one connected run of curves")
                val wire = wireOf(path.frame, chain)
                val (_, faces) = profileFaces(k.profile, s)
                record(f, fuse(faces.map { Kernel.sweep(it, wire, k.frenet) }), k.op, s)
            }
            is FeatureKind.Loft -> {
                if (k.profiles.size < 2) throw CadError("Pick at least two profiles")
                val sections = k.profiles.map { profileFaces(it, s).second.firstOrNull() ?: throw CadError("A profile is missing") }
                record(f, Kernel.loft(sections, true, k.ruled), k.op, s)
            }
            is FeatureKind.Fillet -> modifyEdges(k.edges, s) { shape, edges -> Kernel.fillet(shape, edges, k.radius, if (k.radius2 > 0) k.radius2 else 0.0) }
            is FeatureKind.Chamfer -> modifyEdges(k.edges, s) { shape, edges -> Kernel.chamfer(shape, edges, k.distance, if (k.distance2 > 0) k.distance2 else 0.0) }
            is FeatureKind.Rib -> {
                val sk = k.sketch?.let { s.sketches[it] } ?: throw CadError("Pick the rib's sketch")
                val chain = sk.chain?.takeIf { it.isNotEmpty() } ?: throw CadError("The rib sketch needs one open run of curves")
                val wire = wireOf(sk.frame, chain)
                val solids = s.bodies.indices.filter { !s.bodies[it].shape.isSurface }
                val touching = overlapping(wire, s.bodies).toSet()
                var last: Exception? = null
                var made = false
                for (b in solids.filter { it in touching } + solids.filter { it !in touching }) {
                    try { s.bodies[b].shape = Kernel.rib(s.bodies[b].shape, wire, sk.frame, k.thickness); made = true; break } catch (e: Exception) { last = e }
                }
                if (!made) throw last ?: CadError("There's no body for the rib to join")
            }
            is FeatureKind.Thread -> {
                val ref = k.face ?: throw CadError("Tap a round face (a shaft or a hole)")
                val (body, face) = resolveFace(ref, s) ?: throw CadError("The threaded face is gone")
                s.bodies[body].shape = Kernel.thread(s.bodies[body].shape, face, k.pitch, k.depth, k.length, k.offset, k.leftHand, k.fromEnd)
            }
            is FeatureKind.Draft -> {
                var body = k.body
                val faces = mutableListOf<Int>()
                for (ref in k.faces) {
                    val (b, face) = resolveFace(ref, s) ?: throw CadError("A drafted face is gone")
                    if (faces.isEmpty()) body = b
                    if (b == body) faces += face
                }
                if (faces.isEmpty() || body !in s.bodies.indices) throw CadError("Pick the faces to draft")
                val frame = resolvePlane(k.plane, s)
                s.bodies[body].shape = Kernel.draft(s.bodies[body].shape, faces, if (k.flip) -frame.normal else frame.normal, frame.origin, k.angle * Math.PI / 180)
            }
            is FeatureKind.Shell -> {
                var body = k.body
                val faces = mutableListOf<Int>()
                for (ref in k.faces) {
                    val (b, face) = resolveFace(ref, s) ?: throw CadError("A removed face is gone")
                    if (faces.isEmpty()) body = b
                    if (b == body) faces += face
                }
                if (body !in s.bodies.indices) throw CadError("Pick a face or a body")
                s.bodies[body].shape = Kernel.shell(s.bodies[body].shape, faces, k.thickness)
            }
            is FeatureKind.Hole -> {
                if (k.points.isEmpty()) throw CadError("Tap where the holes go")
                var dir = if (k.direction.length > 0.5) k.direction.normalized else V3(0.0, 0.0, -1.0)
                var points = k.points
                val hit = k.face?.let { resolveFace(it, s) }
                val info = hit?.let { Kernel.faceInfo(s.bodies[it.first].shape, it.second) }
                if (info != null) {
                    // Follow the face if an earlier edit moved it along its normal.
                    dir = -info.normal.normalized
                    points = points.map { p -> p - info.normal * ((p - info.centroid) dot info.normal) }
                }
                var spec = Kernel.HoleSpec(k.diameter, k.depth)
                spec = when (k.kind) {
                    HoleKind.SIMPLE -> spec
                    HoleKind.COUNTERBORE -> spec.copy(cbDiameter = k.cbDiameter, cbDepth = k.cbDepth)
                    HoleKind.COUNTERSINK -> spec.copy(csDiameter = k.csDiameter, csAngle = k.csAngle * Math.PI / 180)
                }
                if (k.depth > 0) spec = spec.copy(tipAngle = k.tipAngle * Math.PI / 180)
                record(f, fuse(points.map { Kernel.holeTool(it, dir, spec, s.extent) }), BodyOp.CUT, s)
            }
            is FeatureKind.Pattern -> {
                val transforms = patternTransforms(k, s)
                repeatGeometry(f, k.features, k.bodies, s) { shape -> transforms.map { Kernel.transform(shape, it) } }
            }
            is FeatureKind.Mirror -> {
                val frame = resolvePlane(k.plane, s)
                repeatGeometry(f, k.features, k.bodies, s) { shape -> listOf(Kernel.mirror(shape, frame.origin, frame.normal)) }
            }
            is FeatureKind.PushPull -> {
                val (b, face) = k.face?.let { resolveFace(it, s) } ?: throw CadError("Pick a flat face")
                s.bodies[b].shape = Kernel.offsetFace(s.bodies[b].shape, face, k.distance)
            }
            is FeatureKind.Primitive -> {
                val z = V3(0.0, 0.0, 1.0)
                val shape = when (k.kind) {
                    PrimitiveKind.BOX -> Kernel.box(k.position, k.size)
                    PrimitiveKind.CYLINDER -> Kernel.cylinder(k.position, z, k.radius, k.height)
                    PrimitiveKind.SPHERE -> Kernel.sphere(k.position, k.radius)
                    PrimitiveKind.CONE -> Kernel.cone(k.position, z, k.radius, k.radius2, k.height)
                    PrimitiveKind.TORUS -> Kernel.torus(k.position, z, k.radius, k.radius2)
                    PrimitiveKind.COIL -> Kernel.coil(k.position, z, k.radius, k.coilPitch, k.height, k.radius2, k.coilLeftHand)
                }
                record(f, shape, k.op, s)
            }
            is FeatureKind.Combine -> {
                if (k.target !in s.bodies.indices) throw CadError("Pick the target body")
                val tools = k.tools.filter { it != k.target && it in s.bodies.indices }
                if (tools.isEmpty()) throw CadError("Pick the tool bodies")
                val op = when (k.op) { BodyOp.CUT -> Kernel.BoolOp.CUT; BodyOp.INTERSECT -> Kernel.BoolOp.COMMON; else -> Kernel.BoolOp.FUSE }
                var target = s.bodies[k.target].shape
                for (t in tools) target = Kernel.boolean(target, s.bodies[t].shape, op)
                s.bodies[k.target].shape = target
                if (!k.keepTools) for (t in tools.sortedDescending()) s.bodies.removeAt(t)
            }
            is FeatureKind.Split -> {
                if (k.body !in s.bodies.indices) throw CadError("Pick a body to split")
                val frame = resolvePlane(k.plane, s)
                val shape = s.bodies[k.body].shape
                val a = Kernel.sectionCut(shape, frame.origin, frame.normal)
                val b = Kernel.sectionCut(shape, frame.origin, -frame.normal)
                if (a.solidCount <= 0 || b.solidCount <= 0) throw CadError("The plane doesn't cross the body")
                s.bodies[k.body].shape = a
                s.bodies.add(k.body + 1, BuiltBody(s.bodies[k.body].name + " (2)", b, f.id))
            }
            is FeatureKind.Move -> {
                val targets = k.bodies.filter { it in s.bodies.indices }
                if (targets.isEmpty()) throw CadError("Pick the bodies to move")
                val (origin, axis) = resolveAxis(k.axis, s, CadFrame.XY)
                for (i in targets) {
                    var shape = s.bodies[i].shape
                    if (abs(k.scale - 1) > 1e-9) {
                        if (k.scale <= 0) throw CadError("The scale has to be above zero")
                        shape = Kernel.scale(shape, Kernel.properties(shape)?.center ?: V3.ZERO, k.scale)
                    }
                    if (abs(k.angle) > 1e-9) shape = Kernel.transform(shape, rotation(origin, axis, k.angle * Math.PI / 180))
                    if (k.translation.length > 1e-9) shape = Kernel.transform(shape, translation(k.translation))
                    if (k.copy) s.bodies += BuiltBody(s.bodies[i].name + " copy", shape, f.id) else s.bodies[i].shape = shape
                }
            }
            is FeatureKind.Plane -> s.planes[f.id] = datumFrame(k, s)
            is FeatureKind.Joint -> applyJoint(k, s)
            is FeatureKind.SheetMetal -> record(f, sheetMetalBody(k, s), BodyOp.NEW_BODY, s)
            is FeatureKind.Surface -> record(f, surfaceBody(k, s), BodyOp.NEW_BODY, s)
            is FeatureKind.Patch -> record(f, patchBody(k, s), BodyOp.NEW_BODY, s)
            is FeatureKind.Sew -> applySew(k, s)
            is FeatureKind.Thicken -> applyThicken(k, s)
            is FeatureKind.ImportStep -> {
                val file = File.createTempFile("import-", ".step")
                try {
                    file.writeBytes(Base64.decode(k.data, Base64.NO_WRAP))
                    s.bodies += BuiltBody(k.name, Kernel.readStep(file), f.id)
                } finally { file.delete() }
            }
        }
    }

    // Helpers

    private fun fuse(tools: List<BRep>): BRep {
        var out = tools.firstOrNull() ?: throw CadError("Nothing to build")
        for (t in tools.drop(1)) out = Kernel.boolean(out, t, Kernel.BoolOp.FUSE)
        return out
    }

    /** Adds a feature's tool to the bodies and keeps it for patterns. */
    private fun record(f: CadFeature, tool: BRep, op: BodyOp, s: BuildState) {
        s.tools[f.id] = listOf(ToolRecord(tool, op))
        combine(tool, op, f, s)
    }

    private fun combine(tool: BRep, op: BodyOp, feature: CadFeature, s: BuildState) {
        when (op) {
            BodyOp.NEW_BODY -> s.bodies += BuiltBody("Body ${s.bodies.size + 1}", tool, feature.id)
            BodyOp.JOIN -> {
                val hits = overlapping(tool, s.bodies)
                val first = hits.firstOrNull() ?: run { s.bodies += BuiltBody("Body ${s.bodies.size + 1}", tool, feature.id); return }
                var merged = Kernel.boolean(s.bodies[first].shape, tool, Kernel.BoolOp.FUSE)
                for (i in hits.drop(1)) merged = Kernel.boolean(merged, s.bodies[i].shape, Kernel.BoolOp.FUSE)
                s.bodies[first].shape = merged
                for (i in hits.drop(1).sortedDescending()) s.bodies.removeAt(i)
            }
            BodyOp.CUT, BodyOp.INTERSECT -> {
                val hits = overlapping(tool, s.bodies)
                if (hits.isEmpty()) throw CadError(if (op == BodyOp.CUT) "The cut doesn't reach any body" else "The shape doesn't overlap any body")
                for (i in hits) s.bodies[i].shape = Kernel.boolean(s.bodies[i].shape, tool, if (op == BodyOp.CUT) Kernel.BoolOp.CUT else Kernel.BoolOp.COMMON)
                if (op == BodyOp.CUT) s.bodies.removeAll { it.shape.kind == BRep.Kind.EMPTY }
            }
        }
    }

    fun overlapping(tool: BRep, bodies: List<BuiltBody>): List<Int> {
        val t = Kernel.bounds(tool) ?: return bodies.indices.toList()
        val pad = 1e-3
        return bodies.indices.filter { i ->
            val b = Kernel.bounds(bodies[i].shape) ?: return@filter false
            t.first.x <= b.second.x + pad && t.second.x >= b.first.x - pad && t.first.y <= b.second.y + pad &&
                t.second.y >= b.first.y - pad && t.first.z <= b.second.z + pad && t.second.z >= b.first.z - pad
        }
    }

    fun wireOf(frame: CadFrame, profile: List<ProfileSegment>): BRep {
        val p = KernelProfile(listOf(profile))
        return Kernel.wire(frame, p.loops.firstOrNull() ?: emptyList(), p.pool)
    }

    fun faceOf(frame: CadFrame, region: SketchRegion): BRep { val p = KernelProfile(region); return Kernel.face(frame, p.loops, p.pool) }

    /** Faces for the picked regions of a sketch. */
    private fun profileFaces(ref: ProfileRef, s: BuildState): Pair<CadFrame, List<BRep>> {
        val sketch = s.sketches[ref.sketch] ?: throw CadError("The profile's sketch is missing")
        if (ref.points.isEmpty()) throw CadError("Pick a profile")
        val faces = mutableListOf<BRep>()
        val used = mutableSetOf<Int>()
        for (p in ref.points) {
            val i = sketch.regions.indexOfFirst { it.contains(p) }
            if (i < 0) throw CadError("A picked profile isn't closed any more")
            if (!used.add(i)) continue
            faces += faceOf(sketch.frame, sketch.regions[i])
        }
        return sketch.frame to faces
    }

    fun resolvePlane(ref: PlaneRef, s: BuildState): CadFrame {
        var frame = when (val b = ref.base) {
            PlaneBase.XY -> CadFrame.XY
            PlaneBase.XZ -> CadFrame.XZ
            PlaneBase.YZ -> CadFrame.YZ
            is PlaneBase.Datum -> s.planes[b.id] ?: throw CadError("The construction plane is gone or comes later")
            is PlaneBase.Face -> {
                val hit = resolveFace(b.face, s)
                val info = hit?.let { Kernel.faceInfo(s.bodies[it.first].shape, it.second) }
                if (info == null || !info.planar) throw CadError("The sketch's face is gone or isn't flat")
                val n = info.normal.normalized
                var x = info.frame.x
                if (abs(x dot n) > 1e-6 || x.length < 0.5) x = if (abs(n.z) < 0.9) (V3(0.0, 0.0, 1.0) cross n).normalized else V3(1.0, 0.0, 0.0)
                CadFrame(info.centroid, x.normalized, n)
            }
        }
        if (ref.flip) frame = CadFrame(frame.origin, -frame.x, -frame.normal)
        return frame.offset(ref.offset)
    }

    private fun datumFrame(p: FeatureKind.Plane, s: BuildState): CadFrame = when (p.kind) {
        DatumKind.OFFSET -> resolvePlane(p.base, s)
        DatumKind.ANGLE -> {
            val base = resolvePlane(PlaneRef(p.base.base, 0.0, p.base.flip), s)
            val (origin, axis) = resolveAxis(p.axis, s, base)
            val r = rotationMatrix(axis.normalized, p.angle * Math.PI / 180)
            // Through the axis: put the origin on it so the plane turns about it.
            val o = origin + axis * ((base.origin - origin) dot axis)
            var x = mul3(r, base.x)
            val n = mul3(r, base.normal)
            x -= n * (x dot n)
            if (x.length <= 1e-9) throw CadError("The axis lies across the plane")
            CadFrame(o, x.normalized, n.normalized).offset(p.base.offset)
        }
        DatumKind.MIDPLANE -> {
            if (p.faces.size != 2) throw CadError("Pick two flat faces")
            val infos = p.faces.map { ref ->
                val hit = resolveFace(ref, s)
                val info = hit?.let { Kernel.faceInfo(s.bodies[it.first].shape, it.second) }
                if (info == null || !info.planar) throw CadError("A picked face is gone or isn't flat")
                info
            }
            val n1 = infos[0].normal.normalized; val n2 = infos[1].normal.normalized
            var n = if ((n1 dot n2) < 0) n1 - n2 else n1 + n2
            if (n.length < 1e-9) n = n1
            n = n.normalized
            val o = (infos[0].centroid + infos[1].centroid) * 0.5
            var x = infos[0].frame.x - n * (infos[0].frame.x dot n)
            if (x.length < 1e-6) x = if (abs(n.z) < 0.9) V3(0.0, 0.0, 1.0) cross n else V3(1.0, 0.0, 0.0)
            CadFrame(o, x.normalized, n).offset(p.base.offset)
        }
    }

    fun resolveAxis(ref: AxisRef, s: BuildState, frame: CadFrame): Pair<V3, V3> = when (ref) {
        AxisRef.X -> V3.ZERO to V3(1.0, 0.0, 0.0)
        AxisRef.Y -> V3.ZERO to V3(0.0, 1.0, 0.0)
        AxisRef.Z -> V3.ZERO to V3(0.0, 0.0, 1.0)
        is AxisRef.SketchX -> (s.sketches[ref.sketch]?.frame ?: frame).let { it.origin to it.x }
        is AxisRef.SketchY -> (s.sketches[ref.sketch]?.frame ?: frame).let { it.origin to it.y }
        is AxisRef.SketchLine -> {
            val sk = s.sketches[ref.sketch]
            val e = sk?.data?.entities?.getOrNull(ref.entity)
            val a = e?.a; val b = e?.b
            if (sk == null || e == null || e.kind != SketchEntity.Kind.LINE || a == null || b == null || a !in sk.data.points.indices || b !in sk.data.points.indices)
                throw CadError("The axis line is gone")
            val pa = sk.frame.point(sk.data.points[a].v); val pb = sk.frame.point(sk.data.points[b].v)
            if ((pb - pa).length <= 1e-9) throw CadError("The axis line has no length")
            pa to (pb - pa).normalized
        }
        is AxisRef.Edge -> {
            val hit = resolveEdge(ref.edge, s)
            val info = hit?.let { Kernel.edgeInfo(s.bodies[it.first].shape, it.second) } ?: throw CadError("The axis edge is gone")
            if (info.kind == 1) info.center to info.axis.normalized else info.start to info.tangent.normalized
        }
    }

    fun resolveFace(ref: FaceRef, s: BuildState): Pair<Int, Int>? {
        var best: Triple<Double, Int, Int>? = null
        val order = listOf(ref.body) + s.bodies.indices.filter { it != ref.body }
        val size = max(sqrt(max(ref.area, 1e-9)), 1.0)
        for (b in order) {
            if (b !in s.bodies.indices) continue
            val shape = s.bodies[b].shape
            for (f in 1..shape.faceCount) {
                val i = Kernel.faceInfo(shape, f) ?: continue
                val align = i.normal.normalized dot ref.normal.normalized
                if (align <= 0.95) continue
                val ratio = max(i.area, 1e-9) / max(ref.area, 1e-9)
                val score = (i.centroid - ref.centroid).length / size + abs(ln(ratio)) * 2 + (1 - align) * 20 + (if (b == ref.body) 0.0 else 0.5)
                if (best == null || score < best.first) best = Triple(score, b, f)
            }
        }
        return best?.takeIf { it.first < 12 }?.let { it.second to it.third }
    }

    fun resolveEdge(ref: EdgeRef, s: BuildState): Pair<Int, Int>? {
        var best: Triple<Double, Int, Int>? = null
        val order = listOf(ref.body) + s.bodies.indices.filter { it != ref.body }
        val size = max(ref.length, 1.0)
        for (b in order) {
            if (b !in s.bodies.indices) continue
            val shape = s.bodies[b].shape
            for (e in 1..shape.edgeCount) {
                val i = Kernel.edgeInfo(shape, e) ?: continue
                if (i.seam) continue
                val align = abs(i.tangent.normalized dot ref.tangent.normalized)
                if (!(align > 0.9 || (ref.length > 0 && i.closed))) continue
                val ratio = max(i.length, 1e-9) / max(ref.length, 1e-9)
                val score = (i.mid - ref.mid).length / size + abs(ln(ratio)) * 2 + (1 - align) * 10 + (if (b == ref.body) 0.0 else 0.5)
                if (best == null || score < best.first) best = Triple(score, b, e)
            }
        }
        return best?.takeIf { it.first < 6 }?.let { it.second to it.third }
    }

    private fun modifyEdges(refs: List<EdgeRef>, s: BuildState, op: (BRep, List<Int>) -> BRep) {
        if (refs.isEmpty()) throw CadError("Pick edges")
        val byBody = linkedMapOf<Int, MutableList<Int>>()
        var missing = 0
        for (r in refs) {
            val (b, e) = resolveEdge(r, s) ?: run { missing++; null } ?: continue
            val list = byBody.getOrPut(b) { mutableListOf() }
            if (e !in list) list += e
        }
        if (byBody.isEmpty()) throw CadError("The picked edges are gone")
        for ((b, edges) in byBody) s.bodies[b].shape = op(s.bodies[b].shape, edges)
        if (missing > 0) throw CadError(if (missing == 1) "One picked edge is gone" else "$missing picked edges are gone")
    }

    private fun patternTransforms(p: FeatureKind.Pattern, s: BuildState): List<DoubleArray> {
        val out = mutableListOf<DoubleArray>()
        when (p.kind) {
            PatternKind.LINEAR -> {
                val d1 = resolveAxis(p.direction, s, CadFrame.XY).second
                val d2 = p.direction2?.let { resolveAxis(it, s, CadFrame.XY).second }
                val n1 = p.count.coerceIn(1, 500); val n2 = if (d2 == null) 1 else p.count2.coerceIn(1, 500)
                if (n1 * n2 > 1000) throw CadError("That's more than 1000 copies")
                for (j in 0 until n2) for (i in 0 until n1) {
                    if (i == 0 && j == 0) continue
                    var t = d1.normalized * (p.spacing * i)
                    if (d2 != null) t += d2.normalized * (p.spacing2 * j)
                    out += translation(t)
                }
            }
            PatternKind.CIRCULAR -> {
                val (o, axis) = resolveAxis(p.axis, s, CadFrame.XY)
                val n = p.circularCount.coerceIn(2, 1000)
                val full = p.angle >= 359.999
                val step = (min(p.angle, 360.0) * Math.PI / 180) / (if (full) n else n - 1)
                for (k in 1 until n) out += rotation(o, axis, step * k)
            }
        }
        if (out.isEmpty()) throw CadError("The pattern needs two or more copies")
        return out
    }

    private fun repeatGeometry(f: CadFeature, features: List<String>, bodies: List<Int>, s: BuildState, copies: (BRep) -> List<BRep>) {
        if (features.isNotEmpty()) {
            val made = mutableListOf<ToolRecord>()
            for (id in features) {
                val tools = s.tools[id] ?: throw CadError("A repeated feature isn't above this one")
                for (t in tools) for (c in copies(t.shape)) {
                    combine(c, t.op, f, s)
                    made += ToolRecord(c, t.op)
                }
            }
            s.tools[f.id] = made
        } else {
            val targets = bodies.filter { it in s.bodies.indices }
            if (targets.isEmpty()) throw CadError("Pick features or bodies to repeat")
            for (i in targets) {
                val base = s.bodies[i]
                copies(base.shape).forEachIndexed { n, c -> s.bodies += BuiltBody("${base.name} (${n + 2})", c, f.id) }
            }
        }
    }

    // Surfaces

    /** The curves of a sketch as wires: its one connected run if it has one, otherwise the outline of each closed region. */
    fun sketchWires(id: String, s: BuildState): Pair<CadFrame, List<BRep>> {
        val sketch = s.sketches[id] ?: throw CadError("A picked sketch is missing or comes later")
        sketch.chain?.takeIf { it.isNotEmpty() }?.let { return sketch.frame to listOf(wireOf(sketch.frame, it)) }
        val wires = sketch.regions.map { wireOf(sketch.frame, it.outer.segments) }
        if (wires.isEmpty()) throw CadError("The sketch needs one connected run of curves")
        return sketch.frame to wires
    }

    private fun surfaceBody(sf: FeatureKind.Surface, s: BuildState): BRep {
        val first = sf.sketches.firstOrNull() ?: throw CadError("Tap a sketch curve")
        return when (sf.kind) {
            SurfaceKind.EXTRUDE -> {
                val (frame, wires) = sketchWires(first, s)
                if (abs(sf.distance) <= 1e-6) throw CadError("The distance is zero")
                var dir = frame.normal * (if (sf.flip) -1.0 else 1.0)
                var d = sf.distance
                if (d < 0) { dir = -dir; d = -d }
                val tools = wires.map { Kernel.extrude(it, dir, if (sf.symmetric) d / 2 else d, if (sf.symmetric) d / 2 else 0.0, 0.0) }
                if (tools.size == 1) tools[0] else Kernel.compound(tools)
            }
            SurfaceKind.REVOLVE -> {
                val (frame, wires) = sketchWires(first, s)
                val (origin, axis0) = resolveAxis(sf.axis, s, frame)
                val axis = if (sf.flip) -axis0 else axis0
                val angle = min(max(sf.angle, 0.01), 360.0) * Math.PI / 180
                val tools = wires.map { w ->
                    val profile = if (sf.symmetric && sf.angle < 359.999) Kernel.transform(w, rotation(origin, axis, -angle / 2)) else w
                    Kernel.revolve(profile, origin, axis, angle)
                }
                if (tools.size == 1) tools[0] else Kernel.compound(tools)
            }
            SurfaceKind.LOFT -> {
                if (sf.sketches.size < 2) throw CadError("Tap curves in at least two sketches")
                Kernel.loft(sf.sketches.map { sketchWires(it, s).second.firstOrNull() ?: throw CadError("A sketch has no curves") }, false, sf.ruled)
            }
        }
    }

    private fun patchBody(p: FeatureKind.Patch, s: BuildState): BRep {
        if (p.edges.size < 2) throw CadError("Pick the edges around the opening")
        return Kernel.fill(p.edges.map { ref -> val (b, e) = resolveEdge(ref, s) ?: throw CadError("A boundary edge is gone"); s.bodies[b].shape to e })
    }

    private fun applySew(w: FeatureKind.Sew, s: BuildState) {
        val bodies = w.bodies.toSet().sorted().filter { it in s.bodies.indices }
        if (bodies.isEmpty()) throw CadError("Pick the surfaces to sew")
        val sewn = Kernel.sew(bodies.map { s.bodies[it].shape }, max(w.tolerance, 1e-6), w.solid)
        if (w.solid && sewn.solidCount == 0) throw CadError("The surfaces leave a gap, so they don't close into a solid. Raise the tolerance or patch the opening.")
        s.bodies[bodies[0]].shape = sewn
        for (i in bodies.drop(1).sortedDescending()) s.bodies.removeAt(i)
    }

    private fun applyThicken(t: FeatureKind.Thicken, s: BuildState) {
        val bodies = t.bodies.toSet().sorted().filter { it in s.bodies.indices }
        if (bodies.isEmpty()) throw CadError("Pick the surfaces to thicken")
        if (abs(t.thickness) <= 1e-6) throw CadError("The thickness is zero")
        for (b in bodies) {
            if (!s.bodies[b].shape.isSurface) throw CadError("${s.bodies[b].name} is already a solid")
            s.bodies[b].shape = Kernel.thicken(s.bodies[b].shape, t.thickness)
        }
    }

    // Joints

    /** The body a joint origin sits on and the frame it stands for. */
    fun jointFrame(o: JointOrigin, s: BuildState): Pair<Int, CadFrame> {
        o.face?.let { fr ->
            val hit = resolveFace(fr, s)
            val info = hit?.let { Kernel.faceInfo(s.bodies[it.first].shape, it.second) } ?: throw CadError("A joint's face is gone")
            if (info.planar) { val n = info.normal.normalized; return hit.first to CadFrame(info.centroid, perpendicular(info.frame.x, n), n) }
            if (info.cylindrical) {
                val n = info.axisDir.normalized
                return hit.first to CadFrame(info.axisOrigin + n * ((info.centroid - info.axisOrigin) dot n), perpendicular(V3(1.0, 0.0, 0.0), n), n)
            }
            throw CadError("Joints need a flat or round face")
        }
        o.edge?.let { er ->
            val hit = resolveEdge(er, s)
            val info = hit?.let { Kernel.edgeInfo(s.bodies[it.first].shape, it.second) } ?: throw CadError("A joint's edge is gone")
            return when (info.kind) {
                1 -> { val n = info.axis.normalized; hit.first to CadFrame(info.center, perpendicular(info.start - info.center, n), n) }
                0 -> { val n = info.tangent.normalized; hit.first to CadFrame(info.mid, perpendicular(V3(0.0, 0.0, 1.0), n), n) }
                else -> throw CadError("Joints need a straight or round edge")
            }
        }
        throw CadError("Pick where the joint goes on both bodies")
    }

    private fun applyJoint(j: FeatureKind.Joint, s: BuildState) {
        val (mb, mf) = jointFrame(j.moving, s)
        val (fb, ff) = jointFrame(j.fixed, s)
        if (mb == fb) throw CadError("Both ends of the joint are on the same body")
        s.bodies[mb].shape = Kernel.transform(s.bodies[mb].shape, frameTransform(mf, jointTarget(j, ff)))
    }

    // Sheet metal

    private fun sheetMetalBody(m: FeatureKind.SheetMetal, s: BuildState): BRep {
        val sketch = s.sketches[m.profile.sketch] ?: throw CadError("The profile's sketch is missing")
        if (m.profile.isEmpty) throw CadError("Pick a region for the plate")
        val region = SheetMetalMath.region(m, sketch.regions) ?: throw CadError("The picked region isn't closed any more")
        val t = m.thickness
        if (t <= 1e-4) throw CadError("The thickness is zero")
        val frame = sketch.frame
        val n = frame.normal * (if (m.flip) -1.0 else 1.0)
        var body = Kernel.extrude(faceOf(frame, region), n, t, 0.0, 0.0)
        val edges = SheetMetalMath.edges(region)
        if (m.flat) {
            for (fl in m.flanges) {
                val e = SheetMetalMath.edge(fl, edges) ?: continue
                val (a, b) = SheetMetalMath.span(e, fl.inset) ?: continue
                val depth = SheetMetalMath.bendAllowance(m, fl.angle) + max(fl.length, 0.0)
                if (depth <= 1e-4) continue
                val tab = Kernel.face(frame, listOf(listOf(Segment.line(a, b), Segment.line(b, b + e.out * depth), Segment.line(b + e.out * depth, a + e.out * depth), Segment.line(a + e.out * depth, a))))
                body = Kernel.boolean(body, Kernel.extrude(tab, n, t, 0.0, 0.0), Kernel.BoolOp.FUSE)
            }
            return body
        }
        val r = max(m.bendRadius, 0.01)
        for (fl in m.flanges) {
            val e = SheetMetalMath.edge(fl, edges) ?: throw CadError("A flange's edge is gone")
            val (a2, b2) = SheetMetalMath.span(e, fl.inset) ?: throw CadError("A flange's insets cover its edge")
            val angle = min(max(fl.angle, 0.5), 180.0) * Math.PI / 180
            // Local frame on the edge: x along it, o outward, z the thickness direction, kept right handed.
            var origin = frame.point(a2); var x = (frame.point(b2) - frame.point(a2)).normalized
            val o = (frame.x * e.out.x + frame.y * e.out.y).normalized
            if (((x cross o) dot n) < 0) { origin = frame.point(b2); x = -x }
            val width = (b2 - a2).length
            val section = Kernel.face(CadFrame(origin, x, -o), listOf(listOf(
                Segment.line(V2(0.0, 0.0), V2(width, 0.0)), Segment.line(V2(width, 0.0), V2(width, t)),
                Segment.line(V2(width, t), V2(0.0, t)), Segment.line(V2(0.0, t), V2(0.0, 0.0)))))
            val axisPoint = if (fl.down) origin - n * r else origin + n * (t + r)
            val axis = if (fl.down) -x else x
            body = Kernel.boolean(body, Kernel.revolve(section, axisPoint, axis, angle), Kernel.BoolOp.FUSE)
            if (fl.length > 1e-4) {
                val placed = Kernel.transform(Kernel.extrude(section, o, fl.length, 0.0, 0.0), rotation(axisPoint, axis, angle))
                body = Kernel.boolean(body, placed, Kernel.BoolOp.FUSE)
            }
        }
        return body
    }

    companion object {
        fun extent(bodies: List<BuiltBody>): Double {
            var lo = V3(Double.POSITIVE_INFINITY, Double.POSITIVE_INFINITY, Double.POSITIVE_INFINITY)
            var hi = -lo
            for (b in bodies) {
                val (mn, mx) = Kernel.bounds(b.shape) ?: continue
                lo = V3(min(lo.x, mn.x), min(lo.y, mn.y), min(lo.z, mn.z)); hi = V3(max(hi.x, mx.x), max(hi.y, mx.y), max(hi.z, mx.z))
            }
            if (!lo.x.isFinite() || !hi.x.isFinite()) return 100.0
            return max((hi - lo).length * 2 + 20, 100.0)
        }
    }
}

fun perpendicular(x: V3, n: V3): V3 {
    val p = x - n * (x dot n)
    if (p.length > 1e-6) return p.normalized
    val seed = if (abs(n.z) < 0.9) V3(0.0, 0.0, 1.0) else V3(1.0, 0.0, 0.0)
    return (seed cross n).normalized
}

private fun axisVector(a: JointAxis) = when (a) { JointAxis.X -> V3(1.0, 0.0, 0.0); JointAxis.Y -> V3(0.0, 1.0, 0.0); JointAxis.Z -> V3(0.0, 0.0, 1.0) }
private fun axisRotation(a: JointAxis, degrees: Double) = rotationMatrix(axisVector(a), degrees * Math.PI / 180)

/** The joint's motion in the fixed origin's own axes. */
fun jointMotion(j: FeatureKind.Joint): Pair<DoubleArray, V3> {
    var r = identity3()
    var t = V3(0.0, 0.0, j.offset)
    when (j.kind) {
        JointKind.RIGID, JointKind.REVOLUTE -> r = axisRotation(j.axis, j.angle)
        JointKind.SLIDER -> t += axisVector(j.axis) * j.distance
        JointKind.CYLINDRICAL -> { r = axisRotation(j.axis, j.angle); t += axisVector(j.axis) * j.distance }
        JointKind.PLANAR -> { r = axisRotation(JointAxis.Z, j.angle); t += V3(j.distance, j.distance2, 0.0) }
        JointKind.BALL -> r = mul33(mul33(axisRotation(JointAxis.Z, j.angle), axisRotation(JointAxis.Y, j.pitch)), axisRotation(JointAxis.X, j.roll))
    }
    return r to t
}

/** Where the moving origin has to end up, given the fixed origin. */
fun jointTarget(j: FeatureKind.Joint, fixed: CadFrame): CadFrame {
    val (r, t) = jointMotion(j)
    val fb = basis(fixed)
    val b = mul33(fb, r)
    val origin = fixed.origin + mul3(fb, t)
    val x = V3(b[0], b[3], b[6]); val n = V3(b[2], b[5], b[8])
    return CadFrame(origin, x, if (j.flip) n else -n)
}
