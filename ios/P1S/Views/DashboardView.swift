import SwiftUI

/// The printer at a glance.
///
/// One primary element, the job: its name, progress, layer and time left,
/// set as plain type with no box around it. Below it the readings are
/// grouped by meaning into panels drawn like inset-grouped list sections:
/// the camera and filament in the wide column, conditions and printer
/// details in a narrow one, the way an inspector sits beside a canvas.
/// Pause and Stop are in the toolbar, where iPadOS puts a screen's commands.
struct DashboardView: View {
    @Environment(PrinterModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var confirmStop = false
    @State private var following: PrinterModel.SentJob?
    /// The page's width, so a portrait iPad with the sidebar open gets one
    /// column instead of two cramped ones.
    @State private var width: CGFloat = 1000
    @Environment(Router.self) private var router
    @AppStorage(PrefKey.density) private var density = Density.comfortable
    @AppStorage(PrefKey.dashCamera) private var showCamera = true
    @AppStorage(PrefKey.dashAMS) private var showAMS = true
    @AppStorage(PrefKey.dashFans) private var showFans = true
    @AppStorage(PrefKey.dashDetails) private var showDetails = true
    // Read so the readings redraw at once when the unit changes in Settings.
    @AppStorage(PrefKey.temperatureUnit) private var unit = TemperatureUnit.fahrenheit

    var body: some View {
        let _ = Perf.shared.markOnce("launch.dashboardBody")
        let _ = Perf.shared.count("dashboard.body")
        ScrollView {
            if let s = model.status, s.hasData {
                let _ = Perf.shared.markOnce("launch.firstContent")
                VStack(alignment: .leading, spacing: density.sectionGap) {
                    CriticalAlertCard()
                    if model.statusIsCached { SavedStatusNote(at: model.cachedAt) }
                    if s.firmwareUpdating { FirmwareUpdateNote(progress: s.firmwareProgress) }
                    StartLaterNote()
                    JobHeader(status: s, following: $following)
                        .disabled(model.statusIsCached)
                    let _ = AlertCenter.shared.revision
                    let lesser = AlertCenter.shared.current.filter { $0.level != .critical }
                    if !lesser.isEmpty || s.errorCode != nil {
                        AlertsPanel(status: s, alerts: lesser)
                            .transition(.opacity)
                    }
                    columns(s)
                        // Nothing acts on a saved status: the controls wait
                        // for the printer's first live report.
                        .disabled(model.statusIsCached)
                        .opacity(model.statusIsCached ? 0.75 : 1)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
                .id(unit)
                .frame(maxWidth: 1100)
                .frame(maxWidth: .infinity)
                .animation(.dsSpring, value: s.alerts.count + (s.errorCode == nil ? 0 : 1))
            } else {
                WaitingView()
            }
        }
        .screenBackground()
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
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if let s = model.status, s.jobActive {
                    // While a command is on its way, its button shows a
                    // spinner in place of its icon, so a tap visibly took.
                    if s.state == .paused {
                        Button {
                            model.perform("Resume", success: "Resumed") { try await $0.resume() }
                        } label: {
                            sending("Resume", icon: "play.fill")
                        }
                        .disabled(model.pending != nil)
                    } else {
                        Button {
                            model.perform("Pause", success: "Paused") { try await $0.pause() }
                        } label: {
                            sending("Pause", icon: "pause.fill")
                        }
                        .disabled(model.pending != nil)
                    }
                    Button("Skip parts", systemImage: "square.dashed") {
                        router.showSkipParts = true
                    }
                    .help("Stop printing some parts of this job")
                    Button(role: .destructive) {
                        if SettingsRegistry.bool(SettingKey.confirmStop) {
                            confirmStop = true
                        } else {
                            model.perform("Stop", success: "Print stopped") { try await $0.stop() }
                        }
                    } label: {
                        sending("Stop", icon: "stop.fill")
                    }
                    .disabled(model.pending != nil)
                }
            }
        }
        .refreshable { await model.refresh() }
        .sheet(item: $following) { job in
            FollowPrintView(job: job)
        }
        .confirmationDialog("Stop this print?", isPresented: $confirmStop, titleVisibility: .visible) {
            Button("Stop print", role: .destructive) {
                model.perform("Stop", success: "Print stopped") { try await $0.stop() }
            }
        } message: {
            Text("The job is canceled and can't be resumed.")
        }
    }

