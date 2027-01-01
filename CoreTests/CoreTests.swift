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

final class VectorTests: XCTestCase {
    func far(_ s: VShape, _ pts: [VPoint]) -> Double { pts.map { s.nearest($0.x, $0.y)!.distance }.max()! }

    func testFitFollowsStrokeWithFewPoints() {
        let wave = (0...300).map { i -> VPoint in let t = Double(i) / 300; return VPoint(x: t * 800, y: 100 + sin(t * 9) * 80, w: 0.3 + 0.7 * sin(t * .pi)) }
        let s = VShape(nodes: CurveFit.nodes(for: wave, tolerance: 1.2, width: 14), width: 14)
        XCTAssertLessThan(far(s, wave), 1.5); XCTAssertLessThan(s.nodes.count, 16)
        for p in wave { XCTAssertEqual(s.nearest(p.x, p.y)!.w, p.w, accuracy: 0.4) }
        XCTAssertEqual(s.nodes.last!.x, 800, accuracy: 0.01)
    }
    func testFitKeepsCornersAndHandlesTinyStrokes() {
        let l = (0...50).map { VPoint(x: Double($0) * 4, y: 0) } + (1...50).map { VPoint(x: 200, y: Double($0) * 4) }
        let n = CurveFit.nodes(for: l, tolerance: 1, width: 6)
        XCTAssertEqual(n.count, 3); XCTAssertTrue(n[1].isCorner); XCTAssertEqual(n[1].x, 200, accuracy: 0.5)
        XCTAssertEqual(CurveFit.nodes(for: [VPoint(x: 1, y: 1), VPoint(x: 1.1, y: 1)], tolerance: 1, width: 6).count, 1)
        XCTAssertTrue(CurveFit.nodes(for: [], tolerance: 1, width: 6).isEmpty)
        var rng = SplitMix64(state: 3)
        for _ in 0..<60 {
            var x = 0.0, y = 0.0
            let mess = (0..<120).map { _ -> VPoint in x += rng.signed() * 12; y += rng.signed() * 12; return VPoint(x: x, y: y, w: abs(rng.signed())) }
            let nodes = CurveFit.nodes(for: mess, tolerance: 1, width: 10)
            XCTAssertTrue(nodes.allSatisfy { [$0.x, $0.y, $0.inX, $0.inY, $0.outX, $0.outY].allSatisfy { $0.isFinite && abs($0) < 5000 } })
        }
    }
    func testSplitKeepsShape() {
        var s = VShape.shape(.ellipse, from: .zero, to: CGPoint(x: 100, y: 60), even: false)
        XCTAssertEqual(s.bounds!.width, 100, accuracy: 0.2)
        let before = s.flattened()
        s.split(3, 0.3); s.split(0, 0.5)
        XCTAssertEqual(s.nodes.count, 6); XCTAssertLessThan(far(s, before), 0.05)
    }
    func testHitTesting() {
        var s = VShape.shape(.rectangle, from: .zero, to: CGPoint(x: 100, y: 100), even: false)
        XCTAssertEqual(s.nodes.count, 4); s.stroke = .black; s.width = 4
        XCTAssertFalse(s.isHit(50, 50, slack: 3)); XCTAssertTrue(s.isHit(50, 4, slack: 3))
        s.fill = VFill(color: .white); XCTAssertTrue(s.isHit(50, 50, slack: 3)); XCTAssertFalse(s.isHit(150, 50, slack: 3))
        let art = VectorArt(shapes: [s, VShape(id: UUID(), nodes: s.nodes, isClosed: true, fill: s.fill)])
        XCTAssertEqual(art.hit(50, 50, slack: 0), art.shapes[1].id)
    }
    func testStrokePiecesWindTheSameWay() {
        let s = VShape(nodes: CurveFit.nodes(for: (0...100).map { VPoint(x: cos(Double($0) / 10) * 50, y: sin(Double($0) / 10) * 50, w: Double($0) / 100) }, tolerance: 0.5, width: 9), width: 9)
        for q in s.strokePieces().quads {
            let area = (0..<4).reduce(0.0) { $0 + q[$1].x * q[($1 + 1) % 4].y - q[($1 + 1) % 4].x * q[$1].y }
            XCTAssertGreaterThanOrEqual(area, -1e-9)
        }
    }
    func testMorph() {
        var circle = VShape.shape(.ellipse, from: .zero, to: CGPoint(x: 100, y: 100), even: false)
        circle.fill = VFill(color: RGBA(r: 1, g: 0, b: 0))
        var square = VShape.shape(.rectangle, from: CGPoint(x: 200, y: 0), to: CGPoint(x: 300, y: 100), even: false)
        square.fill = VFill(color: RGBA(r: 0, g: 0, b: 1)); square.split(0, 0.5)
        let a = VectorArt(shapes: [circle]), b = VectorArt(shapes: [square, circle])
        let mid = VectorArt.morph(VectorArt(shapes: [circle]), VectorArt(shapes: [square]), 0.5)
        XCTAssertEqual(mid.shapes[0].bounds!.midX, 150, accuracy: 3); XCTAssertEqual(mid.shapes[0].bounds!.width, 100, accuracy: 25)
        XCTAssertEqual(mid.shapes[0].fill!.color.r, 0.5)
        // The circle keeps its identity, so it stays put and the square fades in.
        let kept = VectorArt.morph(a, b, 0.5)
        XCTAssertEqual(kept.shapes[0].nodes, circle.nodes); XCTAssertEqual(kept.shapes[1].opacity, 0.5)
        XCTAssertEqual(VectorArt.morph(a, b, 0), a); XCTAssertEqual(VectorArt.morph(a, b, 1), b)
    }
    func film() -> AnimDocument {
        var doc = AnimDocument.new(name: "v", width: 400, height: 200, fps: 24)
        let x = UUID(), y = UUID()
        doc.layers[0].kind = .vector
        doc.layers[0].exposures = [Exposure(drawing: x, start: 0, length: 4, morph: .linear), Exposure(drawing: y, start: 4, length: 2)]
        var s = VShape.shape(.rectangle, from: .zero, to: CGPoint(x: 100, y: 100), even: false)
        s.stroke = .black; s.fill = VFill(color: .white, end: .black)
        doc.vectors[x] = VectorArt(shapes: [s])
        doc.vectors[y] = VectorArt(shapes: [s.transformed(Affine(tx: 200))])
        return doc
    }
    func testMorphOverHoldAndSaving() throws {
        let doc = film(), l = doc.layers[0]
        XCTAssertEqual(doc.art(l, at: 1)!.shapes[0].nodes[0].x, 50, accuracy: 1e-6)
        XCTAssertEqual(doc.art(l, at: 4)!.shapes[0].nodes[0].x, 200); XCTAssertNil(doc.art(l, at: 9))
        let store = ProjectStore(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        try store.save(doc, changed: [:], vectors: doc.vectors, codecTag: 0)
        XCTAssertEqual(try store.load(doc.id, codecTag: 0).document.vectors, doc.vectors)
        store.removeUnusedDrawings(doc)
        XCTAssertEqual(try store.load(doc.id, codecTag: 0).document.layers, doc.layers)
        try? FileManager.default.removeItem(at: store.root)
    }
    func testSVG() throws {
        var doc = film(); doc.camera = Camera(width: 200, height: 100)
        doc.vectors[doc.layers[0].exposures[0].drawing]!.shapes[0].nodes[0].w = 0.5
        let svg = SVG.export(doc, frame: 0, background: true)
        XCTAssertTrue(svg.contains("viewBox=\"0 0 200 100\"") && svg.contains("linearGradient") && svg.contains("url(#g1)"))
        XCTAssertFalse(svg.contains("nan") || svg.contains("inf"))
        try svg.write(toFile: "/tmp/test.svg", atomically: true, encoding: .utf8)
    }
}

final class AudioTests: XCTestCase {
    /// A buzzing voice through three resonances, like a held vowel.
    func vowel(_ f: [Double], seconds: Double) -> [Int16] {
        let n = Int(seconds * Sound.rate), period = Int(Sound.rate / 125)
        var x = (0..<n).map { $0 % period == 0 ? 1.0 : 0.0 }
        for (hz, width) in zip(f, [80.0, 100, 140]) {
            let r = exp(-.pi * width / Sound.rate), b = 2 * r * cos(2 * .pi * hz / Sound.rate), c = -r * r
            var p = 0.0, q = 0.0
            for i in 0..<n { let y = x[i] + b * p + c * q; q = p; p = y; x[i] = y }
        }
        let top = x.map(abs).max()!
        return x.map { Int16($0 / top * 16000) }
    }
    func silence(_ s: Double) -> [Int16] { [Int16](repeating: 0, count: Int(s * Sound.rate)) }
    func clip(_ s: Sound, start: Int = 0) -> AudioClip { AudioClip(name: "c", file: "a", start: start, duration: s.duration, fileDuration: s.duration) }

    func testMixPlacesFadesAndMutes() {
        let s = Sound(left: [Int16](repeating: 16384, count: 44100))
        XCTAssertEqual(s.peaks.count, 100); XCTAssertEqual(s.peaks[50], 0.5)
        var c = clip(s, start: 12); c.fadeIn = 0.5; c.volume = 0.5
        var t = AudioTrack(name: "t", clips: [c])
        var m = AudioMixer.mix([t], sounds: ["a": s], fps: 24, from: 0, duration: 2)
        XCTAssertEqual(m.left.count, 88200); XCTAssertEqual(m.left[22000], 0)
        XCTAssertEqual(m.left[22050 + 11025], 0.125, accuracy: 0.001); XCTAssertEqual(m.right[22050 + 33000], 0.25, accuracy: 0.001)
        XCTAssertEqual(m.left[22050 + 44100], 0)
        m = AudioMixer.mix([t], sounds: ["a": s], fps: 24, from: 1, duration: 0.25)
        XCTAssertEqual(m.left[0], 0.25, accuracy: 0.001)
        t.isMuted = true
        XCTAssertEqual(AudioMixer.mix([t], sounds: ["a": s], fps: 24, from: 0, duration: 2).left.max(), 0)
        t.isMuted = false; t.clips = (0..<6).map { _ in clip(s) }
        XCTAssertLessThanOrEqual(AudioMixer.mix([t], sounds: ["a": s], fps: 24, from: 0, duration: 1).left.max()!, 1)
    }
    func testTrimAndSplit() {
        var c = AudioClip(name: "c", file: "a", start: 24, duration: 4, fileDuration: 4)
        c.trimStart(to: 36, fps: 24)
        XCTAssertEqual(c.offset, 0.5); XCTAssertEqual(c.duration, 3.5); XCTAssertEqual(c.end(24), 120)
        c.trimStart(to: 0, fps: 24); XCTAssertEqual(c.start, 24); XCTAssertEqual(c.offset, 0)
        c.trimEnd(to: 999, fps: 24); XCTAssertEqual(c.duration, 4)
        let tail = c.split(at: 48, fps: 24)!
        XCTAssertEqual(c.duration, 1); XCTAssertEqual(tail.offset, 1); XCTAssertEqual(tail.duration, 3); XCTAssertEqual(tail.end(24), 120)
        XCTAssertNil(c.split(at: 24, fps: 24)); XCTAssertNil(c.split(at: 60, fps: 24))
        c.trimEnd(to: 0, fps: 24); XCTAssertGreaterThan(c.duration, 0)
    }
    func testVowelsAreToldApart() {
        for (name, f, want) in [("ah", [750.0, 1200, 2500], Mouth.a), ("ee", [300, 2250, 3000], .e), ("oh", [470, 850, 2450], .o), ("oo", [320, 850, 2300], .u)] {
            let s = Sound(left: vowel(f, seconds: 0.5))
            let marks = LipSync.suggest(s, clip: clip(s, start: 10), fps: 24)
            XCTAssertEqual(marks.first?.frame, 10)
            let main = zip(marks, marks.dropFirst().map(\.frame) + [22]).max { $0.1 - $0.0.frame < $1.1 - $1.0.frame }!.0.mouth
            XCTAssertEqual(main, want, "\(name): \(marks)")
        }
    }
    func testPausesAndWords() {
        let ah = vowel([750, 1200, 2500], seconds: 0.4)
        let s = Sound(left: ah + silence(0.08) + ah + silence(0.6) + ah)
        let marks = LipSync.suggest(s, clip: clip(s), fps: 24)
        XCTAssertTrue(marks.contains { $0.mouth == .m }, "\(marks)"); XCTAssertTrue(marks.contains { $0.mouth == .rest }, "\(marks)")
        let said = LipSync.suggest(s, clip: clip(s), fps: 24, words: "Mama, food!")
        XCTAssertEqual(said.first?.mouth, .m); XCTAssertTrue(said.contains { $0.mouth == .u || $0.mouth == .f }, "\(said)")
        XCTAssertEqual(LipSync.sounds(in: "Bee").map(\.mouth), [.m, .e]); XCTAssertEqual(LipSync.sounds(in: "phone").map(\.mouth), [.f, .o, .l])
        let quiet = Sound(left: silence(1))
        XCTAssertEqual(LipSync.suggest(quiet, clip: clip(quiet), fps: 24), [MouthMark(frame: 0, mouth: .rest)])
    }
    func testMouthLayerEditing() {
        var l = AnimLayer(name: "mouth")
        l.mouths = Dictionary(uniqueKeysWithValues: Mouth.allCases.map { ($0.rawValue, UUID()) })
        l.setMouths([MouthMark(frame: 5, mouth: .a), MouthMark(frame: 8, mouth: .m), MouthMark(frame: 9, mouth: .e)], from: 5, to: 15)
        XCTAssertEqual(l.exposures.map(\.length), [3, 1, 6])
        l.setMouth(.o, at: 11, defaultLength: 2)
        XCTAssertEqual(l.exposures.map { l.mouth(of: $0)! }, [.a, .m, .e, .o]); XCTAssertEqual(l.exposures.last!.end, 15)
        l.setMouth(.e, at: 11, defaultLength: 2)
        XCTAssertEqual(l.exposures.count, 3); XCTAssertEqual(l.exposures.last!.length, 6)
        l.setMouth(.rest, at: 20, defaultLength: 2); XCTAssertEqual(l.exposures.last!.end, 22)
        l.clear(from: 6, to: 7); XCTAssertEqual(l.exposures.prefix(2).map(\.length), [1, 1])
        var doc = AnimDocument.new(name: "x", width: 9, height: 9, fps: 24); doc.layers.append(l)
        XCTAssertTrue(doc.drawingIDs.isSuperset(of: l.mouths!.values))
        doc.audio = [AudioTrack(name: "a", clips: [AudioClip(name: "c", file: "f", start: 24, duration: 2, fileDuration: 2)])]
        XCTAssertEqual(doc.frameCount, 72); doc.ignoresAudioLength = true; XCTAssertEqual(doc.frameCount, 22)
    }
}

final class RigTests: XCTestCase {
    /// Upper bone, lower bone, hand, each 100 long, hanging off a body.
    func arm() -> Rig {
        var r = Rig(name: "r")
        let body = Bone(name: "body", x: 0, y: 200, tipX: 0, tipY: 0)
        let up = Bone(name: "up", parent: body.id, x: 0, y: 0, tipX: 100, tipY: 0)
        let low = Bone(name: "low", parent: up.id, x: 100, y: 0, tipX: 200, tipY: 0)
        let other = Bone(name: "other", parent: body.id, x: 0, y: 0, tipX: -100, tipY: 0)
        for b in [low, other, up, body] { r.add(b) }
        return r
    }
    func id(_ r: Rig, _ n: String) -> UUID { r.bones.first { $0.name == n }!.id }

