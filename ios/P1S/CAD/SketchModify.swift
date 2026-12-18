import Foundation
import simd

// Sketch modify tools: trim, offset, fillet, mirror and project. Each one is
// a single undo step, and each leaves constraints behind so the result keeps
// following the geometry it was made from.

/// A sketch curve as plain geometry, for intersections.
enum SketchCurve {
    case segment(SIMD2<Double>, SIMD2<Double>)
    case circle(SIMD2<Double>, Double)
    /// Centre, radius, start angle and counter-clockwise sweep.
    case arc(SIMD2<Double>, Double, Double, Double)
}

private let tau = 2 * Double.pi

private func wrap(_ a: Double) -> Double {
    let r = a.truncatingRemainder(dividingBy: tau)
    return r < 0 ? r + tau : r
}

private func cross2(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double { a.x * b.y - a.y * b.x }

private func leftNormal(_ d: SIMD2<Double>) -> SIMD2<Double> {
    let n = SIMD2(-d.y, d.x)
    let l = simd_length(n)
    return l > 1e-12 ? n / l : SIMD2(0, 0)
}

/// Where two infinite lines meet, if they aren't parallel.
private func lineIntersection(_ p: SIMD2<Double>, _ d: SIMD2<Double>, _ q: SIMD2<Double>, _ e: SIMD2<Double>) -> SIMD2<Double>? {
    let den = cross2(d, e)
    guard abs(den) > 1e-12 * max(simd_length_squared(d) * simd_length_squared(e), 1e-30) else { return nil }
    let t = cross2(q - p, e) / den
    return p + d * t
}

extension SketchCurve {
    /// Where this curve's underlying line or circle meets the other's.
    func rawIntersections(_ o: SketchCurve) -> [SIMD2<Double>] {
        switch (self.carrier, o.carrier) {
        case let (.line(p, d), .line(q, e)):
            return lineIntersection(p, d, q, e).map { [$0] } ?? []
        case let (.line(p, d), .round(c, r)), let (.round(c, r), .line(p, d)):
            let f = p - c
            let a = simd_dot(d, d)
            let b = 2 * simd_dot(f, d)
            let k = simd_dot(f, f) - r * r
            let disc = b * b - 4 * a * k
            guard a > 1e-18, disc >= -1e-12 * max(b * b, 1) else { return [] }
            let s = sqrt(max(disc, 0))
            if s < 1e-12 { return [p + d * (-b / (2 * a))] }
            return [p + d * ((-b - s) / (2 * a)), p + d * ((-b + s) / (2 * a))]
        case let (.round(c1, r1), .round(c2, r2)):
            let v = c2 - c1
            let dist = simd_length(v)
            guard dist > 1e-12, dist <= r1 + r2 + 1e-9, dist >= abs(r1 - r2) - 1e-9 else { return [] }
            let a = (r1 * r1 - r2 * r2 + dist * dist) / (2 * dist)
            let h = sqrt(max(r1 * r1 - a * a, 0))
            let m = c1 + v * (a / dist)
            let n = SIMD2(-v.y, v.x) / dist
            if h < 1e-12 { return [m] }
            return [m + n * h, m - n * h]
        }
    }

    private enum Carrier {
        case line(SIMD2<Double>, SIMD2<Double>)
        case round(SIMD2<Double>, Double)
    }

    private var carrier: Carrier {
        switch self {
        case let .segment(a, b): .line(a, b - a)
        case let .circle(c, r): .round(c, r)
        case let .arc(c, r, _, _): .round(c, r)
        }
    }

    /// The position of `p` along the curve: a 0...1 fraction on a segment,
    /// radians from the start on an arc, radians from +x on a circle. Nil when
    /// `p` lies off the curve's extent (with `slack`).
    func parameter(of p: SIMD2<Double>, slack: Double = 1e-7) -> Double? {
        switch self {
        case let .segment(a, b):
            let d = b - a
            let l2 = simd_length_squared(d)
            guard l2 > 1e-18 else { return nil }
            let t = simd_dot(p - a, d) / l2
            let tolT = slack / sqrt(l2)
            return t >= -tolT && t <= 1 + tolT ? min(max(t, 0), 1) : nil
        case let .circle(c, _):
            return wrap(atan2(p.y - c.y, p.x - c.x))
        case let .arc(c, r, a0, sweep):
            let ang = wrap(atan2(p.y - c.y, p.x - c.x) - a0)
            let tolA = slack / max(r, 1e-9)
            if ang <= sweep + tolA { return min(ang, sweep) }
            if ang >= tau - tolA { return 0 }
            return nil
        }
    }

    /// The parameter where the curve ends (1 for a segment, the sweep for an arc).
    var span: Double {
        switch self {
        case .segment: 1
        case .circle: tau
        case let .arc(_, _, _, sweep): sweep
        }
    }
}

extension SketchEditorModel {
    func curve(_ i: Int) -> SketchCurve? {
        guard data.entities.indices.contains(i) else { return nil }
        let e = data.entities[i]
        switch e.kind {
        case .line:
            guard let a = point(e.a), let b = point(e.b) else { return nil }
            return .segment(a, b)
        case .circle:
            guard let c = point(e.center), let r = e.radius else { return nil }
            return .circle(c, r)
        case .arc:
            guard let c = point(e.center), let s = point(e.start), let t = point(e.end) else { return nil }
            let a0 = atan2(s.y - c.y, s.x - c.x)
            var sweep = wrap(atan2(t.y - c.y, t.x - c.x) - a0)
            if sweep < 1e-9 { sweep = tau }
            return .arc(c, simd_length(s - c), a0, sweep)
        case .spline:
            // Trim, extend and offset work on lines and arcs only.
            return nil
        }
    }

    /// Where curve `i` meets every other curve, ordered along `i`, leaving out
    /// meetings at its own two ends.
    func cuts(on i: Int) -> [(t: Double, p: SIMD2<Double>, by: Int)] {
        guard let c = curve(i) else { return [] }
        var out: [(t: Double, p: SIMD2<Double>, by: Int)] = []
        for j in data.entities.indices where j != i {
            guard let o = curve(j) else { continue }
            for p in c.rawIntersections(o) {
                guard o.parameter(of: p) != nil, let t = c.parameter(of: p) else { continue }
                if case .circle = c {} else {
                    let edge = c.span * 1e-6 + 1e-9
                    if t < edge || t > c.span - edge { continue }
                }
                if out.contains(where: { simd_length($0.p - p) < 1e-7 }) { continue }
                out.append((t, p, j))
            }
        }
        return out.sorted { $0.t < $1.t }
    }

    fileprivate func flash(_ message: String) {
        status = message
        Task { try? await Task.sleep(for: .seconds(2.5)); if self.status == message { self.status = nil } }
    }

    /// A tap with one of the modify tools.
    func modify(at p: SIMD2<Double>, tol: Double) {
        switch tool {
        case .trim: trim(at: p, tol: tol)
        case .offset: offset(at: p, tol: tol)
        case .fillet: fillet(at: p, tol: tol)
        case .mirror: mirror(at: p, tol: tol)
        case .project: project(at: p, tol: tol)
        default: break
        }
    }

    /// Keeps a new point on the curve that cut it, so the trim follows edits.
    private func pin(_ d: inout SketchData, point: Int, on by: Int) {
        guard d.entities.indices.contains(by) else { return }
        if d.entities[by].kind == .line {
            d.constraints.append(SketchConstraint(kind: .pointOnLine, p: point, line: by))
        } else {
            d.constraints.append(SketchConstraint(kind: .pointOnCircle, p: point, circle: by))
        }
    }

    /// Dimensions that would fight a curve whose ends just moved.
    private func dropSizeDimensions(_ d: inout SketchData, on e: Int) {
        d.constraints.removeAll { ($0.kind == .length && $0.line == e) }
    }

    // MARK: - Trim

    func trim(at p: SIMD2<Double>, tol: Double) {
        guard let i = nearestEntity(to: p, within: tol), let c = curve(i) else {
            flash("Tap the piece of a curve to cut away")
            return
        }
        let cs = cuts(on: i)
        let tap: Double
        switch c {
        case .segment, .arc:
            guard let t = c.parameter(of: p, slack: tol) else { return }
            tap = t
        case .circle(let o, _):
            tap = wrap(atan2(p.y - o.y, p.x - o.x))
        }
        let e = data.entities[i]
        switch c {
        case .segment, .arc:
            let lo = cs.last { $0.t < tap }
            let hi = cs.first { $0.t > tap }
            change { d in
                switch (lo, hi) {
                case (nil, nil):
                    d.remove(entities: [i])
                case let (lo?, nil):
                    let n = d.addPoint(lo.p)
                    if e.kind == .line { d.entities[i].b = n } else { d.entities[i].end = n }
                    dropSizeDimensions(&d, on: i)
                    pin(&d, point: n, on: lo.by)
                case let (nil, hi?):
                    let n = d.addPoint(hi.p)
                    if e.kind == .line { d.entities[i].a = n } else { d.entities[i].start = n }
                    dropSizeDimensions(&d, on: i)
                    pin(&d, point: n, on: hi.by)
                case let (lo?, hi?):
                    let n1 = d.addPoint(lo.p)
                    let n2 = d.addPoint(hi.p)
                    dropSizeDimensions(&d, on: i)
                    let other: SketchEntity
                    if e.kind == .line {
                        other = .line(n2, e.b ?? n2, construction: e.construction)
                        d.entities[i].b = n1
                    } else {
                        other = .arc(e.center ?? 0, n2, e.end ?? n2, construction: e.construction)
                        d.entities[i].end = n1
                    }
                    d.entities.append(other)
                    let j = d.entities.count - 1
                    d.constraints.append(SketchConstraint(kind: e.kind == .line ? .collinear : .equal, a: i, b: j))
                    pin(&d, point: n1, on: lo.by)
                    pin(&d, point: n2, on: hi.by)
                }
            }
        case .circle:
            guard cs.count >= 2 else {
                change { $0.remove(entities: [i]) }
                return
            }
            // The cut away piece runs from the last cut behind the tap to the
            // first one ahead of it; what stays is the arc the other way round.
            let ahead = cs.min { wrap($0.t - tap) < wrap($1.t - tap) }!
            let behind = cs.max { wrap($0.t - tap) < wrap($1.t - tap) }!
            change { d in
                let s = d.addPoint(ahead.p)
                let t = d.addPoint(behind.p)
                d.entities[i] = .arc(e.center ?? 0, s, t, construction: e.construction)
                pin(&d, point: s, on: ahead.by)
                pin(&d, point: t, on: behind.by)
            }
        }
        selection = []
    }

    // MARK: - Offset

    /// The connected run of lines and arcs through curve `i`, in order, with
    /// whether each runs start to end. `closed` when it comes back round.
    func chain(through i: Int) -> (items: [(entity: Int, forward: Bool)], closed: Bool) {
        let ents = data.entities
        func ends(_ k: Int) -> (Int, Int)? {
            let e = ents[k]
            switch e.kind {
            case .line: if let a = e.a, let b = e.b { return (a, b) }
            case .arc: if let s = e.start, let t = e.end { return (s, t) }
            case .spline:
                if e.closed != true, let f = e.fit, let s = f.first, let t = f.last, s != t { return (s, t) }
            case .circle: return nil
            }
            return nil
        }
        guard ends(i) != nil else { return ([(i, true)], true) }
        var users: [Int: [Int]] = [:]
        for k in ents.indices where ents[k].construction == ents[i].construction {
            if case let (a, b)? = ends(k) { users[a, default: []].append(k); users[b, default: []].append(k) }
        }
        func next(after k: Int, at point: Int) -> Int? {
            guard let u = users[point], u.count == 2 else { return nil }
            return u.first { $0 != k }
        }
        var items: [(entity: Int, forward: Bool)] = [(i, true)]
        var seen: Set<Int> = [i]
        var cur = i, at = ends(i)!.1
        var closed = false
        while let n = next(after: cur, at: at) {
            if n == i { closed = true; break }
            guard !seen.contains(n), case let (a, b)? = ends(n) else { break }
            let fwd = a == at
            items.append((n, fwd))
            seen.insert(n)
            cur = n
            at = fwd ? b : a
        }
        if !closed {
            cur = i; at = ends(i)!.0
            while let n = next(after: cur, at: at) {
                guard !seen.contains(n), case let (a, b)? = ends(n) else { break }
                let fwd = b == at
                items.insert((n, fwd), at: 0)
                seen.insert(n)
                cur = n
                at = fwd ? a : b
            }
        }
        return (items, closed)
    }

    func offset(at p: SIMD2<Double>, tol: Double) {
        if offsetChain.isEmpty {
            guard let i = nearestEntity(to: p, within: tol) else {
                flash("Tap a curve to offset its chain")
                return
            }
            offsetChain = chain(through: i).items
            picked = offsetChain.map { .entity($0.entity) }
            flash("Now tap the side to offset to")
            return
        }
        let items = offsetChain
        offsetChain = []
        picked = []
        guard offsetDistance > 1e-9, let first = items.first, data.entities.indices.contains(first.entity) else { return }
        let d0 = offsetDistance
        // Single circle: the side is inside or outside.
        if data.entities[first.entity].kind == .circle {
            let e = data.entities[first.entity]
            guard let c = point(e.center), let r = e.radius else { return }
            let r2 = simd_length(p - c) < r ? r - d0 : r + d0
            guard r2 > 1e-6 else { flash("The offset is bigger than the circle"); return }
            change { d in
                d.entities.append(.circle(e.center ?? 0, radius: r2, construction: e.construction))
                let j = d.entities.count - 1
                d.constraints.append(SketchConstraint(kind: .radius, circle: j, value: r2))
            }
            return
        }
        let closed = chain(through: first.entity).closed && items.count > 1

        // Which side: left or right of the tapped curve's direction.
        let tappedIndex = items.indices.min { distance(from: p, toEntity: items[$0].entity) < distance(from: p, toEntity: items[$1].entity) } ?? 0
        let side: Double = {
            let it = items[tappedIndex]
            let e = data.entities[it.entity]
            if e.kind == .line, let a = point(e.a), let b = point(e.b) {
                let dir = it.forward ? b - a : a - b
                let t = simd_dot(p - a, b - a) / max(simd_length_squared(b - a), 1e-18)
                let foot = a + (b - a) * min(max(t, 0), 1)
                return simd_dot(p - foot, leftNormal(dir)) >= 0 ? 1 : -1
            }
            guard let c = point(e.center), let s = point(e.start) else { return 1 }
            let inside = simd_length(p - c) < simd_length(s - c)
            // Going counter-clockwise, left points to the centre.
            return (inside == it.forward) ? 1 : -1
        }()
        let s = side * d0

        // Each curve's offset ends in travel order, plus how to rebuild it.
        struct Piece { var start: SIMD2<Double>; var end: SIMD2<Double>; var line: Bool; var dir: SIMD2<Double> }
        var pieces: [Piece] = []
        for it in items {
            let e = data.entities[it.entity]
            if e.kind == .line, let a = point(e.a), let b = point(e.b) {
                let (u, v) = it.forward ? (a, b) : (b, a)
                let n = leftNormal(v - u) * s
                pieces.append(Piece(start: u + n, end: v + n, line: true, dir: v - u))
            } else if let c = point(e.center), let a = point(e.start), let b = point(e.end) {
                let r = simd_length(a - c)
                let r2 = it.forward ? r - s : r + s
                guard r2 > 1e-6 else { flash("The offset is bigger than an arc's radius"); return }
                let (u, v) = it.forward ? (a, b) : (b, a)
                pieces.append(Piece(start: c + (u - c) / r * r2, end: c + (v - c) / r * r2, line: false, dir: .zero))
            } else {
                return
            }
        }
        // Joints between neighbours: lines meet at their corner, arcs keep their own ends.
        func joint(_ x: Piece, _ y: Piece) -> SIMD2<Double> {
            if x.line && y.line { return lineIntersection(x.end, x.dir, y.start, y.dir) ?? (x.end + y.start) / 2 }
            if !x.line && y.line { return x.end }
            if x.line && !y.line { return y.start }
            return (x.end + y.start) / 2
        }
        let n = pieces.count
        var joints: [SIMD2<Double>] = []  // joints[k] is where piece k starts
        for k in 0..<n {
            if k == 0 {
                joints.append(closed ? joint(pieces[n - 1], pieces[0]) : pieces[0].start)
            } else {
                joints.append(joint(pieces[k - 1], pieces[k]))
            }
        }
        let lastEnd = pieces[n - 1].end
        change { d in
            var ids = joints.map { d.addPoint($0) }
            ids.append(closed ? ids[0] : d.addPoint(lastEnd))
            var dimensioned = false
            for (k, it) in items.enumerated() {
                let e = d.entities[it.entity]
                let u = ids[k], v = ids[k + 1]
                if e.kind == .line {
                    d.entities.append(.line(u, v, construction: e.construction))
                    let j = d.entities.count - 1
                    d.constraints.append(SketchConstraint(kind: .parallel, a: it.entity, b: j))
                    d.constraints.append(SketchConstraint(kind: .pointLineDistance, p: u, line: it.entity, value: d0))
                    dimensioned = true
                } else {
                    let (a, b) = it.forward ? (u, v) : (v, u)
                    d.entities.append(.arc(e.center ?? 0, a, b, construction: e.construction))
                    let j = d.entities.count - 1
                    if !dimensioned, items.count == 1 {
                        let r = simd_length(d.points[a].v - d.points[e.center ?? 0].v)
                        d.constraints.append(SketchConstraint(kind: .radius, circle: j, value: r))
                    }
                }
            }
        }
    }

    // MARK: - Fillet

    func fillet(at p: SIMD2<Double>, tol: Double) {
        guard let corner = nearestPoint(to: p, within: tol * 1.5) else {
            flash("Tap the corner where two lines meet")
            return
        }
        let lines = data.entities.indices.filter {
            data.entities[$0].kind == .line && (data.entities[$0].a == corner || data.entities[$0].b == corner)
        }
        guard lines.count == 2 else {
            flash(lines.count > 2 ? "More than two lines meet there" : "Tap the corner where two lines meet")
            return
        }
        let r = filletRadius
        guard r > 1e-9, let cp = point(corner) else { return }
        func far(_ l: Int) -> Int? { data.entities[l].a == corner ? data.entities[l].b : data.entities[l].a }
        guard let fa = far(lines[0]), let fb = far(lines[1]), let pa = point(fa), let pb = point(fb) else { return }
        let la = simd_length(pa - cp), lb = simd_length(pb - cp)
        guard la > 1e-9, lb > 1e-9 else { return }
        let u1 = (pa - cp) / la, u2 = (pb - cp) / lb
        let cosA = min(max(simd_dot(u1, u2), -1), 1)
        let half = acos(cosA) / 2
        guard half > 1e-4, half < .pi / 2 - 1e-4 else { flash("Those lines are straight through, so there's no corner"); return }
        let t = r / tan(half)
        guard t < la - 1e-6, t < lb - 1e-6 else { flash("The radius is too big for those lines"); return }
        let t1 = cp + u1 * t, t2 = cp + u2 * t
        let center = cp + simd_normalize(u1 + u2) * (r / sin(half))
        let ccw = cross2(t1 - center, t2 - center) > 0
        change { d in
            let n1 = d.addPoint(t1), n2 = d.addPoint(t2), nc = d.addPoint(center)
            for (l, n) in [(lines[0], n1), (lines[1], n2)] {
                if d.entities[l].a == corner { d.entities[l].a = n } else { d.entities[l].b = n }
                dropSizeDimensions(&d, on: l)
            }
            d.entities.append(.arc(nc, ccw ? n1 : n2, ccw ? n2 : n1, construction: d.entities[lines[0]].construction))
            let arc = d.entities.count - 1
            d.constraints.append(SketchConstraint(kind: .tangent, a: lines[0], b: arc))
            d.constraints.append(SketchConstraint(kind: .tangent, a: lines[1], b: arc))
            d.constraints.append(SketchConstraint(kind: .radius, circle: arc, value: r))
            d.remove(entities: [], points: [corner])
        }
        selection = []
    }

    // MARK: - Mirror

    func mirror(at p: SIMD2<Double>, tol: Double) {
        let chosen = selection.compactMap { item -> Int? in
            guard case .entity(let e) = item else { return nil }
            return e
        }
        guard let axis = nearestEntity(to: p, within: tol), data.entities[axis].kind == .line,
              let a = point(data.entities[axis].a), let b = point(data.entities[axis].b), simd_length(b - a) > 1e-9 else {
            flash(chosen.isEmpty ? "Select curves first, then tap the line to mirror across" : "Tap a line to mirror across")
            return
        }
        let source = chosen.filter { $0 != axis && data.entities.indices.contains($0) }
        guard !source.isEmpty else {
            flash("Select curves first, then tap the line to mirror across")
            return
        }
        let u = simd_normalize(b - a)
        change { d in
            var map: [Int: Int] = [:]
            func image(_ i: Int?) -> Int? {
                guard let i, d.points.indices.contains(i) else { return nil }
                if let m = map[i] { return m }
                let q = d.points[i].v
                if abs(cross2(q - a, u)) < 1e-7 { map[i] = i; return i }
                let v = q - a
                let n = d.addPoint(a + u * (2 * simd_dot(v, u)) - v)
                map[i] = n
                d.constraints.append(SketchConstraint(kind: .symmetric, p: i, q: n, line: axis))
                return n
            }
            for i in source {
                let e = d.entities[i]
                switch e.kind {
                case .line:
                    guard let x = image(e.a), let y = image(e.b) else { continue }
                    d.entities.append(.line(x, y, construction: e.construction))
                case .circle:
                    guard let c = image(e.center), let r = e.radius else { continue }
                    d.entities.append(.circle(c, radius: r, construction: e.construction))
                    d.constraints.append(SketchConstraint(kind: .equal, a: i, b: d.entities.count - 1))
                case .arc:
                    // A reflection turns counter-clockwise into clockwise, so the ends swap.
                    guard let c = image(e.center), let s = image(e.start), let t = image(e.end) else { continue }
                    d.entities.append(.arc(c, t, s, construction: e.construction))
                case .spline:
                    var fit: [Int] = []
                    for k in e.fit ?? [] { if let m = image(k) { fit.append(m) } }
                    guard fit.count == e.fit?.count, fit.count >= 2 else { continue }
                    d.entities.append(.spline(fit, closed: e.closed ?? false, construction: e.construction))
                }
            }
        }
        selection = []
    }

    // MARK: - Project

    /// Turns a reference edge from the model into sketch geometry, fixed in place.
    func project(at p: SIMD2<Double>, tol: Double) {
        var best: (Double, Int)?
        for (k, poly) in reference.enumerated() where poly.count >= 2 {
            var dist = Double.infinity
            for j in 1..<poly.count { dist = min(dist, segmentDistance(p, poly[j - 1], poly[j])) }
            if dist <= tol, best == nil || dist < best!.0 { best = (dist, k) }
        }
        guard let k = best?.1 else {
            flash(reference.isEmpty ? "There are no model edges behind this sketch" : "Tap a model edge to bring it in")
            return
        }
        var pts = reference[k]
        let closed = pts.count > 3 && simd_length(pts[0] - pts[pts.count - 1]) < 1e-6
        if closed { pts.removeLast() }
        let scale = pts.reduce(0.0) { max($0, simd_length($1 - pts[0])) }
        let fitTol = max(scale * 1e-3, 1e-4)

        // A circle or arc when every point sits on one circle.
        var fit: (SIMD2<Double>, Double)?
        if pts.count >= 4, let c = circumcenter(pts[0], pts[pts.count / 3], pts[2 * pts.count / 3]) {
            let r = simd_length(pts[0] - c)
            if r < scale * 1e3, pts.allSatisfy({ abs(simd_length($0 - c) - r) < fitTol }) { fit = (c, r) }
        }
        let construction = self.construction
        change { d in
            func fixed(_ q: SIMD2<Double>) -> Int {
                if let existing = d.points.indices.first(where: { simd_length(d.points[$0].v - q) < 1e-7 }) { return existing }
                let i = d.addPoint(q)
                d.constraints.append(SketchConstraint(kind: .fixed, p: i, x: q.x, y: q.y))
                return i
            }
            if case let (c, r)? = fit {
                let ci = fixed(c)
                if closed {
                    d.entities.append(.circle(ci, radius: r, construction: construction))
                    d.constraints.append(SketchConstraint(kind: .radius, circle: d.entities.count - 1, value: r))
                } else {
                    let ccw = cross2(pts[0] - c, pts[1] - c) > 0
                    let s = fixed(pts[0]), t = fixed(pts[pts.count - 1])
                    d.entities.append(.arc(ci, ccw ? s : t, ccw ? t : s, construction: construction))
                }
                return
            }
            // Otherwise straight pieces, dropping points that sit on a straight run.
            var keep: [SIMD2<Double>] = [pts[0]]
            for j in 1..<pts.count {
                let q = pts[j]
                if keep.count >= 2, j < pts.count - 1 || closed {
                    let a = keep[keep.count - 2], b = keep[keep.count - 1]
                    if abs(cross2(simd_normalize(b - a), q - b)) < fitTol, simd_dot(b - a, q - b) > 0 {
                        keep[keep.count - 1] = q
                        continue
                    }
                }
                keep.append(q)
            }
            var ids: [Int] = []
            for q in keep { ids.append(fixed(q)) }
            for j in 1..<ids.count where ids[j] != ids[j - 1] {
                d.entities.append(.line(ids[j - 1], ids[j], construction: construction))
            }
            if closed, let f = ids.first, let l = ids.last, f != l {
                d.entities.append(.line(l, f, construction: construction))
            }
        }
    }
}

// MARK: - Sketch patterns

extension SketchEditorModel {
    private var selectedEntityIndices: [Int] {
        selection.compactMap { item -> Int? in
            guard case .entity(let e) = item, data.entities.indices.contains(e) else { return nil }
            return e
        }.sorted()
    }

    /// The selected point, if one is picked beside the curves: the centre for
    /// a circular pattern.
    var patternCenter: SIMD2<Double> {
        for item in selection {
            if case .point(let i) = item, data.points.indices.contains(i) { return data.points[i].v }
        }
        return data.points.first?.v ?? .zero
    }

    /// `count` copies in all (the original is the first), `step` apart.
    func patternLinear(count: Int, step: SIMD2<Double>) {
        guard count >= 2 else { return }
        copySelection(count: count) { k, p in p + step * Double(k) }
    }

    /// `count` copies in all around `center`, spread over `total` radians
    /// (a full turn spaces them evenly with none on top of the first).
    func patternCircular(count: Int, center: SIMD2<Double>, total: Double) {
        guard count >= 2 else { return }
        let full = abs(abs(total) - 2 * .pi) < 1e-9
        let step = full ? total / Double(count) : total / Double(count - 1)
        copySelection(count: count) { k, p in
            let a = step * Double(k), v = p - center
            return center + SIMD2(v.x * cos(a) - v.y * sin(a), v.x * sin(a) + v.y * cos(a))
        }
    }

    private func copySelection(count: Int, _ place: @escaping (Int, SIMD2<Double>) -> SIMD2<Double>) {
        let source = selectedEntityIndices
        guard !source.isEmpty else {
            flash("Select curves first")
            return
        }
        change { d in
            for k in 1..<count {
                var map: [Int: Int] = [:]
                func copy(_ i: Int?) -> Int? {
                    guard let i, d.points.indices.contains(i) else { return nil }
                    if let m = map[i] { return m }
                    let n = d.addPoint(place(k, d.points[i].v))
                    map[i] = n
                    return n
                }
                for i in source {
                    let e = d.entities[i]
                    var c = e
                    c.a = copy(e.a); c.b = copy(e.b); c.center = copy(e.center); c.start = copy(e.start); c.end = copy(e.end)
                    if let fit = e.fit {
                        var out: [Int] = []
                        for f in fit { if let m = copy(f) { out.append(m) } }
                        c.fit = out
                    }
                    d.entities.append(c)
                    if e.kind == .circle || e.kind == .arc {
                        d.constraints.append(SketchConstraint(kind: .equal, a: i, b: d.entities.count - 1))
                    }
                }
            }
        }
    }
}
