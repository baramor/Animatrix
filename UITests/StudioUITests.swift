import XCTest

/// Works the app the way a person would, with simulated touches.
final class StudioUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launchArguments = ["-fresh", "-demo"]
        app.launch()
        XCTAssertTrue(app.otherElements["Canvas"].firstMatch.waitForExistence(timeout: 60) || app.buttons["Play"].waitForExistence(timeout: 10))
    }

    private func shot(_ name: String) {
        let folder = URL(fileURLWithPath: "/tmp/animatrix-shots")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: folder.appendingPathComponent("\(name).png"))
    }

    private func at(_ x: Double, _ y: Double) -> XCUICoordinate { app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)) }

    func testAnimateALayerAndCamera() {
        shot("landscape")
        app.buttons["Layers"].firstMatch.tap()
        app.buttons["Move and animate"].tap()
        shot("move_tool")
        app.buttons["Motion"].tap()
        app.buttons["Add Key"].tap()
        XCTAssertTrue(app.buttons["Delete Key"].waitForExistence(timeout: 5), "a key was added")
        for _ in 0..<6 { app.buttons["Forward one frame"].tap() }
        at(0.35, 0.35).press(forDuration: 0.05, thenDragTo: at(0.45, 0.5))
        XCTAssertTrue(app.buttons["Delete Key"].waitForExistence(timeout: 5), "dragging the drawing made a second key")
        for _ in 0..<3 { app.buttons["Back one frame"].tap() }
        XCTAssertTrue(app.buttons["Add Key"].waitForExistence(timeout: 5), "in between there is no key")
        shot("motion")
        at(0.9, 0.6).press(forDuration: 0.05, thenDragTo: at(0.9, 0.2))
        shot("timing")
        // Pivot: the crosshair in the middle of the path.
        at(0.576, 0.386).press(forDuration: 0.1, thenDragTo: at(0.5, 0.6))
        shot("pivot")
        // Two drags below the curve bring the graph into view.
        at(0.77, 0.3).press(forDuration: 0.05, thenDragTo: at(0.77, 0.02))
        at(0.77, 0.45).press(forDuration: 0.05, thenDragTo: at(0.77, 0.1))
        shot("graph")
        app.buttons["Undo"].tap()
        app.buttons["Redo"].tap()
        at(0.77, 0.2).press(forDuration: 0.05, thenDragTo: at(0.77, 0.65))
        at(0.77, 0.2).press(forDuration: 0.05, thenDragTo: at(0.77, 0.65))
        app.buttons["Camera"].firstMatch.tap()
        app.buttons["Add Camera"].tap()
        XCTAssertTrue(app.buttons["Look through camera"].waitForExistence(timeout: 5), "the camera has its own track")
        app.sliders["Zoom"].firstMatch.adjust(toNormalizedSliderPosition: 0.5)
        shot("camera")
        app.buttons["Look through camera"].firstMatch.tap()
        app.buttons["Motion"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Leave camera view"].firstMatch.waitForExistence(timeout: 5))
        app.buttons["Play"].tap()
        shot("through_camera")
        app.buttons["Stop"].tap()
        app.buttons["Leave camera view"].firstMatch.tap()
        XCTAssertEqual(app.state, .runningForeground)
    }

    func testDrawWithTouches() {
        app.buttons["Brushes"].tap()
        app.buttons["Ink Pen"].tap()
        app.buttons["Close Brushes"].tap()
        app.buttons["Layers"].firstMatch.tap()
        at(0.3, 0.25).press(forDuration: 0.05, thenDragTo: at(0.7, 0.55))
        at(0.3, 0.55).press(forDuration: 0.05, thenDragTo: at(0.7, 0.25))
        shot("drawn")
        XCTAssertTrue(app.buttons["Undo"].isEnabled)
        XCTAssertFalse(app.buttons["Redo"].isEnabled)
        app.otherElements["Canvas"].firstMatch.tap(withNumberOfTaps: 1, numberOfTouches: 2)
        XCTAssertTrue(app.buttons["Redo"].isEnabled, "two-finger tap undoes")
    }
}
