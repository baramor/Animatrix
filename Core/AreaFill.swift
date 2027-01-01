import Foundation

/// Finds closed areas between lines, even sketchy lines with small gaps, and the same area in other drawings.
struct AreaMap {
    typealias P = (x: Double, y: Double)

    /// What kind of place to fill: a color, or nothing when alpha is 0.
    struct Kind: Equatable, Sendable {
        var r = 0, g = 0, b = 0, a = 0
        var isEmpty: Bool { a < 64 }
        init(_ m: Bitmap, _ x: Int, _ y: Int) {
            let i = (y * m.width + x) * 4
            (r, g, b, a) = (Int(m.px[i]), Int(m.px[i + 1]), Int(m.px[i + 2]), Int(m.px[i + 3]))
        }
    }

    /// An area cut out of the page.
    struct Area: Equatable, Sendable {
        var x = 0, y = 0, w = 0, h = 0
        /// 255 inside, row by row.
        var mask: [UInt8] = []
        var size = 0
        /// It reaches around the edge of the page, as the background does.
        var isOpen = false

        func contains(_ px: Int, _ py: Int) -> Bool { px >= x && py >= y && px < x + w && py < y + h && mask[(py - y) * w + px - x] != 0 }

        /// The area laid out on a whole page.
        func page(_ width: Int, _ height: Int) -> [UInt8] {
            var out = [UInt8](repeating: 0, count: width * height)
            for j in 0..<h { out.replaceSubrange((y + j) * width + x..<(y + j) * width + x + w, with: mask[j * w..<(j + 1) * w]) }
            return out
        }
    }

    let width: Int, height: Int
    /// Places of the wanted kind.
    private let isFree: [Bool]
    private let alpha: [UInt8]
    private let kind: Kind
    private var cuts: [Cut] = []

    /// The page divided up as if gaps up to some width were closed.
    private struct Cut {
        var labels: [Int32]
        var sizes: [Int]
        var isOpen: [Bool]
        /// Closed areas joined by narrow places belong together: an arm and the body it grows from.
        var groups: [Int32]
    }

    /// `gap` is the widest break in a line, in pixels, that still counts as closed.
    init(_ m: Bitmap, kind: Kind, tolerance: Double, gap: Double) {
        (width, height, self.kind) = (m.width, m.height, kind)
        let n = width * height, limit = Int((min(max(tolerance, 0), 1) * 255).rounded())
        var free = [Bool](repeating: false, count: n), al = [UInt8](repeating: 0, count: n)
        m.px.withUnsafeBufferPointer { px in
            for i in 0..<n {
                let p = i * 4
                al[i] = px[p + 3]
                free[i] = abs(Int(px[p]) - kind.r) <= limit && abs(Int(px[p + 1]) - kind.g) <= limit && abs(Int(px[p + 2]) - kind.b) <= limit && abs(Int(px[p + 3]) - kind.a) <= limit
            }
        }
        (isFree, alpha) = (free, al)
        cuts.append(Self.divide(free, width, height, reach: 0, away: []))
        if gap >= 2 {
            let away = Self.distance(free, width, height)
            for part in [0.25, 0.5, 1.0] where gap * part >= 2 { cuts.append(Self.divide(free, width, height, reach: Int((gap * part / 2 * 3).rounded(.up)), away: away)) }
        }
    }

    /// Distance to the nearest line, in thirds of a pixel.
    private static func distance(_ free: [Bool], _ w: Int, _ h: Int) -> [UInt16] {
        var d = free.map { $0 ? UInt16(30000) : 0 }
        d.withUnsafeMutableBufferPointer { d in
            for y in 0..<h { for x in 0..<w where d[y * w + x] > 0 {
                let i = y * w + x
                var v = d[i]
                if x > 0 { v = min(v, d[i - 1] + 3) }
                if y > 0 {
                    v = min(v, d[i - w] + 3)
                    if x > 0 { v = min(v, d[i - w - 1] + 4) }
                    if x < w - 1 { v = min(v, d[i - w + 1] + 4) }
                }
                d[i] = v
            } }
            for y in stride(from: h - 1, through: 0, by: -1) { for x in stride(from: w - 1, through: 0, by: -1) where d[y * w + x] > 0 {
                let i = y * w + x
                var v = d[i]
                if x < w - 1 { v = min(v, d[i + 1] + 3) }
                if y < h - 1 {
                    v = min(v, d[i + w] + 3)
                    if x < w - 1 { v = min(v, d[i + w + 1] + 4) }
                    if x > 0 { v = min(v, d[i + w - 1] + 4) }
                }
                d[i] = v
            } }
        }
        return d
    }

