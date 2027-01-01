import SwiftUI

extension StudioModel {
    /// Lets the timeline and the layer list slide to their new places.
    func smoothly(_ change: () -> Void) { withAnimation(.snappy(duration: 0.26), change) }

    /// Movement, effects and bones now act on the whole group.
    func activateGroup(_ id: UUID) {
        guard document.group(id) != nil, activeGroupID != id else { return }
        if activeLayer?.group != id, let top = document.members(of: id).last { activate(top.id) }
        finishSelection()
        finishPen()
        deselectShapes()
        let rig = activeRig?.id
        activeGroupID = id
        if activeRig?.id != rig { selectedBone = nil; showsRest = false }
        if tool.needsRig && activeRig == nil { tool = .move }
    }

    /// Box around everything drawn in a group at the playhead, before the group's own movement.
    /// `anyFrame` also looks at layers with nothing here, at the last thing they showed.
    func groupBox(_ id: UUID, anyFrame: Bool = false) -> CGRect? {
        if boxes.revision != renderer.revision { boxes = (renderer.revision, [:]) }
        var all = CGRect.null
        for l in document.members(of: id) where l.isVisible {
            guard let d = (l.exposure(at: currentFrame) ?? (anyFrame ? l.exposures.last : nil))?.drawing else { continue }
            let box: CGRect?
            if l.isVector { box = document.vectors[d]?.bounds } else {
                if boxes.all[d] == nil { boxes.all[d] = .some(renderer.bounds(of: d)) }
                box = boxes.all[d] ?? nil
            }
            if let box { all = all.union(box.applying(CGAffineTransform(document.ownMatrix(l, at: Double(currentFrame))))) }
        }
        return all.isNull ? nil : all
    }

    func makeGroup(_ layers: Set<UUID>) {
        var made: UUID?
        smoothly { edit("Group Layers") { made = $0.makeGroup(layers) } }
        if let made { activateGroup(made) }
    }

    func editGroup(_ id: UUID, _ name: String, _ change: (inout LayerGroup) -> Void) { edit(name) { $0.editGroup(id, change) } }

    /// Opening and closing is how the list looks, not a change to the film, so it isn't an undo step.
    func toggleOpen(_ id: UUID) {
        var next = document
        next.editGroup(id) { $0.isOpen.toggle() }
        smoothly { document = next }
    }

    func put(_ layer: UUID, in group: UUID?) { smoothly { edit(group == nil ? "Take Out of Group" : "Move to Group") { $0.put(layer, in: group) } } }

    func moveGroup(_ id: UUID, by step: Int) { smoothly { edit("Move Group") { $0.moveGroup(id, by: step) } } }

    func ungroup(_ id: UUID) {
        var kept = true
        smoothly { edit("Ungroup") { kept = $0.ungroup(id) } }
        if !kept { show("Layers that already moved by themselves kept only their own movement.") }
    }

    func deleteGroup(_ id: UUID) {
        guard document.layers.contains(where: { $0.group != id }) else { show("A film needs at least one layer."); return }
        finishSelection()
        smoothly { edit("Delete Group") { $0.layers.removeAll { $0.group == id } } }
    }

    func duplicateGroup(_ id: UUID) {
        finishSelection()
        guard let g = document.group(id), let top = document.layers.lastIndex(where: { $0.group == id }) else { return }
        var (copy, drawings) = document.only(id, name: g.name).renewed()
        for (old, new) in drawings where document.vectors[old] == nil { renderer.copyDrawing(from: old, to: new) }
        let made = copy.groups?.first?.id
        if let made { copy.editGroup(made) { $0.name += " copy" } }
        smoothly { edit("Duplicate Group") { $0.insert(copy, above: top, at: 0) } }
        refreshThumbnails(Set(drawings.values))
        if let made { activateGroup(made) }
    }

    /// Whether a layer in a group bends with the group's rig.
    func setBends(_ layer: UUID, with rig: UUID?) {
        guard let i = document.index(of: layer) else { return }
        edit(rig == nil ? "Remove Rig From Layer" : "Bend With Group") {
            $0.layers[i].dropRig()
            $0.layers[i].rig = rig
            $0.forgetUnusedRigs()
        }
    }
}
