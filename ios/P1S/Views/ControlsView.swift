import SwiftUI

/// The machine controls: heaters, motion, extruder, fans, speed and light,
/// laid out side by side on an iPad like a machine's control panel rather
/// than a settings list.
///
/// Every command shows where it stands next to its control: sending, the
/// printer confirmed it, sent but not confirmed, or refused with the reason.
/// A confirmed command is not shown as a reached state: a heater shows its
/// reading from the printer next to the target, and the target only counts
/// once the printer reports it.
struct ControlsView: View {
    @Environment(PrinterModel.self) private var model
    @Environment(Router.self) private var router

    @State private var width: CGFloat = 1000

    var body: some View {
        let s = model.status
        let busy = s?.jobActive ?? false
        ScrollView {
            if !model.isConnected {
                Label("Not connected to the printer. Controls show again once it reports.", systemImage: "wifi.slash")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20).padding(.top, 12)
            }
            // Two columns that stack on their own, so a tall panel in one
            // doesn't leave a gap in the other; one column when narrow.
            Group {
                if width >= 800 {
                    HStack(alignment: .top, spacing: 20) {
                        VStack(spacing: 20) {
                            HeatersPanel(status: s, busy: busy)
                            ExtruderPanel(status: s, busy: busy)
                            SpeedLightPanel(status: s)
                        }
                        VStack(spacing: 20) {
                            MotionPanel(busy: busy)
                            FansPanel(status: s)
                            GcodePanel(busy: busy)
                        }
                    }
                } else {
                    VStack(spacing: 20) {
                        HeatersPanel(status: s, busy: busy)
                        MotionPanel(busy: busy)
                        ExtruderPanel(status: s, busy: busy)
                        FansPanel(status: s)
                        SpeedLightPanel(status: s)
                        GcodePanel(busy: busy)
                    }
                }
            }
            .padding(20)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .disabled(!model.isConnected)
        }
        .screenBackground()
        .navigationTitle("Controls")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button("Playground…", systemImage: "paintbrush.pointed") { router.showPlayground = true }
                        .accessibilityIdentifier("controls.playground")
                } label: {
                    Label("More", systemImage: "ellipsis.circle")
                }
            }
        }
    }
}

// MARK: - Status line

/// Where a control's last command stands, in a few words under it.
struct CommandStatus: View {
    @Environment(PrinterModel.self) private var model
    let key: String
    /// Shown when no command has been sent from here.
    var idle: String?

