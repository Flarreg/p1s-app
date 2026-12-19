import Foundation
import Observation
import simd

// The sketch editor's state: tools, what is picked, drawing in progress,
// and the sketch's own undo history. Every change re-solves the sketch.

enum SketchTool: String, CaseIterable, Identifiable {
    case select, line, rectangle, centerRectangle, circle, arc, arc3, polygon, slot, spline, point, dimension
    case coincident, horizontal, vertical, parallel, perpendicular, tangent, equal, concentric, midpoint, symmetric, fix
    case trim, offset, fillet, mirror, project

    var id: String { rawValue }

    var title: String {
        switch self {
        case .select: "Select"
        case .line: "Line"
        case .rectangle: "Rectangle"
        case .centerRectangle: "Center rectangle"
        case .circle: "Circle"
        case .arc: "Center arc"
        case .arc3: "Three-point arc"
        case .polygon: "Polygon"
        case .slot: "Slot"
        case .spline: "Spline"
        case .point: "Point"
        case .dimension: "Dimension"
        case .coincident: "Coincident"
        case .horizontal: "Horizontal"
        case .vertical: "Vertical"
        case .parallel: "Parallel"
        case .perpendicular: "Perpendicular"
        case .tangent: "Tangent"
        case .equal: "Equal"
        case .concentric: "Concentric"
        case .midpoint: "Midpoint"
        case .symmetric: "Symmetric"
        case .fix: "Fix"
        case .trim: "Trim"
        case .offset: "Offset"
        case .fillet: "Sketch fillet"
        case .mirror: "Mirror"
        case .project: "Project"
        }
    }

    var symbol: String {
        switch self {
        case .select: "cursorarrow"
        case .line: "line.diagonal"
        case .rectangle: "rectangle"
        case .centerRectangle: "rectangle.center.inset.filled"
        case .circle: "circle"
        case .arc: "circle.bottomhalf.filled"
        case .arc3: "point.topleft.down.to.point.bottomright.curvepath"
        case .polygon: "hexagon"
        case .slot: "capsule"
        case .spline: "scribble.variable"
        case .point: "smallcircle.filled.circle"
        case .dimension: "ruler"
        case .coincident: "smallcircle.circle"
        case .horizontal: "arrow.left.and.right"
        case .vertical: "arrow.up.and.down"
        case .parallel: "equal"
        case .perpendicular: "angle"
        case .tangent: "circle.and.line.horizontal"
        case .equal: "equal.circle"
        case .concentric: "circle.circle"
        case .midpoint: "circle.lefthalf.filled"
        case .symmetric: "arrow.left.and.right.righttriangle.left.righttriangle.right"
        case .fix: "lock"
        case .trim: "scissors"
        case .offset: "square.on.square"
        case .fillet: "rectangle.roundedtop"
        case .mirror: "flip.horizontal"
        case .project: "square.and.arrow.down.on.square"
        }
    }

    var isDrawing: Bool {
        switch self {
        case .line, .rectangle, .centerRectangle, .circle, .arc, .arc3, .polygon, .slot, .spline, .point: true
        default: false
        }
    }

    var isConstraint: Bool {
        switch self {
        case .coincident, .horizontal, .vertical, .parallel, .perpendicular, .tangent, .equal, .concentric, .midpoint, .symmetric, .fix: true
        default: false
        }
    }

    var isModify: Bool {
        switch self {
        case .trim, .offset, .fillet, .mirror, .project: true
        default: false
        }
    }

    static let modify: [SketchTool] = [.trim, .offset, .fillet, .mirror, .project]
    static let drawing: [SketchTool] = [.line, .rectangle, .centerRectangle, .circle, .arc, .arc3, .polygon, .slot, .spline, .point]
    static let constraints: [SketchTool] = [.coincident, .horizontal, .vertical, .parallel, .perpendicular, .tangent,
                                            .equal, .concentric, .midpoint, .symmetric, .fix]
}

enum SketchItem: Hashable {
    case point(Int)
    case entity(Int)
    case constraint(Int)
}

@MainActor
@Observable
final class SketchEditorModel {
    let index: Int?
    let plane: PlaneRef
    let frame: CadFrame
    var name: String
    private(set) var data: SketchData
    private(set) var report: SolveReport?
    private(set) var regions: [SketchRegion] = []
    var reference: [[SIMD2<Double>]] = []
    /// The document's parameters, for dimensions typed as expressions.
    var variables: [String: Double] = [:] {
        didSet { if variables != oldValue { refreshExpressions() } }
    }

