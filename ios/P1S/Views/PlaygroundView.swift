import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

/// Hands-on extras, kept out of the way of everyday printing. "In the air"
/// tools move the toolhead with no filament; "Make a print" tools turn a
/// drawing or a picture into a real print through the usual print screen.
///
/// Locked while a print is running, so nothing here can bump into it.
/// Nothing moves on a tap alone: each tool shows what it will do and asks
/// first, and a Stop button stays at the bottom while anything runs.
struct PlaygroundView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(PrinterModel.self) private var model
    @Environment(Router.self) private var router
    @State private var runner = PlaygroundRunner()

    enum Tool: String, CaseIterable, Identifiable, Hashable {
        case outline, draw, text, etch, tilt, spiro, ghost, speed, shake, music
        case drawPrint, lithophane, imagePrint
        var id: String { rawValue }
        var title: String {
            switch self {
            case .outline: "Trace an outline"
            case .draw: "Draw in the air"
            case .text: "Write text"
            case .etch: "Two-dial sketch"
            case .tilt: "Tilt to steer"
            case .spiro: "Spirograph"
            case .ghost: "Ghost replay"
            case .speed: "Speed run"
            case .shake: "Shake test"
            case .music: "Motor music"
            case .drawPrint: "Draw and print"
            case .lithophane: "Photo lithophane"
            case .imagePrint: "Quick image print"
            }
        }
        var detail: String {
            switch self {
            case .outline: "Check a model fits before printing it"
            case .draw: "Sketch, and the toolhead traces it"
            case .text: "Type a word and it writes it out"
            case .etch: "Two dials steer the toolhead"
            case .tilt: "Tilt the iPad to move the toolhead"
            case .spiro: "Loops and spirals"
            case .ghost: "Replays a layer of a past print"
            case .speed: "Laps at top speed"
            case .shake: "Find the speeds where the printer rattles"
            case .music: "Play a song on the motors"
            case .drawPrint: "Your drawing, printed as raised lines"
            case .lithophane: "A photo that shows when held to the light"
            case .imagePrint: "Any picture as a fast, light print"
            }
        }
        var icon: String {
            switch self {
            case .outline: "square.dashed"
            case .draw: "scribble"
            case .text: "textformat"
            case .etch: "dial.low"
            case .tilt: "ipad.landscape"
            case .spiro: "circle.hexagongrid"
            case .ghost: "square.3.layers.3d"
            case .speed: "hare"
            case .shake: "waveform.path"
            case .music: "music.note"
            case .drawPrint: "pencil.tip"
            case .lithophane: "photo"
            case .imagePrint: "photo.badge.plus"
            }
        }
        static let air: [Tool] = [.outline, .draw, .text, .etch, .tilt, .spiro, .ghost, .speed, .shake, .music]
        static let make: [Tool] = [.drawPrint, .lithophane, .imagePrint]
    }

    private var printing: Bool { model.status?.jobActive == true }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if printing {
                        Label("The Playground is off while a print is running, so nothing here can get in its way.", systemImage: "lock")
                            .foregroundStyle(.secondary)
                    }
                    group("In the air, no filament", Tool.air)
                    group("Make a print", Tool.make)
                }
                .padding(20)
                .frame(maxWidth: 1000)
                .frame(maxWidth: .infinity)
            }
            .screenBackground()
            .disabled(printing)
            .navigationDestination(for: Tool.self) { tool in
                ToolScreen(tool: tool)
                    .environment(runner)
                    .disabled(printing)
            }
            .navigationTitle("Playground")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { runner.stop(); dismiss() } } }
            .safeAreaInset(edge: .bottom) { RunnerBar().environment(runner) }
            .onChange(of: printing) { _, now in if now { runner.stop() } }
            // A made print went to the print screen: get out of its way.
            .onChange(of: router.incomingData) { _, new in if new != nil { runner.stop(); dismiss() } }
        }
    }

    private func group(_ title: String, _ tools: [Tool]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 12)], spacing: 12) {
                ForEach(tools) { card($0) }
            }
        }
    }

    /// A tool as a tile: its icon, name and what it does.
    private func card(_ tool: Tool) -> some View {
        NavigationLink(value: tool) {
            VStack(alignment: .leading, spacing: 10) {
                Image(systemName: tool.icon)
                    .font(.title2)
                    .foregroundStyle(.tint)
                    .frame(width: 36, height: 36, alignment: .leading)
                Text(tool.title).font(.body.weight(.semibold)).foregroundStyle(.primary)
                Text(tool.detail).font(.footnote).foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .lineLimit(2, reservesSpace: true)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.pressable)
        .accessibilityIdentifier("playground.\(tool.rawValue)")
    }
}