    /// Two columns on a full-width iPad, one in Split View or when the wide
    /// column has nothing to show.
    @ViewBuilder
    private func columns(_ s: StatusSnapshot) -> some View {
        if !twoColumns {
            VStack(spacing: density.sectionGap) {
                wide(s)
                narrow(s)
            }
        } else {
            HStack(alignment: .top, spacing: density.sectionGap) {
                VStack(spacing: density.sectionGap) { wide(s) }
                    .frame(maxWidth: .infinity)
                VStack(spacing: density.sectionGap) { narrow(s) }
                    .frame(width: 330)
            }
        }
    }

    /// With the camera off its panel is one short row, so the printer
    /// details move under the filament to keep the two columns even.
    private var detailsOnLeft: Bool { !(showCamera && model.cameraRunning) }

    @ViewBuilder
    private func wide(_ s: StatusSnapshot) -> some View {
        if showCamera { CameraPanel() }
        if showAMS { FilamentPanel(status: s).equatable() }
        if showDetails && detailsOnLeft && twoColumns { PrinterPanel(status: s).equatable() }
    }

    @ViewBuilder
    private func narrow(_ s: StatusSnapshot) -> some View {
        if s.jobActive { WatchPanel() }
        ConditionsPanel(status: s, showFans: showFans)
        if showDetails && !(detailsOnLeft && twoColumns) { PrinterPanel(status: s).equatable() }
    }

    private var twoColumns: Bool {
        !(sizeClass == .compact || !(showCamera || showAMS) || width < 780)
    }
}

/// Says the Dashboard shows the status saved at the last run, while the
/// app reaches the printer.
private struct SavedStatusNote: View {
    let at: Date?

