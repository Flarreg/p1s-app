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
    private(set) var connection: ConnectionState = .closed
    private(set) var cameraImage: UIImage?
    private(set) var cameraMessage: String?
    private(set) var cameraRunning = false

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
        disconnect()
        settings = newSettings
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
        // A different printer: trust its certificate afresh.
        if let old = savedPrinter, old.serial != s.serial { s.certFingerprint = nil }
        try SettingsStore.save(s)
        if Prefs.demoActive {
            Prefs.demoActive = false
            stopDemoPrinter()
        }
        connect(s)
    }

    func disconnect() {
        stopCamera()
        if let session {
            Task { await session.close() }
        }
        session = nil
        observer = nil
        status = nil
        connection = .closed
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
        // The printer repeats its full report about once a second even when
        // nothing moved. Assigning an equal value would still invalidate
        // every view that reads `status`, so identical reports stop here.
        guard snapshot != status else { return }
        let previous = status
        status = snapshot
        if previous?.jobActive == true, !snapshot.jobActive { lastSent = nil }
        PrintHistory.shared.observe(previous: previous, current: snapshot)
        onStatusChange?()
    }

    // MARK: Commands

    /// Run a printer command with a spinner and a banner on failure.
    func perform(_ label: String, success: String? = nil,
                 _ op: @escaping (PrinterSession) async throws -> CommandResult) {
        guard let session else {
            show(text: "Not connected to the printer", isError: true)
            return
        }
        pending = label
        Task {
            defer { pending = nil }
            do {
                let result = try await op(session)
                switch result {
                case .confirmed:
                    if let success { show(text: success, isError: false) }
                case .sent:
                    show(text: "\(label): sent, waiting for the printer to report it", isError: false)
                }
            } catch {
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

    func startPrint(_ data: Data, fileName: String, request: PrintRequest,
                    progress: @escaping @MainActor (Double) -> Void) async throws -> CommandResult {
        guard let session else { throw P1sError.NotConnected(message: "Not connected to the printer") }
        let bridge = ProgressBridge { sent, total in
            let fraction = total == 0 ? 0 : Double(sent) / Double(total)
            Task { @MainActor in progress(fraction) }
        }
        let result = try await session.printFile(bytes: data, fileName: fileName, request: request, progress: bridge)
        lastSent = SentJob(source: .file(name: fileName, data: data, plate: request.plate), name: fileName)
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
        return result
    }

    func deleteFile(_ name: String) async throws {
        guard let session else { throw P1sError.NotConnected(message: "Not connected to the printer") }
        try await session.deleteFile(name: name)
    }

    // MARK: Camera

    func startCamera() {
        guard let session, !cameraRunning else { return }
        let bridge = CameraBridge(model: self, minimumInterval: Prefs.cameraFrameRate.minimumInterval)
        camera = bridge
        cameraRunning = true
        cameraMessage = nil
        session.startCamera(observer: bridge)
    }

    func stopCamera() {
        session?.stopCamera()
        camera = nil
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
        cameraRunning = false
        cameraMessage = message
    }

    // MARK: Banners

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
    guard let first = message.first else { return message }
    return first.uppercased() + message.dropFirst()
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
private final class CameraBridge: CameraObserver, @unchecked Sendable {
    private weak var model: PrinterModel?
    private let lock = NSLock()
    private var inFlight = false
    private var lastAccepted: TimeInterval = 0
    /// From Settings › Camera › Frame rate; 0 keeps every frame.
    private let minimumInterval: TimeInterval
    /// Longest side in pixels. 1280 covers the camera card on an iPad 10th gen
    /// (2360 x 1640 screen, the card is under half the width) with margin.
    private let maxPixel: CGFloat = 1280

    init(model: PrinterModel, minimumInterval: TimeInterval) {
        self.model = model
        self.minimumInterval = minimumInterval
    }

    func onFrame(jpeg: Data) {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        if inFlight || now - lastAccepted < minimumInterval { lock.unlock(); return }
        inFlight = true
        lastAccepted = now
        lock.unlock()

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
    init(_ handler: @escaping (UInt64, UInt64) -> Void) { self.handler = handler }
    func onProgress(sentBytes: UInt64, totalBytes: UInt64) { handler(sentBytes, totalBytes) }
}
