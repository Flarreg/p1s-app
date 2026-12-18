import Foundation
import Observation
import simd

// The CAD tab's state: the open document and its undo history, the built
// scene, what is picked, and the feature being edited.

/// Something picked in the viewport.
enum CadPick: Hashable {
    case face(body: Int, face: Int)
    case edge(body: Int, edge: Int)
    case body(Int)
    case region(sketch: UUID, point: SIMD2<Double>)
    case sketchLine(sketch: UUID, entity: Int)
    case datum(UUID)

    var body: Int? {
        switch self {
        case .face(let b, _), .edge(let b, _), .body(let b): b
        default: nil
        }
    }

    static func == (l: CadPick, r: CadPick) -> Bool {
        switch (l, r) {
        case let (.face(a, b), .face(c, d)): a == c && b == d
        case let (.edge(a, b), .edge(c, d)): a == c && b == d
        case let (.body(a), .body(b)): a == b
        case let (.region(a, p), .region(b, q)): a == b && simd_length(p - q) < 1e-9
        case let (.sketchLine(a, e), .sketchLine(b, f)): a == b && e == f
        case let (.datum(a), .datum(b)): a == b
        default: false
        }
    }

    func hash(into h: inout Hasher) {
        switch self {
        case .face(let b, let f): h.combine(0); h.combine(b); h.combine(f)
        case .edge(let b, let e): h.combine(1); h.combine(b); h.combine(e)
        case .body(let b): h.combine(2); h.combine(b)
        case .region(let s, let p): h.combine(3); h.combine(s); h.combine(p.x); h.combine(p.y)
        case .sketchLine(let s, let e): h.combine(4); h.combine(s); h.combine(e)
        case .datum(let id): h.combine(5); h.combine(id)
        }
    }
}

/// What a tap in the viewport may pick.
struct PickFilter: OptionSet, Hashable {
    let rawValue: Int
    static let faces = PickFilter(rawValue: 1)
    static let edges = PickFilter(rawValue: 2)
    static let bodies = PickFilter(rawValue: 4)
    static let regions = PickFilter(rawValue: 8)
    static let sketchLines = PickFilter(rawValue: 16)
    static let planarFaces = PickFilter(rawValue: 32)
    static let datums = PickFilter(rawValue: 64)
    static let all: PickFilter = [.faces, .edges, .bodies, .regions, .datums]
}

/// A body as drawn: its triangles and the facts needed to make references.
struct SceneBody: Identifiable {
    let id: Int
    var name: String
    var shape: BRep
    var mesh: KernelMesh
    var faces: [FaceInfo]
    var edges: [EdgeInfo]
    var properties: MassProperties?
    var hidden: Bool
    var colorHex: String?
    var origin: UUID?
}

struct SceneRegion {
    var region: SketchRegion
    /// Triangles in model space, x y z per corner.
    var triangles: [Float]
}

struct SceneSketch: Identifiable {
    let id: UUID
    var name: String
    var frame: CadFrame
    var data: SketchData
    var report: SolveReport
    var regions: [SceneRegion]
    /// Curves as model-space polylines, with whether each is construction.
    var curves: [(points: [V3], construction: Bool, entity: Int)]
}

struct SceneDatum: Identifiable {
    let id: UUID
    var name: String
    var frame: CadFrame
}

struct CadScene {
    var bodies: [SceneBody] = []
    var sketches: [SceneSketch] = []
    var datums: [SceneDatum] = []
    var errors: [UUID: String] = [:]
    var bounds: (min: V3, max: V3)?
    /// Bumped on every build, so views know to redraw.
    var generation = 0
}

/// A feature being made or changed in the inspector.
struct EditSession: Equatable {
    /// Index of the feature being changed, or nil for a new one.
    var index: Int?
    var feature: CadFeature
    /// Which selection field taps fill, if any.
    var field: PickField?
    var isNew: Bool { index == nil }
}

