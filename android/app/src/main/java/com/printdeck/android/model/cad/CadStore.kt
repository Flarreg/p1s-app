package com.printdeck.android.model.cad

import android.content.Context
import android.util.Base64
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.builtins.ListSerializer
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin

// The CAD tab's state, as the iPad's CadStore.swift: the open document and
// its undo history, the built scene, what is picked, and the feature being
// edited.

/** Something picked in the viewport. */
sealed class CadPick {
    data class Face(val body: Int, val face: Int) : CadPick()
    data class Edge(val body: Int, val edge: Int) : CadPick()
    data class Body(val index: Int) : CadPick()
    data class Region(val sketch: String, val point: V2) : CadPick()
    data class SketchLine(val sketch: String, val entity: Int) : CadPick()
    data class Datum(val id: String) : CadPick()

    val bodyIndex: Int? get() = when (this) { is Face -> body; is Edge -> body; is Body -> index; else -> null }
}

/** What a tap in the viewport may pick. */
object PickFilter {
    const val FACES = 1; const val EDGES = 2; const val BODIES = 4; const val REGIONS = 8
    const val SKETCH_LINES = 16; const val PLANAR_FACES = 32; const val DATUMS = 64
    const val ALL = FACES or EDGES or BODIES or REGIONS or DATUMS
}

/** A body as drawn: its triangles and the facts needed to make references. */
class SceneBody(
    val id: Int, val name: String, val shape: BRep, val mesh: KernelMesh, val faces: List<FaceInfo>, val edges: List<EdgeInfo>,
    val properties: MassProperties?, val hidden: Boolean, val colorHex: String?, val origin: String?,
)

class SceneRegion(val region: SketchRegion, /** Triangles in model space, x y z per corner. */ val triangles: FloatArray)

class SceneCurve(val points: List<V3>, val construction: Boolean, val entity: Int)

class SceneSketch(val id: String, val name: String, val frame: CadFrame, val data: SketchData, val report: SolveReport, val regions: List<SceneRegion>, val curves: List<SceneCurve>)

class SceneDatum(val id: String, val name: String, val frame: CadFrame)

class CadScene(
    val bodies: List<SceneBody> = emptyList(),
    val sketches: List<SceneSketch> = emptyList(),
    val datums: List<SceneDatum> = emptyList(),
    val errors: Map<String, String> = emptyMap(),
    val bounds: Pair<V3, V3>? = null,
    /** Bumped on every build, so views know to redraw. */
    val generation: Int = 0,
)

enum class PickField { PROFILE, PROFILES, PATH, AXIS, EDGES, FACES, FACE, PLANE, BODIES, TARGET, TOOLS, FEATURES, DIRECTION, DIRECTION2, JOINT_MOVING, JOINT_FIXED, CURVES }

/** A feature being made or changed in the inspector. */
data class EditSession(
    /** Index of the feature being changed, or null for a new one. */
    val index: Int?,
    val feature: CadFeature,
    /** Which selection field taps fill, if any. */
    val field: PickField?,
) { val isNew get() = index == null }

@Serializable data class CadDocSummary(val id: String, val name: String, val modified: Long)

class CadStore(context: Context) {
    private val appContext: Context = context.applicationContext
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val folder = File(context.filesDir, "CAD").apply { mkdirs() }
    private val indexFile = File(folder, "index.json")
    private fun fileFor(id: String) = File(folder, "$id.p1scad")
    val exportDir = File(context.cacheDir, "cad-export")

    private val _doc: MutableStateFlow<CadDocument>
    val doc: StateFlow<CadDocument> get() = _doc
    private val _documents = MutableStateFlow<List<CadDocSummary>>(emptyList())
    val documents: StateFlow<List<CadDocSummary>> = _documents
    private val _scene = MutableStateFlow(CadScene())
    val scene: StateFlow<CadScene> = _scene
    private val _building = MutableStateFlow(false)
    val building: StateFlow<Boolean> = _building
    var buildMillis = 0; private set
    val selection = MutableStateFlow<List<CadPick>>(emptyList())
    private val _edit = MutableStateFlow<EditSession?>(null)
    val edit: StateFlow<EditSession?> = _edit
    private val _sketch = MutableStateFlow<SketchEditorModel?>(null)
    val sketch: StateFlow<SketchEditorModel?> = _sketch
    val message = MutableStateFlow<String?>(null)
    /** Bumped when undo or redo names change, so menus can recompose. */
    private val _history = MutableStateFlow(0)
    val history: StateFlow<Int> = _history

