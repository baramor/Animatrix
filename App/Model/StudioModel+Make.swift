import SwiftUI

/// Slower jobs that make new artwork from what's there: in-betweens, tracing, pictures and library assets.
extension StudioModel {
    /// Runs work off the main thread behind a progress note with a Cancel button.
    func work<T: Sendable>(_ title: String, _ job: @escaping @Sendable (@escaping @Sendable (Double) -> Void) async throws -> T, then: @escaping (T) -> Void) {
        guard busy == nil else { return }
        stop()
        finishSelection()
        finishPen()
        busy = Busy(title: title)
        workTask = Task { [weak self] in
            let task = Task.detached(priority: .userInitiated) {
                try await job { v in Task { @MainActor in self?.busy?.progress = v } }
            }
            do {
                let result = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
                guard let self, !Task.isCancelled else { return }
                busy = nil
                then(result)
            } catch is CancellationError {} catch { if !Task.isCancelled { self?.show(error.localizedDescription) } }
            // After a cancel, `busy` may already belong to the next job.
            if !Task.isCancelled { self?.busy = nil }
        }
    }

    func cancelWork() {
        workTask?.cancel()
        busy = nil
    }

    // MARK: In-betweens

    /// The two drawings in-betweens would go between.
    func inBetweenSource() -> (first: TileMap, second: TileMap, width: Int, height: Int, codec: LZ4Codec)? {
        guard inBetweenProblem == nil, let l = activeLayer, let i = l.exposureIndex(at: currentFrame) else { return nil }
        return (renderer.tiles[l.exposures[i].drawing] ?? [:], renderer.tiles[l.exposures[i + 1].drawing] ?? [:], document.width, document.height, renderer.codec)
    }

    /// Why in-betweens can't be made here, or nil if they can.
    var inBetweenProblem: String? {
        guard let l = activeLayer else { return "Pick a layer first." }
        if l.isVideo { return "A video already has every frame." }
        if l.isVector { return "Vector drawings don't need this: turn on Morph in the Shapes panel instead." }
        if document.isLocked(l) { return "“\(l.name)” is locked." }
        guard let i = l.exposureIndex(at: currentFrame) else { return "Move the playhead onto a drawing." }
        guard i + 1 < l.exposures.count else { return "This needs another drawing after this one." }
        let a = l.exposures[i].drawing, b = l.exposures[i + 1].drawing
        if a == b { return "The next drawing is the same as this one." }
        if renderer.isEmpty(a) || renderer.isEmpty(b) { return "One of the two drawings is empty." }
        return nil
    }

    /// `ready` saves working it out again when the preview already has.
    func makeInBetweens(_ count: Int, ease: Ease, inHold: Bool, guides: [InBetween.Guide] = [], ready: InBetween? = nil) {
        if let problem = inBetweenProblem { show(problem); return }
        guard let index = activeLayerIndex, let i = document.layers[index].exposureIndex(at: currentFrame), count > 0 else { return }
        finishSelection()
        let layer = activeLayerID, before = document.layers[index].exposures, length = newDrawingLength
        let first = renderer.tiles[before[i].drawing] ?? [:], second = renderer.tiles[before[i + 1].drawing] ?? [:]
        let (w, h, codec) = (document.width, document.height, renderer.codec)
        work("Drawing \(count) in-between\(count == 1 ? "" : "s")") { report in
            let a = Bitmap(first, width: w, height: h, codec: codec), b = Bitmap(second, width: w, height: h, codec: codec)
            report(0.1)
            guard let made = ready ?? InBetween(from: a, to: b, guides: guides, wide: true, isCancelled: { Task.isCancelled }) else { throw CancellationError() }
            guard made.pairCount > 0 else { return [TileMap]() }
            var out: [TileMap] = []
            for n in 1...count {
                try Task.checkCancellation()
                report(0.4 + 0.6 * Double(n) / Double(count))
                // Overshooting timing has nowhere to go past the second drawing.
                out.append(made.frame(min(max(ease.value(Double(n) / Double(count + 1)), 0), 1)).tiles(codec: codec))
            }
            return out
        } then: { [weak self] made in
            guard let self else { return }
            guard !made.isEmpty else { show("These drawings are too different to join. Add a drawing between them and try again."); return }
            guard let index = document.index(of: layer), document.layers[index].exposures == before else { show("The drawings changed, so nothing was added."); return }
            let ids = made.map { _ in UUID() }
            for (id, tiles) in zip(ids, made) { renderer.setTiles(tiles, for: id) }
            edit("In-Betweens") { $0.layers[index].insertBetweens(ids, after: i, inHold: inHold, length: length) }
            refreshThumbnails(Set(ids))
            show("Added \(made.count) in-between\(made.count == 1 ? "" : "s"). They're ordinary drawings, so touch them up as you like.")
        }
    }

