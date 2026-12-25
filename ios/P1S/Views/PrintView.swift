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
    @Environment(\.displayScale) private var displayScale

    @State private var showImporter = false
    @State private var file: LoadedFile?
    @State private var preview: PrintPreview?
    @State private var plate: UInt32 = 1
    @State private var trayChoice: [UInt32: Int32] = [:]   // filament → tray index, -1 = none
    @State private var options = preferredPrintRequest(plate: 1)
    @State private var uploadProgress: Double?
    @State private var confirm = false
    @State private var startLater = false
    @State private var error: String?
    /// The name of a file being read, while it's read.
    @State private var reading: String?
    @State private var show3D = false
    /// The upload in flight. Progress reports hop to the main actor one by
    /// one, so a late one can arrive after the upload ended; it is dropped
    /// rather than bringing the progress ring back.
    @State private var uploadID: UUID?

    struct LoadedFile: Equatable {
        let id = UUID()
        let name: String
        let data: Data

        /// By identity: comparing the bytes of a 50 MB file on every redraw
        /// (the animation below compares it) was wasted work.
        static func == (a: Self, b: Self) -> Bool { a.id == b.id }
    }

    var body: some View {
        Group {
            if let file, let preview {
                form(file: file, preview: preview)
                    .dsTransition(.move(edge: .trailing).combined(with: .opacity))
            } else if let reading {
                ProgressView("Reading \(displayName(reading))…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.opacity)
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
        .fileImporter(isPresented: $showImporter, allowedContentTypes: ModelFiles.importTypes) { result in
            switch result {
            case .success(let url):
                // A file that isn't sliced yet goes to Explore to be
                // converted and sliced; a sliced 3MF stays here.
                // Read once; the picked file can be a temporary copy.
                do {
                    let data = try ModelFiles.read(url)
                    let name = url.lastPathComponent
                    if ModelFiles.isSliced(data, name: name) {
                        load(data, name: name)
                    } else {
                        ModelFiles.open(data, name: name, router: router)
                    }
                } catch {
                    self.error = describe(error)
                }
            case .failure(let e): error = e.localizedDescription
            }
        }
        .onAppear(perform: takeIncomingFile)
        .onChange(of: router.incomingFile) { _, _ in takeIncomingFile() }
        .onChange(of: router.incomingData) { _, _ in takeIncomingFile() }
        .onChange(of: model.status?.ams.count) { _, _ in rematch() }
        .confirmationDialog(confirmTitle, isPresented: $confirm, titleVisibility: .visible) {
            Button("Upload and print") { Task { await startPrint() } }
            Button("Start later…") { startLater = true }
        } message: {
            Text("Check the plate is clear and it's the right plate type for this print.")
        }
        .sheet(isPresented: $startLater) {
            if let file {
                StartLaterSheet(data: file.data, name: file.name, request: currentRequest()) {
                    router.section = .dashboard
                }
            }
        }
    }

    // MARK: Picking

    private var picker: some View {
        VStack(spacing: 16) {
            ContentUnavailableView {
                Label("Print a sliced 3MF", systemImage: "cube.transparent")
            } description: {
                Text("Open a sliced 3MF to print it with full settings. STL, OBJ, STEP, PLY, AMF, glTF and other model files, and ZIPs of them, are converted and sliced on your slice server first.")
            } actions: {
                Button("Choose a file") { showImporter = true }
                    .primaryActionStyle()
                    .controlSize(.large)
            }
            if let error {
                InlineError(message: error, retry: { showImporter = true }).frame(maxWidth: 480)
            }
        }
        .padding()
        .scrollsAsPage()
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
        let name = url.lastPathComponent
        reading = name
        Task {
            let result: Result<Data, Error> = await Task.detached(priority: .userInitiated) {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                return Result { try Data(contentsOf: url) }
            }.value
            switch result {
            case .success(let data):
                load(data, name: name)
            case .failure(let e):
                reading = nil
                self.error = describe(e)
                file = nil
                preview = nil
            }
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
        reading = name
        Task {
            do {
                let p = try await model.previewInBackground(data, plate: nil)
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
            reading = nil
        }
    }

    private func selectPlate(_ index: UInt32) {
        guard let file else { return }
        plate = index
        options.plate = index
        Task {
            guard let p = try? await model.previewInBackground(file.data, plate: index),
                  plate == index, self.file == file else { return }
            preview = p
            applyAutoTrays(p)
        }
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
                    VStack(spacing: 8) {
                        thumbnail(plateInfo?.thumbnailPng, key: "plate:\(file.name):\(file.data.count):\(plate)")
                        Button { show3D = true } label: {
                            Label("View in 3D", systemImage: "rotate.3d").font(.subheadline.weight(.medium))
                                .frame(width: 120, height: 44)
                        }
                        .buttonStyle(.borderless)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(file.name).font(.headline).lineLimit(2)
                        if let slicer = preview.slicer { Text(slicer).font(.caption).foregroundStyle(.secondary) }
                        HStack(spacing: 16) {
                            Label(Format.duration(minutes: plateInfo?.printMinutes), systemImage: "clock")
                            if let g = plateInfo?.weightGrams { Label(String(format: "%.0f g", g), systemImage: "scalemass") }
                            if let cost = PrintCost.estimate(grams: plateInfo?.weightGrams.map { Double($0) }, minutes: plateInfo?.printMinutes) {
                                Text(PrintCost.text(cost))
                                    .accessibilityLabel("Costs about \(PrintCost.text(cost))")
                            }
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
                Toggle("Use the AMS", isOn: $options.useAms)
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
                        .foregroundStyle(.statusRed)
                }
            }

            Section("Before printing") {
                Toggle("Auto bed leveling", isOn: $options.bedLeveling)
                Toggle("Flow dynamics calibration", isOn: $options.flowCalibration)
                Toggle("Vibration compensation", isOn: $options.vibrationCalibration)
                Toggle("Timelapse", isOn: $options.timelapse)
            }
        }
        // Print stays in view at the bottom, however far the options
        // scroll, as on the model sheet.
        .safeAreaInset(edge: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                if let uploadProgress {
                    HStack(spacing: 16) {
                        ProgressRing(fraction: uploadProgress, tint: Color.appAccent, lineWidth: 6)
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
                    .contentSurface(in: DS.card)
                    .transition(.opacity)
                } else {
                    Button { confirm = true } label: {
                        Label("Print", systemImage: "printer.fill").frame(maxWidth: .infinity)
                    }
                    .accessibilityIdentifier("print.start")
                    .primaryActionStyle()
                    .controlSize(.large)
                    .transition(.opacity)
                    .disabled(blocker(preview) != nil)
                    if let reason = blocker(preview) {
                        Text(reason).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if let error {
                    InlineError(message: error, retry: { Task { await startPrint() } })
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 8)
            .frame(maxWidth: .infinity)
            .background(Color(uiColor: .systemGroupedBackground))
            .animation(.dsSpring, value: uploadProgress == nil)
        }
        .sheet(isPresented: $show3D) {
            NavigationStack {
                ModelPreview(source: .file(name: file.name, data: file.data, plate: plate), name: file.name,
                             picture: cachedThumbnail(plateInfo?.thumbnailPng, key: "plate:\(file.name):\(file.data.count):\(plate)"),
                             height: 520)
                    .padding()
                    .screenBackground()
                    .navigationTitle(file.name)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { Button("Done") { show3D = false } }
            }
        }
    }

    /// The plate render, decoded once at the drawn size and cached, since this
    /// form redraws whenever the printer reports a new temperature.
    private func thumbnail(_ png: Data?, key: String) -> some View {
        Group {
            if let image = cachedThumbnail(png, key: key) {
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                Image(systemName: "cube").font(.largeTitle).foregroundStyle(.secondary)
            }
        }
        .frame(width: 120, height: 120)
        .background(Color.primary.opacity(0.05), in: DS.inner)
    }

    private func cachedThumbnail(_ png: Data?, key: String) -> UIImage? {
        if let hit = ImageCache.shared.image(for: key) { return hit }
        guard let png, let image = ImageDecoder.downsample(png, maxPixel: 120 * displayScale) else { return nil }
        ImageCache.shared.insert(image, for: key)
        return image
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
                if let g = f.grams, let tray, let spool = SpoolStore.shared.spool(for: tray.index),
                   SpoolStore.shared.enabled, spool.gramsLeft < Double(g) {
                    Text("About \(Int(spool.gramsLeft)) g left on that roll")
                        .font(.caption).foregroundStyle(.statusOrange)
                }
            }
            Spacer()
            Image(systemName: "arrow.right").foregroundStyle(.tertiary)
                .accessibilityHidden(true)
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
                        .foregroundStyle(tray == nil ? Color.statusRed : Color.primary)
                    if let tray, tray.material?.uppercased() != f.material.uppercased() {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.statusOrange)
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

    /// Grams per tray for the spool count, from the slicer's figures.
    private func noteFilamentUse(_ request: PrintRequest) {
        guard let preview else { return }
        var grams: [UInt32: Double] = [:]
        for f in preview.filaments {
            guard let g = f.grams else { continue }
            let tray: UInt32
            if request.useAms {
                guard let t = trayChoice[f.filament], t >= 0 else { continue }
                tray = UInt32(t)
            } else {
                tray = 254
            }
            grams[tray, default: 0] += Double(g)
        }
        SpoolStore.shared.noteStart(grams: grams)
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
        guard await AlertCenter.shared.clearToPrint() else { return }
        let request = currentRequest()
        let id = UUID()
        uploadID = id
        uploadProgress = 0
        error = nil
        defer { if uploadID == id { uploadID = nil } }
        do {
            let result = try await model.startPrint(file.data, fileName: file.name, request: request) { fraction in
                guard uploadID == id else { return }
                uploadProgress = fraction
            }
            uploadID = nil
            noteFilamentUse(request)
            withAnimation(.dsSpring) { uploadProgress = nil }
            model.show(text: result == .confirmed ? "Print started" : "Print sent, waiting for the printer", isError: false)
            router.section = .dashboard
        } catch {
            uploadID = nil
            uploadProgress = nil
            self.error = describe(error)
        }
    }
}