    var tool: SketchTool = .line {
        didSet {
            if tool != oldValue {
                if oldValue == .spline { finishSpline() }
                cancelDraft(); picked = []; offsetChain = []
            }
        }
    }
    var construction = false
    var polygonSides = 6
    /// Distance for the offset tool, in millimetres.
    var offsetDistance: Double = 2
    /// Radius for the sketch fillet tool, in millimetres.
    var filletRadius: Double = 2
    /// The chain the offset tool picked, waiting for a tap on the side.
    var offsetChain: [(entity: Int, forward: Bool)] = []
    /// Adds horizontal, vertical and coincident constraints while drawing.
    /// Starts from Settings › CAD › Size new shapes; the sketch rail's
    /// switch changes it for this sketch.
    var autoConstrain = SettingsRegistry.bool(SettingKey.cadAutoDimensions)
    var gridSnap = false
    var gridStep: Double = 1

    var selection: Set<SketchItem> = []
    /// Items picked so far for a constraint or dimension tool.
    var picked: [SketchItem] = []
    /// Points of a shape being drawn, in sketch millimetres.
    private(set) var draft: [SIMD2<Double>] = []
    /// Where the pointer is now, for the rubber band.
    var hover: SIMD2<Double>?
    /// The last point of a line chain.
    private(set) var anchor: Int?
    /// Existing points the spline's fit points snapped to, one per draft point.
    private var splineHits: [Int?] = []
    /// A dimension whose value is being typed.
    var editingDimension: Int?
    var status: String?

    private var undoStack: [SketchData] = []
    private var redoStack: [SketchData] = []
    var undoName: String? { undoStack.isEmpty ? nil : "Sketch edit" }
    var redoName: String? { redoStack.isEmpty ? nil : "Sketch edit" }
    /// The sketch before a drag started, for one undo step per drag.
    private var dragStart: SketchData?

    init(index: Int?, plane: PlaneRef, frame: CadFrame, data: SketchData, name: String) {
        self.index = index
        self.plane = plane
        self.frame = frame
        self.data = data.points.isEmpty ? SketchData() : data
        self.name = name
        resolve()
    }

    // MARK: - Solving and history

    private func resolve(drag: (Int, SIMD2<Double>)? = nil) {
        do {
            let r = try SketchSolver.solve(data, drag: drag)
            data = r.sketch
            report = r.report
            regions = r.regions
        } catch {
            status = (error as? LocalizedError)?.errorDescription ?? "The sketch couldn't be solved"
        }
    }

    /// Changes the sketch as one undo step.
    func change(_ body: (inout SketchData) -> Void) {
        var next = data
        body(&next)
        guard next != data else { return }
        undoStack.append(data)
        if undoStack.count > 200 { undoStack.removeFirst() }
        redoStack.removeAll()
        data = next
        resolve()
    }

    func undo() {
        cancelDraft()
        guard let prev = undoStack.popLast() else { return }
        redoStack.append(data)
        data = prev
        selection = []
        resolve()
    }

    func redo() {
        cancelDraft()
        guard let next = redoStack.popLast() else { return }
        undoStack.append(data)
        data = next
        selection = []
        resolve()
    }

    // MARK: - Facts for drawing

    func point(_ i: Int?) -> SIMD2<Double>? {
        guard let i, data.points.indices.contains(i) else { return nil }
        return data.points[i].v
    }

    func isDefined(point i: Int) -> Bool {
        guard let r = report, r.pointDefined.indices.contains(i) else { return false }
        return r.pointDefined[i]
    }

    func isDefined(entity i: Int) -> Bool {
        guard let r = report, r.entityDefined.indices.contains(i) else { return false }
        return r.entityDefined[i]
    }

    func isFailing(_ constraint: Int) -> Bool { report?.failing.contains(constraint) ?? false }

    var statusText: String {
        if let status { return status }
        guard let r = report else { return "" }
        switch r.status {
        case .invalid: return r.message ?? "The sketch refers to missing geometry"
        case .conflict:
            let n = r.failing.count
            return n == 1 ? "One constraint conflicts with the others" : "\(n) constraints conflict"
        case .solved:
            if data.entities.isEmpty { return "Draw with the Pencil or a finger" }
            if r.dof == 0 { return "Fully defined" }
            return r.dof == 1 ? "1 degree of freedom left" : "\(r.dof) degrees of freedom left"
        }
    }

    var hasProblem: Bool { report.map { $0.status != .solved } ?? false }

