import SwiftUI
import UIKit

/// What was last copied, shared by every film and scene.
@MainActor
@Observable
final class Clipboard {
    static let shared = Clipboard()

    enum Content {
        /// Pixels, where they were, how they had been moved, and the drawing they came from.
        case pixels(Data, CGRect, CGAffineTransform, from: UUID?)
        case shapes([VShape], from: UUID?)
    }
    private(set) var content: Content?
    @ObservationIgnored private var stamp = -1

    /// Other apps can paste it too, as a picture.
    func set(_ new: Content, picture: Data?) {
        content = new
        if let picture { UIPasteboard.general.setData(picture, forPasteboardType: "public.png") }
        stamp = UIPasteboard.general.changeCount
    }

    var canPaste: Bool { content != nil || UIPasteboard.general.hasImages }
    /// A picture copied in another app since.
    var outside: UIImage? {
        guard content == nil || UIPasteboard.general.changeCount != stamp, UIPasteboard.general.hasImages else { return nil }
        return UIPasteboard.general.image
    }
}

extension StudioModel {
    var canCopy: Bool { selection != nil || !selectedShapes.isEmpty || activeExposure != nil }

    /// Copies what is selected, or the whole drawing if nothing is.
    @discardableResult
    func copySelection(quietly: Bool = false) -> Bool {
        if isVector {
            finishText()
            guard let art = activeArt, let e = activeExposure else { return false }
            let picked = art.shapes.filter { selectedShapes.isEmpty || selectedShapes.contains($0.id) }
            guard !picked.isEmpty else { return false }
            let made = VectorRaster.pixels(VectorArt(shapes: picked), matrix: .identity, width: document.width, height: document.height)
            let picture = made.flatMap { PixelImage.make($0.data, width: Int($0.rect.width), height: Int($0.rect.height)) }
            Clipboard.shared.set(.shapes(picked, from: e.drawing), picture: picture.flatMap { UIImage(cgImage: $0).pngData() })
            if !quietly { show(picked.count == 1 ? "Shape copied." : "\(picked.count) shapes copied.") }
            return true
        }
        let isWhole = selection == nil
        if isWhole { selectAll() }
        guard let s = selection, let px = renderer.liftedPixels(s.bounds) else { return false }
        Clipboard.shared.set(.pixels(px, s.bounds, s.transform, from: s.drawing), picture: Self.picture(px, s))
        if isWhole { cancelSelection() }
        if !quietly { show(isWhole ? "Whole drawing copied." : "Copied.") }
        return true
    }

