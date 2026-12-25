import XCTest

/// Every top-level screen opens with a large title. CAD uses a small one,
/// and the Print queue opened right after it showed a small centred title
/// too. These tests go from CAD to each screen and measure the bar.
final class TitleTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = true
        app = XCUIApplication()
        app.launchArguments = ["-UITestReset", "-UITestSeed",
                               "-pref.demo.active", "<true/>",
                               "-pref.sidebar.start", "dashboard"] + tourThemeArguments()
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
        Thread.sleep(forTimeInterval: 4)
    }

    private func open(_ id: String, _ title: String) {
        let byID = app.descendants(matching: .any)["sidebar." + id]
        if byID.waitForExistence(timeout: 3), byID.isHittable {
            byID.tap()
        } else {
            let row = app.collectionViews.firstMatch.staticTexts[title]
            XCTAssertTrue(row.waitForExistence(timeout: 3), "no \(title) row")
            row.tap()
        }
        Thread.sleep(forTimeInterval: 2)
    }

    /// Height of the detail column's bar that carries this title. A large
    /// title bar is about 100 points tall; a small one about 50.
    private func barHeight(_ title: String) -> CGFloat {
        let bar = app.navigationBars[title]
        guard bar.waitForExistence(timeout: 3) else { return 0 }
        return bar.frame.height
    }

    private func check(_ title: String, after: String, _ name: String) {
        let h = barHeight(title)
        print("METRIC title.\(name) \(Int(h))")
        add(tourShot(app, named: "landscape-dark-title-\(name)"))
        XCTAssertGreaterThan(h, 80, "\(title) after \(after): small title (bar \(Int(h)) pt)")
    }

    func testLargeTitlesAfterCAD() {
        // A screen first opened from somewhere other than CAD, for comparison.
        open("library", "Library")
        open("queue", "Print queue")
        check("Print queue", after: "Library", "queue-after-library")

        let targets: [(String, String)] = [("queue", "Print queue"), ("dashboard", "Dashboard"),
                                           ("controls", "Controls"), ("files", "SD card"),
                                           ("library", "Library"), ("device", "Device"),
                                           ("camera", "Camera"), ("explore", "Explore")]
        for (id, title) in targets {
            open("cad", "CAD")
            open(id, title)
            check(title, after: "CAD", "\(id)-after-cad")
        }
    }

    /// The Print queue's first visit straight after CAD, which is the path
    /// a person takes from the sidebar.
    func testQueueFirstVisitAfterCAD() {
        open("cad", "CAD")
        open("queue", "Print queue")
        check("Print queue", after: "CAD", "queue-first-after-cad")
    }
}
