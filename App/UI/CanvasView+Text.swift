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

    /// Words low on the page would be typed behind the keyboard, so slide the page up meanwhile.
    @objc func keyboardCame(_ note: Notification) {
        guard viewBeforeTyping == nil, let s = model.editedText, let window, let end = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
        let top: CGFloat = 160, bottom = convert(window.convert(end, from: nil), from: window).minY
        let ys = s.nodes.map { CGPoint(x: $0.x, y: $0.y).applying(art).y }
        guard bottom > top + 40, bottom < bounds.height + 1, let low = ys.max(), let high = ys.min(), low > bottom - 8 || high < top else { return }
        let was = view, now = was.concatenating(CGAffineTransform(translationX: 0, y: (top + bottom - low - high) / 2))
        viewBeforeTyping = (was, now, isFitted)
        isFitted = false
        setView(now)
    }

    /// Puts the page back, unless it was moved by hand since.
    func settleAfterTyping() {
        guard let v = viewBeforeTyping else { return }
        viewBeforeTyping = nil
        if v.now == view { isFitted = v.wasFitted; setView(v.was) }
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
