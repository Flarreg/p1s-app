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
    private(set) var models: [SavedModel] = []
    private(set) var queue: [QueueEntry] = []
    private(set) var next: QueueNext = .empty
    private(set) var uploadProgress: Double?
    /// Set when the library couldn't be opened; the screens show it.
    private(set) var loadError: String?

    var search = "" { didSet { reloadModels() } }
    var favoritesOnly = false { didSet { reloadModels() } }

    private let printer: PrinterModel
    private var library: PrintLibrary?
    /// Favourites, renames and queue moves can be undone.
    let history: UndoHistory

    init(printer: PrinterModel, history: UndoHistory = UndoHistory()) {
        self.printer = printer
        self.history = history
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
    var allModels: [SavedModel] { library?.models(favoritesOnly: false, search: "") ?? [] }

    private func reloadModels() {
        models = library?.models(favoritesOnly: favoritesOnly, search: search) ?? []
    }

    private func reloadQueue() {
        guard let library else { return }
        queue = library.queue()
        if let session = printer.currentSession {
            next = library.next(session: session)
        } else {
            next = queue.contains { $0.state == .waiting } ? .printerUnknown : .empty
        }
    }

    // MARK: Models

    @discardableResult
    func add(_ data: Data, name: String, site: String? = nil, url: String? = nil) -> SavedModel? {
        guard let library else { return nil }
        do {
            let model = try library.addModel(bytes: data, name: name, sourceSite: site, sourceUrl: url)
            reloadModels()
            printer.show(text: "Saved \(model.name) to your library", isError: false)
            return model
        } catch {
            printer.show(error)
            return nil
        }
    }

    func add(contentsOf url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            add(data, name: url.deletingPathExtension().deletingPathExtension().lastPathComponent)
        } catch {
            printer.show(error)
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

    func remove(_ model: SavedModel) {
        run { try $0.removeModel(id: model.id) }
        ImageCache.shared.remove(Self.thumbnailKey(model.id))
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

    private static func thumbnailKey(_ id: String) -> String { "library:" + id }

    // MARK: Queue

    func enqueue(_ model: SavedModel, request: PrintRequest, copies: UInt32) {
        let added = run { lib in
            _ = try lib.enqueue(modelId: model.id, request: request, copies: copies)
        }
        guard added else { return }
        printer.show(text: copies == 1 ? "Added \(model.name) to the queue"
                                       : "Added \(copies) × \(model.name) to the queue", isError: false)
    }

    func remove(_ entry: QueueEntry) { run { try $0.removeItem(id: entry.id) } }
    func retry(_ entry: QueueEntry) { run { try $0.retryItem(id: entry.id) } }
    func clearFinished() { run { try $0.clearFinished() } }

    func move(from source: IndexSet, to destination: Int) {
        guard let from = source.first, queue.indices.contains(from) else { return }
        let id = queue[from].id
        // SwiftUI's destination counts the moved row itself when moving down.
        let target = destination > from ? destination - 1 : destination
        guard target != from, run({ try $0.moveItem(id: id, toIndex: UInt32(target)) }) else { return }
        history.record("Move in queue",
                       undo: { [weak self] in _ = self?.run { try $0.moveItem(id: id, toIndex: UInt32(from)) } },
                       redo: { [weak self] in _ = self?.run { try $0.moveItem(id: id, toIndex: UInt32(target)) } })
    }

    /// The Rust library, for the Explore tab to save downloads into.
    var printLibrary: PrintLibrary? { library }

    /// Print a saved model now: it goes to the front of the waiting prints
    /// and starts at once if the printer is idle and the plate was confirmed
    /// clear after the last print. Returns nil when it couldn't be queued.
    func printNow(_ model: SavedModel, request: PrintRequest) async -> PrintNowResult? {
        guard let library else { return nil }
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

private final class QueueProgressBridge: ProgressObserver, @unchecked Sendable {
    private let handler: (UInt64, UInt64) -> Void
    init(_ handler: @escaping (UInt64, UInt64) -> Void) { self.handler = handler }
    func onProgress(sentBytes: UInt64, totalBytes: UInt64) { handler(sentBytes, totalBytes) }
}
