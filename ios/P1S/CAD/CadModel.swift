import Foundation
import simd

// The CAD document: an ordered feature history that the rebuild replays
// from the top. Everything is Codable so a document saves as one JSON file,
// and Equatable so undo can keep whole snapshots.

// MARK: - Sketch data (same JSON as the Rust p1s-cad crate)

struct SketchPoint: Codable, Equatable, Hashable {
    var x: Double
    var y: Double
    var v: SIMD2<Double> { SIMD2(x, y) }
    init(x: Double, y: Double) { self.x = x; self.y = y }
    init(_ v: SIMD2<Double>) { x = v.x; y = v.y }
}

struct SketchEntity: Codable, Equatable, Hashable {
    enum Kind: String, Codable { case line, circle, arc, spline }
    var kind: Kind
    var a: Int?
    var b: Int?
    var center: Int?
    var radius: Double?
    var start: Int?
    var end: Int?
    /// A spline's fit points, in order. It passes through every one.
    var fit: [Int]?
    /// A spline that loops back to its first fit point.
    var closed: Bool?
    var construction: Bool = false

    static func line(_ a: Int, _ b: Int, construction: Bool = false) -> SketchEntity {
        SketchEntity(kind: .line, a: a, b: b, construction: construction)
    }
    static func circle(_ center: Int, radius: Double, construction: Bool = false) -> SketchEntity {
        SketchEntity(kind: .circle, center: center, radius: radius, construction: construction)
    }
    /// Counter-clockwise from `start` to `end`.
    static func arc(_ center: Int, _ start: Int, _ end: Int, construction: Bool = false) -> SketchEntity {
        SketchEntity(kind: .arc, center: center, start: start, end: end, construction: construction)
    }
    /// A smooth curve through `fit`, in order.
    static func spline(_ fit: [Int], closed: Bool = false, construction: Bool = false) -> SketchEntity {
        SketchEntity(kind: .spline, fit: fit, closed: closed ? true : nil, construction: construction)
    }

    var points: [Int] {
        switch kind {
        case .line: [a, b].compactMap { $0 }
        case .circle: [center].compactMap { $0 }
        case .arc: [center, start, end].compactMap { $0 }
        case .spline: fit ?? []
        }
    }

    /// Point indices shifted down after `removed` was deleted.
    func renumbered(removing removed: Int) -> SketchEntity {
        func f(_ i: Int?) -> Int? { i.map { $0 > removed ? $0 - 1 : $0 } }
        var e = self
        e.a = f(a); e.b = f(b); e.center = f(center); e.start = f(start); e.end = f(end)
        e.fit = fit?.map { $0 > removed ? $0 - 1 : $0 }
        return e
    }
}

struct SketchConstraint: Codable, Equatable, Hashable {
    enum Kind: String, Codable, CaseIterable {
        case coincident, fixed, horizontal, vertical, horizontalPoints, verticalPoints, parallel, perpendicular
        case tangent, equal, collinear, concentric, pointOnLine, pointOnCircle, midpoint, symmetric
        case distance, horizontalDistance, verticalDistance, pointLineDistance, length, radius, diameter, angle

        var isDimension: Bool {
            switch self {
            case .distance, .horizontalDistance, .verticalDistance, .pointLineDistance, .length, .radius, .diameter, .angle: true
            default: false
            }
        }

        var title: String {
            switch self {
            case .coincident: "Coincident"
            case .fixed: "Fixed"
            case .horizontal, .horizontalPoints: "Horizontal"
            case .vertical, .verticalPoints: "Vertical"
            case .parallel: "Parallel"
            case .perpendicular: "Perpendicular"
            case .tangent: "Tangent"
            case .equal: "Equal"
            case .collinear: "Collinear"
            case .concentric: "Concentric"
            case .pointOnLine: "Point on line"
            case .pointOnCircle: "Point on circle"
            case .midpoint: "Midpoint"
            case .symmetric: "Symmetric"
            case .distance: "Distance"
            case .horizontalDistance: "Horizontal distance"
            case .verticalDistance: "Vertical distance"
            case .pointLineDistance: "Distance to line"
            case .length: "Length"
            case .radius: "Radius"
            case .diameter: "Diameter"
            case .angle: "Angle"
            }
        }
    }

