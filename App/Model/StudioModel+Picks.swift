import SwiftUI

/// Drawings copied from the timeline, one run for each layer.
struct CopiedRun {
    struct Part {
        var layer: UUID
        var isVector: Bool
        /// Starts count from the first drawing of all.
        var run: [Exposure]
        var tiles: [UUID: TileMap]
        var art: [UUID: VectorArt]
    }
    var parts: [Part]
}

/// Working on several drawings of the timeline at once.
extension StudioModel {
    var pickedCount: Int { pickedDrawings.count }

    func startPicking(_ ids: Set<UUID> = []) {
        stop()
        finishSelection()
        finishPen()
        smoothly {
            picksDrawings = true
            pickedDrawings = ids
        }
    }

    func togglePick(_ id: UUID, in layer: AnimLayer) {
        guard allowsPicking(layer) else { return }
        if pickedDrawings.contains(id) { pickedDrawings.remove(id) } else { pickedDrawings.insert(id) }
        UISelectionFeedbackGenerator().selectionChanged()
    }

    private func allowsPicking(_ layer: AnimLayer) -> Bool {
        if document.isLocked(layer) { show("“\(layer.isLocked ? layer.name : document.group(of: layer)?.name ?? layer.name)” is locked."); return false }
        if let c = layer.colors, let n = document.index(of: c) { show("Colors keep the timing of “\(document.layers[n].name)”. Use the drawings there."); return false }
        return true
    }

    /// Everything on these layers, or only what starts at the playhead or later. Takes them off again if they were all picked.
    func pickAll(in layers: [AnimLayer], fromPlayhead: Bool = false) {
        let ids = Set(layers.filter(document.canPick).flatMap(\.exposures).filter { !fromPlayhead || $0.end > currentFrame }.map(\.id))
        guard !ids.isEmpty else { return }
        picksDrawings = true
        if pickedDrawings.isSuperset(of: ids) && !fromPlayhead { pickedDrawings.subtract(ids) } else { pickedDrawings.formUnion(ids) }
        UISelectionFeedbackGenerator().selectionChanged()
    }

    // MARK: Moving

    /// What comes along when this drawing is dragged, or nil if it can't be.
    func carried(with id: UUID, in layer: AnimLayer) -> Set<UUID>? {
        guard allowsPicking(layer) else { return nil }
        return pickedDrawings.contains(id) ? pickedDrawings : [id]
    }

    func beginCarry(_ ids: Set<UUID>) {
        guard carryOrigin == nil, !ids.isEmpty else { return }
        stop()
        finishSelection()
        finishPen()
        carryOrigin = document
        carriedBy = 0
        carriedFrom = Dictionary(uniqueKeysWithValues: document.layers.flatMap(\.exposures).filter { ids.contains($0.id) }.map { ($0.id, $0.start) })
    }

    /// Takes the drawings `points` from where they set off. The others make room as they pass.
    func carry(by points: Double, cell: Double) {
        guard let origin = carryOrigin, let first = carriedFrom.values.min() else { return }
        let points = max(points, -Double(first) * cell)
        carriedBy = points
        var next = origin
        next.movePicked(Set(carriedFrom.keys), by: Int((points / cell).rounded()))
        guard zip(next.layers, document.layers).contains(where: { $0.exposures != $1.exposures && $0.colors == nil }) else { return }
        smoothly { editLive { d in for i in d.layers.indices where next.layers.indices.contains(i) { d.layers[i].exposures = next.layers[i].exposures } } }
        UISelectionFeedbackGenerator().selectionChanged()
    }

    func endCarry() {
        guard carryOrigin != nil else { return }
        let ids = carriedFrom
        carryOrigin = nil
        endLiveEdit(ids.count > 1 ? "Move Drawings" : "Move Drawing")
        smoothly {
            carriedFrom = [:]
            carriedBy = 0
        }
        // A single drawing is what you're working on, so go along with it.
        if ids.count == 1, !picksDrawings, let id = ids.keys.first, let i = document.layers.firstIndex(where: { $0.exposures.contains { $0.id == id } }),
           let e = document.layers[i].exposures.first(where: { $0.id == id }) {
            activate(document.layers[i].id)
            go(to: e.start)
        }
    }

    func cancelCarry() {
        guard carryOrigin != nil else { return }
        carryOrigin = nil
        smoothly {
            cancelLiveEdit()
            carriedFrom = [:]
            carriedBy = 0
        }
    }

    // MARK: Changing them all

    private func editPicked(_ name: String, _ change: (inout AnimDocument, Set<UUID>) -> Void) {
        guard !pickedDrawings.isEmpty else { show("Tap or swipe over drawings to pick them."); return }
        stop()
        let ids = pickedDrawings
        smoothly { edit(name) { change(&$0, ids) } }
        if currentFrame >= document.frameCount { go(to: document.frameCount - 1) }
    }

