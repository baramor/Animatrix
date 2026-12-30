#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

struct Brush: Codable, Hashable, Identifiable {
    enum Angle: Int, Codable, CaseIterable { case fixed, followsStroke, followsPencil, random }

    var id = UUID()
    var name: String
    var symbol = "paintbrush.pointed"
    /// Diameter in canvas pixels at full pressure.
    var size: Double = 12
    var opacity: Double = 1
    /// Paint laid down by each stamp.
    var flow: Double = 1
    /// Gap between stamps as a fraction of size.
    var spacing: Double = 0.08
    var hardness: Double = 0.9
    var roundness: Double = 1
    var angle: Angle = .fixed
    /// 0 ignores pressure; 1 tapers to nothing.
    var pressureSize: Double = 0.7
    var pressureFlow: Double = 0
    /// How much laying the pencil flat widens and lightens the mark.
    var tiltSize: Double = 0
    var tiltFlow: Double = 0
    var grain: Double = 0
    var grainScale: Double = 1
    var scatter: Double = 0
    var sizeJitter: Double = 0
    var flowJitter: Double = 0
    var stabilization: Double = 0.2
    /// Pools paint toward the edge of the stroke, like watercolor.
    var wetEdge: Double = 0
    /// Hard square pixels, no antialiasing.
    var isPixel = false
    /// Works on paint already there instead of adding any.
    var kind: Kind?
    /// Picture used as the tip, by name. Nil is round.
    var tip: String?

    enum Kind: String, Codable { case smudge, blur }

    static let sizeRange = 1.0...400.0

    static func stable(_ n: Int) -> UUID { UUID(uuidString: String(format: "A0000000-0000-4000-8000-%012d", n))! }

    static let presets: [Brush] = [
        Brush(id: stable(1), name: "Pencil", symbol: "pencil", size: 7, opacity: 0.95, flow: 0.55, spacing: 0.12, hardness: 0.75,
              pressureSize: 0.35, pressureFlow: 0.75, tiltSize: 4, tiltFlow: 0.6, grain: 0.7, grainScale: 1, flowJitter: 0.15, stabilization: 0.1),
        Brush(id: stable(2), name: "Ink Pen", symbol: "pencil.tip", size: 14, spacing: 0.04, hardness: 0.97, pressureSize: 0.9, stabilization: 0.45),
        Brush(id: stable(3), name: "Technical Pen", symbol: "pencil.line", size: 6, spacing: 0.05, hardness: 0.97, pressureSize: 0, stabilization: 0.35),
        Brush(id: stable(4), name: "Paint Brush", symbol: "paintbrush.pointed", size: 42, opacity: 1, flow: 0.7, spacing: 0.05, hardness: 0.7, roundness: 0.55,
              angle: .followsPencil, pressureSize: 0.6, pressureFlow: 0.35, grain: 0.25, grainScale: 2.2),
        Brush(id: stable(5), name: "Airbrush", symbol: "aqi.medium", size: 140, flow: 0.07, spacing: 0.06, hardness: 0, pressureSize: 0.1, pressureFlow: 0.85),
        Brush(id: stable(6), name: "Watercolor", symbol: "drop", size: 70, opacity: 0.6, flow: 0.45, spacing: 0.06, hardness: 0.55,
              pressureSize: 0.5, pressureFlow: 0.2, grain: 0.35, grainScale: 3.5, sizeJitter: 0.12, wetEdge: 0.75),
        Brush(id: stable(7), name: "Marker", symbol: "highlighter", size: 34, opacity: 0.7, spacing: 0.04, hardness: 0.92, roundness: 0.4,
              pressureSize: 0.1, stabilization: 0.25),
        Brush(id: stable(8), name: "Crayon", symbol: "scribble", size: 24, flow: 0.65, spacing: 0.14, hardness: 0.85,
              pressureSize: 0.2, pressureFlow: 0.5, tiltSize: 1.2, grain: 0.95, grainScale: 1.8, scatter: 0.06, sizeJitter: 0.15, flowJitter: 0.3, stabilization: 0.05),
        Brush(id: stable(9), name: "Charcoal", symbol: "scribble.variable", size: 46, flow: 0.35, spacing: 0.1, hardness: 0.45, roundness: 0.6,
              angle: .random, pressureSize: 0.3, pressureFlow: 0.7, tiltSize: 1.8, tiltFlow: 0.4, grain: 0.9, grainScale: 2.6, scatter: 0.12, sizeJitter: 0.25, flowJitter: 0.4, stabilization: 0.05),
        Brush(id: stable(10), name: "Pixel", symbol: "square.grid.3x3.fill", size: 1, spacing: 1, hardness: 1, pressureSize: 0, stabilization: 0, isPixel: true),
        Brush(id: stable(11), name: "Smudge", symbol: "hand.point.up.left", size: 48, flow: 0.93, spacing: 0.04, hardness: 0.35, pressureSize: 0.2, pressureFlow: 0.25, stabilization: 0.1, kind: .smudge),
        Brush(id: stable(12), name: "Blur", symbol: "drop.halffull", size: 70, flow: 0.5, spacing: 0.1, hardness: 0.2, pressureSize: 0.1, pressureFlow: 0.6, stabilization: 0.1, kind: .blur),
        Brush(id: stable(13), name: "Splatter", symbol: "sparkles", size: 90, spacing: 0.7, angle: .random, pressureSize: 0.4, scatter: 0.35, sizeJitter: 0.5, stabilization: 0, tip: "builtin.splatter"),
        Brush(id: stable(14), name: "Dry Brush", symbol: "paintbrush", size: 60, flow: 0.6, spacing: 0.03, angle: .followsStroke, pressureSize: 0.3, pressureFlow: 0.4, grain: 0.35, grainScale: 1.6, tip: "builtin.bristles"),
        Brush(id: stable(15), name: "Leaves", symbol: "leaf", size: 64, spacing: 0.6, angle: .random, pressureSize: 0.3, scatter: 0.7, sizeJitter: 0.45, flowJitter: 0.3, stabilization: 0, tip: "builtin.leaf"),
    ]

