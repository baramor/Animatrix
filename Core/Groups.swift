import Foundation

/// Layers that belong together. They sit next to each other in the stack, and whatever moves,
/// fades or styles the group does the same to everything in it.
struct LayerGroup: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    /// Its layers are listed in the panel and on the timeline.
    var isOpen = true
    var isVisible = true
    var isLocked = false
    var opacity = 1.0
    var blend: BlendMode = .normal
    var label = 0
    var motion: Motion?
    var effects: [Effect]?
    /// The group's own skeleton. Layers inside opt in by using the same rig.
    var rig: UUID?
}

extension AnimDocument {
    var allGroups: [LayerGroup] { groups ?? [] }
    func group(_ id: UUID?) -> LayerGroup? { id.flatMap { id in groups?.first { $0.id == id } } }
    func group(of layer: AnimLayer) -> LayerGroup? { group(layer.group) }
    /// Bottom layer first.
    func members(of group: UUID) -> [AnimLayer] { layers.filter { $0.group == group } }

    mutating func editGroup(_ id: UUID, _ change: (inout LayerGroup) -> Void) { if let i = groups?.firstIndex(where: { $0.id == id }) { change(&groups![i]) } }

    func isShown(_ layer: AnimLayer) -> Bool { layer.isVisible && group(of: layer)?.isVisible ?? true }
    func isLocked(_ layer: AnimLayer) -> Bool { layer.isLocked || group(of: layer)?.isLocked ?? false }

    /// From inside a group to the page.
    func groupMatrix(_ id: UUID?, at frame: Double) -> Affine {
        guard let m = group(id)?.motion, !m.isEmpty else { return Affine() }
        return m.matrix(at: frame, width: Double(width), height: Double(height))
    }
    func groupOpacity(_ g: LayerGroup, at frame: Double) -> Double { g.opacity * (g.motion?.pose(at: frame).opacity ?? 1) }

    /// Whether a group has to be put together on a page of its own before it joins the picture.
    func isolates(_ g: LayerGroup, at frame: Double, effects: Bool) -> Bool {
        g.blend != .normal || groupOpacity(g, at: frame) < 0.999 || (effects && (g.effects ?? []).contains { $0.isOn && !$0.at(frame).doesNothing })
    }

    /// Gathers layers into a new group where the topmost of them is.
    @discardableResult
    mutating func makeGroup(_ ids: Set<UUID>, name: String? = nil) -> UUID? {
        // Colors and their lines stay together.
        var ids = ids
        for l in layers { if let c = l.colors, ids.contains(c) || ids.contains(l.id) { ids.insert(l.id); ids.insert(c) } }
        guard layers.contains(where: { ids.contains($0.id) }) else { return nil }
        let used = Set(allGroups.map(\.name))
        let g = LayerGroup(name: name ?? (1...).lazy.map { "Group \($0)" }.first { !used.contains($0) }!)
        groups = allGroups + [g]
        for i in layers.indices where ids.contains(layers[i].id) { layers[i].group = g.id }
        tidyGroups()
        return g.id
    }

    /// Takes a group apart. Layers that don't move by themselves keep the group's movement, so they stay where they were.
    /// Returns false if some layer already had its own movement and lost the group's.
    @discardableResult
    mutating func ungroup(_ id: UUID) -> Bool {
        guard let g = group(id) else { return true }
        var kept = true
        for i in layers.indices where layers[i].group == id {
            layers[i].group = nil
            layers[i].opacity *= g.opacity
            guard let m = g.motion, !m.isEmpty else { continue }
            guard layers[i].motion?.isEmpty ?? true else { kept = false; continue }
            var own = m
            // An unset pivot means the middle of the page, for a layer as for a group.
            for k in own.keys.indices { own.keys[k].id = UUID() }
            layers[i].motion = own
        }
        groups?.removeAll { $0.id == id }
        tidyGroups()
        return kept
    }

    /// Keeps groups whole: layers side by side, no empty groups, no layer in a group that's gone.
    /// A layer made right above one in a group joins it.
    mutating func tidyGroups(from before: AnimDocument? = nil, near active: UUID? = nil) {
        guard groups != nil || layers.contains(where: { $0.group != nil }) else { return }
        let known = Set(allGroups.map(\.id))
        for i in layers.indices { if let g = layers[i].group, !known.contains(g) { layers[i].group = nil } }
        if let before {
            let old = Set(before.layers.map(\.id))
            for i in layers.indices.dropFirst() where layers[i].group == nil && !old.contains(layers[i].id) && (layers[i - 1].id == active || i + 1 < layers.count && layers[i + 1].group == layers[i - 1].group) {
                layers[i].group = layers[i - 1].group
            }
        }
        for g in known {
            let spots = layers.indices.filter { layers[$0].group == g }
            guard let first = spots.first, let last = spots.last, last - first + 1 != spots.count else { continue }
            let block = spots.map { layers[$0] }, at = last - spots.count + 1
            layers.removeAll { $0.group == g }
            layers.insert(contentsOf: block, at: at)
        }
        let used = Set(layers.compactMap(\.group)), left = allGroups.filter { used.contains($0.id) }
        groups = left.isEmpty ? nil : left
    }

