import Foundation

struct VPoint: Hashable {
    var x: Double
    var y: Double
    /// Width multiplier, 0...1.
    var w = 1.0
}

/// A point on a path. Handles are offsets from the point.
struct VNode: Hashable, Codable {
    var x: Double
    var y: Double
    var inX = 0.0, inY = 0.0
    var outX = 0.0, outY = 0.0
    var w = 1.0
    /// Handles on a corner move separately; otherwise they stay in line.
    var isCorner = false

    init(x: Double, y: Double, inX: Double = 0, inY: Double = 0, outX: Double = 0, outY: Double = 0, w: Double = 1, isCorner: Bool = false) {
        self.x = x; self.y = y; self.inX = inX; self.inY = inY; self.outX = outX; self.outY = outY; self.w = w; self.isCorner = isCorner
    }

    // Stored as a short list of rounded numbers: films can hold a great many of these.
    init(from decoder: Decoder) throws {
        let v = try decoder.singleValueContainer().decode([Double].self)
        guard v.count == 8 else { throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Bad node")) }
        self.init(x: v[0], y: v[1], inX: v[2], inY: v[3], outX: v[4], outY: v[5], w: v[6], isCorner: v[7] != 0)
    }
    func encode(to encoder: Encoder) throws {
        func r(_ v: Double) -> Double { (v * 1000).rounded() / 1000 }
        var c = encoder.singleValueContainer()
        try c.encode([r(x), r(y), r(inX), r(inY), r(outX), r(outY), r(w), isCorner ? 1 : 0])
    }
}

struct VFill: Hashable, Codable {
    var color: RGBA
    /// A second color makes a straight gradient across the shape.
    var end: RGBA?
    /// Degrees; 0 runs left to right, 90 top to bottom.
    var angle = 90.0
}

struct VShape: Hashable, Codable, Identifiable {
    /// Copies of a drawing keep these, which is how morphs know what turns into what.
    var id = UUID()
    var nodes: [VNode]
    var isClosed = false
    var stroke: RGBA?
    var width = 4.0
    var fill: VFill?
    var opacity = 1.0
    /// Set when the shape is text; see Text.swift.
    var text: VText?

    var segmentCount: Int { nodes.count < 2 ? 0 : (isClosed ? nodes.count : nodes.count - 1) }
    var hasEvenWidth: Bool { nodes.allSatisfy { abs($0.w - nodes[0].w) < 0.005 } }

    func ends(_ segment: Int) -> (VNode, VNode) { (nodes[segment], nodes[(segment + 1) % nodes.count]) }

    func point(_ segment: Int, _ t: Double) -> VPoint {
        let (a, b) = ends(segment)
        let s = 1 - t, c0 = s * s * s, c1 = 3 * s * s * t, c2 = 3 * s * t * t, c3 = t * t * t
        return VPoint(x: c0 * a.x + c1 * (a.x + a.outX) + c2 * (b.x + b.inX) + c3 * b.x,
                      y: c0 * a.y + c1 * (a.y + a.outY) + c2 * (b.y + b.inY) + c3 * b.y,
                      w: a.w + (b.w - a.w) * t)
    }

    private func roughLength(_ segment: Int) -> Double {
        let (a, b) = ends(segment)
        return hypot(a.outX, a.outY) + hypot(b.x + b.inX - a.x - a.outX, b.y + b.inY - a.y - a.outY) + hypot(b.inX, b.inY)
    }

    /// The path as short straight pieces. `scale` is how much it will be enlarged.
    func flattened(scale: Double = 1) -> [VPoint] {
        guard let first = nodes.first else { return [] }
        var out = [VPoint(x: first.x, y: first.y, w: first.w)]
        for i in 0..<segmentCount {
            let (a, b) = ends(i)
            let isStraight = a.outX == 0 && a.outY == 0 && b.inX == 0 && b.inY == 0
            let n = isStraight ? 1 : min(200, max(2, Int((roughLength(i) * max(scale, 0.05) / 4).rounded(.up))))
            for k in 1...n { out.append(point(i, Double(k) / Double(n))) }
        }
        return out
    }

