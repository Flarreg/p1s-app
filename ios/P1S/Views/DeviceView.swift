import SwiftUI

/// The printer itself: filament and AMS, print options, the extruder,
/// calibration, firmware, maintenance and timelapses. What Bambu Handy keeps
/// under its device page.
struct DeviceView: View {
    @Environment(PrinterModel.self) private var model
    @State private var editing: EditTarget?

    struct EditTarget: Identifiable {
        let tray: Tray
        var id: UInt32 { tray.index }
    }

    var body: some View {
        let s = model.status
        Form {
            AMSSection(status: s) { editing = EditTarget(tray: $0) }
            PrintOptionsSection()
            ExtruderSection(status: s)
            CalibrationSection(status: s)
            Section("More") {
                NavigationLink { TimelapseListView() } label: {
                    Label("Timelapses", systemImage: "film.stack")
                }
                NavigationLink { MaintenanceView() } label: {
                    HStack {
                        Label("Maintenance", systemImage: "wrench.adjustable")
                        Spacer()
                        let due = MaintenanceStore.shared.dueCount
                        if due > 0 {
                            Text("\(due) due").font(.subheadline).foregroundStyle(.orange)
                        }
                    }
                }
                NavigationLink { FirmwareView() } label: {
                    Label("Firmware", systemImage: "cpu")
                }
            }
        }
        .formStyle(.grouped)
        .screenBackground()
        .navigationTitle("Maintenance")
        .disabled(!model.isConnected)
        .sheet(item: $editing) { target in
            FilamentEditor(tray: target.tray, active: s?.activeTray == target.tray.index)
        }
        .refreshable { await model.refresh() }
    }
}

// MARK: - AMS

private struct AMSSection: View {
    let status: StatusSnapshot?
    var edit: (Tray) -> Void
    @Environment(PrinterModel.self) private var model

    var body: some View {
        let busy = status?.jobActive ?? false
        ForEach(status?.ams ?? [], id: \.index) { unit in
            Section {
                ForEach(unit.trays, id: \.index) { tray in
                    trayRow(tray, busy: busy)
                }
                AMSOptionsRow(unit: unit.index, status: status)
            } header: {
                HStack {
                    Text("AMS \(unit.index + 1)")
                    Spacer()
                    if let h = unit.humidityLevel {
                        Text("Humidity \(h) of 5\(h <= 2 ? ", dry the desiccant" : "")")
                            .foregroundStyle(h <= 2 ? .orange : .secondary)
                    }
                    if let t = unit.temperature {
                        Text(Format.temp(t)).foregroundStyle(.secondary)
                    }
                }
            }
        }
        if let ext = status?.externalSpool {
            Section {
                trayRow(ext, busy: busy)
            } header: {
                Text("External spool")
            }
        }
        if let s = status, s.activeTray != nil, !busy {
            Section {
                Button("Unload filament") {
                    model.perform("Unload", success: "Unloading") { try await $0.unloadFilament() }
                }
            } footer: {
                Text("Heats the nozzle, cuts the filament and pulls it back into the AMS.")
            }
        }
    }

