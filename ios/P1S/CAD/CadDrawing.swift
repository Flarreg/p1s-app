import SwiftUI
import UIKit
import CoreText
import simd

// 2D drawings: sheets with hidden-line views of the model, dimensions, notes
// and a title block, exported as PDF or DXF. Views are projected by
// OpenCascade's exact hidden-line removal, so they're true geometry, not
// screenshots. Everything on a sheet is in sheet millimetres, y up.

// MARK: - Model

enum SheetSize: String, Codable, CaseIterable, Identifiable {
    case a4, a3, a2, letter, tabloid
    var id: String { rawValue }

    var title: String {
        switch self {
        case .a4: "A4"
        case .a3: "A3"
        case .a2: "A2"
        case .letter: "Letter"
        case .tabloid: "Tabloid"
        }
    }

    /// Landscape width and height in millimetres.
    var size: SIMD2<Double> {
        switch self {
        case .a4: SIMD2(297, 210)
        case .a3: SIMD2(420, 297)
        case .a2: SIMD2(594, 420)
        case .letter: SIMD2(279.4, 215.9)
        case .tabloid: SIMD2(431.8, 279.4)
        }
    }
}

enum DrawingViewKind: String, Codable, CaseIterable, Identifiable {
    case front, top, right, left, back, bottom, iso
    var id: String { rawValue }

    var title: String {
        switch self {
        case .front: "Front"
        case .top: "Top"
        case .right: "Right"
        case .left: "Left"
        case .back: "Back"
        case .bottom: "Bottom"
        case .iso: "Isometric"
        }
    }

    /// Where the eye looks and which way is up on the sheet (model is Z up).
    var direction: (dir: V3, up: V3) {
        switch self {
        case .front: (V3(0, 1, 0), V3(0, 0, 1))
        case .back: (V3(0, -1, 0), V3(0, 0, 1))
        case .top: (V3(0, 0, -1), V3(0, 1, 0))
        case .bottom: (V3(0, 0, 1), V3(0, -1, 0))
        case .right: (V3(-1, 0, 0), V3(0, 0, 1))
        case .left: (V3(1, 0, 0), V3(0, 0, 1))
        case .iso: (simd_normalize(V3(-1, 1, -1)), V3(0, 0, 1))
        }
    }
}

struct DrawingView: Codable, Equatable, Identifiable {
    var id = UUID()
    var kind: DrawingViewKind
    /// Centre on the sheet, in millimetres.
    var x: Double
    var y: Double
    var showHidden = true
    /// Sheet millimetres per model millimetre; nil uses the sheet's scale.
    var scale: Double?
}

enum DimensionKind: String, Codable, CaseIterable, Identifiable {
    case auto, horizontal, vertical, aligned, diameter, radius
    var id: String { rawValue }
    var title: String {
        switch self {
        case .auto: "Automatic"
        case .horizontal: "Horizontal"
        case .vertical: "Vertical"
        case .aligned: "Aligned"
        case .diameter: "Diameter"
        case .radius: "Radius"
        }
    }
}

struct DrawingDimension: Codable, Equatable, Identifiable {
    var id = UUID()
    var view: UUID
    var kind: DimensionKind
    /// In the view's projected model coordinates (millimetres). For a diameter
    /// or radius, `a` is the centre and `b` a point on the circle.
    var a: SIMD2<Double>
    var b: SIMD2<Double>
    /// How far the dimension line sits from the measured points, in sheet mm.
    var offset: Double = 10
    var text: String?
}

struct DrawingNote: Codable, Equatable, Identifiable {
    var id = UUID()
    var x: Double
    var y: Double
    var text: String
}

struct DrawingSheet: Codable, Equatable, Identifiable {
    var id = UUID()
    var name = "Drawing 1"
    var size: SheetSize = .a3
    var scale: Double = 1
    /// First angle (ISO, Europe) puts the top view below the front; third
    /// angle (ASME, US) puts it above.
    var firstAngle = false
    var title = ""
    var drawnBy = ""
    var material = ""
    var partNumber = ""
    var revision = "A"
    var date = Date()
    var views: [DrawingView] = []
    var dimensions: [DrawingDimension] = []
    var notes: [DrawingNote] = []

    func scale(of v: DrawingView) -> Double { v.scale ?? scale }
}

extension CadDocument {
    var drawingList: [DrawingSheet] {
        get { drawings ?? [] }
        set { drawings = newValue.isEmpty ? nil : newValue }
    }
}

// MARK: - Projection

/// One view's lines in projected model millimetres, before placing on the sheet.
struct ViewGeometry {
    var visible: [[SIMD2<Double>]] = []
    var hidden: [[SIMD2<Double>]] = []
    var min = SIMD2<Double>(0, 0)
    var max = SIMD2<Double>(0, 0)
    /// Line ends, for snapping dimensions.
    var vertices: [SIMD2<Double>] = []
    /// Circles and arcs found among the visible lines.
    var circles: [(center: SIMD2<Double>, radius: Double)] = []

    var center: SIMD2<Double> { (min + max) / 2 }
    var size: SIMD2<Double> { max - min }
}

extension Kernel {
    static func hiddenLines(_ s: BRep, dir: V3, up: V3, deflection: Double, hidden: Bool) throws -> ViewGeometry {
        let d = [dir.x, dir.y, dir.z], u = [up.x, up.y, up.z]
        guard let r = cad_hlr(s.raw, d, u, deflection, hidden ? 1 : 0) else {
            throw CadError(message: cad_last_error().map { String(cString: $0) } ?? "The view couldn't be drawn")
        }
        defer { cad_drawing_free(r) }
        let c = r.pointee
        let count = Int(c.visible_count + c.hidden_count)
        var g = ViewGeometry()
        guard count > 0, let pts = c.points, let starts = c.starts else { return g }
        var lo = SIMD2<Double>(repeating: .infinity), hi = SIMD2<Double>(repeating: -.infinity)
        var ends: [SIMD2<Double>] = []
        for k in 0..<count {
            let a = Int(starts[k]), b = Int(starts[k + 1])
            guard b - a >= 2 else { continue }
            var line: [SIMD2<Double>] = []
            line.reserveCapacity(b - a)
            for i in a..<b {
                let p = SIMD2(pts[2 * i], pts[2 * i + 1])
                line.append(p)
                lo = simd_min(lo, p)
                hi = simd_max(hi, p)
            }
            if k < Int(c.visible_count) {
                g.visible.append(line)
                ends.append(line[0])
                ends.append(line[line.count - 1])
                if line.count >= 5, let fit = fitCircle(line) { g.circles.append(fit) }
            } else {
                g.hidden.append(line)
            }
        }
        if lo.x.isFinite { g.min = lo; g.max = hi }
        // One vertex per place.
        for p in ends where !g.vertices.contains(where: { simd_length($0 - p) < 1e-6 }) { g.vertices.append(p) }
        for c in g.circles where !g.vertices.contains(where: { simd_length($0 - c.center) < 1e-6 }) { g.vertices.append(c.center) }
        return g
    }

