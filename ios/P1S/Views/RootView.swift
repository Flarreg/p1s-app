import GameController
import QuartzCore
import SwiftUI

struct RootView: View {
    @Environment(PrinterModel.self) private var model
    @Environment(Router.self) private var router
    @Environment(LibraryModel.self) private var library
    @AppStorage(PrefKey.theme) private var theme = AppTheme.dark
    @AppStorage(PrefKey.accent) private var accent = AccentChoice.blue
    @AppStorage(SettingKey.textSize) private var textSize = "system"
    @AppStorage(SettingKey.fontStyle) private var fontStyle = "default"
    @AppStorage(PrefKey.sidebarOrder) private var sidebarOrder = ""
    @AppStorage(PrefKey.sidebarHidden) private var sidebarHidden = ""
    @State private var dropTargeted = false
    /// Shown unless the person hides it with the sidebar button. CAD used to
    /// hide it by itself, but that animated the whole split view in and out
    /// on every visit (the slowest part of opening CAD and of leaving it),
    /// and Apple's guidelines advise against hiding the sidebar by default.
    @State private var columns = NavigationSplitViewVisibility.automatic
    /// True for a moment after leaving CAD; see `detailColumn`.
    @State private var afterCAD = false
    // This view reads no printer status on purpose: the printer sends a new
    // report about once a second while printing, and anything that reads
    // `model.status` here would make the whole split view re-run its body
    // each time. The badges and the keep-awake switch live in small views
    // of their own, so only they redraw.

    private var sections: [Router.Section] {
        Router.Section.visible(order: sidebarOrder, hidden: sidebarHidden)
    }

