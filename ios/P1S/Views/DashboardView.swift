import SwiftUI

struct DashboardView: View {
    @Environment(PrinterModel.self) private var model
    @State private var confirmStop = false

    private let columns = [GridItem(.adaptive(minimum: 150), spacing: 12)]

    var body: some View {
        ScrollView {
            if let s = model.status, s.hasData {
                VStack(spacing: 16) {
                    JobCard(status: s, confirmStop: $confirmStop)
                    if !s.alerts.isEmpty || s.errorCode != nil { AlertsCard(status: s) }
                    LazyVGrid(columns: columns, spacing: 12) {
                        TempTile(title: "Nozzle", icon: "flame", value: s.nozzleTemp, target: s.nozzleTarget)
                        TempTile(title: "Bed", icon: "square.stack.3d.down.forward", value: s.bedTemp, target: s.bedTarget)
                        TempTile(title: "Chamber", icon: "thermometer.medium", value: s.chamberTemp, target: nil)
                        StatTile(title: "Part fan", icon: "fan", value: Format.percent(s.partFanPercent))
                        StatTile(title: "Aux fan", icon: "fan.oscillation", value: Format.percent(s.auxFanPercent))
                        StatTile(title: "Chamber fan", icon: "wind", value: Format.percent(s.chamberFanPercent))
                        StatTile(title: "Speed", icon: "speedometer",
                                 value: s.speed.map(Format.speed) ?? "–",
                                 detail: s.speedPercent.map { "\($0)%" })
                        LightTile(on: s.chamberLight)
                    }
                    AmsCard(status: s)
                    CameraCard()
                    DetailsCard(status: s)
                }
                .padding()
            } else {
                WaitingView()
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
                    Button("Try again") { model.reconnect() }.buttonStyle(.borderedProminent)
                }
            default:
                ProgressView()
                Text(Format.connection(model.connection)).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 400)
    }
}

private struct JobCard: View {
    @Environment(PrinterModel.self) private var model
    let status: StatusSnapshot
    @Binding var confirmStop: Bool

    var body: some View {
        Card {
            HStack(alignment: .center, spacing: 20) {
                ProgressRing(fraction: Double(status.percent ?? 0) / 100, tint: status.state.tint)
                    .frame(width: 110, height: 110)
                    .overlay {
                        VStack(spacing: 2) {
                            Text(status.percent.map { "\($0)%" } ?? "–").font(.title.bold().monospacedDigit())
                            if let layer = status.layer, let total = status.totalLayers, total > 0 {
                                Text("\(layer)/\(total)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            }
                        }
                    }
                VStack(alignment: .leading, spacing: 6) {
                    Text(status.stateLabel)
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(status.state.tint.opacity(0.18), in: Capsule())
                        .foregroundStyle(status.state.tint)
                    Text(status.jobName ?? "No job")
                        .font(.title2.weight(.semibold))
                        .lineLimit(2)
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
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            if status.jobActive {
                HStack(spacing: 12) {
                    if status.state == .paused {
                        Button {
                            model.perform("Resume", success: "Resumed") { try await $0.resume() }
                        } label: {
                            Label("Resume", systemImage: "play.fill").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                    } else {
                        Button {
                            model.perform("Pause", success: "Paused") { try await $0.pause() }
                        } label: {
                            Label("Pause", systemImage: "pause.fill").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }
                    Button(role: .destructive) {
                        confirmStop = true
                    } label: {
                        Label("Stop", systemImage: "stop.fill").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                .controlSize(.large)
                .disabled(model.pending != nil)
            }
        }
    }
}

struct ProgressRing: View {
    var fraction: Double
    var tint: Color

    var body: some View {
        ZStack {
            Circle().stroke(tint.opacity(0.15), lineWidth: 12)
            Circle()
                .trim(from: 0, to: max(0, min(1, fraction)))
                .stroke(tint, style: StrokeStyle(lineWidth: 12, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.easeInOut, value: fraction)
        }
    }
}

private struct TempTile: View {
    let title: String
    let icon: String
    let value: Float?
    let target: Float?

    var body: some View {
        StatTile(title: title, icon: icon, value: Format.temp(value),
                 detail: target.flatMap { $0 > 0 ? "Target \(Int($0.rounded()))°" : "Off" })
    }
}

struct StatTile: View {
    let title: String
    let icon: String
    let value: String
    var detail: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: icon).font(.subheadline).foregroundStyle(.secondary)
            Text(value).font(.title2.weight(.semibold).monospacedDigit())
            Text(detail ?? " ").font(.caption).foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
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
                     value: on == nil ? "–" : (on! ? "On" : "Off"), detail: "Tap to switch")
        }
        .buttonStyle(.plain)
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
                    if active { Circle().strokeBorder(Color.accentColor, lineWidth: 3).padding(-4) }
                }
            Text(tray.loaded ? (tray.material ?? "?") : "Empty")
                .font(.caption.weight(.medium))
            Text(tray.remainingPercent.map { "\($0)%" } ?? (tray.name ?? " "))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(.background, in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Slot \(tray.index % 4 + 1), \(tray.loaded ? (tray.material ?? "filament") : "empty")\(active ? ", in use" : "")")
    }
}

private struct CameraCard: View {
    @Environment(PrinterModel.self) private var model

    var body: some View {
        Card(title: "Camera", systemImage: "video") {
            ZStack {
                RoundedRectangle(cornerRadius: 12).fill(.black)
                if let image = model.cameraImage, model.cameraRunning {
                    Image(uiImage: image).resizable().scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "video.slash").font(.title)
                        if let message = model.cameraMessage {
                            Text(message).font(.caption).multilineTextAlignment(.center).padding(.horizontal)
                        }
                    }
                    .foregroundStyle(.white.opacity(0.7))
                }
            }
            .aspectRatio(16 / 9, contentMode: .fit)
            Button(model.cameraRunning ? "Stop camera" : "Start camera") {
                model.cameraRunning ? model.stopCamera() : model.startCamera()
            }
            .buttonStyle(.bordered)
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
