import Foundation

/// Thins out a path's points. Every result stays within a chosen distance of the original path,
/// and the slow part is done once, so a slider can try one distance after another.
struct Simplifier {
    let shape: VShape
    /// Points along each stretch between two of the original points, without its start.
    private var runs: [[VPoint]] = []
    /// Points in the order they can go, with how far the path strays once they have.
    private var order: [(node: Int, away: Double)] = []

    init(_ shape: VShape, upTo most: Double) {
        self.shape = shape
        let n = shape.nodes.count, least = shape.isClosed ? 3 : 2
        guard shape.text == nil, n > least else { return }
        for i in 0..<shape.segmentCount {
            let (a, b) = shape.ends(i)
            let l = hypot(a.outX, a.outY) + hypot(b.x + b.inX - a.x - a.outX, b.y + b.inY - a.y - a.outY) + hypot(b.inX, b.inY)
            let k = min(48, max(5, Int(l / 2.5)))
            runs.append((1...k).map { shape.point(i, Double($0) / Double(k)) })
        }
        // A hole is joined to its outline by a slit whose two sides lie on each other. They have to stay together.
        var spots: [SIMD2<Int>: Int] = [:]
        func spot(_ v: VNode) -> SIMD2<Int> { SIMD2(Int((v.x * 50).rounded()), Int((v.y * 50).rounded())) }
        for v in shape.nodes { spots[spot(v), default: 0] += 1 }
        var stays = shape.nodes.map { spots[spot($0)]! > 1 }
        if !shape.isClosed { stays[0] = true; stays[n - 1] = true }

        var before = (0..<n).map { ($0 + n - 1) % n }, after = (0..<n).map { ($0 + 1) % n }
        var cost = [Double](repeating: .infinity, count: n)
        for i in 0..<n where !stays[i] { cost[i] = Self.fit(run(before[i], after[i]), shape.width).away }
        var left = n
        while left > least {
            var i = 0
            for j in 1..<n where cost[j] < cost[i] { i = j }
            guard cost[i] <= most else { break }
            order.append((i, cost[i]))
            cost[i] = .infinity
            stays[i] = true
            let p = before[i], q = after[i]
            after[p] = q
            before[q] = p
            left -= 1
            if !stays[p] { cost[p] = Self.fit(run(before[p], after[p]), shape.width).away }
            if !stays[q] { cost[q] = Self.fit(run(before[q], after[q]), shape.width).away }
        }
    }

    /// The path from one original point to a later one.
    private func run(_ a: Int, _ b: Int) -> [VPoint] {
        let n = shape.nodes.count, s = shape.nodes[a]
        var out = [VPoint(x: s.x, y: s.y, w: s.w)], i = a
        repeat { out += runs[i]; i = (i + 1) % n } while i != b
        guard out.count > 90 else { return out }
        let k = Double(out.count - 1) / 80
        return (0...80).map { out[min(out.count - 1, Int((Double($0) * k).rounded()))] }
    }