    /// The screen beside the sidebar: one navigation stack showing the
    /// current screen. Round 8 kept the last 3 screens built in a ZStack,
    /// but each hidden stack still pushed its title and toolbar to the one
    /// bar of the split view's detail column; the bar re-measured them in a
    /// loop (main thread 100% busy, wrong titles), so only one is built.
    private var detailColumn: some View {
        NavigationStack {
            Group {
                if afterCAD, let section = router.section, section != .cad {
                    // One frame of just the title on a plain page, with no
                    // scroll view under it, so the bar settles on the large
                    // title before the screen's own scroll view is laid out.
                    Color.clear
                        .screenBackground()
                        .navigationTitle(section == .history ? "Print queue" : section.title)
                } else {
                    detail(for: router.section ?? .dashboard)
                }
            }
                // Every top-level screen opens with the same large title,
                // on a cold launch as much as after a switch.
                .navigationBarTitleDisplayMode(.large)
                // History is a tab of the Print queue screen: the same
                // identity, so picking it doesn't build that screen twice
                // (once as History, again when it becomes the queue).
                .id(router.section == .history ? .queue : router.section)
                .onAppear {
                    // The next turn of the run loop is after the first
                    // layout, close to the first frame.
                    guard Perf.enabled else { return }
                    let key = "screen.\((router.section ?? .dashboard).rawValue)"
                    let since = router.sectionChangedAt
                    Task { @MainActor in
                        let ms = (CACurrentMediaTime() - since) * 1000
                        if since > 0, ms < 5000 { Perf.shared.add(key, ms) }
                    }
                }
        }
        // CAD uses a small title for room. The split view keeps one bar for
        // the detail column, and the screen after CAD was laid out under
        // CAD's small bar: its scroll view started where a small bar ends,
        // which reads as scrolled, so the large title stayed collapsed
        // (TitleTests: bar 54 pt instead of 106 on five screens). A new
        // stack identity didn't help, since the bar itself is the split
        // view's. So leaving CAD shows the title alone for one frame first.
        .onChange(of: router.section) { old, new in
            guard old == .cad, new != .cad else { return }
            afterCAD = true
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(50))
                afterCAD = false
            }
        }
        // No fade between screens, as in Settings and Files: a fade keeps
        // the old screen drawing while the new one is built, and stuttered
        // on a busy first frame.
    }

    /// The screens with what sits over them: the palette, banners, the
    /// Playground, sheets and the file picker. Apart from the body so the
    /// compiler can check each part in reasonable time.
    private var presented: some View {
        @Bindable var router = router
        return Group {
            if model.isConfigured {
                NavigationSplitView(columnVisibility: $columns) {
                    SidebarColumn()
                } detail: {
                    detailColumn
                }
            } else {
                NavigationStack {
                    SetupView(isFirstRun: true)
                }
                .transition(.opacity)
            }
        }
        .animation(.dsSpring, value: model.isConfigured)
        .overlay(alignment: .bottomTrailing) {
            if Perf.enabled { PerfProbe() }
        }
        .task {
            // Build the 3D view's GPU programs once things have settled.
            try? await Task.sleep(for: .seconds(2))
            ViewerWarmup.run()
        }
        .onAppear {
            guard Perf.enabled else { return }
            Task { @MainActor in if let ms = Perf.sinceProcessStart() { Perf.shared.add("launch", ms) } }
            Perf.shared.measureIdle()
        }
        .task { await selfTour() }
        .background {
            // Builds a few screens once, hidden, while the app is idle after
            // launch, so their first real visit has less to set up.
            ScreenPrewarm(sections: [.controls, .device, .queue, .settings, .cad]) { detail(for: $0) }
        }
        .task {
            guard !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
            try? await Task.sleep(for: .seconds(1.5))
            await library.prefetchThumbnails()
        }
        .task { await applyTestConditions() }
        .overlay(alignment: .top) {
            if router.showPalette && model.isConfigured {
                ZStack(alignment: .top) {
                    // Dim enough that the palette reads as on top, as
                    // Spotlight's does.
                    Color.black.opacity(0.35)
                        .ignoresSafeArea()
                        .onTapGesture { withAnimation(.dsPop) { router.showPalette = false } }
                        .accessibilityHidden(true)
                    CommandPalette()
                        .padding(.top, 40)
                        // A gap above the keyboard, so the list ends on a
                        // rounded edge rather than running into the keys.
                        .padding(.bottom, 16)
                }
                .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
            }
        }
        .overlay(alignment: .top) { BannerView() }
        .fullScreenCover(isPresented: $router.showPlayground) { PlaygroundView().followsAppTheme() }
        .sheet(isPresented: $router.showSkipParts) {
            SkipPartsView()
        }
        // Open File: a sliced 3MF goes straight to the print settings; any
        // other model goes to Explore to be converted and sliced.
        .fileImporter(isPresented: $router.showOpenFile, allowedContentTypes: ModelFiles.importTypes) { result in
            guard case .success(let url) = result else { return }
            let name = url.lastPathComponent
            Task {
                // A big file from iCloud takes a while; read it off the main thread.
                let read = await Task.detached(priority: .userInitiated) { Result { try ModelFiles.read(url) } }.value
                switch read {
                case .success(let data):
                    Diagnostics.shared.note("Open File: \(name), \(data.count) bytes")
                    if ModelFiles.isSliced(data, name: name) {
                        router.incomingData = .init(data: data, name: name)
                        router.section = .print
                    } else {
                        ModelFiles.open(data, name: name, router: router)
                    }
                case .failure(let error):
                    model.show(text: "Couldn't read \(name): \(describe(error))", isError: true)
                }
            }
        }
    }

    var body: some View {
        let _ = Perf.shared.markOnce("launch.rootBody")
        let _ = Perf.shared.count("root.body")
        @Bindable var router = router
        presented
        .tint(accent.color)
        // UIKit parts (sheets, alerts, menus, toolbar buttons) take the
        // window's tint, not SwiftUI's, so set both.
        .onChange(of: accent, initial: true) { _, new in
            let tint = UIColor(new.color)
            for scene in UIApplication.shared.connectedScenes {
                for window in (scene as? UIWindowScene)?.windows ?? [] { window.tintColor = tint }
            }
        }
        .preferredColorScheme(theme.colorScheme)
        // Set the theme on the window too: sheets, full-screen pages, menus
        // and bar titles that are already open then switch at once, instead
        // of keeping the old look until they're opened again.
        .onChange(of: theme, initial: true) { _, new in
            let style: UIUserInterfaceStyle = switch new {
            case .system: .unspecified
            case .light: .light
            case .dark: .dark
            }
            for scene in UIApplication.shared.connectedScenes {
                for window in (scene as? UIWindowScene)?.windows ?? [] where window.overrideUserInterfaceStyle != style {
                    window.overrideUserInterfaceStyle = style
                }
            }
        }
        .modifier(TextSizeChoice(choice: textSize))
        .fontDesign(fontStyle == "rounded" ? .rounded : nil)
        // Appearance changes blend in rather than jump.
        .animation(.easeInOut(duration: 0.25), value: accent)
        .animation(.easeInOut(duration: 0.25), value: textSize)
        .animation(.easeInOut(duration: 0.25), value: fontStyle)
        .background { KeepAwakeController() }
        .background { WatchAlertPresenter() }
        .background { PrintGatePresenter() }
        .background { CriticalAlertPresenter() }
        // Drop a model file from Files or another app in Split View onto any
        // screen. A sliced 3MF opens on Print a file; anything else is
        // converted and sliced on Explore.
        .dropDestination(for: URL.self) { urls, _ in
            guard model.isConfigured,
                  let url = urls.first(where: { ModelFiles.isModelFile($0.lastPathComponent) }) ?? urls.first
            else { return false }
            // Read it now: a dropped file can be a temporary copy that the
            // system removes once this handler returns.
            guard let data = try? ModelFiles.read(url) else {
                model.show(text: "Couldn't read \(url.lastPathComponent)", isError: true)
                return false
            }
            ModelFiles.open(data, name: url.lastPathComponent, router: router)
            return true
        } isTargeted: { dropTargeted = $0 }
        .overlay {
            if dropTargeted {
                DS.card
                    .strokeBorder(Color.appAccent, style: StrokeStyle(lineWidth: 3, dash: [10, 6]))
                    .padding(8)
                    .overlay {
                        Label("Drop to print", systemImage: "square.and.arrow.down")
                            .font(.title3.weight(.semibold))
                            .padding(.horizontal, 20).padding(.vertical, 12)
                            .glassSurface(in: Capsule())
                    }
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .animation(.dsPop, value: dropTargeted)
        .onChange(of: sections) { _, now in
            // A section hidden in Settings can't stay on screen.
            if let current = router.section, ![.history, .print, .settings].contains(current), !now.contains(current) {
                router.section = .dashboard
            }
        }
        .onChange(of: router.section, initial: true) { _, section in
            Diagnostics.shared.note("Screen: \(section?.rawValue ?? "none")")
            // History is a tab of Print queue, so its sidebar row stays selected.
            if section == .history {
                router.printsTab = .history
                router.section = .queue
            }
        }
    }

    /// Speed tests only (-UITestSelfTour): the app switches screens by
    /// itself, twice round, then opens the first library model twice, while
    /// the test runner sleeps. The frame timings then show the app's own
    /// cost, without the runner's taps and element lookups on the main
    /// thread. Tags start with self1. (first visit) and self2. (second).
    private func selfTour() async {
        guard Perf.enabled, ProcessInfo.processInfo.arguments.contains("-UITestSelfTour") else { return }
        try? await Task.sleep(for: .seconds(6))
        let order: [Router.Section] = [.camera, .controls, .device, .explore, .library, .cad, .queue, .files, .settings, .dashboard]
        // A third time round after the opens, so a profiler that attaches
        // late still sees screen changes.
        for pass in 1...2 {
            Router.watchPrefix = "self\(pass)."
            for section in order {
                router.section = section
                try? await Task.sleep(for: .seconds(1.6))
            }
        }
        Router.watchPrefix = ""
        router.section = .library
        try? await Task.sleep(for: .seconds(2))
        for pass in 1...2 {
            FrameWatch.watch("self\(pass).open", seconds: 1.5)
            router.openModelID = Router.firstModel
            try? await Task.sleep(for: .seconds(3))
            router.closeModel = true
            try? await Task.sleep(for: .seconds(1.5))
        }
        Router.watchPrefix = "self3."
        for section in order {
            router.section = section
            try? await Task.sleep(for: .seconds(1.6))
        }
        Router.watchPrefix = ""
    }

    /// UI tests only (-UITestDemoConditions noSdCard,fatalError): once the
    /// demo printer is up, put it in the named states so the alert screens
    /// can be photographed.
    private func applyTestConditions() async {
        let args = ProcessInfo.processInfo.arguments
        // UI tests only (-UITestOpen settings|playground|palette): start on
        // a screen the tour can't reach reliably by tapping.
        if let i = args.firstIndex(of: "-UITestOpen"), i + 1 < args.count {
            try? await Task.sleep(for: .seconds(1))
            switch args[i + 1] {
            case "playground": router.showPlayground = true
            case "palette": router.showPalette = true
            default: if let section = Router.Section(rawValue: args[i + 1]) { router.section = section }
            }
        }
        guard let i = args.firstIndex(of: "-UITestDemoConditions"), i + 1 < args.count else { return }
        let names = args[i + 1].split(separator: ",").map(String.init)
        for _ in 0..<60 {
            if model.isConnected, model.isDemo { break }
            try? await Task.sleep(for: .milliseconds(500))
        }
        // UI tests only (-UITestConditionsDelay seconds): wait before
        // setting them, so a test can open a sheet first.
        if let d = args.firstIndex(of: "-UITestConditionsDelay"), d + 1 < args.count, let s = Double(args[d + 1]) {
            try? await Task.sleep(for: .seconds(s))
        }
        for name in names {
            let condition: DemoCondition? = switch name {
            case "noSdCard": .noSdCard
            case "amsWet": .amsWet
            case "amsDamp": .amsDamp
            case "hotendFanStopped": .hotendFanStopped
            case "fatalError": .fatalError
            default: nil
            }
            if let condition { try? setDemoCondition(condition: condition, on: true) }
        }
    }

    @ViewBuilder
    private func detail(for section: Router.Section) -> some View {
        switch section {
        case .dashboard: DashboardView()
        case .camera: ShellFirst(key: "camera", title: "Camera") { CameraView() }
        case .print: PrintView()
        case .explore: ExploreView()
        case .cad: ShellFirst(key: "cad", title: CadStore.shared.doc.name) { CadView() }
        case .library: LibraryView()
        case .queue, .history: ShellFirst(key: "queue", title: "Print queue") { PrintsView() }
        case .files: FilesView()
        case .controls: ShellFirst(key: "controls", title: "Controls") { ControlsView() }
        case .device: DeviceView()
        case .settings: SettingsView()
        }
    }
}

/// Print queue and History, one sidebar row with a tab for each, the way
/// the App Store keeps purchases and updates together.
private struct PrintsView: View {
    @Environment(Router.self) private var router

    var body: some View {
        @Bindable var router = router
        Group {
            switch router.printsTab {
            case .queue: QueueView()
            case .history: HistoryView()
            }
        }
        // The same large title whether the queue is empty or not.
        .navigationBarTitleDisplayMode(.large)
        // At the trailing end of the bar, so the page keeps its title like
        // every other screen.
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Picker("Show", selection: $router.printsTab) {
                    ForEach(Router.PrintsTab.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 260)
            }
        }
    }
}

