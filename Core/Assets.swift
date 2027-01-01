import Foundation

/// Reusable artwork. Each asset is stored as a small film of its own, so it can hold
/// anything a layer can: drawings, vector shapes, movement, effects, masks and rigs.
extension AnimDocument {
    enum AssetPart { case drawing, layer, character, group }

    /// Whether the layer belongs to a rig, and so can be saved with everything the rig moves.
    func hasCharacter(_ layer: UUID) -> Bool { index(of: layer).flatMap { layers[$0].rig } != nil }

    /// Pulls one drawing, layer or rigged character out as an asset.
    func asset(_ part: AssetPart, layer id: UUID, frame: Int, name: String) -> AnimDocument? {
        guard let i = index(of: id) else { return nil }
        var kept = [layers[i]]
        switch part {
        case .drawing:
            guard let e = layers[i].exposure(at: frame) else { return nil }
            var l = AnimLayer(name: name)
            l.kind = layers[i].kind
            l.exposures = [Exposure(drawing: e.drawing, start: 0, length: 1)]
            kept = [l]
        case .layer:
            // Without its rig or the layer below, these would mean nothing.
            kept[0].rig = nil
            kept[0].rigBones = nil
            kept[0].weights = nil
            kept[0].isClipped = false
            kept[0].follows = nil
            kept[0].colors = nil
        case .character:
            guard let rig = layers[i].rig else { return nil }
            kept = layers.filter { $0.rig == rig }
        case .group:
            guard let g = layers[i].group else { return nil }
            var out = only(g, name: name)
            for n in out.layers.indices { out.layers[n].isLocked = false }
            out.editGroup(g) { $0.isLocked = false; $0.isVisible = true }
            let all = out.layers.compactMap { $0.exposures.first?.start } + (out.layers.map(\.motion) + [group(g)?.motion]).compactMap { $0?.keys.first?.frame } + (out.rigs ?? []).compactMap { $0.keys.first?.frame }
            out.shift(by: -(all.min() ?? 0))
            return out
        }
        for n in kept.indices { kept[n].isLocked = false; kept[n].isVisible = true; kept[n].group = nil }
        var out = AnimDocument(name: name, width: width, height: height, fps: fps, layers: kept)
        out.transparentBackground = true
        let used = Set(kept.compactMap(\.rig))
        let own = (rigs ?? []).filter { used.contains($0.id) }
        out.rigs = own.isEmpty ? nil : own
        for d in out.drawingIDs { if let art = vectors[d] { out.vectors[d] = art } }
        // Start at the first frame, wherever it was in the film.
        let first = kept.flatMap { l in (l.exposures.first.map { [$0.start] } ?? []) + (l.motion?.keys.first.map { [$0.frame] } ?? []) } + own.compactMap { $0.keys.first?.frame }
        out.shift(by: -(first.min() ?? 0))
        return out
    }

    /// Moves all timing by whole frames.
    mutating func shift(by delta: Int) {
        guard delta != 0 else { return }
        for i in layers.indices {
            for j in layers[i].exposures.indices { layers[i].exposures[j].start += delta }
            if layers[i].motion != nil { for j in layers[i].motion!.keys.indices { layers[i].motion!.keys[j].frame += delta } }
            if layers[i].effects != nil { for j in layers[i].effects!.indices { for k in layers[i].effects![j].keys.indices { layers[i].effects![j].keys[k].frame += delta } } }
        }
        if groups != nil {
            for i in groups!.indices {
                if groups![i].motion != nil { for j in groups![i].motion!.keys.indices { groups![i].motion!.keys[j].frame += delta } }
                if groups![i].effects != nil { for j in groups![i].effects!.indices { for k in groups![i].effects![j].keys.indices { groups![i].effects![j].keys[k].frame += delta } } }
            }
        }
        if rigs != nil { for i in rigs!.indices { for j in rigs![i].keys.indices { rigs![i].keys[j].frame += delta } } }
    }

    /// Moves artwork, pivots and bones. Painted pixels are moved by whoever holds them.
    mutating func slide(dx: Double, dy: Double) {
        guard dx != 0 || dy != 0 else { return }
        for d in vectors.keys {
            for s in vectors[d]!.shapes.indices { for n in vectors[d]!.shapes[s].nodes.indices { vectors[d]!.shapes[s].nodes[n].x += dx; vectors[d]!.shapes[s].nodes[n].y += dy } }
        }
        for i in layers.indices {
            if let x = layers[i].motion?.pivotX { layers[i].motion!.pivotX = x + dx }
            if let y = layers[i].motion?.pivotY { layers[i].motion!.pivotY = y + dy }
            if layers[i].weights != nil { for w in layers[i].weights!.indices { layers[i].weights![w].x += dx; layers[i].weights![w].y += dy } }
        }
        if groups != nil {
            for i in groups!.indices {
                if let x = groups![i].motion?.pivotX { groups![i].motion!.pivotX = x + dx }
                if let y = groups![i].motion?.pivotY { groups![i].motion!.pivotY = y + dy }
            }
        }
        if rigs != nil {
            for i in rigs!.indices { for b in rigs![i].bones.indices {
                rigs![i].bones[b].x += dx; rigs![i].bones[b].tipX += dx
                rigs![i].bones[b].y += dy; rigs![i].bones[b].tipY += dy
            } }
        }
    }