    /// Box around everything painted, stroke included.
    var bounds: CGRect? {
        let pts = flattened()
        guard let f = pts.first else { return nil }
        var x0 = f.x, x1 = f.x, y0 = f.y, y1 = f.y
        for p in pts { x0 = min(x0, p.x); x1 = max(x1, p.x); y0 = min(y0, p.y); y1 = max(y1, p.y) }
        var pad = stroke == nil ? 0 : width * (nodes.map(\.w).max() ?? 1) / 2
        // Swashes and slanted letters can reach out of their box.
        if let t = text, let m = textMatrix { pad += t.size * 0.4 * max(hypot(m.a, m.b), hypot(m.c, m.d)) }
        return CGRect(x: x0 - pad, y: y0 - pad, width: x1 - x0 + pad * 2, height: y1 - y0 + pad * 2)
    }

    /// Closest spot on the path.
    func nearest(_ x: Double, _ y: Double) -> (segment: Int, t: Double, distance: Double, w: Double)? {
        if nodes.count == 1 { return (0, 0, hypot(nodes[0].x - x, nodes[0].y - y), nodes[0].w) }
        var best: (segment: Int, t: Double, distance: Double, w: Double)?
        for i in 0..<segmentCount {
            var t = 0.0, d = Double.infinity
            for k in 0...24 {
                let p = point(i, Double(k) / 24), e = hypot(p.x - x, p.y - y)
                if e < d { d = e; t = Double(k) / 24 }
            }
            var step = 1.0 / 48
            for _ in 0..<12 {
                for u in [t - step, t + step] where u >= 0 && u <= 1 {
                    let p = point(i, u), e = hypot(p.x - x, p.y - y)
                    if e < d { d = e; t = u }
                }
                step /= 2
            }
            if d < best?.distance ?? .infinity { best = (i, t, d, point(i, t).w) }
        }
        return best
    }

    func isInside(_ x: Double, _ y: Double) -> Bool {
        let p = flattened()
        guard p.count > 2 else { return false }
        var winding = 0
        for i in p.indices {
            let a = p[i], b = p[(i + 1) % p.count]
            let side = (b.x - a.x) * (y - a.y) - (x - a.x) * (b.y - a.y)
            if a.y <= y { if b.y > y && side > 0 { winding += 1 } } else if b.y <= y && side < 0 { winding -= 1 }
        }
        return winding != 0
    }

    /// `slack` widens thin lines so a fingertip can find them.
    func isHit(_ x: Double, _ y: Double, slack: Double) -> Bool {
        if text != nil { return isInside(x, y) || (nearest(x, y)?.distance ?? .infinity) <= slack * 0.5 }
        if let n = nearest(x, y), n.distance <= (stroke == nil ? 0 : width * n.w / 2) + slack { return true }
        return fill != nil && isInside(x, y)
    }

    /// Adds a point without changing the shape. Returns its index.
    @discardableResult
    mutating func split(_ segment: Int, _ t: Double) -> Int {
        let j = (segment + 1) % nodes.count
        let a = nodes[segment], b = nodes[j]
        func mix(_ p: (Double, Double), _ q: (Double, Double)) -> (Double, Double) { (p.0 + (q.0 - p.0) * t, p.1 + (q.1 - p.1) * t) }
        let p0 = (a.x, a.y), p1 = (a.x + a.outX, a.y + a.outY), p2 = (b.x + b.inX, b.y + b.inY), p3 = (b.x, b.y)
        let q0 = mix(p0, p1), q1 = mix(p1, p2), q2 = mix(p2, p3)
        let r0 = mix(q0, q1), r1 = mix(q1, q2), s = mix(r0, r1)
        nodes[segment].outX = q0.0 - a.x; nodes[segment].outY = q0.1 - a.y
        nodes[j].inX = q2.0 - b.x; nodes[j].inY = q2.1 - b.y
        nodes.insert(VNode(x: s.0, y: s.1, inX: r0.0 - s.0, inY: r0.1 - s.1, outX: r1.0 - s.0, outY: r1.1 - s.1, w: a.w + (b.w - a.w) * t), at: segment + 1)
        return segment + 1
    }

