import Foundation

/// Carries details drawn on something in one drawing onto the same thing in other drawings.
///
/// The thing is followed from drawing to drawing. Where its new outline is just the old one moved,
/// stretched, squashed or turned, the details get exactly that. Where it bends, they bend with it.
/// Every result is made from the original details, so nothing gets blurrier along the way.
struct Carry {
    typealias P = (x: Double, y: Double)

    enum Turning: String, CaseIterable, Identifiable, Sendable {
        case automatic, upright, roll, spin
        var id: String { rawValue }
        var title: String {
            switch self {
            case .automatic: return "Follow the shape"
            case .upright: return "Stay upright"
            case .roll: return "Roll as it moves"
            case .spin: return "Spin steadily"
            }
        }
    }

    struct Job {
        /// The details, and the drawing they were made on.
        var details: Bitmap
        var base: Bitmap
        /// When each drawing appears, with the first one's time at the front.
        var times: [Double]
        var turning = Turning.automatic
        /// Radians for each drawing, for `.spin`.
        var spin = 0.0
        /// Details already drawn by hand on the last of the drawings. Turning evens out to meet them.
        var meeting: Bitmap?
        var count: Int { times.count - 1 }
    }

    // MARK: Looking at a drawing

    /// A stretch, squash and slant: the matrix (a c; c b).
    struct Stretch: Equatable {
        var a = 1.0, b = 1.0, c = 0.0
        var root: Stretch {
            let s = max(a * b - c * c, 1e-12).squareRoot(), t = (a + b + 2 * s).squareRoot()
            return Stretch(a: (a + s) / t, b: (b + s) / t, c: c / t)
        }
        var inverse: Stretch {
            let d = max(a * b - c * c, 1e-12)
            return Stretch(a: b / d, b: a / d, c: -c / d)
        }
        func callAsFunction(_ p: P) -> P { (a * p.x + c * p.y, c * p.x + b * p.y) }
        /// How many times longer than wide.
        var length: Double {
            let mid = (a + b) / 2, d = hypot((a - b) / 2, c)
            return (max(mid + d, 1e-9) / max(mid - d, 1e-9)).squareRoot()
        }
    }

    /// One thing in a drawing, measured in full-size pixels.
    struct Thing {
        var label: Int32
        var area = 0.0
        var center: P = (0, 0)
        /// How it spreads around its center.
        var spread = Stretch()
        var color = SIMD3<Double>.zero
        var x0 = Int.max, y0 = Int.max, x1 = -1, y1 = -1
        var radius: Double { (area / .pi).squareRoot() }
    }

    struct Look {
        let k: Int
        let small: Bitmap
        var labels: [Int32]
        /// How solid each spot is. Anything enclosed counts, so an unfilled outline is as solid as a painted ball.
        var solid: [Float]
        var things: [Thing] = []

