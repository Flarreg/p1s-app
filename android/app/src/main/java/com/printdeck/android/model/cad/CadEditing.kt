package com.printdeck.android.model.cad

// Starting features from the current selection and turning taps into the
// feature's references, as the iPad's CadInspector.swift.

/** The things the tool strip can start. */
enum class NewFeature(val title: String) {
    EXTRUDE("Extrude"), REVOLVE("Revolve"), SWEEP("Sweep"), LOFT("Loft"), HOLE("Hole"), THREAD("Thread"), RIB("Rib"),
    FILLET("Fillet"), CHAMFER("Chamfer"), SHELL("Shell"), DRAFT("Draft"), PUSH_PULL("Push/Pull"),
    PATTERN("Pattern"), MIRROR("Mirror"), COMBINE("Combine"), SPLIT("Split body"), MOVE("Move/Copy"),
    BOX("Box"), CYLINDER("Cylinder"), SPHERE("Sphere"), CONE("Cone"), TORUS("Torus"), COIL("Coil"),
    PLANE("Construction plane"), JOINT("Joint"),
    SHEET_METAL("Plate and flanges"), SURFACE_EXTRUDE("Extrude surface"), SURFACE_REVOLVE("Revolve surface"), SURFACE_LOFT("Loft surface"),
    PATCH("Patch"), SEW("Sew"), THICKEN("Thicken");

    fun kind(profile: ProfileRef): FeatureKind = when (this) {
        EXTRUDE -> FeatureKind.Extrude(profile)
        REVOLVE -> FeatureKind.Revolve(profile, AxisRef.SketchY(profile.sketch))
        SWEEP -> FeatureKind.Sweep(profile)
        LOFT -> FeatureKind.Loft()
        HOLE -> FeatureKind.Hole()
        FILLET -> FeatureKind.Fillet()
        CHAMFER -> FeatureKind.Chamfer()
        SHELL -> FeatureKind.Shell()
        DRAFT -> FeatureKind.Draft()
        THREAD -> FeatureKind.Thread()
        RIB -> FeatureKind.Rib(if (profile.isEmpty) null else profile.sketch)
        PUSH_PULL -> FeatureKind.PushPull()
        PATTERN -> FeatureKind.Pattern()
        MIRROR -> FeatureKind.Mirror()
        COMBINE -> FeatureKind.Combine()
        SPLIT -> FeatureKind.Split()
        MOVE -> FeatureKind.Move()
        BOX -> FeatureKind.Primitive(PrimitiveKind.BOX)
        CYLINDER -> FeatureKind.Primitive(PrimitiveKind.CYLINDER)
        SPHERE -> FeatureKind.Primitive(PrimitiveKind.SPHERE)
        CONE -> FeatureKind.Primitive(PrimitiveKind.CONE)
        TORUS -> FeatureKind.Primitive(PrimitiveKind.TORUS)
        COIL -> FeatureKind.Primitive(PrimitiveKind.COIL, radius = 10.0, radius2 = 1.0, height = 25.0, pitch = 5.0, leftHand = false)
        PLANE -> FeatureKind.Plane()
        JOINT -> FeatureKind.Joint()
        SHEET_METAL -> FeatureKind.SheetMetal(profile)
        SURFACE_EXTRUDE -> FeatureKind.Surface(SurfaceKind.EXTRUDE)
        SURFACE_REVOLVE -> FeatureKind.Surface(SurfaceKind.REVOLVE)
        SURFACE_LOFT -> FeatureKind.Surface(SurfaceKind.LOFT)
        PATCH -> FeatureKind.Patch()
        SEW -> FeatureKind.Sew()
        THICKEN -> FeatureKind.Thicken()
    }
}

/** A point inside a sketch region: the middle of its outline if that's inside, else the first point of a grid over it that is. */
fun insidePoint(r: SceneRegion): V2? {
    val pts = r.region.outer.outline.mapNotNull { if (it.size >= 2) V2(it[0], it[1]) else null }
    if (pts.size < 3) return null
    if (r.region.contains(r.region.labelPoint)) return r.region.labelPoint
    val lo = V2(pts.minOf { it.x }, pts.minOf { it.y }); val hi = V2(pts.maxOf { it.x }, pts.maxOf { it.y })
    val mid = (lo + hi) * 0.5
    if (r.region.contains(mid)) return mid
    for (i in 1 until 16) for (j in 1 until 16) {
        val p = V2(lo.x + (hi.x - lo.x) * i / 16, lo.y + (hi.y - lo.y) * j / 16)
        if (r.region.contains(p)) return p
    }
    return null
}

