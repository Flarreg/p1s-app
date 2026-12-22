import Foundation
import Observation
import SwiftUI
import UIKit

/// Saved models, favorites and the print queue.
///
/// Wraps the Rust `PrintLibrary`, which stores everything under
/// Application Support/Library. The queue never starts a print by itself:
/// after each print the person confirms the build plate is clear.
@MainActor
@Observable
final class LibraryModel {
    private(set) var models: [SavedModel] = [] {
        didSet { mixedFileTypes = Set(models.map { Self.fileType($0.name) }).count > 1 }
    }
    /// True when the library holds more than one file type, so the tiles
    /// show a type badge. Worked out once per change, not by every tile.
    private(set) var mixedFileTypes = false
    private(set) var queue: [QueueEntry] = []
    private(set) var next: QueueNext = .empty
    private(set) var uploadProgress: Double?
    /// Set when the library couldn't be opened; the screens show it.
    private(set) var loadError: String?

    /// Words and filter chips in the search field.
    var query = SmartSearchState() { didSet { if query.text != oldValue.text || query.chips != oldValue.chips { reloadModels() } } }
    var search: String { query.text }
    static let searchKeys = ["type", "site", "date"]

    /// Values each search filter can take, for the suggestions. Worked out
    /// when the models load, not on every redraw.
    private(set) var searchValues: [String: [String]] = [:]

    static func fileType(_ name: String) -> String {
        let lower = name.lowercased()
        if lower.hasSuffix(".gcode.3mf") { return "3MF" }
        let ext = (lower as NSString).pathExtension
        return ext.isEmpty ? "3MF" : ext.uppercased()
    }
    var favoritesOnly = false { didSet { reloadModels() } }
    var sort = LibrarySort(rawValue: UserDefaults.standard.string(forKey: PrefKey.librarySort) ?? "") ?? .added {
        didSet {
            UserDefaults.standard.set(sort.rawValue, forKey: PrefKey.librarySort)
            reloadModels()
        }
    }

    /// Models removed but not yet deleted, so the removal can be undone.
    /// They and their queued prints are hidden at once and deleted when
    /// the grace period ends, the app goes to the background, or the queue
    /// is about to start a print.
    private struct Removal {
        let ids: [String]
        var task: Task<Void, Never>
    }
    private var removals: [UUID: Removal] = [:]
    private var hiddenIDs: Set<String> = []
    /// How long a removal can be undone.
    static let removalGrace: Duration = .seconds(10)

    private let printer: PrinterModel
    private var library: PrintLibrary?
    /// Favourites, renames and queue moves can be undone.
    let history: UndoHistory

    init(printer: PrinterModel, history: UndoHistory? = nil) {
        self.printer = printer
        self.history = history ?? UndoHistory()
        open()
        printer.onStatusChange = { [weak self] in self?.statusChanged() }
    }