        init(_ full: Bitmap) {
            k = max(1, (max(full.width, full.height) + 479) / 480)
            small = full.shrunk(by: k)
            let w = small.width, h = small.height, n = w * h
            var near = [Bool](repeating: false, count: n)
            for y in 0..<h { for x in 0..<w where small.px[(y * w + x) * 4 + 3] > 24 {
                for j in max(0, y - 1)...min(h - 1, y + 1) { for i in max(0, x - 1)...min(w - 1, x + 1) { near[j * w + i] = true } }
            } }
            var outside = [Bool](repeating: false, count: n), stack: [Int] = []
            func visit(_ i: Int) { if !near[i], !outside[i] { outside[i] = true; stack.append(i) } }
            for x in 0..<w { visit(x); visit((h - 1) * w + x) }
            for y in 0..<h { visit(y * w); visit(y * w + w - 1) }
            while let at = stack.popLast() {
                let x = at % w, y = at / w
                if x > 0 { visit(at - 1) }
                if x < w - 1 { visit(at + 1) }
                if y > 0 { visit(at - w) }
                if y < h - 1 { visit(at + w) }
            }
            solid = [Float](repeating: 0, count: n)
            labels = [Int32](repeating: -1, count: n)
            for y in 0..<h { for x in 0..<w where !outside[y * w + x] {
                // The rim keeps its soft edge, or everything would measure slightly too big.
                var isInner = true
                for j in max(0, y - 2)...min(h - 1, y + 2) { for i in max(0, x - 2)...min(w - 1, x + 2) where outside[j * w + i] { isInner = false } }
                solid[y * w + x] = isInner ? 1 : Float(small.px[(y * w + x) * 4 + 3]) / 255
            } }
            for start in 0..<n where !outside[start] && labels[start] < 0 {
                var t = Thing(label: Int32(things.count)), xx = 0.0, yy = 0.0, xy = 0.0, paint = 0.0
                labels[start] = t.label
                stack.append(start)
                while let at = stack.popLast() {
                    let x = at % w, y = at / w, v = Double(solid[at]), fx = Double(x) + 0.5, fy = Double(y) + 0.5
                    t.area += v
                    t.center.x += fx * v; t.center.y += fy * v
                    xx += fx * fx * v; yy += fy * fy * v; xy += fx * fy * v
                    t.color += SIMD3(Double(small.px[at * 4]), Double(small.px[at * 4 + 1]), Double(small.px[at * 4 + 2])) / 255
                    paint += Double(small.px[at * 4 + 3]) / 255
                    t.x0 = min(t.x0, x); t.x1 = max(t.x1, x); t.y0 = min(t.y0, y); t.y1 = max(t.y1, y)
                    func next(_ i: Int) { if !outside[i], labels[i] < 0 { labels[i] = t.label; stack.append(i) } }
                    if x > 0 { next(at - 1) }
                    if x < w - 1 { next(at + 1) }
                    if y > 0 { next(at - w) }
                    if y < h - 1 { next(at + w) }
                }
                guard t.area > 2 else { things.append(t); continue }
                let s = Double(k), cx = t.center.x / t.area, cy = t.center.y / t.area
                t.spread = Stretch(a: max(xx / t.area - cx * cx, 0.05) * s * s, b: max(yy / t.area - cy * cy, 0.05) * s * s, c: (xy / t.area - cx * cy) * s * s)
                t.center = (cx * s, cy * s)
                t.area *= s * s
                t.color /= max(paint, 1e-6)
                things.append(t)
            }
            // Specks can't be followed.
            things.removeAll { $0.area <= 2 * Double(k * k) }
        }

        /// Paint and solidness at a spot in full-size pixels, for one thing only.
        @inline(__always)
        func sample(_ p: P, _ label: Int32) -> SIMD4<Float> {
            let fx = p.x / Double(k) - 0.5, fy = p.y / Double(k) - 0.5, w = small.width, h = small.height
            guard fx > -1, fy > -1, fx < Double(w), fy < Double(h) else { return .zero }
            let x0 = Int(fx.rounded(.down)), y0 = Int(fy.rounded(.down)), tx = Float(fx - Double(x0)), ty = Float(fy - Double(y0))
            @inline(__always) func at(_ i: Int, _ j: Int) -> SIMD4<Float> {
                guard i >= 0, j >= 0, i < w, j < h, labels[j * w + i] == label else { return .zero }
                let n = (j * w + i) * 4
                return SIMD4(Float(small.px[n]) / 255, Float(small.px[n + 1]) / 255, Float(small.px[n + 2]) / 255, solid[j * w + i])
            }
            let top = at(x0, y0) * (1 - tx) + at(x0 + 1, y0) * tx, low = at(x0, y0 + 1) * (1 - tx) + at(x0 + 1, y0 + 1) * tx
            return top * (1 - ty) + low * ty
        }
    }

    // MARK: Following

    /// How one thing got from its first drawing to a later one.
    struct Placing {
        var from: Thing, to: Thing
        var turn = 0.0
        func callAsFunction(_ p: P) -> P {
            let q = from.spread.root.inverse((p.x - from.center.x, p.y - from.center.y)), c = cos(turn), s = sin(turn)
            let r = to.spread.root((c * q.x - s * q.y, s * q.x + c * q.y))
            return (to.center.x + r.x, to.center.y + r.y)
        }
        /// 0 when it keeps its shape, more as it is pulled out of shape.
        var strain: Double {
            let o = self((0, 0)), i = self((1, 0)), j = self((0, 1))
            let a = i.x - o.x, b = i.y - o.y, c = j.x - o.x, d = j.y - o.y
            let sum = a * a + b * b + c * c + d * d, det = abs(a * d - b * c)
            return det > 1e-9 ? acosh(max(1, sum / (2 * det))) : 9
        }
    }

