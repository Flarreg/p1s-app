import CoreMotion
import CoreText
import ImageIO
import PhotosUI
import SwiftUI

// More Playground tools. Shared pieces (BedCanvas, StartRoutine, the
// runner) are in PlaygroundView.swift; they're fileprivate there, so these
// tools use their own small copies of the few helpers they need.

private let bedCentre = BedPoint(x: 128, y: 128)

private func feed(_ mmPerSecond: Double) -> UInt32 { UInt32(max(60, min(12_000, mmPerSecond * 60))) }

/// Batches a path into steps of a few seconds for the runner.
func playgroundSteps(_ points: [BedPoint], lift: Float, mmPerSecond: Double) -> [PlaygroundRunner.Step] {
    guard points.count >= 2 else { return [] }
    let f = feed(mmPerSecond)
    var steps: [PlaygroundRunner.Step] = []
    var batch: [BedPoint] = [points[0]]
    var length = 0.0
    var first = true
    func flush() {
        guard batch.count >= 2 else { return }
        let pts = batch
        let l = first ? lift : 0
        let step: PlaygroundRunner.Step = (length / mmPerSecond + (first ? Double(lift) / 10 : 0), { try await $0.tracePath(points: pts, liftMm: l, feedMmMin: f) })
        steps.append(step)
        first = false
    }
    for p in points.dropFirst() {
        let q = batch[batch.count - 1]
        length += hypot(Double(p.x - q.x), Double(p.y - q.y))
        batch.append(p)
        if length / mmPerSecond >= 3 || batch.count >= 200 {
            flush()
            batch = [p]
            length = 0
        }
    }
    flush()
    return steps
}

/// Start button with a confirm, for these tools.
struct PlaygroundStart: View {
    let title: String
    let detail: String
    var enabled = true
    let steps: () -> [PlaygroundRunner.Step]
    @Environment(PrinterModel.self) private var model
    @Environment(PlaygroundRunner.self) private var runner
    @State private var confirm = false

    var body: some View {
        let canStart = enabled && model.playgroundReady && !runner.running
        VStack(spacing: 6) {
            Group {
                // Not ready: a grey button that still reads on the dark bar
                // (a disabled filled one was nearly invisible), and why.
                if canStart {
                    Button { confirm = true } label: { Text(title).frame(maxWidth: .infinity) }
                        .buttonStyle(.borderedProminent)
                } else {
                    Button { confirm = true } label: { Text(title).frame(maxWidth: .infinity) }
                        .buttonStyle(.bordered)
                        .disabled(true)
                }
            }
            .controlSize(.large)
            if !canStart, let why = runner.running ? "Running. Stop is at the bottom of the screen." : model.playgroundBlocker {
                Text(why).font(.footnote).foregroundStyle(.secondary)
            }
        }
            .confirmationDialog("\(title)?", isPresented: $confirm, titleVisibility: .visible) {
                Button("Start") { runner.run(title, model: model, steps: steps()) }
            } message: {
                Text(detail + " Keep hands out of the printer. Stop is at the bottom of the screen.")
            }
    }
}

/// The bed from above with a path, for previews.
/// What a tool shows before there's anything to work with: a picture of
/// the idea, one line on what to do and one on what comes out.
struct ToolEmpty: View {
    let icon: String
    let title: String
    let detail: String

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(title).font(.headline).multilineTextAlignment(.center)
            Text(detail)
                .font(.subheadline).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
    }
}

/// One layout for the Playground tools that trace a path: settings, a
/// preview of the path on the bed, and the start button. Side by side on a
/// wide screen, the preview under the settings otherwise; the start button
/// always sits full width at the bottom.
struct ToolSplit<Controls: View, Preview: View, Action: View>: View {
    @ViewBuilder var controls: Controls
    @ViewBuilder var preview: Preview
    @ViewBuilder var action: Action

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width > geo.size.height && geo.size.width >= 760
            Group {
                if wide {
                    HStack(alignment: .top, spacing: 0) {
                        Form { controls }
                            .formStyle(.grouped)
                            .frame(width: min(geo.size.width * 0.45, 460))
                        // On a card, like the controls beside it, so the
                        // two halves read as one page.
                        VStack(spacing: 12) { preview }
                            .padding(16)
                            .frame(maxWidth: .infinity)
                            .contentSurface(in: DS.card)
                            .padding(.top, 20).padding(.trailing, 20)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    }
                } else {
                    Form {
                        controls
                        Section { preview }
                    }
                    .formStyle(.grouped)
                }
            }
            .safeAreaInset(edge: .bottom) {
                action
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity)
                    // The bar material, so the bottom matches the screen's
                    // background on every tool.
                    .background(.bar)
            }
        }
    }
}

struct PathPreview: View {
    let path: [BedPoint]
    /// Shown on the empty bed until there's a path.
    var empty = "Choose a print to see its path here."

