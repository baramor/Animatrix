import Foundation

/// Draws the drawings between two painted ones.
///
/// Each separate thing in the first drawing is paired with one in the second, lined up,
/// then bent to match over a soft grid, so limbs swing instead of fading. The first half of
/// the frames bends the first drawing forward; the second half bends the second one back.
/// Nothing is ever cross-faded, which keeps lines crisp.
struct InBetween {
    typealias P = (x: Double, y: Double)

    /// Turn, size and place of one thing relative to another.
    struct Fit {
        var turn = 0.0, scale = 1.0
        var from: P = (0, 0), to: P = (0, 0)
        func callAsFunction(_ p: P) -> P {
            let c = cos(turn) * scale, s = sin(turn) * scale, x = p.x - from.x, y = p.y - from.y
            return (to.x + c * x - s * y, to.y + s * x + c * y)
        }
        var reversed: Fit { Fit(turn: -turn, scale: 1 / scale, from: to, to: from) }
    }

    /// One thing in a drawing, at the small working size.
    struct Part {
        var label: Int
        var area = 0.0
        var center: P = (0, 0)
        var color = (0.0, 0.0, 0.0)
        var x0 = Int.max, y0 = Int.max, x1 = -1, y1 = -1
    }

    private struct Mesh {
        var fit: Fit
        var points: [P]
        /// Where each point ends up.
        var goals: [P]
        /// Corners of each square, clockwise from the top left.
        var cells: [(Int, Int, Int, Int)]
        var label: Int

        func points(at t: Double) -> [P] {
            let c = cos(fit.turn * t) * pow(fit.scale, t), s = sin(fit.turn * t) * pow(fit.scale, t)
            let back = fit.reversed, mx = fit.from.x + (fit.to.x - fit.from.x) * t, my = fit.from.y + (fit.to.y - fit.from.y) * t
            var now: [P] = points.indices.map { i in
                // What's left after turning and moving is the bend.
                let home = back(goals[i]), p = points[i]
                let x = p.x + (home.x - p.x) * t - fit.from.x, y = p.y + (home.y - p.y) * t - fit.from.y
                return (mx + c * x - s * y, my + s * x + c * y)
            }
            // Straight paths would shorten a swinging limb halfway; squares that keep their shape don't.
            var turns = [Double](repeating: 0, count: points.count)
            if t > 0 { for _ in 0..<10 { InBetween.relax(points, &now, &turns, cells, pow(fit.scale, t)) } }
            return now
        }
    }

    private struct Side {
        var full: Bitmap
        var small: Bitmap
        /// Blurred, for telling whether something is roughly in the right place.
        var soft: Bitmap
        var labels: [Int32]
        var parts: [Part]
    }

    /// A spot on the first drawing and where it belongs on the second, set by hand.
    struct Guide: Equatable, Sendable { var from: P, to: P; static func == (a: Guide, b: Guide) -> Bool { a.from == b.from && a.to == b.to } }

    let shrink: Int
    /// Only the part of the page with drawing on it is looked at, which shows thin lines better.
    private let page: (w: Int, h: Int), corner: (x: Int, y: Int)
    private let a: Side, b: Side
    private var forward: [Mesh] = [], backward: [Mesh] = []
    private var onlyA: Set<Int> = [], onlyB: Set<Int> = []
    /// How far things travel from one drawing to the next, in pixels. A few stray corners don't count.
    var travel: Double {
        let all = forward.flatMap { m in zip(m.points, m.goals).map { hypot($0.x - $1.x, $0.y - $1.y) } }.sorted()
        return all.isEmpty ? 0 : all[all.count * 19 / 20] * Double(shrink)
    }

    /// Things found in both drawings.
    var pairCount: Int { forward.count }

    /// Returns nil if either drawing is empty or `isCancelled` says to stop.
    init?(from first: Bitmap, to second: Bitmap, guides: [Guide] = [], wide: Bool = false, isCancelled: () -> Bool = { false }) {
        guard first.width == second.width, first.height == second.height else { return nil }
        page = (first.width, first.height)
        guard let box = Self.room(first, second) else { return nil }
        corner = (box.x, box.y)
        let first = Self.cut(first, box), second = Self.cut(second, box)
        shrink = max(1, (max(first.width, first.height) + 319) / 320)
        a = Self.side(first, shrink)
        b = Self.side(second, shrink)
        guard !a.parts.isEmpty, !b.parts.isEmpty else { return nil }
        let k = Double(shrink), pins = guides.map { g in Guide(from: ((g.from.x - Double(box.x)) / k, (g.from.y - Double(box.y)) / k), to: ((g.to.x - Double(box.x)) / k, (g.to.y - Double(box.y)) / k)) }
        // Things joined by hand belong together, whatever they look like.
        var joined: [Int: Int] = [:]
        for g in pins {
            if let i = Self.part(a, at: g.from), let j = Self.part(b, at: g.to), joined[i] == nil, !joined.values.contains(j) { joined[i] = j }
        }
        let pairs = Self.pairs(a.parts, b.parts, size: Double(max(a.small.width, a.small.height)), joined: joined)
        onlyA = Set(a.parts.map(\.label)).subtracting(pairs.map { a.parts[$0.0].label })
        onlyB = Set(b.parts.map(\.label)).subtracting(pairs.map { b.parts[$0.1].label })
        for (i, j) in pairs {
            if isCancelled() { return nil }
            let fit = Self.align(a, a.parts[i], b, b.parts[j])
            let mine = pins.filter { Self.part(a, at: $0.from) == i }
            forward.append(Self.bend(a, a.parts[i], b, b.parts[j], fit, mine, wide))
            if isCancelled() { return nil }
            backward.append(Self.bend(b, b.parts[j], a, a.parts[i], fit.reversed, mine.map { Guide(from: $0.to, to: $0.from) }, wide))
        }
    }

    // MARK: Finding things

