import SwiftUI

/// Temperatures, fans, speed, light, axis moves and raw G-code.
struct ControlsView: View {
    @Environment(PrinterModel.self) private var model

    var body: some View {
        let s = model.status
        Form {
            Section {
                PreheatRow(nozzleTarget: s?.nozzleTarget, bedTarget: s?.bedTarget) { preset in
                    model.perform(preset.nozzle == 0 ? "Cooling down" : "Preheating for \(preset.name)",
                                  success: preset.nozzle == 0 ? "Heaters off" : "Heating for \(preset.name)") {
                        // Bed first: it takes minutes, the nozzle seconds.
                        _ = try await $0.setBedTemp(celsius: preset.bed)
                        return try await $0.setNozzleTemp(celsius: preset.nozzle)
                    }
                }
                .disabled(s?.jobActive ?? false)
            } header: {
                Text("Preheat")
            } footer: {
                Text((s?.jobActive ?? false)
                     ? "Preheat is off while a print is running; the print controls its own temperatures."
                     : "Sets the nozzle and bed together. Bed first, since it takes longest to heat.")
            }

            Section("Temperature") {
                TemperatureRow(title: "Nozzle", current: s?.nozzleTemp, target: s?.nozzleTarget, range: 0...300,
                               presets: [("Off", 0), ("PLA", 220), ("PETG", 250), ("ABS", 260)]) { value in
                    model.perform("Nozzle temperature") { try await $0.setNozzleTemp(celsius: value) }
                }
                TemperatureRow(title: "Bed", current: s?.bedTemp, target: s?.bedTarget, range: 0...100,
                               presets: [("Off", 0), ("PLA", 55), ("PETG", 70), ("ABS", 90)]) { value in
                    model.perform("Bed temperature") { try await $0.setBedTemp(celsius: value) }
                }
            }

            Section("Fans") {
                FanRow(title: "Part cooling", value: s?.partFanPercent) { pct in
                    model.perform("Part fan") { try await $0.setFan(fan: .part, percent: pct) }
                }
                FanRow(title: "Auxiliary", value: s?.auxFanPercent) { pct in
                    model.perform("Aux fan") { try await $0.setFan(fan: .aux, percent: pct) }
                }
                FanRow(title: "Chamber", value: s?.chamberFanPercent) { pct in
                    model.perform("Chamber fan") { try await $0.setFan(fan: .chamber, percent: pct) }
                }
            }

            Section("Print speed") {
                Picker("Speed", selection: Binding(
                    get: { s?.speed ?? .standard },
                    set: { new in model.perform("Speed") { try await $0.setSpeed(speed: new) } }
                )) {
                    ForEach([PrintSpeed.silent, .standard, .sport, .ludicrous], id: \.self) { speed in
                        Text(Format.speed(speed)).tag(speed)
                    }
                }
                .pickerStyle(.segmented)
                .disabled(!(s?.jobActive ?? false))
                if !(s?.jobActive ?? false) {
                    Text("Speed can be changed while printing.").font(.footnote).foregroundStyle(.secondary)
                }
            }

            Section {
                Toggle("Chamber light", isOn: Binding(
                    get: { s?.chamberLight ?? false },
                    set: { on in model.perform("Light") { try await $0.setLight(on: on) } }
                ))
            }

            Section {
                JogPad(disabled: s?.jobActive ?? true)
            } header: {
                Text("Move axes")
            } footer: {
                Text("Home all axes before moving. Moves are disabled while a job is loaded.")
            }

            GcodeConsole()
        }
        .disabled(!model.isConnected)
        .screenBackground()
        .navigationTitle("Controls")
        .overlay(alignment: .bottom) {
            if let pending = model.pending {
                Label("\(pending)…", systemImage: "arrow.triangle.2.circlepath")
                    .font(.subheadline.weight(.medium))
                    .spinningSymbol(true)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .glassSurface(in: Capsule())
                    .padding()
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.dsPop, value: model.pending)
    }
}

/// One tap to heat for a material, or to turn both heaters off.
struct PreheatPreset: Identifiable, Equatable {
    let name: String
    let nozzle: UInt16
    let bed: UInt16
    var id: String { name }