    private struct Spots {
        var all: [(at: P, look: SIMD4<Float>)] = []
        var weight = 0.0
        init(_ look: Look, _ t: Thing) {
            let k = Double(look.k), w = Double(t.x1 - t.x0 + 1), h = Double(t.y1 - t.y0 + 1), step = max(0.8, (w * h / 1100).squareRoot())
            for y in stride(from: Double(t.y0) - h * 0.15, through: Double(t.y1) + h * 0.15 + 1, by: step) {
                for x in stride(from: Double(t.x0) - w * 0.15, through: Double(t.x1) + w * 0.15 + 1, by: step) {
                    let p: P = ((x + 0.25) * k, (y + 0.25) * k), s = look.sample(p, t.label)
                    all.append((p, s))
                    weight += Double(s.w)
                }
            }
        }
        /// Differences in outline and in color, as shares of the whole.
        func gap(_ place: Placing, _ look: Look) -> (shape: Double, color: Double) {
            var shape = 0.0, color = 0.0
            for s in all {
                let d = look.sample(place(s.at), place.to.label) - s.look
                shape += Double(abs(d.w))
                color += Double(abs(d.x) + abs(d.y) + abs(d.z)) / 3
            }
            return (shape / max(weight, 1e-6), color / max(weight, 1e-6))
        }
    }

    /// The angle that fits best. When it looks the same either way, as a plain ball does, the last one stands.
    private static func turn(_ spots: Spots, _ place: Placing, _ look: Look, last: Double, isRound: Bool) -> Double {
        func cost(_ a: Double) -> Double {
            var p = place
            p.turn = a
            let g = spots.gap(p, look)
            return g.shape + g.color + (isRound ? 0 : 0.12 * p.strain) + 0.01 * abs(a - last)
        }
        let start = cost(last)
        var best = (cost: start, turn: last)
        for n in -18...18 where n != 0 { let a = last + Double(n) * .pi / 18, c = cost(a); if c < best.cost { best = (c, a) } }
        var step = Double.pi / 36
        while step > 0.004 {
            for a in [best.turn - step, best.turn + step] { let c = cost(a); if c < best.cost { best = (c, a) } }
            step /= 2
        }
        return best.cost < start - 0.004 ? best.turn : last
    }

    /// The same thing in the next drawing, judged by place, size and color.
    private static func find(_ t: Thing, moving v: P, in look: Look) -> Thing? {
        let size = Double(max(look.small.width, look.small.height) * look.k)
        func cost(_ q: Thing) -> Double {
            func away(_ x: Double, _ y: Double) -> Double { hypot(q.center.x - x, q.center.y - y) / size }
            let d = min(away(t.center.x, t.center.y), away(t.center.x + v.x, t.center.y + v.y))
            let c = q.color - t.color
            return d * 1.5 + abs(log(q.area / t.area)) * 0.6 + abs(c.x) + abs(c.y) + abs(c.z)
        }
        guard let best = look.things.min(by: { cost($0) < cost($1) }) else { return nil }
        return cost(best) < 1.9 || look.things.count == 1 ? best : nil
    }

    /// The part of a thing right around the details, moved without bending.
    private struct Nearby {
        struct Move { var x = 0.0, y = 0.0, turn = 0.0, scale = 1.0 }
        let center: P
        private var spots: [(at: P, look: SIMD4<Float>, weight: Double)] = []
        private var weight = 0.0
        private let reach: Double

        init(_ look: Look, _ t: Thing, _ details: Bitmap) {
            var sum = 0.0, c: P = (0, 0), out = 0.0
            for y in stride(from: 0, to: details.height, by: 2) { for x in stride(from: 0, to: details.width, by: 2) {
                let v = Double(details.px[(y * details.width + x) * 4 + 3])
                if v > 0 { sum += v; c.x += Double(x) * v; c.y += Double(y) * v; out += Double(x * x + y * y) * v }
            } }
            center = sum > 0 ? (c.x / sum, c.y / sum) : t.center
            let size = sum > 0 ? max(0, out / sum - center.x * center.x - center.y * center.y).squareRoot() : 0
            reach = max(size * 1.4, t.radius * 0.36, Double(look.k) * 5)
            let step = max(Double(look.k) * 0.8, reach * 4.4 / 34)
            for y in stride(from: center.y - reach * 2.2, through: center.y + reach * 2.2, by: step) { for x in stride(from: center.x - reach * 2.2, through: center.x + reach * 2.2, by: step) {
                let g = exp(-((x - center.x) * (x - center.x) + (y - center.y) * (y - center.y)) / (2 * reach * reach)), s = look.sample((x, y), t.label)
                spots.append(((x, y), s, g))
                weight += g * max(0.35, Double(s.w))
            } }
        }

