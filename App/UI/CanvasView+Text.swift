import UIKit

/// Placing text and handling its box.
extension CanvasUIView {
    func beginText(at p: CGPoint, _ c: CGPoint) {
        if model.textEdit != nil { model.finishText(); return }
        guard !model.looksThroughCamera else { model.show("Leave the camera view to add text."); return }
        if model.isVector, !model.isMasking {
            guard model.canPaint(), !model.leaveMorph() else { return }
            if let s = model.selectedShape, s.text != nil, beginBox(s, at: p, c) { return }
            if let hit = model.activeArt?.shapes.last(where: { $0.text != nil && $0.isHit(Double(c.x), Double(c.y), slack: reach(12)) }) {
                model.selectedNode = nil
                model.selectedShapes = [hit.id]
                vectorAction = .body(last: c)
                return
            }
            // Tapping beside text lets go of it.
            if !model.selectedShapes.isEmpty { model.deselectShapes(); return }
        }
        vectorAction = .text(c, page: pagePoint(p))
    }

    /// Takes hold of a corner, the knob or the inside of a box of text.
    func beginBox(_ s: VShape, at p: CGPoint, _ c: CGPoint) -> Bool {
        guard s.nodes.count == 4 else { return false }
        let own = s.nodes.map { CGPoint(x: $0.x, y: $0.y) }, corners = own.map { $0.applying(art) }
        func near(_ q: CGPoint) -> Bool { hypot(q.x - p.x, q.y - p.y) < 24 }
        if near(turnKnob(corners)) {
            vectorAction = .boxTurn(center: midpoint(own[0], own[2]), last: c)
        } else if let i = corners.indices.first(where: { near(corners[$0]) }) {
            vectorAction = .boxScale(anchor: own[(i + 2) % 4], last: c)
        } else if s.isInside(Double(c.x), Double(c.y)) {
            vectorAction = .body(last: c)
        } else { return false }
        return true
    }

    func moveBox(to c: CGPoint) {
        guard vectorMoved else { return }
        let change: CGAffineTransform
        switch vectorAction {
        case .boxScale(let anchor, let from):
            let old = hypot(from.x - anchor.x, from.y - anchor.y), new = hypot(c.x - anchor.x, c.y - anchor.y)
            guard old > 1, new > 4 else { return }
            vectorAction = .boxScale(anchor: anchor, last: c)
            change = about(anchor, CGAffineTransform(scaleX: new / old, y: new / old))
        case .boxTurn(let center, let from):
            vectorAction = .boxTurn(center: center, last: c)
            change = about(center, CGAffineTransform(rotationAngle: atan2(c.y - center.y, c.x - center.x) - atan2(from.y - center.y, from.x - center.x)))
        default: return
        }
        let m = Affine(a: Double(change.a), b: Double(change.b), c: Double(change.c), d: Double(change.d), tx: Double(change.tx), ty: Double(change.ty))
        model.editSelected("Text", live: true) { $0 = $0.transformed(m) }
    }
}
