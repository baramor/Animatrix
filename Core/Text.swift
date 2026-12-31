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

    /// Sorts closed outlines into separate paths, with the holes of letters like O and A joined into them.
    static func paths(_ loops: [[VNode]]) -> [[VNode]] {
        struct Loop { var nodes: [VNode], shape: VShape, area: Double }
        let all = loops.filter { $0.count > 1 }.map { n -> Loop in
            let s = VShape(nodes: n, isClosed: true), p = s.flattened()
            var area = 0.0
            for (a, b) in zip(p, p.dropFirst() + p.prefix(1)) { area += (a.x * b.y - b.x * a.y) / 2 }
            return Loop(nodes: n, shape: s, area: area)
        }.filter { abs($0.area) > 1e-6 }.sorted { abs($0.area) > abs($1.area) }
        var out: [(loop: Loop, nodes: [VNode])] = []
        for l in all {
            // A hole runs the other way around inside its outline.
            let home = out.lastIndex { o in o.loop.area * l.area < 0 && l.nodes.allSatisfy { o.loop.shape.isInside($0.x, $0.y) } }
            if let home { out[home].nodes = Tracer.cut(l.nodes, from: out[home].nodes) } else { out.append((l, l.nodes)) }
        }
        return out.map(\.nodes)
    }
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
