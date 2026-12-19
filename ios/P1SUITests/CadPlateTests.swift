import XCTest

/// The CAD tab end to end, by touch, as a person would: sketch a rectangle,
/// extrude it into a plate, put a hole through it and round the top edges.
/// Before the overhaul nobody could make a part at all, so this is the
/// first thing the CAD tab must do.
final class CadPlateTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-UITestReset", "-UITestNewDesign",
                               "-pref.demo.active", "<true/>",
                               "-pref.sidebar.start", "cad"]
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
    }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = "cad-\(name)"
        a.lifetime = .keepAlways
        add(a)
    }

    /// Type a value into an inspector number field, replacing what's there.
    private func set(_ field: String, _ value: String) {
        let f = app.textFields["field.\(field)"]
        XCTAssertTrue(f.waitForExistence(timeout: 10), "no \(field) field")
        // The text is right-aligned: tapping the right end puts the cursor after it.
        f.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
        let old = (f.value as? String) ?? ""
        f.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count + 3) + value + "\n")
    }

    private var viewport: XCUIElement { app.descendants(matching: .any)["cad.viewport"] }

    /// "1 body, 19200 cubic millimetres" → (1, 19200).
    private func bodies() -> (Int, Double) {
        let v = (viewport.value as? String) ?? ""
        let parts = v.split(separator: " ")
        let n = parts.first.flatMap { Int($0) } ?? 0
        let vol = parts.count > 2 ? Double(parts[2].replacingOccurrences(of: ",", with: "")) ?? 0 : 0
        return (n, vol)
    }

    private func waitFor(_ what: String, timeout: TimeInterval = 15, _ ok: () -> Bool) {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if ok() { return }
            XCTAssertEqual(app.state, .runningForeground, "the app stopped while waiting for \(what)")
            Thread.sleep(forTimeInterval: 0.25)
        }
        XCTFail("timed out waiting for \(what); model view says: \(viewport.value as? String ?? "nothing")")
    }

    func testPlateWithHoleAndFillet() {
        XCTAssertTrue(viewport.waitForExistence(timeout: 20), "the CAD tab didn't open")

        // 1. Sketch a rectangle by dragging.
        app.buttons["Sketch"].firstMatch.tap()
        let canvas = app.descendants(matching: .any)["sketch.canvas"]
        XCTAssertTrue(canvas.waitForExistence(timeout: 10), "the sketch didn't open")
        app.buttons["Rectangle"].firstMatch.tap()
        let a = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.38, dy: 0.38))
        let b = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.62, dy: 0.58))
        a.press(forDuration: 0.15, thenDragTo: b)
        let summary = (canvas.value as? String) ?? ""
        XCTAssertTrue(summary.hasPrefix("4 lines"), "the rectangle wasn't made: \(summary)")
        XCTAssertTrue(summary.contains("2 dimensions"), "the rectangle has no width and height: \(summary)")
        shot("1-sketch")
        app.buttons["Finish Sketch"].tap()

        // 2. Extrude the rectangle, picked by itself since it's the only shape.
        XCTAssertTrue(app.buttons["Extrude"].firstMatch.waitForExistence(timeout: 10))
        app.buttons["Extrude"].firstMatch.tap()
        set("Distance", "8")
        shot("2-extrude-preview")
        app.buttons["OK"].tap()
        waitFor("one body after the extrude") { bodies().0 == 1 && bodies().1 > 0 }
        let plate = bodies().1

        // 3. A hole: tap Hole, then the top face.
        app.buttons["Hole"].firstMatch.tap()
        viewport.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.47)).tap()
        set("Diameter", "10")
        shot("3-hole-preview")
        app.buttons["OK"].tap()
        waitFor("the hole to take material away") { bodies().0 == 1 && bodies().1 < plate - 1 }
        let holed = bodies().1

        // 4. Round the top edges: tap Fillet, then the top face (every edge round it).
        app.buttons["Fillet"].firstMatch.tap()
        viewport.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.52)).tap()
        set("Radius", "1.5")
        shot("4-fillet-preview")
        app.buttons["OK"].tap()
        waitFor("the fillet to round the edges") { bodies().0 == 1 && bodies().1 < holed - 0.5 }

        for name in ["Sketch 1", "Extrude 1", "Hole 1", "Fillet 1"] {
            XCTAssertTrue(app.staticTexts[name].exists, "\(name) isn't in the history")
        }
        shot("5-result")
        print(String(format: "METRIC cad_plate_mm3 plate=%.0f holed=%.0f filleted=%.0f", plate, holed, bodies().1))
    }
}
