import SwiftUI

/// A model from Explore, downloaded and sliced: the 3D shape on the plate,
/// what the print takes, anything to check, and Print.
struct ReadyToPrintView: View {
    let review: ExploreModel.Review
    @Environment(ExploreModel.self) private var explore
    @Environment(PrinterModel.self) private var printer
    @Environment(LibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var plate: UInt32 = 1
    @State private var sending = false
    /// Set by Not now and Print, so closing the sheet afterwards adds nothing.
    @State private var handled = false

    private var ready: ReadyToPrint { review.ready }
    private var model: SavedModel { ready.model }
    private var plateInfo: PlateSummary? { model.plates.first { $0.index == plate } }

    var body: some View {
        NavigationStack {
            Group {
                if sizeClass == .regular {
                    // iPad: the model on the left, the facts and buttons on the right.
                    HStack(alignment: .top, spacing: 24) {
                        preview(height: 520)
                        ScrollView { details }.frame(width: 340)
                    }
                    .padding(24)
                } else {
                    ScrollView {
                        VStack(spacing: 20) {
                            preview(height: 360)
                            details
                        }
                        .padding()
                    }
                }
            }
            .screenBackground()
            .navigationTitle("Ready to print")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Not now") { handled = true; explore.keepForLater(review); dismiss() }
                }
            }
        }
        .onAppear { plate = model.plates.first?.index ?? 1 }
        // A swipe down is the same as Not now, so the person still hears
        // that the model is kept.
        .onDisappear { if !handled { explore.keepForLater(review) } }
        .interactiveDismissDisabled(sending)
    }

    private func preview(height: CGFloat) -> some View {
        ModelPreview(source: .library(id: model.id, plate: plate), name: model.name,
                     picture: library.thumbnail(for: model), height: height)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 6) {
                Text(model.name).font(.title3.weight(.semibold)).lineLimit(3)
                if let site = model.sourceSite {
                    Text("From \(site)").font(.subheadline).foregroundStyle(.secondary)
                }
            }

            if model.plates.count > 1 {
                Picker("Plate", selection: $plate) {
                    ForEach(model.plates, id: \.index) { p in Text("Plate \(p.index)").tag(p.index) }
                }
                .pickerStyle(.segmented)
            }

            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 10) {
                fact("Print time", Format.duration(minutes: plateInfo?.printMinutes), "clock")
                if let g = plateInfo?.weightGrams {
                    fact("Filament", String(format: "%.0f g", g), "scalemass")
                }
                fact("Sliced", ready.slicedByServer ? "On your slice server" : "Already sliced in the file",
                     "square.stack.3d.up")
                if let from = ready.convertedFrom {
                    fact("Converted", "From \(from) to STL", "arrow.triangle.2.circlepath")
                }
            }
            .font(.subheadline)

            if !ready.notes.isEmpty {
                Text(ready.notes.joined(separator: " "))
                    .font(.footnote).foregroundStyle(.secondary)
            }

            if !ready.warnings.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    // Two warnings can read the same, so they go by position.
                    ForEach(Array(ready.warnings.enumerated()), id: \.offset) { _, w in
                        Label(w, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .symbolRenderingMode(.multicolor)
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentSurface(in: DS.tile)
            }

            VStack(spacing: 10) {
                Button {
                    sending = true
                    handled = true
                    // Close first, then send: the print warnings, if any, open
                    // as a sheet of their own, which can't show over this one
                    // (the send would wait for an answer nobody could give).
                    let explore = explore
                    let model = model
                    let plate = plate
                    let note = ExploreModel.conversionNote(ready)
                    let reviewID = review.id
                    if explore.pendingReview?.id == reviewID { explore.pendingReview = nil }
                    dismiss()
                    let printer = printer
                    let name = model.name
                    Task { @MainActor in
                        printer.show(text: "Sending \(name) to the printer…", isError: false, force: true)
                        // Let the sheet finish closing before anything else opens.
                        try? await Task.sleep(for: .milliseconds(450))
                        await explore.send(model, plate: plate, note: note)
                    }
                } label: {
                    Label(ready.warnings.isEmpty ? "Print" : "Print anyway", systemImage: "printer.fill")
                        .frame(maxWidth: .infinity)
                }
                .primaryActionStyle()
                .controlSize(.large)
                .disabled(sending)
                Text("\(model.name) is saved in your library either way.")
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
            }
        }
    }

    private func fact(_ label: String, _ value: String, _ symbol: String) -> some View {
        GridRow {
            Label(label, systemImage: symbol).foregroundStyle(.secondary)
            Text(value).monospacedDigit()
        }
    }
}
