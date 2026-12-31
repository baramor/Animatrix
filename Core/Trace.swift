import Foundation

/// Turns a painted picture into solid vector shapes.
enum Tracer {
    struct Options: Codable, Hashable {
        /// Most colors to keep.
        var colors = 8
        /// 0 is loose and simple; 1 follows every bump.
        var detail = 0.6
    }

    private typealias C = SIMD3<Float>

    static func trace(_ source: Bitmap, _ options: Options = Options()) -> VectorArt {
        // Beyond this size extra pixels add points, not accuracy.
        let k = max(1, (max(source.width, source.height) + 2399) / 2400)
        let map = source.shrunk(by: k), w = map.width, h = map.height
        guard w > 1, h > 1, let top = stride(from: 3, to: map.px.count, by: 4).lazy.map({ map.px[$0] }).max(), top > 12 else { return VectorArt() }
        // See-through paint still counts, so the cut-off follows the strongest paint.
        let edge = Int(Double(top) * 0.45)
        let count = w * h
        var color = [C](repeating: .zero, count: count)
        var isPaint = [Bool](repeating: false, count: count)
        for i in 0..<count {
            let a = Int(map.px[i * 4 + 3])
            guard a > edge else { continue }
            isPaint[i] = true
            color[i] = C(Float(map.px[i * 4]), Float(map.px[i * 4 + 1]), Float(map.px[i * 4 + 2])) * (255 / Float(a))
        }
        // Flat pixels show the real colors; the rest are soft edges between them.
        var isFlat = [Bool](repeating: false, count: count)
        for y in 0..<h {
            for x in 0..<w where isPaint[y * w + x] {
                let i = y * w + x
                func near(_ j: Int) -> Bool { isPaint[j] && spread(color[i], color[j]) < 14 }
                isFlat[i] = (x == 0 || near(i - 1)) && (x == w - 1 || near(i + 1)) && (y == 0 || near(i - w)) && (y == h - 1 || near(i + w))
            }
        }
        let palette = colors(color, isPaint, isFlat, max(1, min(32, options.colors)))
        guard !palette.isEmpty else { return VectorArt() }

        func nearest(_ c: C) -> (Int, Float) {
            var best = 0, away = Float.infinity
            for (n, p) in palette.enumerated() { let d = spread(c, p); if d < away { away = d; best = n } }
            return (best, away)
        }
        // 0 is no paint; colors count from 1.
        var label = [UInt8](repeating: 0, count: count)
        for i in 0..<count where isFlat[i] { label[i] = UInt8(nearest(color[i]).0 + 1) }
        let flat = label
        for y in 0..<h {
            for x in 0..<w where isPaint[y * w + x] && !isFlat[y * w + x] {
                let i = y * w + x, all = nearest(color[i])
                // The blend between black and orange may look brown; it should join black or orange.
                var best = -1, away = Float.infinity
                for j in max(0, y - 2)...min(h - 1, y + 2) {
                    for n in max(0, x - 2)...min(w - 1, x + 2) {
                        let l = Int(flat[j * w + n])
                        guard l > 0, l - 1 != best else { continue }
                        let d = spread(color[i], palette[l - 1])
                        if d < away { away = d; best = l - 1 }
                    }
                }
                label[i] = UInt8((best >= 0 && !(all.1 < away * 0.35) ? best : all.0) + 1)
            }
        }
        let detail = min(max(options.detail, 0), 1)
        tidy(&label, w, h, smallest: Int(4 + (1 - detail) * 60))

        // Every patch of one color becomes a shape.
        var (region, patches) = patches(label, w, h)
        if patches.count > 1500 {
            tidy(&label, w, h, smallest: patches.map(\.count).sorted(by: >)[1500] + 1)
            (region, patches) = Tracer.patches(label, w, h)
        }
        // Big shapes go underneath. A patch inside another always has the smaller box.
        let order = patches.indices.filter { patches[$0].label > 0 }.sorted { patches[$0].box == patches[$1].box ? patches[$0].count > patches[$1].count : patches[$0].box > patches[$1].box }
        var rank = [Int32](repeating: -1, count: patches.count)
        for (n, i) in order.enumerated() { rank[i] = Int32(n) }
        var opacity = [(sum: Double, n: Double)](repeating: (0, 0), count: palette.count + 1)
        for i in 0..<count where flat[i] > 0 { opacity[Int(flat[i])].sum += Double(map.px[i * 4 + 3]) / 255; opacity[Int(flat[i])].n += 1 }

        let tolerance = 0.3 + (1 - detail) * 0.9
        // Each patch's paint as stored, with its own transparency.
        let paints: [SIMD4<Float>] = [.zero] + palette.enumerated().map { n, c in
            let o = opacity[n + 1], a = Float(o.n > 0 ? o.sum / o.n : 1)
            return SIMD4(c.x * a, c.y * a, c.z * a, 255 * a)
        }
        func stored(_ x: Int, _ y: Int) -> SIMD4<Float> {
            let i = (y * w + x) * 4
            return SIMD4(Float(map.px[i]), Float(map.px[i + 1]), Float(map.px[i + 2]), Float(map.px[i + 3]))
        }
        /// How far past the middle of the inside pixel an edge runs, judged by how the two pixels blend.
        func edgeSpot(_ ix: Int, _ iy: Int, _ ox: Int, _ oy: Int) -> Double {
            guard ox >= 0, oy >= 0, ox < w, oy < h else { return 0.5 }
            let a = paints[Int(label[iy * w + ix])], b = paints[Int(label[oy * w + ox])], d = a - b, length = (d * d).sum()
            guard length > 400 else { return 0.5 }
            let inside = ((stored(ix, iy) - b) * d).sum() / length, outside = ((stored(ox, oy) - b) * d).sum() / length
            guard inside - outside > 0.05 else { return 0.5 }
            return Double(min(max((inside - 0.5) / (inside - outside), 0), 1))
        }
        var art = VectorArt()
        for i in order {
            let p = patches[i], own = Int32(i), mine = rank[i]
            // Reach one pixel under shapes that will cover the edge, so no gaps show between them.
            func isIn(_ x: Int, _ y: Int) -> Bool {
                guard x >= 0, y >= 0, x < w, y < h else { return false }
                let r = region[y * w + x]
                if r == own { return true }
                guard rank[Int(r)] > mine else { return false }
                return (x > 0 && region[y * w + x - 1] == own) || (x < w - 1 && region[y * w + x + 1] == own) || (y > 0 && region[(y - 1) * w + x] == own) || (y < h - 1 && region[(y + 1) * w + x] == own)
            }
            let loops = outlines(isIn, edgeSpot, x0: max(0, p.x0 - 1), y0: max(0, p.y0 - 1), x1: min(w - 1, p.x1 + 1), y1: min(h - 1, p.y1 + 1))
            guard let outer = loops.max(by: { $0.area < $1.area }), outer.area > 0 else { continue }
            var nodes = closedCurve(outer.points, min(tolerance, 0.15 + outer.area.squareRoot() * 0.05))
            guard nodes.count > 1 else { continue }
            for hole in loops where hole.area < 0 && -hole.area >= 3 {
                // Holes that other shapes fill can stay covered. Only cut out what you can see through.
                guard showsThrough(hole.points, isIn, region, patches, w, h) else { continue }
                let inner = closedCurve(hole.points, tolerance)
                if inner.count > 1 { nodes = cut(inner, from: nodes) }
            }
            let c = palette[p.label - 1] / 255, o = opacity[p.label], alpha = o.n > 0 ? o.sum / o.n : 1
            if k > 1 {
                for n in nodes.indices {
                    nodes[n].x *= Double(k); nodes[n].y *= Double(k); nodes[n].inX *= Double(k); nodes[n].inY *= Double(k); nodes[n].outX *= Double(k); nodes[n].outY *= Double(k)
                }
            }
            var s = VShape(nodes: nodes, isClosed: true)
            // Less detail means fewer points too: a wobbly edge becomes a straight one.
            let loose = max(0, 0.65 - detail) / 0.65
            if loose > 0 { s = s.simplified(within: (0.4 + loose * loose * 4.6) * Double(k)) }
            s.fill = VFill(color: RGBA(r: Double(min(max(c.x, 0), 1)), g: Double(min(max(c.y, 0), 1)), b: Double(min(max(c.z, 0), 1)), a: alpha > 0.97 ? 1 : alpha))
            art.shapes.append(s)
        }
        return art
    }

