import Darwin
import QuartzCore
import SwiftUI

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