    /// Gives a corner flowing handles that aim along its neighbors.
    mutating func smooth(_ i: Int) {
        let n = nodes.count
        guard n > 1 else { return }
        let before = i > 0 ? nodes[i - 1] : (isClosed ? nodes[n - 1] : nodes[i])
        let after = i < n - 1 ? nodes[i + 1] : (isClosed ? nodes[0] : nodes[i])
        let dx = after.x - before.x, dy = after.y - before.y, d = max(1e-6, hypot(dx, dy))
        let l = hypot(nodes[i].x - before.x, nodes[i].y - before.y) / 3, r = hypot(after.x - nodes[i].x, after.y - nodes[i].y) / 3
        nodes[i].inX = -dx / d * l; nodes[i].inY = -dy / d * l
        nodes[i].outX = dx / d * r; nodes[i].outY = dy / d * r
        nodes[i].isCorner = false
    }

    mutating func sharpen(_ i: Int) {
        nodes[i].inX = 0; nodes[i].inY = 0; nodes[i].outX = 0; nodes[i].outY = 0
        nodes[i].isCorner = true
    }

    /// Moves one handle; the opposite one turns with it unless this is a corner.
    mutating func setHandle(_ i: Int, out: Bool, dx: Double, dy: Double) {
        if out { nodes[i].outX = dx; nodes[i].outY = dy } else { nodes[i].inX = dx; nodes[i].inY = dy }
        guard !nodes[i].isCorner else { return }
        let d = hypot(dx, dy)
        guard d > 1e-6 else { return }
        let other = out ? hypot(nodes[i].inX, nodes[i].inY) : hypot(nodes[i].outX, nodes[i].outY)
        if out { nodes[i].inX = -dx / d * other; nodes[i].inY = -dy / d * other } else { nodes[i].outX = -dx / d * other; nodes[i].outY = -dy / d * other }
    }

    func transformed(_ m: Affine) -> VShape {
        var s = self
        for i in s.nodes.indices {
            let n = nodes[i], p = m.apply(n.x, n.y)
            s.nodes[i].x = p.x; s.nodes[i].y = p.y
            s.nodes[i].inX = m.a * n.inX + m.c * n.inY; s.nodes[i].inY = m.b * n.inX + m.d * n.inY
            s.nodes[i].outX = m.a * n.outX + m.c * n.outY; s.nodes[i].outY = m.b * n.outX + m.d * n.outY
        }
        s.width *= sqrt(abs(m.a * m.d - m.b * m.c))
        return s
    }

    /// A stroke of changing width, as four-sided pieces and round joints. Every
    /// piece winds the same way, so filling them together leaves no gaps.
    func strokePieces(scale: Double = 1) -> (quads: [[VPoint]], circles: [VPoint]) {
        let pts = flattened(scale: scale)
        var quads: [[VPoint]] = []
        for (a, b) in zip(pts, pts.dropFirst()) {
            let dx = b.x - a.x, dy = b.y - a.y, d = hypot(dx, dy)
            guard d > 1e-9 else { continue }
            let nx = -dy / d, ny = dx / d, ra = a.w * width / 2, rb = b.w * width / 2
            quads.append([VPoint(x: a.x - nx * ra, y: a.y - ny * ra), VPoint(x: b.x - nx * rb, y: b.y - ny * rb),
                          VPoint(x: b.x + nx * rb, y: b.y + ny * rb), VPoint(x: a.x + nx * ra, y: a.y + ny * ra)])
        }
        // `w` carries each joint's radius.
        return (quads, pts.map { VPoint(x: $0.x, y: $0.y, w: $0.w * width / 2) })
    }

    static func shape(_ kind: ShapeKind, from a: CGPoint, to b: CGPoint, even: Bool) -> VShape {
        let outline = kind.outline(from: a, to: b, even: even)
        guard kind == .ellipse else {
            var pts = outline.map { VNode(x: Double($0.x), y: Double($0.y), isCorner: true) }
            if kind == .rectangle { pts.removeLast() }
            return VShape(nodes: pts, isClosed: kind == .rectangle)
        }
        let xs = outline.map { Double($0.x) }, ys = outline.map { Double($0.y) }
        let cx = (xs.min()! + xs.max()!) / 2, cy = (ys.min()! + ys.max()!) / 2
        let rx = (xs.max()! - xs.min()!) / 2, ry = (ys.max()! - ys.min()!) / 2, k = 0.5522847498
        return VShape(nodes: [
            VNode(x: cx + rx, y: cy, inX: 0, inY: -ry * k, outX: 0, outY: ry * k), VNode(x: cx, y: cy + ry, inX: rx * k, inY: 0, outX: -rx * k, outY: 0),
            VNode(x: cx - rx, y: cy, inX: 0, inY: ry * k, outX: 0, outY: -ry * k), VNode(x: cx, y: cy - ry, inX: -rx * k, inY: 0, outX: rx * k, outY: 0),
        ], isClosed: true)
    }
}

/// Everything in one vector drawing, bottom shape first.
struct VectorArt: Hashable, Codable {
    var shapes: [VShape] = []

