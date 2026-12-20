import Foundation
import Observation

/// The Explore tab: find models on other sites and print them with one tap.
///
/// Thingiverse is searched through its official API with the person's own
/// app token. The other sites open in an in-app browser, where the person
/// taps the site's own Download button and the app catches the file. Files
/// that aren't sliced yet go to the P1S slicer on the person's computer.
@MainActor
@Observable
final class ExploreModel {
    let sources: [ExploreSource] = exploreSources()
    var apiSources: [ExploreSource] { sources.filter { $0.kind == .api } }
    var browserSources: [ExploreSource] { sources.filter { $0.kind == .browser } }

    private(set) var settings: ExploreSettings
    var query = ""
    private(set) var results: [RemoteModel] = []
    private(set) var searching = false
    private(set) var canLoadMore = false
    private(set) var searchError: String?
    /// True when the Thingiverse token is missing or was refused.
    private(set) var needsKey = false
    /// Set when a file needs slicing and no slice server is set up: why,
    /// for an alert that opens Explore settings.
    var needsSlicer: String?
    /// What each model being prepared is doing, by model id.
    private(set) var stages: [String: PrepareStage] = [:]
    /// A download caught in the site browser, being prepared.
    private(set) var importStage: PrepareStage?
    /// Models that were just saved and sent, by id, for a short "done" mark on their card.
    private(set) var justSent: Set<String> = []

    /// A file sliced for another printer, waiting for "Print anyway".
    var pendingWarning: PendingWarning?
    /// A print waiting for the person to say the plate is clear.
    var pendingClearPlate: SavedModel?
    /// A model that is ready, shown in 3D with a Print button
    /// (Settings › Printing › Show the 3D model before printing).
    var pendingReview: Review?

    struct Review: Identifiable {
        let id = UUID()
        let ready: ReadyToPrint
    }

    struct PendingWarning: Identifiable {
        let id = UUID()
        let model: SavedModel
        let text: String
    }

    /// The app's own browser for the sites without an API.
    let browser: SiteBrowser

    private let printer: PrinterModel
    private let library: LibraryModel
    private let explore: Explore
    private var page: UInt32 = 1
    /// The search the results are for; `query` is what is typed now.
    private(set) var lastQuery = ""
    /// Bumped by each new search, so a slow older one can't add its
    /// results to the new list.
    private var searchGeneration = 0
    /// The import in progress. Stage reports hop to the main actor and can
    /// land after the import ended; they only count while it's current.
    private var importToken: UUID?

    init(printer: PrinterModel, library: LibraryModel) {
        self.printer = printer
        self.library = library
        let settings = ExploreSettingsStore.load()
        self.settings = settings
        explore = Explore(transport: URLSessionTransport(), settings: settings)
        needsKey = (settings.thingiverseToken ?? "").isEmpty
        browser = SiteBrowser()
        browser.onDownload = { [weak self] data, name, page in
            Task { await self?.importAndPrint(data, fileName: name, pageURL: page) }
        }
    }

    // MARK: Settings

    func save(_ new: ExploreSettings) {
        do {
            try ExploreSettingsStore.save(new)
        } catch {
            printer.show(error)
        }
        settings = new
        explore.setSettings(settings: new)
        needsKey = (new.thingiverseToken ?? "").isEmpty
        if !needsKey && results.isEmpty { Task { await search() } }
    }

    /// Purge planning for the PC server's next slices, from Settings ›
    /// Filament and cost. The server works out the amounts from the
    /// filaments it loads; this only says whether and how lean.
    private func applyPurge() {
        guard SettingsRegistry.bool(SettingKey.purgeEnabled) else {
            explore.setPurge(plan: nil)
            return
        }
        explore.setPurge(plan: PurgeRequest(aggressiveness: Double(SettingsRegistry.string(SettingKey.purgeLean)) ?? 0.5,
                                            intoInfill: SettingsRegistry.bool(SettingKey.purgeIntoInfill),
                                            intoSupport: SettingsRegistry.bool(SettingKey.purgeIntoSupport)))
    }

    func slicerStatus() async throws -> SlicerStatus {
        try await explore.slicerStatus()
    }

    // MARK: Search

    /// Searches Thingiverse; an empty search shows what's popular.
    func search() async {
        page = 1
        lastQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        results = []
        canLoadMore = false
        searchGeneration += 1
        await load()
    }

