import SwiftUI

struct FilesView: View {
    @Environment(PrinterModel.self) private var model
    @Environment(LibraryModel.self) private var library
    @Environment(Router.self) private var router
    @State private var files: [SdFile] = []
    @State private var loading = false
    @State private var error: String?
    @State private var toDelete: SdFile?
    @State private var toReprint: SdFile?
    @State private var working: String?

    var body: some View {
        List {
            if let error {
                InlineError(message: error) { Task { await load() } }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
            }
            ForEach(files, id: \.name) { file in
                HStack {
                    Image(systemName: file.isDir ? "folder.fill" : icon(for: file.name))
                        .font(.title3)
                        .foregroundStyle(file.isDir ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                        .frame(width: 30)
                    VStack(alignment: .leading) {
                        Text(file.name).lineLimit(1)
                        Text(file.isDir ? Format.listingDate(file.modified) : "\(Format.bytes(file.size)) · \(Format.listingDate(file.modified))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if working == file.name {
                        ProgressView().transition(.opacity)
                    } else if !file.isDir {
                        // The same actions as swiping, in plain sight.
                        Menu {
                            if isPrintable(file) {
                                Button("Print again", systemImage: "printer") { toReprint = file }
                                Button("Save to library", systemImage: "star.square.on.square") { Task { await save(file) } }
                            }
                            Button("Delete", systemImage: "trash", role: .destructive) {
                                if SettingsRegistry.bool(SettingKey.confirmDeleteFiles) {
                                    toDelete = file
                                } else {
                                    Task { await delete(file) }
                                }
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle").font(.title3).frame(width: 44, height: 44)
                        }
                        .accessibilityLabel("Actions for \(file.name)")
                    }
                }
                .swipeActions {
                    if !file.isDir {
                        Button("Delete", role: .destructive) {
                            if SettingsRegistry.bool(SettingKey.confirmDeleteFiles) {
                                toDelete = file
                            } else {
                                Task { await delete(file) }
                            }
                        }
                    }
                }
                .swipeActions(edge: .leading) {
                    if isPrintable(file) {
                        Button("Print again") { toReprint = file }.tint(.statusGreen)
                        Button("Save to library") { Task { await save(file) } }.tint(.blue)
                    }
                }
                .contextMenu {
                    if isPrintable(file) {
                        Button("Print again", systemImage: "printer") { toReprint = file }
                        Button("Save to library", systemImage: "star.square.on.square") { Task { await save(file) } }
                    }
                }
            }
        }
        .animation(.dsSpring, value: files.map(\.name))
        .animation(.dsSpring, value: working)
        .screenBackground()
        .emptyState(files.isEmpty && error == nil) {
            if loading && files.isEmpty {
                ProgressView("Reading the SD card…")
            } else if !loading && files.isEmpty && error == nil {
                ContentUnavailableView("SD card is empty", systemImage: "sdcard")
            }
        }
        .navigationTitle("SD card")
        .toolbar {
            Button { Task { await load() } } label: {
                Image(systemName: "arrow.clockwise").spinningSymbol(loading)
            }
            .accessibilityLabel("Refresh")
            .help("Read the SD card again")
            .disabled(loading)
        }
        .task { await load() }
        .refreshable { await load() }
        .confirmationDialog(
            "Delete \(toDelete?.name ?? "")?",
            isPresented: Binding(get: { toDelete != nil }, set: { if !$0 { toDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete from SD card", role: .destructive) {
                if let file = toDelete { Task { await delete(file) } }
            }
        } message: {
            Text("This can't be undone.")
        }
        .confirmationDialog(
            "Print \(toReprint?.name ?? "") again?",
            isPresented: Binding(get: { toReprint != nil }, set: { if !$0 { toReprint = nil } }),
            titleVisibility: .visible
        ) {
            Button("Print again") {
                if let file = toReprint { Task { await reprint(file) } }
            }
        } message: {
            Text("Uses the file already on the SD card, with AMS trays matched automatically. Check the build plate is clear first.")
        }
    }

    private func isPrintable(_ file: SdFile) -> Bool {
        !file.isDir && file.name.lowercased().hasSuffix(".3mf")
    }

    private func reprint(_ file: SdFile) async {
        if let s = model.status, s.jobActive {
            model.show(text: "The printer is busy with \(s.jobName ?? "a job")", isError: true)
            return
        }
        // One SD card transfer at a time: the spinner and the printer's
        // single FTPS session are both shared.
        guard working == nil else { return }
        guard await AlertCenter.shared.clearToPrint() else { return }
        working = file.name
        defer { working = nil }
        do {
            // The 3MF is read back to pick the plate and match filaments; it
            // isn't uploaded again.
            let data = try await model.downloadFile(file.name)
            let preview = try model.preview(data, plate: nil)
            let result = try await model.printSdFile(data, sdName: file.name,
                                                     request: preferredPrintRequest(plate: preview.plate))
            model.show(text: result == .confirmed ? "Print started" : "Print sent, waiting for the printer",
                       isError: false)
            router.section = .dashboard
        } catch {
            model.show(error)
        }
    }

    private func save(_ file: SdFile) async {
        guard working == nil else { return }
        working = file.name
        defer { working = nil }
        do {
            let data = try await model.downloadFile(file.name)
            var name = file.name
            for suffix in [".3mf", ".gcode"] where name.lowercased().hasSuffix(suffix) {
                name = String(name.dropLast(suffix.count))
            }
            library.add(data, name: name)
        } catch {
            model.show(error)
        }
    }

    private func icon(for name: String) -> String {
        let lower = name.lowercased()
        if lower.hasSuffix(".3mf") { return "cube" }
        if lower.hasSuffix(".mp4") || lower.hasSuffix(".avi") { return "film" }
        if lower.hasSuffix(".gcode") { return "doc.text" }
        return "doc"
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do {
            files = try await model.listFiles()
                .filter { !$0.name.hasPrefix(".") }
                .sorted { ($0.isDir ? 0 : 1, $0.name.lowercased()) < ($1.isDir ? 0 : 1, $1.name.lowercased()) }
            error = nil
        } catch {
            self.error = describe(error)
        }
    }

    private func delete(_ file: SdFile) async {
        // The printer reports the job by its file name without extensions.
        let stem = [".gcode.3mf", ".3mf", ".gcode"].first { file.name.lowercased().hasSuffix($0) }
            .map { String(file.name.dropLast($0.count)) } ?? file.name
        if let s = model.status, s.jobActive, let job = s.jobName, job == stem || job == file.name {
            model.show(text: "\(file.name) is printing right now", isError: true)
            return
        }
        do {
            try await model.deleteFile(file.name)
            files.removeAll { $0.name == file.name }
            model.show(text: "Deleted \(file.name)", isError: false)
        } catch {
            model.show(error)
        }
    }
}
