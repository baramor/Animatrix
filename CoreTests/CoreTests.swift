import XCTest
@testable import AnimatrixCore

final class TimelineTests: XCTestCase {
    func layer(_ lengths: [Int]) -> AnimLayer {
        var l = AnimLayer(name: "t"), at = 0
        for n in lengths { l.exposures.append(Exposure(drawing: UUID(), start: at, length: n)); at += n }
        return l
    }
    func check(_ l: AnimLayer, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(l.exposures.allSatisfy { $0.length > 0 && $0.start >= 0 }, file: file, line: line)
        for (a, b) in zip(l.exposures, l.exposures.dropFirst()) { XCTAssertLessThanOrEqual(a.end, b.start, file: file, line: line) }
    }

    func testAddPushesLaterDrawings() {
        var l = layer([2, 2])
        XCTAssertEqual(l.addDrawing(UUID(), at: 1, length: 3), 2)
        XCTAssertEqual(l.exposures.map(\.start), [0, 2, 5]); check(l)
    }
    func testAddInGapFitsTheGap() {
        var l = layer([1]); l.exposures.append(Exposure(drawing: UUID(), start: 4, length: 1))
        XCTAssertEqual(l.addDrawing(UUID(), at: 2, length: 10), 2)
        XCTAssertEqual(l.exposures[1].length, 2); check(l)
    }
    func testLengthAndRemoveRipple() {
        var l = layer([2, 2, 2])
        l.setLength(of: l.exposures[0].id, to: 5)
        XCTAssertEqual(l.exposures.map(\.start), [0, 5, 7])
        l.setLength(of: l.exposures[0].id, to: 0)
        XCTAssertEqual(l.exposures.map(\.start), [0, 1, 3])
        l.removeExposure(l.exposures[1].id, closingGap: true)
        XCTAssertEqual(l.exposures.map(\.start), [0, 1])
        l.removeExposure(l.exposures[0].id, closingGap: false)
        XCTAssertEqual(l.exposures.map(\.start), [1]); check(l)
    }
    func testMoveReorders() {
        var l = layer([1, 1, 1, 1]); let ids = l.exposures.map(\.id)
        l.move(ids[0], toFrame: 2)
        XCTAssertEqual(l.exposures.map(\.id), [ids[1], ids[2], ids[0], ids[3]]); check(l)
        l.move(ids[0], toFrame: 0)
        XCTAssertEqual(l.exposures.map(\.id), [ids[0], ids[1], ids[2], ids[3]]); check(l)
        l.move(ids[0], toFrame: 9)
        XCTAssertEqual(l.exposures.last?.id, ids[0]); check(l)
    }
    func testRandomEditsStayValid() {
        var rng = SplitMix64(state: 7)
        var l = layer([2, 1, 3])
        for _ in 0..<5000 {
            let f = Int.random(in: 0..<40, using: &rng)
            let id = l.exposures.randomElement(using: &rng)?.id ?? UUID()
            let count = l.exposures.count
            switch Int.random(in: 0..<6, using: &rng) {
            case 0: l.addDrawing(UUID(), at: f, length: 1 + f % 4)
            case 1: l.removeExposure(id, closingGap: f % 2 == 0)
            case 2: l.setLength(of: id, to: f % 6)
            case 3: l.move(id, toFrame: f); XCTAssertEqual(l.exposures.count, count)
            case 4: _ = l.splitHold(at: f, newDrawing: UUID())
            default: if f == 0 { l.retime(framesPerDrawing: 2) }
            }
            check(l)
        }
    }
    func testSplitRetimeAndCycle() {
        var l = layer([4]); let original = l.exposures[0].drawing
        XCTAssertNil(l.splitHold(at: 0, newDrawing: UUID()))
        XCTAssertEqual(l.splitHold(at: 1, newDrawing: UUID()), original)
        XCTAssertEqual(l.exposures.map(\.length), [1, 3])
        l.retime(framesPerDrawing: 2)
        l.repeatCycle(times: 2)
        XCTAssertEqual(l.exposures.count, 6)
        XCTAssertEqual(l.exposures.last?.end, 12)
        XCTAssertEqual(l.exposures[4].drawing, original); check(l)
    }
    func testNeighborsClosestFirst() {
        let l = layer([1, 1, 2, 1]); let d = l.exposures.map(\.drawing)
        let n = l.neighbors(of: 3, before: 2, after: 2)
        XCTAssertEqual(n.previous.map(\.drawing), [d[1], d[0]]); XCTAssertEqual(n.next.map(\.drawing), [d[3]])
    }
    func testClipBase() {
        var doc = AnimDocument.new(name: "a", width: 10, height: 10, fps: 24)
        doc.layers += [AnimLayer(name: "b", isClipped: true), AnimLayer(name: "c", isClipped: true)]
        XCTAssertEqual(doc.clipBase(of: 2), 0); XCTAssertNil(doc.clipBase(of: 0))
        doc.playbackRange = FrameRange(first: 50, last: 90)
        XCTAssertEqual(doc.activeRange, FrameRange(first: 1, last: 1))
    }
    func testPlayback() {
        var c = PlaybackClock(range: FrameRange(first: 2, last: 5), startFrame: 4, fps: 24, loops: true)
        XCTAssertEqual(c.advance(to: 0), 4)
        XCTAssertEqual(c.advance(to: 1 / 24.0), 5)
        XCTAssertEqual(c.advance(to: 2 / 24.0), 2)
        XCTAssertEqual(c.dropped, 0)
        XCTAssertEqual(c.advance(to: 5 / 24.0), 5)
        XCTAssertEqual(c.dropped, 2)
        var once = PlaybackClock(range: FrameRange(first: 0, last: 1), startFrame: 0, fps: 10, loops: false)
        XCTAssertEqual(once.advance(to: 0.15), 1); XCTAssertNil(once.advance(to: 0.25))
    }
}