    /// Common starting points for the textured PEI plate. Bambu's own
    /// profiles land within a few degrees of these.
    static let all: [PreheatPreset] = [
        .init(name: "PLA", nozzle: 220, bed: 55),
        .init(name: "PETG", nozzle: 250, bed: 70),
        .init(name: "ABS", nozzle: 260, bed: 90),
        .init(name: "ASA", nozzle: 260, bed: 95),
        .init(name: "TPU", nozzle: 230, bed: 35),
    ]
    static let coolDown = PreheatPreset(name: "Cool down", nozzle: 0, bed: 0)
}

private struct PreheatRow: View {
    let nozzleTarget: Float?
    let bedTarget: Float?
    let apply: (PreheatPreset) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(PreheatPreset.all) { preset in
                    Button { apply(preset) } label: {
                        VStack(spacing: 2) {
                            Text(preset.name).font(.subheadline.weight(.semibold))
                            Text("\(Format.temp(Float(preset.nozzle))) · \(Format.temp(Float(preset.bed)))")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .frame(minWidth: 88, minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                    .tint(isActive(preset) ? .accentColor : nil)
                    .accessibilityLabel("Preheat for \(preset.name)")
                    .accessibilityValue(isActive(preset) ? "Active" : "")
                }
                Button { apply(.coolDown) } label: {
                    Label("Cool down", systemImage: "snowflake").frame(minHeight: 44)
                }
                .buttonStyle(.bordered)
            }
            .padding(.vertical, 2)
        }
    }

    /// The printer's targets match this preset (within a degree).
    private func isActive(_ p: PreheatPreset) -> Bool {
        guard let n = nozzleTarget, let b = bedTarget, n > 0 else { return false }
        return abs(n - Float(p.nozzle)) < 1 && abs(b - Float(p.bed)) < 1
    }
}

private struct TemperatureRow: View {
    let title: String
    let current: Float?
    let target: Float?
    let range: ClosedRange<Int>
    let presets: [(String, UInt16)]
    let apply: (UInt16) -> Void

    @State private var value: Int = 0
    /// The value last sent or read. Set is enabled when the stepper differs:
    /// a flag set in onChange also fired for the value that onAppear and the
    /// preset buttons put in, so Set looked enabled with nothing changed.
    @State private var applied: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                Text(Format.tempWithTarget(current, target)).font(.body.monospacedDigit()).foregroundStyle(.secondary)
                    .contentTransition(.numericText(value: Double(current ?? 0)))
                    .animation(.dsSpring, value: current)
            }
            HStack {
                Stepper(value: $value, in: range, step: 5) {
                    // Setpoints go to the printer in Celsius; shown in the chosen unit.
                    Text(Format.temp(Float(value))).font(.title3.weight(.semibold).monospacedDigit())
                        .contentTransition(.numericText(value: Double(value)))
                        .animation(.dsPop, value: value)
                }
                .dsHaptic(.selection, trigger: value)
                Button("Set") {
                    apply(UInt16(clamping: value))
                    applied = value
                }
                .primaryActionStyle()
                .disabled(value == applied)
            }
            HStack {
                ForEach(presets.indices, id: \.self) { i in
                    let preset = presets[i]
                    Button(preset.0) {
                        value = Int(preset.1)
                        applied = value
                        apply(preset.1)
                    }
                    .secondaryActionStyle()
                    .controlSize(.small)
                }
            }
        }
        .padding(.vertical, 4)
        .onAppear {
            let t = target.flatMap { $0.isFinite ? Int($0.rounded()) : nil } ?? 0
            value = min(range.upperBound, max(range.lowerBound, t))
            applied = value
        }
    }
}

