import Darwin
import QuartzCore
import SwiftUI
import UIKit

/// Timings for the speed tests. Off unless the app is launched with
/// -UITestPerf, so an ordinary launch pays nothing for it. The UI tests read
/// the summary from a tiny element in the window and print it to the log.
@MainActor
@Observable
final class Perf {
    static let shared = Perf()
    nonisolated static let enabled = ProcessInfo.processInfo.arguments.contains("-UITestPerf")

    @ObservationIgnored private var starts: [String: CFTimeInterval] = [:]
    private(set) var samples: [String: [Double]] = [:]

    func begin(_ key: String) {
        guard Self.enabled else { return }
        starts[key] = CACurrentMediaTime()
    }

    /// Ends `key` if it was begun; a second end does nothing.
    func end(_ key: String) {
        guard Self.enabled, let start = starts.removeValue(forKey: key) else { return }
        add(key, (CACurrentMediaTime() - start) * 1000)
    }

    /// Ends every timing whose key starts with `prefix`.
    func end(prefix: String) {
        guard Self.enabled else { return }
        for key in starts.keys where key.hasPrefix(prefix) { end(key) }
    }

    @ObservationIgnored private var marked: Set<String> = []
    /// How many times each counted thing happened, such as a view's body
    /// being worked out. Read by the idle measurement.
    @ObservationIgnored private(set) var counts: [String: Int] = [:]

    /// Counts one more `key`. Cheap and safe in a view's body.
    func count(_ key: String) {
        guard Self.enabled else { return }
        counts[key, default: 0] += 1
    }

    /// Records the time since the process started under `key`, the first
    /// time only. Safe to call from a view's body: the sample is stored on
    /// the next turn of the run loop, outside the view update.
    func markOnce(_ key: String) {
        guard Self.enabled, !marked.contains(key), let ms = Self.sinceProcessStart() else { return }
        marked.insert(key)
        Task { @MainActor in self.add(key, ms) }
    }

    func add(_ key: String, _ ms: Double) {
        guard Self.enabled else { return }
        samples[key, default: []].append(ms)
    }

    /// The most memory the app has held so far, in megabytes, as the system
    /// counts it against the app (the figure that gets an app stopped).
    nonisolated static func peakMemoryMB() -> Double? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return Double(info.ledger_phys_footprint_peak) / 1_048_576
    }

    /// "key n=3 p50=120 p95=180 max=200; ..." sorted by key, then the
    /// memory peak.
    var summary: String {
        let memory = Self.peakMemoryMB().map { [String(format: "memory.peak_mb n=1 p50=%.0f p95=%.0f max=%.0f", $0, $0, $0)] } ?? []
        return (timings + memory).joined(separator: "; ")
    }

    private var timings: [String] {
        samples.keys.sorted().map { key in
            let v = samples[key]!.sorted()
            let p = { (q: Double) in v[min(v.count - 1, Int(Double(v.count) * q))] }
            return String(format: "%@ n=%d p50=%.0f p95=%.0f max=%.0f", key, v.count, p(0.5), p(0.95), v.last!)
        }
    }

    /// CPU time the app has used so far, user and system, in seconds.
    nonisolated static func cpuSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        let u = Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1_000_000
        let s = Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1_000_000
        return u + s
    }

    @ObservationIgnored private var idleStarted = false

    /// Share of one core the app uses while it sits on its first screen:
    /// 8 s to settle after launch, then 10 s measured. Stored as idle.cpu_pct.
    func measureIdle() {
        // Only for the idle test: elsewhere the test is busy tapping.
        guard Self.enabled, !idleStarted,
              ProcessInfo.processInfo.arguments.contains("-UITestIdle") else { return }
        idleStarted = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(8))
            AnimationAudit.run(after: 0, tag: "idle")
            let a = Self.cpuSeconds()
            let before = self.counts
            let watch = MainThreadWatch()
            watch.start()
            try? await Task.sleep(for: .seconds(10))
            watch.stop()
            self.add("idle.cpu_pct", (Self.cpuSeconds() - a) / 10 * 100)
            // How often the main thread woke and how long it worked: ~60
            // wakes a second means something animates without end.
            self.add("idle.main_wakes_per_s", Double(watch.wakes) / 10)
            self.add("idle.main_busy_pct", watch.busy / 10 * 100)
            for (key, n) in self.counts {
                self.add("idle.\(key)_per_s", Double(n - (before[key] ?? 0)) / 10)
            }
        }
    }

    /// Milliseconds since the process started, for the launch time.
    nonisolated static func sinceProcessStart() -> Double? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return nil }
        let start = info.kp_proc.p_un.__p_starttime
        let started = Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000
        return (Date().timeIntervalSince1970 - started) * 1000
    }
}