    func testChainAndStretch() {
        let r = arm()
        XCTAssertEqual(r.bones.first?.name, "body")
        var p = RigPose(); p[id(r, "up")].rotation = 90; p[id(r, "low")].rotation = -90
        var t = r.tip(id(r, "low"), r.transforms(p))
        XCTAssertEqual(t.x, 100, accuracy: 1e-9); XCTAssertEqual(t.y, 100, accuracy: 1e-9)
        p = RigPose(); p[id(r, "up")].stretch = 2; p[id(r, "body")].x = 10
        t = r.tip(id(r, "low"), r.transforms(p))
        XCTAssertEqual(t.x, 310, accuracy: 1e-9)
        XCTAssertTrue(RigPose(bones: [:], pins: [UUID()]).isRest)
    }
    func testReachHitsTargetsAndRespectsLimits() {
        var r = arm(); let low = id(r, "low")
        XCTAssertEqual(r.limb(low).count, 2)
        var rng = SplitMix64(state: 5), pose = RigPose()
        for _ in 0..<300 {
            let a = rng.signed() * .pi, d = 20 + abs(rng.signed()) * 175
            pose = r.reach(low, x: cos(a) * d, y: sin(a) * d, from: pose)
            let t = r.tip(low, r.transforms(pose))
            XCTAssertLessThan(hypot(t.x - cos(a) * d, t.y - sin(a) * d), 0.5)
        }
        pose = r.reach(low, x: 900, y: 0, from: RigPose())
        XCTAssertEqual(r.tip(low, r.transforms(pose)).x, 200, accuracy: 0.5)
        let i = r.bones.firstIndex { $0.id == low }!
        r.bones[i].minAngle = 0; r.bones[i].maxAngle = 120
        for y in [80.0, -80, 30] {
            pose = r.reach(low, x: 90, y: y, from: RigPose())
            XCTAssertTrue((-1e-6...120.001).contains(pose[low].rotation), "\(pose[low].rotation)")
        }
    }
    func testDraggingALimbNeverWindsItUp() {
        let r = RigLibrary.person(in: CGRect(x: 0, y: 0, width: 520, height: 840)), hand = r.bone(role: "hand.R")!
        var rng = SplitMix64(state: 9)
        for _ in 0..<200 {
            let to = (hand.tipX + rng.signed() * 250, hand.tipY + rng.signed() * 350)
            let p = r.reach(hand.id, x: to.0, y: to.1, from: RigPose())
            for b in r.limb(hand.id) { XCTAssertLessThanOrEqual(abs(p[b].rotation), 180.001) }
            var q = RigPose(), at = (hand.tipX, hand.tipY)
            // The same trip in small steps, as a finger makes it.
            for i in 1...20 {
                let t = Double(i) / 20, was = q
                at = (hand.tipX + (to.0 - hand.tipX) * t, hand.tipY + (to.1 - hand.tipY) * t)
                q = r.reach(hand.id, x: at.0, y: at.1, from: q)
                for b in r.limb(hand.id) { XCTAssertLessThanOrEqual(abs(q[b].rotation - was[b].rotation), 180.001) }
            }
            let e = r.tip(hand.id, r.transforms(q)), f = r.tip(hand.id, r.transforms(p))
            if hypot(f.x - to.0, f.y - to.1) < 1 { XCTAssertLessThan(hypot(e.x - to.0, e.y - to.1), 2) }
        }
    }
    func testPinsHoldWhileBodyMovesAndBetweenKeys() {
        var r = arm(); let low = id(r, "low"), body = id(r, "body")
        var a = r.reach(low, x: 120, y: 60, from: RigPose()); a.pins = [low]
        let b = r.keepingPins(a) { $0[body].x = 40; $0[body].y = -10 }
        let t = r.tip(low, r.transforms(b))
        XCTAssertEqual(t.x, 120, accuracy: 0.2); XCTAssertEqual(t.y, 60, accuracy: 0.2)
        r.set(a, at: 0); r.set(b, at: 10)
        for f in 1..<10 {
            let q = r.tip(low, r.transforms(r.pose(at: Double(f))))
            XCTAssertLessThan(hypot(q.x - 120, q.y - 60), 0.3, "frame \(f)")
        }
        r.repeats = true
        XCTAssertEqual(r.pose(at: 13), r.pose(at: 3)); XCTAssertEqual(r.pose(at: 10), b)
    }
    func testEditingBones() {
        var r = arm(); let up = id(r, "up"), low = id(r, "low"), body = id(r, "body")
        r.setParent(low, of: body); XCTAssertNil(r.bone(body)!.parent)
        r.moveJoint(of: up, tip: true, x: 90, y: 20)
        XCTAssertEqual(r.bone(low)!.x, 90); XCTAssertEqual(r.bone(low)!.y, 20)
        r.moveJoint(of: body, tip: true, x: 5, y: 5)
        XCTAssertEqual(r.bone(up)!.x, 5); XCTAssertEqual(r.bone(id(r, "other"))!.x, 5)
        r.set(RigPose(bones: [up: BonePose(rotation: 9)]), at: 0)
        r.remove(up); XCTAssertEqual(r.bone(low)!.parent, body); XCTAssertTrue(r.keys[0].pose.isRest)
    }
    /// A body with an arm hanging beside it, two squares apart.
    func figure() -> (Skin.Cells, Rig) {
        var g = Skin.Cells(box: CGRect(x: 0, y: 0, width: 200, height: 200), size: 5)
        for y in stride(from: 2.0, to: 200, by: 5) { for x in stride(from: 2.0, to: 200, by: 5) where x < 100 || (x > 115 && x < 145) || y < 20 { g.fill(x, y) } }
        var r = Rig(name: "f")
        let body = Bone(name: "body", x: 50, y: 195, tipX: 50, tipY: 10), up = Bone(name: "up", parent: body.id, x: 130, y: 10, tipX: 130, tipY: 100)
        r.add(body); r.add(up); r.add(Bone(name: "low", parent: up.id, x: 130, y: 100, tipX: 130, tipY: 195))
        return (g, r)
    }
    func testSkinFollowsPaintNotJustDistance() {
        let (g, r) = figure(), s = Skin(cells: g, rig: r)
        func w(_ x: Double, _ y: Double, _ n: String) -> Double {
            let k = (0..<s.corners).min { hypot(s.corner($0).x - x, s.corner($0).y - y) < hypot(s.corner($1).x - x, s.corner($1).y - y) }!
            XCTAssertEqual(s.picks[k].reduce(0) { $0 + $1.weight }, 1, accuracy: 1e-6)
            return s.weight(k, id(r, n))
        }
        XCTAssertGreaterThan(w(95, 170, "body"), 0.95); XCTAssertGreaterThan(w(120, 170, "low"), 0.95); XCTAssertGreaterThan(w(130, 60, "up"), 0.9)
        XCTAssertGreaterThan(w(130, 100, "up"), 0.3); XCTAssertGreaterThan(w(130, 100, "low"), 0.3)
        var p = RigPose(); p[id(r, "low")].rotation = 90
        let t = s.ordered(r.transforms(p))
        let hand = s.deform(130, 190, t); XCTAssertEqual(hand.x, 40, accuracy: 3); XCTAssertEqual(hand.y, 100, accuracy: 3)
        let still = s.deform(60, 120, t); XCTAssertEqual(still.x, 60, accuracy: 0.5)
        var painted = s
        painted.paint([WeightDab(bone: id(r, "body"), x: 130, y: 180, radius: 30, strength: 1)])
        XCTAssertLessThan(abs(painted.deform(130, 180, t).x - 130), 8)
        painted.paint([]); XCTAssertEqual(painted.deform(130, 190, t).x, hand.x)
        let only = Skin(cells: g, rig: r, allowed: [id(r, "body")])
        XCTAssertEqual(only.deform(130, 190, only.ordered(r.transforms(p))).x, 130, accuracy: 1e-6)
    }
    func testVectorArtBendsSmoothly() throws {
        var bar = VShape.shape(.rectangle, from: CGPoint(x: 0, y: -10), to: CGPoint(x: 200, y: 10), even: false)
        bar.fill = VFill(color: .black)
        var r = arm(); r.remove(id(r, "body")); r.remove(id(r, "other"))
        let art = VectorArt(shapes: [bar]), s = Skin(cells: Skin.Cells(art)!, rig: r)
        XCTAssertEqual(s.deform(art, s.ordered(r.transforms(RigPose()))).shapes[0].bounds!.width, 200, accuracy: 0.5)
        var p = RigPose(); p[id(r, "low")].rotation = 90
        let b = s.deform(art, s.ordered(r.transforms(p))).shapes[0].bounds!
        XCTAssertEqual(b.maxY, 100, accuracy: 4); XCTAssertEqual(b.maxX, 110, accuracy: 6)
        var doc = AnimDocument.new(name: "d", width: 300, height: 300, fps: 24)
        doc.layers[0].kind = .vector; doc.layers[0].rig = r.id; doc.vectors[doc.layers[0].exposures[0].drawing] = art
        r.set(p, at: 0); r.set(RigPose(), at: 20); doc.rigs = [r]
        XCTAssertEqual(doc.frameCount, 21); XCTAssertEqual(doc.posedArt(doc.layers[0], at: 0)!.bounds!.maxY, 100, accuracy: 4)
        XCTAssertEqual(try JSONDecoder().decode(AnimDocument.self, from: JSONEncoder().encode(doc)).rigs, doc.rigs)
    }
    func testPersonWalks() {
        let r = RigLibrary.person(in: CGRect(x: 100, y: 50, width: 400, height: 800))
        XCTAssertEqual(r.bones.count, 15)
        for m in RigLibrary.Move.allCases {
            let k = RigLibrary.keys(m, for: r, start: 5, fps: 24)
            XCTAssertEqual(k.first!.frame, 5); XCTAssertTrue(zip(k, k.dropFirst()).allSatisfy { $0.frame < $1.frame }, m.title)
            for b in r.bones { XCTAssertEqual(k.first!.pose[b.id].rotation, k.last!.pose[b.id].rotation, accuracy: 0.01, "\(m.title) \(b.name)") }
        }
        let walk = RigLibrary.keys(.walkRight, for: r, start: 0, fps: 24)
        let l = r.bone(role: "shin.L")!.id
        let xs = walk.map { r.tip(l, r.transforms($0.pose)).x - r.joint(r.bone(role: "thigh.L")!.id, r.transforms($0.pose)).x }
        XCTAssertGreaterThan(xs.max()!, 60); XCTAssertLessThan(xs.min()!, -60)
    }
    func testSkinSpeed() {
        var g = Skin.Cells(box: CGRect(x: 0, y: 0, width: 1000, height: 1000), size: 14)
        g.filled = g.filled.map { _ in true }
        let start = Date()
        _ = Skin(cells: g, rig: RigLibrary.person(in: CGRect(x: 0, y: 0, width: 1000, height: 1000)))
        print("SKIN SPEED", Date().timeIntervalSince(start))
    }
}

final class EffectTests: XCTestCase {
    func testEverySettingIsUsable() {
        for k in Effect.Kind.allCases {
            XCTAssertFalse(k.settings.isEmpty); XCTAssertEqual(Set(k.settings.map(\.id)).count, k.settings.count, k.title)
            for s in k.settings { XCTAssertTrue(s.range.contains(s.start), "\(k.title) \(s.id)"); XCTAssertFalse(s.text(s.start).isEmpty) }
            XCTAssertEqual(k.colorTitles.count, k.startColors.count)
            XCTAssertEqual(Effect.Kind.groups.filter { $0.kinds.contains(k) }.count, 1, k.title)
        }
        for look in EffectLooks.picture + EffectLooks.layer { for e in look.effects {
            for (id, v) in e.values { XCTAssertTrue(e.kind.setting(id)?.range.contains(v) ?? false, "\(look.name) \(e.kind) \(id)") }
            XCTAssertFalse(e.at(0).doesNothing, "\(look.name) \(e.kind)")
        } }
        for look in EffectLooks.picture { XCTAssertFalse(look.effects.contains { $0.kind.isForLayersOnly }) }
    }
    func testKeysBlendAndEdit() {
        var e = Effect(.glow, ["size": 10, "strength": 0])
        XCTAssertTrue(e.at(0).doesNothing)
        e.set(at: 5) { v, _ in v["size"] = 20 }
        XCTAssertTrue(e.keys.isEmpty); XCTAssertEqual(e.values["size"], 20)
        e.toggleKey(at: 0)
        e.set(at: 10) { v, c in v["strength"] = 2; c[0] = .black }
        XCTAssertEqual(e.keys.map(\.frame), [0, 10])
        XCTAssertEqual(e.at(5)["strength"], 1, accuracy: 1e-6); XCTAssertEqual(e.at(5).color(0).r, 0.5, accuracy: 1e-6)
        XCTAssertEqual(e.at(99)["strength"], 2); XCTAssertEqual(e.at(-3)["strength"], 0)
        e.keys[0].ease = .overshoot
        for f in 0...10 { XCTAssertTrue((0...3).contains(e.at(Double(f))["strength"])) }
        e.toggleKey(at: 0); e.toggleKey(at: 10)
        XCTAssertTrue(e.keys.isEmpty); XCTAssertEqual(e.values["strength"], 2)
    }
    func testCurvesAndLevels() {
        XCTAssertTrue(Effect(.curves).at(0).doesNothing); XCTAssertTrue(Effect(.levels).at(0).doesNothing)
        XCTAssertFalse(Effect(.curves, ["r2": 0.8]).at(0).doesNothing)
        let t = Effect(.levels, ["black": 0.25, "white": 0.75]).at(0).curveTable()
        XCTAssertEqual(t[0], 0); XCTAssertEqual(t[127 * 4], 0.5, accuracy: 0.01); XCTAssertEqual(t[255 * 4], 1)
        let c = Effect.Curve([0, 0.1, 0.1, 0.9, 1])
        var last = -1.0
        for i in 0...200 { let v = c.value(Double(i) / 200); XCTAssertGreaterThanOrEqual(v, last - 1e-9); last = v }
        XCTAssertEqual(c.value(0.75), 0.9, accuracy: 1e-9)
    }
    func testDocumentKeepsEffects() throws {
        var doc = AnimDocument.new(name: "e", width: 100, height: 100, fps: 24)
        let owner = EffectOwner.layer(doc.layers[0].id)
        var e = Effect(.shadow); e.toggleKey(at: 30)
        doc.setEffects([e, Effect(.blur)], of: owner); doc.setEffects([Effect(.grain)], of: .picture)
        XCTAssertEqual(doc.frameCount, 31); XCTAssertEqual(doc.animatedEffects.count, 1)
        let back = try JSONDecoder().decode(AnimDocument.self, from: JSONEncoder().encode(doc))
        XCTAssertEqual(back.effects(of: owner), doc.effects(of: owner)); XCTAssertEqual(back.pictureEffects, doc.pictureEffects)
        XCTAssertNotEqual(doc.effects(of: owner).copied.map(\.id), doc.effects(of: owner).map(\.id))
        doc.setEffects([], of: owner); XCTAssertNil(doc.layers[0].effects)
    }
    func testTravel() {
        var doc = AnimDocument.new(name: "e", width: 100, height: 100, fps: 24)
        var m = Motion(), p = Pose()
        m.set(p, at: 0); p.x = 100; m.set(p, at: 10); m.keys[0].ease = .linear
        doc.layers[0].motion = m
        XCTAssertEqual(doc.travel(doc.layers[0], at: 5).x, 10, accuracy: 1e-6); XCTAssertEqual(doc.travel(doc.layers[0], at: 20).x, 0)
        var c = Camera(width: 50, height: 50); c.motion = m; doc.camera = c
        XCTAssertEqual(doc.cameraTravel(at: 5).x, -10, accuracy: 1e-6)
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

final class FilmTests: XCTestCase {
    private func film(_ lengths: [Int], _ changes: [SceneChange?] = []) -> Film {
        var f = Film(AnimDocument.new(name: "F", width: 100, height: 100, fps: 10))
        f.scenes = lengths.enumerated().map { i, n in
            var s = SceneEntry(id: UUID(), name: "\(i)", frames: n)
            s.change = i < changes.count ? changes[i] : nil
            return s
        }
        return f
    }

    func testCutsAndHolds() {
        var f = film([5, 3, 4])
        f.scenes[1].length = 6
        f.scenes[2].length = 2
        let p = FilmPlan(f)
        XCTAssertEqual(p.total, 13)
        XCTAssertEqual((0..<13).map { p.moment(at: $0).part }, [0, 0, 0, 0, 0, 1, 1, 1, 1, 1, 1, 2, 2])
        XCTAssertEqual((5..<13).map { p.moment(at: $0).frame }, [0, 1, 2, 2, 2, 2, 0, 1], "a long scene holds its last picture")
    }

    func testDissolveOverlaps() {
        let p = FilmPlan(film([10, 10], [SceneChange(kind: .dissolve, frames: 4)]))
        XCTAssertEqual(p.total, 16)
        XCTAssertNil(p.moment(at: 5).next)
        for (k, f) in (6..<10).enumerated() {
            let m = p.moment(at: f)
            XCTAssertEqual([m.part, m.frame, m.next ?? -1, m.nextFrame], [0, f, 1, k])
            XCTAssertEqual(m.amount, Double(k + 1) / 5, accuracy: 1e-9)
        }
        XCTAssertEqual(p.moment(at: 10), FilmPlan.Moment(part: 1, frame: 4))
    }

    func testFadesKeepLengthAndReachBlack() {
        let p = FilmPlan(film([10, 10], [SceneChange(kind: .fadeBlack, frames: 6), SceneChange(kind: .fadeWhite, frames: 4)]))
        XCTAssertEqual(p.total, 20)
        XCTAssertEqual((6..<14).map { (p.moment(at: $0).amount * 3).rounded() }, [0, 1, 2, 3, 2, 1, 0, 0])
        XCTAssertEqual(p.moment(at: 19).amount, 1)
        XCTAssertEqual(p.moment(at: 19).kind, .fadeWhite)
        XCTAssertEqual(p.moment(at: 15).amount, 0)
    }

    func testRandomFilmsAreContinuous() {
        var rng = SplitMix64(state: 5)
        func roll(_ n: Int) -> Int { Int(rng.next() % UInt64(n)) }
        for _ in 0..<400 {
            let n = 1 + roll(6)
            let f = film((0..<n).map { _ in 1 + roll(12) }, (0..<n).map { _ in roll(3) == 0 ? nil : SceneChange(kind: SceneChange.Kind.allCases[roll(6)], frames: 1 + roll(20)) })
            let p = FilmPlan(f)
            XCTAssertGreaterThan(p.total, 0)
            var seen = Set<Int>(), last = 0
            for t in 0..<p.total {
                let m = p.moment(at: t)
                XCTAssert(m.part == last || m.part == last + 1); last = m.part
                XCTAssert((0..<f.scenes[m.part].frames).contains(m.frame)); XCTAssert((0...1).contains(m.amount))
                if let x = m.next { XCTAssertEqual(x, m.part + 1); XCTAssert((0..<f.scenes[x].frames).contains(m.nextFrame)); seen.insert(x) }
                seen.insert(m.part)
            }
            XCTAssertEqual(seen.count, n, "every scene is seen")
        }
    }

    func testSoundLandsWithItsScene() {
        var f = film([10, 10], [SceneChange(kind: .dissolve, frames: 5)])
        f.scenes[1].frames = 20
        let p = FilmPlan(f)
        var mix = FilmMix(frames: p.total, fps: 10)
        let tone = Sound(left: [Int16](repeating: 16384, count: 88_200))
        let clip = AudioClip(name: "t", file: "t", start: 0, duration: 2, fileDuration: 2)
        mix.add([AudioTrack(name: "t", clips: [clip])], sounds: ["t": tone], part: p.parts[1])
        XCTAssertEqual(mix.left.count, 110_250)
        XCTAssertEqual(mix.left[22_000], 0)
        XCTAssertEqual(mix.left[22_050 + 11_025], 0.25, accuracy: 0.01)
        XCTAssertEqual(mix.left[80_000], 0.5, accuracy: 0.01)
        mix.add(FilmMusic(name: "m", file: "m", duration: 2, volume: 1), tone)
        mix.finish()
        XCTAssertEqual(mix.left[1000], 0.5, accuracy: 0.01)
        XCTAssertEqual(mix.left[100_000], 0.5, accuracy: 0.01, "music ends when its file does")
    }

    func testStorage() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), fm = FileManager.default
        defer { try? fm.removeItem(at: root) }
        let store = ProjectStore(root: root)
        var doc = AnimDocument.new(name: "Old", width: 50, height: 50, fps: 12)
        let drawing = doc.layers[0].exposures[0].drawing, tiles: TileMap = [TileKey(x: 0, y: 0): Data([1])]
        try store.save(doc, changed: [drawing: tiles], codecTag: 0)
        // A film from before scenes.
        XCTAssertEqual(store.films().first?.scenes, 1)
        var film = try store.loadFilm(doc.id).film
        XCTAssertEqual(film.scenes.map(\.frames), [2])
        let copy = try store.copyScene(doc.id, in: doc.id)
        film.scenes.append(SceneEntry(id: copy, name: film.nextName, frames: 2))
        try store.saveFilm(film)
        XCTAssertEqual(store.films().count, 1, "scenes are not listed as films")
        XCTAssertEqual(try store.sceneStore(copy, in: film.id).load(copy, codecTag: 0).tiles[drawing], tiles)
        // Copying a film brings every scene along.
        let twin = try store.duplicateFilm(film.id)
        let other = try store.loadFilm(twin).film
        XCTAssertEqual(other.scenes.map(\.id), [twin, copy])
        XCTAssertNotNil(store.sceneStore(copy, in: twin).document(copy))
        try store.renameFilm(twin, to: "New")
        XCTAssertEqual(try store.loadFilm(twin).film.name, "New"); XCTAssertEqual(store.document(twin)?.name, "New")
        XCTAssertEqual(try store.loadFilm(film.id).film.name, "Old")
        // Losing the list keeps the scenes.
        for n in ["film.json", "film.backup.json"] { try? Data("x".utf8).write(to: store.folder(film.id).appendingPathComponent(n)) }
        let saved = try store.loadFilm(film.id)
        XCTAssertTrue(saved.isRecovered); XCTAssertEqual(saved.film.scenes.map(\.id), [doc.id, copy])
        // Deleting the first scene keeps the film.
        film.scenes.removeFirst()
        try store.saveFilm(film)
        store.removeUnusedScenes(film)
        doc = store.document(film.id)!
        XCTAssertNil(try store.load(film.id, codecTag: 0).tiles[drawing])
        XCTAssertEqual(try store.loadFilm(film.id).film.scenes.map(\.id), [copy])
        XCTAssertEqual(try store.sceneStore(copy, in: film.id).load(copy, codecTag: 0).tiles[drawing], tiles)
        XCTAssertEqual(store.films().count, 2)
    }
}

final class ToolTests: XCTestCase {
    func testPerspectiveSnapping() {
        let g = PerspectiveGuide.make(1, width: 1000, height: 1000), a = PerspectiveGuide.Point(x: 100, y: 900)
        func snap(_ x: Double, _ y: Double) -> PerspectiveGuide.Point { PerspectiveGuide.project(.init(x: x, y: y), from: a, along: g.direction(from: a, toward: .init(x: x, y: y))!) }
        XCTAssertEqual(snap(300, 905).y, 900, accuracy: 1e-9)
        XCTAssertEqual(snap(104, 700).x, 100, accuracy: 1e-9)
        let p = snap(300, 690)
        // On the line to the vanishing point at (500, 450).
        XCTAssertEqual((p.y - 900) / (p.x - 100), (450 - 900) / 400.0, accuracy: 1e-9)
        XCTAssertEqual(PerspectiveGuide.make(3, width: 10, height: 10).directions(x: 0, y: 0).count, 3)
    }
    func testGuideLinesStayOnThePage() {
        for n in 1...3 {
            let l = PerspectiveGuide.make(n, width: 800, height: 600).lines(width: 800, height: 600)
            XCTAssertGreaterThan(l.count, 15)
            for (a, b) in l { for p in [a, b] { XCTAssert(p.x > -0.01 && p.x < 800.01 && p.y > -0.01 && p.y < 600.01, "\(n): \(p)") } }
        }
    }
    func testTipsFromPictures() {
        // A dark square off to one side on off-white paper.
        var px = [UInt8](repeating: 245, count: 100 * 60 * 4)
        for i in 0..<6000 { px[i * 4 + 3] = 255 }
        for y in 10..<30 { for x in 60..<80 { for c in 0..<3 { px[(y * 100 + x) * 4 + c] = 20 } } }
        let t = BrushTip.make(rgba: px, width: 100, height: 60)!
        XCTAssertEqual(t[128 * 256 + 128], 255); XCTAssertEqual(t[0], 0)
        XCTAssertGreaterThan(t.filter { $0 > 200 }.count, 55_000, "it fills the tip")
        XCTAssertNil(BrushTip.make(rgba: [UInt8](repeating: 255, count: 400), width: 10, height: 10), "blank paper")
        // With transparency, color doesn't matter.
        var cut = [UInt8](repeating: 0, count: 400)
        for c in 0..<4 { cut[(5 * 10 + 5) * 4 + c] = 255 }
        XCTAssertEqual(BrushTip.make(rgba: cut, width: 10, height: 10)?[128 * 256 + 128], 255)
        for n in BrushTip.builtIn { XCTAssertGreaterThan(BrushTip.builtIn(n)!.filter { $0 > 100 }.count, 3000, n) }
    }
    func testOldBrushesStillLoad() throws {
        var o = try JSONSerialization.jsonObject(with: JSONEncoder().encode(Brush.presets[1])) as! [String: Any]
        o["kind"] = nil; o["tip"] = nil
        XCTAssertEqual(try JSONDecoder().decode(Brush.self, from: JSONSerialization.data(withJSONObject: o)), Brush.presets[1])
        XCTAssertEqual(Set(Brush.presets.map(\.id)).count, Brush.presets.count)
    }
    func testVersions() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProjectStore(root: root)
        var doc = AnimDocument.new(name: "One", width: 50, height: 50, fps: 12)
        doc.layers[0].mask = LayerMask()
        let art = doc.layers[0].exposures[0].drawing, mask = doc.layers[0].mask!.drawing
        let a: TileMap = [TileKey(x: 0, y: 0): Data([1])], b: TileMap = [TileKey(x: 0, y: 0): Data([2])]
        try store.save(doc, changed: [art: a, mask: b], codecTag: 0)
        XCTAssertEqual(try store.load(doc.id, codecTag: 0).tiles[mask], b, "masks load with the film")
        try store.saveFilm(try store.loadFilm(doc.id).film)
        let v = try store.saveVersion(of: doc.id, name: "First")
        try store.save(doc, changed: [art: b], codecTag: 0)
        XCTAssertEqual(try store.load(doc.id, codecTag: 0).tiles[art], b)
        let copy = try store.copyVersion(v, of: doc.id)
        XCTAssertEqual(try store.load(copy, codecTag: 0).tiles[art], a)
        XCTAssertEqual(store.films().count, 2)
        try store.restoreVersion(v.id, of: doc.id)
        XCTAssertEqual(try store.load(doc.id, codecTag: 0).tiles[art], a)
        XCTAssertEqual(store.versions(of: doc.id).map(\.name), ["Before going back", "First"])
        try store.restoreVersion(store.versions(of: doc.id)[0].id, of: doc.id)
        XCTAssertEqual(try store.load(doc.id, codecTag: 0).tiles[art], b, "going back can be undone")
        for _ in 0..<15 { try store.saveVersion(of: doc.id) }
        XCTAssertEqual(store.versions(of: doc.id).filter { $0.name == nil }.count, 12)
        XCTAssertEqual(store.versions(of: doc.id).filter { $0.name != nil }.count, 3, "named ones stay")
        try store.deleteFilm(doc.id)
        XCTAssertEqual(store.versions(of: doc.id).count, 0); XCTAssertEqual(store.films().count, 1)
    }
}

