import Observation
import SwiftUI
import UIKit
import simd

// The sketch canvas: a flat view onto the sketch plane. The Pencil (or a
// finger, until a Pencil is used) draws; two fingers pan and pinch. Once a
// Pencil has touched the screen, one finger pans and taps select, the way
// drawing apps work.

struct SketchCanvas: UIViewRepresentable {
    let model: SketchEditorModel
    var fitRequest = 0

    func makeUIView(context: Context) -> SketchCanvasView {
        let v = SketchCanvasView(model: model)
        v.lastFit = fitRequest
        v.isAccessibilityElement = true
        v.accessibilityIdentifier = "sketch.canvas"
        v.accessibilityLabel = "Sketch"
        return v
    }

    func updateUIView(_ view: SketchCanvasView, context: Context) {
        if view.model !== model { view.model = model; view.fitted = false }
        if view.lastFit != fitRequest {
            view.lastFit = fitRequest
            view.fit(animated: true)
        }
        view.setNeedsDisplay()
    }
}

final class SketchCanvasView: UIView, UIPencilInteractionDelegate {
    var model: SketchEditorModel
    /// Points per millimetre.
    private(set) var scale: CGFloat = 4
    /// Where the sketch origin sits on screen.
    private var offset = CGPoint.zero
    var fitted = false
    var lastFit = 0

    private var pencilSeen = false
    private enum Mode { case none, input, pan, dragPoint(Int), dragCircle(Int) }
    private var mode = Mode.none
    private var downScreen = CGPoint.zero
    private var downModel = SIMD2<Double>(0, 0)
    private var moved = false
    /// Where a drawing drag started, snapped: the first corner or centre of
    /// the shape being dragged out, so it shows while the finger moves.
    private var inputStart: SIMD2<Double>?
    private var lastPan = CGPoint.zero
    private var dimensionRects: [(CGRect, Int)] = []
    private var glyphRects: [(CGRect, Int)] = []
    private var lastTool: SketchTool = .line