final class StrokeTests: XCTestCase {
    func run(_ b: Brush, _ pts: [(Double, Double, Double)]) -> [Stamp] {
        var s = StrokeBuilder(brush: b)
        return pts.flatMap { s.add(StrokeSample(position: CGPoint(x: $0.0, y: $0.1), pressure: $0.2)) } + s.finish()
    }
    func testTapMakesExactlyOneStamp() {
        for b in Brush.presets { XCTAssertEqual(run(b, [(5, 5, 1)]).count, 1, b.name) }
    }
    func testSpacingIsEvenAndIndependentOfSampleRate() {
        var b = Brush.presets[2]; b.size = 20; b.spacing = 0.1; b.stabilization = 0
        let coarse = run(b, stride(from: 0.0, through: 200, by: 50).map { ($0, 0, 1) })
        let fine = run(b, stride(from: 0.0, through: 200, by: 1).map { ($0, 0, 1) })
        XCTAssertEqual(coarse.count, 101, accuracy: 1); XCTAssertEqual(fine.count, coarse.count, accuracy: 1)
        for (p, q) in zip(fine, fine.dropFirst()) { XCTAssertEqual(q.x - p.x, 2, accuracy: 0.01) }
    }
    func testStrokeReachesLiftPointWithHeavyStabilization() {
        var b = Brush.presets[1]; b.stabilization = 0.9
        let s = run(b, (0...20).map { (Double($0) * 10, 0, 1) })
        XCTAssertEqual(s.last!.x, 200, accuracy: 1)
        XCTAssertTrue(zip(s, s.dropFirst()).allSatisfy { $1.x >= $0.x - 1e-9 })
    }
    func testPressureNarrowsLine() {
        let b = Brush.presets[1]
        XCTAssertLessThan(run(b, [(0, 0, 0.1)])[0].size, run(b, [(0, 0, 1)])[0].size * 0.5)
    }
    func testPixelBrushSnapsWithoutGaps() {
        let s = run(Brush.presets[9], [(0.2, 0.2, 1), (20.7, 7.1, 1)])
        for p in s { XCTAssertEqual(p.x - 0.5, (p.x - 0.5).rounded()) }
        for (p, q) in zip(s, s.dropFirst()) { XCTAssertLessThanOrEqual(max(abs(p.x - q.x), abs(p.y - q.y)), 1) }
    }
    func testSymmetryAndShapes() {
        let s = Stamp(x: 10, y: 20, size: 5, angle: 0, flow: 1)
        XCTAssertEqual(Symmetry.vertical.mirrored(s, width: 100, height: 100)[1].x, 90)
        XCTAssertEqual(Symmetry.radial.mirrored(s, width: 100, height: 100).count, 8)
        let sq = ShapeKind.rectangle.outline(from: .zero, to: CGPoint(x: 30, y: -10), even: true)
        XCTAssertEqual(sq[2].x, 30); XCTAssertEqual(sq[2].y, -30)
        let line = ShapeKind.line.stamps(from: .zero, to: CGPoint(x: 100, y: 0), even: false, brush: Brush.presets[2])
        XCTAssertEqual(line.last!.x, 100, accuracy: 1)
    }
}

