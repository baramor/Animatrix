import SwiftUI

// MARK: Color

struct ColorPanel: View {
    @Bindable var model: StudioModel
    /// Kept here so hue survives when a color passes through gray or black.
    @State private var hsb = SIMD3<Double>(0, 0, 0)
    @State private var hex = ""

    private func pull() {
        hex = model.color.hex
        guard RGBA(h: hsb.x, s: hsb.y, b: hsb.z).hex != model.color.hex else { return }
        let c = model.color.hsb
        hsb = SIMD3(c.s == 0 ? hsb.x : c.h, c.s, c.b)
    }
    private func push() { model.color = RGBA(h: min(hsb.x, 0.9999), s: hsb.y, b: hsb.z) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            GeometryReader { g in
                ZStack(alignment: .topLeading) {
                    Color(RGBA(h: hsb.x, s: 1, b: 1))
                    LinearGradient(colors: [.white, .white.opacity(0)], startPoint: .leading, endPoint: .trailing)
                    LinearGradient(colors: [.black.opacity(0), .black], startPoint: .top, endPoint: .bottom)
                    knob.position(x: hsb.y * g.size.width, y: (1 - hsb.z) * g.size.height)
                }
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged {
                    hsb.y = min(max($0.location.x / g.size.width, 0), 1)
                    hsb.z = 1 - min(max($0.location.y / g.size.height, 0), 1)
                    push()
                })
            }
            .frame(height: 170)
            .accessibilityLabel("Saturation and brightness")

            GeometryReader { g in
                ZStack {
                    LinearGradient(colors: (0...6).map { Color(RGBA(h: Double($0 % 6) / 6, s: 1, b: 1)) }, startPoint: .leading, endPoint: .trailing)
                        .clipShape(Capsule())
                    knob.position(x: hsb.x * g.size.width, y: g.size.height / 2)
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged {
                    hsb.x = min(max($0.location.x / g.size.width, 0), 1)
                    push()
                })
            }
            .frame(height: 22)
            .accessibilityLabel("Hue")

            HStack {
                RoundedRectangle(cornerRadius: 8).fill(Color(model.color)).frame(height: 36)
                TextField("Hex", text: $hex)
                    .font(.system(.callout, design: .monospaced))
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .padding(.horizontal, 10).frame(width: 104, height: 36)
                    .background(Theme.raised, in: RoundedRectangle(cornerRadius: 8))
                    .onSubmit { if let c = RGBA(hex: hex) { model.color = c } else { hex = model.color.hex } }
            }
            if !model.recentColors.isEmpty {
                Text("Recent").font(.footnote).foregroundStyle(Theme.dim)
                grid(model.recentColors) { _ in }
            }
            HStack {
                Text("Swatches").font(.footnote).foregroundStyle(Theme.dim)
                Spacer()
                IconButton(title: "Add this color", symbol: "plus", size: 30) {
                    if !model.swatches.contains(model.color) { model.swatches.append(model.color) }
                }
            }
            grid(model.swatches) { c in
                Button("Remove Swatch", systemImage: "trash", role: .destructive) { model.swatches.removeAll { $0 == c } }
            }
        }
        .onAppear(perform: pull)
        .onChange(of: model.color) { pull() }
    }

    private var knob: some View {
        Circle().strokeBorder(.white, lineWidth: 3).frame(width: 22, height: 22).shadow(color: .black.opacity(0.6), radius: 2)
    }

    private func grid<Menu: View>(_ colors: [RGBA], @ViewBuilder menu: @escaping (RGBA) -> Menu) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 7), spacing: 5) {
            ForEach(colors, id: \.self) { c in
                Button { model.color = c } label: {
                    RoundedRectangle(cornerRadius: 7).fill(Color(c)).frame(height: 32)
                        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(c == model.color ? Theme.accent : Theme.line, lineWidth: c == model.color ? 2.5 : 1))
                }
                .buttonStyle(PressStyle())
                .contextMenu { menu(c) }
                .accessibilityLabel("Color \(c.hex)")
            }
        }
    }
}

