import CoreGraphics
import Foundation

/// Paints vector artwork with Core Graphics. Artwork is redrawn at its final size and
/// position, so it stays sharp however much a layer is enlarged.
enum VectorRaster {
    static func path(_ s: VShape) -> CGPath {
        if let t = s.text {
            guard let m = s.textMatrix else { return CGMutablePath() }
            var turn = CGAffineTransform(m)
            return TextLayout.of(t).letters.copy(using: &turn) ?? CGMutablePath()
        }
        let p = CGMutablePath()
        guard let f = s.nodes.first else { return p }
        p.move(to: CGPoint(x: f.x, y: f.y))
        for i in 0..<s.segmentCount {
            let (a, b) = s.ends(i)
            p.addCurve(to: CGPoint(x: b.x, y: b.y), control1: CGPoint(x: a.x + a.outX, y: a.y + a.outY), control2: CGPoint(x: b.x + b.inX, y: b.y + b.inY))
        }
        if s.isClosed { p.closeSubpath() }
        return p
    }

    private static func color(_ c: RGBA) -> CGColor { CGColor(colorSpace: PixelImage.space, components: [c.r, c.g, c.b, c.a])! }

    /// Expects a context whose y axis already points down.
    static func draw(_ art: VectorArt, in c: CGContext, matrix: CGAffineTransform) {
        c.saveGState()
        defer { c.restoreGState() }
        c.concatenate(matrix)
        c.setLineCap(.round)
        c.setLineJoin(.round)
        let scale = max(hypot(matrix.a, matrix.b), hypot(matrix.c, matrix.d))
        for s in art.shapes where s.opacity > 0 && !s.nodes.isEmpty {
            let isGrouped = s.opacity < 1 && s.fill != nil && s.stroke != nil
            c.saveGState()
            c.setAlpha(s.opacity)
            if isGrouped { c.beginTransparencyLayer(auxiliaryInfo: nil) }
            let outline = path(s)
            if s.text != nil, let stroke = s.stroke, s.width > 0 {
                // Half of this hides behind the letters, so an outline never thins them.
                c.setStrokeColor(color(stroke))
                c.setLineWidth(s.width * 2)
                c.addPath(outline)
                c.strokePath()
            }
            if let fill = s.fill, s.nodes.count > 1 {
                c.addPath(outline)
                if outline.isEmpty { c.beginPath() } else if let end = fill.end, let g = CGGradient(colorsSpace: PixelImage.space, colors: [color(fill.color), color(end)] as CFArray, locations: [0, 1]) {
                    c.saveGState()
                    c.clip()
                    let b = outline.boundingBoxOfPath, r = fill.angle * .pi / 180
                    let dx = CGFloat(cos(r)) * b.width / 2, dy = CGFloat(sin(r)) * b.height / 2
                    c.drawLinearGradient(g, start: CGPoint(x: b.midX - dx, y: b.midY - dy), end: CGPoint(x: b.midX + dx, y: b.midY + dy),
                                         options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
                    c.restoreGState()
                } else {
                    c.setFillColor(color(fill.color))
                    c.fillPath()
                }
            }
            if let t = s.text, let m = s.textMatrix { TextLayout.of(t).drawEmoji(in: c, CGAffineTransform(m)) }
            if let stroke = s.stroke, s.width > 0, s.text == nil {
                if s.nodes.count > 1 && s.hasEvenWidth {
                    c.setStrokeColor(color(stroke))
                    c.setLineWidth(s.width * s.nodes[0].w)
                    c.addPath(outline)
                    c.strokePath()
                } else {
                    let pieces = s.strokePieces(scale: scale)
                    let p = CGMutablePath()
                    for q in pieces.quads {
                        p.addLines(between: q.map { CGPoint(x: $0.x, y: $0.y) })
                        p.closeSubpath()
                    }
                    for k in pieces.circles where k.w > 0.01 {
                        p.move(to: CGPoint(x: k.x + k.w, y: k.y))
                        p.addArc(center: CGPoint(x: k.x, y: k.y), radius: k.w, startAngle: 0, endAngle: 2 * .pi, clockwise: false)
                        p.closeSubpath()
                    }
                    c.setFillColor(color(stroke))
                    c.addPath(p)
                    c.fillPath(using: .winding)
                }
            }
            if isGrouped { c.endTransparencyLayer() }
            c.restoreGState()
        }
    }

    /// Only the part of the page that has paint, as RGBA pixels.
    static func pixels(_ art: VectorArt, matrix: CGAffineTransform, width: Int, height: Int) -> (rect: CGRect, data: Data)? {
        guard let box = art.bounds else { return nil }
        let r = box.applying(matrix).insetBy(dx: -2, dy: -2).integral.intersection(CGRect(x: 0, y: 0, width: width, height: height))
        guard !r.isNull, r.width >= 1, r.height >= 1 else { return nil }
        let w = Int(r.width), h = Int(r.height)
        var data = Data(count: w * h * 4)
        let isDrawn = data.withUnsafeMutableBytes { p -> Bool in
            guard let c = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: PixelImage.space,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            c.translateBy(x: -r.minX, y: CGFloat(h) + r.minY)
            c.scaleBy(x: 1, y: -1)
            draw(art, in: c, matrix: matrix)
            return true
        }
        return isDrawn ? (r, data) : nil
    }

    static func thumbnail(_ art: VectorArt, width: Int, height: Int, maxSide: Int) -> CGImage? {
        let s = Double(maxSide) / Double(max(width, height))
        let w = max(1, Int(Double(width) * s)), h = max(1, Int(Double(height) * s))
        // Thin lines would vanish this small, so give them a minimum.
        var art = art
        for i in art.shapes.indices { art.shapes[i].width = max(art.shapes[i].width, 1.4 / s) }
        guard let p = pixels(art, matrix: CGAffineTransform(scaleX: s, y: s), width: w, height: h),
              let part = PixelImage.make(p.data, width: Int(p.rect.width), height: Int(p.rect.height)),
              let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: PixelImage.space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        c.draw(part, in: CGRect(x: p.rect.minX, y: CGFloat(h) - p.rect.maxY, width: p.rect.width, height: p.rect.height))
        return c.makeImage()
    }
}
