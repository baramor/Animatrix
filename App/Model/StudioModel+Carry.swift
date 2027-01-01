import SwiftUI

/// Details that follow a drawing through the film.
extension StudioModel {
    enum CarryWay: String, CaseIterable, Identifiable { case forward = "Forward", back = "Back", both = "Both Ways"; var id: String { rawValue } }

    /// The layer whose drawings the active layer's details go with.
    var carryBase: Int? {
        guard let i = activeLayerIndex else { return nil }
        if let f = document.layers[i].follows, let n = document.index(of: f), n != i { return n }
        return document.clipBase(of: i) ?? (i > 0 ? i - 1 : nil)
    }

    /// Adds a layer to draw details on, matched to the drawing under the playhead.
    func addDetailsLayer() {
        finishSelection()
        finishPen()
        guard let i = activeLayerIndex, let e = activeExposure else { show("Go to a drawing you'd like to add details to."); return }
        let base = document.layers[i]
        if base.isVideo { show("Details go on drawings. Pick a layer with drawings."); return }
        let picture = bitmap(e.drawing, base)()
        var layer = AnimLayer(name: base.name + " details")
        layer.follows = base.id
        layer.motion = base.motion
        if layer.motion != nil { for k in layer.motion!.keys.indices { layer.motion!.keys[k].id = UUID() } }
        // Kept inside solid paint. An unfilled outline has no paint to keep them in.
        layer.isClipped = Carry.isFilled(picture, near: nil)
        layer.exposures = [Exposure(drawing: UUID(), start: e.start, length: e.length)]
        edit("Add Details Layer") { $0.layers.insert(layer, at: i + 1) }
        activate(layer.id)
        if tool != .brush { tool = .brush }
        show("Draw your details here, then tap Carry Forward.")
    }

    /// Why details can't be carried from here, or nil if they can.
    var carryProblem: String? {
        guard let l = activeLayer else { return "Pick a layer first." }
        if l.isVector { return "Details have to be on a painted layer. Vector shapes can be copied to each drawing instead." }
        if l.isVideo { return "Pick the layer your details are on." }
        if document.isLocked(l) { return "“\(l.name)” is locked." }
        guard let e = activeExposure, !renderer.isEmpty(e.drawing) else { return "Draw some details on this frame first." }
        guard let n = carryBase else { return "Put your details on a layer above the drawings they belong to." }
        let base = document.layers[n]
        if base.isVideo { return "The layer below is a video. Put your details above the drawings they belong to." }
        if base.rig != nil { return "“\(base.name)” is moved by bones. Add this layer to the same rig in the Rig panel and it will follow along." }
        guard base.exposureIndex(at: currentFrame) != nil else { return "“\(base.name)” has no drawing on this frame." }
        if base.exposures.count < 2 { return "“\(base.name)” is one drawing held the whole time, so your details already stay with it." }
        return nil
    }

    private func isMadeByHand(_ e: Exposure, on l: AnimLayer) -> Bool {
        guard !renderer.isEmpty(e.drawing) else { return false }
        guard let mark = l.carried?[e.drawing.uuidString] else { return true }
        return renderer.tiles[e.drawing]?.mark != mark
    }

    /// Reads a drawing's pixels later, away from the main thread.
    func bitmap(_ d: UUID, _ layer: AnimLayer) -> @Sendable () -> Bitmap {
        let (w, h, codec) = (document.width, document.height, renderer.codec)
        if layer.isVector {
            let art = document.vectors[d] ?? VectorArt()
            return {
                var out = Bitmap(width: w, height: h)
                guard let p = VectorRaster.pixels(art, matrix: .identity, width: w, height: h) else { return out }
                let pw = Int(p.rect.width)
                for y in 0..<Int(p.rect.height) {
                    let to = ((y + Int(p.rect.minY)) * w + Int(p.rect.minX)) * 4
                    out.px.replaceSubrange(to..<to + pw * 4, with: p.data[y * pw * 4..<(y + 1) * pw * 4])
                }
                return out
            }
        }
        let tiles = renderer.tiles[d] ?? [:]
        return { Bitmap(tiles, width: w, height: h, codec: codec) }
    }

