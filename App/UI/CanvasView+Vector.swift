import SwiftUI
import UIKit

/// Drawing and editing on vector layers.
extension CanvasUIView {
    enum VectorAction {
        case none, stroke, erase, pen
        case shape(ShapeKind, from: CGPoint)
        case body(last: CGPoint)
        case node(Int, last: CGPoint)
        case handle(Int, out: Bool)
        /// Whole boxes of text.
        case boxScale(anchor: CGPoint, last: CGPoint)
        case boxTurn(center: CGPoint, last: CGPoint)
        case text(CGPoint, page: CGPoint)
    }

    /// Layer pixels covered by this many screen points.
    func reach(_ points: CGFloat) -> Double { Double(points / max(0.001, art.meanScale)) }

    /// Returns true if it dealt with the touch.
    func beginVector(at p: CGPoint, _ c: CGPoint, _ t: UITouch) -> Bool {
        let tool = model.tool
        vectorStart = p
        vectorMoved = false
        if model.quickEdit != nil { beginPoints(at: p, c, t); return true }
        if tool == .text { beginText(at: p, c); return true }
        guard model.isVector, !model.isMasking, tool != .move, tool != .eyedropper, !tool.needsRig else { return false }
        guard model.canPaint(), !model.leaveMorph() else { return true }
        let brush = scaledBrush()
        switch tool {
        case .brush:
            if brush.kind != nil { model.show("Smudge and blur need a painted layer."); return true }
            vectorAction = .stroke
            vectorBrush = brush
            vectorPoints = []
            addVectorSample(t)
        case .eraser:
            vectorAction = .erase
            model.eraseShapes(at: c, slack: brush.size / 2)
        case .line, .rectangle, .ellipse:
            vectorBrush = brush
            vectorAction = .shape(tool.shape!, from: c)
        case .fill:
            model.fillShape(at: c, slack: reach(14))
        case .pen:
            beginPen(at: p, c, brush)
        case .points:
            beginPoints(at: p, c, t)
        case .lasso, .move, .eyedropper, .text, .bones, .pose, .weights:
            return false
        }
        return true
    }

    private func addVectorSample(_ t: UITouch) {
        guard let b = vectorBrush else { return }
        let s = guided(sample(t))
        let p = VPoint(x: Double(s.position.x), y: Double(s.position.y), w: 1 - b.pressureSize * (1 - s.pressure))
        guard let last = vectorPoints.last else { vectorPoints = [p]; return }
        let k = 1 - min(max(b.stabilization, 0), 0.97)
        vectorPoints.append(VPoint(x: last.x + (p.x - last.x) * k, y: last.y + (p.y - last.y) * k, w: last.w + (p.w - last.w) * min(k, 0.5)))
        vectorLift = p
    }

    private func beginPen(at p: CGPoint, _ c: CGPoint, _ brush: Brush) {
        if let s = model.penShape, s.nodes.count > 2, let f = s.nodes.first, near(p, CGPoint(x: f.x, y: f.y), 24) {
            model.finishPen(closed: true)
            return
        }
        var s = model.penShape ?? model.styled(VShape(nodes: []), brush: brush)
        s.nodes.append(VNode(x: Double(c.x), y: Double(c.y), isCorner: true))
        model.penShape = s
        vectorAction = .pen
        strokeDirty = true
    }

    /// Is a screen point close to a point on the layer?
    private func near(_ p: CGPoint, _ q: CGPoint, _ limit: CGFloat) -> Bool {
        let s = q.applying(art)
        return hypot(s.x - p.x, s.y - p.y) < limit
    }

    private func beginPoints(at p: CGPoint, _ c: CGPoint, _ t: UITouch) {
        if let s = model.selectedShape, s.text != nil {
            if s.isHit(Double(c.x), Double(c.y), slack: 0), t.tapCount == 2 { model.openText(); return }
            if model.textEdit != nil { model.finishText(); return }
            if beginBox(s, at: p, c) { return }
        } else if let s = model.editedShape {
            if let i = model.selectedNode, i < s.nodes.count {
                let n = s.nodes[i]
                for out in [true, false] {
                    let dx = out ? n.outX : n.inX, dy = out ? n.outY : n.inY
                    if hypot(dx, dy) > 0, near(p, CGPoint(x: n.x + dx, y: n.y + dy), 20) { vectorAction = .handle(i, out: out); return }
                }
            }
            func away(_ n: VNode) -> CGFloat {
                let q = CGPoint(x: n.x, y: n.y).applying(art)
                return hypot(q.x - p.x, q.y - p.y)
            }
            if let i = s.nodes.indices.min(by: { away(s.nodes[$0]) < away(s.nodes[$1]) }), away(s.nodes[i]) < 22 {
                model.selectedNode = i
                vectorAction = .node(i, last: c)
                return
            }
            if t.tapCount == 2, let hit = s.nearest(Double(c.x), Double(c.y)), hit.distance < reach(22), s.segmentCount > 0 {
                model.editPoints("Add Point") { $0.split(hit.segment, hit.t) }
                model.selectedNode = hit.segment + 1
                return
            }
        }
        if let q = model.quickEdit {
            model.selectedNode = nil
            if q.shape.isHit(Double(c.x), Double(c.y), slack: max(reach(16), q.brush.size / 2)) || q.shape.isInside(Double(c.x), Double(c.y)) { vectorAction = .body(last: c) }
            return
        }
        guard let id = model.activeArt?.hit(Double(c.x), Double(c.y), slack: reach(16)) else { model.deselectShapes(); return }
        if !model.selectedShapes.contains(id) { model.selectedShapes = [id] }
        model.selectedNode = nil
        vectorAction = .body(last: c)
    }

