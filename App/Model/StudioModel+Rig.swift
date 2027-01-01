import SwiftUI

/// A rig kept for use in other films, with the box it was built around.
struct SavedRig: Codable, Identifiable {
    var id = UUID()
    var rig: Rig
    var box: CGRect
}

extension Rig {
    /// Keys as plain timing, so the timeline can treat a rig like any other movement.
    var asMotion: Motion { Motion(keys: keys.map { Keyframe(id: $0.id, frame: $0.frame, pose: Pose(), ease: $0.ease) }) }

    /// Takes back timing changed through `asMotion`.
    mutating func retime(_ m: Motion) {
        let old = keys
        keys = m.keys.compactMap { k in
            old.first { $0.id == k.id }.map { RigKey(id: k.id, frame: k.frame, pose: $0.pose, ease: k.ease) }
        }.sorted { $0.frame < $1.frame }
    }
}

extension StudioModel {
    /// The group's rig while a group is picked, otherwise the layer's.
    var activeRig: Rig? { activeGroup.map { document.rigIndex($0.rig).map { document.rigs![$0] } } ?? activeLayer.flatMap { document.rig(for: $0) } }
    var activeRigPose: RigPose? { activeRig?.pose(at: Double(currentFrame)) }
    var restingRig: UUID? { tool == .bones || tool == .weights || showsRest ? activeRig?.id : nil }

    /// Changes the active layer's rig.
    func editRig(_ name: String, live: Bool = false, _ change: (inout Rig) -> Void) {
        guard let layer = activeLayer, let i = document.rigIndex(activeRig?.id) else { return }
        if document.isLocked(layer) { show("“\(layer.name)” is locked."); return }
        if live { editLive { change(&$0.rigs![i]) } } else { edit(name) { change(&$0.rigs![i]) } }
    }

    // MARK: Setting up

    private var rigBox: CGRect {
        let page = CGRect(x: 0, y: 0, width: document.width, height: document.height)
        if let g = activeGroupID { return groupBox(g, anyFrame: true).flatMap { $0.width > 4 && $0.height > 4 ? $0 : nil } ?? page.insetBy(dx: page.width * 0.3, dy: page.height * 0.1) }
        if let d = activeExposure?.drawing, let b = drawingBounds(d), b.width > 4, b.height > 4 { return b }
        return page.insetBy(dx: page.width * 0.3, dy: page.height * 0.1)
    }

    private func attach(_ rig: Rig, _ name: String) {
        guard let i = activeLayerIndex else { return }
        if document.isLocked(document.layers[i]) { show("“\(document.layers[i].name)” is locked."); return }
        let group = activeGroupID
        edit(name) {
            $0.rigs = ($0.rigs ?? []) + [rig]
            if let group { $0.share(rig.id, in: group); return }
            $0.layers[i].rig = rig.id
            $0.layers[i].rigBones = nil
            $0.layers[i].weights = nil
        }
        selectedBone = nil
        tool = .bones
    }

    func addRig() {
        attach(Rig(name: activeGroup?.name ?? activeLayer?.name ?? "Character"), "Add Rig")
        addsBones = true
    }

    func addPersonRig() {
        attach(RigLibrary.person(in: rigBox), "Add Skeleton")
        addsBones = false
        show("Drag the joints to line them up with your drawing.")
    }

    /// Lets the active layer be moved by a rig another layer already uses.
    func joinRig(_ id: UUID) {
        guard let i = activeLayerIndex else { return }
        let group = activeGroupID
        edit("Join Rig") { if let group { $0.share(id, in: group) } else { $0.layers[i].rig = id } }
        tool = .pose
    }

    func leaveRig() {
        guard let i = activeLayerIndex else { return }
        if let g = activeGroup, let rig = g.rig {
            edit("Remove Rig From Group") { d in
                d.editGroup(g.id) { $0.rig = nil }
                for n in d.layers.indices where d.layers[n].group == g.id && d.layers[n].rig == rig { d.layers[n].dropRig() }
                d.forgetUnusedRigs()
            }
            return
        }
        edit("Remove Rig From Layer") {
            $0.layers[i].dropRig()
            $0.forgetUnusedRigs()
        }
    }

    func saveRig() {
        guard let rig = activeRig else { return }
        savedRigs.append(SavedRig(rig: rig, box: rigBox))
        show("“\(rig.name)” saved with its poses and movement. Use it from the Rig panel in any film.")
    }

    /// Fits a saved rig to the drawing on this layer.
    func useSavedRig(_ saved: SavedRig) {
        var rig = saved.rig
        rig.id = UUID()
        let from = saved.box, to = rigBox
        let sx = Double(to.width / max(1, from.width)), sy = Double(to.height / max(1, from.height))
        rig.transform(Affine(a: sx, d: sy, tx: Double(to.minX) - Double(from.minX) * sx, ty: Double(to.minY) - Double(from.minY) * sy))
        attach(rig, "Use Saved Rig")
        addsBones = false
    }

