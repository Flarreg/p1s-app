import SwiftUI

/// The printer itself: filament and AMS, print behaviour, calibration,
/// firmware, maintenance and timelapses. (Moving filament by hand is on
/// Controls, with the other machine controls.) What Bambu Handy keeps
/// under its device page.
struct DeviceView: View {
    @Environment(PrinterModel.self) private var model
    @Environment(Router.self) private var router
    @State private var editing: EditTarget?

    struct EditTarget: Identifiable {
        let tray: Tray
        var id: UInt32 { tray.index }
    }

    var body: some View {
        let s = model.status
        let offline = !model.isConnected
        Form {
            if offline {
                // Say why the printer's settings are greyed; Maintenance,
                // kept on this iPad, still works.
                Section {
                    Label("Not connected to the printer. Its settings show again once it reports. Maintenance still works.",
                          systemImage: "wifi.slash")
                        .foregroundStyle(.secondary)
                }
            }
            Group {
                AttentionSection()
                AMSSection(status: s) { editing = EditTarget(tray: $0) }
                PrintOptionsSection()
                PrinterChecksSection(status: s)
                NozzleSection(status: s)
                CalibrationSection(status: s)
            }
            .disabled(offline)
            Section("More") {
                NavigationLink { TimelapseListView() } label: {
                    Label("Timelapses", systemImage: "film.stack")
                }
                .disabled(offline)
                NavigationLink { MaintenanceView() } label: {
                    HStack {
                        Label("Maintenance", systemImage: "wrench.adjustable")
                        Spacer()
                        let due = MaintenanceStore.shared.dueCount
                        if due > 0 {
                            Text("\(due) due").font(.subheadline).foregroundStyle(.statusOrange)
                        }
                    }
                }
                NavigationLink { FirmwareView() } label: {
                    Label("Firmware", systemImage: "cpu")
                }
                .disabled(offline)
            }
        }
        .formStyle(.grouped)
        .listSectionSpacing(24)
        .screenBackground()
        .navigationTitle("Device")
        // A warning's "Open Maintenance" lands here and goes straight on.
        .navigationDestination(isPresented: Binding(get: { router.showMaintenance },
                                                    set: { router.showMaintenance = $0 })) {
            MaintenanceView()
        }
        .sheet(item: $editing) { target in
            FilamentEditor(tray: target.tray, active: s?.activeTray == target.tray.index)
        }
        .refreshable { await model.refresh() }
    }
}

// MARK: - Needs attention

/// What the alerts are about, with the fix. Only shows when something needs
/// attention. Printer-reported items clear on their own when the printer
/// stops reporting them; maintenance clears when you mark it done.
private struct AttentionSection: View {
    @Environment(PrinterModel.self) private var model

    var body: some View {
        let alerts = AlertCenter.shared.current
        if !alerts.isEmpty {
            Section {
                ForEach(alerts, id: \.id) { a in
                    AttentionRow(alert: a)
                }
                // The same hold-to-stop as the Dashboard's critical card, so
                // a critical alert never shows here without a way to stop.
                if alerts.contains(where: { $0.level == .critical }) {
                    // The controls the fix steps name ("the Bed off button").
                    if alerts.contains(where: { $0.level == .critical && ($0.origin == .printer || $0.origin == .demo) }) {
                        WarningControls()
                            .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))
                    }
                    EmergencyStopPanel()
                }
            } header: {
                Text("Needs attention")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(footer(alerts))
                    if let last = AlertCenter.shared.lastOverride { Text(last).foregroundStyle(.statusRed) }
                }
            }
        }
    }

    private func footer(_ alerts: [IssueAlert]) -> String {
        if alerts.contains(where: { $0.level == .critical }) {
            return AlertCenter.gateRule
        }
        if alerts.contains(where: { $0.level == .serious }) {
            return "Starting a print asks you once first."
        }
        return "Nothing stops a print. These are coming up."
    }
}

private struct AttentionRow: View {
    let alert: IssueAlert
    @Environment(Router.self) private var router
    // Critical ones start open: what it can damage should be in view.
    @State private var expanded: Bool

    private func labeled(_ label: String, _ text: String, color: Color? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
            Text(text).font(.callout).foregroundStyle(color ?? .primary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 2)
    }