/** Starts a feature, filled in from what is selected where that fits. */
fun CadStore.start(new: NewFeature) {
    val picks = selection.value
    val scene = scene.value
    val regions = picks.filterIsInstance<CadPick.Region>()
    val sketchId = regions.firstOrNull()?.sketch ?: sketchFeatures.firstOrNull()?.id ?: newId()
    var profile = ProfileRef(sketchId, regions.filter { it.sketch == sketchId }.map { it.point })
    // Nothing picked and the sketch has one closed shape: use it.
    if (profile.points.isEmpty() && new in setOf(NewFeature.EXTRUDE, NewFeature.REVOLVE, NewFeature.SHEET_METAL)) {
        val sk = scene.sketches.firstOrNull { it.id == sketchId }
        if (sk != null && sk.regions.size == 1) insidePoint(sk.regions[0])?.let { profile = profile.copy(points = listOf(it)) }
    }
    val edges = picks.filterIsInstance<CadPick.Edge>().mapNotNull { edgeRef(it.body, it.edge) }
    val faces = picks.filterIsInstance<CadPick.Face>().mapNotNull { faceRef(it.body, it.face) }
    val bodies = picks.mapNotNull { it.bodyIndex }.toSet().sorted()
    val surfaces = { scene.bodies.filter { it.shape.isSurface && !it.hidden }.map { it.id } }

    var kind = new.kind(profile)
    var field: PickField? = null
    when (val k = kind) {
        is FeatureKind.Extrude, is FeatureKind.Revolve, is FeatureKind.Sweep, is FeatureKind.SheetMetal -> field = if (profile.isEmpty) PickField.PROFILE else null
        is FeatureKind.Surface -> {
            val fromPicks = picks.mapNotNull { when (it) { is CadPick.SketchLine -> it.sketch; is CadPick.Region -> it.sketch; else -> null } }.distinct()
            var x = k.copy(sketches = if (k.kind != SurfaceKind.LOFT) fromPicks.take(1) else fromPicks)
            if (x.kind == SurfaceKind.REVOLVE) x.sketches.firstOrNull()?.let { x = x.copy(axis = AxisRef.SketchY(it)) }
            kind = x
            field = if (x.kind == SurfaceKind.LOFT || x.sketches.isEmpty()) PickField.CURVES else null
        }
        is FeatureKind.Patch -> { kind = k.copy(edges = edges); field = PickField.EDGES }
        is FeatureKind.Sew -> { kind = k.copy(bodies = bodies.ifEmpty { surfaces() }); field = PickField.BODIES }
        is FeatureKind.Thicken -> { val b = bodies.ifEmpty { surfaces() }; kind = k.copy(bodies = b); field = if (b.isEmpty()) PickField.BODIES else null }
        is FeatureKind.Loft -> { kind = k.copy(profiles = regions.groupBy { it.sketch }.map { (s, r) -> ProfileRef(s, r.map { it.point }) }); field = PickField.PROFILES }
        is FeatureKind.Fillet -> { kind = k.copy(edges = edges); field = if (edges.isEmpty()) PickField.EDGES else null }
        is FeatureKind.Chamfer -> { kind = k.copy(edges = edges); field = if (edges.isEmpty()) PickField.EDGES else null }
        is FeatureKind.Shell -> { kind = k.copy(faces = faces, body = faces.firstOrNull()?.body ?: bodies.firstOrNull() ?: 0); field = if (faces.isEmpty()) PickField.FACES else null }
        is FeatureKind.Rib -> field = if (k.sketch == null) PickField.PATH else null
        is FeatureKind.Thread -> {
            var x: FeatureKind.Thread = k
            picks.firstOrNull { faceInfo(it)?.cylindrical == true }?.let { p ->
                val info = faceInfo(p)!!; val f = p as CadPick.Face
                x = x.copy(face = faceRef(f.body, f.face), diameter = info.radius * 2, pitch = coarsePitch(info.radius * 2))
            }
            kind = x; field = if (x.face == null) PickField.FACES else null
        }
        is FeatureKind.Draft -> { kind = k.copy(faces = faces, body = faces.firstOrNull()?.body ?: bodies.firstOrNull() ?: 0); field = PickField.FACES }
        is FeatureKind.Hole -> { kind = faces.firstOrNull()?.let { f -> k.copy(face = f, points = listOf(f.centroid), direction = -f.normal) } ?: k; field = PickField.FACE }
        is FeatureKind.PushPull -> { kind = k.copy(face = faces.firstOrNull()); field = if (faces.isEmpty()) PickField.FACE else null }
        is FeatureKind.Pattern -> { kind = k.copy(bodies = bodies.ifEmpty { if (scene.bodies.isEmpty()) emptyList() else listOf(0) }); field = if (bodies.isEmpty() && scene.bodies.size > 1) PickField.BODIES else null }
        is FeatureKind.Mirror -> kind = k.copy(bodies = bodies.ifEmpty { if (scene.bodies.isEmpty()) emptyList() else listOf(0) }, plane = faces.firstOrNull()?.let { PlaneRef(PlaneBase.Face(it)) } ?: k.plane)
        is FeatureKind.Combine -> { kind = k.copy(target = bodies.firstOrNull() ?: 0, tools = bodies.drop(1)); field = if (bodies.size < 2) PickField.TOOLS else null }
        is FeatureKind.Split -> kind = k.copy(body = bodies.firstOrNull() ?: 0, plane = faces.firstOrNull()?.let { PlaneRef(PlaneBase.Face(it)) } ?: k.plane)
        is FeatureKind.Move -> { kind = k.copy(bodies = bodies.ifEmpty { if (scene.bodies.isEmpty()) emptyList() else listOf(0) }); field = if (bodies.isEmpty() && scene.bodies.size > 1) PickField.BODIES else null }
        is FeatureKind.Plane -> {
            val planar = picks.filterIsInstance<CadPick.Face>().filter { faceInfo(it)?.planar == true }.mapNotNull { faceRef(it.body, it.face) }
            val datum = picks.filterIsInstance<CadPick.Datum>().firstOrNull()?.id
            kind = when {
                planar.size == 2 -> k.copy(kind = DatumKind.MIDPLANE, faces = planar, base = k.base.copy(offset = 0.0))
                planar.isNotEmpty() -> k.copy(base = PlaneRef(PlaneBase.Face(planar[0]), 10.0))
                datum != null -> k.copy(base = PlaneRef(PlaneBase.Datum(datum), 10.0))
                else -> k
            }
        }
        is FeatureKind.Joint -> {
            val origins = picks.mapNotNull { jointOrigin(it) }
            var x: FeatureKind.Joint = k
            origins.firstOrNull()?.let { x = x.copy(moving = it) }
            if (origins.size > 1 && jointBody(origins.last()) != jointBody(x.moving)) x = x.copy(fixed = origins.last())
            kind = x
            field = if (!x.moving.isSet) PickField.JOINT_MOVING else if (!x.fixed.isSet) PickField.JOINT_FIXED else null
        }
        else -> {}
    }
    begin(kind, field)
}

