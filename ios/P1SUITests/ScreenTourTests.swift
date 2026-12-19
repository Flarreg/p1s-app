import XCTest

/// Pictures of every main screen in landscape and portrait, kept with the
/// test results, so changes to the design can be compared before and after
/// and checked by eye. Uses the demo printer and the seeded test models.
final class ScreenTourTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = true
        app = XCUIApplication()
        app.launchArguments = ["-UITestReset", "-UITestSeed",
                               "-pref.demo.active", "YES",
                               "-pref.sidebar.start", "dashboard"]
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
        // Give the demo printer a moment to connect and report.
        Thread.sleep(forTimeInterval: 4)
    }

    private func shoot(_ name: String) {
        for (orientation, label) in [(UIDeviceOrientation.landscapeLeft, "landscape"), (.portrait, "portrait")] {
            XCUIDevice.shared.orientation = orientation
            Thread.sleep(forTimeInterval: 1.2)
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = "\(label)-\(name)"
            shot.lifetime = .keepAlways
            add(shot)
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
        if go(["Controls"]) { shoot("03-controls") }
        if go(["Maintenance", "Printer"]) { shoot("04-maintenance") }
        if go(["Explore"]) { shoot("05-explore") }
        if go(["Library"]) {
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
        if go(["CAD"]) {
            shoot("08-cad")
            showSidebar()
        }
        if go(["Print a file"]) { shoot("09-print-a-file") }
        if go(["Print queue"]) { shoot("10-queue") }
        if go(["SD card"]) { shoot("11-sd-card") }
        if go(["Settings"]) { shoot("12-settings") }
    }
}
