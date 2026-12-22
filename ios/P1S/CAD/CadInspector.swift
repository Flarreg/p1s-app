import SwiftUI
import simd

// Starting features from the current selection, turning taps into the
// feature's references, and the inspector panel that edits a feature.

/// The things the toolbar can start.
enum NewFeature: String, CaseIterable, Identifiable {
    case extrude, revolve, sweep, loft, hole, thread, rib, fillet, chamfer, shell, draft, pushPull
    case pattern, mirror, combine, split, move
    case box, cylinder, sphere, cone, torus, coil
    case plane, joint
    case sheetMetal, surfaceExtrude, surfaceRevolve, surfaceLoft, patch, sew, thicken

    var id: String { rawValue }

    var title: String {
        switch self {
        case .extrude: "Extrude"
        case .revolve: "Revolve"
        case .sweep: "Sweep"
        case .loft: "Loft"
        case .hole: "Hole"
        case .fillet: "Fillet"
        case .chamfer: "Chamfer"
        case .shell: "Shell"
        case .draft: "Draft"
        case .thread: "Thread"
        case .rib: "Rib"
        case .pushPull: "Push/Pull"
        case .pattern: "Pattern"
        case .mirror: "Mirror"
        case .combine: "Combine"
        case .split: "Split body"
        case .move: "Move/Copy"
        case .box: "Box"
        case .cylinder: "Cylinder"
        case .sphere: "Sphere"
        case .cone: "Cone"
        case .torus: "Torus"
        case .coil: "Coil"
        case .plane: "Construction plane"
        case .joint: "Joint"
        case .sheetMetal: "Plate and flanges"
        case .surfaceExtrude: "Extrude surface"
        case .surfaceRevolve: "Revolve surface"
        case .surfaceLoft: "Loft surface"
        case .patch: "Patch"
        case .sew: "Sew"
        case .thicken: "Thicken"
        }
    }

    var symbol: String { kind(profile: ProfileRef(sketch: UUID())).symbol }

    fileprivate func kind(profile: ProfileRef) -> FeatureKind {
        switch self {
        case .extrude: .extrude(ExtrudeFeature(profile: profile))
        case .revolve: .revolve(RevolveFeature(profile: profile, axis: .sketchY(profile.sketch)))
        case .sweep: .sweep(SweepFeature(profile: profile))
        case .loft: .loft(LoftFeature())
        case .hole: .hole(HoleFeature())
        case .fillet: .fillet(FilletFeature())
        case .chamfer: .chamfer(ChamferFeature())
        case .shell: .shell(ShellFeature())
        case .draft: .draft(DraftFeature())
        case .thread: .thread(ThreadFeature())
        case .rib: .rib(RibFeature(sketch: profile.isEmpty ? nil : profile.sketch))
        case .pushPull: .pushPull(PushPullFeature())
        case .pattern: .pattern(PatternFeature())
        case .mirror: .mirror(MirrorFeature())
        case .combine: .combine(CombineFeature())
        case .split: .split(SplitFeature())
        case .move: .move(MoveFeature())
        case .box: .primitive(PrimitiveFeature(kind: .box))
        case .cylinder: .primitive(PrimitiveFeature(kind: .cylinder))
        case .sphere: .primitive(PrimitiveFeature(kind: .sphere))
        case .cone: .primitive(PrimitiveFeature(kind: .cone))
        case .torus: .primitive(PrimitiveFeature(kind: .torus))
        case .coil: .primitive(PrimitiveFeature(kind: .coil, radius: 10, radius2: 1, height: 25, pitch: 5, leftHand: false))
        case .plane: .plane(PlaneFeature())
        case .joint: .joint(JointFeature())
        case .sheetMetal: .sheetMetal(SheetMetalFeature(profile: profile))
        case .surfaceExtrude: .surface(SurfaceFeature(kind: .extrude))
        case .surfaceRevolve: .surface(SurfaceFeature(kind: .revolve))
        case .surfaceLoft: .surface(SurfaceFeature(kind: .loft))
        case .patch: .patch(PatchFeature())
        case .sew: .sew(SewFeature())
        case .thicken: .thicken(ThickenFeature())
        }
    }
}

extension CadStore {
    /// A point inside a sketch region, in sketch coordinates: the middle of
    /// its outline if that's inside (it isn't for a ring or an L), else the
    /// first point of a grid over it that is.
    static func insidePoint(_ r: SceneRegion) -> SIMD2<Double>? {
        let pts = r.region.outer.outline.compactMap { $0.count >= 2 ? SIMD2($0[0], $0[1]) : nil }
        guard pts.count >= 3 else { return nil }
        if r.region.contains(r.region.labelPoint) { return r.region.labelPoint }
        let lo = pts.reduce(pts[0]) { simd_min($0, $1) }, hi = pts.reduce(pts[0]) { simd_max($0, $1) }
        let mid = (lo + hi) / 2
        if r.region.contains(mid) { return mid }
        for i in 1..<16 {
            for j in 1..<16 {
                let p = lo + (hi - lo) * SIMD2(Double(i) / 16, Double(j) / 16)
                if r.region.contains(p) { return p }
            }
        }
        return nil
    }