    init(alert: IssueAlert) {
        self.alert = alert
        _expanded = State(initialValue: alert.level == .critical)
    }

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            // The same three labeled parts as the critical popup and card.
            labeled("What's wrong", alert.why)
            labeled("What it can damage", alert.risk, color: alert.level == .critical ? .dangerText : nil)
            // No button to Device while on Device.
            FixSteps(alert: alert, go: alert.goTo == .device ? nil : { router.open($0) })
            Text(origin).font(.caption).foregroundStyle(.secondary)
            if alert.origin == .maintenanceLog, alert.id.hasPrefix("maint:") {
                Button("I've done it") {
                    MaintenanceStore.shared.markDone(String(alert.id.dropFirst("maint:".count)))
                }
            }
            if alert.origin == .spoolTracker, let tray = UInt32(alert.id.dropFirst("spool:".count)) {
                Button("I loaded a new roll") { SpoolStore.shared.refill(tray: tray) }
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: AlertBadge.icon(alert.level))
                    .foregroundStyle(AlertBadge.color(alert.level))
                    .frame(width: 24)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(alert.title)
                    // The same one-line explanation as on the Dashboard;
                    // where it came from is inside.
                    if !expanded {
                        Text(alert.why).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(alert.title), \(levelName)")
        }
    }

    private var levelName: String {
        switch alert.level {
        case .minor: "due soon"
        case .serious: "sort out before printing"
        case .critical: "fix before printing"
        }
    }

    private var origin: String {
        switch alert.origin {
        case .printer: "Reported by the printer"
        case .maintenanceLog: "From your maintenance log. Clears when you mark it done."
        case .demo: "Test alert from the demo printer"
        case .spoolTracker: "This app's count of the roll. Clears when you load a new one or fix the count."
        }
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
                // The four slots side by side, as they sit in the AMS.
                HStack(alignment: .top, spacing: 10) {
                    ForEach(unit.trays, id: \.index) { tray in
                        slot(tray, busy: busy)
                    }
                }
                .padding(.vertical, 6)
                CommandStatus(key: "ams.load")
                AMSOptionsRow(unit: unit.index, status: status)
            } header: {
                HStack {
                    Text("AMS \(unit.index + 1)")
                    Spacer()
                    if let h = unit.humidityLevel {
                        Text("Humidity: \(Format.humidity(h))\(h <= 2 ? ". Dry the desiccant." : "")")
                            .foregroundStyle(h <= 2 ? Color.statusOrange : Color(uiColor: .secondaryLabel))
                    }
                    if let t = unit.temperature {
                        Text("·").foregroundStyle(Color(uiColor: .tertiaryLabel))
                        Text(Format.temp(t)).foregroundStyle(Color(uiColor: .secondaryLabel))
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
                Text("In use").font(.caption.weight(.semibold)).foregroundStyle(Color.appAccent)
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
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Edit filament")
        }
        .contentShape(Rectangle())
    }

    /// One AMS slot: the spool's colour, what the printer says is in it,
    /// and whether it's feeding now. Tap for Load and Edit.
    private func slot(_ tray: Tray, busy: Bool) -> some View {
        let inUse = status?.activeTray == tray.index
        return Menu {
            if tray.loaded && !inUse {
                Button {
                    let temp = tray.nozzleTempMax ?? 220
                    model.perform("Load slot \(tray.index % 4 + 1)", key: "ams.load") {
                        try await $0.changeFilament(target: tray.index, temp: temp)
                    }
                } label: { Label("Load into the Nozzle", systemImage: "arrow.down.to.line") }
                .disabled(busy)
            }
            Button { edit(tray) } label: { Label("Set filament…", systemImage: "slider.horizontal.3") }
        } label: {
            VStack(spacing: 6) {
                Text("Slot \(tray.index % 4 + 1)").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                FilamentSwatch(hex: tray.loaded ? tray.colorHex : nil, size: 44)
                Text(tray.loaded ? (tray.material ?? "Filament") : "Empty")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(tray.loaded ? .primary : .secondary)
                Text(tray.loaded ? (tray.name ?? " ") : " ")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                // Only what the printer reports: Bambu spools with remain
                // estimate on. Nothing is guessed for other spools.
                Text(tray.remainingPercent.map { "\($0)% left" } ?? " ")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Text(inUse ? "In use" : " ")
                    .font(.caption.weight(.semibold)).foregroundStyle(Color.appAccent)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                if inUse { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.appAccent, lineWidth: 2) }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Slot \(tray.index % 4 + 1), \(tray.loaded ? detail(tray) : "empty")\(inUse ? ", in use" : "")")
    }

    private func detail(_ tray: Tray) -> String {
        guard tray.loaded else { return tray.index == 254 ? "Set what's loaded on the spool holder" : "Slot \(tray.index % 4 + 1)" }
        var parts: [String] = []
        if let m = tray.material { parts.append(m) }
        if let lo = tray.nozzleTempMin, let hi = tray.nozzleTempMax { parts.append("\(Format.temp(Float(lo)))–\(Format.temp(Float(hi)))") }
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

struct FilamentEditor: View {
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
                    // The slot's color as a swatch, with the system picker
                    // beside it to change it.
                    HStack(spacing: 12) {
                        Text("Color")
                        Spacer()
                        FilamentSwatch(hex: color.hexRGB, size: 26)
                        ColorPicker("Color", selection: $color, supportsOpacity: false)
                            .labelsHidden()
                    }
                }
                Section {
                    Stepper("Lowest \(Format.temp(Float(low)))", value: $low, in: 150...high, step: 5)
                    Stepper("Highest \(Format.temp(Float(high)))", value: $high, in: low...300, step: 5)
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
        // Sized to its rows, so the editor isn't half empty on iPad.
        .shortFormSheet(height: 440)
        .presentationBackground(Color(uiColor: .systemGroupedBackground))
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

// MARK: - The printer's own checks and camera

/// The printer's spaghetti check and its camera switches. Each shows what
/// the printer last reported; a change shows as sent until the printer's
/// next report agrees.
private struct PrinterChecksSection: View {
    let status: StatusSnapshot?
    @Environment(PrinterModel.self) private var model

    var body: some View {
        Section {
            Toggle(isOn: Binding(get: { status?.spaghettiDetection ?? false }, set: { setSpaghetti(enabled: $0) })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Spaghetti check")
                    if status?.spaghettiDetection == nil { Text("Not reported yet").font(.caption).foregroundStyle(.secondary) }
                }
            }
            .disabled(status?.spaghettiDetection == nil)
            if status?.spaghettiDetection == true {
                Toggle("Pause the print when it triggers", isOn: Binding(
                    get: { status?.spaghettiPausesPrint ?? true },
                    set: { setSpaghetti(enabled: true, pause: $0) }))
                Picker("Sensitivity", selection: Binding(
                    get: { status?.spaghettiSensitivity ?? .medium },
                    set: { setSpaghetti(enabled: true, sensitivity: $0) })) {
                    Text("Low").tag(DetectionSensitivity.low)
                    Text("Medium").tag(DetectionSensitivity.medium)
                    Text("High").tag(DetectionSensitivity.high)
                }
            }
            CommandStatus(key: "xcam")
            Toggle(isOn: Binding(get: { status?.timelapse ?? false }, set: { on in
                model.perform(on ? "Timelapse on" : "Timelapse off", key: "camera") { try await $0.setCameraTimelapse(on: on) }
            })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Record timelapses")
                    if status?.timelapse == nil { Text("Not reported yet").font(.caption).foregroundStyle(.secondary) }
                }
            }
            .disabled(status?.timelapse == nil)
            Toggle(isOn: Binding(get: { status?.cameraRecording ?? false }, set: { on in
                model.perform(on ? "Camera recording on" : "Camera recording off", key: "camera") { try await $0.setCameraRecording(on: on) }
            })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Camera recording")
                    if status?.cameraRecording == nil { Text("Not reported yet").font(.caption).foregroundStyle(.secondary) }
                }
            }
            .disabled(status?.cameraRecording == nil)
            CommandStatus(key: "camera")
        } header: {
            Text("Printer checks and camera")
        } footer: {
            Text("These run on the printer. Higher sensitivity catches problems sooner but pauses more often by mistake.")
        }
    }

    private func setSpaghetti(enabled: Bool, pause: Bool? = nil, sensitivity: DetectionSensitivity? = nil) {
        model.perform(enabled ? "Spaghetti check on" : "Spaghetti check off", key: "xcam") {
            try await $0.setSpaghettiDetection(enabled: enabled, pausePrint: pause, sensitivity: sensitivity)
        }
    }
}

/// The nozzle the printer thinks is fitted. Telling it the wrong one makes
/// it refuse or spoil prints sliced for another, so a change asks first.
private struct NozzleSection: View {
    let status: StatusSnapshot?
    @Environment(PrinterModel.self) private var model
    @State private var diameter: Float = 0.4
    @State private var material = NozzleMaterial.stainlessSteel
    @State private var confirm = false

    private var reportedDiameter: Float? { status?.nozzleDiameter.flatMap(Float.init) }
    private var reportedMaterial: NozzleMaterial? {
        switch status?.nozzleType {
        case "hardened_steel": .hardenedSteel
        case "stainless_steel": .stainlessSteel
        default: nil
        }
    }
    private var changed: Bool {
        guard let d = reportedDiameter, let m = reportedMaterial else { return true }
        return abs(d - diameter) > 0.01 || m != material
    }

    var body: some View {
        let busy = status?.jobActive ?? false
        Section {
            LabeledContent("Fitted now", value: fittedText)
            Picker("Size", selection: $diameter) {
                ForEach([Float(0.2), 0.4, 0.6, 0.8], id: \.self) { Text("\(Format.number(Double($0), digits: 1)) mm").tag($0) }
            }
            Picker("Material", selection: $material) {
                Text("Stainless steel").tag(NozzleMaterial.stainlessSteel)
                Text("Hardened steel").tag(NozzleMaterial.hardenedSteel)
            }
            Button("Tell the printer") { confirm = true }
                .disabled(busy || !changed || model.commandStates["nozzle.set"] == .sending)
            CommandStatus(key: "nozzle.set", idle: busy ? "Can't change this while a print is loaded." : nil)
        } header: {
            Text("Nozzle")
        } footer: {
            Text("Set this after you swap the nozzle. Hardened steel is for abrasive filaments like carbon fiber and glow-in-the-dark.")
        }
        .onAppear(perform: syncFromPrinter)
        .onChange(of: status?.nozzleDiameter) { _, _ in syncFromPrinter() }
        .confirmationDialog("Tell the printer a \(Format.number(Double(diameter), digits: 1)) mm \(materialName(material)) nozzle is fitted?",
                            isPresented: $confirm, titleVisibility: .visible) {
            Button("Set \(Format.number(Double(diameter), digits: 1)) mm nozzle") {
                model.perform("Nozzle setting", key: "nozzle.set") { try await $0.setNozzle(diameter: diameter, material: material) }
            }
        } message: {
            Text("Only do this if that's the nozzle on the printer. Files sliced for another size won't print right, and the printer may refuse them.")
        }
    }

    private var fittedText: String {
        guard let d = reportedDiameter else { return "Not reported" }
        let m = reportedMaterial.map(materialName) ?? "unknown material"
        return "\(Format.number(Double(d), digits: 1)) mm, \(m)"
    }

    private func materialName(_ m: NozzleMaterial) -> String {
        m == .hardenedSteel ? "hardened steel" : "stainless steel"
    }

    private func syncFromPrinter() {
        if let d = reportedDiameter { diameter = [Float(0.2), 0.4, 0.6, 0.8].min { abs($0 - d) < abs($1 - d) } ?? 0.4 }
        if let m = reportedMaterial { material = m }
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
            Toggle(isOn: $bed) {
                explained("Bed leveling", "Probes the plate at many points so the first layer is the same thickness everywhere. Run it after moving the printer or changing the plate.")
            }
            Toggle(isOn: $vibration) {
                explained("Vibration compensation", "Shakes each axis to measure its resonance, so fast moves don't leave ripples on walls. Run it after moving the printer to a new surface.")
            }
            Toggle(isOn: $motor) {
                explained("Motor noise cancellation", "Tunes the motor drivers to run more quietly. Only needed once, or if the printer gets louder.")
            }
            Button("Calibrate") { confirm = true }
                .disabled(busy || !(bed || vibration || motor))
            CommandStatus(key: "calibrate", idle: busy ? "Off while a print is loaded." : nil)
        } header: {
            Text("Calibration")
        } footer: {
            Text("Roughly \(minutes) minutes. Clear the plate first; the printer moves on its own.")
        }
        .confirmationDialog("Start calibration?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Calibrate") {
                model.perform("Calibration", key: "calibrate") {
                    try await $0.calibrate(bedLeveling: bed, vibration: vibration, motorNoise: motor)
                }
            }
        } message: {
            Text("The printer homes and moves on its own. Keep hands out of it.")
        }
    }

    private var minutes: Int { (bed ? 6 : 0) + (vibration ? 5 : 0) + (motor ? 4 : 0) }

    private func explained(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            Text(detail).font(.footnote).foregroundStyle(.secondary)
        }
    }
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
