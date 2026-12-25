import SwiftUI

// Settings, laid out like iPadOS Settings: a searchable list of pages with
// coloured icons, each page a grouped form. Every control here is stored in
// UserDefaults (see Preferences.swift) and read by the screen it changes.

struct SettingsView: View {
    @Environment(PrinterModel.self) private var model
    @Environment(Router.self) private var router
    @State private var search = SmartSearchState()
    /// A page opened from the command palette.
    @State private var opened: SettingsPage?

    var body: some View {
        Form {
            if search.isEmpty {
                Section {
                    PrinterHeader()
                }
                // A short list of groups, as in iPadOS Settings; each opens
                // its own list of pages, and search below finds any setting.
                Section {
                    ForEach(SettingsGroup.allCases) { group in
                        NavigationLink(value: group) {
                            Label { Text(group.title) } icon: { SettingsIcon(systemName: group.icon, color: group.color) }
                        }
                        .accessibilityIdentifier("settings.group.\(group.rawValue)")
                    }
                    row(.about)
                }
            } else {
                let found = SettingsSearch.run(search)
                if found.pages.isEmpty && found.settings.isEmpty {
                    ContentUnavailableView.search(text: search.text)
                } else {
                    if !found.pages.isEmpty {
                        Section("Pages") { ForEach(found.pages) { row($0) } }
                    }
                    // Matching settings, changeable right here, grouped by
                    // the page they live on: a few each, the rest behind
                    // the page link.
                    ForEach(found.settingPages, id: \.self) { page in
                        let defs = found.settings.filter { $0.page == page }
                        Section {
                            ForEach(defs.prefix(4)) { SettingRow(def: $0) }
                            if defs.count > 4 {
                                NavigationLink("\(defs.count - 4) more in \(page.title)", value: page)
                            }
                        } header: {
                            Text(page.title)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .listSectionSpacing(28)
        .screenBackground()
        .navigationTitle("Settings")
        .smartSearchable($search, keys: ["in"], values: ["in": SettingsPage.allCases.map(\.title)],
                         prompt: "Search settings")
        .navigationDestination(for: SettingsPage.self) { $0.destination }
        .navigationDestination(for: SettingsGroup.self) { groupPage($0) }
        .navigationDestination(item: $opened) { $0.destination }
        .onChange(of: router.settingsPage, initial: true) { _, page in
            guard let page else { return }
            router.settingsPage = nil
            opened = page
        }
    }

    /// One group's pages, in sections.
    private func groupPage(_ group: SettingsGroup) -> some View {
        Form {
            ForEach(Array(group.sections.enumerated()), id: \.offset) { _, section in
                Section {
                    ForEach(section.pages) { row($0) }
                    if group == .printer && section.title == nil {
                        NavigationLink { SavedPrintersView() } label: {
                            Label { Text("Saved printers") } icon: {
                                SettingsIcon(systemName: "printer.dotmatrix.filled.and.paper", color: .gray)
                            }
                        }
                        .accessibilityIdentifier("settings.page.saved")
                    }
                } header: {
                    if let title = section.title { Text(title) }
                }
            }
        }
        .formStyle(.grouped)
        .listSectionSpacing(28)
        .screenBackground()
        .navigationTitle(group.title)
    }

    private func row(_ page: SettingsPage) -> some View {
        NavigationLink(value: page) { SettingsRowLabel(page: page) }
            .accessibilityIdentifier("settings.page.\(page.rawValue)")
    }
}

/// The groups on the first page of Settings. Every page sits in one.
enum SettingsGroup: String, CaseIterable, Identifiable, Hashable {
    case printer, printing, appearance, advanced
    var id: String { rawValue }

    var title: String {
        switch self {
        case .printer: "Printer"
        case .printing: "Printing and filament"
        case .appearance: "Appearance and layout"
        case .advanced: "Advanced"
        }
    }

    var icon: String {
        switch self {
        // Not the printer picture: the header above already uses it.
        case .printer: "antenna.radiowaves.left.and.right"
        case .printing: "slider.horizontal.3"
        case .appearance: "paintbrush.fill"
        case .advanced: "gearshape.2.fill"
        }
    }

    var color: Color {
        switch self {
        case .printer: .statusGreen
        case .printing: .blue
        case .appearance: .indigo
        case .advanced: .gray
        }
    }

    var sections: [(title: String?, pages: [SettingsPage])] {
        switch self {
        case .printer:
            [(nil, [.printer, .demo]),
             // Alerts beside Warnings and safety, so everything about being
             // warned is in one place.
             ("On the printer", [.controls, .camera, .detection, .safety, .alerts])]
        case .printing:
            [(nil, [.printing, .filament]),
             ("Models and slicing", [.explore, .pcServer]),
             ("Records", [.history])]
        case .appearance:
            [(nil, [.appearance, .units]),
             ("Screens", [.sidebar, .dashboard, .library, .cad])]
        case .advanced:
            [(nil, [.performance, .shortcuts]),
             ("Data", [.storage, .diagnostics])]
        }
    }
}

/// The pages of Settings, with what search matches for each.
enum SettingsPage: String, CaseIterable, Identifiable, Hashable {
    case printer, demo, appearance, performance, sidebar, dashboard, units, shortcuts, printing, filament, controls, safety, camera, detection, pcServer, alerts, library, cad, history, explore, storage, diagnostics, about

    var id: String { rawValue }

    enum Category: CaseIterable {
        case general, printing, data
        var title: String {
            switch self {
            case .general: "General"
            case .printing: "Printing"
            case .data: "Data"
            }
        }
    }

    var category: Category {
        switch self {
        case .appearance, .performance, .sidebar, .dashboard, .units, .shortcuts, .library, .cad: .general
        case .printer, .demo, .printing, .filament, .controls, .safety, .camera, .detection, .pcServer, .alerts, .explore: .printing
        case .history, .storage, .diagnostics, .about: .data
        }
    }

    var title: String {
        switch self {
        case .printer: "Printer connection"
        case .demo: "Demo printer"
        case .appearance: "Appearance"
        case .performance: "Performance"
        case .sidebar: "Sidebar"
        case .dashboard: "Dashboard"
        case .units: "Units"
        case .shortcuts: "Keyboard shortcuts"
        case .printing: "Print defaults"
        case .filament: "Filament and cost"
        case .controls: "Controls"
        case .safety: "Warnings and safety"
        case .library: "Library"
        case .cad: "CAD"
        case .camera: "Camera"
        case .detection: "Failure detection"
        case .pcServer: "PC server"
        case .alerts: "Alerts and banners"
        case .history: "Print history"
        case .explore: "Explore and slicer"
        case .storage: "Storage"
        case .diagnostics: "Diagnostics"
        case .about: "About"
        }
    }

    var icon: String {
        switch self {
        case .printer: "printer.fill"
        case .demo: "printer.dotmatrix"
        case .appearance: "paintbrush.fill"
        case .performance: "speedometer"
        case .sidebar: "sidebar.left"
        case .dashboard: "square.grid.2x2.fill"
        case .units: "thermometer.medium"
        case .shortcuts: "keyboard.fill"
        case .printing: "slider.horizontal.3"
        case .filament: "scalemass.fill"
        case .controls: "dpad.fill"
        case .safety: "exclamationmark.shield.fill"
        case .library: "square.grid.3x3.fill"
        case .cad: "cube.fill"
        case .camera: "video.fill"
        case .detection: "exclamationmark.triangle.fill"
        case .pcServer: "desktopcomputer"
        case .alerts: "bell.badge.fill"
        case .history: "clock.arrow.circlepath"
        case .explore: "safari.fill"
        case .storage: "internaldrive.fill"
        case .diagnostics: "stethoscope"
        case .about: "info.circle.fill"
        }
    }

    var color: Color {
        switch self {
        case .printer: .statusGreen
        case .demo: .brown
        case .appearance: .blue
        case .performance: .yellow
        case .sidebar: .indigo
        case .dashboard: .teal
        case .units: .statusOrange
        case .shortcuts: .mint
        case .printing: .gray
        case .filament: .statusGreen
        case .controls: .blue
        case .safety: .statusRed
        case .library: .statusOrange
        case .cad: .purple
        case .camera: .pink
        case .detection: .statusOrange
        case .pcServer: .indigo
        case .alerts: .statusRed
        case .history: .purple
        case .explore: .cyan
        case .storage: Color(uiColor: .systemGray2)
        case .diagnostics: Color(uiColor: .systemGray3)
        case .about: Color(uiColor: .systemGray)
        }
    }

    /// Words a search should find this page by.
    var keywords: String {
        switch self {
        case .printer: "ip address host serial access code lan certificate ports"
        case .demo: "demo simulated pretend fake test try without printer runout fault offline pace"
        case .appearance: "theme dark light accent color color background glass liquid solid density compact motion animation haptics vibration"
        case .performance: "battery low power mode speed fast smooth glass transparency frame rate memory"
        case .sidebar: "start screen order hide show sections customize"
        case .dashboard: "conditions fans ams filament camera details keep screen awake on sleep"
        case .units: "celsius fahrenheit temperature degrees"
        case .shortcuts: "keys keyboard command hotkeys undo redo search palette"
        case .filament: "spool roll grams left remaining cost price money electricity purge flush waste multicolor multicolor"
        case .printing: "ams timelapse bed leveling flow calibration vibration layer inspection ask confirm"
        case .controls: "jog move nozzle toolhead speed step heater temperature warn extrude gcode console keyboard arrows"
        case .safety: "warning confirm ask alert maintenance critical hold block delete stop"
        case .library: "tiles grid size file type favorites favorites order"
        case .cad: "history tree sketch dimensions edges lines width"
        case .camera: "video live stream start automatically frame rate fps battery"
        case .detection: "failure spaghetti detached part pause alert watch sensitivity ai camera"
        case .pcServer: "pc computer arch linux server pair qr code offload slicing detection"
        case .history: "past prints log finished failed canceled success rate keep clear"
        case .alerts: "banner notification notify reminder finish done duration confirmation messages"
        case .explore: "thingiverse token slicer orca bambu studio server"
        case .storage: "cache thumbnails temporary files clear reset"
        case .diagnostics: "crash report log bug problem stopped quit share support"
        case .about: "version build liquid glass ipados"
        }
    }

    func matches(_ query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return true }
        return "\(title) \(keywords)".lowercased().contains(q)
    }

    @MainActor @ViewBuilder
    var destination: some View {
        switch self {
        case .printer: SetupView(isFirstRun: false)
        case .demo: DemoPrinterSettings()
        case .appearance: AppearanceSettings()
        case .performance: PerformanceSettings()
        case .sidebar: SidebarSettings()
        case .dashboard: DashboardSettings()
        case .units: UnitsSettings()
        case .shortcuts: ShortcutsSettings()
        case .printing: PrintingSettings()
        case .filament: FilamentSettings()
        case .controls, .safety, .library, .cad: RegistrySettingsPage(page: self)
        case .camera: CameraSettings()
        case .detection: FailureDetectionSettings()
        case .pcServer: PCServerSettings()
        case .alerts: AlertSettings()
        case .history: HistorySettings()
        case .explore: ExploreSettingsView(embedded: true)
        case .storage: StorageSettings()
        case .diagnostics: DiagnosticsSettings()
        case .about: AboutSettings()
        }
    }
}

// MARK: - Search

/// Finds pages and single settings, typos allowed, with `in: <page>`.
enum SettingsSearch {
    struct Found {
        var pages: [SettingsPage] = []
        var settings: [SettingDef] = []
        var settingPages: [SettingsPage] = []
    }

    static func run(_ search: SmartSearchState) -> Found {
        let query = search.query(keys: ["in"])
        let now = Int64(Date().timeIntervalSince1970)
        let pageItems = SettingsPage.allCases.map {
            SearchItem(id: "page:\($0.rawValue)", title: $0.title, keywords: [$0.keywords], section: $0.title,
                       facets: [], dateUnix: 0)
        }
        let settingItems = SettingsRegistry.all.map {
            SearchItem(id: $0.key, title: $0.title, keywords: [$0.info, $0.group] + $0.keywords, section: $0.page.title,
                       facets: [], dateUnix: 0)
        }
        let strict = !SettingsRegistry.bool(SettingKey.typoTolerance)
        func keep(_ hit: SearchHit, _ text: String) -> Bool {
            guard strict else { return true }
            return query.terms.allSatisfy { text.lowercased().contains($0) }
        }
        var found = Found()
        for hit in searchItems(query: query, items: pageItems, nowUnix: now) {
            guard let page = SettingsPage(rawValue: String(hit.id.dropFirst(5))), keep(hit, page.title + " " + page.keywords) else { continue }
            found.pages.append(page)
        }
        for hit in searchItems(query: query, items: settingItems, nowUnix: now) {
            guard let def = SettingsRegistry.def(hit.id), keep(hit, def.title + " " + def.info + " " + def.keywords.joined(separator: " ")) else { continue }
            found.settings.append(def)
            if !found.settingPages.contains(def.page) { found.settingPages.append(def.page) }
        }
        return found
    }
}

// MARK: - Building blocks

/// A white symbol on a coloured rounded square, as in iPadOS Settings.
struct SettingsIcon: View {
    let systemName: String
    let color: Color

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 29, height: 29)
            .background(color, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .accessibilityHidden(true)
    }
}

private struct SettingsRowLabel: View {
    let page: SettingsPage

    var body: some View {
        Label {
            Text(page.title)
        } icon: {
            SettingsIcon(systemName: page.icon, color: page.color)
        }
    }
}

/// The printer at the top of Settings, with its connection.
private struct PrinterHeader: View {
    @Environment(PrinterModel.self) private var model

    var body: some View {
        NavigationLink(value: SettingsPage.printer) {
            HStack(spacing: 12) {
                Image(systemName: "printer.fill")
                    .font(.system(size: 26, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 56, height: 56)
                    .background(Color.statusGreen, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(name).font(.title3.weight(.semibold))
                    }
                    HStack(spacing: 6) {
                        PulsingDot(color: model.isConnected ? .green : .statusOrange, size: 7)
                        Text(Format.connection(model.connection))
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    if model.isDemo {
                        Text("Simulated P1S on this iPad").font(.caption).foregroundStyle(.tertiary)
                    } else if let host = model.settings?.host, !host.isEmpty {
                        Text("Bambu Lab P1S · \(host)").font(.caption).foregroundStyle(.tertiary)
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }

    private var name: String {
        guard let n = model.settings?.name, !n.isEmpty else { return "P1S" }
        return n
    }
}

// MARK: - Saved printers

/// Every printer set up on this iPad: switch between them, add one, or
/// forget one. Each keeps its own access code and trusted certificate.
private struct SavedPrintersView: View {
    @Environment(PrinterModel.self) private var model
    @State private var printers = SettingsStore.savedPrinters()
    @State private var switching: PrinterSettings?
    @State private var forgetting: PrinterSettings?

    private var currentSerial: String? { model.isDemo ? nil : model.settings?.serial }

    var body: some View {
        if printers.isEmpty {
            // The same empty-state shape as Library and History: what it
            // is, and the one thing to do.
            ContentUnavailableView {
                Label("No printers saved yet", systemImage: "printer")
            } description: {
                Text("A printer is saved here when you connect to it, with its access code, so you can switch between printers later.")
            } actions: {
                NavigationLink("Add a printer") { SetupView(isFirstRun: false, addingNew: true) }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
            }
            .screenBackground()
            .navigationTitle("Saved printers")
            .onAppear { printers = SettingsStore.savedPrinters() }
        } else {
            list
        }
    }

    private var list: some View {
        Form {
            Section {
                ForEach(printers, id: \.serial) { p in
                    Button {
                        guard p.serial != currentSerial else { return }
                        switching = p
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(p.name.isEmpty ? "P1S" : p.name).foregroundStyle(.primary)
                                Text("\(p.host) · \(p.serial)").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if p.serial == currentSerial {
                                Text("Connected now").font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .swipeActions {
                        if p.serial != currentSerial {
                            Button("Forget", role: .destructive) { forgetting = p }
                        }
                    }
                }
            } footer: {
                Text("Tap one to switch to it. Swipe to forget a printer you don't use; the one connected now can be removed from Printer connection.")
            }
            Section {
                NavigationLink("Add a printer") { SetupView(isFirstRun: false, addingNew: true) }
            }
        }
        .formStyle(.grouped)
        .listSectionSpacing(28)
        .screenBackground()
        .navigationTitle("Saved printers")
        .onAppear { printers = SettingsStore.savedPrinters() }
        .confirmationDialog("Switch to \(switching?.name ?? "this printer")?", isPresented: Binding(
            get: { switching != nil }, set: { if !$0 { switching = nil } }), titleVisibility: .visible) {
            Button("Switch") {
                if let p = switching { model.switchPrinter(to: p) }
                switching = nil
            }
        } message: {
            Text(model.status?.jobActive == true
                 ? "The print on the current printer carries on; the app just stops watching it."
                 : "The app disconnects from the current printer and connects to this one.")
        }
        .confirmationDialog("Forget \(forgetting?.name ?? "this printer")?", isPresented: Binding(
            get: { forgetting != nil }, set: { if !$0 { forgetting = nil } }), titleVisibility: .visible) {
            Button("Forget", role: .destructive) {
                if let p = forgetting { SettingsStore.forget(serial: p.serial) }
                forgetting = nil
                printers = SettingsStore.savedPrinters()
            }
        } message: {
            Text("Its access code is deleted from this iPad. You can add it again any time.")
        }
    }
}

// MARK: - Demo printer

/// The simulated P1S: start or stop it, set its pace, and make things go
/// wrong on purpose to see how the app copes.
private struct DemoPrinterSettings: View {
    @Environment(PrinterModel.self) private var model
    @Environment(LibraryModel.self) private var library
    @AppStorage(PrefKey.demoPace) private var pace = "quick"
    @State private var starting = false

    var body: some View {
        Form {
            if model.isDemo {
                Section {
                    Picker("Pace", selection: $pace) {
                        Text("10× faster").tag("quick")
                        Text("Real time").tag("realTime")
                    }
                } footer: {
                    Text("At 10× the calibration cube takes about 2 minutes and the pen holder about 8. Real time matches what the slicer predicts.")
                }
                Section {
                    event("Run out of filament", "The slot in use empties and the print pauses. Resuming loads a fresh spool.", .filamentRunout)
                    event("Nozzle temperature fault", "The print pauses with the hotend error.", .nozzleTemperatureFault)
                    event("Heatbreak fan fault", "The print pauses because the heatbreak fan is too slow.", .heatbreakFanFault)
                    event("Finish the print now", "Skips to the end, as if the print had completed.", .finishNow)
                } header: {
                    Text("During a print")
                }
                Section {
                    event("Turn the print to spaghetti", "Strands spread over the plate. Only the camera shows it; failure detection should raise an alert within half a minute.", .spaghetti)
                    event("Knock the part loose", "The part tips over and slides. Only the camera shows it.", .partLoose)
                } header: {
                    Text("Try failure detection")
                } footer: {
                    Text("Start a demo print first. The print keeps going, as a real printer would, until you or detection pause it.")
                }
                Section {
                    event("Go offline for 15 seconds", "The printer stops answering, then comes back, as after a Wi-Fi drop.", .goOffline)
                }
                Section {
                    NavigationLink("Try the alerts") { DemoAlertsView() }
                } footer: {
                    Text("Put the demo printer in a bad state, or raise any alert to any level, to see the badge and the warnings before printing.")
                }
                Section {
                    Button("Stop using the demo printer", role: .destructive) { model.leaveDemoPrinter() }
                } footer: {
                    Text("Your real printer's settings, if any, are used again.")
                }
            } else {
                Section {
                    Button {
                        starting = true
                        Task {
                            await model.useDemoPrinter()
                            library.addDemoSamples()
                            starting = false
                        }
                    } label: {
                        HStack {
                            Text("Use the demo printer")
                            Spacer()
                            if starting { ProgressView() }
                        }
                    }
                    .disabled(starting)
                } footer: {
                    Text("A simulated P1S that runs on this iPad, with an AMS, a camera and two sample prints. It works like a real P1S, so every screen works. Nothing is sent over the network, and your printer settings are kept.")
                }
            }
        }
        .formStyle(.grouped)
        .listSectionSpacing(28)
        .screenBackground()
        .navigationTitle("Demo printer")
        .onChange(of: pace) { _, _ in setDemoPace(pace: Prefs.demoPace) }
    }

    private func event(_ title: String, _ detail: String, _ event: DemoEvent) -> some View {
        Button { model.trigger(event) } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(Color(uiColor: .label))
                Text(detail).font(.footnote).foregroundStyle(Color(uiColor: .secondaryLabel))
            }
        }
    }
}

// MARK: - Demo alerts

private struct DemoAlertsView: View {
    @Environment(PrinterModel.self) private var model
    @State private var center = AlertCenter.shared
    @State private var on: Set<String> = []

    private let conditions: [(id: String, title: String, detail: String, condition: DemoCondition)] = [
        ("sd", "SD card out", "The printer reports no card. Serious.", .noSdCard),
        ("wet", "AMS wet", "Humidity at its wettest level. Serious.", .amsWet),
        ("damp", "AMS damp", "One level from wettest. Minor.", .amsDamp),
        ("fan", "Hotend fan stopped", "Reports 0% while the nozzle is hot. Heat the nozzle to \(Format.temp(80)) or more to see it. Critical.", .hotendFanStopped),
        ("fatal", "Fatal printer error", "The printer reports a fatal error code. Critical.", .fatalError),
    ]

    var body: some View {
        Form {
            Section {
                ForEach(conditions, id: \.id) { c in
                    Toggle(isOn: Binding(get: { on.contains(c.id) }, set: { set(c, $0) })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(c.title)
                            Text(c.detail).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                Text("Printer conditions")
            } footer: {
                Text("These come from the printer's status, like on a real P1S, so the alert clears the moment you switch them off.")
            }
            Section {
                ForEach(MaintenanceStore.shared.items) { item in
                    Picker(item.title, selection: level("maint:\(item.id)")) {
                        Text("Off").tag(Optional<AlertLevel>.none)
                        Text("Minor").tag(Optional(AlertLevel.minor))
                        Text("Serious").tag(Optional(AlertLevel.serious))
                        Text("Critical").tag(Optional(AlertLevel.critical))
                    }
                }
            } header: {
                Text("Maintenance alerts")
            } footer: {
                Text("Forces an alert to a level without touching your maintenance log.")
            }
            Section {
                Button("Clear everything", role: .destructive) {
                    clearDemoConditions()
                    on.removeAll()
                    center.demoAlerts = []
                }
            }
        }
        .formStyle(.grouped)
        .listSectionSpacing(28)
        .screenBackground()
        .navigationTitle("Try the alerts")
        // The switches show what the demo printer really has set, so
        // leaving and coming back keeps them as they were.
        .onAppear(perform: syncFromPrinter)
        .onChange(of: model.status?.sdCard) { syncFromPrinter() }
    }

    private func syncFromPrinter() {
        let live = demoConditions()
        on = Set(conditions.filter { live.contains($0.condition) }.map(\.id))
    }

    private func set(_ c: (id: String, title: String, detail: String, condition: DemoCondition), _ value: Bool) {
        do {
            // Wet and damp are two levels of the same reading.
            if value, c.id == "wet" { on.remove("damp") }
            if value, c.id == "damp" { on.remove("wet") }
            try setDemoCondition(condition: c.condition, on: value)
            if value { on.insert(c.id) } else { on.remove(c.id) }
        } catch {
            model.show(error)
        }
    }

    private func level(_ id: String) -> Binding<AlertLevel?> {
        Binding {
            center.demoAlerts.first { $0.id == id }?.level
        } set: { new in
            var list = center.demoAlerts.filter { $0.id != id }
            if let new { list.append(DemoAlert(id: id, level: new)) }
            center.demoAlerts = list
        }
    }
}

// MARK: - Appearance

private struct AppearanceSettings: View {
    @AppStorage(PrefKey.theme) private var theme = AppTheme.dark
    @AppStorage(PrefKey.accent) private var accent = AccentChoice.blue
    @AppStorage(PrefKey.background) private var background = BackgroundStyle.plain
    @AppStorage(PrefKey.surface) private var surface = SurfaceStyle.glass
    @AppStorage(PrefKey.density) private var density = Density.comfortable
    @AppStorage(PrefKey.motion) private var motion = MotionLevel.full
    @AppStorage(PrefKey.haptics) private var haptics = true
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @State private var revision = 0

    var body: some View {
        Form {
            Section {
                AppearancePreview()
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            } header: {
                // Says it's a sample, so its buttons don't read as live.
                Text("Preview")
            }

            Section("Theme") {
                Picker("Theme", selection: $theme) {
                    ForEach(AppTheme.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            Section {
                AccentPicker(selection: $accent)
            } header: {
                Text("Accent color")
            } footer: {
                Text("Used for buttons, progress, the sidebar selection and the background tint.")
            }

            Section {
                Picker("Background", selection: $background) {
                    ForEach(BackgroundStyle.allCases) { Text($0.title).tag($0) }
                }
                Picker("Surfaces", selection: $surface) {
                    ForEach(SurfaceStyle.allCases) { Text($0.title).tag($0) }
                }
                Picker("Density", selection: $density) {
                    ForEach(Density.allCases) { Text($0.title).tag($0) }
                }
            } header: {
                Text("Layout")
            } footer: {
                Text(surfaceFooter)
            }

            Section {
                Picker("Motion", selection: $motion) {
                    ForEach(MotionLevel.allCases) { Text($0.title).tag($0) }
                }
                .disabled(systemReduceMotion)
                // iPads have no vibration motor, so the switch would do nothing there.
                if UIDevice.current.userInterfaceIdiom != .pad {
                    Toggle("Haptics", isOn: $haptics)
                }
            } footer: {
                Text(systemReduceMotion
                     ? "Reduce Motion is on in iPadOS Settings, so looping animations are already off."
                     : "Reduced keeps fan icons still and stops the pulse on the live camera dot.")
            }

            RegistryGroups(page: .appearance)
                .id(revision)

            Section {
                Button("Restore appearance defaults") {
                    for key in [PrefKey.theme, PrefKey.accent, PrefKey.background, PrefKey.surface,
                                PrefKey.density, PrefKey.motion, PrefKey.haptics] {
                        UserDefaults.standard.removeObject(forKey: key)
                    }
                    SettingsRegistry.reset(SettingsRegistry.on(.appearance))
                    revision += 1
                }
            }
        }
        .formStyle(.grouped)
        .listSectionSpacing(28)
        .screenBackground()
        .navigationTitle("Appearance")
        .animation(.dsSpring, value: accent)
        .animation(.dsSpring, value: surface)
        .animation(.dsSpring, value: density)
    }

    private var surfaceFooter: String {
        let glass = DS.hasLiquidGlass
            ? "Glass uses the iPad's glass look."
            : "Glass uses a frosted look on this version of iPadOS."
        return "Surfaces sets the look of controls that float over content, like the banner and the buttons over the camera and 3D view. \(glass) Solid is easier to read in bright light. Compact makes rows shorter."
    }
}

/// A small live sample of the dashboard in the current appearance.
private struct AppearancePreview: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(spacing: 0) {
                ReadingRow(title: "Nozzle", icon: "flame", value: Format.temp(220),
                           detail: "Target \(Format.temp(220))")
                RowDivider(inset: RowDivider.iconRow)
                ReadingRow(title: "Bed", icon: "square.stack.3d.down.forward", value: Format.temp(55),
                           detail: "Target \(Format.temp(55))")
            }
            .contentSurface(in: DS.card)
            HStack {
                StatusBadge(text: "Printing", tint: Color.appAccent)
                Spacer()
                Button("Pause") {}.secondaryActionStyle()
                Label("Undo", systemImage: "arrow.uturn.backward")
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .glassSurface(in: Capsule())
            }
            .allowsHitTesting(false)
        }
        .padding(16)
        .background {
            AmbientBackground()
                .clipShape(RoundedRectangle(cornerRadius: DS.cardRadius, style: .continuous))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Preview of the current appearance")
    }
}

private struct AccentPicker: View {
    @Binding var selection: AccentChoice

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 44), spacing: 12)], spacing: 12) {
            ForEach(AccentChoice.allCases) { choice in
                Button {
                    selection = choice
                } label: {
                    Circle()
                        .fill(choice.color)
                        .frame(width: 34, height: 34)
                        .overlay {
                            if selection == choice {
                                Image(systemName: "checkmark")
                                    .font(.footnote.weight(.bold))
                                    .foregroundStyle(.white)
                                    .dsTransition(.scale.combined(with: .opacity))
                            }
                        }
                        .padding(4)
                        .overlay {
                            Circle().strokeBorder(choice.color.opacity(selection == choice ? 0.6 : 0), lineWidth: 2)
                        }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(choice.title)
                .accessibilityAddTraits(selection == choice ? .isSelected : [])
            }
        }
        .padding(.vertical, 6)
        .dsHaptic(.selection, trigger: selection)
    }
}

// MARK: - Sidebar

private struct SidebarSettings: View {
    @AppStorage(PrefKey.startScreen) private var start = Router.Section.dashboard
    @AppStorage(PrefKey.sidebarOrder) private var orderRaw = ""
    @AppStorage(PrefKey.sidebarHidden) private var hiddenRaw = ""

    private var order: [Router.Section] { Prefs.sectionOrder(orderRaw) }
    private var hidden: Set<Router.Section> { Prefs.hiddenSections(hiddenRaw) }

    /// A screen that can't be hidden says so in words, rather than with a
    /// greyed-out switch that looks broken.
    @ViewBuilder
    private func row(_ section: Router.Section) -> some View {
        if Router.Section.alwaysShown.contains(section) {
            LabeledContent {
                Text("Always shown").foregroundStyle(.secondary)
            } label: {
                Label(section.title, systemImage: section.icon)
            }
        } else {
            Toggle(isOn: visibility(section)) {
                Label(section.title, systemImage: section.icon)
            }
        }
    }

    /// Reorders one group and writes the full order back, other groups and
    /// Settings unchanged.
    private func move(in group: Router.Section.Group, from: IndexSet, to: Int) {
        var moved = order.filter { $0.group == group }
        moved.move(fromOffsets: from, toOffset: to)
        let full = Router.Section.Group.allCases.flatMap { g in
            g == group ? moved : order.filter { $0.group == g }
        } + order.filter { $0.group == nil }
        orderRaw = full.map(\.rawValue).joined(separator: ",")
    }

    var body: some View {
        Form {
            Section {
                Picker("Open on", selection: $start) {
                    ForEach(order.filter { !hidden.contains($0) }) { Label($0.title, systemImage: $0.icon).tag($0) }
                }
            } footer: {
                Text("The screen the app shows when it starts.")
            }

            // One list per sidebar group, so a drag can only reorder within
            // the group it is in, which is the order the sidebar uses.
            ForEach(Router.Section.Group.allCases, id: \.self) { group in
                Section {
                    ForEach(order.filter { $0.group == group }) { section in
                        row(section)
                    }
                    .onMove { from, to in move(in: group, from: from, to: to) }
                } header: {
                    Text(group.title)
                } footer: {
                    if group == Router.Section.Group.allCases.last {
                        Text("Drag to reorder within a group. Dashboard always stays. Settings is the gear at the bottom of the sidebar.")
                    }
                }
            }

            Section {
                Button("Reset the sidebar") {
                    orderRaw = ""
                    hiddenRaw = ""
                    start = .dashboard
                }
            }
        }
        .formStyle(.grouped)
        .listSectionSpacing(28)
        .environment(\.editMode, .constant(.active))
        .screenBackground()
        .navigationTitle("Sidebar")
        .onChange(of: hiddenRaw) { _, _ in
            if hidden.contains(start) { start = .dashboard }
        }
    }

    private func visibility(_ section: Router.Section) -> Binding<Bool> {
        Binding {
            !hidden.contains(section)
        } set: { show in
            var set = hidden
            if show { set.remove(section) } else { set.insert(section) }
            hiddenRaw = Router.Section.allCases.filter { set.contains($0) }.map(\.rawValue).joined(separator: ",")
        }
    }
}

// MARK: - Dashboard

private struct DashboardSettings: View {
    @AppStorage(PrefKey.dashCamera) private var camera = true
    @AppStorage(PrefKey.dashAMS) private var ams = true
    @AppStorage(PrefKey.dashFans) private var fans = true
    @AppStorage(PrefKey.dashDetails) private var details = true
    @AppStorage(PrefKey.keepAwake) private var keepAwake = KeepAwake.whilePrinting

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $fans) { Label("Fan speeds", systemImage: "fan") }
                Toggle(isOn: $ams) { Label("Filament (AMS)", systemImage: "circle.grid.2x2") }
                Toggle(isOn: $camera) { Label("Camera", systemImage: "video") }
                Toggle(isOn: $details) { Label("Printer details", systemImage: "info.circle") }
            } header: {
                Text("Show on the dashboard")
            } footer: {
                Text("Temperatures, speed, the light and the current job always show.")
            }

            Section {
                Picker("Keep the screen on", selection: $keepAwake) {
                    ForEach(KeepAwake.allCases) { Text($0.title).tag($0) }
                }
            } footer: {
                Text("Stops the iPad from locking while the app is open, so you can watch a print. Uses more battery.")
            }
        }
        .formStyle(.grouped)
        .listSectionSpacing(28)
        .screenBackground()
        .navigationTitle("Dashboard")
    }
}

// MARK: - Units

private struct UnitsSettings: View {
    @AppStorage(PrefKey.temperatureUnit) private var unit = TemperatureUnit.fahrenheit

    var body: some View {
        Form {
            Section {
                Picker("Temperature", selection: $unit) {
                    ForEach(TemperatureUnit.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } header: {
                Text("Temperature")
            } footer: {
                // Format reads the same setting, so this sample follows the choice.
                Text("A 220°C nozzle shows as \(Format.temp(220)). The printer itself always works in Celsius; targets you set are converted.")
                    .id(unit)
            }
        }
        .formStyle(.grouped)
        .listSectionSpacing(28)
        .screenBackground()
        .navigationTitle("Units")
    }
}

// MARK: - Print defaults

private struct PrintingSettings: View {
    private static let base = defaultPrintRequest(plate: 1)
    @AppStorage(PrefKey.printUseAMS) private var useAMS = PrintingSettings.base.useAms
    @AppStorage(PrefKey.printBedLeveling) private var bedLeveling = PrintingSettings.base.bedLeveling
    @AppStorage(PrefKey.printFlowCalibration) private var flow = PrintingSettings.base.flowCalibration
    @AppStorage(PrefKey.printVibration) private var vibration = PrintingSettings.base.vibrationCalibration
    @AppStorage(PrefKey.printTimelapse) private var timelapse = PrintingSettings.base.timelapse
    @AppStorage(PrefKey.confirmExplorePrint) private var askExplore = false
    @AppStorage(PrefKey.previewBeforePrint) private var previewExplore = true
    @AppStorage(PrefKey.viewerStartMode) private var startMode = ViewerStartMode.model
    @AppStorage(PrefKey.pathColoring) private var coloring = PathColoring.features
    @AppStorage(PrefKey.pathSingleLayer) private var singleLayer = false
    @AppStorage(PrefKey.pathSpeed) private var speed = PathPlaySpeed.normal

    var body: some View {
        Form {
            Section {
                Toggle("Use the AMS", isOn: $useAMS)
                Toggle("Auto bed leveling", isOn: $bedLeveling)
                Toggle("Flow dynamics calibration", isOn: $flow)
                Toggle("Vibration compensation", isOn: $vibration)
                Toggle("Timelapse", isOn: $timelapse)
            } header: {
                Text("Start every print with")
            } footer: {
                Text("These are the starting choices in Print a file, the Library, the SD card and Explore. You can still change them for one print on the print screen.")
            }

            Section {
                Toggle("Ask before downloading from Explore", isOn: $askExplore)
                Toggle("Show the 3D model before printing", isOn: $previewExplore)
            } header: {
                Text("Explore")
            } footer: {
                Text("With the 3D model on, Print downloads and slices the model, then shows it on the plate with its size, time and filament, and starts it when you tap Print. With both off, one tap on Print downloads, slices and starts the model, with no preview.")
            }

            Section {
                Picker("Sliced files open on", selection: $startMode) {
                    ForEach(ViewerStartMode.allCases) { Text($0.title).tag($0) }
                }
                Picker("Color the print path by", selection: $coloring) {
                    ForEach(PathColoring.allCases) { Text($0.title).tag($0) }
                }
                Toggle("Show only the current layer", isOn: $singleLayer)
                Picker("Play speed", selection: $speed) {
                    ForEach(PathPlaySpeed.allCases) { Text($0.title).tag($0) }
                }
            } header: {
                Text("3D preview")
            } footer: {
                Text("The print path is what the nozzle will do, layer by layer, read from the file's G-code. Files with only print instructions always open on it. Changes here also apply to a preview that's already open.")
            }

            Section {
                Button("Reset print defaults") {
                    for key in [PrefKey.printUseAMS, PrefKey.printBedLeveling, PrefKey.printFlowCalibration,
                                PrefKey.printVibration, PrefKey.printTimelapse, PrefKey.printLayerInspect] {
                        UserDefaults.standard.removeObject(forKey: key)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .listSectionSpacing(28)
        .screenBackground()
        .navigationTitle("Print defaults")
    }
}

// MARK: - Camera

private struct CameraSettings: View {
    @AppStorage(PrefKey.cameraAutoStart) private var autoStart = true
    @AppStorage(PrefKey.dashCamera) private var onDashboard = true
    @AppStorage(PrefKey.cameraFrameRate) private var frameRate = CameraFrameRate.full

    var body: some View {
        Form {
            Section {
                Toggle("Start when opening Camera", isOn: $autoStart)
                Toggle("Show on the dashboard", isOn: $onDashboard)
            } footer: {
                Text("The P1S camera allows one viewer at a time, so turning off automatic start leaves it free for Bambu Handy. The camera always stops when the app goes to the background.")
            }
            Section {
                Picker("Frame rate", selection: $frameRate) {
                    ForEach(CameraFrameRate.allCases) { Text($0.title).tag($0) }
                }
            } footer: {
                Text("Frames past the limit are dropped before they are decoded, so a lower rate saves battery and keeps the rest of the app smooth. Takes effect the next time the camera starts.")
            }
        }
        .formStyle(.grouped)
        .listSectionSpacing(28)
        .screenBackground()
        .navigationTitle("Camera")
    }
}

// MARK: - Alerts

private struct AlertSettings: View {
    @Environment(PrinterModel.self) private var model
    @AppStorage(PrefKey.bannerDuration) private var duration = BannerDuration.normal
    @AppStorage(PrefKey.successBanners) private var confirmations = true
    @AppStorage(PrefKey.notifyWhenDue) private var notifyWhenDue = false
    @AppStorage(PrefKey.notifyPlateCool) private var notifyPlateCool = false
    @AppStorage(PrefKey.plateCoolC) private var plateCoolC = 35
    @State private var notificationsBlocked = false

    var body: some View {
        Form {
            Section {
                Picker("Show banners for", selection: $duration) {
                    ForEach(BannerDuration.allCases) { d in
                        Text("\(d.title) (\(Int(d.seconds(isError: false))) s)").tag(d)
                    }
                }
                Toggle("Confirmations", isOn: $confirmations)
            } footer: {
                Text("Confirmations are messages like “Print started” and “Light on”. Errors always show, and stay twice as long.")
            }

            Section {
                Toggle("Notify when a print is due to finish", isOn: $notifyWhenDue)
                if notificationsBlocked {
                    Button("Turn on notifications in Settings") {
                        if let url = URL(string: UIApplication.openNotificationSettingsURLString) { UIApplication.shared.open(url) }
                    }
                }
            } header: {
                Text("Notifications")
            } footer: {
                Text(notificationsBlocked
                     ? "Notifications for P1S are turned off in iPadOS Settings › Notifications › P1S."
                     : "iPadOS doesn't let the app watch the printer while it's closed, so this reminds you at the finish time the printer reported when you left. It's an estimate, and it's canceled when you come back to the app.")
            }

            Section {
                Toggle("Tell me when the plate has cooled", isOn: $notifyPlateCool)
                if notifyPlateCool {
                    Picker("Cool means below", selection: $plateCoolC) {
                        ForEach([30, 35, 40], id: \.self) { c in
                            Text(Format.temp(Float(c))).tag(c)
                        }
                    }
                }
            } footer: {
                Text("After a print finishes, you get one notification when the bed has cooled, so the part comes off easily. The app has to stay open to read the bed: iPadOS stops it soon after you leave it or lock the iPad.")
            }

            Section {
                Button("Show a sample banner") {
                    model.show(text: "This is how banners look", isError: false, force: true)
                }
                Button("Show a sample error") {
                    model.show(text: "This is how errors look", isError: true)
                }
            }
        }
        .formStyle(.grouped)
        .listSectionSpacing(28)
        .screenBackground()
        .navigationTitle("Alerts and banners")
        .onChange(of: notifyWhenDue) { _, on in
            // Turning it off after a refusal must keep the "turned off in
            // iPadOS Settings" note, so only a granted request clears it.
            guard on else {
                PrintNotifier.cancel()
                return
            }
            Task {
                if await PrintNotifier.requestPermission() {
                    notificationsBlocked = false
                } else {
                    notificationsBlocked = true
                    notifyWhenDue = false
                }
            }
        }
        .onChange(of: notifyPlateCool) { _, on in
            guard on else { return }
            // The banner shows either way; the notification needs permission.
            Task { if !(await PrintNotifier.requestPermission()) { notificationsBlocked = true } }
        }
        .task {
            if notifyWhenDue || notifyPlateCool, !(await PrintNotifier.isAllowed()) { notificationsBlocked = true }
        }
    }
}

// MARK: - Storage

private struct PerformanceSettings: View {
    @AppStorage(PrefKey.lowPowerEffects) private var lowPowerEffects = true
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    private var power: PowerState { .shared }

    var body: some View {
        Form {
            Section {
                Toggle("Lighter effects in Low Power Mode", isOn: $lowPowerEffects)
                LabeledContent("Low Power Mode", value: power.lowPower ? "On" : "Off")
            } footer: {
                Text("While the iPad is in Low Power Mode, floating controls use solid fills instead of glass, looping animations stop and the camera drops to 5 frames per second.")
            }
            Section {
                LabeledContent("Reduce Transparency", value: reduceTransparency ? "On" : "Off")
            } footer: {
                Text("When Reduce Transparency is on in iPadOS Settings › Accessibility › Display & Text Size, floating controls always use solid fills.")
            }
        }
        .formStyle(.grouped)
        .listSectionSpacing(28)
        .screenBackground()
        .navigationTitle("Performance")
    }
}

private struct HistorySettings: View {
    @AppStorage(PrefKey.keepHistory) private var keep = true
    @AppStorage(PrefKey.failurePhoto) private var failurePhoto = true
    @State private var confirmClear = false
    private var history: PrintHistory { .shared }

    var body: some View {
        Form {
            Section {
                Toggle("Keep print history", isOn: $keep)
                LabeledContent("Prints recorded", value: "\(history.entries.count)")
            } footer: {
                Text("Each print this iPad sees is logged with its name, start and end time, and how it ended. The log stays on this iPad and keeps the latest \(PrintHistory.limit) prints.")
            }
            Section {
                Toggle("Save a camera photo of failed prints", isOn: $failurePhoto)
            } footer: {
                Text("When a print fails, one picture from the printer's camera is saved with it, to show what went wrong. If the app was closed, the picture is taken when you next open it, and History says when. The camera serves one viewer at a time, so there's no picture while another app is watching it.")
            }
            Section {
                Button("Clear print history", role: .destructive) { confirmClear = true }
                    .disabled(history.entries.isEmpty)
            }
        }
        .formStyle(.grouped)
        .listSectionSpacing(28)
        .screenBackground()
        .navigationTitle("Print history")
        .confirmationDialog("Clear print history?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear \(history.entries.count) prints", role: .destructive) { history.clear() }
        } message: {
            Text("This can't be undone.")
        }
    }
}

private struct StorageSettings: View {
    @Environment(ExploreModel.self) private var explore
    @State private var imageCache: Int64 = 0
    @State private var tempFiles: Int64 = 0
    @State private var confirmReset = false
    @State private var done: String?

    var body: some View {
        Form {
            Section {
                LabeledContent("Model pictures", value: format(imageCache))
                Button("Clear model pictures") {
                    URLCache.shared.removeAllCachedResponses()
                    ImageCache.shared.removeAll()
                    finish("Model pictures cleared")
                }
                .disabled(imageCache == 0)
            } footer: {
                Text("Thumbnails from Explore and the Library. They download again when shown.")
            }

            Section {
                LabeledContent("Temporary files", value: format(tempFiles))
                Button("Clear temporary files") {
                    Self.clearTemporary()
                    finish("Temporary files cleared")
                }
                // A site download being prepared lives in the temporary folder.
                .disabled(tempFiles == 0 || explore.importStage != nil)
            } footer: {
                Text("Downloads and slices left over from earlier prints. Your library, queue and printer settings are kept.")
            }

            Section {
                Button("Reset all settings", role: .destructive) { confirmReset = true }
            } footer: {
                Text("Puts every option in Settings back to its default. Your printer, library, queue and Explore tokens are kept.")
            }

            if let done {
                Section {
                    Label(done, systemImage: "checkmark.circle.fill").foregroundStyle(.statusGreen)
                }
                .transition(.opacity)
            }
        }
        .formStyle(.grouped)
        .listSectionSpacing(28)
        .screenBackground()
        .navigationTitle("Storage")
        .task { measure() }
        .confirmationDialog("Reset all settings?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Reset all settings", role: .destructive) {
                Prefs.resetAll()
                finish("Settings reset")
            }
        } message: {
            Text("Appearance, sidebar, dashboard, units, print defaults, camera and banner options go back to their defaults.")
        }
        .animation(.dsSpring, value: done)
    }

    private func finish(_ message: String) {
        done = message
        measure()
    }

    private func measure() {
        imageCache = Int64(URLCache.shared.currentDiskUsage + URLCache.shared.currentMemoryUsage)
        tempFiles = Self.temporarySize()
    }

    private func format(_ bytes: Int64) -> String {
        bytes == 0 ? "None" : ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private static func temporaryItems() -> [URL] {
        let dir = FileManager.default.temporaryDirectory
        return (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
    }

    private static func temporarySize() -> Int64 {
        var total: Int64 = 0
        for item in temporaryItems() {
            let enumerator = FileManager.default.enumerator(at: item, includingPropertiesForKeys: [.fileSizeKey])
            let size = (try? item.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            total += Int64(size)
            while let file = enumerator?.nextObject() as? URL {
                total += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            }
        }
        return total
    }

    private static func clearTemporary() {
        for item in temporaryItems() {
            try? FileManager.default.removeItem(at: item)
        }
    }
}

// MARK: - About

private struct AboutSettings: View {
    @AppStorage(PrefKey.surface) private var surface = SurfaceStyle.glass

    var body: some View {
        Form {
            Section {
                VStack(spacing: 10) {
                    SettingsIcon(systemName: "printer.fill", color: Color.appAccent)
                        .scaleEffect(2)
                        .frame(width: 64, height: 64)
                    Text("PrintDeck").font(.title2.weight(.bold))
                    Text("Control and print for the Bambu Lab P1S, over your own network.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            }

            Section("App") {
                LabeledContent("Version", value: info("CFBundleShortVersionString"))
                LabeledContent("Build", value: info("CFBundleVersion"))
                LabeledContent("iPadOS", value: UIDevice.current.systemVersion)
            }

        }
        .formStyle(.grouped)
        .listSectionSpacing(28)
        .screenBackground()
        .navigationTitle("About")
    }

    private var glassStatus: String {
        if surface == .solid { return "Off (solid surfaces chosen)" }
        return DS.hasLiquidGlass ? "On" : "Not available on this build"
    }

    private func info(_ key: String) -> String {
        Bundle.main.object(forInfoDictionaryKey: key) as? String ?? "–"
    }
}

// MARK: - Keyboard shortcuts

/// Every key the app answers to, by where it works. Holding ⌘ on a
/// hardware keyboard shows the ones for the current screen too.
struct ShortcutsSettings: View {
    private struct Key: Identifiable {
        let keys: String
        let action: String
        var id: String { keys + action }
    }

    private let groups: [(String, [Key])] = [
        ("Anywhere", [
            Key(keys: "⌘K", action: "Search everything"),
            Key(keys: "⌘1 – ⌘9", action: "Go to a sidebar screen"),
            Key(keys: "⌘,", action: "Settings"),
            Key(keys: "⌘Z", action: "Undo a favorite, rename, removal or queue change"),
            Key(keys: "⇧⌘Z", action: "Redo"),
        ]),
        ("Printer", [
            Key(keys: "⌘R", action: "Refresh status"),
            Key(keys: "⌘L", action: "Chamber light on or off"),
            Key(keys: "⇧⌘P", action: "Pause or resume the print"),
        ]),
        ("Library", [
            Key(keys: "⌘O", action: "Add a file"),
            Key(keys: "⌘A", action: "Select all, in select mode"),
            Key(keys: "⌘⌫", action: "Remove the selected models"),
            Key(keys: "Esc", action: "Leave select mode"),
        ]),
        ("Search everything", [
            Key(keys: "↑ ↓", action: "Move through the results"),
            Key(keys: "Return", action: "Run the selected result"),
            Key(keys: "Esc", action: "Close"),
        ]),
        ("Camera", [
            Key(keys: "⌘F", action: "Full screen"),
        ]),
        ("Layer view", [
            Key(keys: "Space", action: "Play or pause"),
            Key(keys: "↑ ↓", action: "Next or previous layer"),
            Key(keys: "Home  End", action: "First or last layer"),
            Key(keys: "1  2  3", action: "Color by line type, filament or speed"),
            Key(keys: "K", action: "Show or hide the color key"),
            Key(keys: "O", action: "Only this layer"),
            Key(keys: "⌥⌘H", action: "Show every line type again"),
        ]),
    ]

    var body: some View {
        Form {
            ForEach(groups, id: \.0) { title, keys in
                Section(title) {
                    ForEach(keys) { key in
                        HStack {
                            Text(key.action)
                            Spacer(minLength: 12)
                            Text(key.keys)
                                .font(.body.monospaced())
                                .foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            Section {
                Text("With a hardware keyboard, hold ⌘ on any screen to see its shortcuts.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .listSectionSpacing(28)
        .screenBackground()
        .navigationTitle("Keyboard shortcuts")
    }
}

// MARK: - Diagnostics

/// Crash reports and the app's own log, kept on this iPad, to share when
/// something goes wrong.
private struct DiagnosticsSettings: View {
    @State private var reports: [Diagnostics.Report] = []
    @State private var confirmDelete = false

    var body: some View {
        Form {
            Section {
                if reports.isEmpty {
                    Text("No crashes recorded.").foregroundStyle(.secondary)
                }
                ForEach(reports) { report in
                    NavigationLink {
                        ReportText(title: report.title, url: report.url)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(report.title).lineLimit(2)
                            Text(report.date.formatted(date: .abbreviated, time: .standard))
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
                .onDelete { offsets in
                    for i in offsets { Diagnostics.shared.delete(reports[i]) }
                    reports = Diagnostics.shared.reports
                }
            } header: {
                Text("Reports")
            } footer: {
                Text("iPadOS hands crash reports to the app the next time it opens. A report also appears when the app stopped while open without closing, which is how running out of memory looks. Nothing is sent anywhere unless you share it.")
            }
            Section {
                NavigationLink("This session's log") {
                    ReportText(title: "This session's log", text: Diagnostics.shared.currentLog)
                }
            } footer: {
                Text("What the app has done since it opened: screens, files opened and previews loaded. File contents and passwords are never logged.")
            }
            if !reports.isEmpty {
                Section {
                    Button("Delete all reports", role: .destructive) { confirmDelete = true }
                }
            }
        }
        .formStyle(.grouped)
        .listSectionSpacing(28)
        .screenBackground()
        .navigationTitle("Diagnostics")
        .onAppear { reports = Diagnostics.shared.reports }
        .confirmationDialog("Delete all crash reports?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete \(reports.count) reports", role: .destructive) {
                Diagnostics.shared.deleteAll()
                reports = []
            }
        }
    }
}

/// One report or log, selectable and shareable.
private struct ReportText: View {
    let title: String
    var url: URL?
    var text: String?

    private var body_: String { text ?? url.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "" }

    var body: some View {
        ScrollView {
            Text(body_)
                .font(.footnote.monospaced())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let url {
                ShareLink(item: url)
            } else {
                ShareLink(item: body_)
            }
        }
    }
}