    func loadMore() async {
        guard canLoadMore, !searching else { return }
        page += 1
        await load()
    }

    private func load() async {
        guard !needsKey else { return }
        let generation = searchGeneration
        searching = true
        searchError = nil
        defer { if generation == searchGeneration { searching = false } }
        do {
            let found = try await explore.search(sourceId: "thingiverse", query: lastQuery, page: page)
            guard generation == searchGeneration else { return }
            let known = Set(results.map(\.id))
            results += found.filter { !known.contains($0.id) }
            canLoadMore = !found.isEmpty
        } catch P1sError.NeedsKey {
            needsKey = true
        } catch {
            guard generation == searchGeneration else { return }
            searchError = describe(error)
            canLoadMore = false
        }
    }

    /// Open a site in the app's browser, at a search for the current query.
    func browse(_ source: ExploreSource) {
        guard let url = browseURL(for: source) else { return }
        browser.open(source, url: url)
    }

    /// Get the browser ready, loading the site used last time.
    func prewarmBrowser() {
        let last = browser.lastSiteID.flatMap { id in browserSources.first { $0.id == id } }
        let preload = last.flatMap { source in browseURL(for: source).map { (source: source, url: $0) } }
        browser.prewarm(preload: preload)
    }

    func browseURL(for source: ExploreSource) -> URL? {
        let text = exploreBrowseUrl(sourceId: source.id, query: query) ?? source.homeUrl
        return URL(string: text)
    }

    // MARK: One-tap print

    /// Download the best file for this model, slice it if needed, save it to
    /// the library and print it.
    func print(_ model: RemoteModel) async {
        guard stages[model.id] == nil else { return }
        guard let lib = library.printLibrary else {
            printer.show(text: "The library couldn't open, so \(model.name) has nowhere to be saved", isError: true)
            return
        }
        stages[model.id] = .downloading
        defer { stages[model.id] = nil }
        do {
            let files = try await explore.files(model: model)
            guard let file = files.first(where: \.recommended) else {
                printer.show(text: "\(model.name) has no file this app can print", isError: true)
                return
            }
            // A stage that lands after this print ended must not bring the
            // spinner back: that would also block printing it again.
            let observer = StageBridge { [weak self] stage in
                guard let self, self.stages[model.id] != nil else { return }
                self.stages[model.id] = stage
            }
            applyPurge()
            let ready = try await explore.getPrintable(model: model, file: file, library: lib, observer: observer)
            stages[model.id] = nil
            markSent(model.id)
            await finish(ready)
        } catch {
            show(error)
        }
    }

    /// A file caught in the site browser, or opened, shared or dropped from
    /// elsewhere: same steps as `print`. With `print` false it's only saved
    /// to the library (Library › Add a file).
    func importAndPrint(_ data: Data, fileName: String, pageURL: String?, print: Bool = true) async {
        // One at a time: a second file dropped or downloaded during an
        // import waits its turn instead of being lost.
        let previous = importChain
        let task = Task { await previous?.value; await runImport(data, fileName: fileName, pageURL: pageURL, print: print) }
        importChain = task
        await task.value
    }

    private var importChain: Task<Void, Never>?

    private func runImport(_ data: Data, fileName: String, pageURL: String?, print: Bool) async {
        guard let lib = library.printLibrary else {
            printer.show(text: "The library couldn't open, so \(fileName) wasn't saved", isError: true)
            return
        }
        let token = UUID()
        importToken = token
        importStage = .unpacking
        defer {
            importStage = nil
            importToken = nil
        }
        do {
            let observer = StageBridge { [weak self] stage in
                guard let self, self.importToken == token else { return }
                self.importStage = stage
            }
            applyPurge()
            let ready = try await explore.importDownload(bytes: data, fileName: fileName, pageUrl: pageURL,
                                                         library: lib, observer: observer)
            if print {
                await finish(ready)
            } else {
                library.reload()
                printer.show(text: "Saved \(ready.model.name) to your library\(Self.conversionNote(ready))",
                             isError: false)
            }
        } catch {
            show(error, alert: print)
        }
    }

    /// " (converted from PLY, inches to mm)", or "" when nothing was converted.
    static func conversionNote(_ ready: ReadyToPrint) -> String {
        guard let from = ready.convertedFrom else { return "" }
        let detail = ready.notes.first.map { ". \($0)" } ?? ""
        return " (converted from \(from))\(detail)"
    }