    var body: some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text(at.map { "Last status from \($0.formatted(.relative(presentation: .named))). Connecting to the printer…" }
                 ?? "Last saved status. Connecting to the printer…")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// The printer updates itself now and then; while it does, it takes no
/// prints and drops off the network when it restarts at the end.
private struct FirmwareUpdateNote: View {
    let progress: UInt8?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(Color.statusOrange)
            VStack(alignment: .leading, spacing: 2) {
                Text(progress.map { "The printer is updating its firmware, \($0)% done" } ?? "The printer is updating its firmware")
                    .font(.headline)
                Text("Leave it switched on. It won't take prints until it's done, and it restarts at the end, so the app reconnects by itself.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// A print set to start later, or what happened to the last one.
private struct StartLaterNote: View {
    private var later: StartLater { .shared }

    var body: some View {
        if let job = later.job {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: "clock").foregroundStyle(Color.appAccent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(job.name) starts at \(job.at.formatted(date: .omitted, time: .shortened))")
                        .font(.headline)
                    Text("Keep this app open and the iPad charging; the screen stays on until then. If the app is closed, the print won't start.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Button("Cancel start", role: .destructive) { later.cancel() }
                    .buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else if let message = later.lastMessage {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: later.lastWasProblem ? "exclamationmark.circle" : "checkmark.circle")
                    .foregroundStyle(later.lastWasProblem ? Color.statusOrange : Color.statusGreen)
                Text(message).font(.subheadline)
                Spacer(minLength: 8)
                Button("Dismiss") { later.dismissMessage() }
                    .buttonStyle(.borderless)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct WaitingView: View {
    @Environment(PrinterModel.self) private var model
    @Environment(Router.self) private var router
    @State private var slow = false

    static let slowHelp = "This is taking longer than it should. Check that the IP address and serial number match the printer's screen, that the printer and this iPad are on the same Wi-Fi, and that Local Network is on for PrintDeck in the iPad's Settings, Privacy & Security."

    var body: some View {
        let _ = Perf.shared.markOnce("launch.waitingBody")
        VStack(spacing: 16) {
            switch model.connection {
            case .wrongAccessCode, .certificateChanged, .closed:
                ContentUnavailableView {
                    Label(Format.connection(model.connection), systemImage: "wifi.exclamationmark")
                } description: {
                    Text("See the sidebar for how to fix it.")
                } actions: {
                    Button("Try again") { model.reconnect() }.primaryActionStyle().controlSize(.large)
                }
            default:
                ContentUnavailableView {
                    Label(Format.connection(model.connection), systemImage: "printer")
                } description: {
                    Text(slow ? Self.slowHelp : "Waiting for the printer's first report.")
                } actions: {
                    if slow {
                        Button("Check printer details") { router.openSettings(.printer) }
                            .primaryActionStyle().controlSize(.large)
                        Button("Try again") { model.reconnect() }
                    } else {
                        ProgressView()
                    }
                }
            }
        }
        // A first report takes a second or two. Past 20, something in the
        // details or the network is off, and a spinner alone looked stuck.
        .task(id: model.isDemo) {
            slow = false
            try? await Task.sleep(for: .seconds(20))
            slow = true
        }
        .frame(maxWidth: .infinity, minHeight: 420)
        .animation(.dsSpring, value: Format.connection(model.connection))
    }
}

/// The job: name and state on the left, the percentage as the one large
/// figure on the right, a thin progress bar and the time left below.
private struct JobHeader: View {
    @Environment(PrinterModel.self) private var model
    @Environment(Router.self) private var router
    let status: StatusSnapshot
    @Binding var following: PrinterModel.SentJob?

    private var fraction: Double { Double(min(status.percent ?? 0, 100)) / 100 }

    var body: some View {
        let _ = Perf.shared.count("job.body")
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: status.jobActive ? .lastTextBaseline : .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(status.jobName ?? "No job")
                        .font(.title2.weight(.semibold))
                        .lineLimit(2)
                        .contentTransition(.opacity)
                    HStack(spacing: 6) {
                        StatusBadge(text: status.stateLabel, tint: status.state.tint)
                        if let layer = status.layer, let total = status.totalLayers, total > 0 {
                            Text("·").foregroundStyle(.tertiary)
                            Text("Layer \(layer) of \(total)")
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .contentTransition(.numericText(value: Double(layer)))
                        }
                        if let stage = status.stageLabel {
                            Text("·").foregroundStyle(.tertiary)
                            Text(stage).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
                Spacer(minLength: 0)
                if !status.jobActive && status.jobName == nil {
                    // An idle printer: the next thing to do is start one.
                    // While a critical problem stands, printing goes through the
                    // three-step warning; the card above says why.
                    let held = AlertCenter.shared.current.contains { $0.level == .critical }
                    VStack(alignment: .trailing, spacing: 4) {
                        Button("Start a print", systemImage: "play.fill") { router.section = .print }
                            .primaryActionStyle()
                        if held {
                            Text(AlertCenter.gateRule)
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
                if status.jobActive, let percent = status.percent {
                    Text("\(percent)%")
                        .font(.largeTitle.weight(.semibold).monospacedDigit())
                        .contentTransition(.numericText(value: Double(percent)))
                        .animation(.dsSpring, value: percent)
                }
            }
            if status.jobActive {
                ProgressView(value: fraction)
                    .tint(status.state.tint)
                    .animation(.dsSpring, value: fraction)
                HStack(spacing: 16) {
                    Text("\(Format.duration(minutes: status.remainingMinutes)) left")
                    if let eta = Format.finishTime(minutes: status.remainingMinutes) {
                        Text("Done at \(eta)")
                    }
                    Spacer(minLength: 0)
                    if let job = model.lastSent {
                        Button("Follow in 3D", systemImage: "square.stack.3d.up") { following = job }
                            .buttonStyle(.borderless)
                            .accessibilityHint("Shows the print path up to the layer the printer is on.")
                    }
                }
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.secondary)
                .contentTransition(.numericText())
                .animation(.dsSpring, value: status.remainingMinutes)
                if let factor = PrintHistory.shared.timeFactor, let left = status.remainingMinutes, left > 0 {
                    // The printer's own figure stays; this is a second
                    // opinion, from how long past prints really took.
                    Text("About \(Format.duration(minutes: correctedTimeLeft(remainingMinutes: left, factor: factor))) going by your past prints")
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
        .accessibilityElement(children: .contain)
    }
}

/// The print path of the file printing now, following the printer's layer.
private struct FollowPrintView: View {
    let job: PrinterModel.SentJob
    @Environment(\.dismiss) private var dismiss
    /// Copied from the status by `LayerTracker`, so this view redraws when
    /// the layer changes, not on every report (temperatures, fans…).
    @State private var layer: UInt32?
    @State private var total: UInt32?

    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                ModelPreview(source: job.source, name: job.name, height: geo.size.height,
                             allowsFullScreen: false, initialMode: .layers, liveLayer: layer)
            }
            .padding()
            .screenBackground()
            .background { LayerTracker(layer: $layer, total: $total) }
            .navigationTitle(job.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 0) {
                        Text(job.name).font(.headline).lineLimit(1)
                        if let layer, let total, total > 0 {
                            Text("Printing layer \(layer) of \(total)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .contentTransition(.numericText(value: Double(layer)))
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}

/// Reads the live status on its own, and passes on only the layer.
private struct LayerTracker: View {
    @Environment(PrinterModel.self) private var model
    @Binding var layer: UInt32?
    @Binding var total: UInt32?

    var body: some View {
        Color.clear
            .onChange(of: model.status?.layer, initial: true) { _, now in if layer != now { layer = now } }
            .onChange(of: model.status?.totalLayers, initial: true) { _, now in if total != now { total = now } }
    }
}

/// Upload progress on Print a file: a plain ring on a faint track.
struct ProgressRing: View {
    var fraction: Double
    var tint: Color
    var lineWidth: CGFloat = 12

    private var clamped: Double { max(0, min(1, fraction)) }

    var body: some View {
        ZStack {
            Circle().stroke(Color.primary.opacity(0.08), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: clamped)
                .stroke(tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .animation(.dsSpring, value: clamped)
        .accessibilityElement()
        .accessibilityLabel("Progress")
        .accessibilityValue("\(Int(clamped * 100)) percent")
    }
}

/// Temperatures, fans, speed and the light: everything that describes the
/// print environment, in one panel instead of a grid of identical tiles.
private struct ConditionsPanel: View {
    @Environment(PrinterModel.self) private var model
    @Environment(Router.self) private var router
    let status: StatusSnapshot
    let showFans: Bool
    @State private var pendingHeat: PendingHeat?

    struct PendingHeat: Identifiable {
        let heater: Heater
        let celsius: UInt16
        let warnAbove: Int
        var id: UInt16 { celsius }
        var title: String { heater == .nozzle ? "nozzle" : "bed" }
    }

    var body: some View {
        let _ = Perf.shared.count("conditions.body")
        Panel("Conditions") {
            heater(.nozzle)
            inFlight("nozzle")
            RowDivider(inset: RowDivider.iconRow)
            heater(.bed)
            inFlight("bed")
            if let chamber = status.chamberTemp {
                RowDivider(inset: RowDivider.iconRow)
                temperature("Chamber", icon: "thermometer.medium", chamber, target: nil)
            }
            if showFans {
                RowDivider(inset: RowDivider.iconRow)
                fan("Part fan", icon: "fan", .part, status.partFanPercent)
                inFlight("fan.\(FanKind.part)")
                RowDivider(inset: RowDivider.iconRow)
                fan("Aux fan", icon: "fan", .aux, status.auxFanPercent)
                inFlight("fan.\(FanKind.aux)")
                RowDivider(inset: RowDivider.iconRow)
                fan("Chamber fan", icon: "wind", .chamber, status.chamberFanPercent)
                inFlight("fan.\(FanKind.chamber)")
            }
            RowDivider(inset: RowDivider.iconRow)
            speed
            RowDivider(inset: RowDivider.iconRow)
            Toggle(isOn: Binding(
                get: { status.chamberLight ?? false },
                set: { on in model.perform("Chamber light") { try await $0.setLight(on: on) } }
            )) {
                Label {
                    Text("Light")
                } icon: {
                    Image(systemName: "lightbulb").foregroundStyle(.secondary).frame(width: 22)
                }
                .labelStyle(RowLabelStyle())
            }
            .disabled(status.chamberLight == nil)
            .panelRow()
            .dsHaptic(.selection, trigger: status.chamberLight)
        }
        .confirmationDialog(pendingHeat.map { "Heat the \($0.title) to \(Format.temp(Float($0.celsius)))?" } ?? "",
                            isPresented: Binding(get: { pendingHeat != nil }, set: { if !$0 { pendingHeat = nil } }),
                            titleVisibility: .visible, presenting: pendingHeat) { p in
            Button("Heat to \(Format.temp(Float(p.celsius)))", role: .destructive) { send(p.heater, p.celsius) }
        } message: { p in
            Text("That's above the \(Format.temp(Float(p.warnAbove))) you set as the warning point. Stay nearby while it's this hot.")
        }
    }

    enum Heater { case nozzle, bed }

    /// A heater row that opens a menu: common temperatures, off, and the
    /// full control. While a print runs the print owns the heaters, so the
    /// menu only leads to Controls.
    private func heater(_ which: Heater) -> some View {
        let nozzle = which == .nozzle
        let title = nozzle ? "Nozzle" : "Bed"
        let target = nozzle ? status.nozzleTarget : status.bedTarget
        let options: [(String, UInt16)] = nozzle
            ? PreheatPreset.all.reduce(into: []) { list, p in
                if !list.contains(where: { $0.1 == p.nozzle }) { list.append((p.name, p.nozzle)) } }
            : PreheatPreset.all.reduce(into: []) { list, p in
                if !list.contains(where: { $0.1 == p.bed }) { list.append((p.name, p.bed)) } }
        return Menu {
            if status.jobActive {
                Text("The print sets the temperatures while it runs.")
            } else {
                // A picker, so the temperature it's set to now has a check.
                Picker("Heat to", selection: Binding<UInt16?>(
                    get: { target.flatMap { $0.isFinite && $0 >= 0 && $0 < 1000 ? UInt16($0.rounded()) : nil } },
                    set: { if let c = $0 { request(which, c) } }
                )) {
                    ForEach(options, id: \.1) { name, celsius in
                        Text("\(Format.temp(Float(celsius))) for \(name)").tag(Optional(celsius))
                    }
                    // In the picker, like the fans' Off, so an idle heater
                    // shows its check too.
                    Label("Off", systemImage: "power").tag(Optional(UInt16(0)))
                }
                .pickerStyle(.inline)
            }
            Divider()
            Button("More in Controls…", systemImage: "slider.horizontal.3") { router.section = .controls }
        } label: {
            temperature(title, icon: nozzle ? "flame" : "square.stack.3d.down.forward",
                        nozzle ? status.nozzleTemp : status.bedTemp, target: target, tappable: true)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(nozzle ? "dash.nozzle" : "dash.bed")
        .accessibilityHint("Shows temperatures to set.")
    }

    /// Under a row whose menu just sent something: "Sending…", or what went
    /// wrong. Once the printer confirms, the row's own reading shows it, so
    /// the line goes away.
    @ViewBuilder
    private func inFlight(_ key: String) -> some View {
        switch model.commandStates[key] {
        case .sending?, .unverified?, .refused?:
            CommandStatus(key: key)
                .padding(.leading, 48)
                .padding(.bottom, 8)
        default:
            EmptyView()
        }
    }

    /// Sends a heater change, asking first above the warning point set in
    /// Settings, as the Controls page does.
    private func request(_ which: Heater, _ celsius: UInt16) {
        let warn = Int(SettingsRegistry.double(which == .nozzle ? SettingKey.nozzleWarnAbove : SettingKey.bedWarnAbove))
        if Int(celsius) > warn {
            pendingHeat = PendingHeat(heater: which, celsius: celsius, warnAbove: warn)
        } else {
            send(which, celsius)
        }
    }

    private func send(_ which: Heater, _ celsius: UInt16) {
        switch which {
        case .nozzle:
            model.perform("Nozzle temperature", key: "nozzle") { try await $0.setNozzleTemp(celsius: celsius) }
        case .bed:
            model.perform("Bed temperature", key: "bed") { try await $0.setBedTemp(celsius: celsius) }
        }
    }

    private func fan(_ title: String, icon: String, _ which: FanKind, _ value: UInt8?) -> some View {
        Menu {
            // A picker, so the speed it runs at now has a check.
            Picker("Set speed", selection: Binding<UInt8?>(
                get: { value },
                set: { pct in
                    guard let pct else { return }
                    model.perform(title, key: "fan.\(which)") { try await $0.setFan(fan: which, percent: pct) }
                }
            )) {
                ForEach([(UInt8(0), "Off"), (50, "50%"), (100, "Full")], id: \.0) { pct, label in
                    Text(label).tag(Optional(pct))
                }
            }
            .pickerStyle(.inline)
            Divider()
            Button("More in Controls…", systemImage: "slider.horizontal.3") { router.section = .controls }
        } label: {
            ReadingRow(title: title, icon: icon, value: Format.percent(value),
                       numeric: value.map(Double.init), tappable: true)
        }
        .buttonStyle(.plain)
        .disabled(value == nil)
        .accessibilityIdentifier("dash.fan.\(which)")
        .accessibilityHint("Shows fan speeds to set.")
    }

    /// Says in words whether the heater is getting there, instead of a
    /// colour change.
    private func temperature(_ title: String, icon: String, _ value: Float?, target: Float?, tappable: Bool = false) -> some View {
        var detail: String?
        if let target {
            if target <= 0 {
                detail = "Heater off"
            } else if let value, value < target - 3 {
                detail = "Heating to \(Format.temp(target))"
            } else if let value, value > target + 3 {
                detail = "Cooling to \(Format.temp(target))"
            } else {
                detail = "Target \(Format.temp(target))"
            }
        }
        return ReadingRow(title: title, icon: icon, value: Format.temp(value), detail: detail,
                          numeric: value.map { Double(Format.display($0)) }, tappable: tappable)
    }

    /// The speed level, changeable here while printing, as Bambu Handy does.
    @ViewBuilder
    private var speed: some View {
        if status.jobActive, let current = status.speed {
            HStack(spacing: 10) {
                Image(systemName: "speedometer").foregroundStyle(.secondary).frame(width: 22)
                Text("Speed")
                Spacer(minLength: 12)
                if let pct = status.speedPercent {
                    Text("\(pct)%").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                }
                Picker("Speed", selection: Binding(
                    get: { current },
                    set: { new in model.perform("Speed") { try await $0.setSpeed(speed: new) } }
                )) {
                    ForEach([PrintSpeed.silent, .standard, .sport, .ludicrous], id: \.self) { level in
                        Text(Format.speed(level)).tag(level)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .disabled(model.pending != nil)
            }
            .padding(.leading, DS.panelInset)
            .padding(.trailing, 6)
            .padding(.vertical, 4)
        } else {
            ReadingRow(title: "Speed", icon: "speedometer", value: status.speed.map(Format.speed) ?? "–",
                       detail: status.speedPercent.map { "\($0)%" })
        }
    }
}

/// A row label with a fixed-width icon column, so rows line up.
private struct RowLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 10) {
            configuration.icon
            configuration.title
        }
    }
}

/// Serious and minor problems in plain words, each tinted by how much it
/// matters, with the way to the fix. Critical ones are on the card above.
private struct AlertsPanel: View {
    @Environment(Router.self) private var router
    let status: StatusSnapshot
    let alerts: [IssueAlert]

    var body: some View {
        Panel("Needs attention") {
            if let code = status.errorCode {
                // The printer's own words for the code, in plain language,
                // with the code after it for looking up or support.
                row(icon: "xmark.octagon.fill", title: "The printer stopped with an error",
                    detail: status.errorText.map { "\($0) Printer code \(code.replacingOccurrences(of: "_", with: "-"))." }
                        ?? "The printer reports error \(code.replacingOccurrences(of: "_", with: "-")). Check the printer's screen for what it says.",
                    color: .dangerText)
                if !alerts.isEmpty { RowDivider(inset: RowDivider.iconRow) }
            }
            ForEach(Array(alerts.enumerated()), id: \.element.id) { i, alert in
                if i > 0 { RowDivider(inset: RowDivider.iconRow) }
                row(icon: AlertBadge.icon(alert.level),
                    title: alert.title, detail: alert.why,
                    color: AlertBadge.color(alert.level))
            }
        }
    }

    private func row(icon: String, title: String, detail: String, color: Color) -> some View {
        Button { router.section = .device } label: {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .foregroundStyle(color)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(.primary)
                    Text(detail).font(.subheadline).foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 8)
                // A row that opens a page: grey words and a chevron, like
                // Nozzle size below. Blue text is kept for actions in a
                // panel's header, such as the camera's Start.
                Text("How to fix").font(.subheadline).foregroundStyle(.secondary)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .panelRow()
        .accessibilityHint("Opens the device page with the fix.")
    }
}

struct FilamentPanel: View, Equatable {
    @Environment(PrinterModel.self) private var model
    let status: StatusSnapshot

    /// Only what the panel shows, so a report that changes temperatures or
    /// progress doesn't redraw the filament.
    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.status.ams == b.status.ams && a.status.activeTray == b.status.activeTray
            && a.status.externalSpool == b.status.externalSpool && a.status.jobActive == b.status.jobActive
    }
    @State private var editing: DeviceView.EditTarget?

    var body: some View {
        let _ = Perf.shared.count("filament.body")
        Panel("Filament") {
            if status.ams.isEmpty && status.externalSpool == nil {
                Text("No AMS reported").foregroundStyle(.secondary).panelRow()
            }
            ForEach(Array(status.ams.enumerated()), id: \.element.index) { i, unit in
                if i > 0 { RowDivider() }
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("AMS \(unit.index + 1)").font(.subheadline.weight(.semibold))
                        Spacer()
                        if let h = unit.humidityLevel {
                            Label("Humidity: \(Format.humidity(h))", systemImage: "humidity")
                                .accessibilityLabel("Humidity: \(Format.humidity(h))")
                                .font(.subheadline)
                                .foregroundStyle(h <= 2 ? Color.statusOrange : Color.secondary)
                        }
                    }
                    HStack(spacing: 0) {
                        ForEach(unit.trays, id: \.index) { tray in
                            Button { editing = .init(tray: tray) } label: {
                                TrayView(tray: tray, active: status.activeTray == tray.index)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.pressable)
                            .accessibilityIdentifier("dash.slot.\(tray.index)")
                            .accessibilityHint("Opens this slot to set its filament.")
                        }
                    }
                }
                .panelRow()
            }
            if let ext = status.externalSpool, ext.loaded {
                if !status.ams.isEmpty { RowDivider() }
                HStack(spacing: 10) {
                    Text("External spool").font(.subheadline.weight(.semibold))
                    Spacer()
                    Button { editing = .init(tray: ext) } label: {
                        TrayView(tray: ext, active: status.activeTray == 254).contentShape(Rectangle())
                    }
                    .buttonStyle(.pressable)
                    .frame(maxWidth: 140)
                    .accessibilityHint("Opens the external spool to set its filament.")
                }
                .panelRow()
            }
        }
        .sheet(item: $editing) { target in
            FilamentEditor(tray: target.tray, active: status.activeTray == target.tray.index)
        }
    }
}

/// One AMS slot: the filament colour, its material and what's left. The
/// slot in use gets a ring in the accent colour; nothing else is boxed.
struct TrayView: View {
    let tray: Tray
    let active: Bool

    var body: some View {
        VStack(spacing: 5) {
            FilamentSwatch(hex: tray.loaded ? tray.colorHex : nil, size: 30)
                .padding(3)
                .overlay {
                    if active {
                        Circle().strokeBorder(Color.appAccent, lineWidth: 2)
                    }
                }
            Text(tray.loaded ? (tray.material ?? "?") : "Empty")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(tray.loaded ? Color.primary : Color.secondary)
                .oneLineOrWrap(shrinkingTo: 0.7)
            Text(tray.remainingPercent.map { "\($0)%" } ?? (tray.name ?? " "))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .animation(.dsSpring, value: active)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Slot \(tray.index % 4 + 1), \(tray.loaded ? (tray.material ?? "filament") : "empty")\(tray.loaded ? tray.remainingPercent.map { ", \($0) percent left" } ?? "" : "")\(active ? ", in use" : "")")
    }
}

private struct CameraPanel: View {
    @Environment(PrinterModel.self) private var model
    @Environment(\.screenActive) private var screenActive
    @State private var id = UUID()

    var body: some View {
        Panel(title: "Camera") {
            Button(model.cameraRunning ? "Stop" : "Start") {
                model.cameraRunning ? model.stopCamera(byPerson: true) : model.startCamera(owner: id)
            }
            .buttonStyle(.borderless)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
            // A full-size target that doesn't make this header taller than
            // the one beside it.
            .padding(.vertical, -8)
        } content: {
            if model.cameraRunning {
                ZStack(alignment: .topLeading) {
                    Color.black
                    if model.hasCameraImage {
                        // The frame in its own view, so each new frame
                        // redraws the picture and not the whole panel.
                        DashboardCameraFrame()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .transition(.opacity)
                        LiveBadge().padding(10)
                    } else {
                        ProgressView().tint(.white)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .aspectRatio(16 / 9, contentMode: .fit)
                .transition(.opacity)
            } else {
                // Off, the camera is a short row rather than a large black
                // box that pushes everything else down.
                HStack(spacing: 10) {
                    Image(systemName: "video.slash").foregroundStyle(.secondary)
                    Text(model.cameraMessage ?? "Camera off")
                        .font(.subheadline).foregroundStyle(.secondary)
                        .lineLimit(2)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, DS.panelInset)
                .frame(maxWidth: .infinity, minHeight: 52)
                .transition(.opacity)
            }
        }
        .animation(.dsSpring, value: model.cameraRunning)
        // Decoding frames nobody sees costs battery: stop when the dashboard
        // goes away, unless another screen has the camera by then.
        .onDisappear { model.stopCamera(owner: id) }
        // The Dashboard stays built while another screen shows; that counts
        // as going away too.
        .onChange(of: screenActive) { _, active in if !active { model.stopCamera(owner: id) } }
    }
}

private struct PrinterPanel: View, Equatable {
    @Environment(PrinterModel.self) private var model
    @Environment(Router.self) private var router
    let status: StatusSnapshot

    /// Only what the panel shows (see FilamentPanel).
    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.status.nozzleDiameter == b.status.nozzleDiameter && a.status.sdCard == b.status.sdCard
            && a.status.wifiSignal == b.status.wifiSignal && a.status.timelapse == b.status.timelapse
            && a.status.jobActive == b.status.jobActive
    }

    var body: some View {
        Panel("Printer") {
            Button { router.section = .device } label: {
                InfoRow(title: "Nozzle size", icon: "circle.circle", value: status.nozzleDiameter.map { "\($0) mm" }, chevron: true)
                    .foregroundStyle(.primary)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens Device, where the nozzle is set.")
            RowDivider(inset: RowDivider.iconRow)
            InfoRow(title: "SD card", icon: "sdcard", value: status.sdCard.map { $0 ? "Inserted" : "Missing" },
                    tint: status.sdCard == false ? .orange : nil)
            RowDivider(inset: RowDivider.iconRow)
            InfoRow(title: "Wi-Fi", icon: "wifi", value: Format.wifi(status.wifiSignal))
            RowDivider(inset: RowDivider.iconRow)
            Toggle(isOn: Binding(
                get: { status.timelapse ?? false },
                set: { on in
                    model.perform(on ? "Timelapse on" : "Timelapse off", key: "camera") { try await $0.setCameraTimelapse(on: on) }
                }
            )) {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Timelapse")
                        // The printer starts or skips recording when a job
                        // begins, so a change mid-print counts from the next.
                        if status.jobActive {
                            Text("Changes apply from the next print").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                } icon: {
                    Image(systemName: "film").foregroundStyle(.secondary).frame(width: 22)
                }
                .labelStyle(RowLabelStyle())
            }
            .disabled(status.timelapse == nil || model.commandStates["camera"] == .sending)
            .panelRow()
        }
    }
}

/// "LIVE" over the camera picture: a still red dot and the word, on glass,
/// because it floats over content.
struct LiveBadge: View {
    @Environment(PrinterModel.self) private var model

    var body: some View {
        // The demo printer's picture is drawn, not filmed: say so.
        HStack(spacing: 5) {
            Circle().fill(model.isDemo ? .gray : .statusRed).frame(width: 6, height: 6)
            Text(model.isDemo ? "DEMO CAMERA" : "LIVE").font(.caption2.weight(.semibold))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .glassSurface(in: Capsule(), tint: .black.opacity(0.25))
        .accessibilityLabel(model.isDemo ? "Demo camera, simulated picture" : "Live")
    }
}

/// The latest camera frame on the dashboard, apart so only it redraws.
private struct DashboardCameraFrame: View {
    @Environment(PrinterModel.self) private var model
    var body: some View {
        if let image = model.cameraImage {
            Image(uiImage: image).resizable().scaledToFit()
        }
    }
}

extension DashboardView {
    /// A toolbar button's label: its icon, or a spinner while that command
    /// is being sent. The title stays for VoiceOver and the menu bar.
    @ViewBuilder
    func sending(_ title: String, icon: String) -> some View {
        if model.pending == title {
            Label {
                Text(title)
            } icon: {
                ProgressView().controlSize(.small)
            }
            .accessibilityValue("Sending")
        } else {
            Label(title, systemImage: icon)
        }
    }
}