    var body: some View {
        Canvas { ctx, size in
            let s = min(size.width, size.height)
            let bed = CGRect(x: (size.width - s) / 2, y: (size.height - s) / 2, width: s, height: s)
            ctx.fill(Path(roundedRect: bed, cornerRadius: 8), with: .color(.primary.opacity(0.06)))
            guard path.count >= 2 else { return }
            func p(_ b: BedPoint) -> CGPoint { CGPoint(x: bed.minX + CGFloat(b.x) / 256 * s, y: bed.maxY - CGFloat(b.y) / 256 * s) }
            var line = Path()
            line.move(to: p(path[0]))
            for b in path.dropFirst() { line.addLine(to: p(b)) }
            ctx.stroke(line, with: .color(Color.appAccent), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        }
        .aspectRatio(1, contentMode: .fit)
        .overlay {
            if path.count < 2 {
                Text(empty)
                    .font(.subheadline).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(24)
            }
        }
        .frame(maxHeight: 380)
        .frame(maxWidth: .infinity)
        .accessibilityLabel(path.count < 2 ? empty : "Preview of the path on the bed, \(path.count) points")
    }
}

private var lift: Float { Float(SettingsRegistry.double(SettingKey.traceLift)) }
private var traceSpeed: Double { SettingsRegistry.double(SettingKey.traceSpeed) }

// MARK: - Write text

struct WriteTextTool: View {
    @State private var text = "Hello"
    @State private var width: Double = 120

    private var path: [BedPoint] { textPath(text, widthMM: width) }