    var kind: Kind
    /// Point indices.
    var p: Int?
    var q: Int?
    /// Entity indices.
    var line: Int?
    var circle: Int?
    var a: Int?
    var b: Int?
    /// For `fixed`.
    var x: Double?
    var y: Double?
    /// Millimetres, or radians for `angle`.
    var value: Double?
    /// A parameter expression that sets `value` (degrees for angles). Kept
    /// on the Swift side only; the solver hands it back untouched.
    var expression: String?

    /// The entities this constraint refers to.
    var entities: [Int] { [line, circle, a, b].compactMap { $0 } }
    var pointRefs: [Int] { [p, q].compactMap { $0 } }
}

struct SketchData: Codable, Equatable {
    var points: [SketchPoint] = [SketchPoint(x: 0, y: 0)]
    var entities: [SketchEntity] = []
    var constraints: [SketchConstraint] = []

    mutating func addPoint(_ p: SIMD2<Double>) -> Int {
        points.append(SketchPoint(p))
        return points.count - 1
    }

    /// Removes curves (and constraints on them), then points no curve uses.
    mutating func remove(entities removed: Set<Int>, points removedPoints: Set<Int> = []) {
        guard !removed.isEmpty || !removedPoints.isEmpty else { return }
        var keepE: [Int] = []
        for i in entities.indices where !removed.contains(i) { keepE.append(i) }
        var map: [Int: Int] = [:]
        for (n, old) in keepE.enumerated() { map[old] = n }
        let oldEntities = entities
        entities = keepE.map { oldEntities[$0] }
        constraints = constraints.compactMap { c in
            var c = c
            for key in [\SketchConstraint.line, \.circle, \.a, \.b] {
                if let e = c[keyPath: key] {
                    guard let n = map[e] else { return nil }
                    c[keyPath: key] = n
                }
            }
            return c
        }
        // Drop points that nothing uses any more (never the origin).
        let used = Set(entities.flatMap(\.points))
        var drop = removedPoints.subtracting([0])
        for i in points.indices.dropFirst() where !used.contains(i) {
            let inConstraint = constraints.contains { $0.pointRefs.contains(i) && $0.kind != .coincident && $0.kind != .fixed }
            if !inConstraint || removedPoints.contains(i) { drop.insert(i) }
        }
        for i in drop.sorted(by: >) where i < points.count && !used.contains(i) {
            points.remove(at: i)
            entities = entities.map { $0.renumbered(removing: i) }
            constraints = constraints.compactMap { c in
                if c.p == i || c.q == i { return nil }
                var c = c
                if let p = c.p, p > i { c.p = p - 1 }
                if let q = c.q, q > i { c.q = q - 1 }
                return c
            }
        }
    }
}

// MARK: - Solver output

struct SolveReport: Codable, Equatable {
    enum Status: String, Codable { case solved, conflict, invalid }
    var status: Status
    var dof: Int
    var maxResidual: Double
    var iterations: Int
    var failing: [Int]
    var redundant: [Int]
    var pointDefined: [Bool]
    var entityDefined: [Bool]
    var message: String?
}

/// A boundary piece of a region, as the Rust side writes it.
struct ProfileSegment: Codable, Equatable {
    enum Kind: String, Codable { case line, arc, circle, spline }
    var kind: Kind
    var a: [Double]?
    var b: [Double]?
    var center: [Double]?
    var radius: Double?
    var start: Double?
    var sweep: Double?
    /// A spline piece, as a dense run of points along the curve.
    var points: [[Double]]?

    /// The spline piece's points.
    var splinePoints: [SIMD2<Double>] {
        (points ?? []).compactMap { $0.count >= 2 ? SIMD2($0[0], $0[1]) : nil }
    }

    /// The kernel segment. A spline's points go into `pool`, which the
    /// segment indexes.
    func segment(pool: inout [Double]) -> CadSegment {
        func v(_ x: [Double]?) -> SIMD2<Double> { SIMD2(x?.first ?? 0, x?.dropFirst().first ?? 0) }
        switch kind {
        case .line: return .line(v(a), v(b))
        case .arc: return .arc(center: v(center), radius: radius ?? 0, start: start ?? 0, sweep: sweep ?? 0)
        case .circle: return .circle(center: v(center), radius: radius ?? 0)
        case .spline:
            let pts = splinePoints
            let first = pool.count / 2
            for p in pts { pool.append(p.x); pool.append(p.y) }
            return .spline(first: first, count: pts.count)
        }
    }
}

