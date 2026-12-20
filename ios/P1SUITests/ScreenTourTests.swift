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
            let shot = uprightScreenshot(app)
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

/// A screenshot redrawn upright, with no orientation flag left in the file.
/// Landscape screenshots otherwise carry a rotation tag that viewers and the
/// JPEG step apply a second time, which turned and cropped them.
func uprightScreenshot(_ app: XCUIApplication) -> XCTAttachment {
    let image = app.screenshot().image
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let upright = UIGraphicsImageRenderer(size: image.size, format: format).image { _ in
        image.draw(in: CGRect(origin: .zero, size: image.size))
    }
    return XCTAttachment(image: upright)
}
