import Foundation
import Observation

/// Whether the iPad is in Low Power Mode, as an observable value so views
/// redraw when it changes. Settings › Performance can drop Liquid Glass and
/// looping animations while it is on, and the camera can slow down.
@Observable
final class PowerState: @unchecked Sendable {
    static let shared = PowerState()

    private(set) var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    @ObservationIgnored private var token: NSObjectProtocol?

    private init() {
        token = NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            self?.lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
    }
}
