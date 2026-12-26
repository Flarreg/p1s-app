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

    /// The sidebar marks the screen shown the same way for every row. In
    /// the pictures, Dashboard at launch and Explore had no selection pill.
    func testSidebarSelectionShows() {
        // At launch nothing is tapped; the start screen should still show.
        let steps: [(String, String, Bool)] = [("dashboard", "Dashboard", false), ("explore", "Explore", true),
                                               ("library", "Library", true), ("dashboard", "Dashboard", true)]
        for (id, title, tap) in steps {
            if tap { open(id, title) }
            let row = app.descendants(matching: .any)["sidebar." + id]
            print("METRIC selected.\(id) \(row.isSelected ? 1 : 0)")
            add(tourShot(app, named: "landscape-dark-selected-\(id)"))
            XCTAssertTrue(row.isSelected, "\(title) row isn't marked selected")
        }
    }

    /// Evidence for the selection look: which rows end up unselected, from
    /// where, and whether waiting changes it. Logs only.
    func testSidebarSelectionProbe() {
        let row = { (id: String) in self.app.descendants(matching: .any)["sidebar." + id] }
        print("METRIC probe.launch.dashboard \(row("dashboard").isSelected ? 1 : 0)")
        Thread.sleep(forTimeInterval: 3)
        print("METRIC probe.launch3s.dashboard \(row("dashboard").isSelected ? 1 : 0)")
        for (id, title) in [("camera", "Camera"), ("explore", "Explore"), ("library", "Library"), ("explore", "Explore"),
                            ("device", "Device"), ("explore", "Explore"), ("queue", "Print queue"), ("dashboard", "Dashboard")] {
            open(id, title)
            let now = row(id).isSelected
            Thread.sleep(forTimeInterval: 2)
            print("METRIC probe.\(id) now=\(now ? 1 : 0) later=\(row(id).isSelected ? 1 : 0)")
        }
    }

    /// Same probe with the launch prewarm of hidden screens turned off, and
    /// with the Explore browser warm-up turned off, to see which one, if
    /// either, takes the selection away. Logs only.
    func testSidebarSelectionProbeNoScreenPrewarm() { relaunch(extra: "-UITestNoScreenPrewarm"); probeSequence("noscreen") }
    func testSidebarSelectionProbeNoBrowserPrewarm() { relaunch(extra: "-UITestNoBrowserPrewarm"); probeSequence("nobrowser") }

    private func relaunch(extra: String) {
        app.terminate()
        app.launchArguments.append(extra)
        app.launch()
        Thread.sleep(forTimeInterval: 4)
    }

    private func probeSequence(_ tag: String) {
        let row = { (id: String) in self.app.descendants(matching: .any)["sidebar." + id] }
        print("METRIC probe.\(tag).launch.dashboard \(row("dashboard").isSelected ? 1 : 0)")
        for (id, title) in [("explore", "Explore"), ("library", "Library"), ("explore", "Explore")] {
            open(id, title)
            let now = row(id).isSelected
            Thread.sleep(forTimeInterval: 2)
            print("METRIC probe.\(tag).\(id) now=\(now ? 1 : 0) later=\(row(id).isSelected ? 1 : 0)")
        }
    }

    /// Every sidebar row shows as selected: at launch, after a tap from
    /// each other row, twice round, and after coming back from CAD, with the
    /// large title kept. Checked straight away and again 2 seconds later.
    func testSidebarSelectionEveryRow() {
        let rows: [(String, String)] = [("dashboard", "Dashboard"), ("camera", "Camera"), ("controls", "Controls"),
                                        ("device", "Device"), ("explore", "Explore"), ("library", "Library"),
                                        ("queue", "Print queue"), ("files", "SD card")]
        // The row says it's selected (the trait that VoiceOver reads), from
        // the same state that draws its highlight; the pictures check the look.
        let row = { (id: String) in self.app.descendants(matching: .any)["sidebar." + id].firstMatch }
        var pictured = Set<String>()
        func checkSelected(_ id: String, _ when: String) {
            // One picture per row, the first time it's selected, to check
            // the pill's look on every row.
            if pictured.insert(id).inserted { add(tourShot(app, named: "landscape-dark-sidebar-\(id)")) }
            XCTAssertTrue(row(id).isSelected, "\(id) not selected \(when)")
            Thread.sleep(forTimeInterval: 2)
            XCTAssertTrue(row(id).isSelected, "\(id) lost its selection 2 s \(when)")
        }
        checkSelected("dashboard", "at launch")
        for round in 1...2 {
            for (id, title) in rows.shuffled() {
                open(id, title)
                checkSelected(id, "after a tap (round \(round))")
            }
        }
        for (id, title) in [("explore", "Explore"), ("dashboard", "Dashboard"), ("queue", "Print queue")] {
            open("cad", "CAD")
            checkSelected("cad", "on CAD")
            open(id, title)
            checkSelected(id, "after CAD")
            let h = app.navigationBars[title].frame.height
            XCTAssertGreaterThan(h, 80, "\(title) after CAD: small title (bar \(Int(h)) pt)")
        }
        // Portrait: every row again, selected and pictured.
        XCUIDevice.shared.orientation = .portrait
        Thread.sleep(forTimeInterval: 2)
        for (id, title) in rows + [("cad", "CAD")] {
            open(id, title)
            XCTAssertTrue(row(id).isSelected, "\(id) not selected in portrait")
            add(tourShot(app, named: "portrait-dark-sidebar-\(id)"))
        }
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    /// The Print queue's first visit straight after CAD, which is the path
    /// a person takes from the sidebar.
    func testQueueFirstVisitAfterCAD() {
        open("cad", "CAD")
        open("queue", "Print queue")
        check("Print queue", after: "CAD", "queue-first-after-cad")
    }
}
