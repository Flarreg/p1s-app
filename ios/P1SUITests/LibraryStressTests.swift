import XCTest

/// Opens Library models the way a person does, many times, to catch the
/// crash reported on 2026-12-19 ("opening models from the Library
/// intermittently crashes"). Runs on the iPad simulator in CI.
///
/// Pass: the app never stops, and every open shows the 3D view (or, for the
/// damaged file, a written message) within 5 seconds.
final class LibraryStressTests: XCTestCase {
    private var app: XCUIApplication!

    /// Counts can be lowered for a quick run: TEST_RUNNER_P1S_OPENS etc.
    private func count(_ key: String, _ fallback: Int) -> Int {
        ProcessInfo.processInfo.environment[key].flatMap(Int.init) ?? fallback
    }

    private let models = ["Calibration cube", "Pen holder", "Four test cubes", "Large test model"]
    private let damaged = "Damaged test file"

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-UITestReset", "-UITestSeed", "-UITestNoCache", "-UITestPerf",
                               "-pref.demo.active", "<true/>",
                               "-pref.sidebar.start", "library"]
        app.launch()
        XCTAssertTrue(tile(models[0]).waitForExistence(timeout: 30), "the Library didn't show the seeded models")
    }

    private func tile(_ name: String) -> XCUIElement {
        app.descendants(matching: .any)["model.\(name)"]
    }

    private func assertRunning(_ step: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(app.state, .runningForeground, "the app stopped during: \(step)", file: file, line: line)
    }

    enum Outcome { case ready, message, timeout }

    /// Tap a model and wait for the preview to settle.
    @discardableResult
    private func open(_ name: String, timeout: TimeInterval = 5) -> (Outcome, TimeInterval) {
        let t = tile(name)
        XCTAssertTrue(t.waitForExistence(timeout: 10), "no tile for \(name)")
        t.tap()
        let start = Date()
        let ready = app.descendants(matching: .any)["preview.ready"]
        let message = app.descendants(matching: .any)["preview.message"]
        while Date().timeIntervalSince(start) < timeout {
            if ready.exists { return (.ready, Date().timeIntervalSince(start)) }
            if message.exists { return (.message, Date().timeIntervalSince(start)) }
            assertRunning("opening \(name)")
            Thread.sleep(forTimeInterval: 0.05)
        }
        return (.timeout, timeout)
    }

    private func close() {
        let done = app.navigationBars.buttons["Done"]
        XCTAssertTrue(done.waitForExistence(timeout: 10), "no Done button on the model sheet")
        done.tap()
        assertRunning("closing the model")
    }

    private func report(_ name: String, _ times: [TimeInterval]) {
        guard !times.isEmpty else { return }
        let ms = times.map { $0 * 1000 }.sorted()
        let p = { (q: Double) in ms[min(ms.count - 1, Int(Double(ms.count) * q))] }
        print(String(format: "METRIC open_ms model=\"%@\" n=%d p50=%.0f p95=%.0f max=%.0f", name, ms.count, p(0.5), p(0.95), ms.last!))
    }

    /// R2a: every model, opened and closed many times in a row.
    func testRepeatedOpening() {
        let opens = count("P1S_OPENS", 20)
        for name in models {
            var times: [TimeInterval] = []
            for i in 0..<opens {
                let (outcome, time) = open(name)
                XCTAssertEqual(outcome, .ready, "\(name), open \(i + 1): the 3D view didn't appear in 5 s")
                times.append(time)
                close()
            }
            report(name, times)
        }
        printPerf(app)
        for i in 0..<opens {
            let (outcome, _) = open(damaged)
            XCTAssertEqual(outcome, .message, "damaged file, open \(i + 1): no written message in 5 s")
            close()
        }
    }

    /// R2b: open and close at once, before loading finishes.
    func testRapidOpenClose() {
        let cycles = count("P1S_RAPID", 30)
        for i in 0..<cycles {
            tile(models[i % models.count]).tap()
            close()
        }
        // The app still works after it: one normal open.
        XCTAssertEqual(open("Large test model").0, .ready)
        close()
    }

    /// R2c: go to the Home Screen while the large model is loading.
    func testBackgroundingWhileLoading() {
        let rounds = count("P1S_BACKGROUND", 10)
        for i in 0..<rounds {
            tile("Large test model").tap()
            XCUIDevice.shared.press(.home)
            Thread.sleep(forTimeInterval: 1)
            app.activate()
            XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10), "round \(i + 1): the app didn't come back")
            let ready = app.descendants(matching: .any)["preview.ready"]
            XCTAssertTrue(ready.waitForExistence(timeout: 10), "round \(i + 1): no 3D view after coming back")
            close()
        }
    }

    /// R3: memory while opening the large model.
    func testMemoryOpeningLargeModel() {
        let options = XCTMeasureOptions()
        options.iterationCount = 5
        measure(metrics: [XCTMemoryMetric(application: app)], options: options) {
            XCTAssertEqual(open("Large test model", timeout: 10).0, .ready)
            close()
        }
    }
}
