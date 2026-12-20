import XCTest

/// Pictures of every screen and state for the full design review: each
/// Settings page, the Playground tools, the jog pad, purge, every alert
/// level, empty states, sheets, and dark mode. Landscape and portrait.
/// Nothing here asserts much: a missing screen is skipped and noted, so one
/// moved button doesn't cost the rest of the pictures.
final class FullTourTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = true
    }

    private func launch(_ extra: [String] = [], seed: Bool = true, start: String = "dashboard") {
        app = XCUIApplication()
        app.launchArguments = ["-UITestReset", "-pref.demo.active", "<true/>", "-pref.sidebar.start", start,
                               "-pref.viewer.hintSeen", "<true/>"]
            + (seed ? ["-UITestSeed"] : []) + extra
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
        Thread.sleep(forTimeInterval: 4)
    }

    private func shoot(_ name: String, portrait: Bool = true) {
        let turns: [(UIDeviceOrientation, String)] = portrait
            ? [(.landscapeLeft, "landscape"), (.portrait, "portrait")] : [(.landscapeLeft, "landscape")]
        for (orientation, label) in turns {
            XCUIDevice.shared.orientation = orientation
            Thread.sleep(forTimeInterval: 1.0)
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = "\(label)-\(name)"
            shot.lifetime = .keepAlways
            add(shot)
        }
        XCUIDevice.shared.orientation = .landscapeLeft
        Thread.sleep(forTimeInterval: 0.8)
    }

    private func note(_ text: String) { print("TOUR skipped: \(text)") }

    /// Taps the first hittable element with one of these labels.
    @discardableResult
    private func tap(_ labels: [String], wait: TimeInterval = 2) -> Bool {
        for label in labels {
            for query in [app.buttons, app.staticTexts, app.cells, app.otherElements] {
                let e = query[label].firstMatch
                if e.waitForExistence(timeout: wait), e.isHittable {
                    e.tap()
                    Thread.sleep(forTimeInterval: 1.0)
                    return true
                }
            }
        }
        note(labels.joined(separator: "/"))
        return false
    }

    private func sidebar(_ title: String) -> Bool {
        let row = app.collectionViews.firstMatch.staticTexts[title]
        if row.waitForExistence(timeout: 3), row.isHittable {
            row.tap()
            Thread.sleep(forTimeInterval: 1.2)
            return true
        }
        return tap([title])
    }

    private func back(_ labels: [String]) {
        for label in labels + ["Back"] {
            let b = app.navigationBars.buttons[label].firstMatch
            if b.exists, b.isHittable { b.tap(); Thread.sleep(forTimeInterval: 0.8); return }
        }
        note("back from \(labels)")
    }

    private func done() {
        for label in ["Done", "Close", "Cancel", "Not now"] {
            let b = app.buttons[label].firstMatch
            if b.exists, b.isHittable { b.tap(); Thread.sleep(forTimeInterval: 1.0); return }
        }
    }

    private func slug(_ s: String) -> String {
        s.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" }.reduce(into: "") { $0.append($1) }
    }

    // MARK: Settings

    private let groups: [(String, [String])] = [
        ("Printer", ["Printer connection", "Demo printer", "Saved printers", "Controls", "Camera", "Failure detection", "Warnings and safety"]),
        ("Printing and filament", ["Print defaults", "Filament and cost", "Alerts and banners", "Explore and slicer", "PC server", "Print history"]),
        ("Appearance and layout", ["Appearance", "Units", "Sidebar", "Dashboard", "Library", "CAD"]),
        ("Advanced", ["Performance", "Keyboard shortcuts", "Storage", "Diagnostics"]),
    ]

    func testSettingsPages() {
        launch(start: "settings")
        shoot("settings-home")
        for (group, pages) in groups {
            guard tap([group]) else { continue }
            shoot("settings-\(slug(group))")
            for page in pages {
                guard tap([page]) else { continue }
                shoot("settings-page-\(slug(page))")
                if page == "Explore and slicer" { done() } else { back([group]) }
            }
            back(["Settings"])
        }
        if tap(["About"]) { shoot("settings-page-about"); back(["Settings"]) }
        // Search finds a single setting.
        let field = app.searchFields.firstMatch
        if field.waitForExistence(timeout: 3) {
            field.tap()
            field.typeText("fahrenheit")
            Thread.sleep(forTimeInterval: 1)
            shoot("settings-search", portrait: false)
        }
    }

    // MARK: Controls extras

    private let tools = ["Trace an outline", "Draw in the air", "Write text", "Etch A Sketch", "Tilt to steer",
                         "Spirograph", "Ghost replay", "Speed run", "Shake test", "Motor music",
                         "Draw and print", "Photo lithophane", "Quick image print"]

    func testControlsExtras() {
        launch(start: "controls")
        shoot("controls-top")
        app.swipeUp()
        Thread.sleep(forTimeInterval: 0.6)
        shoot("controls-scrolled")
        if tap(["Jog pad"]) { shoot("jog-pad"); done() }
        if tap(["Purge and cold pull…"]) { shoot("purge-and-cold-pull"); done() }
        if tap(["Playground…"]) {
            shoot("playground-home")
            for tool in tools {
                guard tap([tool]) else { continue }
                shoot("playground-\(slug(tool))")
                back(["Playground"])
            }
            done()
        }
    }

    // MARK: Empty states

    func testEmptyStates() {
        // No seeded models, so the launch time is what a person sees.
        launch(["-UITestPerf"], seed: false, start: "library")
        shoot("empty-library")
        if sidebar("Print queue") {
            shoot("empty-queue")
            if tap(["History"]) { shoot("empty-history") }
        }
        if sidebar("CAD") { shoot("empty-cad") }
        if tap(["Search everything"]) {
            shoot("command-palette", portrait: false)
            app.typeText("light")
            Thread.sleep(forTimeInterval: 0.8)
            shoot("command-palette-typed", portrait: false)
            app.typeText(XCUIKeyboardKey.escape.rawValue)
        }
        for title in ["Dashboard", "Camera", "Controls", "Device", "Explore", "Library", "Settings", "Dashboard", "Controls"] {
            _ = sidebar(title)
        }
        printPerf(app)
    }

    // MARK: Alerts

    /// Library model, Print with all settings, then Print: the print gate.
    private func startAPrint() -> Bool {
        guard sidebar("Library") else { return false }
        let tile = app.descendants(matching: .any)["model.Calibration cube"]
        guard tile.waitForExistence(timeout: 5) else { note("tile"); return false }
        tile.tap()
        Thread.sleep(forTimeInterval: 2)
        guard tap(["Print with all settings…"]) else { return false }
        Thread.sleep(forTimeInterval: 2)
        return tap(["Print"], wait: 5)
    }

    func testMinorAndSeriousAlerts() {
        launch(["-UITestDemoConditions", "amsDamp,noSdCard"])
        Thread.sleep(forTimeInterval: 3)
        shoot("alerts-dashboard-minor-serious")
        if sidebar("Device") { shoot("alerts-device-attention") }
        if startAPrint() {
            Thread.sleep(forTimeInterval: 1)
            shoot("gate-serious")
            tap(["Don't print"])
        }
    }

    func testCriticalAlerts() {
        launch(["-UITestDemoConditions", "fatalError"])
        Thread.sleep(forTimeInterval: 4)
        shoot("critical-popup")
        if tap(["I understand"]) { shoot("critical-dashboard-card") }
        if tap(["Emergency stop"]) {
            shoot("emergency-stop-confirm", portrait: false)
            tap(["Cancel"])
        }
        if sidebar("Device") { shoot("critical-device-attention") }
        if startAPrint() {
            Thread.sleep(forTimeInterval: 1)
            shoot("gate-critical-step-1")
            if tap(["Continue", "Print anyway"]) {
                shoot("gate-critical-step-2-waiting", portrait: false)
                Thread.sleep(forTimeInterval: 6)
                if tap(["Continue", "Print anyway"]) { shoot("gate-critical-step-3-hold") }
            }
            tap(["Don't print"])
        }
    }

    // MARK: Dark mode

    func testDarkMode() {
        launch(["-pref.theme", "dark"])
        shoot("dark-dashboard")
        for (title, name) in [("Controls", "controls"), ("Device", "device"), ("Explore", "explore"),
                              ("Library", "library"), ("CAD", "cad"), ("Print queue", "queue"), ("Settings", "settings")] {
            if sidebar(title) { shoot("dark-\(name)") }
            if title == "Library" {
                let tile = app.descendants(matching: .any)["model.Four test cubes"]
                if tile.waitForExistence(timeout: 5) {
                    tile.tap()
                    Thread.sleep(forTimeInterval: 2.5)
                    shoot("dark-library-model")
                    done()
                }
            }
        }
    }
}