/// One sidebar item, with a live count beside it: print progress on
/// Dashboard, prints waiting on Print queue. Observation tracks only the
/// properties a body actually reads, so only the Dashboard row redraws on a
/// status report and only the queue row when the queue changes.
private struct SidebarRow: View {
    let section: Router.Section
    @Environment(PrinterModel.self) private var model
    @Environment(LibraryModel.self) private var library
    @AppStorage(SettingKey.sidebarBadges) private var showBadges = true

    // The row looks the same whether or not it's the screen shown: the
    // list's own selection marks it (the grey pill, blue text and icon).
    // It used to restyle itself too (bold text, blue icon, a bounce) at the
    // moment of the tap; the list then sometimes redrew the row without its
    // selection, so the pill went missing at random (TitleTests).
    var body: some View {
        NavigationLink(value: section) {
            Label {
                HStack {
                    Text(section.title)
                    if section == .device && showBadges { AlertBadge() }
                }
            } icon: {
                Image(systemName: section.icon)
            }
        }
        .badge(showBadges ? badge : nil)
        // The system's own selection marks the row. A custom fill under it
        // made the list draw a blue focus box on top when a keyboard moved
        // focus, so there's none.
        .accessibilityIdentifier("sidebar.\(section.rawValue)")
        // No fade on the highlight: it ran in the same frames the new screen
        // was being built in, so it stuttered. It moves at once, as in the
        // system's own sidebars; the icon's bounce is the tap's feedback.
    }