    // MARK: Colors

    @inline(__always) private static func spread(_ a: C, _ b: C) -> Float {
        let d = a - b
        return (d * d * C(0.9, 1.5, 0.6)).sum().squareRoot()
    }

    private static func colors(_ color: [C], _ isPaint: [Bool], _ isFlat: [Bool], _ most: Int) -> [C] {
        func bins(_ use: [Bool]) -> [(c: C, n: Float)] {
            var sums: [Int: (C, Float)] = [:]
            for i in color.indices where use[i] {
                let c = color[i], key = (Int(c.x) / 8) * 1024 + (Int(c.y) / 8) * 32 + Int(c.z) / 8
                let s = sums[key] ?? (.zero, 0)
                sums[key] = (s.0 + c, s.1 + 1)
            }
            return sums.sorted { $0.key < $1.key }.map { ($0.value.0 / $0.value.1, $0.value.1) }
        }
        var found = bins(isFlat)
        // Thin lines and soft brushes may have no flat paint at all.
        let flats = found.reduce(0) { $0 + $1.n }, paint = Float(isPaint.reduce(0) { $0 + ($1 ? 1 : 0) })
        if flats < paint * 0.15 { found = bins(isPaint) }
        guard let first = found.max(by: { $0.n < $1.n }) else { return [] }
        // Start from colors that are both common and unlike the ones already picked.
        var out = [first.c]
        while out.count < most {
            let next = found.map { b in (b.c, b.n.squareRoot() * pow(out.map { spread($0, b.c) }.min()!, 1.5), out.map { spread($0, b.c) }.min()!) }
                .filter { $0.2 > 20 }.max { $0.1 < $1.1 }
            guard let next else { break }
            out.append(next.0)
        }
        for _ in 0..<8 {
            var sums = [(C, Float)](repeating: (.zero, 0), count: out.count)
            for b in found {
                let i = out.indices.min { spread(out[$0], b.c) < spread(out[$1], b.c) }!
                sums[i] = (sums[i].0 + b.c * b.n, sums[i].1 + b.n)
            }
            for i in out.indices where sums[i].1 > 0 { out[i] = sums[i].0 / sums[i].1 }
        }
        return out
    }