    private static func divide(_ free: [Bool], _ w: Int, _ h: Int, reach: Int, away: [UInt16]) -> Cut {
        let n = w * h
        var labels = [Int32](repeating: -1, count: n), count: Int32 = 0, stack: [Int32] = []
        // Roomy places first. A ball too big for a gap can't roll through it.
        func flood(_ ok: (Int) -> Bool) {
            for s in 0..<n where labels[s] < 0 && ok(s) {
                labels[s] = count
                stack.append(Int32(s))
                while let top = stack.popLast() {
                    let i = Int(top), x = i % w
                    if x > 0, labels[i - 1] < 0, ok(i - 1) { labels[i - 1] = count; stack.append(top - 1) }
                    if x < w - 1, labels[i + 1] < 0, ok(i + 1) { labels[i + 1] = count; stack.append(top + 1) }
                    if i >= w, labels[i - w] < 0, ok(i - w) { labels[i - w] = count; stack.append(Int32(i - w)) }
                    if i < n - w, labels[i + w] < 0, ok(i + w) { labels[i + w] = count; stack.append(Int32(i + w)) }
                }
                count += 1
            }
        }
        if reach > 0 {
            flood { free[$0] && Int(away[$0]) > reach }
            // Then every area spreads back to the lines at the same speed, so neighbors meet inside the gap.
            var queue: [Int32] = (0..<n).filter { labels[$0] >= 0 }.map(Int32.init), at = 0
            while at < queue.count {
                let i = Int(queue[at]), x = i % w, l = labels[i]
                at += 1
                func go(_ j: Int) { if free[j], labels[j] < 0 { labels[j] = l; queue.append(Int32(j)) } }
                if x > 0 { go(i - 1) }
                if x < w - 1 { go(i + 1) }
                if i >= w { go(i - w) }
                if i < n - w { go(i + w) }
            }
        }
        flood { free[$0] }

        var sizes = [Int](repeating: 0, count: Int(count)), rim = sizes
        for l in labels where l >= 0 { sizes[Int(l)] += 1 }
        for x in 0..<w { for i in [x, (h - 1) * w + x] where labels[i] >= 0 { rim[Int(labels[i])] += 1 } }
        for y in 0..<h { for i in [y * w, y * w + w - 1] where labels[i] >= 0 { rim[Int(labels[i])] += 1 } }
        // A figure cut off by the page touches its edge too, but not for long.
        let isOpen = rim.map { Double($0) > 0.12 * Double(2 * (w + h)) }

        var parent = Array(0..<Int(count))
        func root(_ i: Int) -> Int { var i = i; while parent[i] != i { parent[i] = parent[parent[i]]; i = parent[i] }; return i }
        if reach > 0 {
            for i in 0..<n where labels[i] >= 0 {
                let a = Int(labels[i])
                if isOpen[a] { continue }
                for j in [i % w < w - 1 ? i + 1 : -1, i < n - w ? i + w : -1] where j >= 0 && labels[j] >= 0 && labels[j] != labels[i] && !isOpen[Int(labels[j])] { parent[root(a)] = root(Int(labels[j])) }
            }
        }
        return Cut(labels: labels, sizes: sizes, isOpen: isOpen, groups: (0..<Int(count)).map { Int32(root($0)) })
    }

    // MARK: Picking