    private var badge: Text? {
        switch section {
        case .dashboard:
            // From the menu facts, which change only when the percentage
            // does, not with every report from the printer.
            guard let percent = model.menuFacts.percent else { return nil }
            return Text("\(percent)%").monospacedDigit()
        case .queue:
            let waiting = library.queue.filter { $0.state == .waiting }.count
            return waiting > 0 ? Text("\(waiting)") : nil
        default:
            return nil
        }
    }
}

/// How many things need attention, coloured by the worst: yellow when
/// something is due soon, orange when it should be sorted before printing,
/// red when printing is held. Meant to be noticed, so it's a filled pill
/// rather than the sidebar's grey count.
struct AlertBadge: View {
    @Environment(PrinterModel.self) private var model

    var body: some View {
        let alerts = AlertCenter.shared.current
        if let worst = alerts.first?.level {
            Spacer(minLength: 4)
            HStack(spacing: 3) {
                Image(systemName: worst == .critical ? "exclamationmark.octagon.fill" : "exclamationmark.triangle.fill")
                    .font(.caption2.weight(.bold))
                Text("\(alerts.count)").font(.caption.weight(.bold)).monospacedDigit()
            }
            .foregroundStyle(worst == .minor && SettingsRegistry.string(SettingKey.alertColors) != "safe" ? Color.black : Color.white)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Self.color(worst), in: Capsule())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Self.label(worst, count: alerts.count))
        }
    }

    static func color(_ level: AlertLevel) -> Color {
        // Settings › Appearance › Alert colours: blue, orange and purple
        // stay apart for the common kinds of colour blindness.
        let safe = SettingsRegistry.string(SettingKey.alertColors) == "safe"
        switch level {
        case .minor: return safe ? .blue : .yellow
        case .serious: return .statusOrange
        case .critical: return safe ? .purple : .statusRed
        }
    }

    /// The same mark for a level everywhere it's listed.
    static func icon(_ level: AlertLevel) -> String {
        switch level {
        case .minor: "info.circle.fill"
        case .serious: "exclamationmark.triangle.fill"
        case .critical: "exclamationmark.octagon.fill"
        }
    }

    static func label(_ level: AlertLevel, count: Int) -> String {
        let things = count == 1 ? "1 thing needs" : "\(count) things need"
        switch level {
        case .minor: return "\(things) attention soon"
        case .serious: return "\(things) attention before you print"
        case .critical: return "\(things) fixing. Printing takes three confirmations until then."
        }
    }
}

