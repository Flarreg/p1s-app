import Foundation
import simd

// Sheet metal: a flat plate from a sketch region with flanges bent up or
// down along its straight outer edges, and the flat pattern it unfolds to.
// The bends are built from the same numbers the flat pattern uses (bend
// radius, K-factor, angle), so the fold and the blank always agree.

/// A flange along one straight edge of the base plate.
struct SheetFlange: Codable, Equatable, Identifiable {
    var id = UUID()
    /// The middle of the edge it stands on, in sketch coordinates; the edge
    /// is found again by this point after the sketch changes.
    var at: SIMD2<Double>
    /// The straight part past the bend.
    var length: Double = 10
    /// Degrees from flat; 90 is a right-angle flange.
    var angle: Double = 90
    var down = false
    /// Left clear at each end of the edge, so neighbouring flanges don't touch.
    var inset: Double = 0
}

struct SheetMetalFeature: Codable, Equatable {
    var profile: ProfileRef
    var thickness: Double = 1.5
    /// Inside radius of every bend.
    var bendRadius: Double = 1.5
    /// Where the neutral line sits through the thickness, 0 (inside) to 1
    /// (outside). 0.44 suits mild steel bent in air; aluminium is about 0.4.
    var kFactor: Double = 0.44
    var flanges: [SheetFlange] = []
    var flip = false
    /// Show the unfolded blank instead of the folded part.
    var flat = false
}

/// A straight outer edge of a plate, with the side that faces out.
struct SheetEdge: Equatable {
    var a: SIMD2<Double>
    var b: SIMD2<Double>
    var out: SIMD2<Double>
    var length: Double { simd_length(b - a) }
    var mid: SIMD2<Double> { (a + b) / 2 }
}

enum SheetMetal {
    /// The straight edges of a region's outline, each with its outward side.
    static func edges(of region: SketchRegion) -> [SheetEdge] {
        var list: [SheetEdge] = []
        for seg in region.outer.segments where seg.kind == .line {
            guard let a = seg.a, let b = seg.b, a.count >= 2, b.count >= 2 else { continue }
            let pa = SIMD2(a[0], a[1]), pb = SIMD2(b[0], b[1])
            let d = pb - pa
            let len = simd_length(d)
            guard len > 1e-6 else { continue }
            var out = SIMD2(d.y, -d.x) / len
            let probe = min(len * 1e-3, 0.01)
            if region.contains((pa + pb) / 2 + out * probe) { out = -out }
            list.append(SheetEdge(a: pa, b: pb, out: out))
        }
        return list
    }

    /// The edge a flange stands on: the one whose middle is nearest its point.
    static func edge(for flange: SheetFlange, in edges: [SheetEdge]) -> SheetEdge? {
        guard let best = edges.min(by: { distance(flange.at, $0) < distance(flange.at, $1) }) else { return nil }
        return distance(flange.at, best) <= max(best.length * 0.25, 1) ? best : nil
    }

    private static func distance(_ p: SIMD2<Double>, _ e: SheetEdge) -> Double {
        let d = e.b - e.a
        let t = min(max(simd_dot(p - e.a, d) / max(simd_dot(d, d), 1e-12), 0), 1)
        return simd_length(p - (e.a + d * t))
    }

    /// Flat length of a bend along the neutral line.
    static func bendAllowance(_ m: SheetMetalFeature, angle: Double) -> Double {
        let k = min(max(m.kFactor, 0), 1)
        return abs(angle) * .pi / 180 * (max(m.bendRadius, 0) + k * max(m.thickness, 0))
    }

    /// The part of an edge a flange uses, after its insets.
    static func span(_ e: SheetEdge, inset: Double) -> (a: SIMD2<Double>, b: SIMD2<Double>)? {
        let len = e.length
        let i = min(max(inset, 0), len / 2 - 1e-3)
        guard len - 2 * i > 1e-3 else { return nil }
        let u = (e.b - e.a) / len
        return (e.a + u * i, e.b - u * i)
    }

    /// The region a feature uses: the first one under its picked points.
    static func region(_ m: SheetMetalFeature, in regions: [SketchRegion]) -> SketchRegion? {
        guard let p = m.profile.points.first else { return nil }
        return regions.first { $0.contains(p) }
    }