    private func area(_ c: Cut, where isIn: (Int32) -> Bool, isOpen: Bool) -> Area? {
        let chosen = (0..<Int32(c.sizes.count)).map(isIn)
        var x0 = width, y0 = height, x1 = -1, y1 = -1, size = 0
        for y in 0..<height { for x in 0..<width {
            let l = c.labels[y * width + x]
            if l >= 0, chosen[Int(l)] { x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y); size += 1 }
        } }
        guard size > 0 else { return nil }
        var a = Area(x: x0, y: y0, w: x1 - x0 + 1, h: y1 - y0 + 1, size: size, isOpen: isOpen)
        a.mask = [UInt8](repeating: 0, count: a.w * a.h)
        for y in 0..<a.h { for x in 0..<a.w {
            let l = c.labels[(y + y0) * width + x + x0]
            if l >= 0, chosen[Int(l)] { a.mask[y * a.w + x] = 255 }
        } }
        return a
    }

    /// The area around a spot. Gaps are only closed as far as it takes to keep the color in.
    func area(at x: Int, _ y: Int) -> Area? {
        guard x >= 0, y >= 0, x < width, y < height, isFree[y * width + x] else { return nil }
        for c in cuts {
            let l = Int(c.labels[y * width + x])
            if c.isOpen[l] { continue }
            let g = c.groups[l]
            return area(c, where: { c.groups[Int($0)] == g && !c.isOpen[Int($0)] }, isOpen: false)
        }
        let l = cuts[0].labels[y * width + x]
        return area(cuts[0], where: { $0 == l }, isOpen: true)
    }

    /// Whether color put here would get out through a gap.
    func escapes(_ x: Int, _ y: Int) -> Bool { let l = cuts[0].labels[y * width + x]; return l >= 0 && cuts[0].isOpen[Int(l)] }

    /// The area most like one from another drawing, and how alike they are, from 0 to 1.
    /// `bend` says where the spots of that drawing went, and is only asked for when simpler guesses fail.
    func match(_ old: Area, from ink: P?, bend: () -> ((P) -> P)?) -> (area: Area, likeness: Double)? {
        let step = max(1, Int((Double(old.size) / 3000).squareRoot()))
        var spots: [P] = [], middle: P = (0, 0)
        for y in stride(from: step / 2, to: old.h, by: step) { for x in stride(from: step / 2, to: old.w, by: step) where old.mask[y * old.w + x] != 0 {
            spots.append((Double(x + old.x) + 0.5, Double(y + old.y) + 0.5))
        } }
        if spots.isEmpty, let i = old.mask.firstIndex(where: { $0 != 0 }) { spots = [(Double(old.x + i % old.w) + 0.5, Double(old.y + i / old.w) + 0.5)] }
        guard !spots.isEmpty else { return nil }
        for s in spots { middle.x += s.x / Double(spots.count); middle.y += s.y / Double(spots.count) }
        let each = Double(old.size) / Double(spots.count)
        var best: (cut: Int, chosen: Set<Int32>, likeness: Double)?

        /// Tries the areas that lie where the old one would be.
        func look(_ move: (P) -> P, worth: Double) {
            let to = spots.map(move)
            for (n, c) in cuts.enumerated() {
                var hits: [Int32: Double] = [:]
                for p in to where p.x >= 0 && p.y >= 0 && p.x < Double(width) && p.y < Double(height) {
                    let l = c.labels[Int(p.y) * width + Int(p.x)]
                    if l >= 0, c.isOpen[Int(l)] == old.isOpen { hits[l, default: 0] += each }
                }
                func weigh(_ chosen: Set<Int32>) {
                    guard !chosen.isEmpty else { return }
                    let inside = chosen.reduce(0.0) { $0 + min(hits[$1] ?? 0, Double(c.sizes[Int($1)])) }, whole = chosen.reduce(0.0) { $0 + Double(c.sizes[Int($1)]) }
                    let like = inside / max(1, whole + Double(old.size) - inside) * worth
                    // Closing gaps further has to earn its keep.
                    if like > (best?.likeness ?? 0) + (n > (best?.cut ?? 0) ? 0.02 : 0) { best = (n, chosen, like) }
                }
                // Alone, with everything it is joined to, or several parts a line has come between.
                for l in hits.keys {
                    weigh([l])
                    if n > 0, !old.isOpen { let g = c.groups[Int(l)]; weigh(Set((0..<Int32(c.groups.count)).filter { c.groups[Int($0)] == g && !c.isOpen[Int($0)] })) }
                }
                weigh(Set(hits.filter { $0.value > 0.6 * Double(c.sizes[Int($0.key)]) }.keys))
            }
        }

        look({ $0 }, worth: 1)
        if let ink, (best?.likeness ?? 0) < 0.85, abs(ink.x) + abs(ink.y) > 1 { look({ ($0.x + ink.x, $0.y + ink.y) }, worth: 1) }
        if (best?.likeness ?? 0) < 0.8, let b = bend() { look(b, worth: 1) }
        if (best?.likeness ?? 0) < 0.6, !old.isOpen {
            // Something the same size and shape, not too far off.
            let limit = 0.12 * Double(max(width, height)) + 1.5 * (Double(old.size) / .pi).squareRoot()
            for c in cuts {
                var sum = [(x: Double, y: Double)](repeating: (0, 0), count: c.sizes.count)
                for y in 0..<height { for x in 0..<width { let l = c.labels[y * width + x]; if l >= 0 { sum[Int(l)].x += Double(x); sum[Int(l)].y += Double(y) } } }
                for l in c.sizes.indices where !c.isOpen[l] && c.sizes[l] * 2 > old.size && c.sizes[l] < old.size * 2 {
                    let dx = sum[l].x / Double(c.sizes[l]) + 0.5 - middle.x, dy = sum[l].y / Double(c.sizes[l]) + 0.5 - middle.y, far = hypot(dx, dy) / limit
                    if far < 1 { look({ ($0.x + dx, $0.y + dy) }, worth: 0.95 - 0.35 * far) }
                }
            }
        }
        guard let best, let a = area(cuts[best.cut], where: { best.chosen.contains($0) }, isOpen: old.isOpen) else { return nil }
        return (a, best.likeness)
    }

    /// Spreads an area a little way under the lines around it, but never out the other side.
    func tucked(_ a: Area, by steps: Int) -> Area {
        let x0 = max(0, a.x - steps), y0 = max(0, a.y - steps), x1 = min(width, a.x + a.w + steps), y1 = min(height, a.y + a.h + steps)
        var out = Area(x: x0, y: y0, w: x1 - x0, h: y1 - y0, size: a.size, isOpen: a.isOpen)
        out.mask = [UInt8](repeating: 0, count: out.w * out.h)
        var edge: [Int] = []
        for j in 0..<a.h { for i in 0..<a.w where a.mask[j * a.w + i] != 0 {
            let at = (j + a.y - y0) * out.w + i + a.x - x0
            out.mask[at] = 255
            edge.append(at)
        } }
        for s in 0..<steps {
            var next: [Int] = []
            for at in edge {
                let x = at % out.w, y = at / out.w, here = Int(alpha[(y + y0) * width + x + x0])
                for (dx, dy) in s % 2 == 0 ? [(1, 0), (-1, 0), (0, 1), (0, -1)] : [(1, 0), (-1, 0), (0, 1), (0, -1), (1, 1), (1, -1), (-1, 1), (-1, -1)] {
                    let i = x + dx, j = y + dy
                    guard i >= 0, j >= 0, i < out.w, j < out.h, out.mask[j * out.w + i] == 0 else { continue }
                    let p = (j + y0) * width + i + x0
                    // Past the middle of a line it gets thinner again, and that side belongs to someone else.
                    guard !isFree[p], !kind.isEmpty || Int(alpha[p]) >= here - 24 else { continue }
                    out.mask[j * out.w + i] = 255
                    out.size += 1
                    next.append(j * out.w + i)
                }
            }
            edge = next
        }
        return out
    }

    /// The middle of everything drawn.
    static func middle(_ m: Bitmap) -> P? {
        var x = 0.0, y = 0.0, n = 0.0
        for j in stride(from: 0, to: m.height, by: 3) { for i in stride(from: 0, to: m.width, by: 3) where m.px[(j * m.width + i) * 4 + 3] > 64 { x += Double(i); y += Double(j); n += 1 } }
        return n > 0 ? (x / n, y / n) : nil
    }
}

