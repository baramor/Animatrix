import SwiftUI

extension Effect {
    var asMotion: Motion { Motion(keys: keys.map { Keyframe(id: $0.id, frame: $0.frame, pose: Pose(), ease: $0.ease) }) }

    /// Takes back timing changed through `asMotion`.
    mutating func retime(_ m: Motion) {
        let old = keys
        // With no keys left, the effect stays as it last looked.
        if m.keys.isEmpty, let k = old.first { values = k.values; colors = k.colors }
        keys = m.keys.compactMap { k in
            old.first { $0.id == k.id }.map { EffectKey(id: k.id, frame: k.frame, values: $0.values, colors: $0.colors, ease: k.ease) }
        }.sorted { $0.frame < $1.frame }
    }
}

extension StudioModel {
    var effectOwner: EffectOwner { stylesPicture ? .picture : activeGroupID.map { .group($0) } ?? .layer(activeLayerID) }
    var activeEffects: [Effect] { document.effects(of: effectOwner) }

    func editEffects(_ name: String, live: Bool = false, _ change: (inout [Effect]) -> Void) {
        let owner = effectOwner
        if !stylesPicture, activeGroupID == nil, let l = activeLayer, document.isLocked(l) { show("“\(l.name)” is locked."); return }
        if !stylesPicture, let g = activeGroup, g.isLocked { show("“\(g.name)” is locked."); return }
        var list = document.effects(of: owner)
        change(&list)
        let new = list
        if live { editLive { $0.setEffects(new, of: owner) } } else { edit(name) { $0.setEffects(new, of: owner) } }
        if !showsEffects { showsEffects = true }
    }

    func addEffect(_ kind: Effect.Kind) { editEffects("Add \(kind.title)") { $0.append(Effect(kind)) } }
    func addEffects(_ list: [Effect], _ name: String) {
        let usable = list.copied.filter { !stylesPicture || !$0.kind.isForLayersOnly }
        guard !usable.isEmpty else { show("Those effects only work on layers."); return }
        editEffects(name) { $0 += usable }
    }

    func editEffect(_ id: UUID, _ name: String, live: Bool = false, _ change: (inout Effect) -> Void) {
        editEffects(name, live: live) { list in if let i = list.firstIndex(where: { $0.id == id }) { change(&list[i]) } }
    }

    func moveEffect(_ id: UUID, by delta: Int) {
        guard let i = activeEffects.firstIndex(where: { $0.id == id }), activeEffects.indices.contains(i + delta) else { return }
        editEffects("Reorder Effects") { $0.swapAt(i, i + delta) }
    }

    func copyEffects() {
        copiedEffects = activeEffects
        show("Effects copied. Paste them on another layer.")
    }

    func saveEffects(as name: String) {
        guard !activeEffects.isEmpty else { return }
        savedEffects.append(SavedEffects(name: name, effects: activeEffects.map { e in
            // A saved look keeps its style but not the timing of this film.
            var e = e
            if let k = e.keys.last { e.values = k.values; e.colors = k.colors; e.keys = [] }
            return e
        }))
        show("“\(name)” saved. Find it under Looks in any film.")
    }
}
