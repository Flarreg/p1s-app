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
            let shot = uprightScreenshot(app)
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

    /// Taps the element with this accessibility identifier, scrolling down
    /// a little to bring it into view if it's off screen.
    @discardableResult
    private func tapID(_ id: String, wait: TimeInterval = 4) -> Bool {
        let e = app.descendants(matching: .any)[id].firstMatch
        // A form or list builds rows only near the screen, so an element
        // further down doesn't exist until it's scrolled to.
        var found = e.waitForExistence(timeout: wait)
        var scrolls = 0
        while !found && scrolls < 4 && !id.hasPrefix("sidebar.") {
            app.swipeUp()
            scrolls += 1
            found = e.waitForExistence(timeout: 1)
        }
        guard found else { note(id); return false }
        var tries = 0
        while !e.isHittable && tries < 4 && !id.hasPrefix("sidebar.") {
            app.swipeUp()
            Thread.sleep(forTimeInterval: 0.5)
            tries += 1
        }
        if !e.isHittable && id.hasPrefix("sidebar.") {
            app.collectionViews.firstMatch.swipeUp()
            Thread.sleep(forTimeInterval: 0.5)
        }
        guard e.isHittable else { note("\(id) (not hittable)"); return false }
        e.tap()
        Thread.sleep(forTimeInterval: 1.0)
        return true
    }

    /// Closes a popover, menu or palette as the Escape key does.
    private func escape() {
        app.typeKey(XCUIKeyboardKey.escape, modifierFlags: [])
        Thread.sleep(forTimeInterval: 0.8)
    }

    private func showSidebar() {
        for label in ["Show Sidebar", "ToggleSidebar", "Sidebar"] {
            let b = app.buttons[label]
            if b.exists, b.isHittable { b.tap(); Thread.sleep(forTimeInterval: 1); return }
        }
    }

    private func sidebar(_ title: String) -> Bool {
        let id = "sidebar." + ([("Dashboard", "dashboard"), ("Camera", "camera"), ("Controls", "controls"), ("Device", "device"),
                               ("Explore", "explore"), ("Library", "library"), ("CAD", "cad"), ("Print queue", "queue"),
                               ("SD card", "files")].first { $0.0 == title }?.1 ?? title)
        // CAD hides the sidebar for room; bring it back first.
        if !app.descendants(matching: .any)["settings.gear"].exists { showSidebar() }
        if title == "Settings" { return tapID("settings.gear") || tap(["Settings"]) }
        if tapID(id, wait: 3) { return true }
        return legacySidebar(title)
    }

    private func legacySidebar(_ title: String) -> Bool {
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

    private let groups: [(String, String, [String])] = [
        ("printer", "Printer", ["printer", "demo", "saved", "controls", "camera", "detection", "safety"]),
        ("printing", "Printing and filament", ["printing", "filament", "alerts", "explore", "pcServer", "history"]),
        ("appearance", "Appearance and layout", ["appearance", "units", "sidebar", "dashboard", "library", "cad"]),
        ("advanced", "Advanced", ["performance", "shortcuts", "storage", "diagnostics"]),
    ]

    func testSettingsPages() {
        launch(["-UITestOpen", "settings"])
        shoot("settings-home")
        for (group, title, pages) in groups {
            guard tapID("settings.group.\(group)") else { continue }
            shoot("settings-\(group)")
            for page in pages {
                guard tapID("settings.page.\(page)") else { continue }
                Thread.sleep(forTimeInterval: 0.5)
                shoot("settings-page-\(page)")
                if page == "explore" { done() } else { back([title]) }
            }
            back(["Settings"])
        }
        if tapID("settings.page.about") { shoot("settings-page-about"); back(["Settings"]) }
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

    private let tools = ["outline", "draw", "text", "etch", "tilt", "spiro", "ghost", "speed", "shake", "music",
                         "drawPrint", "lithophane", "imagePrint"]

    func testControlsExtras() {
        launch(start: "controls")
        shoot("controls-top")
        app.swipeUp()
        Thread.sleep(forTimeInterval: 0.6)
        shoot("controls-scrolled")
        if tap(["Jog pad"]) { shoot("jog-pad"); done() }
        if tap(["Purge and cold pull…"]) { shoot("purge-and-cold-pull"); done() }
    }

    func testPlayground() {
        launch(["-UITestOpen", "playground"])
        shoot("playground-home")
        for tool in tools {
            guard tapID("playground.\(tool)") else { continue }
            shoot("playground-\(tool)")
            back(["Playground"])
        }
    }

    func testCommandPalette() {
        launch(["-UITestOpen", "palette"])
        shoot("command-palette", portrait: false)
        app.typeText("light")
        Thread.sleep(forTimeInterval: 0.8)
        shoot("command-palette-typed", portrait: false)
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
        for title in ["Dashboard", "Camera", "Controls", "Device", "Explore", "Library", "Settings", "Dashboard", "Controls"] {
            _ = sidebar(title)
        }
        printPerf(app)
    }

    // MARK: Alerts

    /// Library model, Print…, then Print: the print gate.
    private func startAPrint() -> Bool {
        guard sidebar("Library") else { return false }
        let tile = app.descendants(matching: .any)["model.Calibration cube"]
        guard tile.waitForExistence(timeout: 5) else { note("tile"); return false }
        tile.tap()
        Thread.sleep(forTimeInterval: 2)
        guard tap(["Print…"]) else { return false }
        Thread.sleep(forTimeInterval: 3)
        guard tapID("print.start", wait: 8) else { return false }
        return tap(["Upload and print"], wait: 4)
    }

    /// The Dashboard's rows that change things in place: a heater's menu,
    /// a fan's menu and a filament slot.
    func testDashboardTaps() {
        launch()
        Thread.sleep(forTimeInterval: 2)
        for (id, name) in [("dash.nozzle", "dashboard-nozzle-menu"), ("dash.fan.part", "dashboard-fan-menu")] {
            if tapID(id) {
                Thread.sleep(forTimeInterval: 1)
                shoot(name, portrait: false)
                escape()
            }
        }
        if tapID("dash.slot.0") {
            Thread.sleep(forTimeInterval: 1.5)
            shoot("dashboard-slot-editor", portrait: false)
            tap(["Cancel", "Done"])
        }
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
            escape()
        }
        if sidebar("Device") { shoot("critical-device-attention") }
        if startAPrint() {
            Thread.sleep(forTimeInterval: 1)
            shoot("gate-critical-step-1")
            if tapID("gate.next") {
                shoot("gate-critical-step-2-waiting", portrait: false)
                Thread.sleep(forTimeInterval: 4)
                shoot("gate-critical-step-2-ready", portrait: false)
                if tapID("gate.next") {
                    shoot("gate-critical-step-3-final", portrait: false)
                    let field = app.textFields["gate.type"]
                    if field.waitForExistence(timeout: 2) {
                        field.tap()
                        field.typeText("print anyway")
                        Thread.sleep(forTimeInterval: 3.5)
                        shoot("gate-critical-step-3-typed")
                    }
                }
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