    /// Everything that has to agree after a change: colors with their lines, and groups with themselves.
    mutating func settle(from before: AnimDocument, near active: UUID? = nil) {
        matchColors(from: before)
        tidyGroups(from: before, near: active)
    }

    /// One step up (+1) or down (-1). At the edge of its group a layer steps out of it first;
    /// outside, it steps over a whole group at a time.
    mutating func moveLayer(_ id: UUID, by step: Int) {
        guard let i = index(of: id) else { return }
        let j = i + step, mine = layers[i].group
        if mine != nil, !layers.indices.contains(j) || layers[j].group != mine { layers[i].group = nil; tidyGroups(); return }
        guard layers.indices.contains(j) else { return }
        if mine == nil, let g = layers[j].group {
            let l = layers.remove(at: i), block = layers.indices.filter { layers[$0].group == g }
            layers.insert(l, at: step > 0 ? block.last! + 1 : block.first!)
        } else { layers.swapAt(i, j) }
    }

    mutating func moveGroup(_ id: UUID, by step: Int) {
        let spots = layers.indices.filter { layers[$0].group == id }
        guard let first = spots.first, let last = spots.last else { return }
        let j = step > 0 ? last + 1 : first - 1
        guard layers.indices.contains(j) else { return }
        let past = layers[j].group.map { g in layers.indices.filter { layers[$0].group == g } } ?? [j]
        let block = Array(layers[first...last])
        layers.removeSubrange(first...last)
        layers.insert(contentsOf: block, at: step > 0 ? first + past.count : past.first!)
    }

    /// A group by itself, or a copy of it with its timing untouched.
    func only(_ id: UUID, name: String) -> AnimDocument {
        let kept = members(of: id)
        var out = AnimDocument(name: name, width: width, height: height, fps: fps, layers: kept)
        out.transparentBackground = true
        out.groups = allGroups.filter { $0.id == id }
        let used = Set(kept.compactMap(\.rig) + [group(id)?.rig].compactMap { $0 }), own = (rigs ?? []).filter { used.contains($0.id) }
        out.rigs = own.isEmpty ? nil : own
        for d in out.drawingIDs { if let art = vectors[d] { out.vectors[d] = art } }
        return out
    }
}

extension AnimDocument {
    /// A line in a list of layers, top first. Closed groups hide what's in them.
    enum Row: Identifiable {
        case group(LayerGroup)
        case layer(AnimLayer)
        var id: UUID { switch self { case .group(let g): g.id; case .layer(let l): l.id } }
    }
    var rows: [Row] {
        var out: [Row] = [], last: UUID?
        for l in layers.reversed() {
            let g = group(of: l)
            if let g, g.id != last { out.append(.group(g)) }
            last = g?.id
            if g?.isOpen ?? true { out.append(.layer(l)) }
        }
        return out
    }

    /// Puts a layer into a group, on top of what's there, or takes it out to just above its old group. Its colors go along.
    mutating func put(_ id: UUID, in group: UUID?) {
        guard let i = index(of: id), layers[i].group != group else { return }
        let lines = layers[i].colors ?? id, ids = Set(layers.filter { $0.id == lines || $0.colors == lines }.map(\.id))
        let beside = group ?? layers[i].group
        var moved = layers.filter { ids.contains($0.id) }
        let at = (layers.lastIndex { $0.group == beside && !ids.contains($0.id) }).map { layers[$0].id }
        for n in moved.indices { moved[n].group = group }
        if let at {
            layers.removeAll { ids.contains($0.id) }
            layers.insert(contentsOf: moved, at: index(of: at)! + 1)
        } else { for m in moved { layers[index(of: m.id)!].group = group } }
        tidyGroups()
    }
}

extension AnimLayer {
    mutating func dropRig() {
        rig = nil
        rigBones = nil
        weights = nil
    }
}

extension AnimDocument {
    /// Makes a rig the group's main one. Layers in it with no rig of their own, or with its last one, bend with it.
    mutating func share(_ rig: UUID, in group: UUID) {
        let old = self.group(group)?.rig
        editGroup(group) { $0.rig = rig }
        for i in layers.indices where layers[i].group == group && layers[i].kind != .video && (layers[i].rig == nil || layers[i].rig == old) {
            layers[i].dropRig()
            layers[i].rig = rig
        }
        forgetUnusedRigs()
    }
    mutating func forgetUnusedRigs() {
        let used = Set(layers.compactMap(\.rig) + allGroups.compactMap(\.rig))
        rigs?.removeAll { !used.contains($0.id) }
    }
}
