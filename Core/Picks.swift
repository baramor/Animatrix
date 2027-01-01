import Foundation

/// Edits to several drawings at once. Like the single ones, each leaves exposures sorted and never overlapping.
extension AnimLayer {
    /// Moves drawings by whole frames. Where there's room they land exactly there and nothing else moves.
    /// Dropped on other drawings, they slot in between them, and the gap they left closes up.
    mutating func movePicked(_ ids: Set<UUID>, by delta: Int) {
        let mine = exposures.filter { ids.contains($0.id) }, rest = exposures.filter { !ids.contains($0.id) }
        guard delta != 0, let first = mine.first, let last = mine.last else { return }
        let delta = max(delta, -first.start)
        let moved = mine.map { e -> Exposure in var e = e; e.start += delta; return e }
        if !moved.contains(where: { m in rest.contains { $0.start < m.end && m.start < $0.end } }) {
            exposures = (rest + moved).sorted { $0.start < $1.start }
            return
        }
        // The edge that leads the way decides which side of a drawing to land on.
        let edge = delta > 0 ? last.end + delta - 1 : first.start + delta
        let hit = rest.firstIndex { $0.contains(edge) } ?? (delta > 0 ? rest.lastIndex { $0.start <= edge } : rest.firstIndex { $0.end > edge })
        guard let hit else { return }
        let past = delta > 0 ? Double(edge + 1 - rest[hit].start) / Double(rest[hit].length) >= 0.5 : Double(edge - rest[hit].start) / Double(rest[hit].length) >= 0.5
        let at = past ? hit + 1 : hit
        var closed = rest
        for i in closed.indices { closed[i].start -= mine.filter { $0.start < rest[i].start }.reduce(0) { $0 + $1.length } }
        var cursor = at > 0 ? closed[at - 1].end : (closed.first.map { min($0.start, first.start) } ?? 0)
        let whole = mine.reduce(0) { $0 + $1.length }
        let block = mine.map { e -> Exposure in var e = e; e.start = cursor; cursor += e.length; return e }
        // Empty space in front of the drawings that follow is used up before they are pushed.
        if at < closed.count {
            let push = at == 0 ? max(0, cursor - closed[0].start) : whole
            for i in at..<closed.count { closed[i].start += push }
        }
        closed.insert(contentsOf: block, at: at)
        exposures = closed
    }

    mutating func removePicked(_ ids: Set<UUID>, closingGap: Bool) {
        var gone = 0, kept: [Exposure] = []
        for var e in exposures {
            if ids.contains(e.id) { gone += e.length; continue }
            if closingGap { e.start -= gone }
            kept.append(e)
        }
        exposures = kept
    }

    /// Plays the picked drawings again right after themselves. `span` is how long one round takes, which keeps layers in step.
    /// `drawing` chooses the artwork for each copy: the same one keeps them linked.
    @discardableResult
    mutating func repeatPicked(_ ids: Set<UUID>, span: Int, times: Int, drawing: (UUID) -> UUID = { $0 }) -> [UUID] {
        let mine = exposures.filter { ids.contains($0.id) }
        guard let last = mine.last, times > 0, span > 0 else { return [] }
        for i in exposures.indices where exposures[i].start >= last.end { exposures[i].start += span * times }
        var made: [Exposure] = []
        for n in 1...times { made += mine.map { Exposure(drawing: drawing($0.drawing), start: $0.start + span * n, length: $0.length, morph: $0.morph) } }
        exposures = (exposures + made).sorted { $0.start < $1.start }
        return made.map(\.id)
    }

    /// Changes how long each picked drawing holds. Drawings attached behind move along.
    mutating func retimePicked(_ ids: Set<UUID>, _ length: (Int) -> Int) {
        for e in exposures where ids.contains(e.id) { setLength(of: e.id, to: length(e.length)) }
    }

    /// The same drawings in the opposite order, each in the other's place.
    mutating func reversePicked(_ ids: Set<UUID>) {
        let spots = exposures.indices.filter { ids.contains(exposures[$0].id) }, drawings = spots.map { exposures[$0].drawing }
        for (i, d) in zip(spots, drawings.reversed()) { exposures[i].drawing = d }
    }

    /// Puts a run of drawings in at a frame found with `opening`, pushing later ones along. Starts inside `run` count from 0.
    mutating func insertRun(_ run: [Exposure], at start: Int) {
        guard let end = run.map(\.end).max() else { return }
        if let next = exposures.first(where: { $0.start >= start }), next.start < start + end {
            let push = start + end - next.start
            for i in exposures.indices where exposures[i].start >= start { exposures[i].start += push }
        }
        exposures = (exposures + run.map { e -> Exposure in var e = e; e.start += start; return e }).sorted { $0.start < $1.start }
    }
}

extension AnimDocument {
    /// First frame after the drawings at `frame` where nothing on these layers is in the middle of being held.
    func opening(at frame: Int, in layers: [Int]) -> Int {
        let all = layers.map { self.layers[$0] }
        var at = all.compactMap { $0.exposure(at: frame)?.end }.max() ?? max(0, frame)
        while let end = all.compactMap({ l in l.exposure(at: at).flatMap { $0.start < at ? $0.end : nil } }).max() { at = end }
        return at
    }

    /// Drawings that can be picked: not on a locked layer, and not colors, which follow their lines.
    func canPick(_ layer: AnimLayer) -> Bool { !isLocked(layer) && layer.colors == nil }

    private func picked(_ ids: Set<UUID>) -> [Int] { layers.indices.filter { i in canPick(layers[i]) && layers[i].exposures.contains { ids.contains($0.id) } } }

    /// First frame and the one after the last, over every layer.
    func extent(of ids: Set<UUID>) -> (start: Int, end: Int)? {
        let all = layers.flatMap(\.exposures).filter { ids.contains($0.id) }
        guard let a = all.map(\.start).min(), let b = all.map(\.end).max() else { return nil }
        return (a, b)
    }

    mutating func movePicked(_ ids: Set<UUID>, by delta: Int) {
        guard let e = extent(of: ids) else { return }
        for i in picked(ids) { layers[i].movePicked(ids, by: max(delta, -e.start)) }
    }
    mutating func removePicked(_ ids: Set<UUID>, closingGap: Bool) { for i in picked(ids) { layers[i].removePicked(ids, closingGap: closingGap) } }
    mutating func repeatPicked(_ ids: Set<UUID>, times: Int, drawing: (UUID) -> UUID = { $0 }) -> [UUID] {
        guard let e = extent(of: ids) else { return [] }
        return picked(ids).flatMap { layers[$0].repeatPicked(ids, span: e.end - e.start, times: times, drawing: drawing) }
    }
    mutating func retimePicked(_ ids: Set<UUID>, _ length: (Int) -> Int) { for i in picked(ids) { layers[i].retimePicked(ids, length) } }
    mutating func reversePicked(_ ids: Set<UUID>) { for i in picked(ids) { layers[i].reversePicked(ids) } }
}