    // MARK: Tracing

    /// The drawing under the playhead as pixels, ready for a preview.
    func tracingSource() -> (tiles: TileMap, width: Int, height: Int, codec: LZ4Codec)? {
        guard let e = activeExposure, !isVector, activeLayer?.isVideo != true, !renderer.isEmpty(e.drawing) else { return nil }
        return (renderer.tiles[e.drawing] ?? [:], document.width, document.height, renderer.codec)
    }

    /// Makes a vector copy of the layer and hides the painted one, which stays as it was.
    func trace(_ options: Tracer.Options, wholeLayer: Bool) {
        guard let index = activeLayerIndex, !isVector else { return }
        finishSelection()
        let source = document.layers[index]
        let shown = wholeLayer ? source.exposures : [activeExposure].compactMap { $0 }
        var seen = Set<UUID>()
        let jobs = shown.map(\.drawing).filter { seen.insert($0).inserted }.map { ($0, renderer.tiles[$0] ?? [:]) }
        guard !jobs.isEmpty else { show("There's nothing to trace here."); return }
        let (w, h, codec) = (document.width, document.height, renderer.codec)
        work(jobs.count == 1 ? "Tracing" : "Tracing \(jobs.count) drawings") { report in
            var out: [UUID: VectorArt] = [:]
            for (n, job) in jobs.enumerated() {
                try Task.checkCancellation()
                out[job.0] = Tracer.trace(Bitmap(job.1, width: w, height: h, codec: codec), options)
                report(Double(n + 1) / Double(jobs.count))
            }
            return out
        } then: { [weak self] art in
            guard let self, let index = document.index(of: source.id) else { return }
            var layer = AnimLayer(name: source.name + " traced")
            layer.kind = .vector
            (layer.opacity, layer.blend, layer.isClipped, layer.motion, layer.label) = (source.opacity, source.blend, source.isClipped, source.motion, source.label)
            if layer.motion != nil { for k in layer.motion!.keys.indices { layer.motion!.keys[k].id = UUID() } }
            var ids: [UUID: UUID] = [:]
            for d in art.keys { ids[d] = UUID() }
            layer.exposures = shown.map { Exposure(drawing: ids[$0.drawing]!, start: $0.start, length: $0.length) }
            edit("Trace Layer") { d in
                for (old, new) in ids { d.vectors[new] = art[old] }
                d.layers.insert(layer, at: index + 1)
                if wholeLayer { d.layers[index].isVisible = false }
            }
            refreshThumbnails(Set(ids.values))
            activate(layer.id)
            show(wholeLayer ? "Traced onto a new layer. The painted one is hidden underneath." : "Traced onto a new layer.")
        }
    }

    // MARK: Pictures

    /// Adds a picture as a painted layer, fitted to the page and held for the whole scene.
    func addPicture(_ image: CGImage, name: String) {
        let w = document.width, h = document.height
        var map = Bitmap(width: w, height: h)
        let k = min(1, Double(w) / Double(image.width), Double(h) / Double(image.height))
        let size = CGSize(width: Double(image.width) * k, height: Double(image.height) * k)
        let isDrawn: Bool = map.px.withUnsafeMutableBytes { p in
            guard let c = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: PixelImage.space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            c.interpolationQuality = .high
            c.draw(image, in: CGRect(x: (Double(w) - size.width) / 2, y: (Double(h) - size.height) / 2, width: size.width, height: size.height))
            return true
        }
        guard isDrawn else { show("There isn't enough memory for that picture."); return }
        finishSelection()
        finishPen()
        let id = UUID(), at = (activeLayerIndex ?? document.layers.count - 1) + 1
        renderer.setTiles(map.tiles(codec: renderer.codec), for: id)
        var layer = AnimLayer(name: name.isEmpty ? "Picture" : name)
        layer.exposures = [Exposure(drawing: id, start: 0, length: document.frameCount)]
        edit("Add Picture") { $0.layers.insert(layer, at: at) }
        refreshThumbnails([id])
        activate(layer.id)
    }