    init(model: SketchEditorModel) {
        self.model = model
        super.init(frame: .zero)
        backgroundColor = .systemBackground
        isMultipleTouchEnabled = true
        contentMode = .redraw

        let pan = UIPanGestureRecognizer(target: self, action: #selector(twoFingerPan(_:)))
        pan.minimumNumberOfTouches = 2
        pan.allowedScrollTypesMask = .all
        addGestureRecognizer(pan)
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinch(_:)))
        addGestureRecognizer(pinch)
        let pencil = UIPencilInteraction()
        pencil.delegate = self
        addInteraction(pencil)
        let hover = UIHoverGestureRecognizer(target: self, action: #selector(hover(_:)))
        addGestureRecognizer(hover)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: - Coordinates

    func toScreen(_ p: SIMD2<Double>) -> CGPoint {
        CGPoint(x: offset.x + CGFloat(p.x) * scale, y: offset.y - CGFloat(p.y) * scale)
    }

    func toModel(_ p: CGPoint) -> SIMD2<Double> {
        SIMD2(Double((p.x - offset.x) / scale), Double((offset.y - p.y) / scale))
    }

    private var tolerance: Double { Double(16 / scale) }

    override func layoutSubviews() {
        super.layoutSubviews()
        if !fitted, bounds.width > 0 { fit(animated: false) }
    }

    /// Zooms to show the whole sketch and what it's drawn on.
    func fit(animated: Bool) {
        fitted = true
        var lo = SIMD2<Double>(repeating: .infinity), hi = SIMD2<Double>(repeating: -.infinity)
        for p in model.data.points { lo = simd_min(lo, p.v); hi = simd_max(hi, p.v) }
        for e in model.data.entities where e.kind == .circle {
            if let c = model.point(e.center), let r = e.radius { lo = simd_min(lo, c - r); hi = simd_max(hi, c + r) }
        }
        for poly in model.reference { for p in poly { lo = simd_min(lo, p); hi = simd_max(hi, p) } }
        if !lo.x.isFinite || simd_length(hi - lo) < 1 { lo = SIMD2(-50, -50); hi = SIMD2(50, 50) }
        let size = hi - lo
        let s = min(bounds.width / CGFloat(max(size.x, 1)), bounds.height / CGFloat(max(size.y, 1))) * 0.7
        let center = (lo + hi) / 2
        let apply = {
            self.scale = max(min(s, 400), 0.05)
            self.offset = CGPoint(x: self.bounds.midX - CGFloat(center.x) * self.scale, y: self.bounds.midY + CGFloat(center.y) * self.scale)
            self.setNeedsDisplay()
        }
        if animated && !UIAccessibility.isReduceMotionEnabled {
            UIView.transition(with: self, duration: 0.25, options: .transitionCrossDissolve, animations: apply)
        } else {
            apply()
        }
    }

    // MARK: - Gestures

    @objc private func twoFingerPan(_ g: UIPanGestureRecognizer) {
        cancelInput()
        let t = g.translation(in: self)
        offset.x += t.x
        offset.y += t.y
        g.setTranslation(.zero, in: self)
        setNeedsDisplay()
    }

    @objc private func pinch(_ g: UIPinchGestureRecognizer) {
        cancelInput()
        let c = g.location(in: self)
        let before = toModel(c)
        scale = max(min(scale * g.scale, 400), 0.05)
        g.scale = 1
        let after = toScreen(before)
        offset.x += c.x - after.x
        offset.y += c.y - after.y
        setNeedsDisplay()
    }

    @objc private func hover(_ g: UIHoverGestureRecognizer) {
        guard model.tool.isDrawing else { return }
        switch g.state {
        case .began, .changed:
            model.hover = model.snap(toModel(g.location(in: self)), tol: tolerance).0
        default:
            model.hover = nil
        }
        setNeedsDisplay()
    }

    func pencilInteractionDidTap(_ interaction: UIPencilInteraction) {
        if model.tool == .select {
            model.tool = lastTool
        } else {
            lastTool = model.tool
            model.tool = .select
        }
    }

    private func cancelInput() {
        if case .dragPoint = mode { model.endDrag() }
        if case .dragCircle = mode { model.endDrag() }
        mode = .none
    }

    // MARK: - Touches

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = touches.first, (event?.allTouches?.count ?? 1) == 1 else { cancelInput(); return }
        let isPencil = t.type == .pencil
        if isPencil { pencilSeen = true }
        downScreen = t.location(in: self)
        downModel = toModel(downScreen)
        lastPan = downScreen
        moved = false
        let fingerNavigates = !isPencil && pencilSeen
        if model.tool == .select {
            if let i = model.nearestPoint(to: downModel, within: tolerance), i != 0 {
                mode = .dragPoint(i)
                model.beginDrag()
            } else if let e = model.nearestEntity(to: downModel, within: tolerance),
                      model.data.entities[e].kind == .circle,
                      model.nearestPoint(to: downModel, within: tolerance * 2) == nil {
                mode = .dragCircle(e)
                model.beginDrag()
            } else {
                mode = .pan
            }
        } else if fingerNavigates {
            mode = .pan
        } else {
            mode = .input
            if model.tool.isDrawing {
                let start = model.snap(downModel, tol: tolerance).0
                model.hover = start
                inputStart = start
            }
        }
        setNeedsDisplay()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = touches.first else { return }
        let p = t.location(in: self)
        if hypot(p.x - downScreen.x, p.y - downScreen.y) > 6 { moved = true }
        switch mode {
        case .pan:
            offset.x += p.x - lastPan.x
            offset.y += p.y - lastPan.y
            lastPan = p
        case .dragPoint(let i):
            if moved { model.drag(point: i, to: model.snap(toModel(p), tol: tolerance * 0.6).0) }
        case .dragCircle(let e):
            if moved { model.drag(circle: e, to: toModel(p)) }
        case .input:
            if model.tool.isDrawing { model.hover = model.snap(toModel(p), tol: tolerance).0 }
        case .none:
            break
        }
        setNeedsDisplay()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = touches.first else { return }
        let p = t.location(in: self)
        let m = toModel(p)
        defer {
            mode = .none
            inputStart = nil
            setNeedsDisplay()
        }
        switch mode {
        case .dragPoint, .dragCircle:
            model.endDrag()
            if !moved { tap(at: p, model: m, extend: false) }
        case .pan:
            if !moved { tap(at: p, model: m, extend: false) }
        case .input:
            if model.tool.isDrawing {
                model.place(m, tol: tolerance, dragFrom: moved ? downModel : nil)
                if !moved || model.draft.isEmpty { model.hover = model.draft.isEmpty ? nil : model.hover }
            } else if model.tool == .select {
                tap(at: p, model: m, extend: false)
            } else {
                if let hit = dimensionHit(p), model.tool == .dimension {
                    model.editingDimension = hit
                } else {
                    model.pick(at: m, tol: tolerance)
                    if model.pendingLength != nil {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
                            self?.model.commitPendingDimension()
                            self?.setNeedsDisplay()
                        }
                    }
                }
            }
        case .none:
            break
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        cancelInput()
        setNeedsDisplay()
    }

