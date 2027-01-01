import SwiftUI

struct EffectsPanel: View {
    @Bindable var model: StudioModel
    @Environment(\.showInPanel) private var showInPanel
    @State private var open: UUID?
    @State private var isNaming = false
    @State private var name = ""

    private var looks: [(name: String, effects: [Effect])] { model.stylesPicture ? EffectLooks.picture : EffectLooks.layer }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Effects on", selection: $model.stylesPicture) {
                Text(model.activeGroup?.name ?? model.activeLayer?.name ?? "Layer").tag(false)
                Text("Whole Picture").tag(true)
            }
            .pickerStyle(.segmented)
            HStack(spacing: 8) {
                Menu {
                    ForEach(Effect.Kind.groups, id: \.name) { group in
                        let kinds = group.kinds.filter { !model.stylesPicture || !$0.isForLayersOnly }
                        if !kinds.isEmpty {
                            Section(group.name) { ForEach(kinds) { k in Button(k.title, systemImage: k.symbol) { add(k) } } }
                        }
                    }
                } label: { wide("Add Effect", "plus", isMain: true) }
                Menu {
                    ForEach(looks, id: \.name) { l in Button(l.name) { model.addEffects(l.effects, l.name) } }
                    if !model.savedEffects.isEmpty {
                        Section("Saved") { ForEach(model.savedEffects) { s in Button(s.name) { model.addEffects(s.effects, s.name) } } }
                        Menu("Delete Saved Look") { ForEach(model.savedEffects) { s in Button(s.name, role: .destructive) { model.savedEffects.removeAll { $0.id == s.id } } } }
                    }
                } label: { wide("Looks", "wand.and.stars", isMain: false) }
            }
            if model.activeEffects.isEmpty {
                Text(model.stylesPicture ? "These change the finished picture, after the camera. The artwork underneath stays as you drew it." : model.activeGroupID != nil ? "These change the whole group as if it were one picture. The layers in it stay as they are." : "These change how this layer looks. The artwork underneath stays as you drew it.")
                    .font(.caption).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(model.activeEffects) { e in
                EffectCard(model: model, effect: e, isOpen: open == e.id) {
                    open = open == e.id ? nil : e.id
                    if open != nil { reveal(e.id) }
                }
                .id(e.id)
            }
            Theme.line.frame(height: 1)
            Toggle("Show effects while working", isOn: $model.showsEffects)
            HStack {
                Button("Copy") { model.copyEffects() }.disabled(model.activeEffects.isEmpty)
                Spacer()
                Button("Paste") { model.addEffects(model.copiedEffects, "Paste Effects") }.disabled(model.copiedEffects.isEmpty)
                Spacer()
                Button("Save Look") { name = ""; isNaming = true }.disabled(model.activeEffects.isEmpty)
            }
            .font(.footnote.weight(.medium))
        }
        .font(.subheadline)
        .alert("Save This Look", isPresented: $isNaming) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                let n = name.trimmingCharacters(in: .whitespaces)
                model.saveEffects(as: n.isEmpty ? "My Look" : n)
            }
        }
    }

    private func add(_ kind: Effect.Kind) {
        model.addEffect(kind)
        open = model.activeEffects.last?.id
        if let open { reveal(open) }
    }

    /// Waits for the opened card to be laid out, so there is somewhere to scroll to.
    private func reveal(_ id: UUID) {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(120))
            showInPanel(id)
        }
    }

    private func wide(_ title: String, _ symbol: String, isMain: Bool) -> some View {
        Label(title, systemImage: symbol).fontWeight(.semibold).lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity, minHeight: 40)
            .foregroundStyle(isMain ? Theme.onAccent : Theme.text)
            .background(isMain ? Theme.accent : Theme.raised, in: RoundedRectangle(cornerRadius: 9))
    }
}

/// One effect in the stack: tap its name to open its settings.
private struct EffectCard: View {
    let model: StudioModel
    let effect: Effect
    let isOpen: Bool
    let toggle: () -> Void
    @State private var channel = "m"