/// Loops of segments with the point pool their spline pieces use.
struct KernelProfile {
    var loops: [[CadSegment]] = []
    var pool: [Double] = []

    init(_ loops: [[ProfileSegment]]) {
        for loop in loops {
            var segs: [CadSegment] = []
            for s in loop { segs.append(s.segment(pool: &pool)) }
            self.loops.append(segs)
        }
    }

    init(region: SketchRegion) {
        self.init([region.outer.segments] + region.holes.map(\.segments))
    }
}

struct ProfileLoop: Codable, Equatable {
    var segments: [ProfileSegment]
    var area: Double
    var outline: [[Double]]
}

struct SketchRegion: Codable, Equatable {
    var outer: ProfileLoop
    var holes: [ProfileLoop]
    var area: Double
    var label: [Double]

    var labelPoint: SIMD2<Double> { SIMD2(label.first ?? 0, label.dropFirst().first ?? 0) }

    func contains(_ p: SIMD2<Double>) -> Bool {
        func inside(_ poly: [[Double]]) -> Bool {
            var r = false
            var j = poly.count - 1
            for i in poly.indices {
                let a = poly[i], b = poly[j]
                guard a.count >= 2, b.count >= 2 else { j = i; continue }
                if (a[1] > p.y) != (b[1] > p.y) {
                    let x = a[0] + (p.y - a[1]) / (b[1] - a[1]) * (b[0] - a[0])
                    if p.x < x { r.toggle() }
                }
                j = i
            }
            return r
        }
        return inside(outer.outline) && !holes.contains { inside($0.outline) }
    }
}

struct SolveResult: Codable {
    var sketch: SketchData
    var report: SolveReport
    var regions: [SketchRegion]
    var chain: [ProfileSegment]?
}

enum SketchSolver {
    /// Solves a sketch (and moves a dragged point first, if any).
    static func solve(_ sketch: SketchData, drag: (Int, SIMD2<Double>)? = nil) throws -> SolveResult {
        let json = String(decoding: try JSONEncoder().encode(sketch), as: UTF8.self)
        let d = drag.map { CadDrag(point: UInt32($0.0), x: $0.1.x, y: $0.1.y) }
        let out = try cadSolveSketch(sketchJson: json, drag: d)
        var result = try JSONDecoder().decode(SolveResult.self, from: Data(out.utf8))
        // The solver doesn't know about expressions; put them back.
        if result.sketch.constraints.count == sketch.constraints.count {
            for (i, c) in sketch.constraints.enumerated() where c.expression != nil {
                result.sketch.constraints[i].expression = c.expression
            }
        }
        return result
    }
}

// MARK: - References to geometry made by earlier features

/// A face found again after a rebuild by where it is, not by its number,
/// so it survives edits above it.
struct FaceRef: Codable, Equatable, Hashable {
    var body: Int
    var centroid: V3
    var normal: V3
    var area: Double
}

struct EdgeRef: Codable, Equatable, Hashable {
    var body: Int
    var mid: V3
    var tangent: V3
    var length: Double
}

/// Where a sketch sits.
struct PlaneRef: Codable, Equatable {
    enum Base: Codable, Equatable {
        case xy, xz, yz
        case face(FaceRef)
        /// A construction plane feature.
        case datum(UUID)
    }
    var base: Base = .xy
    var offset: Double = 0
    var flip = false

    var title: String {
        let name: String
        switch base {
        case .xy: name = "Top plane"
        case .xz: name = "Front plane"
        case .yz: name = "Right plane"
        case .face: name = "Face"
        case .datum: name = "Construction plane"
        }
        if abs(offset) > 1e-9 { return "\(name), offset \(Format.mm(offset))" }
        return name
    }
}

/// An axis for revolves, circular patterns and moves.
enum AxisRef: Codable, Equatable {
    case x, y, z
    /// A line in a sketch, by entity index.
    case sketchLine(sketch: UUID, entity: Int)
    /// The sketch's own X or Y axis.
    case sketchX(UUID)
    case sketchY(UUID)
    case edge(EdgeRef)