// MARK: Brushes

struct BrushPanel: View {
    @Bindable var model: StudioModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if model.isErasing {
                Text("Eraser").font(.headline)
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                    ForEach(model.brushes) { b in
                        Button {
                            model.brushID = b.id
                            if model.tool.shape == nil { model.tool = .brush }
                        } label: {
                            VStack(spacing: 5) {
                                Image(systemName: b.symbol).font(.system(size: 18))
                                Text(b.name).font(.caption2).lineLimit(1).minimumScaleFactor(0.8)
                            }
                            .frame(maxWidth: .infinity, minHeight: 56)
                            .foregroundStyle(model.brushID == b.id ? Theme.onAccent : Theme.text)
                            .background(model.brushID == b.id ? Theme.accent : Theme.raised, in: RoundedRectangle(cornerRadius: 9))
                        }
                        .buttonStyle(PressStyle())
                    }
                }
                TextField("Brush name", text: $model.brush.name)
                    .padding(.horizontal, 10).frame(height: 36)
                    .background(Theme.raised, in: RoundedRectangle(cornerRadius: 8))
            }
            HStack {
                if !model.isErasing { Button("Duplicate") { model.addBrushCopy() } }
                Spacer()
                if model.isPreset(model.brush) {
                    Button("Reset") { model.resetBrush() }
                } else {
                    Button("Delete", role: .destructive) { model.deleteBrush(model.brushID) }
                }
            }
            .font(.footnote.weight(.medium))

            if !model.brush.isPixel {
                group("Tip") {
                    LabeledSlider(title: "Hardness", value: $model.brush.hardness)
                    LabeledSlider(title: "Roundness", value: $model.brush.roundness, range: 0.1...1)
                    LabeledSlider(title: "Spacing", value: $model.brush.spacing, range: 0.02...1.5)
                    LabeledSlider(title: "Flow", value: $model.brush.flow, range: 0.02...1)
                    LabeledContent("Angle") {
                        Picker("Angle", selection: $model.brush.angle) {
                            Text("Fixed").tag(Brush.Angle.fixed)
                            Text("Follows stroke").tag(Brush.Angle.followsStroke)
                            Text("Follows pencil").tag(Brush.Angle.followsPencil)
                            Text("Random").tag(Brush.Angle.random)
                        }
                    }
                    .font(.footnote)
                }
                group("Pressure and tilt") {
                    LabeledSlider(title: "Pressure to size", value: $model.brush.pressureSize)
                    LabeledSlider(title: "Pressure to flow", value: $model.brush.pressureFlow)
                    LabeledSlider(title: "Tilt to size", value: $model.brush.tiltSize, range: 0...5)
                    LabeledSlider(title: "Tilt to flow", value: $model.brush.tiltFlow)
                }
                group("Texture") {
                    LabeledSlider(title: "Paper grain", value: $model.brush.grain)
                    LabeledSlider(title: "Grain size", value: $model.brush.grainScale, range: 0.5...8) { String(format: "%.1f px", $0) }
                    LabeledSlider(title: "Wet edge", value: $model.brush.wetEdge)
                    LabeledSlider(title: "Scatter", value: $model.brush.scatter, range: 0...2)
                    LabeledSlider(title: "Size variation", value: $model.brush.sizeJitter)
                    LabeledSlider(title: "Flow variation", value: $model.brush.flowJitter)
                }
            }
            group("Line") { LabeledSlider(title: "Stabilization", value: $model.brush.stabilization, range: 0...0.95) }
        }
    }

    private func group<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Theme.line.frame(height: 1)
            Text(title).font(.subheadline.weight(.semibold))
            content()
        }
    }
}

// MARK: Layers

struct LayersPanel: View {
    let model: StudioModel
    @State private var renaming: UUID?
    @State private var name = ""