    var bounds: CGRect? {
        let all = shapes.compactMap(\.bounds)
        return all.isEmpty ? nil : all.dropFirst().reduce(all[0]) { $0.union($1) }
    }
    func index(of id: UUID) -> Int? { shapes.firstIndex { $0.id == id } }
    /// Topmost shape under a point.
    func hit(_ x: Double, _ y: Double, slack: Double) -> UUID? { shapes.last { $0.isHit(x, y, slack: slack) }?.id }
}

// MARK: - Turning a pencil stroke into a few editable points

enum CurveFit {
    /// Fits smooth curves (Schneider's method), keeping sharp corners sharp.
    /// `width` is the stroke's full width, so changes in pressure count as error too.
    static func nodes(for raw: [VPoint], tolerance: Double, width: Double) -> [VNode] {
        var pts: [VPoint] = []
        for p in raw where pts.last.map({ hypot($0.x - p.x, $0.y - p.y) > 0.4 }) ?? true { pts.append(p) }
        guard let first = pts.first else { return [] }
        if pts.count == 1 { return [VNode(x: first.x, y: first.y, w: first.w)] }

        let breaks = [0] + corners(pts, reach: max(6, width * 0.75)) + [pts.count - 1]
        var out = [VNode(x: first.x, y: first.y, w: first.w)]
        for (a, b) in zip(breaks, breaks.dropFirst()) {
            let run = Array(pts[a...b])
            fit(run, tangent(run, fromStart: true), tangent(run, fromStart: false), tolerance, width, 0, &out)
            if b != pts.count - 1 { out[out.count - 1].isCorner = true }
        }
        return out
    }

    private static func corners(_ p: [VPoint], reach: Double) -> [Int] {
        var turns = [Double](repeating: 0, count: p.count)
        for i in p.indices.dropFirst().dropLast() {
            var a = i, b = i
            while a > 0, hypot(p[a].x - p[i].x, p[a].y - p[i].y) < reach { a -= 1 }
            while b < p.count - 1, hypot(p[b].x - p[i].x, p[b].y - p[i].y) < reach { b += 1 }
            let u = (p[i].x - p[a].x, p[i].y - p[a].y), v = (p[b].x - p[i].x, p[b].y - p[i].y)
            guard hypot(u.0, u.1) > reach * 0.6, hypot(v.0, v.1) > reach * 0.6 else { continue }
            turns[i] = abs(atan2(u.0 * v.1 - u.1 * v.0, u.0 * v.0 + u.1 * v.1))
        }
        var found: [Int] = []
        for i in p.indices where turns[i] > 1.05 {
            if let l = found.last, hypot(p[l].x - p[i].x, p[l].y - p[i].y) < reach * 1.5 {
                if turns[i] > turns[l] { found[found.count - 1] = i }
            } else { found.append(i) }
        }
        return found
    }

    private typealias V = (x: Double, y: Double)
    private static func unit(_ x: Double, _ y: Double) -> V { let d = max(1e-9, hypot(x, y)); return (x / d, y / d) }

    /// Direction into the run, averaged over a few points to ignore jitter.
    private static func tangent(_ p: [VPoint], fromStart: Bool) -> V {
        let k = min(p.count - 1, 3)
        return fromStart ? unit(p[k].x - p[0].x, p[k].y - p[0].y) : unit(p[p.count - 1 - k].x - p[p.count - 1].x, p[p.count - 1 - k].y - p[p.count - 1].y)
    }

