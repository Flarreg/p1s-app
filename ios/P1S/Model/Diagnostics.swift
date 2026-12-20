import Foundation
import MetricKit
import UIKit

/// What the app can find out about its own crashes, kept on the iPad and
/// shown in Settings › Diagnostics so a crash can be traced from evidence.
///
/// Three sources:
/// - MetricKit crash reports (the system's own, with the call stack), which
///   iPadOS hands over on the next launch.
/// - A short log of what the app was doing (screens, files opened, preview
///   loading), written line by line so it survives a crash.
/// - An "it didn't stop cleanly" marker: set while the app is in front,
///   cleared when it goes to the background. Still set at launch means the
///   last session ended in the foreground without warning, which is also how
///   a memory kill looks (MetricKit doesn't report those as crashes).
final class Diagnostics: NSObject, MXMetricManagerSubscriber, @unchecked Sendable {
    static let shared = Diagnostics()

    struct Report: Identifiable, Hashable {
        let id: String
        let date: Date
        let title: String
        let url: URL
    }

    private let lock = NSLock()
    private let dir: URL
    private var handle: FileHandle?
    private var started = false
    /// Lines kept per session; older ones are dropped when the file rolls.
    private static let maxLines = 400
    private var lines = 0

    private override init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        dir = base.appendingPathComponent("Diagnostics", isDirectory: true)
        super.init()
    }

    private var logURL: URL { dir.appendingPathComponent("session.log") }
    private var markerURL: URL { dir.appendingPathComponent("running") }

    /// Call once at launch, before anything else is logged.
    func start() {
        lock.withLock {
            guard !started else { return }
            started = true
            let fm = FileManager.default
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            // The last session ended in the foreground without a clean stop:
            // keep its log as a report.
            if !inUITest, fm.fileExists(atPath: markerURL.path), let previous = try? String(contentsOf: logURL, encoding: .utf8) {
                let lastStep = previous.split(separator: "\n").last.map(String.init) ?? "nothing logged"
                let text = """
                The app stopped while it was open, without closing normally. This is a crash or the \
                system ending the app for using too much memory.

                Last step: \(lastStep)

                What the app was doing:
                \(previous)
                """
                write(text, named: "stopped-\(Self.stamp()).txt")
            }
            try? Data().write(to: logURL)
            fm.createFile(atPath: logURL.path, contents: nil)
            handle = try? FileHandle(forWritingTo: logURL)
            lines = 0
        }
        setForeground(true)
        note("Launched, version \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?")")
        MXMetricManager.shared.add(self)
        // Earlier crash reports are written out off the main thread, so a
        // pile of them never slows the launch.
        DispatchQueue.global(qos: .utility).async { [self] in
            didReceive(MXMetricManager.shared.pastDiagnosticPayloads)
        }
        NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification,
                                               object: nil, queue: nil) { [weak self] _ in
            self?.note("Memory warning from iPadOS")
        }
    }

    /// UI tests stop the app at any moment, which isn't a crash.
    private let inUITest = ProcessInfo.processInfo.arguments.contains("-UITestReset")

    /// The app is in front (marker set) or in the background (cleared).
    func setForeground(_ on: Bool) {
        if inUITest { return }
        lock.withLock {
            if on {
                FileManager.default.createFile(atPath: markerURL.path, contents: nil)
            } else {
                try? FileManager.default.removeItem(at: markerURL)
            }
        }
    }

    /// One line in the log, with the time.
    func note(_ text: String) {
        let line = "\(Self.time.string(from: Date()))  \(text)\n"
        lock.withLock {
            guard let handle, let data = line.data(using: .utf8) else { return }
            if lines >= Self.maxLines {
                // Keep the newest half.
                if let all = try? String(contentsOf: logURL, encoding: .utf8) {
                    let keep = all.split(separator: "\n").suffix(Self.maxLines / 2).joined(separator: "\n") + "\n"
                    try? handle.truncate(atOffset: 0)
                    try? handle.write(contentsOf: Data(keep.utf8))
                    lines = Self.maxLines / 2
                }
            }
            try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
            lines += 1
        }
    }

    // MARK: MetricKit

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for payload in payloads {
            for crash in payload.crashDiagnostics ?? [] {
                var head = "Crash"
                if let type = crash.exceptionType { head += ", exception \(type)" }
                if let code = crash.exceptionCode { head += " code \(code)" }
                if let signal = crash.signal { head += ", signal \(signal)" }
                if let reason = crash.terminationReason { head += "\nReason: \(reason)" }
                let stack = String(data: crash.callStackTree.jsonRepresentation(), encoding: .utf8) ?? ""
                let text = """
                \(head)
                From \(payload.timeStampBegin.formatted()) to \(payload.timeStampEnd.formatted())
                App version \(crash.metaData.applicationBuildVersion), \(crash.metaData.osVersion), \(crash.metaData.deviceType)

                Call stack (MetricKit JSON):
                \(stack)
                """
                // The same report can come again on a later launch; its time
                // and stack name it, so a second copy is skipped.
                let id = String(format: "%08x", Self.fnv(stack + head))
                let name = "crash-\(Int(payload.timeStampBegin.timeIntervalSince1970))-\(id).txt"
                lock.withLock {
                    if !FileManager.default.fileExists(atPath: dir.appendingPathComponent(name).path) { write(text, named: name) }
                }
            }
        }
    }

    // MARK: Reports

    var reports: [Report] {
        let keys: [URLResourceKey] = [.creationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys)) ?? []
        return files
            .filter { $0.pathExtension == "txt" }
            .compactMap { url -> Report? in
                let date = (try? url.resourceValues(forKeys: Set(keys)).creationDate) ?? .distantPast
                let first = (try? String(contentsOf: url, encoding: .utf8))?.split(separator: "\n").first.map(String.init) ?? ""
                let title = url.lastPathComponent.hasPrefix("crash") ? first : "Stopped without closing"
                return Report(id: url.lastPathComponent, date: date, title: title, url: url)
            }
            .sorted { $0.date > $1.date }
    }

    /// This session's log so far.
    var currentLog: String { (try? String(contentsOf: logURL, encoding: .utf8)) ?? "" }

    func delete(_ report: Report) { try? FileManager.default.removeItem(at: report.url) }

    func deleteAll() { for r in reports { delete(r) } }

    // MARK: Helpers

    /// Needs the lock held.
    private func write(_ text: String, named name: String) {
        // At most 30 reports; drop the oldest.
        let old = reportsUnlocked().dropFirst(29)
        for url in old { try? FileManager.default.removeItem(at: url) }
        try? text.write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    private func reportsUnlocked() -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.creationDateKey])) ?? []
        return files.filter { $0.pathExtension == "txt" }.sorted {
            let a = (try? $0.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            return a > b
        }
    }

    /// A hash that stays the same between launches (Swift's own doesn't).
    private static func fnv(_ text: String) -> UInt32 {
        var h: UInt32 = 2_166_136_261
        for b in text.utf8 { h = (h ^ UInt32(b)) &* 16_777_619 }
        return h
    }

    private static func stamp() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f.string(from: Date())
    }

    private static let time: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()
}