enum PickField: String, Equatable {
    case profile, profiles, path, axis, edges, faces, face, plane, bodies, target, tools, features, direction, direction2
    case jointMoving, jointFixed, curves
}

struct CadDocSummary: Codable, Identifiable, Equatable {
    var id: UUID
    var name: String
    var modified: Date
}

@MainActor
@Observable
final class CadStore {
    static let shared = CadStore()

    private(set) var doc: CadDocument
    private(set) var documents: [CadDocSummary] = []
    private(set) var scene = CadScene()
    private(set) var building = false
    /// The last build's time in milliseconds, for Settings › About.
    private(set) var buildMillis = 0
    var selection: [CadPick] = []
    var edit: EditSession?
    var sketch: SketchEditorModel?
    var message: String?

    private var undoStack: [(name: String, doc: CadDocument)] = []
    private var redoStack: [(name: String, doc: CadDocument)] = []
    var undoName: String? { sketch != nil ? sketch?.undoName : undoStack.last?.name }
    var redoName: String? { sketch != nil ? sketch?.redoName : redoStack.last?.name }

    @ObservationIgnored private let builder = CadBuilder()
    @ObservationIgnored private var meshCache: [ObjectIdentifier: (BRep, KernelMesh, [FaceInfo], [EdgeInfo], MassProperties?)] = [:]
    @ObservationIgnored private var buildPending = false
    @ObservationIgnored private var gestureStart: CadDocument?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    /// The state the scene came from, for references (kernel queue only).
    @ObservationIgnored private(set) var lastState = BuildState()