    // MARK: Patches

    private struct Patch { var label: Int, count = 0, x0 = Int.max, y0 = Int.max, x1 = -1, y1 = -1; var box: Int { (x1 - x0 + 1) * (y1 - y0 + 1) } }

    private static func patches(_ label: [UInt8], _ w: Int, _ h: Int) -> ([Int32], [Patch]) {
        var region = [Int32](repeating: -1, count: w * h), out: [Patch] = [], stack: [Int] = []
        for start in label.indices where region[start] < 0 {
            let n = Int32(out.count), l = label[start]
            var p = Patch(label: Int(l))
            region[start] = n
            stack.append(start)
            while let i = stack.popLast() {
                let x = i % w, y = i / w
                p.count += 1
                p.x0 = min(p.x0, x); p.x1 = max(p.x1, x); p.y0 = min(p.y0, y); p.y1 = max(p.y1, y)
                if x > 0, region[i - 1] < 0, label[i - 1] == l { region[i - 1] = n; stack.append(i - 1) }
                if x < w - 1, region[i + 1] < 0, label[i + 1] == l { region[i + 1] = n; stack.append(i + 1) }
                if y > 0, region[i - w] < 0, label[i - w] == l { region[i - w] = n; stack.append(i - w) }
                if y < h - 1, region[i + w] < 0, label[i + w] == l { region[i + w] = n; stack.append(i + w) }
            }
            out.append(p)
        }
        return (region, out)
    }