    /// Adds this frame's details to the drawings after it, before it, or both.
    func carryDetails(_ way: CarryWay, limit: Int?, turning: Carry.Turning, degrees: Double) {
        if let problem = carryProblem { show(problem); return }
        finishSelection()
        guard let index = activeLayerIndex, let n = carryBase, let own = activeExposure else { return }
        let layer = document.layers[index], base = document.layers[n], frame = currentFrame, codec = renderer.codec
        struct Trip: @unchecked Sendable {
            var plan: AnimLayer.CarryPlan
            var turn: Double
            var times: [Double]
            var bases: [@Sendable () -> Bitmap]
            var meeting: (@Sendable () -> Bitmap)?
        }
        let trips: [Trip] = (way == .both ? [true, false] : [way == .forward]).compactMap { forward in
            guard let p = layer.carryPlan(over: base, at: frame, forward: forward, limit: limit, isMine: { isMadeByHand($0, on: layer) }), !p.made.isEmpty else { return nil }
            return Trip(plan: p, turn: degrees * .pi / 180 * (forward ? 1 : -1), times: [0] + p.stops.map { Double(abs($0.start - p.from.start)) },
                        bases: ([p.from] + p.stops).map { bitmap($0.drawing, base) }, meeting: p.meeting.map { bitmap($0, layer) })
        }
        let total = trips.reduce(0) { $0 + $1.plan.made.count }
        guard total > 0 else { show(way == .back ? "There are no drawings before this one to add to." : "There are no drawings after this one to add to."); return }
        let details = bitmap(own.drawing, layer)
        work("Adding details to \(total) drawing\(total == 1 ? "" : "s")") { report in
            var out: [(trip: Int, stop: Int, tiles: TileMap)] = [], lost = 0, done = 0
            let art = details()
            for (t, trip) in trips.enumerated() {
                let job = Carry.Job(details: art, base: trip.bases[0](), times: trip.times, turning: turning, spin: trip.turn, meeting: trip.meeting?())
                var reads = 0
                let missed = Carry.run(job, load: { i in
                    reads += 1
                    report((Double(done) + 0.75 * Double(reads) / Double(2 * job.count) * Double(trip.plan.made.count)) / Double(total))
                    return trip.bases[i]()
                }, made: { i, b in out.append((t, i - 1, b.tiles(codec: codec))) }, isCancelled: { Task.isCancelled })
                try Task.checkCancellation()
                lost += missed.count
                done += trip.plan.made.count
                report(Double(done) / Double(total))
            }
            return Made(all: out, lost: lost)
        } then: { [weak self] made in
            guard let self else { return }
            guard let now = document.index(of: layer.id), document.layers[now] == layer else { show("The layer changed, so nothing was added."); return }
            guard !made.all.isEmpty else { show("Nothing in the other drawings looks like what you drew on."); return }
            var places: [[(drawing: UUID, start: Int, end: Int, mark: Int)]] = Array(repeating: [], count: trips.count), ids = Set<UUID>()
            for m in made.all {
                let id = UUID(), stop = trips[m.trip].plan.stops[m.stop]
                renderer.setTiles(m.tiles, for: id)
                ids.insert(id)
                places[m.trip].append((id, stop.start, stop.end, m.tiles.mark))
            }
            edit("Carry Details") { d in for (t, p) in places.enumerated() { d.layers[now].place(p, around: trips[t].plan.from, at: frame) } }
            refreshThumbnails(ids)
            show("Added details to \(ids.count) drawing\(ids.count == 1 ? "" : "s")." + (made.lost > 0 ? " \(made.lost) had nothing to put them on." : " Fix any that look off, then carry on from there."))
        }
    }

    private struct Made: @unchecked Sendable { var all: [(trip: Int, stop: Int, tiles: TileMap)]; var lost: Int }
}