    private static func fitCircle(_ pts: [SIMD2<Double>]) -> (center: SIMD2<Double>, radius: Double)? {
        let a = pts[0], b = pts[pts.count / 2], c = pts[pts.count - 1]
        let mid = simd_length(a - c) < 1e-6 ? pts[pts.count / 4] : c
        guard let o = circumcenter(a, b, mid) else { return nil }
        let r = simd_length(a - o)
        guard r > 1e-6, r < 1e5 else { return nil }
        let tol = max(r * 2e-3, 1e-4)
        guard pts.allSatisfy({ abs(simd_length($0 - o) - r) < tol }) else { return nil }
        return (o, r)
    }
}

// MARK: - Editor state

@MainActor
@Observable
final class DrawingEditor {
    enum Tool: String, CaseIterable, Identifiable {
        case select, dimension, note
        var id: String { rawValue }
    }
    enum Item: Hashable { case view(UUID), dimension(UUID), note(UUID) }

    let store: CadStore
    let sheetID: UUID
    var tool: Tool = .select { didSet { pending = nil } }
    var dimensionKind: DimensionKind = .auto
    var selection: Item?
    /// The first point of a dimension being placed: its view and point.
    var pending: (view: UUID, point: SIMD2<Double>)?
    private(set) var geometry: [UUID: ViewGeometry] = [:]
    private(set) var computing = false
    @ObservationIgnored private var refreshAgain = false
    private var computedFor: [UUID: String] = [:]
    var editingNote: UUID?

    init(store: CadStore, sheetID: UUID) {
        self.store = store
        self.sheetID = sheetID
    }

    var sheet: DrawingSheet {
        store.doc.drawingList.first { $0.id == sheetID } ?? DrawingSheet()
    }

    func change(_ name: String, _ body: (inout DrawingSheet) -> Void) {
        let id = sheetID
        store.mutate(name, rebuild: false) { d in
            var list = d.drawingList
            guard let i = list.firstIndex(where: { $0.id == id }) else { return }
            body(&list[i])
            d.drawingList = list
        }
    }

    // MARK: Projection

    /// Projects every view whose model or settings changed since last time.
    func refresh() async {
        guard !computing else { refreshAgain = true; return }
        repeat {
            refreshAgain = false
            await refreshOnce()
        } while refreshAgain
    }

    private func refreshOnce() async {
        let visible = store.scene.bodies.filter { !$0.hidden }.map(\.shape)
        let generation = store.scene.generation
        let views = sheet.views
        let todo = views.filter { computedFor[$0.id] != "\(generation)-\($0.kind.rawValue)-\($0.showHidden)" }
        guard !todo.isEmpty else { return }
        computing = true
        defer { computing = false }
        let diag = store.scene.bounds.map { simd_length($0.max - $0.min) } ?? 100
        let deflection = min(max(diag * 0.0008, 0.005), 0.2)
        let results = (try? await Kernel.run { () -> [(UUID, ViewGeometry)] in
            guard !visible.isEmpty else { return todo.map { ($0.id, ViewGeometry()) } }
            let shape = visible.count == 1 ? visible[0] : try Kernel.compound(visible)
            return todo.map { v in
                let (dir, up) = v.kind.direction
                let g = (try? Kernel.hiddenLines(shape, dir: dir, up: up, deflection: deflection, hidden: v.showHidden)) ?? ViewGeometry()
                return (v.id, g)
            }
        }) ?? []
        for (id, g) in results {
            geometry[id] = g
            if let v = views.first(where: { $0.id == id }) {
                computedFor[id] = "\(generation)-\(v.kind.rawValue)-\(v.showHidden)"
            }
        }
        reattachDimensions()
    }

    /// Moves each dimension end onto the nearest vertex after the model changed,
    /// so dimensions keep measuring the same features.
    private func reattachDimensions() {
        let s = sheet
        var moved = s.dimensions
        var any = false
        for (i, d) in s.dimensions.enumerated() {
            guard let g = geometry[d.view] else { continue }
            if d.kind == .diameter || d.kind == .radius {
                if let c = g.circles.min(by: { simd_length($0.center - d.a) < simd_length($1.center - d.a) }),
                   simd_length(c.center - d.a) < 0.5, simd_length(c.center - d.a) > 1e-9 || abs(simd_length(d.b - d.a) - c.radius) > 1e-9 {
                    let dir = simd_length(d.b - d.a) > 1e-9 ? simd_normalize(d.b - d.a) : SIMD2(1, 0)
                    moved[i].a = c.center
                    moved[i].b = c.center + dir * c.radius
                    any = true
                }
                continue
            }
            for key in [\DrawingDimension.a, \.b] {
                let p = d[keyPath: key]
                if let v = g.vertices.min(by: { simd_length($0 - p) < simd_length($1 - p) }), simd_length(v - p) < 0.5, simd_length(v - p) > 1e-9 {
                    moved[i][keyPath: key] = v
                    any = true
                }
            }
        }
        guard any else { return }
        let id = sheetID
        store.mutateQuietly { d in
            var list = d.drawingList
            guard let i = list.firstIndex(where: { $0.id == id }) else { return }
            list[i].dimensions = moved
            d.drawingList = list
        }
    }

    // MARK: Placement

    /// Sheet millimetres for a point in a view's projected coordinates.
    func sheetPoint(_ p: SIMD2<Double>, in v: DrawingView) -> SIMD2<Double> {
        let g = geometry[v.id] ?? ViewGeometry()
        return SIMD2(v.x, v.y) + (p - g.center) * sheet.scale(of: v)
    }

