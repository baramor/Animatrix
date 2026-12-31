import Foundation

/// Words that stay words. The shape holding them has four points: the corners of the text's box,
/// from the top left, clockwise. Moving, scaling and turning those moves the letters with them.
struct VText: Hashable, Codable {
    enum Align: String, Codable, CaseIterable { case left, center, right }
    var string: String
    /// A PostScript font name.
    var font = "AvenirNext-Bold"
    var size = 120.0
    var align = Align.center
    /// Extra room between letters, as a share of the size.
    var tracking = 0.0
    /// Distance between lines compared to the font's own.
    var leading = 1.0
    /// The box the letters were laid out in.
    var width = 0.0, height = 0.0
}

/// Letters can only be drawn where fonts are, so the app fills this in.
enum TextOutline {
    /// Outlines of the letters in the text's own box, each one closed.
    static var loops: ((VText) -> [[VNode]])?
}

extension VShape {
    /// From the text's own box to where it sits.
    var textMatrix: Affine? {
        guard let t = text, nodes.count == 4, t.width > 0, t.height > 0 else { return nil }
        let o = nodes[0], r = nodes[1], d = nodes[3]
        return Affine(a: (r.x - o.x) / t.width, b: (r.y - o.y) / t.width, c: (d.x - o.x) / t.height, d: (d.y - o.y) / t.height, tx: o.x, ty: o.y)
    }

    /// A box for `t` with its anchor at a point.
    init(text t: VText, at x: Double, _ y: Double, color: RGBA) {
        let left = x - t.width * (t.align == .left ? 0 : (t.align == .center ? 0.5 : 1)), top = y - t.height / 2
        self.init(nodes: [(0.0, 0.0), (1, 0), (1, 1), (0, 1)].map { VNode(x: left + $0.0 * t.width, y: top + $0.1 * t.height, isCorner: true) }, isClosed: true)
        text = t
        width = 0
        fill = VFill(color: color)
    }

    /// Changes the words or their look, keeping their size, slant and the edge they line up on.
    mutating func setText(_ t: VText) {
        guard let old = text, let m = textMatrix else { text = t; return }
        let share = t.align == .left ? 0 : (t.align == .center ? 0.5 : 1.0)
        // The top edge stays where it was, at whichever side the text lines up on.
        let x0 = (old.width - t.width) * share
        nodes = [(0.0, 0.0), (1, 0), (1, 1), (0, 1)].map { let p = m.apply(x0 + $0.0 * t.width, $0.1 * t.height); return VNode(x: p.x, y: p.y, isCorner: true) }
        text = t
    }
}
