import Foundation
import Network
import Observation
import SwiftUI
import UIKit

/// The app's single source of truth for one printer.
///
/// Owns the Rust `PrinterSession`, turns its callbacks into observable
/// properties on the main actor, and stores settings (the access code goes in
/// the Keychain, everything else in UserDefaults).
@MainActor
@Observable
final class PrinterModel {
    private(set) var settings: PrinterSettings?
    private(set) var status: StatusSnapshot?
    /// True while `status` is the copy saved at the last run, shown at
    /// launch until the printer answers (as Discord draws the last screen
    /// first). Nothing acts on a saved status.
    private(set) var statusIsCached = false
    /// When the saved status was written.
    private(set) var cachedAt: Date?
    @ObservationIgnored private var lastCacheSave = Date.distantPast

    /// The few status facts the app's menus show. Kept apart from `status`
    /// and only assigned when they change, so the menu bar isn't rebuilt on
    /// every report from the printer.
    struct MenuFacts: Equatable {
        var lightOn: Bool?
        var paused = false
        var jobActive = false
        /// Print progress while a job runs, for the sidebar's badge.
        var percent: UInt8?
    }
    private(set) var menuFacts = MenuFacts()

    private func updateMenuFacts() {
        let facts = MenuFacts(lightOn: status?.chamberLight, paused: status?.state == .paused,
                              jobActive: status?.jobActive ?? false,
                              percent: status?.jobActive == true ? status?.percent : nil)
        if facts != menuFacts { menuFacts = facts }
    }
    private(set) var connection: ConnectionState = .closed
    /// The latest frame. Read it only in small views that draw the picture:
    /// it changes several times a second, and every view that reads it is
    /// redrawn each time.
    private(set) var cameraImage: UIImage? {
        didSet { if (cameraImage != nil) != hasCameraImage { hasCameraImage = cameraImage != nil } }
    }
    /// Whether there's a frame, which changes only when the first one arrives
    /// or the camera stops, for everything around the picture.
    private(set) var hasCameraImage = false
    private(set) var cameraMessage: String?
    /// A screen shows the camera. The stream itself can also run for
    /// failure detection with no screen showing it.
    private(set) var cameraRunning = false
    @ObservationIgnored private var streamOn = false
    @ObservationIgnored private var cameraWanted = false
    /// After the stream stopped by itself, detection waits until then
    /// before it tries again.
    @ObservationIgnored private var streamRetryAt: Date = .distantPast
    /// The person stopped the camera during this print: detection keeps to
    /// the printer's reports until the next print.
    @ObservationIgnored private var cameraOptOutJob: String?

    // MARK: Failure detection state

    /// The detector, in Rust. Fed with every status report and a camera
    /// frame about every two seconds while a print runs.
    @ObservationIgnored let watch: FailureWatch
    /// What detection sees now, for the dashboard.
    private(set) var watchVerdict: WatchVerdict?
    /// An alert waiting for the person, shown as a sheet.
    var watchAlert: WatchFinding?
    /// Kinds already alerted (and paused for) in this print.
    @ObservationIgnored private var alertedKinds: Set<WatchFindingKind> = []
    @ObservationIgnored private var pausedKinds: Set<WatchFindingKind> = []
    @ObservationIgnored private var watchJob: String?
    /// The unit last given to the watcher, so its messages match the app's.
    @ObservationIgnored private var watchFahrenheit: Bool?

    /// Short message shown in a banner, e.g. "Paused" or an error.
    var banner: Banner?
    /// Name of the command in flight, to disable buttons and show a spinner.
    private(set) var pending: String?

    /// The file this app last started, so the dashboard can follow the
    /// print layer by layer in 3D. Cleared when that print ends.
    struct SentJob: Identifiable {
        let source: ModelPreview.Source
        let name: String
        var id: String { source.key }
    }
    var lastSent: SentJob?

    private var session: PrinterSession?
    private var observer: ObserverBridge?
    private var camera: CameraBridge?
    private let pathMonitor = NWPathMonitor()
    @ObservationIgnored private var wasOnline = true
    @ObservationIgnored private var plateWatch: PlateCoolWatch?
    @ObservationIgnored private var plateWatchC = 0

    /// Called on the main actor after every status update (the print queue
    /// listens here).
    @ObservationIgnored var onStatusChange: (@MainActor () -> Void)?

    /// The live session, for the print queue.
    var currentSession: PrinterSession? { session }

    struct Banner: Identifiable, Equatable {
        let id = UUID()
        let text: String
        let isError: Bool
        /// Set when the banner confirms an edit that can be undone: the
        /// banner then has an Undo button.
        var undo: UndoHistory?
        /// The step that Undo takes back; see `UndoHistory.lastStepID`.
        var undoStep: UUID?