    var body: some View {
        Group {
            switch model.commandStates[key] {
            case .sending?:
                HStack(spacing: 6) { ProgressView().controlSize(.mini); Text("Sending…") }
                    .foregroundStyle(.secondary)
            case .confirmed(let date)?:
                Label("Printer confirmed at \(date.formatted(date: .omitted, time: .standard))", systemImage: "checkmark.circle")
                    .foregroundStyle(.secondary)
            case .unverified?:
                Label("Sent, not confirmed by the printer yet", systemImage: "questionmark.circle")
                    .foregroundStyle(.statusOrange)
            case .refused(let reason)?:
                Label("Refused: \(reason)", systemImage: "xmark.octagon")
                    .foregroundStyle(.statusRed)
            case nil:
                if let idle { Text(idle).foregroundStyle(.secondary) }
            }
        }
        .font(.footnote)
        .labelStyle(.titleAndIcon)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Heaters

/// A starting point for each material on the textured PEI plate. Bambu's own
/// profiles land within a few degrees of these.
struct PreheatPreset: Identifiable, Equatable {
    let name: String
    let nozzle: UInt16
    let bed: UInt16
    var id: String { name }

    static let all: [PreheatPreset] = [
        .init(name: "PLA", nozzle: 220, bed: 55),
        .init(name: "PETG", nozzle: 250, bed: 70),
        .init(name: "ABS", nozzle: 260, bed: 90),
        .init(name: "ASA", nozzle: 260, bed: 95),
        .init(name: "TPU", nozzle: 230, bed: 35),
    ]

    /// The loaded filament's own range from the printer when it reports
    /// one (the middle of it), else the preset for its material.
    static func forLoaded(_ tray: Tray?) -> PreheatPreset? {
        guard let tray, tray.loaded, let material = tray.material?.uppercased() else { return nil }
        let base = all.first { material.hasPrefix($0.name) }
        if let lo = tray.nozzleTempMin, let hi = tray.nozzleTempMax, hi >= lo, lo > 0 {
            let mid = UInt16(clamping: min((Int(lo) + Int(hi)) / 2, 300))
            return .init(name: "Loaded \(tray.material ?? material)", nozzle: mid, bed: base?.bed ?? 55)
        }
        return base.map { .init(name: "Loaded \($0.name)", nozzle: $0.nozzle, bed: $0.bed) }
    }
}

private struct HeatersPanel: View {
    @Environment(PrinterModel.self) private var model
    let status: StatusSnapshot?
    let busy: Bool

    private var loadedTray: Tray? {
        guard let s = status, let i = s.activeTray else { return nil }
        if i == 254 { return s.externalSpool }
        return s.ams.flatMap(\.trays).first { $0.index == i }
    }

    var body: some View {
        Panel("Heaters") {
            HeaterRow(key: "nozzle", title: "Nozzle", current: status?.nozzleTemp, target: status?.nozzleTarget, limit: 300,
                      warnAbove: Int(SettingsRegistry.double(SettingKey.nozzleWarnAbove))) { v in
                model.perform("Nozzle temperature", key: "nozzle") { try await $0.setNozzleTemp(celsius: v) }
            }
            RowDivider()
            HeaterRow(key: "bed", title: "Bed", current: status?.bedTemp, target: status?.bedTarget, limit: 100,
                      warnAbove: Int(SettingsRegistry.double(SettingKey.bedWarnAbove))) { v in
                model.perform("Bed temperature", key: "bed") { try await $0.setBedTemp(celsius: v) }
            }
            if let chamber = status?.chamberTemp {
                RowDivider()
                LabeledContent("Chamber", value: Format.temp(chamber))
                    .monospacedDigit()
                    .panelRow()
            }
            RowDivider()
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Preheat both").font(.subheadline.weight(.semibold))
                    Spacer()
                    Button { preheat(.init(name: "Off", nozzle: 0, bed: 0)) } label: {
                        Label("Turn both off", systemImage: "snowflake").font(.subheadline)
                    }
                    .buttonStyle(.borderless)
                    // Nothing to turn off when neither heater has a target.
                    .disabled((status?.nozzleTarget ?? 0) <= 0 && (status?.bedTarget ?? 0) <= 0)
                }
                // One row of equal chips when they fit, otherwise a grid of
                // three equal columns: every chip whole and the same width.
                let presets = ([PreheatPreset.forLoaded(loadedTray)].compactMap { $0 }) + PreheatPreset.all
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { ForEach(presets) { chip($0) } }
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                        ForEach(presets) { chip($0) }
                    }
                }
                Text(busy ? "The print sets its own temperatures while it runs." : "Each preset shows nozzle / bed. The bed heats first, since it takes longest.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .panelRow()
            .disabled(busy)
        }
    }

    private func chip(_ preset: PreheatPreset) -> some View {
        Button { preheat(preset) } label: {
            VStack(spacing: 1) {
                Text(preset.name).font(.subheadline.weight(.medium)).oneLineOrWrap(shrinkingTo: 0.75)
                Text("\(Format.temp(Float(preset.nozzle))) / \(Format.temp(Float(preset.bed)))")
                    .font(.caption.monospacedDigit()).foregroundStyle(Color.primary.opacity(0.62))
                    .lineLimit(1)
            }
            .frame(minWidth: 96, maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.bordered)
        .accessibilityLabel("Preheat for \(preset.name): nozzle \(Format.temp(Float(preset.nozzle))), bed \(Format.temp(Float(preset.bed)))")
    }

    private func preheat(_ p: PreheatPreset) {
        model.perform(p.nozzle == 0 ? "Heaters off" : "Preheat for \(p.name)", key: "bed") {
            _ = try await $0.setBedTemp(celsius: p.bed)
            return try await $0.setNozzleTemp(celsius: p.nozzle)
        }
    }
}

/// One heater: the printer's reading, its reported target, a setpoint to
/// send, and where the last change stands.
private struct HeaterRow: View {
    @Environment(PrinterModel.self) private var model
    let key: String
    let title: String
    let current: Float?
    let target: Float?
    let limit: Int
    /// Above this the Set button asks first (Settings › Controls).
    let warnAbove: Int
    let send: (UInt16) -> Void