    private val undoStack = ArrayDeque<Pair<String, CadDocument>>()
    private val redoStack = ArrayDeque<Pair<String, CadDocument>>()
    val undoName: String? get() = _sketch.value?.let { it.undoName } ?: undoStack.lastOrNull()?.first
    val redoName: String? get() = _sketch.value?.let { it.redoName } ?: redoStack.lastOrNull()?.first

    private val builder = CadBuilder()
    private var meshCache = HashMap<BRep, MeshEntry>()
    private var buildPending = false
    private var gestureStart: CadDocument? = null
    private var saveJob: Job? = null
    /** The state the scene came from, for references. */
    var lastState = BuildState(); private set

    private class MeshEntry(val mesh: KernelMesh, val faces: List<FaceInfo>, val edges: List<EdgeInfo>, val props: MassProperties?)

    init {
        val list = runCatching { CadJson.decodeFromString(ListSerializer(CadDocSummary.serializer()), indexFile.readText()) }.getOrDefault(emptyList())
            .sortedByDescending { it.modified }
        val first = list.firstOrNull()?.let { runCatching { CadJson.decodeFromString(CadDocument.serializer(), fileFor(it.id).readText()) }.getOrNull() }
        _doc = MutableStateFlow(first ?: CadDocument(name = "Part 1"))
        _documents.value = list
        if (Kernel.available) rebuild()
    }

    private fun bumpHistory() { _history.value++ }

    // Documents

    fun newDocument() {
        flushSave()
        var n = _documents.value.size + 1
        while (_documents.value.any { it.name == "Part $n" }) n++
        open(CadDocument(name = "Part $n"))
        save()
    }

    fun openDocument(id: String) {
        if (id == _doc.value.id) return
        flushSave()
        runCatching { CadJson.decodeFromString(CadDocument.serializer(), fileFor(id).readText()) }
            .onSuccess { open(it) }.onFailure { message.value = "Couldn't open that design" }
    }

    private fun open(d: CadDocument) {
        _edit.value = null; _sketch.value = null; selection.value = emptyList()
        undoStack.clear(); redoStack.clear(); bumpHistory()
        _doc.value = d
        scope.launch { Kernel.run { builder.reset() } }
        meshCache = HashMap()
        rebuild()
    }

    fun duplicateDocument() {
        flushSave()
        open(_doc.value.copy(id = newId(), name = _doc.value.name + " copy"))
        save()
    }

    fun deleteDocument(id: String) {
        fileFor(id).delete()
        _documents.value = _documents.value.filter { it.id != id }
        writeIndex()
        if (id == _doc.value.id) _documents.value.firstOrNull()?.let { openDocument(it.id) } ?: newDocument()
    }

    fun rename(name: String) {
        val t = name.trim()
        if (t.isEmpty() || t == _doc.value.name) return
        mutate("Rename") { it.copy(name = t) }
    }

    private fun save() {
        saveJob?.cancel()
        val d = _doc.value
        saveJob = scope.launch {
            delay(400)
            withContext(Dispatchers.IO) { writeDoc(d) }
        }
        val list = _documents.value.toMutableList()
        val i = list.indexOfFirst { it.id == d.id }
        if (i >= 0) list[i] = CadDocSummary(d.id, d.name, d.modified) else list.add(0, CadDocSummary(d.id, d.name, d.modified))
        _documents.value = list
        writeIndex()
    }

    private fun writeDoc(d: CadDocument) {
        val tmp = File(folder, "${d.id}.tmp")
        tmp.writeText(CadJson.encodeToString(CadDocument.serializer(), d))
        tmp.renameTo(fileFor(d.id))
    }

    private fun flushSave() {
        val job = saveJob ?: return
        job.cancel(); saveJob = null
        runCatching { writeDoc(_doc.value) }
    }