        func place(_ m: Move, _ p: P) -> P {
            let c = cos(m.turn) * m.scale, s = sin(m.turn) * m.scale, x = p.x - center.x, y = p.y - center.y
            return (center.x + m.x + c * x - s * y, center.y + m.y + s * x + c * y)
        }

        func gap(_ m: Move, _ look: Look, _ label: Int32) -> Double {
            var sum = 0.0
            for s in spots {
                let d = look.sample(place(m, s.at), label) - s.look
                sum += s.weight * Double(abs(d.w) + (abs(d.x) + abs(d.y) + abs(d.z)) / 3)
            }
            return sum / max(weight, 1e-6)
        }

        /// The best nearby fit, starting from each guess in turn.
        func settle(_ guesses: [Move], _ look: Look, _ label: Int32) -> (move: Move, gap: Double) {
            var best = (move: guesses[0], cost: Double.infinity)
            for guess in guesses {
                func cost(_ m: Move) -> Double {
                    // In flat color every spot matches, so stay near the guess.
                    gap(m, look, label) + 0.02 * hypot(m.x - guess.x, m.y - guess.y) / reach + 0.03 * abs(m.turn - guess.turn) + 0.1 * abs(log(m.scale / guess.scale))
                }
                var at = guess, now = cost(guess), hop = reach * 0.5, turn = 0.3, size = 0.06
                for _ in 0..<7 {
                    for _ in 0..<3 {
                        var moved = false
                        for (x, y, t, k) in [(hop, 0.0, 0.0, 0.0), (-hop, 0, 0, 0), (0, hop, 0, 0), (0, -hop, 0, 0), (0, 0, turn, 0), (0, 0, -turn, 0), (0, 0, 0, size), (0, 0, 0, -size)] {
                            var m = at
                            m.x += x; m.y += y; m.turn += t; m.scale *= 1 + k
                            let c = cost(m)
                            if c < now - 1e-5 { now = c; at = m; moved = true }
                        }
                        if !moved { break }
                    }
                    hop /= 2; turn /= 2; size /= 2
                }
                if now < best.cost { best = (at, now) }
            }
            return (best.move, gap(best.move, look, label))
        }
    }

    // MARK: Carrying

