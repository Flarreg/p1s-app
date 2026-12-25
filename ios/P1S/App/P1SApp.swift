import QuartzCore
import SwiftUI

@main
struct P1SApp: App {
    @State private var model: PrinterModel
    @State private var library: LibraryModel
    @State private var explore: ExploreModel
    @State private var router = Router()
    @State private var history: UndoHistory
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // Time before any of the app's own code runs (loading the binary
        // and its frameworks), for the speed tests.
        if Perf.enabled, let ms = Perf.sinceProcessStart() { Perf.shared.add("launch.beforeMain", ms) }
        Diagnostics.shared.start()
        Self.mark("launch.diagnostics")
        // The unfilled part of a slider was close to invisible on light
        // backgrounds; a label grey keeps the track readable in both modes.
        UISlider.appearance().maximumTrackTintColor = .tertiaryLabel
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-UITestReset") { LibraryModel.resetForUITests() }
        let printer = PrinterModel()
        Self.mark("launch.printer")
        AlertCenter.shared.printer = printer
        AlertCenter.shared.startTracking()
        _model = State(initialValue: printer)
        let history = UndoHistory()
        _history = State(initialValue: history)
        let library = LibraryModel(printer: printer, history: history)
        Self.mark("launch.library")
        _library = State(initialValue: library)
        _explore = State(initialValue: ExploreModel(printer: printer, library: library))
        Self.mark("launch.explore")
        if args.contains("-UITestSeed") { library.seedForUITests() }
        if args.contains("-UITestNewDesign") { CadStore.shared.newDocument() }
        if args.contains("-UITestThemeHook") { TestThemeHook.install() }
    }

    /// Speed tests: milliseconds since the process started, at a step of the launch.
    private static func mark(_ key: String) {
        if Perf.enabled, let ms = Perf.sinceProcessStart() { Perf.shared.add(key, ms) }
    }

    var body: some Scene {
        let _ = Perf.shared.markOnce("launch.sceneBody")
        WindowGroup {
            RootView()
                .environment(model)
                .environment(library)
                .environment(explore)
                .environment(router)
                .environment(history)
                .onOpenURL { url in
                    // A model file shared from Files or another app.
                    guard url.isFileURL else { return }
                    do {
                        ModelFiles.open(try ModelFiles.read(url), name: url.lastPathComponent, router: router)
                    } catch {
                        model.show(text: "Couldn't read \(url.lastPathComponent)", isError: true)
                    }
                }
        }
        .commands {
            // View › Show/Hide Sidebar (⌃⌘S), as system apps have.
            SidebarCommands()
            // Edit › Undo and Redo: favourites, renames, removals and the queue.
            // On the CAD tab they step through the design's own history instead.
            CommandGroup(replacing: .undoRedo) {
                if router.section == .cad {
                    let cad = CadStore.shared
                    Button(cad.undoName.map { "Undo \($0)" } ?? "Undo") { cad.undo() }
                        .keyboardShortcut("z", modifiers: .command)
                        .disabled(cad.undoName == nil)
                    Button(cad.redoName.map { "Redo \($0)" } ?? "Redo") { cad.redo() }
                        .keyboardShortcut("z", modifiers: [.command, .shift])
                        .disabled(cad.redoName == nil)
                } else {
                    Button(history.undoName.map { "Undo \($0)" } ?? "Undo") { history.undo() }
                        .keyboardShortcut("z", modifiers: .command)
                        .disabled(history.undoName == nil)
                    Button(history.redoName.map { "Redo \($0)" } ?? "Redo") { history.redo() }
                        .keyboardShortcut("z", modifiers: [.command, .shift])
                        .disabled(history.redoName == nil)
                }
            }
            CommandMenu("Printer") {
                Button("Refresh status") { Task { await model.refresh() } }
                    .keyboardShortcut("r", modifiers: .command)
                    .disabled(!model.isConnected)
                Button(model.menuFacts.lightOn == true ? "Turn light off" : "Turn light on") {
                    let next = !(model.menuFacts.lightOn ?? false)
                    model.perform("Light") { try await $0.setLight(on: next) }
                }
                .keyboardShortcut("l", modifiers: .command)
                .disabled(!model.isConnected || model.menuFacts.lightOn == nil)
                Divider()
                if model.menuFacts.paused {
                    Button("Resume print") {
                        model.perform("Resume", success: "Resumed") { try await $0.resume() }
                    }
                    .keyboardShortcut("p", modifiers: [.command, .shift])
                    .disabled(model.pending != nil)
                } else {
                    Button("Pause print") {
                        model.perform("Pause", success: "Paused") { try await $0.pause() }
                    }
                    .keyboardShortcut("p", modifiers: [.command, .shift])
                    .disabled(!model.menuFacts.jobActive || model.pending != nil)
                }
                Button("Skip parts…") { router.showSkipParts = true }
                    .disabled(!model.menuFacts.jobActive)
            }
            // Settings in the app menu, where iPad apps with a menu bar keep it.
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { router.section = .settings }
                    .keyboardShortcut(",", modifiers: .command)
                    .disabled(!model.isConfigured)
            }
            CommandGroup(after: .newItem) {
                Button("Open a model file…") { router.showOpenFile = true }
                    .keyboardShortcut("o", modifiers: [.command, .shift])
                    .disabled(!model.isConfigured)
            }
            // The screens in the View menu with ⌘1 to ⌘9, in the sidebar's
            // order, as Apple's iPad guidance has it.
            CommandGroup(after: .sidebar) {
                Button("Search everything…") {
                    withAnimation(.dsPop) { router.showPalette.toggle() }
                }
                .keyboardShortcut("k", modifiers: .command)
                .disabled(!model.isConfigured)
                Divider()
                ForEach(Array(Router.Section.visible().prefix(9).enumerated()), id: \.element) { index, section in
                    Button(section.title) { router.section = section }
                        .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
                        .disabled(!model.isConfigured)
                }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            Diagnostics.shared.note("App \(phase)")
            switch phase {
            case .active:
                Diagnostics.shared.setForeground(true)
                PrintNotifier.cancel()
                model.wake()
                Task { await SpoolmanSync.shared.flush() }
            case .background:
                Diagnostics.shared.setForeground(false)
                model.suspendCamera()
                model.saveStatusCache(force: true)
                // A removal waiting to be undone is deleted now: the app
                // may not come back.
                library.commitPendingRemovals()
                PrintNotifier.scheduleIfPrinting(model.status)
            default:
                break
            }
        }
    }
}