    private fun writeIndex() {
        runCatching { indexFile.writeText(CadJson.encodeToString(ListSerializer(CadDocSummary.serializer()), _documents.value)) }
    }

    // Changes and undo

    /** Changes the document as one undo step. */
    fun mutate(name: String, rebuild: Boolean = true, change: (CadDocument) -> CadDocument) {
        val before = _doc.value
        val next = change(before)
        if (next == before) return
        if (gestureStart == null) {
            undoStack.addLast(name to before)
            while (undoStack.size > 100) undoStack.removeFirst()
        }
        redoStack.clear()
        _doc.value = next.copy(modified = System.currentTimeMillis())
        bumpHistory()
        save()
        if (rebuild) rebuild()
    }

    /** Starts a drag whose many small changes undo as one step. */
    fun beginGesture() { gestureStart = _doc.value }

    fun endGesture(name: String) {
        val start = gestureStart ?: return
        gestureStart = null
        if (start != _doc.value) {
            undoStack.addLast(name to start)
            while (undoStack.size > 100) undoStack.removeFirst()
            bumpHistory()
        }
    }

    /** A change that follows from another one, so it isn't an undo step of its own. */
    fun mutateQuietly(change: (CadDocument) -> CadDocument) {
        val next = change(_doc.value)
        if (next == _doc.value) return
        _doc.value = next
        save()
    }

    fun undo() {
        _sketch.value?.let { it.undo(); bumpHistory(); return }
        if (_edit.value != null) return
        val step = undoStack.removeLastOrNull() ?: return
        redoStack.addLast(step.first to _doc.value)
        _doc.value = step.second
        selection.value = emptyList()
        bumpHistory(); save(); rebuild()
    }

    fun redo() {
        _sketch.value?.let { it.redo(); bumpHistory(); return }
        if (_edit.value != null) return
        val step = redoStack.removeLastOrNull() ?: return
        undoStack.addLast(step.first to _doc.value)
        _doc.value = step.second
        selection.value = emptyList()
        bumpHistory(); save(); rebuild()
    }

    // Building

    /** The document as it should be built now: with the feature being edited. */
    private val buildDoc: CadDocument get() {
        val d = _doc.value
        val e = _edit.value ?: return d
        val i = e.index
        return if (i != null && i in d.features.indices) {
            // While picking, show what the feature starts from.
            d.copy(features = d.features.toMutableList().also { it[i] = e.feature }, rollback = if (e.field == null) i + 1 else i)
        } else {
            val at = d.activeCount
            if (e.field == null) d.copy(features = d.features.toMutableList().also { it.add(at, e.feature) }, rollback = at + 1)
            else d.copy(rollback = at)
        }
    }

    /** The build to draw a sketch over: everything above it. */
    fun baseDoc(before: Int?) = _doc.value.copy(rollback = before ?: _doc.value.activeCount)