    var body: some View {
        let p = path
        ToolSplit {
            Section {
                TextField("Text", text: $text)
                LabeledContent("Width", value: "\(Int(width)) mm")
                Slider(value: $width, in: 30...220, step: 5)
            } footer: {
                Text("Letter outlines in the air, with no filament. Short words work best.")
            }
        } preview: {
            PathPreview(path: p, empty: "Type some text to see it here.")
        } action: {
            PlaygroundStart(title: "Write it", detail: "The bed lowers \(Int(lift)) mm, then the toolhead writes \u{201C}\(text)\u{201D}.",
                            enabled: p.count >= 2) {
                playgroundSteps(p, lift: lift, mmPerSecond: traceSpeed)
            }
        }
    }
}

/// One glyph's outline as polylines, curves flattened, moved by `offset`.
private func glyphStrokes(_ path: CGPath, offset: CGPoint) -> [[CGPoint]] {
    var strokes: [[CGPoint]] = []
    var current: [CGPoint] = []
    var last = CGPoint.zero
    func add(_ p: CGPoint) { current.append(CGPoint(x: p.x + offset.x, y: p.y + offset.y)) }
    path.applyWithBlock { (el: UnsafePointer<CGPathElement>) in
        let e: CGPathElement = el.pointee
        let pts: UnsafeMutablePointer<CGPoint> = e.points
        switch e.type {
        case .moveToPoint:
            if current.count > 1 { strokes.append(current) }
            current = []
            add(pts[0])
            last = pts[0]
        case .addLineToPoint:
            add(pts[0])
            last = pts[0]
        case .addQuadCurveToPoint:
            for k in 1...6 { add(quadPoint(last, pts[0], pts[1], CGFloat(k) / 6)) }
            last = pts[1]
        case .addCurveToPoint:
            for k in 1...8 { add(cubicPoint(last, pts[0], pts[1], pts[2], CGFloat(k) / 8)) }
            last = pts[2]
        case .closeSubpath:
            if let f = current.first { current.append(f) }
        @unknown default:
            break
        }
    }
    if current.count > 1 { strokes.append(current) }
    return strokes
}

private func quadPoint(_ p0: CGPoint, _ p1: CGPoint, _ p2: CGPoint, _ t: CGFloat) -> CGPoint {
    let u: CGFloat = 1 - t
    let a: CGFloat = u * u
    let b: CGFloat = 2 * u * t
    let c: CGFloat = t * t
    let x: CGFloat = a * p0.x + b * p1.x + c * p2.x
    let y: CGFloat = a * p0.y + b * p1.y + c * p2.y
    return CGPoint(x: x, y: y)
}

private func cubicPoint(_ p0: CGPoint, _ p1: CGPoint, _ p2: CGPoint, _ p3: CGPoint, _ t: CGFloat) -> CGPoint {
    let u: CGFloat = 1 - t
    let a: CGFloat = u * u * u
    let b: CGFloat = 3 * u * u * t
    let c: CGFloat = 3 * u * t * t
    let d: CGFloat = t * t * t
    let x: CGFloat = a * p0.x + b * p1.x + c * p2.x + d * p3.x
    let y: CGFloat = a * p0.y + b * p1.y + c * p2.y + d * p3.y
    return CGPoint(x: x, y: y)
}

/// Glyph outlines from the system font, flattened and fitted to `widthMM`
/// at the bed centre, at most 500 points.
func textPath(_ text: String, widthMM: Double) -> [BedPoint] {
    let trimmed = String(text.prefix(24))
    guard !trimmed.trimmingCharacters(in: .whitespaces).isEmpty else { return [] }
    let font = CTFontCreateWithName("Helvetica-Bold" as CFString, 100, nil)
    let attr = NSAttributedString(string: trimmed, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
    let line = CTLineCreateWithAttributedString(attr)
    let runs = CTLineGetGlyphRuns(line) as? [CTRun] ?? []
    var strokes: [[CGPoint]] = []
    for run in runs {
        let count = CTRunGetGlyphCount(run)
        var glyphs = [CGGlyph](repeating: 0, count: count)
        var positions = [CGPoint](repeating: .zero, count: count)
        CTRunGetGlyphs(run, CFRange(location: 0, length: count), &glyphs)
        CTRunGetPositions(run, CFRange(location: 0, length: count), &positions)
        for (g, pos) in zip(glyphs, positions) {
            guard let path = CTFontCreatePathForGlyph(font, g, nil) else { continue }
            strokes += glyphStrokes(path, offset: pos)
        }
    }
    let all = strokes.flatMap { $0 }
    guard let minX = all.map(\.x).min(), let maxX = all.map(\.x).max(),
          let minY = all.map(\.y).min(), let maxY = all.map(\.y).max(), maxX > minX else { return [] }
    let scale = widthMM / Double(maxX - minX)
    let height = Double(maxY - minY) * scale
    let ox = 128 - widthMM / 2, oy = 128 - height / 2
    let pts = all.map { BedPoint(x: Float(ox + Double($0.x - minX) * scale), y: Float(oy + Double($0.y - minY) * scale)) }
    return simplifyPath(points: pts, maxPoints: 500)
}

// MARK: - Etch A Sketch

struct EtchTool: View {
    @Environment(PrinterModel.self) private var model
    @State private var leftAngle: Double = 0
    @State private var rightAngle: Double = 0
    @State private var pendingX: Double = 0
    @State private var pendingY: Double = 0
    @State private var armed = false

    var body: some View {
        ToolSplit {
            Section {
                Toggle("Dials move the toolhead", isOn: $armed)
                    .disabled(!model.playgroundReady)
            } footer: {
                Text("Turn this on, then turn the dials: left for left and right, right for front and back. 10° is 1 mm. Turn it off and the dials do nothing.")
            }
        } preview: {
            HStack(spacing: 60) {
                Dial(title: "Left · Right", angle: $leftAngle) { delta in nudge(x: delta / 10, y: 0) }
                Dial(title: "Front · Back", angle: $rightAngle) { delta in nudge(x: 0, y: delta / 10) }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .disabled(!armed || !model.playgroundReady)
            .opacity(armed && model.playgroundReady ? 1 : 0.5)
        } action: {
            // The dials act as you turn them, so the bottom shows what the
            // printer did with the last turn rather than a start button.
            // Says what's in the way first, so it never asks for a turn
            // that would do nothing.
            CommandStatus(key: "move", idle: model.playgroundBlocker
                ?? (armed ? "Turn a dial to move the toolhead." : "Turn on Dials move the toolhead first."))
                .font(.subheadline)
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .onDisappear { armed = false }
    }

    private func nudge(x: Double, y: Double) {
        pendingX += x
        pendingY += y
        // One move at a time; turns while a move is on its way add up.
        guard model.commandStates["move"] != .sending, abs(pendingX) >= 1 || abs(pendingY) >= 1 else { return }
        let dx = Float(pendingX.rounded()), dy = Float(pendingY.rounded())
        pendingX -= Double(dx)
        pendingY -= Double(dy)
        model.perform("Move", key: "move") { try await $0.jogAt(x: dx, y: dy, z: 0, feedMmMin: 3000) }
    }
}

private struct Dial: View {
    let title: String
    @Binding var angle: Double
    let turned: (Double) -> Void
    @State private var last: Double?

    var body: some View {
        VStack(spacing: 10) {
            ZStack {
                Circle().fill(Color.primary.opacity(0.08))
                Capsule().fill(Color.appAccent).frame(width: 6, height: 40).offset(y: -50)
                    .rotationEffect(.degrees(angle))
            }
            .frame(width: 160, height: 160)
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                let c = CGPoint(x: 80, y: 80)
                let a = atan2(v.location.y - c.y, v.location.x - c.x) * 180 / .pi
                if let l = last {
                    var d = a - l
                    if d > 180 { d -= 360 }
                    if d < -180 { d += 360 }
                    angle += d
                    turned(d)
                }
                last = a
            }.onEnded { _ in last = nil })
            Text(title).font(.subheadline).foregroundStyle(.secondary)
        }
        .accessibilityElement()
        .accessibilityLabel(title)
        .accessibilityAdjustableAction { dir in
            let d: Double = dir == .increment ? 10 : -10
            angle += d
            turned(d)
        }
    }
}

// MARK: - Tilt to steer

struct TiltTool: View {
    @Environment(PrinterModel.self) private var model
    @State private var motion = CMMotionManager()
    @State private var holding = false
    @State private var tilt = CGSize.zero
    @State private var timer: Task<Void, Never>?

    var body: some View {
        // Centred in the page like the other single-control tools, with
        // the note at body size rather than a footnote at the top.
        let usable = model.playgroundReady && motion.isDeviceMotionAvailable
        VStack(spacing: 24) {
            ZStack {
                Circle().stroke(Color.secondary.opacity(0.3), lineWidth: 2)
                Circle().fill(Color.appAccent).frame(width: 28, height: 28)
                    .offset(x: tilt.width * 110, y: -tilt.height * 110)
            }
            .frame(width: 260, height: 260)
            Text(motion.isDeviceMotionAvailable
                 ? "Hold the button and tilt the iPad. Let go and it stops. Small tilts are ignored."
                 : "This iPad doesn't report its tilt, so steering by tilt isn't available.")
                .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 440)
            Text("Hold to steer")
                .font(.headline)
                .frame(width: 240, height: 56)
                .background(holding ? Color.appAccent : Color.primary.opacity(0.1), in: RoundedRectangle(cornerRadius: 16))
                .foregroundStyle(holding ? Color.white : Color.primary)
                .gesture(DragGesture(minimumDistance: 0).onChanged { _ in start() }.onEnded { _ in stop() })
                .opacity(usable ? 1 : 0.4)
                .allowsHitTesting(usable)
                .accessibilityLabel("Hold to steer")
            CommandStatus(key: "move")
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onDisappear { stop() }
    }

    private func start() {
        guard !holding, model.playgroundReady, motion.isDeviceMotionAvailable else { return }
        holding = true
        motion.deviceMotionUpdateInterval = 1.0 / 30
        motion.startDeviceMotionUpdates()
        timer = Task { @MainActor in
            while !Task.isCancelled {
                if let g = motion.deviceMotion?.gravity {
                    tilt = CGSize(width: g.x, height: g.y)
                    let dx = abs(g.x) > 0.12 ? Float(g.x * 8) : 0
                    let dy = abs(g.y) > 0.12 ? Float(g.y * 8) : 0
                    if (dx != 0 || dy != 0) && model.commandStates["move"] != .sending {
                        model.perform("Move", key: "move") { try await $0.jogAt(x: dx, y: dy, z: 0, feedMmMin: 4800) }
                    }
                }
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    private func stop() {
        holding = false
        timer?.cancel()
        timer = nil
        motion.stopDeviceMotionUpdates()
        tilt = .zero
    }
}

// MARK: - Spirograph

struct SpirographTool: View {
    @State private var big: Double = 80
    @State private var small: Double = 31
    @State private var pen: Double = 45
    @State private var size: Double = 160

    private var path: [BedPoint] {
        // A hypotrochoid: a pen on a small wheel rolling inside a big one.
        let R = big, r = max(small, 1), d = pen
        let turns = Int(r / Double(gcd(Int(R), Int(r)))).clamped(1, 60)
        let n = 900
        var pts: [(Double, Double)] = []
        for k in 0...n {
            let t = Double(k) / Double(n) * 2 * .pi * Double(turns)
            pts.append(((R - r) * cos(t) + d * cos((R - r) / r * t), (R - r) * sin(t) - d * sin((R - r) / r * t)))
        }
        let reach = pts.map { max(abs($0.0), abs($0.1)) }.max() ?? 1
        let scale = size / 2 / max(reach, 1)
        let raw = pts.map { BedPoint(x: Float(128 + $0.0 * scale), y: Float(128 + $0.1 * scale)) }
        return simplifyPath(points: raw, maxPoints: 500)
    }

    var body: some View {
        let p = path
        ToolSplit {
            Section {
                slider("Big wheel", $big, 40...120)
                slider("Small wheel", $small, 5...79)
                slider("Pen", $pen, 5...80)
                slider("Size (mm)", $size, 40...220)
            }
        } preview: {
            PathPreview(path: p)
        } action: {
            PlaygroundStart(title: "Trace it", detail: "The bed lowers \(Int(lift)) mm, then the toolhead traces the pattern.",
                            enabled: p.count >= 2) {
                playgroundSteps(p, lift: lift, mmPerSecond: traceSpeed)
            }
        }
    }

    private func slider(_ title: String, _ v: Binding<Double>, _ range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading) {
            LabeledContent(title, value: "\(Int(v.wrappedValue))")
            Slider(value: v, in: range, step: 1)
        }
    }
}

private func gcd(_ a: Int, _ b: Int) -> Int { b == 0 ? max(a, 1) : gcd(b, a % b) }

private extension Int {
    func clamped(_ lo: Int, _ hi: Int) -> Int { Swift.min(Swift.max(self, lo), hi) }
}

// MARK: - Ghost replay

struct GhostTool: View {
    @Environment(LibraryModel.self) private var library
    @State private var modelID: String?
    @State private var layer: Double = 1
    @State private var path: [BedPoint] = []
    @State private var loading = false

    var body: some View {
        ToolSplit {
            Section {
                Picker("Print", selection: $modelID) {
                    Text("Choose…").tag(String?.none)
                    ForEach(library.models, id: \.id) { Text($0.name).tag(Optional($0.id)) }
                }
                LabeledContent("Layer", value: "\(Int(layer))")
                Slider(value: $layer, in: 1...200, step: 1) { editing in if !editing { load() } }
                    .disabled(modelID == nil)
            } footer: {
                Text("Replays one layer of a sliced file above the bed, with no filament, simplified to 500 points.")
            }
        } preview: {
            if loading { ProgressView() }
            PathPreview(path: path)
        } action: {
            PlaygroundStart(title: "Replay it", detail: "The bed lowers \(Int(lift)) mm, then the toolhead follows layer \(Int(layer)).",
                            enabled: path.count >= 2) {
                playgroundSteps(path, lift: lift, mmPerSecond: traceSpeed)
            }
        }
        .onChange(of: modelID) { _, _ in load() }
    }

    private func load() {
        guard let id = modelID, let m = library.models.first(where: { $0.id == id }), let data = library.data(for: m) else {
            path = []
            return
        }
        loading = true
        let name = m.name.hasSuffix(".3mf") ? m.name : m.name + ".gcode.3mf"
        let plate = m.plates.first?.index ?? 1
        let l = UInt32(max(0, layer - 1))
        Task {
            let p = await Task.detached { ghostLayerPath(fileName: name, bytes: data, plate: plate, layer: l, maxPoints: 500) }.value
            path = p
            loading = false
        }
    }
}

// MARK: - Speed run

struct SpeedRunTool: View {
    @State private var speed: Double = 150
    @State private var laps: Double = 3

    private var path: [BedPoint] {
        let m: Float = 40, w: Float = 256
        let lap = [BedPoint(x: m, y: m), BedPoint(x: w - m, y: m), BedPoint(x: m, y: w - m), BedPoint(x: w - m, y: w - m), BedPoint(x: m, y: m)]
        return Array(repeating: lap, count: Int(laps)).flatMap { $0 }
    }

    var body: some View {
        ToolSplit {
            Section {
                LabeledContent("Speed", value: "\(Int(speed)) mm/s")
                Slider(value: $speed, in: 50...200, step: 10)
                LabeledContent("Laps", value: "\(Int(laps))")
                Slider(value: $laps, in: 1...10, step: 1)
            } footer: {
                Text("An hourglass pattern at the speed you pick, up to 200 mm/s, the most the app sends. The printer limits acceleration itself, so short moves won't reach full speed. The printer doesn't report its real speed, so this is the speed the app asks for.")
            }
        } preview: {
            PathPreview(path: path)
        } action: {
            PlaygroundStart(title: "Run it", detail: "The bed lowers \(Int(lift)) mm, then the toolhead runs \(Int(laps)) laps at \(Int(speed)) mm/s. It's loud.") {
                playgroundSteps(path, lift: lift, mmPerSecond: speed)
            }
        }
    }
}

// MARK: - Shake test

struct ShakeTool: View {
    @Environment(PlaygroundRunner.self) private var runner
    @State private var marked: [Int] = []
    private static let frequencies = Array(stride(from: 10, through: 100, by: 10))

    var body: some View {
        ToolSplit {
            Section {
                LabeledContent("Speeds", value: "10 to 100 shakes a second")
                LabeledContent("Steps", value: "\(Self.frequencies.count), two seconds each")
                LabeledContent("Takes", value: "about \(Self.frequencies.count * 2) s")
            } footer: {
                Text("Listen and tap when something rattles. Frequencies are what the app asks for; the printer's acceleration limits soften the higher ones.")
            }
            if !marked.isEmpty {
                Section("Rattled at") {
                    ForEach(marked, id: \.self) { Text("about \($0) Hz") }
                    Button("Clear") { marked = [] }
                }
            }
        } preview: {
            if runner.running, runner.total > 0 {
                let f = Self.frequencies[min(runner.done, Self.frequencies.count - 1)]
                VStack(spacing: 14) {
                    Text("About \(f) shakes a second").font(.title2.weight(.semibold)).monospacedDigit()
                    Button("It rattles at this speed") { if !marked.contains(f) { marked.append(f) } }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
            } else {
                ToolEmpty(icon: "waveform.path",
                          title: "Find what rattles",
                          detail: "The toolhead shakes half a millimeter at the center of the bed, faster every two seconds.")
            }
        } action: {
            PlaygroundStart(title: "Start the sweep", detail: "The toolhead shakes left and right by half a millimeter at the center of the bed, from 10 to 100 shakes a second, two seconds each.") {
                Self.frequencies.map { f -> PlaygroundRunner.Step in
                    let a: Float = 0.5
                    let v = Double(4 * a) * Double(f)
                    let n = max(2, Int(2 * Double(f) * 2))
                    let pts = (0...n).map { k in BedPoint(x: 128 + (k % 2 == 0 ? -a : a), y: 128) }
                    let step: PlaygroundRunner.Step = (2.0, { try await $0.tracePath(points: pts, liftMm: 0, feedMmMin: feed(v)) })
                    return step
                }
            }
        }
    }
}

// MARK: - Make a print

/// The filament these prints are sliced for: the loaded one when the
/// printer says what it is, PLA otherwise.
struct MakeFilament {
    let material: MakeMaterial
    /// What to show: "PLA, from AMS slot 2" and so on.
    let source: String
    /// Set when the loaded filament isn't one these simple prints are tuned for.
    let problem: String?

    init(status: StatusSnapshot?) {
        var tray: Tray?
        if let s = status, let i = s.activeTray {
            tray = i == 254 ? s.externalSpool : s.ams.flatMap(\.trays).first { $0.index == i }
        }
        // Nothing in the nozzle yet: the first AMS slot with filament in it
        // is what the printer would load.
        var firstLoaded = false
        if tray == nil, let s = status,
           let t = s.ams.flatMap(\.trays).first(where: { $0.loaded && ($0.material ?? "").isEmpty == false }) {
            tray = t
            firstLoaded = true
        }
        let kind = (tray?.material ?? "PLA").uppercased()
        let petg = kind.hasPrefix("PETG")
        let nozzle: UInt32
        if let lo = tray?.nozzleTempMin, let hi = tray?.nozzleTempMax, lo > 0, hi >= lo {
            nozzle = UInt32((Int(lo) + Int(hi)) / 2)
        } else {
            nozzle = petg ? 250 : 220
        }
        material = MakeMaterial(material: petg ? "PETG" : "PLA", colorHex: tray?.colorHex ?? "FFFFFF",
                                nozzleC: nozzle, bedC: petg ? 70 : 55)
        if let tray {
            let slot = tray.index == 254 ? "the external spool" : "AMS slot \(tray.index % 4 + 1)"
            source = firstLoaded
                ? "\(tray.material ?? "Unknown"), from \(slot), the first slot with filament"
                : "\(tray.material ?? "Unknown"), from \(slot)"
        } else {
            source = "PLA: no filament is loaded yet, so it's set up for PLA"
        }
        problem = kind.hasPrefix("PLA") || petg ? nil
            : "These quick prints are set up for PLA or PETG, and \(tray?.material ?? "this filament") is loaded. Load PLA or PETG first."
    }
}

/// A picture shrunk and turned grey for the Rust side. Row 0 is the top.
struct GreyPicture {
    let pixels: [UInt8]
    let width: Int
    let height: Int
    let preview: UIImage

    /// Decodes straight to a small size, so a 48 MP photo never sits in
    /// memory at full size.
    init?(data: Data, maxSide: Int) {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSide,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        let w = cg.width, h = cg.height
        guard w > 1, h > 1 else { return nil }
        var px = [UInt8](repeating: 255, count: w * h)
        let drawn = px.withUnsafeMutableBytes { buf -> CGImage? in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
            // Transparent parts count as white, so they're left out.
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return ctx.makeImage()
        }
        guard let drawn else { return nil }
        pixels = px
        width = w
        height = h
        preview = UIImage(cgImage: drawn)
    }
}

/// Picks a picture from Photos or Files.
private struct PicturePicker: View {
    let maxSide: Int
    @Binding var picture: GreyPicture?
    @Binding var error: String?
    @State private var item: PhotosPickerItem?
    @State private var importing = false

    var body: some View {
        HStack {
            PhotosPicker(selection: $item, matching: .images) {
                Label(picture == nil ? "Choose a photo" : "Choose another photo", systemImage: "photo.on.rectangle")
            }
            Spacer()
            Button("From Files", systemImage: "folder") { importing = true }
        }
        .onChange(of: item) { _, new in
            guard let new else { return }
            Task {
                let data = try? await new.loadTransferable(type: Data.self)
                await take(data, name: "that photo")
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.image]) { result in
            guard case .success(let url) = result else { return }
            let access = url.startAccessingSecurityScopedResource()
            let data = try? Data(contentsOf: url)
            if access { url.stopAccessingSecurityScopedResource() }
            Task { await take(data, name: url.lastPathComponent) }
        }
    }

    private func take(_ data: Data?, name: String) async {
        let side = maxSide
        let decoded: GreyPicture? = await Task.detached(priority: .userInitiated) {
            data.flatMap { GreyPicture(data: $0, maxSide: side) }
        }.value
        if let decoded {
            picture = decoded
            error = nil
        } else {
            error = "Couldn't open \(name) as a picture. Try a JPEG, PNG or HEIC."
        }
    }
}

/// Size, time and filament for a made print, and the button that takes it
/// to the print screen, where the preview, checks and confirm happen.
private struct MadeSummary: View {
    let made: MadePrint
    @Environment(Router.self) private var router

    var body: some View {
        Section {
            LabeledContent("Size", value: "\(mm(made.widthMm)) × \(mm(made.depthMm)) × \(mm(made.heightMm)) mm")
            LabeledContent("Print time", value: Format.duration(minutes: made.minutes))
            LabeledContent("Filament", value: "\(Format.number(made.grams, digits: 1)) g")
            LabeledContent("Layers", value: "\(made.layers)")
            Button("Open in Print", systemImage: "printer") {
                router.incomingData = .init(data: Data(made.bytes), name: made.fileName)
                router.section = .print
            }
            .buttonStyle(.borderedProminent)
        } header: {
            Text("Ready to print")
        } footer: {
            Text("Nothing prints yet. The print screen shows it in 3D and asks before starting. Time and filament are this app's own estimate, so treat them as rough.")
        }
    }

    private func mm(_ v: Double) -> String { Format.number(v, digits: v < 10 ? 1 : 0) }
}

/// Runs a make function off the main thread.
@MainActor
@Observable
final class MakeJob {
    private(set) var made: MadePrint?
    private(set) var working = false
    var error: String?
    private var task: Task<Void, Never>?

    func run(_ make: @escaping @Sendable () throws -> MadePrint) {
        task?.cancel()
        working = true
        error = nil
        task = Task { @MainActor [weak self] in
            let result = await Task.detached(priority: .userInitiated) { Result { try make() } }.value
            guard let self, !Task.isCancelled else { return }
            self.working = false
            switch result {
            case .success(let m): self.made = m
            case .failure(let e):
                self.made = nil
                self.error = "Couldn't make the print: \(describe(e))"
            }
        }
    }

    func clear() {
        task?.cancel()
        made = nil
        working = false
    }
}

private struct FilamentLine: View {
    let filament: MakeFilament

    var body: some View {
        LabeledContent("Filament", value: filament.source)
        if let problem = filament.problem {
            Text(problem).font(.footnote).foregroundStyle(.statusOrange)
        }
    }
}

// MARK: Draw and print

struct DrawPrintTool: View {
    @Environment(PrinterModel.self) private var model
    @State private var strokes: [[BedPoint]] = []
    @State private var live: [CGPoint] = []
    @State private var lineMM: Double = 2
    @State private var heightMM: Double = 1.6
    @State private var job = MakeJob()

    private var filament: MakeFilament { MakeFilament(status: model.status) }

    var body: some View {
        // The drawing area sits outside the form, so a stroke down the
        // canvas draws instead of scrolling the page.
        GeometryReader { geo in
            let wide = geo.size.width > geo.size.height && geo.size.width >= 760
            let layout = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
            layout {
                VStack(spacing: 10) {
                    GeometryReader { geo in
                        let s = min(geo.size.width, geo.size.height)
                        let bed = CGRect(x: (geo.size.width - s) / 2, y: (geo.size.height - s) / 2, width: s, height: s)
                        BedCanvas(path: [], live: live)
                            .overlay {
                                Canvas { ctx, _ in
                                    for stroke in strokes where stroke.count >= 2 {
                                        var line = Path()
                                        func p(_ b: BedPoint) -> CGPoint { CGPoint(x: bed.minX + CGFloat(b.x) / 256 * s, y: bed.maxY - CGFloat(b.y) / 256 * s) }
                                        line.move(to: p(stroke[0]))
                                        for b in stroke.dropFirst() { line.addLine(to: p(b)) }
                                        ctx.stroke(line, with: .color(Color.appAccent),
                                                   style: StrokeStyle(lineWidth: max(1.5, lineMM / 256 * s), lineCap: .round, lineJoin: .round))
                                    }
                                }
                                .allowsHitTesting(false)
                            }
                            .gesture(DragGesture(minimumDistance: 0)
                                .onChanged { v in live.append(v.location) }
                                .onEnded { _ in
                                    let pts = live.compactMap { p -> BedPoint? in
                                        guard bed.contains(p) else { return nil }
                                        return BedPoint(x: Float((p.x - bed.minX) / bed.width * 256), y: Float((bed.maxY - p.y) / bed.height * 256))
                                    }
                                    if pts.count >= 2 { strokes.append(simplifyPath(points: pts, maxPoints: 300)); job.clear() }
                                    live = []
                                })
                    }
                    .aspectRatio(1, contentMode: .fit)
                    .frame(maxHeight: 520)
                    HStack {
                        Button("Undo stroke", systemImage: "arrow.uturn.backward") { _ = strokes.popLast(); job.clear() }
                            .disabled(strokes.isEmpty)
                        Button("Clear", systemImage: "trash", role: .destructive) { strokes = []; job.clear() }
                            .disabled(strokes.isEmpty)
                        Spacer()
                    }
                    .buttonStyle(.borderless)
                    Text("The square is the bed, 256 mm across, drawn to scale. Each line becomes a raised ridge printed flat on the plate.")
                        .font(.footnote).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(16)
                .frame(width: wide ? min(geo.size.width * 0.55, geo.size.height) : nil)
                Form {
                    Section {
                        LabeledContent("Line width", value: "\(Format.number(lineMM, digits: 1)) mm")
                        Slider(value: $lineMM, in: 0.8...4, step: 0.2)
                        LabeledContent("Height", value: "\(Format.number(heightMM, digits: 1)) mm")
                        Slider(value: $heightMM, in: 0.6...5, step: 0.2)
                        FilamentLine(filament: filament)
                    }
                    .onChange(of: lineMM) { job.clear() }
                    .onChange(of: heightMM) { job.clear() }
                    if let error = job.error { Text(error).foregroundStyle(.statusRed) }
                    if let made = job.made { MadeSummary(made: made) }
                }
                .formStyle(.grouped)
                .scrollContentBackground(.hidden)
            }
        }
        // The main button at the bottom, as on the other Playground tools.
        .safeAreaInset(edge: .bottom) {
            makeButton
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity)
                .background(.bar)
        }
    }

    private var makeButton: some View {
        HStack {
            Button {
                let s = strokes, w = lineMM, h = Float(heightMM), m = filament.material
                job.run { try makeDrawingPrint(strokes: s, lineMm: w, heightMm: h, material: m) }
            } label: {
                Text("Make the print").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(strokes.isEmpty || job.working || filament.problem != nil)
            if job.working { ProgressView().padding(.leading, 8) }
        }
    }
}

// MARK: Photo lithophane

struct LithophaneTool: View {
    @Environment(PrinterModel.self) private var model
    @State private var picture: GreyPicture?
    @State private var pickError: String?
    @State private var widthMM: Double = 100
    @State private var thinMM: Double = 0.8
    @State private var thickMM: Double = 3
    @State private var job = MakeJob()

    private var filament: MakeFilament { MakeFilament(status: model.status) }

    var body: some View {
        // The same split as the other Playground tools: settings on the
        // left, the picture on the right, the main button at the bottom.
        ToolSplit {
            Section {
                PicturePicker(maxSide: 320, picture: $picture, error: $pickError)
                if let pickError { Text(pickError).foregroundStyle(.statusRed) }
            } footer: {
                Text("A flat panel that's thin where the photo is light and thick where it's dark. It looks plain until you hold it up to a window or a lamp. White filament works best.")
            }
            if picture != nil {
                Section {
                    LabeledContent("Width", value: "\(Int(widthMM)) mm")
                    Slider(value: $widthMM, in: 40...200, step: 5)
                    LabeledContent("Thinnest", value: "\(Format.number(thinMM, digits: 1)) mm")
                    Slider(value: $thinMM, in: 0.4...1.6, step: 0.1)
                    LabeledContent("Thickest", value: "\(Format.number(thickMM, digits: 1)) mm")
                    Slider(value: $thickMM, in: 1.6...6, step: 0.2)
                    FilamentLine(filament: filament)
                } footer: {
                    Text("Thicker panels show more contrast but take longer. Around 3 mm suits most photos.")
                }
                .onChange(of: widthMM) { job.clear() }
                .onChange(of: thinMM) { job.clear() }
                .onChange(of: thickMM) { job.clear() }
            }
            if let error = job.error { Text(error).foregroundStyle(.statusRed) }
            if let made = job.made { MadeSummary(made: made) }
        } preview: {
            if let picture {
                Image(uiImage: picture.preview)
                    .resizable().scaledToFit()
                    .frame(maxHeight: 420)
                    .accessibilityLabel("The photo in gray, as it will show in the light")
            } else {
                ToolEmpty(icon: "photo.on.rectangle.angled",
                          title: "Choose a photo to see it as a lithophane",
                          detail: "You'll set the size and thickness next, then the app makes a print file ready to send.")
            }
        } action: {
            HStack {
                Button {
                    guard let p = picture else { return }
                    let w = widthMM, thin = Float(thinMM), thick = Float(thickMM), m = filament.material
                    job.run {
                        try makeLithophane(pixels: Data(p.pixels), width: UInt32(p.width), height: UInt32(p.height),
                                           widthMm: w, thinMm: thin, thickMm: thick, material: m)
                    }
                } label: {
                    Text("Make the print").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(picture == nil || job.working || filament.problem != nil)
                if job.working { ProgressView().padding(.leading, 8) }
            }
        }
        .onChange(of: picture?.pixels.count) { job.clear() }
    }
}

// MARK: Quick image print

struct ImagePrintTool: View {
    @Environment(PrinterModel.self) private var model
    @State private var picture: GreyPicture?
    @State private var pickError: String?
    @State private var widthMM: Double = 80
    @State private var levels: Double = 3
    @State private var detail: Double = 0.4
    @State private var job = MakeJob()

    private var filament: MakeFilament { MakeFilament(status: model.status) }

    var body: some View {
        // The same split as the other Playground tools.
        ToolSplit {
            Section {
                PicturePicker(maxSide: 256, picture: $picture, error: $pickError)
                if let pickError { Text(pickError).foregroundStyle(.statusRed) }
            } footer: {
                Text("Turns any picture into a quick relief: white is left out and darker parts stand taller. Logos, drawings and high-contrast pictures come out best. It's built for speed, not fine detail.")
            }
            if picture != nil {
                Section {
                    LabeledContent("Width", value: "\(Int(widthMM)) mm")
                    Slider(value: $widthMM, in: 30...200, step: 5)
                    LabeledContent("Height steps", value: "\(Int(levels))")
                    Slider(value: $levels, in: 1...6, step: 1)
                    LabeledContent("Detail", value: detail < 0.34 ? "Fastest" : detail < 0.67 ? "Balanced" : "Sharpest")
                    Slider(value: $detail, in: 0...1)
                    FilamentLine(filament: filament)
                } footer: {
                    Text("One height step prints a flat stencil. More steps show more shading but take longer.")
                }
                .onChange(of: widthMM) { job.clear() }
                .onChange(of: levels) { job.clear() }
                .onChange(of: detail) { job.clear() }
            }
            if let error = job.error { Text(error).foregroundStyle(.statusRed) }
            if let made = job.made { MadeSummary(made: made) }
        } preview: {
            if let picture {
                Image(uiImage: picture.preview)
                    .resizable().scaledToFit()
                    .frame(maxHeight: 420)
                    .accessibilityLabel("The picture in gray")
            } else {
                ToolEmpty(icon: "photo.badge.plus",
                          title: "Choose a picture to turn into a relief",
                          detail: "You'll set the size next, then the app makes a print file ready to send.")
            }
        } action: {
            HStack {
                Button {
                    guard let p = picture else { return }
                    let w = widthMM, l = UInt8(levels), d = Float(detail), m = filament.material
                    job.run {
                        try makeImagePrint(pixels: Data(p.pixels), width: UInt32(p.width), height: UInt32(p.height),
                                           widthMm: w, levels: l, detail: d, material: m)
                    }
                } label: {
                    Text("Make the print").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(picture == nil || job.working || filament.problem != nil)
                if job.working { ProgressView().padding(.leading, 8) }
            }
        }
        .onChange(of: picture?.pixels.count) { job.clear() }
    }
}