/// Which screen is showing, and a file waiting to be printed.
@MainActor
@Observable
final class Router {
    /// Opens on the start screen chosen in Settings › Sidebar.
    var section: Section? = Prefs.startScreen {
        didSet {
            if section != oldValue, Perf.enabled {
                sectionChangedAt = CACurrentMediaTime()
                FrameWatch.watch("screen")
                if let section { FrameWatch.watch("\(Self.watchPrefix)screen.\(section.rawValue)") }
            }
        }
    }
    /// Speed tests: put in front of the per-screen frame tags, so a switch
    /// the app makes by itself is told apart from a test runner's tap.
    static var watchPrefix = ""
    /// When the screen last changed, for the speed tests' screen timings.
    @ObservationIgnored var sectionChangedAt: CFTimeInterval = 0
    var incomingFile: URL?
    /// A file handed over from the library to print with full settings.
    var incomingData: PendingPrint?
    /// A model file opened, shared or dropped that isn't a sliced 3MF:
    /// Explore converts and slices it, then prints.
    var incomingModel: PendingPrint?
    /// The command palette (⌘K) is open.
    var showPalette = false
    /// The Playground is open (Controls › More, or search).
    var showPlayground = false
    /// The model at the top of the Library grid, so a visit back opens
    /// where it was left. Not observed: only the grid reads it, once.
    @ObservationIgnored var libraryTopID: String?
    /// Opens Maintenance on the Device screen, from a warning's button.
    var showMaintenance = false
    /// A saved model to open on Library, from the command palette.
    var openModelID: String?
    /// Speed tests: `openModelID` value that opens the library's first model.
    static let firstModel = "-first-model-"
    /// Speed tests: closes the open library model.
    var closeModel = false
    /// A Settings page to open, from the command palette.
    var settingsPage: SettingsPage?
    /// Open the file picker on Library.
    var importModel = false
    /// The Skip Parts sheet for the running job.
    var showSkipParts = false
    /// The file picker for Open File (⇧⌘O), from anywhere.
    var showOpenFile = false
    /// Which tab Print queue shows: the queue or the history.
    var printsTab = PrintsTab.queue