/// Keeps the screen on while printing, or always, as chosen in Settings.
/// A zero-size view so that only it redraws when the job starts or stops.
private struct KeepAwakeController: View {
    @Environment(PrinterModel.self) private var model
    @AppStorage(PrefKey.keepAwake) private var keepAwake = KeepAwake.whilePrinting

    private var screenStaysOn: Bool {
        switch keepAwake {
        case .never: false
        case .always: true
        case .whilePrinting: model.status?.jobActive ?? false
        }
    }

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .onChange(of: screenStaysOn, initial: true) { _, on in
                UIApplication.shared.isIdleTimerDisabled = on
            }
    }
}

/// Connection state at the bottom of the sidebar, with the fix for each failure.
/// Settings, as a gear beside the connection status rather than a sidebar
/// row: it's opened now and then, not all day. ⌘, opens it too.
private struct SettingsGear: View {
    @Environment(Router.self) private var router

    var body: some View {
        let open = router.section == .settings
        Button {
            router.section = .settings
        } label: {
            Image(systemName: open ? "gearshape.fill" : "gearshape")
                .font(.body.weight(.medium))
                .tapBounce(open)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(open ? Color.appAccent : Color.secondary)
        .accessibilityLabel("Settings")
        .accessibilityIdentifier("settings.gear")
        .accessibilityAddTraits(open ? .isSelected : [])
        .help("Settings (⌘,)")
    }
}

struct ConnectionFooter: View {
    @Environment(PrinterModel.self) private var model
    @Environment(Router.self) private var router
    @State private var confirmTrust = false

