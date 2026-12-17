import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let threeMF = UTType(importedAs: "com.p1s.3mf", conformingTo: .data)
}

/// Pick a sliced 3MF, check plate and filaments, then upload and start it.
struct PrintView: View {
    @Environment(PrinterModel.self) private var model
    @Environment(LibraryModel.self) private var library
    @Environment(Router.self) private var router

    @State private var showImporter = false
    @State private var file: LoadedFile?
    @State private var preview: PrintPreview?
    @State private var plate: UInt32 = 1
    @State private var trayChoice: [UInt32: Int32] = [:]   // filament → tray index, -1 = none
    @State private var options = preferredPrintRequest(plate: 1)
    @State private var uploadProgress: Double?
    @State private var confirm = false
    @State private var error: String?

    struct LoadedFile: Equatable {
        let name: String
        let data: Data
    }

    var body: some View {
        Group {
            if let file, let preview {
                form(file: file, preview: preview)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            } else {
                picker
                    .transition(.opacity)
            }
        }
        .animation(.dsSpring, value: file)
        .screenBackground()
        .navigationTitle("Print a file")
        .toolbar {
            if let file, preview != nil {
                Menu {
                    Button("Save to library", systemImage: "star.square.on.square") {
                        library.add(file.data, name: displayName(file.name))
                    }
                    Button("Add to print queue", systemImage: "text.badge.plus") {
                        if let saved = library.add(file.data, name: displayName(file.name)) {
                            library.enqueue(saved, request: currentRequest(), copies: 1)
                        }
                    }
                } label: {
                    Label("Save", systemImage: "square.and.arrow.down")
                }
                .disabled(uploadProgress != nil)
                Button("Choose another") { showImporter = true }
                    .disabled(uploadProgress != nil)
            }
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.threeMF, .zip, .data]) { result in
            switch result {
            case .success(let url): load(url)
            case .failure(let e): error = e.localizedDescription
            }
        }
        .onAppear(perform: takeIncomingFile)
        .onChange(of: router.incomingFile) { _, _ in takeIncomingFile() }
        .onChange(of: router.incomingData) { _, _ in takeIncomingFile() }
        .onChange(of: model.status?.ams.count) { _, _ in rematch() }
        .confirmationDialog(confirmTitle, isPresented: $confirm, titleVisibility: .visible) {
            Button("Upload and print") { Task { await startPrint() } }
        } message: {
            Text("Make sure the build plate is clear and the right plate type is installed.")
        }
    }

    // MARK: Picking

    private var picker: some View {
        VStack(spacing: 20) {
            Spacer()
            FloatingCube()
            Text("Print a sliced 3MF").font(.title.bold())
            Text("In Bambu Studio or OrcaSlicer use File › Export › Export plate sliced file, then open it here. You can also share a .3mf to this app from Files.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 480)
            Button { showImporter = true } label: {
                Label("Choose a file", systemImage: "folder").padding(.horizontal, 8)
            }
            .primaryActionStyle()
            .controlSize(.large)
            if let error {
                InlineError(message: error).frame(maxWidth: 480)
            }
            Spacer()
        }
        .padding()
        .frame(maxWidth: .infinity)
    }

    private func takeIncomingFile() {
        if let pending = router.incomingData {
            router.incomingData = nil
            load(pending.data, name: pending.name)
        } else if let url = router.incomingFile {
            router.incomingFile = nil
            load(url)
        }
    }

    private func load(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            load(try Data(contentsOf: url), name: url.lastPathComponent)
        } catch {
            self.error = describe(error)
            file = nil
            preview = nil
        }
    }

    private func displayName(_ fileName: String) -> String {
        var name = fileName
        for suffix in [".3mf", ".gcode"] where name.lowercased().hasSuffix(suffix) {
            name = String(name.dropLast(suffix.count))
        }
        return name
    }

    private func load(_ data: Data, name: String) {
        do {
            let p = try model.preview(data, plate: nil)
            file = LoadedFile(name: name, data: data)
            preview = p
            plate = p.plate
            options = preferredPrintRequest(plate: p.plate)
            applyAutoTrays(p)
            error = nil
        } catch {
            self.error = describe(error)
            file = nil
            preview = nil
        }
    }

    private func selectPlate(_ index: UInt32) {
        guard let file, let p = try? model.preview(file.data, plate: index) else { return }
        plate = index
        preview = p
        options.plate = index
        applyAutoTrays(p)
    }

    private func rematch() {
        if let file, let p = try? model.preview(file.data, plate: plate) {
            preview = p
            applyAutoTrays(p)
        }
    }

    private func applyAutoTrays(_ p: PrintPreview) {
        var choice: [UInt32: Int32] = [:]
        for f in p.filaments {
            choice[f.filament] = f.tray.map { Int32($0) } ?? -1
        }
        trayChoice = choice
    }

    // MARK: Form

    private func form(file: LoadedFile, preview: PrintPreview) -> some View {
        let plateInfo = preview.plates.first { $0.index == plate }
        let sliced = preview.plates.filter(\.sliced)
        return Form {
            Section {
                HStack(alignment: .top, spacing: 16) {
                    thumbnail(plateInfo?.thumbnailPng)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(file.name).font(.headline).lineLimit(2)
                        if let slicer = preview.slicer { Text(slicer).font(.caption).foregroundStyle(.secondary) }
                        HStack(spacing: 16) {
                            Label(Format.duration(minutes: plateInfo?.printMinutes), systemImage: "clock")
                            if let g = plateInfo?.weightGrams { Label(String(format: "%.0f g", g), systemImage: "scalemass") }
                        }
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        if let objects = plateInfo?.objects, !objects.isEmpty {
                            Text(objects.prefix(4).joined(separator: ", ") + (objects.count > 4 ? " +\(objects.count - 4)" : ""))
                                .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }
                }
                .padding(.vertical, 4)
            }

            if sliced.count > 1 {
                Section("Plate") {
                    Picker("Plate", selection: Binding(get: { plate }, set: { selectPlate($0) })) {
                        ForEach(sliced, id: \.index) { p in
                            Text("Plate \(p.index)").tag(p.index)
                        }
                    }
                    .pickerStyle(.segmented)
                }
            }

            Section {
                Toggle("Use AMS", isOn: $options.useAms)
                if options.useAms {
                    ForEach(preview.filaments, id: \.filament) { f in
                        filamentRow(f)
                    }
                } else {
                    Text("Prints from the external spool.").foregroundStyle(.secondary)
                }
            } header: {
                Text("Filament")
            } footer: {
                if options.useAms && missingTray(preview) {
                    Text("Choose a tray for every filament, or load the missing filament in the AMS.")
                        .foregroundStyle(.red)
                }
            }

            Section("Before printing") {
                Toggle("Auto bed leveling", isOn: $options.bedLeveling)
                Toggle("Flow dynamics calibration", isOn: $options.flowCalibration)
                Toggle("Vibration compensation", isOn: $options.vibrationCalibration)
                Toggle("First layer inspection", isOn: $options.layerInspect)
                Toggle("Timelapse", isOn: $options.timelapse)
            }

            Section {
                if let uploadProgress {
                    HStack(spacing: 16) {
                        ProgressRing(fraction: uploadProgress, tint: .accentColor, active: true, lineWidth: 6)
                            .frame(width: 44, height: 44)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(uploadProgress < 1 ? "Uploading to the printer" : "Starting the print")
                                .font(.headline)
                            Text("\(Int(uploadProgress * 100))%")
                                .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                                .contentTransition(.numericText(value: uploadProgress))
                                .animation(.dsSpring, value: uploadProgress)
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .glassSurface(in: DS.card)
                    .transition(.scale(scale: 0.95).combined(with: .opacity))
                } else {
                    Button { confirm = true } label: {
                        Label("Print", systemImage: "printer.fill").frame(maxWidth: .infinity)
                    }
                    .primaryActionStyle()
                    .controlSize(.large)
                    .transition(.scale(scale: 0.95).combined(with: .opacity))
                    .disabled(blocker(preview) != nil)
                    if let reason = blocker(preview) {
                        Text(reason).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if let error {
                    InlineError(message: error)
                }
            }
            .listRowBackground(Color.clear)
            .animation(.dsSpring, value: uploadProgress == nil)
        }
    }

    private func thumbnail(_ png: Data?) -> some View {
        Group {
            if let png, let image = UIImage(data: png) {
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                Image(systemName: "cube").font(.largeTitle).foregroundStyle(.secondary)
            }
        }
        .frame(width: 120, height: 120)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var availableTrays: [Tray] {
        guard let s = model.status else { return [] }
        var trays = s.ams.flatMap(\.trays).filter(\.loaded)
        if let ext = s.externalSpool, ext.loaded { trays.append(ext) }
        return trays
    }

    private func trayName(_ t: Tray) -> String {
        let slot = t.index == 254 ? "External" : "AMS \(t.index / 4 + 1) · slot \(t.index % 4 + 1)"
        return "\(slot): \(t.name ?? t.material ?? "Filament")"
    }

    private func filamentRow(_ f: FilamentMatch) -> some View {
        let chosen = trayChoice[f.filament] ?? -1
        let tray = availableTrays.first { Int32($0.index) == chosen }
        return HStack(spacing: 12) {
            FilamentSwatch(hex: f.colorHex)
            VStack(alignment: .leading) {
                Text("\(f.material)").font(.body.weight(.medium))
                if let g = f.grams { Text(String(format: "%.1f g", g)).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            Image(systemName: "arrow.right").foregroundStyle(.tertiary)
            Menu {
                ForEach(availableTrays, id: \.index) { t in
                    Button {
                        trayChoice[f.filament] = Int32(t.index)
                    } label: {
                        Label(trayName(t), systemImage: Int32(t.index) == chosen ? "checkmark" : "circle.fill")
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    FilamentSwatch(hex: tray?.colorHex, size: 18)
                    Text(tray.map(trayName) ?? "Choose tray")
                        .foregroundStyle(tray == nil ? Color.red : Color.primary)
                    if let tray, tray.material?.uppercased() != f.material.uppercased() {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                            .accessibilityLabel("Different material")
                    }
                }
            }
        }
    }

    private func missingTray(_ p: PrintPreview) -> Bool {
        p.filaments.contains { (trayChoice[$0.filament] ?? -1) < 0 }
    }

    /// Why printing isn't possible right now, if it isn't.
    private func blocker(_ p: PrintPreview) -> String? {
        guard model.isConnected else { return "Connect to the printer first." }
        if let s = model.status, s.jobActive { return "The printer is busy with \(s.jobName ?? "a job")." }
        if model.status?.sdCard == false { return "Insert a microSD card in the printer." }
        if options.useAms && missingTray(p) { return "Choose a tray for every filament." }
        return nil
    }

    private var confirmTitle: String {
        let minutes = preview?.plates.first { $0.index == plate }?.printMinutes
        return "Print plate \(plate) (\(Format.duration(minutes: minutes)))?"
    }

    /// The settings on screen, with the chosen tray for each filament.
    private func currentRequest() -> PrintRequest {
        var request = options
        request.plate = plate
        if request.useAms, let preview {
            let maxId = preview.filaments.map(\.filament).max() ?? 0
            request.trays = (0..<maxId).map { i in trayChoice[i + 1] ?? -1 }
        } else {
            request.trays = []
        }
        return request
    }

    private func startPrint() async {
        guard let file else { return }
        let request = currentRequest()
        uploadProgress = 0
        error = nil
        do {
            let result = try await model.startPrint(file.data, fileName: file.name, request: request) { fraction in
                uploadProgress = fraction
            }
            withAnimation(.dsSpring) { uploadProgress = nil }
            model.show(text: result == .confirmed ? "Print started" : "Print sent, waiting for the printer", isError: false)
            router.section = .dashboard
        } catch {
            uploadProgress = nil
            self.error = describe(error)
        }
    }
}

/// The empty-state cube: floats gently and turns a little (static with Reduce Motion).
private struct FloatingCube: View {
    var motion = MotionPreference()
    private var reduceMotion: Bool { motion.reduced }

    var body: some View {
        Image(systemName: "cube.transparent")
            .font(.system(size: 64, weight: .light))
            .foregroundStyle(.tint)
            .padding(34)
            .glassSurface(in: Circle())
            .keyframeAnimator(initialValue: Motion(), repeating: !reduceMotion) { view, v in
                view
                    .offset(y: v.y)
                    .rotation3DEffect(.degrees(v.turn), axis: (x: 0, y: 1, z: 0))
            } keyframes: { _ in
                KeyframeTrack(\.y) {
                    CubicKeyframe(-8, duration: 1.6)
                    CubicKeyframe(0, duration: 1.6)
                }
                KeyframeTrack(\.turn) {
                    CubicKeyframe(14, duration: 1.6)
                    CubicKeyframe(-14, duration: 1.6)
                }
            }
            .accessibilityHidden(true)
    }

    struct Motion {
        var y: CGFloat = 0
        var turn: Double = 0
    }
}
