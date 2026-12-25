import Foundation
import Observation

/// Optional sync with a Spoolman server on the home network: after a print
/// started from this app finishes or stops, the grams it used from each
/// linked slot are sent to that slot's spool. Off until turned on.
///
/// The rules (what counts as sent, what is kept for later, what is dropped,
/// and how a lost reply avoids counting twice) live in p1s-assist and are
/// tested there; this class only does the HTTP and keeps the queue.
@MainActor
@Observable
final class SpoolmanSync {
    static let shared = SpoolmanSync()

    struct Report: Codable, Identifiable, Equatable {
        var id = UUID()
        var spoolID: UInt32
        var grams: Double
        var created = Date()
        /// The spool's used weight just before the first send, to tell a
        /// lost reply from a report that never arrived.
        var usedBefore: Double?
        var attempts = 0
    }

    private(set) var pending: [Report] = []
    /// The last thing worth telling the person, for Settings.
    private(set) var lastMessage: String?
    private(set) var spools: [SpoolmanSpool] = []
    @ObservationIgnored private var flushing = false

    static let timeout: TimeInterval = 10
    /// Kept no longer than this; a report weeks late would be wrong.
    static let maxAge: TimeInterval = 14 * 24 * 3600

    private static var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("spoolman-queue.json")
    }

    init() {
        if let data = try? Data(contentsOf: Self.fileURL),
           let saved = try? JSONDecoder().decode([Report].self, from: data) {
            pending = saved
        }
    }

    var isOn: Bool { UserDefaults.standard.bool(forKey: PrefKey.spoolmanOn) && baseURL != nil }

    /// The server address as typed, checked: http or https, with a host.
    var baseURL: URL? {
        let raw = (UserDefaults.standard.string(forKey: PrefKey.spoolmanURL) ?? "").trimmingCharacters(in: .whitespaces)
        guard let url = URL(string: raw.hasSuffix("/") ? String(raw.dropLast()) : raw),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              url.host?.isEmpty == false else { return nil }
        return url
    }

    /// The spool linked to an AMS tray (0 to 3) or the external spool (254).
    static func linkedSpool(tray: UInt32) -> UInt32? {
        let v = UserDefaults.standard.integer(forKey: PrefKey.spoolmanLink(tray))
        return v > 0 ? UInt32(v) : nil
    }

    static func link(tray: UInt32, spool: UInt32?) {
        UserDefaults.standard.set(Int(spool ?? 0), forKey: PrefKey.spoolmanLink(tray))
    }

    // MARK: Queue

    /// Grams used per tray by a print that just ended.
    func record(_ grams: [UInt32: Double]) {
        guard isOn else { return }
        for (tray, g) in grams.sorted(by: { $0.key < $1.key }) {
            guard let spool = Self.linkedSpool(tray: tray),
                  spoolmanUseRequest(spoolId: spool, grams: g) != nil else { continue }
            pending.append(Report(spoolID: spool, grams: g))
        }
        save()
        Task { await flush() }
    }

    /// Sends what's waiting, oldest first, one at a time.
    func flush() async {
        guard isOn, !flushing, let base = baseURL else { return }
        flushing = true
        defer { flushing = false }
        pending.removeAll { Date().timeIntervalSince($0.created) > Self.maxAge }
        var index = 0
        while index < pending.count {
            let report = pending[index]
            switch await send(report, base: base, index: index) {
            case .sent:
                pending.remove(at: index)
            case .dropped(let message):
                lastMessage = message
                pending.remove(at: index)
            case .keep(let message):
                lastMessage = message
                pending[index].attempts += 1
                save()
                return  // Spoolman isn't answering; the rest waits too.
            }
            save()
        }
        if pending.isEmpty, lastMessage != nil { lastMessage = nil }
    }

    private enum SendResult { case sent, dropped(String), keep(String) }

    private func send(_ report: Report, base: URL, index: Int) async -> SendResult {
        // Read the spool first: the first time to note its used weight, and
        // on a retry to see whether the last send was applied after all.
        let (status, body) = await request("GET", base: base, path: "/api/v1/spool/\(report.spoolID)", body: nil)
        if status == 404 {
            return .dropped("Spool \(report.spoolID) is no longer in Spoolman. Link the slot to another spool.")
        }
        guard status.map({ (200..<300).contains($0) }) == true, let spool = spoolmanParseSpool(body: body) else {
            if case .retry(let message) = spoolmanOutcome(status: status, body: body) { return .keep(message) }
            return .keep("Spoolman didn't answer. It'll be sent when it's reachable.")
        }
        if let before = report.usedBefore {
            if spoolmanAlreadyApplied(usedBefore: before, grams: report.grams, usedNow: spool.usedWeight) {
                return .sent
            }
        } else {
            pending[index].usedBefore = spool.usedWeight
            save()
        }
        guard let use = spoolmanUseRequest(spoolId: report.spoolID, grams: report.grams) else {
            return .dropped("A report of \(report.grams) g couldn't be right, so it wasn't sent.")
        }
        let (putStatus, putBody) = await request(use.method, base: base, path: use.path, body: use.body)
        switch spoolmanOutcome(status: putStatus, body: putBody) {
        case .sent: return .sent
        case .retry(let message): return .keep(message)
        case .drop(let message): return .dropped(message)
        }
    }

    /// Lists spools, for linking slots in Settings. Returns a message when
    /// it couldn't.
    @discardableResult
    func loadSpools() async -> String? {
        guard let base = baseURL else { return "Enter the address of your Spoolman server, starting with http://" }
        let (status, body) = await request("GET", base: base, path: "/api/v1/spool", body: nil)
        guard let status else { return "Spoolman didn't answer at that address." }
        guard (200..<300).contains(status) else { return "Spoolman answered with code \(status)." }
        let list = spoolmanParseList(body: body)
        if let error = list.error { return error }
        spools = list.spools
        return nil
    }

    private func request(_ method: String, base: URL, path: String, body: String?) async -> (UInt16?, String) {
        guard let url = URL(string: base.absoluteString + path) else { return (nil, "") }
        var req = URLRequest(url: url, timeoutInterval: Self.timeout)
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            req.httpBody = Data(body.utf8)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            let code = (response as? HTTPURLResponse).map { UInt16(clamping: $0.statusCode) }
            // Spoolman's replies are small; anything huge isn't Spoolman.
            let text = data.count > 2_000_000 ? "" : String(decoding: data, as: UTF8.self)
            return (code, text)
        } catch {
            return (nil, "")
        }
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(pending) else { return }
        try? FileManager.default.createDirectory(at: Self.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: Self.fileURL, options: .atomic)
    }
}