    private static var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Library", isDirectory: true)
    }

    private func open() {
        do {
            try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
            library = try PrintLibrary.open(directory: Self.directory.path)
            loadError = nil
        } catch {
            // A damaged index is set aside by Rust; opening again starts fresh.
            loadError = describe(error)
            library = try? PrintLibrary.open(directory: Self.directory.path)
        }
        reload()
    }

    func reload() {
        reloadModels()
        reloadQueue()
    }

    /// Every saved model, ignoring the search and favourites filter.
    var allModels: [SavedModel] {
        sort.sorted((library?.models(favoritesOnly: false, search: "") ?? []).filter { !hiddenIDs.contains($0.id) })
    }

    private func reloadModels() {
        var all = library?.models(favoritesOnly: favoritesOnly, search: "") ?? []
        let values: [String: [String]] = [
            "type": Set(all.map { Self.fileType($0.name) }).sorted(),
            "site": Set(all.compactMap(\.sourceSite)).sorted(),
            "date": ["today", "this week", "this month", "this year"],
        ]
        if values != searchValues { searchValues = values }
        if !query.isEmpty {
            // Typo-tolerant words and the type, site and date chips; the
            // order comes from the sort the person picked, not the score.
            let items = all.map { m in
                SearchItem(id: m.id, title: m.name, keywords: [m.sourceSite ?? ""], section: "Library",
                           facets: [SearchFilter(key: "type", value: Self.fileType(m.name).lowercased()),
                                    SearchFilter(key: "site", value: (m.sourceSite ?? "").lowercased())],
                           dateUnix: Int64(clamping: m.addedUnix))
            }
            let hits = Set(searchItems(query: query.query(keys: Self.searchKeys), items: items,
                                       nowUnix: Int64(Date().timeIntervalSince1970)).map(\.id))
            all = all.filter { hits.contains($0.id) }
        }
        var sorted = sort.sorted(hiddenIDs.isEmpty ? all : all.filter { !hiddenIDs.contains($0.id) })
        if SettingsRegistry.bool(SettingKey.favoritesFirst) {
            sorted = sorted.filter(\.favorite) + sorted.filter { !$0.favorite }
        }
        models = sorted
    }

    /// Re-reads only the queue: what the Print queue screen shows. Reading
    /// the models too on each visit redrew every screen that lists them.
    func reloadQueue() {
        guard let library else { return }
        let all = library.queue()
        // This runs on every printer report (about once a second while
        // printing). Assigning an equal value still redraws every view that
        // reads it, so only real changes are stored.
        let newQueue = hiddenIDs.isEmpty ? all : all.filter { !hiddenIDs.contains($0.modelId) }
        if newQueue != queue { queue = newQueue }
        let newNext: QueueNext
        if let session = printer.currentSession {
            newNext = library.next(session: session)
        } else {
            newNext = newQueue.contains { $0.state == .waiting } ? .printerUnknown : .empty
        }
        if newNext != next { next = newNext }
    }

    // MARK: Models

    @discardableResult
    func add(_ data: Data, name: String, site: String? = nil, url: String? = nil) -> SavedModel? {
        guard let library else { return nil }
        do {
            let model = try library.addModel(bytes: data, name: name, sourceSite: site, sourceUrl: url)
            reloadModels()
            // Prepare the 3D shape in the background now, so the first open
            // of a new model is as quick as a second one.
            let plate = model.plates.first?.index ?? 1
            Task.detached(priority: .utility) { _ = try? library.shape(id: model.id, plate: plate) }
            printer.show(text: "Saved \(model.name) to your library", isError: false)
            return model
        } catch {
            printer.show(error)
            return nil
        }
    }

    /// Put the demo printer's two sample prints in the library, once. Their
    /// source reads "Demo printer" so they are easy to tell apart.
    /// UI tests start from an empty library (launch argument -UITestReset).
    static func resetForUITests() {
        try? FileManager.default.removeItem(at: directory)
    }

    /// The UI tests' models (launch argument -UITestSeed): the demo prints, a
    /// 600,000-triangle model, and a model whose file is cut short, as a
    /// damaged download would be.
    func seedForUITests() {
        guard let library else { return }
        addDemoSamples()
        let have = Set(allModels.map(\.name))
        for sample in uiTestSamples() where !have.contains(sample.title) {
            _ = try? library.addModel(bytes: sample.data, name: sample.title, sourceSite: "UI test", sourceUrl: nil)
        }
        if !have.contains("Damaged test file"), let cube = demoSamplePrints().first,
           let saved = try? library.addModel(bytes: cube.data, name: "Damaged test file", sourceSite: "UI test", sourceUrl: nil) {
            let file = Self.directory.appendingPathComponent("models/\(saved.id).3mf")
            try? cube.data.prefix(cube.data.count / 3).write(to: file)
        }
        reloadModels()
    }

    func addDemoSamples() {
        guard let library else { return }
        let have = Set(allModels.map(\.name))
        var added = false
        for sample in demoSamplePrints() where !have.contains(sample.title) {
            if (try? library.addModel(bytes: sample.data, name: sample.title,
                                      sourceSite: "Demo printer", sourceUrl: nil)) != nil {
                added = true
            }
        }
        if added { reloadModels() }
    }

    /// Import a file picked in Files. The read happens off the main thread,
    /// so a big file from iCloud doesn't freeze the screen.
    func add(contentsOf url: URL) {
        let name = url.deletingPathExtension().deletingPathExtension().lastPathComponent
        Task {
            let result = await Task.detached(priority: .userInitiated) { () -> Result<Data, Error> in
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                return Result { try Data(contentsOf: url, options: .mappedIfSafe) }
            }.value
            switch result {
            case .success(let data): add(data, name: name)
            case .failure(let error): printer.show(error)
            }
        }
    }

    func toggleFavorite(_ model: SavedModel) {
        let id = model.id, now = !model.favorite
        guard run({ try $0.setFavorite(id: id, favorite: now) }) else { return }
        history.record(now ? "Add to favorites" : "Remove from favorites",
                       undo: { [weak self] in _ = self?.run { try $0.setFavorite(id: id, favorite: !now) } },
                       redo: { [weak self] in _ = self?.run { try $0.setFavorite(id: id, favorite: now) } })
    }

    func rename(_ model: SavedModel, to name: String) {
        let id = model.id, old = model.name
        let new = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard new != old, run({ try $0.renameModel(id: id, name: new) }) else { return }
        history.record("Rename",
                       undo: { [weak self] in _ = self?.run { try $0.renameModel(id: id, name: old) } },
                       redo: { [weak self] in _ = self?.run { try $0.renameModel(id: id, name: new) } })
        printer.show(text: "Renamed to \(new)", isError: false, undo: history)
    }

    /// Remove models from the library, with their queued prints. They go
    /// out of sight at once and can be undone for `removalGrace`.
    func remove(_ models: [SavedModel]) {
        let printing = Set(queue.filter { $0.state == .printing }.map(\.modelId))
        let busy = models.filter { printing.contains($0.id) }
        if !busy.isEmpty {
            printer.show(text: busy.count == 1 ? "\(busy[0].name) is printing right now, so it stays in the library"
                                               : "\(busy.count) of these are printing right now, so they stay in the library",
                         isError: true)
        }
        let models = models.filter { !printing.contains($0.id) }
        let ids = models.map(\.id)
        guard !ids.isEmpty else { return }
        let queued = queue.filter { ids.contains($0.modelId) }.count
        let token = UUID()
        hide(ids, token: token)
        let name = models.count == 1 ? "Remove \(models[0].name)" : "Remove \(models.count) models"
        history.record(name, token: token,
                       undo: { [weak self] in self?.unhide(token) },
                       redo: { [weak self] in self?.hide(ids, token: token) })
        var text = models.count == 1 ? "Removed \(models[0].name)" : "Removed \(models.count) models"
        if queued > 0 { text += queued == 1 ? " and 1 queued print" : " and \(queued) queued prints" }
        printer.show(text: text, isError: false, undo: history)
    }

    func remove(_ model: SavedModel) { remove([model]) }

    private func hide(_ ids: [String], token: UUID) {
        removals[token]?.task.cancel()
        let task = Task { [weak self] in
            try? await Task.sleep(for: Self.removalGrace)
            guard !Task.isCancelled else { return }
            self?.commitRemoval(token)
        }
        removals[token] = Removal(ids: ids, task: task)
        hiddenIDs.formUnion(ids)
        reload()
    }

    private func unhide(_ token: UUID) {
        guard let removal = removals.removeValue(forKey: token) else { return }
        removal.task.cancel()
        hiddenIDs = Set(removals.values.flatMap(\.ids))
        reload()
    }

    private func commitRemoval(_ token: UUID) {
        guard let removal = removals.removeValue(forKey: token) else { return }
        removal.task.cancel()
        history.forget(token)
        hiddenIDs = Set(removals.values.flatMap(\.ids))
        // One at a time, so a model that can't go (it started printing)
        // doesn't keep the others.
        for id in removal.ids {
            if run({ try $0.removeModel(id: id) }) { ImageCache.shared.remove(Self.thumbnailKey(id)) }
        }
    }

    /// Delete every removal still waiting. Called before the queue starts a
    /// print and when the app goes to the background.
    func commitPendingRemovals() {
        for token in Array(removals.keys) { commitRemoval(token) }
    }

    /// Favourite or unfavourite several models as one undo step.
    func setFavorite(_ models: [SavedModel], _ favorite: Bool) {
        let changed = models.filter { $0.favorite != favorite }.map(\.id)
        guard !changed.isEmpty else { return }
        let apply = { [weak self] (value: Bool) in
            _ = self?.run { lib in for id in changed { try lib.setFavorite(id: id, favorite: value) } }
        }
        apply(favorite)
        history.record(favorite ? "Add to favorites" : "Remove from favorites",
                       undo: { apply(!favorite) }, redo: { apply(favorite) })
    }

    /// Add several models to the end of the queue, one copy each of plate 1
    /// with the print defaults, as one undo step.
    func enqueue(_ models: [SavedModel]) {
        guard let library, !models.isEmpty else { return }
        var added: [String] = []
        // Each model's first sliced plate: plate 1 isn't always one.
        let picks = models.map { ($0.id, $0.plates.first?.index ?? 1) }
        func add() {
            added = []
            for (id, plate) in picks {
                do {
                    added.append(try library.enqueue(modelId: id, request: preferredPrintRequest(plate: plate), copies: 1).id)
                } catch {
                    printer.show(error)
                }
            }
            reload()
        }
        add()
        guard !added.isEmpty else { return }
        history.record(models.count == 1 ? "Add to queue" : "Add \(models.count) to queue",
                       undo: { [weak self] in _ = self?.run { lib in for id in added { try lib.removeItem(id: id) } } },
                       redo: { add() })
        printer.show(text: added.count == 1 && models.count == 1 ? "Added \(models[0].name) to the queue"
                         : added.count == 1 ? "Added 1 model to the queue" : "Added \(added.count) models to the queue",
                     isError: false, undo: history)
    }

    /// The saved model a printer job name most likely came from. Job names
    /// carry the file name ("Benchy.gcode.3mf"), so extensions are dropped
    /// and case ignored before comparing.
    func model(matchingJob jobName: String) -> SavedModel? {
        let target = Self.stem(jobName)
        guard !target.isEmpty else { return nil }
        let candidates = library?.models(favoritesOnly: false, search: target) ?? []
        return candidates.first { Self.stem($0.name) == target }
    }

    private static func stem(_ name: String) -> String {
        var s = name.lowercased()
        for ext in [".3mf", ".gcode", ".stl"] {
            while s.hasSuffix(ext) { s.removeLast(ext.count) }
        }
        return s.trimmingCharacters(in: .whitespaces)
    }

    func data(for model: SavedModel) -> Data? {
        try? library?.modelBytes(id: model.id)
    }

    /// The model's file, read away from the main thread: a 3MF can be tens
    /// of megabytes, and reading it on the tap froze the sheet.
    func loadData(for model: SavedModel) async -> Data? {
        let library = library
        let id = model.id
        return await Task.detached(priority: .userInitiated) { try? library?.modelBytes(id: id) }.value
    }

    /// The plate render saved with a model, decoded at 400 px (tiles are
    /// 180 pt at 2x) and kept in the shared `ImageCache`. The cache is not
    /// observed, so filling it from a view body does not trigger a redraw.
    func thumbnail(for model: SavedModel) -> UIImage? {
        let key = Self.thumbnailKey(model.id)
        if let cached = ImageCache.shared.image(for: key) { return cached }
        guard model.hasThumbnail, let png = library?.thumbnail(id: model.id),
              let image = ImageDecoder.downsample(png, maxPixel: 400) else { return nil }
        ImageCache.shared.insert(image, for: key)
        return image
    }

    /// The thumbnail if it's already decoded, without touching the disk.
    func cachedThumbnail(for model: SavedModel) -> UIImage? {
        ImageCache.shared.image(for: Self.thumbnailKey(model.id))
    }

    /// The thumbnail read and decoded off the main thread, for the grid: a
    /// first scroll through a big library otherwise reads and decodes a PNG
    /// per tile on the main thread, which drops frames on an iPad 10th gen.
    func loadThumbnail(for model: SavedModel) async -> UIImage? {
        if let cached = cachedThumbnail(for: model) { return cached }
        guard model.hasThumbnail, let library else { return nil }
        let id = model.id
        let key = Self.thumbnailKey(id)
        let image = await Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard let png = library.thumbnail(id: id) else { return nil }
            return ImageDecoder.downsample(png, maxPixel: 400)
        }.value
        if let image { ImageCache.shared.insert(image, for: key) }
        return image
    }

    private static func thumbnailKey(_ id: String) -> String { "library:" + id }

    /// Decodes the first screenful of thumbnails in the background while
    /// the app is idle after launch, so the Library's first visit draws its
    /// pictures at once instead of filling them in tile by tile.
    func prefetchThumbnails(limit: Int = 24) async {
        guard let library else { return }
        let wanted = models.prefix(limit).filter { $0.hasThumbnail && cachedThumbnail(for: $0) == nil }.map(\.id)
        guard !wanted.isEmpty else { return }
        let decoded = await Task.detached(priority: .utility) { () -> [(String, UIImage)] in
            wanted.compactMap { id in
                guard let png = library.thumbnail(id: id),
                      let image = ImageDecoder.downsample(png, maxPixel: 400) else { return nil }
                return (id, image)
            }
        }.value
        for (id, image) in decoded { ImageCache.shared.insert(image, for: Self.thumbnailKey(id)) }
    }

    // MARK: Queue

    func enqueue(_ model: SavedModel, request: PrintRequest, copies: UInt32) {
        var itemID: String?
        func add() -> Bool {
            run { lib in itemID = try lib.enqueue(modelId: model.id, request: request, copies: copies).id }
        }
        guard add() else { return }
        history.record("Add to queue",
                       undo: { [weak self] in
                           guard let id = itemID else { return }
                           _ = self?.run { try $0.removeItem(id: id) }
                       },
                       redo: { _ = add() })
        printer.show(text: copies == 1 ? "Added \(model.name) to the queue"
                                       : "Added \(copies) × \(model.name) to the queue", isError: false, undo: history)
    }

    /// Take a print out of the queue. Rust keeps it, with its settings, so
    /// undo puts it back where it was.
    func remove(_ entry: QueueEntry) {
        let id = entry.id
        guard entry.state != .printing, run({ try $0.removeItem(id: id) }) else { return }
        history.record("Remove from queue",
                       undo: { [weak self] in _ = self?.run { _ = try $0.restoreItems(ids: [id]) } },
                       redo: { [weak self] in _ = self?.run { try $0.removeItem(id: id) } })
        let name = entry.modelName.isEmpty ? "the print" : entry.modelName
        printer.show(text: "Removed \(name) from the queue", isError: false, undo: history)
    }

    func retry(_ entry: QueueEntry) { run { try $0.retryItem(id: entry.id) } }

    /// Clear finished and failed prints, as one undo step.
    func clearFinished() {
        var ids: [String] = []
        guard run({ ids = try $0.clearFinished() }), !ids.isEmpty else { return }
        history.record("Clear finished",
                       undo: { [weak self] in _ = self?.run { _ = try $0.restoreItems(ids: ids) } },
                       redo: { [weak self] in _ = self?.run { lib in for id in ids { try? lib.removeItem(id: id) } } })
        printer.show(text: ids.count == 1 ? "Cleared 1 finished print" : "Cleared \(ids.count) finished prints",
                     isError: false, undo: history)
    }

    /// Reorder the queue. The list on screen can hide prints of models
    /// that are waiting to be deleted, so its row numbers aren't Rust's:
    /// the move is placed before the visible row that ends up after it.
    func move(from source: IndexSet, to destination: Int) {
        guard let library, let from = source.first, queue.indices.contains(from) else { return }
        let id = queue[from].id
        var visible = queue.map(\.id)
        visible.move(fromOffsets: source, toOffset: destination)
        guard visible != queue.map(\.id) else { return }
        let full = library.queue().map(\.id)
        guard let oldIndex = full.firstIndex(of: id), let at = visible.firstIndex(of: id) else { return }
        let rest = full.filter { $0 != id }
        let newIndex: Int
        if at + 1 < visible.count, let after = rest.firstIndex(of: visible[at + 1]) {
            newIndex = after
        } else if at > 0, let before = rest.firstIndex(of: visible[at - 1]) {
            newIndex = before + 1
        } else {
            newIndex = rest.count
        }
        guard newIndex != oldIndex, run({ try $0.moveItem(id: id, toIndex: UInt32(newIndex)) }) else { return }
        history.record("Move in queue",
                       undo: { [weak self] in _ = self?.run { try $0.moveItem(id: id, toIndex: UInt32(oldIndex)) } },
                       redo: { [weak self] in _ = self?.run { try $0.moveItem(id: id, toIndex: UInt32(newIndex)) } })
    }

    /// The Rust library, for the Explore tab to save downloads into.
    var printLibrary: PrintLibrary? { library }

    /// Print a saved model now: it goes to the front of the waiting prints
    /// and starts at once if the printer is idle and the plate was confirmed
    /// clear after the last print. Returns nil when it couldn't be queued.
    func printNow(_ model: SavedModel, request: PrintRequest) async -> PrintNowResult? {
        commitPendingRemovals()
        guard let library else { return nil }
        guard await AlertCenter.shared.clearToPrint() else { return nil }
        guard let session = printer.currentSession else {
            printer.show(text: "Not connected to the printer. \(model.name) is saved in your library.", isError: true)
            return nil
        }
        uploadProgress = 0
        defer {
            uploadProgress = nil
            reload()
        }
        let bridge = QueueProgressBridge { sent, total in
            let fraction = total == 0 ? 0 : Double(sent) / Double(total)
            Task { @MainActor [weak self] in
                if self?.uploadProgress != nil { self?.uploadProgress = fraction }
            }
        }
        do {
            let result = try await library.printNow(modelId: model.id, request: request, session: session, progress: bridge)
            if case .started = result {
                printer.lastSent = .init(source: .library(id: model.id, plate: request.plate), name: model.name)
            }
            return result
        } catch {
            printer.show(error)
            return nil
        }
    }

    /// The person says the build plate is clear: start the next print.
    func plateIsClearStartNext() async {
        run { try $0.confirmPlateClear() }
        await startNext()
    }

    func startNext() async {
        commitPendingRemovals()
        guard await AlertCenter.shared.clearToPrint() else { return }
        guard let library, let session = printer.currentSession else {
            printer.show(text: "Not connected to the printer", isError: true)
            return
        }
        uploadProgress = 0
        defer {
            uploadProgress = nil
            reloadQueue()
        }
        let bridge = QueueProgressBridge { sent, total in
            let fraction = total == 0 ? 0 : Double(sent) / Double(total)
            Task { @MainActor [weak self] in
                if self?.uploadProgress != nil { self?.uploadProgress = fraction }
            }
        }
        do {
            let result = try await library.startNext(session: session, progress: bridge)
            printer.show(text: result == .confirmed ? "Next print started" : "Next print sent, waiting for the printer",
                         isError: false)
        } catch {
            printer.show(error)
        }
    }

    private func statusChanged() {
        guard let library, let session = printer.currentSession else { return }
        do {
            let notices = try library.observe(session: session)
            if !notices.isEmpty { reloadModels() }
            for notice in notices {
                switch notice {
                case let .finished(_, name, copiesLeft):
                    printer.show(text: copiesLeft > 0
                                 ? "\(name) finished. Clear the plate to start the next copy."
                                 : "\(name) finished", isError: false)
                case let .failed(_, name, reason):
                    printer.show(text: "\(name) failed: \(reason)", isError: true)
                case .started:
                    break
                }
            }
        } catch {
            printer.show(error)
        }
        reloadQueue()
    }

    @discardableResult
    private func run(_ op: (PrintLibrary) throws -> Void) -> Bool {
        guard let library else { return false }
        defer { reload() }
        do {
            try op(library)
            return true
        } catch {
            printer.show(error)
            return false
        }
    }
}

/// Passes on upload progress in tenths of a percent, not every chunk, so a
/// large file doesn't queue thousands of main-actor updates.
private final class QueueProgressBridge: ProgressObserver, @unchecked Sendable {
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