    var title: String {
        switch self {
        case .x: "X axis"
        case .y: "Y axis"
        case .z: "Z axis"
        case .sketchLine: "Sketch line"
        case .sketchX: "Sketch X axis"
        case .sketchY: "Sketch Y axis"
        case .edge: "Edge"
        }
    }
}

/// Closed regions of a sketch, found again by a point inside each.
struct ProfileRef: Codable, Equatable {
    var sketch: UUID
    var points: [SIMD2<Double>] = []

    var isEmpty: Bool { points.isEmpty }
}

// MARK: - Features

enum BodyOp: String, Codable, CaseIterable, Identifiable {
    case newBody, join, cut, intersect
    var id: String { rawValue }
    var title: String {
        switch self {
        case .newBody: "New body"
        case .join: "Join"
        case .cut: "Cut"
        case .intersect: "Intersect"
        }
    }
    var symbol: String {
        switch self {
        case .newBody: "plus.square.on.square"
        case .join: "square.on.square.squareshape.controlhandles"
        case .cut: "square.on.square.dashed"
        case .intersect: "square.on.square.intersection.dashed"
        }
    }
}

enum ExtentKind: String, Codable, CaseIterable, Identifiable {
    case blind, symmetric, twoSides, throughAll
    var id: String { rawValue }
    var title: String {
        switch self {
        case .blind: "One side"
        case .symmetric: "Symmetric"
        case .twoSides: "Two sides"
        case .throughAll: "Through all"
        }
    }
}

struct ExtrudeFeature: Codable, Equatable {
    var profile: ProfileRef
    var extent: ExtentKind = .blind
    var distance: Double = 10
    var distance2: Double = 5
    /// Degrees; positive leans the sides inward.
    var taper: Double = 0
    var flip = false
    var op: BodyOp = .newBody
}

struct RevolveFeature: Codable, Equatable {
    var profile: ProfileRef
    var axis: AxisRef
    var angle: Double = 360
    var symmetric = false
    var flip = false
    var op: BodyOp = .newBody
}

struct SweepFeature: Codable, Equatable {
    var profile: ProfileRef
    var path: UUID?
    var frenet = false
    var op: BodyOp = .newBody
}

struct LoftFeature: Codable, Equatable {
    var profiles: [ProfileRef] = []
    var ruled = false
    var op: BodyOp = .newBody
}

struct FilletFeature: Codable, Equatable {
    var edges: [EdgeRef] = []
    var radius: Double = 2
    /// Above zero: a variable fillet from `radius` to this.
    var radius2: Double = 0
}

struct ChamferFeature: Codable, Equatable {
    var edges: [EdgeRef] = []
    var distance: Double = 1
    /// Above zero: unequal distances.
    var distance2: Double = 0
}

/// Tilts faces so a part pulls out of a mould or prints with less overhang.
struct DraftFeature: Codable, Equatable {
    var faces: [FaceRef] = []
    var body: Int = 0
    /// The plane where the faces keep their size; they tilt away from its normal.
    var plane = PlaneRef(base: .xy)
    /// Degrees.
    var angle: Double = 3
    var flip = false
}

struct ShellFeature: Codable, Equatable {
    var faces: [FaceRef] = []
    var body: Int = 0
    var thickness: Double = 2
}

enum HoleKind: String, Codable, CaseIterable, Identifiable {
    case simple, counterbore, countersink
    var id: String { rawValue }
    var title: String {
        switch self {
        case .simple: "Simple"
        case .counterbore: "Counterbore"
        case .countersink: "Countersink"
        }
    }
}

/// A web between an open sketch curve and the body, centred on the sketch plane.
struct RibFeature: Codable, Equatable {
    var sketch: UUID?
    var thickness: Double = 3
}

/// A modelled 60 degree screw thread cut into a shaft or a hole.
struct ThreadFeature: Codable, Equatable {
    var face: FaceRef?
    var pitch: Double = 1.5
    /// 0 is the ISO depth for the pitch.
    var depth: Double = 0
    /// 0 threads the whole face.
    var length: Double = 0
    var offset: Double = 0
    var leftHand = false
    /// Measure the offset and length from the other end of the face.
    var fromEnd = false
    /// The face's diameter when it was picked, for the size label.
    var diameter: Double?

