#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

/// Lines that run toward one, two or three vanishing points, in canvas pixels.
struct PerspectiveGuide: Codable, Hashable {
    struct Point: Codable, Hashable { var x: Double, y: Double }
    var points: [Point]
    var isShown = true
    /// Strokes follow the nearest perspective line.
    var snaps = true
    /// Lines drawn toward each point.
    var density = 16

    static func make(_ count: Int, width w: Double, height h: Double) -> PerspectiveGuide {
        switch count {
        case 1: return PerspectiveGuide(points: [Point(x: w / 2, y: h * 0.45)])
        case 2: return PerspectiveGuide(points: [Point(x: -w * 0.2, y: h * 0.4), Point(x: w * 1.2, y: h * 0.4)])
        default: return PerspectiveGuide(points: [Point(x: -w * 0.2, y: h * 0.3), Point(x: w * 1.2, y: h * 0.3), Point(x: w / 2, y: h * 2.2)])
        }
    }

    /// Unit directions a line may take from a spot. Edges that don't recede stay level or upright.
    func directions(x: Double, y: Double) -> [Point] {
        var out = points.compactMap { p -> Point? in
            let d = hypot(p.x - x, p.y - y)
            return d < 1 ? nil : Point(x: (p.x - x) / d, y: (p.y - y) / d)
        }
        if points.count < 3 { out.append(Point(x: 0, y: 1)) }
        if points.count < 2 { out.append(Point(x: 1, y: 0)) }
        return out
    }

    /// The direction nearest to where a stroke is heading.
    func direction(from a: Point, toward b: Point) -> Point? {
        let dx = b.x - a.x, dy = b.y - a.y
        guard hypot(dx, dy) > 0 else { return nil }
        return directions(x: a.x, y: a.y).max { abs($0.x * dx + $0.y * dy) < abs($1.x * dx + $1.y * dy) }
    }

    static func project(_ p: Point, from a: Point, along d: Point) -> Point {
        let t = (p.x - a.x) * d.x + (p.y - a.y) * d.y
        return Point(x: a.x + d.x * t, y: a.y + d.y * t)
    }

    /// Pieces of guide line inside the page, as pairs of ends.
    func lines(width w: Double, height h: Double) -> [(Point, Point)] {
        var out: [(Point, Point)] = []
        for v in points {
            // Aim at even steps around the page's edge, so distant points still give evenly spread lines.
            let around = 2 * (w + h), n = max(4, density) * 2
            for i in 0..<n {
                var t = (Double(i) + 0.5) / Double(n) * around
                let e: Point
                if t < w { e = Point(x: t, y: 0) } else {
                    t -= w
                    if t < h { e = Point(x: w, y: t) } else {
                        t -= h
                        e = t < w ? Point(x: w - t, y: h) : Point(x: 0, y: h - (t - w))
                    }
                }
                if let l = Self.clip(e, v, w, h) { out.append(l) }
            }
        }
        if points.count > 1, let l = Self.clip(extended(1, 0), extended(0, 1), w, h) { out.append(l) }
        return out
    }

    /// Well past the first point, so the horizon crosses the whole page.
    private func extended(_ a: Int, _ b: Int) -> Point {
        let p = points[a], q = points[b]
        return Point(x: q.x + (q.x - p.x) * 20, y: q.y + (q.y - p.y) * 20)
    }

    private static func clip(_ a: Point, _ b: Point, _ w: Double, _ h: Double) -> (Point, Point)? {
        var t0 = 0.0, t1 = 1.0
        let dx = b.x - a.x, dy = b.y - a.y
        for (p, q) in [(-dx, a.x), (dx, w - a.x), (-dy, a.y), (dy, h - a.y)] {
            if p == 0 { if q < 0 { return nil } } else if p < 0 { t0 = max(t0, q / p) } else { t1 = min(t1, q / p) }
        }
        guard t1 - t0 > 1e-9 else { return nil }
        return (Point(x: a.x + dx * t0, y: a.y + dy * t0), Point(x: a.x + dx * t1, y: a.y + dy * t1))
    }
}

/// Brush tips made from pictures. A tip is a square of coverage, 0...255.
enum BrushTip {
    static let side = 256
    static let builtIn = ["builtin.splatter", "builtin.bristles", "builtin.leaf"]