    var body: some View {
        VStack(spacing: 6) {
            ForEach(model.document.layers.reversed()) { row($0) }
            HStack(spacing: 2) {
                Menu {
                    Button("Painted Layer", systemImage: "paintbrush.pointed") { model.addLayer() }
                    Button("Vector Layer", systemImage: "square.on.circle") { model.addLayer(vector: true) }
                } label: {
                    Image(systemName: "plus").font(.system(size: 17, weight: .medium)).foregroundStyle(Theme.text).frame(width: 40, height: 40).contentShape(Rectangle())
                }
                .accessibilityLabel("Add layer")
                IconButton(title: "Duplicate layer", symbol: "plus.square.on.square") { model.duplicateLayer(model.activeLayerID) }
                IconButton(title: "Move layer up", symbol: "arrow.up") { model.moveLayer(model.activeLayerID, by: 1) }
                    .disabled(model.activeLayerIndex == model.document.layers.count - 1)
                IconButton(title: "Move layer down", symbol: "arrow.down") { model.moveLayer(model.activeLayerID, by: -1) }
                    .disabled(model.activeLayerIndex == 0)
                Spacer()
                IconButton(title: "Delete layer", symbol: "trash") { model.deleteLayer(model.activeLayerID) }
                    .disabled(model.document.layers.count < 2)
            }
            if let layer = model.activeLayer { details(layer) }
        }
        .alert("Rename Layer", isPresented: Binding { renaming != nil } set: { if !$0 { renaming = nil } }) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Rename") {
                let n = name.trimmingCharacters(in: .whitespaces)
                if let id = renaming, !n.isEmpty { model.editLayer(id, "Rename Layer") { $0.name = n } }
            }
        }
    }

    private func row(_ layer: AnimLayer) -> some View {
        let isActive = layer.id == model.activeLayerID
        return HStack(spacing: 8) {
            if layer.isClipped { Image(systemName: "arrow.turn.left.down").font(.caption).foregroundStyle(Theme.accent).accessibilityLabel("Clipped") }
            RoundedRectangle(cornerRadius: 2).fill(Theme.labels[min(layer.label, Theme.labels.count - 1)]).frame(width: 4, height: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(layer.name).font(.subheadline).lineLimit(1)
                Text((layer.isVector ? "Vector, " : "") + "\(layer.blend.title), \(Int((layer.opacity * 100).rounded()))%").font(.caption2).foregroundStyle(Theme.dim).monospacedDigit()
            }
            Spacer(minLength: 0)
            IconButton(title: layer.isLocked ? "Unlock \(layer.name)" : "Lock \(layer.name)", symbol: layer.isLocked ? "lock.fill" : "lock.open", size: 32) {
                model.editLayer(layer.id, "Lock Layer") { $0.isLocked.toggle() }
            }
            .opacity(layer.isLocked ? 1 : 0.45)
            IconButton(title: layer.isVisible ? "Hide \(layer.name)" : "Show \(layer.name)", symbol: layer.isVisible ? "eye" : "eye.slash", size: 32) {
                model.editLayer(layer.id, "Show or Hide Layer") { $0.isVisible.toggle() }
            }
        }
        .padding(.leading, 10).padding(.trailing, 4)
        .frame(height: 46)
        .background(isActive ? Theme.accent.opacity(0.2) : Theme.raised.opacity(0.6), in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(isActive ? Theme.accent : .clear, lineWidth: 1.5))
        .contentShape(Rectangle())
        .onTapGesture { model.activate(layer.id) }
        .contextMenu {
            Button("Rename", systemImage: "pencil") { name = layer.name; renaming = layer.id }
            Button("Duplicate", systemImage: "plus.square.on.square") { model.duplicateLayer(layer.id) }
            Button("Delete", systemImage: "trash", role: .destructive) { model.deleteLayer(layer.id) }
        }
    }

    private func details(_ layer: AnimLayer) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Theme.line.frame(height: 1)
            LabeledSlider(title: "Opacity", value: Binding { layer.opacity } set: { model.setOpacity($0, of: layer.id) }) { "\(Int(($0 * 100).rounded()))%" } onEnd: {
                model.endLiveEdit("Layer Opacity")
            }
            LabeledContent("Blend") {
                Picker("Blend", selection: Binding { layer.blend } set: { b in model.editLayer(layer.id, "Blend Mode") { $0.blend = b } }) {
                    ForEach(BlendMode.allCases) { Text($0.title).tag($0) }
                }
            }
            LabeledContent("Label") {
                Picker("Label", selection: Binding { layer.label } set: { n in model.editLayer(layer.id, "Layer Label") { $0.label = n } }) {
                    ForEach(Theme.labelNames.indices, id: \.self) { Text(Theme.labelNames[$0]).tag($0) }
                }
            }
            Toggle("Clip to layer below", isOn: Binding { layer.isClipped } set: { v in model.editLayer(layer.id, "Clip Layer") { $0.isClipped = v } })
                .disabled(model.activeLayerIndex == 0)
            if !layer.isVector { Toggle("Paint only on existing paint", isOn: Binding { layer.alphaLock } set: { v in model.editLayer(layer.id, "Alpha Lock") { $0.alphaLock = v } }) }
            Button("Rename") { name = layer.name; renaming = layer.id }
        }
        .font(.footnote)
    }
}

