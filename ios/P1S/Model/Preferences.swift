import SwiftUI
import UIKit

// App preferences.
//
// Every preference lives in UserDefaults under a `pref.` key. Views read them
// with `@AppStorage(PrefKey.x)`, so a change in Settings redraws every screen
// that uses it at once and survives relaunches. Code that isn't a view
// (formatting, print defaults, banners) reads the same keys through `Prefs`.

enum PrefKey {
    // Appearance
    static let theme = "pref.theme"
    static let accent = "pref.accent"
    static let background = "pref.background"
    static let surface = "pref.surface"
    static let motion = "pref.motion"
    static let haptics = "pref.haptics"
    static let density = "pref.density"
    // Dashboard
    static let dashCamera = "pref.dashboard.camera"
    static let dashAMS = "pref.dashboard.ams"
    static let dashFans = "pref.dashboard.fans"
    static let dashDetails = "pref.dashboard.details"
    static let keepAwake = "pref.keepAwake"
    // Units
    static let temperatureUnit = "pref.temperatureUnit"
    // Printing defaults
    static let printUseAMS = "pref.print.useAMS"
    static let printTimelapse = "pref.print.timelapse"
    static let printBedLeveling = "pref.print.bedLeveling"
    static let printFlowCalibration = "pref.print.flowCalibration"
    static let printVibration = "pref.print.vibration"
    static let printLayerInspect = "pref.print.layerInspect"
    static let confirmExplorePrint = "pref.print.confirmExplore"
    static let previewBeforePrint = "pref.print.previewExplore"
    // 3D preview
    static let viewerHintSeen = "pref.viewer.hintSeen"
    static let viewerStartMode = "pref.viewer.startMode"
    static let pathColoring = "pref.viewer.pathColoring"
    static let pathSingleLayer = "pref.viewer.singleLayer"
    static let pathSpeed = "pref.viewer.playSpeed"
    // Camera
    static let cameraAutoStart = "pref.camera.autoStart"
    static let cameraFrameRate = "pref.camera.frameRate"
    // Performance
    static let lowPowerEffects = "pref.performance.lowPower"
    // History
    static let keepHistory = "pref.history.keep"
    // Banners
    static let bannerDuration = "pref.banner.duration"
    static let successBanners = "pref.banner.success"
    static let notifyWhenDue = "pref.notify.due"
    static let notifyPlateCool = "pref.notify.plateCool"
    static let plateCoolC = "pref.notify.plateCoolC"
    static let failurePhoto = "pref.history.failurePhoto"
    static let spoolmanOn = "pref.spoolman.on"
    static let spoolmanURL = "pref.spoolman.url"
    /// The Spoolman spool linked to an AMS tray (0 to 3) or the external
    /// spool (254); 0 when none.
    static func spoolmanLink(_ tray: UInt32) -> String { "pref.spoolman.link.\(tray)" }
    // Sidebar
    static let startScreen = "pref.sidebar.start"
    static let sidebarOrder = "pref.sidebar.order"
    static let sidebarHidden = "pref.sidebar.hidden"

    static let librarySort = "pref.library.sort"
    // Site browser
    static let browserBlockTrackers = "pref.browser.blockTrackers"
    static let browserLastSite = "pref.browser.lastSite"
    // Demo printer
    static let demoActive = "pref.demo.active"
    static let demoPace = "pref.demo.pace"
    // Failure detection
    static let watchEnabled = "pref.watch.enabled"
    static let watchSensitivity = "pref.watch.sensitivity"
    static let watchAutoPause = "pref.watch.autoPause"
    static let watchNotify = "pref.watch.notify"
    static let watchUsePC = "pref.watch.usePC"
    // Alerts before printing
    static let alertMinorHours = "pref.alerts.minorHours"
    static let alertCriticalShare = "pref.alerts.criticalShare"
    static let alertCriticalGate = "pref.alerts.criticalGate"
    /// Demo-only test alerts, "id=level,id=level".
    static let alertDemo = "pref.alerts.demo"
    // Printer options kept on this iPad (the P1S doesn't report them)
    static let autoRecovery = "pref.printer.autoRecovery"
    static let autoRefill = "pref.printer.autoRefill"