    var isFullyDefined: Bool { report?.status == .solved && report?.dof == 0 && !data.entities.isEmpty }

    // MARK: - Hit testing (tolerance in sketch millimetres)

    func nearestPoint(to p: SIMD2<Double>, within tol: Double, excluding: Set<Int> = []) -> Int? {
        var best: (Double, Int)?
        for (i, q) in data.points.enumerated() where !excluding.contains(i) {
            // Circle centres count too; arcs' ends and line ends are points.
            let d = simd_length(q.v - p)
            if d <= tol, best == nil || d < best!.0 { best = (d, i) }
        }
        return best?.1
    }

    func distance(from p: SIMD2<Double>, toEntity i: Int) -> Double {
        let e = data.entities[i]
        switch e.kind {
        case .line:
            guard let a = point(e.a), let b = point(e.b) else { return .infinity }
            return segmentDistance(p, a, b)
        case .circle:
            guard let c = point(e.center), let r = e.radius else { return .infinity }
            return abs(simd_length(p - c) - r)
        case .arc:
            guard let c = point(e.center), let s = point(e.start), let t = point(e.end) else { return .infinity }
            let r = simd_length(s - c)
            if angleWithin(p - c, from: s - c, to: t - c) { return abs(simd_length(p - c) - r) }
            return min(simd_length(p - s), simd_length(p - t))
        case .spline:
            let pts = data.splineSamples(e)
            guard pts.count >= 2 else { return pts.first.map { simd_length(p - $0) } ?? .infinity }
            var best = Double.infinity
            for k in pts.indices.dropFirst() { best = min(best, segmentDistance(p, pts[k - 1], pts[k])) }
            return best
        }
    }

    func nearestEntity(to p: SIMD2<Double>, within tol: Double) -> Int? {
        var best: (Double, Int)?
        for i in data.entities.indices {
            let d = distance(from: p, toEntity: i)
            if d <= tol, best == nil || d < best!.0 { best = (d, i) }
        }
        return best?.1
    }

    /// Snaps a pointer position: to a point, a line's midpoint, or the grid.
    func snap(_ p: SIMD2<Double>, tol: Double) -> (SIMD2<Double>, Int?) {
        if let i = nearestPoint(to: p, within: tol) { return (data.points[i].v, i) }
        for e in data.entities where e.kind == .line {
            if let a = point(e.a), let b = point(e.b) {
                let m = (a + b) / 2
                if simd_length(m - p) <= tol * 0.8 { return (m, nil) }
            }
        }
        if gridSnap, gridStep > 0 {
            return ((p / gridStep).rounded(.toNearestOrAwayFromZero) * gridStep, nil)
        }
        return (p, nil)
    }

    // MARK: - Drawing

    func cancelDraft() {
        draft = []
        splineHits = []
        offsetChain = []
        anchor = nil
        hover = nil
    }

    /// A point at `p`, reusing `existing` when the pointer snapped to one.
    private func pointIndex(_ d: inout SketchData, at p: SIMD2<Double>, existing: Int?) -> Int {
        if let existing, d.points.indices.contains(existing) { return existing }
        return d.addPoint(p)
    }

    private func autoAlign(_ d: inout SketchData, line: Int) {
        guard autoConstrain, let a = d.entities[line].a, let b = d.entities[line].b else { return }
        let v = d.points[b].v - d.points[a].v
        let len = simd_length(v)
        guard len > 1e-9 else { return }
        let angle = abs(atan2(v.y, v.x)) * 180 / .pi
        if angle < 4 || angle > 176 {
            d.constraints.append(SketchConstraint(kind: .horizontal, line: line))
        } else if abs(angle - 90) < 4 {
            d.constraints.append(SketchConstraint(kind: .vertical, line: line))
        }
    }