    // MARK: Bones

    func addBone(from a: CGPoint, to b: CGPoint, parent: UUID?) {
        let n = (activeRig?.bones.count ?? 0) + 1
        let bone = Bone(name: "Bone \(n)", parent: parent, x: Double(a.x), y: Double(a.y), tipX: Double(b.x), tipY: Double(b.y))
        editRig("Add Bone") { $0.add(bone) }
        selectedBone = bone.id
    }

    func editBone(_ name: String, live: Bool = false, _ change: (inout Bone) -> Void) {
        guard let id = selectedBone else { return }
        editRig(name, live: live) { rig in if let i = rig.bones.firstIndex(where: { $0.id == id }) { change(&rig.bones[i]) } }
    }

    func deleteBone() {
        guard let id = selectedBone else { return }
        selectedBone = nil
        editRig("Delete Bone") { $0.remove(id) }
    }

    /// Which bones may move this layer; empty means all of them.
    func setLayerBones(_ ids: [UUID]) {
        setBones(ids, of: activeLayerID)
    }
    func setBones(_ ids: [UUID], of layer: UUID) { editLayer(layer, "Bones for Layer") { $0.rigBones = ids.isEmpty ? nil : ids }
    }

    // MARK: Posing

    /// Changes the pose at the playhead, adding a key if there isn't one, and keeps the artwork on screen that long.
    func setRigPose(_ name: String = "Pose", live: Bool = true, _ change: (Rig, RigPose) -> RigPose) {
        guard let rig = activeRig, let layer = activeLayer else { return }
        if document.isLocked(layer) { show("“\(layer.name)” is locked."); return }
        let frame = currentFrame, pose = change(rig, rig.pose(at: Double(frame)))
        func apply(_ doc: inout AnimDocument) {
            guard let i = doc.rigIndex(rig.id) else { return }
            doc.rigs![i].set(pose, at: frame)
            for l in doc.layers.indices where doc.layers[l].rig == rig.id { doc.layers[l].holdLast(through: frame) }
        }
        if live { editLive(apply) } else { edit(name, apply) }
    }

    func toggleRigKey() {
        guard let rig = activeRig else { return }
        if let k = rig.keys.first(where: { $0.frame == currentFrame }) {
            editRig("Delete Pose Key") { $0.keys.removeAll { $0.id == k.id } }
        } else { setRigPose("Add Pose Key", live: false) { $1 } }
    }

    func jumpToRigKey(_ direction: Int) {
        stop()
        let frames = activeRig?.keys.map(\.frame) ?? []
        if let f = direction > 0 ? frames.first(where: { $0 > currentFrame }) : frames.last(where: { $0 < currentFrame }) { go(to: f) }
    }

    func togglePin(_ bone: UUID) {
        setRigPose("Plant", live: false) { _, p in
            var p = p
            if p.pins.contains(bone) { p.pins.remove(bone) } else { p.pins.insert(bone) }
            return p
        }
    }

    func savePose() {
        guard let pose = activeRigPose, let n = activeRig?.poses.count else { return }
        editRig("Save Pose") { $0.poses.append(NamedPose(name: "Pose \(n + 1)", pose: pose)) }
    }

    /// Swaps left and right limbs, for the other half of a step.
    func mirrorPose() {
        setRigPose("Mirror Pose", live: false) { rig, p in
            var out = p
            for b in rig.bones {
                guard let role = b.role else { continue }
                let other = role.hasSuffix(".L") ? String(role.dropLast(2)) + ".R" : (role.hasSuffix(".R") ? String(role.dropLast(2)) + ".L" : nil)
                if let other, let o = rig.bone(role: other) { out[b.id] = p[o.id] }
            }
            return out
        }
    }

    /// Lays down a ready-made movement from the playhead on.
    func addMove(_ move: RigLibrary.Move) {
        guard let rig = activeRig, let layer = activeLayer else { return }
        if document.isLocked(layer) { show("“\(layer.name)” is locked."); return }
        let start = currentFrame, new = RigLibrary.keys(move, for: rig, start: start, fps: document.fps)
        guard new.contains(where: { !$0.pose.isRest }), let end = new.last?.frame else {
            show("Ready-made movements need the person skeleton.")
            return
        }
        edit(move.title) { doc in
            guard let i = doc.rigIndex(rig.id) else { return }
            doc.rigs![i].keys = (doc.rigs![i].keys.filter { $0.frame < start || (!move.repeats && $0.frame > end) } + new).sorted { $0.frame < $1.frame }
            doc.rigs![i].repeats = move.repeats
            for l in doc.layers.indices where doc.layers[l].rig == rig.id { doc.layers[l].holdLast(through: end) }
        }
        tool = .pose
    }
}
