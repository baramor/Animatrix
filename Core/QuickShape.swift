#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

/// A clean shape recognized in a rough stroke.
struct QuickShape: Equatable {
    struct P: Equatable { var x: Double, y: Double }

    enum Figure: Equatable {
        case line(P, P)
        /// From, to, and how far the middle bows out to the left of the way there.
        case arc(P, P, bow: Double)
        case ellipse(center: P, rx: Double, ry: Double, angle: Double)
        case polygon([P])
        case path([P])
    }
    var figure: Figure

    var name: String {
        switch figure {
        case .line: return "Line"
        case .arc: return "Arc"
        case .ellipse(_, let a, let b, _): return abs(a - b) < 0.01 * max(a, b) ? "Circle" : "Ellipse"
        case .polygon(let p): return p.count == 3 ? "Triangle" : (p.count == 4 ? (isSquare(p) ? "Square" : (isRectangle(p) ? "Rectangle" : "Four Sides")) : "\(p.count) Sides")
        case .path: return "Straight Edges"
        }
    }
    var isClosed: Bool {
        switch figure { case .ellipse, .polygon: return true; default: return false }
    }

    // MARK: Recognizing

    /// `size` is the smallest shape worth fixing, in the same units as the points.
    static func recognize(_ raw: [P], size: Double) -> QuickShape? {
        let p = resample(raw, 96)
        guard p.count > 8 else { return nil }
        let length = zip(p, p.dropFirst()).reduce(0) { $0 + away($1.0, $1.1) }
        let x0 = p.map(\.x).min()!, x1 = p.map(\.x).max()!, y0 = p.map(\.y).min()!, y1 = p.map(\.y).max()!
        let across = hypot(x1 - x0, y1 - y0)
        guard across >= size else { return nil }
        let a = p[0], b = p[p.count - 1], gap = away(a, b)

        if gap > across * 0.5 || gap > length * 0.3 {
            // Open strokes: a line, an arc, or a few straight pieces.
            let off = p.map { side($0, a, b) }
            let most = off.map(abs).max()!
            if most < gap * 0.055 { return QuickShape(figure: .line(a, b)) }
            let corners = simplify(p, across * 0.055)
            let straight = corners.count > 2 && corners.count <= 7 ? average(p) { q in zip(corners, corners.dropFirst()).map { toSegment(q, $0.0, $0.1) }.min()! } : .infinity
            var curved = Double.infinity, bow = 0.0
            // An arc bows to one side only.
            if off.allSatisfy({ $0 > -gap * 0.05 }) || off.allSatisfy({ $0 < gap * 0.05 }), gap > across * 0.25 {
                bow = off.max { abs($0) < abs($1) }!
                var best = bow
                for k in [0.85, 0.9, 0.95, 1, 1.05, 1.1] {
                    let made = arcPoints(a, b, bow * k), e = average(p) { q in zip(made, made.dropFirst()).map { toSegment(q, $0.0, $0.1) }.min()! }
                    if e < curved { curved = e; best = bow * k }
                }
                bow = best
            }
            if curved < across * 0.03, curved < straight * 1.6 { return QuickShape(figure: .arc(a, b, bow: bow)) }
            if straight < across * 0.025 { return QuickShape(figure: .path(corners)) }
            return nil
        }

        // Closed strokes: the best ellipse against the best set of straight sides.
        guard let round = ellipse(p) else { return nil }
        let roundness = average(p) { q in
            let c = cos(round.angle), s = sin(round.angle), dx = q.x - round.center.x, dy = q.y - round.center.y
            let u = (dx * c + dy * s) / round.rx, v = (-dx * s + dy * c) / round.ry
            return abs(hypot(u, v) - 1) * min(round.rx, round.ry)
        }
        var best: [P]?, error = Double.infinity
        if let corners = closedCorners(p, across), (3...6).contains(corners.count) {
            let e = average(p) { q in corners.indices.map { toSegment(q, corners[$0], corners[($0 + 1) % corners.count]) }.min()! }
            // Rounder shapes always need more corners, so each one past four has to earn its place.
            error = e * (corners.count > 4 ? 1.7 : 1)
            best = corners
        }
        if let best, error < roundness * 0.95, error < across * 0.04 { return QuickShape(figure: .polygon(neat(best))) }
        guard roundness < across * 0.055 else { return nil }
        var (rx, ry, angle) = (round.rx, round.ry, round.angle)
        if min(rx, ry) / max(rx, ry) > 0.9 { rx = (rx + ry) / 2; ry = rx; angle = 0 } else { angle = level(angle, within: 0.11) }
        return QuickShape(figure: .ellipse(center: round.center, rx: rx, ry: ry, angle: angle))
    }

