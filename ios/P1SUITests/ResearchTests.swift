import XCTest

/// Measuring only, for the round 8 research notes (docs/research-round8.md,
/// D2.15 and D5). Nothing here fails the build on what it finds: each test
/// prints METRIC lines that the notes read.
final class ResearchTests: XCTestCase {
    private func launch(_ extra: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestReset", "-UITestSeed",
                               "-pref.demo.active", "<true/>",
                               "-pref.sidebar.start", "dashboard"] + tourThemeArguments() + extra
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
        return app
    }

    /// D2.15: a critical alert that appears while another sheet is open.
    /// The Playground opens as a sheet; the demo printer then reports a
    /// fatal error. Does the critical popup appear over it?
    func testCriticalPopupOverSheet() {
        let app = launch(["-UITestDemoConditions", "fatalError", "-UITestConditionsDelay", "14"])
        Thread.sleep(forTimeInterval: 4)
        // Open the Playground (a full-screen cover) from Controls, then wait
        // for the demo printer's fault to arrive while it's up.
        let controls = app.collectionViews.firstMatch.staticTexts["Controls"]
        if controls.waitForExistence(timeout: 5) { controls.tap() }
        Thread.sleep(forTimeInterval: 1.5)
        let open = app.buttons["Playground…"]
        if open.waitForExistence(timeout: 5) { open.tap() }
        let playgroundUp = app.navigationBars["Playground"].waitForExistence(timeout: 5)
        let early = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        early.name = "research-playground-open"
        early.lifetime = .keepAlways
        add(early)
        let understand = app.buttons["I understand"]
        let popup = understand.waitForExistence(timeout: 40)
        print("METRIC research criticalOverSheet playgroundShown=\(playgroundUp) popupShown=\(popup)")
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "research-critical-over-sheet"
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// Control: the same alert with no sheet open.
    func testCriticalPopupNoSheet() {
        let app = launch(["-UITestDemoConditions", "fatalError"])
        let popup = app.buttons["I understand"].waitForExistence(timeout: 30)
        print("METRIC research criticalNoSheet popupShown=\(popup)")
    }

    /// D5: Xcode's accessibility audit on each main screen. Issues are
    /// logged and ignored, so one run lists them all.
    func testAccessibilityAudit() throws {
        let app = launch([])
        Thread.sleep(forTimeInterval: 4)
        let screens = ["Dashboard", "Camera", "Controls", "Device", "Explore", "Library",
                       "CAD", "Print queue", "History", "SD card", "Settings"]
        for title in screens {
            let row = app.collectionViews.firstMatch.staticTexts[title]
            let button = app.buttons[title]
            if row.waitForExistence(timeout: 3), row.isHittable {
                row.tap()
            } else if button.exists, button.isHittable {
                button.tap()
            } else {
                print("METRIC audit \(title) unreachable")
                continue
            }
            Thread.sleep(forTimeInterval: 2)
            var counts: [String: Int] = [:]
            try app.performAccessibilityAudit { issue in
                let kind = String(describing: issue.auditType)
                counts[kind, default: 0] += 1
                let label = issue.element?.label ?? ""
                let id = issue.element?.identifier ?? ""
                print("METRIC auditIssue \(title) | \(kind) | \(issue.compactDescription) | label=\(label) id=\(id)")
                return true
            }
            let summary = counts.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ",")
            print("METRIC audit \(title) total=\(counts.values.reduce(0, +)) \(summary)")
            // A workspace like CAD can hide the sidebar; bring it back.
            for label in ["Show Sidebar", "ToggleSidebar", "Sidebar"] {
                let b = app.buttons[label]
                if b.exists, b.isHittable { b.tap(); Thread.sleep(forTimeInterval: 1); break }
            }
        }
    }
}
