import XCTest

/// Works the app the way a person would, with simulated touches.
final class StudioUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launchArguments = ["-fresh", name.contains("Rig") ? "-figure" : "-demo"] + (name.contains("Sound") ? ["-voice"] : [])
        app.launch()
        XCTAssertTrue(app.otherElements["Canvas"].firstMatch.waitForExistence(timeout: 60) || app.buttons["Play"].waitForExistence(timeout: 10))
    }

    private func shot(_ name: String) {
        let folder = URL(fileURLWithPath: "/tmp/animatrix-shots")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: folder.appendingPathComponent("\(name).png"))
    }

    private func at(_ x: Double, _ y: Double) -> XCUICoordinate { app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)) }

    /// Simulated menus sometimes ignore the first tap, so try again if the choice doesn't appear.
    private func openMenu(_ menu: String, _ choice: String) {
        let item = app.buttons[choice].firstMatch
        for _ in 0..<4 {
            // The button is at the top of its panel, which may have scrolled.
            at(0.77, 0.25).press(forDuration: 0.05, thenDragTo: at(0.77, 0.6))
            sleep(1)
            app.buttons[menu].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            if item.waitForExistence(timeout: 4) { break }
        }
        item.tap()
    }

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

    /// Short drawings, zoomed far out: both ends can be dragged, taking neighbors along or leaving them alone.
    func testStretchingShortDrawings() {
        for _ in 0..<8 { app.buttons["Previous drawing"].firstMatch.tap() }
        app.sliders["Timeline zoom"].firstMatch.adjust(toNormalizedSliderPosition: 0.05)
        let all = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Drawing at frame '"))
        // The lowest row is the one with many drawings.
        let row = all.allElementsBoundByIndex.map(\.frame.midY).max() ?? 0
        func block(_ n: Int) -> XCUIElement { all.allElementsBoundByIndex.filter { abs($0.frame.midY - row) < 6 }.sorted { $0.frame.minX < $1.frame.minX }[n] }
        func spans(_ n: Int = 0) -> (start: Int, length: Int) {
            let p = block(n).label.components(separatedBy: CharacterSet.decimalDigits.inverted).compactMap(Int.init)
            return (p[0], p[1])
        }
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Drawing at frame 1,'")).firstMatch.waitForExistence(timeout: 10))
        block(0).tap()
        XCTAssertEqual(spans().length, 2)
        XCTAssertLessThan(block(0).frame.width, 30, "it really is small")
        func pull(_ n: Int, _ edge: Double, beside: Double, wait: Double, by: Double) {
            let c = block(n).coordinate(withNormalizedOffset: CGVector(dx: edge, dy: 0.5)).withOffset(CGVector(dx: beside, dy: 0))
            c.press(forDuration: wait, thenDragTo: c.withOffset(CGVector(dx: by, dy: 0)))
            sleep(1)
        }
        var last = 2
        for beside in [1.0, 4.5] {
            pull(0, 1, beside: beside, wait: 0.05, by: 60)
            XCTAssertEqual(spans().start, 1, "it stays at frame 1")
            XCTAssertGreaterThan(spans().length, last, "a quick drag makes it longer, \(beside) points out")
            last = spans().length
            XCTAssertEqual(spans(1).start, last + 1, "and the next drawing stays attached")
        }
        // Resting first: only this drawing changes.
        let next = spans(1).start
        pull(0, 1, beside: 0, wait: 0.8, by: -60)
        XCTAssertLessThan(spans().length, last)
        XCTAssertEqual(spans(1).start, next, "the next drawing stays where it is")
        shot("gap")
        pull(0, 1, beside: 1, wait: 0.8, by: 200)
        XCTAssertEqual(spans(1).start, next)
        XCTAssertEqual(spans().length, last, "it stops at the next drawing")
        // The left end of the second drawing, both ways.
        block(1).tap()
        let end = spans(1).start + spans(1).length
        pull(1, 0, beside: -1, wait: 0.05, by: -40)
        XCTAssertLessThan(spans(1).start, next, "it appears earlier")
        XCTAssertEqual(spans(1).start + spans(1).length, end, "and ends where it did")
        XCTAssertEqual(spans().start + spans().length, spans(1).start, "the one before makes room")
        let early = spans(1).start
        pull(1, 0, beside: 1, wait: 0.8, by: 30)
        XCTAssertGreaterThan(spans(1).start, early, "it appears later")
        XCTAssertLessThan(spans().start + spans().length, spans(1).start, "leaving a gap")
        shot("stretched")
        // The middle still moves it.
        let kept = spans().length, middle = block(0).coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5))
        middle.press(forDuration: 0.8, thenDragTo: middle.withOffset(CGVector(dx: 120, dy: 0)))
        sleep(1)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Drawing at frame ' AND label ENDSWITH 'held for \(kept)'")).firstMatch.exists, "moving keeps the length")
        shot("moved")
    }

    /// Three drawings of a figure, filled with one tap.
    func testFillAllDrawings() {
        app.buttons["Ellipse"].tap()
        for n in 0..<3 {
            let x = 0.3 + Double(n) * 0.04
            at(x, 0.2).press(forDuration: 0.05, thenDragTo: at(x + 0.13, 0.45))
            sleep(1)
            if n < 2 { app.buttons["Next drawing"].firstMatch.tap() }
        }
        app.buttons["Fill"].tap()
        let choice = app.buttons["Fill, This Drawing"].firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: 5))
        choice.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["All Drawings"].waitForExistence(timeout: 5))
        app.buttons["All Drawings"].tap()
        sleep(1)
        shot("fill_bar")
        at(0.445, 0.33).tap()
        let done = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Filled 3 drawings'")).firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 60), "one tap fills all three")
        shot("fill_all")
        app.buttons["Previous drawing"].firstMatch.tap()
        app.buttons["Previous drawing"].firstMatch.tap()
        sleep(1)
        shot("fill_first")
        app.buttons["Undo"].firstMatch.tap()
        sleep(1)
        XCTAssertEqual(app.state, .runningForeground)
    }

    /// Draw a shape and move its points, copy artwork to another frame, and type some words.
    func testShapePointsCopyAndText() {
        app.buttons["Layers"].firstMatch.tap()
        app.buttons["Brushes"].firstMatch.tap()
        app.buttons["Technical Pen"].firstMatch.tap()
        app.buttons["Close Brushes"].firstMatch.tap()
        app.buttons["Rectangle"].tap()
        at(0.25, 0.2).press(forDuration: 0.05, thenDragTo: at(0.4, 0.42))
        XCTAssertTrue(app.buttons["Edit Shape"].waitForExistence(timeout: 5), "a new shape can be edited")
        app.buttons["Edit Shape"].tap()
        XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 5))
        at(0.4, 0.42).press(forDuration: 0.05, thenDragTo: at(0.5, 0.52))
        XCTAssertTrue(app.buttons["Smooth"].waitForExistence(timeout: 5), "a dragged corner is picked")
        app.buttons["Smooth"].tap()
        shot("quick_edit")
        app.buttons["Done"].tap()
        XCTAssertTrue(app.buttons["Edit Shape"].waitForExistence(timeout: 5), "and can be edited again")
        // Copy with the lasso, then paste on the next drawing.
        app.buttons["Lasso and transform"].tap()
        app.buttons["Select whole drawing"].tap()
        XCTAssertTrue(app.buttons["Copy selection"].waitForExistence(timeout: 5))
        shot("lasso_bar")
        app.buttons["Copy selection"].tap()
        app.buttons["Done"].tap()
        app.buttons["Next drawing"].firstMatch.tap()
        app.buttons.matching(identifier: "Paste").allElementsBoundByIndex.filter(\.isHittable).last?.tap()
        XCTAssertTrue(app.buttons["Duplicate selection"].waitForExistence(timeout: 5), "the pasted copy is held")
        at(0.32, 0.3).press(forDuration: 0.05, thenDragTo: at(0.52, 0.34))
        shot("pasted")
        app.buttons["Done"].tap()
        // Words.
        app.buttons["Text"].firstMatch.tap()
        at(0.45, 0.55).tap()
        let words = app.textViews["Words"]
        XCTAssertTrue(words.waitForExistence(timeout: 5), "tapping opens the text editor")
        sleep(1)
        words.typeText("Hello")
        sleep(1)
        shot("text_typing")
        XCTAssertEqual(words.value as? String, "Hello", "typing replaces the sample word")
        app.buttons["Finish text"].tap()
        sleep(1)
        shot("text_done")
        XCTAssertTrue(app.buttons["Edit Words"].waitForExistence(timeout: 5))
        sleep(1)
        at(0.45, 0.55).press(forDuration: 0.05, thenDragTo: at(0.45, 0.35))
        app.buttons["Shape"].firstMatch.tap()
        sleep(1)
        shot("text_panel")
        XCTAssertEqual(app.state, .runningForeground)
    }

    /// Draws a stripe on the first ball and sends it along to the others.
    func testCarryDetails() {
        for _ in 0..<8 { app.buttons["Previous drawing"].firstMatch.tap() }
        at(0.77, 0.45).press(forDuration: 0.05, thenDragTo: at(0.77, 0.1))
        at(0.77, 0.45).press(forDuration: 0.05, thenDragTo: at(0.77, 0.1))
        sleep(1)
        app.buttons["Add Details Layer"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5)).tap()
        for _ in 0..<2 { at(0.77, 0.2).press(forDuration: 0.05, thenDragTo: at(0.77, 0.6)) }
        let carry = app.buttons["carryForward"].firstMatch
        XCTAssertTrue(carry.waitForExistence(timeout: 5), "a details layer offers to carry forward")
        at(0.285, 0.54).press(forDuration: 0.05, thenDragTo: at(0.333, 0.54))
        shot("details")
        carry.tap()
        XCTAssertTrue(app.buttons["Carry"].waitForExistence(timeout: 5))
        sleep(1)
        shot("carry_sheet")
        app.buttons["Carry"].tap()
        let done = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Added details to 7'")).firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 60), "every other drawing got them")
        for _ in 0..<6 { app.buttons["Forward one frame"].tap() }
        shot("carried")
        app.buttons["Undo"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Redo"].firstMatch.isEnabled)
    }

    /// Names a color, changes it, and looks at the backup menu.
    func testFilmColorsAndBackup() {
        app.buttons["Close Layers"].firstMatch.tap()
        app.buttons["Color"].firstMatch.tap()
        let hex = app.textFields["Hex"].firstMatch
        XCTAssertTrue(hex.waitForExistence(timeout: 5))
        hex.tap(withNumberOfTaps: 3, numberOfTouches: 1)
        hex.typeText("E88A3C\n")
        app.buttons["Name this color"].firstMatch.tap()
        let name = app.alerts.textFields.firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.typeText("Ball")
        app.alerts.buttons["Add"].tap()
        let change = app.buttons["Change Ball"].firstMatch
        XCTAssertTrue(change.waitForExistence(timeout: 5))
        shot("film_colors")
        change.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let new = app.textFields["newHex"].firstMatch
        XCTAssertTrue(app.buttons["Change Everywhere"].waitForExistence(timeout: 5))
        sleep(1)
        new.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        new.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 8) + "8E4FD0")
        shot("change_color")
        app.buttons["Change Everywhere"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Ball changed in '")).firstMatch.waitForExistence(timeout: 60), "all eight balls changed")
        shot("color_changed")
        app.buttons["Projects"].firstMatch.tap()
        let backup = app.buttons["Backup"].firstMatch
        XCTAssertTrue(backup.waitForExistence(timeout: 15))
        backup.tap()
        app.buttons["Back Up All Films"].firstMatch.tap()
        // The system's file picker is slow to appear the first time.
        let picker = app.buttons.matching(NSPredicate(format: "label IN {'Move', 'Save', 'Export', 'Cancel'}")).firstMatch
        let isShown = picker.waitForExistence(timeout: 90)
        sleep(4)
        shot("backup")
        XCTAssertTrue(isShown, "a place to keep the backup can be chosen")
        let move = app.buttons.matching(NSPredicate(format: "label IN {'Move', 'Save', 'Export'}")).firstMatch
        XCTAssertTrue(move.waitForExistence(timeout: 10))
        do {
            move.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            XCTAssertTrue(app.alerts["Backup"].waitForExistence(timeout: 30), "the app says it was saved")
            shot("backup_done")
        }
    }

    /// Hold still at the end of a stroke, on a painted and a vector layer.
    func testQuickShape() {
        app.buttons["Brushes"].tap()
        app.buttons["Ink Pen"].tap()
        app.buttons["Close Brushes"].tap()
        app.buttons["Layers"].firstMatch.tap()
        let said = app.staticTexts["Line"]
        at(0.25, 0.25).press(forDuration: 0.05, thenDragTo: at(0.6, 0.5), withVelocity: .default, thenHoldForDuration: 1.2)
        XCTAssertTrue(said.waitForExistence(timeout: 3), "a held stroke snaps to a line")
        shot("quickshape")
        app.buttons["Undo"].tap()
        XCTAssertTrue(app.buttons["Redo"].isEnabled)
        app.buttons["Layers"].firstMatch.tap()
        app.buttons["Add layer"].firstMatch.tap()
        app.buttons["Vector Layer"].tap()
        app.buttons["Close Layers"].tap()
        XCTAssertTrue(said.waitForNonExistence(timeout: 8))
        at(0.3, 0.55).press(forDuration: 0.05, thenDragTo: at(0.65, 0.3), withVelocity: .default, thenHoldForDuration: 1.2)
        XCTAssertTrue(said.waitForExistence(timeout: 3), "vector strokes snap too")
        // Gestures work again afterwards.
        app.otherElements["Canvas"].firstMatch.tap(withNumberOfTaps: 1, numberOfTouches: 2)
        XCTAssertTrue(app.buttons["Redo"].isEnabled, "two-finger tap still undoes")
    }

    func testTwoCameras() {
        app.buttons["Layers"].firstMatch.tap()
        app.buttons["Motion"].firstMatch.tap()
        app.buttons["Camera"].firstMatch.tap()
        app.buttons["Add Camera"].tap()
        let more = app.buttons["addAnotherCamera"]
        XCTAssertTrue(more.waitForExistence(timeout: 5))
        for _ in 0..<5 { app.buttons["Forward one frame"].tap() }
        more.tap()
        app.sliders["Zoom"].firstMatch.adjust(toNormalizedSliderPosition: 0.55)
        app.buttons["Switch to Camera 2 here"].firstMatch.tap()
        shot("two_cameras")
        at(0.9, 0.6).press(forDuration: 0.05, thenDragTo: at(0.9, 0.1))
        at(0.9, 0.6).press(forDuration: 0.05, thenDragTo: at(0.9, 0.1))
        shot("camera_switches")
        XCTAssertTrue(app.staticTexts["Camera switches"].exists)
        app.buttons["Look through camera"].firstMatch.tap()
        app.buttons["Back one frame"].tap()
        app.buttons["Play"].tap()
        sleep(1)
        app.buttons["Stop"].tap()
        XCTAssertTrue(app.buttons["Play"].waitForExistence(timeout: 10), "stop really stops")
        shot("two_cameras_through")
        XCTAssertEqual(app.state, .runningForeground)
    }

    func testVectorShapes() {
        app.buttons["Add layer"].firstMatch.tap()
        app.buttons["Vector Layer"].tap()
        app.buttons["Close Layers"].tap()
        app.buttons["Brushes"].tap()
        app.buttons["Ink Pen"].tap()
        app.buttons["Close Brushes"].tap()
        // A drawn stroke, an ellipse, and a pen path.
        at(0.25, 0.2).press(forDuration: 0.05, thenDragTo: at(0.45, 0.35))
        app.buttons["Ellipse"].tap()
        at(0.5, 0.2).press(forDuration: 0.05, thenDragTo: at(0.62, 0.38))
        app.buttons["Fill"].tap()
        at(0.56, 0.29).tap()
        app.buttons["Pen"].tap()
        for (x, y) in [(0.3, 0.6), (0.4, 0.45), (0.5, 0.6)] { at(x, y).tap() }
        shot("pen")
        app.buttons["Close path"].tap()
        app.buttons["Edit points"].tap()
        at(0.56, 0.29).tap()
        XCTAssertTrue(app.buttons["Delete shape"].waitForExistence(timeout: 5), "tapping a filled shape picks it")
        at(0.62, 0.29).press(forDuration: 0.05, thenDragTo: at(0.7, 0.24))
        XCTAssertTrue(app.buttons["Delete point"].waitForExistence(timeout: 5), "dragging a point picks it")
        app.buttons["Shape"].tap()
        app.buttons["Gradient"].tap()
        shot("points")
        app.buttons["Done"].tap()
        // Copy the drawing, move a shape, and morph.
        for _ in 0..<4 { app.buttons["Hold one frame longer"].tap() }
        app.buttons["Duplicate drawing"].tap()
        at(0.6, 0.29).press(forDuration: 0.05, thenDragTo: at(0.6, 0.5))
        app.buttons["Previous drawing"].tap()
        app.switches["Morph into next drawing"].firstMatch.switches.firstMatch.tap()
        for _ in 0..<3 { app.buttons["Forward one frame"].tap() }
        shot("morph")
        app.buttons["Play"].tap()
        app.buttons["Stop"].tap()
        XCTAssertEqual(app.state, .runningForeground)
    }

    func testSoundAndLipSync() {
        app.buttons["Close Layers"].tap()
        app.buttons["Sound"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Suggest Mouth Shapes"].waitForExistence(timeout: 20), "the sound is picked after import")
        app.buttons["Suggest Mouth Shapes"].tap()
        XCTAssertTrue(app.buttons["O mouth"].waitForExistence(timeout: 20), "a mouth layer appears with its palette")
        shot("sound")
        app.buttons["O mouth"].tap()
        app.buttons["Undo"].tap()
        app.buttons["F V mouth"].tap()
        shot("mouths")
        app.buttons["Close Sound"].tap()
        app.buttons["Play"].tap()
        sleep(2)
        shot("sound_playing")
        app.buttons["Stop"].tap()
        app.buttons["Export"].tap()
        XCTAssertTrue(app.switches["Include sound"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(app.state, .runningForeground)
    }

    func testRigAndWalk() {
        app.buttons["Close Layers"].tap()
        app.buttons["Rig"].firstMatch.tap()
        app.buttons["Person Skeleton"].tap()
        XCTAssertTrue(app.buttons["Edit bones"].waitForExistence(timeout: 10), "rig tools appear")
        sleep(4)
        shot("rig_bones")
        app.buttons["Pose"].firstMatch.tap()
        // Pull the right hand up.
        at(0.58, 0.4455).press(forDuration: 0.1, thenDragTo: at(0.64, 0.22))
        XCTAssertTrue(app.buttons["Delete Pose"].waitForExistence(timeout: 5), "posing adds a key")
        shot("rig_posed")
        app.buttons["Undo"].tap()
        app.buttons["Ready-Made Movement"].firstMatch.tap()
        app.buttons["Walk, Facing Right"].tap()
        for _ in 0..<3 { app.buttons["Forward one frame"].tap() }
        shot("rig_walk")
        app.buttons["Weights"].firstMatch.tap()
        at(0.5, 0.35).tap()
        shot("rig_weights")
        app.buttons["Close Rig"].tap()
        app.buttons["Play"].tap()
        sleep(1)
        app.buttons["Stop"].tap()
        XCTAssertEqual(app.state, .runningForeground)
    }

    func testInBetweensTraceAndLibrary() {
        app.buttons["Drawing options"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        app.buttons["Make In-Betweens"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Make"].firstMatch.waitForExistence(timeout: 5))
        let preview = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'In-between preview'")).firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 10), "the preview shows")
        sleep(6)
        var steps = Set<String>()
        for _ in 0..<12 { steps.insert(app.sliders["Preview step"].value as? String ?? ""); usleep(170_000) }
        XCTAssertGreaterThan(steps.count, 1, "the preview plays: \(steps)")
        preview.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.6)).press(forDuration: 0.1, thenDragTo: preview.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.4)))
        XCTAssertTrue(app.buttons["Clear Arrows"].waitForExistence(timeout: 5), "dragging leaves an arrow")
        sleep(6)
        shot("inbetween_arrow")
        app.buttons["Clear Arrows"].tap()
        app.buttons["Pause preview"].tap()
        sleep(3)
        shot("inbetween_sheet")
        app.buttons["Make"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Added '")).firstMatch.waitForExistence(timeout: 90), "in-betweens are added")
        app.buttons["Forward one frame"].firstMatch.tap()
        app.buttons["Forward one frame"].firstMatch.tap()
        shot("inbetween_done")
        app.buttons["Trace to Shapes"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'shape'")).firstMatch.waitForExistence(timeout: 30))
        sleep(2)
        shot("trace_sheet")
        if app.buttons["This Drawing"].exists { app.buttons["This Drawing"].firstMatch.tap() }
        app.buttons["Trace"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Layer 1 traced"].firstMatch.waitForExistence(timeout: 60), "the traced layer appears")
        shot("traced")
        app.buttons["Edit points"].tap()
        app.buttons["Simplify Points"].tap()
        XCTAssertTrue(app.sliders["How much to simplify"].waitForExistence(timeout: 20), "points can be thinned out")
        sleep(1)
        shot("simplify")
        app.sliders["How much to simplify"].adjust(toNormalizedSliderPosition: 0.8)
        sleep(1)
        shot("simplify_more")
        app.buttons["Apply"].tap()
        XCTAssertTrue(app.sliders["How much to simplify"].waitForNonExistence(timeout: 10))
        app.buttons["Library"].firstMatch.tap()
        app.buttons["Save"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        app.buttons["Whole Layer"].firstMatch.tap()
        app.alerts.buttons["Save"].tap()
        let saved = app.buttons["Add Layer 1 traced"].firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 10), "it is in the library")
        shot("library")
        saved.tap()
        XCTAssertTrue(app.buttons["Undo"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(app.state, .runningForeground)
    }

    func testMaskAndTools() {
        at(0.77, 0.45).press(forDuration: 0.05, thenDragTo: at(0.77, 0.15))
        sleep(1)
        app.buttons["Add Mask"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["Leave mask"].waitForExistence(timeout: 5), "strokes now go to the mask")
        app.buttons["Brushes"].firstMatch.tap()
        app.buttons["Technical Pen"].firstMatch.tap()
        app.otherElements["Size"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        at(0.38, 0.22).press(forDuration: 0.05, thenDragTo: at(0.56, 0.24))
        shot("mask_paint")
        app.buttons["Leave mask"].tap()
        app.buttons["Undo"].firstMatch.tap()
        app.buttons["Close Layers"].firstMatch.tap()
        app.buttons["Smudge"].firstMatch.tap()
        at(0.47, 0.24).press(forDuration: 0.05, thenDragTo: at(0.36, 0.42))
        shot("smudge")
        app.buttons["Leaves"].firstMatch.tap()
        at(0.3, 0.55).press(forDuration: 0.05, thenDragTo: at(0.65, 0.5))
        shot("leaves")
        app.buttons["Brushes"].firstMatch.tap()
        app.buttons["Guides and Input"].firstMatch.tap()
        var menu = app.buttons.matching(NSPredicate(format: "identifier == 'perspective' OR label CONTAINS 'Perspective'")).firstMatch
        if !menu.waitForExistence(timeout: 3) { menu = app.buttons.matching(NSPredicate(format: "label == 'Off'")).element(boundBy: 2) }
        menu.tap()
        app.buttons["2 points"].firstMatch.tap()
        app.buttons["Line"].firstMatch.tap()
        at(0.45, 0.5).press(forDuration: 0.05, thenDragTo: at(0.6, 0.42))
        at(0.45, 0.5).press(forDuration: 0.05, thenDragTo: at(0.46, 0.25))
        shot("perspective")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Bouncing ball'")).firstMatch.tap()
        app.buttons["Version History"].firstMatch.tap()
        app.buttons["Save a Version Now"].firstMatch.tap()
        let field = app.alerts.textFields.firstMatch
        if field.waitForExistence(timeout: 5) { field.typeText("Rough cut") }
        app.alerts.buttons["Save"].tap()
        XCTAssertTrue(app.staticTexts["Rough cut"].waitForExistence(timeout: 5), "the version is listed")
        shot("versions")
        app.buttons["Version options"].firstMatch.tap()
        app.buttons["Go Back to This"].tap()
        app.alerts.buttons["Go Back"].tap()
        XCTAssertTrue(app.buttons["Play"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.state, .runningForeground)
    }

    func testScenesAndStoryboard() {
        app.buttons["Storyboard"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Add Scene"].firstMatch.waitForExistence(timeout: 10))
        app.buttons["Add Scene"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Open Scene 2"].waitForExistence(timeout: 5), "a scene was added")
        app.buttons["Scene 1 options"].tap()
        app.buttons["Duplicate"].tap()
        XCTAssertTrue(app.buttons["Open Scene 1 copy"].waitForExistence(timeout: 5), "a scene was copied")
        app.buttons["After Scene 1"].tap()
        shot("scene_change")
        app.buttons["Dissolve"].firstMatch.tap()
        at(0.5, 0.95).tap()
        XCTAssertEqual(app.buttons["After Scene 1"].value as? String, "Dissolve")
        let action = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Action of scene 1'")).firstMatch
        action.tap()
        action.typeText("The ball bounces in")
        shot("scene_typing")
        app.buttons["Length of Scene 2"].firstMatch.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "the keyboard gets out of the way")
        if app.switches["Set the length"].waitForExistence(timeout: 5) { app.switches["Set the length"].switches.firstMatch.tap() }
        shot("scene_length")
        at(0.5, 0.95).tap()
        shot("storyboard")
        app.buttons["Play Film"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Pause film"].waitForExistence(timeout: 20), "the film plays")
        shot("film_player")
        XCTAssertTrue(app.buttons["Resume film"].waitForExistence(timeout: 30), "it stops at the end")
        app.buttons["Close player"].tap()
        app.buttons["Open Scene 2"].tap()
        XCTAssertTrue(app.buttons["Scene"].firstMatch.waitForExistence(timeout: 10), "the scene menu shows")
        at(0.3, 0.3).press(forDuration: 0.05, thenDragTo: at(0.5, 0.5))
        shot("scene_open")
        app.buttons["Scene"].firstMatch.tap()
        app.buttons["Scene 1"].firstMatch.tap()
        app.buttons["Export"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Whole Film"].waitForExistence(timeout: 5))
        shot("scene_export")
        app.buttons["Close"].firstMatch.tap()
        app.buttons["Projects"].tap()
        XCTAssertTrue(app.staticTexts["Bouncing ball"].firstMatch.waitForExistence(timeout: 5))
        shot("gallery")
    }

    func testEffects() {
        app.buttons["Close Layers"].tap()
        app.buttons["Effects"].firstMatch.tap()
        openMenu("Add Effect", "Drop Shadow")
        openMenu("Add Effect", "Glow")
        XCTAssertTrue(app.sliders["Strength"].firstMatch.waitForExistence(timeout: 5), "a new effect opens its settings")
        app.sliders["Strength"].firstMatch.adjust(toNormalizedSliderPosition: 0.8)
        shot("effect_layer")
        app.buttons["Animate"].firstMatch.tap()
        app.buttons["Forward one frame"].tap()
        app.sliders["Strength"].firstMatch.adjust(toNormalizedSliderPosition: 0.1)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Key at frame'")).firstMatch.waitForExistence(timeout: 5), "keys show on the timeline")
        app.buttons["Whole Picture"].firstMatch.tap()
        app.buttons["Looks"].firstMatch.tap()
        app.buttons["Old Film"].tap()
        XCTAssertTrue(app.buttons["Film Grain"].waitForExistence(timeout: 5), "a look adds its effects")
        shot("effect_picture")
        openMenu("Add Effect", "Curves")
        sleep(1)
        XCTAssertTrue(app.buttons["Blue"].firstMatch.isHittable, "a new effect scrolls into view")
        shot("effect_curves")
        app.buttons["Play"].tap()
        sleep(1)
        app.buttons["Stop"].tap()
        XCTAssertEqual(app.state, .runningForeground)
    }

    /// Picking drawings by tapping and swiping, then moving, repeating and deleting them together.
    func testSelectingDrawings() {
        for _ in 0..<8 { app.buttons["Previous drawing"].firstMatch.tap() }
        let all = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Drawing at frame '"))
        XCTAssertTrue(all.firstMatch.waitForExistence(timeout: 10))
        func row() -> [XCUIElement] {
            let found = all.allElementsBoundByIndex, low = found.map(\.frame.midY).max() ?? 0
            return found.filter { abs($0.frame.midY - low) < 8 }.sorted { $0.frame.minX < $1.frame.minX }
        }
        func count() -> String { app.staticTexts["pickedCount"].label }
        let before = row().map(\.label)
        XCTAssertGreaterThan(before.count, 4)
        // Holding one offers to select it.
        row()[1].press(forDuration: 0.9)
        XCTAssertTrue(app.buttons["Select"].waitForExistence(timeout: 5), "holding a drawing offers to select it")
        app.buttons["Select"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["pickedCount"].waitForExistence(timeout: 5))
        XCTAssertEqual(count(), "1 drawing")
        row()[2].tap()
        XCTAssertEqual(count(), "2 drawings", "tapping adds one")
        shot("picked")
        // Dragging one takes both, without waiting.
        let a = row()[1].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)), wide = row()[1].frame.width
        a.press(forDuration: 0.02, thenDragTo: a.withOffset(CGVector(dx: wide * 2 + 8, dy: 0)), withVelocity: .slow, thenHoldForDuration: 0.3)
        sleep(1)
        let moved = row()
        XCTAssertEqual(moved.count, before.count, "none are lost")
        XCTAssertFalse(moved[1].isSelected, "another drawing took their place")
        XCTAssertEqual(moved.filter(\.isSelected).count, 2, "both are still picked")
        shot("picked_moved")
        app.buttons["Undo"].firstMatch.tap()
        sleep(1)
        XCTAssertEqual(row().map(\.label), before, "one undo puts both back")
        // A swipe from an unpicked one picks what it passes.
        let b = row()[3].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        b.press(forDuration: 0.02, thenDragTo: row()[5].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)), withVelocity: .slow, thenHoldForDuration: 0.2)
        sleep(1)
        XCTAssertEqual(count(), "5 drawings", "swiping picks what it passes")
        shot("swiped")
        app.buttons["Repeat cycle"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["Once More"].firstMatch.waitForExistence(timeout: 5))
        app.buttons["Once More"].firstMatch.tap()
        sleep(1)
        XCTAssertGreaterThanOrEqual(row().count, before.count, "the cycle is repeated")
        XCTAssertEqual(count(), "5 drawings")
        shot("repeated")
        app.buttons["Undo"].firstMatch.tap()
        app.buttons["Delete drawings"].firstMatch.tap()
        sleep(1)
        XCTAssertEqual(row().count, before.count - 5, "all five are gone")
        app.buttons["Done selecting"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Add drawing"].waitForExistence(timeout: 5))
        shot("picking_done")
    }

    func testSwipeMatrix() {
        let all = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Drawing at frame '"))
        XCTAssertTrue(all.firstMatch.waitForExistence(timeout: 10))
        func row() -> [XCUIElement] {
            let found = all.allElementsBoundByIndex, low = found.map(\.frame.midY).max() ?? 0
            return found.filter { abs($0.frame.midY - low) < 8 }.sorted { $0.frame.minX < $1.frame.minX }
        }
        func note(_ t: String) {
            let u = URL(fileURLWithPath: "/tmp/animatrix-trace.txt")
            if let f = try? FileHandle(forWritingTo: u) { f.seekToEndOfFile(); f.write(Data("== \(t)\n".utf8)); try? f.close() } else { try? Data("== \(t)\n".utf8).write(to: u) }
        }
        func swipe(_ c: XCUICoordinate, _ name: String) {
            note(name + " plain")
            c.press(forDuration: 0.02, thenDragTo: c.withOffset(CGVector(dx: 90, dy: 0)))
            sleep(1)
            note(name + " held end")
            c.press(forDuration: 0.02, thenDragTo: c.withOffset(CGVector(dx: 90, dy: 0)), withVelocity: .slow, thenHoldForDuration: 0.3)
            sleep(1)
        }
        let mid = CGVector(dx: 0.5, dy: 0.5)
        swipe(at(0.6, 0.88), "normal empty")
        swipe(row()[3].coordinate(withNormalizedOffset: mid), "normal block")
        app.buttons["Select drawings"].firstMatch.tap()
        swipe(at(0.6, 0.88), "pick empty")
        swipe(row()[3].coordinate(withNormalizedOffset: mid), "pick block")
        row()[1].tap()
        swipe(row()[1].coordinate(withNormalizedOffset: mid), "picked block")
        shot("matrix")
    }

    /// Two layers become a group with its own row, keys, effects and rig.
    func testLayerGroups() {
        app.buttons["Group layers"].firstMatch.tap()
        XCTAssertTrue(app.buttons["makeGroup"].waitForExistence(timeout: 5))
        let eyes = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Lock '")).allElementsBoundByIndex
        XCTAssertGreaterThan(eyes.count, 1)
        // The active one, at the bottom, is already picked.
        for e in eyes.dropLast() { e.coordinate(withNormalizedOffset: CGVector(dx: -2.5, dy: 0.5)).tap() }
        shot("gathering")
        app.buttons["makeGroup"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Close Group 1"].waitForExistence(timeout: 5), "the group has its own row on the timeline")
        shot("grouped")
        app.buttons["Close Layers"].firstMatch.tap()
        app.buttons["Move and animate"].tap()
        app.buttons["Motion"].firstMatch.tap()
        app.buttons["Add Key"].firstMatch.tap()
        for _ in 0..<5 { app.buttons["Forward one frame"].tap() }
        at(0.35, 0.35).press(forDuration: 0.05, thenDragTo: at(0.42, 0.3))
        XCTAssertTrue(app.buttons["Delete Key"].waitForExistence(timeout: 5), "dragging the group made a key")
        shot("group_moved")
        app.buttons["Motion"].firstMatch.tap()
        app.buttons["Effects"].firstMatch.tap()
        openMenu("Add Effect", "Drop Shadow")
        sleep(1)
        shot("group_effect")
        app.buttons["Effects"].firstMatch.tap()
        app.buttons["Rig"].firstMatch.tap()
        app.buttons["Person Skeleton"].firstMatch.tap()
        sleep(1)
        shot("group_rig")
        app.buttons["Close Group 1"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Open Group 1"].waitForExistence(timeout: 5))
        sleep(1)
        shot("group_closed")
        app.buttons["Play"].tap()
        sleep(1)
        app.buttons["Stop"].tap()
        XCTAssertEqual(app.state, .runningForeground)
    }

    /// Hold to delete, and scrub by swiping anywhere on the tracks.
    func testTimelineTouchSound() {
        let playhead = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Playhead, frame'")).firstMatch
        XCTAssertTrue(playhead.waitForExistence(timeout: 10))
        let clip = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Sound Voice'")).firstMatch
        XCTAssertTrue(clip.waitForExistence(timeout: 20))
        at(0.3, 0.88).press(forDuration: 0.02, thenDragTo: at(0.55, 0.88))
        XCTAssertNotEqual(playhead.label, "Playhead, frame 1", "swiping across the tracks scrubs")
        let there = playhead.label
        shot("scrubbed")
        at(0.4, 0.82).press(forDuration: 0.9)
        XCTAssertTrue(app.buttons["Delete Sound"].waitForExistence(timeout: 5), "holding a sound offers to delete it")
        shot("hold_menu")
        app.buttons["Delete Sound"].firstMatch.tap()
        XCTAssertTrue(clip.waitForNonExistence(timeout: 5), "the sound is gone")
        app.buttons["Undo"].tap()
        XCTAssertTrue(clip.waitForExistence(timeout: 5), "undo brings it back")
        // Two keys on a layer, then hold the row to clear them.
        app.buttons["Move and animate"].tap()
        app.buttons["Motion"].firstMatch.tap()
        app.buttons["Add Key"].firstMatch.tap()
        app.buttons["Forward one frame"].tap()
        app.buttons["Add Key"].firstMatch.tap()
        let key = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Key at frame'")).firstMatch
        XCTAssertTrue(key.waitForExistence(timeout: 5))
        key.press(forDuration: 0.9)
        XCTAssertTrue(app.buttons["Delete All Keys"].waitForExistence(timeout: 5), "holding a key offers to delete them all, \(there)")
        app.buttons["Delete All Keys"].firstMatch.tap()
        XCTAssertTrue(key.waitForNonExistence(timeout: 5), "every key is gone")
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