    // MARK: Changing

    /// Follows the pencil after snapping: a line's end goes with it; other shapes grow and turn about their middle.
    func dragged(from start: P, to now: P) -> QuickShape {
        switch figure {
        case .line(let a, _): return QuickShape(figure: .line(a, now))
        case .arc(let a, let b, let bow):
            let k = Self.away(a, now) / max(1e-6, Self.away(a, b))
            return QuickShape(figure: .arc(a, now, bow: bow * k))
        default:
            let c = center, u = P(x: start.x - c.x, y: start.y - c.y), v = P(x: now.x - c.x, y: now.y - c.y)
            let d = hypot(u.x, u.y)
            guard d > 1e-6 else { return self }
            let k = max(0.05, hypot(v.x, v.y) / d)
            // A small slip shouldn't tip a level shape.
            var turn = atan2(u.x * v.y - u.y * v.x, u.x * v.x + u.y * v.y)
            turn = abs(turn) < 0.09 ? 0 : turn - (turn < 0 ? -0.09 : 0.09)
            let cs = cos(turn) * k, sn = sin(turn) * k
            func m(_ p: P) -> P { let x = p.x - c.x, y = p.y - c.y; return P(x: c.x + cs * x - sn * y, y: c.y + sn * x + cs * y) }
            switch figure {
            case .ellipse(_, let rx, let ry, let a): return QuickShape(figure: .ellipse(center: c, rx: rx * k, ry: ry * k, angle: a + turn))
            case .polygon(let p): return QuickShape(figure: .polygon(p.map(m)))
            case .path(let p): return QuickShape(figure: .path(p.map(m)))
            default: return self
            }
        }
    }

    /// The perfect version: circles, squares, equal sides, and lines at tidy angles.
    var even: QuickShape {
        switch figure {
        case .line(let a, let b):
            let r = Self.away(a, b), t = (atan2(b.y - a.y, b.x - a.x) / (.pi / 12)).rounded() * (.pi / 12)
            return QuickShape(figure: .line(a, P(x: a.x + r * cos(t), y: a.y + r * sin(t))))
        case .arc(let a, let b, let bow):
            // A half circle.
            return QuickShape(figure: .arc(a, b, bow: Self.away(a, b) / 2 * (bow < 0 ? -1 : 1)))
        case .ellipse(let c, let rx, let ry, _):
            let r = (rx * ry).squareRoot()
            return QuickShape(figure: .ellipse(center: c, rx: r, ry: r, angle: 0))
        case .polygon(let p):
            let c = center, n = p.count, r = p.reduce(0) { $0 + Self.away($1, c) } / Double(n)
            // Turned to sit as close as possible to the corners as drawn.
            let sweep = (p[0].x - c.x) * (p[1].y - c.y) - (p[0].y - c.y) * (p[1].x - c.x) < 0 ? -1.0 : 1.0
            var sx = 0.0, sy = 0.0
            for (i, q) in p.enumerated() { let a = atan2(q.y - c.y, q.x - c.x) - sweep * Double(i) * 2 * .pi / Double(n); sx += cos(a); sy += sin(a) }
            var start = atan2(sy, sx)
            // Level a side if it's nearly level already.
            let sideAngle = start + sweep * (.pi / Double(n) + .pi / 2), step = 2 * Double.pi / Double(n)
            for k in 0..<n {
                let a = sideAngle + Double(k) * step, off = atan2(sin(a), cos(a)), flat = (off / .pi).rounded() * .pi
                if abs(off - flat) < 0.15 { start -= off - flat; break }
            }
            return QuickShape(figure: .polygon((0..<n).map { let a = start + sweep * Double($0) * step; return P(x: c.x + r * cos(a), y: c.y + r * sin(a)) }))
        case .path: return self
        }
    }