    /// Makes the details for each drawing in turn. Returns which drawings had nothing to put them on.
    /// `load` gives the drawings after the first; `made` receives each result.
    static func run(_ job: Job, load: (Int) -> Bitmap, made: (Int, Bitmap) -> Void, isCancelled: () -> Bool = { false }) -> [Int] {
        let home = Look(job.base), all = Array(1...max(1, job.count))
        guard job.count > 0 else { return [] }
        guard let own = thing(under: job.details, in: home) else { return all }

        // First follow it all the way, to know where it goes and whether it's ever round.
        var path: [Thing?] = [own], last = own, speed: P = (0, 0), roundest = own.spread.length
        for i in all {
            if isCancelled() { return [] }
            let t = find(last, moving: speed, in: Look(load(i)))
            path.append(t)
            guard let t else { continue }
            speed = (t.center.x - last.center.x, t.center.y - last.center.y)
            roundest = min(roundest, t.spread.length)
            last = t
        }
        // A thing that is round at some point is a ball being squashed, not something long that turns.
        let isRound = roundest < 1.15

        // Extra turning on top of what the shape does.
        var extra = [Double](repeating: 0, count: job.count + 1)
        if job.turning == .spin { for i in all { extra[i] = job.spin * Double(i) } }
        if job.turning == .roll {
            var x = own.center.x
            for i in all {
                extra[i] = extra[i - 1]
                if let t = path[i] { extra[i] += (t.center.x - x) / max(1, t.radius); x = t.center.x }
            }
        }

        // Then work out where a sheet laid over it ends up each time.
        let spots = Spots(home, own)
        var sheet = Sheet(over: own, details: job.details, k: home.k)
        let nearby = Nearby(home, own, job.details)
        var near = Nearby.Move()
        var turn = 0.0, before = job.base, was = own, places: [(points: [P], place: Placing)?] = [nil], lost: [Int] = []
        for i in all {
            if isCancelled() { return [] }
            guard let t = path[i] else { places.append(nil); lost.append(i); continue }
            let drawing = load(i), look = Look(drawing)
            var place = Placing(from: own, to: t, turn: turn)
            if job.turning == .automatic { place.turn = Self.turn(spots, place, look, last: turn, isRound: isRound) }
            turn = place.turn
            // A hand-drawn ball is never quite the same twice. Anything else that differs has probably moved a part.
            let slack = isRound ? 0.17 : 0.015 + 0.35 * Double(look.k) / max(1, t.radius)
            if spots.gap(place, look).shape < slack {
                sheet.now = sheet.home.map { place($0) }
                let c = place(nearby.center)
                near = Nearby.Move(x: c.x - nearby.center.x, y: c.y - nearby.center.y, turn: turn, scale: (t.area / own.area).squareRoot())
            } else {
                // It changed shape in a way no stretch explains. Look for the part the details are on.
                var along = near
                along.x += t.center.x - was.center.x; along.y += t.center.y - was.center.y
                var guesses = [near, along]
                let bend = InBetween(from: before, to: drawing, isCancelled: isCancelled).flatMap { $0.pairCount > 0 ? $0 : nil }
                if let bend {
                    // Where a drawing-to-drawing match puts it, and how that turns it.
                    let r = max(6, own.radius * 0.12), c = nearby.place(near, nearby.center)
                    let a = bend.moved((c.x - r, c.y)), b = bend.moved((c.x + r, c.y)), m = bend.moved(c)
                    var g = near
                    g.x = m.x - nearby.center.x; g.y = m.y - nearby.center.y
                    g.turn += atan2(b.y - a.y, b.x - a.x)
                    guesses.append(g)
                }
                let found = nearby.settle(guesses, look, t.label)
                near = found.move
                if found.gap < 0.2 || bend == nil {
                    sheet.now = sheet.home.map { nearby.place(near, $0) }
                } else {
                    // The details cover parts that moved differently, so bend them.
                    sheet.now = sheet.now.map { bend!.moved($0) }
                }
            }
            places.append((sheet.now, place))
            before = drawing
            was = t
        }

        // Details waiting at the far end say how much it should have turned by then.
        var end = job.count
        if let goal = job.meeting {
            end -= 1
            if let p = places[job.count]?.place {
                let off = difference(job.details, goal, p, extra[job.count]), whole = max(1e-9, job.times[job.count] - job.times[0])
                for i in all { extra[i] += off * (job.times[i] - job.times[0]) / whole }
            }
            lost.removeAll { $0 == job.count }
        }
        for i in all where i <= end {
            if isCancelled() { return [] }
            guard let p = places[i] else { continue }
            // Turn within the shape, so a spinning ball stays inside its own outline however squashed it is.
            made(i, sheet.draw(job.details, at: p.points, turnedBy: extra[i], about: own))
        }
        return lost
    }

    /// Whether details should be kept inside the drawing's paint. An unfilled outline has none to keep them in.
    static func isFilled(_ base: Bitmap, near details: Bitmap?) -> Bool {
        let look = Look(base)
        guard let t = details.flatMap({ thing(under: $0, in: look) }) ?? look.things.max(by: { $0.area < $1.area }) else { return false }
        var paint = 0.0, solid = 0.0
        for i in look.labels.indices where look.labels[i] == t.label { paint += Double(look.small.px[i * 4 + 3]) / 255; solid += Double(look.solid[i]) }
        return paint > solid * 0.85
    }

    /// The thing most of the details lie on, or the nearest one.
    private static func thing(under details: Bitmap, in look: Look) -> Thing? {
        let d = details.shrunk(by: look.k)
        var on: [Int32: Double] = [:], sum = 0.0, c: P = (0, 0)
        for i in look.labels.indices where d.px[i * 4 + 3] > 0 {
            let v = Double(d.px[i * 4 + 3])
            if look.labels[i] >= 0 { on[look.labels[i], default: 0] += v }
            sum += v
            c.x += (Double(i % d.width) + 0.5) * v; c.y += (Double(i / d.width) + 0.5) * v
        }
        guard sum > 0 else { return nil }
        if let best = look.things.max(by: { on[$0.label] ?? 0 < on[$1.label] ?? 0 }), (on[best.label] ?? 0) > sum * 0.05 { return best }
        let x = c.x / sum * Double(look.k), y = c.y / sum * Double(look.k)
        return look.things.min { hypot($0.center.x - x, $0.center.y - y) < hypot($1.center.x - x, $1.center.y - y) }
    }