/// Soft-edged test pictures.
private func painted(_ w: Int, _ h: Int, _ color: (Double, Double) -> (Double, Double, Double, Double)) -> Bitmap {
    var b = Bitmap(width: w, height: h)
    for y in 0..<h { for x in 0..<w {
        var s = (0.0, 0.0, 0.0, 0.0)
        for (dx, dy) in [(0.25, 0.25), (0.75, 0.25), (0.25, 0.75), (0.75, 0.75)] {
            let c = color(Double(x) + dx, Double(y) + dy)
            s.0 += c.0 * c.3; s.1 += c.1 * c.3; s.2 += c.2 * c.3; s.3 += c.3
        }
        let i = (y * w + x) * 4
        b.px[i] = UInt8(s.0 * 63.75); b.px[i + 1] = UInt8(s.1 * 63.75); b.px[i + 2] = UInt8(s.2 * 63.75); b.px[i + 3] = UInt8(s.3 * 63.75)
    } }
    return b
}
private let clear = (0.0, 0.0, 0.0, 0.0)
private func toLine(_ x: Double, _ y: Double, _ a: (Double, Double), _ b: (Double, Double)) -> Double {
    let dx = b.0 - a.0, dy = b.1 - a.1, t = min(max(((x - a.0) * dx + (y - a.1) * dy) / (dx * dx + dy * dy), 0), 1)
    return hypot(x - a.0 - dx * t, y - a.1 - dy * t)
}
/// Overlap of two pictures' paint, 1 when they match.
private func overlap(_ a: Bitmap, _ b: Bitmap) -> Double {
    var both = 0.0, any = 0.0
    for i in stride(from: 3, to: a.px.count, by: 4) { both += Double(min(a.px[i], b.px[i])); any += Double(max(a.px[i], b.px[i])) }
    return both / max(any, 1)
}