    /// Uses a picture's transparency if it has any, otherwise its dark parts. `rgba` is premultiplied.
    static func make(rgba: [UInt8], width: Int, height: Int) -> [UInt8]? {
        guard width > 0, height > 0, rgba.count >= width * height * 4 else { return nil }
        let count = width * height
        let isCutOut = (0..<count).contains { rgba[$0 * 4 + 3] < 250 }
        var cover = [Double](repeating: 0, count: count)
        if isCutOut {
            for i in 0..<count { cover[i] = Double(rgba[i * 4 + 3]) }
        } else {
            for i in 0..<count { cover[i] = 255 - (0.299 * Double(rgba[i * 4]) + 0.587 * Double(rgba[i * 4 + 1]) + 0.114 * Double(rgba[i * 4 + 2])) }
            // Paper is rarely pure white, nor ink pure black.
            let low = cover.min() ?? 0, high = cover.max() ?? 0
            guard high - low > 8 else { return nil }
            for i in 0..<count { cover[i] = max(0, (cover[i] - low) / (high - low) - 0.08) / 0.92 * 255 }
        }
        var x0 = width, x1 = -1, y0 = height, y1 = -1
        for y in 0..<height { for x in 0..<width where cover[y * width + x] > 10 { x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y) } }
        guard x1 >= x0 else { return nil }
        // A thin clear border keeps the edge from being cut off.
        let size = Double(max(x1 - x0, y1 - y0) + 1) * 1.04
        let left = Double(x0 + x1 + 1) / 2 - size / 2, top = Double(y0 + y1 + 1) / 2 - size / 2, step = size / Double(side)
        let n = max(1, Int(step.rounded(.up)))
        var out = [UInt8](repeating: 0, count: side * side)
        for y in 0..<side {
            for x in 0..<side {
                var sum = 0.0
                for j in 0..<n {
                    for i in 0..<n {
                        let px = Int((left + (Double(x) + (Double(i) + 0.5) / Double(n)) * step).rounded(.down)), py = Int((top + (Double(y) + (Double(j) + 0.5) / Double(n)) * step).rounded(.down))
                        if px >= 0, py >= 0, px < width, py < height { sum += cover[py * width + px] }
                    }
                }
                out[y * side + x] = UInt8(min(255, sum / Double(n * n)))
            }
        }
        return out
    }

    static func builtIn(_ name: String) -> [UInt8]? {
        guard builtIn.contains(name) else { return nil }
        var rng = SplitMix64(state: 77)
        func roll(_ a: Double, _ b: Double) -> Double { Double.random(in: a...b, using: &rng) }
        var dots: [(x: Double, y: Double, r: Double, v: Double)] = []
        if name == "builtin.splatter" {
            for _ in 0..<70 {
                let d = pow(roll(0, 1), 0.8) * 112, a = roll(0, 2 * .pi)
                dots.append((128 + cos(a) * d, 128 + sin(a) * d, max(1.5, (1 - d / 125) * roll(4, 19)), 1))
            }
        } else if name == "builtin.bristles" {
            for _ in 0..<120 {
                let d = sqrt(roll(0, 1)) * 112, a = roll(0, 2 * .pi)
                dots.append((128 + cos(a) * d, 128 + sin(a) * d * 0.9, roll(2.5, 6.5), roll(0.45, 1)))
            }
        }
        var out = [UInt8](repeating: 0, count: side * side)
        for y in 0..<side {
            for x in 0..<side {
                let px = Double(x) + 0.5, py = Double(y) + 0.5
                var v = 0.0
                if name == "builtin.leaf" {
                    // Two arcs meeting at a point, with a pale rib.
                    let t = (px - 14) / 228
                    if t > 0, t < 1 {
                        let half = 62 * sin(.pi * pow(t, 0.8)), off = abs(py - 128)
                        v = min(max(half - off + 0.5, 0), 1) * (off < 2.2 && t < 0.86 ? 0.35 : 1)
                    }
                } else {
                    for d in dots { v = max(v, min(max(d.r - hypot(px - d.x, py - d.y) + 0.5, 0), 1) * d.v) }
                }
                out[y * side + x] = UInt8(v * 255)
            }
        }
        return out
    }
}
