import SwiftUI

/// Look and timing of vector shapes.
struct ShapePanel: View {
    @Bindable var model: StudioModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if model.isVector { vectorControls } else {
                Text("Shapes live on vector layers. Their lines stay sharp at any size, and you can reshape, recolor and morph them after drawing.")
                    .font(.caption).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                Button { model.addLayer(vector: true) } label: {
                    Text("Add Vector Layer").fontWeight(.semibold).frame(maxWidth: .infinity, minHeight: 40)
                        .foregroundStyle(Theme.onAccent).background(Theme.accent, in: RoundedRectangle(cornerRadius: 9))
                }
                .buttonStyle(PressStyle())
            }
        }
        .font(.subheadline)
    }

    @ViewBuilder private var vectorControls: some View {
        if let s = model.selectedShape { style(s) } else {
            Text(model.selectedShapes.count > 1 ? "\(model.selectedShapes.count) shapes selected. Drag to move them together." : "Pick the Edit Points tool and tap a shape to change it.")
                .font(.caption).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            Toggle("Fill new closed shapes", isOn: $model.fillsNewShapes)
        }
        Theme.line.frame(height: 1)
        morph
        Theme.line.frame(height: 1)
        Button("Convert layer to painted") { model.convertToPainted(model.activeLayerID) }
    }

    private func color(_ title: String, _ value: RGBA, _ set: @escaping (inout VShape, RGBA) -> Void) -> some View {
        ColorPicker(title, selection: Binding { Color(value) } set: { c in
            var new = RGBA(c)
            new.a = Double(min(max(c.resolve(in: EnvironmentValues()).opacity, 0), 1))
            model.editSelected("Shape Color") { set(&$0, new) }
        })
    }

    private func slider(_ title: String, _ value: Double, _ range: ClosedRange<Double>, curved: Bool = false, _ format: @escaping (Double) -> String, _ set: @escaping (inout VShape, Double) -> Void) -> some View {
        LabeledSlider(title: title, value: Binding { value } set: { v in model.editSelected(title, live: true) { set(&$0, v) } }, range: range, curved: curved,
                      format: format, onEnd: { model.endLiveEdit(title) })
    }

    @ViewBuilder private func style(_ s: VShape) -> some View {
        Toggle("Line", isOn: Binding { s.stroke != nil } set: { on in
            let c = model.color
            model.editSelected("Line") { $0.stroke = on ? c : nil }
        })
        if let stroke = s.stroke {
            color("Line color", stroke) { $0.stroke = $1 }
            slider("Line width", s.width, 0.5...200, curved: true, { String(format: "%.1f px", $0) }) { $0.width = $1 }
            if let i = model.selectedNode, i < s.nodes.count {
                slider("Width at this point", s.nodes[i].w, 0...1, { "\(Int(($0 * 100).rounded()))%" }) { $0.nodes[i].w = $1 }
            }
            if !s.hasEvenWidth { Button("Make line even") { model.editSelected("Even Line") { for i in $0.nodes.indices { $0.nodes[i].w = 1 } } } }
        }
        Picker("Fill", selection: Binding { s.fill == nil ? 0 : (s.fill?.end == nil ? 1 : 2) } set: { kind in
            let c = model.color
            model.editSelected("Fill") { shape in
                var f = shape.fill ?? VFill(color: c)
                f.end = kind == 2 ? (f.end ?? RGBA(r: f.color.r * 0.45, g: f.color.g * 0.45, b: f.color.b * 0.55)) : nil
                shape.fill = kind == 0 ? nil : f
            }
        }) {
            Text("No fill").tag(0)
            Text("Solid").tag(1)
            Text("Gradient").tag(2)
        }
        .pickerStyle(.segmented)
        if let fill = s.fill {
            color(fill.end == nil ? "Fill color" : "Starts as", fill.color) { $0.fill?.color = $1 }
            if let end = fill.end {
                color("Ends as", end) { $0.fill?.end = $1 }
                slider("Gradient angle", fill.angle, 0...360, { "\(Int($0.rounded()))°" }) { $0.fill?.angle = $1 }
            }
        }
        slider("Opacity", s.opacity, 0...1, { "\(Int(($0 * 100).rounded()))%" }) { $0.opacity = $1 }
        if s.nodes.count > 2 { Toggle("Closed path", isOn: Binding { s.isClosed } set: { v in model.editSelected("Closed Path") { $0.isClosed = v } }) }
    }

    @ViewBuilder private var morph: some View {
        let ease = model.activeExposure?.morph
        Toggle("Morph into next drawing", isOn: Binding { ease != nil } set: { model.setMorph($0 ? .easeInOut : nil) })
            .disabled(!model.canMorph)
        if let ease {
            LabeledContent("Timing") {
                Menu(ease.name) { ForEach(Ease.presets, id: \.name) { p in Button(p.name) { model.setMorph(p.ease) } } }
            }
        } else if !model.canMorph {
            Text("Needs another drawing straight after this one. Duplicate this drawing, reshape the copy, then turn this on.")
                .font(.caption).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Actions for picked shapes, points and pen paths.
struct VectorBar: View {
    let model: StudioModel

    var body: some View {
        if let pen = model.penShape {
            bar {
                IconButton(title: "Remove last point", symbol: "arrow.uturn.backward") { model.undoPenPoint() }
                if pen.nodes.count > 2 { text("Close path") { model.finishPen(closed: true) } }
                done { model.finishPen() }
            }
        } else if !model.selectedShapes.isEmpty {
            bar {
                if let i = model.selectedNode, let s = model.selectedShape, i < s.nodes.count {
                    text(s.nodes[i].isCorner ? "Smooth" : "Corner") { model.editSelected("Point Type") { if $0.nodes[i].isCorner { $0.smooth(i) } else { $0.sharpen(i) } } }
                    IconButton(title: "Delete point", symbol: "trash") { model.deleteSelectedNode() }.keyboardShortcut(.delete, modifiers: [])
                } else {
                    if model.selectedShape != nil {
                        IconButton(title: "Bring forward", symbol: "square.2.layers.3d.top.filled") { model.restackSelected(1) }
                        IconButton(title: "Send back", symbol: "square.2.layers.3d.bottom.filled") { model.restackSelected(-1) }
                    }
                    IconButton(title: "Duplicate shape", symbol: "plus.square.on.square") { model.duplicateSelectedShapes() }
                    IconButton(title: "Delete shape", symbol: "trash") { model.deleteSelectedShapes() }.keyboardShortcut(.delete, modifiers: [])
                }
                done { model.deselectShapes() }
            }
        }
    }

    private func bar<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        HStack(spacing: 2, content: content)
            .buttonStyle(PressStyle())
            .padding(5)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 14))
            .shadow(color: .black.opacity(0.4), radius: 14, y: 5)
    }
    private func text(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(title, action: action).font(.subheadline).padding(.horizontal, 12).frame(height: 40)
    }
    private func done(_ action: @escaping () -> Void) -> some View {
        Button("Done", action: action).keyboardShortcut(.return, modifiers: [])
            .fontWeight(.semibold).foregroundStyle(Theme.onAccent)
            .padding(.horizontal, 16).frame(height: 40)
            .background(Theme.accent, in: RoundedRectangle(cornerRadius: 9))
    }
}
