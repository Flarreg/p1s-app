import SwiftUI

/// Settings › Filament and cost: the settings from the registry, then the
/// rolls the app is counting and what purge planning would do with the
/// colours loaded now.
struct FilamentSettings: View {
    var body: some View {
        RegistrySettingsPage(page: .filament) {
            SpoolSection()
            SpoolmanSection()
            PurgePreviewSection()
        }
    }
}

private struct SpoolSection: View {
    @AppStorage(SettingKey.spoolTracking) private var tracking = true
    @State private var editing: SpoolStore.Spool?
    private var store: SpoolStore { .shared }

    var body: some View {
        if tracking {
            Section {
                if store.spools.isEmpty {
                    Text("No rolls yet. They show up here once the printer reports what's loaded.")
                        .foregroundStyle(.secondary)
                }
                ForEach(store.spools) { s in
                    Button { editing = s } label: { row(s) }
                        .buttonStyle(.plain)
                }
            } header: {
                Text("Your rolls")
            } footer: {
                Text("Tap a roll to correct it or mark a fresh one. The count only covers prints started from this app.")
            }
            .sheet(item: $editing) { SpoolEditor(spool: $0) }
        }
    }

    private func row(_ s: SpoolStore.Spool) -> some View {
        HStack(spacing: 12) {
            FilamentSwatch(hex: s.colorHex)
            VStack(alignment: .leading, spacing: 2) {
                Text(store.label(s))
                Text(s.guessed ? "Assumed full until you set it" : "Counted from your prints")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 4) {
                Text("\(Int(s.gramsLeft.rounded())) g left").monospacedDigit()
                    .foregroundStyle(s.gramsLeft <= SettingsRegistry.double(SettingKey.spoolLowGrams) ? .orange : .primary)
                ProgressView(value: min(1, s.gramsLeft / max(1, s.fullGrams)))
                    .frame(width: 90)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("Edit how much is left")
    }
}

private struct SpoolEditor: View {
    let spool: SpoolStore.Spool
    @Environment(\.dismiss) private var dismiss
    @State private var left: Double = 0
    @State private var full: Double = 1000

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Left on the roll", value: "\(Int(left)) g")
                    Slider(value: $left, in: 0...full, step: 5)
                    Stepper("Roll weight: \(Int(full)) g", value: $full, in: 250...3000, step: 50)
                        .onChange(of: full) { _, new in left = min(left, new) }
                } footer: {
                    Text("Weigh the roll and take off the empty spool's weight (often 200 to 250 g for cardboard, printed on the label) for the best count.")
                }
                Section {
                    Button("This is a new roll") { left = full }
                }
            }
            .navigationTitle(SpoolStore.shared.label(spool))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        SpoolStore.shared.set(tray: spool.tray, gramsLeft: left, fullGrams: full)
                        dismiss()
                    }
                }
            }
            .onAppear {
                left = spool.gramsLeft
                full = spool.fullGrams
            }
        }
        .presentationDetents([.medium])
    }
}

private struct PurgePreviewSection: View {
    @Environment(PrinterModel.self) private var model
    @AppStorage(SettingKey.purgeEnabled) private var enabled = false
    @AppStorage(SettingKey.purgeLean) private var lean = "0.5"

    private var colors: [String] {
        guard let s = model.status else { return [] }
        var seen: [String] = []
        for t in s.ams.flatMap(\.trays) where t.loaded {
            if let hex = t.colorHex?.uppercased(), !seen.contains(hex) { seen.append(hex) }
        }
        return seen
    }

