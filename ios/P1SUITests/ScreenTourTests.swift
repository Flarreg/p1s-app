import UIKit
import XCTest

/// Pictures of every main screen in landscape and portrait, kept with the
/// test results, so changes to the design can be compared before and after
/// and checked by eye. Uses the demo printer and the seeded test models.
final class ScreenTourTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = true
        app = XCUIApplication()
        app.launchArguments = ["-UITestReset", "-UITestSeed", "-UITestPerf",
                               "-pref.demo.active", "<true/>",
                               "-pref.sidebar.start", "dashboard"] + tourThemeArguments()
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
        // Give the demo printer a moment to connect and report.
        Thread.sleep(forTimeInterval: 4)
    }

    /// Sits on the Dashboard with the demo printer reporting, for the idle
    /// CPU share and memory the app reports.
    func testIdle() {
        app.terminate()
        app.launchArguments.append("-UITestIdle")
        app.launch()
        Thread.sleep(forTimeInterval: 22)
        printPerf(app)
    }

    /// The app switches screens and opens a model by itself while this
    /// test only waits, so the frame timings leave out the test runner's
    /// own work on the app's main thread.
    func testSelfTour() {
        app.terminate()
        app.launchArguments.append("-UITestSelfTour")
        app.launch()
        Thread.sleep(forTimeInterval: 76)
        printPerf(app)
    }

    private func shoot(_ name: String) {
        for (orientation, label) in [(UIDeviceOrientation.landscapeLeft, "landscape"), (.portrait, "portrait")] {
            XCUIDevice.shared.orientation = orientation
            Thread.sleep(forTimeInterval: 1.2)
            // Light and dark, switched inside the app (see TestThemeHook).
            for modeName in tourModes() {
                if tourFixedMode == nil {
                    setAppTheme(dark: modeName == "dark")
                    Thread.sleep(forTimeInterval: 1.2)
                }
                add(tourShot(app, named: "\(label)-\(modeName)-\(name)"))
            }
            if tourFixedMode == nil { setAppTheme(dark: true) }
        }
        XCUIDevice.shared.orientation = .landscapeLeft
        Thread.sleep(forTimeInterval: 1.0)
    }

    /// Taps a sidebar row by its title. False when there's no such row.
    @discardableResult
    private func go(_ titles: [String]) -> Bool {
        for title in titles {
            let row = app.collectionViews.firstMatch.staticTexts[title]
            if row.waitForExistence(timeout: 2), row.isHittable {
                row.tap()
                Thread.sleep(forTimeInterval: 1.5)
                // A tap that lands during a busy frame can be dropped: tap
                // again if the row didn't become the selected one.
                let cell = app.collectionViews.firstMatch.cells.containing(.staticText, identifier: title).firstMatch
                if cell.exists, !cell.isSelected, row.isHittable {
                    row.tap()
                    Thread.sleep(forTimeInterval: 1.5)
                }
                return true
            }
            let button = app.buttons[title]
            if button.exists, button.isHittable {
                button.tap()
                Thread.sleep(forTimeInterval: 1.5)
                return true
            }
        }
        return false
    }

    /// Brings the sidebar back where a workspace hid it.
    private func showSidebar() {
        for label in ["Show Sidebar", "ToggleSidebar", "Sidebar"] {
            let b = app.buttons[label]
            if b.exists, b.isHittable { b.tap(); Thread.sleep(forTimeInterval: 1); return }
        }
    }

    func testTour() {
        shoot("01-dashboard")
        if go(["Camera"]) { shoot("02-camera") }
        XCTAssertTrue(go(["Controls"]), "no Controls row")
        shoot("03-controls")
        // The device page has been called Printer, Maintenance and Device.
        XCTAssertTrue(go(["Device", "Maintenance", "Printer"]), "no device row")
        shoot("04-device")
        XCTAssertTrue(go(["Explore"]), "no Explore row")
        shoot("05-explore")
        XCTAssertTrue(go(["Library"]), "no Library row")
        do {
            shoot("06-library")
            let tile = app.descendants(matching: .any)["model.Four test cubes"]
            if tile.waitForExistence(timeout: 5) {
                tile.tap()
                _ = app.descendants(matching: .any)["preview.ready"].waitForExistence(timeout: 10)
                Thread.sleep(forTimeInterval: 1.5)
                shoot("07-library-model")
                let done = app.navigationBars.buttons["Done"]
                if done.exists { done.tap() }
                Thread.sleep(forTimeInterval: 1)
            }
        }
        XCTAssertTrue(go(["CAD"]), "no CAD row")
        shoot("08-cad")
        showSidebar()
        XCTAssertTrue(go(["Print queue"]), "no Print queue row")
        shoot("10-queue")
        if go(["SD card"]) { shoot("11-sd-card") }
        XCTAssertTrue(go(["Settings"]), "no Settings row")
        shoot("12-settings")
        // Second visits: screens already built once.
        for title in ["Dashboard", "Controls", "Library", "Device"] { go([title]) }
        printPerf(app)
    }
}

