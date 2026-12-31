import SwiftUI

/// The film's other scenes, for a change that reaches all of them.
struct OtherScenes {
    var count: Int
    /// Saves everything and keeps a version to go back to. False if that failed.
    var prepare: () -> Bool
    /// Changes a color in every other scene and returns how many drawings changed. Runs in the background.
    var recolor: @Sendable (LinkedColor, RGBA, [LinkedColor], @escaping (Double) -> Void) throws -> Int
    var finished: () -> Void
}

/// Named colors that can be changed everywhere they were used.
extension StudioModel {
    var palette: [LinkedColor] { document.palette ?? [] }

    func addLinkedColor(_ name: String) {
        let name = name.trimmingCharacters(in: .whitespaces)
        let color = LinkedColor(name: name.isEmpty ? "Color \(palette.count + 1)" : name, color: color)
        edit("Add Film Color") { $0.palette = ($0.palette ?? []) + [color] }
    }
    func renameLinkedColor(_ id: UUID, _ name: String) {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        edit("Rename Film Color") { if let i = $0.palette?.firstIndex(where: { $0.id == id }) { $0.palette![i].name = name } }
    }
    func removeLinkedColor(_ id: UUID) {
        edit("Remove Film Color") { $0.palette?.removeAll { $0.id == id }; if $0.palette?.isEmpty ?? false { $0.palette = nil } }
    }

    /// Changes a color in every drawing that uses it, here or in the whole film.
    func changeLinkedColor(_ id: UUID, to new: RGBA, everywhere: Bool) {
        guard let entry = palette.first(where: { $0.id == id }) else { return }
        let old = entry.color, to = RGBA(r: new.r, g: new.g, b: new.b)
        guard old.hex != to.hex else { return }
        finishSelection()
        finishPen()
        let others = everywhere ? otherScenes : nil
        if let others, others.count > 0, !others.prepare() { show("The film couldn't be saved first, so nothing was changed."); return }
        let drawings = document.coloredDrawings, before = document
        let tiles = drawings.compactMap { d in renderer.tiles[d].flatMap { $0.isEmpty ? nil : (d, $0) } }
        let (w, h, codec) = (document.width, document.height, renderer.codec)
        let share = others == nil ? 1.0 : 1 / Double(others!.count + 1)
        let list = palette.map { $0.id == id ? LinkedColor(id: $0.id, name: $0.name, color: to) : $0 }, elsewhere = others?.recolor
        work("Changing \(entry.name)") { report in
            let changed = try Self.recolored(tiles, w, h, codec, old, to) { report($0 * share) }
            let far = try elsewhere?(entry, to, list) { report(share + $0 * (1 - share)) } ?? 0
            return (changed, far)
        } then: { [weak self] changed, far in
            guard let self else { return }
            guard document.layers == before.layers else { show("The drawings changed, so nothing was recolored."); return }
            var ids: [UUID: UUID] = [:]
            for (d, map) in changed { let new = UUID(); ids[d] = new; renderer.setTiles(map, for: new) }
            var arts = 0
            edit("Change \(entry.name)") { doc in
                for d in drawings { if let art = doc.vectors[d], let new = Recolor.apply(art, from: old, to: to) { doc.vectors[d] = new; arts += 1 } }
                // Carried details that nobody touched still count as carried.
                for i in doc.layers.indices {
                    for (key, mark) in doc.layers[i].carried ?? [:] {
                        guard let d = UUID(uuidString: key), let new = ids[d], let map = changed[d] else { continue }
                        doc.layers[i].carried![key] = nil
                        doc.layers[i].carried![new.uuidString] = self.renderer.tiles[d]?.mark == mark ? map.mark : 0
                    }
                }
                doc.replaceDrawings(ids)
                doc.palette = list
            }
            refreshThumbnails(Set(ids.values).union(drawings.filter { self.document.vectors[$0] != nil }))
            if color.hex == old.hex { color = to }
            others?.finished()
            let n = ids.count + arts + far
            show(n == 0 ? "\(entry.name) is changed. No drawings were using it yet." : "\(entry.name) changed in \(n) drawing\(n == 1 ? "" : "s").")
        }
    }

    /// Recolors many drawings on every core. Leaves out the ones that don't use the color.
    nonisolated static func recolored(_ tiles: [(UUID, TileMap)], _ w: Int, _ h: Int, _ codec: LZ4Codec, _ from: RGBA, _ to: RGBA, _ progress: @escaping (Double) -> Void) throws -> [UUID: TileMap] {
        let lock = NSLock()
        var out: [UUID: TileMap] = [:], done = 0
        // A few at a time, since each one is unpacked whole.
        let group = max(1, min(4, ProcessInfo.processInfo.activeProcessorCount))
        for start in stride(from: 0, to: tiles.count, by: group) {
            try Task.checkCancellation()
            let end = min(start + group, tiles.count)
            DispatchQueue.concurrentPerform(iterations: end - start) { n in
                let (id, map) = tiles[start + n], new = Recolor.apply(map, width: w, height: h, codec: codec, from: from, to: to)
                lock.lock()
                if let new { out[id] = new }
                done += 1
                lock.unlock()
            }
            progress(Double(done) / Double(tiles.count))
        }
        return out
    }
}
