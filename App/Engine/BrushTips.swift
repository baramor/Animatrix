import CoreGraphics
import UIKit

/// Brush tips kept on this iPad, shared by every film.
enum BrushTips {
    private static var folder: URL { URL.applicationSupportDirectory.appendingPathComponent("BrushTips", isDirectory: true) }
    private static func file(_ name: String) -> URL { folder.appendingPathComponent(name + ".tip") }
    @MainActor private static var pictures: [String: UIImage] = [:]

    static func names() -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey])) ?? []
        func made(_ u: URL) -> Date { (try? u.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast }
        return BrushTip.builtIn + files.filter { $0.pathExtension == "tip" }.sorted { made($0) < made($1) }.map { $0.deletingPathExtension().lastPathComponent }
    }

    static func cover(_ name: String) -> [UInt8]? {
        if let b = BrushTip.builtIn(name) { return b }
        guard let d = try? Data(contentsOf: file(name)), d.count == BrushTip.side * BrushTip.side else { return nil }
        return [UInt8](d)
    }

    /// Makes a tip from a picture. Returns its name, or nil if there's nothing in the picture to use.
    static func add(_ image: CGImage) throws -> String? {
        let k = min(1, 1024 / Double(max(image.width, image.height)))
        let w = max(1, Int(Double(image.width) * k)), h = max(1, Int(Double(image.height) * k))
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let drawn: Bool = px.withUnsafeMutableBytes { p in
            guard let c = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: PixelImage.space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            c.interpolationQuality = .high
            c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn, let tip = BrushTip.make(rgba: px, width: w, height: h) else { return nil }
        let name = UUID().uuidString
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(tip).write(to: file(name), options: .atomic)
        return name
    }

    static func delete(_ name: String) { try? FileManager.default.removeItem(at: file(name)) }

    /// A white picture of the tip, for buttons.
    @MainActor static func picture(_ name: String) -> UIImage? {
        if let p = pictures[name] { return p }
        guard let c = cover(name) else { return nil }
        var rgba = Data(capacity: c.count * 4)
        for v in c { for _ in 0..<4 { rgba.append(v) } }
        guard let i = PixelImage.make(rgba, width: BrushTip.side, height: BrushTip.side) else { return nil }
        let p = UIImage(cgImage: i)
        pictures[name] = p
        return p
    }
}