    /// Starts a feature, filled in from what is selected where that fits.
    func start(_ new: NewFeature) {
        let picks = selection
        let regions = picks.compactMap { p -> (UUID, SIMD2<Double>)? in
            if case .region(let s, let pt) = p { return (s, pt) }
            return nil
        }
        let sketchID = regions.first?.0 ?? sketchFeatures.first?.id ?? UUID()
        var profile = ProfileRef(sketch: sketchID)
        profile.points = regions.filter { $0.0 == sketchID }.map { $0.1 }
        // Nothing picked and the sketch has one closed shape: use it, so the
        // common case (sketch a shape, extrude it) needs no extra tap.
        if profile.points.isEmpty, [.extrude, .revolve, .sheetMetal].contains(new),
           let sk = scene.sketches.first(where: { $0.id == sketchID }), sk.regions.count == 1,
           let inside = Self.insidePoint(sk.regions[0]) {
            profile.points = [inside]
        }
        let edges = picks.compactMap { p -> EdgeRef? in
            if case .edge(let b, let e) = p { return edgeRef(b, e) }
            return nil
        }
        let faces = picks.compactMap { p -> FaceRef? in
            if case .face(let b, let f) = p { return faceRef(b, f) }
            return nil
        }
        let bodies = Array(Set(picks.compactMap(\.body))).sorted()

        var kind = new.kind(profile: profile)
        var field: PickField?
        switch kind {
        case .extrude, .revolve, .sweep, .sheetMetal:
            field = profile.isEmpty ? .profile : nil
        case .surface(var x):
            let fromPicks = picks.compactMap { p -> UUID? in
                switch p {
                case .sketchLine(let s, _), .region(let s, _): return s
                default: return nil
                }
            }
            var seen = Set<UUID>()
            x.sketches = fromPicks.filter { seen.insert($0).inserted }
            if x.kind != .loft { x.sketches = Array(x.sketches.prefix(1)) }
            if x.kind == .revolve, let s = x.sketches.first { x.axis = .sketchY(s) }
            kind = .surface(x)
            field = x.kind == .loft || x.sketches.isEmpty ? .curves : nil
        case .patch(var x):
            x.edges = edges
            kind = .patch(x)
            field = .edges
        case .sew(var x):
            x.bodies = bodies.isEmpty ? scene.bodies.filter { $0.shape.isSurface && !$0.hidden }.map(\.id) : bodies
            kind = .sew(x)
            field = .bodies
        case .thicken(var x):
            x.bodies = bodies.isEmpty ? scene.bodies.filter { $0.shape.isSurface && !$0.hidden }.map(\.id) : bodies
            kind = .thicken(x)
            field = x.bodies.isEmpty ? .bodies : nil
        case .loft(var x):
            let bySketch = Dictionary(grouping: regions, by: { $0.0 })
            x.profiles = bySketch.map { ProfileRef(sketch: $0.key, points: $0.value.map { $0.1 }) }
            kind = .loft(x)
            field = .profiles
        case .fillet(var x):
            x.edges = edges
            kind = .fillet(x)
            field = edges.isEmpty ? .edges : nil
        case .chamfer(var x):
            x.edges = edges
            kind = .chamfer(x)
            field = edges.isEmpty ? .edges : nil
        case .shell(var x):
            x.faces = faces
            x.body = faces.first?.body ?? bodies.first ?? 0
            kind = .shell(x)
            field = faces.isEmpty ? .faces : nil
        case .rib(let x):
            field = x.sketch == nil ? .path : nil
        case .thread(var x):
            if let p = picks.first(where: { faceInfo($0)?.cylindrical ?? false }), case .face(let b, let i) = p,
               let info = faceInfo(p) {
                x.face = faceRef(b, i)
                x.diameter = info.radius * 2
                x.pitch = ThreadFeature.coarsePitch(diameter: info.radius * 2)
            }
            kind = .thread(x)
            field = x.face == nil ? .faces : nil
        case .draft(var x):
            x.faces = faces
            x.body = faces.first?.body ?? bodies.first ?? 0
            kind = .draft(x)
            field = .faces
        case .hole(var x):
            if let f = faces.first {
                x.face = f
                x.points = [f.centroid]
                x.direction = -f.normal
            }
            kind = .hole(x)
            field = .face
        case .pushPull(var x):
            x.face = faces.first
            kind = .pushPull(x)
            field = faces.isEmpty ? .face : nil
        case .pattern(var x):
            x.bodies = bodies.isEmpty ? (scene.bodies.isEmpty ? [] : [0]) : bodies
            kind = .pattern(x)
            field = bodies.isEmpty && scene.bodies.count > 1 ? .bodies : nil
        case .mirror(var x):
            x.bodies = bodies.isEmpty ? (scene.bodies.isEmpty ? [] : [0]) : bodies
            if let f = faces.first { x.plane = PlaneRef(base: .face(f)) }
            kind = .mirror(x)
        case .combine(var x):
            x.target = bodies.first ?? 0
            x.tools = Array(bodies.dropFirst())
            kind = .combine(x)
            field = bodies.count < 2 ? .tools : nil
        case .split(var x):
            x.body = bodies.first ?? 0
            if let f = faces.first { x.plane = PlaneRef(base: .face(f)) }
            kind = .split(x)
        case .move(var x):
            x.bodies = bodies.isEmpty ? (scene.bodies.isEmpty ? [] : [0]) : bodies
            kind = .move(x)
            field = bodies.isEmpty && scene.bodies.count > 1 ? .bodies : nil
        case .plane(var x):
            let planar = faces.filter { f in
                picks.contains { p in
                    guard case .face(let b, let i) = p, faceRef(b, i) == f else { return false }
                    return faceInfo(p)?.planar ?? false
                }
            }
            let datum = picks.compactMap { p -> UUID? in
                guard case .datum(let id) = p else { return nil }
                return id
            }.first
            if planar.count == 2 {
                x.kind = .midplane
                x.faces = planar
                x.base.offset = 0
            } else if let f = planar.first {
                x.base = PlaneRef(base: .face(f), offset: 10)
            } else if let d = datum {
                x.base = PlaneRef(base: .datum(d), offset: 10)
            }
            kind = .plane(x)
        case .joint(var x):
            let origins = picks.compactMap { jointOrigin(for: $0) }
            if let m = origins.first { x.moving = m }
            if origins.count > 1, let f = origins.last, jointBody(f) != jointBody(x.moving) { x.fixed = f }
            kind = .joint(x)
            field = !x.moving.isSet ? .jointMoving : !x.fixed.isSet ? .jointFixed : nil
        default:
            break
        }
        begin(kind, field: field)
    }

    /// What a tap may pick right now.
    var pickFilter: PickFilter {
        guard let e = edit else { return [.faces, .edges, .regions, .datums] }
        switch e.field {
        case nil: return []
        case .profile, .profiles: return .regions
        case .path: return [.sketchLines, .regions]
        case .axis, .direction, .direction2: return [.edges, .sketchLines]
        case .edges:
            // Fillet and chamfer also take a face: every edge around it.
            switch e.feature.kind {
            case .fillet, .chamfer: return [.edges, .faces]
            default: return .edges
            }
        case .faces: return .faces
        case .face: return .planarFaces
        case .plane: return [.planarFaces, .datums]
        case .bodies, .target, .tools: return .bodies
        case .features: return []
        case .jointMoving, .jointFixed: return [.faces, .edges]
        case .curves: return [.sketchLines, .regions]
        }
    }