    /// Returns true if a vector action is under way.
    func moveVector(_ touches: [UITouch]) -> Bool {
        guard let last = touches.last else { return false }
        if case .none = vectorAction { return false }
        let p = last.preciseLocation(in: self), c = canvasPoint(p)
        if hypot(p.x - vectorStart.x, p.y - vectorStart.y) > 4 { vectorMoved = true }
        switch vectorAction {
        case .none: break
        case .stroke:
            for t in touches { addVectorSample(t) }
            strokeDirty = true
        case .erase:
            for t in touches { model.eraseShapes(at: canvasPoint(t.preciseLocation(in: self)), slack: scaledBrush().size / 2) }
        case .shape:
            strokeDirty = true
        case .pen:
            guard vectorMoved, var s = model.penShape, let i = s.nodes.indices.last else { break }
            s.nodes[i].isCorner = false
            s.nodes[i].outX = Double(c.x) - s.nodes[i].x
            s.nodes[i].outY = Double(c.y) - s.nodes[i].y
            s.nodes[i].inX = -s.nodes[i].outX
            s.nodes[i].inY = -s.nodes[i].outY
            model.penShape = s
            strokeDirty = true
        case .body(let from):
            guard vectorMoved else { break }
            vectorAction = .body(last: c)
            let m = Affine(tx: Double(c.x - from.x), ty: Double(c.y - from.y))
            model.editPoints("Move Shape", live: true) { $0 = $0.transformed(m) }
        case .node(let i, let from):
            guard vectorMoved else { break }
            vectorAction = .node(i, last: c)
            let dx = Double(c.x - from.x), dy = Double(c.y - from.y)
            model.editPoints("Move Point", live: true) { $0.nodes[i].x += dx; $0.nodes[i].y += dy }
        case .handle(let i, let out):
            let x = Double(c.x), y = Double(c.y)
            model.editPoints("Move Handle", live: true) { $0.setHandle(i, out: out, dx: x - $0.nodes[i].x, dy: y - $0.nodes[i].y) }
        case .text: break
        case .boxScale, .boxTurn: moveBox(to: c)
        }
        vectorEnd = c
        if case .shape(.line, let from) = vectorAction, linesFollowGuides { vectorEnd = guidedEnd(from: from, to: c) }
        return true
    }

    func endVector() {
        let done = vectorAction
        vectorAction = .none
        switch done {
        case .none: return
        case .stroke where quick != nil:
            if let s = quickVector(), let b = vectorBrush { addDrafted("QuickShape", s, b) }
        case .stroke:
            // Catch the line up with where the pencil lifted.
            if let l = vectorLift, let e = vectorPoints.last, hypot(l.x - e.x, l.y - e.y) > 0.5 { vectorPoints.append(VPoint(x: l.x, y: l.y, w: e.w)) }
            if let b = vectorBrush { model.addShape("Vector Stroke", model.vectorStroke(vectorPoints, brush: b, scale: Double(art.meanScale))) }
        case .shape(let kind, let from):
            if vectorMoved, let b = vectorBrush { addDrafted("Shape", model.styled(.shape(kind, from: from, to: vectorEnd, even: model.evenShapes && !(kind == .line && linesFollowGuides)), brush: b), b) }
        case .erase: model.endLiveEdit("Erase Shapes")
        case .body:
            model.endLiveEdit("Move Shape")
            if model.tool == .text, !vectorMoved { model.openText() }
        case .boxScale: model.endLiveEdit("Scale Text")
        case .boxTurn: model.endLiveEdit("Turn Text")
        case .text(let p, let page): model.addText(at: p, page: page)
        case .node: model.endLiveEdit("Move Point")
        case .handle: model.endLiveEdit("Move Handle")
        case .pen: return // The path stays open for the next point.
        }
        clearVector()
    }

