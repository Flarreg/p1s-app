import SwiftUI

struct DashboardView: View {
    @Environment(PrinterModel.self) private var model
    @State private var confirmStop = false
    @AppStorage(PrefKey.density) private var density = Density.comfortable
    @AppStorage(PrefKey.dashCamera) private var showCamera = true
    @AppStorage(PrefKey.dashAMS) private var showAMS = true
    @AppStorage(PrefKey.dashFans) private var showFans = true
    @AppStorage(PrefKey.dashDetails) private var showDetails = true
    // Read so the tiles redraw at once when the unit changes in Settings.
    @AppStorage(PrefKey.temperatureUnit) private var unit = TemperatureUnit.celsius

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: density.tileWidth), spacing: density.gap)]
    }

    var body: some View {
        ScrollView {
            if let s = model.status, s.hasData {
                VStack(spacing: DS.spacing) {
                    JobCard(status: s, confirmStop: $confirmStop)
                    if !s.alerts.isEmpty || s.errorCode != nil {
                        AlertsCard(status: s)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }
                    GlassGroup(spacing: density.gap) {
                        LazyVGrid(columns: columns, spacing: density.gap) {
                            TempTile(title: "Nozzle", icon: "flame", value: s.nozzleTemp, target: s.nozzleTarget)
                            TempTile(title: "Bed", icon: "square.stack.3d.down.forward", value: s.bedTemp, target: s.bedTarget)
                            TempTile(title: "Chamber", icon: "thermometer.medium", value: s.chamberTemp, target: nil)
                            if showFans {
                                FanTile(title: "Part fan", icon: "fan", percent: s.partFanPercent)
                                FanTile(title: "Aux fan", icon: "fan", percent: s.auxFanPercent)
                                FanTile(title: "Chamber fan", icon: "wind", percent: s.chamberFanPercent)
                            }
                            StatTile(title: "Speed", icon: "speedometer",
                                     value: s.speed.map(Format.speed) ?? "–",
                                     detail: s.speedPercent.map { "\($0)%" })
                            LightTile(on: s.chamberLight)
                        }
                    }
                    if showAMS { AmsCard(status: s) }
                    if showCamera { CameraCard() }
                    if showDetails { DetailsCard(status: s) }
                }
                .padding()
                .id(unit)
                .frame(maxWidth: 1100)
                .frame(maxWidth: .infinity)
                .animation(.dsSpring, value: s.alerts.count + (s.errorCode == nil ? 0 : 1))
            } else {
                WaitingView()
            }
        }
        .screenBackground(tint: model.status?.state.activeTint)
        .dsHaptic(trigger: model.status?.state) { old, new in
            switch new {
            case .finished?: .success
            case .failed?: .error
            case .paused?: .warning
            case .printing? where old != .paused: .start
            default: nil
            }
        }
        .navigationTitle("Dashboard")
        .refreshable { await model.refresh() }
        .confirmationDialog("Stop this print?", isPresented: $confirmStop, titleVisibility: .visible) {
            Button("Stop print", role: .destructive) {
                model.perform("Stop", success: "Print stopped") { try await $0.stop() }
            }
        } message: {
            Text("The job is cancelled and can't be resumed.")
        }
    }
}

private struct WaitingView: View {
    @Environment(PrinterModel.self) private var model

    var body: some View {
        VStack(spacing: 16) {
            switch model.connection {
            case .wrongAccessCode, .certificateChanged, .closed:
                ContentUnavailableView {
                    Label(Format.connection(model.connection), systemImage: "wifi.exclamationmark")
                } description: {
                    Text("See the sidebar for how to fix it.")
                } actions: {
                    Button("Try again") { model.reconnect() }.primaryActionStyle()
                }
            default:
                Image(systemName: "printer.fill")
                    .font(.system(size: 54, weight: .light))
                    .foregroundStyle(.tint)
                    .breathingSymbol(true)
                    .padding(28)
                    .glassSurface(in: Circle())
                Text(Format.connection(model.connection))
                    .font(.headline)
                    .foregroundStyle(.secondary)
                    .contentTransition(.interpolate)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 420)
        .animation(.dsSpring, value: Format.connection(model.connection))
    }
}

private struct JobCard: View {
    @Environment(PrinterModel.self) private var model
    let status: StatusSnapshot
    @Binding var confirmStop: Bool

