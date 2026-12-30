import UIKit

/// A printable storyboard, six scenes to a page.
@MainActor
enum StoryboardPDF {
    static func write(_ film: Film, picture: (UUID) -> UIImage?) throws -> URL {
        let page = CGRect(x: 0, y: 0, width: 792, height: 612), margin: CGFloat = 36, gap: CGFloat = 18
        let w = (page.width - margin * 2 - gap * 2) / 3, h = (page.height - margin * 2 - 26 - gap) / 2, frame = CGSize(width: w, height: w * 9 / 16)
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " -_"))
        let clean = String(film.name.unicodeScalars.filter { allowed.contains($0) }.map(Character.init)).trimmingCharacters(in: .whitespaces)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Board-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("\(clean.isEmpty ? "Film" : clean) storyboard.pdf")
        let fps = Double(film.fps), pages = (film.scenes.count + 5) / 6

        func text(_ s: String, _ r: CGRect, _ size: CGFloat, bold: Bool = false, gray: Bool = false, right: Bool = false) {
            let style = NSMutableParagraphStyle()
            style.alignment = right ? .right : .natural
            (s as NSString).draw(with: r, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                 attributes: [.font: UIFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular), .foregroundColor: gray ? UIColor.darkGray : UIColor.black, .paragraphStyle: style], context: nil)
        }
        try UIGraphicsPDFRenderer(bounds: page).writePDF(to: url) { pdf in
            for (i, s) in film.scenes.enumerated() {
                let spot = i % 6
                if spot == 0 {
                    pdf.beginPage()
                    text(film.name, CGRect(x: margin, y: margin - 8, width: 500, height: 20), 14, bold: true)
                    text(String(format: "%d of %d, %.1f s", i / 6 + 1, pages, Double(FilmPlan(film).total) / fps), CGRect(x: page.width - margin - 200, y: margin - 6, width: 200, height: 16), 10, gray: true, right: true)
                }
                let x = margin + CGFloat(spot % 3) * (w + gap), y = margin + 26 + CGFloat(spot / 3) * (h + gap)
                let box = CGRect(origin: CGPoint(x: x, y: y), size: frame)
                if let p = picture(s.id) {
                    let k = min(box.width / p.size.width, box.height / p.size.height), size = CGSize(width: p.size.width * k, height: p.size.height * k)
                    p.draw(in: CGRect(x: box.midX - size.width / 2, y: box.midY - size.height / 2, width: size.width, height: size.height))
                }
                UIColor.black.setStroke()
                let edge = UIBezierPath(rect: box)
                edge.lineWidth = 0.75
                edge.stroke()
                var line = box.maxY + 5
                text("\(i + 1). \(s.name)", CGRect(x: x, y: line, width: w - 50, height: 13), 10, bold: true)
                text(String(format: "%.1f s", Double(s.playedFrames) / fps), CGRect(x: x + w - 48, y: line, width: 48, height: 13), 9, gray: true, right: true)
                line += 15
                let blocks = [s.action, s.dialogue.isEmpty ? "" : "“\(s.dialogue)”", s.notes, s.change.map { "Then: \($0.kind.title.lowercased())" } ?? ""].filter { !$0.isEmpty }
                text(blocks.joined(separator: "\n"), CGRect(x: x, y: line, width: w, height: y + h - line), 9)
            }
        }
        return url
    }
}
