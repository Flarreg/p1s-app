import Foundation
import Observation
import UIKit
import UserNotifications

/// Start a print at a chosen time. The P1S can't do this itself over the
/// network, so this app sends the start when the time comes, which only
/// works while it stays open: the screen is kept on while a start waits.
/// If the app was closed, nothing starts, and the next launch says so.
///
/// The rules for when it may start (on time, printer idle and answering,
/// no warning, bed cool, no other print since) live in p1s-assist's start
/// module and are tested there. Past a 2-minute grace it never starts.
@MainActor
@Observable
final class StartLater {
    static let shared = StartLater()

    struct Job {
        let data: Data
        let name: String
        let request: PrintRequest
        let at: Date
        let scheduledAt: Date
    }

    private(set) var job: Job?
    /// What happened to the last scheduled start, when it didn't go ahead
    /// or when it did; shown on the Dashboard until dismissed.
    private(set) var lastMessage: String?
    private(set) var lastWasProblem = false
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var sawPrintSince = false

    private static let savedName = "startLater.name"
    private static let savedAt = "startLater.at"

    init() {
        // A start that was waiting when the app was closed: say it was missed.
        let d = UserDefaults.standard
        if let name = d.string(forKey: Self.savedName) {
            let at = Date(timeIntervalSince1970: d.double(forKey: Self.savedAt))
            lastMessage = "\(name) was set to start at \(at.formatted(date: .omitted, time: .shortened)), but the app was closed, so it didn't start."
            lastWasProblem = true
            d.removeObject(forKey: Self.savedName)
            d.removeObject(forKey: Self.savedAt)
        }
    }

    /// Nil when scheduled, else why not.
    func schedule(data: Data, name: String, request: PrintRequest, at: Date) -> String? {
        let now = Date()
        guard startLaterValidTime(startAt: at.timeIntervalSince1970, now: now.timeIntervalSince1970) else {
            return "Pick a time later today or tomorrow, within 24 hours."
        }
        guard job == nil else { return "Another print is already waiting to start. Cancel it first." }
        job = Job(data: data, name: name, request: request, at: at, scheduledAt: now)
        sawPrintSince = false
        lastMessage = nil
        UserDefaults.standard.set(name, forKey: Self.savedName)
        UserDefaults.standard.set(at.timeIntervalSince1970, forKey: Self.savedAt)
        loop?.cancel()
        loop = Task { [weak self] in await self?.run() }
        return nil
    }

    func cancel() {
        loop?.cancel()
        loop = nil
        job = nil
        clearSaved()
    }

    func dismissMessage() { lastMessage = nil }

    private func clearSaved() {
        UserDefaults.standard.removeObject(forKey: Self.savedName)
        UserDefaults.standard.removeObject(forKey: Self.savedAt)
    }

    private func run() async {
        while !Task.isCancelled, let job {
            let decision = decision(for: job)
            switch decision {
            case .wait:
                try? await Task.sleep(for: .seconds(2))
            case .start:
                await begin(job)
                return
            case .missed:
                finish("\(job.name) was set to start at \(job.at.formatted(date: .omitted, time: .shortened)), but the app wasn't running then, so it didn't start.", problem: true)
                return
            case .blocked(let message):
                finish("\(job.name): \(message)", problem: true)
                return
            }
        }
    }

    private func decision(for job: Job) -> StartDecision {
        let printer = AlertCenter.shared.printer
        let status = printer?.status
        if status?.jobActive == true { sawPrintSince = true }
        let ended = PrintHistory.shared.entries.first?.ended
        let printedSince = sawPrintSince || (ended.map { $0 > job.scheduledAt } ?? false)
        var fresh = false
        if let age = printer?.secondsSinceUpdate() { fresh = age <= 10 }
        let idle = status.map { !$0.jobActive && ($0.state == .idle || $0.state == .finished) } ?? false
        let check = StartCheck(printerIdle: idle,
                               hasProblem: status?.errorCode != nil || !AlertCenter.shared.clearWithoutAsking,
                               bedTemp: status?.bedTemp,
                               connected: printer?.isConnected == true && fresh,
                               printedSinceScheduled: printedSince)
        return startLaterDecide(startAt: job.at.timeIntervalSince1970, now: Date().timeIntervalSince1970, check: check)
    }

    private func begin(_ job: Job) async {
        guard let printer = AlertCenter.shared.printer else {
            finish("\(job.name) didn't start: the printer wasn't set up.", problem: true)
            return
        }
        do {
            let result = try await printer.startPrint(job.data, fileName: job.name, request: job.request) { _ in }
            finish(result == .confirmed ? "\(job.name) started at \(Date().formatted(date: .omitted, time: .shortened)), as scheduled."
                                        : "\(job.name) was sent at its start time. The printer hasn't confirmed it yet.",
                   problem: false)
        } catch {
            finish("\(job.name) didn't start at its time: \(describe(error))", problem: true)
        }
    }

    private func finish(_ message: String, problem: Bool) {
        self.job = nil
        loop = nil
        clearSaved()
        lastMessage = message
        lastWasProblem = problem
        AlertCenter.shared.printer?.show(text: message, isError: problem, force: true)
        let content = UNMutableNotificationContent()
        content.title = problem ? "Scheduled print didn't start" : "Scheduled print started"
        content.body = message
        content.sound = .default
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "app.p1s.start-later", content: content, trigger: nil))
    }
}