    /// The turn that takes carried details to ones drawn by hand, or 0 if they aren't the same details.
    private static func difference(_ a: Bitmap, _ b: Bitmap, _ place: Placing, _ extra: Double) -> Double {
        func at(_ m: Bitmap, _ p: P) -> SIMD4<Double> {
            let x = Int(p.x.rounded(.down)), y = Int(p.y.rounded(.down))
            guard x >= 0, y >= 0, x < m.width, y < m.height else { return .zero }
            let n = (y * m.width + x) * 4
            return SIMD4(Double(m.px[n]), Double(m.px[n + 1]), Double(m.px[n + 2]), Double(m.px[n + 3])) / 255
        }
        // Softened, so thin lines that nearly meet count as close.
        let r = max(1, Int(place.from.radius / 14)), a = a.blurred(r), b = b.blurred(max(1, Int(place.to.radius / 14)))
        let ra = place.from.spread.root, rb = place.to.spread.root
        var spots: [(P, SIMD4<Double>)] = [], mass = 0.0
        for y in stride(from: -2.1, through: 2.1, by: 0.07) { for x in stride(from: -2.1, through: 2.1, by: 0.07) where x * x + y * y < 4.4 {
            let q = ra((x, y)), v = at(a, (place.from.center.x + q.x, place.from.center.y + q.y))
            spots.append(((x, y), v))
            mass += v.w
        } }
        func cost(_ t: Double) -> Double {
            let c = cos(place.turn + extra + t), s = sin(place.turn + extra + t)
            var sum = 0.0
            for (p, v) in spots {
                let q = rb((c * p.x - s * p.y, s * p.x + c * p.y)), d = at(b, (place.to.center.x + q.x, place.to.center.y + q.y)) - v
                sum += abs(d.w) + (abs(d.x) + abs(d.y) + abs(d.z)) / 3
            }
            return sum / max(mass, 1e-6) + 0.03 * abs(t)
        }
        var best = (cost: cost(0), turn: 0.0)
        for n in -36...36 { let t = Double(n) * .pi / 36, c = cost(t); if c < best.cost { best = (c, t) } }
        var step = Double.pi / 72
        while step > 0.003 {
            for t in [best.turn - step, best.turn + step] { let c = cost(t); if c < best.cost { best = (c, t) } }
            step /= 2
        }
        return best.cost < 1.25 ? best.turn : 0
    }

    // MARK: Drawing

    /// A grid laid over the thing and its details, moved corner by corner.
    private struct Sheet {
        static let cells = 18
        var home: [P] = []
        var now: [P]

        init(over t: Thing, details d: Bitmap, k: Int) {
            var x0 = t.x0 * k, y0 = t.y0 * k, x1 = (t.x1 + 1) * k, y1 = (t.y1 + 1) * k
            for y in 0..<d.height { for x in 0..<d.width where d.px[(y * d.width + x) * 4 + 3] > 0 {
                x0 = min(x0, x); x1 = max(x1, x + 1); y0 = min(y0, y); y1 = max(y1, y + 1)
            } }
            // Room to turn in.
            let r = 0.21 * Double(max(x1 - x0, y1 - y0)) + 3, w = Double(x1 - x0) + 2 * r, h = Double(y1 - y0) + 2 * r
            for j in 0...Self.cells { for i in 0...Self.cells { home.append((Double(x0) - r + w * Double(i) / Double(Self.cells), Double(y0) - r + h * Double(j) / Double(Self.cells))) } }
            now = home
        }