        /// Undo still takes back this banner's edit, not a later one.
        /// Main actor: `UndoHistory` is, and this nested struct isn't.
        @MainActor var canUndo: Bool {
            guard let undo else { return false }
            return undo.lastStepID == undoStep
        }

        static func == (a: Banner, b: Banner) -> Bool { a.id == b.id }
    }

    init() {
        watch = FailureWatch(sensitivity: Prefs.watchSensitivity.ffi)
        if Prefs.demoActive {
            // The demo printer's ports change on every launch, so it is
            // started afresh rather than read back from the settings store.
            startingDemo = true
            Task { await self.startDemo() }
        } else {
            settings = SettingsStore.load()
            if let settings { connect(settings) }
        }
        // When Wi-Fi comes back (or changes), check the link at once instead
        // of waiting for the reconnect timer.
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            Task { @MainActor in self?.networkChanged(online: online) }
        }
        pathMonitor.start(queue: DispatchQueue(label: "p1s.network"))
        loadCachedStatus()
    }

    // MARK: Saved status

    private var cacheKey: String? {
        if Prefs.demoActive { return "demo" }
        guard let serial = settings?.serial, !serial.isEmpty else { return nil }
        return serial
    }

    private static func cacheURL(_ key: String) -> URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let safe = key.filter { $0.isLetter || $0.isNumber }
        return base.appendingPathComponent("status-\(safe.isEmpty ? "printer" : safe).json")
    }

    /// Shows the last saved report straight away, marked as saved, so the
    /// first screen has something real on it before the printer answers.
    private func loadCachedStatus() {
        guard status == nil, let key = cacheKey, let url = Self.cacheURL(key),
              let data = try? Data(contentsOf: url),
              let saved = statusFromCache(bytes: data), saved.hasData else { return }
        status = saved
        statusIsCached = true
        cachedAt = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        updateMenuFacts()
    }

    /// Writes the printer's latest full report for the next launch. Done at
    /// most once a minute while reports come in, and when the app goes to
    /// the background.
    func saveStatusCache(force: Bool = false) {
        guard !statusIsCached, status != nil, let session, let key = cacheKey, let url = Self.cacheURL(key) else { return }
        guard force || Date().timeIntervalSince(lastCacheSave) > 60 else { return }
        lastCacheSave = Date()
        let data = session.statusCache()
        guard !data.isEmpty else { return }
        Task.detached(priority: .utility) {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }

    private func networkChanged(online: Bool) {
        defer { wasOnline = online }
        if online && !wasOnline { wake() }
    }

    /// The app came back to the foreground or the network changed: make sure
    /// the link is alive and the status is fresh. A link that died while the
    /// iPad slept is replaced within a few seconds.
    func wake() {
        guard let session else { return }
        Task { _ = await session.wake() }
    }

    /// Seconds since the printer last reported, if it has.
    func secondsSinceUpdate() -> UInt32? {
        session?.secondsSinceUpdate()
    }

    var isConfigured: Bool { settings != nil || startingDemo }

    // MARK: Demo printer

    /// The simulated P1S built into the app is in use. It runs on this iPad
    /// and nothing goes over the network.
    var isDemo: Bool { settings.map { isDemoPrinter(serial: $0.serial) } ?? startingDemo }
    /// The demo printer is starting up (at launch, before it has ports).
    private(set) var startingDemo = false

    /// Switch to the demo printer. A real printer's saved settings are kept,
    /// so leaving the demo goes straight back to it.
    func useDemoPrinter() async {
        Prefs.demoActive = true
        startingDemo = true
        await startDemo()
    }

    /// The real printer's settings: the ones in use, or while the demo runs,
    /// the ones saved for when it stops.
    var savedPrinter: PrinterSettings? { isDemo ? SettingsStore.load() : settings }

    /// Stop the demo and go back to the real printer, or to setup if there
    /// is none.
    func leaveDemoPrinter() {
        Prefs.demoActive = false
        startingDemo = false
        disconnect()
        stopDemoPrinter()
        settings = SettingsStore.load()
        if let settings { connect(settings) }
    }

    private func startDemo() async {
        do {
            let s = try await startDemoPrinter(pace: Prefs.demoPace)
            startingDemo = false
            connect(s)
        } catch {
            startingDemo = false
            Prefs.demoActive = false
            settings = SettingsStore.load()
            if let settings { connect(settings) }
            show(error)
        }
    }

    /// Make something happen on the demo printer, such as a filament runout.
    func trigger(_ event: DemoEvent) {
        do {
            try triggerDemoEvent(event: event)
        } catch {
            show(error)
        }
    }

    var isConnected: Bool {
        if case .connected = connection { return true }
        return false
    }

    // MARK: Connection

    func connect(_ newSettings: PrinterSettings) {
        // Reconnecting to the same printer keeps the saved status on screen
        // until the first live report, instead of flashing the waiting page.
        let oldKey = cacheKey
        let kept = statusIsCached ? (status, cachedAt) : nil
        disconnect()
        settings = newSettings
        if let kept, let saved = kept.0, oldKey != nil, oldKey == cacheKey {
            status = saved
            statusIsCached = true
            cachedAt = kept.1
            updateMenuFacts()
        }
        do {
            let session = try PrinterSession(settings: newSettings)
            let bridge = ObserverBridge(model: self)
            session.setObserver(observer: bridge)
            self.session = session
            self.observer = bridge
        } catch {
            connection = .closed
            show(error)
        }
    }

    /// Save settings and connect with them.
    func save(_ newSettings: PrinterSettings) throws {
        try validateSettings(settings: newSettings)
        var s = newSettings
        // A different printer: trust its certificate afresh, unless it's a
        // saved printer coming back with the certificate it was trusted with.
        let known = SettingsStore.savedPrinters().contains { $0.serial == s.serial && $0.certFingerprint == s.certFingerprint }
        if let old = savedPrinter, old.serial != s.serial, !known { s.certFingerprint = nil }
        try SettingsStore.save(s)
        if Prefs.demoActive {
            Prefs.demoActive = false
            stopDemoPrinter()
        }
        connect(s)
    }

    /// Switch to another saved printer, keeping the certificate it was
    /// trusted with.
    func switchPrinter(to other: PrinterSettings) {
        do {
            try SettingsStore.save(other)
        } catch {
            show(error)
            return
        }
        if Prefs.demoActive {
            Prefs.demoActive = false
            stopDemoPrinter()
        }
        settings = other
        connect(other)
    }

    func disconnect() {
        cameraWanted = false
        endStream()
        if let session {
            Task { await session.close() }
        }
        session = nil
        observer = nil
        status = nil
        statusIsCached = false
        updateMenuFacts()
        connection = .closed
        // Nothing from the old printer carries over to the next one.
        cameraImage = nil
        cameraMessage = nil
        watchVerdict = nil
        watchAlert = nil
        watchJob = nil
        lastSent = nil
        homed = false
        toolhead = .unknown
        commandStates = [:]
    }

    func reconnect() {
        if let settings { connect(settings) }
    }

    /// After the printer was replaced or reset: trust its new certificate.
    func forgetCertificate() {
        guard !isDemo, var s = settings else { return }
        s.certFingerprint = nil
        try? SettingsStore.save(s)
        connect(s)
    }

    func removePrinter() {
        if isDemo {
            leaveDemoPrinter()
            return
        }
        disconnect()
        SettingsStore.clear()
        settings = nil
    }

    /// Callbacks from a session that was replaced (`connect`, `disconnect`)
    /// can still arrive while it closes; only the current bridge counts.
    fileprivate func isCurrent(_ bridge: ObserverBridge) -> Bool { bridge === observer }

    fileprivate func receive(_ state: ConnectionState) {
        connection = state
        if case .connected = state, !isDemo, let session, var s = settings {
            // Persist the fingerprint learnt on the first connection.
            let learnt = session.settings().certFingerprint
            if s.certFingerprint == nil, let learnt {
                s.certFingerprint = learnt
                settings = s
                try? SettingsStore.save(s)
            }
        }
    }

    fileprivate func receive(_ snapshot: StatusSnapshot) {
        // Detection sees every report, repeats included: they are what
        // tells it a layer has stalled.
        watchStatus(snapshot)
        // The first live report replaces the saved one, even if it's equal.
        if statusIsCached {
            statusIsCached = false
            cachedAt = nil
            status = nil
        }
        defer { saveStatusCache() }
        // The printer repeats its full report about once a second even when
        // nothing moved. Assigning an equal value would still invalidate
        // every view that reads `status`, so identical reports stop here.
        guard snapshot != status else { return }
        let previous = status
        status = snapshot
        Perf.shared.markOnce("launch.firstStatus")
        updateMenuFacts()
        if previous?.jobActive == true, !snapshot.jobActive { lastSent = nil }
        // A print homes and moves the axes itself; the app's record of where
        // they are no longer holds either way.
        if previous?.jobActive != snapshot.jobActive {
            homed = false
            toolhead = .unknown
        }
        if let closed = PrintHistory.shared.observe(previous: previous, current: snapshot), closed.outcome == .failed {
            // Seen live only when the last report still had it running.
            captureFailurePhoto(closed.id, late: previous?.jobActive != true)
        }
        SpoolStore.shared.sync(snapshot)
        watchPlate(snapshot)
        LiveProgress.shared.observe(snapshot)
        onStatusChange?()
    }

    // MARK: Commands

    /// Where one control's last command stands. "Confirmed" means the
    /// printer acknowledged the command, not that the machine has reached
    /// the state (a heater can be confirmed and still warming up).
    enum CommandState: Equatable {
        case sending
        case confirmed(Date)
        /// Sent, but the printer hasn't acknowledged it yet.
        case unverified(Date)
        case refused(String)
    }

    /// The last command of each control, by a key such as "nozzle".
    private(set) var commandStates: [String: CommandState] = [:]

    /// Whether the axes were homed in this connection, so moves know where
    /// they are. Cleared on disconnect and when a print starts or ends.
    private(set) var homed = false

    /// Where the toolhead is, as far as the app knows. The P1S doesn't
    /// report its position, so an axis is only known after a move to a
    /// position (Go to), and relative moves are added to it from there.
    /// The printer's own soft limits stop moves at the edge, so a known
    /// axis is clamped to the travel as well.
    struct Toolhead: Equatable {
        var x: Double?
        var y: Double?
        var z: Double?
        static let unknown = Toolhead()
    }
    private(set) var toolhead = Toolhead.unknown

    /// After moves the app can't follow exactly.
    func forgetToolhead() { toolhead = .unknown }

    /// Note a move the printer accepted.
    func noteMove(relative d: (Double, Double, Double)? = nil, to p: (Double?, Double?, Double?)? = nil) {
        let travel = printerTravel()
        func clamp(_ v: Double, _ hi: Float) -> Double { min(max(v, 0), Double(hi)) }
        var t = toolhead
        if let d {
            t.x = t.x.map { clamp($0 + d.0, travel.xMax) }
            t.y = t.y.map { clamp($0 + d.1, travel.yMax) }
            t.z = t.z.map { clamp($0 + d.2, travel.zMax) }
        }
        if let p {
            if let x = p.0 { t.x = clamp(x, travel.xMax) }
            if let y = p.1 { t.y = clamp(y, travel.yMax) }
            if let z = p.2 { t.z = clamp(z, travel.zMax) }
        }
        toolhead = t
    }

    /// Run a printer command with a spinner and a banner on failure. With a
    /// `key`, the control's state is kept for its own status line, and a
    /// second press while the first is still sending is ignored.
    func perform(_ label: String, key: String? = nil, success: String? = nil,
                 then: (@MainActor () -> Void)? = nil,
                 _ op: @escaping (PrinterSession) async throws -> CommandResult) {
        guard let session else {
            show(text: "Not connected to the printer", isError: true)
            if let key { commandStates[key] = .refused("Not connected") }
            return
        }
        if let key {
            if commandStates[key] == .sending { return }
            commandStates[key] = .sending
        }
        // Keyed commands show their own state; only the others use the
        // shared spinner, so two keyed commands can't clear each other's.
        if key == nil { pending = label }
        Diagnostics.shared.note("Command: \(label)")
        Task {
            defer { if key == nil { pending = nil } }
            do {
                let result = try await op(session)
                then?()
                switch result {
                case .confirmed:
                    if let key { commandStates[key] = .confirmed(Date()) }
                    if key == "home" {
                        homed = true
                        toolhead = .unknown
                    }
                    if let success, key == nil { show(text: success, isError: false) }
                case .sent:
                    if let key { commandStates[key] = .unverified(Date()) }
                    // The printer often answers a home late; the status line
                    // says it's unconfirmed, and moves are allowed.
                    if key == "home" { homed = true }
                    if key == nil { show(text: "\(label): sent, waiting for the printer to report it", isError: false) }
                }
            } catch {
                if let key { commandStates[key] = .refused(describe(error)) }
                show(error)
            }
        }
    }

    func refresh() async {
        try? await session?.refresh()
    }

    func preview(_ data: Data, plate: UInt32?) throws -> PrintPreview {
        if let session { return try session.previewPrint(bytes: data, plate: plate) }
        return try previewFile(bytes: data, plate: plate)
    }

    /// The same, read away from the main thread: a large 3MF took long
    /// enough to parse that the screen froze while it did.
    func previewInBackground(_ data: Data, plate: UInt32?) async throws -> PrintPreview {
        let session = session
        return try await Task.detached(priority: .userInitiated) {
            if let session { return try session.previewPrint(bytes: data, plate: plate) }
            return try previewFile(bytes: data, plate: plate)
        }.value
    }

    func startPrint(_ data: Data, fileName: String, request: PrintRequest,
                    progress: @escaping @MainActor (Double) -> Void) async throws -> CommandResult {
        guard let session else { throw P1sError.NotConnected(message: "Not connected to the printer") }
        // The upload reports every chunk; a hop to the main actor for each
        // would queue thousands of updates for a large file. Only whole
        // tenths of a percent, and the end, go through.
        let bridge = ProgressBridge { sent, total in
            let fraction = total == 0 ? 0 : Double(sent) / Double(total)
            Task { @MainActor in progress(fraction) }
        }
        let result = try await session.printFile(bytes: data, fileName: fileName, request: request, progress: bridge)
        lastSent = SentJob(source: .file(name: fileName, data: data, plate: request.plate), name: fileName)
        watchForStart()
        return result
    }

    func listFiles() async throws -> [SdFile] {
        guard let session else { throw P1sError.NotConnected(message: "Not connected to the printer") }
        return try await session.listFiles()
    }

    func downloadFile(_ name: String) async throws -> Data {
        guard let session else { throw P1sError.NotConnected(message: "Not connected to the printer") }
        return try await session.downloadFile(name: name)
    }

    /// Print a file that is already on the SD card, without uploading it again.
    func printSdFile(_ data: Data, sdName: String, request: PrintRequest) async throws -> CommandResult {
        guard let session else { throw P1sError.NotConnected(message: "Not connected to the printer") }
        let result = try await session.printSdFile(bytes: data, sdName: sdName, request: request)
        lastSent = SentJob(source: .file(name: sdName, data: data, plate: request.plate), name: sdName)
        watchForStart()
        return result
    }

    /// A printer that takes the file but never starts it, with no error, is
    /// almost always Developer Mode: off, or on but not applied until a
    /// restart. Other apps found the same. Say so after a minute and a half
    /// rather than leave the screen saying it was sent.
    private func watchForStart() {
        guard !isDemo else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(90))
            guard let self, let s = self.status, self.isConnected else { return }
            let idle = s.state == .idle || s.state == .finished || s.state == .unknown
            let explained = s.errorCode != nil || s.alerts.contains { $0.code == "0500_0500_0001_0007" }
            guard idle, !explained else { return }
            Diagnostics.shared.note("Print sent 90 s ago but the printer is still \(s.stateLabel)")
            self.show(text: "The printer took the file but hasn't started printing. If Developer Mode was just turned on, switch the printer off and on again, then start the print from the SD card screen.", isError: true)
        }
    }

    func deleteFile(_ name: String) async throws {
        guard let session else { throw P1sError.NotConnected(message: "Not connected to the printer") }
        try await session.deleteFile(name: name)
    }

    // MARK: Camera

    /// Which screen started the camera, when it says; see `stopCamera`.
    @ObservationIgnored private var cameraOwner: UUID?

    /// A screen wants the camera.
    func startCamera(owner: UUID? = nil) {
        cameraOwner = owner
        cameraWanted = true
        cameraMessage = nil
        if cameraOptOutJob != nil { cameraOptOutJob = nil }
        ensureStream()
        camera?.setDisplayInterval(Prefs.cameraFrameRate.minimumInterval)
        cameraRunning = streamOn
    }

    /// The screen is done with the camera, or the person pressed Stop. The
    /// stream keeps running when detection is watching a print and the
    /// person didn't stop it themselves.
    /// With `owner`, only stops when that screen still has the camera, so a
    /// screen closing after another one opened it doesn't turn it off.
    func stopCamera(byPerson: Bool = false, owner: UUID? = nil) {
        if let owner, owner != cameraOwner { return }
        cameraOwner = nil
        cameraWanted = false
        cameraRunning = false
        if byPerson, let job = status?.jobName { cameraOptOutJob = job }
        if watchNeedsCamera {
            camera?.setDisplayInterval(.infinity)
        } else {
            endStream()
        }
    }

    /// The app went to the background: everything stops.
    func suspendCamera() {
        cameraWanted = false
        endStream()
    }

    private func ensureStream() {
        guard let session, !streamOn else { return }
        let bridge = CameraBridge(model: self, watch: watch,
                                  displayInterval: cameraWanted ? Prefs.cameraFrameRate.minimumInterval : .infinity)
        bridge.setWatching(watchActive)
        camera = bridge
        streamOn = true
        session.startCamera(observer: bridge)
    }

    private func endStream() {
        if streamOn { session?.stopCamera() }
        camera = nil
        streamOn = false
        cameraRunning = false
    }

    /// Receives a frame that `CameraBridge` already decoded off the main
    /// thread; this only swaps the pointer the camera view draws.
    fileprivate func receiveFrame(_ image: UIImage, from bridge: CameraBridge) {
        guard cameraRunning, bridge === camera else { return }
        cameraImage = image
    }

    fileprivate func cameraStopped(_ message: String, from bridge: CameraBridge) {
        // A stream stopped before the camera was started again must not
        // mark the new one stopped.
        guard bridge === camera else { return }
        streamOn = false
        camera = nil
        cameraRunning = false
        cameraMessage = message
        streamRetryAt = Date().addingTimeInterval(30)
    }

    // MARK: Failure detection

    /// Detection is on and a print is under way.
    private var watchActive: Bool {
        guard Prefs.watchEnabled, isConnected, let s = status, s.jobActive else { return false }
        return s.state == .printing || s.state == .preparing || s.state == .paused
    }

    /// Detection wants camera frames now.
    private var watchNeedsCamera: Bool {
        guard watchActive, let s = status, s.state == .printing else { return false }
        return cameraOptOutJob == nil || cameraOptOutJob != s.jobName
    }

    func setWatchSensitivity(_ choice: WatchSensitivityChoice) {
        watch.setSensitivity(sensitivity: choice.ffi)
        refreshVerdict()
    }

    private func watchStatus(_ snapshot: StatusSnapshot) {
        let fahrenheit = Prefs.temperatureUnit == .fahrenheit
        if fahrenheit != watchFahrenheit {
            watch.setFahrenheit(fahrenheit: fahrenheit)
            watchFahrenheit = fahrenheit
        }
        if snapshot.jobName != watchJob {
            watchJob = snapshot.jobName
            alertedKinds = []
            pausedKinds = []
            watchAlert = nil
            if cameraOptOutJob != snapshot.jobName { cameraOptOutJob = nil }
        }
        watch.updateStatus(status: snapshot)
        let active = watchActive
        camera?.setWatching(active)
        if watchNeedsCamera, !streamOn, Date() >= streamRetryAt {
            ensureStream()
        } else if streamOn, !cameraWanted, !watchNeedsCamera {
            endStream()
        }
        if active || watchVerdict != nil { refreshVerdict() }
    }

    /// A frame went into the detector on the camera thread.
    fileprivate func watchFrameAdded(from bridge: CameraBridge) {
        guard bridge === camera else { return }
        refreshVerdict()
    }

    private func refreshVerdict() {
        guard Prefs.watchEnabled, status?.jobActive == true else {
            if watchVerdict != nil { watchVerdict = nil }
            return
        }
        let verdict = watch.verdict()
        if verdict != watchVerdict { watchVerdict = verdict }
        guard let worst = verdict.findings.first, worst.level == .alert,
              !alertedKinds.contains(worst.kind) else { return }
        alertedKinds.insert(worst.kind)
        watchAlert = worst
        FailureNotifier.post(worst, job: status?.jobName)
        let sensitivity = Prefs.watchSensitivity
        if Prefs.watchAutoPause, status?.state == .printing,
           worst.confidence >= sensitivity.pauseConfidence, !pausedKinds.contains(worst.kind) {
            pausedKinds.insert(worst.kind)
            perform("Pause", success: "Paused: \(worst.title.lowercased())") { try await $0.pause() }
        }
    }

    /// The person says this finding is wrong for the print in hand.
    func ignoreFinding(_ kind: WatchFindingKind) {
        watch.dismiss(kind: kind)
        if watchAlert?.kind == kind { watchAlert = nil }
        refreshVerdict()
    }

    // MARK: Banners

    /// One camera picture for a failed print's History entry. Uses the
    /// camera as it is when a screen already shows it; otherwise runs it just
    /// long enough for one new frame (10 seconds at most), then stops it.
    private func captureFailurePhoto(_ id: UUID, late: Bool) {
        guard Prefs.failurePhoto else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let owner = UUID()
            let alreadyOn = cameraRunning
            let before = cameraImage
            if !alreadyOn { startCamera(owner: owner) }
            var taken: UIImage?
            for _ in 0..<40 {
                try? await Task.sleep(for: .milliseconds(250))
                if let image = cameraImage, image !== before { taken = image; break }
                if cameraMessage != nil { break }
            }
            if !alreadyOn { stopCamera(owner: owner) }
            if let taken { FailurePhotos.save(taken, for: id, late: late) } else { FailurePhotos.markUnavailable(id) }
        }
    }

    /// The plate cooled alert: armed when a print finishes while the app is
    /// open, fired once when the bed drops below the chosen temperature.
    private func watchPlate(_ snapshot: StatusSnapshot) {
        guard Prefs.notifyPlateCool else {
            plateWatch = nil
            return
        }
        let threshold = Prefs.plateCoolC
        if plateWatch == nil || plateWatchC != threshold {
            plateWatch = PlateCoolWatch(thresholdC: Float(threshold))
            plateWatchC = threshold
        }
        guard plateWatch?.update(status: snapshot) == true else { return }
        let name = snapshot.jobName.flatMap { $0.isEmpty ? nil : $0 } ?? "The print"
        show(text: "The plate has cooled. \(name) should come off easily.", isError: false, force: true)
        PrintNotifier.plateCooled(job: snapshot.jobName, celsius: threshold)
    }

    func show(_ error: Error) {
        show(text: describe(error), isError: true)
    }

    /// Show a banner. Confirmations can be turned off in Settings › Alerts;
    /// errors always show. How long they stay is set there too.
    func show(text: String, isError: Bool, force: Bool = false, undo: UndoHistory? = nil) {
        // An edit that can be undone always says so, so the Undo button is there.
        if !isError && !force && undo == nil && !Prefs.successBanners { return }
        let banner = Banner(text: text, isError: isError, undo: undo, undoStep: undo?.lastStepID)
        self.banner = banner
        // VoiceOver doesn't move to the banner, so it's read out; errors
        // first, ahead of anything else queued.
        let spoken = NSAttributedString(string: undo == nil ? text : "\(text). Undo available.",
                                        attributes: [.accessibilitySpeechAnnouncementPriority:
                                                        isError ? UIAccessibilityPriority.high : UIAccessibilityPriority.default])
        UIAccessibility.post(notification: .announcement, argument: spoken)
        // With VoiceOver or Switch Control, a banner with Undo stays until
        // it's closed or replaced: its Undo can't be reached in 3 seconds.
        if undo != nil, UIAccessibility.isVoiceOverRunning || UIAccessibility.isSwitchControlRunning { return }
        let seconds = Prefs.bannerDuration.seconds(isError: isError)
        Task {
            try? await Task.sleep(for: .seconds(seconds))
            if self.banner == banner { self.banner = nil }
        }
    }
}