private struct FanRow: View {
    let title: String
    let value: UInt8?
    let apply: (UInt8) -> Void
    @State private var slider: Double = 0
    @State private var dragging = false

    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                Text(title)
                Spacer()
                Image(systemName: "fan").foregroundStyle(.secondary).spinningSymbol((value ?? 0) > 0)
                Text("\(Int(slider))%").monospacedDigit().foregroundStyle(.secondary)
                    .contentTransition(.numericText(value: slider))
                    .animation(.dsPop, value: slider)
            }
            Slider(value: $slider, in: 0...100, step: 10) { editing in
                dragging = editing
                if !editing { apply(UInt8(slider)) }
            }
        }
        .onAppear { slider = Double(value ?? 0) }
        .onChange(of: value) { _, new in
            if !dragging { slider = Double(new ?? 0) }
        }
    }
}

private struct JogPad: View {
    @Environment(PrinterModel.self) private var model
    let disabled: Bool
    @State private var step: Float = 10

    var body: some View {
        VStack(spacing: 12) {
            Picker("Step", selection: $step) {
                Text("1 mm").tag(Float(1))
                Text("10 mm").tag(Float(10))
                Text("50 mm").tag(Float(50))
            }
            .pickerStyle(.segmented)

            HStack(alignment: .center, spacing: 32) {
                Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                    GridRow {
                        Color.clear.frame(width: 56, height: 56)
                        jog("arrow.up", "Y+") { (0, step, 0) }
                        Color.clear.frame(width: 56, height: 56)
                    }
                    GridRow {
                        jog("arrow.left", "X−") { (-step, 0, 0) }
                        Button {
                            model.perform("Home", success: "Homing") { try await $0.home() }
                        } label: {
                            Image(systemName: "house.fill").frame(width: 56, height: 56)
                        }
                        .primaryActionStyle()
                        .buttonBorderShape(.circle)
                        .accessibilityLabel("Home all axes")
                        jog("arrow.right", "X+") { (step, 0, 0) }
                    }
                    GridRow {
                        Color.clear.frame(width: 56, height: 56)
                        jog("arrow.down", "Y−") { (0, -step, 0) }
                        Color.clear.frame(width: 56, height: 56)
                    }
                }
                VStack(spacing: 8) {
                    jog("arrow.up.to.line", "Bed up (Z−)") { (0, 0, -min(step, 10)) }
                    Text("Z").font(.caption.bold()).foregroundStyle(.secondary)
                    jog("arrow.down.to.line", "Bed down (Z+)") { (0, 0, min(step, 10)) }
                }
            }
            .frame(maxWidth: .infinity)
        }
        .disabled(disabled)
        .padding(.vertical, 6)
        // One light tap each time a move or home starts.
        .dsHaptic(.impact(weight: .light), trigger: model.pending) { _, new in new != nil }
    }

    private func jog(_ icon: String, _ label: String, _ delta: @escaping () -> (Float, Float, Float)) -> some View {
        Button {
            let (x, y, z) = delta()
            model.perform("Move") { try await $0.jog(x: x, y: y, z: z) }
        } label: {
            Image(systemName: icon).font(.title3).frame(width: 56, height: 56)
        }
        .secondaryActionStyle()
        .buttonBorderShape(.circle)
        .accessibilityLabel(label)
    }
}

private struct GcodeConsole: View {
    @Environment(PrinterModel.self) private var model
    @State private var gcode = ""
    @State private var expanded = false

    var body: some View {
        Section {
            DisclosureGroup("G-code console", isExpanded: $expanded) {
                Text("Sends commands straight to the printer. A wrong command can crash the toolhead or overheat parts.")
                    .font(.footnote)
                    .foregroundStyle(.orange)
                TextField("e.g. M500", text: $gcode, axis: .vertical)
                    .font(.body.monospaced())
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .lineLimit(1...6)
                Button("Send") {
                    let text = gcode
                    model.perform("G-code", success: "Sent") { try await $0.sendGcode(gcode: text) }
                    gcode = ""
                }
                .disabled(gcode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }
}