    func deletePicked(leavingGap: Bool = false) { editPicked("Delete Drawings") { $0.removePicked($1, closingGap: !leavingGap) } }
    func holdPicked(by delta: Int) { editPicked("Change Hold") { d, ids in d.retimePicked(ids) { $0 + delta } } }
    func retimePicked(_ n: Int) { editPicked("Retime Drawings") { d, ids in d.retimePicked(ids) { _ in n } } }
    func reversePicked() { editPicked("Reverse Drawings") { $0.reversePicked($1) } }
    /// The repeats show the same drawings, so a change to one shows in all.
    func repeatPicked(_ times: Int) { editPicked("Repeat Cycle") { _ = $0.repeatPicked($1, times: times) } }

    /// Copies that can be changed without touching the originals, right after them and picked.
    func duplicatePicked() {
        let old = Set(document.layers.flatMap(\.exposures).filter { pickedDrawings.contains($0.id) }.map(\.drawing))
        let new = Dictionary(uniqueKeysWithValues: old.map { ($0, UUID()) })
        for (a, b) in new where document.vectors[a] == nil { renderer.copyDrawing(from: a, to: b) }
        var made: [UUID] = []
        editPicked("Duplicate Drawings") { d, ids in
            for (a, b) in new { if let art = d.vectors[a] { d.vectors[b] = art } }
            made = d.repeatPicked(ids, times: 1) { new[$0] ?? $0 }
        }
        refreshThumbnails(Set(new.values))
        if !made.isEmpty { pickedDrawings = Set(made) }
    }

    func copyPicked() {
        finishSelection()
        guard let first = document.extent(of: pickedDrawings)?.start else { return }
        copiedRun = CopiedRun(parts: document.layers.filter(document.canPick).compactMap { l in
            let run = l.exposures.filter { pickedDrawings.contains($0.id) }.map { e -> Exposure in var e = e; e.start -= first; return e }
            guard !run.isEmpty else { return nil }
            var tiles: [UUID: TileMap] = [:], art: [UUID: VectorArt] = [:]
            for d in Set(run.map(\.drawing)) { if l.isVector { art[d] = document.vectors[d] ?? VectorArt() } else { tiles[d] = renderer.tiles[d] ?? [:] } }
            return CopiedRun.Part(layer: l.id, isVector: l.isVector, run: run, tiles: tiles, art: art)
        })
        hasCopiedDrawing = true
        show(pickedCount == 1 ? "Drawing copied." : "\(pickedCount) drawings copied. Paste puts them in at the playhead.")
    }

    /// Drawings from one layer go onto the active one; from several, each goes back onto its own.
    func pasteRun() {
        guard let copied = copiedRun else { return }
        stop()
        finishSelection()
        var made = Set<UUID>(), fresh = Set<UUID>(), jobs: [(layer: Int, run: [Exposure], art: [UUID: VectorArt])] = []
        for p in copied.parts {
            guard let i = copied.parts.count == 1 ? activeLayerIndex : document.index(of: p.layer) else { continue }
            let l = document.layers[i]
            guard allowsPicking(l) else { return }
            if l.isVideo { show("Pick another layer to paste onto."); return }
            if l.isVector && !p.isVector { show("Those drawings are painted, so they can't go on a vector layer."); return }
            var new: [UUID: UUID] = [:], art: [UUID: VectorArt] = [:]
            for d in Set(p.run.map(\.drawing)) {
                let id = UUID()
                new[d] = id
                fresh.insert(id)
                if let a = p.art[d] { if l.isVector { art[id] = a } else { renderer.paintArt(a, into: id) } } else { renderer.setTiles(p.tiles[d] ?? [:], for: id) }
            }
            let run = p.run.map { Exposure(drawing: new[$0.drawing]!, start: $0.start, length: $0.length, morph: l.isVector ? $0.morph : nil) }
            made.formUnion(run.map(\.id))
            jobs.append((layer: i, run: run, art: art))
        }
        guard !jobs.isEmpty else { show("The layers these came from are gone."); return }
        // They all go in at the same frame, so they stay in step.
        var at = currentFrame
        while let later = jobs.compactMap({ document.layers[$0.layer].exposure(at: at)?.end }).max() { at = later }
        smoothly {
            edit("Paste Drawings") { d in
                for j in jobs {
                    d.layers[j.layer].insertRun(j.run, at: at)
                    for (id, a) in j.art { d.vectors[id] = a }
                }
            }
        }
        refreshThumbnails(fresh)
        if picksDrawings { pickedDrawings = made }
        go(to: at)
    }
}