    /// The ISO metric coarse pitch for a nominal diameter.
    static func coarsePitch(diameter d: Double) -> Double {
        let table: [(Double, Double)] = [(1.6, 0.35), (2, 0.4), (2.5, 0.45), (3, 0.5), (4, 0.7), (5, 0.8), (6, 1), (8, 1.25),
                                         (10, 1.5), (12, 1.75), (14, 2), (16, 2), (20, 2.5), (24, 3), (30, 3.5), (36, 4)]
        return table.min { abs($0.0 - d) < abs($1.0 - d) }?.1 ?? 1.5
    }
}

struct HoleFeature: Codable, Equatable {
    var face: FaceRef?
    /// Hole centres on the face, in model space.
    var points: [V3] = []
    /// Into the part (the face's normal, reversed).
    var direction: V3 = V3(0, 0, -1)
    var kind: HoleKind = .simple
    var diameter: Double = 5
    /// 0 goes through all.
    var depth: Double = 10
    var cbDiameter: Double = 9
    var cbDepth: Double = 5
    var csDiameter: Double = 10
    var csAngle: Double = 90
    /// 0 makes a flat bottom, 118 a drill point.
    var tipAngle: Double = 118
}

enum PatternKind: String, Codable, CaseIterable, Identifiable {
    case linear, circular
    var id: String { rawValue }
    var title: String { self == .linear ? "Rectangular" : "Circular" }
}

struct PatternFeature: Codable, Equatable {
    var kind: PatternKind = .linear
    /// Features to repeat. Empty means whole bodies (`bodies`).
    var features: [UUID] = []
    var bodies: [Int] = []
    var direction: AxisRef = .x
    var count: Int = 3
    var spacing: Double = 20
    var direction2: AxisRef? = nil
    var count2: Int = 1
    var spacing2: Double = 20
    var axis: AxisRef = .z
    var circularCount: Int = 6
    var angle: Double = 360
}

struct MirrorFeature: Codable, Equatable {
    var features: [UUID] = []
    var bodies: [Int] = []
    var plane = PlaneRef(base: .yz)
}

struct PushPullFeature: Codable, Equatable {
    var face: FaceRef?
    var distance: Double = 5
}

enum PrimitiveKind: String, Codable, CaseIterable, Identifiable {
    case box, cylinder, sphere, cone, torus, coil
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var symbol: String {
        switch self {
        case .box: "cube"
        case .cylinder: "cylinder"
        case .sphere: "circle.circle"
        case .cone: "cone"
        case .torus: "torus"
        case .coil: "hurricane"
        }
    }
}

struct PrimitiveFeature: Codable, Equatable {
    var kind: PrimitiveKind = .box
    var position: V3 = .zero
    var size: V3 = V3(20, 20, 20)
    var radius: Double = 10
    var radius2: Double = 3
    var height: Double = 20
    var op: BodyOp = .newBody
    /// Coil only: distance between turns, and winding direction.
    var pitch: Double?
    var leftHand: Bool?

    var coilPitch: Double {
        get { pitch ?? 5 }
        set { pitch = newValue }
    }
    var coilLeftHand: Bool {
        get { leftHand ?? false }
        set { leftHand = newValue }
    }
}

struct CombineFeature: Codable, Equatable {
    var target: Int = 0
    var tools: [Int] = []
    var op: BodyOp = .join
    var keepTools = false
}

struct SplitFeature: Codable, Equatable {
    var body: Int = 0
    var plane = PlaneRef(base: .xy)
}

struct MoveFeature: Codable, Equatable {
    var bodies: [Int] = []
    var translation: V3 = .zero
    var axis: AxisRef = .z
    /// Degrees about `axis` through the origin.
    var angle: Double = 0
    var scale: Double = 1
    var copy = false
}

enum DatumKind: String, Codable, CaseIterable, Identifiable {
    case offset, angle, midplane
    var id: String { rawValue }
    var title: String {
        switch self {
        case .offset: "Offset"
        case .angle: "At an angle"
        case .midplane: "Midplane"
        }
    }
}

/// A construction plane to sketch on, mirror about or split with.
struct PlaneFeature: Codable, Equatable {
    var kind: DatumKind = .offset
    /// The plane it starts from; its offset moves it along its normal.
    var base = PlaneRef(base: .xy, offset: 20)
    /// For `angle`: the base plane turns about this line.
    var axis: AxisRef = .x
    /// Degrees.
    var angle: Double = 45
    /// For `midplane`: the two faces it lies halfway between.
    var faces: [FaceRef] = []
}