    /// A tap (or the end of a stroke) with a drawing tool.
    /// `snapped` is the point the pointer snapped to, if any.
    func place(_ raw: SIMD2<Double>, tol: Double, dragFrom: SIMD2<Double>? = nil) {
        let (p, hit) = snap(raw, tol: tol)
        switch tool {
        case .point:
            change { d in _ = d.addPoint(p) }

        case .line:
            if let start = dragFrom, anchor == nil {
                let (s, sHit) = snap(start, tol: tol)
                guard simd_length(p - s) > tol else { return }
                var newAnchor: Int?
                change { d in
                    let a = pointIndex(&d, at: s, existing: sHit)
                    let b = pointIndex(&d, at: p, existing: hit)
                    d.entities.append(.line(a, b, construction: construction))
                    autoAlign(&d, line: d.entities.count - 1)
                    newAnchor = b
                }
                anchor = newAnchor
                return
            }
            guard let a = anchor else {
                var start: Int?
                change { d in start = pointIndex(&d, at: p, existing: hit) }
                anchor = start ?? hit
                draft = [p]
                return
            }
            if hit == a || simd_length(p - (point(a) ?? p)) <= tol * 0.5 {
                cancelDraft()
                return
            }
            var newAnchor: Int?
            var closed = false
            change { d in
                let b = pointIndex(&d, at: p, existing: hit)
                d.entities.append(.line(a, b, construction: construction))
                autoAlign(&d, line: d.entities.count - 1)
                newAnchor = b
                // Back on a point that already had a line: the loop is closed.
                closed = hit != nil && d.entities.dropLast().contains { $0.points.contains(b) }
            }
            if closed { cancelDraft() } else { anchor = newAnchor; draft = [p] }

        case .rectangle, .centerRectangle, .circle, .polygon:
            if let start = dragFrom, draft.isEmpty {
                draft = [snap(start, tol: tol).0]
            }
            if draft.isEmpty { draft = [p]; return }
            let first = draft[0]
            guard simd_length(p - first) > tol * 0.5 else { return }
            commitTwoPoint(first, p, hitFirst: nearestPoint(to: first, within: 1e-9), hitSecond: hit)
            draft = []

        case .arc, .arc3, .slot:
            if let start = dragFrom, draft.isEmpty { draft = [snap(start, tol: tol).0] }
            draft.append(p)
            if draft.count == 3 {
                commitThreePoint(draft[0], draft[1], draft[2], hits: draft.map { nearestPoint(to: $0, within: 1e-9) })
                draft = []
            } else if draft.count == 2, simd_length(draft[1] - draft[0]) <= tol * 0.5 {
                draft.removeLast()
            }

        case .spline:
            // A drag that starts a spline puts a fit point where the finger
            // went down too, matching the curve the canvas drew during the drag.
            if let start = dragFrom, draft.isEmpty {
                let (q, h) = snap(start, tol: tol)
                if simd_length(p - q) > tol * 0.5 {
                    draft.append(q)
                    splineHits.append(h)
                }
            }
            // Tap fit points in order. Tapping the first point again closes the
            // spline; tapping the last one again (or Escape) ends it open.
            if draft.count >= 3, simd_length(p - draft[0]) <= tol {
                finishSpline(closed: true)
            } else if let last = draft.last, simd_length(p - last) <= tol * 0.5 {
                finishSpline()
            } else {
                draft.append(p)
                splineHits.append(hit)
            }

        default:
            break
        }
    }

    /// Turns the fit points tapped so far into a spline.
    func finishSpline(closed: Bool = false) {
        let pts = draft, hits = splineHits
        draft = []
        splineHits = []
        guard pts.count >= (closed ? 3 : 2) else { return }
        let c = construction
        change { d in
            var fit: [Int] = []
            for (k, q) in pts.enumerated() {
                let existing = k < hits.count ? hits[k] : nil
                if let existing, d.points.indices.contains(existing) { fit.append(existing) } else { fit.append(d.addPoint(q)) }
            }
            d.entities.append(.spline(fit, closed: closed, construction: c))
        }
    }

