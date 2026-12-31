#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

/// A whole drawing's pixels, premultiplied RGBA.
struct Bitmap {
    let width: Int
    let height: Int
    var px: [UInt8]

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
        px = [UInt8](repeating: 0, count: width * height * 4)
    }

    init(_ tiles: TileMap, width: Int, height: Int, codec: TileCodec) {
        self.init(width: width, height: height)
        for (key, packed) in tiles {
            let s = TileGrid.size(of: key, width: width, height: height)
            guard key.x >= 0, key.y >= 0, s.w > 0, s.h > 0, let raw = codec.unpack(packed, size: s.w * s.h * 4) else { continue }
            raw.withUnsafeBytes { from in
                px.withUnsafeMutableBytes { to in
                    for y in 0..<s.h {
                        let at = ((key.y * TileGrid.side + y) * width + key.x * TileGrid.side) * 4
                        to.baseAddress!.advanced(by: at).copyMemory(from: from.baseAddress!.advanced(by: y * s.w * 4), byteCount: s.w * 4)
                    }
                }
            }
        }
    }

    /// Cuts the picture into tiles, leaving out empty ones.
    func tiles(codec: TileCodec) -> TileMap {
        var out: TileMap = [:]
        for key in TileGrid.keys(in: CGRect(x: 0, y: 0, width: width, height: height), width: width, height: height) {
            let s = TileGrid.size(of: key, width: width, height: height)
            var raw = Data(count: s.w * s.h * 4)
            var isEmpty = true
            raw.withUnsafeMutableBytes { to in
                px.withUnsafeBytes { from in
                    for y in 0..<s.h {
                        let at = ((key.y * TileGrid.side + y) * width + key.x * TileGrid.side) * 4
                        if isEmpty { for i in 0..<s.w where from[at + i * 4 + 3] != 0 { isEmpty = false; break } }
                        to.baseAddress!.advanced(by: y * s.w * 4).copyMemory(from: from.baseAddress!.advanced(by: at), byteCount: s.w * 4)
                    }
                }
            }
            if !isEmpty, let packed = codec.pack(raw) { out[key] = packed }
        }
        return out
    }

    /// Averages blocks of pixels. `k` pixels become one.
    func shrunk(by k: Int) -> Bitmap {
        guard k > 1 else { return self }
        var out = Bitmap(width: (width + k - 1) / k, height: (height + k - 1) / k)
        px.withUnsafeBufferPointer { p in
            for y in 0..<out.height {
                for x in 0..<out.width {
                    var sum = (0, 0, 0, 0)
                    for j in y * k..<min(height, y * k + k) {
                        for i in x * k..<min(width, x * k + k) {
                            let at = (j * width + i) * 4
                            sum.0 += Int(p[at]); sum.1 += Int(p[at + 1]); sum.2 += Int(p[at + 2]); sum.3 += Int(p[at + 3])
                        }
                    }
                    let at = (y * out.width + x) * 4, n = k * k
                    out.px[at] = UInt8(sum.0 / n); out.px[at + 1] = UInt8(sum.1 / n); out.px[at + 2] = UInt8(sum.2 / n); out.px[at + 3] = UInt8(sum.3 / n)
                }
            }
        }
        return out
    }

    /// Averages each pixel with its neighbors up to `r` away.
    func blurred(_ r: Int) -> Bitmap {
        func pass(_ from: Bitmap, _ step: Int, _ length: Int, _ lines: Int, _ jump: Int) -> Bitmap {
            var out = from
            let n = 2 * r + 1
            from.px.withUnsafeBufferPointer { p in
                out.px.withUnsafeMutableBufferPointer { o in
                    for line in 0..<lines {
                        for c in 0..<4 {
                            let base = line * jump * 4 + c
                            var sum = 0
                            for i in 0..<min(r, length) { sum += Int(p[base + i * step * 4]) }
                            for i in 0..<length {
                                if i + r < length { sum += Int(p[base + (i + r) * step * 4]) }
                                if i - r - 1 >= 0 { sum -= Int(p[base + (i - r - 1) * step * 4]) }
                                o[base + i * step * 4] = UInt8(sum / n)
                            }
                        }
                    }
                }
            }
            return out
        }
        return pass(pass(self, 1, width, height, width), width, height, width, 1)
    }

    /// The same picture on a page of another size, moved by whole pixels.
    func placed(width w: Int, height h: Int, dx: Int, dy: Int) -> Bitmap {
        var out = Bitmap(width: w, height: h)
        let x0 = max(0, -dx), x1 = min(width, w - dx)
        guard x1 > x0 else { return out }
        for y in max(0, -dy)..<max(max(0, -dy), min(height, h - dy)) {
            let from = (y * width + x0) * 4, to = ((y + dy) * w + x0 + dx) * 4, n = (x1 - x0) * 4
            out.px.replaceSubrange(to..<to + n, with: px[from..<from + n])
        }
        return out
    }
}