final class MotionTests: XCTestCase {
    func motion(_ xs: [(Int, Double)], ease: Ease = .linear) -> Motion {
        var m = Motion()
        for (f, x) in xs { var p = Pose(); p.x = x; m.set(p, at: f) }
        for i in m.keys.indices { m.keys[i].ease = ease }
        return m
    }
    func testEaseEndsAndShape() {
        for p in Ease.presets {
            XCTAssertEqual(p.ease.value(0), 0, p.name); XCTAssertEqual(p.ease.value(1), 1, p.name)
            XCTAssertEqual(p.ease.name, p.name)
        }
        for t in stride(from: 0.0, through: 1, by: 0.1) { XCTAssertEqual(Ease.linear.value(t), t, accuracy: 1e-6) }
        XCTAssertLessThan(Ease.easeIn.value(0.3), 0.3); XCTAssertGreaterThan(Ease.easeOut.value(0.3), 0.3)
        XCTAssertEqual(Ease.easeInOut.value(0.5), 0.5, accuracy: 1e-6)
        XCTAssertGreaterThan(Ease.overshoot.value(0.8), 1); XCTAssertLessThan(Ease.anticipate.value(0.15), 0)
        // The bounce must be continuous where its arcs meet.
        for t in [1 / 2.75, 2 / 2.75, 2.5 / 2.75] { XCTAssertEqual(Ease(kind: .bounce).value(t - 1e-9), Ease(kind: .bounce).value(t + 1e-9), accuracy: 1e-5) }
    }
    func testInterpolationAndEditing() {
        var m = motion([(10, 100), (0, 0), (20, 0)])
        XCTAssertEqual(m.keys.map(\.frame), [0, 10, 20])
        XCTAssertEqual(m.pose(at: 5).x, 50, accuracy: 1e-6); XCTAssertEqual(m.pose(at: -4).x, 0); XCTAssertEqual(m.pose(at: 99).x, 0)
        m.move(m.keys[1].id, to: 20); XCTAssertEqual(m.keys[1].frame, 10)
        m.move(m.keys[0].id, to: 30); XCTAssertEqual(m.keys.map(\.frame), [10, 20, 30])
        var p = Pose(); p.scaleX = 0; p.opacity = 4; m.set(p, at: 10)
        XCTAssertEqual(m.keys.count, 3); XCTAssertEqual(m.keys[0].pose.scaleX, 0.01); XCTAssertEqual(m.keys[0].pose.opacity, 1)
        XCTAssertEqual(motion([(0, 0), (10, 100)], ease: Ease(kind: .hold)).pose(at: 9).x, 0)
    }
    func testCurvePassesThroughKeys() {
        var m = motion([(0, 0), (10, 100), (20, 0)]); m.isCurved = true
        XCTAssertEqual(m.pose(at: 10).x, 100, accuracy: 1e-6); XCTAssertEqual(m.pose(at: 10.001).x, 100, accuracy: 0.1)
    }
    func testMatrixAndPivot() {
        var p = Pose(); p.rotation = 90; p.x = 5
        let q = p.matrix(pivotX: 10, pivotY: 10).apply(20, 10)
        XCTAssertEqual(q.x, 15, accuracy: 1e-9); XCTAssertEqual(q.y, 20, accuracy: 1e-9)
        var m = Motion(); p.scaleX = 2; m.set(p, at: 3)
        let before = m.matrix(at: 3, width: 100, height: 80).apply(7, 9)
        m.setPivot(x: 1, y: 70, width: 100, height: 80)
        let after = m.matrix(at: 3, width: 100, height: 80).apply(7, 9)
        XCTAssertEqual(before.x, after.x, accuracy: 1e-9); XCTAssertEqual(before.y, after.y, accuracy: 1e-9)
    }
    func testCamera() {
        var c = Camera(width: 200, height: 100)
        var m = c.matrix(at: 0, fps: 24, canvasWidth: 1000, canvasHeight: 500).apply(0, 0)
        XCTAssertEqual(m.x, 400); XCTAssertEqual(m.y, 200)
        var p = Pose(); p.scaleX = 2; p.rotation = 30; p.x = 40; c.motion.set(p, at: 0)
        m = c.matrix(at: 0, fps: 24, canvasWidth: 1000, canvasHeight: 500).apply(100, 50)
        XCTAssertEqual(m.x, 540, accuracy: 1e-9); XCTAssertEqual(m.y, 250, accuracy: 1e-9)
        c.shake = 10
        XCTAssertEqual(c.pose(at: 7, fps: 24), c.pose(at: 7, fps: 24)); XCTAssertNotEqual(c.pose(at: 7, fps: 24).x, 40)
        for f in 0..<200 { XCTAssertLessThanOrEqual(abs(c.pose(at: Double(f), fps: 24).x - 40), 10) }
    }
    func testOldFilmsStillOpenAndLengthFollowsKeys() throws {
        var doc = AnimDocument.new(name: "old", width: 10, height: 10, fps: 24)
        let text = String(decoding: try JSONEncoder().encode(doc), as: UTF8.self)
        XCTAssertFalse(text.contains("motion") || text.contains("camera"))
        XCTAssertEqual(try JSONDecoder().decode(AnimDocument.self, from: Data(text.utf8)).layers, doc.layers)
        doc.layers[0].motion = motion([(0, 0), (12, 5)])
        XCTAssertEqual(doc.frameCount, 13)
        doc.layers[0].holdLast(through: 12)
        XCTAssertEqual(doc.layers[0].exposures[0].length, 13)
        doc.layers[0].holdLast(through: 3); XCTAssertEqual(doc.layers[0].exposures[0].length, 13)
    }
}

