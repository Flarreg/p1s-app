import SwiftUI

struct FilesView: View {
    @Environment(PrinterModel.self) private var model
    @State private var files: [SdFile] = []
    @State private var loading = false
    @State private var error: String?
    @State private var toDelete: SdFile?

    var body: some View {
        List {
            if let error {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
            }
            ForEach(files, id: \.name) { file in
                HStack {
                    Image(systemName: file.isDir ? "folder" : icon(for: file.name))
                        .foregroundStyle(.secondary)
                        .frame(width: 28)
                    VStack(alignment: .leading) {
                        Text(file.name).lineLimit(1)
                        Text(file.isDir ? file.modified : "\(Format.bytes(file.size)) · \(file.modified)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .swipeActions {
                    if !file.isDir {
                        Button("Delete", role: .destructive) { toDelete = file }
                    }
                }
            }
        }
        .overlay {
            if loading && files.isEmpty {
                ProgressView()
            } else if !loading && files.isEmpty && error == nil {
                ContentUnavailableView("SD card is empty", systemImage: "sdcard")
            }
        }
        .navigationTitle("SD card")
        .toolbar {
            Button { Task { await load() } } label: { Image(systemName: "arrow.clockwise") }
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
        do {
            try await model.deleteFile(file.name)
            files.removeAll { $0.name == file.name }
            model.show(text: "Deleted \(file.name)", isError: false)
        } catch {
            model.show(error)
        }
    }
}
