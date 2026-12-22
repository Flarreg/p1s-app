import SwiftUI

/// Skip Parts: stop printing some parts of the running job, as the printer's
/// own screen and Bambu Handy allow. The plate is drawn from above with each
/// part's footprint; tap parts on the plate or in the list, then confirm.
struct SkipPartsView: View {
    @Environment(PrinterModel.self) private var model
    @Environment(LibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var phase = Phase.loading
    @State private var plate: UInt32?
    @State private var picked: Set<UInt64> = []
    @State private var confirming = false

    enum Phase {
        case loading
        case ready([PlateParts])
        case failed(String)
    }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Skip parts")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(picked.count > 1 ? "Skip \(picked.count) Parts" : "Skip part", role: .destructive) {
                            confirming = true
                        }
                        .disabled(!canSkip)
                    }
                }
                .confirmationDialog(dialogTitle, isPresented: $confirming, titleVisibility: .visible) {
                    Button(picked.count > 1 ? "Skip \(picked.count) Parts" : "Skip part", role: .destructive) { skip() }
                } message: {
                    Text("The printer stops printing \(picked.count > 1 ? "them" : "it") for the rest of this job. This can't be undone.")
                }
        }
        .task { await load() }
        .onChange(of: model.status?.jobActive) { _, active in
            // The job ended while the sheet was open.
            if active != true { dismiss() }
        }
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .loading:
            VStack(spacing: 12) {
                ProgressView()
                Text("Reading the print file…").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let message):
            ContentUnavailableView {
                Label("Parts can't be listed", systemImage: "square.dashed")
            } description: {
                Text(message)
            } actions: {
                Button("Try again") { Task { await load() } }
                    .controlSize(.large)
            }
        case .ready(let plates):
            let parts = parts(in: plates)
            if parts.isEmpty {
                ContentUnavailableView(
                    "No part labels",
                    systemImage: "square.dashed",
                    description: Text("This print file doesn't name its parts, so they can't be skipped one by one. Files sliced in Bambu Studio or OrcaSlicer name them.")
                )
            } else {
                list(parts, plates: plates)
            }
        }
    }

    private func list(_ parts: [PlatePart], plates: [PlateParts]) -> some View {
        let skipped = Set(model.status?.skippedParts ?? [])
        return Form {
            if plates.count > 1 {
                Section {
                    Picker("Plate", selection: Binding(get: { plate ?? plates[0].plate }, set: { plate = $0; picked = [] })) {
                        ForEach(plates, id: \.plate) { Text("Plate \($0.plate)").tag($0.plate) }
                    }
                } footer: {
                    Text("Pick the plate that is printing.")
                }
            }
            if parts.contains(where: { $0.bbox.count == 4 }) {
                Section {
                    PlateMap(parts: parts, skipped: skipped, picked: $picked)
                        .frame(maxWidth: 420)
                        .frame(maxWidth: .infinity)
                        .listRowInsets(EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16))
                } footer: {
                    Text("Seen from above, with the front of the printer at the bottom.")
                }
            }
            Section {
                ForEach(Array(parts.enumerated()), id: \.element.id) { i, part in
                    row(part, number: i + 1, skipped: skipped.contains(part.id) || part.skipped)
                }
            } header: {
                Text("\(parts.count) parts")
            } footer: {
                if allRemainingPicked(parts, skipped: skipped) {
                    Text("To skip every part that's left, stop the print instead.")
                }
            }
        }
        .formStyle(.grouped)
    }

    private func row(_ part: PlatePart, number: Int, skipped: Bool) -> some View {
        Button {
            toggle(part.id)
        } label: {
            HStack(spacing: 12) {
                Text("\(number)")
                    .font(.footnote.weight(.semibold).monospacedDigit())
                    .frame(minWidth: 24, minHeight: 24)
                    .background(Color.secondary.opacity(0.15), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                Text(part.name.isEmpty ? "Part \(number)" : part.name)
                    .foregroundStyle(skipped ? .secondary : .primary)
                    .strikethrough(skipped)
                Spacer()
                if skipped {
                    Text("Skipped").foregroundStyle(.secondary)
                } else if picked.contains(part.id) {
                    Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.tint)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(skipped)
        .accessibilityAddTraits(picked.contains(part.id) ? .isSelected : [])
    }

    // MARK: Logic

    private func parts(in plates: [PlateParts]) -> [PlatePart] {
        let index = plate ?? plates.first?.plate
        return plates.first { $0.plate == index }?.parts ?? []
    }

    private func toggle(_ id: UInt64) {
        if picked.contains(id) { picked.remove(id) } else { picked.insert(id) }
    }

    private func allRemainingPicked(_ parts: [PlatePart], skipped: Set<UInt64>) -> Bool {
        let left = parts.filter { !$0.skipped && !skipped.contains($0.id) }.map(\.id)
        return !left.isEmpty && Set(left).isSubset(of: picked)
    }

    private var canSkip: Bool {
        guard case .ready(let plates) = phase, !picked.isEmpty, model.pending == nil else { return false }
        return !allRemainingPicked(parts(in: plates), skipped: Set(model.status?.skippedParts ?? []))
    }

    private var dialogTitle: String {
        picked.count > 1 ? "Skip \(picked.count) parts?" : "Skip this part?"
    }

    private func skip() {
        let ids = Array(picked)
        let n = ids.count
        model.perform("Skip parts", success: n > 1 ? "Skipped \(n) parts" : "Skipped 1 part") {
            try await $0.skipParts(ids: ids)
        }
        dismiss()
    }

    /// The running job's file: the one this app sent, or the copy on the SD card.
    private func load() async {
        phase = .loading
        guard let status = model.status, status.jobActive else {
            phase = .failed("No print is running.")
            return
        }
        let key = status.gcodeFile ?? status.jobName ?? ""
        if let hit = SkipPartsCache.entry, hit.key == key, !key.isEmpty {
            plate = plate ?? hit.plate
            phase = .ready(hit.plates)
            return
        }
        var data: Data?
        var knownPlate: UInt32?
        if let sent = model.lastSent {
            switch sent.source {
            case .file(_, let bytes, let p):
                data = bytes
                knownPlate = p
            case .library(let id, let p):
                data = try? library.printLibrary?.modelBytes(id: id)
                knownPlate = p
            }
        }
        if data == nil {
            guard let file = status.gcodeFile, file.lowercased().hasSuffix(".3mf") else {
                phase = .failed("The printer didn't say which file it's printing, or it's plain G-code without part labels.")
                return
            }
            guard let session = model.currentSession else {
                phase = .failed("Not connected to the printer.")
                return
            }
            do {
                data = try await session.downloadFile(name: file.hasPrefix("/") ? file : "/" + file)
            } catch {
                phase = .failed("Couldn't read \(file) from the SD card. \(describe(error))")
                return
            }
        }
        guard let bytes = data else { return }
        let result = await Task.detached(priority: .userInitiated) { Result { try jobParts(bytes: bytes) } }.value
        switch result {
        case .success(let plates):
            let chosen = knownPlate ?? (plates.count == 1 ? plates.first?.plate : nil)
            plate = chosen
            if !key.isEmpty { SkipPartsCache.entry = (key, chosen, plates) }
            phase = .ready(plates)
        case .failure(let error):
            phase = .failed(describe(error))
        }
    }
}

/// The last job's parts, so opening the sheet again doesn't read the file again.
@MainActor
enum SkipPartsCache {
    static var entry: (key: String, plate: UInt32?, plates: [PlateParts])?
}

/// The 256 × 256 mm bed seen from above, each part's footprint numbered as
/// in the list below it.
private struct PlateMap: View {
    let parts: [PlatePart]
    let skipped: Set<UInt64>
    @Binding var picked: Set<UInt64>

    private static let bed: CGFloat = 256

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            let scale = side / Self.bed
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.secondary.opacity(0.08))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.secondary.opacity(0.3), lineWidth: 1)
                    }
                    .frame(width: side, height: side)
                ForEach(Array(parts.enumerated()), id: \.element.id) { i, part in
                    if part.bbox.count == 4 {
                        tile(part, number: i + 1, scale: scale)
                    }
                }
            }
            .frame(width: side, height: side)
        }
        .aspectRatio(1, contentMode: .fit)
    }

    private func tile(_ part: PlatePart, number: Int, scale: CGFloat) -> some View {
        let b = part.bbox.map { CGFloat($0) }
        // Bed y grows toward the back; the screen's grows down.
        let minSide: CGFloat = 8
        let w = max((b[2] - b[0]) * scale, minSide)
        let h = max((b[3] - b[1]) * scale, minSide)
        let x = b[0] * scale
        let y = (Self.bed - b[3]) * scale
        let isSkipped = skipped.contains(part.id) || part.skipped
        let isPicked = picked.contains(part.id)
        let shape = RoundedRectangle(cornerRadius: 3, style: .continuous)
        return Button {
            if isPicked { picked.remove(part.id) } else { picked.insert(part.id) }
        } label: {
            shape
                .fill(isSkipped ? Color.secondary.opacity(0.12) : isPicked ? Color.statusRed.opacity(0.25) : Color.appAccent.opacity(0.18))
                .overlay {
                    shape.strokeBorder(isSkipped ? Color.secondary.opacity(0.4) : isPicked ? Color.statusRed : Color.appAccent,
                                       style: StrokeStyle(lineWidth: isPicked ? 2 : 1, dash: isSkipped ? [3, 3] : []))
                }
                .overlay {
                    Text("\(number)")
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(isSkipped ? .secondary : .primary)
                        .minimumScaleFactor(0.5)
                }
                .frame(width: w, height: h)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isSkipped)
        .offset(x: x, y: y)
        .accessibilityLabel(part.name.isEmpty ? "Part \(number)" : part.name)
        .accessibilityValue(isSkipped ? "Skipped" : isPicked ? "Selected" : "")
    }
}