    func modelPoint(_ q: SIMD2<Double>, in v: DrawingView) -> SIMD2<Double> {
        let g = geometry[v.id] ?? ViewGeometry()
        return g.center + (q - SIMD2(v.x, v.y)) / sheet.scale(of: v)
    }

    func viewFrame(_ v: DrawingView) -> (min: SIMD2<Double>, max: SIMD2<Double>) {
        let g = geometry[v.id] ?? ViewGeometry()
        let half = g.size * sheet.scale(of: v) / 2 + SIMD2(4, 4)
        let c = SIMD2(v.x, v.y)
        return (c - half, c + half)
    }

    /// Front, top, right and isometric, laid out for the sheet's projection.
    func addStandardViews() {
        let s = sheet
        let w = s.size.size
        let b = store.scene.bounds.map { $0.max - $0.min } ?? V3(50, 50, 50)
        // Fit three orthographic views and the iso in the space above the title block.
        let across = b.x + b.y + 60, up = b.z + b.y + 60
        let fit = min((w.x - 40) / across, (w.y - 70) / up)
        let scale = Self.niceScale(fit)
        let fx = 20 + 15 + b.x * scale / 2
        let fy = 60 + 15 + (s.firstAngle ? b.y * scale + 20 : 0) + b.z * scale / 2
        let topY = s.firstAngle ? fy - (b.z + b.y) * scale / 2 - 20 : fy + (b.z + b.y) * scale / 2 + 20
        let sideX = s.firstAngle ? fx : fx + (b.x + b.y) * scale / 2 + 20
        let frontX = s.firstAngle ? fx + (b.x + b.y) * scale / 2 + 20 : fx
        change("Standard views") { sh in
            sh.scale = scale
            sh.views = [
                DrawingView(kind: .front, x: frontX, y: fy),
                DrawingView(kind: .top, x: frontX, y: topY),
                DrawingView(kind: s.firstAngle ? .left : .right, x: sideX, y: fy),
                DrawingView(kind: .iso, x: w.x - 20 - max(b.x, b.y) * scale * 0.6, y: w.y - 20 - max(b.z, b.y) * scale * 0.6, showHidden: false),
            ]
            sh.dimensions = []
        }
    }

    /// The largest standard drawing scale at or below `s`.
    static func niceScale(_ s: Double) -> Double {
        let options: [Double] = [50, 20, 10, 5, 4, 2, 1, 0.5, 0.25, 0.2, 0.1, 0.05, 0.02, 0.01]
        return options.first { $0 <= s } ?? 0.01
    }

    static func scaleText(_ s: Double) -> String {
        s >= 1 ? "\(Format.number(s)):1" : "1:\(Format.number(1 / s))"
    }

    func addView(_ kind: DrawingViewKind) {
        let w = sheet.size.size
        change("Add view") { $0.views.append(DrawingView(kind: kind, x: w.x / 2, y: w.y / 2 + 20, showHidden: kind != .iso)) }
    }

    /// Width and height dimensions for every orthographic view.
    func addOverallDimensions() {
        let s = sheet
        change("Overall dimensions") { sh in
            for v in s.views where v.kind != .iso {
                guard let g = geometry[v.id], g.size.x > 1e-6 else { continue }
                sh.dimensions.removeAll { $0.view == v.id && $0.text == nil && ($0.kind == .horizontal || $0.kind == .vertical) && Self.isOverall($0, g) }
                sh.dimensions.append(DrawingDimension(view: v.id, kind: .horizontal, a: SIMD2(g.min.x, g.min.y), b: SIMD2(g.max.x, g.min.y), offset: -10))
                sh.dimensions.append(DrawingDimension(view: v.id, kind: .vertical, a: SIMD2(g.max.x, g.min.y), b: SIMD2(g.max.x, g.max.y), offset: 10))
            }
        }
    }

    private static func isOverall(_ d: DrawingDimension, _ g: ViewGeometry) -> Bool {
        let span = abs(d.kind == .horizontal ? d.b.x - d.a.x : d.b.y - d.a.y)
        let full = d.kind == .horizontal ? g.size.x : g.size.y
        return abs(span - full) < 1e-6
    }

    // MARK: Taps

    func tap(at q: SIMD2<Double>, tolerance tol: Double) {
        let s = sheet
        switch tool {
        case .select:
            selection = hit(q, tolerance: tol)
        case .note:
            let n = DrawingNote(x: q.x, y: q.y, text: "Note")
            change("Add note") { $0.notes.append(n) }
            selection = .note(n.id)
            editingNote = n.id
            tool = .select
        case .dimension:
            guard let v = s.views.last(where: { let f = viewFrame($0); return q.x >= f.min.x && q.x <= f.max.x && q.y >= f.min.y && q.y <= f.max.y }),
                  let g = geometry[v.id] else {
                pending = nil
                return
            }
            let p = modelPoint(q, in: v)
            let snapTol = tol / s.scale(of: v)
            let vertex = g.vertices.min { simd_length($0 - p) < simd_length($1 - p) }
            let nearVertex = vertex.flatMap { simd_length($0 - p) <= snapTol ? $0 : nil }
            // A tap on a circle's line dimensions the circle.
            if pending == nil, nearVertex == nil || dimensionKind == .diameter || dimensionKind == .radius,
               let c = g.circles.min(by: { abs(simd_length(p - $0.center) - $0.radius) < abs(simd_length(p - $1.center) - $1.radius) }),
               abs(simd_length(p - c.center) - c.radius) <= snapTol {
                let dir = simd_length(p - c.center) > 1e-9 ? simd_normalize(p - c.center) : SIMD2(1, 0)
                let kind: DimensionKind = dimensionKind == .radius ? .radius : .diameter
                let d = DrawingDimension(view: v.id, kind: kind, a: c.center, b: c.center + dir * c.radius, offset: 0)
                change("Add dimension") { $0.dimensions.append(d) }
                selection = .dimension(d.id)
                return
            }
            guard let point = nearVertex else { return }
            if let first = pending, first.view == v.id {
                guard simd_length(point - first.point) > 1e-6 else { return }
                var kind = dimensionKind
                if kind == .auto || kind == .diameter || kind == .radius {
                    let d = simd_abs(point - first.point)
                    kind = d.y < 1e-6 ? .horizontal : d.x < 1e-6 ? .vertical : .aligned
                }
                let dim = DrawingDimension(view: v.id, kind: kind, a: first.point, b: point, offset: 10)
                change("Add dimension") { $0.dimensions.append(dim) }
                selection = .dimension(dim.id)
                pending = nil
            } else {
                pending = (v.id, point)
            }
        }
    }