    private func markSent(_ id: String) {
        justSent.insert(id)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            self?.justSent.remove(id)
        }
    }

    private func finish(_ ready: ReadyToPrint) async {
        library.reload()
        if Prefs.previewBeforePrint {
            // The preview lists any warnings next to its Print button.
            pendingReview = Review(ready: ready)
            return
        }
        if !ready.warnings.isEmpty {
            var lines = ready.warnings
            if let from = ready.convertedFrom {
                lines.insert("Converted from \(from) to STL.", at: 0)
            }
            pendingWarning = PendingWarning(model: ready.model, text: lines.joined(separator: "\n"))
            return
        }
        await send(ready.model, note: Self.conversionNote(ready))
    }

    /// Sends a saved model to the printer, or puts it first in the queue.
    func send(_ model: SavedModel, plate: UInt32? = nil, note: String = "") async {
        let request = preferredPrintRequest(plate: plate ?? model.plates.first?.index ?? 1)
        guard let result = await library.printNow(model, request: request) else { return }
        switch result {
        case .started(_, let command):
            printer.show(text: (command == .confirmed ? "Printing \(model.name)"
                                                     : "Sent \(model.name), waiting for the printer") + note,
                         isError: false)
        case .needsClearPlate:
            pendingClearPlate = model
        case .queued(_, let ahead, let reason):
            let place = ahead == 0 ? "first" : "number \(ahead + 1)"
            printer.show(text: "\(model.name) is \(place) in the queue. \(reason)", isError: false)
        }
    }

    /// The preview was closed without printing: the model stays in the library.
    func keepForLater(_ review: Review) {
        // Only this review: a newer one may already be waiting to show.
        if pendingReview?.id == review.id { pendingReview = nil }
        printer.show(text: "\(review.ready.model.name) is saved in your library", isError: false)
    }

    /// The person says the plate is clear: the model is first in line, so it starts.
    func plateIsClear() async {
        pendingClearPlate = nil
        await library.plateIsClearStartNext()
    }

    func notYet() {
        if let model = pendingClearPlate {
            printer.show(text: "\(model.name) is first in the queue for when the plate is clear", isError: false)
        }
        pendingClearPlate = nil
    }

    /// `alert` false keeps errors in the banner, for imports started away
    /// from Explore (Library › Add a file), where its alerts don't show.
    private func show(_ error: Error, alert: Bool = true) {
        if let e = error as? P1sError {
            switch e {
            case .NeedsKey: needsKey = true
            case .NeedsSlicer(let message) where alert:
                // An alert with a way to set it up says more than a banner.
                needsSlicer = message
                return
            default: break
            }
        }
        printer.show(error)
    }
}

extension PrepareStage {
    var label: String {
        switch self {
        case .downloading: "Downloading"
        case .unpacking: "Unpacking"
        case .converting: "Converting to STL"
        case .slicing: "Slicing on your computer"
        case .checking: "Checking"
        case .saving: "Saving"
        }
    }
}

/// Rust reports each step from a background thread; hop to the main actor.
private final class StageBridge: PrepareObserver, @unchecked Sendable {
    private let handler: @MainActor (PrepareStage) -> Void
    init(_ handler: @escaping @MainActor (PrepareStage) -> Void) { self.handler = handler }
    func onStage(stage: PrepareStage) {
        let handler = handler
        Task { @MainActor in handler(stage) }
    }
}

/// Tokens go in the Keychain; the slicer address in UserDefaults.
enum ExploreSettingsStore {
    private static let service = "app.p1s.explore"
    private static let slicerURLKey = "explore.slicerURL"

    static func load() -> ExploreSettings {
        ExploreSettings(
            thingiverseToken: Keychain.read(service: service, account: "thingiverse"),
            slicerUrl: UserDefaults.standard.string(forKey: slicerURLKey),
            slicerToken: Keychain.read(service: service, account: "slicer"))
    }

    static func save(_ settings: ExploreSettings) throws {
        try store(settings.thingiverseToken, account: "thingiverse")
        try store(settings.slicerToken, account: "slicer")
        UserDefaults.standard.set(settings.slicerUrl, forKey: slicerURLKey)
    }

    private static func store(_ value: String?, account: String) throws {
        if let value, !value.isEmpty {
            try Keychain.write(value, service: service, account: account)
        } else {
            Keychain.delete(service: service, account: account)
        }
    }
}
