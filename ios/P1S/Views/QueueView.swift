import SwiftUI

/// Prints waiting their turn. Nothing starts by itself: after each print the
/// person confirms the plate is clear.
struct QueueView: View {
    @Environment(LibraryModel.self) private var library
    @Environment(PrinterModel.self) private var model
    @Environment(Router.self) private var router
    @State private var confirmClear = false

    var body: some View {
        List {
            Section { header }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
            Section {
                ForEach(library.queue, id: \.id) { entry in
                    row(entry)
                        .swipeActions {
                            if entry.state != .printing {
                                Button("Remove", role: .destructive) { library.remove(entry) }
                            }
                            if case .failed = entry.state {
                                Button("Try again") { library.retry(entry) }.tint(.blue)
                            }
                        }
                        .moveDisabled(entry.state == .printing)
                        .transition(.asymmetric(insertion: .move(edge: .top).combined(with: .opacity),
                                                removal: .opacity))
                }
                .onMove { library.move(from: $0, to: $1) }
            } header: {
                if !library.queue.isEmpty { Text("Up next") }
            } footer: {
                if !library.queue.isEmpty {
                    Text("Drag to reorder. Each print uses the settings it was queued with.")
                }
            }
        }
        .animation(.dsSpring, value: library.queue.map(\.id))
        .animation(.dsSpring, value: library.queue.map(\.state))
        .screenBackground()
        .overlay {
            if library.queue.isEmpty {
                ContentUnavailableView {
                    Label("The queue is empty", systemImage: "list.number")
                } description: {
                    Text("Add prints from your library, then start them one after another.")
                } actions: {
                    Button("Open the library") { router.section = .library }
                        .primaryActionStyle()
                }
            }
        }
        .navigationTitle("Print queue")
        .toolbar {
            if library.queue.contains(where: { $0.state == .done || isFailed($0) }) {
                Button("Clear finished") { library.clearFinished() }
            }
            EditButton()
        }
        .onAppear { library.reload() }
        .confirmationDialog("Is the build plate clear?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("The plate is clear, start next") {
                Task { await library.plateIsClearStartNext() }
            }
        } message: {
            Text("The next print starts on the plate as it is now.")
        }
    }

    private var header: some View {
        headerContent
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassSurface(in: DS.card, tint: headerTint)
            .animation(.dsSpring, value: library.uploadProgress == nil)
            .dsHaptic(.warning, trigger: isClearPlate) { _, new in new }
    }

    private var isClearPlate: Bool {
        if case .clearPlate = library.next { return true }
        return false
    }

    private var headerTint: Color? {
        switch library.next {
        case .clearPlate: .orange.opacity(0.3)
        case .ready: Color.accentColor.opacity(0.25)
        default: nil
        }
    }

    @ViewBuilder
    private var headerContent: some View {
        if let progress = library.uploadProgress {
            VStack(alignment: .leading, spacing: 8) {
                ProgressView(value: progress)
                Text(progress < 1 ? "Uploading \(Int(progress * 100))%…" : "Starting…")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        } else {
            switch library.next {
            case .empty:
                if !library.queue.isEmpty {
                    Label("Everything in the queue is done or needs a retry.", systemImage: "checkmark.circle")
                }
            case .printing:
                Label("Printing \(model.status?.jobName ?? "the current item"). The next one waits until you clear the plate.",
                      systemImage: "printer.fill")
            case .printerBusy:
                Label("The printer is busy with another job.", systemImage: "hourglass")
            case .printerUnknown:
                Label("Waiting for the printer to connect.", systemImage: "wifi.exclamationmark")
            case .clearPlate:
                VStack(alignment: .leading, spacing: 10) {
                    Label("The last print is done. Take it off and clear the plate.", systemImage: "hand.raised.fill")
                    Button { confirmClear = true } label: {
                        Label("The plate is clear, start next", systemImage: "play.fill").frame(maxWidth: .infinity)
                    }
                    .primaryActionStyle()
                    .controlSize(.large)
                }
            case .ready:
                Button { confirmClear = true } label: {
                    Label("Start the next print", systemImage: "play.fill").frame(maxWidth: .infinity)
                }
                .primaryActionStyle()
                .controlSize(.large)
            }
        }
    }

    private func row(_ entry: QueueEntry) -> some View {
        HStack(spacing: 12) {
            stateIcon(entry.state)
                .font(.title3)
                .frame(width: 34, height: 34)
                .background(Color.primary.opacity(0.05), in: Circle())
                .contentTransition(.symbolEffect(.replace))
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.modelName.isEmpty ? "Removed model" : entry.modelName).lineLimit(1)
                Text(detail(entry)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer()
            if entry.copies > 1 {
                Text("×\(entry.copies)").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
    }

    private func detail(_ entry: QueueEntry) -> String {
        var parts = ["Plate \(entry.plate)", Format.duration(minutes: entry.printMinutes)]
        // The settings it was queued with, where they differ from a plain print.
        let r = entry.request
        parts.append(r.useAms ? "AMS" : "External spool")
        if r.timelapse { parts.append("Timelapse") }
        if !r.bedLeveling { parts.append("No bed leveling") }
        if r.flowCalibration { parts.append("Flow calibration") }
        if case .failed(let reason) = entry.state { parts.append(reason) }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private func stateIcon(_ state: QueueState) -> some View {
        switch state {
        case .waiting: Image(systemName: "clock").foregroundStyle(.secondary)
        case .printing: Image(systemName: "printer.fill").foregroundStyle(.tint)
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
    }

    private func isFailed(_ entry: QueueEntry) -> Bool {
        if case .failed = entry.state { return true }
        return false
    }
}