    func hit(_ q: SIMD2<Double>, tolerance tol: Double) -> Item? {
        let s = sheet
        for d in s.dimensions.reversed() {
            guard let v = s.views.first(where: { $0.id == d.view }) else { continue }
            let layout = DrawingRenderer.layout(d, view: v, editor: self)
            if simd_length(layout.textAt - q) < max(tol, 5) { return .dimension(d.id) }
        }
        for n in s.notes.reversed() where abs(n.x - q.x) < 30 && abs(n.y - q.y) < max(tol, 4) { return .note(n.id) }
        for v in s.views.reversed() {
            let f = viewFrame(v)
            if q.x >= f.min.x && q.x <= f.max.x && q.y >= f.min.y && q.y <= f.max.y { return .view(v.id) }
        }
        return nil
    }

    func deleteSelection() {
        guard let item = selection else { return }
        change("Delete") { s in
            switch item {
            case .view(let id):
                s.views.removeAll { $0.id == id }
                s.dimensions.removeAll { $0.view == id }
            case .dimension(let id): s.dimensions.removeAll { $0.id == id }
            case .note(let id): s.notes.removeAll { $0.id == id }
            }
        }
        selection = nil
    }

    // MARK: Export

    func exportPDF() throws -> URL {
        let s = sheet
        let k = 72 / 25.4
        let size = CGSize(width: s.size.size.x * k, height: s.size.size.y * k)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(Self.fileName(s)).pdf")
        let meta: [String: Any] = [kCGPDFContextTitle as String: s.title.isEmpty ? store.doc.name : s.title,
                                   kCGPDFContextCreator as String: "P1S CAD"]
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = meta
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: size), format: format)
        try renderer.writePDF(to: url) { ctx in
            ctx.beginPage()
            DrawingRenderer.draw(ctx.cgContext, sheet: s, editor: self, pointsPerMM: k, forPrint: true)
        }
        return url
    }

    /// An AutoCAD R12 DXF, in millimetres, with visible, hidden and annotation layers.
    func exportDXF() throws -> URL {
        let s = sheet
        var out = "0\nSECTION\n2\nHEADER\n9\n$INSUNITS\n70\n4\n0\nENDSEC\n"
        out += "0\nSECTION\n2\nTABLES\n0\nTABLE\n2\nLTYPE\n70\n2\n"
        out += "0\nLTYPE\n2\nCONTINUOUS\n70\n0\n3\nSolid line\n72\n65\n73\n0\n40\n0.0\n"
        out += "0\nLTYPE\n2\nDASHED\n70\n0\n3\n__ __ __\n72\n65\n73\n2\n40\n4.5\n49\n3.0\n49\n-1.5\n"
        out += "0\nENDTAB\n0\nTABLE\n2\nLAYER\n70\n3\n"
        for (name, color, lt) in [("VISIBLE", 7, "CONTINUOUS"), ("HIDDEN", 8, "DASHED"), ("ANNOTATION", 3, "CONTINUOUS")] {
            out += "0\nLAYER\n2\n\(name)\n70\n0\n62\n\(color)\n6\n\(lt)\n"
        }
        out += "0\nENDTAB\n0\nENDSEC\n0\nSECTION\n2\nENTITIES\n"
        func line(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ layer: String) {
            out += "0\nLINE\n8\n\(layer)\n10\n\(a.x)\n20\n\(a.y)\n30\n0\n11\n\(b.x)\n21\n\(b.y)\n31\n0\n"
        }
        func text(_ t: String, _ p: SIMD2<Double>, _ h: Double) {
            let clean = t.replacingOccurrences(of: "\n", with: " ")
            out += "0\nTEXT\n8\nANNOTATION\n10\n\(p.x)\n20\n\(p.y)\n30\n0\n40\n\(h)\n1\n\(clean)\n"
        }
        for v in s.views {
            guard let g = geometry[v.id] else { continue }
            for (lines, layer) in [(g.visible, "VISIBLE"), (g.hidden, "HIDDEN")] {
                for l in lines {
                    for i in 1..<l.count { line(sheetPoint(l[i - 1], in: v), sheetPoint(l[i], in: v), layer) }
                }
            }
        }
        for d in s.dimensions {
            guard let v = s.views.first(where: { $0.id == d.view }) else { continue }
            let L = DrawingRenderer.layout(d, view: v, editor: self)
            for seg in L.lines { line(seg.0, seg.1, "ANNOTATION") }
            text(L.text, L.textAt - SIMD2(Double(L.text.count) * 1.2, 1.75), 3.5)
        }
        for n in s.notes { text(n.text, SIMD2(n.x, n.y), 3.5) }
        out += "0\nENDSEC\n0\nEOF\n"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(Self.fileName(s)).dxf")
        try out.write(to: url, atomically: true, encoding: .ascii)
        return url
    }

    private static func fileName(_ s: DrawingSheet) -> String {
        let base = s.title.isEmpty ? s.name : s.title
        let safe = base.components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>")).joined(separator: "-")
        return safe.isEmpty ? "Drawing" : safe
    }
}

// MARK: - Rendering

enum DrawingRenderer {
    struct DimensionLayout {
        var lines: [(SIMD2<Double>, SIMD2<Double>)]
        var arrows: [(tip: SIMD2<Double>, dir: SIMD2<Double>)]
        var text: String
        var textAt: SIMD2<Double>
        var textAngle: Double
    }

    static func value(_ d: DrawingDimension) -> Double {
        switch d.kind {
        case .horizontal: abs(d.b.x - d.a.x)
        case .vertical: abs(d.b.y - d.a.y)
        case .aligned, .auto: simd_length(d.b - d.a)
        case .diameter: 2 * simd_length(d.b - d.a)
        case .radius: simd_length(d.b - d.a)
        }
    }