        func draw(_ art: Bitmap, at to: [P], turnedBy angle: Double, about t: Thing) -> Bitmap {
            let w = art.width, h = art.height, root = t.spread.root, back = root.inverse, c = cos(-angle), s = sin(-angle)
            // Where each corner takes its paint from.
            let from: [P] = angle == 0 ? home : home.map { p in
                let q = back((p.x - t.center.x, p.y - t.center.y)), r = root((c * q.x - s * q.y, s * q.x + c * q.y))
                return (t.center.x + r.x, t.center.y + r.y)
            }
            var out = Bitmap(width: w, height: h)
            // Shrinking skips paint unless several spots are averaged.
            let shrink = abs(Self.area(home) / max(Self.area(to), 1e-6)).squareRoot(), n = shrink > 2.2 ? 3 : (shrink > 1.25 ? 2 : 1)
            out.px.withUnsafeMutableBufferPointer { o in art.px.withUnsafeBufferPointer { px in
                @inline(__always) func at(_ i: Int, _ j: Int) -> SIMD4<Float> {
                    guard i >= 0, j >= 0, i < w, j < h else { return .zero }
                    let p = (j * w + i) * 4
                    return SIMD4(Float(px[p]), Float(px[p + 1]), Float(px[p + 2]), Float(px[p + 3]))
                }
                @inline(__always) func paint(_ x: Double, _ y: Double) -> SIMD4<Float> {
                    let fx = x - 0.5, fy = y - 0.5, ix = Int(fx.rounded(.down)), iy = Int(fy.rounded(.down)), tx = Float(fx - Double(ix)), ty = Float(fy - Double(iy))
                    let top = at(ix, iy) * (1 - tx) + at(ix + 1, iy) * tx, low = at(ix, iy + 1) * (1 - tx) + at(ix + 1, iy + 1) * tx
                    return top * (1 - ty) + low * ty
                }
                func triangle(_ i: Int, _ j: Int, _ l: Int) {
                    let p = to[i], q = to[j], r = to[l], u = from[i], v = from[j], m = from[l]
                    let area = (q.x - p.x) * (r.y - p.y) - (r.x - p.x) * (q.y - p.y)
                    guard abs(area) > 1e-6 else { return }
                    let x0 = max(0, Int((min(p.x, q.x, r.x) - 0.5).rounded(.down))), x1 = min(w - 1, Int(max(p.x, q.x, r.x) + 0.5))
                    let y0 = max(0, Int((min(p.y, q.y, r.y) - 0.5).rounded(.down))), y1 = min(h - 1, Int(max(p.y, q.y, r.y) + 0.5))
                    guard x0 <= x1, y0 <= y1 else { return }
                    let ex = (r.y - p.y) / area, ey = -(r.x - p.x) / area, gx = -(q.y - p.y) / area, gy = (q.x - p.x) / area
                    let ux = (v.x - u.x) * ex + (m.x - u.x) * gx, uy = (v.x - u.x) * ey + (m.x - u.x) * gy
                    let vx = (v.y - u.y) * ex + (m.y - u.y) * gx, vy = (v.y - u.y) * ey + (m.y - u.y) * gy
                    for y in y0...y1 {
                        for x in x0...x1 {
                            let cx = Double(x) + 0.5 - p.x, cy = Double(y) + 0.5 - p.y, e = cx * ex + cy * ey, g = cx * gx + cy * gy
                            guard e >= -1e-6, g >= -1e-6, e + g <= 1 + 1e-6 else { continue }
                            var sum = SIMD4<Float>.zero
                            for b in 0..<n { for a in 0..<n {
                                let sx = cx + (Double(a) + 0.5) / Double(n) - 0.5, sy = cy + (Double(b) + 0.5) / Double(n) - 0.5
                                sum += paint(u.x + sx * ux + sy * uy, u.y + sx * vx + sy * vy)
                            } }
                            sum /= Float(n * n)
                            guard sum.w > 0.3 else { continue }
                            let d = (y * w + x) * 4
                            for k in 0..<4 { o[d + k] = UInt8(min(255, max(0, sum[k].rounded()))) }
                        }
                    }
                }
                let row = Self.cells + 1
                for j in 0..<Self.cells { for i in 0..<Self.cells {
                    let a = j * row + i
                    triangle(a, a + 1, a + row + 1)
                    triangle(a, a + row + 1, a + row)
                } }
            } }
            return out
        }

        private static func area(_ p: [P]) -> Double {
            let row = cells + 1, c = [p[0], p[row - 1], p[row * row - 1], p[row * (row - 1)]]
            return (0..<4).reduce(0) { $0 + c[$1].x * c[($1 + 1) % 4].y - c[($1 + 1) % 4].x * c[$1].y } / 2
        }
    }
}