    private static func fit(_ p: [VPoint], _ t1: V, _ t2: V, _ tolerance: Double, _ width: Double, _ depth: Int, _ out: inout [VNode]) {
        let a = p[0], b = p[p.count - 1]
        func finish(_ l1: Double, _ l2: Double) {
            out[out.count - 1].outX = t1.x * l1; out[out.count - 1].outY = t1.y * l1
            out.append(VNode(x: b.x, y: b.y, inX: t2.x * l2, inY: t2.y * l2, w: b.w))
        }
        let chord = hypot(b.x - a.x, b.y - a.y)
        if p.count == 2 { finish(chord / 3, chord / 3); return }

        var u = [0.0]
        for (q, r) in zip(p, p.dropFirst()) { u.append(u.last! + hypot(r.x - q.x, r.y - q.y)) }
        let total = u.last!
        u = u.map { $0 / total }
        var worst = 0, error = 0.0
        for _ in 0..<5 {
            // Least squares for the two handle lengths.
            var c00 = 0.0, c01 = 0.0, c11 = 0.0, x0 = 0.0, x1 = 0.0
            for (i, t) in u.enumerated() {
                let s = 1 - t, b0 = s * s * s, b1 = 3 * s * s * t, b2 = 3 * s * t * t, b3 = t * t * t
                let a1 = (t1.x * b1, t1.y * b1), a2 = (t2.x * b2, t2.y * b2)
                let r = (p[i].x - a.x * (b0 + b1) - b.x * (b2 + b3), p[i].y - a.y * (b0 + b1) - b.y * (b2 + b3))
                c00 += a1.0 * a1.0 + a1.1 * a1.1; c01 += a1.0 * a2.0 + a1.1 * a2.1; c11 += a2.0 * a2.0 + a2.1 * a2.1
                x0 += a1.0 * r.0 + a1.1 * r.1; x1 += a2.0 * r.0 + a2.1 * r.1
            }
            let det = c00 * c11 - c01 * c01
            var l1 = abs(det) > 1e-12 ? (x0 * c11 - x1 * c01) / det : 0, l2 = abs(det) > 1e-12 ? (c00 * x1 - c01 * x0) / det : 0
            if l1 < chord * 1e-3 || l2 < chord * 1e-3 || l1 > total * 2 || l2 > total * 2 { l1 = total / 3; l2 = total / 3 }

            let piece = VShape(nodes: [VNode(x: a.x, y: a.y, outX: t1.x * l1, outY: t1.y * l1, w: a.w), VNode(x: b.x, y: b.y, inX: t2.x * l2, inY: t2.y * l2, w: b.w)])
            error = 0
            for i in 1..<p.count - 1 {
                let q = piece.point(0, u[i])
                let e = max(hypot(q.x - p[i].x, q.y - p[i].y), abs(q.w - p[i].w) * width / 4)
                if e > error { error = e; worst = i }
            }
            if error <= tolerance { finish(l1, l2); return }
            if error > tolerance * 6 { break }
            // Newton step: slide each sample to the closest spot on the curve.
            let c = [(a.x, a.y), (a.x + t1.x * l1, a.y + t1.y * l1), (b.x + t2.x * l2, b.y + t2.y * l2), (b.x, b.y)]
            for i in 1..<p.count - 1 {
                let t = u[i], s = 1 - t, q = piece.point(0, t)
                func d1(_ k: (Int) -> Double) -> Double { 3 * (s * s * (k(1) - k(0)) + 2 * s * t * (k(2) - k(1)) + t * t * (k(3) - k(2))) }
                func d2(_ k: (Int) -> Double) -> Double { 6 * (s * (k(2) - 2 * k(1) + k(0)) + t * (k(3) - 2 * k(2) + k(1))) }
                let dx = d1 { c[$0].0 }, dy = d1 { c[$0].1 }, ex = q.x - p[i].x, ey = q.y - p[i].y
                let bottom = dx * dx + dy * dy + ex * d2 { c[$0].0 } + ey * d2 { c[$0].1 }
                if abs(bottom) > 1e-9 { u[i] = min(max(t - (ex * dx + ey * dy) / bottom, u[i - 1]), 1) }
            }
        }
        if depth > 40 { finish(chord / 3, chord / 3); return }
        let i = min(max(worst, 1), p.count - 2)
        let lo = max(0, i - 2), hi = min(p.count - 1, i + 2)
        let m = unit(p[lo].x - p[hi].x, p[lo].y - p[hi].y)
        fit(Array(p[0...i]), t1, m, tolerance, width, depth + 1, &out)
        fit(Array(p[i...]), (-m.x, -m.y), t2, tolerance, width, depth + 1, &out)
    }
}

// MARK: - Morphing

extension VectorArt {
    /// The drawing part-way between two others. Shapes pair up by identity, then by order;
    /// ones without a partner fade.
    static func morph(_ a: VectorArt, _ b: VectorArt, _ t: Double) -> VectorArt {
        if t <= 0 { return a }
        if t == 1 { return b }
        var partner: [UUID: VShape] = [:]
        var spare = b.shapes
        for s in a.shapes { if let i = spare.firstIndex(where: { $0.id == s.id }) { partner[s.id] = spare.remove(at: i) } }
        for s in a.shapes where partner[s.id] == nil && !spare.isEmpty { partner[s.id] = spare.removeFirst() }
        var out: [VShape] = a.shapes.map { s in
            if let other = partner[s.id] { return VShape.morph(s, other, t) }
            var s = s
            s.opacity *= min(max(1 - t, 0), 1)
            return s
        }
        out += spare.map { s in var s = s; s.opacity *= min(max(t, 0), 1); return s }
        return VectorArt(shapes: out)
    }
}

extension VShape {
    static func morph(_ a: VShape, _ b: VShape, _ t: Double) -> VShape {
        guard !a.nodes.isEmpty, !b.nodes.isEmpty else { return t < 0.5 ? a : b }
        if (a.text == nil) != (b.text == nil) { return t < 0.5 ? a : b }
        var from = a, to = b
        // An edited copy still has its points in order. Anything else needs lining up.
        let isEdited = a.id == b.id && a.nodes.count == b.nodes.count
        if !isEdited {
            from.pad(to: max(a.nodes.count, b.nodes.count))
            to.pad(to: from.nodes.count)
            to.align(with: from)
        }
        func mix(_ x: Double, _ y: Double) -> Double { x + (y - x) * t }
        let k = min(max(t, 0), 1)
        func blend(_ x: RGBA?, _ y: RGBA?) -> RGBA? {
            if x == nil && y == nil { return nil }
            var p = x ?? y!, q = y ?? x!
            if x == nil { p.a = 0 }
            if y == nil { q.a = 0 }
            return RGBA(r: p.r + (q.r - p.r) * k, g: p.g + (q.g - p.g) * k, b: p.b + (q.b - p.b) * k, a: p.a + (q.a - p.a) * k)
        }
        var out = from
        for i in out.nodes.indices {
            let p = from.nodes[i], q = to.nodes[i]
            out.nodes[i] = VNode(x: mix(p.x, q.x), y: mix(p.y, q.y), inX: mix(p.inX, q.inX), inY: mix(p.inY, q.inY),
                                 outX: mix(p.outX, q.outX), outY: mix(p.outY, q.outY), w: max(0, mix(p.w, q.w)), isCorner: p.isCorner && q.isCorner)
        }
        out.isClosed = t < 0.5 ? a.isClosed : b.isClosed
        out.text = t < 0.5 ? a.text : b.text
        out.stroke = blend(a.stroke, b.stroke)
        out.width = max(0, mix(a.stroke == nil ? b.width : a.width, b.stroke == nil ? a.width : b.width))
        out.opacity = a.opacity + (b.opacity - a.opacity) * k
        if let color = blend(a.fill?.color, b.fill?.color) {
            let hasEnd = a.fill?.end != nil || b.fill?.end != nil
            out.fill = VFill(color: color, end: hasEnd ? blend(a.fill?.end ?? a.fill?.color, b.fill?.end ?? b.fill?.color) : nil,
                             angle: mix(a.fill?.angle ?? b.fill!.angle, b.fill?.angle ?? a.fill!.angle))
        } else { out.fill = nil }
        return out
    }

