import Foundation
import Observation

/// A record of every print this iPad watched, kept on the device.
///
/// The printer itself forgets a job once the next one starts, so the app
/// writes its own log: a job begins when the printer reports preparing or
/// printing with a job name, and ends when it reports finished, failed or
/// idle. The job in progress is saved too, so closing the app mid-print still
/// gives the right start time when it comes back.
@MainActor
@Observable
final class PrintHistory {
    static let shared = PrintHistory()

    struct Entry: Codable, Identifiable, Equatable {
        enum Outcome: String, Codable, CaseIterable {
            case finished, failed, cancelled
            var title: String {
                switch self {
                case .finished: "Finished"
                case .failed: "Failed"
                case .cancelled: "Canceled"
                }
            }
        }

        var id = UUID()
        var name: String
        /// Nil when the app first saw the job part-way through.
        var started: Date?
        var ended: Date
        var outcome: Outcome
        var totalLayers: UInt32?
        var errorCode: String?
        /// The printer's first time left once it started printing, and when
        /// that was. Both nil in entries from before Dec 25 and when the app
        /// didn't see the print start.
        var estimatedMinutes: UInt32?
        var printingStarted: Date?

        var duration: TimeInterval? { started.map { ended.timeIntervalSince($0) } }
    }

    private struct ActiveJob: Codable, Equatable {
        var name: String
        var started: Date?
        var totalLayers: UInt32?
        var estimatedMinutes: UInt32?
        var printingStarted: Date?
    }

    private struct Stored: Codable {
        var entries: [Entry]
        var active: ActiveJob?
    }

    /// Newest first.
    private(set) var entries: [Entry] = []
    @ObservationIgnored private var active: ActiveJob?

    /// Older entries past this are dropped; a year of daily printing.
    static let limit = 400