    /// The selection as it looks after being moved, scaled and turned.
    private static func picture(_ px: Data, _ s: Selection) -> Data? {
        guard let image = PixelImage.make(px, width: Int(s.bounds.width), height: Int(s.bounds.height)) else { return nil }
        let box = s.bounds.applying(s.transform)
        guard box.width >= 1, box.height >= 1, box.width < 8200, box.height < 8200 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: box.size, format: format).pngData { c in
            c.cgContext.translateBy(x: -box.minX, y: -box.minY)
            c.cgContext.concatenate(s.transform)
            UIImage(cgImage: image).draw(in: s.bounds)
        }
    }

    func cutSelection() {
        let hadSelection = selection != nil || !selectedShapes.isEmpty
        guard copySelection(quietly: true) else { return }
        // Pasting something cut puts it back in the same place.
        switch Clipboard.shared.content {
        case .pixels(let px, let r, let t, _): Clipboard.shared.set(.pixels(px, r, t, from: nil), picture: selection.flatMap { Self.picture(px, $0) })
        case .shapes(let s, _): Clipboard.shared.set(.shapes(s, from: nil), picture: nil)
        case nil: return
        }
        if isVector {
            if !hadSelection { selectedShapes = Set(activeArt?.shapes.map(\.id) ?? []) }
            deleteSelectedShapes()
        } else {
            if !hadSelection { selectAll() }
            deleteSelection()
        }
    }

    /// Leaves the selection where it is and picks up another one just like it.
    func duplicateSelection() {
        guard let s = selection, let px = renderer.liftedPixels(s.bounds) else { return }
        finishSelection()
        hold(px, s.bounds, s.transform, isShifted: true)
    }

    func paste() {
        stop()
        finishSelection()
        finishPen()
        guard canPaint() else { return }
        if isMasking { show("Leave the mask to paste."); return }
        if let image = Clipboard.shared.outside {
            if isVector { show("That's a picture, so it needs a painted layer."); return }
            pastePicture(image)
            return
        }
        switch Clipboard.shared.content {
        case nil: show("Nothing to paste yet. Circle something with the lasso and copy it.")
        case .shapes(let shapes, let from):
            if isVector { pasteShapes(shapes, isShifted: from != nil && from == activeExposure?.drawing); return }
            guard let p = VectorRaster.pixels(VectorArt(shapes: shapes), matrix: .identity, width: document.width, height: document.height) else { return }
            hold(p.data, p.rect, .identity, isShifted: false)
        case .pixels(let px, let r, let t, let from):
            if isVector { show("That was painted, so it needs a painted layer."); return }
            hold(px, r, t, isShifted: from != nil && from == activeExposure?.drawing)
        }
    }

    private func pasteShapes(_ shapes: [VShape], isShifted: Bool) {
        guard !leaveMorph() else { return }
        let by = isShifted ? shiftSize : 0
        let made = shapes.map { s -> VShape in
            var c = s.transformed(Affine(tx: by, ty: by))
            c.id = UUID()
            return c
        }
        editArt("Paste") { $0.shapes += made }
        tool = .points
        selectedNode = nil
        selectedShapes = Set(made.map(\.id))
    }

    /// A copy lands a little to the side of the original, so both can be seen.
    private var shiftSize: Double { (Double(max(document.width, document.height)) / 60).rounded() }

    private func pastePicture(_ image: UIImage) {
        let W = Double(document.width), H = Double(document.height), w = Double(image.size.width * image.scale), h = Double(image.size.height * image.scale)
        guard w >= 1, h >= 1 else { return }
        let k = min(1, W / w, H / h), tw = max(1, (w * k).rounded(.down)), th = max(1, (h * k).rounded(.down))
        guard let px = Self.pixels(image, Int(tw), Int(th)) else { return }
        hold(px, CGRect(x: ((W - tw) / 2).rounded(.down), y: ((H - th) / 2).rounded(.down), width: tw, height: th), .identity, isShifted: false)
    }

    private static func pixels(_ image: UIImage, _ w: Int, _ h: Int) -> Data? {
        var data = Data(count: w * h * 4)
        let isDrawn = data.withUnsafeMutableBytes { p -> Bool in
            guard let c = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: PixelImage.space,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            c.interpolationQuality = .high
            c.translateBy(x: 0, y: CGFloat(h))
            c.scaleBy(x: 1, y: -1)
            UIGraphicsPushContext(c)
            image.draw(in: CGRect(x: 0, y: 0, width: w, height: h))
            UIGraphicsPopContext()
            return true
        }
        return isDrawn ? data : nil
    }

    /// Floats pixels over the drawing with the lasso's handles around them.
    private func hold(_ px: Data, _ rect: CGRect, _ transform: CGAffineTransform, isShifted: Bool) {
        let W = CGFloat(document.width), H = CGFloat(document.height)
        // Something from a bigger film is shrunk to fit this one.
        if rect.width > W || rect.height > H {
            guard let image = PixelImage.make(px, width: Int(rect.width), height: Int(rect.height)) else { return }
            pastePicture(UIImage(cgImage: image))
            return
        }
        let at = CGRect(x: min(max(0, rect.minX), W - rect.width), y: min(max(0, rect.minY), H - rect.height), width: rect.width, height: rect.height)
        let old = activeExposure?.drawing, by = isShifted ? shiftSize : 0
        tool = .lasso
        guard renderer.float(px, at: at, over: old) else { show("There isn't enough memory to paste that."); return }
        selection = Selection(drawing: old ?? UUID(), layer: activeLayerID, bounds: at,
                              transform: transform.concatenating(CGAffineTransform(translationX: by, y: by)), isPasted: true, isNew: old == nil)
        transformSelection { _ in }
    }

    /// Makes something pasted part of the drawing.
    func putDown(_ s: Selection) {
        let before = document
        var after = document
        guard let i = document.index(of: s.layer) else { renderer.cancelTransform(); canvasChanged(); return }
        if s.isNew { after.layers[i].addDrawing(s.drawing, at: currentFrame, length: newDrawingLength) }
        guard let patch = renderer.commitTransform(s.transform, to: s.drawing) else { canvasChanged(); return }
        record("Paste", before: before, after: after, patches: [patch])
    }
}