    @State private var setpoint = 0
    @State private var requested: Int?
    @State private var confirmHot = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.headline)
                Spacer()
                // The target, then the reading at the trailing edge, as on
                // the Dashboard: the two readings line up whatever the
                // targets say.
                Text(targetText).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                Text(Format.temp(current))
                    .font(.title2.weight(.semibold).monospacedDigit())
                    .contentTransition(.numericText(value: Double(current ?? 0)))
            }
            HStack(spacing: 10) {
                Button { setpoint = max(0, setpoint - 5) } label: { Image(systemName: "minus").frame(width: 32, height: 28) }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Lower \(title) setpoint")
                Text(setpoint == 0 ? "Off" : Format.temp(Float(setpoint)))
                    .font(.body.monospacedDigit())
                    .frame(minWidth: 56)
                Button { setpoint = min(limit, setpoint + 5) } label: { Image(systemName: "plus").frame(width: 32, height: 28) }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Raise \(title) setpoint")
                Spacer()
                // Nothing to send when the heater is already off and the
                // setpoint says off, so the button goes rather than greys out.
                if !(setpoint == 0 && (reportedTarget ?? 0) == 0) {
                    Button(setpoint == 0 ? "Turn off" : "Set") {
                        if setpoint > warnAbove { confirmHot = true } else { commit() }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.commandStates[key] == .sending || setpoint == reportedTarget)
                    .transition(.opacity)
                }
            }
            CommandStatus(key: key)
            if let requested, model.commandStates[key] != .sending, reportedTarget != requested {
                Text("Waiting for the printer to report the new target of \(requested == 0 ? "off" : Format.temp(Float(requested))).")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .panelRow()
        .onAppear { setpoint = reportedTarget ?? 0 }
        // A preset, the printer's own screen or a print can change the
        // target; follow it unless you're part-way through picking a value.
        .onChange(of: reportedTarget) { old, new in
            if setpoint == (old ?? 0) || requested == new { setpoint = new ?? 0 }
            if requested == new { requested = nil }
        }
        .confirmationDialog("Heat the \(title.lowercased()) to \(Format.temp(Float(setpoint)))?", isPresented: $confirmHot, titleVisibility: .visible) {
            Button("Heat to \(Format.temp(Float(setpoint)))", role: .destructive) { commit() }
        } message: {
            Text("That's above the \(Format.temp(Float(warnAbove))) you set as the warning point. Stay nearby: parts near the \(title.lowercased()) get very hot, and most filaments burn well below this.")
        }
    }

    private func commit() {
        requested = setpoint
        send(UInt16(clamping: setpoint))
    }

    private var reportedTarget: Int? { target.flatMap { $0.isFinite ? Int($0.rounded()) : nil } }

    private var targetText: String {
        guard let t = reportedTarget else { return "" }
        return t == 0 ? "Heater off" : "Target \(Format.temp(Float(t)))"
    }
}

// MARK: - Motion

private struct MotionPanel: View {
    @Environment(PrinterModel.self) private var model
    let busy: Bool
    @State private var step = Float(SettingsRegistry.string(SettingKey.jogStep)) ?? 10
    @State private var confirmHome = false
    @State private var showRemote = false

    private var canMove: Bool { !busy && model.homed }

    private func home() {
        model.perform("Home all axes", key: "home") { try await $0.home() }
    }