/** What a tap may pick right now. */
val CadStore.pickFilter: Int get() {
    val e = edit.value ?: return PickFilter.FACES or PickFilter.EDGES or PickFilter.REGIONS or PickFilter.DATUMS
    return when (e.field) {
        null -> 0
        PickField.PROFILE, PickField.PROFILES -> PickFilter.REGIONS
        PickField.PATH, PickField.CURVES -> PickFilter.SKETCH_LINES or PickFilter.REGIONS
        PickField.AXIS, PickField.DIRECTION, PickField.DIRECTION2 -> PickFilter.EDGES or PickFilter.SKETCH_LINES
        PickField.EDGES -> if (e.feature.kind is FeatureKind.Fillet || e.feature.kind is FeatureKind.Chamfer) PickFilter.EDGES or PickFilter.FACES else PickFilter.EDGES
        PickField.FACES -> PickFilter.FACES
        PickField.FACE -> PickFilter.PLANAR_FACES
        PickField.PLANE -> PickFilter.PLANAR_FACES or PickFilter.DATUMS
        PickField.BODIES, PickField.TARGET, PickField.TOOLS -> PickFilter.BODIES
        PickField.FEATURES -> 0
        PickField.JOINT_MOVING, PickField.JOINT_FIXED -> PickFilter.FACES or PickFilter.EDGES
    }
}