    private func commitTwoPoint(_ a: SIMD2<Double>, _ b: SIMD2<Double>, hitFirst: Int?, hitSecond: Int?) {
        let c = construction
        change { d in
            switch tool {
            case .rectangle, .centerRectangle:
                let lo: SIMD2<Double>, hi: SIMD2<Double>
                if tool == .rectangle {
                    lo = simd_min(a, b); hi = simd_max(a, b)
                } else {
                    let h = simd_abs(b - a)
                    lo = a - h; hi = a + h
                }
                guard hi.x - lo.x > 1e-6, hi.y - lo.y > 1e-6 else { return }
                let p0 = d.addPoint(lo), p1 = d.addPoint(SIMD2(hi.x, lo.y)), p2 = d.addPoint(hi), p3 = d.addPoint(SIMD2(lo.x, hi.y))
                let base = d.entities.count
                d.entities += [.line(p0, p1, construction: c), .line(p1, p2, construction: c),
                               .line(p2, p3, construction: c), .line(p3, p0, construction: c)]
                d.constraints += [SketchConstraint(kind: .horizontal, line: base), SketchConstraint(kind: .vertical, line: base + 1),
                                  SketchConstraint(kind: .horizontal, line: base + 2), SketchConstraint(kind: .vertical, line: base + 3)]
                // Width and height, shown and editable at once, unless
                // automatic constraints are turned off.
                if !c && autoConstrain {
                    d.constraints += [SketchConstraint(kind: .distance, p: p0, q: p1, value: hi.x - lo.x),
                                      SketchConstraint(kind: .distance, p: p1, q: p2, value: hi.y - lo.y)]
                }
                if tool == .centerRectangle {
                    let center = pointIndex(&d, at: a, existing: hitFirst)
                    d.entities.append(.line(p0, p2, construction: true))
                    d.constraints.append(SketchConstraint(kind: .midpoint, p: center, line: d.entities.count - 1))
                } else if let h = hitFirst {
                    // Started on an existing point: keep the corner on it.
                    let corner = [p0, p1, p2, p3].min { simd_length(d.points[$0].v - a) < simd_length(d.points[$1].v - a) }!
                    d.constraints.append(SketchConstraint(kind: .coincident, p: corner, q: h))
                }
            case .circle:
                let center = pointIndex(&d, at: a, existing: hitFirst)
                let r = simd_length(b - a)
                d.entities.append(.circle(center, radius: r, construction: c))
                // Its size, shown and editable at once: tap the dimension to type a diameter.
                if !c && autoConstrain { d.constraints.append(SketchConstraint(kind: .diameter, circle: d.entities.count - 1, value: r * 2)) }
            case .polygon:
                let n = max(3, min(polygonSides, 64))
                let center = pointIndex(&d, at: a, existing: hitFirst)
                let r = simd_length(b - a)
                let a0 = atan2(b.y - a.y, b.x - a.x)
                let pts = (0..<n).map { k in d.addPoint(a + SIMD2(cos(a0 + Double(k) * 2 * .pi / Double(n)), sin(a0 + Double(k) * 2 * .pi / Double(n))) * r) }
                d.entities.append(.circle(center, radius: r, construction: true))
                let circle = d.entities.count - 1
                let first = d.entities.count
                for k in 0..<n { d.entities.append(.line(pts[k], pts[(k + 1) % n], construction: c)) }
                for k in 0..<n { d.constraints.append(SketchConstraint(kind: .pointOnCircle, p: pts[k], circle: circle)) }
                for k in 1..<n { d.constraints.append(SketchConstraint(kind: .equal, a: first, b: first + k)) }
            default: break
            }
        }
    }

    private func commitThreePoint(_ p0: SIMD2<Double>, _ p1: SIMD2<Double>, _ p2: SIMD2<Double>, hits: [Int?]) {
        let c = construction
        change { d in
            switch tool {
            case .arc:
                // Centre, start, then the end's direction.
                let r = simd_length(p1 - p0)
                guard r > 1e-6 else { return }
                let dir = p2 - p0
                guard simd_length(dir) > 1e-9 else { return }
                let end = p0 + simd_normalize(dir) * r
                let ci = pointIndex(&d, at: p0, existing: hits[0])
                let si = pointIndex(&d, at: p1, existing: hits[1])
                let ei = d.addPoint(end)
                d.entities.append(.arc(ci, si, ei, construction: c))
            case .arc3:
                // Start, end, and a point the arc passes through.
                guard let center = circumcenter(p0, p1, p2) else { return }
                let ci = d.addPoint(center)
                let si = pointIndex(&d, at: p0, existing: hits[0])
                let ei = pointIndex(&d, at: p1, existing: hits[1])
                // Counter-clockwise from start to end must pass the third point.
                if angleWithin(p2 - center, from: p0 - center, to: p1 - center) {
                    d.entities.append(.arc(ci, si, ei, construction: c))
                } else {
                    d.entities.append(.arc(ci, ei, si, construction: c))
                }
            case .slot:
                let axis = p1 - p0
                let len = simd_length(axis)
                guard len > 1e-6 else { return }
                let u = axis / len
                let n = SIMD2(-u.y, u.x)
                let r = max(abs(simd_dot(p2 - p0, n)), 1e-3)
                let c1 = pointIndex(&d, at: p0, existing: hits[0]), c2 = pointIndex(&d, at: p1, existing: hits[1])
                let a = d.addPoint(p0 + n * r), b = d.addPoint(p1 + n * r), e = d.addPoint(p1 - n * r), f = d.addPoint(p0 - n * r)
                let base = d.entities.count
                d.entities += [.line(b, a, construction: c), .arc(c1, a, f, construction: c),
                               .line(f, e, construction: c), .arc(c2, e, b, construction: c)]
                d.constraints += [
                    SketchConstraint(kind: .tangent, a: base, b: base + 1), SketchConstraint(kind: .tangent, a: base, b: base + 3),
                    SketchConstraint(kind: .tangent, a: base + 2, b: base + 1), SketchConstraint(kind: .tangent, a: base + 2, b: base + 3),
                    SketchConstraint(kind: .equal, a: base + 1, b: base + 3),
                ]
            default: break
            }
        }
    }