    var body: some View {
        Panel("Motion") {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Button {
                        if SettingsRegistry.bool(SettingKey.confirmHome) { confirmHome = true } else { home() }
                    } label: {
                        Label("Home all axes", systemImage: "house")
                    }
                    .confirmationDialog("Home all axes?", isPresented: $confirmHome, titleVisibility: .visible) {
                        Button("Home") { home() }
                    } message: {
                        Text("The toolhead goes to the back corner and the bed rises to touch the nozzle. Clear anything off the plate first.")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(busy || model.commandStates["home"] == .sending)
                    Spacer()
                    Picker("Step", selection: $step) {
                        Text("0.1 mm").tag(Float(0.1))
                        Text("1 mm").tag(Float(1))
                        Text("10 mm").tag(Float(10))
                        Text("50 mm").tag(Float(50))
                    }
                    .pickerStyle(.segmented)
                    .controlSize(.large)
                    .frame(maxWidth: 290)
                }
                CommandStatus(key: "home", idle: busy ? "Moves are off while a print is loaded." : (model.homed ? nil : "Home first, so the printer knows where the toolhead is."))
                HStack(alignment: .center, spacing: 28) {
                    Grid(horizontalSpacing: 6, verticalSpacing: 6) {
                        GridRow { Color.clear.frame(width: 52, height: 44); jog("Y+", "Back", (0, step, 0)); Color.clear.frame(width: 52, height: 44) }
                        GridRow { jog("X−", "Left", (-step, 0, 0)); Text("XY").font(.caption.weight(.semibold)).foregroundStyle(.secondary); jog("X+", "Right", (step, 0, 0)) }
                        GridRow { Color.clear.frame(width: 52, height: 44); jog("Y−", "Front", (0, -step, 0)); Color.clear.frame(width: 52, height: 44) }
                    }
                    VStack(spacing: 6) {
                        jog("Z−", "Bed up", (0, 0, -min(step, 10)))
                        Text("Z").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        jog("Z+", "Bed down", (0, 0, min(step, 10)))
                    }
                }
                .frame(maxWidth: .infinity)
                .disabled(!canMove)
                CommandStatus(key: "move")
                HStack {
                    Text(step > 10
                         ? "Z still moves 10 mm per tap at this step, so the bed can't hit the nozzle hard. Z+ lowers the bed."
                         : "Y+ moves the toolhead to the back. Z+ lowers the bed.")
                        .font(.footnote).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    // Opens a tool, so it looks like the other tool buttons
                    // here rather than a text link.
                    Button("Jog pad", systemImage: "dpad") { showRemote = true }
                        .buttonStyle(.bordered)
                        .help("Bigger jog pad you can hold, go-to points and arrow keys")
                }
            }
            .panelRow()
        }
        .fullScreenCover(isPresented: $showRemote) { RemoteControlView().followsAppTheme() }
    }

    private func jog(_ axis: String, _ name: String, _ d: (Float, Float, Float)) -> some View {
        Button {
            let zOnly = d.0 == 0 && d.1 == 0
            let mmPerSecond = SettingsRegistry.double(zOnly ? SettingKey.jogSpeedZ : SettingKey.jogSpeedXY)
            let feed = UInt32(max(60, min(12_000, mmPerSecond * 60)))
            model.perform("Move \(axis) \(Format.number(Double(abs(d.0 + d.1 + d.2)), digits: 1)) mm", key: "move") {
                try await $0.jogAt(x: d.0, y: d.1, z: d.2, feedMmMin: feed)
            }
        } label: {
            Text(axis).font(.body.weight(.semibold).monospaced()).frame(width: 52, height: 44)
        }
        .buttonStyle(.bordered)
        .disabled(model.commandStates["move"] == .sending)
        .accessibilityLabel("\(name), \(axis), \(Format.number(Double(step), digits: 1)) millimeters")
    }
}

// MARK: - Extruder

private struct ExtruderPanel: View {
    @Environment(PrinterModel.self) private var model
    let status: StatusSnapshot?
    let busy: Bool

    /// The printer refuses to push cold filament; so does the app.
    private static let minimum: Float = 170
    private var hotEnough: Bool { (status?.nozzleTemp ?? 0) >= Self.minimum }

    @State private var showHelpers = false

    var body: some View {
        Panel("Extruder") {
            VStack(alignment: .leading, spacing: 10) {
                let length = Float(SettingsRegistry.double(SettingKey.extrudeLength))
                let shown = Format.number(Double(length), digits: 0)
                HStack(spacing: 10) {
                    Button { extrude(-length) } label: { Label("Retract \(shown) mm", systemImage: "arrow.up") }
                    Button { extrude(length) } label: { Label("Feed \(shown) mm", systemImage: "arrow.down") }
                }
                .buttonStyle(.bordered)
                .disabled(busy || !hotEnough || model.commandStates["extrude"] == .sending)
                Button("Purge and cold pull…", systemImage: "wrench.and.screwdriver") { showHelpers = true }
                    .buttonStyle(.bordered)
                    .disabled(busy)
                CommandStatus(key: "extrude", idle: busy
                              ? "Off while a print is loaded."
                              : hotEnough ? nil : "Heat the nozzle to at least \(Format.temp(Self.minimum)) first. It reads \(Format.temp(status?.nozzleTemp)).")
            }
            .panelRow()
        }
        .sheet(isPresented: $showHelpers) { FilamentHelpersView() }
    }