    /// The flat blank as lines and arcs, plus the bend lines, in sketch
    /// coordinates.
    static func flatPattern(_ m: SheetMetalFeature, region: SketchRegion) -> (outline: [FlatItem], bends: [FlatItem]) {
        let edges = edges(of: region)
        var flanged: [(edge: SheetEdge, flange: SheetFlange)] = []
        for f in m.flanges { if let e = edge(for: f, in: edges) { flanged.append((e, f)) } }
        var outline: [FlatItem] = []
        var bends: [FlatItem] = []
        func same(_ e: SheetEdge, _ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Bool {
            (simd_length(e.a - a) < 1e-6 && simd_length(e.b - b) < 1e-6) || (simd_length(e.a - b) < 1e-6 && simd_length(e.b - a) < 1e-6)
        }
        func items(_ loop: ProfileLoop, outer: Bool) {
            for seg in loop.segments {
                switch seg.kind {
                case .line:
                    guard let a = seg.a, let b = seg.b, a.count >= 2, b.count >= 2 else { continue }
                    let pa = SIMD2(a[0], a[1]), pb = SIMD2(b[0], b[1])
                    if outer, let hit = flanged.first(where: { same($0.edge, pa, pb) }),
                       case let (sa, sb)? = span(hit.edge, inset: hit.flange.inset) {
                        let e = hit.edge
                        let depth = bendAllowance(m, angle: hit.flange.angle) + max(hit.flange.length, 0)
                        let ba = bendAllowance(m, angle: hit.flange.angle)
                        if simd_length(sa - e.a) > 1e-6 { outline.append(.line(e.a, sa)) }
                        if simd_length(e.b - sb) > 1e-6 { outline.append(.line(sb, e.b)) }
                        outline.append(.line(sa, sa + e.out * depth))
                        outline.append(.line(sa + e.out * depth, sb + e.out * depth))
                        outline.append(.line(sb + e.out * depth, sb))
                        bends.append(.line(sa, sb))
                        bends.append(.line(sa + e.out * ba, sb + e.out * ba))
                    } else {
                        outline.append(.line(pa, pb))
                    }
                case .arc:
                    guard let c = seg.center, c.count >= 2 else { continue }
                    outline.append(.arc(SIMD2(c[0], c[1]), seg.radius ?? 0, seg.start ?? 0, seg.sweep ?? 0))
                case .circle:
                    guard let c = seg.center, c.count >= 2 else { continue }
                    outline.append(.circle(SIMD2(c[0], c[1]), seg.radius ?? 0))
                case .spline:
                    let pts = seg.splinePoints
                    for i in pts.indices.dropFirst() { outline.append(.line(pts[i - 1], pts[i])) }
                }
            }
        }
        items(region.outer, outer: true)
        for h in region.holes { items(h, outer: false) }
        return (outline, bends)
    }

    /// The blank's overall size.
    static func flatSize(_ items: [FlatItem]) -> SIMD2<Double>? {
        var lo = SIMD2(Double.infinity, .infinity), hi = -lo
        for item in items {
            for p in item.extremePoints { lo = simd_min(lo, p); hi = simd_max(hi, p) }
        }
        return lo.x.isFinite ? hi - lo : nil
    }

    /// The flat pattern as an R12 DXF: OUTLINE for cutting, BEND for the bend lines.
    static func dxf(_ m: SheetMetalFeature, region: SketchRegion) -> String {
        let (outline, bends) = flatPattern(m, region: region)
        var out = "0\nSECTION\n2\nTABLES\n0\nTABLE\n2\nLAYER\n70\n2\n"
        out += "0\nLAYER\n2\nOUTLINE\n70\n0\n62\n7\n6\nCONTINUOUS\n"
        out += "0\nLAYER\n2\nBEND\n70\n0\n62\n1\n6\nDASHED\n"
        out += "0\nENDTAB\n0\nENDSEC\n0\nSECTION\n2\nENTITIES\n"
        func n(_ v: Double) -> String { String(format: "%.6f", v) }
        for (items, layer) in [(outline, "OUTLINE"), (bends, "BEND")] {
            for item in items {
                switch item {
                case .line(let a, let b):
                    out += "0\nLINE\n8\n\(layer)\n10\n\(n(a.x))\n20\n\(n(a.y))\n30\n0\n11\n\(n(b.x))\n21\n\(n(b.y))\n31\n0\n"
                case .arc(let c, let r, let start, let sweep):
                    var s0 = start, s1 = start + sweep
                    if sweep < 0 { swap(&s0, &s1) }
                    out += "0\nARC\n8\n\(layer)\n10\n\(n(c.x))\n20\n\(n(c.y))\n30\n0\n40\n\(n(r))\n50\n\(n(s0 * 180 / .pi))\n51\n\(n(s1 * 180 / .pi))\n"
                case .circle(let c, let r):
                    out += "0\nCIRCLE\n8\n\(layer)\n10\n\(n(c.x))\n20\n\(n(c.y))\n30\n0\n40\n\(n(r))\n"
                }
            }
        }
        out += "0\nENDSEC\n0\nEOF\n"
        return out
    }
}

/// A curve of a flat pattern, in sketch coordinates. Angles are radians.
enum FlatItem: Equatable {
    case line(SIMD2<Double>, SIMD2<Double>)
    case arc(SIMD2<Double>, Double, Double, Double)
    case circle(SIMD2<Double>, Double)

    var segment: CadSegment {
        switch self {
        case .line(let a, let b): .line(a, b)
        case .arc(let c, let r, let s, let w): .arc(center: c, radius: r, start: s, sweep: w)
        case .circle(let c, let r): .circle(center: c, radius: r)
        }
    }