    @MainActor
    static func layout(_ d: DrawingDimension, view v: DrawingView, editor: DrawingEditor) -> DimensionLayout {
        let a = editor.sheetPoint(d.a, in: v), b = editor.sheetPoint(d.b, in: v)
        let measured = value(d)
        let number = Format.number(measured, digits: measured >= 100 ? 1 : 2)
        switch d.kind {
        case .diameter, .radius:
            let text = d.text ?? (d.kind == .diameter ? "⌀\(number)" : "R\(number)")
            let dir = simd_length(b - a) > 1e-9 ? simd_normalize(b - a) : SIMD2(1, 0)
            let r = simd_length(b - a)
            let outside = b + dir * max(d.offset, 6)
            if d.kind == .diameter {
                let far = a - dir * r
                return DimensionLayout(lines: [(far, outside)], arrows: [(b, dir), (far, -dir)], text: text,
                                       textAt: outside + dir * 6 + SIMD2(0, 2.5), textAngle: 0)
            }
            return DimensionLayout(lines: [(a, outside)], arrows: [(b, dir)], text: text,
                                   textAt: outside + dir * 6 + SIMD2(0, 2.5), textAngle: 0)
        default:
            let text = d.text ?? number
            var dir: SIMD2<Double>
            switch d.kind {
            case .horizontal: dir = SIMD2(1, 0)
            case .vertical: dir = SIMD2(0, 1)
            default: dir = simd_length(b - a) > 1e-9 ? simd_normalize(b - a) : SIMD2(1, 0)
            }
            let n = SIMD2(-dir.y, dir.x)
            // The dimension line runs parallel to `dir`, `offset` away from the
            // farther of the two points along the normal.
            let along = d.offset >= 0 ? max(simd_dot(a, n), simd_dot(b, n)) : min(simd_dot(a, n), simd_dot(b, n))
            let level = along + d.offset
            let pa = a + n * (level - simd_dot(a, n))
            let pb = b + n * (level - simd_dot(b, n))
            let gap = 1.5, over = 2.0
            let sideA = level >= simd_dot(a, n) ? 1.0 : -1.0
            let sideB = level >= simd_dot(b, n) ? 1.0 : -1.0
            var lines: [(SIMD2<Double>, SIMD2<Double>)] = []
            if abs(level - simd_dot(a, n)) > gap { lines.append((a + n * gap * sideA, pa + n * over * sideA)) }
            if abs(level - simd_dot(b, n)) > gap { lines.append((b + n * gap * sideB, pb + n * over * sideB)) }
            lines.append((pa, pb))
            let u = simd_length(pb - pa) > 1e-9 ? simd_normalize(pb - pa) : dir
            var angle = atan2(u.y, u.x)
            if angle > .pi / 2 + 1e-6 { angle -= .pi } else if angle < -.pi / 2 + 1e-6 { angle += .pi }
            let mid = (pa + pb) / 2
            let up = SIMD2(-sin(angle), cos(angle))
            return DimensionLayout(lines: lines, arrows: [(pa, -u), (pb, u)], text: text, textAt: mid + up * 2.6, textAngle: angle)
        }
    }

    /// Draws a sheet into a y-down context whose units are points.
    @MainActor
    static func draw(_ ctx: CGContext, sheet s: DrawingSheet, editor: DrawingEditor, pointsPerMM k: Double,
                     forPrint: Bool, highlight: DrawingEditor.Item? = nil, pending: SIMD2<Double>? = nil) {
        let size = s.size.size
        ctx.saveGState()
        defer { ctx.restoreGState() }
        // Sheet millimetres, y up.
        ctx.scaleBy(x: k, y: k)
        ctx.translateBy(x: 0, y: size.y)
        ctx.scaleBy(x: 1, y: -1)
        let ink = UIColor.black.cgColor
        let accent = UIColor.systemBlue.cgColor
        ctx.setFillColor(UIColor.white.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: size.x, height: size.y))
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        // Border and title block.
        ctx.setStrokeColor(ink)
        ctx.setLineWidth(0.5)
        ctx.stroke(CGRect(x: 10, y: 10, width: size.x - 20, height: size.y - 20))
        titleBlock(ctx, s, editor: editor)

        for v in s.views {
            guard let g = editor.geometry[v.id] else { continue }
            let selected = highlight == .view(v.id)
            ctx.setStrokeColor(selected ? accent : ink)
            ctx.setLineWidth(0.35)
            ctx.setLineDash(phase: 0, lengths: [])
            stroke(ctx, g.visible, v, editor)
            if v.showHidden, !g.hidden.isEmpty {
                ctx.setLineWidth(0.18)
                ctx.setLineDash(phase: 0, lengths: [2.0, 1.2])
                stroke(ctx, g.hidden, v, editor)
                ctx.setLineDash(phase: 0, lengths: [])
            }
            // Centre marks on circles.
            ctx.setLineWidth(0.13)
            ctx.setLineDash(phase: 0, lengths: [3, 1, 0.6, 1])
            for c in g.circles where v.kind != .iso {
                let o = editor.sheetPoint(c.center, in: v)
                let r = c.radius * s.scale(of: v) + 2
                ctx.move(to: CGPoint(x: o.x - r, y: o.y)); ctx.addLine(to: CGPoint(x: o.x + r, y: o.y))
                ctx.move(to: CGPoint(x: o.x, y: o.y - r)); ctx.addLine(to: CGPoint(x: o.x, y: o.y + r))
            }
            ctx.strokePath()
            ctx.setLineDash(phase: 0, lengths: [])
            // View label.
            let f = editor.viewFrame(v)
            var label = v.kind.title.uppercased()
            if let vs = v.scale, abs(vs - s.scale) > 1e-9 { label += "  SCALE \(DrawingEditor.scaleText(vs))" }
            text(ctx, label, at: SIMD2((f.min.x + f.max.x) / 2, f.min.y - 3), size: 2.5, color: selected ? accent : ink, align: .center)
            if !forPrint, selected {
                ctx.setStrokeColor(accent)
                ctx.setLineWidth(0.25)
                ctx.setLineDash(phase: 0, lengths: [1.5, 1.5])
                ctx.stroke(CGRect(x: f.min.x, y: f.min.y, width: f.max.x - f.min.x, height: f.max.y - f.min.y))
                ctx.setLineDash(phase: 0, lengths: [])
            }
        }

