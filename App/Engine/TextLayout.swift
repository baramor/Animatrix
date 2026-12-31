import CoreText
import UIKit

/// Letters laid out in a box of their own, y pointing down.
final class TextLayout {
    let width: Double, height: Double
    let letters: CGPath
    /// Emoji are little pictures rather than outlines.
    private var emoji: [(font: CTFont, glyph: CGGlyph, at: CGPoint)] = []

    private static let lock = NSLock()
    private static var made: [VText: TextLayout] = [:]

    /// Drawings and exports ask from several threads.
    static func of(_ t: VText) -> TextLayout {
        var key = t
        (key.width, key.height) = (0, 0)
        lock.lock()
        defer { lock.unlock() }
        if let l = made[key] { return l }
        if made.count > 60 { made = [:] }
        let l = TextLayout(key)
        made[key] = l
        return l
    }

    /// The text with its box filled in.
    static func measured(_ t: VText) -> VText {
        var t = t
        let l = of(t)
        (t.width, t.height) = (l.width, l.height)
        return t
    }

    private init(_ t: VText) {
        let font = CTFontCreateWithName(t.font as CFString, CGFloat(t.size), nil)
        let up = Double(CTFontGetAscent(font)), down = Double(CTFontGetDescent(font)), step = (up + down + Double(CTFontGetLeading(font))) * t.leading
        let kern = t.tracking * t.size
        let marks: [NSAttributedString.Key: Any] = [NSAttributedString.Key(kCTFontAttributeName as String): font, NSAttributedString.Key(kCTKernAttributeName as String): kern]
        let lines = t.string.components(separatedBy: "\n").map { CTLineCreateWithAttributedString(NSAttributedString(string: $0, attributes: marks)) }
        // The last letter of a line has no gap after it.
        let widths = lines.map { max(0, CTLineGetTypographicBounds($0, nil, nil, nil) - (CTLineGetGlyphCount($0) > 0 ? kern : 0)) }
        width = max(1, widths.max() ?? 1)
        height = max(1, up + down + step * Double(lines.count - 1))
        let path = CGMutablePath()
        for (n, line) in lines.enumerated() {
            let left = t.align == .left ? 0 : (width - widths[n]) * (t.align == .center ? 0.5 : 1), base = up + step * Double(n)
            for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
                let count = CTRunGetGlyphCount(run)
                guard count > 0 else { continue }
                var glyphs = [CGGlyph](repeating: 0, count: count), places = [CGPoint](repeating: .zero, count: count)
                CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &glyphs)
                CTRunGetPositions(run, CFRange(location: 0, length: 0), &places)
                // Characters the font lacks come from another one.
                let look = CTRunGetAttributes(run) as NSDictionary
                let used = look[kCTFontAttributeName as String].map { $0 as! CTFont } ?? font
                let isColored = CTFontGetSymbolicTraits(used).contains(.traitColorGlyphs)
                for i in 0..<count {
                    let at = CGPoint(x: left + Double(places[i].x), y: base - Double(places[i].y))
                    if isColored { emoji.append((used, glyphs[i], at)); continue }
                    var turn = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: at.x, ty: at.y)
                    if let p = CTFontCreatePathForGlyph(used, glyphs[i], &turn) { path.addPath(p) }
                }
            }
        }
        letters = path
    }

    func drawEmoji(in c: CGContext, _ matrix: CGAffineTransform) {
        guard !emoji.isEmpty else { return }
        c.saveGState()
        c.concatenate(matrix)
        for e in emoji {
            c.saveGState()
            c.translateBy(x: e.at.x, y: e.at.y)
            c.scaleBy(x: 1, y: -1)
            c.textMatrix = .identity
            var glyph = e.glyph, spot = CGPoint.zero
            CTFontDrawGlyphs(e.font, &glyph, &spot, 1, c)
            c.restoreGState()
        }
        c.restoreGState()
    }

    var hasEmoji: Bool { !emoji.isEmpty }

    /// The letters as closed paths.
    var loops: [[VNode]] {
        var out: [[VNode]] = [], now: [VNode] = []
        func close() {
            // Most fonts end each outline where it began.
            if now.count > 1, let a = now.first, let b = now.last, hypot(a.x - b.x, a.y - b.y) < 1e-3 {
                now[0].inX = b.inX
                now[0].inY = b.inY
                now.removeLast()
            }
            if now.count > 1 { out.append(now) }
            now = []
        }
        func curve(_ p1: CGPoint, _ p2: CGPoint, _ p3: CGPoint) {
            guard let last = now.indices.last else { return }
            now[last].outX = Double(p1.x) - now[last].x
            now[last].outY = Double(p1.y) - now[last].y
            now.append(VNode(x: Double(p3.x), y: Double(p3.y), inX: Double(p2.x - p3.x), inY: Double(p2.y - p3.y), isCorner: true))
        }
        letters.applyWithBlock { e in
            let p = e.pointee.points
            switch e.pointee.type {
            case .moveToPoint:
                close()
                now = [VNode(x: Double(p[0].x), y: Double(p[0].y), isCorner: true)]
            case .addLineToPoint: now.append(VNode(x: Double(p[0].x), y: Double(p[0].y), isCorner: true))
            case .addQuadCurveToPoint:
                guard let a = now.last else { return }
                let q = p[0], b = p[1]
                curve(CGPoint(x: a.x + (Double(q.x) - a.x) * 2 / 3, y: a.y + (Double(q.y) - a.y) * 2 / 3),
                      CGPoint(x: b.x + (q.x - b.x) * 2 / 3, y: b.y + (q.y - b.y) * 2 / 3), b)
            case .addCurveToPoint: curve(p[0], p[1], p[2])
            case .closeSubpath: close()
            @unknown default: break
            }
        }
        close()
        return out
    }
}
