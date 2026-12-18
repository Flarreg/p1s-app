import Foundation
import simd

// Replays a document's features into bodies. Runs on the kernel queue.
//
// Each feature's result is cached with the feature's JSON, so editing the
// last feature (dragging an extrude's distance, say) rebuilds only that
// feature and the ones after it.

struct BuiltBody {
    var name: String
    var shape: BRep
    /// The feature that made it, for "go to the feature" and colours.
    var origin: UUID?
}

struct BuiltSketch {
    var frame: CadFrame
    var data: SketchData
    var report: SolveReport
    var regions: [SketchRegion]
    var chain: [ProfileSegment]?
}

/// What a feature added or removed, kept so patterns and mirrors can
/// repeat it.
struct ToolRecord {
    var shape: BRep
    var op: BodyOp
}

struct BuildState {
    var bodies: [BuiltBody] = []
    var sketches: [UUID: BuiltSketch] = [:]
    var tools: [UUID: [ToolRecord]] = [:]
    /// Construction planes by feature.
    var planes: [UUID: CadFrame] = [:]
    var errors: [UUID: String] = [:]
    /// The size of everything so far, for "through all".
    var extent: Double = 100
}

final class CadBuilder: @unchecked Sendable {
    private var cache: [(key: Data, state: BuildState)] = []
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = .sortedKeys
        return e
    }()

    func reset() { cache.removeAll() }

    /// Builds features up to the rollback bar. Call on `Kernel.queue`.
    func build(_ source: CadDocument) -> BuildState {
        // Parameters first: features see plain numbers.
        let (doc, expressionErrors) = ExpressionResolver.apply(source)
        var state = BuildState()
        let active = Array(doc.features.prefix(doc.activeCount))
        var reused = 0
        for (i, feature) in active.enumerated() {
            let key = (try? encoder.encode(feature)) ?? Data()
            if i == reused, i < cache.count, cache[i].key == key {
                state = cache[i].state
                reused += 1
                continue
            }
            if !feature.suppressed {
                do {
                    try apply(feature, to: &state)
                } catch {
                    state.errors[feature.id] = (error as? CadError)?.message ?? error.localizedDescription
                }
            }
            state.extent = Self.extent(of: state.bodies)
            if i < cache.count {
                cache[i] = (key, state)
            } else {
                cache.append((key, state))
            }
        }
        if cache.count > active.count { cache.removeLast(cache.count - active.count) }
        // A cache entry is only valid if everything before it matched.
        if reused < active.count, cache.count > active.count { cache.removeLast(cache.count - active.count) }
        for (id, message) in expressionErrors where state.errors[id] == nil { state.errors[id] = message }
        return state
    }

    static func extent(of bodies: [BuiltBody]) -> Double {
        var lo = V3(repeating: .infinity), hi = V3(repeating: -.infinity)
        for b in bodies {
            guard let box = Kernel.bounds(b.shape) else { continue }
            lo = simd_min(lo, box.min)
            hi = simd_max(hi, box.max)
        }
        guard lo.x.isFinite, hi.x.isFinite else { return 100 }
        return max(simd_length(hi - lo) * 2 + 20, 100)
    }

    // MARK: - Features

    private func apply(_ f: CadFeature, to s: inout BuildState) throws {
        switch f.kind {
        case .sketch(let plane, let data):
            let frame = try resolvePlane(plane, s)
            let solved = try SketchSolver.solve(data)
            s.sketches[f.id] = BuiltSketch(frame: frame, data: solved.sketch, report: solved.report,
                                           regions: solved.regions, chain: solved.chain)
            if solved.report.status == .conflict {
                throw CadError(message: "Some constraints conflict")
            }

        case .extrude(let e):
            let (frame, faces) = try profileFaces(e.profile, s)
            var dir = frame.normal * (e.flip ? -1 : 1)
            var forward = e.distance, backward = 0.0
            switch e.extent {
            case .blind: break
            case .symmetric: forward = e.distance / 2; backward = e.distance / 2
            case .twoSides: backward = e.distance2
            case .throughAll: forward = s.extent; backward = 0
            }
            if forward < 0 && backward <= 0 { dir = -dir; forward = -forward }
            guard forward + backward > 1e-6 else { throw CadError(message: "The distance is zero") }
            let taper = e.taper * .pi / 180
            let tools = try faces.map { try Kernel.extrude($0, dir: dir, forward: forward, backward: backward, taper: taper) }
            try record(f, fuse(tools), op: e.op, state: &s)

        case .revolve(let r):
            let (frame, faces) = try profileFaces(r.profile, s)
            let (origin, axis0) = try resolveAxis(r.axis, s, frame: frame)
            let axis = r.flip ? -axis0 : axis0
            let angle = min(max(r.angle, 0.01), 360) * .pi / 180
            var tools: [BRep] = []
            for face in faces {
                var profile = face
                if r.symmetric && r.angle < 359.999 {
                    profile = try Kernel.transform(face, rotation(origin: origin, axis: axis, angle: -angle / 2))
                }
                tools.append(try Kernel.revolve(profile, origin: origin, axis: axis, angle: angle))
            }
            try record(f, fuse(tools), op: r.op, state: &s)

        case .sweep(let w):
            guard let pathID = w.path, let path = s.sketches[pathID] else {
                throw CadError(message: "Pick a path sketch")
            }
            guard let chain = path.chain, !chain.isEmpty else {
                throw CadError(message: "The path sketch needs one connected run of curves")
            }
            let wire = try Kernel.wire(path.frame, profile: chain)
            let (_, faces) = try profileFaces(w.profile, s)
            let tools = try faces.map { try Kernel.sweep($0, path: wire, frenet: w.frenet) }
            try record(f, fuse(tools), op: w.op, state: &s)

        case .loft(let l):
            guard l.profiles.count >= 2 else { throw CadError(message: "Pick at least two profiles") }
            var sections: [BRep] = []
            for p in l.profiles {
                let (_, faces) = try profileFaces(p, s)
                guard let first = faces.first else { throw CadError(message: "A profile is missing") }
                sections.append(first)
            }
            let tool = try Kernel.loft(sections, solid: true, ruled: l.ruled)
            try record(f, tool, op: l.op, state: &s)

        case .fillet(let fl):
            try modifyEdges(fl.edges, s: &s) { shape, edges in
                try Kernel.fillet(shape, edges: edges, r1: fl.radius, r2: fl.radius2 > 0 ? fl.radius2 : 0)
            }

        case .chamfer(let c):
            try modifyEdges(c.edges, s: &s) { shape, edges in
                try Kernel.chamfer(shape, edges: edges, d1: c.distance, d2: c.distance2 > 0 ? c.distance2 : 0)
            }

        case .rib(let r):
            guard let id = r.sketch, let sk = s.sketches[id] else { throw CadError(message: "Pick the rib's sketch") }
            guard let chain = sk.chain, !chain.isEmpty else {
                throw CadError(message: "The rib sketch needs one open run of curves")
            }
            let wire = try Kernel.wire(sk.frame, profile: chain)
            // The body the curve touches: the first one the rib joins.
            var made = false
            var lastError: Error?
            // Bodies the curve's box touches go first, so a rib drawn on the
            // second body doesn't get tried against the first one.
            let solids = s.bodies.indices.filter { !s.bodies[$0].shape.isSurface }
            let touching = Set(overlapping(wire, s.bodies))
            for b in solids.filter({ touching.contains($0) }) + solids.filter({ !touching.contains($0) }) {
                do {
                    s.bodies[b].shape = try Kernel.rib(s.bodies[b].shape, wire: wire, frame: sk.frame, thickness: r.thickness)
                    made = true
                    break
                } catch { lastError = error }
            }
            if !made { throw lastError ?? CadError(message: "There's no body for the rib to join") }

        case .thread(let t):
            guard let ref = t.face else { throw CadError(message: "Tap a round face (a shaft or a hole)") }
            guard let (body, face) = resolveFace(ref, s) else { throw CadError(message: "The threaded face is gone") }
            s.bodies[body].shape = try Kernel.thread(s.bodies[body].shape, face: face, t)

        case .draft(let d):
            var body = d.body
            var faces: [Int32] = []
            for ref in d.faces {
                guard let (b, face) = resolveFace(ref, s) else { throw CadError(message: "A drafted face is gone") }
                if faces.isEmpty { body = b }
                if b == body { faces.append(Int32(face)) }
            }
            guard !faces.isEmpty, s.bodies.indices.contains(body) else { throw CadError(message: "Pick the faces to draft") }
            let frame = try resolvePlane(d.plane, s)
            s.bodies[body].shape = try Kernel.draft(s.bodies[body].shape, faces: faces, pull: d.flip ? -frame.normal : frame.normal,
                                                     neutral: frame.origin, angle: d.angle * .pi / 180)

        case .shell(let sh):
            var body = sh.body
            var faces: [Int32] = []
            for ref in sh.faces {
                guard let (b, face) = resolveFace(ref, s) else { throw CadError(message: "A removed face is gone") }
                if faces.isEmpty { body = b }
                if b == body { faces.append(Int32(face)) }
            }
            guard s.bodies.indices.contains(body) else { throw CadError(message: "Pick a face or a body") }
            s.bodies[body].shape = try Kernel.shell(s.bodies[body].shape, faces: faces, thickness: sh.thickness)

        case .hole(let h):
            guard !h.points.isEmpty else { throw CadError(message: "Tap where the holes go") }
            var dir = simd_length(h.direction) > 0.5 ? simd_normalize(h.direction) : V3(0, 0, -1)
            var points = h.points
            if let ref = h.face, let (b, face) = resolveFace(ref, s), let info = Kernel.faceInfo(s.bodies[b].shape, face) {
                // Follow the face if an earlier edit moved it along its normal.
                dir = -simd_normalize(info.normal)
                points = points.map { p in p - info.normal * simd_dot(p - info.centroid, info.normal) }
            }
            var spec = Kernel.HoleSpec(diameter: h.diameter, depth: h.depth)
            switch h.kind {
            case .simple: break
            case .counterbore: spec.cbDiameter = h.cbDiameter; spec.cbDepth = h.cbDepth
            case .countersink: spec.csDiameter = h.csDiameter; spec.csAngle = h.csAngle * .pi / 180
            }
            if h.depth > 0 { spec.tipAngle = h.tipAngle * .pi / 180 }
            let tools = try points.map { try Kernel.holeTool(at: $0, dir: dir, spec, throughLength: s.extent) }
            try record(f, fuse(tools), op: .cut, state: &s)

        case .pattern(let p):
            let transforms = try patternTransforms(p, s)
            try repeatGeometry(f, features: p.features, bodies: p.bodies, s: &s) { shape in
                try transforms.map { try Kernel.transform(shape, $0) }
            }

        case .mirror(let m):
            let frame = try resolvePlane(m.plane, s)
            try repeatGeometry(f, features: m.features, bodies: m.bodies, s: &s) { shape in
                [try Kernel.mirror(shape, point: frame.origin, normal: frame.normal)]
            }

        case .pushPull(let p):
            guard let ref = p.face, let (b, face) = resolveFace(ref, s) else { throw CadError(message: "Pick a flat face") }
            s.bodies[b].shape = try Kernel.offsetFace(s.bodies[b].shape, face: Int32(face), distance: p.distance)

        case .primitive(let p):
            let shape: BRep
            switch p.kind {
            case .box: shape = try Kernel.box(origin: p.position, size: p.size)
            case .cylinder: shape = try Kernel.cylinder(origin: p.position, axis: V3(0, 0, 1), radius: p.radius, height: p.height)
            case .sphere: shape = try Kernel.sphere(center: p.position, radius: p.radius)
            case .cone: shape = try Kernel.cone(origin: p.position, axis: V3(0, 0, 1), r1: p.radius, r2: p.radius2, height: p.height)
            case .torus: shape = try Kernel.torus(origin: p.position, axis: V3(0, 0, 1), major: p.radius, minor: p.radius2)
            case .coil:
                shape = try Kernel.coil(origin: p.position, axis: V3(0, 0, 1), radius: p.radius, pitch: p.coilPitch,
                                        height: p.height, wireRadius: p.radius2, leftHand: p.coilLeftHand)
            }
            try record(f, shape, op: p.op, state: &s)

        case .combine(let c):
            guard s.bodies.indices.contains(c.target) else { throw CadError(message: "Pick the target body") }
            let tools = c.tools.filter { $0 != c.target && s.bodies.indices.contains($0) }
            guard !tools.isEmpty else { throw CadError(message: "Pick the tool bodies") }
            let op: Kernel.Boolean = c.op == .cut ? .cut : c.op == .intersect ? .common : .fuse
            var target = s.bodies[c.target].shape
            for t in tools { target = try Kernel.boolean(target, s.bodies[t].shape, op) }
            s.bodies[c.target].shape = target
            if !c.keepTools {
                for t in tools.sorted(by: >) { s.bodies.remove(at: t) }
            }

        case .split(let sp):
            guard s.bodies.indices.contains(sp.body) else { throw CadError(message: "Pick a body to split") }
            let frame = try resolvePlane(sp.plane, s)
            let shape = s.bodies[sp.body].shape
            let a = try Kernel.sectionCut(shape, point: frame.origin, normal: frame.normal)
            let b = try Kernel.sectionCut(shape, point: frame.origin, normal: -frame.normal)
            guard a.solidCount > 0, b.solidCount > 0 else { throw CadError(message: "The plane doesn't cross the body") }
            s.bodies[sp.body].shape = a
            s.bodies.insert(BuiltBody(name: s.bodies[sp.body].name + " (2)", shape: b, origin: f.id), at: sp.body + 1)

        case .move(let m):
            let targets = m.bodies.filter { s.bodies.indices.contains($0) }
            guard !targets.isEmpty else { throw CadError(message: "Pick the bodies to move") }
            let (origin, axis) = try resolveAxis(m.axis, s, frame: .xy)
            for i in targets {
                var shape = s.bodies[i].shape
                if abs(m.scale - 1) > 1e-9 {
                    guard m.scale > 0 else { throw CadError(message: "The scale has to be above zero") }
                    let c = Kernel.properties(shape)?.center ?? .zero
                    shape = try Kernel.scale(shape, center: c, factor: m.scale)
                }
                if abs(m.angle) > 1e-9 {
                    shape = try Kernel.transform(shape, rotation(origin: origin, axis: axis, angle: m.angle * .pi / 180))
                }
                if simd_length(m.translation) > 1e-9 {
                    shape = try Kernel.transform(shape, translation(m.translation))
                }
                if m.copy {
                    s.bodies.append(BuiltBody(name: s.bodies[i].name + " copy", shape: shape, origin: f.id))
                } else {
                    s.bodies[i].shape = shape
                }
            }

        case .plane(let p):
            s.planes[f.id] = try datumFrame(p, s)

        case .joint(let j):
            try applyJoint(j, &s)

        case .sheetMetal(let m):
            try record(f, try sheetMetalBody(m, s), op: .newBody, state: &s)

        case .surface(let x):
            try record(f, try surfaceBody(x, s), op: .newBody, state: &s)

        case .patch(let p):
            try record(f, try patchBody(p, s), op: .newBody, state: &s)

        case .sew(let w):
            try applySew(w, &s)

        case .thicken(let t):
            try applyThicken(t, &s)

        case .importSTEP(let imp):
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("import-\(f.id.uuidString).step")
            try imp.data.write(to: url)
            defer { try? FileManager.default.removeItem(at: url) }
            let shape = try Kernel.readSTEP(url)
            s.bodies.append(BuiltBody(name: imp.name, shape: shape, origin: f.id))
        }
    }

    // MARK: - Helpers

    private func fuse(_ tools: [BRep]) throws -> BRep {
        guard var out = tools.first else { throw CadError(message: "Nothing to build") }
        for t in tools.dropFirst() { out = try Kernel.boolean(out, t, .fuse) }
        return out
    }

    /// Adds a feature's tool to the bodies and keeps it for patterns.
    private func record(_ f: CadFeature, _ tool: BRep, op: BodyOp, state s: inout BuildState) throws {
        s.tools[f.id] = [ToolRecord(shape: tool, op: op)]
        try combine(tool, op: op, feature: f, state: &s)
    }

    private func combine(_ tool: BRep, op: BodyOp, feature: CadFeature, state s: inout BuildState) throws {
        switch op {
        case .newBody:
            s.bodies.append(BuiltBody(name: "Body \(s.bodies.count + 1)", shape: tool, origin: feature.id))
        case .join:
            let hits = overlapping(tool, s.bodies)
            guard let first = hits.first else {
                s.bodies.append(BuiltBody(name: "Body \(s.bodies.count + 1)", shape: tool, origin: feature.id))
                return
            }
            var merged = try Kernel.boolean(s.bodies[first].shape, tool, .fuse)
            for i in hits.dropFirst() { merged = try Kernel.boolean(merged, s.bodies[i].shape, .fuse) }
            s.bodies[first].shape = merged
            for i in hits.dropFirst().sorted(by: >) { s.bodies.remove(at: i) }
        case .cut, .intersect:
            let hits = overlapping(tool, s.bodies)
            guard !hits.isEmpty else {
                throw CadError(message: op == .cut ? "The cut doesn't reach any body" : "The shape doesn't overlap any body")
            }
            for i in hits {
                s.bodies[i].shape = try Kernel.boolean(s.bodies[i].shape, tool, op == .cut ? .cut : .common)
            }
            if op == .cut { s.bodies.removeAll { $0.shape.kind == .empty } }
        }
    }

    private func overlapping(_ tool: BRep, _ bodies: [BuiltBody]) -> [Int] {
        // Boxes only: the volume integration `properties` also does is
        // wasted here, and this runs for every body on every boolean.
        guard let t = Kernel.bounds(tool) else { return Array(bodies.indices) }
        let pad = 1e-3
        return bodies.indices.filter { i in
            guard let b = Kernel.bounds(bodies[i].shape) else { return false }
            return t.min.x <= b.max.x + pad && t.max.x >= b.min.x - pad && t.min.y <= b.max.y + pad
                && t.max.y >= b.min.y - pad && t.min.z <= b.max.z + pad && t.max.z >= b.min.z - pad
        }
    }

    /// Faces for the picked regions of a sketch.
    private func profileFaces(_ ref: ProfileRef, _ s: BuildState) throws -> (CadFrame, [BRep]) {
        guard let sketch = s.sketches[ref.sketch] else { throw CadError(message: "The profile's sketch is missing") }
        guard !ref.points.isEmpty else { throw CadError(message: "Pick a profile") }
        var faces: [BRep] = []
        var used = Set<Int>()
        for p in ref.points {
            guard let i = sketch.regions.firstIndex(where: { $0.contains(p) }) else {
                throw CadError(message: "A picked profile isn't closed any more")
            }
            guard used.insert(i).inserted else { continue }
            let r = sketch.regions[i]
            faces.append(try Kernel.face(sketch.frame, region: r))
        }
        return (sketch.frame, faces)
    }

    func resolvePlane(_ ref: PlaneRef, _ s: BuildState) throws -> CadFrame {
        var frame: CadFrame
        switch ref.base {
        case .xy: frame = .xy
        case .xz: frame = .xz
        case .yz: frame = .yz
        case .datum(let id):
            guard let f = s.planes[id] else { throw CadError(message: "The construction plane is gone or comes later") }
            frame = f
        case .face(let fr):
            guard let (b, face) = resolveFace(fr, s), let info = Kernel.faceInfo(s.bodies[b].shape, face), info.planar else {
                throw CadError(message: "The sketch's face is gone or isn't flat")
            }
            let n = simd_normalize(info.normal)
            var x = info.frame.x
            if abs(simd_dot(x, n)) > 1e-6 || simd_length(x) < 0.5 {
                x = abs(n.z) < 0.9 ? simd_normalize(simd_cross(V3(0, 0, 1), n)) : V3(1, 0, 0)
            }
            frame = CadFrame(origin: info.centroid, x: simd_normalize(x), normal: n)
        }
        if ref.flip { frame = CadFrame(origin: frame.origin, x: -frame.x, normal: -frame.normal) }
        return frame.offset(ref.offset)
    }

    private func datumFrame(_ p: PlaneFeature, _ s: BuildState) throws -> CadFrame {
        switch p.kind {
        case .offset:
            return try resolvePlane(p.base, s)
        case .angle:
            let base = try resolvePlane(PlaneRef(base: p.base.base, offset: 0, flip: p.base.flip), s)
            let (origin, axis) = try resolveAxis(p.axis, s, frame: base)
            let q = simd_quatd(angle: p.angle * .pi / 180, axis: simd_normalize(axis))
            // Through the axis: put the origin on it so the plane turns about it.
            let o = origin + axis * simd_dot(base.origin - origin, axis)
            var x = q.act(base.x)
            let n = q.act(base.normal)
            x -= n * simd_dot(x, n)
            guard simd_length(x) > 1e-9 else { throw CadError(message: "The axis lies across the plane") }
            return CadFrame(origin: o, x: simd_normalize(x), normal: simd_normalize(n)).offset(p.base.offset)
        case .midplane:
            guard p.faces.count == 2 else { throw CadError(message: "Pick two flat faces") }
            var infos: [FaceInfo] = []
            for ref in p.faces {
                guard let (b, face) = resolveFace(ref, s), let info = Kernel.faceInfo(s.bodies[b].shape, face), info.planar else {
                    throw CadError(message: "A picked face is gone or isn't flat")
                }
                infos.append(info)
            }
            let n1 = simd_normalize(infos[0].normal), n2 = simd_normalize(infos[1].normal)
            var n = simd_dot(n1, n2) < 0 ? n1 - n2 : n1 + n2
            if simd_length(n) < 1e-9 { n = n1 }
            n = simd_normalize(n)
            let o = (infos[0].centroid + infos[1].centroid) / 2
            var x = infos[0].frame.x - n * simd_dot(infos[0].frame.x, n)
            if simd_length(x) < 1e-6 { x = abs(n.z) < 0.9 ? simd_cross(V3(0, 0, 1), n) : V3(1, 0, 0) }
            return CadFrame(origin: o, x: simd_normalize(x), normal: n).offset(p.base.offset)
        }
    }

    func resolveAxis(_ ref: AxisRef, _ s: BuildState, frame: CadFrame) throws -> (V3, V3) {
        switch ref {
        case .x: return (.zero, V3(1, 0, 0))
        case .y: return (.zero, V3(0, 1, 0))
        case .z: return (.zero, V3(0, 0, 1))
        case .sketchX(let id):
            let f = s.sketches[id]?.frame ?? frame
            return (f.origin, f.x)
        case .sketchY(let id):
            let f = s.sketches[id]?.frame ?? frame
            return (f.origin, f.y)
        case .sketchLine(let id, let entity):
            guard let sk = s.sketches[id], sk.data.entities.indices.contains(entity),
                  sk.data.entities[entity].kind == .line,
                  let a = sk.data.entities[entity].a, let b = sk.data.entities[entity].b,
                  sk.data.points.indices.contains(a), sk.data.points.indices.contains(b) else {
                throw CadError(message: "The axis line is gone")
            }
            let pa = sk.frame.point(sk.data.points[a].v), pb = sk.frame.point(sk.data.points[b].v)
            guard simd_length(pb - pa) > 1e-9 else { throw CadError(message: "The axis line has no length") }
            return (pa, simd_normalize(pb - pa))
        case .edge(let er):
            guard let (b, e) = resolveEdge(er, s), let info = Kernel.edgeInfo(s.bodies[b].shape, e) else {
                throw CadError(message: "The axis edge is gone")
            }
            if info.kind == 1 { return (info.center, simd_normalize(info.axis)) }
            return (info.start, simd_normalize(info.tangent))
        }
    }

    func resolveFace(_ ref: FaceRef, _ s: BuildState) -> (Int, Int)? {
        var best: (Double, Int, Int)?
        let order = [ref.body] + s.bodies.indices.filter { $0 != ref.body }
        let size = max(sqrt(max(ref.area, 1e-9)), 1)
        for b in order where s.bodies.indices.contains(b) {
            let shape = s.bodies[b].shape
            for f in 1...max(shape.faceCount, 1) where shape.faceCount > 0 {
                guard let i = Kernel.faceInfo(shape, f) else { continue }
                let align = simd_dot(simd_normalize(i.normal), simd_normalize(ref.normal))
                guard align > 0.95 else { continue }
                let ratio = max(i.area, 1e-9) / max(ref.area, 1e-9)
                let score = simd_length(i.centroid - ref.centroid) / size + abs(log(ratio)) * 2 + (1 - align) * 20
                    + (b == ref.body ? 0 : 0.5)
                if best == nil || score < best!.0 { best = (score, b, f) }
            }
        }
        guard let best, best.0 < 12 else { return nil }
        return (best.1, best.2)
    }

    func resolveEdge(_ ref: EdgeRef, _ s: BuildState) -> (Int, Int)? {
        var best: (Double, Int, Int)?
        let order = [ref.body] + s.bodies.indices.filter { $0 != ref.body }
        let size = max(ref.length, 1)
        for b in order where s.bodies.indices.contains(b) {
            let shape = s.bodies[b].shape
            let n = shape.edgeCount
            guard n > 0 else { continue }
            for e in 1...n {
                guard let i = Kernel.edgeInfo(shape, e), !i.seam else { continue }
                let align = abs(simd_dot(simd_normalize(i.tangent), simd_normalize(ref.tangent)))
                guard align > 0.9 || (ref.length > 0 && i.closed) else { continue }
                let ratio = max(i.length, 1e-9) / max(ref.length, 1e-9)
                let score = simd_length(i.mid - ref.mid) / size + abs(log(ratio)) * 2 + (1 - align) * 10
                    + (b == ref.body ? 0 : 0.5)
                if best == nil || score < best!.0 { best = (score, b, e) }
            }
        }
        guard let best, best.0 < 6 else { return nil }
        return (best.1, best.2)
    }

    private func modifyEdges(_ refs: [EdgeRef], s: inout BuildState, _ op: (BRep, [Int32]) throws -> BRep) throws {
        guard !refs.isEmpty else { throw CadError(message: "Pick edges") }
        var byBody: [Int: [Int32]] = [:]
        var missing = 0
        for r in refs {
            guard let (b, e) = resolveEdge(r, s) else { missing += 1; continue }
            if !(byBody[b]?.contains(Int32(e)) ?? false) { byBody[b, default: []].append(Int32(e)) }
        }
        guard !byBody.isEmpty else { throw CadError(message: "The picked edges are gone") }
        for (b, edges) in byBody {
            s.bodies[b].shape = try op(s.bodies[b].shape, edges)
        }
        if missing > 0 {
            throw CadError(message: missing == 1 ? "One picked edge is gone" : "\(missing) picked edges are gone")
        }
    }

    private func patternTransforms(_ p: PatternFeature, _ s: BuildState) throws -> [[Double]] {
        var out: [[Double]] = []
        switch p.kind {
        case .linear:
            let (_, d1) = try resolveAxis(p.direction, s, frame: .xy)
            let d2 = try p.direction2.map { try resolveAxis($0, s, frame: .xy).1 }
            let n1 = max(1, min(p.count, 500)), n2 = d2 == nil ? 1 : max(1, min(p.count2, 500))
            guard n1 * n2 <= 1000 else { throw CadError(message: "That's more than 1000 copies") }
            for j in 0..<n2 {
                for i in 0..<n1 where i != 0 || j != 0 {
                    var t = simd_normalize(d1) * p.spacing * Double(i)
                    if let d2 { t += simd_normalize(d2) * p.spacing2 * Double(j) }
                    out.append(translation(t))
                }
            }
        case .circular:
            let (o, axis) = try resolveAxis(p.axis, s, frame: .xy)
            let n = max(2, min(p.circularCount, 1000))
            let full = p.angle >= 359.999
            let step = (min(p.angle, 360) * .pi / 180) / Double(full ? n : n - 1)
            for k in 1..<n { out.append(rotation(origin: o, axis: axis, angle: step * Double(k))) }
        }
        guard !out.isEmpty else { throw CadError(message: "The pattern needs two or more copies") }
        return out
    }

    private func repeatGeometry(_ f: CadFeature, features: [UUID], bodies: [Int], s: inout BuildState,
                                copies: (BRep) throws -> [BRep]) throws {
        if !features.isEmpty {
            var made: [ToolRecord] = []
            for id in features {
                guard let tools = s.tools[id] else { throw CadError(message: "A repeated feature isn't above this one") }
                for t in tools {
                    for c in try copies(t.shape) {
                        try combine(c, op: t.op == .newBody ? .newBody : t.op, feature: f, state: &s)
                        made.append(ToolRecord(shape: c, op: t.op))
                    }
                }
            }
            s.tools[f.id] = made
        } else {
            let targets = bodies.filter { s.bodies.indices.contains($0) }
            guard !targets.isEmpty else { throw CadError(message: "Pick features or bodies to repeat") }
            for i in targets {
                let base = s.bodies[i]
                for (n, c) in try copies(base.shape).enumerated() {
                    s.bodies.append(BuiltBody(name: "\(base.name) (\(n + 2))", shape: c, origin: f.id))
                }
            }
        }
    }
}

/// Row-major 3×4 for a move.
func translation(_ t: V3) -> [Double] {
    [1, 0, 0, t.x, 0, 1, 0, t.y, 0, 0, 1, t.z]
}

/// Row-major 3×4 for a turn of `angle` radians about a line.
func rotation(origin o: V3, axis: V3, angle: Double) -> [Double] {
    let a = simd_normalize(axis)
    let r = simd_double3x3(simd_quatd(angle: angle, axis: a))
    // p' = R (p - o) + o
    let t = o - r * o
    // simd matrices are column-major: r[c][row].
    return [r[0][0], r[1][0], r[2][0], t.x,
            r[0][1], r[1][1], r[2][1], t.y,
            r[0][2], r[1][2], r[2][2], t.z]
}