    fun rebuild() {
        if (!Kernel.available) return
        if (_building.value) { buildPending = true; return }
        _building.value = true
        val d = buildDoc
        val start = System.currentTimeMillis()
        val showAllSketches = _edit.value?.field in setOf(PickField.PROFILE, PickField.PROFILES, PickField.PATH, PickField.AXIS, PickField.PLANE, PickField.CURVES)
        val hiddenSketches = if (showAllSketches) emptySet() else d.hiddenSketches
        val editingId = _edit.value?.feature?.id
        val cache = meshCache
        scope.launch {
            val result = runCatching {
                Kernel.run {
                    val state = builder.build(d)
                    val newCache = HashMap<BRep, MeshEntry>()
                    val bodies = mutableListOf<SceneBody>()
                    var lo = V3(Double.POSITIVE_INFINITY, Double.POSITIVE_INFINITY, Double.POSITIVE_INFINITY); var hi = -lo
                    fun grow(p: V3) { lo = V3(min(lo.x, p.x), min(lo.y, p.y), min(lo.z, p.z)); hi = V3(max(hi.x, p.x), max(hi.y, p.y), max(hi.z, p.z)) }
                    for ((i, b) in state.bodies.withIndex()) {
                        val entry = cache[b.shape] ?: run {
                            val props = Kernel.properties(b.shape)
                            val diag = props?.size?.length ?: 100.0
                            val mesh = runCatching { Kernel.mesh(b.shape, (diag * 0.0015).coerceIn(0.01, 0.4), 0.3) }.getOrDefault(KernelMesh())
                            MeshEntry(mesh, (1..b.shape.faceCount).mapNotNull { Kernel.faceInfo(b.shape, it) },
                                (1..b.shape.edgeCount).mapNotNull { Kernel.edgeInfo(b.shape, it) }, props)
                        }
                        newCache[b.shape] = entry
                        entry.props?.let { grow(it.min); grow(it.max) }
                        bodies += SceneBody(i, d.bodyNames[i] ?: b.name, b.shape, entry.mesh, entry.faces, entry.edges, entry.props,
                            i in d.hiddenBodies, d.bodyColors[i], b.origin)
                    }
                    val sketches = mutableListOf<SceneSketch>()
                    val datums = mutableListOf<SceneDatum>()
                    for (f in d.features.take(d.activeCount)) {
                        if (f.id in hiddenSketches && f.id != editingId) continue
                        if (f.kind is FeatureKind.Sketch) state.sketches[f.id]?.let { sk ->
                            val ss = sceneSketch(f, sk)
                            sketches += ss
                            ss.curves.forEach { c -> c.points.forEach(::grow) }
                        }
                        if (f.kind is FeatureKind.Plane) state.planes[f.id]?.let { datums += SceneDatum(f.id, f.name, it) }
                    }
                    Triple(state, CadScene(bodies, sketches, datums, state.errors.toMap(), if (lo.x.isFinite()) lo to hi else null), newCache)
                }
            }
            result.getOrNull()?.let { (state, built, newCache) ->
                val next = CadScene(built.bodies, built.sketches, built.datums, built.errors, built.bounds, _scene.value.generation + 1)
                _scene.value = next
                lastState = state
                meshCache = newCache
                // Picks of bodies that no longer exist go.
                selection.value = selection.value.filter { p -> p.bodyIndex?.let { it < next.bodies.size } ?: true }
            }
            result.exceptionOrNull()?.let { message.value = it.message }
            buildMillis = (System.currentTimeMillis() - start).toInt()
            _building.value = false
            if (buildPending) { buildPending = false; rebuild() }
        }
    }

    /** Drawn sketches by feature, so an unchanged sketch isn't meshed again on every rebuild. Kernel thread only. */
    private val drawnSketches = HashMap<String, Triple<Triple<CadFrame, SketchData, String>, SceneSketch, Unit>>()

    private fun sceneSketch(f: CadFeature, sk: BuiltSketch): SceneSketch {
        val key = Triple(sk.frame, sk.data, f.name)
        drawnSketches[f.id]?.let { if (it.first == key) return it.second.let { s -> SceneSketch(s.id, s.name, s.frame, s.data, sk.report, s.regions, s.curves) } }
        val scene = drawSketch(f, sk)
        if (drawnSketches.size > 64) drawnSketches.clear()
        drawnSketches[f.id] = Triple(key, scene, Unit)
        return scene
    }