/// The element the UI tests read. Nearly invisible, and only there under -UITestPerf.
struct PerfProbe: View {
    var body: some View {
        Text(" ")
            .font(.system(size: 1))
            .frame(width: 2, height: 2)
            .opacity(0.02)
            .allowsHitTesting(false)
            .accessibilityIdentifier("perf")
            .accessibilityValue(Perf.shared.summary)
    }
}

/// Counts the main run loop's wake-ups and the time between each wake and
/// the next sleep, for the idle measurement.
@MainActor
final class MainThreadWatch {
    private(set) var wakes = 0
    private(set) var busy: Double = 0
    private var woke: CFTimeInterval = 0
    private var observer: CFRunLoopObserver?

    func start() {
        let o = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue, true, 0) { [weak self] _, activity in
            MainActor.assumeIsolated {
                guard let self else { return }
                let now = CACurrentMediaTime()
                if activity == .afterWaiting {
                    self.wakes += 1
                    self.woke = now
                } else if self.woke > 0 {
                    self.busy += now - self.woke
                    self.woke = 0
                }
            }
        }
        observer = o
        CFRunLoopAddObserver(CFRunLoopGetMain(), o, .commonModes)
    }

    func stop() {
        if let observer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
        observer = nil
    }
}

/// Lists the animations still running on screen a few seconds after
/// something opens, for the speed tests: an animation that never ends keeps
/// the app from settling. Each one found becomes a sample named
/// "anim.<layer class>.<animation key>" with its duration.
@MainActor
enum AnimationAudit {
    static func run(after seconds: Double, tag: String) {
        guard Perf.enabled else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(seconds))
            let windows = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap(\.windows)
            var found = 0
            for w in windows { walk(w.layer, tag: tag, found: &found) }
            Perf.shared.add("anim.\(tag).count", Double(found))
        }
    }

    private static func walk(_ layer: CALayer, tag: String, found: inout Int) {
        for key in layer.animationKeys() ?? [] {
            guard let a = layer.animation(forKey: key) else { continue }
            found += 1
            let name = String(describing: type(of: layer)).replacingOccurrences(of: " ", with: "")
            let length = a.repeatCount.isInfinite || a.repeatCount > 1000 || a.repeatDuration.isInfinite ? -1 : a.duration
            Perf.shared.add("anim.\(tag).\(name).\(key)", length)
        }
        for sub in layer.sublayers ?? [] { walk(sub, tag: tag, found: &found) }
    }
}

/// Frame timing for a short while after something moves on screen, for the
/// speed tests: the worst gap between frames and how many frames took more
/// than one and a half times as long as they should. Stored as
/// "frames.<tag>.worst_ms" and "frames.<tag>.hitches".
@MainActor
final class FrameWatch: NSObject {
    private static var active: [FrameWatch] = []
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    private var worst: CFTimeInterval = 0
    private var hitches = 0
    private var worstAt: CFTimeInterval = 0
    private var sawFirst = false
    private let tag: String
    private let start: CFTimeInterval
    private let until: CFTimeInterval
    /// When the latest watch of each tag began, for `mark`.
    private static var starts: [String: CFTimeInterval] = [:]

    private init(tag: String, seconds: Double) {
        self.tag = tag
        start = CACurrentMediaTime()
        until = start + seconds
        // The first frame counts from the tap, so work done right after it
        // shows up as a long frame too.
        last = start
    }

    /// Records how long after the latest `watch(tag)` a step happened, so a
    /// long frame can be matched to the step that caused it.
    static func mark(_ tag: String, _ step: String) {
        guard Perf.enabled, let start = starts[tag] else { return }
        Perf.shared.add("frames.\(tag).at.\(step)", (CACurrentMediaTime() - start) * 1000)
    }

    static func watch(_ tag: String, seconds: Double = 1.2) {
        guard Perf.enabled else { return }
        let w = FrameWatch(tag: tag, seconds: seconds)
        starts[tag] = w.start
        let link = CADisplayLink(target: w, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        w.link = link
        active.append(w)
    }

    @objc private func tick(_ link: CADisplayLink) {
        let now = link.timestamp
        let expected = max(link.targetTimestamp - link.timestamp, 1.0 / 120)
        if !sawFirst {
            // How soon the tap showed anything: the first frame after it.
            sawFirst = true
            // The tick's own time, not the display link's timestamp, which
            // is the start of the frame and can come before the tap.
            Perf.shared.add("frames.\(tag).first_ms", (CACurrentMediaTime() - start) * 1000)
        }
        if last > 0 {
            let gap = now - last
            if gap > worst { worst = gap; worstAt = last - start }
            if gap > expected * 1.5 { hitches += 1 }
        }
        last = now
        if now >= until {
            link.invalidate()
            Perf.shared.add("frames.\(tag).worst_ms", worst * 1000)
            Perf.shared.add("frames.\(tag).hitches", Double(hitches))
            Perf.shared.add("frames.\(tag).worst_starts_ms", worstAt * 1000)
            Self.active.removeAll { $0 === self }
        }
    }
}