    func result(within tolerance: Double) -> VShape {
        guard !order.isEmpty, tolerance > 0 else { return shape }
        var gone = Set<Int>()
        for o in order { if o.away > tolerance { break }; gone.insert(o.node) }
        guard !gone.isEmpty else { return shape }
        let kept = shape.nodes.indices.filter { !gone.contains($0) }, k = kept.count
        let pieces = shape.isClosed ? k : k - 1
        var points: [[VPoint]] = [], fits: [Fit] = []
        for i in 0..<pieces {
            let p = run(kept[i], kept[(i + 1) % k])
            points.append(p)
            fits.append(Self.isStraight(p, tolerance) ? Fit(away: 0, isStraight: true) : Self.fit(p, shape.width))
        }
        var out = shape
        out.nodes = kept.map { var v = shape.nodes[$0]; (v.inX, v.inY, v.outX, v.outY, v.isCorner) = (0, 0, 0, 0, true); return v }
        // Where two curves nearly line up, make them flow into each other.
        var ways: [(x: Double, y: Double)?] = Array(repeating: nil, count: k)
        for i in 0..<k {
            let isEnd = !shape.isClosed && (i == 0 || i == k - 1)
            guard !isEnd else { continue }
            let l = (i + pieces - 1) % pieces, r = i, a = Self.way(points[l], fits[l], atStart: false), b = Self.way(points[r], fits[r], atStart: true)
            guard a.x * b.x + a.y * b.y > 0.9, !(fits[l].isStraight && fits[r].isStraight) else { continue }
            // A straight side decides the direction, so it stays straight.
            let x = fits[l].isStraight ? a.x : (fits[r].isStraight ? b.x : a.x + b.x), y = fits[l].isStraight ? a.y : (fits[r].isStraight ? b.y : a.y + b.y)
            let d = max(1e-9, hypot(x, y))
            ways[i] = (x / d, y / d)
            out.nodes[i].isCorner = false
        }
        for i in 0..<pieces where !fits[i].isStraight {
            let j = (i + 1) % k, p = points[i], a = p[0], b = p[p.count - 1]
            var f = fits[i]
            if ways[i] != nil || ways[j] != nil {
                let s = ways[i] ?? Self.way(p, f, atStart: true), e = ways[j] ?? Self.way(p, f, atStart: false)
                f = Self.fit(p, shape.width, leaving: s, arriving: e)
            }
            out.nodes[i].outX = f.x1 - a.x; out.nodes[i].outY = f.y1 - a.y
            out.nodes[j].inX = f.x2 - b.x; out.nodes[j].inY = f.y2 - b.y
        }
        return out
    }

    // MARK: One curve through many points

    private struct Fit { var x1 = 0.0, y1 = 0.0, x2 = 0.0, y2 = 0.0; var away = 0.0; var isStraight = false }

    private static func isStraight(_ p: [VPoint], _ tolerance: Double) -> Bool {
        let a = p[0], b = p[p.count - 1], d = hypot(b.x - a.x, b.y - a.y)
        guard d > tolerance else { return false }
        return p.allSatisfy { abs(($0.x - a.x) * (b.y - a.y) - ($0.y - a.y) * (b.x - a.x)) / d <= tolerance }
    }

    /// Direction of travel at one end.
    private static func way(_ p: [VPoint], _ f: Fit, atStart: Bool) -> (x: Double, y: Double) {
        let a = p[0], b = p[p.count - 1]
        var x = atStart ? f.x1 - a.x : b.x - f.x2, y = atStart ? f.y1 - a.y : b.y - f.y2
        if f.isStraight || hypot(x, y) < 1e-6 { x = b.x - a.x; y = b.y - a.y }
        let d = max(1e-9, hypot(x, y))
        return (x / d, y / d)
    }