    var body: some View {
        Card(tint: status.jobActive ? status.state.tint : nil) {
            HStack(alignment: .center, spacing: 24) {
                ProgressRing(fraction: Double(status.percent ?? 0) / 100, tint: status.state.tint,
                             active: status.state == .printing || status.state == .preparing)
                    .frame(width: 128, height: 128)
                    .overlay {
                        VStack(spacing: 2) {
                            Text(status.percent.map { "\($0)%" } ?? "–")
                                .font(.system(.title, design: .rounded).weight(.bold).monospacedDigit())
                                .contentTransition(.numericText(value: Double(status.percent ?? 0)))
                            if let layer = status.layer, let total = status.totalLayers, total > 0 {
                                Text("\(layer)/\(total)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .contentTransition(.numericText(value: Double(layer)))
                            }
                        }
                        .animation(.dsSpring, value: status.percent)
                        .animation(.dsSpring, value: status.layer)
                    }
                VStack(alignment: .leading, spacing: 8) {
                    StatusBadge(text: status.stateLabel, tint: status.state.tint,
                                live: status.state == .printing || status.state == .preparing)
                    Text(status.jobName ?? "No job")
                        .font(.title2.weight(.semibold))
                        .lineLimit(2)
                        .contentTransition(.opacity)
                    if let stage = status.stageLabel {
                        Text(stage).foregroundStyle(.secondary)
                    }
                    if status.jobActive {
                        HStack(spacing: 16) {
                            Label(Format.duration(minutes: status.remainingMinutes), systemImage: "hourglass")
                            if let eta = Format.finishTime(minutes: status.remainingMinutes) {
                                Label("Done at \(eta)", systemImage: "clock")
                            }
                        }
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .contentTransition(.numericText())
                        .animation(.dsSpring, value: status.remainingMinutes)
                    }
                }
                Spacer(minLength: 0)
            }
            if status.jobActive {
                GlassGroup(spacing: 12) {
                HStack(spacing: 12) {
                    if status.state == .paused {
                        Button {
                            model.perform("Resume", success: "Resumed") { try await $0.resume() }
                        } label: {
                            Label("Resume", systemImage: "play.fill").frame(maxWidth: .infinity)
                        }
                        .primaryActionStyle()
                    } else {
                        Button {
                            model.perform("Pause", success: "Paused") { try await $0.pause() }
                        } label: {
                            Label("Pause", systemImage: "pause.fill").frame(maxWidth: .infinity)
                        }
                        .secondaryActionStyle()
                    }
                    Button(role: .destructive) {
                        confirmStop = true
                    } label: {
                        Label("Stop", systemImage: "stop.fill").frame(maxWidth: .infinity)
                    }
                    .secondaryActionStyle()
                    .tint(.red)
                }
                .controlSize(.large)
                .disabled(model.pending != nil)
                .contentTransition(.symbolEffect(.replace))
                .animation(.dsSpring, value: status.state)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
    }
}

/// Print progress: a gradient ring with a glowing head, and a slow shimmer while running.
struct ProgressRing: View {
    var fraction: Double
    var tint: Color
    var active = false
    var lineWidth: CGFloat = 13
    var motion = MotionPreference()
    private var reduceMotion: Bool { motion.reduced }

    private var clamped: Double { max(0, min(1, fraction)) }

    var body: some View {
        ZStack {
            Circle().stroke(tint.opacity(0.14), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: clamped)
                .stroke(AngularGradient(colors: [tint.opacity(0.55), tint], center: .center,
                                        startAngle: .degrees(0), endAngle: .degrees(360 * max(clamped, 0.01))),
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .shadow(color: tint.opacity(0.45), radius: active ? 8 : 0)
            if active && !reduceMotion && clamped > 0 {
                // A soft highlight that travels along the filled part.
                Circle()
                    .trim(from: 0, to: clamped)
                    .stroke(tint.opacity(0.9), style: StrokeStyle(lineWidth: lineWidth * 0.35, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .mask {
                        AngularGradient(colors: [.clear, .white, .clear], center: .center)
                            .phaseAnimator([0.0, 360.0]) { gradient, angle in
                                gradient.rotationEffect(.degrees(angle))
                            } animation: { angle in
                                angle == 0 ? .linear(duration: 0.01) : .linear(duration: 2.4)
                            }
                    }
                    .blendMode(.plusLighter)
            }
        }
        .animation(.dsSpring, value: clamped)
        .accessibilityElement()
        .accessibilityLabel("Progress")
        .accessibilityValue("\(Int(clamped * 100)) percent")
    }
}

private struct TempTile: View {
    let title: String
    let icon: String
    let value: Float?
    let target: Float?

    /// Heating or cooling towards a set target by more than a few degrees.
    private var changing: Bool {
        guard let value, let target, target > 0 else { return false }
        return abs(target - value) > 3
    }

    var body: some View {
        StatTile(title: title, icon: icon, value: Format.temp(value),
                 detail: target.flatMap { $0 > 0 ? "Target \(Format.temp($0))" : "Off" },
                 numeric: value.map { Double(Format.display($0)) }, tint: changing ? .orange : nil,
                 symbolActive: changing)
    }
}

struct StatTile: View {
    let title: String
    let icon: String
    let value: String
    var detail: String? = nil
    /// The number behind `value`, so digits roll when it changes.
    var numeric: Double? = nil
    var tint: Color? = nil
    var symbolActive = false
    var spinning = false
    var layout = DensityPreference()

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label {
                Text(title)
            } icon: {
                Image(systemName: icon)
                    .foregroundStyle(tint ?? .secondary)
                    .breathingSymbol(symbolActive)
                    .spinningSymbol(spinning)
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            Text(value)
                .font(.system(.title2, design: .rounded).weight(.semibold).monospacedDigit())
                .contentTransition(numeric.map { ContentTransition.numericText(value: $0) } ?? .interpolate)
                .animation(.dsSpring, value: value)
            Text(detail ?? " ").font(.caption).foregroundStyle(.secondary)
                .contentTransition(.interpolate)
        }
        .padding(layout.value == .compact ? 12 : 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface(in: DS.tile, tint: tint.map { $0.opacity(0.2) })
        .animation(.dsSpring, value: tint)
    }
}

private struct FanTile: View {
    let title: String
    let icon: String
    let percent: UInt8?

    var body: some View {
        StatTile(title: title, icon: icon, value: Format.percent(percent),
                 numeric: percent.map(Double.init), spinning: (percent ?? 0) > 0)
    }
}

private struct LightTile: View {
    @Environment(PrinterModel.self) private var model
    let on: Bool?

    var body: some View {
        Button {
            let next = !(on ?? false)
            model.perform("Light") { try await $0.setLight(on: next) }
        } label: {
            StatTile(title: "Light", icon: on == true ? "lightbulb.fill" : "lightbulb",
                     value: on == nil ? "–" : (on! ? "On" : "Off"), detail: "Tap to switch",
                     tint: on == true ? .yellow : nil)
                .symbolEffect(.bounce, value: on)
        }
        .buttonStyle(.pressable)
        .dsHaptic(.selection, trigger: on)
    }
}

private struct AlertsCard: View {
    let status: StatusSnapshot

    var body: some View {
        Card(title: "Needs attention", systemImage: "exclamationmark.triangle") {
            if let code = status.errorCode {
                row(text: "Print error \(code)", color: .red, url: status.errorHelpUrl)
            }
            ForEach(status.alerts, id: \.code) { alert in
                row(text: "\(label(alert.severity)) \(alert.code)", color: color(alert.severity), url: alert.helpUrl)
            }
        }
    }

    private func row(text: String, color: Color, url: String?) -> some View {
        HStack {
            Image(systemName: "circle.fill").font(.caption2).foregroundStyle(color)
            Text(text).font(.body.monospaced())
            Spacer()
            if let url, let link = URL(string: url) {
                Link("What this means", destination: link).font(.subheadline)
            }
        }
    }

    private func label(_ s: AlertSeverity) -> String {
        switch s {
        case .fatal: "Fatal"
        case .serious: "Serious"
        case .common: "Warning"
        case .info: "Info"
        }
    }

    private func color(_ s: AlertSeverity) -> Color {
        switch s {
        case .fatal, .serious: .red
        case .common: .orange
        case .info: .blue
        }
    }
}

struct AmsCard: View {
    let status: StatusSnapshot

    var body: some View {
        Card(title: "Filament", systemImage: "circle.grid.2x2") {
            if status.ams.isEmpty && status.externalSpool == nil {
                Text("No AMS reported").foregroundStyle(.secondary)
            }
            ForEach(status.ams, id: \.index) { unit in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("AMS \(unit.index + 1)").font(.subheadline.weight(.semibold))
                        Spacer()
                        if let h = unit.humidityLevel {
                            Label("Humidity \(h)/5", systemImage: "humidity")
                                .font(.caption)
                                .foregroundStyle(h <= 2 ? Color.orange : Color.secondary)
                        }
                    }
                    HStack(spacing: 10) {
                        ForEach(unit.trays, id: \.index) { tray in
                            TrayView(tray: tray, active: status.activeTray == tray.index)
                        }
                    }
                }
            }
            if let ext = status.externalSpool, ext.loaded {
                HStack(spacing: 10) {
                    Text("External spool").font(.subheadline.weight(.semibold))
                    Spacer()
                    TrayView(tray: ext, active: status.activeTray == 254).frame(maxWidth: 160)
                }
            }
        }
    }
}

struct TrayView: View {
    let tray: Tray
    let active: Bool

    var body: some View {
        VStack(spacing: 6) {
            FilamentSwatch(hex: tray.loaded ? tray.colorHex : nil, size: 34)
                .overlay {
                    if active {
                        Circle().strokeBorder(Color.accentColor, lineWidth: 3).padding(-4)
                            .phaseAnimator([1.0, 1.12]) { ring, scale in
                                ring.scaleEffect(scale)
                            } animation: { _ in
                                .easeInOut(duration: 0.9)
                            }
                    }
                }
            Text(tray.loaded ? (tray.material ?? "?") : "Empty")
                .font(.caption.weight(.medium))
            Text(tray.remainingPercent.map { "\($0)%" } ?? (tray.name ?? " "))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(Color.primary.opacity(active ? 0.08 : 0.04), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .animation(.dsSpring, value: active)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Slot \(tray.index % 4 + 1), \(tray.loaded ? (tray.material ?? "filament") : "empty")\(active ? ", in use" : "")")
    }
}

private struct CameraCard: View {
    @Environment(PrinterModel.self) private var model

    var body: some View {
        Card(title: "Camera", systemImage: "video") {
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.black)
                if let image = model.cameraImage, model.cameraRunning {
                    Image(uiImage: image).resizable().scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .transition(.opacity)
                    LiveBadge().padding(10)
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "video.slash").font(.title)
                        if let message = model.cameraMessage {
                            Text(message).font(.caption).multilineTextAlignment(.center).padding(.horizontal)
                        }
                    }
                    .foregroundStyle(.white.opacity(0.7))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .aspectRatio(16 / 9, contentMode: .fit)
            .animation(.dsSpring, value: model.cameraRunning)
            Button {
                model.cameraRunning ? model.stopCamera() : model.startCamera()
            } label: {
                Label(model.cameraRunning ? "Stop camera" : "Start camera",
                      systemImage: model.cameraRunning ? "stop.circle" : "play.circle")
                    .contentTransition(.symbolEffect(.replace))
            }
            .secondaryActionStyle()
        }
    }
}

private struct DetailsCard: View {
    let status: StatusSnapshot

    var body: some View {
        Card(title: "Printer", systemImage: "info.circle") {
            Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 6) {
                row("Nozzle", status.nozzleDiameter.map { "\($0) mm" })
                row("SD card", status.sdCard.map { $0 ? "Inserted" : "Missing" })
                row("Wi-Fi", status.wifiSignal)
                row("Timelapse", status.timelapse.map { $0 ? "On" : "Off" })
            }
            .font(.subheadline)
        }
    }

    private func row(_ label: String, _ value: String?) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            Text(value ?? "–")
        }
    }
}

/// "LIVE" with a pulsing red dot, over the camera picture.
struct LiveBadge: View {
    var body: some View {
        HStack(spacing: 6) {
            PulsingDot(color: .red, size: 7)
            Text("LIVE").font(.caption2.weight(.heavy)).tracking(1)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .glassSurface(in: Capsule(), tint: .black.opacity(0.25))
        .accessibilityLabel("Live")
    }
}