    func cancelVector() {
        switch vectorAction {
        case .none: return
        case .pen: model.undoPenPoint()
        case .erase, .body, .node, .handle, .boxScale, .boxTurn: model.cancelLiveEdit()
        case .stroke, .shape, .text: break
        }
        vectorAction = .none
        clearVector()
        if model.penShape != nil { strokeDirty = true }
    }

    private func addDrafted(_ name: String, _ s: VShape, _ b: Brush) {
        model.addShape(name, s)
        guard model.activeArt?.index(of: s.id) != nil else { return }
        model.shapeDraft = ShapeDraft(shape: s, brush: b, paint: model.currentPaint, frame: model.currentFrame, isVector: true)
    }

    private func clearVector() {
        vectorPoints = []
        vectorLift = nil
        clearGuide()
        model.renderer.previewShape(nil, layer: model.activeLayerID, matrix: .identity)
        model.canvasChanged()
    }

    /// Shows the unfinished shape.
    func previewVector() {
        var shape: VShape?
        switch vectorAction {
        case .stroke where quick != nil: shape = quickVector()
        case .stroke:
            if let b = vectorBrush {
                var ink = model.color
                ink.a = 1
                shape = VShape(nodes: vectorPoints.map { VNode(x: $0.x, y: $0.y, w: $0.w) }, stroke: ink, width: b.size, opacity: b.opacity)
            }
        case .shape(let kind, let from):
            if let b = vectorBrush { shape = model.styled(.shape(kind, from: from, to: vectorEnd, even: model.evenShapes && !(kind == .line && linesFollowGuides)), brush: b) }
        default: shape = model.penShape
        }
        model.renderer.previewShape(shape, layer: model.activeLayerID, matrix: model.activeMatrix)
    }

    /// Outlines, points and handles. Returns false if there are none to show.
    func updateVectorMarks() -> Bool {
        guard model.isVector || model.quickEdit != nil, !model.isPlaying, !model.looksThroughCamera, model.activeRig == nil || model.showsRest || model.tool != .points || model.activeRigPose?.isRest == true else { return false }
        var m = art
        var shapes: [VShape] = []
        var chosen: Int?
        if let q = model.quickEdit { shapes = [q.shape]; chosen = model.selectedNode } else if let job = model.simplifying, let all = model.activeArt?.shapes {
            let ids = Set(job.makers.map(\.shape.id))
            shapes = all.filter { ids.contains($0.id) }
        } else if let s = model.penShape { shapes = [s]; chosen = s.nodes.count - 1 } else if model.tool == .points || model.tool == .text, let all = model.activeArt?.shapes {
            shapes = all.filter { model.selectedShapes.contains($0.id) }
            chosen = model.selectedNode
        }
        guard !shapes.isEmpty else { return false }
        let line = CGMutablePath(), dots = CGMutablePath(), arms = CGMutablePath()
        if shapes.count == 1, shapes[0].text != nil {
            let corners = shapes[0].nodes.map { CGPoint(x: $0.x, y: $0.y).applying(m) }
            showVectorMarks(line: boxPath(corners, knob: model.textEdit == nil), dots: model.textEdit == nil ? dotPath(corners + [turnKnob(corners)], 6) : arms, arms: arms)
            return true
        }
        for s in shapes { if let p = (s.text == nil ? VectorRaster.path(s) : boxPath(s.nodes.map { CGPoint(x: $0.x, y: $0.y) }, knob: false)).copy(using: &m) { line.addPath(p) } }
        if model.simplifying != nil {
            // Thousands of dots would only hide the picture.
            let spots = shapes.flatMap(\.nodes)
            if spots.count < 4000 { for n in spots { let q = CGPoint(x: n.x, y: n.y).applying(m); dots.addEllipse(in: CGRect(x: q.x - 3.5, y: q.y - 3.5, width: 7, height: 7)) } }
        } else if shapes.count == 1 {
            let s = shapes[0]
            for (i, n) in s.nodes.enumerated() {
                let q = CGPoint(x: n.x, y: n.y).applying(m)
                let r: CGFloat = i == chosen ? 6.5 : 4.5
                if n.isCorner { dots.addRect(CGRect(x: q.x - r, y: q.y - r, width: r * 2, height: r * 2)) } else { dots.addEllipse(in: CGRect(x: q.x - r, y: q.y - r, width: r * 2, height: r * 2)) }
                guard i == chosen else { continue }
                for (dx, dy) in [(n.inX, n.inY), (n.outX, n.outY)] where hypot(dx, dy) > 0 {
                    let h = CGPoint(x: n.x + dx, y: n.y + dy).applying(m)
                    arms.move(to: q)
                    arms.addLine(to: h)
                    dots.addEllipse(in: CGRect(x: h.x - 5, y: h.y - 5, width: 10, height: 10))
                }
            }
        }
        showVectorMarks(line: line, dots: dots, arms: arms)
        return true
    }
}