/// Finds one area again in drawing after drawing.
enum AreaFollow {
    /// `drawings` are in order, moving away from the first. Gives the area in each, or nil where nothing matches.
    static func run(_ first: AreaMap.Area, in home: Bitmap, kind: AreaMap.Kind, tolerance: Double, gap: Double, tuck: Int, count: Int,
                    load: (Int) -> Bitmap, made: (Int, AreaMap.Area?) -> Void, isCancelled: () -> Bool = { false }) {
        var last = first, before = home
        for i in 0..<count {
            if isCancelled() { return }
            let now = load(i), map = AreaMap(now, kind: kind, tolerance: tolerance, gap: gap)
            var ink: AreaMap.P?
            if let a = AreaMap.middle(before), let b = AreaMap.middle(now) { ink = (b.x - a.x, b.y - a.y) }
            let found = map.match(last, from: ink) {
                InBetween(from: before, to: now, isCancelled: isCancelled).flatMap { b in b.pairCount > 0 ? { b.moved($0) } : nil }
            }
            guard let found, found.likeness > 0.4 else { made(i, nil); continue }
            made(i, map.tucked(found.area, by: tuck))
            last = found.area
            before = now
        }
    }
}

// MARK: Colors under the lines

extension AnimDocument {
    /// The layer holding the colors for a layer of lines.
    func colorLayer(for lines: UUID) -> Int? { layers.firstIndex { $0.colors == lines } }