        for d in s.dimensions {
            guard let v = s.views.first(where: { $0.id == d.view }) else { continue }
            let color = highlight == .dimension(d.id) ? accent : ink
            let L = layout(d, view: v, editor: editor)
            ctx.setStrokeColor(color)
            ctx.setFillColor(color)
            ctx.setLineWidth(0.18)
            for seg in L.lines {
                ctx.move(to: CGPoint(x: seg.0.x, y: seg.0.y))
                ctx.addLine(to: CGPoint(x: seg.1.x, y: seg.1.y))
            }
            ctx.strokePath()
            for arrow in L.arrows {
                let t = arrow.tip, u = arrow.dir, n = SIMD2(-u.y, u.x)
                let back = t - u * 2.5
                ctx.move(to: CGPoint(x: t.x, y: t.y))
                ctx.addLine(to: CGPoint(x: back.x + n.x * 0.6, y: back.y + n.y * 0.6))
                ctx.addLine(to: CGPoint(x: back.x - n.x * 0.6, y: back.y - n.y * 0.6))
                ctx.closePath()
            }
            ctx.fillPath()
            text(ctx, L.text, at: L.textAt, size: 3.5, color: color, align: .center, angle: L.textAngle)
        }

        for n in s.notes {
            text(ctx, n.text, at: SIMD2(n.x, n.y), size: 3.5, color: highlight == .note(n.id) ? accent : ink, align: .left)
        }

        if !forPrint, let p = pending {
            ctx.setFillColor(accent)
            ctx.fillEllipse(in: CGRect(x: p.x - 1, y: p.y - 1, width: 2, height: 2))
        }
    }

    @MainActor
    private static func stroke(_ ctx: CGContext, _ lines: [[SIMD2<Double>]], _ v: DrawingView, _ editor: DrawingEditor) {
        for l in lines {
            let first = editor.sheetPoint(l[0], in: v)
            ctx.move(to: CGPoint(x: first.x, y: first.y))
            for p in l.dropFirst() {
                let q = editor.sheetPoint(p, in: v)
                ctx.addLine(to: CGPoint(x: q.x, y: q.y))
            }
        }
        ctx.strokePath()
    }

    @MainActor
    private static func titleBlock(_ ctx: CGContext, _ s: DrawingSheet, editor: DrawingEditor) {
        let w = 180.0, rowH = 8.0
        let x0 = s.size.size.x - 10 - w, y0 = 10.0
        let rows: [(String, String, String, String)] = [
            ("TITLE", s.title.isEmpty ? editor.store.doc.name : s.title, "REV", s.revision),
            ("PART NO.", s.partNumber, "SCALE", DrawingEditor.scaleText(s.scale)),
            ("MATERIAL", s.material, "SHEET", s.size.title),
            ("DRAWN", s.drawnBy, "DATE", s.date.formatted(date: .numeric, time: .omitted)),
        ]
        ctx.setLineWidth(0.35)
        ctx.stroke(CGRect(x: x0, y: y0, width: w, height: rowH * Double(rows.count)))
        ctx.setLineWidth(0.18)
        for (i, r) in rows.enumerated() {
            let y = y0 + rowH * Double(rows.count - 1 - i)
            if i > 0 {
                ctx.move(to: CGPoint(x: x0, y: y + rowH)); ctx.addLine(to: CGPoint(x: x0 + w, y: y + rowH))
            }
            text(ctx, r.0, at: SIMD2(x0 + 1.5, y + rowH - 2.2), size: 1.8, color: UIColor.darkGray.cgColor, align: .left)
            text(ctx, r.1, at: SIMD2(x0 + 1.5, y + 2.6), size: i == 0 ? 3.5 : 2.8, color: UIColor.black.cgColor, align: .left)
            text(ctx, r.2, at: SIMD2(x0 + w - 44 + 1.5, y + rowH - 2.2), size: 1.8, color: UIColor.darkGray.cgColor, align: .left)
            text(ctx, r.3, at: SIMD2(x0 + w - 44 + 1.5, y + 2.6), size: 2.8, color: UIColor.black.cgColor, align: .left)
        }
        ctx.move(to: CGPoint(x: x0 + w - 44, y: y0)); ctx.addLine(to: CGPoint(x: x0 + w - 44, y: y0 + rowH * Double(rows.count)))
        ctx.strokePath()
        // Projection symbol.
        let px = x0 - 24, py = y0 + 6
        text(ctx, s.firstAngle ? "FIRST ANGLE" : "THIRD ANGLE", at: SIMD2(px + 10, py - 3.5), size: 1.8, color: UIColor.darkGray.cgColor, align: .center)
        let coneX = s.firstAngle ? px + 14 : px
        let circX = s.firstAngle ? px + 2 : px + 16
        ctx.setLineWidth(0.25)
        ctx.move(to: CGPoint(x: coneX, y: py + 2)); ctx.addLine(to: CGPoint(x: coneX + 8, y: py))
        ctx.addLine(to: CGPoint(x: coneX + 8, y: py + 10)); ctx.addLine(to: CGPoint(x: coneX, y: py + 8)); ctx.closePath()
        ctx.addEllipse(in: CGRect(x: circX, y: py + 0.5, width: 9, height: 9))
        ctx.addEllipse(in: CGRect(x: circX + 2.5, y: py + 3, width: 4, height: 4))
        ctx.strokePath()
    }

    /// Text at a point in sheet millimetres. The context is y up, which is
    /// Core Text's own orientation, so glyphs come out the right way round.
    private static func text(_ ctx: CGContext, _ string: String, at p: SIMD2<Double>, size: Double, color: CGColor,
                             align: NSTextAlignment, angle: Double = 0) {
        guard !string.isEmpty else { return }
        let font = UIFont.monospacedDigitSystemFont(ofSize: size, weight: .regular)
        let attr = NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: UIColor(cgColor: color)])
        let line = CTLineCreateWithAttributedString(attr)
        let width = CTLineGetTypographicBounds(line, nil, nil, nil)
        ctx.saveGState()
        ctx.translateBy(x: p.x, y: p.y)
        ctx.rotate(by: angle)
        ctx.textMatrix = .identity
        let dx: Double = align == .center ? -width / 2 : align == .right ? -width : 0
        ctx.textPosition = CGPoint(x: dx, y: -size * 0.35)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }
}

// MARK: - Screen

struct DrawingScreen: View {
    @State private var editor: DrawingEditor
    @Environment(\.dismiss) private var dismiss
    @State private var zoom: Double = 1
    @State private var pan: CGSize = .zero
    @State private var baseZoom: Double = 1
    @State private var basePan: CGSize = .zero
    @State private var dragging: (item: DrawingEditor.Item, start: SIMD2<Double>, origin: SIMD2<Double>)?
    @State private var exportFile: ExportFile?
    @State private var showSheetSettings = false
    @State private var noteText = ""