    static let eraser = Brush(id: stable(100), name: "Eraser", symbol: "eraser", size: 40, spacing: 0.05, hardness: 0.9, pressureSize: 0.3, stabilization: 0.1)
}

struct StrokeSample {
    var position: CGPoint
    var pressure: Double = 1
    /// 0 is upright, 1 is flat against the glass.
    var tilt: Double = 0
    var azimuth: Double = 0
}

struct Stamp: Equatable {
    var x: Double
    var y: Double
    var size: Double
    var angle: Double
    var flow: Double
}

/// Small repeatable generator, so a stroke looks the same every time it is built.
struct SplitMix64: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
    mutating func signed() -> Double { Double.random(in: -1...1, using: &self) }
}

/// Converts pencil samples to evenly spaced brush stamps as the stroke is drawn.
struct StrokeBuilder {
    let brush: Brush
    private var rng: SplitMix64
    private var smoothed: StrokeSample?
    private var lastRaw: StrokeSample?
    private var control: StrokeSample?
    private var lastMid: StrokeSample?
    private var distanceToNext = 0.0
    private var lastPixel: (Int, Int)?

    init(brush: Brush, seed: UInt64 = 1) {
        self.brush = brush
        rng = SplitMix64(state: seed)
    }

    mutating func add(_ raw: StrokeSample) -> [Stamp] {
        lastRaw = raw
        guard let previous = smoothed else {
            smoothed = raw
            control = raw
            lastMid = raw
            return emit(along: raw, raw, raw)
        }
        let follow = 1 - min(max(brush.stabilization, 0), 0.97)
        let s = Self.mix(previous, raw, follow)
        smoothed = s
        return extend(to: s)
    }

    /// Catches the line up with where the pencil actually lifted.
    mutating func finish() -> [Stamp] {
        guard let raw = lastRaw, let s = smoothed, let mid = lastMid, let c = control else { return [] }
        var out: [Stamp] = []
        let gap = hypot(raw.position.x - s.position.x, raw.position.y - s.position.y)
        if gap > 0.25 {
            out += emit(along: mid, c, s)
            out += emit(along: s, s, raw)
        } else {
            out += emit(along: mid, c, raw)
        }
        lastRaw = nil
        return out
    }