/** A joint origin from a tap: a flat or round face, or a straight or round edge. */
fun CadStore.jointOrigin(p: CadPick): JointOrigin? = when (p) {
    is CadPick.Face -> faceInfo(p)?.takeIf { it.planar || it.cylindrical }?.let { faceRef(p.body, p.face) }?.let { JointOrigin(face = it) }
    is CadPick.Edge -> edgeInfo(p)?.takeIf { it.kind <= 1 }?.let { edgeRef(p.body, p.edge) }?.let { JointOrigin(edge = it) }
    else -> null
}

fun jointBody(o: JointOrigin) = o.face?.body ?: o.edge?.body

private fun <T> List<T>.toggled(item: T) = if (item in this) this - item else this + item
private fun <T> List<T>.toggledAll(items: List<T>) = if (items.isNotEmpty() && items.all { it in this }) this.filter { it !in items } else this + items.filter { it !in this }

/** Feeds a tap to the feature being edited, or to the selection. */
fun CadStore.apply(pick: CadPick?, at: V3?) {
    val e = edit.value
    if (e == null) {
        if (pick == null) { selection.value = emptyList(); return }
        selection.value = selection.value.toggled(pick)
        return
    }
    val field = e.field ?: return
    if (pick == null) return
    var nextField: PickField? = field

    fun toggleRegion(p: ProfileRef, sketch: String, pt: V2): ProfileRef {
        if (p.sketch != sketch) return ProfileRef(sketch, listOf(pt))
        val i = p.points.indexOfFirst { (it - pt).length < 1e-6 }
        return p.copy(points = if (i >= 0) p.points.filterIndexed { k, _ -> k != i } else p.points + pt)
    }
    fun planeRef(): PlaneRef? = when (pick) {
        is CadPick.Face -> faceInfo(pick)?.takeIf { it.planar }?.let { faceRef(pick.body, pick.face) }?.let { PlaneRef(PlaneBase.Face(it)) }
        is CadPick.Datum -> PlaneRef(PlaneBase.Datum(pick.id))
        else -> null
    }
    fun axis(): AxisRef? = when (pick) {
        is CadPick.SketchLine -> AxisRef.SketchLine(pick.sketch, pick.entity)
        is CadPick.Edge -> edgeInfo(pick)?.takeIf { it.kind == 0 }?.let { edgeRef(pick.body, pick.edge) }?.let { AxisRef.Edge(it) }
        else -> null
    }
    val sketchOf = when (pick) { is CadPick.SketchLine -> pick.sketch; is CadPick.Region -> pick.sketch; else -> null }
    val body = pick.bodyIndex

    val k = e.feature.kind
    val kind: FeatureKind = when {
        field == PickField.PROFILE && k is FeatureKind.Extrude -> if (pick is CadPick.Region) k.copy(profile = toggleRegion(k.profile, pick.sketch, pick.point)) else k
        field == PickField.PROFILE && k is FeatureKind.Revolve -> if (pick is CadPick.Region) {
            val other = k.profile.sketch != pick.sketch
            k.copy(profile = toggleRegion(k.profile, pick.sketch, pick.point), axis = if (other && k.axis is AxisRef.SketchY) AxisRef.SketchY(pick.sketch) else k.axis)
        } else k
        field == PickField.PROFILE && k is FeatureKind.Sweep -> { if (k.path == null) nextField = PickField.PATH; if (pick is CadPick.Region) k.copy(profile = toggleRegion(k.profile, pick.sketch, pick.point)) else k }
        field == PickField.PROFILES && k is FeatureKind.Loft -> if (pick is CadPick.Region) {
            val i = k.profiles.indexOfFirst { it.sketch == pick.sketch }
            if (i >= 0) {
                val p = toggleRegion(k.profiles[i], pick.sketch, pick.point)
                k.copy(profiles = if (p.isEmpty) k.profiles.filterIndexed { n, _ -> n != i } else k.profiles.toMutableList().also { it[i] = p })
            } else k.copy(profiles = k.profiles + ProfileRef(pick.sketch, listOf(pick.point)))
        } else k
        field == PickField.PROFILE && k is FeatureKind.SheetMetal -> if (pick is CadPick.Region) {
            nextField = null
            k.copy(profile = ProfileRef(pick.sketch, listOf(pick.point)), flanges = if (k.profile.sketch != pick.sketch) emptyList() else k.flanges)
        } else k
        field == PickField.CURVES && k is FeatureKind.Surface -> if (sketchOf != null) {
            if (k.kind == SurfaceKind.LOFT) k.copy(sketches = k.sketches.toggled(sketchOf))
            else { nextField = null; val changed = k.sketches.firstOrNull() != sketchOf; k.copy(sketches = listOf(sketchOf), axis = if (changed && k.kind == SurfaceKind.REVOLVE) AxisRef.SketchY(sketchOf) else k.axis) }
        } else k
        field == PickField.AXIS && k is FeatureKind.Surface -> axis()?.let { nextField = null; k.copy(axis = it) } ?: k
        field == PickField.EDGES && k is FeatureKind.Patch -> (pick as? CadPick.Edge)?.let { edgeRef(it.body, it.edge) }?.let { k.copy(edges = k.edges.toggled(it)) } ?: k
        field == PickField.BODIES && k is FeatureKind.Sew -> body?.let { k.copy(bodies = k.bodies.toggled(it)) } ?: k
        field == PickField.BODIES && k is FeatureKind.Thicken -> body?.let { k.copy(bodies = k.bodies.toggled(it)) } ?: k
        field == PickField.PATH && k is FeatureKind.Rib -> sketchOf?.let { nextField = null; k.copy(sketch = it) } ?: k
        field == PickField.PATH && k is FeatureKind.Sweep -> { nextField = null; sketchOf?.let { k.copy(path = it) } ?: k }
        field == PickField.AXIS && k is FeatureKind.Revolve -> axis()?.let { nextField = null; k.copy(axis = it) } ?: k
        field == PickField.AXIS && k is FeatureKind.Pattern -> axis()?.let { nextField = null; k.copy(axis = it) } ?: k
        field == PickField.AXIS && k is FeatureKind.Move -> axis()?.let { nextField = null; k.copy(axis = it) } ?: k
        field == PickField.DIRECTION && k is FeatureKind.Pattern -> axis()?.let { nextField = null; k.copy(direction = it) } ?: k
        field == PickField.DIRECTION2 && k is FeatureKind.Pattern -> axis()?.let { nextField = null; k.copy(direction2 = it) } ?: k
        field == PickField.EDGES && k is FeatureKind.Fillet -> when (pick) {
            is CadPick.Edge -> edgeRef(pick.body, pick.edge)?.let { k.copy(edges = k.edges.toggled(it)) } ?: k
            is CadPick.Face -> k.copy(edges = k.edges.toggledAll(faceBoundary(pick.body, pick.face)))
            else -> k
        }
        field == PickField.EDGES && k is FeatureKind.Chamfer -> when (pick) {
            is CadPick.Edge -> edgeRef(pick.body, pick.edge)?.let { k.copy(edges = k.edges.toggled(it)) } ?: k
            is CadPick.Face -> k.copy(edges = k.edges.toggledAll(faceBoundary(pick.body, pick.face)))
            else -> k
        }
        field == PickField.FACES && k is FeatureKind.Thread -> {
            val info = faceInfo(pick)
            if (pick is CadPick.Face && info != null) {
                val r = faceRef(pick.body, pick.face)
                if (info.cylindrical && r != null) { nextField = null; k.copy(face = r, diameter = info.radius * 2, pitch = if (k.face != r) coarsePitch(info.radius * 2) else k.pitch) }
                else { message.value = "Threads go on round faces: tap the side of a shaft or the inside of a hole."; k }
            } else k
        }
        field == PickField.FACES && k is FeatureKind.Draft -> (pick as? CadPick.Face)?.let { p -> faceRef(p.body, p.face)?.let { r ->
            val faces = if (k.faces.isNotEmpty() && k.body != p.body) emptyList() else k.faces
            k.copy(body = p.body, faces = faces.toggled(r))
        } } ?: k
        field == PickField.PLANE && k is FeatureKind.Draft -> planeRef()?.let { nextField = PickField.FACES; k.copy(plane = it) } ?: k
        field == PickField.FACES && k is FeatureKind.Shell -> (pick as? CadPick.Face)?.let { p -> faceRef(p.body, p.face)?.let { r ->
            val faces = if (k.faces.isNotEmpty() && k.body != p.body) emptyList() else k.faces
            k.copy(body = p.body, faces = faces.toggled(r))
        } } ?: k
        field == PickField.FACE && k is FeatureKind.Hole -> (pick as? CadPick.Face)?.let { p -> faceRef(p.body, p.face)?.let { r ->
            val pt = at?.let { it - r.normal * ((it - r.centroid) dot r.normal) } ?: r.centroid
            if (k.face == r) {
                val i = k.points.indexOfFirst { (it - pt).length < maxOf(k.diameter, 1.0) }
                k.copy(points = if (i >= 0) k.points.filterIndexed { n, _ -> n != i } else k.points + pt)
            } else k.copy(face = r, points = listOf(pt), direction = -r.normal)
        } } ?: k
        field == PickField.FACE && k is FeatureKind.PushPull -> (pick as? CadPick.Face)?.let { faceRef(it.body, it.face) }?.let { nextField = null; k.copy(face = it) } ?: k
        field == PickField.PLANE && k is FeatureKind.Mirror -> planeRef()?.let { nextField = null; k.copy(plane = it) } ?: k
        field == PickField.PLANE && k is FeatureKind.Split -> planeRef()?.let { nextField = null; k.copy(plane = it) } ?: k
        field == PickField.PLANE && k is FeatureKind.Plane -> planeRef()?.let { nextField = null; k.copy(base = PlaneRef(it.base, k.base.offset, k.base.flip)) } ?: k
        field == PickField.FACES && k is FeatureKind.Plane -> (pick as? CadPick.Face)?.let { p ->
            if (faceInfo(p)?.planar != true) return@let k
            val r = faceRef(p.body, p.face) ?: return@let k
            val faces = k.faces.toggled(r).takeLast(2)
            if (faces.size == 2) nextField = null
            k.copy(faces = faces)
        } ?: k
        field == PickField.AXIS && k is FeatureKind.Plane -> axis()?.let { nextField = null; k.copy(axis = it) } ?: k
        field == PickField.JOINT_MOVING && k is FeatureKind.Joint -> jointOrigin(pick)?.let { o ->
            val fixed = if (k.fixed.isSet && jointBody(k.fixed) == jointBody(o)) JointOrigin() else k.fixed
            nextField = if (fixed.isSet) null else PickField.JOINT_FIXED
            k.copy(moving = o, fixed = fixed)
        } ?: k
        field == PickField.JOINT_FIXED && k is FeatureKind.Joint -> jointOrigin(pick)?.let { o ->
            if (jointBody(o) == jointBody(k.moving)) { message.value = "Pick a face or edge on the other body"; return }
            nextField = if (k.moving.isSet) null else PickField.JOINT_MOVING
            k.copy(fixed = o)
        } ?: k
        field == PickField.BODIES && k is FeatureKind.Pattern -> body?.let { k.copy(bodies = k.bodies.toggled(it), features = emptyList()) } ?: k
        field == PickField.BODIES && k is FeatureKind.Mirror -> body?.let { k.copy(bodies = k.bodies.toggled(it), features = emptyList()) } ?: k
        field == PickField.BODIES && k is FeatureKind.Move -> body?.let { k.copy(bodies = k.bodies.toggled(it)) } ?: k
        field == PickField.BODIES && k is FeatureKind.Split -> body?.let { nextField = null; k.copy(body = it) } ?: k
        field == PickField.TARGET && k is FeatureKind.Combine -> body?.let { nextField = PickField.TOOLS; k.copy(target = it, tools = k.tools - it) } ?: k
        field == PickField.TOOLS && k is FeatureKind.Combine -> body?.takeIf { it != k.target }?.let { k.copy(tools = k.tools.toggled(it)) } ?: k
        else -> return
    }
    updateKind { kind }
    if (nextField != field) setField(nextField)
}

