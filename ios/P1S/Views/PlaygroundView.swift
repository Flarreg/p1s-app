import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

/// Hands-on extras, kept out of the way of everyday printing: trace a
/// model's outline before printing it, trace a drawing in the air, and play
/// music on the motors. None of them extrudes filament.
struct PlaygroundView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(PrinterModel.self) private var model
    @State private var tab = Tab.outline

    enum Tab: String, CaseIterable, Identifiable {
        case outline, draw, music
        var id: String { rawValue }
        var title: String {
            switch self {
            case .outline: "Trace outline"
            case .draw: "Draw in the air"
            case .music: "Motor music"
            }
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Tool", selection: $tab) {
                    ForEach(Tab.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding()
                PlaygroundReadiness()
                    .padding(.horizontal)
                switch tab {
                case .outline: OutlineTool()
                case .draw: DrawTool()
                case .music: MusicTool()
                }
            }
            .screenBackground()
            .navigationTitle("Playground")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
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
            } else if model.status?.jobActive == true {
                Label("Off while a print is loaded.", systemImage: "lock")
            } else if !model.homed {
                HStack {
                    Label("Home the printer first.", systemImage: "house")
                    Spacer()
                    Button("Home now") { model.perform("Home all axes", key: "home") { try await $0.home() } }
                }
            }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private extension PrinterModel {
    var playgroundReady: Bool { isConnected && status?.jobActive != true && homed }
}

/// The 256 × 256 mm bed from above, with a path on it. Y points to the back.
private struct BedCanvas: View {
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
                ctx.stroke(line, with: .color(.accentColor), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
            }
            if live.count >= 2 {
                var line = Path()
                line.move(to: live[0])
                for p in live.dropFirst() { line.addLine(to: p) }
                ctx.stroke(line, with: .color(.accentColor.opacity(0.6)), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
            }
            ctx.draw(Text("Front").font(.caption2).foregroundColor(.secondary), at: CGPoint(x: bed.midX, y: bed.maxY - 10))
        }
        .aspectRatio(1, contentMode: .fit)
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
        Form {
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
            Section {
                BedCanvas(path: outline).frame(maxHeight: 360)
                Button("Trace the outline") { confirm = true }
                    .disabled(!model.playgroundReady || outline.isEmpty || model.commandStates["trace"] == .sending)
                CommandStatus(key: "trace")
            }
        }
        .formStyle(.grouped)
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
    @State private var live: [CGPoint] = []
    @State private var confirm = false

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
                            if pts.count >= 2 { strokes.append(pts) }
                            live = []
                        })
            }
            .frame(maxHeight: 460)
            HStack {
                Button("Undo stroke", systemImage: "arrow.uturn.backward") { _ = strokes.popLast() }
                    .disabled(strokes.isEmpty)
                Button("Clear", systemImage: "trash") { strokes = [] }
                    .disabled(strokes.isEmpty)
                Spacer()
                Text("\(path.count) points").font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                Button("Trace the drawing") { confirm = true }
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.playgroundReady || path.count < 2 || model.commandStates["trace"] == .sending)
            }
            CommandStatus(key: "trace")
            Text("Draw on the bed with your finger. The toolhead follows it above the plate with no filament, simplified to at most \(printerTravel().maxPathPoints) points.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .padding()
        .confirmationDialog("Trace this drawing?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Trace it") {
                let pts = path
                let lift = Float(SettingsRegistry.double(SettingKey.traceLift))
                model.perform("Trace drawing", key: "trace", then: {
                    model.noteMove(relative: (0, 0, Double(lift)), to: (Double(pts.last?.x ?? 0), Double(pts.last?.y ?? 0), nil))
                }) {
                    try await $0.tracePath(points: pts, liftMm: lift, feedMmMin: traceSpeedFeed())
                }
            }
        } message: {
            Text("The bed lowers \(Format.number(SettingsRegistry.double(SettingKey.traceLift), digits: 0)) mm, then the toolhead traces your drawing. Keep hands out of the printer.")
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
    @State private var confirm = false

    private var maxMs: UInt64 { UInt64(SettingsRegistry.double(SettingKey.musicMaxMinutes) * 60_000) }

    var body: some View {
        Form {
            Section {
                Button(tune == nil ? "Choose a music file" : "Choose another file", systemImage: "music.note") { importing = true }
                if working { ProgressView("Listening for the tune…") }
                if let error { Text(error).foregroundStyle(.red) }
            } footer: {
                Text("MIDI files play note for note. Other audio (MP3, WAV, M4A and so on) is turned into one melody line by listening for the main pitch, so it's an approximation: chords, drums and busy songs come out rough.")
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
                    Button("Play on the motors") { confirm = true }
                        .disabled(!model.playgroundReady || model.commandStates["music"] == .sending)
                    CommandStatus(key: "music")
                } footer: {
                    Text("The toolhead hums the tune by moving left and right around the centre of the bed, at most 60 mm either way. Pitch is an estimate: the P1S doesn't publish its motor steps, so notes can sound a little off.")
                }
            }
        }
        .formStyle(.grouped)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.midi, .audio]) { result in
            guard case .success(let url) = result else { return }
            Task { await load(url) }
        }
        .confirmationDialog("Play this on the motors?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Play") { play() }
        } message: {
            Text("The toolhead moves to the centre and back and forth for up to \(Format.number(Double(maxMs) / 60_000, digits: 0)) min. Once it starts it can only be stopped from the printer's screen. Keep the plate clear and hands out.")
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

    private func play() {
        guard var t = tune else { return }
        // Cut to the longest tune in Settings.
        var total: UInt64 = 0
        t.notes = Array(t.notes.prefix(while: { n in
            total += UInt64(n.durationMs)
            return total <= maxMs
        }))
        t.totalMs = min(total, maxMs)
        let tuneToPlay = t
        model.perform("Motor music", key: "music", then: { model.noteMove(to: (128, 128, nil)) }) {
            try await $0.playTune(tune: tuneToPlay)
        }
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
                    ctx.fill(Path(roundedRect: CGRect(x: t, y: y, width: max(w - 0.5, 1), height: 5), cornerRadius: 2), with: .color(.accentColor))
                }
                t += w
            }
        }
        .accessibilityLabel("\(notes.count) notes")
    }
}