    // MARK: - Selecting, dragging, deleting

    func select(at p: SIMD2<Double>, tol: Double, extend: Bool) -> SketchItem? {
        let item: SketchItem?
        if let i = nearestPoint(to: p, within: tol) {
            item = .point(i)
        } else if let e = nearestEntity(to: p, within: tol) {
            item = .entity(e)
        } else {
            item = nil
        }
        if let item {
            if extend {
                if selection.contains(item) { selection.remove(item) } else { selection.insert(item) }
            } else {
                selection = [item]
            }
        } else if !extend {
            selection = []
        }
        return item
    }

    func beginDrag() { dragStart = data }

    /// Moves a point under the finger; other geometry gives way.
    func drag(point i: Int, to p: SIMD2<Double>) {
        guard i != 0, data.points.indices.contains(i) else { return }
        resolve(drag: (i, p))
    }

    /// Changes a circle's radius by dragging its rim, when no dimension holds it.
    func drag(circle e: Int, to p: SIMD2<Double>) {
        guard data.entities.indices.contains(e), data.entities[e].kind == .circle, let c = point(data.entities[e].center) else { return }
        let held = data.constraints.contains { ($0.kind == .radius || $0.kind == .diameter) && $0.circle == e }
        guard !held else { return }
        data.entities[e].radius = max(simd_length(p - c), 1e-3)
        resolve()
    }

    func endDrag() {
        guard let start = dragStart else { return }
        dragStart = nil
        if start != data {
            undoStack.append(start)
            redoStack.removeAll()
        }
    }

    func deleteSelection() {
        let entities = Set(selection.compactMap { item -> Int? in
            guard case .entity(let e) = item else { return nil }
            return e
        })
        let points = Set(selection.compactMap { item -> Int? in
            guard case .point(let p) = item else { return nil }
            return p
        })
        let constraints = Set(selection.compactMap { item -> Int? in
            guard case .constraint(let c) = item else { return nil }
            return c
        })
        guard !entities.isEmpty || !points.isEmpty || !constraints.isEmpty else { return }
        change { d in
            // Curves that use a deleted point go too.
            var drop = entities
            for (i, e) in d.entities.enumerated() where !Set(e.points).isDisjoint(with: points) { drop.insert(i) }
            d.constraints = d.constraints.enumerated().filter { !constraints.contains($0.offset) }.map(\.element)
            d.remove(entities: drop, points: points)
        }
        selection = []
    }

    func toggleConstruction() {
        let entities = selection.compactMap { item -> Int? in
            guard case .entity(let e) = item else { return nil }
            return e
        }
        guard !entities.isEmpty else { construction.toggle(); return }
        change { d in
            for e in entities where d.entities.indices.contains(e) { d.entities[e].construction.toggle() }
        }
    }

    // MARK: - Constraint and dimension tools

    private func kindOf(_ item: SketchItem) -> SketchEntity.Kind? {
        if case .entity(let e) = item, data.entities.indices.contains(e) { return data.entities[e].kind }
        return nil
    }

    /// A tap with a constraint or dimension tool.
    func pick(at p: SIMD2<Double>, tol: Double) {
        if tool.isModify { modify(at: p, tol: tol); return }
        let item: SketchItem
        if let i = nearestPoint(to: p, within: tol) {
            item = .point(i)
        } else if let e = nearestEntity(to: p, within: tol) {
            item = .entity(e)
        } else {
            picked = []
            return
        }
        if !picked.contains(item) { picked.append(item) }
        if tool == .dimension { tryDimension(at: p) } else { tryConstraint() }
    }