    private fun drawSketch(f: CadFeature, sk: BuiltSketch): SceneSketch {
        val regions = sk.regions.map { r ->
            val tris = runCatching {
                val m = Kernel.mesh(builder.faceOf(sk.frame, r), 0.05, 0.3)
                FloatArray(m.indices.size * 3) { n -> m.positions[m.indices[n / 3] * 3 + n % 3] }
            }.getOrDefault(FloatArray(0))
            SceneRegion(r, tris)
        }
        val pts = sk.data.points
        fun p(i: Int?) = i?.let { pts.getOrNull(it)?.v }
        val curves = sk.data.entities.mapIndexedNotNull { n, e ->
            val poly: List<V2> = when (e.kind) {
                SketchEntity.Kind.LINE -> { val a = p(e.a); val b = p(e.b); if (a != null && b != null) listOf(a, b) else emptyList() }
                SketchEntity.Kind.CIRCLE -> { val c = p(e.center); val r = e.radius; if (c != null && r != null) (0..64).map { k -> c + V2(cos(k / 64.0 * 2 * Math.PI), sin(k / 64.0 * 2 * Math.PI)) * r } else emptyList() }
                SketchEntity.Kind.ARC -> {
                    val c = p(e.center); val s = p(e.start); val t = p(e.end)
                    if (c == null || s == null || t == null) emptyList() else {
                        val r = (s - c).length
                        val a0 = atan2(s.y - c.y, s.x - c.x)
                        var a1 = atan2(t.y - c.y, t.x - c.x)
                        if (a1 <= a0) a1 += 2 * Math.PI
                        val k = max(8, ((a1 - a0) / (2 * Math.PI) * 64).toInt())
                        (0..k).map { j -> val a = a0 + (a1 - a0) * j / k; c + V2(cos(a), sin(a)) * r }
                    }
                }
                SketchEntity.Kind.SPLINE -> sk.data.splineSamples(e)
            }
            if (poly.isEmpty()) null else SceneCurve(poly.map { sk.frame.point(it) }, e.construction, n)
        }
        return SceneSketch(f.id, f.name, sk.frame, sk.data, sk.report, regions, curves)
    }

    // References from picks

    fun faceRef(body: Int, face: Int): FaceRef? {
        val i = _scene.value.bodies.getOrNull(body)?.faces?.getOrNull(face - 1) ?: return null
        return FaceRef(body, i.centroid, i.normal, i.area)
    }

    fun edgeRef(body: Int, edge: Int): EdgeRef? {
        val i = _scene.value.bodies.getOrNull(body)?.edges?.getOrNull(edge - 1) ?: return null
        return EdgeRef(body, i.mid, i.tangent, i.length)
    }

    /** The edges around a face, seams left out, as references. Kernel call, quick. */
    fun faceBoundary(body: Int, face: Int): List<EdgeRef> {
        val b = _scene.value.bodies.getOrNull(body) ?: return emptyList()
        return Kernel.faceEdges(b.shape, face).mapNotNull { e -> if (b.edges.getOrNull(e - 1)?.seam == false) edgeRef(body, e) else null }
    }

    fun faceInfo(p: CadPick): FaceInfo? = (p as? CadPick.Face)?.let { _scene.value.bodies.getOrNull(it.body)?.faces?.getOrNull(it.face - 1) }
    fun edgeInfo(p: CadPick): EdgeInfo? = (p as? CadPick.Edge)?.let { _scene.value.bodies.getOrNull(it.body)?.edges?.getOrNull(it.edge - 1) }

    fun featureError(id: String) = _scene.value.errors[id]

    // Parameters

    val parameterValues get() = ParameterValues(_doc.value.parameterList)

    fun setParameters(list: List<CadParameter>) {
        mutate("Parameters") { it.copy(parameters = list.ifEmpty { null }) }
        _sketch.value?.variables = parameterValues.values
    }

    fun setExpression(key: String, text: String?) = updateEdit { f ->
        val all = (f.expressions ?: emptyMap()).toMutableMap()
        if (text == null) all.remove(key) else all[key] = text
        f.copy(expressions = all.ifEmpty { null })
    }

    // Features

    fun setRollback(index: Int?) {
        val count = _doc.value.features.size
        mutate("Move the timeline marker") { it.copy(rollback = index?.let { i -> if (i >= count) null else max(0, i) }) }
    }

    fun toggleSuppressed(id: String) {
        val i = _doc.value.index(id) ?: return
        val f = _doc.value.features[i]
        mutate(if (f.suppressed) "Unsuppress" else "Suppress") { d -> d.copy(features = d.features.toMutableList().also { it[i] = f.copy(suppressed = !f.suppressed) }) }
    }

    fun deleteFeature(id: String) {
        val i = _doc.value.index(id) ?: return
        mutate("Delete ${_doc.value.features[i].name}") { d ->
            d.copy(features = d.features.toMutableList().also { it.removeAt(i) }, rollback = d.rollback?.let { r -> if (r > i) r - 1 else r }, hiddenSketches = d.hiddenSketches - id)
        }
    }