    init(store: CadStore, sheetID: UUID) {
        _editor = State(initialValue: DrawingEditor(store: store, sheetID: sheetID))
    }

    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                let sheet = editor.sheet
                let fit = min(geo.size.width / sheet.size.size.x, geo.size.height / sheet.size.size.y) * 0.94
                let k = fit * zoom
                let origin = CGPoint(x: (geo.size.width - sheet.size.size.x * k) / 2 + pan.width,
                                     y: (geo.size.height - sheet.size.size.y * k) / 2 + pan.height)
                Canvas { context, _ in
                    context.translateBy(x: origin.x, y: origin.y)
                    let highlight = editor.selection
                    let pending = editor.pending.flatMap { p in
                        editor.sheet.views.first { $0.id == p.view }.map { editor.sheetPoint(p.point, in: $0) }
                    }
                    context.withCGContext { cg in
                        cg.setShadow(offset: CGSize(width: 0, height: 2), blur: 8, color: UIColor.black.withAlphaComponent(0.18).cgColor)
                        cg.setFillColor(UIColor.white.cgColor)
                        cg.fill(CGRect(x: 0, y: 0, width: sheet.size.size.x * k, height: sheet.size.size.y * k))
                        cg.setShadow(offset: .zero, blur: 0, color: nil)
                        DrawingRenderer.draw(cg, sheet: sheet, editor: editor, pointsPerMM: k, forPrint: false,
                                             highlight: highlight, pending: pending)
                    }
                }
                .background(Color(uiColor: .secondarySystemBackground))
                .contentShape(Rectangle())
                .gesture(SpatialTapGesture().onEnded { t in
                    editor.tap(at: sheetPoint(t.location, origin: origin, k: k, height: sheet.size.size.y), tolerance: 12 / k)
                })
                .simultaneousGesture(MagnifyGesture()
                    .onChanged { zoom = min(max(baseZoom * $0.magnification, 0.3), 30) }
                    .onEnded { _ in baseZoom = zoom })
                .simultaneousGesture(DragGesture(minimumDistance: 4)
                    .onChanged { g in drag(g, origin: origin, k: k, height: sheet.size.size.y) }
                    .onEnded { _ in endDrag() })
            }
            .ignoresSafeArea(edges: .bottom)
            .navigationTitle(editor.sheet.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
            .task(id: editor.store.scene.generation) { await editor.refresh() }
            .task(id: editor.sheet.views.map { "\($0.id)\($0.kind.rawValue)\($0.showHidden)" }) { await editor.refresh() }
            .sheet(item: $exportFile) { file in ShareSheet(url: file.url).ignoresSafeArea() }
            .sheet(isPresented: $showSheetSettings) { SheetSettings(editor: editor) }
            .alert("Note", isPresented: Binding(get: { editor.editingNote != nil }, set: { if !$0 { editor.editingNote = nil } })) {
                TextField("Text", text: $noteText)
                Button("Done") {
                    if let id = editor.editingNote {
                        let t = noteText
                        editor.change("Edit note") { s in if let i = s.notes.firstIndex(where: { $0.id == id }) { s.notes[i].text = t } }
                    }
                    editor.editingNote = nil
                }
                Button("Cancel", role: .cancel) { editor.editingNote = nil }
            }
            .onChange(of: editor.editingNote) { _, id in
                noteText = id.flatMap { i in editor.sheet.notes.first { $0.id == i }?.text } ?? ""
            }
            .overlay(alignment: .bottom) { statusBar }
            .onAppear {
                if editor.sheet.views.isEmpty, !editor.store.scene.bodies.isEmpty { editor.addStandardViews() }
            }
        }
    }

    private func sheetPoint(_ p: CGPoint, origin: CGPoint, k: Double, height: Double) -> SIMD2<Double> {
        SIMD2((p.x - origin.x) / k, height - (p.y - origin.y) / k)
    }

    private func drag(_ g: DragGesture.Value, origin: CGPoint, k: Double, height: Double) {
        if dragging == nil {
            let start = sheetPoint(g.startLocation, origin: origin, k: k, height: height)
            if editor.tool == .select, let item = editor.hit(start, tolerance: 12 / k), item == editor.selection {
                let s = editor.sheet
                var o = SIMD2<Double>(0, 0)
                switch item {
                case .view(let id): if let v = s.views.first(where: { $0.id == id }) { o = SIMD2(v.x, v.y) }
                case .dimension(let id): if let d = s.dimensions.first(where: { $0.id == id }) { o = SIMD2(d.offset, 0) }
                case .note(let id): if let n = s.notes.first(where: { $0.id == id }) { o = SIMD2(n.x, n.y) }
                }
                dragging = (item, start, o)
                editor.store.beginGesture()
            }
        }
        guard let d = dragging else {
            pan = CGSize(width: basePan.width + g.translation.width, height: basePan.height + g.translation.height)
            return
        }
        let now = sheetPoint(g.location, origin: origin, k: k, height: height)
        let delta = now - d.start
        editor.change("Move") { s in
            switch d.item {
            case .view(let id):
                if let i = s.views.firstIndex(where: { $0.id == id }) { s.views[i].x = d.origin.x + delta.x; s.views[i].y = d.origin.y + delta.y }
            case .dimension(let id):
                if let i = s.dimensions.firstIndex(where: { $0.id == id }), let v = s.views.first(where: { $0.id == s.dimensions[i].view }) {
                    let dim = s.dimensions[i]
                    var n = SIMD2<Double>(0, 1)
                    switch dim.kind {
                    case .horizontal: n = SIMD2(0, 1)
                    case .vertical: n = SIMD2(-1, 0)
                    case .diameter, .radius:
                        let a = editor.sheetPoint(dim.a, in: v), b = editor.sheetPoint(dim.b, in: v)
                        n = simd_length(b - a) > 1e-9 ? simd_normalize(b - a) : n
                    default:
                        let u = simd_length(dim.b - dim.a) > 1e-9 ? simd_normalize(dim.b - dim.a) : SIMD2(1, 0)
                        n = SIMD2(-u.y, u.x)
                    }
                    s.dimensions[i].offset = d.origin.x + simd_dot(delta, n)
                }
            case .note(let id):
                if let i = s.notes.firstIndex(where: { $0.id == id }) { s.notes[i].x = d.origin.x + delta.x; s.notes[i].y = d.origin.y + delta.y }
            }
        }
    }

    private func endDrag() {
        if dragging != nil {
            dragging = nil
            editor.store.endGesture("Move")
        }
        basePan = pan
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
        ToolbarItemGroup(placement: .topBarLeading) {
            Button { editor.store.undo() } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                .disabled(editor.store.undoName == nil)
                .keyboardShortcut("z", modifiers: .command)
            Button { editor.store.redo() } label: { Label("Redo", systemImage: "arrow.uturn.forward") }
                .disabled(editor.store.redoName == nil)
                .keyboardShortcut("z", modifiers: [.command, .shift])
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            Picker("Tool", selection: $editor.tool) {
                Label("Select", systemImage: "cursorarrow").tag(DrawingEditor.Tool.select)
                Label("Dimension", systemImage: "ruler").tag(DrawingEditor.Tool.dimension)
                Label("Note", systemImage: "text.cursor").tag(DrawingEditor.Tool.note)
            }
            .pickerStyle(.segmented)
            .frame(width: 210)
            if editor.tool == .dimension {
                Picker("Dimension", selection: $editor.dimensionKind) {
                    ForEach(DimensionKind.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.menu)
            }
            Menu {
                Button { editor.addStandardViews() } label: { Label("Standard views", systemImage: "square.grid.2x2") }
                Divider()
                ForEach(DrawingViewKind.allCases) { k in
                    Button(k.title) { editor.addView(k) }
                }
                Divider()
                Button { editor.addOverallDimensions() } label: { Label("Overall dimensions", systemImage: "arrow.left.and.right") }
                    .disabled(editor.sheet.views.isEmpty)
            } label: {
                Label("Add", systemImage: "plus")
            }
            if let sel = editor.selection, case .view(let id) = sel, let v = editor.sheet.views.first(where: { $0.id == id }) {
                Menu {
                    Toggle("Hidden lines", isOn: Binding(get: { v.showHidden }, set: { on in
                        editor.change("Hidden lines") { s in if let i = s.views.firstIndex(where: { $0.id == id }) { s.views[i].showHidden = on } }
                    }))
                    Menu("Scale") {
                        Button("Sheet scale") { setViewScale(id, nil) }
                        ForEach([10.0, 5, 2, 1, 0.5, 0.2, 0.1], id: \.self) { sc in
                            Button(DrawingEditor.scaleText(sc)) { setViewScale(id, sc) }
                        }
                    }
                } label: {
                    Label("View", systemImage: "rectangle.dashed")
                }
            }
            if let sel = editor.selection, case .note(let id) = sel {
                Button { editor.editingNote = id } label: { Label("Edit note", systemImage: "pencil") }
            }
            Button(role: .destructive) { editor.deleteSelection() } label: { Label("Delete", systemImage: "trash") }
                .disabled(editor.selection == nil)
                .keyboardShortcut(.delete, modifiers: [])
            Button { showSheetSettings = true } label: { Label("Sheet", systemImage: "doc.text") }
            Menu {
                Button("PDF") { export { try editor.exportPDF() } }
                Button("DXF") { export { try editor.exportDXF() } }
            } label: {
                Label("Export", systemImage: "square.and.arrow.up")
            }
        }
    }

    private func setViewScale(_ id: UUID, _ scale: Double?) {
        editor.change("View scale") { s in if let i = s.views.firstIndex(where: { $0.id == id }) { s.views[i].scale = scale } }
    }

    private func export(_ make: () throws -> URL) {
        do { exportFile = ExportFile(url: try make()) } catch { editor.store.message = error.localizedDescription }
    }

    private var statusBar: some View {
        HStack(spacing: 10) {
            if editor.computing { ProgressView().controlSize(.small) }
            Text(statusText).font(.footnote.weight(.medium))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.bar, in: Capsule())
        .padding(12)
    }

    private var statusText: String {
        if editor.computing { return "Projecting views…" }
        if editor.sheet.views.isEmpty { return "Add standard views to start" }
        switch editor.tool {
        case .select: return "Drag the selected view, dimension or note to move it"
        case .dimension:
            return editor.pending == nil ? "Tap a corner or a circle" : "Tap the second corner in the same view"
        case .note: return "Tap where the note goes"
        }
    }
}