    /// Feeds a tap to the feature being edited, or to the selection.
    func apply(pick: CadPick?, at point: V3?) {
        guard let e = edit else {
            guard let pick else { selection = []; return }
            if let i = selection.firstIndex(of: pick) { selection.remove(at: i) } else { selection.append(pick) }
            return
        }
        guard let field = e.field, let pick else { return }
        var kind = e.feature.kind
        var nextField: PickField? = field

        func toggle<T: Equatable>(_ list: inout [T], _ item: T) {
            if let i = list.firstIndex(of: item) { list.remove(at: i) } else { list.append(item) }
        }
        /// Adds every item, or takes them all out when every one is already in.
        func toggleAll<T: Equatable>(_ list: inout [T], _ items: [T]) {
            if !items.isEmpty, items.allSatisfy({ list.contains($0) }) {
                list.removeAll { items.contains($0) }
            } else {
                for item in items where !list.contains(item) { list.append(item) }
            }
        }
        func toggleRegion(_ p: inout ProfileRef, _ sketch: UUID, _ pt: SIMD2<Double>) {
            if p.sketch != sketch { p = ProfileRef(sketch: sketch, points: [pt]); return }
            if let i = p.points.firstIndex(where: { simd_length($0 - pt) < 1e-6 }) { p.points.remove(at: i) } else { p.points.append(pt) }
        }
        func planeRef() -> PlaneRef? {
            switch pick {
            case .face(let b, let f):
                guard let info = faceInfo(pick), info.planar, let r = faceRef(b, f) else { return nil }
                return PlaneRef(base: .face(r))
            case .datum(let id): return PlaneRef(base: .datum(id))
            default: return nil
            }
        }
        func axis() -> AxisRef? {
            switch pick {
            case .sketchLine(let s, let ent): return .sketchLine(sketch: s, entity: ent)
            case .edge(let b, let ed):
                guard let info = edgeInfo(pick), info.kind == 0, let r = edgeRef(b, ed) else { return nil }
                return .edge(r)
            default: return nil
            }
        }

        switch (field, kind) {
        case (.profile, .extrude(var x)):
            if case .region(let s, let pt) = pick { toggleRegion(&x.profile, s, pt) }
            kind = .extrude(x)
        case (.profile, .revolve(var x)):
            if case .region(let s, let pt) = pick {
                let other = x.profile.sketch != s
                toggleRegion(&x.profile, s, pt)
                if other, case .sketchY = x.axis { x.axis = .sketchY(s) }
            }
            kind = .revolve(x)
        case (.profile, .sweep(var x)):
            if case .region(let s, let pt) = pick { toggleRegion(&x.profile, s, pt) }
            kind = .sweep(x)
            if x.path == nil { nextField = .path }
        case (.profiles, .loft(var x)):
            if case .region(let s, let pt) = pick {
                if let i = x.profiles.firstIndex(where: { $0.sketch == s }) {
                    toggleRegion(&x.profiles[i], s, pt)
                    if x.profiles[i].isEmpty { x.profiles.remove(at: i) }
                } else {
                    x.profiles.append(ProfileRef(sketch: s, points: [pt]))
                }
            }
            kind = .loft(x)
        case (.profile, .sheetMetal(var x)):
            if case .region(let s, let pt) = pick {
                if x.profile.sketch != s { x.flanges = [] }
                x.profile = ProfileRef(sketch: s, points: [pt])
                nextField = nil
            }
            kind = .sheetMetal(x)
        case (.curves, .surface(var x)):
            switch pick {
            case .sketchLine(let s, _), .region(let s, _):
                if x.kind == .loft {
                    toggle(&x.sketches, s)
                } else {
                    let changed = x.sketches.first != s
                    x.sketches = [s]
                    if changed, x.kind == .revolve { x.axis = .sketchY(s) }
                    nextField = nil
                }
            default: break
            }
            kind = .surface(x)
        case (.axis, .surface(var x)):
            if let a = axis() { x.axis = a; nextField = nil }
            kind = .surface(x)
        case (.edges, .patch(var x)):
            if case .edge(let b, let ed) = pick, let r = edgeRef(b, ed) { toggle(&x.edges, r) }
            kind = .patch(x)
        case (.bodies, .sew(var x)):
            if let b = pick.body { toggle(&x.bodies, b) }
            kind = .sew(x)
        case (.bodies, .thicken(var x)):
            if let b = pick.body { toggle(&x.bodies, b) }
            kind = .thicken(x)
        case (.path, .rib(var x)):
            switch pick {
            case .sketchLine(let s, _), .region(let s, _): x.sketch = s; nextField = nil
            default: break
            }
            kind = .rib(x)
        case (.path, .sweep(var x)):
            switch pick {
            case .sketchLine(let s, _), .region(let s, _): x.path = s
            default: break
            }
            kind = .sweep(x)
            nextField = nil
        case (.axis, .revolve(var x)):
            if let a = axis() { x.axis = a; nextField = nil }
            kind = .revolve(x)
        case (.axis, .pattern(var x)):
            if let a = axis() { x.axis = a; nextField = nil }
            kind = .pattern(x)
        case (.axis, .move(var x)):
            if let a = axis() { x.axis = a; nextField = nil }
            kind = .move(x)
        case (.direction, .pattern(var x)):
            if let a = axis() { x.direction = a; nextField = nil }
            kind = .pattern(x)
        case (.direction2, .pattern(var x)):
            if let a = axis() { x.direction2 = a; nextField = nil }
            kind = .pattern(x)
        case (.edges, .fillet(var x)):
            if case .edge(let b, let ed) = pick, let r = edgeRef(b, ed) { toggle(&x.edges, r) }
            if case .face(let b, let f) = pick { toggleAll(&x.edges, faceBoundary(b, f)) }
            kind = .fillet(x)
        case (.edges, .chamfer(var x)):
            if case .edge(let b, let ed) = pick, let r = edgeRef(b, ed) { toggle(&x.edges, r) }
            if case .face(let b, let f) = pick { toggleAll(&x.edges, faceBoundary(b, f)) }
            kind = .chamfer(x)
        case (.faces, .thread(var x)):
            if case .face(let b, let f) = pick, let info = faceInfo(pick) {
                if info.cylindrical, let r = faceRef(b, f) {
                    if x.face != r { x.pitch = ThreadFeature.coarsePitch(diameter: info.radius * 2) }
                    x.face = r
                    x.diameter = info.radius * 2
                    nextField = nil
                } else {
                    message = "Threads go on round faces: tap the side of a shaft or the inside of a hole."
                }
            }
            kind = .thread(x)
        case (.faces, .draft(var x)):
            if case .face(let b, let f) = pick, let r = faceRef(b, f) {
                if !x.faces.isEmpty && x.body != b { x.faces = [] }
                x.body = b
                toggle(&x.faces, r)
            }
            kind = .draft(x)
        case (.plane, .draft(var x)):
            if let p = planeRef() { x.plane = p; nextField = .faces }
            kind = .draft(x)
        case (.faces, .shell(var x)):
            if case .face(let b, let f) = pick, let r = faceRef(b, f) {
                if !x.faces.isEmpty && x.body != b { x.faces = [] }
                x.body = b
                toggle(&x.faces, r)
            }
            kind = .shell(x)
        case (.face, .hole(var x)):
            if case .face(let b, let f) = pick, let r = faceRef(b, f) {
                let at = point.map { $0 - r.normal * simd_dot($0 - r.centroid, r.normal) } ?? r.centroid
                if x.face == r {
                    if let i = x.points.firstIndex(where: { simd_length($0 - at) < max(x.diameter, 1) }) { x.points.remove(at: i) } else { x.points.append(at) }
                } else {
                    x.face = r
                    x.points = [at]
                    x.direction = -r.normal
                }
            }
            kind = .hole(x)
        case (.face, .pushPull(var x)):
            if case .face(let b, let f) = pick, let r = faceRef(b, f) { x.face = r; nextField = nil }
            kind = .pushPull(x)
        case (.plane, .mirror(var x)):
            if let p = planeRef() { x.plane = p; nextField = nil }
            kind = .mirror(x)
        case (.plane, .split(var x)):
            if let p = planeRef() { x.plane = p; nextField = nil }
            kind = .split(x)
        case (.plane, .plane(var x)):
            if let p = planeRef() { x.base = PlaneRef(base: p.base, offset: x.base.offset, flip: x.base.flip); nextField = nil }
            kind = .plane(x)
        case (.faces, .plane(var x)):
            if case .face(let b, let f) = pick, let info = faceInfo(pick), info.planar, let r = faceRef(b, f) {
                toggle(&x.faces, r)
                if x.faces.count > 2 { x.faces.removeFirst(x.faces.count - 2) }
                if x.faces.count == 2 { nextField = nil }
            }
            kind = .plane(x)
        case (.axis, .plane(var x)):
            if let a = axis() { x.axis = a; nextField = nil }
            kind = .plane(x)
        case (.jointMoving, .joint(var x)):
            if let o = jointOrigin(for: pick) {
                x.moving = o
                if x.fixed.isSet, jointBody(x.fixed) == jointBody(o) { x.fixed = JointOrigin() }
                nextField = x.fixed.isSet ? nil : .jointFixed
            }
            kind = .joint(x)
        case (.jointFixed, .joint(var x)):
            if let o = jointOrigin(for: pick) {
                guard jointBody(o) != jointBody(x.moving) else {
                    message = "Pick a face or edge on the other body"
                    return
                }
                x.fixed = o
                nextField = x.moving.isSet ? nil : .jointMoving
            }
            kind = .joint(x)
        case (.bodies, .pattern(var x)):
            if let b = pick.body { toggle(&x.bodies, b); x.features = [] }
            kind = .pattern(x)
        case (.bodies, .mirror(var x)):
            if let b = pick.body { toggle(&x.bodies, b); x.features = [] }
            kind = .mirror(x)
        case (.bodies, .move(var x)):
            if let b = pick.body { toggle(&x.bodies, b) }
            kind = .move(x)
        case (.bodies, .split(var x)):
            if let b = pick.body { x.body = b; nextField = nil }
            kind = .split(x)
        case (.target, .combine(var x)):
            if let b = pick.body { x.target = b; x.tools.removeAll { $0 == b }; nextField = .tools }
            kind = .combine(x)
        case (.tools, .combine(var x)):
            if let b = pick.body, b != x.target { toggle(&x.tools, b) }
            kind = .combine(x)
        default:
            return
        }
        updateEdit { $0.kind = kind }
        if nextField != field { setField(nextField) }
    }

    /// A joint origin from a tap: a flat or round face, or a straight or round edge.
    func jointOrigin(for pick: CadPick) -> JointOrigin? {
        switch pick {
        case .face(let b, let f):
            guard let info = faceInfo(pick), info.planar || info.cylindrical, let r = faceRef(b, f) else { return nil }
            return JointOrigin(face: r)
        case .edge(let b, let e):
            guard let info = edgeInfo(pick), info.kind <= 1, let r = edgeRef(b, e) else { return nil }
            return JointOrigin(edge: r)
        default:
            return nil
        }
    }