    fun renameFeature(id: String, name: String) {
        val i = _doc.value.index(id) ?: return
        val n = name.trim()
        if (n.isEmpty()) return
        mutate("Rename") { d -> d.copy(features = d.features.toMutableList().also { it[i] = it[i].copy(name = n) }) }
    }

    fun moveFeature(from: Int, to: Int) {
        if (from == to) return
        mutate("Reorder") { d -> d.copy(features = d.features.toMutableList().also { val f = it.removeAt(from); it.add(to.coerceIn(0, it.size), f) }) }
    }

    fun toggleBodyHidden(i: Int) = mutate(if (i in _doc.value.hiddenBodies) "Show body" else "Hide body") { d ->
        d.copy(hiddenBodies = if (i in d.hiddenBodies) d.hiddenBodies - i else d.hiddenBodies + i)
    }

    fun toggleSketchHidden(id: String) = mutate(if (id in _doc.value.hiddenSketches) "Show sketch" else "Hide sketch") { d ->
        d.copy(hiddenSketches = if (id in d.hiddenSketches) d.hiddenSketches - id else d.hiddenSketches + id)
    }

    fun renameBody(i: Int, name: String) {
        val n = name.trim()
        mutate("Rename body") { d -> d.copy(bodyNames = if (n.isEmpty()) d.bodyNames - i else d.bodyNames + (i to n)) }
    }

    fun setBodyColor(i: Int, hex: String?) = mutate("Body color") { d -> d.copy(bodyColors = if (hex == null) d.bodyColors - i else d.bodyColors + (i to hex)) }

    /** Starts a new feature in the inspector. */
    fun begin(kind: FeatureKind, field: PickField?) {
        _sketch.value = null
        _edit.value = EditSession(null, CadFeature(name = _doc.value.nextName(kind), kind = kind), field)
        rebuild()
    }

    fun beginEditing(id: String) {
        val i = _doc.value.index(id) ?: return
        val k = _doc.value.features[i].kind
        if (k is FeatureKind.Sketch) { openSketch(i, k.plane, k.sketch); return }
        _edit.value = EditSession(i, _doc.value.features[i], null)
        selection.value = emptyList()
        rebuild()
    }

    fun updateEdit(change: (CadFeature) -> CadFeature) {
        val e = _edit.value ?: return
        val f = change(e.feature)
        if (f == e.feature) return
        _edit.value = e.copy(feature = f)
        rebuild()
    }

    fun updateKind(change: (FeatureKind) -> FeatureKind) = updateEdit { it.copy(kind = change(it.kind)) }

    fun setField(field: PickField?) {
        val e = _edit.value ?: return
        if (e.field == field) return
        _edit.value = e.copy(field = field)
        selection.value = emptyList()
        rebuild()
    }

    fun commitEdit() {
        val e = _edit.value ?: return
        _edit.value = null
        selection.value = emptyList()
        val consumed: List<String> = when (val k = e.feature.kind) {
            is FeatureKind.Extrude -> listOf(k.profile.sketch)
            is FeatureKind.Revolve -> listOf(k.profile.sketch)
            is FeatureKind.Sweep -> listOf(k.profile.sketch) + listOfNotNull(k.path)
            is FeatureKind.Rib -> listOfNotNull(k.sketch)
            is FeatureKind.Loft -> k.profiles.map { it.sketch }
            is FeatureKind.SheetMetal -> listOf(k.profile.sketch)
            is FeatureKind.Surface -> k.sketches
            else -> emptyList()
        }
        val i = e.index
        if (i != null) mutate("Edit ${e.feature.name}") { d -> d.copy(features = d.features.toMutableList().also { it[i] = e.feature }) }
        else mutate(e.feature.kind.typeName) { d ->
            val at = d.activeCount
            d.copy(features = d.features.toMutableList().also { it.add(at, e.feature) }, rollback = d.rollback?.plus(1), hiddenSketches = d.hiddenSketches + consumed)
        }
        rebuild()
    }

    fun cancelEdit() { _edit.value = null; selection.value = emptyList(); rebuild() }

    // Sketches

    fun newSketch(plane: PlaneRef) { _edit.value = null; selection.value = emptyList(); openSketch(null, plane, SketchData()) }