    var body: some View {
        let _ = Perf.shared.count("footer.body")
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                // Pulses only while connecting: a steady dot means connected, and a
                // ring looping all day would keep redrawing the sidebar.
                PulsingDot(color: color, active: isLive && !model.isConnected, size: 8)
                // On the demo printer the line says so, instead of a badge
                // squeezed in beside it.
                Text(model.isDemo && model.isConnected ? "Demo printer" : Format.connection(model.connection))
                    .font(.subheadline.weight(.medium))
                    .oneLineOrWrap(shrinkingTo: 0.85)
                    .layoutPriority(1)
                    .contentTransition(.interpolate)
                Spacer(minLength: 0)
                SettingsGear()
            }
            switch model.connection {
            case .wrongAccessCode:
                Text("Check the access code on the printer screen under Settings › WLAN. It can change after a firmware update.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Change the access code") { router.openSettings(.printer) }
                    .font(.caption.weight(.semibold))
            case .certificateChanged:
                Text("The printer presented a different security certificate. If you reset or replaced it, trust it again.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Trust the printer again…") { confirmTrust = true }
                    .font(.caption.weight(.semibold))
                    .confirmationDialog("Trust the new certificate?", isPresented: $confirmTrust, titleVisibility: .visible) {
                        Button("Trust it") { model.forgetCertificate() }
                    } message: {
                        Text(CertificateTrust.message)
                    }
            case .reconnecting(let reason, _):
                Text(reason).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            case .connected:
                // A link can look open while the printer has gone quiet. Checked
                // every 5 s: the warning starts at 20 s, so a faster tick only
                // wakes the CPU.
                TimelineView(.periodic(from: .now, by: 5)) { _ in
                    if let age = model.secondsSinceUpdate(), age >= 20 {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("No update for \(age) s. The status may be out of date.")
                                .font(.caption).foregroundStyle(.statusOrange)
                            Button("Check now") { model.wake() }.font(.caption.weight(.semibold))
                        }
                    }
                }
            case .closed:
                Button("Connect") { model.reconnect() }.font(.caption.weight(.semibold))
            default:
                EmptyView()
            }
        }
        // Plain text at the foot of the sidebar, like the storage line in
        // Files: no box, the dot is the only colour.
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 4)
        .animation(.dsSpring, value: Format.connection(model.connection))
    }

    /// Connected or trying to connect: the dot pulses.
    private var isLive: Bool {
        switch model.connection {
        case .connected, .connecting, .reconnecting: true
        default: false
        }
    }

    private var color: Color {
        switch model.connection {
        case .connected: .statusGreen
        case .connecting, .reconnecting: .statusOrange
        case .wrongAccessCode, .certificateChanged: .statusRed
        case .closed: .gray
        }
    }
}

struct BannerView: View {
    @Environment(PrinterModel.self) private var model

    var body: some View {
        ZStack {
            if let banner = model.banner {
                HStack(spacing: 14) {
                    Label {
                        Text(banner.text).lineLimit(3)
                    } icon: {
                        Image(systemName: banner.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .foregroundStyle(banner.isError ? Color.statusRed : Color.statusGreen)
                    }
                    if banner.canUndo, let history = banner.undo {
                        Button("Undo") {
                            history.undo()
                            model.banner = nil
                        }
                        .fontWeight(.semibold)
                        .accessibilityHint("Puts back what you just changed")
                    }
                }
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 16).padding(.vertical, 12)
                .glassSurface(in: Capsule(), tint: banner.isError ? Color.statusRed.opacity(0.3) : nil)
                .padding(.top, 8)
                .padding(.horizontal)
                .id(banner.id)
                .dsTransition(.move(edge: .top).combined(with: .opacity))
                .onTapGesture { model.banner = nil }
                .accessibilityAddTraits(.isStaticText)
                .dsHaptic(banner.isError ? .error : .success, trigger: banner.id)
            }
        }
        .animation(.dsPop, value: model.banner?.id)
    }
}

/// Settings › Appearance › Text size. Automatic leaves iPadOS in charge.
private struct TextSizeChoice: ViewModifier {
    let choice: String

    func body(content: Content) -> some View {
        switch choice {
        case "small": content.dynamicTypeSize(.small)
        case "large": content.dynamicTypeSize(.xLarge)
        case "xlarge": content.dynamicTypeSize(.xxxLarge)
        default: content
        }
    }
}

/// Looks like a search field and opens the search over everything:
/// screens, settings, printer commands and saved models.
private struct SidebarSearchField: View {
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                Text("Search").foregroundStyle(.secondary)
                Spacer(minLength: 0)
                // The shortcut means something only with a keyboard, and
                // tertiary grey was under 3:1.
                if GCKeyboard.coalesced != nil {
                    Text("⌘K").font(.caption.monospaced()).foregroundStyle(.secondary)
                }
            }
            .font(.body)
            .padding(.horizontal, 10)
            .frame(height: 36)
            .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.pressable)
        .accessibilityLabel("Search everything")
        .accessibilityIdentifier("sidebar.search")
        .accessibilityHint("Screens, settings, printer commands and saved models.")
    }
}

