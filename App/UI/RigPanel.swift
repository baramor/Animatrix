import SwiftUI

struct RigPanel: View {
    @Bindable var model: StudioModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let g = model.activeGroup { Label(g.name, systemImage: "folder.fill").fontWeight(.semibold) }
            if let rig = model.activeRig { controls(rig) } else { start }
        }
        .font(.subheadline)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
    }

    private func wide(_ title: String, _ symbol: String, isMain: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).fontWeight(.semibold).frame(maxWidth: .infinity, minHeight: 40)
                .foregroundStyle(isMain ? Theme.onAccent : Theme.text)
                .background(isMain ? Theme.accent : Theme.raised, in: RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(PressStyle())
    }

    // MARK: No rig yet

    @ViewBuilder private var start: some View {
        if model.activeGroupID == nil, let layer = model.activeLayer, let g = model.document.group(of: layer), let rig = g.rig {
            note("“\(g.name)” has a rig, and this layer doesn't bend with it.")
            wide("Bend With Group", "figure.walk", isMain: true) { model.setBends(layer.id, with: rig) }
            Theme.line.frame(height: 1)
        }
        note(model.activeGroupID != nil ? "One skeleton for the whole group. Every layer in it bends with the same bones, and you can choose which ones do." : "Put bones in a drawing, then pose it like a puppet. The app bends the artwork, so you don't redraw each frame.")
        wide("Person Skeleton", "figure.stand", isMain: true) { model.addPersonRig() }
        wide("Start With No Bones", "plus") { model.addRig() }
        if !model.document.usedRigs.isEmpty {
            Menu("Use This Film's Rig") { ForEach(model.document.usedRigs) { r in Button(r.name) { model.joinRig(r.id) } } }
            note("For a character split over several layers, such as an arm that passes in front of the body.")
        }
        if !model.savedRigs.isEmpty {
            Menu("Use a Saved Rig") {
                ForEach(model.savedRigs) { s in Button(s.rig.name) { model.useSavedRig(s) } }
                Divider()
                Menu("Delete Saved Rig") { ForEach(model.savedRigs) { s in Button(s.rig.name, role: .destructive) { model.savedRigs.removeAll { $0.id == s.id } } } }
            }
        }
    }

    // MARK: With a rig

    @ViewBuilder private func controls(_ rig: Rig) -> some View {
        Picker("Work on", selection: Binding { model.tool.needsRig ? model.tool : .pose } set: { model.tool = $0 }) {
            Text("Bones").tag(Tool.bones)
            Text("Pose").tag(Tool.pose)
            Text("Weights").tag(Tool.weights)
        }
        .pickerStyle(.segmented)
        switch model.tool {
        case .bones: bones(rig)
        case .weights: weights(rig)
        default: pose(rig)
        }
        if let g = model.activeGroup { children(g, rig) }
        Theme.line.frame(height: 1)
        Button("Save Rig for Other Films") { model.saveRig() }
        Button(model.activeGroupID != nil ? "Remove Rig From Group" : "Remove Rig From This Layer", role: .destructive) { model.leaveRig() }
    }

    /// Who in the group bends, and with which bones.
    @ViewBuilder private func children(_ g: LayerGroup, _ rig: Rig) -> some View {
        Theme.line.frame(height: 1)
        Text("Layers That Bend").fontWeight(.semibold)
        ForEach(model.document.members(of: g.id).reversed().filter { !$0.isVideo && $0.colors == nil }) { l in
            HStack(spacing: 8) {
                Toggle(l.name, isOn: Binding { l.rig == rig.id } set: { model.setBends(l.id, with: $0 ? rig.id : nil) }).lineLimit(1)
                if l.rig == rig.id, !rig.bones.isEmpty {
                    let own = l.rigBones ?? []
                    Menu(own.isEmpty ? "All bones" : (own.count == 1 ? rig.bone(own[0])?.name ?? "1 bone" : "\(own.count) bones")) {
                        Button("All Bones") { model.setBones([], of: l.id) }
                        ForEach(rig.bones) { b in
                            Button { model.setBones(own.contains(b.id) ? own.filter { $0 != b.id } : own + [b.id], of: l.id) } label: {
                                if own.contains(b.id) { Label(b.name, systemImage: "checkmark") } else { Text(b.name) }
                            }
                        }
                    }
                    .menuActionDismissBehavior(.disabled)
                    .font(.footnote).lineLimit(1)
                    .accessibilityLabel("Bones for \(l.name)")
                }
            }
        }
        note("Give an arm's layer only the arm's bones, and the body won't pull on it.")
    }

    private func bone(_ rig: Rig) -> Bone? { model.selectedBone.flatMap { rig.bone($0) } }

    private func bonePicker(_ rig: Rig) -> some View {
        LabeledContent("Bone") {
            Picker("Bone", selection: $model.selectedBone) {
                Text("None").tag(UUID?.none)
                ForEach(rig.bones) { Text($0.name).tag(UUID?.some($0.id)) }
            }
        }
    }

    @ViewBuilder private func bones(_ rig: Rig) -> some View {
        Picker("Dragging", selection: $model.addsBones) {
            Text("Add bones").tag(true)
            Text("Adjust joints").tag(false)
        }
        .pickerStyle(.segmented)
        note(model.addsBones ? "Drag along a body part to add a bone. Start at the end of another bone to attach to it." : "Drag any joint to line it up. The drawing doesn't move while you do this.")
        if !rig.bones.isEmpty { bonePicker(rig) }
        if let b = bone(rig) {
            TextField("Bone name", text: Binding { b.name } set: { v in model.editBone("Rename Bone", live: true) { $0.name = v } })
                .padding(.horizontal, 10).frame(height: 36).background(Theme.raised, in: RoundedRectangle(cornerRadius: 8))
                .onSubmit { model.endLiveEdit("Rename Bone") }
            LabeledContent("Attached to") {
                Picker("Attached to", selection: Binding { b.parent } set: { p in model.editRig("Attach Bone") { $0.setParent(p, of: b.id) } }) {
                    Text("Nothing").tag(UUID?.none)
                    ForEach(rig.bones.filter { $0.id != b.id && !rig.isAncestor(b.id, of: $0.id) }) { Text($0.name).tag(UUID?.some($0.id)) }
                }
            }
            Toggle("Limit how far it turns", isOn: Binding { b.minAngle != nil } set: { on in model.editBone("Turn Limit") { $0.minAngle = on ? -90 : nil; $0.maxAngle = on ? 90 : nil } })
            if let lo = b.minAngle, let hi = b.maxAngle {
                LabeledSlider(title: "Least", value: Binding { lo } set: { v in model.editBone("Turn Limit", live: true) { $0.minAngle = min(v, 0) } }, range: -180...0, format: { "\(Int($0.rounded()))°" }, onEnd: { model.endLiveEdit("Turn Limit") })
                LabeledSlider(title: "Most", value: Binding { hi } set: { v in model.editBone("Turn Limit", live: true) { $0.maxAngle = max(v, 0) } }, range: 0...180, format: { "\(Int($0.rounded()))°" }, onEnd: { model.endLiveEdit("Turn Limit") })
            }
            LabeledContent("Turns with") {
                Picker("Turns with", selection: Binding { b.follows } set: { f in model.editBone("Turn With") { $0.follows = f } }) {
                    Text("Nothing").tag(UUID?.none)
                    ForEach(rig.bones.filter { $0.id != b.id && $0.follows != b.id }) { Text($0.name).tag(UUID?.some($0.id)) }
                }
            }
            if b.follows != nil {
                LabeledSlider(title: "By how much", value: Binding { b.followAmount } set: { v in model.editBone("Turn With", live: true) { $0.followAmount = v } }, range: -1...1, onEnd: { model.endLiveEdit("Turn With") })
            }
            Button("Delete Bone", role: .destructive) { model.deleteBone() }
        }
        if model.activeGroupID == nil, let layer = model.activeLayer, !rig.bones.isEmpty {
            Theme.line.frame(height: 1)
            Menu("Bones That Move This Layer: \(layer.rigBones.map { "\($0.count)" } ?? "All")") {
                Button("All Bones") { model.setLayerBones([]) }
                Divider()
                ForEach(rig.bones) { b in
                    Toggle(b.name, isOn: Binding { layer.rigBones?.contains(b.id) ?? false } set: { on in
                        var ids = layer.rigBones ?? []
                        if on { ids.append(b.id) } else { ids.removeAll { $0 == b.id } }
                        model.setLayerBones(ids)
                    })
                }
            }
        }
    }

    @ViewBuilder private func pose(_ rig: Rig) -> some View {
        let key = rig.keys.first { $0.frame == model.currentFrame }
        HStack(spacing: 4) {
            IconButton(title: "Previous pose", symbol: "chevron.left.2", size: 36) { model.jumpToRigKey(-1) }
            Button { model.toggleRigKey() } label: {
                Label(key == nil ? "Add Pose" : "Delete Pose", systemImage: key == nil ? "diamond" : "diamond.fill").fontWeight(.semibold).frame(maxWidth: .infinity, minHeight: 36)
                    .background(Theme.raised, in: RoundedRectangle(cornerRadius: 9))
            }
            .buttonStyle(PressStyle())
            IconButton(title: "Next pose", symbol: "chevron.right.2", size: 36) { model.jumpToRigKey(1) }
        }
        if rig.keys.isEmpty { note("Drag a hand, foot or bone to pose. Move the playhead and pose again, and the app fills in between.") }
        Menu {
            ForEach(RigLibrary.Move.allCases) { m in Button(m.title) { model.addMove(m) } }
        } label: {
            Label("Ready-Made Movement", systemImage: "figure.walk").fontWeight(.semibold).frame(maxWidth: .infinity, minHeight: 40)
                .foregroundStyle(Theme.onAccent).background(Theme.accent, in: RoundedRectangle(cornerRadius: 9))
        }
        Toggle("Repeat movement", isOn: Binding { rig.repeats } set: { v in model.editRig("Repeat Movement") { $0.repeats = v } }).disabled(rig.keys.count < 2)
        if let k = rig.keys.last(where: { $0.frame <= model.currentFrame }), k.id != rig.keys.last?.id {
            LabeledContent("Timing to next pose") {
                Menu(k.ease.name) {
                    ForEach(Ease.presets, id: \.name) { p in
                        Button(p.name) { model.editRig("Pose Timing") { r in if let i = r.keys.firstIndex(where: { $0.id == k.id }) { r.keys[i].ease = p.ease } } }
                    }
                }
            }
        }
        Theme.line.frame(height: 1)
        bonePicker(rig)
        if let b = bone(rig), let now = model.activeRigPose?[b.id] {
            LabeledSlider(title: "Turn", value: Binding { now.rotation } set: { v in model.setRigPose { r, p in r.keepingPins(p, except: b.id) { $0[b.id].rotation = b.limit(v) } } },
                          range: -180...180, format: { "\(Int($0.rounded()))°" }, onEnd: { model.endLiveEdit("Pose") })
            LabeledSlider(title: "Stretch", value: Binding { now.stretch } set: { v in model.setRigPose { r, p in r.keepingPins(p, except: b.id) { $0[b.id].stretch = v } } },
                          range: 0.3...2.5, onEnd: { model.endLiveEdit("Pose") })
        }
        Theme.line.frame(height: 1)
        HStack {
            Text("Saved Poses").fontWeight(.semibold)
            Spacer()
            IconButton(title: "Save this pose", symbol: "plus", size: 30) { model.savePose() }
        }
        ForEach(rig.poses) { p in
            Button { model.setRigPose("Use Pose", live: false) { _, _ in p.pose } } label: {
                Text(p.name).frame(maxWidth: .infinity, minHeight: 34, alignment: .leading).padding(.horizontal, 10).background(Theme.raised, in: RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(PressStyle())
            .contextMenu { Button("Delete Pose", systemImage: "trash", role: .destructive) { model.editRig("Delete Saved Pose") { $0.poses.removeAll { $0.id == p.id } } } }
        }
        Button("Back to Rest Pose") { model.setRigPose("Rest Pose", live: false) { _, _ in RigPose() } }
        Button("Swap Left and Right") { model.mirrorPose() }
        if !rig.keys.isEmpty { Button("Remove All Poses", role: .destructive) { model.editRig("Remove Poses") { $0.keys = []; $0.repeats = false } } }
    }

    @ViewBuilder private func weights(_ rig: Rig) -> some View {
        if let g = model.activeGroupID {
            note("Weights belong to one layer. Pick which one to paint.")
            ForEach(model.document.members(of: g).reversed().filter { $0.rig == rig.id && $0.colors == nil }) { l in
                wide(l.name, "paintbrush.pointed") { model.activate(l.id); model.tool = .weights }
            }
        }
        note("Red moves with the bone and blue doesn't. Paint only where something bends that shouldn't, or doesn't when it should.")
        bonePicker(rig)
        LabeledSlider(title: "Bend softness", value: Binding { rig.softness } set: { v in model.editRig("Bend Softness", live: true) { $0.softness = v } }, range: 0.3...8, format: { String(format: "%.1f", $0) }, onEnd: { model.endLiveEdit("Bend Softness") })
        if model.activeGroupID == nil, let i = model.activeLayerIndex, !(model.document.layers[i].weights ?? []).isEmpty {
            Button("Clear Painted Weights", role: .destructive) { model.edit("Clear Weights") { $0.layers[i].weights = nil } }
        }
    }
}

/// Quick options for the rig tool in hand.
struct RigBar: View {
    @Bindable var model: StudioModel

    var body: some View {
        if model.tool == .pose, let bone = model.selectedBone, let name = model.activeRig?.bone(bone)?.name {
            let isPlanted = model.activeRigPose?.pins.contains(bone) ?? false
            bar {
                Text(name).font(.subheadline.weight(.semibold)).padding(.horizontal, 10)
                button(isPlanted ? "Unplant" : "Plant", isOn: isPlanted) { model.togglePin(bone) }
                button("Bend limb", isOn: model.bendsLimbs) { model.bendsLimbs.toggle() }
            }
        } else if model.tool == .weights, let bone = model.selectedBone, let name = model.activeRig?.bone(bone)?.name {
            bar {
                Text(name).font(.subheadline.weight(.semibold)).padding(.horizontal, 10)
                button("Add", isOn: !model.paintsWeightAway) { model.paintsWeightAway = false }
                button("Take away", isOn: model.paintsWeightAway) { model.paintsWeightAway = true }
                Slider(value: $model.weightRadius, in: 8...300).frame(width: 120).padding(.horizontal, 8).accessibilityLabel("Brush size")
            }
        } else if model.tool == .bones, model.selectedBone != nil {
            bar { IconButton(title: "Delete bone", symbol: "trash") { model.deleteBone() }.keyboardShortcut(.delete, modifiers: []) }
        }
    }

    private func button(_ title: String, isOn: Bool, _ action: @escaping () -> Void) -> some View {
        Button(title, action: action).font(.subheadline).padding(.horizontal, 12).frame(height: 40)
            .foregroundStyle(isOn ? Theme.onAccent : Theme.text)
            .background(isOn ? Theme.accent : .clear, in: RoundedRectangle(cornerRadius: 9))
            .buttonStyle(PressStyle())
            .accessibilityAddTraits(isOn ? .isSelected : [])
    }
    private func bar<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        HStack(spacing: 2, content: content).padding(5)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 14))
            .shadow(color: .black.opacity(0.4), radius: 14, y: 5)
    }
}