/// Plain-language text for errors from Rust.
func describe(_ error: Error) -> String {
    guard let e = error as? P1sError else { return error.localizedDescription }
    let message: String
    switch e {
    case .Invalid(let m), .NotConnected(let m), .WrongAccessCode(let m), .CertificateChanged(let m),
         .Refused(let m), .Busy(let m), .NotPrintable(let m), .Network(let m),
         .NeedsKey(let m, _), .NeedsSlicer(let m), .Slicer(let m):
        message = m
    }
    let plain = plainLanguage(message)
    if plain != message { Diagnostics.shared.note("Error shown as \"\(plain)\"; raw: \(message)") }
    guard let first = plain.first else { return plain }
    return first.uppercased() + plain.dropFirst()
}

/// Network and file errors from the libraries come in their own words
/// ("Connection refused (os error 61)", "FTP server said 550"). This turns
/// the common ones into what happened and what to do; the raw text goes to
/// Diagnostics.
func plainLanguage(_ raw: String) -> String {
    let lower = raw.lowercased()
    let reach = "Check that it's on and on the same Wi-Fi as this iPad, then try again."
    if lower.contains("connection refused") || lower.contains("os error 61") {
        return "The printer turned down the connection. \(reach)"
    }
    if lower.contains("host is unreachable") || lower.contains("no route to host") || lower.contains("network is unreachable")
        || lower.contains("os error 65") || lower.contains("os error 51") {
        return "Can't reach the printer on the network. \(reach) If you turned down Local Network access for PrintDeck, turn it on in the iPad's Settings, Privacy & Security, Local Network."
    }
    if lower.contains("ftp server didn't answer") || lower.contains("timed out") || lower.contains("os error 60") {
        return "The printer didn't answer in time. Check the IP address matches the one on the printer's WLAN page. \(reach)"
    }
    if lower.contains("ftp server said 550") || lower.contains("ftp server said 552") || lower.contains("ftp server said 553") {
        return "The printer couldn't save the file. Its microSD card may be full, locked or missing."
    }
    if lower.contains("unexpected ftp reply") || lower.contains("ftp server said") {
        return "The file transfer to the printer failed. Try again; if it keeps failing, restart the printer."
    }
    if lower.hasPrefix("mqtt client error") || lower == "connection closed" {
        return "The connection to the printer dropped. The app reconnects by itself."
    }
    if lower.contains("damaged 3mf") || lower.contains("the 3mf model is damaged") || lower.contains("damaged zip")
        || lower.contains("not a zip file") || lower.contains("damaged amf") || lower.contains("the amf xml is damaged")
        || lower.contains("the gltf json is damaged") || lower.contains("damaged archive entry") {
        return "This file is damaged, or isn't a kind the app can read."
    }
    var text = raw
    if text.lowercased().hasPrefix("camera: ") { text = String(text.dropFirst("camera: ".count)) }
    if text.lowercased().hasPrefix("network error: ") { text = String(text.dropFirst("network error: ".count)) }
    text = text.replacingOccurrences(of: "LAN Only Mode is on", with: "LAN-only Mode and Developer Mode are on (printer Settings › WLAN)")
    text = text.replacingOccurrences(of: "`", with: "")
    // "within 30s" reads better as "within 30 seconds".
    if let regex = try? NSRegularExpression(pattern: "\\b(\\d+(?:\\.\\d+)?)s\\b") {
        let range = NSRange(text.startIndex..., in: text)
        for m in regex.matches(in: text, range: range).reversed() {
            guard let r = Range(m.range, in: text), let n = Range(m.range(at: 1), in: text) else { continue }
            let number = String(text[n])
            text.replaceSubrange(r, with: number == "1" ? "1 second" : "\(number) seconds")
        }
    }
    return text
}