    /// Every key above, for "Reset all settings".
    static let all = [
        theme, accent, background, surface, motion, haptics, density,
        dashCamera, dashAMS, dashFans, dashDetails, keepAwake, temperatureUnit,
        printUseAMS, printTimelapse, printBedLeveling, printFlowCalibration, printVibration,
        printLayerInspect, confirmExplorePrint, previewBeforePrint, viewerHintSeen,
        viewerStartMode, pathColoring, pathSingleLayer, pathSpeed, cameraAutoStart, cameraFrameRate, lowPowerEffects, keepHistory,
        bannerDuration, successBanners, notifyWhenDue, notifyPlateCool, plateCoolC, failurePhoto, spoolmanOn, spoolmanURL,
        startScreen, sidebarOrder, sidebarHidden, librarySort,
        watchEnabled, watchSensitivity, watchAutoPause, watchNotify, watchUsePC,
        alertMinorHours, alertCriticalShare, alertCriticalGate, alertDemo,
    ] + [0, 1, 2, 3, 254].map(spoolmanLink)
}

// MARK: - Choices

/// What the 3D preview shows first for a sliced file.
enum ViewerStartMode: String, CaseIterable, Identifiable {
    case model, layers
    var id: String { rawValue }
    var title: String { self == .model ? "The model" : "The print path" }
}

/// The order of the library grid.
enum LibrarySort: String, CaseIterable, Identifiable {
    case added, name, lastPrinted, mostPrinted, printTime, size
    var id: String { rawValue }
    var title: String {
        switch self {
        case .added: "Recently added"
        case .name: "Name"
        case .lastPrinted: "Recently printed"
        case .mostPrinted: "Most printed"
        case .printTime: "Print time"
        case .size: "File size"
        }
    }

    func sorted(_ models: [SavedModel]) -> [SavedModel] {
        switch self {
        case .added: models.sorted { $0.addedUnix > $1.addedUnix }
        case .name: models.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .lastPrinted: models.sorted { ($0.lastPrintedUnix ?? 0, $0.addedUnix) > ($1.lastPrintedUnix ?? 0, $1.addedUnix) }
        case .mostPrinted: models.sorted { ($0.printCount, $0.addedUnix) > ($1.printCount, $1.addedUnix) }
        case .printTime: models.sorted { ($0.plates.first?.printMinutes ?? 0) < ($1.plates.first?.printMinutes ?? 0) }
        case .size: models.sorted { $0.fileSize > $1.fileSize }
        }
    }
}

/// How fast the layer view plays through the layers.
enum PathPlaySpeed: Int, CaseIterable, Identifiable {
    case slow = 6, normal = 12, fast = 30
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .slow: "Slow (6 layers a second)"
        case .normal: "Normal (12 layers a second)"
        case .fast: "Fast (30 layers a second)"
        }
    }
}

enum AppTheme: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: "Automatic"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

enum AccentChoice: String, CaseIterable, Identifiable {
    case blue, teal, green, orange, red, pink, purple, graphite
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var color: Color {
        switch self {
        case .blue: .blue
        case .teal: .teal
        case .green: .green
        case .orange: .orange
        case .red: .red
        case .pink: .pink
        case .purple: .purple
        case .graphite: Color(uiColor: .systemGray)
        }
    }
}

/// The accent colour from Settings › Appearance, for code that needs a
/// Color rather than the `.tint` style. Views that read it redraw when it
/// changes, because the store is observable. `Color.appAccent` would
/// stay on the asset catalogue's blue whatever the setting says.
@Observable
final class AccentStore {
    static let shared = AccentStore()

    private(set) var choice: AccentChoice
    @ObservationIgnored private var observer: NSObjectProtocol?

    private init() {
        choice = Self.stored()
        observer = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { _ in
            let now = AccentStore.stored()
            if now != AccentStore.shared.choice { AccentStore.shared.choice = now }
        }
    }

    private static func stored() -> AccentChoice {
        AccentChoice(rawValue: UserDefaults.standard.string(forKey: PrefKey.accent) ?? "") ?? .blue
    }
}

extension Color {
    static var appAccent: Color { AccentStore.shared.choice.color }
}

enum BackgroundStyle: String, CaseIterable, Identifiable {
    case plain, tinted
    var id: String { rawValue }
    var title: String {
        switch self {
        case .plain: "System"
        case .tinted: "Tinted"
        }
    }
}

enum SurfaceStyle: String, CaseIterable, Identifiable {
    case glass, solid
    var id: String { rawValue }
    var title: String {
        switch self {
        case .glass: "Glass"
        case .solid: "Solid"
        }
    }
}

enum MotionLevel: String, CaseIterable, Identifiable {
    case full, reduced
    var id: String { rawValue }
    var title: String {
        switch self {
        case .full: "Full"
        case .reduced: "Reduced"
        }
    }
}