/// Prints the app's own timings (launched with -UITestPerf) as METRIC lines.
func printPerf(_ app: XCUIApplication) {
    let probe = app.descendants(matching: .any)["perf"]
    guard probe.waitForExistence(timeout: 5), let text = probe.value as? String else {
        print("METRIC perf unavailable")
        return
    }
    for part in text.components(separatedBy: "; ") { print("METRIC app \(part)") }
}

/// The whole screen. `app.screenshot()` crops to the app's frame, which
/// the simulator still reports in portrait after the iPad turns, so
/// landscape pictures came out cut off; the screen's own picture doesn't.
func uprightScreenshot(_ app: XCUIApplication) -> XCTAttachment {
    XCTAttachment(screenshot: XCUIScreen.main.screenshot())
}

/// A named picture for the results, also written to SHOT_DIR on the test
/// Mac at once, so a run stopped by the time limit keeps what it took.
func tourShot(_ app: XCUIApplication, named name: String) -> XCTAttachment {
    let screenshot = XCUIScreen.main.screenshot()
    let shot = XCTAttachment(screenshot: screenshot)
    shot.name = name
    shot.lifetime = .keepAlways
    if let dir = ProcessInfo.processInfo.environment["SHOT_DIR"], !dir.isEmpty {
        let url = URL(fileURLWithPath: dir).appendingPathComponent("\(name).png")
        try? screenshot.pngRepresentation.write(to: url)
    }
    return shot
}

/// Switches the app under test to light or dark. The simulator's own
/// appearance switch doesn't reach the app on the test Macs, so the app
/// listens for a Darwin notification instead (TestThemeHook, enabled by
/// -UITestThemeHook).
func setAppTheme(dark: Bool) {
    let name = dark ? "app.p1s.control.test.theme.dark" : "app.p1s.control.test.theme.light"
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                         CFNotificationName(name as CFString), nil, nil, true)
}

/// Set by the test run (TEST_RUNNER_TOUR_MODE=light or dark): launch the
/// app in that theme and shoot only it, so every picture shows the app as
/// it looks after a cold launch in that theme, with nothing switched live.
let tourFixedMode: String? = {
    let mode = (ProcessInfo.processInfo.environment["TOUR_MODE"] ?? "").replacingOccurrences(of: "-ax", with: "")
    return mode == "light" || mode == "dark" ? mode : nil
}()

/// TOUR_MODE ending in "-ax" (e.g. dark-ax): the largest accessibility text
/// size, for the research notes' text-size check.
let tourLargestText = (ProcessInfo.processInfo.environment["TOUR_MODE"] ?? "").hasSuffix("-ax")

func tourModes() -> [String] { tourFixedMode.map { [$0] } ?? ["light", "dark"] }

func tourThemeArguments() -> [String] {
    let size = tourLargestText ? ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] : []
    if let mode = tourFixedMode { return ["-pref.theme", mode] + size }
    return ["-UITestThemeHook"] + size
}