    enum PrintsTab: String, CaseIterable, Identifiable {
        case queue, history
        var id: String { rawValue }
        var title: String { self == .queue ? "Queue" : "History" }
    }

    func openSettings(_ page: SettingsPage) {
        section = .settings
        settingsPage = page
    }

    struct PendingPrint: Equatable {
        let data: Data
        let name: String
    }

    enum Section: String, CaseIterable, Identifiable {
        // Sidebar order: the printer, then models, then printing.
        case dashboard, camera, controls, device, explore, library, cad, print, queue, files, settings
        /// Shown as a tab of Print queue, not in the sidebar.
        case history
        var id: String { rawValue }

        /// The sidebar's groups, as in Files or Mail.
        enum Group: CaseIterable {
            case printer, models, printing

            var title: String {
                switch self {
                case .printer: "Printer"
                case .models: "Models"
                case .printing: "Printing"
                }
            }
        }

        /// The group a section sits in; Settings sits on its own at the end.
        var group: Group? {
            switch self {
            case .dashboard, .camera, .controls, .device: .printer
            case .explore, .library, .cad: .models
            case .print, .queue, .history, .files: .printing
            case .settings: nil
            }
        }

        /// Sections with a sidebar row of their own. History is a tab of
        /// Print queue; Print a file opens from the Open File button, not a
        /// row, since without a file it's only a file picker. Settings is
        /// the gear next to the connection status at the bottom.
        static let sidebarCases: [Section] = allCases.filter { $0 != .history && $0 != .print && $0 != .settings }

        var title: String {
            switch self {
            case .dashboard: "Dashboard"
            case .camera: "Camera"
            case .print: "Print a file"
            case .explore: "Explore"
            case .cad: "CAD"
            case .library: "Library"
            case .queue: "Print queue"
            case .history: "History"
            case .files: "SD card"
            case .controls: "Controls"
            case .device: "Device"
            case .settings: "Settings"
            }
        }

        var icon: String {
            switch self {
            case .dashboard: "gauge.with.dots.needle.67percent"
            case .camera: "video"
            case .print: "printer"
            case .explore: "safari"
            case .cad: "pencil.and.ruler"
            case .library: "star.square.on.square"
            case .queue: "list.number"
            case .history: "clock.arrow.circlepath"
            case .files: "sdcard"
            case .controls: "slider.horizontal.3"
            case .device: "wrench.and.screwdriver"
            case .settings: "gearshape"
            }
        }
    }
}


/// UI tests only: the test runner switches the app between light and dark
/// with a Darwin notification, because the simulator's own appearance
/// switch doesn't reach the app on the test Macs.
enum TestThemeHook {
    static let light = "app.p1s.control.test.theme.light"
    static let dark = "app.p1s.control.test.theme.dark"

    static func install() {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        for name in [light, dark] {
            CFNotificationCenterAddObserver(center, nil, { _, _, name, _, _ in
                let value = (name?.rawValue as String?)?.hasSuffix(".dark") == true ? "dark" : "light"
                DispatchQueue.main.async { UserDefaults.standard.set(value, forKey: PrefKey.theme) }
            }, name as CFString, nil, .deliverImmediately)
        }
    }
}