    nonisolated private static var folder: URL {
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("CAD", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    nonisolated private static var indexURL: URL { folder.appendingPathComponent("index.json") }
    nonisolated private static func url(for id: UUID) -> URL { folder.appendingPathComponent("\(id.uuidString).p1scad") }

    private init() {
        var list = (try? JSONDecoder().decode([CadDocSummary].self, from: Data(contentsOf: Self.indexURL))) ?? []
        list.sort { $0.modified > $1.modified }
        var first = CadDocument(name: "Part 1")
        if let last = list.first,
           let data = try? Data(contentsOf: Self.url(for: last.id)),
           let d = try? JSONDecoder().decode(CadDocument.self, from: data) {
            first = d
        }
        doc = first
        documents = list
        rebuild()
    }

    // MARK: - Documents

    func newDocument() {
        flushSave()
        var n = documents.count + 1
        while documents.contains(where: { $0.name == "Part \(n)" }) { n += 1 }
        open(CadDocument(name: "Part \(n)"))
        save()
    }

    func openDocument(_ id: UUID) {
        guard id != doc.id else { return }
        flushSave()
        do {
            let d = try JSONDecoder().decode(CadDocument.self, from: Data(contentsOf: Self.url(for: id)))
            open(d)
        } catch {
            message = "Couldn't open that design"
        }
    }

    private func open(_ d: CadDocument) {
        edit = nil
        sketch = nil
        selection = []
        undoStack = []
        redoStack = []
        doc = d
        Kernel.queue.async { [builder] in builder.reset() }
        meshCache = [:]
        rebuild()
    }

    func duplicateDocument() {
        flushSave()
        var copy = doc
        copy.id = UUID()
        copy.name = doc.name + " copy"
        open(copy)
        save()
    }

    func deleteDocument(_ id: UUID) {
        try? FileManager.default.removeItem(at: Self.url(for: id))
        documents.removeAll { $0.id == id }
        writeIndex()
        if id == doc.id {
            if let next = documents.first { openDocument(next.id) } else { newDocument() }
        }
    }

    func rename(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != doc.name else { return }
        mutate("Rename") { $0.name = trimmed }
    }

    private func save() {
        saveTask?.cancel()
        let d = doc
        saveTask = Task.detached(priority: .utility) {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            if let data = try? JSONEncoder().encode(d) {
                try? data.write(to: CadStore.url(for: d.id), options: .atomic)
            }
        }
        if let i = documents.firstIndex(where: { $0.id == doc.id }) {
            documents[i].name = doc.name
            documents[i].modified = doc.modified
        } else {
            documents.insert(CadDocSummary(id: doc.id, name: doc.name, modified: doc.modified), at: 0)
        }
        writeIndex()
    }

    private func flushSave() {
        guard let task = saveTask else { return }
        task.cancel()
        saveTask = nil
        if let data = try? JSONEncoder().encode(doc) {
            try? data.write(to: Self.url(for: doc.id), options: .atomic)
        }
    }

    private func writeIndex() {
        if let data = try? JSONEncoder().encode(documents) {
            try? data.write(to: Self.indexURL, options: .atomic)
        }
    }

    // MARK: - Changes and undo

    /// Changes the document as one undo step.
    func mutate(_ name: String, rebuild again: Bool = true, _ change: (inout CadDocument) -> Void) {
        var next = doc
        change(&next)
        guard next != doc else { return }
        if gestureStart == nil {
            undoStack.append((name, doc))
            if undoStack.count > 100 { undoStack.removeFirst(undoStack.count - 100) }
        }
        redoStack.removeAll()
        next.modified = Date()
        doc = next
        save()
        if again { rebuild() }
    }

    /// Starts a drag whose many small changes undo as one step.
    func beginGesture() { gestureStart = doc }

    func endGesture(_ name: String) {
        guard let start = gestureStart else { return }
        gestureStart = nil
        if start != doc {
            undoStack.append((name, start))
            if undoStack.count > 100 { undoStack.removeFirst(undoStack.count - 100) }
        }
    }

    /// A change that follows from another one (like dimensions moving with
    /// the model), so it isn't an undo step of its own.
    func mutateQuietly(_ change: (inout CadDocument) -> Void) {
        var next = doc
        change(&next)
        guard next != doc else { return }
        doc = next
        save()
    }

    func undo() {
        if let sketch { sketch.undo(); return }
        guard edit == nil, let step = undoStack.popLast() else { return }
        redoStack.append((step.name, doc))
        doc = step.doc
        selection = []
        save()
        rebuild()
    }

    func redo() {
        if let sketch { sketch.redo(); return }
        guard edit == nil, let step = redoStack.popLast() else { return }
        undoStack.append((step.name, doc))
        doc = step.doc
        selection = []
        save()
        rebuild()
    }

    // MARK: - Building

    /// The document as it should be built now: with the feature being edited.
    private var buildDoc: CadDocument {
        var d = doc
        guard let e = edit else { return d }
        if let i = e.index, d.features.indices.contains(i) {
            d.features[i] = e.feature
            // While picking, show what the feature starts from.
            d.rollback = e.field == nil ? i + 1 : i
        } else {
            let at = d.activeCount
            if e.field == nil {
                d.features.insert(e.feature, at: at)
                d.rollback = at + 1
            } else {
                d.rollback = at
            }
        }
        return d
    }

    /// The build to draw a sketch over: everything above it.
    func baseDoc(before index: Int?) -> CadDocument {
        var d = doc
        d.rollback = index ?? d.activeCount
        return d
    }

    func rebuild() {
        guard !building else { buildPending = true; return }
        building = true
        let d = buildDoc
        let start = Date()
        let hiddenBodies = d.hiddenBodies, names = d.bodyNames, colors = d.bodyColors
        let showAllSketches = edit.map { [PickField.profile, .profiles, .path, .axis, .plane, .curves].contains($0.field) } ?? false
        let hiddenSketches = showAllSketches ? Set<UUID>() : d.hiddenSketches
        let editingID = edit?.feature.id
        let cache = meshCache
        let builder = builder
        Task {
            let result = try? await Kernel.run { () -> (BuildState, CadScene, [ObjectIdentifier: (BRep, KernelMesh, [FaceInfo], [EdgeInfo], MassProperties?)]) in
                let state = builder.build(d)
                var scene = CadScene()
                var newCache: [ObjectIdentifier: (BRep, KernelMesh, [FaceInfo], [EdgeInfo], MassProperties?)] = [:]
                var lo = V3(repeating: .infinity), hi = V3(repeating: -.infinity)
                for (i, b) in state.bodies.enumerated() {
                    let key = ObjectIdentifier(b.shape)
                    let entry: (BRep, KernelMesh, [FaceInfo], [EdgeInfo], MassProperties?)
                    if let hit = cache[key] {
                        entry = hit
                    } else {
                        let props = Kernel.properties(b.shape)
                        let diag = props.map { simd_length($0.size) } ?? 100
                        let mesh = (try? Kernel.mesh(b.shape, linear: min(max(diag * 0.0015, 0.01), 0.4), angular: 0.3)) ?? KernelMesh()
                        let faces = (0..<b.shape.faceCount).compactMap { Kernel.faceInfo(b.shape, $0 + 1) }
                        let edges = (0..<b.shape.edgeCount).compactMap { Kernel.edgeInfo(b.shape, $0 + 1) }
                        entry = (b.shape, mesh, faces, edges, props)
                    }
                    newCache[key] = entry
                    if let p = entry.4 { lo = simd_min(lo, p.min); hi = simd_max(hi, p.max) }
                    scene.bodies.append(SceneBody(id: i, name: names[i] ?? b.name, shape: b.shape, mesh: entry.1,
                                                  faces: entry.2, edges: entry.3, properties: entry.4,
                                                  hidden: hiddenBodies.contains(i), colorHex: colors[i], origin: b.origin))
                }
                for f in d.features.prefix(d.activeCount) {
                    guard case .sketch = f.kind, let sk = state.sketches[f.id] else { continue }
                    guard !hiddenSketches.contains(f.id) || f.id == editingID else { continue }
                    scene.sketches.append(Self.sceneSketch(f, sk))
                    for c in scene.sketches.last?.curves ?? [] {
                        for p in c.points { lo = simd_min(lo, p); hi = simd_max(hi, p) }
                    }
                }
                for f in d.features.prefix(d.activeCount) {
                    guard case .plane = f.kind, let frame = state.planes[f.id] else { continue }
                    guard !hiddenSketches.contains(f.id) || f.id == editingID else { continue }
                    scene.datums.append(SceneDatum(id: f.id, name: f.name, frame: frame))
                }
                scene.errors = state.errors
                if lo.x.isFinite { scene.bounds = (lo, hi) }
                return (state, scene, newCache)
            }
            if let (state, built, newCache) = result {
                var next = built
                next.generation = scene.generation + 1
                scene = next
                lastState = state
                meshCache = newCache
                // Picks of bodies that no longer exist go.
                selection.removeAll { pick in pick.body.map { $0 >= next.bodies.count } ?? false }
            }
            buildMillis = Int(Date().timeIntervalSince(start) * 1000)
            building = false
            if buildPending {
                buildPending = false
                rebuild()
            }
        }
    }

    /// Drawn sketches by feature, with what they were drawn from. Meshing a
    /// sketch's regions goes through the kernel, so an unchanged sketch is
    /// reused instead of being drawn again on every rebuild (every drag
    /// step of an extrude, say). Only touched on `Kernel.queue`.
    nonisolated(unsafe) private static var drawnSketches: [UUID: (frame: CadFrame, data: SketchData, name: String, scene: SceneSketch)] = [:]

    nonisolated private static func sceneSketch(_ f: CadFeature, _ sk: BuiltSketch) -> SceneSketch {
        if let hit = drawnSketches[f.id], hit.frame == sk.frame, hit.name == f.name, hit.data == sk.data {
            var scene = hit.scene
            scene.report = sk.report
            return scene
        }
        let scene = drawSketch(f, sk)
        if drawnSketches.count > 64 { drawnSketches.removeAll() }
        drawnSketches[f.id] = (sk.frame, sk.data, f.name, scene)
        return scene
    }

    nonisolated private static func drawSketch(_ f: CadFeature, _ sk: BuiltSketch) -> SceneSketch {
        var regions: [SceneRegion] = []
        for r in sk.regions {
            var tris: [Float] = []
            if let face = try? Kernel.face(sk.frame, region: r), let m = try? Kernel.mesh(face, linear: 0.05, angular: 0.3) {
                tris.reserveCapacity(m.indices.count * 3)
                for i in m.indices {
                    let k = Int(i) * 3
                    tris.append(m.positions[k]); tris.append(m.positions[k + 1]); tris.append(m.positions[k + 2])
                }
            }
            regions.append(SceneRegion(region: r, triangles: tris))
        }
        var curves: [(points: [V3], construction: Bool, entity: Int)] = []
        let pts = sk.data.points
        func p(_ i: Int?) -> SIMD2<Double>? {
            guard let i, pts.indices.contains(i) else { return nil }
            return pts[i].v
        }
        for (n, e) in sk.data.entities.enumerated() {
            var poly: [SIMD2<Double>] = []
            switch e.kind {
            case .line:
                if let a = p(e.a), let b = p(e.b) { poly = [a, b] }
            case .circle:
                if let c = p(e.center), let r = e.radius {
                    poly = (0...64).map { k in c + SIMD2(cos(Double(k) / 64 * 2 * .pi), sin(Double(k) / 64 * 2 * .pi)) * r }
                }
            case .arc:
                if let c = p(e.center), let s = p(e.start), let t = p(e.end) {
                    let r = simd_length(s - c)
                    let a0 = atan2(s.y - c.y, s.x - c.x)
                    var a1 = atan2(t.y - c.y, t.x - c.x)
                    if a1 <= a0 { a1 += 2 * .pi }
                    let n = max(8, Int((a1 - a0) / (2 * .pi) * 64))
                    poly = (0...n).map { k in
                        let a = a0 + (a1 - a0) * Double(k) / Double(n)
                        return c + SIMD2(cos(a), sin(a)) * r
                    }
                }
            case .spline:
                poly = sk.data.splineSamples(e)
            }
            if !poly.isEmpty { curves.append((poly.map { sk.frame.point($0) }, e.construction, n)) }
        }
        return SceneSketch(id: f.id, name: f.name, frame: sk.frame, data: sk.data, report: sk.report, regions: regions, curves: curves)
    }

    // MARK: - References from picks

    func faceRef(_ body: Int, _ face: Int) -> FaceRef? {
        guard scene.bodies.indices.contains(body), scene.bodies[body].faces.indices.contains(face - 1) else { return nil }
        let i = scene.bodies[body].faces[face - 1]
        return FaceRef(body: body, centroid: i.centroid, normal: i.normal, area: i.area)
    }

    func edgeRef(_ body: Int, _ edge: Int) -> EdgeRef? {
        guard scene.bodies.indices.contains(body), scene.bodies[body].edges.indices.contains(edge - 1) else { return nil }
        let i = scene.bodies[body].edges[edge - 1]
        return EdgeRef(body: body, mid: i.mid, tangent: i.tangent, length: i.length)
    }

    /// The edges around a face, seams left out, as references.
    func faceBoundary(_ body: Int, _ face: Int) -> [EdgeRef] {
        guard scene.bodies.indices.contains(body) else { return [] }
        let edges = scene.bodies[body].edges
        return Kernel.faceEdges(scene.bodies[body].shape, face).compactMap { e in
            guard edges.indices.contains(e - 1), !edges[e - 1].seam else { return nil }
            return edgeRef(body, e)
        }
    }

    func faceInfo(_ pick: CadPick) -> FaceInfo? {
        guard case .face(let b, let f) = pick, scene.bodies.indices.contains(b),
              scene.bodies[b].faces.indices.contains(f - 1) else { return nil }
        return scene.bodies[b].faces[f - 1]
    }

    func edgeInfo(_ pick: CadPick) -> EdgeInfo? {
        guard case .edge(let b, let e) = pick, scene.bodies.indices.contains(b),
              scene.bodies[b].edges.indices.contains(e - 1) else { return nil }
        return scene.bodies[b].edges[e - 1]
    }

    // MARK: - Features

    func featureError(_ id: UUID) -> String? { scene.errors[id] }

    // MARK: - Parameters

    var parameterValues: ParameterValues { ParameterValues(doc.parameterList) }

    func setParameters(_ list: [CadParameter]) {
        mutate("Parameters") { $0.parameterList = list }
        sketch?.variables = parameterValues.values
    }

    /// Lets the inspector's number fields read and write expressions on the
    /// feature being edited.
    var expressionContext: CadExpressionContext {
        CadExpressionContext(
            variables: parameterValues.values,
            expression: { [weak self] key in self?.edit?.feature.expressions?[key] },
            setExpression: { [weak self] key, text in
                self?.updateEdit { f in
                    var all = f.expressions ?? [:]
                    all[key] = text
                    f.expressions = all.isEmpty ? nil : all
                }
            }
        )
    }

    func setRollback(_ index: Int?) {
        let count = doc.features.count
        mutate("Move the timeline marker") { $0.rollback = index.flatMap { $0 >= count ? nil : max(0, $0) } }
    }

    func toggleSuppressed(_ id: UUID) {
        guard let i = doc.index(of: id) else { return }
        let name = doc.features[i].suppressed ? "Unsuppress" : "Suppress"
        mutate(name) { $0.features[i].suppressed.toggle() }
    }

    func deleteFeature(_ id: UUID) {
        guard let i = doc.index(of: id) else { return }
        mutate("Delete \(doc.features[i].name)") { d in
            d.features.remove(at: i)
            if let r = d.rollback, r > i { d.rollback = r - 1 }
            d.hiddenSketches.remove(id)
        }
    }

    func renameFeature(_ id: UUID, _ name: String) {
        guard let i = doc.index(of: id) else { return }
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return }
        mutate("Rename") { $0.features[i].name = n }
    }

    func moveFeature(from: IndexSet, to: Int) {
        mutate("Reorder") { $0.features.move(fromOffsets: from, toOffset: to) }
    }

    func toggleBodyHidden(_ i: Int) {
        mutate(doc.hiddenBodies.contains(i) ? "Show body" : "Hide body") { d in
            if d.hiddenBodies.contains(i) { d.hiddenBodies.remove(i) } else { d.hiddenBodies.insert(i) }
        }
    }

    func toggleSketchHidden(_ id: UUID) {
        mutate(doc.hiddenSketches.contains(id) ? "Show sketch" : "Hide sketch") { d in
            if d.hiddenSketches.contains(id) { d.hiddenSketches.remove(id) } else { d.hiddenSketches.insert(id) }
        }
    }

    func renameBody(_ i: Int, _ name: String) {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        mutate("Rename body") { $0.bodyNames[i] = n.isEmpty ? nil : n }
    }

    func setBodyColor(_ i: Int, _ hex: String?) {
        mutate("Body colour") { $0.bodyColors[i] = hex }
    }

    /// Starts a new feature in the inspector.
    func begin(_ kind: FeatureKind, field: PickField?) {
        sketch = nil
        let feature = CadFeature(name: doc.nextName(for: kind), kind: kind)
        edit = EditSession(index: nil, feature: feature, field: field)
        rebuild()
    }

    func beginEditing(_ id: UUID) {
        guard let i = doc.index(of: id) else { return }
        if case .sketch(let plane, let data) = doc.features[i].kind {
            openSketch(index: i, plane: plane, data: data)
            return
        }
        edit = EditSession(index: i, feature: doc.features[i], field: nil)
        selection = []
        rebuild()
    }

    func updateEdit(_ change: (inout CadFeature) -> Void) {
        guard var e = edit else { return }
        change(&e.feature)
        guard e != edit else { return }
        edit = e
        rebuild()
    }

    func setField(_ field: PickField?) {
        guard var e = edit, e.field != field else { return }
        e.field = field
        edit = e
        selection = []
        rebuild()
    }

    func commitEdit() {
        guard let e = edit else { return }
        edit = nil
        selection = []
        var consumed: [UUID] = []
        switch e.feature.kind {
        case .extrude(let x): consumed = [x.profile.sketch]
        case .revolve(let x): consumed = [x.profile.sketch]
        case .sweep(let x): consumed = [x.profile.sketch] + (x.path.map { [$0] } ?? [])
        case .rib(let x): consumed = x.sketch.map { [$0] } ?? []
        case .loft(let x): consumed = x.profiles.map(\.sketch)
        case .sheetMetal(let x): consumed = [x.profile.sketch]
        case .surface(let x): consumed = x.sketches
        default: break
        }
        if let i = e.index {
            mutate("Edit \(e.feature.name)") { $0.features[i] = e.feature }
        } else {
            mutate(e.feature.kind.typeName) { d in
                let at = d.activeCount
                d.features.insert(e.feature, at: at)
                if let r = d.rollback { d.rollback = r + 1 }
                for id in consumed { d.hiddenSketches.insert(id) }
            }
        }
        rebuild()
    }

    func cancelEdit() {
        edit = nil
        selection = []
        rebuild()
    }

    // MARK: - Sketches

    func newSketch(on plane: PlaneRef) {
        edit = nil
        selection = []
        openSketch(index: nil, plane: plane, data: SketchData())
    }

    private func openSketch(index: Int?, plane: PlaneRef, data: SketchData) {
        let base = baseDoc(before: index)
        let builder = builder
        Task {
            let frame = (try? await Kernel.run { () -> CadFrame in
                let state = builder.build(base)
                return try builder.resolvePlane(plane, state)
            }) ?? CadFrame.xy
            // The build above was for the sketch's base; put the scene back.
            let editor = SketchEditorModel(index: index, plane: plane, frame: frame, data: data,
                                           name: index.map { doc.features[$0].name } ?? doc.nextName(for: .sketch(plane: plane, sketch: data)))
            editor.reference = Self.projectedEdges(scene, frame: frame)
            editor.variables = parameterValues.values
            sketch = editor
            rebuild()
        }
    }

    /// Body edges flattened onto the sketch plane, drawn faintly as a guide.
    private static func projectedEdges(_ scene: CadScene, frame: CadFrame) -> [[SIMD2<Double>]] {
        var out: [[SIMD2<Double>]] = []
        for b in scene.bodies where !b.hidden {
            let m = b.mesh
            for e in 0..<m.edgeCount {
                let s = Int(m.edgeStarts[e]), t = Int(m.edgeStarts[e + 1])
                guard t - s >= 2 else { continue }
                var poly: [SIMD2<Double>] = []
                poly.reserveCapacity(t - s)
                for k in s..<t {
                    let p = V3(Double(m.edgePoints[k * 3]), Double(m.edgePoints[k * 3 + 1]), Double(m.edgePoints[k * 3 + 2]))
                    poly.append(frame.local(p))
                }
                out.append(poly)
            }
        }
        return out
    }

    func finishSketch() {
        guard let s = sketch else { return }
        let feature = CadFeature(name: s.name, kind: .sketch(plane: s.plane, sketch: s.data))
        sketch = nil
        if let i = s.index, doc.features.indices.contains(i) {
            let id = doc.features[i].id
            mutate("Edit \(s.name)") { d in
                d.features[i].kind = feature.kind
                d.hiddenSketches.remove(id)
            }
        } else {
            mutate("Sketch") { d in
                let at = d.activeCount
                d.features.insert(feature, at: at)
                if let r = d.rollback { d.rollback = r + 1 }
            }
        }
        rebuild()
    }

    func cancelSketch() {
        sketch = nil
        rebuild()
    }

    /// Construction planes above the feature being edited, for plane pickers.
    var datumFeatures: [CadFeature] {
        doc.features.prefix(edit?.index ?? doc.activeCount).filter { $0.kind.isPlane }
    }

    /// A plane's name, with a construction plane's own name.
    func planeTitle(_ ref: PlaneRef) -> String {
        guard case .datum(let id) = ref.base, let f = doc.feature(id) else { return ref.title }
        return abs(ref.offset) > 1e-9 ? "\(f.name), offset \(Format.mm(ref.offset))" : f.name
    }

    /// The sketches built so far, newest first, for profile pickers.
    var sketchFeatures: [CadFeature] {
        doc.features.prefix(doc.activeCount).filter { $0.kind.isSketch }.reversed()
    }

    // MARK: - Output

    /// Bodies as finely meshed triangles for printing.
    func exportBodies(visibleOnly: Bool = true) async throws -> [CadBody] {
        let bodies = scene.bodies.filter { !visibleOnly || !$0.hidden }
        guard !bodies.isEmpty else { throw CadError(message: "There are no bodies to export") }
        let shapes = bodies.map { ($0.name, $0.shape, $0.properties) }
        return try await Kernel.run {
            try shapes.map { name, shape, props in
                guard shape.solidCount > 0 else {
                    throw CadError(message: shape.isSurface
                        ? "\(name) is a surface. Thicken it, or sew it closed, so it can be printed."
                        : "\(name) isn't a closed solid")
                }
                let diag = props.map { simd_length($0.size) } ?? 100
                let m = try Kernel.mesh(shape, linear: min(max(diag * 0.0005, 0.005), 0.05), angular: 0.15)
                let pos = m.positions.withUnsafeBufferPointer { Data(buffer: $0) }
                let idx = m.indices.withUnsafeBufferPointer { Data(buffer: $0) }
                return CadBody(name: name, positions: pos, indices: idx)
            }
        }
    }

    func export3MF() async throws -> URL {
        let data = try cadExport3mf(bodiesIn: try await exportBodies())
        return try writeExport(data, ext: "3mf")
    }

    func exportSTL() async throws -> URL {
        let data = try cadExportStl(bodiesIn: try await exportBodies())
        return try writeExport(data, ext: "stl")
    }

    func exportSTEP() async throws -> URL {
        let bodies = scene.bodies.filter { !$0.hidden }
        guard !bodies.isEmpty else { throw CadError(message: "There are no bodies to export") }
        let url = exportURL(ext: "step")
        let shapes = bodies.map(\.shape), names = bodies.map(\.name)
        try await Kernel.run { try Kernel.writeSTEP(shapes, names: names, to: url) }
        return url
    }

    private func exportURL(ext: String) -> URL {
        let safe = doc.name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cad-export", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("\(safe).\(ext)")
    }

    private func writeExport(_ data: Data, ext: String) throws -> URL {
        let url = exportURL(ext: ext)
        try data.write(to: url, options: .atomic)
        return url
    }

    /// Adds a STEP file as an import feature.
    func importSTEP(_ data: Data, name: String) {
        let feature = CadFeature(name: name, kind: .importSTEP(ImportFeature(name: name, data: data)))
        mutate("Import \(name)") { d in
            let at = d.activeCount
            d.features.insert(feature, at: at)
            if let r = d.rollback { d.rollback = r + 1 }
        }
    }
}