// MARK: - Bridges from Rust callbacks (background threads) to the main actor

private final class ObserverBridge: PrinterObserver, @unchecked Sendable {
    private weak var model: PrinterModel?
    init(model: PrinterModel) { self.model = model }

    func onStatus(status: StatusSnapshot) {
        Task { @MainActor [weak model, self] in
            guard let model, model.isCurrent(self) else { return }
            model.receive(status)
        }
    }

    func onConnection(state: ConnectionState) {
        Task { @MainActor [weak model, self] in
            guard let model, model.isCurrent(self) else { return }
            model.receive(state)
        }
    }
}

/// Camera frames arrive on a Rust thread as JPEG bytes. Decoding a 1080p
/// JPEG takes several milliseconds on an A14, so it happens here, on the
/// callback thread, downsampled to the longest side the screen can show.
/// While one frame is still being decoded or waiting for the main actor,
/// newer frames are dropped rather than queued, so a slow moment never
/// builds a backlog of stale pictures in memory.
///
/// While a print runs, about one frame every two seconds also goes to the
/// failure detector, here on the same thread (it decodes at 320 pixels
/// wide, about a millisecond).
private final class CameraBridge: CameraObserver, @unchecked Sendable {
    private weak var model: PrinterModel?
    private let watch: FailureWatch
    private let lock = NSLock()
    private var inFlight = false
    private var lastAccepted: TimeInterval = 0
    private var lastWatched: TimeInterval = 0
    private var watching = false
    /// From Settings › Camera › Frame rate; 0 keeps every frame, infinity
    /// shows none (only detection uses the stream).
    private var displayInterval: TimeInterval
    /// Longest side in pixels. 1280 covers the camera card on an iPad 10th gen
    /// (2360 x 1640 screen, the card is under half the width) with margin.
    private let maxPixel: CGFloat = 1280
    private static let watchInterval: TimeInterval = 2

