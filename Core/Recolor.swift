import Foundation

/// A color with a name. Changing it changes every drawing that uses it.
struct LinkedColor: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var color: RGBA
}

enum Recolor {
    /// Swaps one paint color for another, soft edges and blends with neighboring paint included.
    /// Returns nil if the drawing doesn't use the color.
    static func apply(_ map: TileMap, width: Int, height: Int, codec: TileCodec, from: RGBA, to: RGBA) -> TileMap? {
        let table = shades(from)
        // Most drawings don't use a given color, so look before unpacking everything.
        guard map.contains(where: { key, packed in
            let s = TileGrid.size(of: key, width: width, height: height)
            guard key.x >= 0, key.y >= 0, s.w > 0, s.h > 0, let raw = codec.unpack(packed, size: s.w * s.h * 4) else { return false }
            return raw.withUnsafeBytes { p in
                for i in stride(from: 0, to: p.count, by: 4) where p[i + 3] > 40 && isSame(p[i], p[i + 1], p[i + 2], table[Int(p[i + 3])]) { return true }
                return false
            }
        }) else { return nil }
        var b = Bitmap(map, width: width, height: height, codec: codec)
        apply(&b, from: from, to: to, table)
        return b.tiles(codec: codec)
    }

    /// The color at every strength, as it is stored.
    private static func shades(_ c: RGBA) -> [SIMD3<Int32>] {
        func part(_ v: Double, _ a: Int) -> Int32 { Int32((v * Double(a)).rounded()) }
        return (0...255).map { a -> SIMD3<Int32> in SIMD3<Int32>(part(c.r, a), part(c.g, a), part(c.b, a)) }
    }
    @inline(__always)
    private static func isSame(_ r: UInt8, _ g: UInt8, _ b: UInt8, _ c: SIMD3<Int32>) -> Bool {
        abs(Int32(r) - c.x) <= 2 && abs(Int32(g) - c.y) <= 2 && abs(Int32(b) - c.z) <= 2
    }

    private static func apply(_ b: inout Bitmap, from: RGBA, to: RGBA, _ table: [SIMD3<Int32>]) {
        let w = b.width, h = b.height, x = SIMD3(from.r, from.g, from.b), shift = SIMD3(to.r, to.g, to.b) - x, new = shades(to)
        let source = b.px
        // 1 is the color itself, 2 is paint right beside it.
        var kind = [UInt8](repeating: 0, count: w * h)
        source.withUnsafeBufferPointer { p in
            for i in 0..<w * h where p[i * 4 + 3] > 0 && isSame(p[i * 4], p[i * 4 + 1], p[i * 4 + 2], table[Int(p[i * 4 + 3])]) { kind[i] = 1 }
            for y in 0..<h { for q in 0..<w where kind[y * w + q] == 1 && p[(y * w + q) * 4 + 3] > 40 {
                // Only the rim has neighbors to look at.
                if q > 0, q < w - 1, y > 0, y < h - 1, kind[y * w + q - 1] == 1, kind[y * w + q + 1] == 1, kind[(y - 1) * w + q] == 1, kind[(y + 1) * w + q] == 1 { continue }
                for j in max(0, y - 2)...min(h - 1, y + 2) { for i in max(0, q - 2)...min(w - 1, q + 2) where kind[j * w + i] == 0 && p[(j * w + i) * 4 + 3] > 0 { kind[j * w + i] = 2 } }
            } }
            func plain(_ i: Int) -> SIMD3<Double> { SIMD3(Double(p[i * 4]), Double(p[i * 4 + 1]), Double(p[i * 4 + 2])) / Double(max(1, p[i * 4 + 3])) }
            for y in 0..<h { for q in 0..<w {
                let at = y * w + q, a = p[at * 4 + 3]
                if kind[at] == 1 {
                    let c = new[Int(a)]
                    b.px[at * 4] = UInt8(clamping: c.x); b.px[at * 4 + 1] = UInt8(clamping: c.y); b.px[at * 4 + 2] = UInt8(clamping: c.z)
                } else if kind[at] == 2 {
                    // A blend of this color and whatever is on the other side. Find that, and how much of each.
                    let c = plain(at)
                    var far = x, most = 0.0
                    for j in max(0, y - 2)...min(h - 1, y + 2) { for i in max(0, q - 2)...min(w - 1, q + 2) where p[(j * w + i) * 4 + 3] > 24 {
                        let z = plain(j * w + i), d = ((z - x) * (z - x)).sum()
                        if d > most { most = d; far = z }
                    } }
                    guard most > 0.0004 else { continue }
                    let way = far - x, t = ((c - x) * way).sum() / most, off = c - x - way * t
                    guard t < 0.97, (off * off).sum() < 0.012 else { continue }
                    let share = min(max(1 - t, 0), 1) * Double(a)
                    for k in 0..<3 { b.px[at * 4 + k] = UInt8(min(Double(a), max(0, (Double(p[at * 4 + k]) + shift[k] * share).rounded()))) }
                }
            } }
        }
    }

    /// The same for a vector drawing. Strengths stay as they were.
    static func apply(_ art: VectorArt, from: RGBA, to: RGBA) -> VectorArt? {
        var out = art
        func swap(_ c: inout RGBA) { if abs(c.r - from.r) < 0.006, abs(c.g - from.g) < 0.006, abs(c.b - from.b) < 0.006 { (c.r, c.g, c.b) = (to.r, to.g, to.b) } }
        for i in out.shapes.indices {
            if out.shapes[i].stroke != nil { swap(&out.shapes[i].stroke!) }
            if out.shapes[i].fill != nil {
                swap(&out.shapes[i].fill!.color)
                if out.shapes[i].fill!.end != nil { swap(&out.shapes[i].fill!.end!) }
            }
        }
        return out == art ? nil : out
    }
}

extension AnimDocument {
    /// Points the film at new drawings, leaving the old ones for undo.
    mutating func replaceDrawings(_ ids: [UUID: UUID]) {
        for i in layers.indices {
            for j in layers[i].exposures.indices { if let n = ids[layers[i].exposures[j].drawing] { layers[i].exposures[j].drawing = n } }
            layers[i].mouths = layers[i].mouths?.mapValues { ids[$0] ?? $0 }
        }
    }
    /// Drawings whose colors can change: not masks, and not video.
    var coloredDrawings: Set<UUID> { Set(layers.filter { !$0.isVideo }.flatMap { $0.exposures.map(\.drawing) + Array(($0.mouths ?? [:]).values) }) }
}