    /// Gives specks to whichever neighbor they touch most.
    private static func tidy(_ label: inout [UInt8], _ w: Int, _ h: Int, smallest: Int) {
        let (region, found) = patches(label, w, h)
        var votes: [Int32: [UInt8: Int]] = [:]
        for y in 0..<h {
            for x in 0..<w {
                let i = y * w + x, r = region[i]
                guard found[Int(r)].count < smallest else { continue }
                for (ok, j) in [(x > 0, i - 1), (x < w - 1, i + 1), (y > 0, i - w), (y < h - 1, i + w)] where ok && region[j] != r {
                    // Prefer solid neighbors over other specks.
                    votes[r, default: [:]][label[j], default: 0] += found[Int(region[j])].count < smallest ? 1 : 8
                }
            }
        }
        for i in label.indices { if let v = votes[region[i]]?.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }) { label[i] = v.key } }
    }

    // MARK: Outlines

    /// Walks every border between inside and outside. Outer loops have positive area, holes negative.
    private static func outlines(_ isIn: (Int, Int) -> Bool, _ edgeSpot: (Int, Int, Int, Int) -> Double, x0: Int, y0: Int, x1: Int, y1: Int) -> [(points: [VPoint], area: Double)] {
        let bw = x1 - x0 + 1, bh = y1 - y0 + 1
        var inside = [Bool](repeating: false, count: (bw + 2) * (bh + 2))
        let row = bw + 2
        for y in 0..<bh { for x in 0..<bw where isIn(x + x0, y + y0) { inside[(y + 1) * row + x + 1] = true } }
        // Top edges already walked.
        var seen = [Bool](repeating: false, count: inside.count)
        var out: [(points: [VPoint], area: Double)] = []
        // Right, down, left, up. The inside is always on the right hand.
        let step = [(1, 0), (0, 1), (-1, 0), (0, -1)]
        for y in 1...bh {
            for x in 1...bw where inside[y * row + x] && !inside[(y - 1) * row + x] && !seen[y * row + x] {
                var cx = x, cy = y, d = 0, points: [VPoint] = [], area = 0.0
                repeat {
                    if d == 0 { seen[cy * row + cx] = true }
                    let nx = cx + step[d].0, ny = cy + step[d].1
                    // The pixels on either side of this piece of border.
                    let (ix, iy, ox, oy): (Int, Int, Int, Int)
                    switch d {
                    case 0: (ix, iy, ox, oy) = (cx, cy, cx, cy - 1)
                    case 1: (ix, iy, ox, oy) = (cx - 1, cy, cx, cy)
                    case 2: (ix, iy, ox, oy) = (cx - 1, cy - 1, cx - 1, cy)
                    default: (ix, iy, ox, oy) = (cx, cy - 1, cx - 1, cy - 1)
                    }
                    let push = edgeSpot(ix + x0 - 1, iy + y0 - 1, ox + x0 - 1, oy + y0 - 1) - 0.5
                    points.append(VPoint(x: Double(cx + nx) / 2 + Double(x0 - 1) + Double(ox - ix) * push, y: Double(cy + ny) / 2 + Double(y0 - 1) + Double(oy - iy) * push))
                    area += Double(cx * ny - nx * cy) / 2
                    cx = nx; cy = ny
                    // The two pixels ahead decide the turn.
                    let (l, r): (Bool, Bool)
                    switch d {
                    case 0: (l, r) = (inside[(cy - 1) * row + cx], inside[cy * row + cx])
                    case 1: (l, r) = (inside[cy * row + cx], inside[cy * row + cx - 1])
                    case 2: (l, r) = (inside[cy * row + cx - 1], inside[(cy - 1) * row + cx - 1])
                    default: (l, r) = (inside[(cy - 1) * row + cx - 1], inside[(cy - 1) * row + cx])
                    }
                    // Pixels touching only at a corner stay apart, matching how patches are found.
                    if !r { d = (d + 1) % 4 } else if l { d = (d + 3) % 4 }
                } while !(cx == x && cy == y && d == 0)
                out.append((points, area))
            }
        }
        return out
    }

    private static func showsThrough(_ hole: [VPoint], _ isIn: (Int, Int) -> Bool, _ region: [Int32], _ patches: [Patch], _ w: Int, _ h: Int) -> Bool {
        // Flood the hole from just inside its border and look for bare page.
        var x0 = Double.infinity, y0 = Double.infinity, x1 = -Double.infinity, y1 = -Double.infinity
        for p in hole { x0 = min(x0, p.x); x1 = max(x1, p.x); y0 = min(y0, p.y); y1 = max(y1, p.y) }
        let bx = Int(x0), by = Int(y0), bw = max(1, Int(x1.rounded(.up)) - bx), bh = max(1, Int(y1.rounded(.up)) - by)
        var seen = [Bool](repeating: false, count: bw * bh), stack: [(Int, Int)] = []
        func visit(_ x: Int, _ y: Int) {
            guard x >= bx, y >= by, x < bx + bw, y < by + bh, x < w, y < h, !seen[(y - by) * bw + x - bx], !isIn(x, y) else { return }
            seen[(y - by) * bw + x - bx] = true
            stack.append((x, y))
        }
        for p in hole {
            for (x, y) in [(0.6, 0.0), (-0.6, 0), (0, 0.6), (0, -0.6)] { visit(Int(p.x + x), Int(p.y + y)) }
            if !stack.isEmpty { break }
        }
        while let (x, y) = stack.popLast() {
            if patches[Int(region[y * w + x])].label == 0 { return true }
            visit(x - 1, y); visit(x + 1, y); visit(x, y - 1); visit(x, y + 1)
        }
        return false
    }

    /// Fits curves around a loop, starting from its sharpest corner so none is lost at the seam.
    private static func closedCurve(_ loop: [VPoint], _ tolerance: Double) -> [VNode] {
        let n = loop.count
        guard n > 3 else { return [] }
        var p = loop
        if n > 12 { p = loop.indices.map { i in VPoint(x: (loop[(i + n - 1) % n].x + loop[i].x * 2 + loop[(i + 1) % n].x) / 4, y: (loop[(i + n - 1) % n].y + loop[i].y * 2 + loop[(i + 1) % n].y) / 4) } }
        let reach = max(2, min(9, n / 8))
        func turn(_ i: Int) -> Double {
            let a = p[(i + n - reach) % n], b = p[i], c = p[(i + reach) % n]
            let u = (b.x - a.x, b.y - a.y), v = (c.x - b.x, c.y - b.y)
            return abs(atan2(u.0 * v.1 - u.1 * v.0, u.0 * v.0 + u.1 * v.1))
        }
        let start = p.indices.max { turn($0) < turn($1) }!, isSharp = turn(start) > 1.05
        var run = Array(p[start...] + p[..<start])
        run.append(run[0])
        var nodes = CurveFit.nodes(for: run, tolerance: tolerance, width: 1)
        if nodes.count < 5, !isSharp {
            // Small round things need a point on each side to keep their shape.
            let stops = (0...4).map { n * $0 / 4 }
            nodes = []
            for (a, b) in zip(stops, stops.dropFirst()) {
                let end = run[b], from = run[a], d1 = way(run, a, n), d2 = way(run, b, n), l = hypot(end.x - from.x, end.y - from.y) * 0.37
                if nodes.isEmpty { nodes.append(VNode(x: from.x, y: from.y)) }
                nodes[nodes.count - 1].outX = d1.0 * l
                nodes[nodes.count - 1].outY = d1.1 * l
                nodes.append(VNode(x: end.x, y: end.y, inX: -d2.0 * l, inY: -d2.1 * l))
            }
        }
        let last = nodes.removeLast()
        nodes[0].inX = last.inX
        nodes[0].inY = last.inY
        nodes[0].isCorner = isSharp && nodes.count > 1
        if !isSharp {
            // Line up the handles so the seam is smooth.
            let a = hypot(nodes[0].inX, nodes[0].inY), b = hypot(nodes[0].outX, nodes[0].outY)
            if a > 1e-6, b > 1e-6 {
                let x = nodes[0].outX / b - nodes[0].inX / a, y = nodes[0].outY / b - nodes[0].inY / a, d = hypot(x, y)
                if d > 0.5 { nodes[0].outX = x / d * b; nodes[0].outY = y / d * b; nodes[0].inX = -x / d * a; nodes[0].inY = -y / d * a }
            }
        }
        return nodes
    }

    /// Direction of travel at a point of a closed run.
    private static func way(_ run: [VPoint], _ i: Int, _ n: Int) -> (Double, Double) {
        let k = max(1, min(4, n / 10)), a = run[(i + n - k) % n], b = run[(i + k) % n], d = max(1e-9, hypot(b.x - a.x, b.y - a.y))
        return ((b.x - a.x) / d, (b.y - a.y) / d)
    }

    /// Joins a hole to its outline with a closed slit, so one path can hold both.
    private static func cut(_ hole: [VNode], from outer: [VNode]) -> [VNode] {
        var best = (i: 0, j: 0, d: Double.infinity)
        for i in outer.indices { for j in hole.indices { let d = hypot(outer[i].x - hole[j].x, outer[i].y - hole[j].y); if d < best.d { best = (i, j, d) } } }
        var leave = outer[best.i], back = outer[best.i]
        (leave.outX, leave.outY, leave.isCorner) = (0, 0, true)
        (back.inX, back.inY, back.isCorner) = (0, 0, true)
        var ring = Array(hole[best.j...] + hole[..<best.j]), end = ring[0]
        (end.outX, end.outY, end.isCorner) = (0, 0, true)
        (ring[0].inX, ring[0].inY, ring[0].isCorner) = (0, 0, true)
        ring.append(end)
        return Array(outer[..<best.i]) + [leave] + ring + [back] + Array(outer[(best.i + 1)...])
    }
}