    /// The part of the page that holds both drawings, with space around it to swing in.
    static func room(_ a: Bitmap, _ b: Bitmap) -> (x: Int, y: Int, w: Int, h: Int)? {
        let w = a.width, h = a.height
        var x0 = w, y0 = h, x1 = -1, y1 = -1
        for m in [a, b] {
            m.px.withUnsafeBufferPointer { px in
                for y in 0..<h { for x in 0..<w where px[(y * w + x) * 4 + 3] > 10 { x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y) } }
            }
        }
        guard x1 >= x0 else { return nil }
        let pad = max(x1 - x0, y1 - y0) / 4 + 24
        x0 = max(0, x0 - pad); y0 = max(0, y0 - pad); x1 = min(w, x1 + pad + 1); y1 = min(h, y1 + pad + 1)
        return (x0, y0, x1 - x0, y1 - y0)
    }

    static func cut(_ m: Bitmap, _ r: (x: Int, y: Int, w: Int, h: Int)) -> Bitmap {
        if r.w == m.width && r.h == m.height { return m }
        var out = Bitmap(width: r.w, height: r.h)
        for y in 0..<r.h { let s = ((y + r.y) * m.width + r.x) * 4; out.px.replaceSubrange(y * r.w * 4..<(y + 1) * r.w * 4, with: m.px[s..<s + r.w * 4]) }
        return out
    }

    /// The thing at a spot, or the nearest one if the spot is beside it.
    private static func part(_ s: Side, at p: P) -> Int? {
        let w = s.small.width, h = s.small.height, x = Int(p.x), y = Int(p.y)
        for r in 0..<40 {
            for j in max(0, y - r)...max(0, min(h - 1, y + r)) { for i in max(0, x - r)...max(0, min(w - 1, x + r)) where j < h && i < w && (abs(j - y) == r || abs(i - x) == r) {
                let l = Int(s.labels[j * w + i])
                if l >= 0, let n = s.parts.firstIndex(where: { $0.label == l }) { return n }
            } }
        }
        return nil
    }

    private static func side(_ full: Bitmap, _ k: Int) -> Side {
        let small = full.shrunk(by: k), w = small.width, h = small.height
        var solid = [Bool](repeating: false, count: w * h)
        // Marks a couple of pixels apart belong together: sketchy lines are full of gaps.
        for y in 0..<h {
            for x in 0..<w where small.px[(y * w + x) * 4 + 3] > 10 {
                for j in max(0, y - 2)...min(h - 1, y + 2) { for i in max(0, x - 2)...min(w - 1, x + 2) { solid[j * w + i] = true } }
            }
        }
        var labels = [Int32](repeating: -1, count: w * h), parts: [Part] = [], stack: [Int] = []
        for start in solid.indices where solid[start] && labels[start] < 0 {
            let n = parts.count
            var part = Part(label: n)
            labels[start] = Int32(n)
            stack.append(start)
            while let at = stack.popLast() {
                let x = at % w, y = at / w, v = Double(small.px[at * 4 + 3]) / 255
                part.area += v
                part.center.x += (Double(x) + 0.5) * v
                part.center.y += (Double(y) + 0.5) * v
                part.color.0 += Double(small.px[at * 4]) / 255
                part.color.1 += Double(small.px[at * 4 + 1]) / 255
                part.color.2 += Double(small.px[at * 4 + 2]) / 255
                part.x0 = min(part.x0, x); part.x1 = max(part.x1, x); part.y0 = min(part.y0, y); part.y1 = max(part.y1, y)
                for (i, j) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)] where i >= 0 && j >= 0 && i < w && j < h {
                    let next = j * w + i
                    if solid[next], labels[next] < 0 { labels[next] = Int32(n); stack.append(next) }
                }
            }
            parts.append(part)
        }
        // Finish the averages. A great many specks count as part of whatever big thing is nearest.
        for i in parts.indices { let v = max(parts[i].area, 1e-6); parts[i].center.x /= v; parts[i].center.y /= v }
        let kept = 24
        if parts.count > kept {
            let order = parts.indices.sorted { parts[$0].area > parts[$1].area }, big = order.prefix(kept)
            var into = Array(parts.indices)
            for i in order.dropFirst(kept) {
                let c = parts[i].center
                into[i] = big.min { hypot(parts[$0].center.x - c.x, parts[$0].center.y - c.y) < hypot(parts[$1].center.x - c.x, parts[$1].center.y - c.y) }!
            }
            for i in labels.indices where labels[i] >= 0 { labels[i] = Int32(into[Int(labels[i])]) }
            for i in order.dropFirst(kept) {
                let t = into[i], p = parts[i], v = parts[t].area + p.area
                parts[t].center = ((parts[t].center.x * parts[t].area + p.center.x * p.area) / v, (parts[t].center.y * parts[t].area + p.center.y * p.area) / v)
                parts[t].area = v
                parts[t].color = (parts[t].color.0 + p.color.0, parts[t].color.1 + p.color.1, parts[t].color.2 + p.color.2)
                parts[t].x0 = min(parts[t].x0, p.x0); parts[t].x1 = max(parts[t].x1, p.x1); parts[t].y0 = min(parts[t].y0, p.y0); parts[t].y1 = max(parts[t].y1, p.y1)
            }
            parts = big.map { parts[$0] }
        }
        for i in parts.indices { let v = max(parts[i].area, 1e-6); parts[i].color = (parts[i].color.0 / v, parts[i].color.1 / v, parts[i].color.2 / v) }
        return Side(full: full, small: small, soft: small.blurred(4).blurred(4), labels: labels, parts: parts.filter { $0.area > 0.5 })
    }

    private static func pairs(_ a: [Part], _ b: [Part], size: Double, joined: [Int: Int] = [:]) -> [(Int, Int)] {
        var all: [(cost: Double, i: Int, j: Int)] = []
        for i in a.indices {
            for j in b.indices {
                let p = a[i], q = b[j]
                let away = hypot(p.center.x - q.center.x, p.center.y - q.center.y) / size
                let shade = abs(p.color.0 - q.color.0) + abs(p.color.1 - q.color.1) + abs(p.color.2 - q.color.2)
                all.append((away * 1.5 + abs(log(p.area / q.area)) * 0.6 + shade, i, j))
            }
        }
        var usedA = Set(joined.keys), usedB = Set(joined.values), out = joined.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
        for m in all.sorted(by: { $0.cost < $1.cost }) where !usedA.contains(m.i) && !usedB.contains(m.j) {
            // With only one thing in each drawing there is no doubt.
            guard m.cost < 1.9 || (a.count == 1 && b.count == 1) else { break }
            usedA.insert(m.i); usedB.insert(m.j)
            out.append((m.i, m.j))
        }
        return out
    }

    // MARK: Lining up

    /// Color at a point of the small picture, but only from the thing with this label.
    @inline(__always)
    private static func color(_ px: UnsafePointer<UInt8>, _ labels: UnsafePointer<Int32>, _ w: Int, _ h: Int, _ label: Int32, _ x: Double, _ y: Double) -> SIMD4<Float> {
        let fx = x - 0.5, fy = y - 0.5
        guard fx > -1, fy > -1, fx < Double(w), fy < Double(h) else { return .zero }
        let x0 = Int(fx.rounded(.down)), y0 = Int(fy.rounded(.down))
        let tx = Float(fx - Double(x0)), ty = Float(fy - Double(y0))
        @inline(__always) func at(_ i: Int, _ j: Int) -> SIMD4<Float> {
            guard i >= 0, j >= 0, i < w, j < h, labels[j * w + i] == label else { return .zero }
            let p = px + (j * w + i) * 4
            return SIMD4(Float(p[0]), Float(p[1]), Float(p[2]), Float(p[3]))
        }
        let top = at(x0, y0) * (1 - tx) + at(x0 + 1, y0) * tx, bottom = at(x0, y0 + 1) * (1 - tx) + at(x0 + 1, y0 + 1) * tx
        return top * (1 - ty) + bottom * ty
    }

    @inline(__always)
    private static func gap(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> Double {
        let d = a - b
        return Double(abs(d.x) + abs(d.y) + abs(d.z) + abs(d.w))
    }

    private static func align(_ a: Side, _ p: Part, _ b: Side, _ q: Part) -> Fit {
        let w = a.small.width, h = a.small.height
        // A spread of points over the thing, border included.
        let step = max(1, Int((Double((p.x1 - p.x0 + 1) * (p.y1 - p.y0 + 1)) / 700).squareRoot()))
        var fit = Fit(turn: 0, scale: min(max((q.area / p.area).squareRoot(), 0.4), 2.5), from: p.center, to: q.center)
        return a.small.px.withUnsafeBufferPointer { ap in a.labels.withUnsafeBufferPointer { al in b.small.px.withUnsafeBufferPointer { bp in b.labels.withUnsafeBufferPointer { bl in
            var spots: [(P, SIMD4<Float>)] = []
            for y in stride(from: p.y0, through: p.y1, by: step) {
                for x in stride(from: p.x0, through: p.x1, by: step) {
                    let s: P = (Double(x) + 0.5, Double(y) + 0.5)
                    spots.append((s, color(ap.baseAddress!, al.baseAddress!, w, h, Int32(p.label), s.x, s.y)))
                }
            }
            func cost(_ f: Fit) -> Double {
                var sum = 0.0
                for (s, c) in spots {
                    let g = f(s)
                    sum += gap(c, color(bp.baseAddress!, bl.baseAddress!, w, h, Int32(q.label), g.x, g.y))
                }
                // When it looks the same either way, as a ball does, turn as little as possible.
                return sum / Double(max(1, spots.count)) + 9 * abs(f.turn) / .pi
            }
            var best = cost(fit)
            for k in -11...12 where k != 0 {
                var f = fit
                f.turn = Double(k) * .pi / 12
                let c = cost(f)
                if c < best - 1e-9 { best = c; fit = f }
            }
            var turn = 0.13, move = Double(max(p.x1 - p.x0, p.y1 - p.y0)) / 8 + 1, size = 0.1
            for _ in 0..<7 {
                for _ in 0..<2 {
                    for (t, x, y, k) in [(turn, 0.0, 0.0, 0.0), (-turn, 0, 0, 0), (0, move, 0, 0), (0, -move, 0, 0), (0, 0, move, 0), (0, 0, -move, 0), (0, 0, 0, size), (0, 0, 0, -size)] {
                        var f = fit
                        f.turn += t; f.to.x += x; f.to.y += y; f.scale *= 1 + k
                        let c = cost(f)
                        if c < best - 1e-9 { best = c; fit = f }
                    }
                }
                turn /= 2; move /= 2; size /= 2
            }
            return fit
        } } } }
    }

    // MARK: Bending

    private static func bend(_ a: Side, _ p: Part, _ b: Side, _ q: Part, _ fit: Fit, _ guides: [Guide], _ wide: Bool) -> Mesh {
        let w = a.small.width, h = a.small.height
        let cell = min(max(Double(max(p.x1 - p.x0, p.y1 - p.y0) + 1) / 22, 5), 14)
        let columns = Int((Double(p.x1 - p.x0 + 1) / cell).rounded(.up)) + 2, rows = Int((Double(p.y1 - p.y0 + 1) / cell).rounded(.up)) + 2
        let ox = Double(p.x0) - cell, oy = Double(p.y0) - cell
        // Only squares that hold some of the thing, so an arm can swing free of the body.
        var used = [Bool](repeating: false, count: columns * rows)
        for y in p.y0...p.y1 {
            for x in p.x0...p.x1 where a.labels[y * w + x] == Int32(p.label) {
                used[Int((Double(y) + 0.5 - oy) / cell) * columns + Int((Double(x) + 0.5 - ox) / cell)] = true
            }
        }
        var id = [Int](repeating: -1, count: (columns + 1) * (rows + 1)), points: [P] = [], cells: [(Int, Int, Int, Int)] = []
        func corner(_ i: Int, _ j: Int) -> Int {
            let k = j * (columns + 1) + i
            if id[k] < 0 { id[k] = points.count; points.append((ox + Double(i) * cell, oy + Double(j) * cell)) }
            return id[k]
        }
        for j in 0..<rows { for i in 0..<columns where used[j * columns + i] { cells.append((corner(i, j), corner(i + 1, j), corner(i + 1, j + 1), corner(i, j + 1))) } }

        var goals = points.map { fit($0) }
        var turns = [Double](repeating: fit.turn, count: points.count)
        // Pixels around each point to compare.
        let reach = cell * 1.1, step = max(1, reach / 4)
        a.small.px.withUnsafeBufferPointer { ap in a.labels.withUnsafeBufferPointer { al in b.small.px.withUnsafeBufferPointer { bp in b.labels.withUnsafeBufferPointer { bl in
            var patches: [[(P, SIMD4<Float>)]] = []
            for s in points {
                var patch: [(P, SIMD4<Float>)] = [], sum = SIMD4<Float>.zero
                for dy in stride(from: -reach, through: reach + 1e-9, by: step) {
                    for dx in stride(from: -reach, through: reach + 1e-9, by: step) {
                        let c = color(ap.baseAddress!, al.baseAddress!, w, h, Int32(p.label), s.x + dx, s.y + dy)
                        sum += c
                        patch.append(((dx, dy), c))
                    }
                }
                patches.append(sum.w > 0 ? patch : [])
            }
            var soft: [[(P, SIMD4<Float>)]] = []
            a.soft.px.withUnsafeBufferPointer { sp in
                for i in points.indices { soft.append(patches[i].map { ($0.0, color(sp.baseAddress!, al.baseAddress!, w, h, Int32(p.label), points[i].x + $0.0.x, points[i].y + $0.0.y)) }) }
            }
            /// The same for the blurred pictures, which forgives being a little off. Counts only where
            /// there is paint: the empty space around an arm may well end up over the head.
            func roughMismatch(_ i: Int, _ g: P, _ turn: Double) -> Double {
                let c = cos(turn) * fit.scale, s = sin(turn) * fit.scale
                return b.soft.px.withUnsafeBufferPointer { sp in
                    var sum = 0.0
                    for (d, v) in soft[i] where v.w > 0 { sum += Double(v.w) * gap(v, color(sp.baseAddress!, bl.baseAddress!, w, h, Int32(q.label), g.x + c * d.x - s * d.y, g.y + s * d.x + c * d.y)) }
                    return sum
                }
            }
            /// How badly a point's surroundings match after moving to `g` and turning.
            func mismatch(_ i: Int, _ g: P, _ turn: Double) -> Double {
                let c = cos(turn) * fit.scale, s = sin(turn) * fit.scale
                var sum = 0.0
                for (d, v) in patches[i] { sum += gap(v, color(bp.baseAddress!, bl.baseAddress!, w, h, Int32(q.label), g.x + c * d.x - s * d.y, g.y + s * d.x + c * d.y)) }
                return sum / Double(patches[i].count)
            }
            // Spots joined by hand hold their corner of the grid in place.
            var pins: [(ids: [(Int, Double)], to: P)] = []
            for g in guides {
                var best: (away: Double, c: Int)?
                for (c, n) in cells.enumerated() {
                    let u = points[n.0], v = points[n.2], away = hypot(max(u.x - g.from.x, 0, g.from.x - v.x), max(u.y - g.from.y, 0, g.from.y - v.y))
                    if away < best?.away ?? .infinity { best = (away, c) }
                }
                guard let best else { continue }
                let n = cells[best.c], u = points[n.0], s = min(max((g.from.x - u.x) / cell, 0), 1), t = min(max((g.from.y - u.y) / cell, 0), 1)
                pins.append(([(n.0, (1 - s) * (1 - t)), (n.1, s * (1 - t)), (n.2, s * t), (n.3, (1 - s) * t)], g.to))
            }
            func hold() {
                for p in pins {
                    var x = p.to.x, y = p.to.y
                    for (i, v) in p.ids { x -= goals[i].x * v; y -= goals[i].y * v }
                    for (i, _) in p.ids { goals[i].x += x; goals[i].y += y }
                }
            }
            func settle(_ rounds: Int, from start: Double) {
                for round in 0..<rounds {
                    let left = start * (1 - Double(round) / Double(rounds))
                    // Look nearby for a better match.
                    let range = max(0.6, cell * 1.3 * left * left)
                    for i in points.indices where !patches[i].isEmpty {
                        let c = cos(turns[i]) * fit.scale, s = sin(turns[i]) * fit.scale, g = goals[i]
                        let patch = patches[i].map { ((c * $0.0.x - s * $0.0.y, s * $0.0.x + c * $0.0.y), $0.1) }
                        func cost(_ x: Double, _ y: Double) -> Double {
                            var sum = 0.0
                            for (d, v) in patch { sum += gap(v, color(bp.baseAddress!, bl.baseAddress!, w, h, Int32(q.label), g.x + x + d.0, g.y + y + d.1)) }
                            // In flat color every spot matches; staying put is the calm choice.
                            return sum / Double(patch.count) + 2.5 * hypot(x, y) / cell
                        }
                        var at: P = (0, 0), best = cost(0, 0), hop = range / 2
                        for y in -2...2 { for x in -2...2 where x != 0 || y != 0 {
                            let c = cost(Double(x) * hop, Double(y) * hop)
                            if c < best { best = c; at = (Double(x) * hop, Double(y) * hop) }
                        } }
                        while hop > 0.4 {
                            hop /= 2
                            let from = at
                            for y in -1...1 { for x in -1...1 where x != 0 || y != 0 {
                                let n: P = (from.x + Double(x) * hop, from.y + Double(y) * hop), c = cost(n.x, n.y)
                                if c < best { best = c; at = n }
                            } }
                        }
                        goals[i] = (g.x + at.x, g.y + at.y)
                    }
                    // Then let every square pull itself back into shape, loosely at the end.
                    for _ in 0..<(2 + Int(14 * left)) { hold(); relax(points, &goals, &turns, cells, fit.scale) }
                    hold()
                }
            }
            if !pins.isEmpty {
                // Let the grid follow the pulled spots before looking at the picture.
                for _ in 0..<400 { hold(); relax(points, &goals, &turns, cells, fit.scale) }
                hold()
            }
            settle(26, from: pins.isEmpty ? 1 : 0.7)

            // Something may have moved further than that. Take a piece that doesn't fit, try it everywhere
            // at every angle, favoring spots nothing else has landed on, and see how much goes with it.
            var beside = [Set<Int>](repeating: [], count: points.count)
            for c in cells { for i in [c.0, c.1, c.2, c.3] { for j in [c.0, c.1, c.2, c.3] where i != j { beside[i].insert(j) } } }
            let heavy = soft.map { $0.reduce(0.0) { $0 + Double($1.1.w) } }
            let usual = max(1, heavy.filter { $0 > 0 }.reduce(0, +) / Double(max(1, heavy.filter { $0 > 0 }.count)))
            let pinned = Set(pins.flatMap { $0.ids.map(\.0) })
            for _ in 0..<5 where wide && points.count > 12 {
                // What of the second drawing is still missing.
                var cover = Bitmap(width: w, height: h)
                for q in cells {
                    let u = points[q.0], g = (goals[q.0], goals[q.1], goals[q.2], goals[q.3])
                    for y in max(0, Int(u.y))..<min(h, Int(u.y + cell) + 1) { for x in max(0, Int(u.x))..<min(w, Int(u.x + cell) + 1) where al[y * w + x] == Int32(p.label) && ap[(y * w + x) * 4 + 3] > 20 {
                        let s = (Double(x) + 0.5 - u.x) / cell, t = (Double(y) + 0.5 - u.y) / cell
                        if s < 0 || t < 0 || s >= 1 || t >= 1 { continue }
                        let gx = (g.0.x * (1 - s) + g.1.x * s) * (1 - t) + (g.3.x * (1 - s) + g.2.x * s) * t, gy = (g.0.y * (1 - s) + g.1.y * s) * (1 - t) + (g.3.y * (1 - s) + g.2.y * s) * t
                        let i = Int(gx), j = Int(gy)
                        if i >= 0 && j >= 0 && i < w && j < h { let d = (j * w + i) * 4 + 3; cover.px[d] = max(cover.px[d], ap[(y * w + x) * 4 + 3]) }
                    } }
                }
                cover = cover.blurred(4).blurred(4)
                var missing = [Float](repeating: 0, count: w * h)
                for i in 0..<w * h where bl[i] == Int32(q.label) { missing[i] = max(0, Float(b.soft.px[i * 4 + 3]) - Float(cover.px[i * 4 + 3])) }
                func lacking(_ x: Double, _ y: Double) -> Double {
                    let i = Int(x), j = Int(y)
                    return x >= 0 && y >= 0 && i < w && j < h ? Double(missing[j * w + i]) : 0
                }
                let now = points.indices.map { heavy[$0] > 0 ? roughMismatch($0, goals[$0], turns[$0]) : 0 }
                var seeds: [Int] = []
                for i in points.indices.sorted(by: { now[$0] > now[$1] }) where now[i] > 30 * heavy[i] && heavy[i] > usual * 0.3 {
                    if seeds.allSatisfy({ hypot(points[$0].x - points[i].x, points[$0].y - points[i].y) > cell * 1.8 }) { seeds.append(i) }
                    if seeds.count == 10 { break }
                }
                var best: (gain: Double, turn: Double, ids: Set<Int>, place: (P) -> P)?
                let reachAll = 0.5 * Double(max(p.x1 - p.x0, p.y1 - p.y0))
                b.soft.px.withUnsafeBufferPointer { sp in a.soft.px.withUnsafeBufferPointer { ss in
                    for seed in seeds {
                        let o = points[seed], r = cell * 2.4
                        var bits: [(P, SIMD4<Float>, Double)] = []
                        for dy in stride(from: -r, through: r, by: r / 6) { for dx in stride(from: -r, through: r, by: r / 6) where dx * dx + dy * dy <= r * r {
                            let v = color(ss.baseAddress!, al.baseAddress!, w, h, Int32(p.label), o.x + dx, o.y + dy)
                            if v.w > 8 { bits.append(((dx, dy), v, Double(v.w))) }
                        } }
                        let all = bits.reduce(0.0) { $0 + $1.2 }
                        guard bits.count > 6 else { continue }
                        let few = bits.enumerated().filter { $0.offset % 3 == 0 }.map(\.element), fewAll = few.reduce(0.0) { $0 + $1.2 }
                        func score(_ turn: Double, _ x: Double, _ y: Double, quick: Bool = false) -> Double {
                            let c = cos(turn) * fit.scale, s = sin(turn) * fit.scale
                            var sum = 0.0
                            for (d, v, k) in quick ? few : bits {
                                let gx = x + c * d.x - s * d.y, gy = y + s * d.x + c * d.y
                                sum += k * (gap(v, color(sp.baseAddress!, bl.baseAddress!, w, h, Int32(q.label), gx, gy)) - 0.8 * lacking(gx, gy))
                            }
                            return sum / (quick ? fewAll : all) + 10 * abs(turn - fit.turn) / .pi
                        }
                        let g = goals[seed]
                        var tries: [(Double, Double, Double, Double)] = []
                        for k in -9...9 {
                            let turn = fit.turn + Double(k) * .pi / 12, hop = cell * 0.8
                            var top = (Double.infinity, 0.0, 0.0, 0.0)
                            for dy in stride(from: -reachAll, through: reachAll, by: hop) { for dx in stride(from: -reachAll, through: reachAll, by: hop) where dx * dx + dy * dy <= reachAll * reachAll {
                                let c = score(turn, g.x + dx, g.y + dy, quick: true) + 8 * hypot(dx, dy) / reachAll
                                if c < top.0 { top = (c, turn, g.x + dx, g.y + dy) }
                            } }
                            tries.append(top)
                        }
                        for var t in tries.sorted(by: { $0.0 < $1.0 }).prefix(3) {
                            var hop = cell * 0.35, angle = Double.pi / 26
                            t.0 = score(t.1, t.2, t.3)
                            for _ in 0..<5 {
                                for (da, dx, dy) in [(angle, 0.0, 0.0), (-angle, 0, 0), (0, hop, 0), (0, -hop, 0), (0, 0, hop), (0, 0, -hop)] {
                                    let c = score(t.1 + da, t.2 + dx, t.3 + dy)
                                    if c < t.0 { t = (c, t.1 + da, t.2 + dx, t.3 + dy) }
                                }
                                hop *= 0.6; angle *= 0.6
                            }
                            let c = cos(t.1) * fit.scale, s = sin(t.1) * fit.scale, tx = t.2, ty = t.3
                            let place: (P) -> P = { q in let x = q.x - o.x, y = q.y - o.y; return (tx + c * x - s * y, ty + s * x + c * y) }
                            // How much better off each point would be.
                            var gain = points.indices.map { i -> Double in
                                if pinned.contains(i) { return -usual * 20 }
                                guard heavy[i] > 0 else { return 0 }
                                let to = place(points[i])
                                var extra = 0.0
                                for (d, v) in soft[i] where v.w > 0 { extra += Double(v.w) * lacking(to.x + c * d.x - s * d.y, to.y + s * d.x + c * d.y) }
                                return now[i] - roughMismatch(i, to, t.1) + 0.5 * extra - 6 * heavy[i]
                            }
                            gain = points.indices.map { i in gain[i] * 0.5 + 0.5 * beside[i].reduce(0.0) { $0 + gain[$1] } / Double(max(1, beside[i].count)) }
                            var ids: Set<Int> = [], next = [seed]
                            while let i = next.popLast() { if (gain[i] > 0 || i == seed) && ids.insert(i).inserted { next += beside[i].filter { !ids.contains($0) } } }
                            guard ids.count > 3, ids.count < points.count * 2 / 3 else { continue }
                            var total = ids.reduce(0.0) { $0 + gain[$1] }
                            // Tearing away from the rest costs; turning at a joint doesn't.
                            for i in ids { for j in beside[i] where !ids.contains(j) {
                                let to = place(points[j])
                                total -= 7 * usual * min(3, hypot(to.x - goals[j].x, to.y - goals[j].y) / cell / fit.scale)
                            } }
                            if total > best?.gain ?? (usual * 30) { best = (total, t.1, ids, place) }
                        }
                    }
                } }
                guard let best else { break }
                for i in best.ids { goals[i] = best.place(points[i]); turns[i] = best.turn }
                settle(12, from: 0.5)
            }

            // A limb that swung far is out of reach of that search. Find what still doesn't match,
            // and swing it around the joint where it meets the rest.
            let ink = patches.map { p in p.isEmpty ? 0 : p.reduce(0.0) { $0 + gap($1.1, .zero) } / Double(p.count) }
            var neighbors = [Set<Int>](repeating: [], count: points.count)
            for c in cells { for i in [c.0, c.1, c.2, c.3] { for j in [c.0, c.1, c.2, c.3] where i != j { neighbors[i].insert(j) } } }
            for _ in 0..<3 {
                let cost = points.indices.map { patches[$0].isEmpty ? 0 : mismatch($0, goals[$0], turns[$0]) }
                var swung = false
                var taken = Set<Int>()
                for limit in [0.22, 0.45, 0.75] {
                    let bad = Set(points.indices.filter { !patches[$0].isEmpty && cost[$0] > limit * ink[$0] + 6 }).subtracting(taken)
                    var waiting = bad
                    while let seed = waiting.first {
                        var limb: Set<Int> = [], next = [seed]
                        while let i = next.popLast() { if waiting.remove(i) != nil { limb.insert(i); next += neighbors[i].filter(waiting.contains) } }
                        let joint = Set(limb.flatMap { neighbors[$0] }).subtracting(limb).filter { !patches[$0].isEmpty }
                        guard limb.count > 3, limb.count < points.count * 2 / 3, !joint.isEmpty else { continue }
                        let many = Double(joint.count)
                        // Swing the limb as first drawn: by now it may have been squeezed into something wrong.
                        let home: P = (joint.map { points[$0].x }.reduce(0, +) / many, joint.map { points[$0].y }.reduce(0, +) / many)
                        let j: P = (joint.map { goals[$0].x }.reduce(0, +) / many, joint.map { goals[$0].y }.reduce(0, +) / many)
                        let rest = atan2(joint.map { sin(turns[$0]) }.reduce(0, +), joint.map { cos(turns[$0]) }.reduce(0, +))
                        func place(_ i: Int, _ turn: Double, _ dx: Double, _ dy: Double) -> P {
                            let c = cos(rest + turn) * fit.scale, s = sin(rest + turn) * fit.scale, x = points[i].x - home.x, y = points[i].y - home.y
                            return (j.x + dx + c * x - s * y, j.y + dy + s * x + c * y)
                        }
                        let weight = max(1, limb.reduce(0.0) { $0 + soft[$1].reduce(0.0) { $0 + Double($1.1.w) } })
                        func score(_ turn: Double, _ dx: Double, _ dy: Double) -> Double {
                            limb.reduce(0.0) { $0 + roughMismatch($1, place($1, turn, dx, dy), rest + turn) } / weight + 12 * abs(turn) / .pi
                        }
                        let now = limb.reduce(0.0) { $0 + roughMismatch($1, goals[$1], turns[$1]) } / weight
                        var best = (cost: Double.infinity, turn: 0.0, dx: 0.0, dy: 0.0)
                        for k in -20...20 { let t = Double(k) * .pi / 24, c = score(t, 0, 0); if c < best.cost { best = (c, t, 0, 0) } }
                        var hop = cell * 0.8, angle = Double.pi / 48
                        for _ in 0..<4 {
                            for (t, x, y) in [(angle, 0.0, 0.0), (-angle, 0, 0), (0, hop, 0), (0, -hop, 0), (0, 0, hop), (0, 0, -hop)] {
                                let c = score(best.turn + t, best.dx + x, best.dy + y)
                                if c < best.cost { best = (c, best.turn + t, best.dx + x, best.dy + y) }
                            }
                            hop *= 0.6; angle *= 0.6
                        }
                        guard best.cost < now * 0.75 else { continue }
                        for i in limb { goals[i] = place(i, best.turn, best.dx, best.dy); turns[i] = rest + best.turn }
                        taken.formUnion(limb)
                        swung = true
                    }
                }
                guard swung else { break }
                settle(14, from: 0.62)
            }
        } } } }
        return Mesh(fit: fit, points: points, goals: goals, cells: cells, label: p.label)
    }

    /// Moves each corner to where its squares, kept rigid, would like it.
    fileprivate static func relax(_ points: [P], _ goals: inout [P], _ turns: inout [Double], _ cells: [(Int, Int, Int, Int)], _ scale: Double) {
        var sum = [(x: Double, y: Double, c: Double, s: Double, n: Double)](repeating: (0, 0, 0, 0, 0), count: points.count)
        for q in cells {
            let ids = [q.0, q.1, q.2, q.3]
            var px = 0.0, py = 0.0, gx = 0.0, gy = 0.0
            for i in ids { px += points[i].x; py += points[i].y; gx += goals[i].x; gy += goals[i].y }
            px /= 4; py /= 4; gx /= 4; gy /= 4
            var dot = 0.0, cross = 0.0
            for i in ids {
                let a: P = (points[i].x - px, points[i].y - py), b: P = (goals[i].x - gx, goals[i].y - gy)
                dot += a.x * b.x + a.y * b.y
                cross += a.x * b.y - a.y * b.x
            }
            let d = max(hypot(dot, cross), 1e-12), c = dot / d, s = cross / d
            for i in ids {
                let x = (points[i].x - px) * scale, y = (points[i].y - py) * scale
                sum[i].x += gx + c * x - s * y; sum[i].y += gy + s * x + c * y
                sum[i].c += c; sum[i].s += s; sum[i].n += 1
            }
        }
        for i in points.indices where sum[i].n > 0 {
            goals[i] = (sum[i].x / sum[i].n, sum[i].y / sum[i].n)
            turns[i] = atan2(sum[i].s, sum[i].c)
        }
    }

    /// Where a spot on the first drawing, in full-size pixels, ends up on the second.
    /// Spots just outside a thing go along with its nearest part.
    func moved(_ p: P) -> P {
        let g = movedInside((p.x - Double(corner.x), p.y - Double(corner.y)))
        return (g.x + Double(corner.x), g.y + Double(corner.y))
    }

    private func movedInside(_ p: P) -> P {
        let k = Double(shrink), x = p.x / k, y = p.y / k, w = a.small.width, h = a.small.height
        let i = Int(x.rounded(.down)), j = Int(y.rounded(.down))
        let label = i >= 0 && j >= 0 && i < w && j < h ? Int(a.labels[j * w + i]) : -1
        var best: (away: Double, m: Int, c: Int)?
        for (m, mesh) in forward.enumerated() where mesh.label == label || !forward.contains(where: { $0.label == label }) {
            for (c, q) in mesh.cells.enumerated() {
                let u = mesh.points[q.0], v = mesh.points[q.2]
                let away = hypot(max(u.x - x, 0, x - v.x), max(u.y - y, 0, y - v.y))
                if away < best?.away ?? .infinity { best = (away, m, c) }
            }
        }
        guard let best else { return p }
        let mesh = forward[best.m], q = mesh.cells[best.c], u = mesh.points[q.0], v = mesh.points[q.2]
        let s = (x - u.x) / (v.x - u.x), t = (y - u.y) / (v.y - u.y)
        // Beyond the edge, a corner's own slant would run away, so carry straight on from the edge.
        let cs = min(max(s, 0), 1), ct = min(max(t, 0), 1)
        let g0 = mesh.goals[q.0], g1 = mesh.goals[q.1], g2 = mesh.goals[q.2], g3 = mesh.goals[q.3]
        func mix(_ n: (P) -> Double) -> Double { (n(g0) * (1 - cs) + n(g1) * cs) * (1 - ct) + (n(g3) * (1 - cs) + n(g2) * cs) * ct }
        let ex = (s - cs) * (v.x - u.x), ey = (t - ct) * (v.y - u.y), c = cos(mesh.fit.turn) * mesh.fit.scale, n = sin(mesh.fit.turn) * mesh.fit.scale
        return ((mix { $0.x } + c * ex - n * ey) * k, (mix { $0.y } + n * ex + c * ey) * k)
    }

    // MARK: Drawing

    /// The drawing at `t`, from 0 (the first) to 1 (the second).
    func frame(_ t: Double) -> Bitmap {
        let own = drawn(t)
        if own.width == page.w && own.height == page.h { return own }
        var out = Bitmap(width: page.w, height: page.h)
        for y in 0..<own.height { let d = ((y + corner.y) * page.w + corner.x) * 4; out.px.replaceSubrange(d..<d + own.width * 4, with: own.px[y * own.width * 4..<(y + 1) * own.width * 4]) }
        return out
    }

    private func drawn(_ t: Double) -> Bitmap {
        let isFirst = t < 0.5, side = isFirst ? a : b, meshes = isFirst ? forward : backward, amount = isFirst ? t : 1 - t
        var out = Bitmap(width: side.full.width, height: side.full.height)
        let alone = isFirst ? onlyA : onlyB
        // Things with no partner stay put, and swap over halfway.
        if !alone.isEmpty { copy(side, alone, into: &out) }
        for m in meshes { draw(m, side, amount, into: &out) }
        return out
    }

    private func copy(_ side: Side, _ labels: Set<Int>, into out: inout Bitmap) {
        let w = side.full.width, k = shrink, sw = side.small.width
        for y in 0..<side.full.height {
            for x in 0..<w where labels.contains(Int(side.labels[y / k * sw + x / k])) {
                let at = (y * w + x) * 4
                for c in 0..<4 { out.px[at + c] = side.full.px[at + c] }
            }
        }
    }

    private func draw(_ m: Mesh, _ side: Side, _ t: Double, into out: inout Bitmap) {
        let k = Double(shrink), w = side.full.width, h = side.full.height, sw = side.small.width, sh = side.small.height
        let to = m.points(at: t).map { (x: $0.x * k, y: $0.y * k) }, from = m.points.map { (x: $0.x * k, y: $0.y * k) }
        guard let lx = to.map(\.x).min(), let hx = to.map(\.x).max(), let ly = to.map(\.y).min(), let hy = to.map(\.y).max() else { return }
        let bx = max(0, Int(lx) - 1), by = max(0, Int(ly) - 1), bw = min(w, Int(hx) + 2) - bx, bh = min(h, Int(hy) + 2) - by
        guard bw > 0, bh > 0 else { return }
        // Drawn alone first: where the grid folds, the more solid side wins.
        var own = [UInt8](repeating: 0, count: bw * bh * 4)
        let label = Int32(m.label), shrink = shrink
        own.withUnsafeMutableBufferPointer { o in side.full.px.withUnsafeBufferPointer { px in side.labels.withUnsafeBufferPointer { labels in
            func at(_ i: Int, _ j: Int) -> SIMD4<Float> {
                guard i >= 0, j >= 0, i < w, j < h, labels[min(sh - 1, j / shrink) * sw + min(sw - 1, i / shrink)] == label else { return .zero }
                let p = (j * w + i) * 4
                return SIMD4(Float(px[p]), Float(px[p + 1]), Float(px[p + 2]), Float(px[p + 3]))
            }
            func triangle(_ i: Int, _ j: Int, _ l: Int) {
                let p = to[i], q = to[j], r = to[l], u = from[i], v = from[j], n = from[l]
                let area = (q.x - p.x) * (r.y - p.y) - (r.x - p.x) * (q.y - p.y)
                guard abs(area) > 1e-6 else { return }
                let x0 = max(bx, Int(min(p.x, q.x, r.x) - 0.5)), x1 = min(bx + bw - 1, Int(max(p.x, q.x, r.x) + 0.5))
                let y0 = max(by, Int(min(p.y, q.y, r.y) - 0.5)), y1 = min(by + bh - 1, Int(max(p.y, q.y, r.y) + 0.5))
                guard x0 <= x1, y0 <= y1 else { return }
                for y in y0...y1 {
                    for x in x0...x1 {
                        let cx = Double(x) + 0.5, cy = Double(y) + 0.5
                        let e = ((cx - p.x) * (r.y - p.y) - (r.x - p.x) * (cy - p.y)) / area
                        let g = ((q.x - p.x) * (cy - p.y) - (cx - p.x) * (q.y - p.y)) / area
                        guard e >= -1e-6, g >= -1e-6, e + g <= 1 + 1e-6 else { continue }
                        let fx = u.x + (v.x - u.x) * e + (n.x - u.x) * g - 0.5, fy = u.y + (v.y - u.y) * e + (n.y - u.y) * g - 0.5
                        let ix = Int(fx.rounded(.down)), iy = Int(fy.rounded(.down)), tx = Float(fx - Double(ix)), ty = Float(fy - Double(iy))
                        let top = at(ix, iy) * (1 - tx) + at(ix + 1, iy) * tx, low = at(ix, iy + 1) * (1 - tx) + at(ix + 1, iy + 1) * tx
                        let c = top * (1 - ty) + low * ty, d = ((y - by) * bw + x - bx) * 4
                        guard c.w > Float(o[d + 3]) else { continue }
                        for z in 0..<4 { o[d + z] = UInt8(min(255, c[z] + 0.5)) }
                    }
                }
            }
            for c in m.cells { triangle(c.0, c.1, c.2); triangle(c.0, c.2, c.3) }
        } } }
        for y in 0..<bh {
            for x in 0..<bw {
                let s = (y * bw + x) * 4, d = ((y + by) * w + x + bx) * 4, a = Int(own[s + 3])
                if a == 0 { continue }
                for z in 0..<4 { out.px[d + z] = UInt8(min(255, Int(own[s + z]) + Int(out.px[d + z]) * (255 - a) / 255)) }
            }
        }
    }
}

extension AnimLayer {
    /// Slots drawings in after the one at `index`. Inside the hold, nothing later moves;
    /// otherwise each new drawing lasts `length` frames and later ones are pushed along.
    mutating func insertBetweens(_ drawings: [UUID], after index: Int, inHold: Bool, length: Int) {
        guard exposures.indices.contains(index), !drawings.isEmpty else { return }
        let first = exposures[index], total = first.length, n = drawings.count + 1
        if inHold && total >= n {
            // Spread any spare frames as evenly as possible.
            let cuts = (0...n).map { first.start + total * $0 / n }
            exposures[index].length = cuts[1] - cuts[0]
            exposures.insert(contentsOf: drawings.enumerated().map { Exposure(drawing: $1, start: cuts[$0 + 1], length: cuts[$0 + 2] - cuts[$0 + 1]) }, at: index + 1)
        } else {
            let each = max(1, length)
            for j in exposures.indices where j > index { exposures[j].start += each * drawings.count }
            exposures.insert(contentsOf: drawings.enumerated().map { Exposure(drawing: $1, start: first.end + $0 * each, length: each) }, at: index + 1)
        }
    }
}