final class InBetweenTests: XCTestCase {
    private func ball(_ x: Double, _ y: Double) -> Bitmap {
        painted(240, 160) { px, py in let d = hypot(px - x, py - y); return d < 16 ? (1, 0.5, 0.1, 1) : (d < 20 ? (0, 0, 0, 1) : clear) }
    }
    func testBallTravels() {
        let made = InBetween(from: ball(40, 40), to: ball(190, 110))!
        for (t, x, y) in [(0.0, 40.0, 40.0), (0.25, 77.5, 57.5), (0.5, 115, 75), (0.75, 152.5, 92.5), (1, 190, 110)] {
            let o = overlap(made.frame(t), ball(x, y))
            XCTAssertGreaterThan(o, 0.93, "at \(t)")
        }
    }
    func testTwoBallsKeepTheirColors() {
        func two(_ a: (Double, Double), _ b: (Double, Double)) -> Bitmap {
            painted(240, 160) { x, y in hypot(x - a.0, y - a.1) < 15 ? (1, 0, 0, 1) : (hypot(x - b.0, y - b.1) < 15 ? (0, 0, 1, 1) : clear) }
        }
        // They pass each other: nearest is not the right partner.
        let made = InBetween(from: two((40, 40), (100, 120)), to: two((100, 40), (40, 120)))!
        XCTAssertEqual(made.pairCount, 2)
        let m = made.frame(0.4)
        XCTAssertEqual(m.px[(40 * 240 + 64) * 4], 255); XCTAssertEqual(m.px[(40 * 240 + 64) * 4 + 2], 0)
        XCTAssertEqual(m.px[(120 * 240 + 76) * 4 + 2], 255)
    }
    func testBarTurnsInsteadOfShrinking() {
        func bar(_ degrees: Double) -> Bitmap {
            let r = degrees * .pi / 180
            return painted(200, 200) { x, y in
                let u = (x - 100) * cos(r) + (y - 100) * sin(r), v = -(x - 100) * sin(r) + (y - 100) * cos(r)
                return abs(u) < 60 && abs(v) < 9 ? (u > 0 ? (0.9, 0.2, 0.2, 1) : (0.2, 0.3, 0.9, 1)) : clear
            }
        }
        let made = InBetween(from: bar(0), to: bar(70))!
        XCTAssertGreaterThan(overlap(made.frame(0.49), bar(34.3)), 0.85)
        XCTAssertGreaterThan(overlap(made.frame(0.75), bar(52.5)), 0.85)
    }
    func testArmSwingsWhileBodyStays() {
        func figure(_ degrees: Double) -> Bitmap {
            let r = degrees * .pi / 180, hand = (100 + 62 * cos(r), 70 + 62 * sin(r))
            return painted(220, 200) { x, y in
                abs(x - 88) < 18 && abs(y - 110) < 56 ? (0.2, 0.5, 0.8, 1) : (toLine(x, y, (100, 70), hand) < 7 ? (0.95, 0.75, 0.6, 1) : clear)
            }
        }
        let made = InBetween(from: figure(20), to: figure(-25))!
        for (t, d) in [(0.3, 6.5), (0.5, -2.5), (0.8, -16.0)] {
            let o = overlap(made.frame(t), figure(d))
            XCTAssertGreaterThan(o, 0.86, "at \(t)")
        }
        let m = made.frame(0.45)
        XCTAssertGreaterThan(m.px[(150 * 220 + 88) * 4 + 3], 250, "the body has no holes")
        XCTAssertLessThan(m.px[(150 * 220 + 40) * 4 + 3], 5)
    }
    /// Line art, where an arm lying over other lines swings a long way.
    private func sketch(_ degrees: Double) -> Bitmap {
        let r = degrees * .pi / 180, s = (150.0, 130.0)
        func on(_ u: Double, _ v: Double) -> (Double, Double) { (s.0 - u * cos(r) - v * sin(r), s.1 + u * sin(r) - v * cos(r)) }
        let arm = [on(0, -9), on(80, -9), on(92, -18), on(104, 0), on(92, 18), on(80, 9), on(0, 9)]
        return painted(420, 320) { x, y in
            var d = abs(hypot((x - 190) / 45, (y - 170) / 70) - 1) * 50
            d = min(d, abs(hypot(x - 190, y - 70) - 32), abs(hypot(x - 180, y - 66) - 5), abs(hypot(x - 200, y - 66) - 5))
            for (a, b) in [((130.0, 190.0), (100.0, 215.0)), ((100, 215), (135, 225)), ((170, 238), (160, 290)), ((210, 238), (222, 290)), ((60, 165), (150, 180))] { d = min(d, toLine(x, y, a, b)) }
            for (a, b) in zip(arm, arm.dropFirst()) { d = min(d, toLine(x, y, a, b)) }
            return d < 1.8 ? (0, 0, 0, 1) : clear
        }
    }
    func testSketchedArmSwingsAllTheWay() {
        let a = sketch(-25), b = sketch(35), hand = { (d: Double) -> (Double, Double) in (150 - 100 * cos(d * .pi / 180), 130 + 100 * sin(d * .pi / 180)) }
        // By hand: pull the fist to where it belongs.
        let made = InBetween(from: a, to: b, guides: [.init(from: hand(-25), to: hand(35))], wide: true)!
        let p = made.moved(hand(-25)), h = hand(35)
        XCTAssertLessThan(hypot(p.x - h.0, p.y - h.1), 4)
        XCTAssertGreaterThan(made.travel, 60)
        for (t, d) in [(0.25, -10.0), (0.45, 2), (0.55, 8), (0.75, 20)] {
            let m = made.frame(t), c = hand(d)
            var near = 0
            for y in Int(c.1) - 26...Int(c.1) + 26 { for x in Int(c.0) - 26...Int(c.0) + 26 where m.px[(y * 420 + x) * 4 + 3] > 120 { near += 1 } }
            XCTAssertGreaterThan(near, 150, "the fist is on its way at \(t)")
        }
        // On its own.
        let q = InBetween(from: a, to: b, wide: true)!.moved(hand(-25))
        XCTAssertLessThan(hypot(q.x - h.0, q.y - h.1), 25, "\(q)")
    }
    func testLoneThingsSwapHalfway() {
        let a = painted(200, 120) { x, y in hypot(x - 50, y - 60) < 15 ? (1, 0, 0, 1) : clear }
        let b = painted(200, 120) { x, y in hypot(x - 60, y - 60) < 15 ? (1, 0, 0, 1) : (hypot(x - 160, y - 30) < 5 ? (0, 0, 0, 1) : clear) }
        let made = InBetween(from: a, to: b)!
        XCTAssertEqual(made.frame(0.4).px[(30 * 200 + 160) * 4 + 3], 0); XCTAssertEqual(made.frame(0.6).px[(30 * 200 + 160) * 4 + 3], 255)
        XCTAssertNil(InBetween(from: a, to: Bitmap(width: 200, height: 120)))
    }
    func testTimelinePlacement() {
        var l = AnimLayer(name: "L")
        let ids = (0..<3).map { _ in UUID() }
        l.exposures = [Exposure(drawing: UUID(), start: 0, length: 10), Exposure(drawing: UUID(), start: 10, length: 2)]
        var held = l
        held.insertBetweens(ids, after: 0, inHold: true, length: 2)
        XCTAssertEqual(held.exposures.map(\.start), [0, 2, 5, 7, 10]); XCTAssertEqual(held.exposures.map(\.length), [2, 3, 2, 3, 2])
        l.insertBetweens(ids, after: 0, inHold: false, length: 2)
        XCTAssertEqual(l.exposures.map(\.start), [0, 10, 12, 14, 16])
    }
    func testBitmapTiles() {
        let b = ball(200, 100), t = b.tiles(codec: RawCodec())
        XCTAssertEqual(Bitmap(t, width: 240, height: 160, codec: RawCodec()).px, b.px)
        let wide = painted(600, 300) { x, _ in x > 520 ? (0, 0, 0, 1) : clear }, w = wide.tiles(codec: RawCodec())
        XCTAssertEqual(Set(w.keys.map(\.x)), [2]); XCTAssertEqual(Bitmap(w, width: 600, height: 300, codec: RawCodec()).px, wide.px)
        let moved = b.placed(width: 100, height: 300, dx: -150, dy: 50)
        XCTAssertEqual(moved.px[(150 * 100 + 50) * 4 + 3], 255); XCTAssertEqual(moved.px[(20 * 100 + 50) * 4 + 3], 0)
    }
}

final class TraceTests: XCTestCase {
    /// Paints shapes back the simple way.
    private func render(_ art: VectorArt, _ w: Int, _ h: Int) -> Bitmap {
        painted(w, h) { x, y in
            for s in art.shapes.reversed() where s.isInside(x, y) { let c = s.fill!.color; return (c.r, c.g, c.b, 1) }
            return clear
        }
    }
    func testOutlinedBall() {
        let b = painted(120, 120) { x, y in let d = hypot(x - 60, y - 60); return d < 34 ? (1, 0.5, 0.1, 1) : (d < 40 ? (0, 0, 0, 1) : clear) }
        let art = Tracer.trace(b)
        XCTAssertEqual(art.shapes.count, 2, "one outline, one fill: soft edges make no extra shapes")
        XCTAssertLessThan(art.shapes.map(\.nodes.count).max()!, 14, "few points to edit")
        XCTAssertGreaterThan(overlap(render(art, 120, 120), b), 0.97)
        let c = art.shapes[1].fill!.color
        XCTAssertEqual(c.r, 1, accuracy: 0.02); XCTAssertEqual(c.g, 0.5, accuracy: 0.02)
    }
    func testRingKeepsItsHole() {
        let b = painted(120, 120) { x, y in let d = hypot(x - 60, y - 60); return d < 40 && d > 22 ? (0, 0.6, 0.3, 1) : clear }
        let art = Tracer.trace(b)
        XCTAssertEqual(art.shapes.count, 1)
        XCTAssertGreaterThan(overlap(render(art, 120, 120), b), 0.95)
        XCTAssertFalse(art.shapes[0].isInside(60.3, 60.2))
    }
    func testSquareStaysSquareAndNeighborsMeet() {
        let b = painted(100, 80) { x, y in y > 20 && y < 60 && x > 10 && x < 90 ? (x < 50 ? (1, 0, 0, 1) : (0, 0, 1, 1)) : clear }
        let art = Tracer.trace(b)
        XCTAssertEqual(art.shapes.count, 2)
        let r = render(art, 100, 80)
        XCTAssertGreaterThan(overlap(r, b), 0.96)
        for y in 25..<55 { for x in 45..<55 { XCTAssertGreaterThan(r.px[(y * 100 + x) * 4 + 3], 250, "no gap at \(x)") } }
        XCTAssertTrue(art.shapes[0].isInside(12, 22) || art.shapes[1].isInside(12, 22), "corners stay sharp")
    }
    func testThinLinesAndColorLimit() {
        let line = painted(120, 60) { x, y in toLine(x, y, (10, 15), (110, 45)) < 1.2 ? (0, 0, 0, 1) : clear }
        XCTAssertGreaterThan(overlap(render(Tracer.trace(line, .init(colors: 4, detail: 1)), 120, 60), line), 0.6)
        let bands = painted(120, 40) { x, _ in (Double(Int(x / 12)) / 10, 0.3, 0.5, 1) }
        XCTAssertLessThanOrEqual(Set(Tracer.trace(bands, .init(colors: 3, detail: 0.5)).shapes.map { $0.fill!.color }).count, 3)
        XCTAssertTrue(Tracer.trace(Bitmap(width: 50, height: 50)).shapes.isEmpty)
    }
}

final class AssetTests: XCTestCase {
    func testCharacterCanBeReusedTwice() {
        var doc = AnimDocument.new(name: "F", width: 400, height: 300, fps: 12)
        var rig = Rig(name: "Bob")
        let hip = Bone(name: "Hip", x: 100, y: 100, tipX: 100, tipY: 50), arm = Bone(name: "Arm", parent: hip.id, x: 100, y: 50, tipX: 140, tipY: 50)
        rig.add(hip); rig.add(arm)
        var pose = RigPose()
        pose[arm.id] = BonePose(rotation: 30)
        pose.pins = [arm.id]
        rig.keys = [RigKey(frame: 5, pose: pose)]
        doc.rigs = [rig]
        doc.layers[0].rig = rig.id
        doc.layers[0].rigBones = [arm.id]
        doc.layers[0].weights = [WeightDab(bone: arm.id, x: 120, y: 50, radius: 9, strength: 1)]
        doc.layers[0].exposures[0].start = 4
        doc.layers.append(AnimLayer(name: "Other"))
        let saved = doc.asset(.character, layer: doc.layers[0].id, frame: 0, name: "Bob")!
        XCTAssertEqual(saved.layers.count, 1); XCTAssertEqual(saved.layers[0].exposures[0].start, 0); XCTAssertEqual(saved.rigs![0].keys[0].frame, 1)
        var one = saved.renewed().document
        one.slide(dx: 50, dy: -10)
        doc.insert(one, above: 0, at: 8)
        doc.insert(saved.renewed().document, above: 0, at: 0)
        XCTAssertEqual(doc.layers.map(\.name), ["Layer 1", "Layer 1", "Layer 1", "Other"])
        XCTAssertEqual(Set(doc.layers.map(\.id)).count, 4); XCTAssertEqual(Set(doc.rigs!.map(\.id)).count, 3)
        XCTAssertEqual(Set(doc.rigs!.flatMap { $0.bones.map(\.id) }).count, 6)
        let r = doc.rigs![1], l = doc.layers[2]
        XCTAssertEqual(l.rig, r.id); XCTAssertEqual(l.rigBones, [r.bones[1].id]); XCTAssertEqual(l.weights![0].bone, r.bones[1].id); XCTAssertEqual(l.weights![0].x, 170)
        XCTAssertEqual(r.bones[1].parent, r.bones[0].id); XCTAssertEqual(r.bones[1].x, 150); XCTAssertEqual(r.bones[1].tipY, 40)
        XCTAssertEqual(r.keys[0].frame, 9); XCTAssertEqual(r.keys[0].pose[r.bones[1].id].rotation, 30); XCTAssertEqual(r.keys[0].pose.pins, [r.bones[1].id])
        XCTAssertEqual(l.exposures[0].start, 8)
    }
}
final class FigureTests: XCTestCase {
    func testOutlinedCharacterRaisesAnArm() {
        func guy(_ arm: Double, _ leg: Double, _ dx: Double) -> Bitmap {
            painted(300, 300) { x0, y in
                let x = x0 - dx
                func limb(_ a: (Double, Double), _ deg: Double, _ len: Double) -> Double { let r = deg * .pi / 180; return toLine(x, y, a, (a.0 + len * cos(r), a.1 + len * sin(r))) }
                let head = hypot(x - 150, y - 70) - 32, body = toLine(x, y, (150, 125), (150, 175)) - 24
                let a1 = limb((165, 118), arm, 60) - 9, a2 = limb((135, 118), 150, 55) - 9, l1 = limb((160, 190), 90 - leg, 65) - 10, l2 = limb((140, 190), 90 + leg, 65) - 10
                if hypot(x - 160, y - 64) < 4 || hypot(x - 140, y - 64) < 4 { return (0, 0, 0, 1) }
                let d = min(head, body, a1, a2, l1, l2)
                if d > 0 { return clear }; if d > -3.5 { return (0.1, 0.1, 0.15, 1) }
                return head < -3 ? (1, 0.8, 0.65, 1) : (body < -3 ? (0.8, 0.2, 0.2, 1) : (min(a1, a2) < -3 ? (1, 0.8, 0.65, 1) : (0.2, 0.3, 0.7, 1)))
            }
        }
        let made = InBetween(from: guy(40, 8, 0), to: guy(-35, 28, 25))!
        for (t, arm, leg, x) in [(0.25, 21.25, 13.0, 6.25), (0.49, 3.25, 17.8, 12.25), (0.51, 1.75, 18.2, 12.75), (0.75, -16.25, 23.0, 18.75)] {
            XCTAssertGreaterThan(overlap(made.frame(t), guy(arm, leg, x)), 0.77, "at \(t)")
        }
        let art = Tracer.trace(guy(40, 8, 0))
        XCTAssertEqual(art.shapes.count, 9, "outline, head, eyes, body and limbs")
    }
}