    private func dimensionHit(_ p: CGPoint) -> Int? {
        dimensionRects.first { $0.0.insetBy(dx: -8, dy: -8).contains(p) }?.1
    }

    private func tap(at p: CGPoint, model m: SIMD2<Double>, extend: Bool) {
        if let d = dimensionHit(p) {
            model.selection = [.constraint(d)]
            model.editingDimension = d
            return
        }
        if let g = glyphRects.first(where: { $0.0.insetBy(dx: -6, dy: -6).contains(p) })?.1 {
            if model.selection.contains(.constraint(g)) { model.selection.remove(.constraint(g)) } else { model.selection = [.constraint(g)] }
            return
        }
        if model.select(at: m, tol: tolerance, extend: true) == nil { model.selection = [] }
    }

    // MARK: - Drawing

    /// What the sketch holds, for VoiceOver and the UI tests.
    private var summary: String {
        let ents = model.data.entities.filter { !$0.construction }
        let lines = ents.filter { $0.kind == .line }.count
        let circles = ents.filter { $0.kind == .circle }.count
        let dims = model.data.constraints.filter { $0.value != nil }.count
        return "\(lines) lines, \(circles) circles, \(dims) dimensions"
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        accessibilityValue = summary
        // Redraw whenever anything the drawing reads changes.
        withObservationTracking {
            render(ctx)
        } onChange: { [weak self] in
            DispatchQueue.main.async { self?.setNeedsDisplay() }
        }
    }

    private var ink: UIColor { .label }
    private var free: UIColor { .systemBlue }
    private var selected: UIColor { .systemOrange }
    private var conflict: UIColor { .systemRed }

    private func render(_ ctx: CGContext) {
        dimensionRects = []
        glyphRects = []
        drawGrid(ctx)
        drawReference(ctx)
        drawRegions(ctx)
        let failing = Set(model.report?.failing ?? [])
        var failingEntities = Set<Int>()
        for i in failing where model.data.constraints.indices.contains(i) {
            for e in model.data.constraints[i].entities { failingEntities.insert(e) }
        }
        let picked = Set(model.picked)
        for (i, e) in model.data.entities.enumerated() {
            let isSel = model.selection.contains(.entity(i)) || picked.contains(.entity(i))
            let color: UIColor = isSel ? selected : failingEntities.contains(i) ? conflict
                : e.construction ? .systemGray : model.isDefined(entity: i) ? ink : free
            drawEntity(ctx, e, color: color, width: isSel ? 2.5 : 1.6, dashed: e.construction)
        }
        drawConstraints(ctx, failing: failing)
        for (i, p) in model.data.points.enumerated() {
            let s = toScreen(p.v)
            let isSel = model.selection.contains(.point(i)) || picked.contains(.point(i))
            let used = i == 0 || model.data.entities.contains { $0.points.contains(i) }
            let r: CGFloat = isSel ? 4.5 : i == 0 ? 4 : used ? 2.6 : 3.2
            let color: UIColor = isSel ? selected : i == 0 ? ink : model.isDefined(point: i) ? ink : free
            ctx.setFillColor(color.cgColor)
            if i == 0 {
                ctx.setStrokeColor(color.cgColor)
                ctx.setLineWidth(1.2)
                ctx.strokeEllipse(in: CGRect(x: s.x - r, y: s.y - r, width: r * 2, height: r * 2))
                ctx.fillEllipse(in: CGRect(x: s.x - 1.5, y: s.y - 1.5, width: 3, height: 3))
            } else {
                ctx.fill(CGRect(x: s.x - r, y: s.y - r, width: r * 2, height: r * 2))
            }
        }
        drawDraft(ctx)
    }