    private mutating func extend(to p: StrokeSample) -> [Stamp] {
        guard let c = control, let start = lastMid else { return [] }
        let mid = Self.mix(c, p, 0.5)
        let out = emit(along: start, c, mid)
        control = p
        lastMid = mid
        return out
    }

    /// Walks a quadratic curve, dropping a stamp each time the spacing is covered.
    private mutating func emit(along a: StrokeSample, _ c: StrokeSample, _ b: StrokeSample) -> [Stamp] {
        let length = hypot(c.position.x - a.position.x, c.position.y - a.position.y)
            + hypot(b.position.x - c.position.x, b.position.y - c.position.y)
        if length < 1e-6 {
            // A tap or the very start of a stroke.
            guard distanceToNext <= 0 else { return [] }
            distanceToNext = step(for: a)
            return stamp(a, direction: 0)
        }
        var out: [Stamp] = []
        let pieces = max(1, min(256, Int((length / 2).rounded(.up))))
        var last = a
        for i in 1...pieces {
            let t = Double(i) / Double(pieces)
            let here = Self.mix(Self.mix(a, c, t), Self.mix(c, b, t), t)
            let dx = here.position.x - last.position.x, dy = here.position.y - last.position.y
            let d = hypot(dx, dy)
            guard d > 0 else { continue }
            let direction = atan2(dy, dx)
            var travelled = distanceToNext
            while travelled <= d {
                let at = Self.mix(last, here, travelled / d)
                out += stamp(at, direction: direction)
                travelled += step(for: at)
            }
            distanceToNext = travelled - d
            last = here
        }
        return out
    }

    private func diameter(_ s: StrokeSample) -> Double {
        let p = min(max(s.pressure, 0), 1)
        return max(brush.isPixel ? 1 : 0.6, brush.size * (1 - brush.pressureSize * (1 - p)) * (1 + brush.tiltSize * s.tilt))
    }

    private func step(for s: StrokeSample) -> Double {
        brush.isPixel ? 0.5 : max(0.5, diameter(s) * max(brush.spacing, 0.02) * max(brush.roundness, 0.25))
    }

    private mutating func stamp(_ s: StrokeSample, direction: Double) -> [Stamp] {
        let p = min(max(s.pressure, 0), 1)
        if brush.isPixel {
            // Snap to the pixel grid and never paint the same cell twice in a row.
            let size = brush.size.rounded()
            let offset = size.truncatingRemainder(dividingBy: 2) == 1 ? 0.5 : 0
            let x = Int((s.position.x - offset).rounded()), y = Int((s.position.y - offset).rounded())
            if let l = lastPixel, l == (x, y) { return [] }
            lastPixel = (x, y)
            return [Stamp(x: Double(x) + offset, y: Double(y) + offset, size: size, angle: 0, flow: 1)]
        }
        var size = diameter(s)
        var flow = brush.flow * (1 - brush.pressureFlow * (1 - p)) * (1 - brush.tiltFlow * s.tilt)
        var x = s.position.x, y = s.position.y
        if brush.sizeJitter > 0 { size *= 1 + rng.signed() * brush.sizeJitter }
        if brush.flowJitter > 0 { flow *= 1 - abs(rng.signed()) * brush.flowJitter }
        if brush.scatter > 0 {
            x += rng.signed() * brush.scatter * size
            y += rng.signed() * brush.scatter * size
        }
        let angle: Double
        switch brush.angle {
        // Pictures stay upright.
        case .fixed: angle = brush.tip == nil ? .pi / 4 : 0
        case .followsStroke: angle = direction
        case .followsPencil: angle = s.azimuth + .pi / 2
        case .random: angle = rng.signed() * .pi
        }
        return [Stamp(x: x, y: y, size: size, angle: angle, flow: min(max(flow, 0), 1))]
    }