    /// A copy in which nothing shares an id with the original, so one asset can be used many times.
    func renewed() -> (document: AnimDocument, drawings: [UUID: UUID]) {
        var out = self, ids: [UUID: UUID] = [:]
        func new(_ id: UUID) -> UUID { if let n = ids[id] { return n }; let n = UUID(); ids[id] = n; return n }
        func fresh(_ p: RigPose) -> RigPose {
            var q = RigPose()
            for (b, v) in p.bones { q.bones[new(b)] = v }
            q.pins = Set(p.pins.map(new))
            return q
        }
        var drawings: [UUID: UUID] = [:]
        for d in drawingIDs { drawings[d] = new(d) }
        let own = Set(layers.map(\.id))
        for i in out.layers.indices {
            out.layers[i].id = new(out.layers[i].id)
            out.layers[i].group = out.layers[i].group.map(new)
            for j in out.layers[i].exposures.indices { out.layers[i].exposures[j].id = UUID(); out.layers[i].exposures[j].drawing = new(out.layers[i].exposures[j].drawing) }
            out.layers[i].mouths = out.layers[i].mouths?.mapValues(new)
            // Ties between layers hold if both came along.
            out.layers[i].follows = out.layers[i].follows.flatMap { own.contains($0) ? new($0) : nil }
            out.layers[i].colors = out.layers[i].colors.flatMap { own.contains($0) ? new($0) : nil }
            out.layers[i].carried = nil
            if let m = out.layers[i].mask { out.layers[i].mask!.drawing = new(m.drawing) }
            out.layers[i].rig = out.layers[i].rig.map(new)
            out.layers[i].rigBones = out.layers[i].rigBones?.map(new)
            if out.layers[i].weights != nil { for w in out.layers[i].weights!.indices { out.layers[i].weights![w].bone = new(out.layers[i].weights![w].bone) } }
            if out.layers[i].motion != nil { for k in out.layers[i].motion!.keys.indices { out.layers[i].motion!.keys[k].id = UUID() } }
            if let e = out.layers[i].effects { out.layers[i].effects = e.copied }
        }
        if out.groups != nil {
            for i in out.groups!.indices {
                out.groups![i].id = new(out.groups![i].id)
                out.groups![i].rig = out.groups![i].rig.map(new)
                if out.groups![i].motion != nil { for k in out.groups![i].motion!.keys.indices { out.groups![i].motion!.keys[k].id = UUID() } }
                if let e = out.groups![i].effects { out.groups![i].effects = e.copied }
            }
        }
        if out.rigs != nil {
            for i in out.rigs!.indices {
                out.rigs![i].id = new(out.rigs![i].id)
                for b in out.rigs![i].bones.indices {
                    out.rigs![i].bones[b].id = new(out.rigs![i].bones[b].id)
                    out.rigs![i].bones[b].parent = out.rigs![i].bones[b].parent.map(new)
                    out.rigs![i].bones[b].follows = out.rigs![i].bones[b].follows.map(new)
                }
                for k in out.rigs![i].keys.indices { out.rigs![i].keys[k].id = UUID(); out.rigs![i].keys[k].pose = fresh(out.rigs![i].keys[k].pose) }
                for k in out.rigs![i].poses.indices { out.rigs![i].poses[k].id = UUID(); out.rigs![i].poses[k].pose = fresh(out.rigs![i].poses[k].pose) }
            }
        }
        out.vectors = [:]
        for (d, art) in vectors { out.vectors[new(d)] = art }
        return (out, drawings)
    }

    /// Adds an asset's layers above `index`, starting at `frame`. Pass one that has been renewed.
    mutating func insert(_ asset: AnimDocument, above index: Int, at frame: Int) {
        var a = asset
        a.shift(by: frame)
        var at = min(index + 1, layers.count)
        // One group can't go inside another, so it goes above it.
        if a.groups != nil, layers.indices.contains(index), let g = layers[index].group { at = (layers.lastIndex { $0.group == g } ?? index) + 1 }
        layers.insert(contentsOf: a.layers, at: at)
        if let g = a.groups { groups = allGroups + g }
        if let r = a.rigs { rigs = (rigs ?? []) + r }
        vectors.merge(a.vectors) { _, new in new }
    }
}