/** Adds or removes a feature from a pattern or mirror, from the history. */
fun CadStore.toggleFeatureInEdit(id: String) {
    val e = edit.value ?: return
    if (e.field != PickField.FEATURES) return
    updateKind { k ->
        when (k) {
            is FeatureKind.Pattern -> if (id in k.features) k.copy(features = k.features - id) else k.copy(features = k.features + id, bodies = emptyList())
            is FeatureKind.Mirror -> if (id in k.features) k.copy(features = k.features - id) else k.copy(features = k.features + id, bodies = emptyList())
            else -> k
        }
    }
}

/** Whether a feature has what it needs to be added. */
fun isComplete(k: FeatureKind): Boolean = when (k) {
    is FeatureKind.Extrude -> !k.profile.isEmpty
    is FeatureKind.Revolve -> !k.profile.isEmpty
    is FeatureKind.Sweep -> !k.profile.isEmpty && k.path != null
    is FeatureKind.Loft -> k.profiles.size >= 2
    is FeatureKind.Fillet -> k.edges.isNotEmpty()
    is FeatureKind.Chamfer -> k.edges.isNotEmpty()
    is FeatureKind.Hole -> k.face != null && k.points.isNotEmpty()
    is FeatureKind.Pattern -> k.bodies.isNotEmpty() || k.features.isNotEmpty()
    is FeatureKind.Mirror -> k.bodies.isNotEmpty() || k.features.isNotEmpty()
    is FeatureKind.PushPull -> k.face != null
    is FeatureKind.Combine -> k.tools.isNotEmpty()
    is FeatureKind.Move -> k.bodies.isNotEmpty()
    is FeatureKind.Plane -> k.kind != DatumKind.MIDPLANE || k.faces.size == 2
    is FeatureKind.Joint -> k.moving.isSet && k.fixed.isSet
    is FeatureKind.SheetMetal -> !k.profile.isEmpty
    is FeatureKind.Surface -> if (k.kind == SurfaceKind.LOFT) k.sketches.size >= 2 else k.sketches.isNotEmpty()
    is FeatureKind.Patch -> k.edges.size >= 2
    is FeatureKind.Sew -> k.bodies.isNotEmpty()
    is FeatureKind.Thicken -> k.bodies.isNotEmpty()
    is FeatureKind.Draft -> k.faces.isNotEmpty()
    is FeatureKind.Thread -> k.face != null
    is FeatureKind.Rib -> k.sketch != null
    else -> true
}