    /// Least squares. Handles go where they like unless directions are given.
    private static func fit(_ p: [VPoint], _ width: Double, leaving: (x: Double, y: Double)? = nil, arriving: (x: Double, y: Double)? = nil) -> Fit {
        let a = p[0], b = p[p.count - 1]
        var u = [0.0]
        for (q, r) in zip(p, p.dropFirst()) { u.append(u.last! + hypot(r.x - q.x, r.y - q.y)) }
        let total = u.last!
        guard total > 1e-9 else { return Fit(x1: a.x, y1: a.y, x2: b.x, y2: b.y) }
        u = u.map { $0 / total }
        // Width changes evenly along what is left.
        var thick = 0.0
        for (i, q) in p.enumerated() { thick = max(thick, abs(a.w + (b.w - a.w) * u[i] - q.w) * width / 2) }
        var best = Fit(x1: a.x + (b.x - a.x) / 3, y1: a.y + (b.y - a.y) / 3, x2: b.x - (b.x - a.x) / 3, y2: b.y - (b.y - a.y) / 3, away: .infinity)
        for round in 0..<4 {
            var c11 = 0.0, c12 = 0.0, c22 = 0.0, r1 = (0.0, 0.0), r2 = (0.0, 0.0)
            for (i, t) in u.enumerated() {
                let s = 1 - t, b0 = s * s * s, b1 = 3 * s * s * t, b2 = 3 * s * t * t, b3 = t * t * t
                let x = p[i].x - b0 * a.x - b3 * b.x, y = p[i].y - b0 * a.y - b3 * b.y
                c11 += b1 * b1; c12 += b1 * b2; c22 += b2 * b2
                r1.0 += b1 * x; r1.1 += b1 * y; r2.0 += b2 * x; r2.1 += b2 * y
            }
            var f = best
            if let s = leaving, let e = arriving {
                // Only the lengths are free: P1 = a + s l1, P2 = b - e l2.
                let q1 = (r1.0 - c11 * a.x - c12 * b.x, r1.1 - c11 * a.y - c12 * b.y), q2 = (r2.0 - c12 * a.x - c22 * b.x, r2.1 - c12 * a.y - c22 * b.y)
                let m11 = c11, m12 = -c12 * (s.x * e.x + s.y * e.y), m22 = c22
                let v1 = q1.0 * s.x + q1.1 * s.y, v2 = -(q2.0 * e.x + q2.1 * e.y), det = m11 * m22 - m12 * m12
                var l1 = abs(det) > 1e-12 ? (v1 * m22 - m12 * v2) / det : total / 3, l2 = abs(det) > 1e-12 ? (m11 * v2 - m12 * v1) / det : total / 3
                if l1 < total * 0.02 || l1 > total * 1.5 { l1 = total / 3 }
                if l2 < total * 0.02 || l2 > total * 1.5 { l2 = total / 3 }
                (f.x1, f.y1, f.x2, f.y2) = (a.x + s.x * l1, a.y + s.y * l1, b.x - e.x * l2, b.y - e.y * l2)
            } else {
                let det = c11 * c22 - c12 * c12
                guard abs(det) > 1e-12 else { break }
                (f.x1, f.y1, f.x2, f.y2) = ((r1.0 * c22 - c12 * r2.0) / det, (r1.1 * c22 - c12 * r2.1) / det, (c11 * r2.0 - c12 * r1.0) / det, (c11 * r2.1 - c12 * r1.1) / det)
                // Wild handles mean there was too little to go on.
                if hypot(f.x1 - a.x, f.y1 - a.y) > total * 1.5 || hypot(f.x2 - b.x, f.y2 - b.y) > total * 1.5 { break }
            }
            let piece = VShape(nodes: [VNode(x: a.x, y: a.y, outX: f.x1 - a.x, outY: f.y1 - a.y), VNode(x: b.x, y: b.y, inX: f.x2 - b.x, inY: f.y2 - b.y)])
            var away = 0.0
            for i in p.indices.dropFirst().dropLast() {
                let t = u[i], s = 1 - t, q = piece.point(0, t), ex = q.x - p[i].x, ey = q.y - p[i].y
                away = max(away, hypot(ex, ey))
                guard round < 3 else { continue }
                let dx = 3 * (s * s * (f.x1 - a.x) + 2 * s * t * (f.x2 - f.x1) + t * t * (b.x - f.x2)), dy = 3 * (s * s * (f.y1 - a.y) + 2 * s * t * (f.y2 - f.y1) + t * t * (b.y - f.y2))
                let d2x = 6 * (s * (f.x2 - 2 * f.x1 + a.x) + t * (b.x - 2 * f.x2 + f.x1)), d2y = 6 * (s * (f.y2 - 2 * f.y1 + a.y) + t * (b.y - 2 * f.y2 + f.y1))
                let low = dx * dx + dy * dy + ex * d2x + ey * d2y
                if abs(low) > 1e-9 { u[i] = min(max(t - (ex * dx + ey * dy) / low, u[i - 1]), 1) }
            }
            f.away = away
            if away < best.away { best = f }
        }
        if best.away == .infinity {
            let d = max(1e-9, hypot(b.x - a.x, b.y - a.y))
            best.away = p.map { abs(($0.x - a.x) * (b.y - a.y) - ($0.y - a.y) * (b.x - a.x)) / d }.max()!
        }
        best.away = max(best.away, thick)
        return best
    }
}

extension VShape {
    /// The same shape with fewer points, never straying further than `tolerance`.
    func simplified(within tolerance: Double) -> VShape { Simplifier(self, upTo: tolerance).result(within: tolerance) }
}

extension VectorArt {
    var pointCount: Int { shapes.reduce(0) { $0 + ($1.text == nil ? $1.nodes.count : 0) } }
}