    private fun openSketch(index: Int?, plane: PlaneRef, data: SketchData) {
        val base = baseDoc(index)
        scope.launch {
            val frame = runCatching { Kernel.run { builder.resolvePlane(plane, builder.build(base)) } }.getOrDefault(CadFrame.XY)
            val name = index?.let { _doc.value.features[it].name } ?: _doc.value.nextName(FeatureKind.Sketch(plane, data))
            // Settings › CAD › Size new shapes.
            val sizeNew = (appContext as? com.printdeck.android.PrintDeckApp)?.settings?.bool(com.printdeck.android.model.SettingKey.cadAutoDimensions) ?: true
            val editor = SketchEditorModel(index, plane, frame, data, name, sizeNew)
            editor.reference = projectedEdges(_scene.value, frame)
            editor.variables = parameterValues.values
            _sketch.value = editor
            bumpHistory()
            rebuild()
        }
    }

    /** Body edges flattened onto the sketch plane, drawn faintly as a guide. */
    private fun projectedEdges(scene: CadScene, frame: CadFrame): List<List<V2>> {
        val out = mutableListOf<List<V2>>()
        for (b in scene.bodies) {
            if (b.hidden) continue
            val m = b.mesh
            for (e in 0 until m.edgeCount) {
                val s = m.edgeStarts[e]; val t = m.edgeStarts[e + 1]
                if (t - s < 2) continue
                out += (s until t).map { k -> frame.local(V3(m.edgePoints[k * 3].toDouble(), m.edgePoints[k * 3 + 1].toDouble(), m.edgePoints[k * 3 + 2].toDouble())) }
            }
        }
        return out
    }

    fun finishSketch() {
        val s = _sketch.value ?: return
        val kind = FeatureKind.Sketch(s.plane, s.data.value)
        _sketch.value = null
        val i = s.index
        if (i != null && i in _doc.value.features.indices) {
            val id = _doc.value.features[i].id
            mutate("Edit ${s.name}") { d -> d.copy(features = d.features.toMutableList().also { it[i] = it[i].copy(kind = kind) }, hiddenSketches = d.hiddenSketches - id) }
        } else mutate("Sketch") { d ->
            val at = d.activeCount
            d.copy(features = d.features.toMutableList().also { it.add(at, CadFeature(name = s.name, kind = kind)) }, rollback = d.rollback?.plus(1))
        }
        bumpHistory()
        rebuild()
    }

    fun cancelSketch() { _sketch.value = null; bumpHistory(); rebuild() }

    /** Construction planes above the feature being edited, for plane pickers. */
    val datumFeatures get() = _doc.value.features.take(_edit.value?.index ?: _doc.value.activeCount).filter { it.kind.isPlane }

    /** A plane's name, with a construction plane's own name. */
    fun planeTitle(ref: PlaneRef): String {
        val b = ref.base as? PlaneBase.Datum ?: return ref.title
        val f = _doc.value.feature(b.id) ?: return ref.title
        return if (kotlin.math.abs(ref.offset) > 1e-9) "${f.name}, offset ${CadFormat.mm(ref.offset)}" else f.name
    }

    /** The sketches built so far, newest first, for profile pickers. */
    val sketchFeatures get() = _doc.value.features.take(_doc.value.activeCount).filter { it.kind.isSketch }.reversed()

    // Output

    /** Bodies as finely meshed triangles for printing. */
    suspend fun exportBodies(visibleOnly: Boolean = true): List<uniffi.p1s_ffi.CadBody> {
        val bodies = _scene.value.bodies.filter { !visibleOnly || !it.hidden }
        if (bodies.isEmpty()) throw CadError("There are no bodies to export")
        return Kernel.run {
            bodies.map { b ->
                if (b.shape.solidCount <= 0) throw CadError(if (b.shape.isSurface) "${b.name} is a surface. Thicken it, or sew it closed, so it can be printed." else "${b.name} isn't a closed solid")
                val diag = b.properties?.size?.length ?: 100.0
                val m = Kernel.mesh(b.shape, (diag * 0.0005).coerceIn(0.005, 0.05), 0.15)
                val pos = ByteBuffer.allocate(m.positions.size * 4).order(ByteOrder.LITTLE_ENDIAN).also { buf -> m.positions.forEach { buf.putFloat(it) } }.array()
                val idx = ByteBuffer.allocate(m.indices.size * 4).order(ByteOrder.LITTLE_ENDIAN).also { buf -> m.indices.forEach { buf.putInt(it) } }.array()
                uniffi.p1s_ffi.CadBody(b.name, pos, idx)
            }
        }
    }