enum Density: String, CaseIterable, Identifiable {
    case comfortable, compact
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    /// Vertical padding of one row in a panel.
    var rowPadding: CGFloat { self == .compact ? 8 : 11 }
    /// Space between panels on a screen.
    var sectionGap: CGFloat { self == .compact ? 16 : 22 }
}

enum KeepAwake: String, CaseIterable, Identifiable {
    case never, whilePrinting, always
    var id: String { rawValue }
    var title: String {
        switch self {
        case .never: "Never"
        case .whilePrinting: "While printing"
        case .always: "Always"
        }
    }
}

enum CameraFrameRate: String, CaseIterable, Identifiable {
    case full, balanced, saver
    var id: String { rawValue }
    var title: String {
        switch self {
        case .full: "Full"
        case .balanced: "15 fps"
        case .saver: "5 fps"
        }
    }
    /// Shortest gap between frames that are decoded and drawn. Frames that
    /// arrive sooner are dropped before decoding, so they cost no CPU.
    var minimumInterval: TimeInterval {
        switch self {
        case .full: 0
        case .balanced: 1.0 / 15
        case .saver: 1.0 / 5
        }
    }
}

/// How readily failure detection speaks up.
enum WatchSensitivityChoice: String, CaseIterable, Identifiable {
    case low, normal, high
    var id: String { rawValue }

    var title: String {
        switch self {
        case .low: "Low"
        case .normal: "Medium"
        case .high: "High"
        }
    }

    var detail: String {
        switch self {
        case .low: "Speaks up only for clear failures. Fewest false alarms."
        case .normal: "A balance that suits most prints."
        case .high: "Catches smaller problems sooner, with more false alarms."
        }
    }

    var ffi: WatchSensitivity {
        switch self {
        case .low: .low
        case .normal: .normal
        case .high: .high
        }
    }

    /// The confidence an alert needs before the print is paused for it.
    var pauseConfidence: Float {
        switch self {
        case .low: 0.85
        case .normal: 0.75
        case .high: 0.65
        }
    }
}

enum TemperatureUnit: String, CaseIterable, Identifiable {
    case celsius, fahrenheit
    var id: String { rawValue }
    var title: String { self == .celsius ? "Celsius (°C)" : "Fahrenheit (°F)" }
}

enum BannerDuration: String, CaseIterable, Identifiable {
    case short, normal, long
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    /// Seconds a banner stays up. Errors stay twice as long.
    func seconds(isError: Bool) -> Double {
        let base: Double = switch self {
        case .short: 2
        case .normal: 3
        case .long: 6
        }
        return isError ? base * 2 : base
    }
}

// MARK: - Reading preferences outside views

/// Preference values for code that isn't a view. Safe from any thread:
/// UserDefaults is thread-safe and these only read.
enum Prefs {
    private static var d: UserDefaults { .standard }

    private static func bool(_ key: String, _ fallback: Bool) -> Bool {
        // A value from a launch argument (`-key YES`) arrives as a string,
        // which `as? Bool` doesn't read; `bool(forKey:)` reads both.
        d.object(forKey: key) == nil ? fallback : d.bool(forKey: key)
    }

    private static func choice<T: RawRepresentable>(_ key: String, _ fallback: T) -> T where T.RawValue == String {
        d.string(forKey: key).flatMap(T.init(rawValue:)) ?? fallback
    }