    private var now: Effect.Resolved { effect.at(Double(model.currentFrame)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Button(action: toggle) {
                    HStack(spacing: 8) {
                        Image(systemName: effect.kind.symbol).font(.footnote).frame(width: 18).foregroundStyle(Theme.accent)
                        Text(effect.kind.title).fontWeight(.medium).lineLimit(1)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.caption2.weight(.bold)).foregroundStyle(Theme.dim).rotationEffect(.degrees(isOpen ? 90 : 0))
                    }
                    .frame(minHeight: 40).contentShape(Rectangle())
                }
                .buttonStyle(PressStyle())
                IconButton(title: effect.isOn ? "Turn off \(effect.kind.title)" : "Turn on \(effect.kind.title)", symbol: effect.isOn ? "eye" : "eye.slash", size: 32) {
                    model.editEffect(effect.id, "Turn Effect On or Off") { $0.isOn.toggle() }
                }
                Menu {
                    Button("Move Up", systemImage: "arrow.up") { model.moveEffect(effect.id, by: -1) }
                    Button("Move Down", systemImage: "arrow.down") { model.moveEffect(effect.id, by: 1) }
                    Button("Reset", systemImage: "arrow.counterclockwise") { model.editEffect(effect.id, "Reset Effect") { e in e.values = [:]; e.colors = e.kind.startColors; e.keys = [] } }
                    Button("Delete", systemImage: "trash", role: .destructive) { model.editEffects("Delete Effect") { $0.removeAll { $0.id == effect.id } } }
                } label: { Image(systemName: "ellipsis").frame(width: 30, height: 32).contentShape(Rectangle()) }
                .accessibilityLabel("\(effect.kind.title) options")
            }
            if isOpen { settings.padding(.bottom, 10) }
        }
        .padding(.horizontal, 10)
        .background(Theme.raised.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
        .opacity(effect.isOn ? 1 : 0.55)
    }

    @ViewBuilder private var settings: some View {
        if effect.kind == .curves { curves } else {
            ForEach(effect.kind.settings) { s in
                LabeledSlider(title: s.title, value: Binding { now[s.id] } set: { v in model.editEffect(effect.id, s.title, live: true) { $0.set(at: model.currentFrame) { values, _ in values[s.id] = v } } },
                              range: s.range, curved: s.curved, format: s.text, onEnd: { model.endLiveEdit("Change \(effect.kind.title)") })
            }
        }
        ForEach(effect.kind.colorTitles.indices, id: \.self) { i in
            ColorPicker(effect.kind.colorTitles[i], selection: Binding { Color(now.color(i)) } set: { c in
                let new = RGBA(c)
                model.editEffect(effect.id, "Effect Color") { $0.set(at: model.currentFrame) { _, colors in
                    while colors.count <= i { colors.append(now.color(colors.count)) }
                    colors[i] = new
                } }
            }, supportsOpacity: false)
        }
        if effect.kind == .removeColor {
            Button("Use Current Color") {
                let c = model.color
                model.editEffect(effect.id, "Effect Color") { $0.set(at: model.currentFrame) { _, colors in colors = [c] } }
            }
            .font(.footnote.weight(.medium))
        }
        animation
    }

    @ViewBuilder private var animation: some View {
        let hasKey = effect.keys.contains { $0.frame == model.currentFrame }
        HStack {
            Button { model.editEffect(effect.id, hasKey ? "Delete Effect Key" : "Add Effect Key") { $0.toggleKey(at: model.currentFrame) } } label: {
                Label(hasKey ? "Delete Key" : (effect.keys.isEmpty ? "Animate" : "Add Key"), systemImage: hasKey ? "diamond.fill" : "diamond").font(.footnote.weight(.semibold))
                    .padding(.horizontal, 12).frame(minHeight: 34).background(Theme.raised, in: RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(PressStyle())
            Spacer()
            if let k = effect.keys.last(where: { $0.frame <= model.currentFrame }), k.id != effect.keys.last?.id {
                Menu(k.ease.name) {
                    ForEach(Ease.presets, id: \.name) { p in
                        Button(p.name) { model.editEffect(effect.id, "Effect Timing") { e in if let i = e.keys.firstIndex(where: { $0.id == k.id }) { e.keys[i].ease = p.ease } } }
                    }
                }
                .font(.footnote)
                .accessibilityLabel("Timing to next key")
            }
        }
        if effect.keys.count == 1 {
            Text("Move the playhead and change a setting to add the next key.").font(.caption).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Curves

    private static func spot(_ x: Double, _ y: Double, in size: CGSize) -> CGPoint {
        CGPoint(x: Double(size.width) * x, y: Double(size.height) * (1 - y))
    }

    private var tint: Color { ["r": Color(red: 0.95, green: 0.4, blue: 0.38), "g": Color(red: 0.42, green: 0.82, blue: 0.48), "b": Color(red: 0.45, green: 0.62, blue: 1)][channel] ?? .white }

    @ViewBuilder private var curves: some View {
        Picker("Channel", selection: $channel) {
            Text("All").tag("m")
            Text("Red").tag("r")
            Text("Green").tag("g")
            Text("Blue").tag("b")
        }
        .pickerStyle(.segmented)
        GeometryReader { g in
            let line = Effect.Curve(now, channel)
            Canvas { context, size in
                for i in 1..<4 {
                    let x = size.width * CGFloat(i) / 4, y = size.height * CGFloat(i) / 4
                    context.stroke(Path { $0.move(to: CGPoint(x: x, y: 0)); $0.addLine(to: CGPoint(x: x, y: size.height)); $0.move(to: CGPoint(x: 0, y: y)); $0.addLine(to: CGPoint(x: size.width, y: y)) }, with: .color(.white.opacity(0.08)))
                }
                context.stroke(Path { p in
                    for i in 0...80 {
                        let t = Double(i) / 80
                        let q = Self.spot(t, line.value(t), in: size)
                        if i == 0 { p.move(to: q) } else { p.addLine(to: q) }
                    }
                }, with: .color(tint), lineWidth: 2)
                for i in 0..<5 {
                    let q = Self.spot(Double(i) / 4, line.y[i], in: size)
                    context.fill(Path(ellipseIn: CGRect(x: q.x - 6, y: q.y - 6, width: 12, height: 12)), with: .color(tint))
                }
            }
            .contentShape(Rectangle())
            .highPriorityGesture(DragGesture(minimumDistance: 0)
                .onChanged { d in
                    let across: CGFloat = d.startLocation.x / g.size.width * 4
                    let up: CGFloat = 1 - d.location.y / g.size.height
                    let i = min(4, max(0, Int(across.rounded())))
                    let v: Double = min(max(Double(up), 0), 1)
                    let id = "\(channel)\(i)"
                    model.editEffect(effect.id, "Curves", live: true) { $0.set(at: model.currentFrame) { values, _ in values[id] = v } }
                }
                .onEnded { _ in model.endLiveEdit("Curves") })
        }
        .frame(height: 170)
        .padding(7)
        .background(Theme.backdrop, in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement()
        .accessibilityLabel("Color curve")
        Text("Left is dark, right is light. Drag up to brighten.").font(.caption).foregroundStyle(Theme.dim)
    }
}
