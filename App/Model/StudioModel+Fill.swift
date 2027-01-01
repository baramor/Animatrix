import SwiftUI

/// Filling the same area in one drawing or many, past small gaps, over or under the lines.
extension StudioModel {
    enum FillScope: String, CaseIterable, Codable, Identifiable {
        case one, later, all
        var id: String { rawValue }
        var title: String {
            switch self {
            case .one: return "This Drawing"
            case .later: return "This and Later"
            case .all: return "All Drawings"
            }
        }
    }

    enum GapSize: Int, CaseIterable, Codable, Identifiable {
        case off = 0, small = 10, medium = 24, large = 50
        var id: Int { rawValue }
        var title: String {
            switch self {
            case .off: return "Off"
            case .small: return "Small"
            case .medium: return "Medium"
            case .large: return "Large"
            }
        }
    }

    func fill(at p: CGPoint) {
        guard canPaint(), let layer = activeLayer else { return }
        let x = Int(p.x.rounded(.down)), y = Int(p.y.rounded(.down))
        guard x >= 0, y >= 0, x < document.width, y < document.height else { return }
        let size = Double(max(document.width, document.height)) / 1920, gap = Double(fillGap.rawValue) * size
        // The lines can be on this layer, or on the one these colors belong to.
        let lines = layer.colors.flatMap { document.index(of: $0) }.map { document.layers[$0] } ?? layer
        guard !isMasking, let e = lines.exposures.first(where: { $0.contains(currentFrame) }), hasArt(e.drawing, lines) else {
            if layer.colors != nil { show("“\(lines.name)” has no lines on this frame to fill between."); return }
            fillPage(x, y, layer, gap: 0)
            return
        }
        let home = bitmap(e.drawing, lines)(), kind = AreaMap.Kind(home, x, y)
        // Color can only go under a spot that is see-through.
        let isUnder = layer.colors != nil || (fillsUnder && kind.isEmpty && !layer.alphaLock)
        if !isUnder && fillScope == .one { fillPage(x, y, layer, gap: gap); return }
        if layer.colors != nil && !kind.isEmpty { show("That spot is painted on “\(lines.name)”. Pick that layer to change its color."); return }
        if let c = document.colorLayer(for: lines.id), isUnder, document.isLocked(document.layers[c]) { show("“\(document.layers[c].name)” is locked."); return }

        let tuck = isUnder ? max(3, Int((5 * size).rounded())) : 1, tolerance = fillTolerance
        let map = AreaMap(home, kind: kind, tolerance: tolerance, gap: gap)
        guard let first = map.area(at: x, y) else { return }
        // Linked drawings are one drawing, so once is enough.
        var seen: Set<UUID> = [e.drawing]
        func fresh(_ all: [Exposure]) -> [Exposure] { all.filter { hasArt($0.drawing, lines) && seen.insert($0.drawing).inserted } }
        let later = fillScope == .one ? [] : fresh(lines.exposures.filter { $0.start > e.start })
        let earlier = fillScope == .all ? fresh(lines.exposures.filter { $0.start < e.start }.reversed()) : []
        let start = [(e, map.tucked(first, by: tuck))]
        if later.isEmpty && earlier.isEmpty { putFill(start, lost: [], lines, isUnder: isUnder); return }

        let trips = [later, earlier].map { way in (way, way.map { bitmap($0.drawing, lines) }) }, total = later.count + earlier.count
        work("Filling \(total + 1) drawings") { report in
            var out: [(Exposure, AreaMap.Area)] = [], lost: [Int] = [], done = 0
            for (way, load) in trips {
                AreaFollow.run(first, in: home, kind: kind, tolerance: tolerance, gap: gap, tuck: tuck, count: way.count, load: { load[$0]() }, made: { i, a in
                    if let a { out.append((way[i], a)) } else { lost.append(way[i].start) }
                    done += 1
                    report(Double(done) / Double(total))
                }, isCancelled: { Task.isCancelled })
                try Task.checkCancellation()
            }
            return Filled(areas: out, lost: lost)
        } then: { [weak self] made in
            guard let self else { return }
            guard let n = document.index(of: lines.id), document.layers[n].exposures == lines.exposures else { show("The layer changed, so nothing was filled."); return }
            putFill(start + made.areas, lost: made.lost.sorted(), lines, isUnder: isUnder)
        }
    }

    private struct Filled: @unchecked Sendable { var areas: [(Exposure, AreaMap.Area)]; var lost: [Int] }