    private func trayRow(_ tray: Tray, busy: Bool) -> some View {
        let inUse = status?.activeTray == tray.index
        return HStack(spacing: 12) {
            FilamentSwatch(hex: tray.loaded ? tray.colorHex : nil, size: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(tray.loaded ? (tray.name ?? tray.material ?? "Filament") : "Empty")
                    .foregroundStyle(tray.loaded ? .primary : .secondary)
                Text(detail(tray)).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if inUse {
                Text("In use").font(.caption.weight(.semibold)).foregroundStyle(Color.accentColor)
            } else if tray.loaded && !busy {
                Button("Load") {
                    let temp = tray.nozzleTempMax ?? 220
                    model.perform("Load", success: "Loading \(tray.material ?? "filament")") {
                        try await $0.changeFilament(target: tray.index, temp: temp)
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            Button { edit(tray) } label: {
                Image(systemName: "slider.horizontal.3")
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Edit filament")
        }
        .contentShape(Rectangle())
    }

    private func detail(_ tray: Tray) -> String {
        guard tray.loaded else { return tray.index == 254 ? "Set what's loaded on the spool holder" : "Slot \(tray.index % 4 + 1)" }
        var parts: [String] = []
        if let m = tray.material { parts.append(m) }
        if let lo = tray.nozzleTempMin, let hi = tray.nozzleTempMax { parts.append("\(lo)–\(hi) °C") }
        if let r = tray.remainingPercent { parts.append("\(r)% left") }
        return parts.joined(separator: " · ")
    }
}

private struct AMSOptionsRow: View {
    let unit: UInt32
    let status: StatusSnapshot?
    @Environment(PrinterModel.self) private var model

    var body: some View {
        DisclosureGroup("AMS options") {
            toggle("Read new spools when inserted", status?.amsReadOnInsert) { v in (v, nil, nil) }
            toggle("Read all spools at power on", status?.amsReadAtPowerOn) { v in (nil, v, nil) }
            toggle("Estimate what's left on Bambu spools", status?.amsEstimateRemaining) { v in (nil, nil, v) }
        }
    }

    private func toggle(_ title: String, _ value: Bool?, _ change: @escaping (Bool) -> (Bool?, Bool?, Bool?)) -> some View {
        Toggle(title, isOn: Binding(
            get: { value ?? false },
            set: { new in
                let (a, b, c) = change(new)
                let insert = a ?? status?.amsReadOnInsert ?? true
                let power = b ?? status?.amsReadAtPowerOn ?? false
                let remain = c ?? status?.amsEstimateRemaining ?? true
                model.perform("AMS options") {
                    try await $0.setAmsOptions(ams: unit, readOnInsert: insert, readAtPowerOn: power, estimateRemaining: remain)
                }
            }))
        .disabled(value == nil)
    }
}

/// The filament presets the AMS knows by id, with their usual nozzle range.
struct FilamentPreset: Identifiable, Hashable {
    let id: String
    let material: String
    let name: String
    let low: UInt16
    let high: UInt16

    static let all: [FilamentPreset] = [
        .init(id: "GFA00", material: "PLA", name: "PLA Basic", low: 190, high: 230),
        .init(id: "GFA01", material: "PLA", name: "PLA Matte", low: 190, high: 230),
        .init(id: "GFG02", material: "PETG", name: "PETG HF", low: 230, high: 260),
        .init(id: "GFL99", material: "PLA", name: "Generic PLA", low: 190, high: 230),
        .init(id: "GFG99", material: "PETG", name: "Generic PETG", low: 220, high: 260),
        .init(id: "GFB99", material: "ABS", name: "Generic ABS", low: 240, high: 270),
        .init(id: "GFB98", material: "ASA", name: "Generic ASA", low: 240, high: 270),
        .init(id: "GFU99", material: "TPU", name: "Generic TPU", low: 200, high: 240),
        .init(id: "GFC99", material: "PC", name: "Generic PC", low: 260, high: 280),
        .init(id: "GFN99", material: "PA", name: "Generic PA", low: 260, high: 290),
    ]
}

private struct FilamentEditor: View {
    let tray: Tray
    let active: Bool
    @Environment(PrinterModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var preset: FilamentPreset
    @State private var color: Color
    @State private var low: Double
    @State private var high: Double

    init(tray: Tray, active: Bool) {
        self.tray = tray
        self.active = active
        let p = FilamentPreset.all.first { $0.id == tray.filamentId }
            ?? FilamentPreset.all.first { $0.name == tray.name }
            ?? FilamentPreset.all.first { $0.material == tray.material && $0.name.hasPrefix("Generic") }
            ?? FilamentPreset.all[3]
        _preset = State(initialValue: p)
        _color = State(initialValue: Color(hex: tray.colorHex ?? "FFFFFF") ?? .white)
        let lo = Double(min(max(tray.nozzleTempMin ?? p.low, 150), 300))
        let hi = Double(min(max(tray.nozzleTempMax ?? p.high, 150), 300))
        _low = State(initialValue: min(lo, hi))
        _high = State(initialValue: max(lo, hi))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Filament", selection: $preset) {
                        ForEach(FilamentPreset.all) { p in
                            Text(p.name).tag(p)
                        }
                    }
                    ColorPicker("Colour", selection: $color, supportsOpacity: false)
                }
                Section {
                    Stepper("Lowest \(Int(low)) °C", value: $low, in: 150...high, step: 5)
                    Stepper("Highest \(Int(high)) °C", value: $high, in: low...300, step: 5)
                } header: {
                    Text("Nozzle temperature")
                } footer: {
                    Text("The range the printer heats to when it loads this spool. Slicer settings still decide the print temperature.")
                }
            }
            .formStyle(.grouped)
            .navigationTitle(tray.index == 254 ? "External spool" : "Slot \(tray.index % 4 + 1)")
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: preset) { _, p in
                low = Double(p.low)
                high = Double(p.high)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func save() {
        let setting = TrayFilamentSetting(tray: tray.index, filamentId: preset.id, material: preset.material,
                                          colorHex: color.hexRGB, nozzleMin: UInt16(low), nozzleMax: UInt16(high))
        model.perform("Filament", success: "Saved \(preset.name)") { try await $0.setTrayFilament(setting: setting) }
        dismiss()
    }
}

// MARK: - Print options

private struct PrintOptionsSection: View {
    @Environment(PrinterModel.self) private var model
    @AppStorage(PrefKey.autoRecovery) private var autoRecovery = true
    @AppStorage(PrefKey.autoRefill) private var autoRefill = false

    var body: some View {
        Section {
            Toggle("Recover from step loss", isOn: $autoRecovery)
                .onChange(of: autoRecovery) { _, v in
                    model.perform("Print options") { try await $0.setPrintOptions(autoRecovery: v, autoRefill: nil) }
                }
            Toggle("Switch to a matching spool when one runs out", isOn: $autoRefill)
                .onChange(of: autoRefill) { _, v in
                    model.perform("Print options") { try await $0.setPrintOptions(autoRecovery: nil, autoRefill: v) }
                }
        } header: {
            Text("Print options")
        } footer: {
            Text("The P1S doesn't report these back, so the switches show what this iPad last sent.")
        }
    }
}

// MARK: - Extruder

private struct ExtruderSection: View {
    let status: StatusSnapshot?
    @Environment(PrinterModel.self) private var model

    var body: some View {
        let hot = (status?.nozzleTemp ?? 0) >= 170
        let busy = status?.jobActive ?? false
        Section {
            HStack {
                Button { extrude(-10) } label: { Label("Retract 10 mm", systemImage: "arrow.up") }
                Spacer()
                Button { extrude(10) } label: { Label("Feed 10 mm", systemImage: "arrow.down") }
            }
            .buttonStyle(.bordered)
            .disabled(!hot || busy)
            if !hot && !busy {
                Button("Heat the nozzle to 220 °C") {
                    model.perform("Nozzle temperature", success: "Heating") { try await $0.setNozzleTemp(celsius: 220) }
                }
            }
        } header: {
            Text("Extruder")
        } footer: {
            Text(busy ? "Off while a print runs." : hot ? "Moves filament through the hotend, to purge a colour or check flow."
                 : "The nozzle has to be at 170 °C or more to move filament.")
        }
    }

    private func extrude(_ mm: Float) {
        model.perform(mm > 0 ? "Feed" : "Retract") { try await $0.extrude(millimetres: mm) }
    }
}

// MARK: - Calibration

private struct CalibrationSection: View {
    let status: StatusSnapshot?
    @Environment(PrinterModel.self) private var model
    @State private var bed = true
    @State private var vibration = true
    @State private var motor = false
    @State private var confirm = false

    var body: some View {
        let busy = status?.jobActive ?? false
        Section {
            Toggle("Bed leveling", isOn: $bed)
            Toggle("Vibration compensation", isOn: $vibration)
            Toggle("Motor noise cancellation", isOn: $motor)
            Button("Calibrate") { confirm = true }
                .disabled(busy || !(bed || vibration || motor))
        } header: {
            Text("Calibration")
        } footer: {
            Text("Takes about \(minutes) minutes. Clear the plate first.")
        }
        .confirmationDialog("Start calibration?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Calibrate") {
                model.perform("Calibration", success: "Calibrating") {
                    try await $0.calibrate(bedLeveling: bed, vibration: vibration, motorNoise: motor)
                }
            }
        } message: {
            Text("The printer homes and moves on its own. Keep hands out of it.")
        }
    }

    private var minutes: Int { (bed ? 6 : 0) + (vibration ? 5 : 0) + (motor ? 4 : 0) }
}

// MARK: - Firmware

private struct FirmwareView: View {
    @Environment(PrinterModel.self) private var model
    @State private var modules: [FirmwareModule]?
    @State private var error: String?

    var body: some View {
        Form {
            if let modules {
                Section {
                    ForEach(modules, id: \.name) { m in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(label(m.name))
                                Spacer()
                                Text(m.version ?? "–").monospacedDigit().foregroundStyle(.secondary)
                            }
                            if let sn = m.serial, !sn.isEmpty {
                                Text("Serial \(sn)").font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                            }
                        }
                    }
                } footer: {
                    Text("Updates are installed from the printer's screen or Bambu Handy; this app doesn't install firmware.")
                }
            } else if let error {
                Section { Text(error).foregroundStyle(.secondary) }
            } else {
                Section { HStack { ProgressView(); Text("Asking the printer…").foregroundStyle(.secondary) } }
            }
        }
        .formStyle(.grouped)
        .screenBackground()
        .navigationTitle("Firmware")
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        guard let session = model.currentSession else {
            error = "Not connected to the printer"
            return
        }
        do {
            modules = try await session.firmwareVersions()
            error = nil
        } catch {
            self.error = describe(error)
        }
    }

    private func label(_ name: String) -> String {
        switch name {
        case "ota": "Printer firmware"
        case "mc": "Motion controller"
        case "th": "Toolhead"
        case "esp32": "Wi-Fi module"
        default:
            if name.hasPrefix("ams/") { "AMS \((Int(name.dropFirst(4)) ?? 0) + 1)" } else { name }
        }
    }
}