    func addPicture(data: Data?, name: String) {
        guard let image = data.flatMap({ UIImage(data: $0) }) else { show("That picture couldn't be read."); return }
        // Redrawing applies a photo's rotation, at no more than the page's size.
        let full = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        let k = min(1, CGFloat(document.width) / full.width, CGFloat(document.height) / full.height)
        let size = CGSize(width: max(1, (full.width * k).rounded()), height: max(1, (full.height * k).rounded())), format = UIGraphicsImageRendererFormat()
        format.scale = 1
        guard let flat = UIGraphicsImageRenderer(size: size, format: format).image(actions: { _ in image.draw(in: CGRect(origin: .zero, size: size)) }).cgImage else { return }
        addPicture(flat, name: name)
    }

    // MARK: Library

    /// Artwork kept on this iPad for use in any film.
    static let library = ProjectStore(root: URL.applicationSupportDirectory.appendingPathComponent("Library", isDirectory: true))

    func saveAsset(_ part: AnimDocument.AssetPart, name: String) {
        finishSelection()
        finishPen()
        if activeLayer?.isVideo == true { show("Videos can't go in the library."); return }
        guard let asset = document.asset(part, layer: activeLayerID, frame: currentFrame, name: name) else { show("There's nothing here to save."); return }
        var tiles: [UUID: TileMap] = [:]
        for d in asset.drawingIDs { if let t = renderer.tiles[d], !t.isEmpty { tiles[d] = t } }
        guard !tiles.isEmpty || asset.vectors.values.contains(where: { !$0.shapes.isEmpty }) else { show("There's nothing here to save."); return }
        let picture = renderer.image(asset, frame: 0).flatMap(Self.cropped)
        canvasChanged()
        do {
            try Self.library.save(asset, changed: tiles, vectors: asset.vectors, codecTag: renderer.codec.tag, thumbnail: picture)
            show("“\(name)” is in your library.")
        } catch { show("Could not save: \(error.localizedDescription)") }
    }

    /// Adds a saved asset above the active layer, starting at the playhead.
    func insertAsset(_ id: UUID) {
        do {
            finishSelection()
            finishPen()
            let loaded = try Self.library.load(id, codecTag: renderer.codec.tag)
            var (asset, ids) = loaded.document.renewed()
            let dx = (document.width - asset.width) / 2, dy = (document.height - asset.height) / 2
            asset.slide(dx: Double(dx), dy: Double(dy))
            // A single drawing is usually a prop or a background, so it stays for the rest of the scene.
            if asset.frameCount == 1 { for i in asset.layers.indices { asset.layers[i].holdLast(through: max(0, document.frameCount - 1 - currentFrame)) } }
            let isSameSize = asset.width == document.width && asset.height == document.height
            for (old, tiles) in loaded.tiles {
                guard let new = ids[old] else { continue }
                renderer.setTiles(isSameSize ? tiles : Bitmap(tiles, width: asset.width, height: asset.height, codec: renderer.codec)
                    .placed(width: document.width, height: document.height, dx: dx, dy: dy).tiles(codec: renderer.codec), for: new)
            }
            let index = activeLayerIndex ?? document.layers.count - 1, frame = currentFrame
            edit("Add from Library") { $0.insert(asset, above: index, at: frame) }
            refreshThumbnails(Set(ids.values))
            if let top = asset.layers.last { activate(top.id) }
        } catch { show(error.localizedDescription) }
    }

    /// A small PNG of just the painted part.
    private static func cropped(_ image: CGImage) -> Data? {
        let k = min(1, 600 / Double(max(image.width, image.height)))
        var map = Bitmap(width: max(1, Int(Double(image.width) * k)), height: max(1, Int(Double(image.height) * k)))
        let (w, h) = (map.width, map.height)
        map.px.withUnsafeMutableBytes { p in
            let c = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: PixelImage.space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            c?.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        var x0 = w, x1 = -1, y0 = h, y1 = -1
        for y in 0..<h { for x in 0..<w where map.px[(y * w + x) * 4 + 3] > 8 { x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y) } }
        guard x1 >= x0, let small = PixelImage.make(Data(map.px), width: w, height: h) else { return nil }
        let box = CGRect(x: x0, y: y0, width: x1 - x0 + 1, height: y1 - y0 + 1).insetBy(dx: -4, dy: -4).intersection(CGRect(x: 0, y: 0, width: w, height: h))
        return small.cropping(to: box).flatMap { UIImage(cgImage: $0).pngData() }
    }
}

struct Busy: Equatable {
    var title: String
    var progress = 0.0
}
