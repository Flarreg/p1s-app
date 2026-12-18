import Foundation
import simd

// Surface modelling: open or closed sketch curves extruded, revolved or
// lofted into surfaces; boundary patches; sewing surfaces into one shell or
// a solid; and thickening a surface into a solid.

enum SurfaceKind: String, Codable, CaseIterable, Identifiable {
    case extrude, revolve, loft
    var id: String { rawValue }
    var title: String {
        switch self {
        case .extrude: "Extrude"
        case .revolve: "Revolve"
        case .loft: "Loft"
        }
    }
}

/// A surface from sketch curves. The curves need not close.
struct SurfaceFeature: Codable, Equatable {
    var kind: SurfaceKind = .extrude
    /// Sketches whose curves are used, in loft order.
    var sketches: [UUID] = []
    var distance: Double = 10
    var symmetric = false
    var flip = false
    var axis: AxisRef = .z
    var angle: Double = 360
    var ruled = false
}

/// A surface filling a closed loop of edges.
struct PatchFeature: Codable, Equatable {
    var edges: [EdgeRef] = []
}

/// Surfaces sewn along shared edges into one body.
struct SewFeature: Codable, Equatable {
    var bodies: [Int] = []
    var tolerance: Double = 0.01
    /// Turn a closed result into a solid.
    var solid = true
}

/// Surfaces given a thickness, becoming solids.
struct ThickenFeature: Codable, Equatable {
    var bodies: [Int] = []
    /// Negative thickens to the other side.
    var thickness: Double = 2
}

extension CadBuilder {
    /// The curves of a sketch as wires: its one connected run if it has one,
    /// otherwise the outline of each closed region.
    func sketchWires(_ id: UUID, _ s: BuildState) throws -> (CadFrame, [BRep]) {
        guard let sketch = s.sketches[id] else { throw CadError(message: "A picked sketch is missing or comes later") }
        if let chain = sketch.chain, !chain.isEmpty {
            return (sketch.frame, [try Kernel.wire(sketch.frame, segments: chain.map(\.c))])
        }
        let wires = try sketch.regions.map { try Kernel.wire(sketch.frame, segments: $0.outer.segments.map(\.c)) }
        guard !wires.isEmpty else { throw CadError(message: "The sketch needs one connected run of curves") }
        return (sketch.frame, wires)
    }

    func surfaceBody(_ sf: SurfaceFeature, _ s: BuildState) throws -> BRep {
        guard let first = sf.sketches.first else { throw CadError(message: "Tap a sketch curve") }
        switch sf.kind {
        case .extrude:
            let (frame, wires) = try sketchWires(first, s)
            guard abs(sf.distance) > 1e-6 else { throw CadError(message: "The distance is zero") }
            var dir = frame.normal * (sf.flip ? -1 : 1)
            var d = sf.distance
            if d < 0 { dir = -dir; d = -d }
            let tools = try wires.map { try Kernel.extrude($0, dir: dir, forward: sf.symmetric ? d / 2 : d, backward: sf.symmetric ? d / 2 : 0, taper: 0) }
            return tools.count == 1 ? tools[0] : try Kernel.compound(tools)
        case .revolve:
            let (frame, wires) = try sketchWires(first, s)
            let (origin, axis0) = try resolveAxis(sf.axis, s, frame: frame)
            let axis = sf.flip ? -axis0 : axis0
            let angle = min(max(sf.angle, 0.01), 360) * .pi / 180
            var tools: [BRep] = []
            for w in wires {
                var profile = w
                if sf.symmetric && sf.angle < 359.999 {
                    profile = try Kernel.transform(w, rotation(origin: origin, axis: axis, angle: -angle / 2))
                }
                tools.append(try Kernel.revolve(profile, origin: origin, axis: axis, angle: angle))
            }
            return tools.count == 1 ? tools[0] : try Kernel.compound(tools)
        case .loft:
            guard sf.sketches.count >= 2 else { throw CadError(message: "Tap curves in at least two sketches") }
            let sections = try sf.sketches.map { id -> BRep in
                guard let w = try sketchWires(id, s).1.first else { throw CadError(message: "A sketch has no curves") }
                return w
            }
            return try Kernel.loft(sections, solid: false, ruled: sf.ruled)
        }
    }

    func patchBody(_ p: PatchFeature, _ s: BuildState) throws -> BRep {
        guard p.edges.count >= 2 else { throw CadError(message: "Pick the edges around the opening") }
        var picks: [(shape: BRep, edge: Int)] = []
        for ref in p.edges {
            guard case let (b, e)? = resolveEdge(ref, s) else { throw CadError(message: "A boundary edge is gone") }
            picks.append((s.bodies[b].shape, e))
        }
        return try Kernel.fill(picks)
    }

    func applySew(_ w: SewFeature, _ s: inout BuildState) throws {
        let bodies = Array(Set(w.bodies)).sorted().filter { s.bodies.indices.contains($0) }
        guard bodies.count >= 1 else { throw CadError(message: "Pick the surfaces to sew") }
        let sewn = try Kernel.sew(bodies.map { s.bodies[$0].shape }, tolerance: max(w.tolerance, 1e-6), solid: w.solid)
        if w.solid, sewn.solidCount == 0 {
            throw CadError(message: "The surfaces leave a gap, so they don't close into a solid. Raise the tolerance or patch the opening.")
        }
        let keep = bodies[0]
        s.bodies[keep].shape = sewn
        for i in bodies.dropFirst().sorted(by: >) { s.bodies.remove(at: i) }
    }

    func applyThicken(_ t: ThickenFeature, _ s: inout BuildState) throws {
        let bodies = Array(Set(t.bodies)).sorted().filter { s.bodies.indices.contains($0) }
        guard !bodies.isEmpty else { throw CadError(message: "Pick the surfaces to thicken") }
        guard abs(t.thickness) > 1e-6 else { throw CadError(message: "The thickness is zero") }
        for b in bodies {
            guard s.bodies[b].shape.isSurface else { throw CadError(message: "\(s.bodies[b].name) is already a solid") }
            s.bodies[b].shape = try Kernel.thicken(s.bodies[b].shape, thickness: t.thickness)
        }
    }
}