    /// Adds points on the longest stretches, without changing the shape.
    fileprivate mutating func pad(to count: Int) {
        while nodes.count < count {
            if nodes.count == 1 { nodes.append(nodes[0]); continue }
            let longest = (0..<segmentCount).max { length($0) < length($1) }!
            split(longest, 0.5)
        }
    }
    private func length(_ i: Int) -> Double { let (a, b) = ends(i); return hypot(a.x - b.x, a.y - b.y) + hypot(a.outX, a.outY) + hypot(b.inX, b.inY) }

    /// Picks the direction and starting point that make points travel least.
    fileprivate mutating func align(with other: VShape) {
        func middle(_ n: [VNode]) -> (Double, Double) { (n.map(\.x).reduce(0, +) / Double(n.count), n.map(\.y).reduce(0, +) / Double(n.count)) }
        let ca = middle(other.nodes), cb = middle(nodes), n = nodes.count
        let flipped = nodes.reversed().map { VNode(x: $0.x, y: $0.y, inX: $0.outX, inY: $0.outY, outX: $0.inX, outY: $0.inY, w: $0.w, isCorner: $0.isCorner) }
        var best = nodes, least = Double.infinity
        for candidate in [nodes, flipped] {
            for shift in 0..<(isClosed && other.isClosed ? n : 1) {
                var sum = 0.0
                for i in 0..<n {
                    let p = other.nodes[i], q = candidate[(i + shift) % n]
                    sum += pow(p.x - ca.0 - q.x + cb.0, 2) + pow(p.y - ca.1 - q.y + cb.1, 2)
                    if sum >= least { break }
                }
                if sum < least - 1e-9 { least = sum; best = (0..<n).map { candidate[($0 + shift) % n] } }
            }
        }
        nodes = best
    }
}

extension AnimDocument {
    /// A vector layer's artwork at a frame, part-way through a morph if there is one.
    func art(_ layer: AnimLayer, at frame: Int) -> VectorArt? {
        guard let i = layer.exposureIndex(at: frame) else { return nil }
        let e = layer.exposures[i], own = vectors[e.drawing] ?? VectorArt()
        guard let ease = e.morph, i + 1 < layer.exposures.count, frame > e.start else { return own }
        let next = vectors[layer.exposures[i + 1].drawing] ?? VectorArt()
        return VectorArt.morph(own, next, ease.value(Double(frame - e.start) / Double(e.length)))
    }
}

// MARK: - SVG

enum SVG {
    /// One frame of the vector layers, through the camera if there is one.
    static func export(_ doc: AnimDocument, frame: Int, background: Bool) -> String {
        func n(_ v: Double) -> String {
            let r = (v * 100).rounded() / 100
            return r == r.rounded() ? String(Int(r)) : String(r)
        }
        func matrix(_ m: Affine) -> String { "matrix(\([m.a, m.b, m.c, m.d, m.tx, m.ty].map { String(($0 * 1e6).rounded() / 1e6) }.joined(separator: " ")))" }
        var defs = "", body = "", gradients = 0

        func path(_ s: VShape) -> String {
            if let t = s.text, let m = s.textMatrix {
                return (TextOutline.loops?(t) ?? []).map { path(VShape(nodes: $0, isClosed: true).transformed(m)) }.joined()
            }
            guard let f = s.nodes.first else { return "" }
            var d = "M\(n(f.x)) \(n(f.y))"
            for i in 0..<s.segmentCount {
                let (a, b) = s.ends(i)
                d += "C\(n(a.x + a.outX)) \(n(a.y + a.outY)) \(n(b.x + b.inX)) \(n(b.y + b.inY)) \(n(b.x)) \(n(b.y))"
            }
            return d + (s.isClosed ? "Z" : "")
        }
        func paint(_ name: String, _ c: RGBA) -> String { "\(name)=\"#\(c.hex)\"" + (c.a < 1 ? " \(name)-opacity=\"\(n(c.a))\"" : "") }

        for layer in doc.layers where doc.isShown(layer) && layer.isVector {
            guard let art = doc.posedArt(layer, at: frame), !art.shapes.isEmpty else { continue }
            let fade = layer.opacity * (layer.motion?.pose(at: Double(frame)).opacity ?? 1) * (doc.group(of: layer).map { doc.groupOpacity($0, at: Double(frame)) } ?? 1)
            body += "<g transform=\"\(matrix(doc.layerMatrix(layer, at: Double(frame))))\" opacity=\"\(n(fade))\""
            if let css = layer.blend.css { body += " style=\"mix-blend-mode:\(css)\"" }
            body += ">\n"
            for s in art.shapes {
                body += "<g opacity=\"\(n(s.opacity))\">"
                // An outline goes behind letters, or it would eat into them.
                if s.text != nil, let stroke = s.stroke, s.width > 0 { body += "<path d=\"\(path(s))\" fill=\"none\" \(paint("stroke", stroke)) stroke-width=\"\(n(s.width * 2))\" stroke-linejoin=\"round\"/>" }
                if let fill = s.fill {
                    var with = paint("fill", fill.color)
                    if let end = fill.end {
                        gradients += 1
                        let r = fill.angle * .pi / 180, x = cos(r) / 2, y = sin(r) / 2
                        defs += "<linearGradient id=\"g\(gradients)\" x1=\"\(n(0.5 - x))\" y1=\"\(n(0.5 - y))\" x2=\"\(n(0.5 + x))\" y2=\"\(n(0.5 + y))\">"
                            + "<stop offset=\"0\" \(paint("stop-color", fill.color).replacingOccurrences(of: "stop-color-opacity", with: "stop-opacity"))/>"
                            + "<stop offset=\"1\" \(paint("stop-color", end).replacingOccurrences(of: "stop-color-opacity", with: "stop-opacity"))/></linearGradient>\n"
                        with = "fill=\"url(#g\(gradients))\""
                    }
                    body += "<path d=\"\(path(s))\" \(with)/>"
                }
                if let stroke = s.stroke, s.text == nil {
                    if s.nodes.count > 1 && s.hasEvenWidth {
                        body += "<path d=\"\(path(s))\" fill=\"none\" \(paint("stroke", stroke)) stroke-width=\"\(n(s.width * s.nodes[0].w))\" stroke-linecap=\"round\" stroke-linejoin=\"round\"/>"
                    } else {
                        let p = s.strokePieces()
                        var d = p.quads.map { "M" + $0.map { "\(n($0.x)) \(n($0.y))" }.joined(separator: "L") + "Z" }.joined()
                        for c in p.circles where c.w > 0.005 { d += "M\(n(c.x + c.w)) \(n(c.y))a\(n(c.w)) \(n(c.w)) 0 1 1 \(n(-2 * c.w)) 0a\(n(c.w)) \(n(c.w)) 0 1 1 \(n(2 * c.w)) 0Z" }
                        body += "<path d=\"\(d)\" \(paint("fill", stroke))/>"
                    }
                }
                body += "</g>\n"
            }
            body += "</g>\n"
        }
        let w = doc.outputWidth, h = doc.outputHeight
        if background && !doc.transparentBackground { body = "<rect width=\"\(doc.width)\" height=\"\(doc.height)\" \(paint("fill", doc.background))/>\n" + body }
        if let view = doc.viewMatrix(at: Double(frame))?.inverted {
            body = "<g transform=\"\(matrix(view))\">\n\(body)</g>\n"
        }
        return "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"\(w)\" height=\"\(h)\" viewBox=\"0 0 \(w) \(h)\">\n" + (defs.isEmpty ? "" : "<defs>\(defs)</defs>\n") + body + "</svg>\n"
    }
}

extension Affine {
    var inverted: Affine? {
        let det = a * d - b * c
        guard abs(det) > 1e-12 else { return nil }
        return Affine(a: d / det, b: -b / det, c: -c / det, d: a / det, tx: (c * ty - d * tx) / det, ty: (b * tx - a * ty) / det)
    }
}

extension BlendMode {
    var css: String? {
        switch self {
        case .normal: return nil
        case .multiply: return "multiply"
        case .screen: return "screen"
        case .overlay: return "overlay"
        case .add: return "plus-lighter"
        case .darken: return "darken"
        case .lighten: return "lighten"
        case .softLight: return "soft-light"
        case .hardLight: return "hard-light"
        case .colorDodge: return "color-dodge"
        case .colorBurn: return "color-burn"
        case .difference: return "difference"
        }
    }
}