extension TraceTests {
    func testCirclesAreTrueToAFractionOfAPixel() {
        for r in [4.0, 10, 40, 150] {
            for d in [0.2, 0.6, 1.0] {
                let b = painted(400, 400) { x, y in hypot(x - 200, y - 200) < r ? (1, 0, 0, 1) : clear }
                let s = Tracer.trace(b, .init(colors: 6, detail: d)).shapes[0]
                let rs = s.flattened().map { hypot($0.x - 200, $0.y - 200) }
                XCTAssertEqual(rs.reduce(0, +) / Double(rs.count), r, accuracy: d < 0.5 ? 0.25 : 0.2)
                XCTAssertLessThan(s.nodes.count, 26, "few points")
            }
        }
    }
}

final class QuickShapeTests: XCTestCase {
    private typealias P = QuickShape.P
    /// Shaky handwriting: a slow wander plus a little noise.
    private func rough(_ p: [P], _ seed: UInt64, _ amount: Double) -> [P] {
        var rng = SplitMix64(state: seed)
        let a = rng.signed() * 3, b = rng.signed() * 3
        return p.enumerated().map { i, q in
            let t = Double(i) / Double(p.count) * 6.3
            return P(x: q.x + amount * (sin(t * 2 + a) + rng.signed() * 0.35), y: q.y + amount * (cos(t * 3 + b) + rng.signed() * 0.35))
        }
    }
    private func walk(_ c: [P], closed: Bool, over: Double = 0) -> [P] {
        let c = closed ? c + [c[0]] : c
        var out: [P] = []
        for (a, b) in zip(c, c.dropFirst()) { for i in 0..<30 { let t = Double(i) / 30; out.append(P(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)) } }
        out.append(c.last!)
        if over < 0 { out.removeLast(Int(-over)) }
        return out
    }
    private func oval(_ rx: Double, _ ry: Double, _ turn: Double, from: Double = 0, sweep: Double = 2 * .pi) -> [P] {
        (0...100).map { let t = from + sweep * Double($0) / 100, x = rx * cos(t), y = ry * sin(t); return P(x: 300 + x * cos(turn) - y * sin(turn), y: 300 + x * sin(turn) + y * cos(turn)) }
    }
    private func name(_ p: [P]) -> String { QuickShape.recognize(p, size: 30)?.name ?? "nothing" }

    func testRoughShapesAreRecognized() {
        var wrong: [String] = []
        func expect(_ want: [String], _ p: [P], _ what: String) { for s in 1...12 { let n = name(rough(p, UInt64(s), 3.2)); if !want.contains(n) { wrong.append("\(what) #\(s): \(n)") } } }
        expect(["Line"], walk([P(x: 100, y: 100), P(x: 400, y: 180)], closed: false), "line")
        expect(["Circle"], oval(110, 110, 0, from: 1), "circle")
        expect(["Circle"], oval(110, 110, 0, from: 1, sweep: 5.8), "circle not quite closed")
        expect(["Circle", "Ellipse"], oval(110, 110, 0, from: 1, sweep: 6.7), "circle overlapping")
        expect(["Ellipse"], oval(160, 80, 0.5), "ellipse")
        expect(["Triangle"], walk([P(x: 300, y: 120), P(x: 420, y: 340), P(x: 170, y: 330)], closed: true), "triangle")
        expect(["Rectangle", "Square"], walk([P(x: 150, y: 150), P(x: 420, y: 155), P(x: 415, y: 320), P(x: 148, y: 316)], closed: true), "rectangle")
        expect(["Rectangle"], walk([P(x: 150, y: 150), P(x: 420, y: 155), P(x: 415, y: 320), P(x: 148, y: 316)], closed: true, over: -4), "rectangle with a gap")
        expect(["Arc"], oval(150, 150, 0, from: 3.4, sweep: 2.2), "arc")
        expect(["Arc"], oval(150, 150, 0, from: 3.2, sweep: 3.0), "deep arc")
        expect(["Straight Edges"], walk([P(x: 100, y: 300), P(x: 220, y: 120), P(x: 340, y: 300), P(x: 460, y: 120)], closed: false), "zigzag")
        XCTAssertTrue(wrong.isEmpty, wrong.joined(separator: "; "))
    }

    func testShapesLandWhereTheyWereDrawn() {
        guard case .ellipse(let c, let rx, let ry, let a)? = QuickShape.recognize(rough(oval(160, 80, 0.5), 3, 2), size: 30)?.figure else { return XCTFail() }
        XCTAssertEqual(c.x, 300, accuracy: 4); XCTAssertEqual(c.y, 300, accuracy: 4); XCTAssertEqual(rx, 160, accuracy: 6); XCTAssertEqual(ry, 80, accuracy: 6); XCTAssertEqual(a, 0.5, accuracy: 0.05)
        guard case .polygon(let p)? = QuickShape.recognize(rough(walk([P(x: 150, y: 150), P(x: 420, y: 155), P(x: 415, y: 320), P(x: 148, y: 316)], closed: true), 5, 2), size: 30)?.figure else { return XCTFail() }
        XCTAssertEqual(p[0].y, p[1].y, accuracy: 1e-6, "level"); XCTAssertEqual(p[0].x, 149, accuracy: 6); XCTAssertEqual(p[2].x, 418, accuracy: 6); XCTAssertEqual(p[2].y, 318, accuracy: 6)
        // An arc passes through its ends and its highest point.
        let arc = QuickShape(figure: .arc(P(x: 0, y: 0), P(x: 100, y: 0), bow: 20)).runs[0]
        XCTAssertEqual(arc[0].x, 0, accuracy: 1e-6); XCTAssertEqual(arc[64].x, 100, accuracy: 1e-6); XCTAssertEqual(abs(arc[32].y), 20, accuracy: 1e-6); XCTAssertEqual(arc[32].x, 50, accuracy: 1e-6)
    }

    func testScribblesAreLeftAlone() {
        var rng = SplitMix64(state: 9)
        var p = [P(x: 200, y: 200)]
        for _ in 0..<60 { p.append(P(x: 200 + rng.signed() * 120, y: 200 + rng.signed() * 120)) }
        XCTAssertNil(QuickShape.recognize(p, size: 30))
        XCTAssertNil(QuickShape.recognize([P(x: 0, y: 0), P(x: 4, y: 3)], size: 30))
        XCTAssertNil(QuickShape.recognize(oval(6, 6, 0), size: 30), "too small to mean anything")
        // The letter S bows both ways.
        let s = (0...60).map { P(x: 200 + 60 * sin(Double($0) / 60 * 2 * .pi), y: 100 + Double($0) * 4) }
        XCTAssertNotEqual(name(s), "Arc")
    }

    func testDraggingAndEvening() {
        let e = QuickShape(figure: .ellipse(center: P(x: 100, y: 100), rx: 50, ry: 20, angle: 0))
        guard case .ellipse(_, let rx, let ry, let a) = e.dragged(from: P(x: 150, y: 100), to: P(x: 200, y: 102)).figure else { return XCTFail() }
        XCTAssertEqual(rx, 100, accuracy: 0.1); XCTAssertEqual(ry, 40, accuracy: 0.1); XCTAssertEqual(a, 0, "a small slip doesn't tip it")
        XCTAssertEqual(e.even.name, "Circle")
        let r = QuickShape(figure: .polygon([P(x: 0, y: 0), P(x: 100, y: 0), P(x: 100, y: 60), P(x: 0, y: 60)]))
        XCTAssertEqual(r.name, "Rectangle"); XCTAssertEqual(r.even.name, "Square")
        guard case .polygon(let q) = r.even.figure else { return XCTFail() }
        XCTAssertEqual(q[0].y, q[1].y, accuracy: 1e-6)
        guard case .polygon(let t) = QuickShape(figure: .polygon([P(x: 50, y: 0), P(x: 110, y: 90), P(x: 0, y: 95)])).even.figure else { return XCTFail() }
        XCTAssertEqual(t[1].y, t[2].y, accuracy: 1e-6, "sits flat")
        guard case .line(_, let end) = QuickShape(figure: .line(P(x: 0, y: 0), P(x: 100, y: 8))).even.figure else { return XCTFail() }
        XCTAssertEqual(end.y, 0, accuracy: 1e-9)
        // The vector version follows the painted one.
        let shape = QuickShape(figure: .ellipse(center: P(x: 100, y: 100), rx: 50, ry: 20, angle: 0.4))
        for p in shape.runs[0] { XCTAssertLessThan(shape.shape.nearest(p.x, p.y)!.distance, 0.4) }
        XCTAssertGreaterThan(shape.stamps(brush: Brush.presets[2], pressure: 0.8).count, 40)
    }
}

final class CameraTests: XCTestCase {
    private func film() -> (AnimDocument, UUID) {
        var d = AnimDocument.new(name: "C", width: 1000, height: 600, fps: 24)
        d.layers[0].exposures[0].length = 48
        var one = Camera(width: 500, height: 300), two = Camera(width: 500, height: 300)
        one.motion.set(Pose(x: -100), at: 0)
        two.motion.set(Pose(x: 200, scaleX: 4, scaleY: 4), at: 0)
        d.camera = one
        let extra = ExtraCamera(name: "Close-up", camera: two)
        d.moreCameras = [extra]
        return (d, extra.id)
    }
    func testCutsAndGlides() {
        var (d, two) = film()
        XCTAssertNil(d.liveCamera(at: 40)); XCTAssertEqual(d.viewPose(at: 40)!.x, -100)
        d.cut(to: two, at: 12)
        d.cut(to: nil, at: 24, glide: 9)
        XCTAssertEqual(d.viewPose(at: 11)!.x, -100); XCTAssertEqual(d.viewPose(at: 12)!.x, 200)
        XCTAssertEqual(d.viewPose(at: 28)!.x, 50, accuracy: 0.01, "half way"); XCTAssertEqual(d.viewPose(at: 28)!.scaleX, 2, accuracy: 0.01)
        XCTAssertEqual(d.viewPose(at: 33)!.x, -100)
        XCTAssertEqual(d.cameraSpans(nil), [FrameRange(first: 0, last: 11), FrameRange(first: 24, last: 47)]); XCTAssertEqual(d.cameraSpans(two), [FrameRange(first: 12, last: 23)])
        XCTAssertEqual(d.cameraTravel(at: 12).x, 0, accuracy: 1e-9, "a cut is not movement")
        XCTAssertNotEqual(d.cameraTravel(at: 28).x, 0)
        d.cut(to: nil, at: 12)
        XCTAssertNil(d.cameraCuts, "switching back leaves nothing to switch")
    }
    func testRemovingCameras() throws {
        var (d, two) = film()
        d.cut(to: two, at: 12)
        var e = d
        e.removeCamera(two)
        XCTAssertNil(e.moreCameras); XCTAssertNil(e.cameraCuts); XCTAssertNotNil(e.camera)
        d.cut(to: nil, at: 24)
        d.removeCamera(nil)
        XCTAssertEqual(d.camera?.motion.keys.first?.pose.x, 200, "the next camera takes over"); XCTAssertNil(d.liveCamera(at: 30))
        d.removeCamera(nil)
        XCTAssertNil(d.viewMatrix(at: 0))
        let back = try JSONDecoder().decode(AnimDocument.self, from: JSONEncoder().encode(film().0))
        XCTAssertEqual(back.moreCameras?.count, 1)
    }
}

final class HoldTests: XCTestCase {
    func testLengtheningFillsEmptySpaceFirst() {
        var l = AnimLayer(name: "L")
        l.exposures = [Exposure(drawing: UUID(), start: 0, length: 2), Exposure(drawing: UUID(), start: 28, length: 18)]
        let id = l.exposures[0].id
        l.setLength(of: id, to: 20)
        XCTAssertEqual(l.exposures.map(\.start), [0, 28], "there was room")
        l.setLength(of: id, to: 30)
        XCTAssertEqual(l.exposures.map(\.start), [0, 30], "it pushes only as far as it has to")
        l.setLength(of: id, to: 25)
        XCTAssertEqual(l.exposures.map(\.start), [0, 25], "neighbors stay together")
        l.exposures[1].start = 40
        l.setLength(of: id, to: 3)
        XCTAssertEqual(l.exposures.map(\.start), [0, 40], "drawings further on stay where they are")
    }
}