    static var temperatureUnit: TemperatureUnit { choice(PrefKey.temperatureUnit, .fahrenheit) }
    static var bannerDuration: BannerDuration { choice(PrefKey.bannerDuration, .normal) }
    static var successBanners: Bool { bool(PrefKey.successBanners, true) }
    static var notifyWhenDue: Bool { bool(PrefKey.notifyWhenDue, false) }
    /// Tell the person once the bed has cooled after a print, while the app
    /// is open. Off until they turn it on.
    static var notifyPlateCool: Bool { bool(PrefKey.notifyPlateCool, false) }
    /// The bed temperature that counts as cool, in °C: 30, 35 or 40.
    static var plateCoolC: Int {
        let v = UserDefaults.standard.integer(forKey: PrefKey.plateCoolC)
        return [30, 35, 40].contains(v) ? v : 35
    }
    static var lowPowerEffects: Bool { bool(PrefKey.lowPowerEffects, true) }
    static var keepHistory: Bool { bool(PrefKey.keepHistory, true) }
    /// Save one camera picture with each failed print in History.
    static var failurePhoto: Bool { bool(PrefKey.failurePhoto, true) }
    /// Explore shows the 3D preview with a Print button once a model is
    /// ready, instead of starting it straight away.
    static var previewBeforePrint: Bool { bool(PrefKey.previewBeforePrint, true) }
    /// The camera frame rate, slowed to 5 fps in Low Power Mode when
    /// Settings › Performance says so.
    static var cameraFrameRate: CameraFrameRate {
        let chosen: CameraFrameRate = choice(PrefKey.cameraFrameRate, .full)
        if lowPowerEffects && ProcessInfo.processInfo.isLowPowerModeEnabled { return .saver }
        return chosen
    }
    static var watchEnabled: Bool { bool(PrefKey.watchEnabled, true) }
    static var watchSensitivity: WatchSensitivityChoice { choice(PrefKey.watchSensitivity, .normal) }
    static var watchAutoPause: Bool { bool(PrefKey.watchAutoPause, false) }
    static var watchNotify: Bool { bool(PrefKey.watchNotify, true) }
    static var watchUsePC: Bool { bool(PrefKey.watchUsePC, true) }
    static var demoActive: Bool {
        get { bool(PrefKey.demoActive, false) }
        set { d.set(newValue, forKey: PrefKey.demoActive) }
    }

    /// "quick" runs the demo printer ten times faster than a real one.
    static var demoPace: DemoPace {
        d.string(forKey: PrefKey.demoPace) == "realTime" ? .realTime : .quick
    }

    static var startScreen: Router.Section {
        let s: Router.Section = choice(PrefKey.startScreen, .dashboard)
        return Router.Section.visible().contains(s) ? s : .dashboard
    }

    /// Hidden sidebar sections, as stored ("camera,files").
    static func hiddenSections(_ raw: String) -> Set<Router.Section> {
        Set(raw.split(separator: ",").compactMap { Router.Section(rawValue: String($0)) })
            .subtracting(Router.Section.alwaysShown)
    }

    /// Sidebar order, as stored, with any section the stored list misses
    /// (for example one added in an update) at its default place.
    static func sectionOrder(_ raw: String) -> [Router.Section] {
        var seen = Set<Router.Section>()
        let cases = Router.Section.sidebarCases
        var out = raw.split(separator: ",").compactMap { Router.Section(rawValue: String($0)) }
            .filter { cases.contains($0) && seen.insert($0).inserted }
        for s in cases where !seen.contains(s) {
            let at = cases.firstIndex(of: s) ?? out.count
            out.insert(s, at: min(at, out.count))
        }
        return out
    }

    /// Forget every preference, back to the defaults.
    static func resetAll() {
        for key in PrefKey.all { d.removeObject(forKey: key) }
    }
}

extension Router.Section {
    /// Sections that can't be hidden, so Settings is always reachable.
    static let alwaysShown: Set<Router.Section> = [.dashboard, .settings]

    /// The sidebar as the person arranged it.
    static func visible(order: String? = nil, hidden: String? = nil) -> [Router.Section] {
        let d = UserDefaults.standard
        let order = order ?? d.string(forKey: PrefKey.sidebarOrder) ?? ""
        let hidden = Prefs.hiddenSections(hidden ?? d.string(forKey: PrefKey.sidebarHidden) ?? "")
        let arranged = Prefs.sectionOrder(order).filter { !hidden.contains($0) }
        // In the order the sidebar shows them: by group, the person's order
        // within each group, Settings last. ⌘1 to ⌘9 follow this.
        return Group.allCases.flatMap { g in arranged.filter { $0.group == g } }
    }
}

/// The print options to start from: the printer's defaults with the
/// person's choices in Settings › Printing on top.
func preferredPrintRequest(plate: UInt32) -> PrintRequest {
    var r = defaultPrintRequest(plate: plate)
    let d = UserDefaults.standard
    func pick(_ key: String, _ value: inout Bool) {
        if let v = d.object(forKey: key) as? Bool { value = v }
    }
    pick(PrefKey.printUseAMS, &r.useAms)
    pick(PrefKey.printTimelapse, &r.timelapse)
    pick(PrefKey.printBedLeveling, &r.bedLeveling)
    pick(PrefKey.printFlowCalibration, &r.flowCalibration)
    pick(PrefKey.printVibration, &r.vibrationCalibration)
    // First-layer inspection needs the X1's lidar; a P1S has none.
    r.layerInspect = false
    return r
}