    private func tryConstraint() {
        let pts = picked.compactMap { item -> Int? in
            guard case .point(let i) = item else { return nil }
            return i
        }
        let ents = picked.compactMap { item -> Int? in
            guard case .entity(let e) = item else { return nil }
            return e
        }
        let lines = ents.filter { data.entities[$0].kind == .line }
        let rounds = ents.filter { data.entities[$0].kind == .circle || data.entities[$0].kind == .arc }
        var made: SketchConstraint?
        var needMore = true
        switch tool {
        case .horizontal, .vertical:
            if let l = lines.first, pts.isEmpty {
                made = SketchConstraint(kind: tool == .horizontal ? .horizontal : .vertical, line: l)
            } else if pts.count == 2 {
                made = SketchConstraint(kind: tool == .horizontal ? .horizontalPoints : .verticalPoints, p: pts[0], q: pts[1])
            }
        case .coincident:
            if pts.count == 2 {
                made = SketchConstraint(kind: .coincident, p: pts[0], q: pts[1])
            } else if pts.count == 1, let l = lines.first {
                made = SketchConstraint(kind: .pointOnLine, p: pts[0], line: l)
            } else if pts.count == 1, let c = rounds.first {
                made = SketchConstraint(kind: .pointOnCircle, p: pts[0], circle: c)
            }
        case .parallel, .perpendicular:
            if lines.count == 2 {
                made = SketchConstraint(kind: tool == .parallel ? .parallel : .perpendicular, a: lines[0], b: lines[1])
            }
        case .tangent:
            if ents.count == 2, !rounds.isEmpty { made = SketchConstraint(kind: .tangent, a: ents[0], b: ents[1]) }
        case .equal:
            if lines.count == 2 { made = SketchConstraint(kind: .equal, a: lines[0], b: lines[1]) }
            else if rounds.count == 2 { made = SketchConstraint(kind: .equal, a: rounds[0], b: rounds[1]) }
        case .concentric:
            if rounds.count == 2 { made = SketchConstraint(kind: .concentric, a: rounds[0], b: rounds[1]) }
        case .midpoint:
            if pts.count == 1, let l = lines.first { made = SketchConstraint(kind: .midpoint, p: pts[0], line: l) }
        case .symmetric:
            if pts.count == 2, let l = lines.first { made = SketchConstraint(kind: .symmetric, p: pts[0], q: pts[1], line: l) }
        case .fix:
            if let i = pts.first, let q = point(i) {
                made = SketchConstraint(kind: .fixed, p: i, x: q.x, y: q.y)
            } else if !ents.isEmpty {
                // Fix every point of the curve.
                let all = ents.flatMap { data.entities[$0].points }
                change { d in
                    for i in Set(all) { d.constraints.append(SketchConstraint(kind: .fixed, p: i, x: d.points[i].x, y: d.points[i].y)) }
                }
                picked = []
                return
            }
        default:
            needMore = false
        }
        if let made {
            change { $0.constraints.append(made) }
            picked = []
        } else if picked.count >= 3 || !needMore {
            picked = []
            status = "Those can't take a \(tool.title.lowercased()) constraint"
            Task { try? await Task.sleep(for: .seconds(2)); self.status = nil }
        }
    }

    private func tryDimension(at tap: SIMD2<Double>) {
        let pts = picked.compactMap { item -> Int? in
            guard case .point(let i) = item else { return nil }
            return i
        }
        let ents = picked.compactMap { item -> Int? in
            guard case .entity(let e) = item else { return nil }
            return e
        }
        var made: SketchConstraint?
        if picked.count == 1, let e = ents.first {
            let ent = data.entities[e]
            switch ent.kind {
            case .line:
                if let a = point(ent.a), let b = point(ent.b) { made = SketchConstraint(kind: .length, line: e, value: simd_length(b - a)) }
            case .circle:
                made = SketchConstraint(kind: .diameter, circle: e, value: (ent.radius ?? 1) * 2)
            case .arc:
                if let c = point(ent.center), let s = point(ent.start) { made = SketchConstraint(kind: .radius, circle: e, value: simd_length(s - c)) }
            case .spline:
                // A spline is shaped by its fit points; dimension those instead.
                made = nil
            }
            // A single line waits a moment for a second pick (angle or distance);
            // circles and arcs are done at once.
            if ent.kind == .line {
                pendingLength = made
                return
            }
        } else if pts.count == 2, let a = point(pts[0]), let b = point(pts[1]) {
            made = SketchConstraint(kind: .distance, p: pts[0], q: pts[1], value: simd_length(b - a))
        } else if ents.count == 2, data.entities[ents[0]].kind == .line, data.entities[ents[1]].kind == .line {
            let l0 = data.entities[ents[0]], l1 = data.entities[ents[1]]
            if let a0 = point(l0.a), let b0 = point(l0.b), let a1 = point(l1.a), let b1 = point(l1.b) {
                let u = simd_normalize(b0 - a0), v = simd_normalize(b1 - a1)
                let cross = u.x * v.y - u.y * v.x
                if abs(cross) < 1e-6 {
                    let n = SIMD2(-u.y, u.x)
                    made = SketchConstraint(kind: .pointLineDistance, p: l1.a, line: ents[0], value: abs(simd_dot(a1 - a0, n)))
                } else {
                    var ang = atan2(cross, simd_dot(u, v))
                    if ang < 0 { ang += 2 * .pi }
                    made = SketchConstraint(kind: .angle, a: ents[0], b: ents[1], value: ang)
                }
            }
        } else if pts.count == 1, let e = ents.first {
            let ent = data.entities[e]
            if ent.kind == .line, let q = point(pts[0]), let a = point(ent.a), let b = point(ent.b) {
                let u = simd_normalize(b - a)
                made = SketchConstraint(kind: .pointLineDistance, p: pts[0], line: e, value: abs(simd_dot(q - a, SIMD2(-u.y, u.x))))
            } else if let c = point(ent.center), let q = point(pts[0]) {
                made = SketchConstraint(kind: .distance, p: pts[0], q: ent.center, value: simd_length(q - c))
                _ = c
            }
        }
        if let made {
            pendingLength = nil
            add(dimension: made)
        } else if picked.count >= 2 {
            picked = []
            pendingLength = nil
        }
    }