    var body: some View {
        if enabled {
            Section {
                if colors.count < 2 {
                    Text("Load two or more colors in the AMS to see what it plans.")
                        .foregroundStyle(.secondary)
                } else {
                    let plan = purgePlan(colors: colors, layers: 100, aggressiveness: Double(lean) ?? 0.5, defaultMm3: 0)
                    let perChange = plan.matrix.flatMap { $0 }.filter { $0 > 0 }
                    LabeledContent("Best order") {
                        HStack(spacing: 4) {
                            ForEach(plan.order, id: \.self) { FilamentSwatch(hex: colors[Int($0)], size: 16) }
                        }
                    }
                    if let lo = perChange.min(), let hi = perChange.max() {
                        LabeledContent("Each change", value: "\(Int(lo)) to \(Int(hi)) mm³")
                    }
                    LabeledContent("Per 100 layers, all colors",
                                   value: "about \(Format.number(plan.perLayerPlannedMm3 * 100 / 1000 * 1.24, digits: 0)) g")
                    if plan.bleedRisk {
                        Label("Lean enough that a faint tint of the previous color can show after a change, most on light colors.",
                              systemImage: "exclamationmark.triangle")
                            .font(.footnote).foregroundStyle(.statusOrange)
                    }
                }
            } header: {
                Text("What it plans for your loaded colors")
            } footer: {
                Text("This app's own estimate from how light and how strong each color is. It only changes prints your PC slices with its own profiles. Files that arrive already sliced, like most MakerWorld projects, keep the purges they were sliced with.")
            }
        }
    }
}

/// Optional Spoolman sync: the server address, a check, and which spool
/// each slot holds. Hidden behind one switch, off by default.
private struct SpoolmanSection: View {
    @AppStorage(PrefKey.spoolmanOn) private var on = false
    @AppStorage(PrefKey.spoolmanURL) private var address = ""
    @State private var checking = false
    @State private var checkMessage: String?
    @State private var links: [UInt32: UInt32] = [:]
    private var sync: SpoolmanSync { .shared }
    private static let trays: [UInt32] = [0, 1, 2, 3, 254]

    var body: some View {
        Section {
            Toggle("Sync with Spoolman", isOn: $on)
            if on {
                TextField("Server address, e.g. http://192.168.1.20:7912", text: $address)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onSubmit { Task { await check() } }
                Button {
                    Task { await check() }
                } label: {
                    HStack {
                        Text("Check and list spools")
                        if checking { Spacer(); ProgressView() }
                    }
                }
                .disabled(checking || address.isEmpty)
                if let checkMessage {
                    Text(checkMessage).font(.footnote).foregroundStyle(.secondary)
                }
                if !sync.spools.isEmpty {
                    ForEach(Self.trays, id: \.self) { tray in
                        Picker(tray == 254 ? "External spool" : "AMS slot \(tray + 1)", selection: binding(tray)) {
                            Text("Not linked").tag(UInt32(0))
                            ForEach(sync.spools, id: \.id) { spool in
                                Text(spool.label).tag(spool.id)
                            }
                        }
                    }
                }
                if !sync.pending.isEmpty {
                    LabeledContent("Waiting to send", value: "\(sync.pending.count)")
                    Button("Send now") { Task { await sync.flush() } }
                }
                if let message = sync.lastMessage {
                    Text(message).font(.footnote).foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Spoolman")
        } footer: {
            Text("Spoolman is a spool tracker you run on your own computer. When this is on, the grams each print used from a linked slot are sent to that spool after the print ends, for prints started from this app. If Spoolman can't be reached, they're kept and sent later, once.")
        }
        .onAppear { links = Dictionary(uniqueKeysWithValues: Self.trays.map { ($0, SpoolmanSync.linkedSpool(tray: $0) ?? 0) }) }
        .task(id: on) { if on, !address.isEmpty, sync.spools.isEmpty { await check() } }
    }

    private func binding(_ tray: UInt32) -> Binding<UInt32> {
        Binding(get: { links[tray] ?? 0 }, set: { new in
            links[tray] = new
            SpoolmanSync.link(tray: tray, spool: new == 0 ? nil : new)
        })
    }

    private func check() async {
        checking = true
        defer { checking = false }
        if let problem = await sync.loadSpools() {
            checkMessage = problem
        } else {
            checkMessage = sync.spools.isEmpty ? "Connected. Spoolman has no spools yet." : "Connected. \(sync.spools.count) spools."
        }
    }
}