private struct SheetSettings: View {
    let editor: DrawingEditor
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let s = editor.sheet
        NavigationStack {
            Form {
                Section("Sheet") {
                    TextField("Name", text: field(\.name, "Rename sheet"))
                    Picker("Size", selection: Binding(get: { s.size }, set: { v in editor.change("Sheet size") { $0.size = v } })) {
                        ForEach(SheetSize.allCases) { Text($0.title).tag($0) }
                    }
                    Picker("Scale", selection: Binding(get: { s.scale }, set: { v in editor.change("Sheet scale") { $0.scale = v } })) {
                        ForEach([50.0, 20, 10, 5, 4, 2, 1, 0.5, 0.25, 0.2, 0.1, 0.05, 0.02, 0.01], id: \.self) { Text(DrawingEditor.scaleText($0)).tag($0) }
                    }
                    Picker("Projection", selection: Binding(get: { s.firstAngle }, set: { v in editor.change("Projection") { $0.firstAngle = v } })) {
                        Text("Third angle (ASME)").tag(false)
                        Text("First angle (ISO)").tag(true)
                    }
                }
                Section("Title block") {
                    TextField("Title", text: field(\.title, "Title"))
                    TextField("Part number", text: field(\.partNumber, "Part number"))
                    TextField("Material", text: field(\.material, "Material"))
                    TextField("Drawn by", text: field(\.drawnBy, "Drawn by"))
                    TextField("Revision", text: field(\.revision, "Revision"))
                    DatePicker("Date", selection: Binding(get: { s.date }, set: { v in editor.change("Date") { $0.date = v } }), displayedComponents: .date)
                }
            }
            .navigationTitle("Sheet")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    private func field(_ key: WritableKeyPath<DrawingSheet, String>, _ name: String) -> Binding<String> {
        Binding(get: { editor.sheet[keyPath: key] }, set: { v in editor.change(name) { $0[keyPath: key] = v } })
    }
}