final class CarryTests: XCTestCase {
    private let w = 640, h = 360
    private typealias P = Carry.P
    /// Paints wherever `f` gives a color, with soft edges.
    private func paint(_ f: (Double, Double) -> (UInt8, UInt8, UInt8)?) -> Bitmap {
        var b = Bitmap(width: w, height: h)
        for y in 0..<h { for x in 0..<w {
            var sum = (0, 0, 0, 0)
            for j in 0..<2 { for i in 0..<2 { if let c = f(Double(x) + 0.25 + Double(i) / 2, Double(y) + 0.25 + Double(j) / 2) { sum.0 += Int(c.0); sum.1 += Int(c.1); sum.2 += Int(c.2); sum.3 += 255 } } }
            let k = (y * w + x) * 4
            b.px[k] = UInt8(sum.0 / 4); b.px[k + 1] = UInt8(sum.1 / 4); b.px[k + 2] = UInt8(sum.2 / 4); b.px[k + 3] = UInt8(sum.3 / 4)
        } }
        return b
    }
    /// Back from the page to a unit ball that was squashed by `sx`, `sy`, tilted, and turned inside its outline.
    private func ball(_ x: Double, _ y: Double, _ r: Double = 40, sx: Double = 1, sy: Double = 1, tilt: Double = 0) -> (Double, Double) -> P {
        { px, py in
            let dx = px - x, dy = py - y, u = (cos(tilt) * dx + sin(tilt) * dy) / (r * sx), v = (-sin(tilt) * dx + cos(tilt) * dy) / (r * sy)
            return (cos(tilt) * u - sin(tilt) * v, sin(tilt) * u + cos(tilt) * v)
        }
    }
    private func body(_ f: @escaping (Double, Double) -> P, line: Bool = false) -> Bitmap {
        paint { let p = f($0, $1), d = hypot(p.x, p.y); return d > 1 ? nil : (d > 0.88 ? (20, 20, 30) : (line ? nil : (230, 140, 60))) }
    }
    /// A stripe and a dot, so every angle looks different.
    private func marks(_ f: @escaping (Double, Double) -> P, turn: Double = 0) -> Bitmap {
        paint {
            let p = f($0, $1)
            let x: Double = cos(turn) * p.x + sin(turn) * p.y
            let y: Double = -sin(turn) * p.x + cos(turn) * p.y
            if abs(y) < 0.14, abs(x) < 0.7 { return (60, 90, 220) }
            return hypot(x - 0.35, y - 0.45) < 0.14 ? (240, 250, 240) : nil
        }
    }
    /// Shared paint as a share of all of it.
    private func match(_ a: Bitmap, _ b: Bitmap) -> Double {
        var both = 0.0, any = 0.0
        for i in stride(from: 3, to: a.px.count, by: 4) { both += Double(min(a.px[i], b.px[i])); any += Double(max(a.px[i], b.px[i])) }
        return any == 0 ? 1 : both / any
    }
    private func carry(_ details: Bitmap, _ bases: [Bitmap], turning: Carry.Turning = .automatic, spin: Double = 0, meeting: Bitmap? = nil) -> (made: [Int: Bitmap], lost: [Int]) {
        var out: [Int: Bitmap] = [:]
        let lost = Carry.run(Carry.Job(details: details, base: bases[0], times: bases.indices.map(Double.init), turning: turning, spin: spin, meeting: meeting), load: { bases[$0] }, made: { out[$0] = $1 })
        return (out, lost)
    }

    func testDetailsFollowABouncingBall() {
        let places = [ball(80, 80), ball(160, 170, sx: 0.9, sy: 1.15, tilt: 0.4), ball(240, 300, sx: 1.35, sy: 0.7), ball(330, 180, sx: 0.88, sy: 1.18, tilt: -0.5), ball(420, 90, 46), ball(560, 200, 24)]
        let (made, lost) = carry(marks(places[0]), places.map { body($0) })
        XCTAssertEqual(lost, [])
        for i in 1..<places.count { XCTAssertGreaterThan(match(made[i]!, marks(places[i])), 0.86, "drawing \(i)") }
        // An unfilled ball works as well as a painted one.
        let lines = carry(marks(places[0]), places.map { body($0, line: true) }).made
        for i in 1..<places.count { XCTAssertGreaterThan(match(lines[i]!, marks(places[i])), 0.84, "outline \(i)") }
        XCTAssertTrue(Carry.isFilled(body(places[0]), near: nil)); XCTAssertFalse(Carry.isFilled(body(places[0], line: true), near: marks(places[0])))
    }

    func testStartingFromASquashedDrawing() {
        let places = [ball(240, 300, sx: 1.35, sy: 0.7), ball(330, 180, sx: 0.88, sy: 1.18, tilt: -0.5), ball(420, 90)]
        let (made, _) = carry(marks(places[0]), places.map { body($0) })
        for i in 1...2 { XCTAssertGreaterThan(match(made[i]!, marks(places[i])), 0.85, "drawing \(i)") }
    }

    func testRollingSpinningAndMeeting() {
        let places = (0..<6).map { ball(80 + Double($0) * 60, 200) }, bases = places.map { body($0) }, first = marks(places[0])
        let rolled = carry(first, bases, turning: .roll).made
        for i in 1..<6 { XCTAssertGreaterThan(match(rolled[i]!, marks(places[i], turn: Double(i) * 1.5)), 0.84, "rolled \(i)") }
        let spun = carry(first, bases, turning: .spin, spin: -0.4).made
        for i in 1..<6 { XCTAssertGreaterThan(match(spun[i]!, marks(places[i], turn: Double(i) * -0.4)), 0.84, "spun \(i)") }
        // Hand-turned details on the last drawing set the turning of the ones between, and are left alone.
        let met = carry(first, bases, meeting: marks(places[5], turn: 2)).made
        XCTAssertNil(met[5])
        for i in 1..<5 { XCTAssertGreaterThan(match(met[i]!, marks(places[i], turn: Double(i) * 0.4)), 0.8, "met \(i)") }
        // Unrelated details at the end don't cause a random spin.
        let other = carry(first, bases, meeting: paint { hypot($0 - 380, $1 - 178) < 7 ? (0, 200, 0) : nil }).made
        XCTAssertGreaterThan(match(other[2]!, marks(places[2])), 0.84)
        // Rolling while squashed keeps the marks inside the outline.
        let flat = ball(140, 200, sx: 1.4, sy: 0.7), squashed = carry(first, [bases[0], body(flat)], turning: .roll).made[1]!
        XCTAssertGreaterThan(match(squashed, marks(flat, turn: 1.5)), 0.8)
    }

    func testLongThingsTurn() {
        // A bar with a mark near one end, turning a little more each time.
        func bar(_ x: Double, _ y: Double, _ a: Double) -> (Double, Double) -> P {
            { px, py in
                let u: Double = cos(a) * (px - x) + sin(a) * (py - y)
                let v: Double = -sin(a) * (px - x) + cos(a) * (py - y)
                return (u, v)
            }
        }
        func base(_ f: @escaping (Double, Double) -> P) -> Bitmap { paint { let p = f($0, $1); return abs(p.x) < 70 && abs(p.y) < 18 ? (90, 160, 90) : nil } }
        func mark(_ f: @escaping (Double, Double) -> P) -> Bitmap { paint { let p = f($0, $1); return abs(p.x - 45) < 12 && abs(p.y) < 8 ? (20, 20, 20) : nil } }
        let places = (0..<7).map { bar(150 + Double($0) * 40, 180, Double($0) * 0.35) }
        let (made, lost) = carry(mark(places[0]), places.map(base))
        XCTAssertEqual(lost, [])
        for i in 1..<7 { XCTAssertGreaterThan(match(made[i]!, mark(places[i])), 0.75, "bar \(i)") }
    }

    func testMarkingsShowTurning() {
        // A ball with a painted patch really turns, and the details turn with it.
        let places = (0..<6).map { ball(100 + Double($0) * 50, 180, 50) }
        func patched(_ i: Int) -> Bitmap { let f = places[i], a = Double(i) * 0.3; return paint {
            let p = f($0, $1)
            let x: Double = cos(a) * p.x + sin(a) * p.y
            let y: Double = -sin(a) * p.x + cos(a) * p.y
            if hypot(p.x, p.y) > 1 { return nil }
            return hypot(x + 0.4, y + 0.3) < 0.35 ? (250, 250, 250) : (200, 60, 60)
        } }
        let made = carry(marks(places[0]), (0..<6).map(patched)).made
        for i in 1..<6 { XCTAssertGreaterThan(match(made[i]!, marks(places[i], turn: Double(i) * 0.3)), 0.75, "patch \(i)") }
    }

    func testAnArmThatBends() {
        // A body with an arm that swings; a band on the wrist goes along.
        func figure(_ a: Double, band: Bool, badge: Bool = false) -> Bitmap {
            let ex = 300 + 110 * cos(a), ey = 150 + 110 * sin(a)
            return paint { x, y in
                let along: Double = (x - 300) * (ex - 300) + (y - 150) * (ey - 150)
                let t: Double = min(max(along / 12100, 0), 1)
                let d: Double = hypot(x - 300 - (ex - 300) * t, y - 150 - (ey - 150) * t)
                if badge { return abs(x - 262) < 16 && abs(y - 215) < 9 ? (250, 250, 250) : nil }
                if band { return d < 11 && t > 0.72 && t < 0.86 ? (250, 200, 0) : nil }
                return hypot((x - 270) / 1, (y - 200) / 1.8) < 45 || d < 13 ? (70, 110, 190) : nil
            }
        }
        let angles = [0.0, -0.18, -0.36, -0.54, -0.72], made = carry(figure(0, band: true), angles.map { figure($0, band: false) }).made
        for i in 1..<5 { XCTAssertGreaterThan(match(made[i]!, figure(angles[i], band: true)), 0.7, "arm \(i)") }
        // What's on the chest stays on the chest.
        let chest = figure(0, band: false, badge: true), still = carry(chest, angles.map { figure($0, band: false) }).made
        for i in 1..<5 { XCTAssertGreaterThan(match(still[i]!, chest), 0.72, "chest \(i)") }
    }

    func testTheRightThingIsFollowed() {
        // Another ball, a blank drawing, and nothing at all.
        let a = [ball(80, 100), ball(150, 120), ball(220, 140), ball(290, 160)], other = ball(500, 260, 60)
        func both(_ i: Int) -> Bitmap { let f = a[i]; return paint { let p = f($0, $1), q = other($0, $1); if hypot(p.x, p.y) < 1 { return (230, 140, 60) }; return hypot(q.x, q.y) < 1 ? (60, 60, 200) : nil } }
        var bases = (0..<4).map(both)
        bases[2] = Bitmap(width: w, height: h)
        let (made, lost) = carry(marks(a[0]), bases)
        XCTAssertEqual(lost, [2]); XCTAssertNil(made[2])
        XCTAssertGreaterThan(match(made[3]!, marks(a[3])), 0.85)
        XCTAssertEqual(carry(Bitmap(width: w, height: h), bases).lost, [1, 2, 3])
    }

    func testPlansAndPlacing() {
        var base = AnimLayer(name: "Ball"), top = AnimLayer(name: "Details")
        let d = (0..<6).map { _ in UUID() }
        base.exposures = d.enumerated().map { Exposure(drawing: $1, start: $0 * 2, length: 2) }
        let own = UUID(), mine = UUID()
        top.exposures = [Exposure(drawing: own, start: 0, length: 12)]
        let all = top.carryPlan(over: base, at: 1, forward: true, limit: nil) { _ in true }!
        XCTAssertEqual(all.stops.map(\.start), [2, 4, 6, 8, 10]); XCTAssertNil(all.meeting)
        XCTAssertEqual(top.carryPlan(over: base, at: 1, forward: true, limit: 2) { _ in true }!.stops.count, 2)
        let new = all.stops.map { (drawing: UUID(), start: $0.start, end: $0.end, mark: 7) }
        top.place(new, around: all.from, at: 1)
        XCTAssertEqual(top.exposures.map(\.start), [0, 2, 4, 6, 8, 10]); XCTAssertEqual(top.exposures[0].length, 2); XCTAssertEqual(top.carried?.count, 5)
        // Fix one by hand, then carry on from the start: it meets that one and leaves it.
        top.exposures[3].drawing = mine
        let isMine: (Exposure) -> Bool = { $0.drawing == mine || $0.drawing == own }
        let part = top.carryPlan(over: base, at: 0, forward: true, limit: nil, isMine: isMine)!
        XCTAssertEqual(part.meeting, mine); XCTAssertEqual(part.made.map(\.start), [2, 4]); XCTAssertEqual(part.stops.last?.start, 6)
        // And on from the fixed one.
        let on = top.carryPlan(over: base, at: 6, forward: true, limit: nil, isMine: isMine)!
        XCTAssertEqual(on.stops.map(\.start), [8, 10])
        let back = top.carryPlan(over: base, at: 6, forward: false, limit: nil, isMine: isMine)!
        XCTAssertEqual(back.made.map(\.start), [4, 2]); XCTAssertEqual(back.meeting, own)
        top.place(on.stops.map { (drawing: UUID(), start: $0.start, end: $0.end, mark: 1) }, around: on.from, at: 6)
        XCTAssertEqual(top.exposures.map(\.start), [0, 2, 4, 6, 8, 10]); XCTAssertEqual(top.exposures[3].drawing, mine)
        let map: TileMap = [TileKey(x: 0, y: 0): Data([1, 2, 3]), TileKey(x: 1, y: 0): Data([4])]
        var other = map; other[TileKey(x: 1, y: 0)] = Data([5])
        XCTAssertEqual(map.mark, map.mark); XCTAssertNotEqual(map.mark, other.mark)
    }
}

final class ColorAndBackupTests: XCTestCase {
    func testRecoloring() {
        let red = RGBA(r: 0.8, g: 0.2, b: 0.1), blue = RGBA(r: 0.1, g: 0.3, b: 0.9), ink = RGBA(r: 0.05, g: 0.05, b: 0.1)
        // A red disc with a soft outer edge and an ink ring blended into it.
        func disc(_ c: RGBA) -> Bitmap {
            var b = Bitmap(width: 300, height: 280)
            for y in 0..<280 { for x in 0..<300 {
                let d: Double = hypot(Double(x) - 150, Double(y) - 140), a: Double = min(max(100.5 - d, 0), 1)
                let k: Double = min(max(d - 79.5, 0), 1) * min(max(92.5 - d, 0), 1)
                func mix(_ p: Double, _ q: Double) -> Double { p * (1 - k) + q * k }
                let parts: [Double] = [mix(c.r, ink.r), mix(c.g, ink.g), mix(c.b, ink.b), 1]
                for (n, v) in parts.enumerated() { b.px[(y * 300 + x) * 4 + n] = UInt8((v * a * 255).rounded()) }
            } }
            return b
        }
        let codec = RawCodec(), before = disc(red).tiles(codec: codec)
        let after = Bitmap(Recolor.apply(before, width: 300, height: 280, codec: codec, from: red, to: blue)!, width: 300, height: 280, codec: codec), want = disc(blue)
        var worst = 0
        for i in want.px.indices { worst = max(worst, abs(Int(after.px[i]) - Int(want.px[i]))) }
        XCTAssertLessThanOrEqual(worst, 6, "edges and blends change too")
        XCTAssertNil(Recolor.apply(before, width: 300, height: 280, codec: codec, from: blue, to: red))
        var art = VectorArt()
        art.shapes = [VShape(nodes: [VNode(x: 0, y: 0), VNode(x: 5, y: 5)], stroke: red), VShape(nodes: [VNode(x: 0, y: 0)], stroke: ink)]
        let new = Recolor.apply(art, from: red, to: blue)
        XCTAssertEqual(new?.shapes[0].stroke, blue); XCTAssertEqual(new?.shapes[1].stroke, ink); XCTAssertNil(Recolor.apply(art, from: blue, to: red))
        var doc = AnimDocument.new(name: "C", width: 10, height: 10, fps: 12)
        let old = doc.layers[0].exposures[0].drawing, fresh = UUID()
        doc.palette = [LinkedColor(name: "Skin", color: red)]
        doc.replaceDrawings([old: fresh])
        XCTAssertEqual(doc.drawingIDs, [fresh])
        XCTAssertEqual(try JSONDecoder().decode(AnimDocument.self, from: JSONEncoder().encode(doc)).palette, doc.palette)
    }