/** Plain-language measurements for one or two picks. */
suspend fun measure(picks: List<CadPick>, scene: CadScene): List<String> {
    fun face(p: CadPick) = (p as? CadPick.Face)?.let { scene.bodies.getOrNull(it.body)?.faces?.getOrNull(it.face - 1) }
    fun edge(p: CadPick) = (p as? CadPick.Edge)?.let { scene.bodies.getOrNull(it.body)?.edges?.getOrNull(it.edge - 1) }
    fun single(p: CadPick): List<String> {
        face(p)?.let { f -> return listOfNotNull("Area ${CadFormat.number(f.area, 2)} mm²", if (f.cylindrical) "Radius ${CadFormat.mm(f.radius)}, ⌀${CadFormat.mm(f.radius * 2)}" else null) }
        edge(p)?.let { e -> return listOfNotNull("Length ${CadFormat.mm(e.length)}", if (e.kind == 1) "Radius ${CadFormat.mm(e.radius)}, ⌀${CadFormat.mm(e.radius * 2)}" else null) }
        return emptyList()
    }
    val first = picks.firstOrNull() ?: return emptyList()
    if (picks.size != 2) return single(first)
    val second = picks[1]
    val lines = mutableListOf<String>()
    val d = runCatching {
        Kernel.run {
            fun shape(p: CadPick): BRep? {
                val whole = p.bodyIndex?.let { scene.bodies.getOrNull(it) }?.shape ?: return null
                return when (p) {
                    is CadPick.Face -> runCatching { Kernel.subFace(whole, p.face) }.getOrNull()
                    is CadPick.Edge -> runCatching { Kernel.subEdge(whole, p.edge) }.getOrNull()
                    is CadPick.Body -> whole
                    else -> null
                }
            }
            val a = shape(first); val b = shape(second)
            if (a != null && b != null) Kernel.distance(a, b) else null
        }
    }.getOrNull()
    if (d != null) {
        lines += "Distance ${CadFormat.mm(d.first)}"
        val delta = d.third - d.second
        if (d.first > 1e-6) lines += "ΔX ${CadFormat.number(kotlin.math.abs(delta.x), 2)}  ΔY ${CadFormat.number(kotlin.math.abs(delta.y), 2)}  ΔZ ${CadFormat.number(kotlin.math.abs(delta.z), 2)}"
    }
    val dirs = listOf(first, second).mapNotNull { p -> face(p)?.takeIf { it.planar }?.normal ?: edge(p)?.takeIf { it.kind == 0 }?.tangent }
    if (dirs.size == 2 && dirs[0].length > 0 && dirs[1].length > 0) {
        val c = kotlin.math.abs(dirs[0].normalized dot dirs[1].normalized)
        lines += "Angle ${CadFormat.degrees(kotlin.math.acos(minOf(1.0, c)))}"
    }
    return lines
}