    private static var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("print-history.json")
    }

    private init() {
        guard let data = try? Data(contentsOf: Self.fileURL),
              let stored = try? JSONDecoder().decode(Stored.self, from: data) else { return }
        entries = stored.entries
        active = stored.active
    }

    // MARK: Watching the printer

    /// Calibration and self-test jobs: their G-code lives in the printer's
    /// firmware under /usr/, or they carry its calibration names.
    static func isPrinterRoutine(_ s: StatusSnapshot) -> Bool {
        if let file = s.gcodeFile, file.hasPrefix("/usr/") { return true }
        guard let name = s.jobName?.lowercased() else { return false }
        let routines = ["auto_cali_for_user_param", "auto_pa_line_calib_mode", "pa_line_calib_mode", "pa_pattern_calib_mode"]
        return routines.contains { name.hasPrefix($0) }
    }

    /// Called by `PrinterModel` when a status report differs from the last.
    /// Returns the entry this report closed, if it closed one.
    @discardableResult
    func observe(previous: StatusSnapshot?, current: StatusSnapshot) -> Entry? {
        guard current.hasData, Prefs.keepHistory else { return nil }
        // The printer's own routines (calibration, the first-run self-test)
        // report like prints. They aren't the person's prints, and counting
        // them took filament off a spool's estimate.
        if Self.isPrinterRoutine(current) { return nil }
        let running = [JobState.preparing, .printing, .paused].contains(current.state)

        if running, let name = current.jobName, !name.isEmpty {
            if active?.name != name {
                // A new job. If another was still open (the printer jumped
                // straight to the next one), close it as unknown-cancelled.
                if let open = active { close(open, outcome: .cancelled, errorCode: nil) }
                // We only know the true start if we saw it begin.
                let sawStart = previous.map { ![JobState.preparing, .printing, .paused].contains($0.state) } ?? false
                    || current.state == .preparing
                active = ActiveJob(name: name, started: sawStart ? Date() : nil, totalLayers: current.totalLayers)
                save()
            } else if active?.totalLayers == nil, let layers = current.totalLayers {
                active?.totalLayers = layers
                save()
            }
            // The first time left once printing starts, for the learned
            // estimate. Only when the app saw the job begin, so the time it
            // took is known.
            if let job = active, job.started != nil, job.estimatedMinutes == nil,
               current.state == .printing, (current.percent ?? 100) <= 1,
               let left = current.remainingMinutes, left > 0 {
                active?.estimatedMinutes = left
                active?.printingStarted = Date()
                save()
            }
            return nil
        }

        guard let open = active else { return nil }
        switch current.state {
        case .finished:
            let e = close(open, outcome: .finished, errorCode: nil)
            SpoolStore.shared.noteEnd(share: 1)
            return e
        case .failed:
            // The printer reports a cancel as failed with no error code.
            let e = close(open, outcome: current.errorCode == nil ? .cancelled : .failed, errorCode: current.errorCode)
            SpoolStore.shared.noteEnd(share: Self.share(previous, current))
            return e
        case .idle:
            let e = close(open, outcome: .cancelled, errorCode: nil)
            SpoolStore.shared.noteEnd(share: Self.share(previous, current))
            return e
        default:
            return nil
        }
    }

    /// How much of a stopped job printed, from the last progress seen.
    private static func share(_ previous: StatusSnapshot?, _ current: StatusSnapshot) -> Double {
        let percent = current.percent.flatMap { $0 > 0 ? $0 : nil } ?? previous?.percent ?? 0
        return Double(percent) / 100
    }

    @discardableResult
    private func close(_ job: ActiveJob, outcome: Entry.Outcome, errorCode: String?) -> Entry {
        let entry = Entry(name: job.name, started: job.started, ended: Date(), outcome: outcome,
                          totalLayers: job.totalLayers, errorCode: errorCode,
                          estimatedMinutes: job.estimatedMinutes, printingStarted: job.printingStarted)
        entries.insert(entry, at: 0)
        if entries.count > Self.limit {
            FailurePhotos.remove(entries[Self.limit...].map(\.id))
            entries.removeLast(entries.count - Self.limit)
        }
        active = nil
        save()
        return entry
    }

    /// What to multiply the printer's time left by, learned from finished
    /// prints; nil until there are enough (see p1s-assist's estimate rules).
    var timeFactor: Double? {
        let samples = entries.compactMap { e -> TimeSample? in
            guard e.outcome == .finished, let est = e.estimatedMinutes, let from = e.printingStarted else { return nil }
            return TimeSample(estimatedMinutes: Double(est), actualMinutes: e.ended.timeIntervalSince(from) / 60)
        }
        return learnedTimeFactor(samples: samples)
    }

    // MARK: Editing

    func delete(_ ids: Set<Entry.ID>) {
        entries.removeAll { ids.contains($0.id) }
        FailurePhotos.remove(ids)
        save()
    }

    func clear() {
        entries = []
        FailurePhotos.removeAll()
        active = nil
        save()
    }

    // MARK: Summary

    struct Summary: Equatable {
        var count = 0
        var finished = 0
        var printTime: TimeInterval = 0
        /// Share of finished jobs among finished and failed (cancels are a
        /// choice, not a failure, so they don't count against it).
        var successRate: Double? = nil
    }

    func summary(of list: [Entry]) -> Summary {
        var s = Summary()
        var failed = 0
        for e in list {
            s.count += 1
            if e.outcome == .finished { s.finished += 1 }
            if e.outcome == .failed { failed += 1 }
            s.printTime += e.duration ?? 0
        }
        let judged = s.finished + failed
        s.successRate = judged > 0 ? Double(s.finished) / Double(judged) : nil
        return s
    }

    // MARK: Storage

    /// Writes on a background queue; the file is small (about 200 bytes an
    /// entry) and replaced atomically, so a crash mid-write keeps the old one.
    private static let writer = DispatchQueue(label: "p1s.history.write", qos: .utility)

    private func save() {
        let stored = Stored(entries: entries, active: active)
        let url = Self.fileURL
        // One queue, in order: two saves on the global queue could land in
        // either order and leave the older list on disk.
        Self.writer.async {
            guard let data = try? JSONEncoder().encode(stored) else { return }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }
}