    /// A line's length waiting to see whether a second pick follows.
    private(set) var pendingLength: SketchConstraint?

    /// Places a waiting length dimension (after a pause, or on Done).
    func commitPendingDimension() {
        guard let p = pendingLength else { return }
        pendingLength = nil
        add(dimension: p)
    }

    private func add(dimension c: SketchConstraint) {
        change { $0.constraints.append(c) }
        picked = []
        editingDimension = data.constraints.count - 1
        // A dimension that over-constrains shows red; it stays so the person can fix it.
    }

    func setDimension(_ index: Int, value: Double, expression: String? = nil) {
        guard data.constraints.indices.contains(index), data.constraints[index].kind.isDimension, value.isFinite else { return }
        let kind = data.constraints[index].kind
        guard kind == .angle || value > 0 || kind == .horizontalDistance || kind == .verticalDistance else { return }
        change { d in
            d.constraints[index].value = value
            d.constraints[index].expression = expression
        }
    }

    /// Works out dimensions that use parameters again.
    private func refreshExpressions() {
        var next = data
        var changed = false
        for (i, c) in next.constraints.enumerated() {
            guard let e = c.expression, var v = try? ValueParser.evaluate(e, variables: variables) else { continue }
            if c.kind == .angle { v *= .pi / 180 }
            if c.value != v { next.constraints[i].value = v; changed = true }
        }
        guard changed else { return }
        data = next
        resolve()
    }

    func deleteConstraint(_ index: Int) {
        guard data.constraints.indices.contains(index) else { return }
        change { $0.constraints.remove(at: index) }
        selection = []
    }
}

// MARK: - Geometry helpers

func segmentDistance(_ p: SIMD2<Double>, _ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double {
    let ab = b - a
    let len2 = simd_length_squared(ab)
    guard len2 > 1e-18 else { return simd_length(p - a) }
    let t = max(0, min(1, simd_dot(p - a, ab) / len2))
    return simd_length(p - (a + ab * t))
}

/// Whether direction `v` lies counter-clockwise between `from` and `to`.
func angleWithin(_ v: SIMD2<Double>, from: SIMD2<Double>, to: SIMD2<Double>) -> Bool {
    let a0 = atan2(from.y, from.x)
    var a1 = atan2(to.y, to.x) - a0
    var a = atan2(v.y, v.x) - a0
    while a1 <= 0 { a1 += 2 * .pi }
    while a < 0 { a += 2 * .pi }
    return a <= a1
}

func circumcenter(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ c: SIMD2<Double>) -> SIMD2<Double>? {
    let d = 2 * (a.x * (b.y - c.y) + b.x * (c.y - a.y) + c.x * (a.y - b.y))
    guard abs(d) > 1e-12 else { return nil }
    let a2 = simd_length_squared(a), b2 = simd_length_squared(b), c2 = simd_length_squared(c)
    return SIMD2((a2 * (b.y - c.y) + b2 * (c.y - a.y) + c2 * (a.y - b.y)) / d,
                 (a2 * (c.x - b.x) + b2 * (a.x - c.x) + c2 * (b.x - a.x)) / d)
}