struct ImportFeature: Codable, Equatable {
    var name: String
    /// The STEP file as it was imported, kept in the document.
    var data: Data
}

enum FeatureKind: Codable, Equatable {
    case sketch(plane: PlaneRef, sketch: SketchData)
    case extrude(ExtrudeFeature)
    case revolve(RevolveFeature)
    case sweep(SweepFeature)
    case loft(LoftFeature)
    case fillet(FilletFeature)
    case chamfer(ChamferFeature)
    case shell(ShellFeature)
    case draft(DraftFeature)
    case thread(ThreadFeature)
    case rib(RibFeature)
    case hole(HoleFeature)
    case pattern(PatternFeature)
    case mirror(MirrorFeature)
    case pushPull(PushPullFeature)
    case primitive(PrimitiveFeature)
    case combine(CombineFeature)
    case split(SplitFeature)
    case move(MoveFeature)
    case importSTEP(ImportFeature)
    case plane(PlaneFeature)
    case joint(JointFeature)
    case sheetMetal(SheetMetalFeature)
    case surface(SurfaceFeature)
    case patch(PatchFeature)
    case sew(SewFeature)
    case thicken(ThickenFeature)

    var typeName: String {
        switch self {
        case .sketch: "Sketch"
        case .extrude: "Extrude"
        case .revolve: "Revolve"
        case .sweep: "Sweep"
        case .loft: "Loft"
        case .fillet: "Fillet"
        case .chamfer: "Chamfer"
        case .shell: "Shell"
        case .draft: "Draft"
        case .rib: "Rib"
        case .thread(let t): t.leftHand ? "Thread (left hand)" : "Thread"
        case .hole: "Hole"
        case .pattern: "Pattern"
        case .mirror: "Mirror"
        case .pushPull: "Push/pull"
        case .primitive(let p): p.kind.title
        case .combine: "Combine"
        case .split: "Split"
        case .move: "Move"
        case .importSTEP: "Import"
        case .plane: "Plane"
        case .joint(let j): "\(j.kind.title) joint"
        case .sheetMetal: "Sheet metal"
        case .surface(let x): "\(x.kind.title) surface"
        case .patch: "Patch"
        case .sew: "Sew"
        case .thicken: "Thicken"
        }
    }

    var symbol: String {
        switch self {
        case .sketch: "pencil.and.outline"
        case .extrude: "square.3.layers.3d.top.filled"
        case .revolve: "arrow.triangle.2.circlepath"
        case .sweep: "point.topleft.down.to.point.bottomright.curvepath"
        case .loft: "square.stack.3d.forward.dottedline"
        case .fillet: "square.dashed.inset.filled"
        case .chamfer: "skew"
        case .shell: "cube.transparent"
        case .draft: "trapezoid.and.line.vertical"
        case .thread: "screwdriver"
        case .rib: "triangle.lefthalf.filled"
        case .hole: "circle.circle"
        case .pattern: "square.grid.3x3"
        case .mirror: "arrow.left.and.right.righttriangle.left.righttriangle.right"
        case .pushPull: "arrow.up.and.down.square"
        case .primitive(let p): p.kind.symbol
        case .combine: "square.on.square"
        case .split: "scissors"
        case .move: "move.3d"
        case .importSTEP: "square.and.arrow.down"
        case .plane: "square.dashed"
        case .joint: "link"
        case .sheetMetal: "rectangle.portrait.and.arrow.forward"
        case .surface: "water.waves"
        case .patch: "square.dashed.inset.filled"
        case .sew: "needle"
        case .thicken: "square.stack.3d.up"
        }
    }

    var isSketch: Bool {
        if case .sketch = self { return true }
        return false
    }

    var isPlane: Bool {
        if case .plane = self { return true }
        return false
    }
}

struct CadFeature: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var kind: FeatureKind
    var suppressed = false
    /// Field path to a parameter expression, for numbers driven by parameters.
    var expressions: [String: String]?
}

