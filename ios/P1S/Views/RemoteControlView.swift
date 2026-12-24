import SwiftUI

/// Driving the toolhead and bed by hand: a jog pad you can hold, steps from
/// 0.1 to 50 mm, go-to points, and the arrow keys on a keyboard.
///
/// The P1S doesn't report where the toolhead is. The position shown here is
/// the app's own count, known only after a Go to move, and labelled as an
/// estimate. Every move keeps the printer's soft limits on, so it stops at
/// the edge of travel whatever the count says.
struct RemoteControlView: View {
    @Environment(PrinterModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var step = Float(SettingsRegistry.string(SettingKey.jogStep)) ?? 10
    @State private var confirmHome = false
    @FocusState private var focused: Bool

    private var busy: Bool { model.status?.jobActive ?? false }
    private var canMove: Bool { model.isConnected && !busy && model.homed }
    private let travel = printerTravel()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    statusLine
                    HStack(alignment: .top, spacing: 40) {
                        XYPad(step: step, enabled: canMove, jog: jog)
                        ZRocker(step: step, enabled: canMove, jog: jog)
                    }
                    .frame(maxWidth: .infinity)
                    stepPicker
                    goTo
                    CommandStatus(key: "move")
                }
                .padding(24)
                .frame(maxWidth: 760)
                .frame(maxWidth: .infinity)
            }
            .screenBackground()
            .navigationTitle("Jog pad")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        if SettingsRegistry.bool(SettingKey.confirmHome) { confirmHome = true } else { home() }
                    } label: {
                        // Words as well as the icon: a house alone read as
                        // "home screen", not "home the axes".
                        Label("Home axes", systemImage: "house").labelStyle(.titleAndIcon)
                    }
                    .disabled(busy || !model.isConnected || model.commandStates["home"] == .sending)
                }
            }
            .confirmationDialog("Home all axes?", isPresented: $confirmHome, titleVisibility: .visible) {
                Button("Home") { home() }
            } message: {
                Text("The toolhead goes to the back corner and the bed rises to touch the nozzle. Clear anything off the plate first.")
            }
            .focusable()
            .focused($focused)
            .focusEffectDisabled()
            .onAppear { focused = true }
            .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow, .pageUp, .pageDown]) { press in
                guard SettingsRegistry.bool(SettingKey.keyboardJog), canMove else { return .ignored }
                switch press.key {
                case .upArrow: jog(0, step, 0)
                case .downArrow: jog(0, -step, 0)
                case .leftArrow: jog(-step, 0, 0)
                case .rightArrow: jog(step, 0, 0)
                case .pageUp: jog(0, 0, -min(step, 10))
                case .pageDown: jog(0, 0, min(step, 10))
                default: return .ignored
                }
                return .handled
            }
        }
    }

    // MARK: Parts

    @ViewBuilder private var statusLine: some View {
        VStack(spacing: 6) {
            if !model.isConnected {
                Label("Not connected to the printer.", systemImage: "wifi.slash").foregroundStyle(.secondary)
            } else if busy {
                Label("Moves are off while a print is loaded.", systemImage: "lock").foregroundStyle(.secondary)
            } else if !model.homed {
                Label("Home first, so the printer knows where the toolhead is.", systemImage: "house")
                    .foregroundStyle(.statusOrange)
            }
            // With nothing known, one plain line instead of three dashes
            // that read as minus signs.
            if model.toolhead == .unknown {
                Text("Position unknown").font(.title3).foregroundStyle(.secondary)
            } else {
                HStack(spacing: 18) {
                    coordinate("X", model.toolhead.x)
                    coordinate("Y", model.toolhead.y)
                    coordinate("Z", model.toolhead.z)
                }
                .font(.title3.monospacedDigit())
            }
            Text(model.toolhead == .unknown
                 ? (model.homed && !busy
                    ? "Use a Go to button and it's counted from there."
                    : "It's known once the printer is homed.")
                 : "Estimated from your moves. The printer doesn't report its position.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private func coordinate(_ axis: String, _ v: Double?) -> some View {
        HStack(spacing: 4) {
            Text(axis).foregroundStyle(.secondary)
            Text(v.map { Format.number($0, digits: 1) } ?? "–")
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(axis) \(v.map { "\(Format.number($0, digits: 1)) millimeters" } ?? "unknown")")
    }

    private var stepPicker: some View {
        VStack(spacing: 6) {
            Picker("Step", selection: $step) {
                Text("0.1 mm").tag(Float(0.1))
                Text("1 mm").tag(Float(1))
                Text("10 mm").tag(Float(10))
                Text("50 mm").tag(Float(50))
            }
            .pickerStyle(.segmented)
                    .controlSize(.large)
            .frame(maxWidth: 360)
            Text(speedLine).font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var speedLine: String {
        let xy = Format.number(SettingsRegistry.double(SettingKey.jogSpeedXY), digits: 0)
        let z = Format.number(SettingsRegistry.double(SettingKey.jogSpeedZ), digits: 0)
        let hold = SettingsRegistry.bool(SettingKey.holdToRepeat) ? " Hold a button to keep moving." : ""
        return "Toolhead \(xy) mm/s, bed \(z) mm/s, set in Settings › Controls. Z moves 10 mm at most per tap.\(hold)"
    }

    private var goTo: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Go to").font(.headline)
            let w = Double(travel.xMax), d = Double(travel.yMax)
            let margin = 20.0
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 10)], spacing: 10) {
                goButton("Center", x: w / 2, y: d / 2)
                goButton("Front left", x: margin, y: margin)
                goButton("Front right", x: w - margin, y: margin)
                goButton("Back left", x: margin, y: d - margin)
                goButton("Back right", x: w - margin, y: d - margin)
                Button {
                    // Bed down for cleaning or a nozzle swap: toolhead to the
                    // front middle, bed lowered to 150 mm.
                    moveTo(x: w / 2, y: margin, z: 150, label: "Park for maintenance")
                } label: {
                    Label("Park", systemImage: "parkingsign").frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.bordered)
                .help("Toolhead to the front, bed down to 150 mm, for cleaning or a nozzle swap")
            }
            .disabled(!canMove || model.commandStates["move"] == .sending)
            Text("Go to moves keep the bed where it is, except Park, which lowers it to 150 mm.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func goButton(_ title: String, x: Double, y: Double) -> some View {
        Button { moveTo(x: x, y: y, z: nil, label: "Go to \(title.lowercased())") } label: {
            Text(title).frame(maxWidth: .infinity, minHeight: 36)
        }
        .buttonStyle(.bordered)
    }

    // MARK: Actions

    private func home() {
        model.perform("Home all axes", key: "home") { try await $0.home() }
    }

    private func jog(_ x: Float, _ y: Float, _ z: Float) {
        guard canMove else { return }
        let zOnly = x == 0 && y == 0
        let mmPerSecond = SettingsRegistry.double(zOnly ? SettingKey.jogSpeedZ : SettingKey.jogSpeedXY)
        let feed = UInt32(max(60, min(12_000, mmPerSecond * 60)))
        let size = Format.number(Double(abs(x + y + z)), digits: 1)
        model.perform("Move \(size) mm", key: "move",
                      then: { model.noteMove(relative: (Double(x), Double(y), Double(z))) }) {
            try await $0.jogAt(x: x, y: y, z: z, feedMmMin: feed)
        }
    }

    private func moveTo(x: Double, y: Double, z: Double?, label: String) {
        let feed = UInt32(max(60, min(12_000, SettingsRegistry.double(SettingKey.jogSpeedXY) * 60)))
        model.perform(label, key: "move", then: { model.noteMove(to: (x, y, z)) }) {
            try await $0.moveTo(x: Float(x), y: Float(y), z: z.map(Float.init), feedMmMin: feed)
        }
    }
}

/// The XY cross. Each button repeats while held, if that's on in Settings.
private struct XYPad: View {
    let step: Float
    let enabled: Bool
    let jog: (Float, Float, Float) -> Void

    var body: some View {
        Grid(horizontalSpacing: 10, verticalSpacing: 10) {
            GridRow {
                Color.clear.frame(width: 76, height: 76)
                JogButton(symbol: "chevron.up", label: "Back, Y plus", enabled: enabled) { jog(0, step, 0) }
                Color.clear.frame(width: 76, height: 76)
            }
            GridRow {
                JogButton(symbol: "chevron.left", label: "Left, X minus", enabled: enabled) { jog(-step, 0, 0) }
                Text("XY").font(.headline).foregroundStyle(.secondary).frame(width: 76, height: 76)
                JogButton(symbol: "chevron.right", label: "Right, X plus", enabled: enabled) { jog(step, 0, 0) }
            }
            GridRow {
                Color.clear.frame(width: 76, height: 76)
                JogButton(symbol: "chevron.down", label: "Front, Y minus", enabled: enabled) { jog(0, -step, 0) }
                Color.clear.frame(width: 76, height: 76)
            }
        }
    }
}

private struct ZRocker: View {
    let step: Float
    let enabled: Bool
    let jog: (Float, Float, Float) -> Void

    var body: some View {
        VStack(spacing: 6) {
            // Says which way the bed goes: on a P1S the bed moves, not the
            // nozzle, so "up" brings it closer to the nozzle.
            JogButton(symbol: "arrow.up", label: "Bed up, Z minus", enabled: enabled) { jog(0, 0, -min(step, 10)) }
            Text("Bed up").font(.caption).foregroundStyle(.secondary)
            Text("Z").font(.headline).foregroundStyle(.secondary).frame(height: 40)
            Text("Bed down").font(.caption).foregroundStyle(.secondary)
            JogButton(symbol: "arrow.down", label: "Bed down, Z plus", enabled: enabled) { jog(0, 0, min(step, 10)) }
        }
    }
}

/// A big jog button: one move per tap, and with Hold to keep moving on, a
/// move at the set interval while it's held.
private struct JogButton: View {
    let symbol: String
    let label: String
    let enabled: Bool
    let action: () -> Void
    @State private var holding: Task<Void, Never>?

    var body: some View {
        Image(systemName: symbol)
            .font(.title.weight(.semibold))
            .frame(width: 76, height: 76)
            .background(Color.primary.opacity(holding == nil ? 0.08 : 0.18), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .foregroundStyle(enabled ? Color.primary : Color.secondary.opacity(0.5))
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in start() }
                    .onEnded { _ in stop() }
            )
            .onDisappear { stop() }
            .accessibilityElement()
            .accessibilityLabel(label)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { if enabled { action() } }
            .allowsHitTesting(enabled)
    }

    private func start() {
        guard enabled, holding == nil else { return }
        action()
        guard SettingsRegistry.bool(SettingKey.holdToRepeat) else {
            holding = Task {}
            return
        }
        let interval = SettingsRegistry.double(SettingKey.repeatInterval)
        holding = Task { @MainActor in
            // A short pause first, so a tap stays one move.
            try? await Task.sleep(for: .milliseconds(450))
            while !Task.isCancelled {
                action()
                try? await Task.sleep(for: .milliseconds(Int(interval)))
            }
        }
    }

    private func stop() {
        holding?.cancel()
        holding = nil
    }
}