extension TileMap {
    /// Tells whether a drawing has been touched since it was made. The same for the same paint, on any day.
    var mark: Int {
        var h: UInt64 = 14_695_981_039_346_656_037
        func mix(_ b: UInt8) { h = (h ^ UInt64(b)) &* 1_099_511_628_211 }
        for (k, v) in sorted(by: { ($0.key.y, $0.key.x) < ($1.key.y, $1.key.x) }) {
            mix(UInt8(truncatingIfNeeded: k.x)); mix(UInt8(truncatingIfNeeded: k.y))
            v.withUnsafeBytes { for b in $0 { mix(b) } }
        }
        // Kept small enough for any reader of the project file.
        return Int(h >> 12)
    }
}

extension AnimLayer {
    /// Which drawings on the layer below still need details, going one way from a frame.
    struct CarryPlan: Equatable {
        struct Stop: Equatable { var drawing: UUID; var start: Int; var end: Int }
        /// The drawing the details were made on.
        var from: Stop
        var stops: [Stop]
        /// Details drawn by hand at the far end, met but not replaced.
        var meeting: UUID?
        var made: [Stop] { meeting == nil ? stops : Array(stops.dropLast()) }
    }

    /// `isMine` says whether a drawing on this layer was made by hand.
    func carryPlan(over base: AnimLayer, at frame: Int, forward: Bool, limit: Int?, isMine: (Exposure) -> Bool) -> CarryPlan? {
        guard let own = exposure(at: frame), let i = base.exposureIndex(at: frame) else { return nil }
        let here = base.exposures[i]
        var rest = forward ? Array(base.exposures[(i + 1)...]) : base.exposures[..<i].reversed()
        if let limit { rest = Array(rest.prefix(limit)) }
        // The next details drawn by hand stay, and everything before them leads up to them.
        let mine = forward ? exposures.first { $0.start >= here.end && $0.id != own.id && isMine($0) } : exposures.last { $0.end <= here.start && $0.id != own.id && isMine($0) }
        var plan = CarryPlan(from: .init(drawing: here.drawing, start: here.start, end: here.end), stops: [])
        for e in rest {
            var stop = CarryPlan.Stop(drawing: e.drawing, start: e.start, end: e.end)
            if let mine {
                let key = forward ? mine.start : mine.end - 1
                if e.contains(key) || (forward ? e.start > key : e.end <= key) {
                    if e.contains(key) {
                        // Details that start partway through a hold leave the first part to be filled.
                        if forward, key > e.start { stop.end = key; plan.stops.append(stop) }
                        if !forward, key < e.end - 1 { stop.start = key + 1; plan.stops.append(stop) }
                        plan.stops.append(.init(drawing: e.drawing, start: forward ? key : e.start, end: forward ? e.end : key + 1))
                        plan.meeting = mine.drawing
                    }
                    break
                }
            }
            plan.stops.append(stop)
        }
        return plan
    }

    /// Puts carried drawings in place of whatever was there, and ends the original's hold where the drawing below ends.
    mutating func place(_ made: [(drawing: UUID, start: Int, end: Int, mark: Int)], around from: CarryPlan.Stop, at frame: Int) {
        guard let own = exposure(at: frame) else { return }
        func clear(_ a: Int, _ b: Int) {
            guard a < b else { return }
            exposures = exposures.flatMap { e -> [Exposure] in
                guard e.start < b, e.end > a else { return [e] }
                var out: [Exposure] = []
                if e.start < a { var l = e; l.length = a - e.start; out.append(l) }
                if e.end > b { var r = e; if e.start < a { r.id = UUID() }; r.start = b; r.length = e.end - b; out.append(r) }
                return out
            }
        }
        if let first = made.map(\.start).min(), let last = made.map(\.end).max() {
            if first >= from.end { clear(from.end, max(last, own.end)) } else { clear(min(first, own.start), from.start) }
        }
        var marks = carried ?? [:]
        for m in made {
            clear(m.start, m.end)
            exposures.append(Exposure(drawing: m.drawing, start: m.start, length: m.end - m.start))
            marks[m.drawing.uuidString] = m.mark
        }
        exposures.sort { $0.start < $1.start }
        let used = Set(exposures.map(\.drawing.uuidString))
        marks = marks.filter { used.contains($0.key) }
        carried = marks.isEmpty ? nil : marks
    }
}