    func testGuidesStayOutOfTheFilm() {
        var doc = AnimDocument.new(name: "G", width: 10, height: 10, fps: 12)
        var video = AnimLayer(name: "Clip")
        video.kind = .video
        video.isGuide = true
        video.exposures = [Exposure(drawing: UUID(), start: 0, length: 90)]
        doc.layers.insert(video, at: 0)
        XCTAssertEqual(doc.frameCount, 90); XCTAssertEqual(doc.filmFrames, 2); XCTAssertEqual(doc.withoutGuides.layers.count, 1)
        XCTAssertEqual(doc.coloredDrawings.count, 1)
    }

    func testBackupAndRestore() throws {
        let fm = FileManager.default, base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: base) }
        let store = ProjectStore(root: base.appendingPathComponent("a")), other = ProjectStore(root: base.appendingPathComponent("b"))
        let shelf = ProjectStore(root: base.appendingPathComponent("shelf")), shelf2 = ProjectStore(root: base.appendingPathComponent("shelf2"))
        let doc = AnimDocument.new(name: "Ball", width: 300, height: 200, fps: 12), id = doc.layers[0].exposures[0].drawing
        let paint = Data((0..<256 * 200 * 4).map { UInt8($0 % 251) })
        try store.save(doc, changed: [id: [TileKey(x: 0, y: 0): paint]], codecTag: 0)
        try store.saveFilm(Film(doc))
        try shelf.save(AnimDocument.new(name: "Prop", width: 10, height: 10, fps: 12), changed: [:], codecTag: 0)
        let file = base.appendingPathComponent("x.animatrixbackup")
        var last = 0.0
        try store.backUp([doc.id], library: shelf, to: file, progress: { last = $0 })
        XCTAssertEqual(last, 1)
        let first = try other.restore(file, library: shelf2)
        XCTAssertEqual(first, ProjectStore.Restored(films: ["Ball"], assets: 1))
        XCTAssertEqual(try other.load(doc.id, codecTag: 0).tiles[id]?[TileKey(x: 0, y: 0)], paint)
        // Again, beside the one that's there.
        XCTAssertEqual(try other.restore(file, library: shelf2), ProjectStore.Restored(films: ["Ball (from backup)"], assets: 0))
        XCTAssertEqual(Set(other.films().map(\.name)), ["Ball", "Ball (from backup)"])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: other.root.path).filter { $0.hasPrefix("Restoring") }, [])
        // Cut short, changed, and something else entirely.
        let whole = try Data(contentsOf: file)
        for bad in [whole.prefix(whole.count / 2), whole.dropLast(5), Data("hello there, not a backup".utf8)] {
            try Data(bad).write(to: file)
            XCTAssertThrowsError(try other.restore(file))
        }
        var flipped = whole
        flipped[whole.count - 3000] ^= 1
        try flipped.write(to: file)
        XCTAssertThrowsError(try other.restore(file))
        XCTAssertEqual(other.films().count, 2)
        // A path that tries to leave its folder.
        func le(_ n: Int, _ c: Int) -> Data { Data((0..<c).map { UInt8(n >> (8 * $0) & 255) }) }
        let name = Data("films/../../evil".utf8)
        try (Data("ANIMATRIX BACKUP 1\n".utf8) + Data([1]) + le(name.count, 4) + name + le(1, 8) + Data([65]) + le(66 << 16 | 66, 4) + Data([0]) + le(1, 4)).write(to: file)
        XCTAssertThrowsError(try other.restore(file))
        XCTAssertFalse(fm.fileExists(atPath: base.appendingPathComponent("evil").path))
    }
}

final class EdgeTests: XCTestCase {
    private func layer() -> AnimLayer {
        var l = AnimLayer(name: "L")
        l.exposures = [(0, 4), (4, 4), (8, 6), (20, 4)].map { Exposure(drawing: UUID(), start: $0.0, length: $0.1) }
        return l
    }
    private func spans(_ l: AnimLayer) -> [[Int]] { l.exposures.map { [$0.start, $0.end] } }

    func testHoldingLeavesOthersAlone() {
        var l = layer(), id = l.exposures[1].id
        l.dragEnd(of: id, to: 12, keepsOthers: true)
        XCTAssertEqual(spans(l), [[0, 4], [4, 8], [8, 14], [20, 24]], "stops at the next drawing")
        l.dragEnd(of: id, to: 6, keepsOthers: true)
        XCTAssertEqual(spans(l), [[0, 4], [4, 6], [8, 14], [20, 24]], "leaves a gap")
        l.dragStart(of: id, to: 1, keepsOthers: true)
        XCTAssertEqual(spans(l)[1], [4, 6])
        l.dragStart(of: id, to: 5, keepsOthers: true)
        XCTAssertEqual(spans(l), [[0, 4], [5, 6], [8, 14], [20, 24]])
        l.dragStart(of: id, to: 30, keepsOthers: true)
        XCTAssertEqual(spans(l)[1], [5, 6], "never less than a frame")
        id = l.exposures[3].id
        l.dragEnd(of: id, to: 90, keepsOthers: true); l.dragStart(of: id, to: 15, keepsOthers: true)
        XCTAssertEqual(spans(l)[3], [15, 90])
    }
    func testDraggingAtOnceKeepsThemAttached() {
        var l = layer(), id = l.exposures[1].id
        l.dragEnd(of: id, to: 10, keepsOthers: false)
        XCTAssertEqual(spans(l), [[0, 4], [4, 10], [10, 16], [22, 26]])
        l = layer(); id = l.exposures[1].id
        l.dragStart(of: id, to: 2, keepsOthers: false)
        XCTAssertEqual(spans(l), [[0, 2], [2, 8], [8, 14], [20, 24]], "the one before gives up frames")
        l.dragStart(of: id, to: 6, keepsOthers: false)
        XCTAssertEqual(spans(l), [[0, 6], [6, 8], [8, 14], [20, 24]], "and holds longer to fill in")
        l.dragStart(of: id, to: -5, keepsOthers: false)
        XCTAssertEqual(spans(l)[0], [0, 1])
        id = l.exposures[3].id
        l.dragStart(of: id, to: 17, keepsOthers: false)
        XCTAssertEqual(spans(l)[2], [8, 14], "a gap is used up first")
        l.dragStart(of: id, to: 12, keepsOthers: false)
        XCTAssertEqual(spans(l)[2...3], [[8, 12], [12, 24]])
        XCTAssertEqual(l.exposures.first { $0.id == id }?.end, 24, "the end never moves")
    }
}

final class SimplifyTests: XCTestCase {
    private func away(_ a: VShape, _ b: VShape) -> Double { a.flattened(scale: 3).map { b.nearest($0.x, $0.y)!.distance }.max()! }

    func testWobblyEdgesBecomeStraight() {
        // The kind of outline tracing gives: straight sides with a wobble, and a bunch of points at each corner.
        var rng = SplitMix64(state: 4), nodes: [VNode] = []
        let c = [(100.0, 100.0), (700, 130), (690, 500), (110, 480)]
        for i in 0..<4 {
            let a = c[i], b = c[(i + 1) % 4]
            for k in 0..<9 {
                let t = Double(k) / 9
                nodes.append(VNode(x: a.0 + (b.0 - a.0) * t + rng.signed() * 1.6, y: a.1 + (b.1 - a.1) * t + rng.signed() * 1.6))
            }
            nodes.append(VNode(x: b.0 - 2, y: b.1 - 1))
        }
        var s = VShape(nodes: nodes, isClosed: true)
        for i in s.nodes.indices { s.smooth(i) }
        let t = s.simplified(within: 5)
        XCTAssertLessThanOrEqual(t.nodes.count, 5, "\(s.nodes.count) points became \(t.nodes.count)")
        XCTAssertLessThan(away(s, t), 7.5); XCTAssertLessThan(away(t, s), 7.5)
        XCTAssertTrue(t.nodes.allSatisfy { hypot($0.outX, $0.outY) == 0 && $0.isCorner }, "straight sides with corners")
        XCTAssertGreaterThan(s.simplified(within: 0.4).nodes.count, 12, "a small amount keeps the wobble")
    }

    func testCurvesStayCurved() {
        var s = VShape(nodes: (0..<40).map { let t = Double($0) / 40 * 2 * .pi; return VNode(x: 300 + 160 * cos(t), y: 300 + 90 * sin(t)) }, isClosed: true)
        for i in s.nodes.indices { s.smooth(i) }
        let t = s.simplified(within: 2)
        XCTAssertLessThanOrEqual(t.nodes.count, 6); XCTAssertLessThan(away(s, t), 3)
        XCTAssertTrue(t.nodes.allSatisfy { !$0.isCorner })
        // More is never more points.
        let all = Simplifier(s, upTo: 40)
        var last = 99
        for k in stride(from: 0.2, through: 40, by: 1.3) { let n = all.result(within: k).nodes.count; XCTAssertLessThanOrEqual(n, last); last = n }
        XCTAssertGreaterThanOrEqual(last, 3)
    }

    func testLinesKeepTheirEndsAndWidth() {
        let nodes = (0...30).map { VNode(x: Double($0) * 10, y: 50 + sin(Double($0) * 1.3), w: $0 < 15 ? 0.2 : 1) }
        let s = VShape(nodes: nodes, stroke: RGBA(r: 0, g: 0, b: 0), width: 20), t = s.simplified(within: 3)
        XCTAssertEqual(t.nodes.first?.x, 0); XCTAssertEqual(t.nodes.last?.x, 300); XCTAssertEqual(t.id, s.id)
        XCTAssertGreaterThan(t.nodes.count, 2, "a change in width needs points"); XCTAssertLessThan(t.nodes.count, 9)
        let two = VShape(nodes: Array(nodes[0...1]))
        XCTAssertEqual(two.simplified(within: 50), two)
    }

    func testHolesStayShut() {
        // A frame traced at low detail: a hole joined to its outline by a slit.
        var b = Bitmap(width: 300, height: 240)
        for y in 0..<240 { for x in 0..<300 {
            let wob = Int(2 * sin(Double(x + y) / 9))
            let outer = x > 30 + wob && x < 270 + wob && y > 30 + wob && y < 210 - wob, inner = x > 44 - wob && x < 256 - wob && y > 44 + wob && y < 196 + wob
            if outer && !inner { b.px[(y * 300 + x) * 4 + 3] = 255 }
        } }
        let fine = Tracer.trace(b, .init(colors: 2, detail: 1)).shapes[0], loose = Tracer.trace(b, .init(colors: 2, detail: 0)).shapes[0]
        XCTAssertLessThan(loose.nodes.count, fine.nodes.count / 2, "\(fine.nodes.count) to \(loose.nodes.count)")
        XCTAssertTrue(loose.isInside(37, 120)); XCTAssertFalse(loose.isInside(150, 120)); XCTAssertFalse(loose.isInside(10, 10))
        for (x, y) in [(150.0, 37.0), (263, 120), (150, 203)] { XCTAssertTrue(loose.isInside(x, y)) }
        // The slit's sides still lie on each other.
        var twins: [String: Int] = [:]
        for n in loose.nodes { twins["\((n.x * 20).rounded()) \((n.y * 20).rounded())", default: 0] += 1 }
        XCTAssertEqual(twins.values.filter { $0 == 2 }.count, 2)
    }

    func testEditedShapesPaint() {
        let q = QuickShape(figure: .polygon([.init(x: 10, y: 10), .init(x: 110, y: 10), .init(x: 110, y: 80), .init(x: 10, y: 80)])), b = Brush.presets[2]
        let a = q.stamps(brush: b, pressure: 0.7), c = QuickShape.stamps(along: q.shape, brush: b, pressure: 0.7)
        XCTAssertEqual(a.count, c.count, "the same marks until it's edited"); XCTAssertEqual(a.first?.x, c.first?.x); XCTAssertEqual(a.last?.y, c.last?.y)
    }

    func testTextBoxes() throws {
        var t = VText(string: "Hi", width: 200, height: 100)
        var s = VShape(text: t, at: 500, 300, color: RGBA(r: 0, g: 0, b: 0))
        XCTAssertEqual(s.nodes[0].x, 400); XCTAssertTrue(s.isHit(500, 300, slack: 0)); XCTAssertFalse(s.isHit(700, 300, slack: 0))
        s = s.transformed(Affine(a: 0, b: 2, c: -2, d: 0, tx: 0, ty: 0))
        t.string = "Hello"; t.width = 400
        let m = s.textMatrix!
        s.setText(t)
        XCTAssertEqual(s.textMatrix!.a, m.a, accuracy: 1e-9); XCTAssertEqual(s.textMatrix!.b, m.b, accuracy: 1e-9)
        let mid = s.textMatrix!.apply(200, 0), was = m.apply(100, 0)
        XCTAssertEqual(mid.x, was.x, accuracy: 1e-9); XCTAssertEqual(mid.y, was.y, accuracy: 1e-9)
        XCTAssertEqual(try JSONDecoder().decode(VShape.self, from: JSONEncoder().encode(s)).text, t)
        XCTAssertEqual(s.simplified(within: 500), s)
    }
}

final class LetterTests: XCTestCase {
    private func ring(_ x: Double, _ y: Double, _ r: Double, _ reversed: Bool = false) -> [VNode] {
        let p = [(-1.0, -1.0), (1, -1), (1, 1), (-1, 1)].map { VNode(x: x + $0.0 * r, y: y + $0.1 * r, isCorner: true) }
        return reversed ? Array(p.reversed()) : p
    }

    func testHolesInLettersStayOpen() {
        // An i's dot, an O with a hole, and an eye inside that hole.
        let made = TextOutline.paths([ring(0, 0, 40), ring(0, 0, 25, true), ring(0, 0, 8), ring(200, 0, 10)])
        XCTAssertEqual(made.count, 3)
        let shapes = made.map { VShape(nodes: $0, isClosed: true) }
        func inked(_ x: Double, _ y: Double) -> Bool { shapes.contains { $0.isInside(x, y) } }
        XCTAssertTrue(inked(0, 0)); XCTAssertFalse(inked(15, 0)); XCTAssertTrue(inked(32, 0)); XCTAssertFalse(inked(60, 0)); XCTAssertTrue(inked(200, 0))
    }
}