    private func drawGrid(_ ctx: CGContext) {
        // Minor lines at least 10 points apart: 0.1, 0.5, 1, 5, 10 … mm.
        let steps: [Double] = [0.1, 0.5, 1, 5, 10, 50, 100, 500, 1000, 5000]
        let minor = steps.first { CGFloat($0) * scale >= 10 } ?? 5000
        let lead = minor / pow(10, floor(log10(minor)))
        let major = minor * (abs(lead - 5) < 0.01 ? 2 : 5)
        let lo = toModel(CGPoint(x: bounds.minX, y: bounds.maxY)), hi = toModel(CGPoint(x: bounds.maxX, y: bounds.minY))
        func lines(_ step: Double, color: UIColor, width: CGFloat) {
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(width)
            var x = (lo.x / step).rounded(.down) * step
            while x <= hi.x {
                let s = toScreen(SIMD2(x, 0)).x
                ctx.move(to: CGPoint(x: s, y: bounds.minY)); ctx.addLine(to: CGPoint(x: s, y: bounds.maxY))
                x += step
            }
            var y = (lo.y / step).rounded(.down) * step
            while y <= hi.y {
                let s = toScreen(SIMD2(0, y)).y
                ctx.move(to: CGPoint(x: bounds.minX, y: s)); ctx.addLine(to: CGPoint(x: bounds.maxX, y: s))
                y += step
            }
            ctx.strokePath()
        }
        lines(minor, color: UIColor.label.withAlphaComponent(0.05), width: 0.5)
        lines(major, color: UIColor.label.withAlphaComponent(0.1), width: 0.5)
        let o = toScreen(.zero)
        ctx.setLineWidth(1)
        ctx.setStrokeColor(UIColor.systemRed.withAlphaComponent(0.45).cgColor)
        ctx.move(to: CGPoint(x: bounds.minX, y: o.y)); ctx.addLine(to: CGPoint(x: bounds.maxX, y: o.y)); ctx.strokePath()
        ctx.setStrokeColor(UIColor.systemGreen.withAlphaComponent(0.45).cgColor)
        ctx.move(to: CGPoint(x: o.x, y: bounds.minY)); ctx.addLine(to: CGPoint(x: o.x, y: bounds.maxY)); ctx.strokePath()
        // Scale note in the corner.
        let label = "Grid \(Format.mm(minor))" as NSString
        label.draw(at: CGPoint(x: 12, y: bounds.maxY - 22), withAttributes: [
            .font: UIFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular), .foregroundColor: UIColor.secondaryLabel,
        ])
    }

    private func drawReference(_ ctx: CGContext) {
        guard !model.reference.isEmpty else { return }
        ctx.setStrokeColor(UIColor.label.withAlphaComponent(0.18).cgColor)
        ctx.setLineWidth(1)
        for poly in model.reference where poly.count >= 2 {
            ctx.move(to: toScreen(poly[0]))
            for p in poly.dropFirst() { ctx.addLine(to: toScreen(p)) }
        }
        ctx.strokePath()
    }

    private func drawRegions(_ ctx: CGContext) {
        ctx.setFillColor(UIColor.systemBlue.withAlphaComponent(0.07).cgColor)
        for r in model.regions {
            let path = CGMutablePath()
            for loop in [r.outer] + r.holes {
                guard let first = loop.outline.first, first.count >= 2 else { continue }
                path.move(to: toScreen(SIMD2(first[0], first[1])))
                for q in loop.outline.dropFirst() where q.count >= 2 { path.addLine(to: toScreen(SIMD2(q[0], q[1]))) }
                path.closeSubpath()
            }
            ctx.addPath(path)
            ctx.fillPath(using: .evenOdd)
        }
    }

    private func entityPath(_ e: SketchEntity) -> CGPath? {
        let path = CGMutablePath()
        switch e.kind {
        case .line:
            guard let a = model.point(e.a), let b = model.point(e.b) else { return nil }
            path.move(to: toScreen(a)); path.addLine(to: toScreen(b))
        case .circle:
            guard let c = model.point(e.center), let r = e.radius else { return nil }
            let s = toScreen(c), rr = CGFloat(r) * scale
            path.addEllipse(in: CGRect(x: s.x - rr, y: s.y - rr, width: rr * 2, height: rr * 2))
        case .arc:
            guard let c = model.point(e.center), let a = model.point(e.start), let b = model.point(e.end) else { return nil }
            let r = CGFloat(simd_length(a - c)) * scale
            let a0 = atan2(a.y - c.y, a.x - c.x), a1 = atan2(b.y - c.y, b.x - c.x)
            // Screen Y points down, so the sketch's counter-clockwise is clockwise here.
            path.addArc(center: toScreen(c), radius: r, startAngle: CGFloat(-a0), endAngle: CGFloat(-a1), clockwise: true)
        case .spline:
            let pts = model.data.splineSamples(e)
            guard let first = pts.first else { return nil }
            path.move(to: toScreen(first))
            for p in pts.dropFirst() { path.addLine(to: toScreen(p)) }
        }
        return path
    }

    private func drawEntity(_ ctx: CGContext, _ e: SketchEntity, color: UIColor, width: CGFloat, dashed: Bool) {
        guard let path = entityPath(e) else { return }
        ctx.saveGState()
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(width)
        ctx.setLineCap(.round)
        if dashed { ctx.setLineDash(phase: 0, lengths: [6, 4]) }
        ctx.addPath(path)
        ctx.strokePath()
        ctx.restoreGState()
    }

    private func midpoint(of e: Int) -> SIMD2<Double>? {
        guard model.data.entities.indices.contains(e) else { return nil }
        let ent = model.data.entities[e]
        switch ent.kind {
        case .line:
            guard let a = model.point(ent.a), let b = model.point(ent.b) else { return nil }
            return (a + b) / 2
        case .circle:
            guard let c = model.point(ent.center), let r = ent.radius else { return nil }
            return c + SIMD2(r * 0.707, r * 0.707)
        case .arc:
            guard let c = model.point(ent.center), let a = model.point(ent.start), let b = model.point(ent.end) else { return nil }
            let r = simd_length(a - c)
            let a0 = atan2(a.y - c.y, a.x - c.x)
            var a1 = atan2(b.y - c.y, b.x - c.x)
            if a1 <= a0 { a1 += 2 * .pi }
            let m = (a0 + a1) / 2
            return c + SIMD2(cos(m), sin(m)) * r
        case .spline:
            let pts = model.data.splineSamples(ent)
            return pts.isEmpty ? nil : pts[pts.count / 2]
        }
    }

    private func drawConstraints(_ ctx: CGContext, failing: Set<Int>) {
        var perEntity: [Int: Int] = [:]
        let font = UIFont.systemFont(ofSize: 10, weight: .semibold)
        for (i, c) in model.data.constraints.enumerated() {
            let isSel = model.selection.contains(.constraint(i))
            let color: UIColor = failing.contains(i) ? conflict : isSel ? selected : .secondaryLabel
            if c.kind.isDimension {
                drawDimension(ctx, c, index: i, color: failing.contains(i) ? conflict : isSel ? selected : ink)
                continue
            }
            let glyph: String
            switch c.kind {
            case .horizontal, .horizontalPoints: glyph = "H"
            case .vertical, .verticalPoints: glyph = "V"
            case .parallel: glyph = "∥"
            case .perpendicular: glyph = "⊥"
            case .tangent: glyph = "T"
            case .equal: glyph = "="
            case .collinear: glyph = "≡"
            case .concentric: glyph = "◎"
            case .midpoint: glyph = "M"
            case .symmetric: glyph = "S"
            case .fixed: glyph = "F"
            case .pointOnLine, .pointOnCircle: glyph = "∘"
            default: continue
            }
            let anchors: [SIMD2<Double>]
            if let line = c.line ?? c.circle, c.kind != .pointOnLine, c.kind != .pointOnCircle, c.kind != .midpoint, c.kind != .symmetric {
                anchors = [midpoint(of: line)].compactMap { $0 }
            } else if let a = c.a, let b = c.b {
                anchors = [midpoint(of: a), midpoint(of: b)].compactMap { $0 }
            } else if let p = c.p {
                anchors = [model.point(p)].compactMap { $0 }
            } else {
                anchors = []
            }
            for (k, anchor) in anchors.enumerated() {
                let key = (c.line ?? c.circle ?? (k == 0 ? c.a : c.b) ?? -1 - (c.p ?? 0))
                let n = perEntity[key, default: 0]
                perEntity[key] = n + 1
                let s = toScreen(anchor)
                let r = CGRect(x: s.x + 6 + CGFloat(n) * 15, y: s.y + 6, width: 13, height: 13)
                let bg = UIBezierPath(roundedRect: r, cornerRadius: 3)
                ctx.setFillColor(UIColor.secondarySystemBackground.cgColor)
                ctx.addPath(bg.cgPath); ctx.fillPath()
                ctx.setStrokeColor(color.withAlphaComponent(0.6).cgColor)
                ctx.setLineWidth(0.6)
                ctx.addPath(bg.cgPath); ctx.strokePath()
                let text = glyph as NSString
                let size = text.size(withAttributes: [.font: font])
                text.draw(at: CGPoint(x: r.midX - size.width / 2, y: r.midY - size.height / 2),
                          withAttributes: [.font: font, .foregroundColor: color])
                glyphRects.append((r, i))
            }
        }
    }

    private func drawLabel(_ ctx: CGContext, _ text: String, at p: CGPoint, color: UIColor, index: Int) {
        let font = UIFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        let s = text as NSString
        let size = s.size(withAttributes: [.font: font])
        let r = CGRect(x: p.x - size.width / 2 - 5, y: p.y - size.height / 2 - 2, width: size.width + 10, height: size.height + 4)
        let bg = UIBezierPath(roundedRect: r, cornerRadius: 5)
        ctx.setFillColor(UIColor.systemBackground.withAlphaComponent(0.92).cgColor)
        ctx.addPath(bg.cgPath); ctx.fillPath()
        ctx.setStrokeColor(color.withAlphaComponent(0.5).cgColor)
        ctx.setLineWidth(0.8)
        ctx.addPath(bg.cgPath); ctx.strokePath()
        s.draw(at: CGPoint(x: r.minX + 5, y: r.minY + 2), withAttributes: [.font: font, .foregroundColor: color])
        dimensionRects.append((r, index))
    }

    private func drawDimension(_ ctx: CGContext, _ c: SketchConstraint, index: Int, color: UIColor) {
        let fx = c.expression == nil ? "" : "ƒ "
        let value = c.value ?? 0
        ctx.saveGState()
        ctx.setStrokeColor(color.withAlphaComponent(0.7).cgColor)
        ctx.setLineWidth(0.8)
        defer { ctx.restoreGState() }
        func arrowLine(_ a: CGPoint, _ b: CGPoint) {
            ctx.move(to: a); ctx.addLine(to: b); ctx.strokePath()
            for (from, to) in [(a, b), (b, a)] {
                let ang = atan2(to.y - from.y, to.x - from.x)
                let l: CGFloat = 6
                ctx.move(to: from)
                ctx.addLine(to: CGPoint(x: from.x + l * cos(ang + 0.4), y: from.y + l * sin(ang + 0.4)))
                ctx.move(to: from)
                ctx.addLine(to: CGPoint(x: from.x + l * cos(ang - 0.4), y: from.y + l * sin(ang - 0.4)))
                ctx.strokePath()
            }
        }
        switch c.kind {
        case .length, .distance, .horizontalDistance, .verticalDistance:
            var a: SIMD2<Double>?, b: SIMD2<Double>?
            if c.kind == .length, let l = c.line, model.data.entities.indices.contains(l) {
                a = model.point(model.data.entities[l].a); b = model.point(model.data.entities[l].b)
            } else {
                a = model.point(c.p); b = model.point(c.q)
            }
            guard let pa = a, var pb = b else { return }
            if c.kind == .horizontalDistance { pb = SIMD2(pb.x, pa.y) }
            if c.kind == .verticalDistance { pb = SIMD2(pa.x, pb.y) }
            let d = pb - pa
            guard simd_length(d) > 1e-9 else { return }
            let n = SIMD2(-d.y, d.x) / simd_length(d)
            let off = n * Double(22 / scale)
            let sa = toScreen(pa + off), sb = toScreen(pb + off)
            ctx.move(to: toScreen(pa)); ctx.addLine(to: toScreen(pa + off * 1.2))
            ctx.move(to: toScreen(pb)); ctx.addLine(to: toScreen(pb + off * 1.2))
            ctx.strokePath()
            arrowLine(sa, sb)
            drawLabel(ctx, fx + Format.number(value, digits: 2), at: CGPoint(x: (sa.x + sb.x) / 2, y: (sa.y + sb.y) / 2), color: color, index: index)
        case .pointLineDistance:
            guard let p = model.point(c.p), let l = c.line, model.data.entities.indices.contains(l),
                  let a = model.point(model.data.entities[l].a), let b = model.point(model.data.entities[l].b) else { return }
            let u = simd_normalize(b - a)
            let foot = a + u * simd_dot(p - a, u)
            let sa = toScreen(p), sb = toScreen(foot)
            arrowLine(sa, sb)
            drawLabel(ctx, fx + Format.number(value, digits: 2), at: CGPoint(x: (sa.x + sb.x) / 2, y: (sa.y + sb.y) / 2), color: color, index: index)
        case .radius, .diameter:
            guard let e = c.circle, model.data.entities.indices.contains(e), let center = model.point(model.data.entities[e].center) else { return }
            let ent = model.data.entities[e]
            let r = ent.kind == .circle ? (ent.radius ?? 0) : simd_length((model.point(ent.start) ?? center) - center)
            let dir = SIMD2(0.7071, 0.7071)
            let rim = toScreen(center + dir * r)
            let s = toScreen(center)
            if c.kind == .diameter { arrowLine(toScreen(center - dir * r), rim) } else { arrowLine(s, rim) }
            let label = fx + (c.kind == .diameter ? "⌀" : "R") + Format.number(value, digits: 2)
            drawLabel(ctx, label, at: CGPoint(x: rim.x + 18, y: rim.y - 10), color: color, index: index)
        case .angle:
            guard let la = c.a, let lb = c.b, model.data.entities.indices.contains(la), model.data.entities.indices.contains(lb),
                  let a0 = model.point(model.data.entities[la].a), let a1 = model.point(model.data.entities[la].b),
                  let b0 = model.point(model.data.entities[lb].a), let b1 = model.point(model.data.entities[lb].b) else { return }
            // Where the two lines meet, or between them when they don't.
            let u = a1 - a0, v = b1 - b0
            let den = u.x * v.y - u.y * v.x
            var at = (a0 + a1 + b0 + b1) / 4
            if abs(den) > 1e-12 {
                let t = ((b0.x - a0.x) * v.y - (b0.y - a0.y) * v.x) / den
                at = a0 + u * t
            }
            let r = Double(36 / scale)
            let start = atan2(u.y, u.x)
            let sweep = value
            let path = CGMutablePath()
            path.addArc(center: toScreen(at), radius: CGFloat(r) * scale, startAngle: CGFloat(-start), endAngle: CGFloat(-(start + sweep)), clockwise: true)
            ctx.addPath(path); ctx.strokePath()
            let mid = start + sweep / 2
            let lp = toScreen(at + SIMD2(cos(mid), sin(mid)) * r * 1.5)
            drawLabel(ctx, fx + Format.degrees(value), at: lp, color: color, index: index)
        default:
            break
        }
    }

    private func drawDraft(_ ctx: CGContext) {
        guard model.tool.isDrawing else { return }
        // The shape being drawn looks like the shape it will be (solid, in
        // the sketch colour, as wide as finished lines), redrawn on every
        // touch move, with its size beside the finger.
        let color = UIColor.systemBlue
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(2)
        if let h = model.hover {
            let s = toScreen(h)
            ctx.setFillColor(color.cgColor)
            ctx.fillEllipse(in: CGRect(x: s.x - 4, y: s.y - 4, width: 8, height: 8))
        }
        // Dragging out a shape: the drag's start is its first point until the
        // finger lifts and the point is placed.
        var draft = model.draft
        if draft.isEmpty, moved, case .input = mode, let start = inputStart { draft = [start] }
        guard let h = model.hover else { return }
        var preview: String?
        switch model.tool {
        case .line:
            if let a = model.point(model.anchor) ?? draft.first {
                ctx.move(to: toScreen(a)); ctx.addLine(to: toScreen(h)); ctx.strokePath()
                let d = h - a
                preview = "\(Format.number(simd_length(d), digits: 2))  \(Format.degrees(atan2(d.y, d.x)))"
            }
        case .rectangle, .centerRectangle:
            guard let a = draft.first else { break }
            let lo: SIMD2<Double>, hi: SIMD2<Double>
            if model.tool == .rectangle { lo = simd_min(a, h); hi = simd_max(a, h) } else { let d = simd_abs(h - a); lo = a - d; hi = a + d }
            let r = CGRect(x: toScreen(lo).x, y: toScreen(hi).y, width: CGFloat(hi.x - lo.x) * scale, height: CGFloat(hi.y - lo.y) * scale)
            ctx.stroke(r)
            preview = "\(Format.number(hi.x - lo.x, digits: 2)) × \(Format.number(hi.y - lo.y, digits: 2))"
        case .circle, .polygon:
            guard let a = draft.first else { break }
            let r = CGFloat(simd_length(h - a)) * scale
            let s = toScreen(a)
            if model.tool == .circle {
                ctx.strokeEllipse(in: CGRect(x: s.x - r, y: s.y - r, width: r * 2, height: r * 2))
                preview = "⌀\(Format.number(simd_length(h - a) * 2, digits: 2))"
            } else {
                let n = max(3, model.polygonSides)
                let a0 = atan2(h.y - a.y, h.x - a.x)
                for k in 0...n {
                    let ang = a0 + Double(k) * 2 * .pi / Double(n)
                    let p = toScreen(a + SIMD2(cos(ang), sin(ang)) * simd_length(h - a))
                    if k == 0 { ctx.move(to: p) } else { ctx.addLine(to: p) }
                }
                ctx.strokePath()
                preview = "\(n) sides, R\(Format.number(simd_length(h - a), digits: 2))"
            }
        case .arc, .arc3, .slot:
            if draft.count == 1 {
                ctx.move(to: toScreen(draft[0])); ctx.addLine(to: toScreen(h)); ctx.strokePath()
                let len = Format.number(simd_length(h - draft[0]), digits: 2)
                switch model.tool {
                case .arc: preview = "R\(len)"
                case .slot: preview = "Length \(len)"
                default: preview = "Chord \(len)"
                }
            } else if draft.count == 2 {
                let tmp = [draft[0], draft[1], h]
                switch model.tool {
                case .arc:
                    let r = simd_length(tmp[1] - tmp[0])
                    let a0 = atan2(tmp[1].y - tmp[0].y, tmp[1].x - tmp[0].x), a1 = atan2(h.y - tmp[0].y, h.x - tmp[0].x)
                    let path = CGMutablePath()
                    path.addArc(center: toScreen(tmp[0]), radius: CGFloat(r) * scale, startAngle: CGFloat(-a0), endAngle: CGFloat(-a1), clockwise: true)
                    ctx.addPath(path); ctx.strokePath()
                    var sweep = a1 - a0
                    if sweep <= 0 { sweep += 2 * .pi }
                    preview = "R\(Format.number(r, digits: 2))  \(Format.degrees(sweep))"
                case .arc3:
                    if let c = circumcenter(tmp[0], tmp[1], h) {
                        let r = simd_length(tmp[0] - c)
                        let ccw = angleWithin(h - c, from: tmp[0] - c, to: tmp[1] - c)
                        let (s, e) = ccw ? (tmp[0], tmp[1]) : (tmp[1], tmp[0])
                        let path = CGMutablePath()
                        path.addArc(center: toScreen(c), radius: CGFloat(r) * scale, startAngle: CGFloat(-atan2(s.y - c.y, s.x - c.x)),
                                    endAngle: CGFloat(-atan2(e.y - c.y, e.x - c.x)), clockwise: true)
                        ctx.addPath(path); ctx.strokePath()
                    }
                default:
                    let axis = tmp[1] - tmp[0]
                    if simd_length(axis) > 1e-9 {
                        let u = simd_normalize(axis), n = SIMD2(-u.y, u.x)
                        let r = abs(simd_dot(h - tmp[0], n))
                        for side in [1.0, -1.0] {
                            ctx.move(to: toScreen(tmp[0] + n * r * side)); ctx.addLine(to: toScreen(tmp[1] + n * r * side))
                        }
                        ctx.strokePath()
                        for c in [tmp[0], tmp[1]] {
                            let s = toScreen(c), rr = CGFloat(r) * scale
                            ctx.strokeEllipse(in: CGRect(x: s.x - rr, y: s.y - rr, width: rr * 2, height: rr * 2))
                        }
                    }
                }
            }
        case .spline:
            guard !draft.isEmpty else { break }
            let pts = SplineCurve.samples(draft + [h], closed: false)
            ctx.move(to: toScreen(pts[0]))
            for q in pts.dropFirst() { ctx.addLine(to: toScreen(q)) }
            ctx.strokePath()
            ctx.setLineDash(phase: 0, lengths: [])
            ctx.setFillColor(color.cgColor)
            for q in draft {
                let s = toScreen(q)
                ctx.fillEllipse(in: CGRect(x: s.x - 3.5, y: s.y - 3.5, width: 7, height: 7))
            }
            preview = draft.count >= 3 ? "Tap the first point to close" : "\(draft.count) points"
        default:
            break
        }
        if let preview {
            // Above and to the left of the point, where a finger or Pencil
            // doesn't cover it, on a plate so it reads over any geometry.
            let s = toScreen(h)
            let font = UIFont.monospacedDigitSystemFont(ofSize: 15, weight: .semibold)
            let text = preview as NSString
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.label]
            let size = text.size(withAttributes: attrs)
            var box = CGRect(x: s.x - size.width - 24, y: s.y - size.height - 40, width: size.width + 14, height: size.height + 8)
            if box.minX < 8 { box.origin.x = s.x + 16 }
            if box.minY < 8 { box.origin.y = s.y + 24 }
            ctx.setLineDash(phase: 0, lengths: [])
            ctx.setFillColor(UIColor.secondarySystemBackground.withAlphaComponent(0.95).cgColor)
            ctx.addPath(UIBezierPath(roundedRect: box, cornerRadius: 6).cgPath)
            ctx.fillPath()
            ctx.setStrokeColor(UIColor.separator.cgColor)
            ctx.setLineWidth(0.5)
            ctx.addPath(UIBezierPath(roundedRect: box, cornerRadius: 6).cgPath)
            ctx.strokePath()
            text.draw(at: CGPoint(x: box.minX + 7, y: box.minY + 4), withAttributes: attrs)
        }
    }
}