    /// Color layers keep the timing, motion and bones of the lines they belong to.
    /// `before` is the film as it was, to tell which of the two was changed.
    mutating func matchColors(from before: AnimDocument) {
        for i in layers.indices {
            guard let id = layers[i].colors else { continue }
            guard let n = index(of: id), n != i else { layers[i].colors = nil; continue }
            let lines = layers[n], old = before.index(of: layers[i].id).map { before.layers[$0] }, oldLines = before.index(of: id).map { before.layers[$0] }
            if let old, let oldLines, old == layers[i], oldLines == lines { continue }
            var mine: [UUID: UUID] = [:]
            func pair(_ lines: AnimLayer, _ colors: [Exposure]) {
                for e in lines.exposures where mine[e.drawing] == nil { if let c = colors.first(where: { $0.start >= e.start && $0.start < e.end }) { mine[e.drawing] = c.drawing } }
            }
            // Pairs from before hold as long as both are still there.
            let present = Set(layers[i].exposures.map(\.drawing))
            if let old, let oldLines { pair(oldLines, old.exposures.filter { present.contains($0.drawing) }) }
            let known = Set(old?.exposures.map(\.drawing) ?? [])
            pair(lines, layers[i].exposures.filter { !known.contains($0.drawing) })
            var spare = layers[i].exposures
            var next = lines.exposures.compactMap { e -> Exposure? in
                guard let d = mine[e.drawing] else { return nil }
                let id = spare.firstIndex { $0.drawing == d }.map { spare.remove(at: $0).id } ?? UUID()
                return Exposure(id: id, drawing: d, start: e.start, length: e.length)
            }
            // Color painted where there are no lines stays, as long as there's room.
            let used = Set(mine.values)
            for s in spare where !used.contains(s.drawing) && !next.contains(where: { $0.start < s.end && s.start < $0.end }) { next.append(s) }
            layers[i].exposures = next.sorted { $0.start < $1.start }

            func plain(_ m: Motion?) -> Motion? { var m = m; for k in m?.keys.indices ?? 0..<0 { m!.keys[k].id = id }; return m }
            if plain(layers[i].motion) != plain(lines.motion) {
                // Moving either one moves both.
                let movedColors = old != nil && plain(old!.motion) != plain(layers[i].motion) && plain(oldLines?.motion) == plain(lines.motion)
                let (from, to) = movedColors ? (i, n) : (n, i)
                let ids = layers[to].motion?.keys.map(\.id) ?? []
                layers[to].motion = layers[from].motion
                for k in layers[to].motion?.keys.indices ?? 0..<0 { layers[to].motion!.keys[k].id = k < ids.count ? ids[k] : UUID() }
            }
            layers[i].rig = lines.rig
            layers[i].rigBones = lines.rigBones
            layers[i].weights = lines.weights
            // Grouping one brings the other.
            if layers[i].group != lines.group {
                if old != nil, old!.group != layers[i].group, oldLines?.group == lines.group { layers[n].group = layers[i].group } else { layers[i].group = lines.group }
            }
        }
    }
}