    private func extrude(_ mm: Float) {
        let shown = Format.number(Double(abs(mm)), digits: 0)
        model.perform(mm > 0 ? "Feed \(shown) mm" : "Retract \(shown) mm", key: "extrude") { try await $0.extrude(millimetres: mm) }
    }
}

// MARK: - Fans

private struct FansPanel: View {
    @Environment(PrinterModel.self) private var model
    let status: StatusSnapshot?

    var body: some View {
        Panel("Fans") {
            FanRow(key: "fan.part", title: "Part cooling", value: status?.partFanPercent) { pct in
                model.perform("Part fan", key: "fan.part") { try await $0.setFan(fan: .part, percent: pct) }
            }
            RowDivider()
            FanRow(key: "fan.aux", title: "Auxiliary", value: status?.auxFanPercent) { pct in
                model.perform("Aux fan", key: "fan.aux") { try await $0.setFan(fan: .aux, percent: pct) }
            }
            RowDivider()
            FanRow(key: "fan.chamber", title: "Chamber", value: status?.chamberFanPercent) { pct in
                model.perform("Chamber fan", key: "fan.chamber") { try await $0.setFan(fan: .chamber, percent: pct) }
            }
        }
    }
}

/// A fan: the slider sends when let go; the printer's reported speed is
/// shown beside it, so a sent value never passes for the real one.
private struct FanRow: View {
    let key: String
    let title: String
    let value: UInt8?
    let apply: (UInt8) -> Void
    @State private var slider: Double = 0
    @State private var dragging = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                // Only when the printer's speed differs from the slider, so
                // the same figure doesn't show twice.
                if let value, dragging || Int(value) != Int(slider) {
                    Text("Running at \(value)%").monospacedDigit().foregroundStyle(.secondary)
                        .transition(.opacity)
                } else if value == nil {
                    Text("Not reported").foregroundStyle(.secondary)
                }
            }
            HStack {
                Slider(value: $slider, in: 0...100, step: 10) { editing in
                    dragging = editing
                    if !editing { apply(UInt8(slider)) }
                }
                Text("\(Int(slider))%").monospacedDigit().frame(width: 48, alignment: .trailing)
            }
            CommandStatus(key: key)
        }
        .panelRow()
        .onAppear { slider = Double(value ?? 0) }
        .onChange(of: value) { _, new in if !dragging { slider = Double(new ?? 0) } }
    }
}

// MARK: - Speed and light

private struct SpeedLightPanel: View {
    @Environment(PrinterModel.self) private var model
    let status: StatusSnapshot?

    var body: some View {
        Panel("Speed and light") {
            VStack(alignment: .leading, spacing: 8) {
                Picker("Print speed", selection: Binding(
                    get: { status?.speed ?? .standard },
                    set: { new in model.perform("Print speed", key: "speed") { try await $0.setSpeed(speed: new) } }
                )) {
                    ForEach([PrintSpeed.silent, .standard, .sport, .ludicrous], id: \.self) { Text(Format.speed($0)).tag($0) }
                }
                .pickerStyle(.segmented)
                    .controlSize(.large)
                .disabled(!(status?.jobActive ?? false))
                CommandStatus(key: "speed", idle: (status?.jobActive ?? false) ? nil : "Speed can be changed while printing.")
            }
            .panelRow()
            RowDivider()
            VStack(alignment: .leading, spacing: 4) {
                Toggle("Chamber light", isOn: Binding(
                    get: { status?.chamberLight ?? false },
                    set: { on in model.perform("Light", key: "light") { try await $0.setLight(on: on) } }
                ))
                .disabled(status?.chamberLight == nil)
                Button("Flash the light", systemImage: "lightbulb.max") {
                    model.perform("Flash the light", key: "light") { try await $0.blinkLight() }
                }
                .help("Flashes the chamber light five times, to spot which printer this is")
                CommandStatus(key: "light", idle: status?.chamberLight == nil ? "The printer hasn't reported the light." : nil)
            }
            .panelRow()
        }
    }
}