final class AreaFillTests: XCTestCase {
    /// A figure: a round body with an arm, and gaps in the outline.
    private func figure(_ cx: Double, _ cy: Double, r: Double = 60, gap: Double = 0, w: Int = 480, h: Int = 320, split: Bool = false) -> Bitmap {
        var m = Bitmap(width: w, height: h)
        for y in 0..<h { for x in 0..<w {
            let dx = Double(x) - cx, dy = Double(y) - cy, d = abs(hypot(dx, dy) - r)
            var a = max(0, min(1, 2.5 - d))
            if gap > 0, dx > 0, abs(dy) < gap / 2 { a = 0 }
            // A small eye, and a line across the body.
            a = max(a, max(0, min(1, 2 - abs(hypot(dx + r * 0.3, dy + r * 0.3) - r * 0.2))))
            if split, abs(dy - r * 0.5) < 1.5, abs(dx) < r { a = 1 }
            m.px[(y * w + x) * 4 + 3] = UInt8(a * 255)
        } }
        return m
    }
    private func map(_ m: Bitmap, _ gap: Double) -> AreaMap { AreaMap(m, kind: .init(m, 0, 0), tolerance: 0.15, gap: gap) }

    func testGapsAreClosedOnlyWhenColorWouldEscape() {
        let whole = map(figure(200, 160), 20).area(at: 200, 170)!
        XCTAssertFalse(whole.isOpen)
        let leaky = map(figure(200, 160, gap: 12), 0).area(at: 200, 170)!
        XCTAssertTrue(leaky.isOpen, "without closing gaps it gets out")
        let closed = map(figure(200, 160, gap: 12), 20).area(at: 200, 170)!
        XCTAssertFalse(closed.isOpen)
        XCTAssertEqual(Double(closed.size), Double(whole.size), accuracy: Double(whole.size) * 0.02)
        let back = map(figure(200, 160, gap: 12), 20).area(at: 10, 10)!
        XCTAssertTrue(back.isOpen)
        XCTAssertNil(map(figure(200, 160), 20).area(at: 260, 160), "a line isn't an area")
    }

    func testColorStaysUnderTheLines() {
        let m = figure(200, 160), a = map(m, 0), area = a.area(at: 200, 170)!, t = a.tucked(area, by: 6)
        XCTAssertGreaterThan(t.size, area.size)
        for (x, y) in [(259, 160), (200, 219)] { XCTAssertTrue(t.contains(x, y), "under the middle of the line") }
        for y in 0..<320 { for x in 0..<480 where t.contains(x, y) { XCTAssertLessThan(hypot(Double(x) - 200, Double(y) - 160), 62.5) } }
    }

    func testAreasAreFoundInLaterDrawings() {
        // It moves, grows, gets a line across, and has gaps in places.
        let all = [figure(150, 160), figure(160, 165), figure(185, 160, gap: 10), figure(215, 150, r: 66), figure(250, 150, r: 66, split: true), figure(330, 150, r: 62, gap: 14), Bitmap(width: 480, height: 320), figure(340, 150, r: 60)]
        for (name, x, y, r) in [("body", 150, 175, 60.0), ("eye", 132, 142, 11.0)] {
            let start = map(all[0], 20).area(at: x, y)!
            var got: [AreaMap.Area?] = []
            AreaFollow.run(start, in: all[0], kind: .init(all[0], 0, 0), tolerance: 0.15, gap: 20, tuck: 0, count: all.count - 1, load: { all[$0 + 1] }, made: { _, a in got.append(a) })
            XCTAssertEqual(got.count, 7)
            XCTAssertNil(got[5] ?? nil, "nothing on an empty page")
            for (n, a) in got.enumerated() where n != 5 {
                guard let a else { XCTFail("\(name) lost in \(n + 1)"); continue }
                XCTAssertFalse(a.isOpen)
                XCTAssertEqual(Double(a.size), Double(start.size), accuracy: Double(start.size) * 0.3, "\(name) \(n + 1), \(r)")
            }
        }
    }

    func testColorsKeepUpWithTheirLines() {
        var d = AnimDocument.new(name: "a", width: 10, height: 10, fps: 24)
        let ids = (0..<3).map { _ in UUID() }, paint = (0..<3).map { _ in UUID() }
        d.layers[0].exposures = ids.enumerated().map { Exposure(drawing: $0.element, start: $0.offset * 4, length: 4) }
        var c = AnimLayer(name: "c")
        c.colors = d.layers[0].id
        c.exposures = paint.enumerated().map { Exposure(drawing: $0.element, start: $0.offset * 4, length: 4) }
        d.layers.insert(c, at: 0)
        func edit(_ f: (inout AnimDocument) -> Void) { let b = d; f(&d); d.matchColors(from: b) }
        func pairs() -> Bool { d.layers[0].exposures.allSatisfy { e in d.layers[1].exposures.contains { $0.start == e.start && $0.length == e.length && ids.firstIndex(of: $0.drawing) == paint.firstIndex(of: e.drawing) } } }
        edit { $0.layers[1].setLength(of: $0.layers[1].exposures[0].id, to: 9) }
        XCTAssertTrue(pairs()); XCTAssertEqual(d.layers[0].exposures.map(\.start), [0, 9, 13])
        edit { $0.layers[1].exposures.swapAt(0, 1); $0.layers[1].exposures[0].start = 0; $0.layers[1].exposures[1].start = 4 }
        XCTAssertTrue(pairs()); XCTAssertEqual(d.layers[0].exposures.count, 3)
        // Taking a color away leaves the others where they belong.
        edit { let gone = $0.layers[0].exposures.remove(at: 0); for i in $0.layers[0].exposures.indices { $0.layers[0].exposures[i].start -= gone.length } }
        XCTAssertTrue(pairs()); XCTAssertEqual(d.layers[0].exposures.count, 2)
        edit { $0.layers[1].motion = Motion(keys: [Keyframe(frame: 0, pose: Pose())]) }
        XCTAssertEqual(d.layers[0].motion?.keys.count, 1)
        edit { $0.layers[0].motion!.keys[0].pose.x = 30 }
        XCTAssertEqual(d.layers[1].motion?.keys[0].pose.x, 30, "moving the colors moves the lines")
        edit { $0.layers.remove(at: 1) }
        XCTAssertNil(d.layers[0].colors)
    }
}

final class PicksTests: XCTestCase {
    private func layer(_ spans: [(Int, Int)]) -> AnimLayer {
        var l = AnimLayer(name: "L")
        l.exposures = spans.map { Exposure(drawing: UUID(), start: $0.0, length: $0.1 - $0.0) }
        return l
    }
    /// Spans with the original place of each drawing.
    private func read(_ l: AnimLayer, _ was: AnimLayer) -> [String] { l.exposures.map { e in "\(was.exposures.firstIndex { $0.drawing == e.drawing }.map(String.init) ?? "?"):\(e.start)-\(e.end)" } }

    func testMovingSeveral() {
        let l = layer([(0, 2), (2, 4), (4, 6), (6, 8), (12, 14)]), two = Set([l.exposures[1].id, l.exposures[2].id])
        func moved(_ ids: Set<UUID>, _ by: Int) -> [String] { var c = l; c.movePicked(ids, by: by); return read(c, l) }
        XCTAssertEqual(moved(two, 6), ["0:0-2", "3:6-8", "1:8-10", "2:10-12", "4:12-14"], "room enough: exactly there")
        XCTAssertEqual(moved(two, 2), ["0:0-2", "3:2-4", "1:4-6", "2:6-8", "4:12-14"], "past the next one: they trade places")
        XCTAssertEqual(moved(two, -2), ["1:0-2", "2:2-4", "0:4-6", "3:6-8", "4:12-14"])
        XCTAssertEqual(moved(two, -9), moved(two, -2), "never before the start")
        let apart = Set([l.exposures[0].id, l.exposures[3].id])
        XCTAssertEqual(moved(apart, 20), ["1:2-4", "2:4-6", "4:12-14", "0:20-22", "3:26-28"])
        for by in -8...16 {
            for ids in [two, apart, Set([l.exposures[4].id]), Set(l.exposures.map(\.id))] {
                var c = l
                c.movePicked(ids, by: by)
                XCTAssertEqual(c.exposures.count, 5); XCTAssertGreaterThanOrEqual(c.exposures[0].start, 0)
                for (a, b) in zip(c.exposures, c.exposures.dropFirst()) { XCTAssertLessThanOrEqual(a.end, b.start, "\(by)") }
                XCTAssertEqual(Set(c.exposures.map(\.length)), [2])
            }
        }
    }

    func testRepeatingStaysInStepAcrossLayers() {
        var d = AnimDocument.new(name: "a", width: 10, height: 10, fps: 24)
        d.layers = [layer([(0, 4), (4, 8), (8, 12)]), layer([(0, 2), (2, 4), (6, 9)])]
        let was = d, ids = Set(d.layers.flatMap { $0.exposures.prefix(2).map(\.id) })
        let made = d.repeatPicked(ids, times: 2)
        XCTAssertEqual(made.count, 8)
        XCTAssertEqual(read(d.layers[0], was.layers[0]), ["0:0-4", "1:4-8", "0:8-12", "1:12-16", "0:16-20", "1:20-24", "2:24-28"])
        XCTAssertEqual(read(d.layers[1], was.layers[1]), ["0:0-2", "1:2-4", "0:8-10", "1:10-12", "0:16-18", "1:18-20", "2:22-25"])
        d = was
        d.removePicked(ids, closingGap: true)
        XCTAssertEqual(read(d.layers[0], was.layers[0]), ["2:0-4"]); XCTAssertEqual(read(d.layers[1], was.layers[1]), ["2:2-5"])
        d = was
        d.layers[1].isLocked = true
        d.removePicked(ids, closingGap: false)
        XCTAssertEqual(read(d.layers[0], was.layers[0]), ["2:8-12"]); XCTAssertEqual(d.layers[1].exposures.count, 3, "locked")
        d = was
        d.retimePicked(ids) { _ in 1 }
        XCTAssertEqual(read(d.layers[0], was.layers[0]), ["0:0-1", "1:1-2", "2:2-6"])
        d = was
        d.reversePicked(Set(d.layers[0].exposures.map(\.id)))
        XCTAssertEqual(read(d.layers[0], was.layers[0]), ["2:0-4", "1:4-8", "0:8-12"])
    }

    func testPastingARun() {
        var l = layer([(0, 4), (6, 8)])
        let was = l, run = layer([(0, 2), (3, 5)]).exposures
        var d = AnimDocument.new(name: "a", width: 10, height: 10, fps: 24)
        d.layers = [l, layer([(0, 3), (3, 7), (7, 9)])]
        XCTAssertEqual(d.opening(at: 1, in: [0]), 4)
        XCTAssertEqual(d.opening(at: 1, in: [0, 1]), 9, "no layer is cut in two")
        XCTAssertEqual(d.opening(at: 5, in: [0]), 5)
        l.insertRun(run, at: 4)
        XCTAssertEqual(read(l, was), ["0:0-4", "?:4-6", "?:7-9", "1:9-11"])
    }
}

final class GroupTests: XCTestCase {
    private func doc(_ names: String) -> AnimDocument {
        var d = AnimDocument.new(name: "a", width: 200, height: 100, fps: 24)
        d.layers = names.map { AnimLayer(name: String($0)) }
        return d
    }
    private func order(_ d: AnimDocument) -> String { d.layers.map { ($0.group == nil ? "" : "'") + $0.name }.joined() }

    func testGroupsStayTogether() {
        var d = doc("abcde")
        let g = d.makeGroup([d.layers[0].id, d.layers[3].id])!
        XCTAssertEqual(order(d), "bc'a'de")
        d.moveGroup(g, by: -1); XCTAssertEqual(order(d), "b'a'dce")
        d.moveGroup(g, by: -1); d.moveGroup(g, by: -1); XCTAssertEqual(order(d), "'a'dbce")
        d.moveLayer(d.layers[3].id, by: -1); XCTAssertEqual(order(d), "'a'dcbe")
        d.moveLayer(d.layers[2].id, by: -1); XCTAssertEqual(order(d), "c'a'dbe", "over the whole group")
        d.moveLayer(d.layers[0].id, by: 1); XCTAssertEqual(order(d), "'a'dcbe")
        d.moveLayer(d.layers[1].id, by: -1); XCTAssertEqual(order(d), "'d'acbe")
        d.moveLayer(d.layers[1].id, by: 1); XCTAssertEqual(order(d), "'dacbe", "at the edge it steps out")
        // A layer made above one in a group joins it.
        let was = d
        d.layers.insert(AnimLayer(name: "n"), at: 1)
        d.settle(from: was, near: was.layers[0].id)
        XCTAssertEqual(order(d), "'d'nacbe")
        d.layers.removeFirst(2)
        d.settle(from: was)
        XCTAssertNil(d.groups)
    }

    func testMovementCarriesEverythingInside() throws {
        var d = doc("ab")
        var own = Motion()
        own.set(Pose(x: 10), at: 0)
        d.layers[0].motion = own
        d.layers[0].exposures = [Exposure(drawing: UUID(), start: 0, length: 2)]
        let g = d.makeGroup([d.layers[0].id, d.layers[1].id])!
        var m = Motion()
        m.set(Pose(), at: 0)
        m.set(Pose(x: 100, scaleX: 2, scaleY: 2, rotation: 90, opacity: 0.5), at: 10)
        d.editGroup(g) { $0.motion = m; $0.effects = [Effect(.blur, ["size": 4])] }
        XCTAssertEqual(d.frameCount, 11)
        let p = d.layerMatrix(d.layers[0], at: 10).apply(100, 50), q = d.layerMatrix(d.layers[1], at: 10).apply(100, 50)
        XCTAssertEqual(q.x, 200, accuracy: 1e-9); XCTAssertEqual(q.y, 50, accuracy: 1e-9)
        XCTAssertEqual(p.x, 200, accuracy: 1e-9); XCTAssertEqual(p.y, 70, accuracy: 1e-9, "ten across, turned and doubled")
        XCTAssertTrue(d.isolates(d.allGroups[0], at: 10, effects: false)); XCTAssertFalse(d.isolates(d.allGroups[0], at: 0, effects: false)); XCTAssertTrue(d.isolates(d.allGroups[0], at: 0, effects: true))
        // It survives saving, and copies are their own.
        let back = try JSONDecoder().decode(AnimDocument.self, from: JSONEncoder().encode(d))
        XCTAssertEqual(back.groups, d.groups)
        var two = d
        two.insert(d.only(g, name: "x").renewed().document, above: 0, at: 0)
        XCTAssertEqual(two.allGroups.count, 2); XCTAssertEqual(two.layers.count, 4)
        XCTAssertEqual(two.members(of: two.allGroups[1].id).map(\.name), ["a", "b"]); XCTAssertEqual(two.layers[2].group, two.allGroups[1].id)
        XCTAssertEqual(d.asset(.group, layer: d.layers[0].id, frame: 0, name: "n")?.layers.count, 2)
        // Apart again: what didn't move by itself stays where the group put it.
        XCTAssertFalse(d.ungroup(g))
        let r = d.layerMatrix(d.layers[1], at: 10).apply(100, 50)
        XCTAssertEqual(r.x, 200, accuracy: 1e-9); XCTAssertNil(d.groups)
    }
}