final class StorageTests: XCTestCase {
    var root: URL!
    override func setUp() { root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }
    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    func testTileKeys() {
        XCTAssertEqual(TileGrid.keys(in: CGRect(x: 250, y: 0, width: 10, height: 10), width: 600, height: 300).count, 2)
        XCTAssertEqual(TileGrid.keys(in: CGRect(x: 0, y: 0, width: 600, height: 300), width: 600, height: 300).count, 6)
        XCTAssertEqual(TileGrid.keys(in: CGRect(x: 0, y: 0, width: 256, height: 256), width: 600, height: 300).count, 1)
        XCTAssertEqual(TileGrid.keys(in: CGRect(x: -50, y: -50, width: 20, height: 20), width: 600, height: 300).count, 0)
        let s = TileGrid.size(of: TileKey(x: 2, y: 1), width: 600, height: 300)
        XCTAssertEqual(s.w, 88); XCTAssertEqual(s.h, 44)
    }
    func testCelRoundTripAndDamage() {
        let t: TileMap = [TileKey(x: 0, y: 1): Data([1, 2, 3]), TileKey(x: 300, y: 2): Data()]
        let d = CelFile.encode(t, codecTag: 7)
        XCTAssertEqual(CelFile.decode(d, codecTag: 7), t)
        XCTAssertNil(CelFile.decode(d, codecTag: 1))
        for n in 0..<d.count { XCTAssertNil(CelFile.decode(d.prefix(n), codecTag: 7)) }
    }
    func testSaveLoadRecoverDuplicate() throws {
        let store = ProjectStore(root: root)
        var doc = AnimDocument.new(name: "Film", width: 100, height: 100, fps: 24)
        let id = doc.layers[0].exposures[0].drawing
        let tiles: TileMap = [TileKey(x: 0, y: 0): Data([9, 9])]
        try store.save(doc, changed: [id: tiles, UUID(): tiles], codecTag: 0)
        doc.name = "Film 2"
        try store.save(doc, changed: [:], codecTag: 0)
        var l = try store.load(doc.id, codecTag: 0)
        XCTAssertEqual(l.document.name, "Film 2"); XCTAssertEqual(l.tiles[id], tiles)
        let copy = try store.duplicate(doc.id)
        XCTAssertEqual(try store.load(copy.id, codecTag: 0).tiles[id], tiles)
        XCTAssertEqual(store.list().count, 2)
        store.removeUnusedDrawings(doc)
        let cels = store.folder(doc.id).appendingPathComponent("cels")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: cels.path).count, 1)
        try Data("junk".utf8).write(to: store.folder(doc.id).appendingPathComponent("manifest.json"))
        l = try store.load(doc.id, codecTag: 0)
        XCTAssertTrue(l.usedBackup); XCTAssertEqual(l.document.name, "Film")
        try Data("junk".utf8).write(to: cels.appendingPathComponent("\(id.uuidString).cel"))
        XCTAssertEqual(try store.load(doc.id, codecTag: 0).lostDrawings, 1)
        try store.delete(copy.id); XCTAssertEqual(store.list().count, 1)
    }
    func testHistoryLimitAndRedo() {
        let doc = AnimDocument.new(name: "a", width: 1, height: 1, fps: 24)
        var h = History(); h.limit = 10_000
        for i in 0..<20 { h.push(UndoStep(name: "\(i)", documentBefore: doc, documentAfter: doc)) }
        XCTAssertEqual(h.undoStack.count, 5)
        XCTAssertEqual(h.undo()?.name, "19"); XCTAssertEqual(h.redo()?.name, "19")
        _ = h.undo(); h.push(UndoStep(name: "x", documentBefore: doc, documentAfter: doc))
        XCTAssertFalse(h.canRedo); XCTAssertEqual(h.bytes, h.undoStack.reduce(0) { $0 + $1.cost })
    }
    func testFillStaysInsideLines() {
        let w = 20, h = 20
        var px = [UInt8](repeating: 0, count: w * h * 4)
        for i in 5...15 { for (x, y) in [(i, 5), (i, 15), (5, i), (15, i)] { px[(y * w + x) * 4 + 3] = 255 } }
        let r = FloodFill.mask(pixels: px, width: w, height: h, x: 10, y: 10, tolerance: 0.1, grow: 0)!
        XCTAssertEqual(r.mask.filter { $0 > 0 }.count, 81)
        XCTAssertEqual(r.bounds, CGRect(x: 6, y: 6, width: 9, height: 9))
        let g = FloodFill.mask(pixels: px, width: w, height: h, x: 10, y: 10, tolerance: 0.1, grow: 1)!
        XCTAssertEqual(g.mask.filter { $0 > 0 }.count, 81 + 36)
        XCTAssertNil(FloodFill.mask(pixels: px, width: w, height: h, x: 20, y: 0, tolerance: 0, grow: 0))
    }
    func testColor() {
        let c = RGBA(hex: "#4080C0")!; let v = c.hsb
        XCTAssertEqual(RGBA(h: v.h, s: v.s, b: v.b).hex, "4080C0"); XCTAssertNil(RGBA(hex: "xyz"))
    }
}

func XCTAssertEqual(_ a: Int, _ b: Int, accuracy: Int, _ m: String = "", file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertTrue(abs(a - b) <= accuracy, "\(a) vs \(b) \(m)", file: file, line: line)
}