/// The sidebar column, as a view of its own: RootView's body re-runs when
/// anything it reads changes (sheets, banners, the palette), and as a
/// computed part of it the sidebar's List was rebuilt and re-diffed every
/// time (15 to 171 ms per screen switch in Profile 2). On its own it redraws
/// only when what it reads changes.
private struct SidebarColumn: View {
    @Environment(PrinterModel.self) private var model
    @Environment(Router.self) private var router
    @AppStorage(PrefKey.sidebarOrder) private var sidebarOrder = ""
    @AppStorage(PrefKey.sidebarHidden) private var sidebarHidden = ""
    @AppStorage("pref.sidebar.collapsed") private var collapsedRaw = ""
    /// The list's own selection, kept in step with the router. Separate so
    /// it can be set again once the list is on screen: the start screen,
    /// chosen before the list existed, wasn't drawn as selected.
    @State private var listSelection: Router.Section?

    private func expanded(_ group: Router.Section.Group) -> Binding<Bool> {
        Binding {
            !collapsedRaw.split(separator: ",").contains(Substring(group.title)) || router.section?.group == group
        } set: { open in
            var set = Set(collapsedRaw.split(separator: ",").map(String.init))
            if open { set.remove(group.title) } else { set.insert(group.title) }
            collapsedRaw = set.sorted().joined(separator: ",")
        }
    }


    private var sections: [Router.Section] {
        Router.Section.visible(order: sidebarOrder, hidden: sidebarHidden)
    }

    var body: some View {
        @Bindable var router = router
        return ScrollViewReader { proxy in
            List(selection: $listSelection) {
                // At the top of the list, like a chat app's search
                // field, and part of it, so a pull moves it with the rows.
                SidebarSearchField { withAnimation(.dsPop) { router.showPalette = true } }
                    .listRowInsets(EdgeInsets(top: 0, leading: 12, bottom: 6, trailing: 12))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                ForEach(Router.Section.Group.allCases, id: \.self) { group in
                    let rows = sections.filter { $0.group == group }
                    if !rows.isEmpty {
                        // Collapsible, as in Files and Mail; a collapsed
                        // group stays open while one of its screens shows.
                        Section(isExpanded: expanded(group)) {
                            ForEach(rows) { SidebarRow(section: $0) }
                            // The Playground opens over the app, so it's a
                            // button rather than a screen of its own.
                            if group == .printer {
                                Button { router.showPlayground = true } label: {
                                    Label("Playground", systemImage: "paintbrush.pointed")
                                        .foregroundStyle(.primary)
                                        .tapBounce(router.showPlayground)
                                }
                                .accessibilityIdentifier("sidebar.playground")
                            }
                        } header: {
                            Text(group.title)
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            // Tighter gaps between groups, so every row fits in
            // landscape without scrolling.
            .listSectionSpacing(.compact)
            .environment(\.defaultMinListRowHeight, 40)
            // Room under the last row for the footer, which the
            // sidebar list doesn't always leave on its own.
            .contentMargins(.bottom, 64, for: .scrollContent)
            .crispEdges([.top, .bottom])
            // A screen opened another way (search, a shortcut) brings
            // its row into view, so the selected row is never hidden
            // under the footer.
            .onChange(of: router.section) { _, section in
                guard let section else { return }
                // No animation: it ran in the same frames as building the
                // new screen. A tapped row is already on screen anyway; this
                // matters for a jump from search or a shortcut.
                proxy.scrollTo(section.id)
            }
            }
            .onAppear { Perf.shared.markOnce("launch.sidebarAppear") }
            // A tap in the list moves the app; the app moving (search, a
            // shortcut, a button, History's tab) moves the list.
            .onChange(of: listSelection) { _, new in
                if let new, new != router.section { router.section = new }
            }
            .onChange(of: router.section, initial: true) { _, section in
                if listSelection != section { listSelection = section }
            }
            .task {
                // The start screen was set before the list had any rows, and
                // a selection made then isn't drawn. Once the rows are laid
                // out, clear it and set it again so the row shows selected.
                try? await Task.sleep(for: .milliseconds(400))
                let start = router.section
                listSelection = nil
                try? await Task.sleep(for: .milliseconds(50))
                if listSelection == nil { listSelection = start ?? router.section }
            }
            // The selected row already shows where you are; the
            // keyboard focus box on top of it only doubled the outline.
            .focusEffectDisabled()
            .navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 300)
            .dsHaptic(.selection, trigger: router.section)
            .navigationTitle(model.settings.map(\.name).flatMap { $0.isEmpty ? nil : $0 } ?? "P1S")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        router.showOpenFile = true
                    } label: {
                        Image(systemName: "doc.badge.plus")
                            .foregroundStyle(.primary)
                            .tapBounce(router.showOpenFile)
                    }
                    .accessibilityLabel("Open a model file")
                    .help("Open a model file to print it (⇧⌘O)")
                }
            }
            // A solid bar, so rows scrolling under the footer don't
            // show through its text.
            .safeAreaInset(edge: .bottom) {
                ConnectionFooter()
                    .padding(.leading, 16)
                    .padding(.trailing, 8)
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.bar)
                    .overlay(alignment: .top) { Divider() }
            }
            // The keyboard covers the footer rather than lifting it
            // over the list.
            .ignoresSafeArea(.keyboard, edges: .bottom)
    }

}

