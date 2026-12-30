#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

enum FloodFill {
    /// Finds the area around a point that matches its color.
    /// `pixels` is RGBA, 4 bytes per pixel. Returns 255 inside, 0 outside, plus the
    /// filled bounds, or nil if the point is off the canvas.
    /// `grow` pushes the edge outward so no pale fringe is left beside line art.
    static func mask(pixels: [UInt8], width w: Int, height h: Int, x: Int, y: Int, tolerance: Double, grow: Int) -> (mask: [UInt8], bounds: CGRect)? {
        guard x >= 0, y >= 0, x < w, y < h, pixels.count == w * h * 4 else { return nil }
        var mask = [UInt8](repeating: 0, count: w * h)
        let limit = Int((min(max(tolerance, 0), 1) * 255).rounded())
        var minX = x, maxX = x, minY = y, maxY = y

        pixels.withUnsafeBufferPointer { px in
            mask.withUnsafeMutableBufferPointer { out in
                let s = (y * w + x) * 4
                let sr = Int(px[s]), sg = Int(px[s + 1]), sb = Int(px[s + 2]), sa = Int(px[s + 3])
                func match(_ i: Int) -> Bool {
                    if out[i] != 0 { return false }
                    let p = i * 4
                    return abs(Int(px[p]) - sr) <= limit && abs(Int(px[p + 1]) - sg) <= limit
                        && abs(Int(px[p + 2]) - sb) <= limit && abs(Int(px[p + 3]) - sa) <= limit
                }
                var stack = [(x, y)]
                while let (cx, cy) = stack.popLast() {
                    let row = cy * w
                    guard match(row + cx) else { continue }
                    var left = cx, right = cx
                    while left > 0, match(row + left - 1) { left -= 1 }
                    while right < w - 1, match(row + right + 1) { right += 1 }
                    for i in left...right { out[row + i] = 255 }
                    minX = min(minX, left); maxX = max(maxX, right)
                    minY = min(minY, cy); maxY = max(maxY, cy)
                    for ny in [cy - 1, cy + 1] where ny >= 0 && ny < h {
                        var open = false
                        for i in left...right {
                            let m = match(ny * w + i)
                            if m && !open { stack.append((i, ny)) }
                            open = m
                        }
                    }
                }
            }
        }

        for _ in 0..<max(0, grow) {
            let source = mask
            minX = max(0, minX - 1); maxX = min(w - 1, maxX + 1)
            minY = max(0, minY - 1); maxY = min(h - 1, maxY + 1)
            for yy in minY...maxY {
                for xx in minX...maxX where source[yy * w + xx] == 0 {
                    let i = yy * w + xx
                    if (xx > 0 && source[i - 1] != 0) || (xx < w - 1 && source[i + 1] != 0)
                        || (yy > 0 && source[i - w] != 0) || (yy < h - 1 && source[i + w] != 0) { mask[i] = 255 }
                }
            }
        }
        return (mask, CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1))
    }
}