    /// Points that bound the curve: ends, plus quadrant points an arc passes.
    var extremePoints: [SIMD2<Double>] {
        switch self {
        case .line(let a, let b):
            return [a, b]
        case .circle(let c, let r):
            return [c - SIMD2(r, r), c + SIMD2(r, r)]
        case .arc(let c, let r, let s, let w):
            var pts = [c + r * SIMD2(cos(s), sin(s)), c + r * SIMD2(cos(s + w), sin(s + w))]
            let lo = min(s, s + w), hi = max(s, s + w)
            var q = (lo / (.pi / 2)).rounded(.up) * (.pi / 2)
            while q <= hi {
                pts.append(c + r * SIMD2(cos(q), sin(q)))
                q += .pi / 2
            }
            return pts
        }
    }
}

extension CadBuilder {
    /// The folded part, or the flat blank when the feature asks for it.
    func sheetMetalBody(_ m: SheetMetalFeature, _ s: BuildState) throws -> BRep {
        guard let sketch = s.sketches[m.profile.sketch] else { throw CadError(message: "The profile's sketch is missing") }
        guard !m.profile.isEmpty else { throw CadError(message: "Pick a region for the plate") }
        guard let region = SheetMetal.region(m, in: sketch.regions) else {
            throw CadError(message: "The picked region isn't closed any more")
        }
        let t = m.thickness
        guard t > 1e-4 else { throw CadError(message: "The thickness is zero") }
        let frame = sketch.frame
        let n = frame.normal * (m.flip ? -1 : 1)

        if m.flat {
            let plate = try Kernel.face(frame, region: region)
            var body = try Kernel.extrude(plate, dir: n, forward: t, backward: 0, taper: 0)
            let edges = SheetMetal.edges(of: region)
            for f in m.flanges {
                guard let e = SheetMetal.edge(for: f, in: edges), case let (a, b)? = SheetMetal.span(e, inset: f.inset) else { continue }
                let depth = SheetMetal.bendAllowance(m, angle: f.angle) + max(f.length, 0)
                guard depth > 1e-4 else { continue }
                let tab = try Kernel.face(frame, loops: [[.line(a, b), .line(b, b + e.out * depth),
                                                          .line(b + e.out * depth, a + e.out * depth), .line(a + e.out * depth, a)]])
                body = try Kernel.boolean(body, try Kernel.extrude(tab, dir: n, forward: t, backward: 0, taper: 0), .fuse)
            }
            return body
        }

        let plate = try Kernel.face(frame, region: region)
        var body = try Kernel.extrude(plate, dir: n, forward: t, backward: 0, taper: 0)
        let edges = SheetMetal.edges(of: region)
        let r = max(m.bendRadius, 0.01)
        for f in m.flanges {
            guard let e = SheetMetal.edge(for: f, in: edges) else { throw CadError(message: "A flange's edge is gone") }
            guard case let (a2, b2)? = SheetMetal.span(e, inset: f.inset) else { throw CadError(message: "A flange's insets cover its edge") }
            let angle = min(max(f.angle, 0.5), 180) * .pi / 180
            // Local frame on the edge: x along it, o outward, z the thickness
            // direction, kept right handed so a positive turn about x lifts o
            // toward z.
            var origin = frame.point(a2), x = simd_normalize(frame.point(b2) - frame.point(a2))
            let o = simd_normalize(frame.x * e.out.x + frame.y * e.out.y)
            if simd_dot(simd_cross(x, o), n) < 0 { origin = frame.point(b2); x = -x }
            let width = simd_length(b2 - a2)
            let section = try Kernel.face(CadFrame(origin: origin, x: x, normal: -o),
                                          loops: [[.line(SIMD2(0, 0), SIMD2(width, 0)), .line(SIMD2(width, 0), SIMD2(width, t)),
                                                   .line(SIMD2(width, t), SIMD2(0, t)), .line(SIMD2(0, t), SIMD2(0, 0))]])
            let axisPoint = f.down ? origin - n * r : origin + n * (t + r)
            let axis = f.down ? -x : x
            let bend = try Kernel.revolve(section, origin: axisPoint, axis: axis, angle: angle)
            body = try Kernel.boolean(body, bend, .fuse)
            if f.length > 1e-4 {
                let straight = try Kernel.extrude(section, dir: o, forward: f.length, backward: 0, taper: 0)
                let placed = try Kernel.transform(straight, rotation(origin: axisPoint, axis: axis, angle: angle))
                body = try Kernel.boolean(body, placed, .fuse)
            }
        }
        return body
    }
}

extension CadStore {
    /// The built sketch region a sheet metal feature uses.
    func sheetRegion(_ m: SheetMetalFeature) -> SketchRegion? {
        // From the last build rather than the scene, which leaves out
        // sketches hidden after a feature used them.
        guard let sketch = lastState.sketches[m.profile.sketch] else { return nil }
        return SheetMetal.region(m, in: sketch.regions)
    }

    /// Writes the flat pattern to a DXF file for a laser or plasma cutter.
    func flatPatternFile(_ m: SheetMetalFeature, name: String) throws -> URL {
        guard let region = sheetRegion(m) else { throw CadError(message: "The plate's sketch region isn't available") }
        let safe = name.components(separatedBy: CharacterSet(charactersIn: "/\\:")).joined(separator: "-")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(safe) flat.dxf")
        try SheetMetal.dxf(m, region: region).write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}
