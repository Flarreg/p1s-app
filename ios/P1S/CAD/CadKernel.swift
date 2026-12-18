import Foundation
import simd

// Swift over the C layer in cad/kernel, which wraps OpenCascade. Every call
// runs on one serial queue: OpenCascade keeps the triangulation inside the
// shape, so two threads meshing the same shape would race.

typealias V3 = SIMD3<Double>

struct CadError: LocalizedError, Equatable {
    let message: String
    var errorDescription: String? { message }
}

/// One OpenCascade shape. Immutable; the C side frees it with the last reference.
final class BRep: @unchecked Sendable {
    let raw: OpaquePointer
    private init(_ raw: OpaquePointer) { self.raw = raw }
    deinit { cad_free(raw) }

    /// Wraps a result, or throws the kernel's message for a failure.
    static func take(_ ptr: OpaquePointer?, _ what: String) throws -> BRep {
        guard let ptr else {
            let reason = cad_last_error().map { String(cString: $0) } ?? ""
            throw CadError(message: reason.isEmpty ? "\(what) didn't work" : reason)
        }
        return BRep(ptr)
    }

    enum Kind: Int32 { case empty = 0, solid, sheet, wire, other }
    var kind: Kind { Kind(rawValue: cad_kind(raw)) ?? .other }
    var solidCount: Int { Int(cad_solid_count(raw)) }
    var faceCount: Int { Int(cad_face_count(raw)) }
    var edgeCount: Int { Int(cad_edge_count(raw)) }
    var vertexCount: Int { Int(cad_vertex_count(raw)) }
    /// Faces or shells with no solid: a surface body.
    var isSurface: Bool { cad_is_surface(raw) != 0 }
}

@inline(__always) func v3(_ t: (Double, Double, Double)) -> V3 { V3(t.0, t.1, t.2) }
@inline(__always) func tuple(_ v: V3) -> (Double, Double, Double) { (v.x, v.y, v.z) }
@inline(__always) func arr(_ v: V3) -> [Double] { [v.x, v.y, v.z] }

/// A sketch plane in model space: origin, X direction and normal.
struct CadFrame: Equatable, Codable {
    var origin: V3
    var x: V3
    var normal: V3
    var y: V3 { simd_cross(normal, x) }

    static let xy = CadFrame(origin: .zero, x: V3(1, 0, 0), normal: V3(0, 0, 1))
    static let xz = CadFrame(origin: .zero, x: V3(1, 0, 0), normal: V3(0, -1, 0))
    static let yz = CadFrame(origin: .zero, x: V3(0, 1, 0), normal: V3(1, 0, 0))

    var c: CadPlane { CadPlane(origin: tuple(origin), xdir: tuple(x), normal: tuple(normal)) }

    func point(_ p: SIMD2<Double>) -> V3 { origin + x * p.x + y * p.y }
    func local(_ p: V3) -> SIMD2<Double> {
        let d = p - origin
        return SIMD2(simd_dot(d, x), simd_dot(d, y))
    }
    func offset(_ d: Double) -> CadFrame { CadFrame(origin: origin + normal * d, x: x, normal: normal) }
    var flipped: CadFrame { CadFrame(origin: origin, x: x, normal: -normal) }
    /// Whether the numbers make a usable frame.
    var isValid: Bool {
        simd_length(normal) > 0.5 && simd_length(x) > 0.5 && abs(simd_dot(simd_normalize(normal), simd_normalize(x))) < 1e-3
            && origin.x.isFinite && origin.y.isFinite && origin.z.isFinite
    }
}

struct FaceInfo: Equatable {
    var centroid: V3
    var normal: V3
    var area: Double
    var planar: Bool
    var cylindrical: Bool
    var axisOrigin: V3
    var axisDir: V3
    var radius: Double
    var frame: CadFrame
}

struct EdgeInfo: Equatable {
    var start: V3, end: V3, mid: V3, tangent: V3
    var length: Double
    /// 0 line, 1 circle or arc, 2 other.
    var kind: Int
    var center: V3, axis: V3, radius: Double
    var closed: Bool
    var seam: Bool
}

struct MassProperties: Equatable {
    var volume: Double
    var area: Double
    var center: V3
    var min: V3
    var max: V3
    var size: V3 { max - min }
}

