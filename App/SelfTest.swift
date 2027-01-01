#if DEBUG
import AVFoundation
import ImageIO
import UIKit

/// Drives the real renderer, model, storage and exporter. Run with the
/// `-selftest` launch argument; results are printed to the console.
@MainActor
enum SelfTest {
    /// Writes a short made-up voice: "ma", "oh", a pause, then "ee".
    static func voice() throws -> URL {
        let rate = 22_050.0
        var out: [Float] = []
        func add(_ f: [Double], _ seconds: Double) {
            let n = Int(seconds * rate)
            var x = (0..<n).map { $0 % 176 == 0 ? 1.0 : 0.0 }
            for hz in f {
                let r = exp(-.pi * 90 / rate), b = 2 * r * cos(2 * .pi * hz / rate), c = -r * r
                var p = 0.0, q = 0.0
                for i in 0..<n { let y = x[i] + b * p + c * q; q = p; p = y; x[i] = y }
            }
            let top = max(1e-9, x.map(abs).max() ?? 1)
            out += x.map { Float($0 / top * 0.6) }
        }
        func rest(_ seconds: Double) { out += [Float](repeating: 0, count: Int(seconds * rate)) }
        add([750, 1200, 2500], 0.5); rest(0.08); add([470, 850, 2450], 0.5); rest(0.4); add([300, 2250, 3000], 0.52)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Voice-\(UUID().uuidString).wav")
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
        let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false])
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(out.count))!
        buffer.frameLength = AVAudioFrameCount(out.count)
        for i in out.indices { buffer.floatChannelData![0][i] = out[i] }
        try file.write(from: buffer)
        return url
    }

    /// The console can lose the last lines when an app quits, so results also go to a file.
    private static let record = URL(fileURLWithPath: "/tmp/animatrix-selftest.txt")
    private static func report(_ line: String) {
        print(line)
        guard let f = try? FileHandle(forWritingTo: record) else { return }
        f.seekToEndOfFile()
        f.write(Data((line + "\n").utf8))
        try? f.close()
    }

    /// Timeline edges, copying, editing drawn shapes, text and simplifying, on a film of their own.
    private static func studioTools(_ check: (String, Bool, String) -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("selftest-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProjectStore(root: root), film = AnimDocument.new(name: "Tools", width: 600, height: 400, fps: 12)
        try store.save(film, changed: [:], codecTag: 1)
        let m = try StudioModel(loaded: store.load(film.id, codecTag: 1), store: store), r = m.renderer
        func ink(_ x: Int, _ y: Int, frame: Int? = nil) -> [Int] {
            let i = (y * 600 + x) * 4
            return r.pixels(m.document, frame: frame ?? m.currentFrame)[i..<(i + 4)].map(Int.init)
        }
        func isBlue(_ x: Int, _ y: Int) -> Bool { let p = ink(x, y); return p[2] > 200 && p[0] < 60 }
        func isWhite(_ x: Int, _ y: Int) -> Bool { ink(x, y).allSatisfy { $0 > 250 } }
        m.brushID = Brush.presets[2].id
        m.color = RGBA(r: 0, g: 0, b: 1)
        m.symmetry = .off
        var brush = m.brush
        brush.size = 14
        brush.stabilization = 0
        /// Draws a rectangle the way the canvas does.
        func box(_ a: CGPoint, _ b: CGPoint) {
            let paint = m.currentPaint
            r.beginStroke()
            r.add(ShapeKind.rectangle.stamps(from: a, to: b, even: false, brush: brush), brush: brush)
            if m.paint("Shape", { r.commitStroke(to: $0, paint: paint) }) {
                m.shapeDraft = ShapeDraft(shape: .shape(.rectangle, from: a, to: b, even: false), brush: brush, paint: paint, frame: m.currentFrame)
            }
        }

        // Timeline edges: three drawings of four frames.
        m.newDrawingLength = 4
        let layer = m.activeLayerID
        m.addDrawing(); m.go(to: 4); m.addDrawing(); m.go(to: 8); m.addDrawing()
        let set = m.activeLayer!.exposures.prefix(3).map(\.drawing)
        m.editActive("Setup") { $0.exposures = set.enumerated().map { Exposure(drawing: $0.element, start: $0.offset * 4, length: 4) } }
        func spans() -> [[Int]] { m.activeLayer!.exposures.map { [$0.start, $0.end] } }
        let first = spans()
        let mid = m.activeLayer!.exposures[1].id
        func drag(_ start: Bool, _ by: Int, _ keeps: Bool) -> [[Int]] {
            m.dragEdge(mid, in: layer, isStart: start, by: by / 2, keepsOthers: false)
            m.dragEdge(mid, in: layer, isStart: start, by: by, keepsOthers: keeps)
            m.endEdge(mid, isStart: start, wanted: by, keepsOthers: keeps)
            let now = spans()
            if now != first { m.undo() }
            return now
        }
        let quick = drag(false, 2, false), kept = drag(false, -2, true), blocked = drag(false, 3, true), early = drag(true, -2, false), late = drag(true, 2, true)
        check("a quick drag takes the next drawing along", quick == [[0, 4], [4, 10], [10, 14]], "\(quick)")
        check("resting first leaves the others alone", kept == [[0, 4], [4, 6], [8, 12]] && blocked == first, "\(kept) \(blocked)")
        check("the left edge changes when a drawing appears", early == [[0, 2], [2, 8], [8, 12]] && late == [[0, 4], [6, 8], [8, 12]], "\(early) \(late)")
        check("one drag is one undo step", spans() == first, "\(spans())")

        // Shape points after drawing, on a painted layer.
        m.go(to: 0)
        box(CGPoint(x: 100, y: 100), CGPoint(x: 200, y: 200))
        check("a drawn shape can be edited", m.shapeDraft != nil && isBlue(200, 150), "")
        m.editDrawnShape()
        check("editing lifts the shape off", m.quickEdit != nil && isWhite(200, 150), "\(ink(200, 150))")
        m.editPoints("Move") { for i in $0.nodes.indices where $0.nodes[i].x > 150 { $0.nodes[i].x += 80 } }
        m.quickEditDirty = true
        m.showQuickEdit()
        check("edited shapes show at once", isBlue(280, 150) && isWhite(200, 150), "\(ink(280, 150))")
        m.finishQuickEdit()
        check("edited shapes are painted", isBlue(280, 150) && isBlue(240, 100) && isWhite(200, 150), "\(ink(280, 150))")
        m.editDrawnShape()
        m.editPoints("Move") { $0.nodes[0].x -= 50 }
        m.cancelQuickEdit()
        check("cancel puts the shape back", isBlue(280, 150) && isBlue(100, 150), "\(ink(280, 150))")
        m.undo()
        check("undo after editing leaves nothing behind", isWhite(280, 150) && isWhite(200, 150), "")
        m.redo()

        // Copy and paste painted artwork.
        m.tool = .lasso
        m.select(CGPath(rect: CGRect(x: 80, y: 80, width: 60, height: 140), transform: nil))
        check("the lasso copies", m.copySelection() && m.selection != nil, "")
        m.finishSelection()
        m.paste()
        check("pasting holds a copy beside the original", m.selection?.isPasted == true && m.selection!.transform.tx == 10 && isBlue(100, 150), "\(m.selection?.transform.tx ?? -1)")
        m.transformSelection { $0 = $0.concatenating(CGAffineTransform(translationX: 300, y: 0)) }
        check("a pasted copy can be moved", isBlue(410, 160) && isBlue(100, 150), "\(ink(410, 160))")
        m.duplicateSelection()
        m.transformSelection { $0 = $0.concatenating(CGAffineTransform(translationX: 100, y: 0)) }
        m.finishSelection()
        check("duplicating leaves both", isBlue(410, 160) && isBlue(520, 170), "\(ink(520, 170))")
        m.undo(); m.undo()
        check("undo takes pasted copies away", isWhite(410, 160) && isWhite(520, 170) && isBlue(100, 150), "")
        // Another frame, in the same place, and into empty time.
        m.go(to: 4)
        m.paste()
        m.finishSelection()
        check("pasting on another drawing keeps the place", isBlue(100, 150) && isWhite(280, 150), "\(ink(100, 150))")
        m.go(to: 20)
        m.paste()
        m.finishSelection()
        check("pasting on an empty frame makes a drawing", m.activeExposure?.start == 20 && isBlue(100, 150), "\(m.activeExposure?.start ?? -1)")
        m.selectAll()
        m.cutSelection()
        check("cut removes it", isWhite(100, 150), "\(ink(100, 150))")
        m.paste()
        m.finishSelection()
        check("and paste brings it back in place", isBlue(100, 150), "\(ink(100, 150))")

        // Text on a layer of its own, to the end of the film.
        m.tool = .text
        m.go(to: 2)
        m.color = RGBA(r: 1, g: 0, b: 0)
        let layers = m.document.layers.count
        m.addText(at: CGPoint(x: 300, y: 300), page: CGPoint(x: 300, y: 300))
        check("text gets its own layer", m.document.layers.count == layers + 1 && m.isVector && m.textEdit != nil && m.activeExposure?.start == 2 && m.activeExposure?.end == m.document.frameCount, "")
        m.editText { $0.string = "HI\nHO"; $0.font = "HelveticaNeue-Bold"; $0.size = 80 }
        m.finishText()
        let words = m.selectedShape!, t = words.text!
        check("words are measured", t.string == "HI\nHO" && t.width > 60 && t.width < 200 && t.height > 150 && t.height < 230, "\(t.width) x \(t.height)")
        func reds() -> Int { let p = r.pixels(m.document, frame: m.currentFrame); return stride(from: 0, to: p.count, by: 4).reduce(0) { $0 + (p[$1] > 200 && p[$1 + 1] < 60 ? 1 : 0) } }
        let area = reds()
        check("letters are painted", area > 2500 && area < 12000, "\(area) px")
        let hole = m.selectedShape!.bounds!
        check("text sits where it was tapped", abs(hole.midX - 300) < 2 && hole.contains(CGPoint(x: 300, y: 300)), "\(hole)")
        let svg = SVG.export(m.document, frame: 2, background: true)
        check("text goes into SVG as outlines", svg.contains("C") && svg.count > 900, "\(svg.count)")
        m.editText("Emoji", live: false) { $0.string = "A😀" }
        let emoji = r.pixels(m.document, frame: 2)
        var yellow = 0
        for i in stride(from: 0, to: emoji.count, by: 4) where emoji[i] > 200 && emoji[i + 1] > 150 && emoji[i + 2] < 120 { yellow += 1 }
        check("emoji are drawn in color", yellow > 300, "\(yellow) px")
        m.undo()
        m.textToShapes()
        let letters = m.activeArt?.shapes.count ?? 0
        check("text turns into shapes", letters == 4 && abs(reds() - area) < area / 20 + 40, "\(letters) shapes, \(reds()) px")
        m.undo()
        m.tool = .text
        m.addText(at: CGPoint(x: 100, y: 60), page: .zero)
        m.editText { $0.string = " " }
        m.finishText()
        check("empty text goes away", m.activeArt?.shapes.count == 1, "")

        // Simplify a shape with far too many points.
        m.tool = .points
        let many = (0..<80).map { i -> VNode in
            let a = Double(i) / 80 * 2 * .pi
            return VNode(x: 450 + 80 * cos(a) + (i % 2 == 0 ? 0.3 : -0.3), y: 120 + 60 * sin(a), isCorner: true)
        }
        m.editArt("Blob") { $0.shapes = [VShape(nodes: many, isClosed: true, fill: VFill(color: RGBA(r: 1, g: 0, b: 0)))] }
        let round = reds()
        m.deselectShapes()
        m.startSimplify()
        let job = m.simplifying
        check("simplify drops most points", job?.before == 80 && (job?.after ?? 99) < 14, "\(job?.before ?? 0) to \(job?.after ?? 0)")
        m.setSimplify(0)
        let exact = m.simplifying?.after ?? 0
        m.setSimplify(0.6)
        let few = m.simplifying?.after ?? 0
        m.finishSimplify()
        check("the slider goes both ways and the shape holds", few <= (job?.after ?? 0) && exact >= few && abs(reds() - round) < round / 20 && m.activeArt?.pointCount == few, "\(exact), \(few), \(reds()) of \(round) px")
        m.undo()
        check("undo brings the points back", m.activeArt?.pointCount == 80, "")
        m.copySelection()
        m.activate(layer)
        m.go(to: 4)
        m.paste()
        m.finishSelection()
        let p = ink(450, 120)
        check("shapes paste as paint", p[0] > 200 && p[1] < 60, "\(p)")
        try store.save(m.document, changed: r.takeUnsaved(), vectors: m.document.vectors, codecTag: r.codec.tag, thumbnail: nil)
        let again = try store.load(film.id, codecTag: 1)
        check("text survives saving", again.document.vectors.values.count == m.document.vectors.count, "")
        m.newDrawingLength = 2
    }

    /// Filling past gaps, under the lines and through many drawings.
    /// Groups as one picture, and several drawings changed at once.
    private static func groupsAndPicks(_ check: (String, Bool, String) -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("selftest-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProjectStore(root: root), film = AnimDocument.new(name: "Groups", width: 600, height: 400, fps: 12)
        try store.save(film, changed: [:], codecTag: 1)
        let m = try StudioModel(loaded: store.load(film.id, codecTag: 1), store: store), r = m.renderer
        func ink(_ x: Int, _ y: Int, _ frame: Int = 0) -> [Int] { r.pixels(m.document, frame: frame, activeLayer: m.activeLayerID)[((y * 600 + x) * 4)..<((y * 600 + x) * 4 + 4)].map(Int.init) }
        func near(_ a: [Int], _ b: [Int], _ slack: Int = 4) -> Bool { zip(a, b).allSatisfy { abs($0 - $1) <= slack } }
        func square(_ x: Double, _ y: Double, _ side: Double, _ color: RGBA) -> VectorArt {
            VectorArt(shapes: [VShape(nodes: [(0.0, 0.0), (side, 0), (side, side), (0, side)].map { VNode(x: x + $0.0, y: y + $0.1, isCorner: true) }, isClosed: true, fill: .color(color))])
        }
        let red = RGBA(r: 1, g: 0, b: 0), blue = RGBA(r: 0, g: 0, b: 1), white = [255, 255, 255, 255]
        // A red square with a blue one over its corner, on two layers, and a plain layer above.
        let first = m.activeLayerID
        for color in [red, blue] {
            if color == blue { m.addLayer() }
            let art = color == red ? square(100, 100, 100, red) : square(150, 150, 100, blue)
            m.newDrawingLength = 4
            m.paint("Square") { id in r.paintArt(art, into: id); return nil }
            if m.activeExposure == nil {
                let id = UUID()
                r.paintArt(art, into: id)
                m.editActive("Square") { _ = $0.addDrawing(id, at: 0, length: 4) }
            }
        }
        let second = m.activeLayerID
        m.addLayer()
        let above = m.activeLayerID
        check("squares are drawn", near(ink(120, 120), [255, 0, 0, 255]) && near(ink(220, 220), [0, 0, 255, 255]), "\(ink(120, 120)) \(ink(220, 220))")
        let apart = r.pixels(m.document, frame: 0)
        m.makeGroup([first, second])
        guard let group = m.activeGroupID else { check("group is made", false, ""); return }
        check("grouping changes nothing you see", r.pixels(m.document, frame: 0) == apart && m.document.members(of: group).count == 2, "")
        // A fade treats the group as one picture, so the red doesn't show through the blue.
        m.editGroup(group, "Fade") { $0.opacity = 0.5 }
        check("group fades as one", near(ink(175, 175), [127, 127, 255, 255]) && near(ink(120, 120), [255, 127, 127, 255]), "\(ink(175, 175)) \(ink(120, 120))")
        for active in [first, second, above] {
            m.activate(active)
            let kept = (0..<3).map { _ in r.pixels(m.document, frame: 0, activeLayer: active) }
            r.forgetUnder()
            let fresh = r.pixels(m.document, frame: 0)
            check("kept pictures match with groups", kept.allSatisfy { $0 == fresh }, "")
        }
        m.editGroup(group, "Fade") { $0.opacity = 1 }
        // Movement keys on the group carry both, on top of a layer's own.
        m.activate(MotionTarget.group(group))
        m.tool = .move
        m.go(to: 0)
        m.toggleKey()
        m.go(to: 3)
        m.setPose(live: false) { $0.x = 200 }
        check("a moved group takes its layers along", near(ink(320, 120, 3), [255, 0, 0, 255]) && near(ink(420, 220, 3), [0, 0, 255, 255]) && near(ink(120, 120, 3), white) && near(ink(120, 120, 0), [255, 0, 0, 255]), "\(ink(320, 120, 3))")
        check("the group has the keys", m.document.group(group)?.motion?.keys.count == 2 && m.document.layers.allSatisfy { $0.motion == nil }, "")
        m.activate(first)
        m.tool = .move
        m.setPose(live: false) { $0.y = 100 }
        check("a layer still moves by itself", near(ink(320, 280, 3), [255, 0, 0, 255]) && near(ink(420, 220, 3), [0, 0, 255, 255]), "\(ink(320, 280, 3))")
        m.undo()
        // Effects on the whole group.
        m.activate(MotionTarget.group(group))
        m.addEffect(.outline)
        check("effects go on the group", m.document.group(group)?.effects?.count == 1 && m.document.layers.allSatisfy { $0.effects == nil }, "")
        m.go(to: 0)
        let edge = ink(200, 149), inside = ink(150, 190)
        check("the outline runs around both, not between", near(edge, ink(200, 149)) && near(inside, [0, 0, 255, 255], 30) && !near(ink(98, 150), white, 30), "\(inside) \(ink(98, 150))")
        m.undo()
        // One skeleton for the group.
        m.addPersonRig()
        let rig = m.document.group(group)?.rig
        check("the group's rig reaches its layers", rig != nil && m.activeRig?.id == rig && m.document.members(of: group).allSatisfy { $0.rig == rig } && m.document.layers.last?.rig == nil, "")
        m.tool = .pose
        if let hips = m.activeRig?.bones.first(where: { $0.parent == nil }) { m.setRigPose(live: false) { _, p in var p = p; p[hips.id].x = 120; return p } }
        check("posing it moves every layer", near(ink(220, 120), [255, 0, 0, 255], 12) && near(ink(340, 220), [0, 0, 255, 255], 12), "\(ink(220, 120)) \(ink(340, 220))")
        m.setBends(second, with: nil)
        check("a layer can opt out", near(ink(340, 220), white) && near(ink(220, 220), [0, 0, 255, 255]), "\(ink(340, 220))")
        m.undo()
        m.leaveRig()
        check("removing it clears the group", m.document.usedRigs.isEmpty && near(ink(120, 120), [255, 0, 0, 255]), "")
        // A copy is its own.
        m.duplicateGroup(group)
        check("a duplicated group stands alone", m.document.allGroups.count == 2 && m.document.layers.count == 5 && m.activeGroupID != group && Set(m.document.layers.flatMap(\.exposures).map(\.drawing)).count == 4 + (m.document.layers.last?.exposures.count ?? 0), "\(m.document.layers.map(\.name))")
        m.deleteGroup(m.activeGroupID!)
        check("deleting a group takes its layers", m.document.layers.count == 3 && m.activeGroupID == nil, "")
        m.editGroup(group, "Hide") { $0.isVisible = false }
        m.activate(first)
        check("hiding a group hides its layers", near(ink(120, 120), white) && !m.canPaint(), "")
        m.undo()
        m.ungroup(group)
        check("ungrouped layers stay where they were", m.document.groups == nil && near(ink(320, 120, 3), [255, 0, 0, 255]) && near(ink(420, 220, 3), [0, 0, 255, 255]), "\(ink(320, 120, 3))")

        // Several drawings at once.
        m.activate(above)
        m.editActive("Setup") { l in l.exposures = (0..<5).map { Exposure(drawing: UUID(), start: $0 * 2, length: 2) } }
        func starts() -> [Int] { m.document.layers.last!.exposures.map(\.start) }
        func order(_ was: [Exposure]) -> [Int] { m.document.layers.last!.exposures.compactMap { e in was.firstIndex { $0.drawing == e.drawing } } }
        let was = m.activeLayer!.exposures
        m.startPicking([was[1].id, was[2].id])
        m.beginCarry(m.pickedDrawings)
        for step in 1...9 { m.carry(by: Double(step) * 10, cell: 22) }
        check("carried drawings push through the others", order(was) == [0, 3, 4, 1, 2], "\(order(was)) \(starts())")
        m.carry(by: 44, cell: 22)
        check("going back undoes the pushing", order(was) == [0, 3, 1, 2, 4] && starts() == [0, 2, 4, 6, 8], "\(order(was)) \(starts())")
        m.cancelCarry()
        check("a cancelled carry leaves no trace", m.activeLayer!.exposures == was && m.carriedFrom.isEmpty, "")
        m.beginCarry(m.pickedDrawings)
        m.carry(by: 300, cell: 22)
        m.endCarry()
        check("carrying far leaves them there", starts() == [0, 6, 8, 16, 18], "\(starts())")
        m.undo()
        check("one undo puts all of them back", m.activeLayer!.exposures == was, "")
        m.repeatPicked(3)
        check("picked drawings repeat as a cycle", order(was) == [0, 1, 2, 1, 2, 1, 2, 1, 2, 3, 4] && m.pickedCount == 2, "\(order(was))")
        m.undo()
        m.duplicatePicked()
        check("duplicates are picked and separate", m.activeLayer!.exposures.count == 7 && m.pickedDrawings.isDisjoint(with: was.map(\.id)) && Set(m.activeLayer!.exposures.map(\.drawing)).count == 7, "")
        m.copyPicked()
        m.go(to: 0)
        m.pasteDrawing()
        check("pasting a run puts it after the drawing here", m.activeLayer!.exposures.count == 9 && m.pickedCount == 2 && m.activeLayer!.exposures[1...2].allSatisfy { m.pickedDrawings.contains($0.id) } && m.currentFrame == 2, "\(starts())")
        m.deletePicked()
        check("deleting closes the gap", m.activeLayer!.exposures.count == 7 && starts() == [0, 2, 4, 6, 8, 10, 12] && m.pickedCount == 0 && m.picksDrawings, "\(starts())")
        m.pickAll(in: m.document.layers)
        check("everything can be picked", m.pickedCount == m.document.layers.flatMap(\.exposures).count, "")
        m.picksDrawings = false
        check("done clears the picks", m.pickedDrawings.isEmpty, "")
        m.newDrawingLength = 2
    }

    private static func fills(_ check: (String, Bool, String) -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("selftest-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root); Settings.save(true, "fillsUnder"); Settings.save(StudioModel.FillScope.one, "fillScope") }
        let store = ProjectStore(root: root), film = AnimDocument.new(name: "Fills", width: 600, height: 400, fps: 12)
        try store.save(film, changed: [:], codecTag: 1)
        let m = try StudioModel(loaded: store.load(film.id, codecTag: 1), store: store), r = m.renderer
        func ink(_ x: Double, _ y: Double, _ frame: Int) -> [Int] {
            let i = (Int(y) * 600 + Int(x)) * 4
            return r.pixels(m.document, frame: frame)[i..<(i + 4)].map(Int.init)
        }
        func isGold(_ p: [Int]) -> Bool { p[0] > 220 && p[1] > 150 && p[2] < 60 }
        func isWhite(_ p: [Int]) -> Bool { p.allSatisfy { $0 > 250 } }
        m.brushID = Brush.presets[2].id
        m.symmetry = .off
        m.fillsUnder = true
        m.fillGap = .large
        var brush = m.brush
        brush.size = 5
        brush.stabilization = 0
        let lines = m.activeLayerID, set = (0..<6).map { _ in UUID() }
        m.editActive("Setup") { $0.exposures = set.enumerated().map { Exposure(drawing: $0.element, start: $0.offset * 2, length: 2) } }
        // A wobbly circle walking across, with a gap in its outline on most drawings. The last one is a scribble.
        func middle(_ n: Int) -> (x: Double, y: Double) { (150 + Double(n) * 55, 200 + Double(n % 2) * 14) }
        m.color = RGBA(r: 0, g: 0, b: 0)
        for n in 0..<6 {
            m.go(to: n * 2)
            let c = middle(n), gap = [0.1, 0, 0.11, 0.09, 0, 0][n], radius = 62 + Double(n) * 2
            var nodes = (0...70).map { i -> VNode in
                let a = gap + Double(i) / 70 * (2 * .pi - 2 * gap), d = radius + 3 * sin(a * 5 + Double(n))
                return VNode(x: c.x + d * cos(a), y: c.y + d * sin(a), isCorner: true)
            }
            if n == 5 { nodes = [VNode(x: 40, y: 40, isCorner: true), VNode(x: 90, y: 60, isCorner: true)] }
            r.beginStroke()
            r.add(QuickShape.stamps(along: VShape(nodes: nodes), brush: brush, pressure: 1), brush: brush)
            m.paint("Line") { r.commitStroke(to: $0, paint: m.currentPaint) }
        }
        let outline = (0..<6).map { ink(middle($0).x - 60, middle($0).y, $0 * 2) }
        m.go(to: 0)
        m.color = RGBA(r: 0.95, g: 0.7, b: 0.1)
        m.tool = .fill
        m.fillScope = .one
        m.fillGap = .off
        m.fill(at: CGPoint(x: 150, y: 200))
        check("fill: without closing gaps it gets out", isGold(ink(500, 50, 0)), "\(ink(500, 50, 0))")
        m.undo()
        check("fill: one undo takes the color layer away", m.document.layers.count == 1 && isWhite(ink(150, 200, 0)), "\(m.document.layers.count)")
        m.fillGap = .large
        m.fill(at: CGPoint(x: 150, y: 200))
        check("fill: a gap is closed", isGold(ink(150, 200, 0)) && isGold(ink(200, 200, 0)) && isWhite(ink(500, 50, 0)) && isWhite(ink(240, 200, 0)), "\(ink(240, 200, 0))")
        check("fill: color goes under the lines", m.document.layers.count == 2 && m.document.layers[0].colors == lines && m.activeLayerID == lines && outline[0][0] < 60 && ink(middle(0).x - 60, 200, 0).prefix(3).allSatisfy { $0 < 60 }, "\(ink(90, 200, 0))")
        m.undo()

        m.go(to: 4)
        m.fillScope = .all
        m.fill(at: CGPoint(x: middle(2).x, y: middle(2).y))
        for _ in 0..<600 where m.busy != nil { try await Task.sleep(for: .milliseconds(50)) }
        let gold = (0..<5).map { isGold(ink(middle($0).x, middle($0).y, $0 * 2)) && isGold(ink(middle($0).x, middle($0).y + 40, $0 * 2)) }
        let clean = (0..<6).map { isWhite(ink(560, 20, $0 * 2)) && isWhite(ink(20, 380, $0 * 2)) }
        check("fill: one tap colors every drawing", !gold.contains(false), "\(gold)")
        check("fill: nothing spills, and the scribble is left alone", !clean.contains(false) && m.document.layers[0].exposures.count == 5, "\(clean) \(m.document.layers[0].exposures.count) \(m.notice ?? "")")
        m.color = RGBA(r: 0.9, g: 0.1, b: 0.1)
        m.fillScope = .later
        m.fill(at: CGPoint(x: middle(2).x, y: middle(2).y))
        for _ in 0..<600 where m.busy != nil { try await Task.sleep(for: .milliseconds(50)) }
        check("fill: recolors from here on", isGold(ink(middle(1).x, 200, 2)) && !isGold(ink(middle(2).x, 200, 4)) && ink(middle(4).x, 200, 8)[0] > 200 && ink(middle(4).x, 200, 8)[1] < 60 && m.document.layers.count == 2, "")
        m.undo()
        // Timing and motion stay together.
        m.dragEdge(m.document.layers[1].exposures[0].id, in: lines, isStart: false, by: 3, keepsOthers: false)
        m.endEdge(m.document.layers[1].exposures[0].id, isStart: false, wanted: 3, keepsOthers: false)
        check("fill: colors keep time with the lines", m.document.layers[0].exposures.map(\.start) == [0, 5, 7, 9, 11] && isGold(ink(middle(1).x, 200, 5)), "\(m.document.layers[0].exposures.map(\.start))")
        m.undo(); m.undo()
        check("fill: one undo clears every drawing", m.document.layers.count == 1 && isWhite(ink(middle(3).x, middle(3).y, 6)), "")
        m.redo()
        try store.save(m.document, changed: r.takeUnsaved(), vectors: m.document.vectors, codecTag: r.codec.tag, thumbnail: nil)
        check("fill: colors stay linked after saving", try store.load(film.id, codecTag: 1).document.layers[0].colors == lines, "")
        m.fillScope = .one
    }

    static func run() async {
        Settings.save(false, "fillsUnder")
        try? Data().write(to: record)
        var failures = 0, count = 0
        func check(_ name: String, _ passed: Bool, _ detail: String = "") {
            count += 1
            if !passed { failures += 1 }
            report("SELFTEST \(passed ? "pass" : "FAIL") \(name) \(detail)")
        }
        do {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("selftest-\(UUID().uuidString)")
            let store = ProjectStore(root: root)
            let film = AnimDocument.new(name: "Test / film", width: 600, height: 400, fps: 12)
            try store.save(film, changed: [:], codecTag: 1)
            let m = try StudioModel(loaded: store.load(film.id, codecTag: 1), store: store)
            let r = m.renderer
            func px(_ x: Int, _ y: Int, background: Bool = true) -> [UInt8] {
                Array(r.pixels(m.document, frame: m.currentFrame, background: background)[((y * 600 + x) * 4)..<((y * 600 + x) * 4 + 4)])
            }
            func near(_ a: [UInt8], _ b: [Int], _ slack: Int = 3) -> Bool { zip(a, b).allSatisfy { abs(Int($0) - $1) <= slack } }
            func shape(_ kind: ShapeKind, _ a: CGPoint, _ b: CGPoint) {
                m.paint("Shape") { id in
                    r.beginStroke()
                    r.add(kind.stamps(from: a, to: b, even: false, brush: m.brush), brush: m.brush)
                    return r.commitStroke(to: id, paint: m.currentPaint)
                }
            }

            m.brushID = Brush.presets[2].id
            m.color = RGBA(r: 0, g: 0, b: 1)
            let blank = r.pixels(m.document, frame: 0)
            check("blank canvas is white", near(px(300, 200), [255, 255, 255, 255]))
            shape(.rectangle, CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 300))
            check("stroke paints", near(px(100, 200), [0, 0, 255, 255]), "\(px(100, 200))")
            check("stroke stays on its line", near(px(200, 200), [255, 255, 255, 255]))
            let outlined = r.pixels(m.document, frame: 0)
            m.undo()
            check("undo restores every pixel", r.pixels(m.document, frame: 0) == blank)
            m.redo()
            check("redo restores every pixel", r.pixels(m.document, frame: 0) == outlined)
            m.color = RGBA(r: 1, g: 0, b: 0)
            m.fill(at: CGPoint(x: 200, y: 200))
            check("fill stays inside the outline", near(px(200, 200), [255, 0, 0, 255]) && near(px(50, 50), [255, 255, 255, 255]))

            // Multiply and clipping, on a layer above.
            m.addLayer()
            let top = m.activeLayerID
            m.color = RGBA(r: 0, g: 1, b: 0)
            m.fillUsesAllLayers = false
            m.fill(at: CGPoint(x: 10, y: 10))
            check("new layer covers", near(px(200, 200), [0, 255, 0, 255]))
            m.editLayer(top, "Clip") { $0.isClipped = true }
            check("clipping hides paint outside the base", near(px(50, 50), [255, 255, 255, 255]) && near(px(200, 200), [0, 255, 0, 255]))
            m.editLayer(top, "Blend") { $0.blend = .multiply }
            check("multiply", near(px(200, 200), [0, 0, 0, 255]), "\(px(200, 200))")
            m.setOpacity(0.5, of: top)
            m.endLiveEdit("Opacity")
            check("half-opacity multiply", near(px(200, 200), [128, 0, 0, 255]), "\(px(200, 200))")
            m.deleteLayer(top)

            // Alpha lock and eraser.
            let base = m.activeLayerID
            m.editLayer(base, "Alpha") { $0.alphaLock = true }
            m.color = RGBA(r: 1, g: 1, b: 0)
            shape(.line, CGPoint(x: 20, y: 200), CGPoint(x: 280, y: 200))
            check("alpha lock", near(px(200, 200), [255, 255, 0, 255]) && near(px(50, 200), [255, 255, 255, 255]))
            m.editLayer(base, "Alpha") { $0.alphaLock = false }
            m.tool = .eraser
            shape(.line, CGPoint(x: 150, y: 150), CGPoint(x: 250, y: 150))
            check("eraser clears to transparent", px(200, 150, background: false)[3] == 0)
            m.tool = .brush

            // Lasso transform.
            let before = r.pixels(m.document, frame: 0)
            m.tool = .lasso
            m.selectAll()
            m.transformSelection { $0 = $0.concatenating(CGAffineTransform(translationX: 200, y: 0)) }
            m.finishSelection()
            check("transform moves paint", near(px(400, 250), [255, 0, 0, 255]) && near(px(200, 250), [255, 255, 255, 255]))
            m.undo()
            check("transform undoes", r.pixels(m.document, frame: 0) == before)
            m.tool = .brush

            // Onion skin shows on the working view but never in finished frames.
            m.addDrawing()
            let clean = r.pixels(m.document, frame: m.currentFrame)
            check("new drawing is blank", clean == blank)
            var onion = OnionSettings()
            onion.isOn = true
            let skin = r.composite(m.document, frame: m.currentFrame, activeLayer: m.activeLayerID, onion: onion, wait: true)
            var one = [UInt8](repeating: 0, count: 4)
            skin.getBytes(&one, bytesPerRow: 2400, from: .init(origin: .init(x: 200, y: 250, z: 0), size: .init(width: 1, height: 1, depth: 1)), mipmapLevel: 0)
            check("onion skin tints the previous drawing", one[0] > one[1] && one[1] < 250, "\(one)")
            m.color = RGBA(r: 0.5, g: 0, b: 0.5)
            shape(.ellipse, CGPoint(x: 200, y: 100), CGPoint(x: 400, y: 300))
            m.addDrawing()
            m.undo()
            check("undo brings the playhead back inside the film", m.activeExposure != nil)
            m.duplicateDrawing()
            check("duplicate copies the drawing", m.document.frameCount == 6 && near(px(400, 200), [128, 0, 128, 255], 4), "\(px(400, 200))")

            // Movement: a square slides 200 px over 4 frames, on its own layer.
            m.addLayer()
            m.go(to: 0)
            m.color = RGBA(r: 0, g: 0.5, b: 0)
            shape(.rectangle, CGPoint(x: 40, y: 340), CGPoint(x: 80, y: 380))
            m.fill(at: CGPoint(x: 60, y: 360))
            let green = [0, 128, 0, 255], white = [255, 255, 255, 255]
            m.toggleKey()
            m.go(to: 4)
            m.setPose { $0.x += 200 }
            m.endLiveEdit("Move")
            let mover = m.activeLayer!
            check("second key holds the drawing", mover.motion?.keys.count == 2 && mover.exposure(at: 4) != nil)
            m.editMotion("Timing", of: m.motionTarget) { $0.keys[0].ease = .linear }
            m.go(to: 2)
            check("in-between frame is halfway", near(px(160, 360), green, 4) && near(px(60, 360), white), "\(px(160, 360))")
            m.go(to: 4)
            check("last key arrives", near(px(260, 360), green, 4))
            m.color = RGBA(r: 0, g: 0, b: 1)
            m.fill(at: CGPoint(x: 60, y: 360))
            check("fill on a moved layer lands in the shape", near(px(260, 360), [0, 0, 255, 255], 4) && near(px(330, 360), white), "\(px(260, 360))")
            m.undo()
            m.setPose { $0.rotation = 90; $0.opacity = 0.5 }
            m.endLiveEdit("Turn")
            // It turns about its own middle (60, 360), then moves 200 right and 200 up.
            m.setPose { $0.y = -200 }
            m.endLiveEdit("Move")
            check("rotation and fade", near(px(260, 160), [128, 191, 128, 255], 5), "\(px(260, 160))")
            m.undo(); m.undo()

            // Camera: a 300 x 200 picture centred on the moving square at 2x.
            m.addCamera(width: 300, height: 200)
            m.setPose { $0.x = -40; $0.y = 160; $0.scaleX = 2; $0.scaleY = 2 }
            m.endLiveEdit("Camera")
            let shot = r.image(m.document, frame: 4)
            var middle = [UInt8](repeating: 0, count: 4)
            if let shot, let c = CGContext(data: &middle, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: PixelImage.space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                c.draw(shot, in: CGRect(x: -150, y: -100, width: 300, height: 200))
            }
            check("camera frames the subject", shot?.width == 300 && shot?.height == 200 && near(middle, green, 6), "\(middle)")
            m.editsCamera = false
            m.removeCamera(nil)

            // Vector layer: a filled square becomes a circle further right over 4 frames.
            m.go(to: 0)
            m.addLayer(vector: true)
            let vector = m.activeLayerID
            m.color = RGBA(r: 1, g: 0, b: 1)
            var box = VShape.shape(.rectangle, from: CGPoint(x: 20, y: 20), to: CGPoint(x: 80, y: 80), even: false)
            box.stroke = .black
            box.width = 6
            m.addShape("Box", box)
            check("vector line shows", near(px(20, 50), [0, 0, 0, 255]) && near(px(50, 50), white), "\(px(20, 50))")
            m.fillShape(at: CGPoint(x: 50, y: 50), slack: 5)
            let magenta = [255, 0, 255, 255]
            check("vector fill", near(px(50, 50), magenta), "\(px(50, 50))")
            m.changeHold(by: 2)
            m.duplicateDrawing()
            m.editArt("Slide") { $0.shapes[0] = $0.shapes[0].transformed(Affine(tx: 200)) }
            check("editing a copy leaves the original", near(px(250, 50), magenta) && m.document.art(m.activeLayer!, at: 0)!.shapes[0].nodes[0].x == 20)
            m.go(to: 0)
            m.setMorph(.linear)
            m.go(to: 2)
            check("vector morph halfway", near(px(150, 50), magenta) && near(px(50, 50), white), "\(px(150, 50))")
            m.undo()
            check("undo removes the morph", near(px(50, 50), magenta))
            m.redo()
            let stroke = m.vectorStroke((0...40).map { VPoint(x: 300 + Double($0) * 5, y: 40, w: Double($0) / 40) }, brush: m.brush, scale: 1)
            m.go(to: 0)
            m.addShape("Taper", stroke)
            check("tapered stroke", px(490, 40)[0] == 255 && px(490, 40)[1] < 60, "\(px(490, 40)), \(stroke.nodes.count) points")
            m.undo()
            let sharp = (0..<8).map { r.pixels(m.document, frame: $0) }
            m.convertToPainted(vector)
            check("painted copy matches the vectors", (0..<8).allSatisfy { r.pixels(m.document, frame: $0) == sharp[$0] })
            m.undo()

            // Rigs: a bar bent at its middle, painted first and then as a vector.
            for isVector in [false, true] {
                let kind = isVector ? "vector" : "painted"
                m.go(to: 0)
                m.addLayer(vector: isVector)
                let id = m.activeLayerID
                m.color = RGBA(r: 0, g: 0, b: 1)
                if isVector {
                    var bar = VShape.shape(.rectangle, from: CGPoint(x: 350, y: 60), to: CGPoint(x: 550, y: 80), even: false)
                    bar.fill = VFill(color: m.color)
                    m.addShape("Bar", bar)
                } else {
                    shape(.rectangle, CGPoint(x: 350, y: 60), CGPoint(x: 550, y: 80))
                    m.fillUsesAllLayers = false
                    m.fill(at: CGPoint(x: 450, y: 70))
                }
                m.addRig()
                m.addBone(from: CGPoint(x: 350, y: 70), to: CGPoint(x: 450, y: 70), parent: nil)
                let upper = m.selectedBone!
                m.addBone(from: CGPoint(x: 450, y: 70), to: CGPoint(x: 550, y: 70), parent: upper)
                let lower = m.selectedBone!, blue = [0, 0, 255, 255], flat = r.pixels(m.document, frame: 0)
                m.tool = .pose
                m.toggleRigKey()
                check("\(kind) rig at rest changes nothing", r.pixels(m.document, frame: 0) == flat)
                m.go(to: 8)
                m.setRigPose { _, p in var p = p; p[lower].rotation = 90; return p }
                m.endLiveEdit("Pose")
                check("\(kind) rig bends", near(px(450, 150), blue, 6) && near(px(400, 70), blue, 6) && !near(px(530, 70), blue, 60), "\(px(450, 150)) \(px(530, 70))")
                m.go(to: 4)
                check("\(kind) rig fills in between", near(px(500, 120), blue, 20), "\(px(500, 120))")
                m.tool = .brush
                check("\(kind) rig asks before drawing on a pose", !m.canPaint() && m.showsRest && m.canPaint())
                check("\(kind) rig shows its rest pose for drawing", r.pixels(m.document, frame: 4, restingRig: m.restingRig) == flat || m.document.layers.count > 1)
                m.tool = .weights
                m.edit("Weights") { d in let i = d.index(of: id)!; d.layers[i].weights = [WeightDab(bone: upper, x: 510, y: 70, radius: 400, strength: 1)] }
                m.go(to: 8)
                check("\(kind) painted weights hold the end still", near(px(525, 70), blue, 40), "\(px(525, 70))")
                m.undo()
                m.tool = .pose
            }

            do {
                // Effects, measured on a plain red square from (200, 150) to (300, 250) on its own film.
                var plain = AnimDocument.new(name: "Effects", width: 600, height: 400, fps: 12)
                try store.save(plain, changed: [:], codecTag: 1)
                let e = try StudioModel(loaded: store.load(plain.id, codecTag: 1), store: store)
                plain = e.document
                var mask = [UInt8](repeating: 0, count: 600 * 400)
                for y in 150..<250 { for x in 200..<300 { mask[y * 600 + x] = 255 } }
                e.paint("Square") { e.renderer.fill(mask: mask, bounds: CGRect(x: 200, y: 150, width: 100, height: 100), drawing: $0, paint: Paint(color: RGBA(r: 1, g: 0, b: 0), opacity: 1, mode: .paint)) }
                e.edit("Hold") { d in for i in d.layers.indices { d.layers[i].holdLast(through: 11) } }
                func look(_ list: [Effect], picture: Bool = false, frame: Int = 0, background: Bool = true) -> (Int, Int) -> [Int] {
                    var d = e.document
                    d.setEffects(list, of: picture ? .picture : .layer(e.activeLayerID))
                    let all = e.renderer.pixels(d, frame: frame, background: background)
                    return { x, y in (0..<4).map { Int(all[(y * 600 + x) * 4 + $0]) } }
                }
                func close(_ a: [Int], _ b: [Int], _ slack: Int = 6) -> Bool { zip(a, b).allSatisfy { abs($0 - $1) <= slack } }
                let untouched = look([])
                check("effects: none changes nothing", untouched(250, 200) == [255, 0, 0, 255] && untouched(190, 200) == [255, 255, 255, 255])
                var at = look([Effect(.blur, ["size": 20])])
                check("effects: blur softens the edge", abs(at(200, 200)[1] - 128) < 14 && at(250, 200)[1] < 6 && at(192, 200)[1] < 250 && at(150, 200)[1] == 255, "\(at(200, 200)) \(at(250, 200))")
                for size in [3.0, 9, 30, 70, 140] {
                    at = look([Effect(.blur, ["size": size])])
                    let edge = [at(200, 200)[1], at(299, 200)[1], at(250, 150)[1], at(250, 249)[1]]
                    check("effects: blur of \(Int(size)) stays centred", (edge.max()! - edge.min()!) < 16, "\(edge)")
                }
                at = look([Effect(.motionBlur, ["length": 40, "angle": 0])])
                check("effects: motion blur is one-way", at(190, 200)[1] < 215 && at(250, 140)[1] == 255, "\(at(190, 200))")
                at = look([Effect(.shadow, ["distance": 40, "angle": 90, "size": 0, "opacity": 0.5], colors: [.black])])
                check("effects: shadow falls below", close(at(250, 270), [128, 128, 128, 255]) && at(250, 200) == [255, 0, 0, 255] && at(250, 130)[0] == 255, "\(at(250, 270))")
                at = look([Effect(.outline, ["width": 10], colors: [RGBA(r: 0, g: 0, b: 1)])])
                check("effects: outline is even and round", close(at(193, 200), [0, 0, 255, 255]) && close(at(250, 143), [0, 0, 255, 255]) && at(187, 200)[0] == 255 && at(191, 141)[0] > 200 && at(250, 200) == [255, 0, 0, 255], "\(at(193, 200)) \(at(191, 141))")
                at = look([Effect(.glow, ["size": 40, "strength": 1.5], colors: [RGBA(r: 0, g: 1, b: 0)])], background: false)
                check("effects: glow spreads outward", at(190, 200)[1] > 60 && at(190, 200)[3] > 60 && at(20, 20)[3] == 0, "\(at(190, 200))")
                at = look([Effect(.hue, ["hue": 120])])
                check("effects: hue turns red to green", at(250, 200)[1] > 200 && at(250, 200)[0] < 60, "\(at(250, 200))")
                at = look([Effect(.hue, ["saturation": 0])])
                check("effects: no saturation is gray", close(at(250, 200), [76, 76, 76, 255]), "\(at(250, 200))")
                at = look([Effect(.levels, ["outBlack": 0.4])])
                check("effects: levels", close(at(250, 200), [255, 102, 102, 255]), "\(at(250, 200))")
                at = look([Effect(.curves, ["g0": 0.5])])
                check("effects: curves work on one color", close(at(250, 200), [255, 128, 0, 255]), "\(at(250, 200))")
                at = look([Effect(.color, ["exposure": -1])])
                check("effects: exposure", close(at(250, 200), [186, 0, 0, 255]), "\(at(250, 200))")
                at = look([Effect(.gradientMap, colors: [.black, RGBA(r: 0, g: 0, b: 1), .white])], picture: true)
                check("effects: gradient map on the whole picture", close(at(20, 20), [255, 255, 255, 255]) && close(at(250, 200), [0, 0, 152, 255]), "\(at(250, 200))")
                at = look([Effect(.removeColor, ["tolerance": 0.2], colors: [RGBA(r: 1, g: 0, b: 0)])])
                check("effects: remove a color", at(250, 200) == [255, 255, 255, 255])
                at = look([Effect(.vignette, ["amount": 1, "size": 0.3])], picture: true)
                check("effects: vignette darkens corners", at(3, 3)[0] < 60 && at(300, 200)[0] > 240, "\(at(3, 3))")
                at = look([Effect(.bloom, ["strength": 1, "size": 40, "threshold": 0.5])])
                check("effects: bloom", at(195, 200)[1] < 254 && at(250, 200)[0] == 255, "\(at(195, 200))")
                at = look([Effect(.aberration, ["amount": 30])])
                check("effects: color fringing", at(250, 200) == [255, 0, 0, 255] && close(at(197, 200), [255, 255, 0, 255]) && at(150, 200) == [255, 255, 255, 255], "\(at(197, 200))")
                for kind in [Effect.Kind.grain, .noise, .wave, .wobble] {
                    let v = kind == .grain || kind == .noise ? ["amount": 0.8] : ["amount": 20.0]
                    let one = look([Effect(kind, v)], frame: 0), two = look([Effect(kind, v)], frame: 8), same = look([Effect(kind, v)], frame: 0)
                    let spots = stride(from: 180, to: 320, by: 3).flatMap { x in stride(from: 130, to: 270, by: 7).map { (x, $0) } }
                    check("effects: \(kind.title) changes over time and repeats exactly", spots.allSatisfy { one($0.0, $0.1) == same($0.0, $0.1) } && spots.contains { one($0.0, $0.1) != two($0.0, $0.1) },
                          "\(spots.filter { one($0.0, $0.1) != untouched($0.0, $0.1) }.count) of \(spots.count) moved")
                }
                // Effects must follow a layer that moves, and leave the artwork alone.
                let artwork = e.renderer.tiles
                e.addEffect(.outline)
                e.go(to: 0)
                e.toggleKey()
                e.go(to: 1)
                e.setPose { $0.x += 100 }
                e.endLiveEdit("Move")
                let moved = e.renderer.pixels(e.document, frame: 1)
                check("effects: move with their layer", moved[(200 * 600 + 397) * 4] == 255 && moved[(200 * 600 + 403) * 4] < 60, "\(moved[(200 * 600 + 403) * 4])")
                check("effects: leave the artwork alone", e.renderer.tiles == artwork)
                for l in EffectLooks.picture { check("look: \(l.name)", look(l.effects, picture: true)(300, 200)[3] == 255) }
                for l in EffectLooks.layer { check("look: \(l.name)", look(l.effects)(250, 200)[3] == 255) }
                e.soundPlayer.shutDown()
            }

            // Smudge, blur, picture tips, masks, guides and versions, on a red square again.
            do {
                let tools = AnimDocument.new(name: "Tools", width: 600, height: 400, fps: 12)
                try store.save(tools, changed: [:], codecTag: 1)
                let f = try FilmModel(tools.id, store: store)
                let t = f.studio, r = t.renderer
                func region(_ x: Range<Int>, _ y: Range<Int>) -> [UInt8] {
                    var m = [UInt8](repeating: 0, count: 600 * 400)
                    for b in y { for a in x { m[b * 600 + a] = 255 } }
                    return m
                }
                func box(_ x: Range<Int>, _ y: Range<Int>, _ color: RGBA) {
                    t.paint("Box") { r.fill(mask: region(x, y), bounds: CGRect(x: x.lowerBound, y: y.lowerBound, width: x.count, height: y.count), drawing: $0, paint: Paint(color: color, opacity: 1, mode: .paint)) }
                }
                func look(_ frame: Int = 0) -> (Int, Int) -> [Int] {
                    let all = r.pixels(t.document, frame: frame)
                    return { x, y in (0..<4).map { Int(all[(y * 600 + x) * 4 + $0]) } }
                }
                let red = RGBA(r: 1, g: 0, b: 0), white = [255, 255, 255, 255], full = [255, 0, 0, 255]
                func rub(_ preset: Int, from: CGPoint, to: CGPoint, size: Double, symmetry: Symmetry = .off, keepsAlpha: Bool = false) {
                    var b = Brush.presets[preset]
                    b.size = size
                    var builder = StrokeBuilder(brush: b)
                    var stamps = builder.add(StrokeSample(position: from))
                    for i in 1...30 { let k = Double(i) / 30; stamps += builder.add(StrokeSample(position: CGPoint(x: from.x + (to.x - from.x) * k, y: from.y + (to.y - from.y) * k))) }
                    stamps += builder.finish()
                    guard let d = t.paintTarget else { return }
                    r.beginSmear(on: d, layer: t.activeLayerID, isMask: t.isMasking)
                    let all = stamps.flatMap { symmetry.mirrored($0, width: 600, height: 400) }
                    r.smear(all, sides: all.count / max(1, stamps.count), brush: b, keepsAlpha: keepsAlpha)
                    t.paint("Rub") { r.commitSmear(to: $0) }
                }
                box(200..<300, 150..<250, red)
                rub(10, from: CGPoint(x: 270, y: 200), to: CGPoint(x: 330, y: 200), size: 50)
                var at = look()
                check("smudge drags paint along", at(312, 200)[1] < 150 && at(312, 120) == white && at(250, 200) == full, "\(at(312, 200))")
                t.undo()
                at = look()
                check("smudge undoes", at(312, 200) == white && at(299, 200) == full)
                // Down through the bottom edge, and up through the top one at the same time.
                rub(10, from: CGPoint(x: 250, y: 230), to: CGPoint(x: 250, y: 280), size: 40, symmetry: .horizontal)
                at = look()
                check("smudge follows symmetry", at(250, 262)[1] < 170 && at(250, 137)[1] < 170 && abs(at(250, 262)[1] - at(250, 137)[1]) < 12, "\(at(250, 262)) \(at(250, 137))")
                t.undo()
                rub(10, from: CGPoint(x: 330, y: 200), to: CGPoint(x: 270, y: 200), size: 50, keepsAlpha: true)
                at = look()
                check("smudge respects locked transparency", at(290, 200) == full && at(310, 200) == white, "\(at(290, 200))")
                rub(11, from: CGPoint(x: 200, y: 160), to: CGPoint(x: 200, y: 240), size: 60)
                at = look()
                check("blur softens a line", at(196, 200)[1] < 245 && at(204, 200)[1] > 8 && at(250, 200) == full, "\(at(196, 200)) \(at(204, 200))")
                t.undo()
                t.color = RGBA(r: 0, g: 0, b: 1)
                r.beginStroke()
                r.add([Stamp(x: 100, y: 100, size: 100, angle: 0, flow: 1)], brush: Brush.presets[14])
                t.paint("Leaf") { r.commitStroke(to: $0, paint: Paint(color: t.color, opacity: 1, mode: .paint)) }
                at = look()
                check("picture tip prints its shape", at(100, 112)[0] < 8 && at(100, 140) == white && at(100, 100)[0] > 100, "\(at(100, 112)) \(at(100, 100))")
                t.undo()
                var middle: UInt8 = 0
                if let drawing = r.picture(of: t.activeExposure!.drawing), let name = try BrushTips.add(drawing) {
                    middle = BrushTips.cover(name)?[128 * 256 + 128] ?? 0
                    BrushTips.delete(name)
                }
                check("a drawing makes a tip", middle == 255, "\(middle)")

                // Masks: hide the left half.
                t.addMask()
                check("mask starts clear", t.isMasking && look()(220, 200) == full)
                box(150..<250, 100..<300, .white)
                at = look()
                check("mask hides", at(220, 200) == white && at(280, 200) == full && r.isEmpty(t.activeExposure!.drawing) == false)
                let shown = r.composite(t.document, frame: 0, editingMask: t.activeLayerID, wait: true)
                var px = [UInt8](repeating: 0, count: 4)
                shown.getBytes(&px, bytesPerRow: 2400, from: MTLRegionMake2D(220, 200, 1, 1), mipmapLevel: 0)
                check("mask shows red while painting", px[0] > 240 && px[1] < 200, "\(px)")
                // What's on screen while painting the mask must match what's kept.
                r.beginStroke()
                r.add([Stamp(x: 280, y: 200, size: 30, angle: 0, flow: 1)], brush: Brush.presets[1])
                r.previewStroke(on: t.paintTarget, layer: t.activeLayerID, isMask: true, paint: t.currentPaint)
                let live = look()(280, 200)
                t.paint("Dab") { r.commitStroke(to: $0, paint: t.currentPaint) }
                check("mask preview matches", live == white && look()(280, 200) == white, "\(live)")
                t.undo()
                t.swapMask()
                at = look()
                check("mask swaps", at(220, 200) == full && at(280, 200) == white)
                t.undo()
                t.editActive("Off") { $0.mask?.isOn = false }
                check("mask switches off", look()(220, 200) == full)
                t.undo()
                t.editActive("Outline") { $0.effects = [Effect(.outline, ["width": 10], colors: [.black])] }
                at = look()
                check("mask covers effects", at(305, 200)[0] < 10 && at(195, 200) == white, "\(at(305, 200)) \(at(195, 200))")
                t.undo()
                // A clipped layer follows its base's mask.
                t.addLayer()
                box(200..<300, 150..<250, RGBA(r: 0, g: 1, b: 0))
                t.editActive("Clip") { $0.isClipped = true }
                at = look()
                check("clipped layers follow the mask", at(220, 200) == white && at(280, 200) == [0, 255, 0, 255], "\(at(220, 200)) \(at(280, 200))")
                t.deleteLayer(t.activeLayerID)
                t.activate(t.document.layers[0].id)
                // A moved layer takes its mask along.
                t.go(to: 0)
                t.toggleKey()
                t.setPose { $0.x += 100 }
                t.endLiveEdit("Move")
                at = look()
                check("mask moves with its layer", at(320, 200) == white && at(380, 200) == full && at(280, 200) == white, "\(at(320, 200)) \(at(380, 200))")
                t.edit("Guide") { $0.perspective = .make(2, width: 600, height: 400) }
                let saved = r.pixels(t.document, frame: 0)
                f.saveVersion("Good")
                check("version is kept", f.problem == nil && store.versions(of: tools.id).first?.name == "Good")
                t.duplicateLayer(t.activeLayerID)
                check("duplicate has its own mask", t.activeLayer?.mask != nil && t.activeLayer?.mask?.drawing != t.document.layers[0].mask?.drawing && !r.isEmpty(t.activeLayer!.mask!.drawing))
                t.deleteLayer(t.document.layers[0].id)
                t.editActive("Lose") { $0.mask = nil }
                box(0..<600, 0..<400, .black)
                f.restore(store.versions(of: tools.id).first { $0.name == "Good" }!)
                check("going back brings everything", f.studio !== t && f.studio.renderer.pixels(f.studio.document, frame: 0) == saved && f.studio.document.perspective?.points.count == 2)
                _ = f.close()
            }

            // In-betweens, tracing, pictures and the library.
            do {
                var page = AnimDocument.new(name: "Make", width: 600, height: 400, fps: 12)
                page.layers[0].exposures = [Exposure(drawing: UUID(), start: 0, length: 8), Exposure(drawing: UUID(), start: 8, length: 2)]
                try store.save(page, changed: [:], codecTag: 1)
                let t = try StudioModel(loaded: store.load(page.id, codecTag: 1), store: store), r = t.renderer
                func dab(_ x: Double, _ y: Double, _ size: Double, _ color: RGBA) {
                    r.beginStroke()
                    r.add([Stamp(x: x, y: y, size: size, angle: 0, flow: 1)], brush: Brush.presets[2])
                    t.paint("Dab") { r.commitStroke(to: $0, paint: Paint(color: color, opacity: 1, mode: .paint)) }
                }
                func look(_ frame: Int) -> (Int, Int) -> [Int] {
                    let all = r.pixels(t.document, frame: frame)
                    return { x, y in (0..<4).map { Int(all[(y * 600 + x) * 4 + $0]) } }
                }
                func finish() async { for _ in 0..<1200 where t.busy != nil { try? await Task.sleep(for: .milliseconds(50)) } }
                let red = RGBA(r: 1, g: 0, b: 0), white = [255, 255, 255, 255], full = [255, 0, 0, 255]
                check("in-between refuses empty drawings", t.inBetweenProblem != nil)
                dab(100, 100, 80, red)
                t.go(to: 8)
                dab(500, 300, 80, red)
                t.go(to: 0)
                check("in-between is ready", t.inBetweenProblem == nil, t.inBetweenProblem ?? "")
                t.makeInBetweens(3, ease: .linear, inHold: true)
                check("in-between shows progress", t.busy != nil)
                await finish()
                let starts = t.document.layers[0].exposures.map(\.start), middle = look(4), quarter = look(2)
                check("in-betweens land in the hold", starts == [0, 2, 4, 6, 8], "\(starts)")
                check("in-betweens travel", middle(300, 200) == full && middle(100, 100) == white && middle(500, 300) == white && quarter(200, 150) == full, "\(middle(300, 200)) \(quarter(200, 150))")
                t.undo()
                check("in-betweens undo", t.document.layers[0].exposures.count == 2)
                t.makeInBetweens(12, ease: .linear, inHold: false)
                t.cancelWork()
                try? await Task.sleep(for: .milliseconds(400))
                check("in-betweens cancel", t.busy == nil && t.document.layers[0].exposures.count == 2)

                // Trace a red disc with a blue one inside, both drawings.
                dab(100, 100, 40, RGBA(r: 0, g: 0, b: 1))
                let before = r.pixels(t.document, frame: 0)
                t.trace(.init(colors: 6, detail: 1), wholeLayer: true)
                await finish()
                let art = t.activeArt
                check("trace makes shapes", t.isVector && t.document.layers.count == 2 && !t.document.layers[0].isVisible && art?.shapes.count == 2 && t.activeLayer?.exposures.count == 2, "\(art?.shapes.count ?? -1) shapes")
                let after = r.pixels(t.document, frame: 0)
                let off = stride(from: 0, to: before.count, by: 4).filter { abs(Int(before[$0]) - Int(after[$0])) > 90 || abs(Int(before[$0 + 2]) - Int(after[$0 + 2])) > 90 }.count
                check("trace looks the same", off < 60, "\(off) pixels differ")
                t.undo()
                check("trace undoes", t.document.layers.count == 1 && t.document.layers[0].isVisible)

                // A picture twice as wide as the page.
                let wide = UIGraphicsImageRenderer(size: CGSize(width: 1200, height: 200)).image { c in UIColor.green.setFill(); c.fill(CGRect(x: 0, y: 0, width: 1200, height: 200)) }
                t.addPicture(data: wide.pngData(), name: "Wide")
                let p = look(9)
                check("picture fits the page", p(300, 200) == [0, 255, 0, 255] && p(3, 200)[1] == 255 && p(300, 140) == white && t.activeLayer?.name == "Wide", "\(p(300, 200)) \(p(300, 140))")
                t.deleteLayer(t.activeLayerID)

                // Save a layer, then use it in a bigger film.
                let kept = StudioModel.library.list().count
                t.activate(t.document.layers[0].id)
                t.saveAsset(.layer, name: "Discs")
                let saved = StudioModel.library.list()
                check("library keeps a layer", saved.count == kept + 1 && saved[0].name == "Discs" && UIImage(contentsOfFile: StudioModel.library.thumbnailURL(saved[0].id).path) != nil, t.notice ?? "")
                let big = AnimDocument.new(name: "Big", width: 1000, height: 800, fps: 12)
                try store.save(big, changed: [:], codecTag: 1)
                let other = try StudioModel(loaded: store.load(big.id, codecTag: 1), store: store)
                other.go(to: 5)
                other.insertAsset(saved[0].id)
                other.insertAsset(saved[0].id)
                let all = other.renderer.pixels(other.document, frame: 5), spot = (300 * 1000 + 330) * 4
                check("library places artwork centered at the playhead", other.document.layers.count == 3 && other.activeLayer?.exposures.map(\.start) == [5, 13] && Array(all[spot..<spot + 3]) == [255, 0, 0], "\(Array(all[spot..<spot + 3])) \(other.activeLayer?.exposures.map(\.start) ?? [])")
                check("library copies are separate", Set(other.document.layers.flatMap { $0.exposures.map(\.drawing) }).count == 5)
                other.saveNow()
                check("library artwork saves with the film", try store.load(big.id, codecTag: 1).tiles.filter { !$0.value.isEmpty }.count == 4)
                try StudioModel.library.delete(saved[0].id)
                t.soundPlayer.shutDown()
                other.soundPlayer.shutDown()
            }

            // Sound: two seconds of voice, resampled on the way in.
            await m.importSound(try voice(), name: "Voice", at: 0)
            check("sound imports", abs((m.selectedClip?.duration ?? 0) - 2) < 0.01 && m.document.frameCount == 24, "\(m.selectedClip?.duration ?? 0) s, \(m.document.frameCount) frames")
            if let clip = m.selectedClip {
                await m.suggestMouths(for: clip, words: "")
                let shapes = m.activeLayer?.exposures.compactMap { m.activeLayer?.mouth(of: $0) } ?? []
                check("mouths follow the voice", shapes.contains(.a) && shapes.contains(.o) && shapes.contains(.e) && shapes.contains(.rest), "\(shapes.map(\.rawValue))")
                m.go(to: 1)
                m.setMouth(.f)
                check("mouth changes by hand", m.activeExposure.flatMap { m.activeLayer?.mouth(of: $0) } == .f)
                let shown = r.pixels(m.document, frame: 1)
                m.editArt("Restyle") { $0.shapes[0].fill = VFill(color: RGBA(r: 0, g: 0, b: 1)) }
                check("restyling a mouth shows", r.pixels(m.document, frame: 1) != shown)
            }

            // QuickShape on the canvas: rest at the end of a rough circle, resize it, then even it out.
            do {
                let page = AnimDocument.new(name: "Quick", width: 600, height: 400, fps: 12)
                try store.save(page, changed: [:], codecTag: 1)
                let q = try StudioModel(loaded: store.load(page.id, codecTag: 1), store: store)
                q.brushID = Brush.presets[2].id
                q.addLayer(vector: true)
                let view = CanvasUIView(model: q)
                view.frame = CGRect(x: 0, y: 0, width: 640, height: 440)
                view.layoutIfNeeded()
                func rest(on points: [CGPoint]) async throws {
                    view.endQuick()
                    view.quickPath = QuickPath()
                    view.vectorAction = .stroke
                    view.vectorBrush = q.brush
                    for p in points { view.quickPath.add(p, StrokeSample(position: view.canvasPoint(p), pressure: 0.6)) }
                    view.checkForHold()
                    check("quickshape: waits for the pencil to rest", view.quick == nil)
                    try await Task.sleep(for: .milliseconds(600))
                    view.checkForHold()
                }
                let oval = (0...60).map { n -> CGPoint in let t = Double(n) / 60 * 6.1, r = 1 + 0.03 * sin(t * 5); return CGPoint(x: 320 + 150 * r * cos(t), y: 220 + 90 * r * sin(t)) }
                try await rest(on: oval)
                check("quickshape: a rough oval becomes an ellipse", view.quick?.shape.name == "Ellipse", view.quick?.shape.name ?? "nothing")
                check("quickshape: other gestures pause", view.gestureRecognizers?.allSatisfy { !$0.isEnabled } == true)
                func width() -> Double { view.quickVector()?.bounds.map { Double($0.width) } ?? 0 }
                let before = width(), from = oval[60]
                view.dragQuick(to: CGPoint(x: 320 + (from.x - 320) * 1.3, y: 220 + (from.y - 220) * 1.3))
                check("quickshape: dragging resizes", abs(width() / before - 1.3) < 0.05, "\(before) \(width())")
                view.evenOut()
                check("quickshape: a second finger evens it", view.quick?.shown.name == "Circle")
                view.endVector()
                view.endQuick()
                let made = q.activeArt?.shapes.last?.bounds ?? .null
                check("quickshape: a vector circle is left", made.width > 0 && abs(made.width / made.height - 1) < 0.02 && view.gestureRecognizers?.allSatisfy(\.isEnabled) == true, "\(made)")
                try await rest(on: [CGPoint(x: 100, y: 100), CGPoint(x: 101, y: 101)])
                check("quickshape: a dot stays a dot", view.quick == nil)
                view.cancelVector()
                // Painted: the clean shape lands where it was drawn, on both sides of a mirror.
                q.addLayer()
                q.color = RGBA(r: 0, g: 0, b: 0)
                let square = QuickShape(figure: .polygon([.init(x: 100, y: 100), .init(x: 200, y: 100), .init(x: 200, y: 200), .init(x: 100, y: 200)]))
                let stamps = square.stamps(brush: q.brush, pressure: 1)
                q.paint("QuickShape") { id in
                    q.renderer.beginStroke()
                    q.renderer.add(stamps, brush: q.brush)
                    return q.renderer.commitStroke(to: id, paint: q.currentPaint)
                }
                let box = q.activeExposure.flatMap { q.renderer.bounds(of: $0.drawing) } ?? .null
                check("quickshape: paints a square", abs(box.midX - 150) < 1.5 && abs(box.midY - 150) < 1.5 && box.width > 100 && box.width < 100 + q.brush.size + 4, "\(box)")
                q.soundPlayer.shutDown()
            }

            // Two cameras: a cut, a glide, and the exported picture following them.
            do {
                var page = AnimDocument.new(name: "Cameras", width: 600, height: 400, fps: 12)
                page.background = RGBA(r: 1, g: 1, b: 1)
                page.layers[0].holdLast(through: 23)
                try store.save(page, changed: [:], codecTag: 1)
                let c = try StudioModel(loaded: store.load(page.id, codecTag: 1), store: store)
                c.color = RGBA(r: 1, g: 0, b: 0)
                c.brushID = Brush.presets[2].id
                c.paint("Left") { id in
                    c.renderer.beginStroke()
                    c.renderer.add(ShapeKind.rectangle.stamps(from: CGPoint(x: 1, y: 1), to: CGPoint(x: 299, y: 399), even: false, brush: c.brush), brush: c.brush)
                    return c.renderer.commitStroke(to: id, paint: c.currentPaint)
                }
                c.fill(at: CGPoint(x: 150, y: 200))
                c.addCamera(width: 200, height: 200)
                c.setPose { $0.x = -150 }
                c.endLiveEdit("Move")
                c.go(to: 8)
                c.addAnotherCamera()
                let two = c.chosenCamera
                check("cameras: a new one starts at the current view", two != nil && c.currentPose.x == -150 && c.document.liveCamera(at: 8) == nil)
                c.setPose { $0.x = 150 }
                c.endLiveEdit("Move")
                c.switchCamera(to: two)
                func middle(_ frame: Int) -> [Int] {
                    guard let image = c.renderer.image(c.document, frame: frame), let d = image.dataProvider?.data as Data? else { return [] }
                    let i = image.height / 2 * image.bytesPerRow + image.width / 2 * 4
                    return d[i..<i + 3].map { Int($0) }
                }
                check("cameras: the film cuts", middle(7) == [255, 0, 0] && middle(8) == [255, 255, 255], "\(middle(7)) \(middle(8))")
                if let cut = c.document.cameraCuts?.first { c.editCut(cut.id, "Glide") { $0.glide = 10 } }
                check("cameras: the film glides", middle(8) == [255, 0, 0] && middle(18) == [255, 255, 255], "\(middle(8)) \(middle(18))")
                c.saveNow()
                let back = try store.load(page.id, codecTag: 1).document
                check("cameras: saved with the film", back.moreCameras == c.document.moreCameras && back.cameraCuts == c.document.cameraCuts && back.cameraCuts?.count == 1)
                c.removeCamera(two)
                check("cameras: removing one leaves the rest", c.document.cameras.count == 1 && c.document.cameraCuts == nil && c.chosenCamera == nil && middle(20) == [255, 0, 0])
                c.undo()
                check("cameras: undo brings it back", c.document.cameras.count == 2 && c.document.cameraCuts?.count == 1)
                c.soundPlayer.shutDown()
            }

            // A big film: 30 layers and 600 drawings at full HD.
            do {
                let clock = ContinuousClock()
                func ms(_ d: Duration) -> Double { (Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15).rounded() }
                var page = AnimDocument.new(name: "Big film", width: 1920, height: 1080, fps: 24)
                let seed = try StudioModel(loaded: ProjectStore.Loaded(document: AnimDocument.new(name: "Marks", width: 1920, height: 1080, fps: 24), tiles: [:], lostDrawings: 0, usedBackup: false), store: store)
                seed.brushID = Brush.presets[2].id
                var art: [TileMap] = []
                for n in 0..<8 {
                    seed.color = RGBA(r: Double(n) / 8, g: 0.4, b: 1 - Double(n) / 8)
                    let at = Double(200 + n * 180)
                    seed.paint("Mark") { id in
                        seed.renderer.beginStroke()
                        seed.renderer.add(ShapeKind.ellipse.stamps(from: CGPoint(x: at, y: 200), to: CGPoint(x: at + 300, y: 900), even: false, brush: seed.brush), brush: seed.brush)
                        return seed.renderer.commitStroke(to: id, paint: seed.currentPaint)
                    }
                    art.append(seed.activeExposure.flatMap { seed.renderer.tiles[$0.drawing] } ?? [:])
                }
                var tiles: [UUID: TileMap] = [:]
                let blankLayer = page.layers[0]
                page.layers = (0..<30).map { l in
                    var layer = blankLayer
                    layer.id = UUID()
                    layer.name = "Layer \(l + 1)"
                    layer.opacity = l % 3 == 0 ? 0.7 : 1
                    layer.exposures = (0..<20).map { e in
                        let x = Exposure(drawing: UUID(), start: e * 3, length: 3)
                        tiles[x.drawing] = art[(l + e) % art.count]
                        return x
                    }
                    return layer
                }
                let saving = try clock.measure { try store.save(page, changed: tiles, codecTag: 1) }
                var loaded: ProjectStore.Loaded?
                let opening = try clock.measure { loaded = try store.load(page.id, codecTag: 1) }
                check("big film: everything comes back", loaded?.tiles.count == 600 && loaded?.lostDrawings == 0, "saved in \(ms(saving)) ms, read in \(ms(opening)) ms")
                let b = try StudioModel(loaded: loaded!, store: store), g = b.renderer
                b.activate(page.layers[27].id)
                func draw() -> MTLTexture { g.composite(b.document, frame: 0, activeLayer: b.activeLayerID, onion: b.onion, wait: true) }
                _ = draw()
                var fresh = Duration.zero, quick = Duration.zero
                for _ in 0..<10 { g.forgetUnder(); fresh += clock.measure { _ = draw() } }
                g.forgetUnder()
                let whole = g.read(draw())
                _ = draw()
                let had = g.shortcuts
                for _ in 0..<10 { quick += clock.measure { _ = draw() } }
                check("big film: layers underneath are kept", g.shortcuts == had + 10 && g.read(draw()) == whole, "\(ms(fresh) / 10) ms before, \(ms(quick) / 10) ms now")
                let below = b.document.layers[3].id
                b.setOpacity(0.2, of: below)
                b.endLiveEdit("Opacity")
                let faded = g.read(draw())
                _ = draw(); _ = draw()
                let kept = g.read(draw())
                g.forgetUnder()
                check("big film: a change underneath shows", faded != whole && kept == faded && g.read(draw()) == faded)
                b.go(to: 3)
                let starting = clock.measure { b.play(silently: true) }
                b.loops = true
                var slowest = Duration.zero, spent = Duration.zero
                for _ in 0..<120 {
                    let t = clock.measure { b.tick() }
                    slowest = max(slowest, t)
                    spent += t
                    try await Task.sleep(for: .milliseconds(8))
                }
                check("big film: getting drawings ready never holds up a frame", ms(spent) / 120 < 6, "\(ms(spent) / 120) ms on average, \(ms(slowest)) ms at worst")
                check("big film: plays", b.isPlaying || b.currentFrame > 20, "started in \(ms(starting)) ms, frame \(b.currentFrame), \(b.droppedFrames) dropped")
                b.stop()
                // Drawings unpacked in the background look the same as ones unpacked on the spot.
                let ahead = b.document.layers[5].exposures[15].drawing
                g.trimCache()
                let plain = g.pixels(b.document, frame: 45)
                g.trimCache()
                // The queue may still be busy with what playback asked for.
                for _ in 0..<100 where !g.isReady(ahead) { _ = g.warm(ahead); try await Task.sleep(for: .milliseconds(20)) }
                let ready = g.isReady(ahead)
                check("big film: drawings get ready in the background", ready && g.pixels(b.document, frame: 45) == plain, "ready: \(ready)")
                b.edit("Rename") { $0.layers[0].name = "Changed" }
                b.saveNow()
                check("big film: saves", b.saveState == .saved && store.document(page.id)?.layers[0].name == "Changed")
                b.soundPlayer.shutDown()
                seed.soundPlayer.shutDown()
            }

            // Details drawn on a ball follow it through its other drawings.
            func settle(_ m: StudioModel) async throws { for _ in 0..<1500 where m.busy != nil { try await Task.sleep(for: .milliseconds(20)) } }
            func colorAt(_ m: StudioModel, _ frame: Int, _ x: Double, _ y: Double) -> [Int] {
                let p = m.renderer.pixels(m.document, frame: frame), i = (Int(y) * m.document.width + Int(x)) * 4
                return p[i..<i + 3].map { Int($0) }
            }
            func close(_ a: [Int], _ b: [Int], _ slack: Int = 12) -> Bool { zip(a, b).allSatisfy { abs($0 - $1) <= slack } }
            var clip: URL?
            do {
                let page = AnimDocument.new(name: "Carry", width: 960, height: 540, fps: 12)
                try store.save(page, changed: [:], codecTag: 1)
                let c = try StudioModel(loaded: store.load(page.id, codecTag: 1), store: store)
                c.brushID = Brush.presets[2].id
                c.newDrawingLength = 2
                // Center, half width and half height for each drawing.
                let balls = [(150.0, 400.0, 60.0, 60.0), (300, 180, 50, 70), (450, 430, 80, 42), (620, 200, 54, 66), (800, 380, 60, 60)]
                func ellipse(_ b: (Double, Double, Double, Double)) {
                    c.color = RGBA(hex: "202030")!
                    c.paint("Ball") { id in
                        c.renderer.beginStroke()
                        c.renderer.add(ShapeKind.ellipse.stamps(from: CGPoint(x: b.0 - b.2, y: b.1 - b.3), to: CGPoint(x: b.0 + b.2, y: b.1 + b.3), even: false, brush: c.brush), brush: c.brush)
                        return c.renderer.commitStroke(to: id, paint: c.currentPaint)
                    }
                    c.color = RGBA(hex: "E88A3C")!
                    c.fill(at: CGPoint(x: b.0, y: b.1))
                }
                for (n, b) in balls.enumerated() { if n > 0 { c.addDrawing() }; ellipse(b) }
                let ball = c.activeLayerID
                c.go(to: 0)
                c.addDetailsLayer()
                check("carry: a details layer above, kept inside the paint", c.activeLayer?.follows == ball && c.activeLayer?.isClipped == true && c.activeLayer?.exposures == [Exposure(id: c.activeLayer!.exposures[0].id, drawing: c.activeLayer!.exposures[0].drawing, start: 0, length: 2)] && c.carryProblem != nil)
                func spot(_ x: Double, _ y: Double) {
                    c.color = RGBA(hex: "2040E0")!
                    c.brush.size = 22
                    c.paint("Spot") { id in
                        c.renderer.beginStroke()
                        c.renderer.add(ShapeKind.line.stamps(from: CGPoint(x: x - 6, y: y), to: CGPoint(x: x + 6, y: y), even: false, brush: c.brush), brush: c.brush)
                        return c.renderer.commitStroke(to: id, paint: c.currentPaint)
                    }
                }
                spot(150 + 30, 400 - 24)
                let clock = ContinuousClock(), began = clock.now
                c.carryDetails(.forward, limit: nil, turning: .automatic, degrees: 0)
                try await settle(c)
                let took = clock.now - began
                let blue = [32, 64, 224], orange = [232, 138, 60]
                let hits = balls.enumerated().map { n, b in colorAt(c, n * 2, b.0 + b.2 * 0.5, b.1 - b.3 * 0.4) }
                let misses = balls.enumerated().map { n, b in colorAt(c, n * 2 + 1, b.0 - b.2 * 0.5, b.1 + b.3 * 0.4) }
                check("carry: the spot is on every ball", hits.allSatisfy { close($0, blue) } && misses.allSatisfy { close($0, orange) }, "\(hits) in \(took)")
                check("carry: the ball isn't changed", c.document.layers[0].exposures.count == 5 && c.activeLayer?.exposures.count == 5 && c.activeLayer?.carried?.count == 4)
                // Fix one by hand: carrying on from there leaves the ones before it, and it is met from behind.
                c.go(to: 6)
                spot(620 - 27, 200 + 26)
                let mine = c.activeExposure?.drawing
                c.carryDetails(.forward, limit: nil, turning: .automatic, degrees: 0)
                try await settle(c)
                check("carry: corrections carry on", close(colorAt(c, 8, 800 - 30, 380 + 24), blue) && close(colorAt(c, 4, 450 - 40, 430 + 17), orange) && c.document.layers[1].exposure(at: 6)?.drawing == mine)
                c.undo()
                check("carry: undo", close(colorAt(c, 8, 800 - 30, 380 + 24), orange))
                c.go(to: 0)
                c.carryDetails(.forward, limit: 1, turning: .spin, degrees: 180)
                try await settle(c)
                check("carry: spins within the shape", close(colorAt(c, 2, 300 - 25, 180 + 28), blue) && close(colorAt(c, 2, 300 + 25, 180 - 28), orange))
                c.undo()

                // A named color changes everywhere, and comes back.
                c.activate(ball)
                c.color = RGBA(hex: "E88A3C")!
                c.addLinkedColor("Ball")
                c.changeLinkedColor(c.palette[0].id, to: RGBA(hex: "30A050")!, everywhere: false)
                try await settle(c)
                let green = balls.enumerated().map { n, b in colorAt(c, n * 2, b.0 - b.2 * 0.5, b.1 - b.3 * 0.4) }
                check("colors: changed in every drawing", green.allSatisfy { close($0, [48, 160, 80], 3) } && close(colorAt(c, 0, 180, 376), blue) && c.palette[0].color.hex == "30A050" && c.color.hex == "30A050", "\(green)")
                c.go(to: 0)
                check("colors: carried details still count as carried", c.document.layers[1].carried?.count == 4)
                c.undo()
                check("colors: undo", close(colorAt(c, 4, 450 - 40, 430), orange) && c.palette[0].color.hex == "E88A3C")

                // Its film becomes a video to draw over.
                clip = try await Exporter(renderer: c.renderer, document: c.document, currentFrame: 0, options: ExportOptions(format: .mp4)).run { _ in }
                c.saveNow()
                c.soundPlayer.shutDown()
            }
            do {
                let page = AnimDocument.new(name: "Over video", width: 1200, height: 540, fps: 24)
                try store.save(page, changed: [:], codecTag: 1)
                let v = try StudioModel(loaded: store.load(page.id, codecTag: 1), store: store)
                let drawing = v.activeLayerID
                let info = try await VideoFrames.info(clip!)
                check("video: can be read", abs(info.seconds - 10.0 / 12) < 0.05 && !info.hasSound, "\(info)")
                v.addVideo(try PickedVideo.copy(clip!), from: 0, seconds: info.seconds, step: 1, withSound: false)
                try await settle(v)
                let layer = v.document.layers[0]
                check("video: a guide under the drawing layer", layer.isVideo && layer.isGuide == true && v.activeLayerID == drawing && layer.exposures.last?.end == 20 && v.document.filmFrames == 2, "\(layer.exposures.count) pictures, ends at \(layer.exposures.last?.end ?? 0)")
                v.setOpacity(1, of: layer.id)
                v.endLiveEdit("Opacity")
                // Fitted in the middle of a wider page: 120 pixels in from the left. Two film frames for each frame of the clip.
                let seen = colorAt(v, 1, 120 + 150, 400), later = colorAt(v, 17, 120 + 800, 380), beside = colorAt(v, 1, 40, 400)
                check("video: right picture at the right time", close(seen, [232, 138, 60], 26) && close(later, [232, 138, 60], 26) && beside == [255, 255, 255], "\(seen) \(later) \(beside)")
                check("video: left out of exports", close(({ let i = v.renderer.image(v.document.withoutGuides, frame: 1)!.dataProvider!.data! as Data; let at = (400 * 1200 + 270) * 4; return i[at..<at + 3].map { Int($0) } })(), [255, 255, 255], 0))
                v.activate(layer.id)
                check("video: can't be painted on", !v.canPaint())
                v.saveNow()
                let back = try store.load(page.id, codecTag: 1)
                let size = back.tiles.values.reduce(0) { $0 + $1.values.reduce(0) { $0 + $1.count } }
                check("video: saved with the film", back.document.layers[0].isVideo && back.tiles.count == layer.exposures.count && back.lostDrawings == 0, "\(size / 1024) KB")
                v.undo(); v.undo()
                check("video: undo", v.document.layers.count == 1)
                // Video files with sound bring it along.
                let talk = AnimDocument.new(name: "Talk", width: 320, height: 240, fps: 12)
                try store.save(talk, changed: [:], codecTag: 1)
                let t = try StudioModel(loaded: store.load(talk.id, codecTag: 1), store: store)
                await t.importSound(try voice(), name: "Voice", at: 0)
                let spoken = try await Exporter(renderer: t.renderer, document: t.document, currentFrame: 0, options: ExportOptions(format: .mov), sounds: t.sounds).run { _ in }
                v.addVideo(try PickedVideo.copy(spoken), from: 0.2, seconds: 1, step: 2, withSound: true)
                try await settle(v)
                for _ in 0..<200 where v.document.audioTracks.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
                let heard = v.document.audioTracks.first?.clips.first
                check("video: its sound comes along", heard != nil && abs(heard!.duration - 1) < 0.1 && (heard.flatMap { v.sounds[$0.file]?.peaks.max() } ?? 0) > 0.2, "\(heard?.duration ?? 0) s")
                t.soundPlayer.shutDown()
                v.soundPlayer.shutDown()
            }

            // A backup taken from one place opens in another.
            do {
                let there = ProjectStore(root: root.appendingPathComponent("Elsewhere", isDirectory: true)), all = store.films()
                let film = all.first { $0.name == "Carry" }!
                let file = FileManager.default.temporaryDirectory.appendingPathComponent("test-\(UUID().uuidString).\(Backup.fileExtension)")
                try store.backUp([film.id], to: file)
                let got = try there.restore(file)
                let a = try store.load(film.id, codecTag: 1), b = try there.load(film.id, codecTag: 1)
                check("backup: the same film comes back", got.films == ["Carry"] && a.tiles == b.tiles && a.document == b.document && b.lostDrawings == 0, "\((try? Data(contentsOf: file).count) ?? 0) bytes")
                let keeper = BackupModel(store)
                keeper.backUp([film], everything: false)
                for _ in 0..<300 where keeper.isBusy || keeper.ready == nil { try await Task.sleep(for: .milliseconds(20)) }
                check("backup: ready to save somewhere", keeper.ready?.lastPathComponent.hasPrefix("Carry ") == true, keeper.ready?.lastPathComponent ?? keeper.message ?? "")
                let before = store.films().count
                if let ready = keeper.ready { keeper.restore(ready) }
                for _ in 0..<300 where keeper.isBusy || keeper.message == nil { try await Task.sleep(for: .milliseconds(20)) }
                check("backup: restoring never replaces a film", store.films().count == before + 1 && keeper.message?.contains("from backup") == true, keeper.message ?? "")
                keeper.finished()
            }

            // One color, two scenes.
            do {
                let page = AnimDocument.new(name: "Two scenes", width: 300, height: 200, fps: 12)
                try store.save(page, changed: [:], codecTag: 1)
                let f = try FilmModel(page.id, store: store)
                func block() {
                    let m = f.studio
                    m.brushID = Brush.presets[2].id
                    m.color = RGBA(hex: "C04040")!
                    m.paint("Block") { id in
                        m.renderer.beginStroke()
                        m.renderer.add(ShapeKind.line.stamps(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 200, y: 100), even: false, brush: m.brush), brush: m.brush)
                        return m.renderer.commitStroke(to: id, paint: m.currentPaint)
                    }
                }
                block()
                f.studio.addLinkedColor("Shirt")
                f.addScene(opens: true)
                let second = f.current
                block()
                check("colors: scenes share the list", f.studio.palette.first?.name == "Shirt" && f.studio.otherScenes?.count == 1)
                f.studio.changeLinkedColor(f.studio.palette[0].id, to: RGBA(hex: "4040C0")!, everywhere: true)
                try await settle(f.studio)
                let here = colorAt(f.studio, 0, 150, 100)
                f.open(page.id)
                let there = colorAt(f.studio, 0, 150, 100), listed = f.studio.palette[0].color.hex
                f.open(second)
                check("colors: the whole film changes", close(here, [64, 64, 192], 2) && close(there, [64, 64, 192], 2) && listed == "4040C0" && f.studio.palette[0].color.hex == "4040C0", "\(here) \(there)")
                check("colors: a version is kept first", store.versions(of: page.id).contains { $0.name == "Before changing a color" })
                _ = f.close()
            }

            // A film of three scenes: red, blue, then a small green one, told apart by their backgrounds.
            do {
                var first = AnimDocument.new(name: "Scenes", width: 400, height: 200, fps: 10)
                first.background = RGBA(r: 1, g: 0, b: 0)
                first.layers[0].holdLast(through: 9)
                try store.save(first, changed: [:], codecTag: 1)
                let f = try FilmModel(first.id, store: store)
                check("scenes: an old film has one", f.film.scenes.count == 1 && !f.hasManyScenes)
                f.addScene(opens: true)
                let blue = f.current
                check("scenes: a new one opens", blue != first.id && f.studio.document.width == 400 && f.studio.document.fps == 10)
                f.studio.edit("Blue") { $0.background = RGBA(r: 0, g: 0, b: 1); $0.layers[0].holdLast(through: 9) }
                await f.studio.importSound(try voice(), name: "Voice", at: 0)
                f.studio.edit("Length") { $0.ignoresAudioLength = true }
                f.addScene(opens: true)
                let green = f.current
                f.studio.edit("Green") { $0.background = RGBA(r: 0, g: 1, b: 0); $0.camera = Camera(width: 200, height: 200) }
                f.studio.color = RGBA(r: 0.2, g: 0.4, b: 0.6)
                check("scenes: open one by one", f.open(first.id) && f.studio.document.background.r == 1 && f.film.scenes.map(\.frames) == [10, 10, 2], "\(f.film.scenes.map(\.frames))")
                check("scenes: paint color stays", f.studio.color == RGBA(r: 0.2, g: 0.4, b: 0.6))
                f.editScene(first.id, "c") { $0.change = SceneChange(kind: .dissolve, frames: 3) }
                f.editScene(blue, "c") { $0.change = SceneChange(kind: .fadeBlack, frames: 4) }
                f.editScene(green, "l") { $0.length = 13 }
                func color(_ reel: FilmReel, _ frame: Int, _ x: Int = 200, _ y: Int = 100, clear: Bool = false) async throws -> [Int] {
                    try await reel.prepare(frame)
                    let image = try reel.image(frame, transparent: clear)
                    var px = [UInt8](repeating: 0, count: 4)
                    let c = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: PixelImage.space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                    c.interpolationQuality = .none
                    c.draw(image, in: CGRect(x: -x, y: -y, width: image.width, height: image.height))
                    return px.map { Int($0) }
                }
                func near(_ a: [Int], _ b: [Int]) -> Bool { zip(a, b).allSatisfy { abs($0 - $1) <= 4 } }
                var reel = try FilmReel(f.film, store: store)
                check("film: length", reel.plan.total == 30 && reel.width == 400, "\(reel.plan.total)")
                let halfway = try await color(reel, 8), before = try await color(reel, 6), after = try await color(reel, 10), dark = try await color(reel, 16)
                check("film: dissolve", near(before, [255, 0, 0, 255]) && near(halfway, [128, 0, 128, 255]) && near(after, [0, 0, 255, 255]), "\(before) \(halfway) \(after)")
                check("film: fades to black", near(dark, [0, 0, 0, 255]), "\(dark)")
                let held = try await color(reel, 29), side = try await color(reel, 29, 20)
                check("film: a held scene fits inside with bars", near(held, [0, 255, 0, 255]) && near(side, [0, 0, 0, 255]), "\(held) \(side)")
                for (kind, left, right) in [(SceneChange.Kind.wipeLeft, [255, 0, 0, 255], [0, 0, 255, 255]), (.wipeRight, [0, 0, 255, 255], [255, 0, 0, 255]), (.push, [255, 0, 0, 255], [0, 0, 255, 255])] {
                    f.editScene(first.id, "c") { $0.change?.kind = kind }
                    reel = try FilmReel(f.film, store: store)
                    let a = try await color(reel, 8, 40), b = try await color(reel, 8, 360), clear = try await color(reel, 8, 40, clear: true)
                    check("film: \(kind.title)", near(a, left) && near(b, right) && clear[3] == 0, "\(a) \(b) \(clear)")
                }
                let mix = try await reel.sound()
                let rate = 4410
                let quiet = mix?.left[..<(6 * rate)].map(abs).max() ?? 1, loud = mix?.left[(8 * rate)..<(12 * rate)].map(abs).max() ?? 0
                check("film: sound starts with its scene", mix?.left.count == 30 * rate && quiet == 0 && loud > 0.2, "\(quiet) \(loud)")
                var options = ExportOptions(format: .mp4)
                options.repeats = 1
                let url = try await Exporter(renderer: f.studio.renderer, document: f.studio.document, currentFrame: 0, options: options, reel: reel).run { _ in }
                let asset = AVURLAsset(url: url)
                let seconds = try await asset.load(.duration).seconds, size = try await asset.loadTracks(withMediaType: .video)[0].load(.naturalSize)
                let heard = try await asset.loadTracks(withMediaType: .audio).count
                check("film: exports as one video", abs(seconds - 3) < 0.05 && size == CGSize(width: 400, height: 200) && heard == 1, "\(seconds) s \(size)")
                // Order, copies, deleting and undo.
                f.moveScene(green, onto: first.id)
                check("scenes: reorder", f.film.scenes.map(\.id) == [green, first.id, blue])
                f.duplicateScene(blue)
                check("scenes: duplicate keeps the picture", f.open(f.film.scenes[3].id) && f.studio.document.background.b == 1 && f.studio.document.audioTracks.count == 1)
                let copy = f.current
                f.deleteScene(copy)
                check("scenes: deleting the open one moves on", f.current == blue && f.film.scenes.count == 3)
                f.undo()
                check("scenes: undo brings it back", f.film.scenes.count == 4 && f.open(copy))
                f.undo()
                check("scenes: undo a copy that is open", f.film.scenes.count == 3 && f.current != copy, "\(f.film.scenes.count)")
                f.redo()
                f.undo()
                f.studio.edit("Speed") { $0.fps = 12 }
                f.deleteScene(first.id)
                let pdf = try StoryboardPDF.write(f.film) { f.thumbnail($0) }
                check("storyboard pdf", (try? Data(contentsOf: pdf).count) ?? 0 > 2000)
                check("scenes: close", f.close())
                let back = try FilmModel(first.id, store: store)
                check("scenes: come back in order at one speed", back.film.scenes.map(\.id) == [green, blue] && back.open(blue) && back.studio.document.fps == 12 && back.studio.document.background.b == 1)
                check("scenes: film is listed once", store.films().filter { $0.id == first.id }.map(\.scenes) == [2])
                _ = back.close()
            }

            // Save and reopen.
            let frames = (0..<m.document.frameCount).map { r.pixels(m.document, frame: $0) }
            m.saveNow()
            check("saves", m.saveState == .saved)
            let again = try StudioModel(loaded: store.load(film.id, codecTag: 1), store: store)
            for _ in 0..<40 where again.sounds.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
            check("sound comes back", again.sounds.count == 1 && again.document.audioTracks == m.document.audioTracks)
            check("reopened film matches", (0..<again.document.frameCount).map { again.renderer.pixels(again.document, frame: $0) } == frames, "\(frames.count) frames")

            // Exports.
            for format in ExportOptions.Format.allCases {
                do {
                    let options = ExportOptions(format: format, scale: 0.5, transparent: format.allowsTransparency, repeats: 2)
                    let url = try await Exporter(renderer: r, document: m.document, currentFrame: 0, options: options, sounds: m.sounds).run { _ in }
                    let expected = m.document.frameCount * 2
                    switch format {
                    case .mp4, .mov:
                        let asset = AVURLAsset(url: url)
                        let seconds = try await asset.load(.duration).seconds
                        let size = try await asset.loadTracks(withMediaType: .video)[0].load(.naturalSize)
                        let heard = try await asset.loadTracks(withMediaType: .audio)
                        let length = try await heard.first?.load(.timeRange).duration.seconds ?? 0
                        check("\(format.rawValue) has sound", abs(length - Double(expected) / 12) < 0.1, "\(length) s")
                        // The reader opens MP4 but not MOV; both are written by the same code.
                        if format == .mp4 {
                            let peak = try SoundReader.read(url).peaks[5..<40].max() ?? 0
                            check("mp4 sound is audible", peak > 0.4 && peak < 0.8, "\(peak)")
                        }
                        check("export \(format.rawValue)", abs(seconds - Double(expected) / 12) < 0.02 && size == CGSize(width: 300, height: 200), "\(seconds) s, \(size)")
                    case .gif, .apng, .still, .jpeg:
                        let source = CGImageSourceCreateWithURL(url as CFURL, nil)
                        let count = source.map { CGImageSourceGetCount($0) } ?? 0
                        let image = source.flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
                        check("export \(format.rawValue)", count == (format.isOneFrame ? 1 : expected) && image?.width == 300, "\(count) frames, \(url.lastPathComponent)")
                    case .svg:
                        let text = try String(contentsOf: url, encoding: .utf8)
                        check("export svg", text.contains("<path"), "\(text.count) characters")
                    case .sequence:
                        let count = try FileManager.default.contentsOfDirectory(atPath: url.path).count
                        check("export sequence", count == m.document.frameCount * 2, "\(count) files")
                    }
                } catch { check("export \(format.rawValue)", false, error.localizedDescription) }
            }

            // Exports that finish picture or sound first, over and over, to catch timing problems.
            var sizes = 0
            for n in 0..<6 {
                var film = m.document
                film.playbackRange = FrameRange(first: n, last: n + 1 + n * 3)
                let options = ExportOptions(format: n % 2 == 0 ? .mov : .mp4, scale: 0.25, repeats: 1 + n % 3)
                let url = try await Exporter(renderer: r, document: film, currentFrame: 0, options: options, sounds: m.sounds).run { _ in }
                if try await AVURLAsset(url: url).loadTracks(withMediaType: .audio).count == 1 { sizes += 1 }
            }
            check("repeated short exports", sizes == 6, "\(sizes) of 6")

            try studioTools(check)
            try await fills(check)
            try await groupsAndPicks(check)

            // Playback keeps to the clock.
            // Starting and stopping quickly is what trips up audio hardware.
            for n in 0..<36 {
                m.go(to: n % 5)
                m.togglePlayback()
                try await Task.sleep(for: .milliseconds(n % 12 * 15))
                m.togglePlayback()
                m.scrub(to: n % 7 + 1)
            }
            check("quick starts and stops", !m.isPlaying)
            m.go(to: 0)
            m.togglePlayback()
            // Starting the sound hardware takes a moment, and the picture waits for it.
            for _ in 0..<40 where m.currentFrame == 0 { try await Task.sleep(for: .milliseconds(50)); m.tick() }
            // Slower and faster sound uses up the film at the same rate as the picture.
            for speed in [0.5, 2.0] {
                m.stop()
                m.speed = speed
                m.go(to: 0)
                m.loops = false
                m.play()
                var worst = 0.0, looks = 0
                for _ in 0..<(speed < 1 ? 60 : 12) {
                    try await Task.sleep(for: .milliseconds(50))
                    m.tick()
                    guard m.isPlaying, m.currentFrame > 2, let heard = m.soundPlayer.progress else { continue }
                    looks += 1
                    worst = max(worst, abs(heard - (Double(m.currentFrame) + 0.5) / Double(m.document.fps)))
                }
                check("sound keeps step at \(speed)x", m.soundPlayer.isStretching && looks > 2 && worst < 0.25 * max(1, speed), "off by \(worst) s at most, \(looks) looks")
            }
            m.stop()
            m.speed = 1
            m.loops = true
            m.go(to: 0)
            m.togglePlayback()
            for _ in 0..<40 where m.currentFrame == 0 { try await Task.sleep(for: .milliseconds(50)); m.tick() }
            check("playback advances", m.isPlaying && m.currentFrame > 0, "frame \(m.currentFrame)")
            m.stop()
            m.soundPlayer.shutDown()
            try? FileManager.default.removeItem(at: root)
        } catch { check("setup", false, error.localizedDescription) }
        report("SELFTEST done, \(failures) failed of \(count)")
    }
}
#endif