    init(model: PrinterModel, watch: FailureWatch, displayInterval: TimeInterval) {
        self.model = model
        self.watch = watch
        self.displayInterval = displayInterval
    }

    func setDisplayInterval(_ interval: TimeInterval) {
        lock.lock()
        displayInterval = interval
        lock.unlock()
    }

    func setWatching(_ on: Bool) {
        lock.lock()
        watching = on
        lock.unlock()
    }

    func onFrame(jpeg: Data) {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        let feedWatch = watching && now - lastWatched >= Self.watchInterval
        if feedWatch { lastWatched = now }
        let show = !inFlight && displayInterval.isFinite && now - lastAccepted >= displayInterval
        if show {
            inFlight = true
            lastAccepted = now
        }
        lock.unlock()

        if feedWatch {
            PCServerClient.shared.analyse(jpeg: jpeg, into: watch) { [weak self] in
                guard let self else { return }
                Task { @MainActor [weak model = self.model] in model?.watchFrameAdded(from: self) }
            }
        }
        guard show else { return }
        guard let image = ImageDecoder.downsample(jpeg, maxPixel: maxPixel) else {
            finish()
            return
        }
        Task { @MainActor [weak self, weak model] in
            if let self { model?.receiveFrame(image, from: self) }
            self?.finish()
        }
    }

    private func finish() {
        lock.lock()
        inFlight = false
        lock.unlock()
    }

    func onCameraStopped(message: String) {
        Task { @MainActor [weak model, weak self] in
            if let self { model?.cameraStopped(message, from: self) }
        }
    }
}

private final class ProgressBridge: ProgressObserver, @unchecked Sendable {
    private let handler: (UInt64, UInt64) -> Void
    private let lock = NSLock()
    private var lastStep: UInt64 = .max
    init(_ handler: @escaping (UInt64, UInt64) -> Void) { self.handler = handler }
    func onProgress(sentBytes: UInt64, totalBytes: UInt64) {
        let step = totalBytes == 0 ? 0 : sentBytes * 1000 / totalBytes
        lock.lock()
        let changed = step != lastStep
        lastStep = step
        lock.unlock()
        if changed || sentBytes == totalBytes { handler(sentBytes, totalBytes) }
    }
}