// MARK: Onion skin

struct OnionPanel: View {
    @Bindable var model: StudioModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Toggle("Show onion skin", isOn: $model.onion.isOn)
            Group {
                LabeledSlider(title: "Opacity", value: $model.onion.opacity, range: 0.05...1)
                side("Previous drawings", $model.onion.showPrevious, $model.onion.previousCount, $model.onion.previousColor)
                side("Next drawings", $model.onion.showNext, $model.onion.nextCount, $model.onion.nextColor)
            }
            .disabled(!model.onion.isOn)
            .opacity(model.onion.isOn ? 1 : 0.4)
        }
        .font(.subheadline)
    }

    private func side(_ title: String, _ on: Binding<Bool>, _ count: Binding<Int>, _ color: Binding<RGBA>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Theme.line.frame(height: 1)
            Toggle(title, isOn: on)
            Stepper("Drawings shown: \(count.wrappedValue)", value: count, in: 1...8).monospacedDigit()
            ColorPicker("Tint", selection: Binding { Color(color.wrappedValue) } set: { color.wrappedValue = RGBA($0) }, supportsOpacity: false)
        }
    }
}

extension RGBA {
    init(_ color: Color) {
        let c = color.resolve(in: EnvironmentValues())
        func unit(_ x: Float) -> Double { Double(min(max(x, 0), 1)) }
        self.init(r: unit(c.red), g: unit(c.green), b: unit(c.blue))
    }
}

// MARK: Guides and input

struct GuidesPanel: View {
    @Bindable var model: StudioModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            LabeledContent("Symmetry") {
                Picker("Symmetry", selection: $model.symmetry) { ForEach(Symmetry.allCases) { Text($0.title).tag($0) } }
            }
            LabeledContent("Grid") {
                Picker("Grid", selection: $model.gridSpacing) {
                    Text("Off").tag(0.0)
                    ForEach([16.0, 32, 64, 128, 256], id: \.self) { Text("\(Int($0)) px").tag($0) }
                }
            }
            Theme.line.frame(height: 1)
            Toggle("Even shapes", isOn: $model.evenShapes)
            Text("Draws perfect squares and circles, and snaps lines to 15° steps.").font(.caption).foregroundStyle(Theme.dim)
            Theme.line.frame(height: 1)
            LabeledSlider(title: "Fill tolerance", value: $model.fillTolerance, range: 0...0.9)
            Toggle("Fill looks at all layers", isOn: $model.fillUsesAllLayers)
            Theme.line.frame(height: 1)
            Toggle("Draw with a finger", isOn: $model.fingerDraws)
            Text("When off, one finger moves the canvas and only Apple Pencil or a pointer draws.").font(.caption).foregroundStyle(Theme.dim)
        }
        .font(.subheadline)
    }
}