/// Triangles and edge polylines for drawing, with the topology ids that
/// map a tap back to a face or an edge.
struct KernelMesh {
    var positions: [Float] = []
    var normals: [Float] = []
    var indices: [UInt32] = []
    /// 1-based face id for each triangle.
    var triangleFace: [Int32] = []
    /// Edge polylines, x y z per point; edge `i` (0-based) is points
    /// `edgeStarts[i] ..< edgeStarts[i+1]`.
    var edgePoints: [Float] = []
    var edgeStarts: [Int32] = [0]
    var triangleCount: Int { indices.count / 3 }
    var edgeCount: Int { max(edgeStarts.count - 1, 0) }
}

enum Kernel {
    static let queue = DispatchQueue(label: "app.p1s.cad.kernel", qos: .userInitiated)

    /// Runs kernel work off the main thread, one job at a time.
    static func run<T>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { cont in
            queue.async {
                cont.resume(with: Result { try work() })
            }
        }
    }

    // MARK: Profiles

    static func face(_ frame: CadFrame, loops: [[CadSegment]], pool: [Double] = []) throws -> BRep {
        var plane = frame.c
        let segs = loops.flatMap { $0 }
        let sizes = loops.map { Int32($0.count) }
        guard !segs.isEmpty else { throw CadError(message: "The profile is empty") }
        return try BRep.take(cad_face2(&plane, segs, sizes, Int32(sizes.count), pool, Int32(pool.count / 2)), "Profile")
    }

    /// A face from a sketch region, splines included.
    static func face(_ frame: CadFrame, region: SketchRegion) throws -> BRep {
        let p = KernelProfile(region: region)
        return try face(frame, loops: p.loops, pool: p.pool)
    }

    static func wire(_ frame: CadFrame, segments: [CadSegment], pool: [Double] = []) throws -> BRep {
        var plane = frame.c
        guard !segments.isEmpty else { throw CadError(message: "The path is empty") }
        return try BRep.take(cad_wire2(&plane, segments, Int32(segments.count), pool, Int32(pool.count / 2)), "Path")
    }

    /// A wire through profile segments, splines included.
    static func wire(_ frame: CadFrame, profile: [ProfileSegment]) throws -> BRep {
        let p = KernelProfile([profile])
        return try wire(frame, segments: p.loops.first ?? [], pool: p.pool)
    }

    static func polyline(_ points: [V3], closed: Bool) throws -> BRep {
        let flat = points.flatMap(arr)
        return try BRep.take(cad_polyline_wire(flat, Int32(points.count), closed ? 1 : 0), "Path")
    }

    // MARK: Solids

    static func extrude(_ profile: BRep, dir: V3, forward: Double, backward: Double, taper: Double) throws -> BRep {
        try BRep.take(cad_extrude(profile.raw, arr(dir), forward, backward, taper), "Extrude")
    }

    static func revolve(_ profile: BRep, origin: V3, axis: V3, angle: Double) throws -> BRep {
        try BRep.take(cad_revolve(profile.raw, arr(origin), arr(axis), angle), "Revolve")
    }

    static func sweep(_ profile: BRep, path: BRep, frenet: Bool) throws -> BRep {
        try BRep.take(cad_sweep(profile.raw, path.raw, frenet ? 1 : 0), "Sweep")
    }

    static func loft(_ profiles: [BRep], solid: Bool, ruled: Bool) throws -> BRep {
        let raws: [OpaquePointer?] = profiles.map { $0.raw }
        return try withExtendedLifetime(profiles) {
            try BRep.take(cad_loft(raws, Int32(raws.count), solid ? 1 : 0, ruled ? 1 : 0), "Loft")
        }
    }

    static func box(origin: V3, size: V3) throws -> BRep {
        try BRep.take(cad_box(arr(origin), size.x, size.y, size.z), "Box")
    }

    static func cylinder(origin: V3, axis: V3, radius: Double, height: Double) throws -> BRep {
        try BRep.take(cad_cylinder(arr(origin), arr(axis), radius, height), "Cylinder")
    }

    static func sphere(center: V3, radius: Double) throws -> BRep {
        try BRep.take(cad_sphere(arr(center), radius), "Sphere")
    }

    static func cone(origin: V3, axis: V3, r1: Double, r2: Double, height: Double) throws -> BRep {
        try BRep.take(cad_cone(arr(origin), arr(axis), r1, r2, height), "Cone")
    }

    static func torus(origin: V3, axis: V3, major: Double, minor: Double) throws -> BRep {
        try BRep.take(cad_torus(arr(origin), arr(axis), major, minor), "Torus")
    }

    static func coil(origin: V3, axis: V3, radius: Double, pitch: Double, height: Double, wireRadius: Double, leftHand: Bool) throws -> BRep {
        try BRep.take(cad_coil(arr(origin), arr(axis), radius, pitch, height, wireRadius, leftHand ? 1 : 0), "Coil")
    }

    // MARK: Modifiers

    enum Boolean: Int32 { case fuse = 0, cut = 1, common = 2 }

    static func boolean(_ a: BRep, _ b: BRep, _ op: Boolean) throws -> BRep {
        try BRep.take(cad_boolean(a.raw, b.raw, op.rawValue), "Combine")
    }

    static func compound(_ shapes: [BRep]) throws -> BRep {
        let raws: [OpaquePointer?] = shapes.map { $0.raw }
        return try withExtendedLifetime(shapes) {
            try BRep.take(cad_compound(raws, Int32(raws.count)), "Group")
        }
    }

    static func fillet(_ s: BRep, edges: [Int32], r1: Double, r2: Double) throws -> BRep {
        try BRep.take(cad_fillet(s.raw, edges, Int32(edges.count), r1, r2), "Fillet")
    }

    static func chamfer(_ s: BRep, edges: [Int32], d1: Double, d2: Double) throws -> BRep {
        try BRep.take(cad_chamfer(s.raw, edges, Int32(edges.count), d1, d2), "Chamfer")
    }

    static func rib(_ body: BRep, wire: BRep, frame: CadFrame, thickness: Double) throws -> BRep {
        var plane = frame.c
        return try BRep.take(cad_rib(body.raw, wire.raw, &plane, thickness), "Rib")
    }

    static func thread(_ s: BRep, face: Int, _ t: ThreadFeature) throws -> BRep {
        try BRep.take(cad_thread(s.raw, Int32(face), t.pitch, t.depth, t.length, t.offset, t.leftHand ? 1 : 0, t.fromEnd ? 1 : 0), "Thread")
    }

    static func draft(_ s: BRep, faces: [Int32], pull: V3, neutral: V3, angle: Double) throws -> BRep {
        let d = [pull.x, pull.y, pull.z], o = [neutral.x, neutral.y, neutral.z]
        return try BRep.take(cad_draft(s.raw, faces, Int32(faces.count), d, o, angle), "Draft")
    }

    static func shell(_ s: BRep, faces: [Int32], thickness: Double) throws -> BRep {
        try BRep.take(cad_shell(s.raw, faces, Int32(faces.count), thickness), "Shell")
    }

    static func offsetFace(_ s: BRep, face: Int32, distance: Double) throws -> BRep {
        try BRep.take(cad_offset_face(s.raw, face, distance), "Push/pull")
    }

    struct HoleSpec {
        var diameter: Double
        /// 0 or less goes all the way through.
        var depth: Double
        var cbDiameter = 0.0, cbDepth = 0.0
        var csDiameter = 0.0, csAngle = 0.0
        var tipAngle = 0.0
    }

    static func holeTool(at p: V3, dir: V3, _ h: HoleSpec, throughLength: Double) throws -> BRep {
        try BRep.take(cad_hole_tool(arr(p), arr(dir), h.diameter, h.depth, throughLength, h.cbDiameter, h.cbDepth,
                                    h.csDiameter, h.csAngle, h.tipAngle), "Hole")
    }

    /// Row-major 3×4: rotation and scale, then translation in the last column.
    static func transform(_ s: BRep, _ m: [Double]) throws -> BRep {
        precondition(m.count == 12)
        return try BRep.take(cad_transform(s.raw, m), "Move")
    }

    static func mirror(_ s: BRep, point: V3, normal: V3) throws -> BRep {
        try BRep.take(cad_mirror(s.raw, arr(point), arr(normal)), "Mirror")
    }

    static func scale(_ s: BRep, center: V3, factor: Double) throws -> BRep {
        try BRep.take(cad_scale(s.raw, arr(center), factor), "Scale")
    }

    static func sectionCut(_ s: BRep, point: V3, normal: V3) throws -> BRep {
        try BRep.take(cad_section_cut(s.raw, arr(point), arr(normal)), "Section")
    }

    static func sectionCurves(_ s: BRep, point: V3, normal: V3) throws -> BRep {
        try BRep.take(cad_section_curves(s.raw, arr(point), arr(normal)), "Section")
    }

    static func split(_ s: BRep, point: V3, normal: V3) throws -> BRep {
        try BRep.take(cad_split(s.raw, arr(point), arr(normal)), "Split")
    }

    static func thicken(_ s: BRep, thickness: Double) throws -> BRep {
        try BRep.take(cad_thicken(s.raw, thickness), "Thicken")
    }

    /// Sews faces and shells that meet within `tolerance` into one shell, or
    /// a solid when it closes and `solid` is set.
    static func sew(_ shapes: [BRep], tolerance: Double, solid: Bool) throws -> BRep {
        let raws: [OpaquePointer?] = shapes.map { $0.raw }
        return try withExtendedLifetime(shapes) {
            try BRep.take(cad_sew(raws, Int32(raws.count), tolerance, solid ? 1 : 0), "Sew")
        }
    }

    /// A surface filling a closed loop of edges, each given by its body and
    /// edge number.
    static func fill(_ edges: [(shape: BRep, edge: Int)]) throws -> BRep {
        let raws: [OpaquePointer?] = edges.map { $0.shape.raw }
        let ids = edges.map { Int32($0.edge) }
        return try withExtendedLifetime(edges.map(\.shape)) {
            try BRep.take(cad_fill(raws, ids, Int32(raws.count)), "Patch")
        }
    }

    static func fix(_ s: BRep) throws -> BRep {
        try BRep.take(cad_fix(s.raw), "Repair")
    }

    // MARK: Topology

    static func faceInfo(_ s: BRep, _ face: Int) -> FaceInfo? {
        var i = CadFaceInfo()
        guard cad_face_info(s.raw, Int32(face), &i) != 0 else { return nil }
        let frame = CadFrame(origin: v3(i.plane.origin), x: v3(i.plane.xdir), normal: v3(i.plane.normal))
        return FaceInfo(centroid: v3(i.centroid), normal: v3(i.normal), area: i.area, planar: i.planar != 0,
                        cylindrical: i.cylindrical != 0, axisOrigin: v3(i.axis_origin), axisDir: v3(i.axis_dir),
                        radius: i.radius, frame: frame)
    }

    static func edgeInfo(_ s: BRep, _ edge: Int) -> EdgeInfo? {
        var i = CadEdgeInfo()
        guard cad_edge_info(s.raw, Int32(edge), &i) != 0 else { return nil }
        return EdgeInfo(start: v3(i.start), end: v3(i.end), mid: v3(i.mid), tangent: v3(i.tangent), length: i.length,
                        kind: Int(i.kind), center: v3(i.center), axis: v3(i.axis), radius: i.radius,
                        closed: i.closed != 0, seam: i.seam != 0)
    }

    static func vertex(_ s: BRep, _ v: Int) -> V3? {
        var p = [Double](repeating: 0, count: 3)
        guard cad_vertex_point(s.raw, Int32(v), &p) != 0 else { return nil }
        return V3(p[0], p[1], p[2])
    }

    static func faceEdges(_ s: BRep, _ face: Int) -> [Int] {
        var out = [Int32](repeating: 0, count: 512)
        let n = Int(cad_face_edges(s.raw, Int32(face), &out, Int32(out.count)))
        return out.prefix(max(0, min(n, out.count))).map(Int.init)
    }

    static func subFace(_ s: BRep, _ face: Int) throws -> BRep {
        try BRep.take(cad_sub_face(s.raw, Int32(face)), "Face")
    }

    static func subEdge(_ s: BRep, _ edge: Int) throws -> BRep {
        try BRep.take(cad_sub_edge(s.raw, Int32(edge)), "Edge")
    }

    static func point(_ p: V3) throws -> BRep {
        try BRep.take(cad_point(arr(p)), "Point")
    }

    // MARK: Mesh and measurement

    static func mesh(_ s: BRep, linear: Double, angular: Double = 0.35) throws -> KernelMesh {
        guard let m = cad_mesh(s.raw, linear, angular) else {
            throw CadError(message: cad_last_error().map { String(cString: $0) } ?? "Couldn't draw the shape")
        }
        defer { cad_mesh_free(m) }
        let c = m.pointee
        let nv = Int(c.vertex_count) * 3
        let nt = Int(c.triangle_count)
        var out = KernelMesh()
        if nv > 0, let p = c.positions, let n = c.normals {
            out.positions = Array(UnsafeBufferPointer(start: p, count: nv))
            out.normals = Array(UnsafeBufferPointer(start: n, count: nv))
        }
        if nt > 0, let i = c.indices, let f = c.triangle_face {
            out.indices = Array(UnsafeBufferPointer(start: i, count: nt * 3))
            out.triangleFace = Array(UnsafeBufferPointer(start: f, count: nt))
        }
        let ne = Int(c.edge_count)
        if ne > 0, let s = c.edge_starts, let pts = c.edge_points {
            out.edgeStarts = Array(UnsafeBufferPointer(start: s, count: ne + 1))
            out.edgePoints = Array(UnsafeBufferPointer(start: pts, count: Int(c.edge_point_count) * 3))
        }
        return out
    }

    static func properties(_ s: BRep) -> MassProperties? {
        var p = CadProperties()
        guard cad_properties(s.raw, &p) != 0 else { return nil }
        return MassProperties(volume: p.volume, area: p.area, center: v3(p.center), min: v3(p.bbox_min), max: v3(p.bbox_max))
    }

    /// The bounding box alone, without the volume and area integration
    /// `properties` does: cheap enough to call after every feature.
    static func bounds(_ s: BRep) -> (min: V3, max: V3)? {
        var lo = [Double](repeating: 0, count: 3), hi = [Double](repeating: 0, count: 3)
        guard cad_bounds(s.raw, &lo, &hi) != 0 else { return nil }
        return (V3(lo[0], lo[1], lo[2]), V3(hi[0], hi[1], hi[2]))
    }

    /// The shortest distance between two shapes and where it is.
    static func distance(_ a: BRep, _ b: BRep) -> (distance: Double, a: V3, b: V3)? {
        var p1 = [Double](repeating: 0, count: 3), p2 = [Double](repeating: 0, count: 3)
        let d = cad_distance(a.raw, b.raw, &p1, &p2)
        guard d >= 0, d.isFinite else { return nil }
        return (d, V3(p1[0], p1[1], p1[2]), V3(p2[0], p2[1], p2[2]))
    }

    // MARK: Files

    static func writeSTEP(_ shapes: [BRep], names: [String], to url: URL) throws {
        let raws: [OpaquePointer?] = shapes.map { $0.raw }
        let cNames = names.map { strdup($0) }
        defer { cNames.forEach { free($0) } }
        let ptrs: [UnsafePointer<CChar>?] = cNames.map { $0.map { UnsafePointer($0) } }
        let ok = withExtendedLifetime(shapes) {
            cad_write_step(raws, ptrs, Int32(raws.count), url.path)
        }
        if ok == 0 { throw CadError(message: cad_last_error().map { String(cString: $0) } ?? "Couldn't write the STEP file") }
    }

    static func readSTEP(_ url: URL) throws -> BRep {
        try BRep.take(cad_read_step(url.path), "STEP import")
    }

    static func writeBRep(_ s: BRep, to url: URL) throws {
        if cad_write_brep(s.raw, url.path) == 0 {
            throw CadError(message: cad_last_error().map { String(cString: $0) } ?? "Couldn't save the shape")
        }
    }

    static func readBRep(_ url: URL) throws -> BRep {
        try BRep.take(cad_read_brep(url.path), "Open")
    }
}

extension CadSegment {
    static func line(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> CadSegment {
        CadSegment(kind: Int32(CAD_LINE), a: (a.x, a.y), b: (b.x, b.y), center: (0, 0), radius: 0, start: 0, sweep: 0)
    }
    static func arc(center: SIMD2<Double>, radius: Double, start: Double, sweep: Double) -> CadSegment {
        CadSegment(kind: Int32(CAD_ARC), a: (0, 0), b: (0, 0), center: (center.x, center.y), radius: radius,
                   start: start, sweep: sweep)
    }
    static func circle(center: SIMD2<Double>, radius: Double) -> CadSegment {
        CadSegment(kind: Int32(CAD_CIRCLE), a: (0, 0), b: (0, 0), center: (center.x, center.y), radius: radius,
                   start: 0, sweep: 0)
    }
    /// A smooth curve through `count` pool points starting at `first`.
    static func spline(first: Int, count: Int) -> CadSegment {
        CadSegment(kind: Int32(CAD_SPLINE), a: (0, 0), b: (0, 0), center: (0, 0), radius: 0,
                   start: Double(first), sweep: Double(count))
    }
}