/// One tool, with the readiness line above it.
private struct ToolScreen: View {
    let tool: PlaygroundView.Tool

    var body: some View {
        VStack(spacing: 0) {
            if PlaygroundView.Tool.air.contains(tool) {
                PlaygroundReadiness().padding()
            }
            switch tool {
            case .outline: OutlineTool()
            case .draw: DrawTool()
            case .text: WriteTextTool()
            case .etch: EtchTool()
            case .tilt: TiltTool()
            case .spiro: SpirographTool()
            case .ghost: GhostTool()
            case .speed: SpeedRunTool()
            case .shake: ShakeTool()
            case .music: MusicTool()
            case .drawPrint: DrawPrintTool()
            case .lithophane: LithophaneTool()
            case .imagePrint: ImagePrintTool()
            }
        }
        // Fill the page, so the background is one surface top to bottom.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .screenBackground()
        .navigationTitle(tool.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Runs a routine as small batches, each sent only when the printer has
/// about finished the last, so Stop takes effect within a couple of
/// seconds: the batch already sent finishes, nothing after it goes.
@MainActor
@Observable
final class PlaygroundRunner {
    typealias Step = (seconds: Double, run: (PrinterSession) async throws -> CommandResult)

    private(set) var label: String?
    private(set) var done = 0
    private(set) var total = 0
    private(set) var stoppedEarly = false
    private var task: Task<Void, Never>?

    var running: Bool { task != nil }

    func run(_ label: String, model: PrinterModel, steps: [Step]) {
        guard task == nil, !steps.isEmpty, let session = model.currentSession else { return }
        self.label = label
        done = 0
        total = steps.count
        stoppedEarly = false
        model.forgetToolhead()
        task = Task { @MainActor [weak self] in
            defer { self?.task = nil }
            for step in steps {
                if Task.isCancelled { return }
                do {
                    _ = try await step.run(session)
                } catch {
                    model.show(error)
                    return
                }
                self?.done += 1
                // Wait out most of this batch before sending the next.
                try? await Task.sleep(for: .seconds(max(0.2, step.seconds - 0.6)))
            }
            self?.label = nil
        }
    }

    func stop() {
        guard let task else { return }
        task.cancel()
        self.task = nil
        stoppedEarly = true
    }
}

private struct RunnerBar: View {
    @Environment(PlaygroundRunner.self) private var runner

    var body: some View {
        if runner.running {
            HStack(spacing: 12) {
                ProgressView(value: Double(runner.done), total: Double(max(runner.total, 1)))
                    .frame(maxWidth: 220)
                Text(runner.label ?? "").font(.subheadline).lineLimit(1)
                Spacer()
                Button(role: .destructive) { runner.stop() } label: {
                    Label("Stop", systemImage: "stop.fill").frame(minWidth: 90)
                }
                .buttonStyle(.borderedProminent)
                .tint(.statusRed)
            }
            .padding()
            .background(.bar)
            .overlay(alignment: .bottomLeading) {
                Text("Stop lets the last bit already sent finish, a second or two.")
                    .font(.caption).foregroundStyle(.secondary).padding(.leading).padding(.bottom, 2)
            }
        }
    }
}

/// Splits a path into batches of a few seconds each, for the runner.
private func pathSteps(_ points: [BedPoint], lift: Float, mmPerSecond: Double) -> [PlaygroundRunner.Step] {
    guard points.count >= 2 else { return [] }
    let feed = UInt32(max(60, min(12_000, mmPerSecond * 60)))
    var steps: [PlaygroundRunner.Step] = []
    var batch: [BedPoint] = [points[0]]
    var length = 0.0
    var first = true
    func flush() {
        guard batch.count >= 2 else { return }
        let pts = batch
        let l = first ? lift : 0
        let secs = length / mmPerSecond + (first ? Double(lift) / 10 : 0)
        let step: PlaygroundRunner.Step = (secs, { try await $0.tracePath(points: pts, liftMm: l, feedMmMin: feed) })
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

/// The start button every air tool uses: asks first, then hands the path
/// to the runner.
private struct StartRoutine: View {
    let title: String
    let detail: String
    let enabled: Bool
    let steps: () -> [PlaygroundRunner.Step]
    @Environment(PrinterModel.self) private var model
    @Environment(PlaygroundRunner.self) private var runner
    @State private var confirm = false

    var body: some View {
        Button { confirm = true } label: {
            Text(title).frame(maxWidth: .infinity)
        }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(!enabled || !model.playgroundReady || runner.running)
            .confirmationDialog("\(title)?", isPresented: $confirm, titleVisibility: .visible) {
                Button("Start") { runner.run(title, model: model, steps: steps()) }
            } message: {
                Text(detail + " Keep hands out of the printer. Stop is at the bottom of the screen.")
            }
    }
}

/// Why the tools are off, when they are.
private struct PlaygroundReadiness: View {
    @Environment(PrinterModel.self) private var model

    var body: some View {
        Group {
            if !model.isConnected {
                Label("Not connected to the printer.", systemImage: "wifi.slash")
                    .foregroundStyle(.secondary)
            } else if model.status?.jobActive == true {
                Label("Off while a print is loaded.", systemImage: "lock")
                    .foregroundStyle(.secondary)
            } else if !model.homed {
                HStack {
                    Label("Home the printer first.", systemImage: "house")
                        .foregroundStyle(.secondary)
                    Spacer()
                    // Full colour: it's the one thing to do here, and the grey
                    // of the text around it made it look switched off.
                    Button("Home now", systemImage: "house") { model.perform("Home all axes", key: "home") { try await $0.home() } }
                        .buttonStyle(.borderedProminent)
                        .tint(Color.appAccent)
                        .disabled(model.commandStates["home"] == .sending)
                }
            }
        }
        .font(.subheadline)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension PrinterModel {
    var playgroundReady: Bool { isConnected && status?.jobActive != true && homed }

    /// Why Playground can't move the printer yet, in a line; nil when it can.
    var playgroundBlocker: String? {
        if !isConnected { return "Connect to the printer first." }
        if status?.jobActive == true { return "Wait for the print to finish first." }
        if !homed { return "Home the printer first, on the Playground screen." }
        return nil
    }
}

/// The 256 × 256 mm bed from above, with a path on it. Y points to the back.
struct BedCanvas: View {
    var path: [BedPoint]
    var live: [CGPoint] = []

    var body: some View {
        Canvas { ctx, size in
            let s = min(size.width, size.height)
            let origin = CGPoint(x: (size.width - s) / 2, y: (size.height - s) / 2)
            let bed = CGRect(origin: origin, size: CGSize(width: s, height: s))
            ctx.fill(Path(roundedRect: bed, cornerRadius: 8), with: .color(.primary.opacity(0.06)))
            for i in 1..<8 {
                let t = CGFloat(i) / 8
                var grid = Path()
                grid.move(to: CGPoint(x: bed.minX + bed.width * t, y: bed.minY))
                grid.addLine(to: CGPoint(x: bed.minX + bed.width * t, y: bed.maxY))
                grid.move(to: CGPoint(x: bed.minX, y: bed.minY + bed.height * t))
                grid.addLine(to: CGPoint(x: bed.maxX, y: bed.minY + bed.height * t))
                ctx.stroke(grid, with: .color(.primary.opacity(0.06)), lineWidth: 1)
            }
            func screen(_ p: BedPoint) -> CGPoint {
                CGPoint(x: bed.minX + CGFloat(p.x) / 256 * bed.width, y: bed.maxY - CGFloat(p.y) / 256 * bed.height)
            }
            if path.count >= 2 {
                var line = Path()
                line.move(to: screen(path[0]))
                for p in path.dropFirst() { line.addLine(to: screen(p)) }
                ctx.stroke(line, with: .color(Color.appAccent), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
            }
            if live.count >= 2 {
                var line = Path()
                line.move(to: live[0])
                for p in live.dropFirst() { line.addLine(to: p) }
                ctx.stroke(line, with: .color(Color.appAccent.opacity(0.6)), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
            }
            ctx.draw(Text("Front").font(.caption2).foregroundColor(.secondary), at: CGPoint(x: bed.midX, y: bed.maxY - 10))
        }
        .aspectRatio(1, contentMode: .fit)
        .frame(maxWidth: .infinity)
        .accessibilityLabel("Bed, seen from above")
    }
}

private func traceSpeedFeed() -> UInt32 {
    UInt32(max(60, min(12_000, SettingsRegistry.double(SettingKey.traceSpeed) * 60)))
}

// MARK: - Outline

private struct OutlineTool: View {
    @Environment(PrinterModel.self) private var model
    @Environment(LibraryModel.self) private var library
    @State private var modelID: String?
    @State private var plates: [PlateParts] = []
    @State private var plate: UInt32 = 1
    @State private var confirm = false
    @State private var message: String?

    private var outline: [BedPoint] {
        guard let parts = plates.first(where: { $0.plate == plate })?.parts else { return [] }
        return footprintPath(parts: parts, margin: 2)
    }

    var body: some View {
        ToolSplit {
            Section {
                Picker("Model", selection: $modelID) {
                    Text("Choose…").tag(String?.none)
                    ForEach(library.models, id: \.id) { Text($0.name).tag(Optional($0.id)) }
                }
                if plates.count > 1 {
                    Picker("Plate", selection: $plate) {
                        ForEach(plates, id: \.plate) { Text("Plate \($0.plate)").tag($0.plate) }
                    }
                }
                if let message { Text(message).foregroundStyle(.secondary) }
            } footer: {
                Text("Traces a rectangle 2 mm outside every part on the plate, so you can see it fits and clears clips or the plate's edge. Sliced files only.")
            }
        } preview: {
            BedCanvas(path: outline).frame(maxHeight: 360)
                .overlay {
                    if outline.isEmpty {
                        Text(modelID == nil ? "Choose a sliced model to see its outline here." : "No outline for this plate.")
                            .font(.subheadline).foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(24)
                    }
                }
            CommandStatus(key: "trace")
        } action: {
            Button { confirm = true } label: {
                Text("Trace the outline").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(!model.playgroundReady || outline.isEmpty || model.commandStates["trace"] == .sending)
        }
        .onChange(of: modelID) { _, id in load(id) }
        .confirmationDialog("Trace this outline?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Trace it") { trace() }
        } message: {
            Text("The bed lowers \(Format.number(SettingsRegistry.double(SettingKey.traceLift), digits: 0)) mm, then the nozzle moves around the outline with no filament. Keep hands out of the printer.")
        }
    }

    private func load(_ id: String?) {
        plates = []
        message = nil
        guard let id, let saved = library.models.first(where: { $0.id == id }), let data = library.data(for: saved) else { return }
        do {
            plates = try jobParts(bytes: data)
            plate = plates.first?.plate ?? 1
            if plates.allSatisfy({ footprintPath(parts: $0.parts, margin: 2).isEmpty }) {
                message = "This file doesn't say where its parts sit on the plate."
            }
        } catch {
            message = "This file isn't sliced, so there's no plate layout to trace."
        }
    }

    private func trace() {
        let pts = outline
        let lift = Float(SettingsRegistry.double(SettingKey.traceLift))
        let feed = traceSpeedFeed()
        model.perform("Trace outline", key: "trace", then: {
            model.noteMove(relative: (0, 0, Double(lift)), to: (Double(pts.last?.x ?? 0), Double(pts.last?.y ?? 0), nil))
        }) {
            try await $0.tracePath(points: pts, liftMm: lift, feedMmMin: feed)
        }
    }
}

// MARK: - Draw

private struct DrawTool: View {
    @Environment(PrinterModel.self) private var model
    @State private var strokes: [[BedPoint]] = []
    /// What Clear removed, so the next Undo brings it all back.
    @State private var cleared: [[BedPoint]]?
    @State private var live: [CGPoint] = []

    private var path: [BedPoint] {
        // Strokes are joined in the order drawn; the nozzle travels between
        // them in the air too.
        simplifyPath(points: strokes.flatMap { $0 }, maxPoints: printerTravel().maxPathPoints)
    }

    var body: some View {
        VStack(spacing: 14) {
            GeometryReader { geo in
                let s = min(geo.size.width, geo.size.height)
                let bed = CGRect(x: (geo.size.width - s) / 2, y: (geo.size.height - s) / 2, width: s, height: s)
                BedCanvas(path: strokes.flatMap { $0 }, live: live)
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { v in live.append(v.location) }
                        .onEnded { _ in
                            let pts = live.compactMap { p -> BedPoint? in
                                guard bed.contains(p) else { return nil }
                                return BedPoint(x: Float((p.x - bed.minX) / bed.width * 256), y: Float((bed.maxY - p.y) / bed.height * 256))
                            }
                            if pts.count >= 2 { strokes.append(pts); cleared = nil }
                            live = []
                        })
            }
            // Square, so the bed fills it and a touch maps to the spot drawn.
            .aspectRatio(1, contentMode: .fit)
            .frame(maxHeight: 460)
            .frame(maxWidth: .infinity)
            HStack {
                if strokes.isEmpty, let cleared {
                    Button("Undo clear", systemImage: "arrow.uturn.backward") { strokes = cleared; self.cleared = nil }
                } else {
                    Button("Undo stroke", systemImage: "arrow.uturn.backward") { _ = strokes.popLast() }
                        .disabled(strokes.isEmpty)
                }
                Button("Clear", systemImage: "trash", role: .destructive) { cleared = strokes; strokes = [] }
                    .disabled(strokes.isEmpty)
                Spacer()
                Text("\(path.count) points").font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
            }
            Text("Draw on the bed with your finger. The toolhead follows it above the plate with no filament, simplified to at most \(printerTravel().maxPathPoints) points.")
                .font(.footnote).foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .padding()
        .safeAreaInset(edge: .bottom) {
            StartRoutine(title: "Trace the drawing",
                         detail: "The bed lowers \(Format.number(SettingsRegistry.double(SettingKey.traceLift), digits: 0)) mm, then the toolhead traces your drawing with no filament.",
                         enabled: path.count >= 2) {
                pathSteps(path, lift: Float(SettingsRegistry.double(SettingKey.traceLift)),
                          mmPerSecond: SettingsRegistry.double(SettingKey.traceSpeed))
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(Color(uiColor: .systemGroupedBackground))
        }

    }
}

// MARK: - Music

private struct MusicTool: View {
    @Environment(PrinterModel.self) private var model
    @State private var importing = false
    @State private var tune: MotorTune?
    @State private var name: String?
    @State private var working = false
    @State private var error: String?

    private var maxMs: UInt64 { UInt64(SettingsRegistry.double(SettingKey.musicMaxMinutes) * 60_000) }

    var body: some View {
        Form {
            Section {
                Button(tune == nil ? "Choose a music file" : "Choose another file", systemImage: "music.note") { importing = true }
                if working { ProgressView("Listening for the tune…") }
                if let error { Text(error).foregroundStyle(.statusRed) }
            } footer: {
                Text("MIDI files play note for note. Other audio (MP3, WAV, M4A and so on) is turned into one melody line by listening for the main pitch, so it's an approximation: chords, drums and busy songs come out rough.")
            }
            if tune == nil && !working {
                Section {
                    ToolEmpty(icon: "music.quarternote.3",
                              title: "Choose a song for the motors to hum",
                              detail: "You'll see the notes and how long it runs before anything moves.")
                }
            }
            if let tune {
                Section {
                    LabeledContent("File", value: name ?? "")
                    LabeledContent("Notes", value: "\(tune.notes.filter { $0.frequencyHz > 0 }.count)")
                    LabeledContent("Length", value: Format.duration(minutes: UInt32((min(tune.totalMs, maxMs) + 59_999) / 60_000)))
                    if tune.approximate { Text("Found by listening, so it's approximate.").font(.footnote).foregroundStyle(.secondary) }
                    if tune.totalMs > maxMs || tune.trimmed {
                        Text("Stops after \(Format.number(Double(maxMs) / 60_000, digits: 0)) min, the longest tune set in Settings › Controls.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    NoteRoll(notes: tune.notes).frame(height: 90)
                } header: {
                    Text("Preview")
                }
                Section {
                    StartRoutine(title: "Play on the motors",
                                 detail: "The toolhead moves to the center and hums the tune by moving left and right, at most 60 mm either way, for up to \(Format.number(Double(maxMs) / 60_000, digits: 0)) min.",
                                 enabled: true) { steps() }
                } footer: {
                    Text("The toolhead hums the tune by moving left and right around the center of the bed, at most 60 mm either way. Pitch is an estimate: the P1S doesn't publish its motor steps, so notes can sound a little off.")
                }
            }
        }
        .formStyle(.grouped)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.midi, .audio]) { result in
            guard case .success(let url) = result else { return }
            Task { await load(url) }
        }
    }

    private func load(_ url: URL) async {
        working = true
        error = nil
        defer { working = false }
        let limitSeconds = SettingsRegistry.double(SettingKey.musicMaxMinutes) * 60
        let result: Result<MotorTune, Error> = await Task.detached(priority: .userInitiated) {
            Result {
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                let isMidi = ["mid", "midi", "kar"].contains(url.pathExtension.lowercased())
                if isMidi {
                    return try tuneFromMidi(bytes: try Data(contentsOf: url))
                }
                let (samples, rate) = try decodeMono(url, maxSeconds: limitSeconds)
                return try tuneFromSamples(samples: samples, sampleRate: rate)
            }
        }.value
        switch result {
        case .success(let t):
            tune = t
            name = url.lastPathComponent
        case .failure(let e):
            tune = nil
            error = "Couldn't make a tune from \(url.lastPathComponent): \(describe(e))"
        }
    }

    /// The tune cut to the longest length in Settings, in pieces of about
    /// eight seconds so Stop works between them.
    private func steps() -> [PlaygroundRunner.Step] {
        guard let t = tune else { return [] }
        var out: [PlaygroundRunner.Step] = []
        var piece: [TuneNote] = []
        var pieceMs: UInt64 = 0
        var total: UInt64 = 0
        func flush() {
            guard piece.contains(where: { $0.frequencyHz > 0 }) else { piece = []; pieceMs = 0; return }
            let part = MotorTune(notes: piece, totalMs: pieceMs, approximate: t.approximate, trimmed: false)
            let step: PlaygroundRunner.Step = (Double(pieceMs) / 1000 + 1, { try await $0.playTune(tune: part) })
            out.append(step)
            piece = []
            pieceMs = 0
        }
        for n in t.notes {
            total += UInt64(n.durationMs)
            if total > maxMs { break }
            piece.append(n)
            pieceMs += UInt64(n.durationMs)
            if pieceMs >= 8_000 { flush() }
        }
        flush()
        return out
    }
}

/// Decode any audio file to mono samples, at most `maxSeconds` long.
private func decodeMono(_ url: URL, maxSeconds: Double) throws -> ([Float], UInt32) {
    let file = try AVAudioFile(forReading: url)
    let format = file.processingFormat
    let rate = format.sampleRate
    let frames = AVAudioFrameCount(min(Double(file.length), rate * maxSeconds))
    guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return ([], UInt32(rate)) }
    try file.read(into: buffer, frameCount: frames)
    guard let data = buffer.floatChannelData else { return ([], UInt32(rate)) }
    let channels = Int(format.channelCount)
    let n = Int(buffer.frameLength)
    var mono = [Float](repeating: 0, count: n)
    for c in 0..<channels {
        let ch = data[c]
        for i in 0..<n { mono[i] += ch[i] / Float(channels) }
    }
    return (mono, UInt32(rate))
}

/// A strip of the tune's notes, pitch up the side, time along.
private struct NoteRoll: View {
    let notes: [TuneNote]

    var body: some View {
        Canvas { ctx, size in
            let total = max(1, notes.reduce(0) { $0 + Double($1.durationMs) })
            let pitched = notes.filter { $0.frequencyHz > 0 }.map { log2(Double($0.frequencyHz)) }
            guard let lo = pitched.min(), let hi = pitched.max() else { return }
            let span = max(hi - lo, 1)
            var t = 0.0
            for n in notes {
                let w = Double(n.durationMs) / total * size.width
                if n.frequencyHz > 0 {
                    let y = (1 - (log2(Double(n.frequencyHz)) - lo) / span) * (size.height - 6)
                    ctx.fill(Path(roundedRect: CGRect(x: t, y: y, width: max(w - 0.5, 1), height: 5), cornerRadius: 2), with: .color(Color.appAccent))
                }
                t += w
            }
        }
        .accessibilityLabel("\(notes.count) notes")
    }
}