    func jointBody(_ o: JointOrigin) -> Int? { o.face?.body ?? o.edge?.body }

    /// Adds or removes a feature from a pattern or mirror, from the timeline.
    func toggleFeatureInEdit(_ id: UUID) {
        guard let e = edit, e.field == .features else { return }
        updateEdit { f in
            switch f.kind {
            case .pattern(var x):
                if let i = x.features.firstIndex(of: id) { x.features.remove(at: i) } else { x.features.append(id); x.bodies = [] }
                f.kind = .pattern(x)
            case .mirror(var x):
                if let i = x.features.firstIndex(of: id) { x.features.remove(at: i) } else { x.features.append(id); x.bodies = [] }
                f.kind = .mirror(x)
            default:
                break
            }
        }
    }
}

// MARK: - Inspector

struct CadInspector: View {
    let store: CadStore
    @State private var flatFile: ExportFile?
    @State private var flatError: String?

    var body: some View {
        if let e = store.edit {
            VStack(spacing: 0) {
                header(e)
                Divider()
                Form {
                    if let error = store.featureError(e.feature.id) {
                        Section { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.statusRed).font(.subheadline) }
                    }
                    content(e)
                }
                .formStyle(.grouped)
                .scrollContentBackground(.hidden)
                .environment(\.cadExpressions, store.expressionContext)
            }
            .frame(width: 330)
            .background(Color(uiColor: .systemGroupedBackground))
            .sheet(item: $flatFile) { file in ShareSheet(url: file.url).ignoresSafeArea() }
            .alert("Couldn't export the flat pattern", isPresented: Binding(get: { flatError != nil }, set: { if !$0 { flatError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(flatError ?? "") }
        }
    }

    private func header(_ e: EditSession) -> some View {
        HStack {
            Button("Cancel", role: .cancel) { store.cancelEdit() }
                .keyboardShortcut(.cancelAction)
            Spacer()
            VStack(spacing: 1) {
                Text(e.isNew ? e.feature.kind.typeName : e.feature.name).font(.headline)
                if store.building {
                    Text("Building…").font(.caption).foregroundStyle(.secondary)
                } else if store.buildMillis > 0 {
                    Text("\(store.buildMillis) ms").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            Spacer()
            Button("OK") { store.commitEdit() }
                .fontWeight(.semibold)
                .keyboardShortcut(.return, modifiers: [])
                .disabled(!isComplete(e.feature.kind))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func isComplete(_ k: FeatureKind) -> Bool {
        switch k {
        case .extrude(let x): !x.profile.isEmpty
        case .revolve(let x): !x.profile.isEmpty
        case .sweep(let x): !x.profile.isEmpty && x.path != nil
        case .loft(let x): x.profiles.count >= 2
        case .fillet(let x): !x.edges.isEmpty
        case .chamfer(let x): !x.edges.isEmpty
        case .shell: true
        case .hole(let x): x.face != nil && !x.points.isEmpty
        case .pattern(let x): !x.bodies.isEmpty || !x.features.isEmpty
        case .mirror(let x): !x.bodies.isEmpty || !x.features.isEmpty
        case .pushPull(let x): x.face != nil
        case .combine(let x): !x.tools.isEmpty
        case .move(let x): !x.bodies.isEmpty
        case .plane(let x): x.kind != .midplane || x.faces.count == 2
        case .joint(let x): x.moving.isSet && x.fixed.isSet
        case .sheetMetal(let x): !x.profile.isEmpty
        case .surface(let x): x.kind == .loft ? x.sketches.count >= 2 : !x.sketches.isEmpty
        case .patch(let x): x.edges.count >= 2
        case .sew(let x): !x.bodies.isEmpty
        case .thicken(let x): !x.bodies.isEmpty
        case .draft(let x): !x.faces.isEmpty
        case .thread(let x): x.face != nil
        case .rib(let x): x.sketch != nil
        default: true
        }
    }

    // MARK: Bindings

    private func bind<T>(_ value: T, _ wrap: @escaping (T) -> FeatureKind, _ unwrap: @escaping (FeatureKind) -> T?) -> Binding<T> {
        Binding(
            get: { store.edit.flatMap { unwrap($0.feature.kind) } ?? value },
            set: { v in store.updateEdit { $0.kind = wrap(v) } }
        )
    }

    private var nameBinding: Binding<String> {
        Binding(get: { store.edit?.feature.name ?? "" }, set: { n in store.updateEdit { $0.name = n } })
    }

    // MARK: Content

    @ViewBuilder
    private func content(_ e: EditSession) -> some View {
        Section { TextField("Name", text: nameBinding) }
        switch e.feature.kind {
        case .extrude(let v):
            let x = bind(v, { .extrude($0) }, { guard case .extrude(let y) = $0 else { return nil }; return y })
            Section("Profile") { pickRow("Regions", profileSummary(v.profile), .profile, e) }
            Section("Extent") {
                Picker("Direction", selection: x.extent) { ForEach(ExtentKind.allCases) { Text($0.title).tag($0) } }
                if v.extent != .throughAll { NumberField(title: v.extent == .twoSides ? "Side 1" : "Distance", value: x.distance, key: "distance") }
                if v.extent == .twoSides { NumberField(title: "Side 2", value: x.distance2, key: "distance2") }
                NumberField(title: "Taper", value: x.taper, unit: "°", allowNegative: true, key: "taper")
                Toggle("Flip direction", isOn: x.flip)
            }
            opSection(x.op)
        case .revolve(let v):
            let x = bind(v, { .revolve($0) }, { guard case .revolve(let y) = $0 else { return nil }; return y })
            Section("Profile") {
                pickRow("Regions", profileSummary(v.profile), .profile, e)
                axisPicker(x.axis, sketch: v.profile.sketch, e)
            }
            Section("Angle") {
                NumberField(title: "Angle", value: x.angle, unit: "°", key: "angle")
                Toggle("Symmetric", isOn: x.symmetric)
                Toggle("Flip direction", isOn: x.flip)
            }
            opSection(x.op)
        case .sweep(let v):
            let x = bind(v, { .sweep($0) }, { guard case .sweep(let y) = $0 else { return nil }; return y })
            Section("Profile and path") {
                pickRow("Profile", profileSummary(v.profile), .profile, e)
                pickRow("Path", v.path.flatMap { store.doc.feature($0)?.name } ?? "Tap a sketch curve", .path, e)
                Toggle("Keep profile upright", isOn: x.frenet)
            }
            opSection(x.op)
        case .loft(let v):
            let x = bind(v, { .loft($0) }, { guard case .loft(let y) = $0 else { return nil }; return y })
            Section {
                pickRow("Profiles", v.profiles.isEmpty ? "Tap regions in order" : "\(v.profiles.count) sketches", .profiles, e)
                ForEach(Array(v.profiles.enumerated()), id: \.offset) { i, p in
                    Text("\(i + 1). \(store.doc.feature(p.sketch)?.name ?? "Sketch")").font(.subheadline).foregroundStyle(.secondary)
                }
                Toggle("Straight sections", isOn: x.ruled)
            } footer: { Text("Profiles are joined in the order you tap them.") }
            opSection(x.op)
        case .fillet(let v):
            let x = bind(v, { .fillet($0) }, { guard case .fillet(let y) = $0 else { return nil }; return y })
            Section {
                pickRow("Edges", count(v.edges.count, "edge"), .edges, e)
                NumberField(title: "Radius", value: x.radius, key: "radius")
                NumberField(title: "End radius", value: x.radius2, zeroText: "Same", key: "radius2")
            } footer: { Text("Set an end radius for a fillet that changes along the edge.") }
        case .chamfer(let v):
            let x = bind(v, { .chamfer($0) }, { guard case .chamfer(let y) = $0 else { return nil }; return y })
            Section {
                pickRow("Edges", count(v.edges.count, "edge"), .edges, e)
                NumberField(title: "Distance", value: x.distance, key: "distance")
                NumberField(title: "Second distance", value: x.distance2, zeroText: "Same", key: "distance2")
            }
        case .rib(let v):
            let x = bind(v, { .rib($0) }, { guard case .rib(let y) = $0 else { return nil }; return y })
            Section {
                pickRow("Curve", v.sketch.flatMap { store.doc.feature($0)?.name } ?? "Tap a sketch line", .path, e)
                NumberField(title: "Thickness", value: x.thickness, key: "thickness")
            } footer: { Text("Draw an open line or curve on a plane through the part, with its ends on the body. The rib fills the gap under it, centerd on the sketch plane.") }
        case .thread(let v):
            let x = bind(v, { .thread($0) }, { guard case .thread(let y) = $0 else { return nil }; return y })
            Section {
                pickRow("Face", v.face == nil ? "Tap a shaft or hole" : threadSize(v), .faces, e)
                NumberField(title: "Pitch", value: x.pitch, key: "pitch")
                NumberField(title: "Depth", value: x.depth, zeroText: "ISO", key: "depth")
                Toggle("Left hand", isOn: x.leftHand)
            } footer: { Text("A 60° metric thread, cut outward on a shaft and into the wall on a hole. Model the shaft or hole at the nominal size; for printed threads, make holes about 0.2 mm larger.") }
            Section("Extent") {
                NumberField(title: "Length", value: x.length, zeroText: "Whole face", key: "length")
                NumberField(title: "Offset", value: x.offset, key: "offset")
                Toggle("Start from the other end", isOn: x.fromEnd)
            }
        case .draft(let v):
            let x = bind(v, { .draft($0) }, { guard case .draft(let y) = $0 else { return nil }; return y })
            Section {
                pickRow("Faces", v.faces.isEmpty ? "Tap faces" : count(v.faces.count, "face"), .faces, e)
                NumberField(title: "Angle", value: x.angle, unit: "°", key: "angle")
                Toggle("Flip direction", isOn: x.flip)
            } footer: { Text("Side faces tilt by the angle. They keep their size where they cross the neutral plane.") }
            Section("Neutral plane") {
                planePicker(x.plane, e, offsetKey: "plane.offset")
            }
        case .shell(let v):
            let x = bind(v, { .shell($0) }, { guard case .shell(let y) = $0 else { return nil }; return y })
            Section {
                pickRow("Open faces", v.faces.isEmpty ? "None (hollow)" : count(v.faces.count, "face"), .faces, e)
                NumberField(title: "Thickness", value: x.thickness, key: "thickness")
            } footer: { Text("Pick the faces to remove. With none, the body is hollowed inside.") }
        case .hole(let v):
            let x = bind(v, { .hole($0) }, { guard case .hole(let y) = $0 else { return nil }; return y })
            Section {
                pickRow("Placement", v.face == nil ? "Tap a flat face" : count(v.points.count, "hole"), .face, e)
            } footer: { Text("Tap a face where each hole goes. Tap a hole again to remove it.") }
            Section("Hole") {
                Picker("Type", selection: x.kind) { ForEach(HoleKind.allCases) { Text($0.title).tag($0) } }
                NumberField(title: "Diameter", value: x.diameter, key: "diameter")
                NumberField(title: "Depth", value: x.depth, zeroText: "Through all", key: "depth")
                if v.kind == .counterbore {
                    NumberField(title: "Counterbore ⌀", value: x.cbDiameter, key: "cbDiameter")
                    NumberField(title: "Counterbore depth", value: x.cbDepth, key: "cbDepth")
                }
                if v.kind == .countersink {
                    NumberField(title: "Countersink ⌀", value: x.csDiameter, key: "csDiameter")
                    NumberField(title: "Countersink angle", value: x.csAngle, unit: "°", key: "csAngle")
                }
                if v.depth > 0 { NumberField(title: "Tip angle", value: x.tipAngle, unit: "°", zeroText: "Flat", key: "tipAngle") }
            }
            if !v.points.isEmpty {
                Section("Positions") {
                    ForEach(v.points.indices, id: \.self) { i in
                        HStack {
                            Text("Hole \(i + 1)")
                            Spacer()
                            Text("\(Format.number(v.points[i].x, digits: 2)), \(Format.number(v.points[i].y, digits: 2)), \(Format.number(v.points[i].z, digits: 2))")
                                .foregroundStyle(.secondary).monospacedDigit().font(.subheadline)
                        }
                    }
                }
            }
        case .pattern(let v):
            let x = bind(v, { .pattern($0) }, { guard case .pattern(let y) = $0 else { return nil }; return y })
            Section("Objects") {
                pickRow("Bodies", v.bodies.isEmpty ? "None" : count(v.bodies.count, "body"), .bodies, e)
                pickRow("Features", v.features.isEmpty ? "None" : count(v.features.count, "feature"), .features, e)
            }
            Section("Layout") {
                Picker("Type", selection: x.kind) { ForEach(PatternKind.allCases) { Text($0.title).tag($0) } }
                if v.kind == .linear {
                    axisMenu("Direction", x.direction, field: .direction, e)
                    Stepper("Count: \(v.count)", value: x.count, in: 1...100)
                    NumberField(title: "Spacing", value: x.spacing, allowNegative: true, key: "spacing")
                    Stepper("Second count: \(v.count2)", value: x.count2, in: 1...100)
                    if v.count2 > 1 {
                        axisMenu("Second direction", Binding(get: { x.wrappedValue.direction2 ?? .y }, set: { x.wrappedValue.direction2 = $0 }), field: .direction2, e)
                        NumberField(title: "Second spacing", value: x.spacing2, allowNegative: true, key: "spacing2")
                    }
                } else {
                    axisMenu("Axis", x.axis, field: .axis, e)
                    Stepper("Count: \(v.circularCount)", value: x.circularCount, in: 2...360)
                    NumberField(title: "Total angle", value: x.angle, unit: "°", key: "angle")
                }
            }
        case .mirror(let v):
            let x = bind(v, { .mirror($0) }, { guard case .mirror(let y) = $0 else { return nil }; return y })
            Section("Objects") {
                pickRow("Bodies", v.bodies.isEmpty ? "None" : count(v.bodies.count, "body"), .bodies, e)
                pickRow("Features", v.features.isEmpty ? "None" : count(v.features.count, "feature"), .features, e)
            }
            Section("Mirror plane") { planePicker(x.plane, e, offsetKey: "plane.offset") }
        case .pushPull(let v):
            let x = bind(v, { .pushPull($0) }, { guard case .pushPull(let y) = $0 else { return nil }; return y })
            Section {
                pickRow("Face", v.face == nil ? "Tap a face" : "1 face", .face, e)
                NumberField(title: "Distance", value: x.distance, allowNegative: true, key: "distance")
            } footer: { Text("Moves a face along its normal. A negative distance pushes it in.") }
        case .primitive(let v):
            let x = bind(v, { .primitive($0) }, { guard case .primitive(let y) = $0 else { return nil }; return y })
            Section(v.kind.title) {
                switch v.kind {
                case .box:
                    NumberField(title: "Width (X)", value: x.size.x, key: "size.0")
                    NumberField(title: "Depth (Y)", value: x.size.y, key: "size.1")
                    NumberField(title: "Height (Z)", value: x.size.z, key: "size.2")
                case .cylinder:
                    NumberField(title: "Radius", value: x.radius, key: "radius")
                    NumberField(title: "Height", value: x.height, key: "height")
                case .sphere:
                    NumberField(title: "Radius", value: x.radius, key: "radius")
                case .cone:
                    NumberField(title: "Base radius", value: x.radius, key: "radius")
                    NumberField(title: "Top radius", value: x.radius2, zeroText: "Point", key: "radius2")
                    NumberField(title: "Height", value: x.height, key: "height")
                case .torus:
                    NumberField(title: "Ring radius", value: x.radius, key: "radius")
                    NumberField(title: "Tube radius", value: x.radius2, key: "radius2")
                case .coil:
                    NumberField(title: "Coil radius", value: x.radius, key: "radius")
                    NumberField(title: "Wire radius", value: x.radius2, key: "radius2")
                    NumberField(title: "Pitch", value: x.coilPitch, key: "pitch")
                    NumberField(title: "Height", value: x.height, key: "height")
                    Toggle("Left hand", isOn: x.coilLeftHand)
                }
            }
            Section("Position") {
                NumberField(title: "X", value: x.position.x, allowNegative: true, key: "position.0")
                NumberField(title: "Y", value: x.position.y, allowNegative: true, key: "position.1")
                NumberField(title: "Z", value: x.position.z, allowNegative: true, key: "position.2")
            }
            opSection(x.op)
        case .combine(let v):
            let x = bind(v, { .combine($0) }, { guard case .combine(let y) = $0 else { return nil }; return y })
            Section {
                pickRow("Target", bodyName(v.target), .target, e)
                pickRow("Tools", v.tools.isEmpty ? "Tap bodies" : count(v.tools.count, "body"), .tools, e)
                Picker("Operation", selection: x.op) {
                    ForEach([BodyOp.join, .cut, .intersect]) { Text($0.title).tag($0) }
                }
                Toggle("Keep tools", isOn: x.keepTools)
            }
        case .split(let v):
            let x = bind(v, { .split($0) }, { guard case .split(let y) = $0 else { return nil }; return y })
            Section("Body") { pickRow("Body", bodyName(v.body), .bodies, e) }
            Section("Split with") { planePicker(x.plane, e, offsetKey: "plane.offset") }
        case .move(let v):
            let x = bind(v, { .move($0) }, { guard case .move(let y) = $0 else { return nil }; return y })
            Section("Bodies") {
                pickRow("Bodies", v.bodies.isEmpty ? "Tap bodies" : count(v.bodies.count, "body"), .bodies, e)
                Toggle("Make a copy", isOn: x.copy)
            }
            Section("Move") {
                NumberField(title: "X", value: x.translation.x, allowNegative: true, key: "translation.0")
                NumberField(title: "Y", value: x.translation.y, allowNegative: true, key: "translation.1")
                NumberField(title: "Z", value: x.translation.z, allowNegative: true, key: "translation.2")
            }
            Section("Rotate and scale") {
                axisMenu("Axis", x.axis, field: .axis, e)
                NumberField(title: "Angle", value: x.angle, unit: "°", allowNegative: true, key: "angle")
                NumberField(title: "Scale", value: x.scale, unit: "×", key: "scale")
            }
        case .plane(let v):
            let x = bind(v, { .plane($0) }, { guard case .plane(let y) = $0 else { return nil }; return y })
            Section {
                Picker("Type", selection: x.kind) { ForEach(DatumKind.allCases) { Text($0.title).tag($0) } }
                    .pickerStyle(.segmented)
            }
            switch v.kind {
            case .offset:
                Section("From") { planePicker(x.base, e, offsetKey: "base.offset") }
            case .angle:
                Section("From") {
                    planePicker(x.base, e, offsetKey: "base.offset")
                    axisMenu("Turn about", x.axis, field: .axis, e)
                    NumberField(title: "Angle", value: x.angle, unit: "°", allowNegative: true, key: "angle")
                }
            case .midplane:
                Section("Between") {
                    pickRow("Faces", v.faces.count == 2 ? "2 faces" : "Tap \(2 - v.faces.count) flat \(v.faces.count == 1 ? "face" : "faces")", .faces, e)
                    NumberField(title: "Offset", value: x.base.offset, allowNegative: true, key: "base.offset")
                }
            }
            Section {
                Toggle("Flip normal", isOn: x.base.flip)
            }
        case .joint(let v):
            let x = bind(v, { .joint($0) }, { guard case .joint(let y) = $0 else { return nil }; return y })
            jointContent(v, x, e)
        case .sheetMetal(let v):
            let x = bind(v, { .sheetMetal($0) }, { guard case .sheetMetal(let y) = $0 else { return nil }; return y })
            sheetMetalContent(v, x, e)
        case .surface(let v):
            let x = bind(v, { .surface($0) }, { guard case .surface(let y) = $0 else { return nil }; return y })
            surfaceContent(v, x, e)
        case .patch(let v):
            Section {
                pickRow("Boundary", v.edges.isEmpty ? "Tap edges" : count(v.edges.count, "edge"), .edges, e)
            } footer: { Text("Tap every edge around the opening. The patch is a new surface body; sew it to close a shape.") }
        case .sew(let v):
            let x = bind(v, { .sew($0) }, { guard case .sew(let y) = $0 else { return nil }; return y })
            Section {
                pickRow("Surfaces", v.bodies.isEmpty ? "Tap bodies" : count(v.bodies.count, "body"), .bodies, e)
                NumberField(title: "Gap tolerance", value: x.tolerance, key: "tolerance")
                Toggle("Make a solid when closed", isOn: x.solid)
            } footer: { Text("Edges closer than the tolerance are joined into one.") }
        case .thicken(let v):
            let x = bind(v, { .thicken($0) }, { guard case .thicken(let y) = $0 else { return nil }; return y })
            Section {
                pickRow("Surfaces", v.bodies.isEmpty ? "Tap bodies" : count(v.bodies.count, "body"), .bodies, e)
                NumberField(title: "Thickness", value: x.thickness, allowNegative: true, key: "thickness")
            } footer: { Text("A negative thickness grows the solid to the other side of the surface.") }
        case .sketch, .importSTEP:
            EmptyView()
        }
    }

    // MARK: Rows

    private func count(_ n: Int, _ noun: String) -> String {
        let plural = noun == "body" ? "bodies" : noun + "s"
        return n == 1 ? "1 \(noun)" : "\(n) \(plural)"
    }

    private func bodyName(_ i: Int) -> String {
        store.scene.bodies.indices.contains(i) ? store.scene.bodies[i].name : "Tap a body"
    }

    private func profileSummary(_ p: ProfileRef) -> String {
        guard !p.isEmpty else { return "Tap regions" }
        let name = store.doc.feature(p.sketch)?.name ?? "Sketch"
        return p.points.count == 1 ? "1 region in \(name)" : "\(p.points.count) regions in \(name)"
    }

    private func threadSize(_ t: ThreadFeature) -> String {
        guard let d = t.diameter else { return "Round face" }
        return "M\(Format.number(d, digits: 1)) × \(Format.number(t.pitch, digits: 2))"
    }

    private func pickRow(_ title: String, _ summary: String, _ field: PickField, _ e: EditSession) -> some View {
        let active = e.field == field
        return Button {
            store.setField(active ? nil : field)
        } label: {
            HStack {
                Text(title).foregroundStyle(Color.primary)
                Spacer()
                Text(summary)
                    .foregroundStyle(active ? Color.appAccent : Color.secondary)
                    .lineLimit(1)
                Image(systemName: active ? "hand.tap.fill" : "hand.tap")
                    .foregroundStyle(active ? Color.appAccent : Color.secondary)
                    .imageScale(.small)
            }
        }
        .listRowBackground(active ? Color.appAccent.opacity(0.10) : nil)
        .accessibilityHint(active ? "Picking now. Tap in the view to choose." : "Choose in the view")
    }

    private func opSection(_ op: Binding<BodyOp>) -> some View {
        Section("Result") {
            Picker("Operation", selection: op) { ForEach(BodyOp.allCases) { Label($0.title, systemImage: $0.symbol).tag($0) } }
                .pickerStyle(.menu)
        }
    }

    private func axisPicker(_ axis: Binding<AxisRef>, sketch: UUID, _ e: EditSession) -> some View {
        Menu {
            Button("Sketch X axis") { axis.wrappedValue = .sketchX(sketch) }
            Button("Sketch Y axis") { axis.wrappedValue = .sketchY(sketch) }
            Divider()
            Button("X axis") { axis.wrappedValue = .x }
            Button("Y axis") { axis.wrappedValue = .y }
            Button("Z axis") { axis.wrappedValue = .z }
            Divider()
            Button("Pick a line or edge…") { store.setField(.axis) }
        } label: {
            HStack {
                Text("Axis").foregroundStyle(Color.primary)
                Spacer()
                Text(axis.wrappedValue.title).foregroundStyle(e.field == .axis ? Color.appAccent : Color.secondary)
            }
        }
    }

    private func axisMenu(_ title: String, _ axis: Binding<AxisRef>, field: PickField, _ e: EditSession) -> some View {
        Menu {
            Button("X axis") { axis.wrappedValue = .x }
            Button("Y axis") { axis.wrappedValue = .y }
            Button("Z axis") { axis.wrappedValue = .z }
            Divider()
            Button("Pick a line or edge…") { store.setField(field) }
        } label: {
            HStack {
                Text(title).foregroundStyle(Color.primary)
                Spacer()
                Text(axis.wrappedValue.title).foregroundStyle(e.field == field ? Color.appAccent : Color.secondary)
            }
        }
    }

    @ViewBuilder
    private func planePicker(_ plane: Binding<PlaneRef>, _ e: EditSession, offsetKey: String? = nil) -> some View {
        Menu {
            Button("Top plane (XY)") { plane.wrappedValue.base = .xy }
            Button("Front plane (XZ)") { plane.wrappedValue.base = .xz }
            Button("Right plane (YZ)") { plane.wrappedValue.base = .yz }
            if !store.datumFeatures.isEmpty {
                Divider()
                ForEach(store.datumFeatures) { f in
                    Button(f.name) { plane.wrappedValue.base = .datum(f.id) }
                }
            }
            Divider()
            Button("Pick a flat face or plane…") { store.setField(.plane) }
        } label: {
            HStack {
                Text("Plane").foregroundStyle(Color.primary)
                Spacer()
                Text(store.planeTitle(plane.wrappedValue)).foregroundStyle(e.field == .plane ? Color.appAccent : Color.secondary)
            }
        }
        NumberField(title: "Offset", value: plane.offset, allowNegative: true, key: offsetKey)
    }
}

/// A number typed as text, with sums and units ("20 + 2.5", "1 in"), set
/// when the field is submitted or loses focus.
struct NumberField: View {
    let title: String
    @Binding var value: Double
    var unit = "mm"
    var allowNegative = false
    var zeroText: String?
    /// Where an expression for this number is kept on the feature, if it can have one.
    var key: String?
    @Environment(\.cadExpressions) private var expressions
    @State private var text = ""
    @FocusState private var focused: Bool
    /// The value when a scrub on the name started.
    @State private var scrubStart: Double?

    private var fullKey: String? { key.map { unit == "°" ? "°" + $0 : $0 } }
    private var expression: String? { fullKey.flatMap { expressions.expression($0) } }

    var body: some View {
        HStack {
            // Drag sideways on the name to change the value, with the model
            // updating as you drag, as in Fusion and Photoshop.
            Text(title)
                .overlay(alignment: .bottom) {
                    if scrubStart != nil { Rectangle().fill(Color.appAccent).frame(height: 2).offset(y: 3) }
                }
                .contentShape(Rectangle())
                .gesture(scrub)
                .accessibilityAdjustableAction { direction in
                    let step = unit == "°" ? 1.0 : 0.5
                    switch direction {
                    case .increment: value += step
                    case .decrement: value = allowNegative ? value - step : max(0, value - step)
                    @unknown default: break
                    }
                }
                .help("Drag sideways to change")
            Spacer()
            VStack(alignment: .trailing, spacing: 0) {
                TextField(zeroText ?? "0", text: $text)
                    .accessibilityLabel(title)
                    .accessibilityIdentifier("field.\(title)")
                    .multilineTextAlignment(.trailing)
                    .keyboardType(.numbersAndPunctuation)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .monospacedDigit()
                    .focused($focused)
                    .onSubmit(commit)
                if expression != nil, !focused {
                    Text("= \(Format.number(value))")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: expression == nil ? 120 : 160)
            Text(unit).foregroundStyle(.secondary).frame(minWidth: 22, alignment: .leading)
        }
        .onAppear(perform: refresh)
        .onChange(of: value) { _, _ in if !focused { refresh() } }
        .onChange(of: focused) { _, now in if !now { commit() } }
    }

    /// 0.1 mm or 0.5° per point dragged, rounded to that step, so values
    /// land on round numbers.
    private var scrub: some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { g in
                if scrubStart == nil {
                    // Typing in progress is committed first, so letting go of
                    // the field later doesn't put the typed value back.
                    if focused { focused = false; commit() }
                    scrubStart = value
                    if let fullKey, expression != nil { expressions.setExpression(fullKey, nil) }
                }
                let step = unit == "°" ? 0.5 : 0.1
                var v = (scrubStart ?? value) + Double(g.translation.width) * step
                v = (v / step).rounded() * step
                if !allowNegative { v = max(0, v) }
                if v != value { value = v }
            }
            .onEnded { _ in scrubStart = nil }
    }

    private func refresh() {
        if let expression {
            text = expression
        } else {
            text = value == 0 && zeroText != nil ? "" : Format.number(value, digits: 3)
        }
    }

    private func commit() {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty, zeroText != nil {
            if let fullKey, expression != nil { expressions.setExpression(fullKey, nil) }
            value = 0
            return
        }
        guard var v = ValueParser.parse(trimmed, angle: unit == "°", variables: expressions.variables) else { refresh(); return }
        if !allowNegative { v = abs(v) }
        if let fullKey {
            if ValueParser.usesNames(trimmed) {
                if expression != trimmed { expressions.setExpression(fullKey, trimmed) }
            } else if expression != nil {
                expressions.setExpression(fullKey, nil)
            }
        }
        if v != value { value = v } else { refresh() }
    }
}

// MARK: - Joints

extension CadInspector {
    private func originSummary(_ o: JointOrigin) -> String {
        if let f = o.face { return "Face on \(bodyName(f.body))" }
        if let ed = o.edge { return "Edge on \(bodyName(ed.body))" }
        return "Tap a face or edge"
    }

    @ViewBuilder
    fileprivate func jointContent(_ v: JointFeature, _ x: Binding<JointFeature>, _ e: EditSession) -> some View {
        Section {
            Picker("Type", selection: x.kind) {
                ForEach(JointKind.allCases) { Label($0.title, systemImage: $0.symbol).tag($0) }
            }
            .pickerStyle(.menu)
        }
        Section {
            pickRow("Moving part", originSummary(v.moving), .jointMoving, e)
            pickRow("Attach to", originSummary(v.fixed), .jointFixed, e)
        } footer: {
            Text("Pick a flat or round face, or a straight or round edge, on each body. The first body moves.")
        }
        if v.kind == .revolute || v.kind == .slider || v.kind == .cylindrical || v.kind == .rigid {
            Section {
                Picker(v.kind == .slider ? "Slide along" : "Turn about", selection: x.axis) {
                    ForEach(JointAxis.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
            }
        }
        Section("Position") {
            switch v.kind {
            case .rigid:
                NumberField(title: "Angle", value: x.angle, unit: "°", allowNegative: true, key: "angle")
            case .revolute:
                JointDriveRow(store: store, value: v.angle, range: (v.minimum ?? -180)...(v.maximum ?? 180), unit: "°")
                NumberField(title: "Angle", value: x.angle, unit: "°", allowNegative: true, key: "angle")
            case .slider:
                JointDriveRow(store: store, value: v.distance, range: (v.minimum ?? -50)...(v.maximum ?? 50), unit: "mm")
                NumberField(title: "Distance", value: x.distance, allowNegative: true, key: "distance")
            case .cylindrical:
                JointDriveRow(store: store, value: v.angle, range: (v.minimum ?? -180)...(v.maximum ?? 180), unit: "°")
                NumberField(title: "Angle", value: x.angle, unit: "°", allowNegative: true, key: "angle")
                NumberField(title: "Distance", value: x.distance, allowNegative: true, key: "distance")
            case .planar:
                NumberField(title: "X", value: x.distance, allowNegative: true, key: "distance")
                NumberField(title: "Y", value: x.distance2, allowNegative: true, key: "distance2")
                NumberField(title: "Angle", value: x.angle, unit: "°", allowNegative: true, key: "angle")
            case .ball:
                NumberField(title: "Yaw", value: x.angle, unit: "°", allowNegative: true, key: "angle")
                NumberField(title: "Pitch", value: x.pitch, unit: "°", allowNegative: true, key: "pitch")
                NumberField(title: "Roll", value: x.roll, unit: "°", allowNegative: true, key: "roll")
            }
            NumberField(title: "Gap", value: x.offset, allowNegative: true, key: "offset")
            Toggle("Flip", isOn: x.flip)
        }
        if v.kind == .revolute || v.kind == .slider || v.kind == .cylindrical {
            Section("Limits") {
                Toggle("Limit motion", isOn: Binding(
                    get: { v.minimum != nil },
                    set: { on in
                        var j = v
                        if on {
                            let angle = v.kind.drivesAngle
                            j.minimum = angle ? 0 : 0
                            j.maximum = angle ? 90 : 20
                        } else {
                            j.minimum = nil
                            j.maximum = nil
                        }
                        x.wrappedValue = j
                    }))
                if v.minimum != nil {
                    NumberField(title: "Minimum", value: Binding(get: { v.minimum ?? 0 }, set: { x.wrappedValue.minimum = $0 }),
                                unit: v.kind.drivesAngle ? "°" : "mm", allowNegative: true)
                    NumberField(title: "Maximum", value: Binding(get: { v.maximum ?? 0 }, set: { x.wrappedValue.maximum = $0 }),
                                unit: v.kind.drivesAngle ? "°" : "mm", allowNegative: true)
                }
            }
        }
    }
}

// MARK: - Sheet metal and surfaces

extension CadInspector {
    @ViewBuilder
    fileprivate func sheetMetalContent(_ v: SheetMetalFeature, _ x: Binding<SheetMetalFeature>, _ e: EditSession) -> some View {
        Section("Plate") {
            pickRow("Region", profileSummary(v.profile), .profile, e)
            NumberField(title: "Thickness", value: x.thickness, key: "thickness")
            Toggle("Flip side", isOn: x.flip)
        }
        Section {
            NumberField(title: "Bend radius", value: x.bendRadius, key: "bendRadius")
            NumberField(title: "K-factor", value: x.kFactor, unit: "", key: "kFactor")
        } header: {
            Text("Bends")
        } footer: {
            Text("The K-factor places the neutral line through the thickness: about 0.44 for mild steel, 0.40 for aluminium, 0.33 for a tight bend in soft metal.")
        }
        let edges = store.sheetRegion(v).map(SheetMetal.edges(of:)) ?? []
        Section {
            if edges.isEmpty {
                Text(v.profile.isEmpty ? "Pick the plate's region first." : "The region has no straight edges.")
                    .foregroundStyle(.secondary)
            }
            ForEach(Array(edges.enumerated()), id: \.offset) { i, edge in
                let index = v.flanges.firstIndex { SheetMetal.edge(for: $0, in: edges) == edge }
                Toggle(isOn: Binding(
                    get: { index != nil },
                    set: { on in
                        if on, index == nil {
                            x.wrappedValue.flanges.append(SheetFlange(at: edge.mid))
                        } else if !on, let k = index, x.wrappedValue.flanges.indices.contains(k) {
                            x.wrappedValue.flanges.remove(at: k)
                        }
                    }
                )) {
                    Text("Edge \(i + 1)") + Text("  \(Format.mm(edge.length))").foregroundStyle(.secondary)
                }
                if let k = index, v.flanges.indices.contains(k) {
                    let f = flangeBinding(x, k)
                    NumberField(title: "Length", value: f.length, key: "flanges.\(k).length")
                    NumberField(title: "Angle", value: f.angle, unit: "°", key: "flanges.\(k).angle")
                    Picker("Direction", selection: f.down) {
                        Text("Up").tag(false)
                        Text("Down").tag(true)
                    }
                    .pickerStyle(.segmented)
                    NumberField(title: "End relief", value: f.inset, zeroText: "None", key: "flanges.\(k).inset")
                }
            }
        } header: {
            Text("Flanges")
        } footer: {
            Text("Length is the straight part past the bend. End relief keeps neighbouring flanges from touching at corners.")
        }
        Section("Flat pattern") {
            Toggle("Show flat", isOn: x.flat)
            if let region = store.sheetRegion(v) {
                let pattern = SheetMetal.flatPattern(v, region: region)
                if let size = SheetMetal.flatSize(pattern.outline) {
                    LabeledContent("Blank size", value: "\(Format.number(size.x, digits: 2)) × \(Format.number(size.y, digits: 2)) mm")
                }
                LabeledContent("Bends", value: "\(pattern.bends.count / 2)")
                if let first = v.flanges.first {
                    LabeledContent("Bend allowance", value: Format.mm(SheetMetal.bendAllowance(v, angle: first.angle)))
                }
            }
            Button {
                do {
                    flatFile = ExportFile(url: try store.flatPatternFile(v, name: store.edit?.feature.name ?? "Sheet metal"))
                } catch {
                    flatError = error.localizedDescription
                }
            } label: {
                Label("Export flat pattern (DXF)", systemImage: "square.and.arrow.up")
            }
            .disabled(store.sheetRegion(v) == nil)
        }
    }

    private func flangeBinding(_ x: Binding<SheetMetalFeature>, _ k: Int) -> Binding<SheetFlange> {
        Binding(
            get: { x.wrappedValue.flanges.indices.contains(k) ? x.wrappedValue.flanges[k] : SheetFlange(at: .zero) },
            set: { v in if x.wrappedValue.flanges.indices.contains(k) { x.wrappedValue.flanges[k] = v } }
        )
    }

    @ViewBuilder
    fileprivate func surfaceContent(_ v: SurfaceFeature, _ x: Binding<SurfaceFeature>, _ e: EditSession) -> some View {
        Section {
            Picker("Type", selection: x.kind) { ForEach(SurfaceKind.allCases) { Text($0.title).tag($0) } }
                .pickerStyle(.segmented)
            let names = v.sketches.compactMap { store.doc.feature($0)?.name }
            pickRow(v.kind == .loft ? "Sections" : "Curves",
                    names.isEmpty ? "Tap a sketch curve" : (v.kind == .loft ? "\(names.count) sketches" : names[0]), .curves, e)
            if v.kind == .loft {
                ForEach(Array(names.enumerated()), id: \.offset) { i, n in
                    Text("\(i + 1). \(n)").font(.subheadline).foregroundStyle(.secondary)
                }
            }
        } footer: {
            Text("Curves can be open. A sketch with one connected run of curves uses that run; otherwise each closed outline is used.")
        }
        switch v.kind {
        case .extrude:
            Section("Extent") {
                NumberField(title: "Distance", value: x.distance, allowNegative: true, key: "distance")
                Toggle("Symmetric", isOn: x.symmetric)
                Toggle("Flip direction", isOn: x.flip)
            }
        case .revolve:
            Section("Revolve") {
                axisPicker(x.axis, sketch: v.sketches.first ?? UUID(), e)
                NumberField(title: "Angle", value: x.angle, unit: "°", key: "angle")
                Toggle("Symmetric", isOn: x.symmetric)
                Toggle("Flip direction", isOn: x.flip)
            }
        case .loft:
            Section { Toggle("Straight sections", isOn: x.ruled) }
        }
    }
}