// MARK: - G-code

private struct GcodePanel: View {
    @Environment(PrinterModel.self) private var model
    let busy: Bool
    @State private var gcode = ""
    @State private var expanded = false
    @State private var macros = MacroStore.load()
    @State private var running: Macro?
    @State private var naming = false
    @State private var newName = ""
    @AppStorage(SettingKey.gcodeConsole) private var consoleOn = true

    var body: some View {
        Panel("G-code and macros") {
            VStack(alignment: .leading, spacing: 10) {
                if macros.isEmpty {
                    Text("Save G-code you use often as a macro and it shows up here as a button.")
                        .font(.footnote).foregroundStyle(.secondary)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 8)], alignment: .leading, spacing: 8) {
                        ForEach(macros) { m in
                            Button { running = m } label: {
                                Text(m.name).lineLimit(1).frame(maxWidth: .infinity, minHeight: 32)
                            }
                            .buttonStyle(.bordered)
                            .contextMenu {
                                Button("Copy to the console", systemImage: "doc.on.doc") {
                                    gcode = m.gcode
                                    expanded = true
                                }
                                Button("Delete", systemImage: "trash", role: .destructive) {
                                    macros.removeAll { $0.id == m.id }
                                    MacroStore.save(macros)
                                }
                            }
                        }
                    }
                    .disabled(model.commandStates["gcode"] == .sending)
                }
                if consoleOn {
                    DisclosureGroup("Send G-code", isExpanded: $expanded) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Goes straight to the printer with no checks. A wrong command can crash the toolhead or overheat parts.")
                                .font(.footnote).foregroundStyle(.statusOrange)
                            TextField("e.g. M500", text: $gcode, axis: .vertical)
                                .font(.body.monospaced())
                                .textInputAutocapitalization(.characters)
                                .autocorrectionDisabled()
                                .lineLimit(1...6)
                                .textFieldStyle(.roundedBorder)
                            HStack {
                                Button("Send") {
                                    let text = gcode
                                    model.perform("G-code", key: "gcode") { try await $0.sendGcode(gcode: text) }
                                    gcode = ""
                                }
                                .buttonStyle(.bordered)
                                .disabled(empty || model.commandStates["gcode"] == .sending)
                                Button("Save as macro…") {
                                    newName = ""
                                    naming = true
                                }
                                .disabled(empty)
                                Spacer()
                            }
                        }
                        .padding(.top, 8)
                    }
                } else {
                    Text("The console is off in Settings › Controls. Macros still work.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                CommandStatus(key: "gcode")
            }
            .panelRow()
        }
        .confirmationDialog("Run \u{201C}\(running?.name ?? "")\u{201D}?", isPresented: Binding(
            get: { running != nil }, set: { if !$0 { running = nil } }), titleVisibility: .visible) {
            Button("Run macro", role: .destructive) {
                if let m = running {
                    model.perform("Macro \(m.name)", key: "gcode") { try await $0.sendGcode(gcode: m.gcode) }
                }
                running = nil
            }
        } message: {
            Text((busy ? "A print is running, and this will run in the middle of it.\n\n" : "")
                 + "Sends this to the printer as it is:\n" + (running?.gcode ?? ""))
        }
        .alert("Name this macro", isPresented: $naming) {
            TextField("Name", text: $newName)
            Button("Save") {
                let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { return }
                macros.append(Macro(name: name, gcode: gcode))
                MacroStore.save(macros)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("It shows up as a button above the console.")
        }
    }

    private var empty: Bool { gcode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

/// A named piece of G-code.
struct Macro: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var gcode: String
}

enum MacroStore {
    private static let key = "macros.v1"

    static func load() -> [Macro] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let list = try? JSONDecoder().decode([Macro].self, from: data) else { return [] }
        return list
    }

    static func save(_ list: [Macro]) {
        if let data = try? JSONEncoder().encode(list) { UserDefaults.standard.set(data, forKey: key) }
    }
}