    private func hasArt(_ d: UUID, _ l: AnimLayer) -> Bool { l.isVector ? document.vectors[d]?.shapes.isEmpty == false : !renderer.isEmpty(d) }

    /// Paints all the areas as one undo step.
    private func putFill(_ areas: [(Exposure, AreaMap.Area)], lost: [Int], _ lines: AnimLayer, isUnder: Bool) {
        let before = document
        var after = document, target: [UUID: UUID] = [:], isNewLayer = false
        if isUnder {
            guard let n = after.index(of: lines.id) else { return }
            if after.colorLayer(for: lines.id) == nil {
                var c = AnimLayer(name: lines.name + " colors")
                c.colors = lines.id
                c.isClipped = lines.isClipped
                after.layers.insert(c, at: n)
                isNewLayer = true
            }
            let i = after.colorLayer(for: lines.id)!
            for (e, _) in areas {
                if let old = after.layers[i].exposures.first(where: { $0.start >= e.start && $0.start < e.end }) { target[e.drawing] = old.drawing; continue }
                let id = UUID()
                target[e.drawing] = id
                after.layers[i].exposures.append(Exposure(drawing: id, start: e.start, length: e.length))
            }
            after.layers[i].exposures.sort { $0.start < $1.start }
        }
        let paint = Paint(color: color, opacity: 1, mode: !isUnder && lines.alphaLock ? .paintInsideAlpha : .paint)
        var patches: [PixelPatch] = []
        for (e, a) in areas {
            let box = CGRect(x: a.x, y: a.y, width: a.w, height: a.h)
            if let p = renderer.fill(mask: a.page(document.width, document.height), bounds: box, drawing: target[e.drawing] ?? e.drawing, paint: paint) { patches.append(p) }
        }
        if patches.isEmpty { canvasChanged(); if areas.count > 1 { show("They already have this color.") }; return }
        noteColor()
        record(areas.count > 1 ? "Fill Drawings" : "Fill", before: before, after: after, patches: patches)

        var notes: [String] = []
        if areas.count > 1 { notes.append("Filled \(areas.count) drawings.") }
        if !lost.isEmpty {
            let some = lost.prefix(5).map { String($0 + 1) }.joined(separator: ", ")
            notes.append("Nothing matched on frame\(lost.count == 1 ? "" : "s") \(some)\(lost.count > 5 ? " and \(lost.count - 5) more" : "").")
        }
        if isNewLayer && notes.isEmpty { notes.append("The color is on its own layer, under the lines.") }
        if !notes.isEmpty { show(notes.joined(separator: " ")) }
    }

    /// Fills straight onto the layer, looking at the whole page if asked to.
    private func fillPage(_ x: Int, _ y: Int, _ layer: AnimLayer, gap: Double) {
        var seen = document
        if !fillUsesAllLayers {
            var only = layer
            only.opacity = 1
            only.blend = .normal
            only.isClipped = false
            only.group = nil
            seen.layers = [only]
        }
        // Look at the page from inside the layer, so the fill lands where the lines appear.
        if !fillUsesAllLayers { seen.layers[0].motion = nil }
        let space = fillUsesAllLayers ? activeMatrix.inverted() : .identity
        let px = renderer.pixels(seen, frame: currentFrame, background: fillUsesAllLayers, space: space, restingRig: restingRig, effects: false)
        guard var area = FloodFill.mask(pixels: px, width: document.width, height: document.height, x: x, y: y, tolerance: fillTolerance, grow: 1) else { return }
        if gap > 0 {
            var page = Bitmap(width: document.width, height: document.height)
            page.px = px
            let map = AreaMap(page, kind: .init(page, x, y), tolerance: fillTolerance, gap: gap)
            // Only when closing gaps made a difference, so ordinary fills stay just as they were.
            if map.escapes(x, y), let a = map.area(at: x, y), !a.isOpen {
                let t = map.tucked(a, by: 1)
                area = (t.page(document.width, document.height), CGRect(x: t.x, y: t.y, width: t.w, height: t.h))
            }
        }
        let mode: Paint.Mode = layer.alphaLock && !isMasking ? .paintInsideAlpha : .paint
        paint("Fill") { renderer.fill(mask: area.mask, bounds: area.bounds, drawing: $0, paint: Paint(color: isMasking ? .white : color, opacity: 1, mode: mode)) }
    }
}