    private static func mix(_ a: StrokeSample, _ b: StrokeSample, _ t: Double) -> StrokeSample {
        // Azimuth wraps, so blend it the short way round.
        let turn = atan2(sin(b.azimuth - a.azimuth), cos(b.azimuth - a.azimuth))
        return StrokeSample(
            position: CGPoint(x: a.position.x + (b.position.x - a.position.x) * t, y: a.position.y + (b.position.y - a.position.y) * t),
            pressure: a.pressure + (b.pressure - a.pressure) * t,
            tilt: a.tilt + (b.tilt - a.tilt) * t,
            azimuth: a.azimuth + turn * t)
    }
}

enum Symmetry: Int, Codable, CaseIterable, Identifiable {
    case off, vertical, horizontal, quadrant, radial
    var id: Int { rawValue }
    var title: String { ["Off", "Left and right", "Top and bottom", "Four-way", "Radial"][rawValue] }

    func mirrored(_ s: Stamp, width: Double, height: Double) -> [Stamp] {
        let mx = Stamp(x: width - s.x, y: s.y, size: s.size, angle: .pi - s.angle, flow: s.flow)
        let my = Stamp(x: s.x, y: height - s.y, size: s.size, angle: -s.angle, flow: s.flow)
        switch self {
        case .off: return [s]
        case .vertical: return [s, mx]
        case .horizontal: return [s, my]
        case .quadrant: return [s, mx, my, Stamp(x: width - s.x, y: height - s.y, size: s.size, angle: s.angle + .pi, flow: s.flow)]
        case .radial:
            let cx = width / 2, cy = height / 2
            return (0..<8).map { i in
                let a = Double(i) * .pi / 4
                let dx = s.x - cx, dy = s.y - cy
                return Stamp(x: cx + dx * cos(a) - dy * sin(a), y: cy + dx * sin(a) + dy * cos(a), size: s.size, angle: s.angle + a, flow: s.flow)
            }
        }
    }
}

enum ShapeKind: Int, CaseIterable, Identifiable {
    case line, rectangle, ellipse
    var id: Int { rawValue }

    /// Points to run the current brush along. `even` gives squares, circles and 15-degree lines.
    func outline(from a: CGPoint, to b: CGPoint, even: Bool) -> [CGPoint] {
        var b = b
        if even {
            let dx = b.x - a.x, dy = b.y - a.y
            if self == .line {
                let r = hypot(dx, dy), t = (atan2(dy, dx) / (.pi / 12)).rounded() * (.pi / 12)
                b = CGPoint(x: a.x + r * cos(t), y: a.y + r * sin(t))
            } else {
                let d = max(abs(dx), abs(dy))
                b = CGPoint(x: a.x + (dx < 0 ? -d : d), y: a.y + (dy < 0 ? -d : d))
            }
        }
        switch self {
        case .line: return [a, b]
        case .rectangle: return [a, CGPoint(x: b.x, y: a.y), b, CGPoint(x: a.x, y: b.y), a]
        case .ellipse:
            let cx = (a.x + b.x) / 2, cy = (a.y + b.y) / 2, rx = abs(b.x - a.x) / 2, ry = abs(b.y - a.y) / 2
            return (0...96).map { i in
                let t = Double(i) / 96 * 2 * .pi
                return CGPoint(x: cx + rx * cos(t), y: cy + ry * sin(t))
            }
        }
    }

    /// Stamps for the finished outline, at constant pressure and with crisp corners.
    func stamps(from a: CGPoint, to b: CGPoint, even: Bool, brush: Brush) -> [Stamp] {
        var brush = brush
        brush.stabilization = 0
        let points = outline(from: a, to: b, even: even)
        var out: [Stamp] = []
        for (n, pair) in zip(points, points.dropFirst()).enumerated() {
            var builder = StrokeBuilder(brush: brush, seed: UInt64(n + 1))
            out += builder.add(StrokeSample(position: pair.0))
            out += builder.add(StrokeSample(position: pair.1))
            out += builder.finish()
        }
        return out
    }
}