/// Puts each listed screen on screen for a moment, invisible, a couple of
/// seconds after launch, then removes it: the first visit then finds its
/// view types, fonts and symbols already loaded. Only screens with no side
/// effects on appearing (no camera stream, no printer requests, nothing
/// that takes a pending file or model from the router) are listed. CAD makes
/// its 3D view and opens the last design, which it would do on its first
/// visit anyway.
private struct ScreenPrewarm<Content: View>: View {
    let sections: [Router.Section]
    @ViewBuilder let content: (Router.Section) -> Content
    @State private var current: Router.Section?
    @State private var done = false

    var body: some View {
        Group {
            if let current {
                content(current)
                    .frame(width: 400, height: 600)
                    .opacity(0.001)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .frame(width: 0, height: 0)
        .clipped()
        .task {
            guard !done, !ProcessInfo.processInfo.isLowPowerModeEnabled,
                  !ProcessInfo.processInfo.arguments.contains("-UITestNoScreenPrewarm") else { return }
            try? await Task.sleep(for: .seconds(2))
            for section in sections {
                current = section
                try? await Task.sleep(for: .milliseconds(350))
            }
            current = nil
            done = true
        }
    }
}


/// For the screens that took longest to build: the tap draws the screen's
/// title and background at once, and the controls are built on the next
/// frames, so the sidebar answers straight away instead of freezing while
/// everything is made.
/// Screens built once this run: going back to one skips its shell, so it
/// doesn't blink in a second time (the detail column is rebuilt on every
/// switch, which reset the shell's own state). Outside `ShellFirst` because
/// a generic type can't hold a static stored property.
private enum BuiltScreens {
    /// Only touched from views, on the main thread.
    nonisolated(unsafe) static var keys: Set<String> = []
}

private struct ShellFirst<Content: View>: View {
    /// Read only while the shell shows, so CAD's document name doesn't
    /// redraw the whole window when it changes.
    let title: () -> String?
    @ViewBuilder let content: () -> Content
    private let key: String
    @State private var ready: Bool

    init(key: String, title: @escaping @autoclosure () -> String?, @ViewBuilder content: @escaping () -> Content) {
        self.key = key
        self.title = title
        self.content = content
        _ready = State(initialValue: BuiltScreens.keys.contains(key))
    }

    var body: some View {
        Group {
            if ready {
                content()
            } else if let title = title() {
                Color.clear
                    .screenBackground()
                    .navigationTitle(title)
            } else {
                Color(uiColor: .systemBackground).ignoresSafeArea()
            }
        }
        .task {
            guard !ready else { return }
            // About one frame, so the shell is drawn before the build.
            try? await Task.sleep(for: .milliseconds(20))
            ready = true
            BuiltScreens.keys.insert(key)
        }
    }
}


private struct ScreenActiveKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    /// False for a screen kept built but hidden behind the current one.
    /// Screens stop work nobody sees (the camera) and refresh on return.
    var screenActive: Bool {
        get { self[ScreenActiveKey.self] }
        set { self[ScreenActiveKey.self] = newValue }
    }
}


/// What trusting a changed certificate means, said the same way wherever
/// it's offered.
enum CertificateTrust {
    static let message = "Only do this if you reset or replaced the printer, or just updated its firmware. If you didn't, another device on your network may be pretending to be the printer."
}