    var center: P {
        switch figure {
        case .line(let a, let b), .arc(let a, let b, _): return P(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        case .ellipse(let c, _, _, _): return c
        case .polygon(let p), .path(let p): return P(x: p.reduce(0) { $0 + $1.x } / Double(p.count), y: p.reduce(0) { $0 + $1.y } / Double(p.count))
        }
    }

    // MARK: Drawing

    /// Runs to draw with a brush. Each run is smooth; corners fall between runs.
    var runs: [[P]] {
        switch figure {
        case .line(let a, let b): return [[a, b]]
        case .arc(let a, let b, let bow): return [Self.arcPoints(a, b, bow)]
        case .ellipse(let c, let rx, let ry, let angle):
            let n = 120
            return [(0...n).map { i in
                let t = Double(i) / Double(n) * 2 * .pi, x = rx * cos(t), y = ry * sin(t)
                return P(x: c.x + x * cos(angle) - y * sin(angle), y: c.y + x * sin(angle) + y * cos(angle))
            }]
        case .polygon(let p): return p.indices.map { [p[$0], p[($0 + 1) % p.count]] }
        case .path(let p): return zip(p, p.dropFirst()).map { [$0, $1] }
        }
    }

    /// Stamps along the shape at one steady pressure.
    func stamps(brush: Brush, pressure: Double) -> [Stamp] {
        var brush = brush
        brush.stabilization = 0
        var out: [Stamp] = []
        for (n, run) in runs.enumerated() {
            var b = StrokeBuilder(brush: brush, seed: UInt64(n + 1))
            for q in run { out += b.add(StrokeSample(position: CGPoint(x: q.x, y: q.y), pressure: pressure)) }
            out += b.finish()
        }
        return out
    }

    /// An editable vector version with as few points as possible.
    var shape: VShape {
        switch figure {
        case .line(let a, let b): return VShape(nodes: [VNode(x: a.x, y: a.y), VNode(x: b.x, y: b.y)])
        case .polygon(let p): return VShape(nodes: p.map { VNode(x: $0.x, y: $0.y, isCorner: true) }, isClosed: true)
        case .path(let p): return VShape(nodes: p.map { VNode(x: $0.x, y: $0.y, isCorner: true) })
        case .arc(let a, let b, let bow):
            return VShape(nodes: CurveFit.nodes(for: Self.arcPoints(a, b, bow).map { VPoint(x: $0.x, y: $0.y) }, tolerance: 0.4, width: 1))
        case .ellipse(let c, let rx, let ry, let angle):
            let k = 0.5523, cs = cos(angle), sn = sin(angle)
            func turn(_ x: Double, _ y: Double) -> P { P(x: x * cs - y * sn, y: x * sn + y * cs) }
            let nodes = (0..<4).map { i -> VNode in
                let (x, y) = [(1.0, 0.0), (0, 1), (-1, 0), (0, -1)][i], at = turn(x * rx, y * ry), h = turn(-y * rx * k, x * ry * k)
                return VNode(x: c.x + at.x, y: c.y + at.y, inX: -h.x, inY: -h.y, outX: h.x, outY: h.y)
            }
            return VShape(nodes: nodes, isClosed: true)
        }
    }

    /// Stamps along any path, for shapes whose points were edited.
    static func stamps(along s: VShape, brush: Brush, pressure: Double) -> [Stamp] {
        guard s.nodes.count > 1 else { return [] }
        var brush = brush
        brush.stabilization = 0
        // Corners split the line, so each side starts and ends crisply.
        var runs: [[VPoint]] = [], run = [VPoint(x: s.nodes[0].x, y: s.nodes[0].y, w: s.nodes[0].w)]
        for i in 0..<s.segmentCount {
            let (a, b) = s.ends(i), isStraight = a.outX == 0 && a.outY == 0 && b.inX == 0 && b.inY == 0, n = isStraight ? 1 : 32
            for k in 1...n { run.append(s.point(i, Double(k) / Double(n))) }
            if b.isCorner, i < s.segmentCount - 1 { runs.append(run); run = [run[run.count - 1]] }
        }
        runs.append(run)
        var out: [Stamp] = []
        for (n, run) in runs.enumerated() {
            var b = StrokeBuilder(brush: brush, seed: UInt64(n + 1))
            for q in run { out += b.add(StrokeSample(position: CGPoint(x: q.x, y: q.y), pressure: pressure * q.w)) }
            out += b.finish()
        }
        return out
    }

    // MARK: Geometry

    private static func away(_ a: P, _ b: P) -> Double { hypot(a.x - b.x, a.y - b.y) }
    private static func average(_ p: [P], _ f: (P) -> Double) -> Double { p.reduce(0) { $0 + f($1) } / Double(p.count) }
    /// Signed distance from the line through two points.
    private static func side(_ p: P, _ a: P, _ b: P) -> Double { ((p.x - a.x) * (b.y - a.y) - (p.y - a.y) * (b.x - a.x)) / max(1e-9, away(a, b)) }
    private static func toSegment(_ p: P, _ a: P, _ b: P) -> Double {
        let dx = b.x - a.x, dy = b.y - a.y, l = dx * dx + dy * dy
        let t = l > 0 ? min(max(((p.x - a.x) * dx + (p.y - a.y) * dy) / l, 0), 1) : 0
        return hypot(p.x - a.x - dx * t, p.y - a.y - dy * t)
    }

    private static func resample(_ raw: [P], _ n: Int) -> [P] {
        var p: [P] = []
        for q in raw where p.last.map({ away($0, q) > 1e-6 }) ?? true { p.append(q) }
        guard p.count > 1 else { return p }
        let step = zip(p, p.dropFirst()).reduce(0) { $0 + away($1.0, $1.1) } / Double(n - 1)
        var out = [p[0]], left = step, last = p[0], i = 1
        while i < p.count, out.count < n - 1 {
            let d = away(last, p[i])
            if d >= left {
                last = P(x: last.x + (p[i].x - last.x) * left / d, y: last.y + (p[i].y - last.y) * left / d)
                out.append(last)
                left = step
            } else { left -= d; last = p[i]; i += 1 }
        }
        out.append(p[p.count - 1])
        return out
    }

    /// Points along the circle through both ends that bows out this far.
    private static func arcPoints(_ a: P, _ b: P, _ bow: Double) -> [P] {
        let w = away(a, b)
        guard abs(bow) > w * 0.002, w > 0 else { return [a, b] }
        let r = (w * w / 4 + bow * bow) / (2 * abs(bow)), half = 2 * atan2(abs(bow), w / 2)
        // `side` is positive to one hand; the middle of the arc lies there.
        let nx = (b.y - a.y) / w * (bow < 0 ? -1 : 1), ny = -(b.x - a.x) / w * (bow < 0 ? -1 : 1)
        let mx = (a.x + b.x) / 2, my = (a.y + b.y) / 2, cx = mx + nx * (abs(bow) - r), cy = my + ny * (abs(bow) - r)
        let ux = (b.x - a.x) / w, uy = (b.y - a.y) / w, n = 64
        return (0...n).map { i in
            let t = -half + 2 * half * Double(i) / Double(n)
            return P(x: cx + r * (cos(t) * nx + sin(t) * ux), y: cy + r * (cos(t) * ny + sin(t) * uy))
        }
    }

    /// Douglas-Peucker: keeps only the points that matter.
    private static func simplify(_ p: [P], _ slack: Double) -> [P] {
        guard p.count > 2 else { return p }
        let a = p[0], b = p[p.count - 1]
        var far = 0, most = 0.0
        for i in 1..<p.count - 1 { let d = toSegment(p[i], a, b); if d > most { most = d; far = i } }
        guard most > slack else { return [a, b] }
        return simplify(Array(p[0...far]), slack).dropLast() + simplify(Array(p[far...]), slack)
    }

    /// Corners of a closed stroke, placed where its straightened sides cross.
    private static func closedCorners(_ p: [P], _ across: Double) -> [P]? {
        var ring = p
        if away(p[0], p[p.count - 1]) < across * 0.02 { ring.removeLast() }
        let n = ring.count, c = P(x: average(ring, \.x), y: average(ring, \.y))
        // The furthest point is always a corner, so start there.
        let start = ring.indices.max { away(ring[$0], c) < away(ring[$1], c) }!
        ring = Array(ring[start...] + ring[..<start])
        let opposite = ring.indices.max { away(ring[$0], ring[0]) < away(ring[$1], ring[0]) }!
        guard opposite > 1, opposite < n - 1 else { return nil }
        let slack = across * 0.055
        var corners = simplify(Array(ring[0...opposite]), slack).dropLast() + simplify(Array(ring[opposite...]) + [ring[0]], slack).dropLast()
        // Overlapping or not quite meeting ends leave extra corners close together or along a side.
        var changed = true
        while changed, corners.count > 3 {
            changed = false
            for i in corners.indices {
                let a = corners[(i + corners.count - 1) % corners.count], b = corners[i], d = corners[(i + 1) % corners.count]
                let turn = abs(atan2((b.x - a.x) * (d.y - b.y) - (b.y - a.y) * (d.x - b.x), (b.x - a.x) * (d.x - b.x) + (b.y - a.y) * (d.y - b.y)))
                if away(b, d) < across * 0.12 {
                    corners[i] = P(x: (b.x + d.x) / 2, y: (b.y + d.y) / 2)
                    corners.remove(at: (i + 1) % corners.count)
                    changed = true
                    break
                }
                if turn < 0.42 { corners.remove(at: i); changed = true; break }
            }
        }
        let k = corners.count
        guard (3...6).contains(k) else { return Array(corners) }
        // Straighten each side through the middle of its points.
        var lines: [(p: P, d: P)?] = []
        let list = Array(corners)
        let at = list.map { q in ring.indices.min { away(ring[$0], q) < away(ring[$1], q) }! }
        for i in 0..<k {
            var a = at[i], b = at[(i + 1) % k]
            if b <= a { b += n }
            let trim = max(1, (b - a) / 6)
            a += trim; b -= trim
            guard b - a >= 2 else { lines.append(nil); continue }
            let q = (a...b).map { ring[$0 % n] }, m = P(x: average(q, \.x), y: average(q, \.y))
            let xx = average(q) { ($0.x - m.x) * ($0.x - m.x) }, yy = average(q) { ($0.y - m.y) * ($0.y - m.y) }, xy = average(q) { ($0.x - m.x) * ($0.y - m.y) }
            let t = 0.5 * atan2(2 * xy, xx - yy)
            lines.append((m, P(x: cos(t), y: sin(t))))
        }
        return (0..<k).map { i in
            guard let u = lines[(i + k - 1) % k], let v = lines[i] else { return list[i] }
            let det = u.d.x * v.d.y - u.d.y * v.d.x
            guard abs(det) > 0.2 else { return list[i] }
            let t = ((v.p.x - u.p.x) * v.d.y - (v.p.y - u.p.y) * v.d.x) / det, q = P(x: u.p.x + u.d.x * t, y: u.p.y + u.d.y * t)
            return away(q, list[i]) < across * 0.2 ? q : list[i]
        }
    }

    /// The ellipse with the same area and spread as the stroke's inside.
    private static func ellipse(_ p: [P]) -> (center: P, rx: Double, ry: Double, angle: Double)? {
        var area = 0.0, cx = 0.0, cy = 0.0
        for i in p.indices {
            let a = p[i], b = p[(i + 1) % p.count], w = a.x * b.y - b.x * a.y
            area += w / 2; cx += (a.x + b.x) * w / 6; cy += (a.y + b.y) * w / 6
        }
        guard abs(area) > 1e-6 else { return nil }
        cx /= area; cy /= area
        var xx = 0.0, yy = 0.0, xy = 0.0
        for i in p.indices {
            let a = P(x: p[i].x - cx, y: p[i].y - cy), q = p[(i + 1) % p.count], b = P(x: q.x - cx, y: q.y - cy), w = a.x * b.y - b.x * a.y
            xx += (a.x * a.x + a.x * b.x + b.x * b.x) * w / 12
            yy += (a.y * a.y + a.y * b.y + b.y * b.y) * w / 12
            xy += (a.x * b.y + 2 * a.x * a.y + 2 * b.x * b.y + b.x * a.y) * w / 24
        }
        xx /= area; yy /= area; xy /= area
        let mid = (xx + yy) / 2, d = hypot((xx - yy) / 2, xy)
        guard mid - d > 0 else { return nil }
        return (P(x: cx, y: cy), 2 * (mid + d).squareRoot(), 2 * (mid - d).squareRoot(), 0.5 * atan2(2 * xy, xx - yy))
    }

    /// Pulls an angle onto the nearest quarter turn if it's close.
    private static func level(_ a: Double, within: Double) -> Double {
        let flat = (a / (.pi / 2)).rounded() * (.pi / 2)
        return abs(a - flat) < within ? flat : a
    }

    private func isRectangle(_ p: [P]) -> Bool { p.indices.allSatisfy { abs(Self.cosine(p, $0)) < 0.01 } }
    private func isSquare(_ p: [P]) -> Bool { isRectangle(p) && abs(Self.away(p[0], p[1]) / max(1e-6, Self.away(p[1], p[2])) - 1) < 0.01 }
    private static func cosine(_ p: [P], _ i: Int) -> Double {
        let a = p[(i + p.count - 1) % p.count], b = p[i], c = p[(i + 1) % p.count]
        return ((a.x - b.x) * (c.x - b.x) + (a.y - b.y) * (c.y - b.y)) / max(1e-9, away(a, b) * away(c, b))
    }

    /// Squares up four corners that were clearly meant as a rectangle, and levels shapes that are nearly level.
    private static func neat(_ p: [P]) -> [P] {
        let c = P(x: average(p, \.x), y: average(p, \.y))
        if p.count == 4, p.indices.allSatisfy({ abs(cosine(p, $0)) < 0.33 }) {
            // Direction of the sides, with the other pair turned a quarter.
            var sx = 0.0, sy = 0.0
            for i in 0..<4 {
                let a = p[i], b = p[(i + 1) % 4], t = atan2(b.y - a.y, b.x - a.x) * 4, l = away(a, b)
                sx += cos(t) * l; sy += sin(t) * l
            }
            let t = level(atan2(sy, sx) / 4, within: 0.14), u = P(x: cos(t), y: sin(t)), v = P(x: -u.y, y: u.x)
            let w = average(p) { abs(($0.x - c.x) * u.x + ($0.y - c.y) * u.y) }, h = average(p) { abs(($0.x - c.x) * v.x + ($0.y - c.y) * v.y) }
            var made = [(-w, -h), (w, -h), (w, h), (-w, h)].map { P(x: c.x + u.x * $0.0 + v.x * $0.1, y: c.y + u.y * $0.0 + v.y * $0.1) }
            // Start from the corner the stroke started nearest to.
            let first = made.indices.min { away(made[$0], p[0]) < away(made[$1], p[0]) }!
            made = Array(made[first...] + made[..<first])
            return made
        }
        // Level the longest side if it's almost level.
        let i = p.indices.max { away(p[$0], p[($0 + 1) % p.count]) < away(p[$1], p[($1 + 1) % p.count]) }!, q = p[(i + 1) % p.count]
        let t = atan2(q.y - p[i].y, q.x - p[i].x), turn = level(t, within: 0.11) - t
        return p.map { P(x: c.x + cos(turn) * ($0.x - c.x) - sin(turn) * ($0.y - c.y), y: c.y + sin(turn) * ($0.x - c.x) + cos(turn) * ($0.y - c.y)) }
    }
}