    private fun exportFile(ext: String): File {
        exportDir.mkdirs()
        return File(exportDir, "${_doc.value.name.replace('/', '-').replace(':', '-')}.$ext")
    }

    suspend fun export3mf(): File { val data = withContext(Dispatchers.Default) { uniffi.p1s_ffi.cadExport3mf(exportBodies()) }; return exportFile("3mf").also { it.writeBytes(data) } }
    suspend fun exportStl(): File { val data = withContext(Dispatchers.Default) { uniffi.p1s_ffi.cadExportStl(exportBodies()) }; return exportFile("stl").also { it.writeBytes(data) } }

    suspend fun exportStep(): File {
        val bodies = _scene.value.bodies.filter { !it.hidden }
        if (bodies.isEmpty()) throw CadError("There are no bodies to export")
        val file = exportFile("step")
        Kernel.run { Kernel.writeStep(bodies.map { it.shape }, bodies.map { it.name }, file) }
        return file
    }

    /** Adds a STEP file as an import feature. */
    fun importStep(data: ByteArray, name: String) {
        val feature = CadFeature(name = name, kind = FeatureKind.ImportStep(name, Base64.encodeToString(data, Base64.NO_WRAP)))
        mutate("Import $name") { d ->
            val at = d.activeCount
            d.copy(features = d.features.toMutableList().also { it.add(at, feature) }, rollback = d.rollback?.plus(1))
        }
    }

    /** Every pair of visible bodies that overlap, with the shared volume. */
    suspend fun interference(): List<Triple<Int, Int, Double>> {
        val shown = _scene.value.bodies.filter { !it.hidden }
        return runCatching {
            Kernel.run {
                val out = mutableListOf<Triple<Int, Int, Double>>()
                for (i in shown.indices) for (k in i + 1 until shown.size) {
                    val p = shown[i].properties; val q = shown[k].properties
                    if (p != null && q != null && (p.max.x < q.min.x || q.max.x < p.min.x || p.max.y < q.min.y || q.max.y < p.min.y || p.max.z < q.min.z || q.max.z < p.min.z)) continue
                    val common = runCatching { Kernel.boolean(shown[i].shape, shown[k].shape, Kernel.BoolOp.COMMON) }.getOrNull() ?: continue
                    val v = Kernel.properties(common)?.volume ?: continue
                    if (v > 1e-6) out += Triple(shown[i].id, shown[k].id, v)
                }
                out.sortedByDescending { it.third }
            }
        }.getOrDefault(emptyList())
    }

    /** Changes the driven value of the joint being edited, for the drive slider. */
    fun driveJoint(value: Double) = updateEdit { f ->
        val j = f.kind as? FeatureKind.Joint ?: return@updateEdit f
        val k = if (j.kind.drivesAngle) j.copy(angle = value) else j.copy(distance = value)
        f.copy(kind = k, expressions = f.expressions?.minus(if (j.kind.drivesAngle) "°angle" else "distance")?.ifEmpty { null })
    }

    /** The built sketch region a sheet metal feature uses. */
    fun sheetRegion(m: FeatureKind.SheetMetal): SketchRegion? = lastState.sketches[m.profile.sketch]?.let { SheetMetalMath.region(m, it.regions) }

    /** Writes the flat pattern to a DXF file for a laser or plasma cutter. */
    fun flatPatternFile(m: FeatureKind.SheetMetal, name: String): File {
        val region = sheetRegion(m) ?: throw CadError("The plate's sketch region isn't available")
        exportDir.mkdirs()
        return File(exportDir, "${name.replace(Regex("[/\\\\:]"), "-")} flat.dxf").also { it.writeText(SheetMetalMath.dxf(m, region)) }
    }
}