struct CadDocument: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var features: [CadFeature] = []
    /// Only features before this index are built (the rollback bar).
    var rollback: Int?
    var modified = Date()
    var bodyNames: [Int: String] = [:]
    var hiddenBodies: Set<Int> = []
    var hiddenSketches: Set<UUID> = []
    /// Body colours by index, as RRGGBB.
    var bodyColors: [Int: String] = [:]
    /// Named parameters; nil in documents from before they existed.
    var parameters: [CadParameter]?
    /// Drawing sheets; nil in documents from before they existed.
    var drawings: [DrawingSheet]?

    /// A name like "Extrude 3" that isn't taken yet.
    func nextName(for kind: FeatureKind) -> String {
        let base = kind.typeName
        var n = features.filter { $0.kind.typeName == base }.count + 1
        while features.contains(where: { $0.name == "\(base) \(n)" }) { n += 1 }
        return "\(base) \(n)"
    }

    var activeCount: Int { min(rollback ?? features.count, features.count) }

    func feature(_ id: UUID) -> CadFeature? { features.first { $0.id == id } }
    func index(of id: UUID) -> Int? { features.firstIndex { $0.id == id } }
}

extension Format {
    /// "12.5 mm", trimmed of trailing zeros.
    static func mm(_ v: Double) -> String { "\(number(v)) mm" }
    static func number(_ v: Double, digits: Int = 3) -> String {
        guard v.isFinite else { return "–" }
        let f = digits <= 2 ? cadFormatter2 : cadFormatter3
        return f.string(from: NSNumber(value: abs(v) < 5e-7 ? 0 : v)) ?? String(v)
    }
    static func degrees(_ radians: Double) -> String { "\(number(radians * 180 / .pi, digits: 2))°" }
}

private func makeFormatter(_ digits: Int) -> NumberFormatter {
    let f = NumberFormatter()
    f.maximumFractionDigits = digits
    f.minimumFractionDigits = 0
    f.minimumIntegerDigits = 1
    f.usesGroupingSeparator = false
    return f
}
private let cadFormatter2 = makeFormatter(2)
private let cadFormatter3 = makeFormatter(3)

// MARK: - Splines

/// The same centripetal Catmull-Rom curve the solver uses, so what the
/// sketch draws is what the profile becomes.
enum SplineCurve {
    static let steps = 16

    static func samples(_ fit: [SIMD2<Double>], closed: Bool) -> [SIMD2<Double>] {
        let n = fit.count
        if n < 2 || (n == 2 && !closed) { return fit }
        func at(_ i: Int) -> SIMD2<Double> {
            if closed { return fit[((i % n) + n) % n] }
            if i < 0 { return 2 * fit[0] - fit[1] }
            if i >= n { return 2 * fit[n - 1] - fit[n - 2] }
            return fit[i]
        }
        func knot(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double { max(simd_length(b - a).squareRoot(), 1e-9) }
        func lerp(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ ta: Double, _ tb: Double, _ t: Double) -> SIMD2<Double> {
            a + (b - a) * ((t - ta) / (tb - ta))
        }
        let spans = closed ? n : n - 1
        var out: [SIMD2<Double>] = [fit[0]]
        out.reserveCapacity(spans * steps + 1)
        for k in 0..<spans {
            let p0 = at(k - 1), p1 = at(k), p2 = at(k + 1), p3 = at(k + 2)
            let t0 = 0.0, t1 = t0 + knot(p0, p1), t2 = t1 + knot(p1, p2), t3 = t2 + knot(p2, p3)
            for s in 1...steps {
                if s == steps { out.append(p2); break }
                let t = t1 + (t2 - t1) * Double(s) / Double(steps)
                let a1 = lerp(p0, p1, t0, t1, t), a2 = lerp(p1, p2, t1, t2, t), a3 = lerp(p2, p3, t2, t3, t)
                let b1 = lerp(a1, a2, t0, t2, t), b2 = lerp(a2, a3, t1, t3, t)
                out.append(lerp(b1, b2, t1, t2, t))
            }
        }
        return out
    }
}

extension SketchData {
    /// The drawn curve of a spline entity.
    func splineSamples(_ e: SketchEntity) -> [SIMD2<Double>] {
        let fit = (e.fit ?? []).compactMap { points.indices.contains($0) ? points[$0].v : nil }
        return SplineCurve.samples(fit, closed: e.closed ?? false)
    }
}
